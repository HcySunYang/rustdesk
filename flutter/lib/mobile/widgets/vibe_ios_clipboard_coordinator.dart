import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_hbb/common/vibe_mobile_host_channel.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_combo_editor_sheet.dart';

/// Upstream/downlink iOS clipboard payload limits aligned byte-for-byte with
/// Rust Core (`src/ui_session_interface.rs` & `src/client/io_loop.rs`) and
/// `VibeIosClipboardBridge.swift`.
const int kVibeIosClipboardMaxTextBytes = 4 * 1024 * 1024;
const int kVibeIosClipboardMaxPngBytes = 12 * 1024 * 1024;
const int kVibeIosClipboardMaxPngBase64Bytes = 16 * 1024 * 1024;

/// Default debounce for foreground `UIPasteboard.changedNotification` events
/// (e.g. iPad Split View / Slide Over or Universal Clipboard).
const Duration kVibeIosClipboardForegroundDebounce = Duration(milliseconds: 180);

/// Default settle buffer between pushing an iOS clipboard payload to macOS and
/// dispatching remote `⌘V`, giving the macOS server time to commit pasteboard.
const Duration kVibeIosClipboardPasteSettleDelay = Duration(milliseconds: 80);

/// Time window during which a freshly-sent iOS -> Mac clipboard payload is
/// automatically replayed if the transport dies and reconnects right after
/// foreground return (prevents silent packet loss on iOS background-suspended
/// sockets without triggering a second iOS 16+ paste permission prompt).
const Duration kVibeIosClipboardReconnectReplayWindow = Duration(seconds: 20);

/// Returns `true` if a key combo represents a plain macOS Paste (`⌘V`).
bool isVibeIosPasteCombo({
  required String keyCode,
  required bool ctrl,
  required bool shift,
  required bool alt,
  required bool command,
}) {
  return keyCode.trim().toLowerCase() == 'v' &&
      command &&
      !ctrl &&
      !shift &&
      !alt;
}

/// Returns `true` if a [VibeIosQuickAction] triggers a single plain `⌘V`
/// remote paste (including unmodified `default_paste` or any custom `⌘V` combo).
bool isVibeIosPasteQuickAction(VibeIosQuickAction action) {
  if (action.kind != VibeIosQuickActionKind.combo) return false;
  if (action.repeatCount != 1) return false;
  return isVibeIosPasteCombo(
    keyCode: action.keyCode,
    ctrl: action.hasCtrl,
    shift: action.hasShift,
    alt: action.hasAlt,
    command: action.hasCommand,
  );
}

enum VibeIosClipboardFormat {
  text,
  png,
}

enum VibeIosClipboardReadStatus {
  ok,
  empty,
  denied,
  tooLarge,
  inactive,
  invalidFormat,
}

/// Zero-prompt metadata snapshot returned by `vibeIosPeekClipboard` or emitted
/// by `viberemote/ios_events` (`type: "clipboardChanged"`).
@immutable
class VibeIosClipboardPeek {
  const VibeIosClipboardPeek({
    required this.changeCount,
    this.hasStrings = false,
    this.hasImages = false,
    this.hasURLs = false,
    bool? hasContent,
    this.isActive = true,
    this.isRemoteWrite = false,
  }) : hasContent = hasContent ?? (hasStrings || hasImages || hasURLs);

  final int changeCount;
  final bool hasStrings;
  final bool hasImages;
  final bool hasURLs;
  final bool hasContent;
  final bool isActive;
  final bool isRemoteWrite;

  factory VibeIosClipboardPeek.fromMap(Map<dynamic, dynamic> map) {
    final hasStrings = map['hasStrings'] == true;
    final hasImages = map['hasImages'] == true;
    final hasURLs = map['hasURLs'] == true;
    final rawHasContent = map['hasContent'];
    return VibeIosClipboardPeek(
      changeCount: _parseInt(map['changeCount']) ?? 0,
      hasStrings: hasStrings,
      hasImages: hasImages,
      hasURLs: hasURLs,
      hasContent: rawHasContent is bool
          ? rawHasContent
          : (hasStrings || hasImages || hasURLs),
      isActive: map['isActive'] != false,
      isRemoteWrite: map['isRemoteWrite'] == true,
    );
  }
}

/// Controlled foreground read response from `vibeIosReadClipboard`.
///
/// SECURITY: Never exposes clipboard plaintext or Base64 in [toString].
@immutable
class VibeIosClipboardReadResult {
  const VibeIosClipboardReadResult({
    required this.status,
    required this.changeCount,
    this.format,
    this.text,
    this.base64,
    this.digest,
    this.byteLength,
  });

  const VibeIosClipboardReadResult.empty({int changeCount = 0})
      : this(status: VibeIosClipboardReadStatus.empty, changeCount: changeCount);

  const VibeIosClipboardReadResult.denied({int changeCount = 0})
      : this(
            status: VibeIosClipboardReadStatus.denied,
            changeCount: changeCount);

  const VibeIosClipboardReadResult.inactive({int changeCount = 0})
      : this(
            status: VibeIosClipboardReadStatus.inactive,
            changeCount: changeCount);

  final VibeIosClipboardReadStatus status;
  final int changeCount;
  final VibeIosClipboardFormat? format;
  final String? text;
  final String? base64;
  final String? digest;
  final int? byteLength;

  factory VibeIosClipboardReadResult.fromMap(Map<dynamic, dynamic> map) {
    final changeCount = _parseInt(map['changeCount']) ?? 0;
    final rawStatus = map['status']?.toString() ?? '';
    final rawFormat = map['format']?.toString() ?? '';
    final format = rawFormat == 'text'
        ? VibeIosClipboardFormat.text
        : (rawFormat == 'png' ? VibeIosClipboardFormat.png : null);
    final rawDigest = map['digest']?.toString().trim();
    final digest = (rawDigest != null && rawDigest.isNotEmpty) ? rawDigest : null;
    final byteLength = _parseInt(map['byteLength']);

    switch (rawStatus) {
      case 'empty':
        return VibeIosClipboardReadResult.empty(changeCount: changeCount);
      case 'denied':
        return VibeIosClipboardReadResult.denied(changeCount: changeCount);
      case 'inactive':
        return VibeIosClipboardReadResult.inactive(changeCount: changeCount);
      case 'too_large':
        return VibeIosClipboardReadResult(
          status: VibeIosClipboardReadStatus.tooLarge,
          changeCount: changeCount,
          format: format,
          byteLength: byteLength,
        );
      case 'ok':
        break;
      default:
        // Backward-compatibility if legacy `{format: 'error', reason: 'too_large'}`
        // map is passed in unit tests or older mocks.
        if (rawFormat == 'error') {
          final reason = map['reason']?.toString() ?? '';
          return VibeIosClipboardReadResult(
            status: reason == 'too_large'
                ? VibeIosClipboardReadStatus.tooLarge
                : VibeIosClipboardReadStatus.invalidFormat,
            changeCount: changeCount,
          );
        }
        if (rawStatus.isEmpty && format != null) {
          break;
        }
        return VibeIosClipboardReadResult(
          status: VibeIosClipboardReadStatus.invalidFormat,
          changeCount: changeCount,
        );
    }

    if (format == VibeIosClipboardFormat.text) {
      final text = map['text']?.toString() ?? '';
      if (text.isEmpty) {
        return VibeIosClipboardReadResult.empty(changeCount: changeCount);
      }
      final utf8Len = utf8.encode(text).length;
      if (utf8Len > kVibeIosClipboardMaxTextBytes) {
        return VibeIosClipboardReadResult(
          status: VibeIosClipboardReadStatus.tooLarge,
          changeCount: changeCount,
          format: VibeIosClipboardFormat.text,
          byteLength: utf8Len,
        );
      }
      return VibeIosClipboardReadResult(
        status: VibeIosClipboardReadStatus.ok,
        changeCount: changeCount,
        format: VibeIosClipboardFormat.text,
        text: text,
        digest: digest,
        byteLength: byteLength ?? utf8Len,
      );
    }

    if (format == VibeIosClipboardFormat.png) {
      final b64 = (map['base64']?.toString() ?? '').trim();
      if (b64.isEmpty) {
        return VibeIosClipboardReadResult.empty(changeCount: changeCount);
      }
      if (b64.length > kVibeIosClipboardMaxPngBase64Bytes) {
        return VibeIosClipboardReadResult(
          status: VibeIosClipboardReadStatus.tooLarge,
          changeCount: changeCount,
          format: VibeIosClipboardFormat.png,
          byteLength: byteLength,
        );
      }
      final padding = b64.endsWith('==') ? 2 : (b64.endsWith('=') ? 1 : 0);
      final approxBytes = (b64.length ~/ 4) * 3 - padding;
      if (approxBytes <= 0) {
        return VibeIosClipboardReadResult(
          status: VibeIosClipboardReadStatus.invalidFormat,
          changeCount: changeCount,
          format: VibeIosClipboardFormat.png,
        );
      }
      if (approxBytes > kVibeIosClipboardMaxPngBytes) {
        return VibeIosClipboardReadResult(
          status: VibeIosClipboardReadStatus.tooLarge,
          changeCount: changeCount,
          format: VibeIosClipboardFormat.png,
          byteLength: byteLength ?? approxBytes,
        );
      }
      return VibeIosClipboardReadResult(
        status: VibeIosClipboardReadStatus.ok,
        changeCount: changeCount,
        format: VibeIosClipboardFormat.png,
        base64: b64,
        digest: digest,
        byteLength: byteLength ?? approxBytes,
      );
    }

    return VibeIosClipboardReadResult(
      status: VibeIosClipboardReadStatus.invalidFormat,
      changeCount: changeCount,
    );
  }

  /// Serializes payload for Rust `sessionSetCommon('vibe-ios-send-clipboard', ...)`.
  String? toUpstreamJson() {
    if (status != VibeIosClipboardReadStatus.ok) return null;
    if (format == VibeIosClipboardFormat.text && text != null) {
      return jsonEncode(<String, dynamic>{
        'format': 'text',
        'text': text,
      });
    }
    if (format == VibeIosClipboardFormat.png && base64 != null) {
      return jsonEncode(<String, dynamic>{
        'format': 'png',
        'base64': base64,
      });
    }
    return null;
  }

  @override
  String toString() =>
      'VibeIosClipboardReadResult(status: $status, format: $format, '
      'byteLength: $byteLength, changeCount: $changeCount)';
}

/// Response from `vibeIosWriteClipboard`.
@immutable
class VibeIosClipboardWriteResult {
  const VibeIosClipboardWriteResult({
    required this.ok,
    this.reason,
    this.changeCount,
    this.digest,
  });

  final bool ok;
  final String? reason;
  final int? changeCount;
  final String? digest;

  factory VibeIosClipboardWriteResult.fromMap(Map<dynamic, dynamic> map) {
    final rawDigest = map['digest']?.toString().trim();
    return VibeIosClipboardWriteResult(
      ok: map['ok'] == true,
      reason: map['reason']?.toString(),
      changeCount: _parseInt(map['changeCount']),
      digest: (rawDigest != null && rawDigest.isNotEmpty) ? rawDigest : null,
    );
  }
}

/// Mac -> iOS downlink clipboard payload parsed from Rust `clipboard` events.
///
/// SECURITY: Never exposes clipboard plaintext or Base64 in [toString].
@immutable
class VibeIosDownlinkClipboardPayload {
  const VibeIosDownlinkClipboardPayload._({
    required this.format,
    this.text,
    this.base64,
  });

  const VibeIosDownlinkClipboardPayload.text(String text)
      : this._(format: VibeIosClipboardFormat.text, text: text);

  const VibeIosDownlinkClipboardPayload.png(String base64)
      : this._(format: VibeIosClipboardFormat.png, base64: base64);

  final VibeIosClipboardFormat format;
  final String? text;
  final String? base64;

  static VibeIosDownlinkClipboardPayload? fromEvent(Map<dynamic, dynamic> evt) {
    final rawFormat = evt['format']?.toString().trim().toLowerCase() ?? '';
    if (rawFormat == 'png') {
      final b64 = (evt['base64']?.toString() ?? '').trim();
      if (b64.isEmpty || b64.length > kVibeIosClipboardMaxPngBase64Bytes) {
        return null;
      }
      final padding = b64.endsWith('==') ? 2 : (b64.endsWith('=') ? 1 : 0);
      final approxBytes = (b64.length ~/ 4) * 3 - padding;
      if (approxBytes <= 0 || approxBytes > kVibeIosClipboardMaxPngBytes) {
        return null;
      }
      return VibeIosDownlinkClipboardPayload.png(b64);
    }

    if (rawFormat.isEmpty || rawFormat == 'text') {
      final text =
          evt['content']?.toString() ?? evt['text']?.toString() ?? '';
      if (text.isEmpty) return null;
      if (utf8.encode(text).length > kVibeIosClipboardMaxTextBytes) {
        return null;
      }
      return VibeIosDownlinkClipboardPayload.text(text);
    }

    return null;
  }

  Map<String, dynamic> toChannelArgs() {
    switch (format) {
      case VibeIosClipboardFormat.text:
        return <String, dynamic>{
          'format': 'text',
          'text': text ?? '',
        };
      case VibeIosClipboardFormat.png:
        return <String, dynamic>{
          'format': 'png',
          'base64': base64 ?? '',
        };
    }
  }

  @override
  String toString() => 'VibeIosDownlinkClipboardPayload(format: $format)';
}

/// Native iOS clipboard bridge interface (mockable for pure-Dart unit tests).
abstract class VibeIosClipboardBridge {
  Future<VibeIosClipboardPeek?> peekClipboard();

  Future<VibeIosClipboardReadResult> readClipboard();

  Future<VibeIosClipboardWriteResult> writeClipboard(
    VibeIosDownlinkClipboardPayload payload,
  );
}

/// Production MethodChannel bridge routing through [VibeMobileHostChannel]
/// (`viberemote/ios_host` on iOS, `viberemote/android_host` on Android).
///
/// INVARIANT: Never falls back to `Clipboard.getData` so an iOS 16+ denial can
/// never trigger a second system paste permission prompt.
class MethodChannelVibeIosClipboardBridge implements VibeIosClipboardBridge {
  const MethodChannelVibeIosClipboardBridge([this._channel]);

  final MethodChannel? _channel;

  MethodChannel get _resolvedChannel =>
      _channel ?? VibeMobileHostChannel.hostChannel;

  bool get _isAndroidChannel =>
      _resolvedChannel.name == VibeMobileHostChannel.androidHostChannel.name;

  @override
  Future<VibeIosClipboardPeek?> peekClipboard() async {
    try {
      final method = VibeMobileHostChannel.resolveMethodName(
        'peekClipboard',
        android: _isAndroidChannel,
      );
      final raw = await _resolvedChannel.invokeMethod<dynamic>(method);
      if (raw is Map) {
        return VibeIosClipboardPeek.fromMap(raw);
      }
      return null;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<VibeIosClipboardReadResult> readClipboard() async {
    try {
      final method = VibeMobileHostChannel.resolveMethodName(
        'readClipboard',
        android: _isAndroidChannel,
      );
      final raw = await _resolvedChannel.invokeMethod<dynamic>(method);
      if (raw is Map) {
        return VibeIosClipboardReadResult.fromMap(raw);
      }
      return const VibeIosClipboardReadResult.inactive();
    } on MissingPluginException {
      return const VibeIosClipboardReadResult.inactive();
    } on PlatformException {
      return const VibeIosClipboardReadResult.inactive();
    }
  }

  @override
  Future<VibeIosClipboardWriteResult> writeClipboard(
    VibeIosDownlinkClipboardPayload payload,
  ) async {
    try {
      final method = VibeMobileHostChannel.resolveMethodName(
        'writeClipboard',
        android: _isAndroidChannel,
      );
      final raw = await _resolvedChannel.invokeMethod<dynamic>(
        method,
        payload.toChannelArgs(),
      );
      if (raw is Map) {
        return VibeIosClipboardWriteResult.fromMap(raw);
      }
      return const VibeIosClipboardWriteResult(ok: false, reason: 'not_ready');
    } on MissingPluginException {
      return const VibeIosClipboardWriteResult(ok: false, reason: 'not_ready');
    } on PlatformException {
      return const VibeIosClipboardWriteResult(ok: false, reason: 'failed');
    }
  }
}

enum VibeIosClipboardSyncTrigger {
  resumed,
  firstConnect,
  foregroundChanged,
  manualPasteAndSend,
  manualSyncOnly,
}

enum VibeIosClipboardSyncOutcomeKind {
  syncedText,
  syncedPng,
  skippedDisabled,
  skippedNoSession,
  skippedInactive,
  skippedUnchanged,
  skippedDuplicateDigest,
  skippedRemoteWrite,
  skippedEmpty,
  skippedDeniedCooldown,
  skippedTooLargeCooldown,
  skippedInFlight,
  denied,
  tooLargeText,
  tooLargePng,
  empty,
  failed,
}

@immutable
class VibeIosClipboardSyncOutcome {
  const VibeIosClipboardSyncOutcome({
    required this.trigger,
    required this.kind,
    this.changeCount,
  });

  final VibeIosClipboardSyncTrigger trigger;
  final VibeIosClipboardSyncOutcomeKind kind;
  final int? changeCount;

  bool get didSync =>
      kind == VibeIosClipboardSyncOutcomeKind.syncedText ||
      kind == VibeIosClipboardSyncOutcomeKind.syncedPng;
}

enum VibeIosSmartPasteOutcome {
  sentDirect,
  syncedTextAndSent,
  syncedPngAndSent,
  deniedAndSentExisting,
  tooLargeText,
  tooLargePng,
  blockedByPermission,
  failed,
}

enum VibeIosDownlinkOutcome {
  writtenText,
  writtenPng,
  deferredBackground,
  discardedLocalPriority,
  ignoredDisabled,
  ignoredInvalid,
  failed,
}

/// Memory-only envelope of an already-authorized iOS clipboard payload so an
/// upstream upload interrupted by a dead-socket reconnect right after returning
/// to foreground can be replayed on the new session without re-triggering the
/// iOS 16+ paste permission dialog.
///
/// SECURITY: Never persisted to disk and never exposes payload in [toString].
@immutable
class _VibeIosCachedUpstream {
  const _VibeIosCachedUpstream({
    required this.changeCount,
    required this.format,
    required this.jsonPayload,
    required this.digest,
    required this.capturedAt,
  });

  final int changeCount;
  final VibeIosClipboardFormat format;
  final String jsonPayload;
  final String? digest;
  final DateTime capturedAt;

  @override
  String toString() =>
      '_VibeIosCachedUpstream(format: $format, changeCount: $changeCount)';
}

/// Pure-Dart testable coordinator for iOS / iPadOS bidirectional clipboard
/// synchronization (`docs/viberemote/ios/clipboard-sync-spec.md` §2.4).
///
/// Enforces:
/// 1. Zero-prompt metadata Peek before every automatic read (`resumed`,
///    `firstConnect`, foreground `clipboardChanged`).
/// 2. Single-shot permission denial stop-loss (`lastDeniedChangeCount`), never
///    falling back to `Clipboard.getData`.
/// 3. `changeCount` + `SHA-256` digest deduplication and `.localOnly` echo
///    suppression (`lastRemoteWriteChangeCount` + `lastRemoteWriteDigest`).
/// 4. Background / PiP downlink staging with unconditional local-copy priority
///    on foreground return (`D5`).
/// 5. Smart `⌘V` pre-sync (`0ms` direct when already synced; upload + `80ms`
///    settle buffer when unsynced local content exists).
class VibeIosClipboardCoordinator {
  VibeIosClipboardCoordinator({
    required VibeIosClipboardBridge bridge,
    required Future<void> Function(String jsonPayload) sendUpstreamClipboard,
    required bool Function() isSessionReady,
    required bool Function() isClipboardSyncEnabled,
    required bool Function() isAutoClipboardSyncEnabled,
    required bool Function() isViewOnly,
    required bool Function() isClipboardPermissionAllowed,
    required bool Function() isKeyboardPermissionAllowed,
    void Function(VibeIosClipboardSyncOutcome outcome)? onAutoSyncOutcome,
    Duration foregroundDebounce = kVibeIosClipboardForegroundDebounce,
    Duration pasteSettleDelay = kVibeIosClipboardPasteSettleDelay,
    Duration reconnectReplayWindow = kVibeIosClipboardReconnectReplayWindow,
    Future<void> Function(Duration duration)? delayFn,
    DateTime Function()? clock,
  })  : _bridge = bridge,
        _sendUpstreamClipboard = sendUpstreamClipboard,
        _isSessionReady = isSessionReady,
        _isClipboardSyncEnabled = isClipboardSyncEnabled,
        _isAutoClipboardSyncEnabled = isAutoClipboardSyncEnabled,
        _isViewOnly = isViewOnly,
        _isClipboardPermissionAllowed = isClipboardPermissionAllowed,
        _isKeyboardPermissionAllowed = isKeyboardPermissionAllowed,
        _onAutoSyncOutcome = onAutoSyncOutcome,
        _foregroundDebounce = foregroundDebounce,
        _pasteSettleDelay = pasteSettleDelay,
        _reconnectReplayWindow = reconnectReplayWindow,
        _delay = delayFn ?? Future<void>.delayed,
        _now = clock ?? DateTime.now;

  final VibeIosClipboardBridge _bridge;
  final Future<void> Function(String jsonPayload) _sendUpstreamClipboard;
  final bool Function() _isSessionReady;
  final bool Function() _isClipboardSyncEnabled;
  final bool Function() _isAutoClipboardSyncEnabled;
  final bool Function() _isViewOnly;
  final bool Function() _isClipboardPermissionAllowed;
  final bool Function() _isKeyboardPermissionAllowed;
  final void Function(VibeIosClipboardSyncOutcome outcome)? _onAutoSyncOutcome;
  final Duration _foregroundDebounce;
  final Duration _pasteSettleDelay;
  final Duration _reconnectReplayWindow;
  final Future<void> Function(Duration duration) _delay;
  final DateTime Function() _now;

  int? _lastSyncedChangeCount;
  String? _lastSyncedDigest;
  int? _lastDeniedChangeCount;
  int? _lastTooLargeChangeCount;
  int? _lastRemoteWriteChangeCount;
  String? _lastRemoteWriteDigest;
  int? _lastObservedChangeCount;
  int? _backgroundedChangeCount;
  VibeIosDownlinkClipboardPayload? _pendingDownlink;
  _VibeIosCachedUpstream? _lastSentUpstream;
  _VibeIosCachedUpstream? _pendingUpstreamReplay;

  bool _isAppForegroundActive = true;
  bool _firstConnectSyncDone = false;
  bool _pendingSessionReadySync = false;
  int _lifecycleEpoch = 0;
  int _backgroundSnapshotEpoch = 0;
  Future<void> _serialTail = Future<void>.value();
  int _serialQueueDepth = 0;
  Future<void>? _backgroundPeekFuture;
  Timer? _foregroundChangedTimer;
  bool _disposed = false;

  // Read-only observability getters for deterministic unit tests.
  int? get lastSyncedChangeCount => _lastSyncedChangeCount;
  String? get lastSyncedDigest => _lastSyncedDigest;
  int? get lastDeniedChangeCount => _lastDeniedChangeCount;
  int? get lastRemoteWriteChangeCount => _lastRemoteWriteChangeCount;
  int? get backgroundedChangeCount => _backgroundedChangeCount;
  bool get hasPendingDownlink => _pendingDownlink != null;
  bool get hasPendingUpstreamReplay => _pendingUpstreamReplay != null;
  bool get isAppForegroundActive => _isAppForegroundActive;
  bool get isSyncInFlight => _serialQueueDepth > 0;
  bool get hasPendingSessionReadySync => _pendingSessionReadySync;

  bool get _canSendUpstream =>
      _isClipboardSyncEnabled() &&
      !_isViewOnly() &&
      _isClipboardPermissionAllowed() &&
      _isKeyboardPermissionAllowed();

  bool get _canReceiveDownlink =>
      _isClipboardSyncEnabled() &&
      !_isViewOnly() &&
      _isClipboardPermissionAllowed();

  bool get _canSendKeyboard =>
      !_isViewOnly() && _isKeyboardPermissionAllowed();

  /// Re-arms [onSessionReady] when the remote session enters reconnection so
  /// any local copies or staged downlinks accumulated during reconnection are
  /// reconciled once the transport is ready again.
  ///
  /// If an iOS -> Mac clipboard upload occurred within [_reconnectReplayWindow]
  /// (e.g., user tapped "Allow Paste" right after returning from another app,
  /// and the write hit a background-suspended dead socket that immediately
  /// triggered reconnect), promotes the already-authorized in-memory payload
  /// into `_pendingUpstreamReplay` and clears the stale synced marker so the
  /// fresh connection replays it automatically with ZERO second iOS prompt.
  void onSessionReconnecting() {
    if (_disposed) return;
    _pendingSessionReadySync = true;
    final recent = _lastSentUpstream;
    if (_pendingUpstreamReplay == null && recent != null) {
      final elapsed = _now().difference(recent.capturedAt);
      if (elapsed <= _reconnectReplayWindow) {
        _pendingUpstreamReplay = recent;
        if (_lastSyncedChangeCount == recent.changeCount) {
          _lastSyncedChangeCount = null;
        }
        if (recent.digest != null && _lastSyncedDigest == recent.digest) {
          _lastSyncedDigest = null;
        }
      }
    }
  }

  /// Invoked when the remote session becomes ready (after `firstImage` and
  /// session options have loaded, or after a reconnect completes). Runs once
  /// per connect/reconnect cycle while foregrounded.
  Future<VibeIosClipboardSyncOutcome> onSessionReady() async {
    if (_disposed) {
      return const VibeIosClipboardSyncOutcome(
        trigger: VibeIosClipboardSyncTrigger.firstConnect,
        kind: VibeIosClipboardSyncOutcomeKind.skippedInactive,
      );
    }
    if (!_isSessionReady()) {
      return const VibeIosClipboardSyncOutcome(
        trigger: VibeIosClipboardSyncTrigger.firstConnect,
        kind: VibeIosClipboardSyncOutcomeKind.skippedNoSession,
      );
    }
    if (!_isAppForegroundActive) {
      return const VibeIosClipboardSyncOutcome(
        trigger: VibeIosClipboardSyncTrigger.firstConnect,
        kind: VibeIosClipboardSyncOutcomeKind.skippedInactive,
      );
    }
    if (_firstConnectSyncDone && !_pendingSessionReadySync) {
      return const VibeIosClipboardSyncOutcome(
        trigger: VibeIosClipboardSyncTrigger.firstConnect,
        kind: VibeIosClipboardSyncOutcomeKind.skippedUnchanged,
      );
    }

    var shouldNotifyAutoOutcome = false;
    final outcome = await _runSerialized<VibeIosClipboardSyncOutcome>(() async {
      if (_disposed || !_isAppForegroundActive) {
        return const VibeIosClipboardSyncOutcome(
          trigger: VibeIosClipboardSyncTrigger.firstConnect,
          kind: VibeIosClipboardSyncOutcomeKind.skippedInactive,
        );
      }
      if (!_isSessionReady()) {
        return const VibeIosClipboardSyncOutcome(
          trigger: VibeIosClipboardSyncTrigger.firstConnect,
          kind: VibeIosClipboardSyncOutcomeKind.skippedNoSession,
        );
      }
      if (_firstConnectSyncDone && !_pendingSessionReadySync) {
        return const VibeIosClipboardSyncOutcome(
          trigger: VibeIosClipboardSyncTrigger.firstConnect,
          kind: VibeIosClipboardSyncOutcomeKind.skippedUnchanged,
        );
      }
      _firstConnectSyncDone = true;
      _pendingSessionReadySync = false;
      shouldNotifyAutoOutcome = true;

      final autoOutcome = await _performAutoSyncLocked(
        trigger: VibeIosClipboardSyncTrigger.firstConnect,
      );
      if (!autoOutcome.didSync && _pendingDownlink != null) {
        await _flushPendingDownlinkLocked();
      }
      return autoOutcome;
    });

    if (!_disposed && shouldNotifyAutoOutcome) {
      _onAutoSyncOutcome?.call(outcome);
    }
    return outcome;
  }

  /// Tracks app lifecycle transitions (`resumed` vs background/PiP states) and
  /// runs D5 conflict arbitration + zero-prompt resume auto-sync.
  ///
  /// Serialized through the coordinator's FIFO mutex and gated by two decoupled
  /// monotonic epochs:
  /// - `_lifecycleEpoch` increments on every non-`resumed` transition to cancel
  ///   any in-flight `resumed` transaction;
  /// - `_backgroundSnapshotEpoch` increments only when entering a fresh
  ///   background cycle (`wasForeground == true`) or committing `.active`, so
  ///   iOS's standard `inactive -> hidden -> paused` sequence never invalidates
  ///   the snapshot started on `inactive`.
  Future<VibeIosClipboardSyncOutcome?> onAppLifecycleChanged(
    AppLifecycleState state,
  ) async {
    if (_disposed) return null;

    if (state != AppLifecycleState.resumed) {
      _lifecycleEpoch++;
      final wasForeground = _isAppForegroundActive;
      _isAppForegroundActive = false;
      _foregroundChangedTimer?.cancel();
      _foregroundChangedTimer = null;

      if (wasForeground) {
        _backgroundSnapshotEpoch++;
        // Anything sent during the previous foreground session before leaving
        // the app is no longer a post-resume dead-socket write.
        _lastSentUpstream = null;
      }

      final shouldSnapshot =
          (wasForeground && _backgroundedChangeCount == null) ||
              (_backgroundedChangeCount == null &&
                  _backgroundPeekFuture == null);
      if (shouldSnapshot) {
        if (_lastObservedChangeCount != null &&
            _backgroundedChangeCount == null) {
          _backgroundedChangeCount = _lastObservedChangeCount;
        }
        // Snapshot exact current changeCount with zero-prompt Peek so D5 can
        // reliably detect local copies performed while backgrounded.
        final snapEpoch = _backgroundSnapshotEpoch;
        late final Future<void> snapFuture;
        snapFuture = _snapshotBackgroundChangeCount(snapEpoch).whenComplete(() {
          if (identical(_backgroundPeekFuture, snapFuture)) {
            _backgroundPeekFuture = null;
          }
        });
        _backgroundPeekFuture = snapFuture;
        await snapFuture;
      }
      return null;
    }

    // Returning to foreground (`AppLifecycleState.resumed`).
    // Capture current epoch without prematurely flipping foreground state or
    // clearing `_backgroundedChangeCount`; state transitions commit atomically
    // inside `_runSerialized` only after `peekClipboard()` confirms `.active`.
    final resumeEpoch = _lifecycleEpoch;

    var shouldNotifyAutoOutcome = false;
    final outcome = await _runSerialized<VibeIosClipboardSyncOutcome>(() async {
      final pendingSnap = _backgroundPeekFuture;
      if (pendingSnap != null) {
        try {
          await pendingSnap;
        } catch (_) {}
        if (identical(_backgroundPeekFuture, pendingSnap)) {
          _backgroundPeekFuture = null;
        }
      }
      if (_disposed || _lifecycleEpoch != resumeEpoch) {
        return const VibeIosClipboardSyncOutcome(
          trigger: VibeIosClipboardSyncTrigger.resumed,
          kind: VibeIosClipboardSyncOutcomeKind.skippedInactive,
        );
      }

      final peek = await _bridge.peekClipboard();
      if (_disposed || _lifecycleEpoch != resumeEpoch) {
        return const VibeIosClipboardSyncOutcome(
          trigger: VibeIosClipboardSyncTrigger.resumed,
          kind: VibeIosClipboardSyncOutcomeKind.skippedInactive,
        );
      }
      if (peek == null || !peek.isActive) {
        // Keep `_backgroundedChangeCount` intact and remain inactive so staged
        // downlinks continue deferring until UIKit truly enters `.active`.
        _isAppForegroundActive = false;
        return const VibeIosClipboardSyncOutcome(
          trigger: VibeIosClipboardSyncTrigger.resumed,
          kind: VibeIosClipboardSyncOutcomeKind.skippedInactive,
        );
      }

      // Confirmed `.active` in current epoch: atomically commit foreground
      // state and consume the background baseline for D5 arbitration.
      _isAppForegroundActive = true;
      _backgroundSnapshotEpoch++;
      final baselineBackgroundCount = _backgroundedChangeCount;
      _backgroundedChangeCount = null;
      _lastObservedChangeCount = peek.changeCount;

      final bool localChangedWhileBackgrounded =
          baselineBackgroundCount != null &&
          peek.changeCount != baselineBackgroundCount &&
          !peek.isRemoteWrite &&
          peek.changeCount != _lastRemoteWriteChangeCount;

      // D5: If user copied new local content while backgrounded,
      // unconditionally discard any staged remote downlink so fresh local
      // content is never overwritten — even when auto-sync is disabled.
      if (localChangedWhileBackgrounded) {
        _pendingDownlink = null;
      }

      if (!_isSessionReady()) {
        // Re-arm session-ready sync so once reconnect completes (and
        // `onSessionReady()` fires), local changes or surviving downlinks are
        // reconciled automatically without polluting `_lastSyncedChangeCount`.
        _pendingSessionReadySync = true;
        return const VibeIosClipboardSyncOutcome(
          trigger: VibeIosClipboardSyncTrigger.resumed,
          kind: VibeIosClipboardSyncOutcomeKind.skippedNoSession,
        );
      }

      // If local did NOT change while backgrounded and a remote downlink was
      // staged during background/PiP (with no pending local upstream replay),
      // commit it now without touching upstream.
      if (!localChangedWhileBackgrounded &&
          _pendingUpstreamReplay == null &&
          _pendingDownlink != null) {
        await _flushPendingDownlinkLocked();
        _pendingSessionReadySync = false;
        return VibeIosClipboardSyncOutcome(
          trigger: VibeIosClipboardSyncTrigger.resumed,
          kind: VibeIosClipboardSyncOutcomeKind.skippedRemoteWrite,
          changeCount: _lastRemoteWriteChangeCount ?? peek.changeCount,
        );
      }

      if (!_firstConnectSyncDone) {
        _firstConnectSyncDone = true;
      }
      _pendingSessionReadySync = false;

      shouldNotifyAutoOutcome = true;
      return _performAutoSyncLocked(
        trigger: VibeIosClipboardSyncTrigger.resumed,
        preloadedPeek: peek,
      );
    });

    if (!_disposed && shouldNotifyAutoOutcome) {
      _onAutoSyncOutcome?.call(outcome);
    }
    return outcome;
  }

  /// Handles foreground `UIPasteboard.changedNotification` metadata events
  /// streamed from `viberemote/ios_events` (e.g. iPad Split View / Slide Over).
  void onForegroundClipboardChanged(VibeIosClipboardPeek event) {
    if (_disposed) return;
    _lastObservedChangeCount = event.changeCount;

    if (!_isAppForegroundActive || !event.isActive) return;
    if (!_isSessionReady()) return;
    if (!_canSendUpstream || !_isAutoClipboardSyncEnabled()) return;
    if (!event.hasContent) return;
    if (event.isRemoteWrite ||
        event.changeCount == _lastRemoteWriteChangeCount) {
      return;
    }
    if (event.changeCount == _lastSyncedChangeCount ||
        event.changeCount == _lastDeniedChangeCount ||
        event.changeCount == _lastTooLargeChangeCount) {
      return;
    }

    _foregroundChangedTimer?.cancel();
    _foregroundChangedTimer = Timer(_foregroundDebounce, () {
      _foregroundChangedTimer = null;
      if (_disposed || !_isAppForegroundActive) return;
      unawaited(
        _runAutoSync(
          trigger: VibeIosClipboardSyncTrigger.foregroundChanged,
        ),
      );
    });
  }

  /// Handles Mac -> iOS downlink clipboard events (`Text` & `ImagePng`).
  ///
  /// Writes immediately via `.localOnly` when foreground active, or stages into
  /// a single-slot queue during background/PiP for D5 arbitration on resume.
  Future<VibeIosDownlinkOutcome> handleDownlinkClipboard(
    Map<dynamic, dynamic> event,
  ) async {
    if (_disposed) return VibeIosDownlinkOutcome.ignoredDisabled;
    if (!_canReceiveDownlink) {
      return VibeIosDownlinkOutcome.ignoredDisabled;
    }
    final payload = VibeIosDownlinkClipboardPayload.fromEvent(event);
    if (payload == null) {
      return VibeIosDownlinkOutcome.ignoredInvalid;
    }

    if (!_isAppForegroundActive ||
        !_isSessionReady() ||
        _pendingUpstreamReplay != null ||
        _pendingSessionReadySync) {
      _pendingDownlink = payload;
      if (_pendingUpstreamReplay == null && !_pendingSessionReadySync) {
        _lastSentUpstream = null;
      }
      return VibeIosDownlinkOutcome.deferredBackground;
    }

    return _runSerialized<VibeIosDownlinkOutcome>(() async {
      if (_disposed || !_canReceiveDownlink) {
        return VibeIosDownlinkOutcome.ignoredDisabled;
      }
      if (!_isAppForegroundActive ||
          !_isSessionReady() ||
          _pendingUpstreamReplay != null ||
          _pendingSessionReadySync) {
        _pendingDownlink = payload;
        return VibeIosDownlinkOutcome.deferredBackground;
      }
      return _writeDownlinkNowLocked(payload);
    });
  }

  /// Smart `⌘V` handler for the quick shortcut bar (`default_paste`) and
  /// virtual `⌘V` combos (`D2`):
  /// - Serialized end-to-end inside the FIFO mutex (including `peekClipboard()`)
  ///   so rapid double-taps or concurrent auto-syncs never trigger duplicate
  ///   `vibeIosReadClipboard` reads or double iOS 16+ permission prompts.
  /// - If unsynced local clipboard content exists (including after an earlier
  ///   auto-sync denial), reads & uploads first, waits `80ms`, then sends `⌘V`.
  /// - If already synced or no new content, sends `⌘V` with `0ms` delay.
  /// - If iOS denies paste permission, records `lastDeniedChangeCount` (never
  ///   calling `Clipboard.getData`), still dispatches `⌘V` for Mac's existing
  ///   clipboard, and returns [VibeIosSmartPasteOutcome.deniedAndSentExisting].
  Future<VibeIosSmartPasteOutcome> handleSmartPaste({
    required Future<void> Function() sendCmdV,
  }) async {
    if (_disposed || !_canSendKeyboard) {
      return VibeIosSmartPasteOutcome.blockedByPermission;
    }

    if (!_canSendUpstream || !_isSessionReady()) {
      await sendCmdV();
      return VibeIosSmartPasteOutcome.sentDirect;
    }

    return _runSerialized<VibeIosSmartPasteOutcome>(() async {
      if (_disposed || !_canSendKeyboard) {
        return VibeIosSmartPasteOutcome.blockedByPermission;
      }
      if (!_canSendUpstream || !_isSessionReady()) {
        await sendCmdV();
        return VibeIosSmartPasteOutcome.sentDirect;
      }

      final peek = await _bridge.peekClipboard();
      if (_disposed) return VibeIosSmartPasteOutcome.failed;

      if (peek != null) {
        _lastObservedChangeCount = peek.changeCount;
      }

      // If an already-authorized local clipboard payload is awaiting replay
      // after a dead-socket reconnect and still matches the current pasteboard,
      // replay it directly without prompting iOS paste permission a second time.
      final replay = _pendingUpstreamReplay;
      if (replay != null && peek != null) {
        if (peek.isActive &&
            peek.hasContent &&
            !peek.isRemoteWrite &&
            peek.changeCount != _lastRemoteWriteChangeCount &&
            peek.changeCount == replay.changeCount) {
          if (!_isSessionReady()) {
            await sendCmdV();
            return VibeIosSmartPasteOutcome.sentDirect;
          }
          try {
            await _sendUpstreamClipboard(replay.jsonPayload);
          } catch (_) {
            return VibeIosSmartPasteOutcome.failed;
          }
          _recordSyncedCached(replay);
          if (_pasteSettleDelay > Duration.zero) {
            await _delay(_pasteSettleDelay);
          }
          if (_disposed) return VibeIosSmartPasteOutcome.failed;
          await sendCmdV();
          return replay.format == VibeIosClipboardFormat.png
              ? VibeIosSmartPasteOutcome.syncedPngAndSent
              : VibeIosSmartPasteOutcome.syncedTextAndSent;
        }
        // Local clipboard changed or remote wrote over it -> drop stale replay.
        _pendingUpstreamReplay = null;
      }

      final bool needsUpstreamSync = peek != null &&
          peek.isActive &&
          peek.hasContent &&
          !peek.isRemoteWrite &&
          peek.changeCount != _lastRemoteWriteChangeCount &&
          peek.changeCount != _lastSyncedChangeCount;

      if (!needsUpstreamSync) {
        await sendCmdV();
        return VibeIosSmartPasteOutcome.sentDirect;
      }

      final read = await _bridge.readClipboard();
      if (_disposed) return VibeIosSmartPasteOutcome.failed;
      _lastObservedChangeCount = read.changeCount;

      switch (read.status) {
        case VibeIosClipboardReadStatus.ok:
          if (_isDuplicateDigest(read.digest)) {
            _lastSyncedChangeCount = read.changeCount;
            _lastDeniedChangeCount = null;
            await sendCmdV();
            return VibeIosSmartPasteOutcome.sentDirect;
          }
          final jsonPayload = read.toUpstreamJson();
          if (jsonPayload == null) {
            await sendCmdV();
            return VibeIosSmartPasteOutcome.sentDirect;
          }
          if (!_isSessionReady()) {
            // Session entered reconnection while the iOS paste alert was open:
            // retain the already-authorized payload for automatic zero-prompt
            // replay once reconnect completes instead of dropping it on a dead
            // socket or polluting `_lastSyncedChangeCount`.
            _stageUpstreamReplay(read, jsonPayload);
            return VibeIosSmartPasteOutcome.failed;
          }
          try {
            await _sendUpstreamClipboard(jsonPayload);
          } catch (_) {
            return VibeIosSmartPasteOutcome.failed;
          }
          _recordSynced(read, jsonPayload);
          if (_pasteSettleDelay > Duration.zero) {
            await _delay(_pasteSettleDelay);
          }
          if (_disposed) return VibeIosSmartPasteOutcome.failed;
          await sendCmdV();
          return read.format == VibeIosClipboardFormat.png
              ? VibeIosSmartPasteOutcome.syncedPngAndSent
              : VibeIosSmartPasteOutcome.syncedTextAndSent;

        case VibeIosClipboardReadStatus.denied:
          _lastDeniedChangeCount = read.changeCount;
          await sendCmdV();
          return VibeIosSmartPasteOutcome.deniedAndSentExisting;

        case VibeIosClipboardReadStatus.tooLarge:
          _lastTooLargeChangeCount = read.changeCount;
          return read.format == VibeIosClipboardFormat.png
              ? VibeIosSmartPasteOutcome.tooLargePng
              : VibeIosSmartPasteOutcome.tooLargeText;

        case VibeIosClipboardReadStatus.empty:
        case VibeIosClipboardReadStatus.inactive:
        case VibeIosClipboardReadStatus.invalidFormat:
          await sendCmdV();
          return VibeIosSmartPasteOutcome.sentDirect;
      }
    });
  }

  /// Explicit manual action: Action Sheet -> Peripherals ->
  /// "Paste Phone Clipboard to Mac" (`D2`).
  ///
  /// Reads directly (bypassing denial cooldown & digest skip so re-pasting
  /// after local Mac edits always works), uploads, waits `80ms`, then sends `⌘V`.
  Future<VibeIosClipboardSyncOutcome> manualPasteToRemote({
    required Future<void> Function() sendCmdV,
  }) {
    return _runManualUpstream(
      trigger: VibeIosClipboardSyncTrigger.manualPasteAndSend,
      sendCmdV: sendCmdV,
    );
  }

  /// Explicit manual action: Action Sheet -> Peripherals ->
  /// "Sync to Mac Clipboard Only" (`D2`).
  Future<VibeIosClipboardSyncOutcome> manualSyncOnly() {
    return _runManualUpstream(
      trigger: VibeIosClipboardSyncTrigger.manualSyncOnly,
      sendCmdV: null,
    );
  }

  void dispose() {
    _disposed = true;
    _foregroundChangedTimer?.cancel();
    _foregroundChangedTimer = null;
    _pendingDownlink = null;
    _lastSentUpstream = null;
    _pendingUpstreamReplay = null;
  }

  // ---------------------------------------------------------------------------
  // Internal helpers
  // ---------------------------------------------------------------------------

  Future<void> _snapshotBackgroundChangeCount(int snapEpoch) async {
    try {
      final peek = await _bridge.peekClipboard();
      if (_disposed ||
          _isAppForegroundActive ||
          _backgroundSnapshotEpoch != snapEpoch) {
        return;
      }
      if (peek != null) {
        _backgroundedChangeCount = peek.changeCount;
        _lastObservedChangeCount = peek.changeCount;
      }
    } catch (_) {}
  }

  Future<VibeIosClipboardSyncOutcome> _runAutoSync({
    required VibeIosClipboardSyncTrigger trigger,
    VibeIosClipboardPeek? preloadedPeek,
  }) async {
    if (_disposed) {
      return VibeIosClipboardSyncOutcome(
        trigger: trigger,
        kind: VibeIosClipboardSyncOutcomeKind.skippedInactive,
      );
    }
    if (!_isSessionReady()) {
      return VibeIosClipboardSyncOutcome(
        trigger: trigger,
        kind: VibeIosClipboardSyncOutcomeKind.skippedNoSession,
      );
    }
    if (!_canSendUpstream || !_isAutoClipboardSyncEnabled()) {
      return VibeIosClipboardSyncOutcome(
        trigger: trigger,
        kind: VibeIosClipboardSyncOutcomeKind.skippedDisabled,
      );
    }
    if (!_isAppForegroundActive) {
      return VibeIosClipboardSyncOutcome(
        trigger: trigger,
        kind: VibeIosClipboardSyncOutcomeKind.skippedInactive,
      );
    }

    final outcome = await _runSerialized<VibeIosClipboardSyncOutcome>(() async {
      return _performAutoSyncLocked(
        trigger: trigger,
        preloadedPeek: preloadedPeek,
      );
    });

    if (!_disposed) {
      _onAutoSyncOutcome?.call(outcome);
    }
    return outcome;
  }

  /// Auto-sync critical section. Caller MUST already hold [_runSerialized].
  Future<VibeIosClipboardSyncOutcome> _performAutoSyncLocked({
    required VibeIosClipboardSyncTrigger trigger,
    VibeIosClipboardPeek? preloadedPeek,
  }) async {
    if (_disposed || !_isAppForegroundActive) {
      return VibeIosClipboardSyncOutcome(
        trigger: trigger,
        kind: VibeIosClipboardSyncOutcomeKind.skippedInactive,
      );
    }
    if (!_isSessionReady()) {
      return VibeIosClipboardSyncOutcome(
        trigger: trigger,
        kind: VibeIosClipboardSyncOutcomeKind.skippedNoSession,
      );
    }
    if (!_canSendUpstream ||
        (!_isAutoClipboardSyncEnabled() && _pendingUpstreamReplay == null)) {
      return VibeIosClipboardSyncOutcome(
        trigger: trigger,
        kind: VibeIosClipboardSyncOutcomeKind.skippedDisabled,
      );
    }

    final peek = preloadedPeek ?? await _bridge.peekClipboard();
    if (_disposed || !_isAppForegroundActive) {
      return VibeIosClipboardSyncOutcome(
        trigger: trigger,
        kind: VibeIosClipboardSyncOutcomeKind.skippedInactive,
      );
    }
    if (peek == null || !peek.isActive) {
      return VibeIosClipboardSyncOutcome(
        trigger: trigger,
        kind: VibeIosClipboardSyncOutcomeKind.skippedInactive,
      );
    }
    _lastObservedChangeCount = peek.changeCount;

    if (peek.isRemoteWrite ||
        peek.changeCount == _lastRemoteWriteChangeCount) {
      _pendingUpstreamReplay = null;
      return VibeIosClipboardSyncOutcome(
        trigger: trigger,
        kind: VibeIosClipboardSyncOutcomeKind.skippedRemoteWrite,
        changeCount: peek.changeCount,
      );
    }
    if (!peek.hasContent) {
      _pendingUpstreamReplay = null;
      return VibeIosClipboardSyncOutcome(
        trigger: trigger,
        kind: VibeIosClipboardSyncOutcomeKind.skippedEmpty,
        changeCount: peek.changeCount,
      );
    }

    // Replay an already-authorized local clipboard payload that was interrupted
    // by a dead-socket reconnect without prompting iOS paste permission again.
    final replay = _pendingUpstreamReplay;
    if (replay != null) {
      if (peek.changeCount == replay.changeCount) {
        if (!_isSessionReady()) {
          _pendingSessionReadySync = true;
          return VibeIosClipboardSyncOutcome(
            trigger: trigger,
            kind: VibeIosClipboardSyncOutcomeKind.skippedNoSession,
            changeCount: peek.changeCount,
          );
        }
        try {
          await _sendUpstreamClipboard(replay.jsonPayload);
        } catch (_) {
          return VibeIosClipboardSyncOutcome(
            trigger: trigger,
            kind: VibeIosClipboardSyncOutcomeKind.failed,
            changeCount: peek.changeCount,
          );
        }
        _recordSyncedCached(replay);
        return VibeIosClipboardSyncOutcome(
          trigger: trigger,
          kind: replay.format == VibeIosClipboardFormat.png
              ? VibeIosClipboardSyncOutcomeKind.syncedPng
              : VibeIosClipboardSyncOutcomeKind.syncedText,
          changeCount: replay.changeCount,
        );
      }
      _pendingUpstreamReplay = null;
    }

    if (!_isAutoClipboardSyncEnabled()) {
      return VibeIosClipboardSyncOutcome(
        trigger: trigger,
        kind: VibeIosClipboardSyncOutcomeKind.skippedDisabled,
        changeCount: peek.changeCount,
      );
    }
    if (peek.changeCount == _lastSyncedChangeCount) {
      return VibeIosClipboardSyncOutcome(
        trigger: trigger,
        kind: VibeIosClipboardSyncOutcomeKind.skippedUnchanged,
        changeCount: peek.changeCount,
      );
    }
    if (peek.changeCount == _lastDeniedChangeCount) {
      return VibeIosClipboardSyncOutcome(
        trigger: trigger,
        kind: VibeIosClipboardSyncOutcomeKind.skippedDeniedCooldown,
        changeCount: peek.changeCount,
      );
    }
    if (peek.changeCount == _lastTooLargeChangeCount) {
      return VibeIosClipboardSyncOutcome(
        trigger: trigger,
        kind: VibeIosClipboardSyncOutcomeKind.skippedTooLargeCooldown,
        changeCount: peek.changeCount,
      );
    }

    final read = await _bridge.readClipboard();
    if (_disposed) {
      return VibeIosClipboardSyncOutcome(
        trigger: trigger,
        kind: VibeIosClipboardSyncOutcomeKind.skippedInactive,
      );
    }
    _lastObservedChangeCount = read.changeCount;

    switch (read.status) {
      case VibeIosClipboardReadStatus.ok:
        if (_isDuplicateDigest(read.digest)) {
          _lastSyncedChangeCount = read.changeCount;
          _lastDeniedChangeCount = null;
          return VibeIosClipboardSyncOutcome(
            trigger: trigger,
            kind: VibeIosClipboardSyncOutcomeKind.skippedDuplicateDigest,
            changeCount: read.changeCount,
          );
        }
        final jsonPayload = read.toUpstreamJson();
        if (jsonPayload == null) {
          return VibeIosClipboardSyncOutcome(
            trigger: trigger,
            kind: VibeIosClipboardSyncOutcomeKind.failed,
            changeCount: read.changeCount,
          );
        }
        if (!_isSessionReady()) {
          // Transport disconnected / started reconnecting while the iOS paste
          // alert was displayed. Stage the already-read payload for zero-prompt
          // replay once `onSessionReady()` fires instead of writing to a dead
          // socket and polluting `_lastSyncedChangeCount`.
          _stageUpstreamReplay(read, jsonPayload);
          return VibeIosClipboardSyncOutcome(
            trigger: trigger,
            kind: VibeIosClipboardSyncOutcomeKind.skippedNoSession,
            changeCount: read.changeCount,
          );
        }
        try {
          await _sendUpstreamClipboard(jsonPayload);
        } catch (_) {
          return VibeIosClipboardSyncOutcome(
            trigger: trigger,
            kind: VibeIosClipboardSyncOutcomeKind.failed,
            changeCount: read.changeCount,
          );
        }
        _recordSynced(read, jsonPayload);
        return VibeIosClipboardSyncOutcome(
          trigger: trigger,
          kind: read.format == VibeIosClipboardFormat.png
              ? VibeIosClipboardSyncOutcomeKind.syncedPng
              : VibeIosClipboardSyncOutcomeKind.syncedText,
          changeCount: read.changeCount,
        );

      case VibeIosClipboardReadStatus.denied:
        _lastDeniedChangeCount = read.changeCount;
        return VibeIosClipboardSyncOutcome(
          trigger: trigger,
          kind: VibeIosClipboardSyncOutcomeKind.denied,
          changeCount: read.changeCount,
        );

      case VibeIosClipboardReadStatus.tooLarge:
        _lastTooLargeChangeCount = read.changeCount;
        return VibeIosClipboardSyncOutcome(
          trigger: trigger,
          kind: read.format == VibeIosClipboardFormat.png
              ? VibeIosClipboardSyncOutcomeKind.tooLargePng
              : VibeIosClipboardSyncOutcomeKind.tooLargeText,
          changeCount: read.changeCount,
        );

      case VibeIosClipboardReadStatus.empty:
        return VibeIosClipboardSyncOutcome(
          trigger: trigger,
          kind: VibeIosClipboardSyncOutcomeKind.skippedEmpty,
          changeCount: read.changeCount,
        );

      case VibeIosClipboardReadStatus.inactive:
        return VibeIosClipboardSyncOutcome(
          trigger: trigger,
          kind: VibeIosClipboardSyncOutcomeKind.skippedInactive,
          changeCount: read.changeCount,
        );

      case VibeIosClipboardReadStatus.invalidFormat:
        return VibeIosClipboardSyncOutcome(
          trigger: trigger,
          kind: VibeIosClipboardSyncOutcomeKind.failed,
          changeCount: read.changeCount,
        );
    }
  }

  Future<VibeIosClipboardSyncOutcome> _runManualUpstream({
    required VibeIosClipboardSyncTrigger trigger,
    required Future<void> Function()? sendCmdV,
  }) async {
    if (_disposed) {
      return VibeIosClipboardSyncOutcome(
        trigger: trigger,
        kind: VibeIosClipboardSyncOutcomeKind.skippedInactive,
      );
    }
    if (!_isSessionReady()) {
      return VibeIosClipboardSyncOutcome(
        trigger: trigger,
        kind: VibeIosClipboardSyncOutcomeKind.skippedNoSession,
      );
    }
    if (!_canSendUpstream) {
      return VibeIosClipboardSyncOutcome(
        trigger: trigger,
        kind: VibeIosClipboardSyncOutcomeKind.skippedDisabled,
      );
    }

    return _runSerialized<VibeIosClipboardSyncOutcome>(() async {
      if (_disposed) {
        return VibeIosClipboardSyncOutcome(
          trigger: trigger,
          kind: VibeIosClipboardSyncOutcomeKind.skippedInactive,
        );
      }
      if (!_isSessionReady()) {
        return VibeIosClipboardSyncOutcome(
          trigger: trigger,
          kind: VibeIosClipboardSyncOutcomeKind.skippedNoSession,
        );
      }
      if (!_canSendUpstream) {
        return VibeIosClipboardSyncOutcome(
          trigger: trigger,
          kind: VibeIosClipboardSyncOutcomeKind.skippedDisabled,
        );
      }

      final read = await _bridge.readClipboard();
      if (_disposed) {
        return VibeIosClipboardSyncOutcome(
          trigger: trigger,
          kind: VibeIosClipboardSyncOutcomeKind.skippedInactive,
        );
      }
      _lastObservedChangeCount = read.changeCount;

      switch (read.status) {
        case VibeIosClipboardReadStatus.ok:
          final jsonPayload = read.toUpstreamJson();
          if (jsonPayload == null) {
            return VibeIosClipboardSyncOutcome(
              trigger: trigger,
              kind: VibeIosClipboardSyncOutcomeKind.failed,
              changeCount: read.changeCount,
            );
          }
          if (!_isSessionReady()) {
            _stageUpstreamReplay(read, jsonPayload);
            return VibeIosClipboardSyncOutcome(
              trigger: trigger,
              kind: VibeIosClipboardSyncOutcomeKind.skippedNoSession,
              changeCount: read.changeCount,
            );
          }
          try {
            await _sendUpstreamClipboard(jsonPayload);
          } catch (_) {
            return VibeIosClipboardSyncOutcome(
              trigger: trigger,
              kind: VibeIosClipboardSyncOutcomeKind.failed,
              changeCount: read.changeCount,
            );
          }
          _recordSynced(read, jsonPayload);
          if (sendCmdV != null) {
            if (_pasteSettleDelay > Duration.zero) {
              await _delay(_pasteSettleDelay);
            }
            if (_disposed) {
              return VibeIosClipboardSyncOutcome(
                trigger: trigger,
                kind: VibeIosClipboardSyncOutcomeKind.skippedInactive,
                changeCount: read.changeCount,
              );
            }
            try {
              await sendCmdV();
            } catch (_) {
              return VibeIosClipboardSyncOutcome(
                trigger: trigger,
                kind: VibeIosClipboardSyncOutcomeKind.failed,
                changeCount: read.changeCount,
              );
            }
          }
          return VibeIosClipboardSyncOutcome(
            trigger: trigger,
            kind: read.format == VibeIosClipboardFormat.png
                ? VibeIosClipboardSyncOutcomeKind.syncedPng
                : VibeIosClipboardSyncOutcomeKind.syncedText,
            changeCount: read.changeCount,
          );

        case VibeIosClipboardReadStatus.denied:
          _lastDeniedChangeCount = read.changeCount;
          return VibeIosClipboardSyncOutcome(
            trigger: trigger,
            kind: VibeIosClipboardSyncOutcomeKind.denied,
            changeCount: read.changeCount,
          );

        case VibeIosClipboardReadStatus.tooLarge:
          _lastTooLargeChangeCount = read.changeCount;
          return VibeIosClipboardSyncOutcome(
            trigger: trigger,
            kind: read.format == VibeIosClipboardFormat.png
                ? VibeIosClipboardSyncOutcomeKind.tooLargePng
                : VibeIosClipboardSyncOutcomeKind.tooLargeText,
            changeCount: read.changeCount,
          );

        case VibeIosClipboardReadStatus.empty:
          return VibeIosClipboardSyncOutcome(
            trigger: trigger,
            kind: VibeIosClipboardSyncOutcomeKind.empty,
            changeCount: read.changeCount,
          );

        case VibeIosClipboardReadStatus.inactive:
          return VibeIosClipboardSyncOutcome(
            trigger: trigger,
            kind: VibeIosClipboardSyncOutcomeKind.skippedInactive,
            changeCount: read.changeCount,
          );

        case VibeIosClipboardReadStatus.invalidFormat:
          return VibeIosClipboardSyncOutcome(
            trigger: trigger,
            kind: VibeIosClipboardSyncOutcomeKind.failed,
            changeCount: read.changeCount,
          );
      }
    });
  }

  /// Flushes staged background downlink. Caller MUST already hold [_runSerialized].
  Future<VibeIosDownlinkOutcome> _flushPendingDownlinkLocked() async {
    final staged = _pendingDownlink;
    if (staged == null) {
      return VibeIosDownlinkOutcome.ignoredInvalid;
    }
    if (!_canReceiveDownlink) {
      _pendingDownlink = null;
      return VibeIosDownlinkOutcome.ignoredDisabled;
    }
    _pendingDownlink = null;
    return _writeDownlinkNowLocked(staged);
  }

  /// Writes remote payload locally. Caller MUST already hold [_runSerialized].
  Future<VibeIosDownlinkOutcome> _writeDownlinkNowLocked(
    VibeIosDownlinkClipboardPayload payload,
  ) async {
    final res = await _bridge.writeClipboard(payload);
    if (_disposed) return VibeIosDownlinkOutcome.ignoredDisabled;

    if (res.ok) {
      if (res.changeCount != null) {
        _lastRemoteWriteChangeCount = res.changeCount;
        _lastSyncedChangeCount = res.changeCount;
        _lastObservedChangeCount = res.changeCount;
      }
      if (res.digest != null) {
        _lastRemoteWriteDigest = res.digest;
        _lastSyncedDigest = res.digest;
      }
      _lastDeniedChangeCount = null;
      _lastTooLargeChangeCount = null;
      _lastSentUpstream = null;
      _pendingUpstreamReplay = null;
      return payload.format == VibeIosClipboardFormat.png
          ? VibeIosDownlinkOutcome.writtenPng
          : VibeIosDownlinkOutcome.writtenText;
    }

    if (res.reason == 'inactive') {
      _pendingDownlink = payload;
      return VibeIosDownlinkOutcome.deferredBackground;
    }

    return VibeIosDownlinkOutcome.failed;
  }

  bool _isDuplicateDigest(String? digest) {
    if (digest == null || digest.isEmpty) return false;
    return digest == _lastSyncedDigest || digest == _lastRemoteWriteDigest;
  }

  void _stageUpstreamReplay(
    VibeIosClipboardReadResult read,
    String jsonPayload,
  ) {
    final format = read.format;
    if (format == null) return;
    _pendingUpstreamReplay = _VibeIosCachedUpstream(
      changeCount: read.changeCount,
      format: format,
      jsonPayload: jsonPayload,
      digest: read.digest,
      capturedAt: _now(),
    );
    _pendingSessionReadySync = true;
    // D5: Freshly-read local content supersedes any older staged remote downlink.
    _pendingDownlink = null;
  }

  void _recordSynced(VibeIosClipboardReadResult read, String jsonPayload) {
    final format = read.format ?? VibeIosClipboardFormat.text;
    _recordSyncedCached(
      _VibeIosCachedUpstream(
        changeCount: read.changeCount,
        format: format,
        jsonPayload: jsonPayload,
        digest: read.digest,
        capturedAt: _now(),
      ),
    );
  }

  void _recordSyncedCached(_VibeIosCachedUpstream sent) {
    _lastSyncedChangeCount = sent.changeCount;
    if (sent.digest != null && sent.digest!.isNotEmpty) {
      _lastSyncedDigest = sent.digest;
    }
    _lastSentUpstream = _VibeIosCachedUpstream(
      changeCount: sent.changeCount,
      format: sent.format,
      jsonPayload: sent.jsonPayload,
      digest: sent.digest,
      capturedAt: _now(),
    );
    _pendingUpstreamReplay = null;
    _lastDeniedChangeCount = null;
    _lastTooLargeChangeCount = null;
    // Once local iOS clipboard has been pushed upstream as the latest shared
    // truth, any older staged remote downlink is superseded and must never
    // revive on a later paused -> resumed cycle.
    _pendingDownlink = null;
  }

  /// Strict FIFO asynchronous mutex: captures the previous tail synchronously
  /// and installs a fresh gate before awaiting so at most one critical section
  /// ever runs at a time and `_serialQueueDepth` can never be prematurely
  /// cleared by an earlier completer.
  Future<T> _runSerialized<T>(Future<T> Function() action) async {
    final prev = _serialTail;
    final gate = Completer<void>();
    _serialTail = gate.future;
    _serialQueueDepth++;
    try {
      await prev;
      return await action();
    } finally {
      _serialQueueDepth--;
      if (!gate.isCompleted) {
        gate.complete();
      }
    }
  }
}

int? _parseInt(dynamic raw) {
  if (raw is int) return raw;
  if (raw is num) return raw.toInt();
  if (raw is String) return int.tryParse(raw.trim());
  return null;
}

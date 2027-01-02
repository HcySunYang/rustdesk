import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/vibe_mobile_host_channel.dart';
import 'package:flutter_hbb/common.dart'
    show isAndroid, isIOS, mainGetLocalBoolOptionSync;
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/consts.dart' show kOptionEnablePortForwardMux;
import 'package:flutter_hbb/generated_bridge.dart'
    show EventToUI, EventToUI_Event;
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:uuid/uuid.dart';

/// Preset web / API development ports shown in Figma M05 Card 1.
@immutable
class VibePortForwardPreset {
  const VibePortForwardPreset({
    required this.port,
    required this.title,
    required this.tag,
  });

  final int port;
  final String title;
  final String tag;

  String localizedTitle(VibeStrings l10n) => switch (port) {
        3000 => l10n.pfPresetNextJsTitle,
        5173 => l10n.pfPresetViteTitle,
        8080 => l10n.pfPresetApiTitle,
        _ => title,
      };

  String localizedTag(VibeStrings l10n) => switch (port) {
        3000 => l10n.pfPresetNextJsTag,
        5173 => l10n.pfPresetViteTag,
        8080 => l10n.pfPresetApiTag,
        _ => tag,
      };
}

const List<VibePortForwardPreset> kVibePortForwardPresets = [
  VibePortForwardPreset(
    port: 3000,
    title: 'Next.js Web App',
    tag: 'Frontend',
  ),
  VibePortForwardPreset(
    port: 5173,
    title: 'Vite HMR DevServer',
    tag: 'HMR',
  ),
  VibePortForwardPreset(
    port: 8080,
    title: 'Local API / Gateway',
    tag: 'API',
  ),
];

bool _isLoopbackRemoteHost(String host) {
  final normalized = host.trim().toLowerCase();
  return normalized.isEmpty ||
      normalized == 'localhost' ||
      normalized == '127.0.0.1';
}

/// One TCP port forwarding mapping (`localPort` -> `remoteHost:remotePort`).
@immutable
class VibePortForwardEntry {
  const VibePortForwardEntry({
    required this.localPort,
    required this.remoteHost,
    required this.remotePort,
  });

  final int localPort;
  final String remoteHost;
  final int remotePort;

  String get normalizedRemoteHost =>
      remoteHost.trim().isEmpty ? 'localhost' : remoteHost.trim();

  bool matchesPreset(int presetPort) =>
      localPort == presetPort &&
      remotePort == presetPort &&
      _isLoopbackRemoteHost(remoteHost);

  bool get isPreset =>
      kVibePortForwardPresets.any((preset) => matchesPreset(preset.port));

  Uri get browserUrl => Uri.parse('http://127.0.0.1:$localPort');

  static VibePortForwardEntry? fromPeerConfigItem(dynamic raw) {
    if (raw is! List || raw.length < 3) return null;
    final local = raw[0] is int ? raw[0] as int : int.tryParse('${raw[0]}');
    final host = raw[1]?.toString().trim() ?? 'localhost';
    final remote = raw[2] is int ? raw[2] as int : int.tryParse('${raw[2]}');
    if (local == null || remote == null) return null;
    if (local < 1 || local > 65535 || remote < 1 || remote > 65535) {
      return null;
    }
    return VibePortForwardEntry(
      localPort: local,
      remoteHost: host.isEmpty ? 'localhost' : host,
      remotePort: remote,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is VibePortForwardEntry &&
        other.localPort == localPort &&
        other.normalizedRemoteHost == normalizedRemoteHost &&
        other.remotePort == remotePort;
  }

  @override
  int get hashCode =>
      Object.hash(localPort, normalizedRemoteHost, remotePort);

  @override
  String toString() =>
      'VibePortForwardEntry($localPort -> $normalizedRemoteHost:$remotePort)';
}

/// Structured error codes for port forwarding validation and tunnel operations.
enum VibePortForwardErrorKind {
  emptyInput,
  invalidPortRange,
  invalidPairFormat,
  invalidTriplePortRange,
  invalidRemoteHost,
  invalidFormat,
  tunnelStreamError,
  tunnelStartFailed,
  passwordRequired,
  localPortOccupiedByCustom,
  enablePortFailed,
  disablePortFailed,
  togglePortFailed,
  duplicateLocalPort,
  addPortFailed,
  addPortSimpleFailed,
  removePortFailed,
  removePortSimpleFailed,
  invalidPortNumber,
  openBrowserFailed,
  openBrowserFailedDetail,
  raw,
}

/// Immutable, dynamically localizable port-forwarding error (RC-4).
@immutable
class VibePortForwardError {
  const VibePortForwardError(
    this.kind, {
    this.port,
    this.uri,
    this.detail,
  });

  final VibePortForwardErrorKind kind;
  final int? port;
  final String? uri;
  final String? detail;

  String localize([VibeStrings? l10n]) {
    final s = l10n ?? VibeL10n.current;
    return switch (kind) {
      VibePortForwardErrorKind.emptyInput => s.pfErrEmptyInput,
      VibePortForwardErrorKind.invalidPortRange => s.pfErrInvalidPortRange,
      VibePortForwardErrorKind.invalidPairFormat => s.pfErrInvalidPairFormat,
      VibePortForwardErrorKind.invalidTriplePortRange =>
        s.pfErrInvalidTriplePortRange,
      VibePortForwardErrorKind.invalidRemoteHost => s.pfErrInvalidRemoteHost,
      VibePortForwardErrorKind.invalidFormat => s.pfErrInvalidFormat,
      VibePortForwardErrorKind.tunnelStreamError =>
        s.pfErrTunnelStream(detail ?? ''),
      VibePortForwardErrorKind.tunnelStartFailed =>
        s.pfErrTunnelStartFailed(detail ?? ''),
      VibePortForwardErrorKind.passwordRequired => s.pfErrPasswordRequired,
      VibePortForwardErrorKind.localPortOccupiedByCustom =>
        s.pfErrLocalPortOccupiedByCustom(port ?? 0),
      VibePortForwardErrorKind.enablePortFailed =>
        s.pfErrEnablePortFailed(port ?? 0, detail ?? ''),
      VibePortForwardErrorKind.disablePortFailed =>
        s.pfErrDisablePortFailed(port ?? 0, detail ?? ''),
      VibePortForwardErrorKind.togglePortFailed =>
        s.pfErrTogglePortFailed(port ?? 0, detail ?? ''),
      VibePortForwardErrorKind.duplicateLocalPort =>
        s.pfErrDuplicateLocalPort(port ?? 0),
      VibePortForwardErrorKind.addPortFailed =>
        s.pfErrAddPortFailed(port ?? 0, detail ?? ''),
      VibePortForwardErrorKind.addPortSimpleFailed =>
        s.pfErrAddPortSimpleFailed(port ?? 0, detail ?? ''),
      VibePortForwardErrorKind.removePortFailed =>
        s.pfErrRemovePortFailed(port ?? 0, detail ?? ''),
      VibePortForwardErrorKind.removePortSimpleFailed =>
        s.pfErrRemovePortSimpleFailed(port ?? 0, detail ?? ''),
      VibePortForwardErrorKind.invalidPortNumber =>
        s.pfErrInvalidPortNumber(port ?? 0),
      VibePortForwardErrorKind.openBrowserFailed =>
        s.pfErrOpenBrowserFailed(uri ?? ''),
      VibePortForwardErrorKind.openBrowserFailedDetail =>
        s.pfErrOpenBrowserFailedDetail(uri ?? '', detail ?? ''),
      VibePortForwardErrorKind.raw => detail ?? '',
    };
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is VibePortForwardError &&
          other.kind == kind &&
          other.port == port &&
          other.uri == uri &&
          other.detail == detail);

  @override
  int get hashCode => Object.hash(kind, port, uri, detail);
}

/// Structured result of [parseVibeCustomPortInput].
@immutable
class VibeCustomPortParseResult {
  const VibeCustomPortParseResult._({this.entry, this.errorState});

  const VibeCustomPortParseResult.ok(VibePortForwardEntry entry)
      : this._(entry: entry);

  const VibeCustomPortParseResult.err(VibePortForwardError errorState)
      : this._(errorState: errorState);

  final VibePortForwardEntry? entry;
  final VibePortForwardError? errorState;

  String? get error => errorState?.localize(VibeL10n.current);

  String? localizedError([VibeStrings? l10n]) => errorState?.localize(l10n);

  bool get isOk => entry != null && errorState == null;
}

int? _parseStrictPort(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty || !RegExp(r'^\d+$').hasMatch(trimmed)) {
    return null;
  }
  final parsed = int.tryParse(trimmed);
  if (parsed == null || parsed < 1 || parsed > 65535) {
    return null;
  }
  return parsed;
}

/// Parses custom port forward input:
/// - `"4000"` -> local 4000, host `'localhost'`, remote 4000
/// - `"3001:3000"` -> local 3001, host `'localhost'`, remote 3000
/// - `"3001:127.0.0.1:3000"` -> local 3001, host `'127.0.0.1'`, remote 3000
VibeCustomPortParseResult parseVibeCustomPortInput(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    return const VibeCustomPortParseResult.err(
      VibePortForwardError(VibePortForwardErrorKind.emptyInput),
    );
  }
  final parts = trimmed.split(':');
  if (parts.length == 1) {
    final port = _parseStrictPort(parts[0]);
    if (port == null) {
      return const VibeCustomPortParseResult.err(
        VibePortForwardError(VibePortForwardErrorKind.invalidPortRange),
      );
    }
    return VibeCustomPortParseResult.ok(
      VibePortForwardEntry(
        localPort: port,
        remoteHost: 'localhost',
        remotePort: port,
      ),
    );
  }
  if (parts.length == 2) {
    final local = _parseStrictPort(parts[0]);
    final remote = _parseStrictPort(parts[1]);
    if (local == null || remote == null) {
      return const VibeCustomPortParseResult.err(
        VibePortForwardError(VibePortForwardErrorKind.invalidPairFormat),
      );
    }
    return VibeCustomPortParseResult.ok(
      VibePortForwardEntry(
        localPort: local,
        remoteHost: 'localhost',
        remotePort: remote,
      ),
    );
  }
  if (parts.length == 3) {
    final local = _parseStrictPort(parts[0]);
    final host = parts[1].trim();
    final remote = _parseStrictPort(parts[2]);
    if (local == null || remote == null) {
      return const VibeCustomPortParseResult.err(
        VibePortForwardError(VibePortForwardErrorKind.invalidTriplePortRange),
      );
    }
    if (host.isEmpty || host.contains(RegExp(r'\s'))) {
      return const VibeCustomPortParseResult.err(
        VibePortForwardError(VibePortForwardErrorKind.invalidRemoteHost),
      );
    }
    return VibeCustomPortParseResult.ok(
      VibePortForwardEntry(
        localPort: local,
        remoteHost: host,
        remotePort: remote,
      ),
    );
  }
  return const VibeCustomPortParseResult.err(
    VibePortForwardError(VibePortForwardErrorKind.invalidFormat),
  );
}

/// Strict allowlist check for mobile in-app browser preview URLs
/// (`docs/viberemote/ios/spec.md` §3.1, `docs/viberemote/android/spec.md` §3.3):
/// - `http://127.0.0.1:<1..65535>(/.*)?` (loopback forwarded port only)
/// - `https://<host>(:<1..65535>)?(/.*)?`
/// Rejects embedded credentials (`user:pass@`), non-loopback plain HTTP,
/// missing/invalid loopback ports, and all other schemes (`javascript:`,
/// `file:`, `data:`, `ftp:`, etc.).
bool isVibeIosSafariUrlAllowed(Uri uri) {
  final scheme = uri.scheme.toLowerCase();
  if (uri.userInfo.isNotEmpty) return false;
  if (uri.hasPort && (uri.port < 1 || uri.port > 65535)) return false;

  final host = uri.host.toLowerCase();
  if (host.isEmpty || host.contains(RegExp(r'\s'))) return false;

  if (scheme == 'http') {
    return host == '127.0.0.1' &&
        uri.hasPort &&
        uri.port >= 1 &&
        uri.port <= 65535;
  }
  if (scheme == 'https') {
    return true;
  }
  return false;
}

/// Parses and validates [raw] against [isVibeIosSafariUrlAllowed], returning
/// `null` if rejected.
Uri? parseAllowedVibeIosSafariUri(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  final uri = Uri.tryParse(trimmed);
  if (uri == null || !isVibeIosSafariUrlAllowed(uri)) return null;
  return uri;
}

/// Launches an allowlisted [uri] in the platform in-app browser via
/// [VibeMobileHostChannel] (`SFSafariViewController` on iOS, allowlisted browser
/// / Custom Tabs on Android) so loopback port-forwarding tunnels stay alive.
Future<bool> launchVibeIosInAppSafari(
  Uri uri, {
  MethodChannel? channel,
}) async {
  if (!isVibeIosSafariUrlAllowed(uri)) return false;
  return VibeMobileHostChannel.openInAppBrowser(uri, channel: channel);
}

enum VibePortForwardStreamEventType { closed, msgbox }

/// Isolated stream event consumed locally by [VibePortForwardTunnelController].
@immutable
class VibePortForwardStreamEvent {
  const VibePortForwardStreamEvent.closed()
      : eventType = VibePortForwardStreamEventType.closed,
        msgType = '',
        title = '',
        text = '';

  const VibePortForwardStreamEvent.msgbox({
    required this.msgType,
    required this.title,
    required this.text,
  }) : eventType = VibePortForwardStreamEventType.msgbox;

  final VibePortForwardStreamEventType eventType;
  final String msgType;
  final String title;
  final String text;
}

/// Parses a raw `EventToUI_Event.field0` string emitted by Rust into an
/// isolated [VibePortForwardStreamEvent], or `null` if irrelevant.
VibePortForwardStreamEvent? parseVibePortForwardRawEvent(String raw) {
  if (raw == 'close') {
    return const VibePortForwardStreamEvent.closed();
  }
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map) return null;
    if (decoded['name'] == 'msgbox') {
      return VibePortForwardStreamEvent.msgbox(
        msgType: decoded['type']?.toString() ?? '',
        title: decoded['title']?.toString() ?? '',
        text: decoded['text']?.toString() ?? '',
      );
    }
  } catch (_) {
    return null;
  }
  return null;
}

/// Abstract bridge for isolated port-forward session lifecycle management.
///
/// Implementations MUST NOT reuse the main desktop `FFI` class, global
/// `dialogManager`, `platformFFI.setEventCallback`, or shared desktop states.
abstract class VibePortForwardSessionAdapter {
  List<VibePortForwardEntry> loadSavedEntries(String peerId);

  bool isMuxEnabled();

  Future<Stream<VibePortForwardStreamEvent>> startIsolatedTunnelSession({
    required UuidValue sessionId,
    required String peerId,
    required bool forceRelay,
    required String password,
    required bool isSharedPassword,
    required String? connToken,
    required String loginMethod,
    VibePortForwardEntry? initialEntry,
  });

  Future<void> addPortForward({
    required UuidValue sessionId,
    required int localPort,
    required String remoteHost,
    required int remotePort,
  });

  Future<void> removePortForward({
    required UuidValue sessionId,
    required int localPort,
  });

  /// Deletes a persisted rule from `PeerConfig.port_forwards` when no
  /// isolated tunnel session is running (never starts `sessionStart`).
  Future<void> removeSavedPortForward({
    required String peerId,
    required int localPort,
  });

  Future<void> closeSession({required UuidValue sessionId});
}

/// Native FFI implementation backed directly by `bind.sessionAddSync` /
/// `bind.sessionStart` on an isolated [SessionID] (`isPortForward: true`).
class NativeVibePortForwardSessionAdapter
    implements VibePortForwardSessionAdapter {
  const NativeVibePortForwardSessionAdapter();

  @override
  List<VibePortForwardEntry> loadSavedEntries(String peerId) {
    try {
      final rawPeer = bind.mainGetPeerSync(id: peerId);
      if (rawPeer.trim().isEmpty) return const [];
      final decoded = jsonDecode(rawPeer);
      if (decoded is! Map) return const [];
      final rawList = decoded['port_forwards'];
      if (rawList is! List) return const [];
      final entries = <VibePortForwardEntry>[];
      for (final item in rawList) {
        final parsed = VibePortForwardEntry.fromPeerConfigItem(item);
        if (parsed != null) {
          entries.add(parsed);
        }
      }
      return entries;
    } catch (e) {
      debugPrint('Failed to load saved port_forwards for $peerId: $e');
      return const [];
    }
  }

  @override
  bool isMuxEnabled() {
    try {
      return mainGetLocalBoolOptionSync(kOptionEnablePortForwardMux);
    } catch (_) {
      return false;
    }
  }

  @override
  Future<Stream<VibePortForwardStreamEvent>> startIsolatedTunnelSession({
    required UuidValue sessionId,
    required String peerId,
    required bool forceRelay,
    required String password,
    required bool isSharedPassword,
    required String? connToken,
    required String loginMethod,
    VibePortForwardEntry? initialEntry,
  }) async {
    final addRes = bind.sessionAddSync(
      sessionId: sessionId,
      id: peerId,
      isFileTransfer: false,
      isViewCamera: false,
      isPortForward: true,
      isRdp: false,
      isTerminal: false,
      switchUuid: '',
      forceRelay: forceRelay,
      password: password,
      isSharedPassword: isSharedPassword,
      connToken: connToken,
      loginMethod: loginMethod,
    );
    if (addRes.isNotEmpty) {
      throw StateError(addRes);
    }
    try {
      // Persist initialEntry BEFORE sessionStart so a brand-new io_loop reads
      // it once on startup without a post-sessionStart addPortForward race.
      if (initialEntry != null) {
        await bind.sessionAddPortForward(
          sessionId: sessionId,
          localPort: initialEntry.localPort,
          remoteHost: initialEntry.normalizedRemoteHost,
          remotePort: initialEntry.remotePort,
        );
      }
      final Stream<EventToUI> rawStream =
          bind.sessionStart(sessionId: sessionId, id: peerId);
      final controller = StreamController<VibePortForwardStreamEvent>();
      late final StreamSubscription<EventToUI> sub;
      sub = rawStream.listen(
        (message) {
          if (controller.isClosed) return;
          if (message is EventToUI_Event) {
            final parsed = parseVibePortForwardRawEvent(message.field0);
            if (parsed != null) {
              controller.add(parsed);
            }
          }
        },
        onError: (Object err, StackTrace st) {
          if (!controller.isClosed) {
            controller.addError(err, st);
          }
        },
        onDone: () {
          if (!controller.isClosed) {
            controller.close();
          }
        },
      );
      controller.onCancel = () => sub.cancel();
      return controller.stream;
    } catch (_) {
      await closeSession(sessionId: sessionId);
      rethrow;
    }
  }

  @override
  Future<void> addPortForward({
    required UuidValue sessionId,
    required int localPort,
    required String remoteHost,
    required int remotePort,
  }) {
    return bind.sessionAddPortForward(
      sessionId: sessionId,
      localPort: localPort,
      remoteHost: remoteHost,
      remotePort: remotePort,
    );
  }

  @override
  Future<void> removePortForward({
    required UuidValue sessionId,
    required int localPort,
  }) {
    return bind.sessionRemovePortForward(
      sessionId: sessionId,
      localPort: localPort,
    );
  }

  @override
  Future<void> removeSavedPortForward({
    required String peerId,
    required int localPort,
  }) async {
    final tempSid = const Uuid().v4obj();
    final addRes = bind.sessionAddSync(
      sessionId: tempSid,
      id: peerId,
      isFileTransfer: false,
      isViewCamera: false,
      isPortForward: true,
      isRdp: false,
      isTerminal: false,
      switchUuid: '',
      forceRelay: false,
      password: '',
      isSharedPassword: false,
      connToken: null,
      loginMethod: '',
    );
    if (addRes.isNotEmpty) {
      throw StateError(addRes);
    }
    try {
      await bind.sessionRemovePortForward(
        sessionId: tempSid,
        localPort: localPort,
      );
    } finally {
      await closeSession(sessionId: tempSid);
    }
  }

  @override
  Future<void> closeSession({required UuidValue sessionId}) async {
    try {
      await bind.sessionClose(sessionId: sessionId);
    } catch (e) {
      debugPrint('Failed to close isolated port-forward session: $e');
    }
  }
}

/// Resolves the default URL launcher for [VibePortForwardTunnelController].
///
/// Both iOS and Android route through `launchVibeIosInAppSafari` (which enforces
/// `isVibeIosSafariUrlAllowed` and delegates to `VibeMobileHostChannel.openInAppBrowser`).
@visibleForTesting
Future<bool> Function(Uri url) resolveDefaultVibePortForwardUrlLauncher({
  bool? isIosOverride,
  bool? isAndroidOverride,
  MethodChannel? channel,
}) {
  final useMobileInAppBrowser =
      (isIosOverride ?? isIOS) || (isAndroidOverride ?? isAndroid);
  if (useMobileInAppBrowser) {
    return (uri) => launchVibeIosInAppSafari(uri, channel: channel);
  }
  return (uri) => launchUrl(uri, mode: LaunchMode.externalApplication);
}

/// Strictly isolated port-forwarding tunnel controller scoped to a single
/// remote desktop page.
///
/// Errors or closures on the dedicated port-forward [SessionID] are surfaced
/// locally via [lastError] and NEVER close or affect the main desktop session.
class VibePortForwardTunnelController extends ChangeNotifier {
  VibePortForwardTunnelController({
    required this.peerId,
    this.forceRelay = false,
    this.password = '',
    this.isSharedPassword = false,
    this.connTokenProvider,
    this.loginMethodProvider,
    this.loginMethod = '',
    VibePortForwardSessionAdapter? adapter,
    Future<bool> Function(Uri url)? urlLauncher,
    UuidValue Function()? sessionIdFactory,
  })  : _adapter = adapter ?? const NativeVibePortForwardSessionAdapter(),
        _urlLauncher =
            urlLauncher ?? resolveDefaultVibePortForwardUrlLauncher(),
        _sessionIdFactory = sessionIdFactory ?? (() => const Uuid().v4obj());

  final String peerId;
  final bool forceRelay;
  final String password;
  final bool isSharedPassword;
  final String? Function()? connTokenProvider;
  final String Function()? loginMethodProvider;
  final String loginMethod;

  final VibePortForwardSessionAdapter _adapter;
  final Future<bool> Function(Uri url) _urlLauncher;
  final UuidValue Function() _sessionIdFactory;

  List<VibePortForwardEntry> _entries = const [];
  bool _isTunnelRunning = false;
  bool _isBusy = false;
  VibePortForwardError? _lastErrorState;
  bool _muxEnabled = false;
  bool _disposed = false;

  UuidValue? _tunnelSessionId;
  StreamSubscription<VibePortForwardStreamEvent>? _streamSub;

  List<VibePortForwardEntry> get entries => List.unmodifiable(_entries);

  /// Only counts listeners that are actually running inside the active
  /// isolated tunnel session (never claims persisted entries are active before
  /// the tunnel session has started).
  int get activeCount => _isTunnelRunning ? _entries.length : 0;

  int get savedCount => _entries.length;

  bool get isTunnelRunning => _isTunnelRunning;

  bool get isBusy => _isBusy;

  VibePortForwardError? get lastErrorState => _lastErrorState;

  String? get lastError => _lastErrorState?.localize(VibeL10n.current);

  String? localizedLastError([VibeStrings? l10n]) =>
      _lastErrorState?.localize(l10n);

  bool get muxEnabled => _muxEnabled;

  bool get isDisposed => _disposed;

  bool isPresetActive(int port) =>
      _isTunnelRunning && _entries.any((e) => e.matchesPreset(port));

  bool isPresetSaved(int port) => _entries.any((e) => e.matchesPreset(port));

  List<VibePortForwardEntry> get customEntries =>
      _entries.where((e) => !e.isPreset).toList(growable: false);

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  /// Loads persisted `port_forwards` from peer config without starting any
  /// network listener.
  void loadSaved() {
    if (_disposed) return;
    _entries = List<VibePortForwardEntry>.unmodifiable(
      _adapter.loadSavedEntries(peerId),
    );
    _muxEnabled = _adapter.isMuxEnabled();
    _safeNotify();
  }

  /// Starts the isolated port-forward session if not already running.
  ///
  /// When [initialEntry] is supplied during cold start, it is persisted before
  /// `sessionStart` so Rust's `io_loop` opens the listener once without racing
  /// a separate post-start `addPortForward` call.
  ///
  /// Note: in Rust `src/ui_session_interface.rs`, starting a port-forward
  /// session automatically begins listening on all persisted `port_forwards`
  /// for [peerId]; [entries] is reloaded so the UI accurately reflects all
  /// actively listening ports.
  Future<bool> ensureTunnelStarted({VibePortForwardEntry? initialEntry}) async {
    if (_disposed) return false;
    if (_isTunnelRunning && _tunnelSessionId != null) return true;

    final sid = _sessionIdFactory();
    final resolvedToken = connTokenProvider?.call();
    final resolvedLoginMethod = () {
      final dynamicMethod = loginMethodProvider?.call();
      if (dynamicMethod != null && dynamicMethod.isNotEmpty) {
        return dynamicMethod;
      }
      return loginMethod;
    }();

    try {
      final stream = await _adapter.startIsolatedTunnelSession(
        sessionId: sid,
        peerId: peerId,
        forceRelay: forceRelay,
        password: password,
        isSharedPassword: isSharedPassword,
        connToken: resolvedToken,
        loginMethod: resolvedLoginMethod,
        initialEntry: initialEntry,
      );
      if (_disposed) {
        unawaited(stream.listen((_) {}, onError: (_) {}).cancel());
        unawaited(_adapter.closeSession(sessionId: sid));
        return false;
      }
      _tunnelSessionId = sid;
      _isTunnelRunning = true;
      _muxEnabled = _adapter.isMuxEnabled();
      _streamSub = stream.listen(
        (event) => _handleIsolatedEvent(sid, event),
        onError: (Object err) {
          if (_disposed || _tunnelSessionId != sid) return;
          _lastErrorState = VibePortForwardError(
            VibePortForwardErrorKind.tunnelStreamError,
            detail: '$err',
          );
          _resetTunnelStateOnly();
          _safeNotify();
        },
        onDone: () {
          if (_disposed || _tunnelSessionId != sid) return;
          _resetTunnelStateOnly();
          _safeNotify();
        },
      );
      _entries = List<VibePortForwardEntry>.unmodifiable(
        _adapter.loadSavedEntries(peerId),
      );
      _safeNotify();
      return true;
    } catch (e) {
      if (_disposed) return false;
      _tunnelSessionId = null;
      _isTunnelRunning = false;
      _lastErrorState = VibePortForwardError(
        VibePortForwardErrorKind.tunnelStartFailed,
        detail: '$e',
      );
      _safeNotify();
      return false;
    }
  }

  void _resetTunnelStateOnly() {
    _tunnelSessionId = null;
    _isTunnelRunning = false;
    final sub = _streamSub;
    _streamSub = null;
    if (sub != null) {
      unawaited(sub.cancel());
    }
  }

  void _handleIsolatedEvent(
    UuidValue sid,
    VibePortForwardStreamEvent event,
  ) {
    if (_disposed || _tunnelSessionId != sid) return;
    switch (event.eventType) {
      case VibePortForwardStreamEventType.closed:
        _resetTunnelStateOnly();
        _safeNotify();
        return;
      case VibePortForwardStreamEventType.msgbox:
        final type = event.msgType.trim().toLowerCase();
        if (type == 'input-password' || type == 're-input-password') {
          _lastErrorState = const VibePortForwardError(
            VibePortForwardErrorKind.passwordRequired,
          );
          _stopTunnelLocally(sid);
          _safeNotify();
          return;
        }
        final msg = event.text.trim().isNotEmpty
            ? event.text.trim()
            : event.title.trim();
        if (msg.isNotEmpty) {
          _lastErrorState = VibePortForwardError(
            VibePortForwardErrorKind.raw,
            detail: msg,
          );
          _safeNotify();
        }
        return;
    }
  }

  void _stopTunnelLocally(UuidValue sid) {
    if (_tunnelSessionId == sid) {
      _resetTunnelStateOnly();
    }
    unawaited(_adapter.closeSession(sessionId: sid));
  }

  /// Activates all already-persisted rules by starting the isolated tunnel.
  Future<bool> activateSaved() async {
    if (_disposed || _isBusy) return false;
    _isBusy = true;
    _lastErrorState = null;
    _safeNotify();
    try {
      return await ensureTunnelStarted();
    } finally {
      _isBusy = false;
      _safeNotify();
    }
  }

  /// Toggles one preset port (`3000`, `5173`, `8080`) on or off.
  Future<bool> togglePreset(int port, bool enabled) async {
    if (_disposed || _isBusy) return false;
    _isBusy = true;
    _lastErrorState = null;
    _safeNotify();
    try {
      if (enabled) {
        final currentEntries = _adapter.loadSavedEntries(peerId);
        _entries = List<VibePortForwardEntry>.unmodifiable(currentEntries);
        if (currentEntries.any(
          (e) => e.localPort == port && !e.matchesPreset(port),
        )) {
          _lastErrorState = VibePortForwardError(
            VibePortForwardErrorKind.localPortOccupiedByCustom,
            port: port,
          );
          return false;
        }
        if (!_isTunnelRunning || _tunnelSessionId == null) {
          final initialEntry = currentEntries.any((e) => e.matchesPreset(port))
              ? null
              : VibePortForwardEntry(
                  localPort: port,
                  remoteHost: 'localhost',
                  remotePort: port,
                );
          final started = await ensureTunnelStarted(initialEntry: initialEntry);
          return started;
        }
        if (currentEntries.any((e) => e.matchesPreset(port))) {
          return true;
        }
        await _adapter.addPortForward(
          sessionId: _tunnelSessionId!,
          localPort: port,
          remoteHost: 'localhost',
          remotePort: port,
        );
        if (_disposed) return false;
        _entries = List<VibePortForwardEntry>.unmodifiable(
          _adapter.loadSavedEntries(peerId),
        );
        return true;
      } else {
        if (!_isTunnelRunning || _tunnelSessionId == null) {
          return true;
        }
        await _adapter.removePortForward(
          sessionId: _tunnelSessionId!,
          localPort: port,
        );
        if (_disposed) return false;
        _entries = List<VibePortForwardEntry>.unmodifiable(
          _adapter.loadSavedEntries(peerId),
        );
        return true;
      }
    } catch (e) {
      if (!_disposed) {
        _lastErrorState = VibePortForwardError(
          enabled
              ? VibePortForwardErrorKind.enablePortFailed
              : VibePortForwardErrorKind.disablePortFailed,
          port: port,
          detail: '$e',
        );
      }
      return false;
    } finally {
      _isBusy = false;
      _safeNotify();
    }
  }

  /// Validates and adds a custom port mapping (e.g. `"4000"` or `"3001:3000"`).
  Future<bool> addCustomMapping(String rawInput) async {
    if (_disposed || _isBusy) return false;
    final parsed = parseVibeCustomPortInput(rawInput);
    if (!parsed.isOk) {
      _lastErrorState = parsed.errorState;
      _safeNotify();
      return false;
    }
    final entry = parsed.entry!;

    _isBusy = true;
    _lastErrorState = null;
    _safeNotify();
    try {
      // Refresh saved list before duplicate check so we stay consistent with
      // PeerConfig even before the isolated tunnel starts.
      final currentEntries = _adapter.loadSavedEntries(peerId);
      _entries = List<VibePortForwardEntry>.unmodifiable(currentEntries);
      if (currentEntries.any((e) => e.localPort == entry.localPort)) {
        _lastErrorState = VibePortForwardError(
          VibePortForwardErrorKind.duplicateLocalPort,
          port: entry.localPort,
        );
        return false;
      }
      if (!_isTunnelRunning || _tunnelSessionId == null) {
        final started = await ensureTunnelStarted(initialEntry: entry);
        return started;
      }
      await _adapter.addPortForward(
        sessionId: _tunnelSessionId!,
        localPort: entry.localPort,
        remoteHost: entry.normalizedRemoteHost,
        remotePort: entry.remotePort,
      );
      if (_disposed) return false;
      _entries = List<VibePortForwardEntry>.unmodifiable(
        _adapter.loadSavedEntries(peerId),
      );
      return true;
    } catch (e) {
      if (!_disposed) {
        _lastErrorState = VibePortForwardError(
          VibePortForwardErrorKind.addPortFailed,
          port: entry.localPort,
          detail: '$e',
        );
      }
      return false;
    } finally {
      _isBusy = false;
      _safeNotify();
    }
  }

  /// Removes a port forwarding rule by [localPort].
  Future<bool> removePort(int localPort) async {
    if (_disposed || _isBusy) return false;
    _isBusy = true;
    _lastErrorState = null;
    _safeNotify();
    try {
      if (_isTunnelRunning && _tunnelSessionId != null) {
        await _adapter.removePortForward(
          sessionId: _tunnelSessionId!,
          localPort: localPort,
        );
      } else {
        await _adapter.removeSavedPortForward(
          peerId: peerId,
          localPort: localPort,
        );
      }
      _entries = List<VibePortForwardEntry>.unmodifiable(
        _adapter.loadSavedEntries(peerId),
      );
      return true;
    } catch (e) {
      _lastErrorState = VibePortForwardError(
        VibePortForwardErrorKind.removePortFailed,
        port: localPort,
        detail: '$e',
      );
      return false;
    } finally {
      _isBusy = false;
      _safeNotify();
    }
  }

  void clearError() {
    if (_disposed || _lastErrorState == null) return;
    _lastErrorState = null;
    _safeNotify();
  }

  Future<bool> openInBrowser(int localPort) async {
    if (_disposed) return false;
    if (localPort < 1 || localPort > 65535) {
      _lastErrorState = VibePortForwardError(
        VibePortForwardErrorKind.invalidPortNumber,
        port: localPort,
      );
      _safeNotify();
      return false;
    }
    final uri = Uri.parse('http://127.0.0.1:$localPort');
    try {
      final ok = await _urlLauncher(uri);
      if (!ok) {
        _lastErrorState = VibePortForwardError(
          VibePortForwardErrorKind.openBrowserFailed,
          uri: '$uri',
        );
        _safeNotify();
      }
      return ok;
    } catch (e) {
      _lastErrorState = VibePortForwardError(
        VibePortForwardErrorKind.openBrowserFailedDetail,
        uri: '$uri',
        detail: '$e',
      );
      _safeNotify();
      return false;
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final sub = _streamSub;
    _streamSub = null;
    if (sub != null) {
      unawaited(sub.cancel());
    }
    final sid = _tunnelSessionId;
    _tunnelSessionId = null;
    _isTunnelRunning = false;
    if (sid != null) {
      unawaited(_adapter.closeSession(sessionId: sid));
    }
    super.dispose();
  }
}

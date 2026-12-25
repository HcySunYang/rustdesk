import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:url_launcher/url_launcher.dart';

const String kVibeUpdateEventName = 'vibe-update-state';
const String kVibeUpdateCheckKey = 'vibe-update-check';
const String kVibeUpdateDownloadKey = 'vibe-update-download';
const String kVibeUpdateCancelKey = 'vibe-update-cancel';
const String kVibeUpdateInstallKey = 'vibe-update-install';
const String kVibeUpdateSkipKey = 'vibe-update-skip';
const String kVibeUpdateStateKey = 'vibe-update-state';
const String kVibePortalUrlKey = 'vibe-portal-url';
const String kVibeUpdateLastNotifiedOptionKey = 'vibe-last-notified-version';

const Duration kVibeUpdateInitialDelay = Duration(seconds: 5);
const Duration kVibeUpdateCheckInterval = Duration(minutes: 30);
const Duration kVibeUpdateResumeDebounce = Duration(minutes: 10);
const Duration kVibeUpdateHintCheckGap = Duration(seconds: 12);
const Duration kVibeUpdateHintRetryCooldown = Duration(seconds: 65);

(int, int, int)? parseVibeSemver(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  final clean = (trimmed.startsWith('v') || trimmed.startsWith('V'))
      ? trimmed.substring(1)
      : trimmed;
  final parts = clean.split('.');
  if (parts.length != 3) return null;
  final major = int.tryParse(parts[0]);
  final minor = int.tryParse(parts[1]);
  final patch = int.tryParse(parts[2]);
  if (major == null || minor == null || patch == null) return null;
  if (major < 0 || minor < 0 || patch < 0) return null;
  return (major, minor, patch);
}

/// Anti-downgrade SemVer + buildNumber comparison matching `src/vibe_updater.rs`.
bool isVibeVersionNewer({
  required String currentVersion,
  required int currentBuild,
  required String remoteVersion,
  required int remoteBuild,
}) {
  final cur = parseVibeSemver(currentVersion);
  final rem = parseVibeSemver(remoteVersion);
  if (cur == null || rem == null) return false;
  if (rem.$1 != cur.$1) return rem.$1 > cur.$1;
  if (rem.$2 != cur.$2) return rem.$2 > cur.$2;
  if (rem.$3 != cur.$3) return rem.$3 > cur.$3;
  return remoteBuild > currentBuild;
}

/// Safe TestFlight version-hint comparison that avoids false positives when the
/// local `buildNumber` is unknown (`<= 0`): in that case, only reports an update
/// when `remoteVersion` SemVer is strictly higher than `currentVersion`.
bool isVibeTestFlightUpdateAvailable({
  required String currentVersion,
  required int currentBuild,
  required String remoteVersion,
  required int remoteBuild,
}) {
  if (currentBuild <= 0) {
    return isVibeVersionNewer(
      currentVersion: currentVersion,
      currentBuild: 0,
      remoteVersion: remoteVersion,
      remoteBuild: 0,
    );
  }
  return isVibeVersionNewer(
    currentVersion: currentVersion,
    currentBuild: currentBuild,
    remoteVersion: remoteVersion,
    remoteBuild: remoteBuild,
  );
}

String buildVibeReleaseKey(String version, int buildNumber) {
  final trimmed = version.trim();
  if (trimmed.isEmpty) return '';
  final clean = (trimmed.startsWith('v') || trimmed.startsWith('V'))
      ? trimmed.substring(1)
      : trimmed;
  return buildNumber > 0 ? '$clean+$buildNumber' : clean;
}

enum VibeUpdatePhase {
  idle,
  checking,
  upToDate,
  available,
  downloading,
  verifying,
  readyToInstall,
  installing,
  error;

  static VibeUpdatePhase fromWire(String raw) {
    switch (raw.trim().toLowerCase()) {
      case 'checking':
        return VibeUpdatePhase.checking;
      case 'up_to_date':
        return VibeUpdatePhase.upToDate;
      case 'available':
        return VibeUpdatePhase.available;
      case 'downloading':
        return VibeUpdatePhase.downloading;
      case 'verifying':
        return VibeUpdatePhase.verifying;
      case 'ready_to_install':
        return VibeUpdatePhase.readyToInstall;
      case 'installing':
        return VibeUpdatePhase.installing;
      case 'error':
        return VibeUpdatePhase.error;
      case 'idle':
      default:
        return VibeUpdatePhase.idle;
    }
  }
}

/// Maps backend error codes to friendly, jargon-free localized copy.
String mapVibeUpdateErrorMessage({
  required String errorCode,
  String minMacOS = '',
  VibeStrings? l10n,
}) {
  final s = l10n ?? VibeL10n.current;
  final normalizedMinMacOS =
      minMacOS.trim().isEmpty ? s.updateErrHigherMacOS : minMacOS.trim();
  switch (errorCode.trim().toUpperCase()) {
    case 'NETWORK_ERROR':
      return s.updateErrNetwork;
    case 'UNSUPPORTED_MACOS':
      return s.updateErrUnsupportedMacOS(normalizedMinMacOS);
    case 'INVALID_INSTALL_LOCATION':
      return s.updateErrInvalidInstallLocation;
    case 'DEBUG_BUILD_UNSUPPORTED':
      return s.updateErrDebugBuildUnsupported;
    case 'INTEGRITY_CHECK_FAILED':
      return s.updateErrIntegrityFailed;
    case 'PERMISSION_DENIED':
      return s.updateErrPermissionDenied;
    case 'INSTALL_FAILED':
      return s.updateErrInstallFailed;
    case 'ACTIVE_CONNECTIONS':
      return s.updateErrActiveConnections;
    default:
      return s.updateErrGeneric;
  }
}

String formatVibeUpdateVersion(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return '';
  return trimmed.startsWith('v') || trimmed.startsWith('V')
      ? 'v${trimmed.substring(1)}'
      : 'v$trimmed';
}

String formatVibeBytesMb(int bytes) {
  if (bytes <= 0) return '0.0';
  return (bytes / (1024 * 1024)).toStringAsFixed(1);
}

String formatVibeSpeed(int bytesPerSec) {
  if (bytesPerSec <= 0) return '';
  if (bytesPerSec >= 1024 * 1024) {
    return '${(bytesPerSec / (1024 * 1024)).toStringAsFixed(1)} MB/s';
  }
  if (bytesPerSec >= 1024) {
    return '${(bytesPerSec / 1024).toStringAsFixed(0)} KB/s';
  }
  return '$bytesPerSec B/s';
}

/// Immutable snapshot of the macOS in-app updater state synced from Rust.
@immutable
class VibeUpdateState {
  const VibeUpdateState({
    this.phase = VibeUpdatePhase.idle,
    this.manual = false,
    this.currentVersion = '',
    this.currentBuild = 0,
    this.latestVersion = '',
    this.latestBuild = 0,
    this.sizeBytes = 0,
    this.sizeLabel = '',
    this.publishedAt = '',
    this.minMacOS = '',
    this.releaseNotes = const [],
    this.releaseNotesEn = const [],
    this.downloadedBytes = 0,
    this.speedBytesPerSec = 0,
    this.activeConnectionCount = 0,
    this.skippedVersion = '',
    this.errorCode = '',
    this.errorMessage = '',
  });

  final VibeUpdatePhase phase;
  final bool manual;
  final String currentVersion;
  final int currentBuild;
  final String latestVersion;
  final int latestBuild;
  final int sizeBytes;
  final String sizeLabel;
  final String publishedAt;
  final String minMacOS;
  final List<String> releaseNotes;
  final List<String> releaseNotesEn;
  final int downloadedBytes;
  final int speedBytesPerSec;
  final int activeConnectionCount;
  final String skippedVersion;
  final String errorCode;
  final String errorMessage;

  static int _parseInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value.trim()) ?? 0;
    return 0;
  }

  static bool _parseBool(dynamic value) {
    if (value is bool) return value;
    if (value is String) return value.trim().toLowerCase() == 'true';
    if (value is num) return value != 0;
    return false;
  }

  static String _parseString(dynamic value) {
    if (value == null) return '';
    return value.toString().trim();
  }

  static List<String> _parseReleaseNotes(dynamic value) {
    if (value is! List) return const [];
    final items = <String>[];
    for (final entry in value) {
      final line = entry?.toString().trim() ?? '';
      if (line.isNotEmpty) {
        items.add(line);
      }
      if (items.length >= 8) break;
    }
    return List<String>.unmodifiable(items);
  }

  factory VibeUpdateState.fromJson(
    Map<String, dynamic> json, {
    String fallbackCurrentVersion = '',
  }) {
    final parsedCurrent = _parseString(json['currentVersion']);
    return VibeUpdateState(
      phase: VibeUpdatePhase.fromWire(_parseString(json['phase'])),
      manual: _parseBool(json['manual']),
      currentVersion:
          parsedCurrent.isNotEmpty ? parsedCurrent : fallbackCurrentVersion,
      currentBuild: _parseInt(json['currentBuild']),
      latestVersion: _parseString(json['latestVersion']),
      latestBuild: _parseInt(json['latestBuild']),
      sizeBytes: _parseInt(json['sizeBytes']),
      sizeLabel: _parseString(json['sizeLabel']),
      publishedAt: _parseString(json['publishedAt']),
      minMacOS: _parseString(json['minMacOS']),
      releaseNotes: _parseReleaseNotes(json['releaseNotes']),
      releaseNotesEn: _parseReleaseNotes(json['releaseNotesEn']),
      downloadedBytes: _parseInt(json['downloadedBytes']),
      speedBytesPerSec: _parseInt(json['speedBytesPerSec']),
      activeConnectionCount: _parseInt(json['activeConnectionCount']),
      skippedVersion: _parseString(json['skippedVersion']),
      errorCode: _parseString(json['errorCode']),
      errorMessage: _parseString(json['errorMessage']),
    );
  }

  static VibeUpdateState? tryParseJsonString(
    String raw, {
    String fallbackCurrentVersion = '',
  }) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is Map<String, dynamic>) {
        return VibeUpdateState.fromJson(
          decoded,
          fallbackCurrentVersion: fallbackCurrentVersion,
        );
      }
      if (decoded is Map) {
        return VibeUpdateState.fromJson(
          decoded.map((k, v) => MapEntry(k.toString(), v)),
          fallbackCurrentVersion: fallbackCurrentVersion,
        );
      }
    } catch (_) {}
    return null;
  }

  /// `ACTIVE_CONNECTIONS` is rendered as a confirmation UI state rather than
  /// a generic error, allowing the user to confirm disconnecting and updating.
  bool get isActiveConnectionsConfirmation =>
      errorCode.trim().toUpperCase() == 'ACTIVE_CONNECTIONS';

  VibeUpdatePhase get effectivePhase {
    if (isActiveConnectionsConfirmation) {
      return VibeUpdatePhase.readyToInstall;
    }
    return phase;
  }

  int get effectiveActiveConnectionCount {
    if (activeConnectionCount > 0) return activeConnectionCount;
    if (isActiveConnectionsConfirmation) return 1;
    return 0;
  }

  bool get needsForceDisconnect => effectiveActiveConnectionCount > 0;

  bool get isVersionSkipped =>
      latestVersion.isNotEmpty &&
      skippedVersion.isNotEmpty &&
      latestVersion == skippedVersion;

  bool get isTransferInFlight =>
      effectivePhase == VibeUpdatePhase.downloading ||
      effectivePhase == VibeUpdatePhase.verifying ||
      effectivePhase == VibeUpdatePhase.installing;

  double? get downloadProgress {
    if (sizeBytes <= 0) return null;
    return (downloadedBytes / sizeBytes).clamp(0.0, 1.0);
  }

  int get progressPercent {
    final p = downloadProgress;
    if (p == null) return 0;
    return (p * 100).round().clamp(0, 100);
  }

  String get formattedCurrentVersion => formatVibeUpdateVersion(currentVersion);

  String get formattedLatestVersion => formatVibeUpdateVersion(latestVersion);

  String get formattedPublishedDate {
    final trimmed = publishedAt.trim();
    if (trimmed.isEmpty) return '';
    final parsed = DateTime.tryParse(trimmed);
    if (parsed != null) {
      final y = parsed.year.toString().padLeft(4, '0');
      final m = parsed.month.toString().padLeft(2, '0');
      final d = parsed.day.toString().padLeft(2, '0');
      return '$y-$m-$d';
    }
    final dateMatch = RegExp(r'^(\d{4}-\d{2}-\d{2})').firstMatch(trimmed);
    return dateMatch?.group(1) ?? '';
  }

  String get effectiveSizeLabel {
    final trimmed = sizeLabel.trim();
    if (trimmed.isNotEmpty) return trimmed;
    if (sizeBytes > 0) {
      return '${formatVibeBytesMb(sizeBytes)} MB';
    }
    return '';
  }

  String formattedDownloadStatsFor([VibeStrings? l10n]) {
    final speed = formatVibeSpeed(speedBytesPerSec);
    if (sizeBytes > 0) {
      final base =
          '${formatVibeBytesMb(downloadedBytes)} / ${formatVibeBytesMb(sizeBytes)} MB';
      return speed.isNotEmpty ? '$base · $speed' : base;
    }
    if (downloadedBytes > 0) {
      final base = '${formatVibeBytesMb(downloadedBytes)} MB';
      return speed.isNotEmpty ? '$base · $speed' : base;
    }
    return (l10n ?? VibeL10n.current).updateConnectingServer;
  }

  String get formattedDownloadStats => formattedDownloadStatsFor();

  List<String> effectiveReleaseNotesFor({
    VibeStrings? l10n,
    VibeLocale? locale,
  }) {
    final activeLocale = locale ?? VibeL10n.locale;
    if (activeLocale == VibeLocale.en && releaseNotesEn.isNotEmpty) {
      return releaseNotesEn;
    }
    if (releaseNotes.isNotEmpty) {
      return releaseNotes;
    }
    return [(l10n ?? VibeL10n.current).updateDefaultReleaseNote];
  }

  List<String> get effectiveReleaseNotes => effectiveReleaseNotesFor();

  String friendlyErrorMessageFor([VibeStrings? l10n]) =>
      mapVibeUpdateErrorMessage(
        errorCode: errorCode,
        minMacOS: minMacOS,
        l10n: l10n,
      );

  String get friendlyErrorMessage => friendlyErrorMessageFor();

  VibeUpdateState copyWith({
    VibeUpdatePhase? phase,
    bool? manual,
    String? currentVersion,
    int? currentBuild,
    String? latestVersion,
    int? latestBuild,
    int? sizeBytes,
    String? sizeLabel,
    String? publishedAt,
    String? minMacOS,
    List<String>? releaseNotes,
    List<String>? releaseNotesEn,
    int? downloadedBytes,
    int? speedBytesPerSec,
    int? activeConnectionCount,
    String? skippedVersion,
    String? errorCode,
    String? errorMessage,
  }) {
    return VibeUpdateState(
      phase: phase ?? this.phase,
      manual: manual ?? this.manual,
      currentVersion: currentVersion ?? this.currentVersion,
      currentBuild: currentBuild ?? this.currentBuild,
      latestVersion: latestVersion ?? this.latestVersion,
      latestBuild: latestBuild ?? this.latestBuild,
      sizeBytes: sizeBytes ?? this.sizeBytes,
      sizeLabel: sizeLabel ?? this.sizeLabel,
      publishedAt: publishedAt ?? this.publishedAt,
      minMacOS: minMacOS ?? this.minMacOS,
      releaseNotes: releaseNotes ?? this.releaseNotes,
      releaseNotesEn: releaseNotesEn ?? this.releaseNotesEn,
      downloadedBytes: downloadedBytes ?? this.downloadedBytes,
      speedBytesPerSec: speedBytesPerSec ?? this.speedBytesPerSec,
      activeConnectionCount:
          activeConnectionCount ?? this.activeConnectionCount,
      skippedVersion: skippedVersion ?? this.skippedVersion,
      errorCode: errorCode ?? this.errorCode,
      errorMessage: errorMessage ?? this.errorMessage,
    );
  }
}

/// Injectable bridge adapter isolating native Rust FFI / event handlers / URL
/// launching / macOS notifications so `VibeUpdateController` runs
/// deterministically in VM tests.
abstract class VibeUpdateBridge {
  bool get isPlatformSupported;

  Future<String> getCommon(String key);

  Future<void> setCommon(String key, String value);

  String getLocalOption(String key);

  Future<void> setLocalOption(String key, String value);

  Future<String> getAppVersion();

  void registerStateListener(void Function(Map<String, dynamic> evt) onEvent);

  void unregisterStateListener();

  Future<bool> launchExternalUrl(Uri uri);

  Future<bool> showUpdateNotification({
    required String version,
    required String title,
    required String body,
    bool onlyWhenBackground = true,
  });
}

/// Production bridge backed by existing `bind.mainGetCommon` /
/// `bind.mainSetCommon` / `platformFFI.registerEventHandler` and the macOS
/// `viberemote/host` `MethodChannel`.
class RustVibeUpdateBridge implements VibeUpdateBridge {
  RustVibeUpdateBridge({String listenerKey = 'vibe_update_controller'})
      : _listenerKey = listenerKey;

  static const MethodChannel _macHostChannel = MethodChannel('viberemote/host');

  final String _listenerKey;

  @override
  bool get isPlatformSupported => isMacOS && !isWeb;

  @override
  Future<String> getCommon(String key) async {
    if (!isPlatformSupported) return '';
    try {
      return (await bind.mainGetCommon(key: key)).trim();
    } catch (_) {
      return '';
    }
  }

  @override
  Future<void> setCommon(String key, String value) async {
    if (!isPlatformSupported) return;
    try {
      await bind.mainSetCommon(key: key, value: value);
    } catch (e) {
      debugPrint('VibeUpdateBridge.setCommon($key) failed: $e');
    }
  }

  @override
  String getLocalOption(String key) {
    if (!isPlatformSupported) return '';
    try {
      return bind.mainGetLocalOption(key: key).trim();
    } catch (_) {
      return '';
    }
  }

  @override
  Future<void> setLocalOption(String key, String value) async {
    if (!isPlatformSupported) return;
    try {
      await bind.mainSetLocalOption(key: key, value: value);
    } catch (e) {
      debugPrint('VibeUpdateBridge.setLocalOption($key) failed: $e');
    }
  }

  @override
  Future<String> getAppVersion() async {
    if (!isPlatformSupported) return '';
    try {
      return (await bind.mainGetVersion()).trim();
    } catch (_) {
      return '';
    }
  }

  @override
  void registerStateListener(void Function(Map<String, dynamic> evt) onEvent) {
    if (!isPlatformSupported) return;
    try {
      platformFFI.registerEventHandler(
        kVibeUpdateEventName,
        _listenerKey,
        (evt) async => onEvent(evt),
        replace: true,
      );
    } catch (e) {
      debugPrint('VibeUpdateBridge.registerStateListener failed: $e');
    }
  }

  @override
  void unregisterStateListener() {
    if (!isPlatformSupported) return;
    try {
      platformFFI.unregisterEventHandler(kVibeUpdateEventName, _listenerKey);
    } catch (_) {}
  }

  @override
  Future<bool> launchExternalUrl(Uri uri) async {
    try {
      return await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (e) {
      debugPrint('VibeUpdateBridge.launchExternalUrl failed: $e');
      return false;
    }
  }

  @override
  Future<bool> showUpdateNotification({
    required String version,
    required String title,
    required String body,
    bool onlyWhenBackground = true,
  }) async {
    if (!isPlatformSupported) return false;
    try {
      final delivered = await _macHostChannel.invokeMethod<bool>(
        'vibeShowUpdateNotification',
        {
          'version': version,
          'title': title,
          'body': body,
          'onlyWhenBackground': onlyWhenBackground,
        },
      );
      return delivered ?? false;
    } catch (e) {
      debugPrint('VibeUpdateBridge.showUpdateNotification failed: $e');
      return false;
    }
  }
}

/// Manages macOS in-app update checks, background scheduling, download/install
/// orchestration, and banner/dot visibility.
class VibeUpdateController extends ChangeNotifier {
  VibeUpdateController({
    VibeUpdateBridge? bridge,
    DateTime Function()? clock,
    Duration initialDelay = kVibeUpdateInitialDelay,
    Duration checkInterval = kVibeUpdateCheckInterval,
    Duration resumeDebounce = kVibeUpdateResumeDebounce,
    VibeUpdateState? initialState,
    String? initialPortalUrl,
  })  : _bridge = bridge ?? RustVibeUpdateBridge(),
        _clock = clock ?? DateTime.now,
        _initialDelay = initialDelay,
        _checkInterval = checkInterval,
        _resumeDebounce = resumeDebounce,
        _state = initialState ?? const VibeUpdateState(),
        _portalUrl = (initialPortalUrl ?? '').trim();

  final VibeUpdateBridge _bridge;
  final DateTime Function() _clock;
  final Duration _initialDelay;
  final Duration _checkInterval;
  final Duration _resumeDebounce;

  VibeUpdateState _state;
  String _portalUrl;
  String _appVersion = '';
  Future<void>? _initFuture;
  bool _disposed = false;
  bool _listenerRegistered = false;
  bool _autoInstallOnReady = false;
  String? _autoInstallDispatchedForVersion;
  String? _dismissedBannerVersion;
  String _lastNotifiedReleaseKey = '';
  String _lastHintedReleaseKey = '';
  DateTime? _lastHintAttemptAt;
  DateTime? _lastCheckAt;

  Timer? _initialCheckTimer;
  Timer? _periodicCheckTimer;

  VibeUpdateState get state => _state;

  String get portalUrl => _portalUrl;

  bool get isSupported => _bridge.isPlatformSupported && _portalUrl.isNotEmpty;

  bool get canOpenPortal => _portalUrl.isNotEmpty;

  bool get autoInstallOnReady => _autoInstallOnReady;

  DateTime? get lastCheckAt => _lastCheckAt;

  String? get dismissedBannerVersion => _dismissedBannerVersion;

  bool get hasUpdateAvailable {
    if (!isSupported || _state.latestVersion.isEmpty) return false;
    switch (_state.effectivePhase) {
      case VibeUpdatePhase.available:
      case VibeUpdatePhase.downloading:
      case VibeUpdatePhase.verifying:
      case VibeUpdatePhase.readyToInstall:
      case VibeUpdatePhase.installing:
        return true;
      case VibeUpdatePhase.idle:
      case VibeUpdatePhase.checking:
      case VibeUpdatePhase.upToDate:
      case VibeUpdatePhase.error:
        return false;
    }
  }

  /// True when an unskipped update exists (available, downloading, verifying,
  /// or ready to install). Silent errors never trigger this.
  bool get hasVisibleUpdate => hasUpdateAvailable && !_state.isVersionSkipped;

  /// Subtle brand glow dot on the sidebar "本机设置" nav item.
  bool get showSidebarDot => hasVisibleUpdate;

  /// Single-row dismissible update banner at the top of "我的设备".
  bool get showTopBanner =>
      hasVisibleUpdate &&
      _dismissedBannerVersion != _state.latestVersion &&
      _state.effectivePhase != VibeUpdatePhase.installing;

  String formattedProgressFor([VibeStrings? l10n]) {
    final s = l10n ?? VibeL10n.current;
    if (_state.effectivePhase == VibeUpdatePhase.verifying) {
      return s.updateVerifyingShort;
    }
    if (_state.downloadProgress != null) {
      return '${_state.progressPercent}%';
    }
    return s.updateDownloadingShort;
  }

  String get formattedProgress => formattedProgressFor();

  String friendlyErrorMessageFor([VibeStrings? l10n]) =>
      _state.friendlyErrorMessageFor(l10n);

  String get friendlyErrorMessage => _state.friendlyErrorMessage;

  Future<void> initialize() {
    if (_disposed) return Future.value();
    return _initFuture ??= _runInitialize();
  }

  Future<void> _runInitialize() async {
    if (_disposed) return;

    if (!_bridge.isPlatformSupported) {
      return;
    }

    final results = await Future.wait<String>([
      _portalUrl.isNotEmpty
          ? Future.value(_portalUrl)
          : _bridge.getCommon(kVibePortalUrlKey),
      _bridge.getAppVersion(),
    ]);
    if (_disposed) return;

    _portalUrl = results[0].trim();
    _appVersion = results[1].trim();
    if (_state.currentVersion.isEmpty && _appVersion.isNotEmpty) {
      _state = _state.copyWith(currentVersion: _appVersion);
    }

    if (!isSupported) {
      notifyListeners();
      return;
    }

    _bridge.registerStateListener(handleStateEvent);
    _listenerRegistered = true;

    _lastNotifiedReleaseKey =
        _bridge.getLocalOption(kVibeUpdateLastNotifiedOptionKey).trim();

    final rawSnapshot = await _bridge.getCommon(kVibeUpdateStateKey);
    if (_disposed) return;

    final hydrated = VibeUpdateState.tryParseJsonString(
      rawSnapshot,
      fallbackCurrentVersion: _appVersion,
    );
    if (hydrated != null) {
      _state = hydrated;
    }

    _scheduleSilentChecks();
    notifyListeners();
  }

  void _scheduleSilentChecks() {
    _initialCheckTimer?.cancel();
    _periodicCheckTimer?.cancel();

    _initialCheckTimer = Timer(_initialDelay, () {
      if (_disposed || !isSupported || _state.isTransferInFlight) return;
      unawaited(checkForUpdates(manual: false));
    });

    _periodicCheckTimer = Timer.periodic(_checkInterval, (_) {
      if (_disposed || !isSupported || _state.isTransferInFlight) return;
      unawaited(checkForUpdates(manual: false));
    });
  }

  /// Called when the macOS app resumes from background / sleep.
  Future<void> onAppResumed() async {
    if (_disposed || !isSupported || _state.isTransferInFlight) return;
    final last = _lastCheckAt;
    if (last != null && _clock().difference(last) < _resumeDebounce) {
      return;
    }
    await checkForUpdates(manual: false);
  }

  /// Processes a lightweight piggybacked release hint from `GET /api/vr/devices`.
  ///
  /// When the server hints a strictly newer `(version, buildNumber)` than the
  /// running client and we have not already checked/loaded that release, this
  /// immediately triggers a full signed manifest verification via Rust.
  void onServerReleaseHint({
    required String version,
    required int buildNumber,
  }) {
    if (_disposed || !isSupported || _state.isTransferInFlight) return;
    final cleanVersion = version.trim();
    if (cleanVersion.isEmpty) return;

    final currentVersion = _state.currentVersion.trim().isNotEmpty
        ? _state.currentVersion.trim()
        : _appVersion.trim();
    if (currentVersion.isEmpty || parseVibeSemver(cleanVersion) == null) return;

    final alreadyEvaluated = hasUpdateAvailable ||
        (_state.effectivePhase == VibeUpdatePhase.error &&
            _state.errorCode.trim().toUpperCase() == 'UNSUPPORTED_MACOS');
    final isNewer = isVibeVersionNewer(
      currentVersion: currentVersion,
      currentBuild: _state.currentBuild,
      remoteVersion: cleanVersion,
      remoteBuild: buildNumber,
    );
    if (!isNewer && !alreadyEvaluated) {
      return;
    }

    final releaseKey = buildVibeReleaseKey(cleanVersion, buildNumber);
    if (releaseKey.isEmpty) {
      return;
    }

    // Short-circuit permanently once the hinted release is already loaded or
    // evaluated as incompatible with the current macOS version.
    if (_state.latestVersion.trim().isNotEmpty &&
        buildVibeReleaseKey(_state.latestVersion, _state.latestBuild) ==
            releaseKey &&
        alreadyEvaluated) {
      return;
    }

    // Defer without locking `_lastHintedReleaseKey` while a check is already
    // running or within Rust's 10s CHECK_DEDUP_WINDOW so the next 12s poll
    // retries cleanly instead of silently dropping the hint.
    final now = _clock();
    if (_state.effectivePhase == VibeUpdatePhase.checking) {
      return;
    }
    if (_lastCheckAt != null &&
        now.difference(_lastCheckAt!) < kVibeUpdateHintCheckGap) {
      return;
    }

    // Rate-limit retries for the same release key across the 60s CDN TTL
    // window so stale edge caches or transient network errors self-heal.
    if (releaseKey == _lastHintedReleaseKey &&
        _lastHintAttemptAt != null &&
        now.difference(_lastHintAttemptAt!) < kVibeUpdateHintRetryCooldown) {
      return;
    }

    _lastHintedReleaseKey = releaseKey;
    _lastHintAttemptAt = now;
    unawaited(checkForUpdates(manual: false));
  }

  Future<void> checkForUpdates({required bool manual}) async {
    if (_disposed || !isSupported) return;
    _lastCheckAt = _clock();
    if (manual) {
      _state = _state.copyWith(
        phase: VibeUpdatePhase.checking,
        manual: true,
        errorCode: '',
        errorMessage: '',
        currentVersion: _state.currentVersion.isNotEmpty
            ? _state.currentVersion
            : _appVersion,
      );
      notifyListeners();
    }
    await _bridge.setCommon(
      kVibeUpdateCheckKey,
      jsonEncode({'manual': manual}),
    );
  }

  Future<void> startDownload({bool autoInstallOnReady = true}) async {
    if (_disposed || !isSupported) return;
    _autoInstallOnReady = autoInstallOnReady;
    _autoInstallDispatchedForVersion = null;
    await _bridge.setCommon(kVibeUpdateDownloadKey, '');
  }

  /// Keeps the download running in the background without auto-restarting once
  /// verification completes.
  void continueInBackground() {
    if (_disposed) return;
    if (_autoInstallOnReady) {
      _autoInstallOnReady = false;
      notifyListeners();
    }
  }

  Future<void> cancelDownload() async {
    if (_disposed || !isSupported) return;
    _autoInstallOnReady = false;
    await _bridge.setCommon(kVibeUpdateCancelKey, '');
  }

  Future<void> installUpdate({bool? forceDisconnect}) async {
    if (_disposed || !isSupported) return;
    _autoInstallOnReady = false;
    final force = forceDisconnect ?? _state.needsForceDisconnect;
    await _bridge.setCommon(
      kVibeUpdateInstallKey,
      jsonEncode({'forceDisconnect': force}),
    );
  }

  Future<void> skipCurrentVersion() async {
    if (_disposed || !isSupported) return;
    final version = _state.latestVersion.trim();
    if (version.isEmpty) return;
    _autoInstallOnReady = false;
    _dismissedBannerVersion = version;
    _state = _state.copyWith(skippedVersion: version);
    notifyListeners();
    await _bridge.setCommon(
      kVibeUpdateSkipKey,
      jsonEncode({'version': version}),
    );
  }

  /// Hides the workbench top banner for the current session without skipping
  /// the version persistently.
  void dismissBannerForSession() {
    if (_disposed) return;
    final version = _state.latestVersion.trim();
    if (version.isEmpty) return;
    if (_dismissedBannerVersion != version) {
      _dismissedBannerVersion = version;
      notifyListeners();
    }
  }

  Future<void> retry() async {
    if (_disposed || !isSupported) return;
    final code = _state.errorCode.trim().toUpperCase();
    final canRetryDownload = _state.latestVersion.isNotEmpty &&
        (code == 'INTEGRITY_CHECK_FAILED' ||
            code == 'PERMISSION_DENIED' ||
            code == 'INSTALL_FAILED');
    if (canRetryDownload) {
      await startDownload(autoInstallOnReady: true);
    } else {
      await checkForUpdates(manual: true);
    }
  }

  Future<bool> openPortalDownloadPage() async {
    if (_disposed || _portalUrl.isEmpty) return false;
    final uri = Uri.tryParse(_portalUrl);
    if (uri == null || !uri.hasScheme) return false;
    return _bridge.launchExternalUrl(uri);
  }

  /// Processes a `"vibe-update-state"` global event payload from Rust.
  void handleStateEvent(Map<String, dynamic> event) {
    if (_disposed) return;
    final next = VibeUpdateState.fromJson(
      event,
      fallbackCurrentVersion:
          _state.currentVersion.isNotEmpty ? _state.currentVersion : _appVersion,
    );
    _state = next;

    if (next.effectivePhase == VibeUpdatePhase.readyToInstall) {
      if (_autoInstallOnReady &&
          next.effectiveActiveConnectionCount == 0 &&
          _autoInstallDispatchedForVersion != next.latestVersion) {
        _autoInstallOnReady = false;
        _autoInstallDispatchedForVersion = next.latestVersion;
        unawaited(installUpdate(forceDisconnect: false));
      } else if (next.effectiveActiveConnectionCount > 0) {
        // Explicit user confirmation required when remote sessions are active.
        _autoInstallOnReady = false;
      }
    } else if (next.effectivePhase == VibeUpdatePhase.error ||
        next.effectivePhase == VibeUpdatePhase.idle ||
        next.effectivePhase == VibeUpdatePhase.upToDate) {
      _autoInstallOnReady = false;
    }

    _maybeDispatchUpdateNotification(next);

    notifyListeners();
  }

  void _maybeDispatchUpdateNotification(VibeUpdateState next) {
    if (!isSupported || next.manual || next.isVersionSkipped) return;
    final phase = next.effectivePhase;
    if (phase != VibeUpdatePhase.available &&
        phase != VibeUpdatePhase.readyToInstall) {
      return;
    }
    final releaseKey = buildVibeReleaseKey(next.latestVersion, next.latestBuild);
    if (releaseKey.isEmpty || releaseKey == _lastNotifiedReleaseKey) {
      return;
    }

    _lastNotifiedReleaseKey = releaseKey;
    unawaited(
      _bridge.setLocalOption(kVibeUpdateLastNotifiedOptionKey, releaseKey),
    );

    final l10n = VibeL10n.current;
    final notes = next.effectiveReleaseNotesFor(l10n: l10n);
    final body = notes.isNotEmpty
        ? notes.first
        : l10n.updateNotificationFallbackBody;
    final title = l10n.updateNotificationTitle(next.formattedLatestVersion);
    unawaited(
      _bridge.showUpdateNotification(
        version: releaseKey,
        title: title,
        body: body,
        onlyWhenBackground: true,
      ),
    );
  }

  @override
  void dispose() {
    _disposed = true;
    _initialCheckTimer?.cancel();
    _periodicCheckTimer?.cancel();
    if (_listenerRegistered) {
      _bridge.unregisterStateListener();
      _listenerRegistered = false;
    }
    super.dispose();
  }
}

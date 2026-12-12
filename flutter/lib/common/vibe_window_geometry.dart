import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_hbb/consts.dart'
    show kOptionVibeLastPeerDisplay, kOptionVibeRememberLastDisplay;
import 'package:flutter_hbb/models/platform_model.dart';

/// Builds the peer-option key for saving a detached single-display remote
/// window frame on macOS: `'${prefix}${windowTypeName}_display_$display'`.
String vibeDisplayWindowPositionKey(
  String prefix,
  String windowTypeName,
  int display,
) {
  return '$prefix${windowTypeName}_display_$display';
}

/// Identifies one tab hosted inside a remote desktop window along with its
/// optional detached display index (`null` for main multi-tab windows).
@immutable
class VibeRemoteWindowTarget {
  const VibeRemoteWindowTarget({
    required this.peerId,
    this.display,
  });

  final String peerId;
  final int? display;

  Map<String, dynamic> toJson() => {
        'id': peerId,
        if (display != null) 'display': display,
      };

  static VibeRemoteWindowTarget? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final id = raw['id']?.toString().trim() ?? '';
    if (id.isEmpty) return null;
    final rawDisplay = raw['display'];
    int? parsedDisplay;
    if (rawDisplay is int) {
      parsedDisplay = rawDisplay;
    } else if (rawDisplay != null) {
      parsedDisplay = int.tryParse(rawDisplay.toString());
    }
    return VibeRemoteWindowTarget(
      peerId: id,
      display: parsedDisplay,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is VibeRemoteWindowTarget &&
        other.peerId == peerId &&
        other.display == display;
  }

  @override
  int get hashCode => Object.hash(peerId, display);
}

String encodeVibeRemoteWindowTargets(List<VibeRemoteWindowTarget> targets) {
  return jsonEncode(targets.map((t) => t.toJson()).toList(growable: false));
}

List<VibeRemoteWindowTarget> decodeVibeRemoteWindowTargets(dynamic raw) {
  if (raw == null) return const [];
  try {
    final decoded = raw is String ? jsonDecode(raw) : raw;
    if (decoded is! List) return const [];
    final results = <VibeRemoteWindowTarget>[];
    for (final entry in decoded) {
      final parsed = VibeRemoteWindowTarget.fromJson(entry);
      if (parsed != null) {
        results.add(parsed);
      }
    }
    return results;
  } catch (_) {
    return const [];
  }
}

/// Persistent preference for remembering each peer's last viewed display index.
///
/// Defaults to `true` on macOS when unset; explicitly saves `'Y'` or `'N'` so
/// disabling the option is distinguished from an unset first-run value.
class VibeRememberLastDisplayPreference {
  const VibeRememberLastDisplayPreference._();

  static bool load({String Function(String key)? reader}) {
    try {
      final raw = reader != null
          ? reader(kOptionVibeRememberLastDisplay)
          : bind.getLocalFlutterOption(k: kOptionVibeRememberLastDisplay);
      final normalized = raw.trim().toUpperCase();
      if (normalized.isEmpty) return true;
      if (normalized == 'N' || normalized == 'FALSE' || normalized == '0') {
        return false;
      }
      return true;
    } catch (_) {
      return true;
    }
  }

  static Future<void> save(
    bool enabled, {
    Future<void> Function(String key, String value)? writer,
  }) async {
    final encoded = enabled ? 'Y' : 'N';
    try {
      if (writer != null) {
        await writer(kOptionVibeRememberLastDisplay, encoded);
      } else {
        await bind.setLocalFlutterOption(
          k: kOptionVibeRememberLastDisplay,
          v: encoded,
        );
      }
    } catch (e) {
      debugPrint('Failed to persist $kOptionVibeRememberLastDisplay: $e');
    }
  }
}

/// Loads the last viewed single-display index persisted for [peerId], or `null`
/// if none was stored or the stored value is invalid/negative.
int? loadVibePeerLastDisplay(
  String peerId, {
  String Function(String peerId, String key)? reader,
}) {
  final trimmedId = peerId.trim();
  if (trimmedId.isEmpty) return null;
  try {
    final raw = reader != null
        ? reader(trimmedId, kOptionVibeLastPeerDisplay)
        : bind.mainGetPeerFlutterOptionSync(
            id: trimmedId,
            k: kOptionVibeLastPeerDisplay,
          );
    final parsed = int.tryParse(raw.trim());
    if (parsed == null || parsed < 0) return null;
    return parsed;
  } catch (_) {
    return null;
  }
}

/// Persists [display] as [peerId]'s last viewed display index.
///
/// Ignores negative sentinel values such as `kAllDisplayValue` (`-1`).
void saveVibePeerLastDisplay(
  String peerId,
  int display, {
  void Function(String peerId, String key, String value)? writer,
}) {
  final trimmedId = peerId.trim();
  if (trimmedId.isEmpty || display < 0) return;
  try {
    if (writer != null) {
      writer(trimmedId, kOptionVibeLastPeerDisplay, '$display');
    } else {
      bind.mainSetPeerFlutterOptionSync(
        id: trimmedId,
        k: kOptionVibeLastPeerDisplay,
        v: '$display',
      );
    }
  } catch (e) {
    debugPrint('Failed to persist $kOptionVibeLastPeerDisplay for $peerId: $e');
  }
}

/// Result of resolving which saved window geometry to restore and whether
/// cascading window/display offsets should be applied.
@immutable
class VibeRestoredWindowPositionResolution {
  const VibeRestoredWindowPositionResolution({
    required this.rawPos,
    required this.applyWindowOffset,
    required this.applyDisplayOffset,
    this.matchedDisplayExact = false,
  });

  final String? rawPos;
  final bool applyWindowOffset;
  final bool applyDisplayOffset;
  final bool matchedDisplayExact;
}

/// Priority cascade for restoring remote desktop window geometry:
/// 1. When [isMacOSHost] and [display] != null: exact `(peerId, display)` key ->
///    restore directly WITHOUT applying window or display offsets.
/// 2. Legacy per-peer key (`peerId`) -> apply display offset only if [display] != null.
/// 3. Global local fallback -> apply both window and display offsets.
VibeRestoredWindowPositionResolution resolveVibeRestoredWindowPosition({
  required bool isMacOSHost,
  required String prefix,
  required String windowTypeName,
  required String? peerId,
  required int? display,
  required String Function(String peerId, String key) readPeerOption,
  required String Function(String key) readLocalOption,
}) {
  final legacyKey = '$prefix$windowTypeName';
  if (peerId != null && peerId.isNotEmpty) {
    if (isMacOSHost && display != null) {
      final exactKey =
          vibeDisplayWindowPositionKey(prefix, windowTypeName, display);
      final exactPos = readPeerOption(peerId, exactKey);
      if (exactPos.isNotEmpty) {
        return VibeRestoredWindowPositionResolution(
          rawPos: exactPos,
          applyWindowOffset: false,
          applyDisplayOffset: false,
          matchedDisplayExact: true,
        );
      }
    }
    final peerPos = readPeerOption(peerId, legacyKey);
    if (peerPos.isNotEmpty) {
      return VibeRestoredWindowPositionResolution(
        rawPos: peerPos,
        applyWindowOffset: false,
        applyDisplayOffset: display != null,
      );
    }
  }
  final localPos = readLocalOption(legacyKey);
  return VibeRestoredWindowPositionResolution(
    rawPos: localPos.isNotEmpty ? localPos : null,
    applyWindowOffset: true,
    applyDisplayOffset: display != null,
  );
}

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart' show ThemeMode;
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/formatter/id_formatter.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/models/platform_model.dart';

/// Rust option keys registered in `libs/base/src/config/keys.rs` (K1).
const String kOptionVibeKvmConfigJson = 'vibe-kvm-config-json';
const String kOptionVibeKvmPreferTbBridge = 'vibe-kvm-prefer-tb-bridge';
const String kOptionVibeKvmDragDrop = 'vibe-kvm-drag-drop';

/// Local-only cache key for last observed remote display topology per peer.
const String kLocalOptionVibeKvmRemoteDisplaysCache =
    'vibe-kvm-remote-displays-cache';

/// Global event name pushed by `src/vibe_kvm/session.rs` via `push_global_event`.
const String kVibeKvmStateEventName = 'kvm_state';

/// macOS `kVK_Escape` hardware virtual keycode.
const int kMacVkEscape = 53;

/// Default toggle hotkey (`⌃⌥→`: Control + Option + Right Arrow, `kVK_RightArrow = 124`).
const VibeKvmHotkey kDefaultVibeKvmToggleHotkey = VibeKvmHotkey(
  keycode: 124,
  control: true,
  option: true,
);

/// Default corner deadzone in logical pixels matching `src/vibe_kvm/geometry.rs`.
const int kDefaultVibeKvmCornerDeadzonePx = 60;
const int kDefaultVibeKvmEdgePushThresholdPx = 12;
const int kDefaultVibeKvmDwellMs = 70;

/// Threshold (50 MiB) above which cross-edge drag progress overlay appears immediately.
const int kVibeKvmLargeDragBytes = 50 * 1024 * 1024;

enum VibeKvmStatus {
  idle,
  connecting,
  activeLocal,
  activeRemote,
  paused,
  error;

  static VibeKvmStatus fromWire(String? raw) {
    return switch (raw?.trim().toLowerCase()) {
      'connecting' => VibeKvmStatus.connecting,
      'active_local' => VibeKvmStatus.activeLocal,
      'active_remote' => VibeKvmStatus.activeRemote,
      'paused' => VibeKvmStatus.paused,
      'error' => VibeKvmStatus.error,
      _ => VibeKvmStatus.idle,
    };
  }

  String get wireValue => switch (this) {
        VibeKvmStatus.idle => 'idle',
        VibeKvmStatus.connecting => 'connecting',
        VibeKvmStatus.activeLocal => 'active_local',
        VibeKvmStatus.activeRemote => 'active_remote',
        VibeKvmStatus.paused => 'paused',
        VibeKvmStatus.error => 'error',
      };
}

enum VibeKvmFocus {
  local,
  remote;

  static VibeKvmFocus fromWire(String? raw) {
    return raw?.trim().toLowerCase() == 'remote'
        ? VibeKvmFocus.remote
        : VibeKvmFocus.local;
  }

  String get wireValue => this == VibeKvmFocus.remote ? 'remote' : 'local';
}

enum VibeKvmEdge {
  left,
  right,
  top,
  bottom;

  static VibeKvmEdge fromWire(String? raw) {
    return switch (raw?.trim().toLowerCase()) {
      'left' => VibeKvmEdge.left,
      'top' => VibeKvmEdge.top,
      'bottom' => VibeKvmEdge.bottom,
      _ => VibeKvmEdge.right,
    };
  }

  String get wireValue => switch (this) {
        VibeKvmEdge.left => 'left',
        VibeKvmEdge.right => 'right',
        VibeKvmEdge.top => 'top',
        VibeKvmEdge.bottom => 'bottom',
      };

  VibeKvmEdge get opposite => switch (this) {
        VibeKvmEdge.left => VibeKvmEdge.right,
        VibeKvmEdge.right => VibeKvmEdge.left,
        VibeKvmEdge.top => VibeKvmEdge.bottom,
        VibeKvmEdge.bottom => VibeKvmEdge.top,
      };
}

@immutable
class VibeKvmDisplay {
  const VibeKvmDisplay({
    required this.displayId,
    required this.x,
    required this.y,
    required this.width,
    required this.height,
    this.isPrimary = false,
  });

  factory VibeKvmDisplay.fromJson(Map<String, dynamic> json) {
    return VibeKvmDisplay(
      displayId: (json['display_id'] as num?)?.toInt() ?? 0,
      x: (json['x'] as num?)?.toInt() ?? 0,
      y: (json['y'] as num?)?.toInt() ?? 0,
      width: math.max(0, (json['width'] as num?)?.toInt() ?? 0),
      height: math.max(0, (json['height'] as num?)?.toInt() ?? 0),
      isPrimary: json['is_primary'] == true,
    );
  }

  final int displayId;
  final int x;
  final int y;
  final int width;
  final int height;
  final bool isPrimary;

  bool get isValid => width > 0 && height > 0;
  int get left => x;
  int get right => x + width;
  int get top => y;
  int get bottom => y + height;

  String get resolutionText => '$width × $height';

  Map<String, dynamic> toJson() => {
        'display_id': displayId,
        'x': x,
        'y': y,
        'width': width,
        'height': height,
        'is_primary': isPrimary,
      };

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is VibeKvmDisplay &&
        other.displayId == displayId &&
        other.x == x &&
        other.y == y &&
        other.width == width &&
        other.height == height &&
        other.isPrimary == isPrimary;
  }

  @override
  int get hashCode => Object.hash(displayId, x, y, width, height, isPrimary);
}

@immutable
class VibeKvmHotkey {
  const VibeKvmHotkey({
    required this.keycode,
    this.control = false,
    this.option = false,
    this.command = false,
    this.shift = false,
  });

  factory VibeKvmHotkey.fromJson(Map<String, dynamic> json) {
    return VibeKvmHotkey(
      keycode: (json['keycode'] as num?)?.toInt() ?? 0,
      control: json['control'] == true,
      option: json['option'] == true,
      command: json['command'] == true,
      shift: json['shift'] == true,
    );
  }

  final int keycode;
  final bool control;
  final bool option;
  final bool command;
  final bool shift;

  bool get hasModifier => control || option || command || shift;

  /// Exact mirror of Rust `KvmHotkeyConfig::is_forbidden_escape()`:
  /// rejects `⌃⌥⌘Esc` (with or without Shift) and bare `Esc`.
  bool get isForbiddenEscape {
    if (keycode != kMacVkEscape) return false;
    final isHardCombo = control && option && command;
    final isBareEsc = !control && !option && !command && !shift;
    return isHardCombo || isBareEsc;
  }

  List<String> get keycapTokens {
    final tokens = <String>[];
    if (control) tokens.add('Ctrl');
    if (option) tokens.add('Opt');
    if (command) tokens.add('Cmd');
    if (shift) tokens.add('Shift');
    tokens.add(vibeKvmMacKeyCodeLabel(keycode));
    return tokens;
  }

  String get compactLabel {
    final buf = StringBuffer();
    if (control) buf.write('⌃');
    if (option) buf.write('⌥');
    if (command) buf.write('⌘');
    if (shift) buf.write('⇧');
    buf.write(vibeKvmMacKeyCodeCompactLabel(keycode));
    return buf.toString();
  }

  Map<String, dynamic> toJson() => {
        'keycode': keycode,
        'control': control,
        'option': option,
        'command': command,
        'shift': shift,
      };

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is VibeKvmHotkey &&
        other.keycode == keycode &&
        other.control == control &&
        other.option == option &&
        other.command == command &&
        other.shift == shift;
  }

  @override
  int get hashCode => Object.hash(keycode, control, option, command, shift);
}

@immutable
class VibeKvmLayoutConfig {
  const VibeKvmLayoutConfig({
    this.targetDisplayId,
    this.edge = VibeKvmEdge.right,
    this.edgeSwitchEnabled = true,
    this.cornerDeadzonePx = kDefaultVibeKvmCornerDeadzonePx,
    this.edgePushThresholdPx = kDefaultVibeKvmEdgePushThresholdPx,
    this.dwellMs = kDefaultVibeKvmDwellMs,
    this.toggleHotkey = kDefaultVibeKvmToggleHotkey,
    this.scrollInvert = false,
    this.scrollMultiplier = 1.0,
  });

  factory VibeKvmLayoutConfig.fromJson(Map<String, dynamic> json) {
    final rawHotkey = json['toggle_hotkey'];
    VibeKvmHotkey? hotkey;
    if (rawHotkey is Map) {
      final parsed =
          VibeKvmHotkey.fromJson(Map<String, dynamic>.from(rawHotkey));
      if (!parsed.isForbiddenEscape) {
        hotkey = parsed;
      }
    }
    final rawMult = (json['scroll_multiplier'] as num?)?.toDouble() ?? 1.0;
    return VibeKvmLayoutConfig(
      targetDisplayId: (json['target_display_id'] as num?)?.toInt(),
      edge: VibeKvmEdge.fromWire(json['edge']?.toString()),
      edgeSwitchEnabled: json['edge_switch_enabled'] != false,
      cornerDeadzonePx: ((json['corner_deadzone_px'] as num?)?.toInt() ??
              kDefaultVibeKvmCornerDeadzonePx)
          .clamp(0, 300),
      edgePushThresholdPx: ((json['edge_push_threshold_px'] as num?)?.toInt() ??
              kDefaultVibeKvmEdgePushThresholdPx)
          .clamp(1, 200),
      dwellMs: ((json['dwell_ms'] as num?)?.toInt() ?? kDefaultVibeKvmDwellMs)
          .clamp(0, 2000),
      toggleHotkey: hotkey,
      scrollInvert: json['scroll_invert'] == true,
      scrollMultiplier:
          rawMult.isFinite ? rawMult.clamp(0.25, 4.0) : 1.0,
    );
  }

  final int? targetDisplayId;
  final VibeKvmEdge edge;
  final bool edgeSwitchEnabled;
  final int cornerDeadzonePx;
  final int edgePushThresholdPx;
  final int dwellMs;
  final VibeKvmHotkey? toggleHotkey;
  final bool scrollInvert;
  final double scrollMultiplier;

  VibeKvmLayoutConfig sanitized() {
    final safeHotkey = (toggleHotkey != null && !toggleHotkey!.isForbiddenEscape)
        ? toggleHotkey
        : null;
    final safeMult =
        scrollMultiplier.isFinite ? scrollMultiplier.clamp(0.25, 4.0) : 1.0;
    return VibeKvmLayoutConfig(
      targetDisplayId: targetDisplayId,
      edge: edge,
      edgeSwitchEnabled: edgeSwitchEnabled,
      cornerDeadzonePx: cornerDeadzonePx.clamp(0, 300),
      edgePushThresholdPx: edgePushThresholdPx.clamp(1, 200),
      dwellMs: dwellMs.clamp(0, 2000),
      toggleHotkey: safeHotkey,
      scrollInvert: scrollInvert,
      scrollMultiplier: safeMult,
    );
  }

  VibeKvmLayoutConfig copyWith({
    int? targetDisplayId,
    bool clearTargetDisplayId = false,
    VibeKvmEdge? edge,
    bool? edgeSwitchEnabled,
    int? cornerDeadzonePx,
    int? edgePushThresholdPx,
    int? dwellMs,
    VibeKvmHotkey? toggleHotkey,
    bool clearToggleHotkey = false,
    bool? scrollInvert,
    double? scrollMultiplier,
  }) {
    return VibeKvmLayoutConfig(
      targetDisplayId: clearTargetDisplayId
          ? null
          : (targetDisplayId ?? this.targetDisplayId),
      edge: edge ?? this.edge,
      edgeSwitchEnabled: edgeSwitchEnabled ?? this.edgeSwitchEnabled,
      cornerDeadzonePx: cornerDeadzonePx ?? this.cornerDeadzonePx,
      edgePushThresholdPx: edgePushThresholdPx ?? this.edgePushThresholdPx,
      dwellMs: dwellMs ?? this.dwellMs,
      toggleHotkey: clearToggleHotkey
          ? null
          : (toggleHotkey ?? this.toggleHotkey),
      scrollInvert: scrollInvert ?? this.scrollInvert,
      scrollMultiplier: scrollMultiplier ?? this.scrollMultiplier,
    ).sanitized();
  }

  Map<String, dynamic> toJson({String? peerId}) => {
        if (peerId != null && peerId.trim().isNotEmpty) 'peer_id': peerId,
        'target_display_id': targetDisplayId,
        'edge': edge.wireValue,
        'edge_switch_enabled': edgeSwitchEnabled,
        'corner_deadzone_px': cornerDeadzonePx,
        'edge_push_threshold_px': edgePushThresholdPx,
        'dwell_ms': dwellMs,
        'toggle_hotkey': toggleHotkey?.toJson(),
        'scroll_invert': scrollInvert,
        'scroll_multiplier': scrollMultiplier,
      };

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is VibeKvmLayoutConfig &&
        other.targetDisplayId == targetDisplayId &&
        other.edge == edge &&
        other.edgeSwitchEnabled == edgeSwitchEnabled &&
        other.cornerDeadzonePx == cornerDeadzonePx &&
        other.edgePushThresholdPx == edgePushThresholdPx &&
        other.dwellMs == dwellMs &&
        other.toggleHotkey == toggleHotkey &&
        other.scrollInvert == scrollInvert &&
        (other.scrollMultiplier - scrollMultiplier).abs() < 0.001;
  }

  @override
  int get hashCode => Object.hash(
        targetDisplayId,
        edge,
        edgeSwitchEnabled,
        cornerDeadzonePx,
        edgePushThresholdPx,
        dwellMs,
        toggleHotkey,
        scrollInvert,
        (scrollMultiplier * 100).round(),
      );
}

enum VibeKvmDragDirection {
  outgoing,
  incoming;

  static VibeKvmDragDirection fromWire(String? raw) {
    return raw?.trim().toLowerCase() == 'incoming'
        ? VibeKvmDragDirection.incoming
        : VibeKvmDragDirection.outgoing;
  }

  String get wireValue =>
      this == VibeKvmDragDirection.incoming ? 'incoming' : 'outgoing';
}

enum VibeKvmDragPhase {
  preparing,
  transferring,
  dragging,
  completed,
  cancelled,
  error;

  static VibeKvmDragPhase fromWire(String? raw) {
    return switch (raw?.trim().toLowerCase()) {
      'preparing' => VibeKvmDragPhase.preparing,
      'transferring' => VibeKvmDragPhase.transferring,
      'dragging' => VibeKvmDragPhase.dragging,
      'completed' => VibeKvmDragPhase.completed,
      'cancelled' => VibeKvmDragPhase.cancelled,
      'error' => VibeKvmDragPhase.error,
      _ => VibeKvmDragPhase.preparing,
    };
  }

  String get wireValue => switch (this) {
        VibeKvmDragPhase.preparing => 'preparing',
        VibeKvmDragPhase.transferring => 'transferring',
        VibeKvmDragPhase.dragging => 'dragging',
        VibeKvmDragPhase.completed => 'completed',
        VibeKvmDragPhase.cancelled => 'cancelled',
        VibeKvmDragPhase.error => 'error',
      };

  bool get isActive =>
      this == VibeKvmDragPhase.preparing ||
      this == VibeKvmDragPhase.transferring ||
      this == VibeKvmDragPhase.dragging;

  bool get isTerminal =>
      this == VibeKvmDragPhase.completed ||
      this == VibeKvmDragPhase.cancelled ||
      this == VibeKvmDragPhase.error;
}

@immutable
class VibeKvmDragProgress {
  const VibeKvmDragProgress({
    required this.dragId,
    this.direction = VibeKvmDragDirection.outgoing,
    this.phase = VibeKvmDragPhase.preparing,
    this.fileCount = 0,
    this.primaryFileName = '',
    this.bytesTransferred = 0,
    this.totalBytes = 0,
    this.speedBps = 0,
    this.eagerTransfer = true,
    this.errorCode,
  });

  factory VibeKvmDragProgress.fromJson(Map<String, dynamic> json) {
    return VibeKvmDragProgress(
      dragId: (json['drag_id']?.toString() ?? '').trim(),
      direction: VibeKvmDragDirection.fromWire(json['direction']?.toString()),
      phase: VibeKvmDragPhase.fromWire(json['phase']?.toString()),
      fileCount: math.max(0, (json['file_count'] as num?)?.toInt() ?? 0),
      primaryFileName: (json['primary_file_name']?.toString() ?? '').trim(),
      bytesTransferred:
          math.max(0, (json['bytes_transferred'] as num?)?.toInt() ?? 0),
      totalBytes: math.max(0, (json['total_bytes'] as num?)?.toInt() ?? 0),
      speedBps: math.max(0, (json['speed_bps'] as num?)?.toInt() ?? 0),
      eagerTransfer: json['eager_transfer'] != false,
      errorCode: _nonEmptyString(json['error_code']),
    );
  }

  final String dragId;
  final VibeKvmDragDirection direction;
  final VibeKvmDragPhase phase;
  final int fileCount;
  final String primaryFileName;
  final int bytesTransferred;
  final int totalBytes;
  final int speedBps;
  final bool eagerTransfer;
  final String? errorCode;

  double get fraction {
    if (totalBytes <= 0) {
      return phase == VibeKvmDragPhase.completed ? 1.0 : 0.0;
    }
    return (bytesTransferred / totalBytes).clamp(0.0, 1.0);
  }

  bool get isActive => phase.isActive;
  bool get isTerminal => phase.isTerminal;

  Map<String, dynamic> toJson() => {
        'drag_id': dragId,
        'direction': direction.wireValue,
        'phase': phase.wireValue,
        'file_count': fileCount,
        'primary_file_name': primaryFileName,
        'bytes_transferred': bytesTransferred,
        'total_bytes': totalBytes,
        'speed_bps': speedBps,
        'eager_transfer': eagerTransfer,
        'error_code': errorCode,
      };

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is VibeKvmDragProgress &&
        other.dragId == dragId &&
        other.direction == direction &&
        other.phase == phase &&
        other.fileCount == fileCount &&
        other.primaryFileName == primaryFileName &&
        other.bytesTransferred == bytesTransferred &&
        other.totalBytes == totalBytes &&
        other.speedBps == speedBps &&
        other.eagerTransfer == eagerTransfer &&
        other.errorCode == errorCode;
  }

  @override
  int get hashCode => Object.hash(
        dragId,
        direction,
        phase,
        fileCount,
        primaryFileName,
        bytesTransferred,
        totalBytes,
        speedBps,
        eagerTransfer,
        errorCode,
      );
}

@immutable
class VibeKvmState {
  const VibeKvmState({
    this.status = VibeKvmStatus.idle,
    this.peerId = '',
    this.peerName = '',
    this.focus = VibeKvmFocus.local,
    this.route = '',
    this.rttMs,
    this.localDisplays = const [],
    this.remoteDisplays = const [],
    this.layout = const VibeKvmLayoutConfig(),
    this.dragProgress,
    this.errorCode,
    this.errorMessage,
    this.needsPassword = false,
    this.lastFocusReason,
  });

  factory VibeKvmState.fromJson(Map<String, dynamic> json) {
    List<VibeKvmDisplay> parseDisplays(dynamic raw) {
      if (raw is! List) return const [];
      return raw
          .whereType<Map>()
          .map((e) => VibeKvmDisplay.fromJson(Map<String, dynamic>.from(e)))
          .where((d) => d.isValid)
          .toList(growable: false);
    }

    final rawLayout = json['layout'];
    final layout = rawLayout is Map
        ? VibeKvmLayoutConfig.fromJson(Map<String, dynamic>.from(rawLayout))
        : const VibeKvmLayoutConfig();

    final rawDragProgress = json['drag_progress'];
    final dragProgress = rawDragProgress is Map
        ? VibeKvmDragProgress.fromJson(
            Map<String, dynamic>.from(rawDragProgress),
          )
        : null;

    final status = VibeKvmStatus.fromWire(json['status']?.toString());
    return VibeKvmState(
      status: status,
      peerId: (json['peer_id']?.toString() ?? '').trim(),
      peerName: (json['peer_name']?.toString() ?? '').trim(),
      focus: status == VibeKvmStatus.activeRemote
          ? VibeKvmFocus.remote
          : VibeKvmFocus.fromWire(json['focus']?.toString()),
      route: (json['route']?.toString() ?? '').trim().toLowerCase(),
      rttMs: (json['rtt_ms'] as num?)?.toInt(),
      localDisplays: parseDisplays(json['local_displays']),
      remoteDisplays: parseDisplays(json['remote_displays']),
      layout: layout,
      dragProgress: dragProgress,
      errorCode: _nonEmptyString(json['error_code']),
      errorMessage: _nonEmptyString(json['error_message']),
      needsPassword: json['needs_password'] == true,
      lastFocusReason: _nonEmptyString(json['last_focus_reason']),
    );
  }

  final VibeKvmStatus status;
  final String peerId;
  final String peerName;
  final VibeKvmFocus focus;
  final String route;
  final int? rttMs;
  final List<VibeKvmDisplay> localDisplays;
  final List<VibeKvmDisplay> remoteDisplays;
  final VibeKvmLayoutConfig layout;
  final VibeKvmDragProgress? dragProgress;
  final String? errorCode;
  final String? errorMessage;
  final bool needsPassword;
  final String? lastFocusReason;

  bool get isRunning =>
      status == VibeKvmStatus.connecting ||
      status == VibeKvmStatus.activeLocal ||
      status == VibeKvmStatus.activeRemote ||
      status == VibeKvmStatus.paused;

  bool get isConnected =>
      status == VibeKvmStatus.activeLocal ||
      status == VibeKvmStatus.activeRemote ||
      status == VibeKvmStatus.paused;

  bool get isActiveRemote => status == VibeKvmStatus.activeRemote;

  bool get isThunderbolt => route == 'thunderbolt';

  bool isForPeer(String candidatePeerId) {
    final a = trimID(peerId);
    final b = trimID(candidatePeerId);
    return a.isNotEmpty && a == b;
  }

  bool isRunningForPeer(String candidatePeerId) =>
      isRunning && isForPeer(candidatePeerId);

  VibeKvmState copyWith({
    VibeKvmStatus? status,
    String? peerId,
    String? peerName,
    VibeKvmFocus? focus,
    String? route,
    int? rttMs,
    bool clearRtt = false,
    List<VibeKvmDisplay>? localDisplays,
    List<VibeKvmDisplay>? remoteDisplays,
    VibeKvmLayoutConfig? layout,
    VibeKvmDragProgress? dragProgress,
    bool clearDragProgress = false,
    String? errorCode,
    bool clearError = false,
    String? errorMessage,
    bool? needsPassword,
    String? lastFocusReason,
    bool clearLastFocusReason = false,
  }) {
    return VibeKvmState(
      status: status ?? this.status,
      peerId: peerId ?? this.peerId,
      peerName: peerName ?? this.peerName,
      focus: focus ?? this.focus,
      route: route ?? this.route,
      rttMs: clearRtt ? null : (rttMs ?? this.rttMs),
      localDisplays: localDisplays ?? this.localDisplays,
      remoteDisplays: remoteDisplays ?? this.remoteDisplays,
      layout: layout ?? this.layout,
      dragProgress: clearDragProgress
          ? null
          : (dragProgress ?? this.dragProgress),
      errorCode: clearError ? null : (errorCode ?? this.errorCode),
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      needsPassword: needsPassword ?? this.needsPassword,
      lastFocusReason: clearLastFocusReason
          ? null
          : (lastFocusReason ?? this.lastFocusReason),
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is VibeKvmState &&
        other.status == status &&
        other.peerId == peerId &&
        other.peerName == peerName &&
        other.focus == focus &&
        other.route == route &&
        other.rttMs == rttMs &&
        listEquals(other.localDisplays, localDisplays) &&
        listEquals(other.remoteDisplays, remoteDisplays) &&
        other.layout == layout &&
        other.dragProgress == dragProgress &&
        other.errorCode == errorCode &&
        other.errorMessage == errorMessage &&
        other.needsPassword == needsPassword &&
        other.lastFocusReason == lastFocusReason;
  }

  @override
  int get hashCode => Object.hash(
        status,
        peerId,
        peerName,
        focus,
        route,
        rttMs,
        Object.hashAll(localDisplays),
        Object.hashAll(remoteDisplays),
        layout,
        dragProgress,
        errorCode,
        errorMessage,
        needsPassword,
        lastFocusReason,
      );
}

String? _nonEmptyString(dynamic raw) {
  final s = raw?.toString().trim() ?? '';
  return s.isEmpty ? null : s;
}

/// Resolved open outer edge segment of a display (with corner deadzone applied),
/// mirroring `src/vibe_kvm/geometry.rs` so the UI canvas and native macOS 3px
/// breathing glow band align pixel-for-pixel with the Rust edge trigger.
@immutable
class VibeKvmOpenEdgeSegment {
  const VibeKvmOpenEdgeSegment({
    required this.display,
    required this.edge,
    required this.rawStart,
    required this.rawEnd,
    required this.activeStart,
    required this.activeEnd,
    required this.effectiveDeadzonePx,
  });

  final VibeKvmDisplay display;
  final VibeKvmEdge edge;
  final int rawStart;
  final int rawEnd;
  final int activeStart;
  final int activeEnd;
  final int effectiveDeadzonePx;

  bool get isVertical =>
      edge == VibeKvmEdge.left || edge == VibeKvmEdge.right;
}

/// Checks if [display]'s [edge] has at least one open exterior span (not
/// entirely covered by an adjacent or outward local display).
bool isVibeKvmDisplayEdgeOpen(
  List<VibeKvmDisplay> displays,
  VibeKvmDisplay display,
  VibeKvmEdge edge,
) {
  return computeVibeKvmOpenEdgeSegment(
        displays,
        targetDisplayId: display.displayId,
        edge: edge,
        cornerDeadzonePx: 0,
      ) !=
      null;
}

/// Resolves the target display from [displays] by [targetDisplayId], falling
/// back to the primary display or first valid display.
VibeKvmDisplay? resolveVibeKvmTargetDisplay(
  List<VibeKvmDisplay> displays,
  int? targetDisplayId,
) {
  final valid = displays.where((d) => d.isValid).toList(growable: false);
  if (valid.isEmpty) return null;
  if (targetDisplayId != null) {
    for (final d in valid) {
      if (d.displayId == targetDisplayId) return d;
    }
  }
  for (final d in valid) {
    if (d.isPrimary) return d;
  }
  return valid.first;
}

/// Computes the longest open outer edge segment on the target display,
/// subtracting adjacent internal seams & outward displays and clamping the
/// corner deadzone identically to `src/vibe_kvm/geometry.rs`.
VibeKvmOpenEdgeSegment? computeVibeKvmOpenEdgeSegment(
  List<VibeKvmDisplay> displays, {
  required int? targetDisplayId,
  required VibeKvmEdge edge,
  int cornerDeadzonePx = kDefaultVibeKvmCornerDeadzonePx,
}) {
  final valid = displays.where((d) => d.isValid).toList(growable: false);
  final target = resolveVibeKvmTargetDisplay(valid, targetDisplayId);
  if (target == null) return null;

  const seamTol = 1;
  final isVertical = edge == VibeKvmEdge.left || edge == VibeKvmEdge.right;
  final rawStart = isVertical ? target.top : target.left;
  final rawEnd = isVertical ? target.bottom : target.right;
  if (rawEnd <= rawStart) return null;

  final blocked = <(int, int)>[];
  for (final other in valid) {
    if (other.displayId == target.displayId) continue;
    final adjacentOrOutward = switch (edge) {
      VibeKvmEdge.left => other.right <= target.left + seamTol,
      VibeKvmEdge.right => other.left >= target.right - seamTol,
      VibeKvmEdge.top => other.bottom <= target.top + seamTol,
      VibeKvmEdge.bottom => other.top >= target.bottom - seamTol,
    };
    if (!adjacentOrOutward) continue;
    final oStart = isVertical ? other.top : other.left;
    final oEnd = isVertical ? other.bottom : other.right;
    final bStart = math.max(rawStart, oStart);
    final bEnd = math.min(rawEnd, oEnd);
    if (bEnd > bStart) {
      blocked.add((bStart, bEnd));
    }
  }

  blocked.sort((a, b) => a.$1.compareTo(b.$1));
  final openSpans = <(int, int)>[];
  var cursor = rawStart;
  for (final (bStart, bEnd) in blocked) {
    if (bStart > cursor) {
      openSpans.add((cursor, bStart));
    }
    if (bEnd > cursor) {
      cursor = bEnd;
    }
  }
  if (rawEnd > cursor) {
    openSpans.add((cursor, rawEnd));
  }
  if (openSpans.isEmpty) return null;

  openSpans.sort((a, b) => (b.$2 - b.$1).compareTo(a.$2 - a.$1));
  final best = openSpans.first;
  final spanLen = best.$2 - best.$1;
  if (spanLen <= 0) return null;

  final clampedDeadzone = cornerDeadzonePx <= 0
      ? 0
      : math.min(cornerDeadzonePx, spanLen ~/ 6);
  final activeStart = best.$1 + clampedDeadzone;
  final activeEnd = best.$2 - clampedDeadzone;
  if (activeEnd <= activeStart) {
    return VibeKvmOpenEdgeSegment(
      display: target,
      edge: edge,
      rawStart: best.$1,
      rawEnd: best.$2,
      activeStart: best.$1,
      activeEnd: best.$2,
      effectiveDeadzonePx: 0,
    );
  }
  return VibeKvmOpenEdgeSegment(
    display: target,
    edge: edge,
    rawStart: best.$1,
    rawEnd: best.$2,
    activeStart: activeStart,
    activeEnd: activeEnd,
    effectiveDeadzonePx: clampedDeadzone,
  );
}

/// Formats a compact device abbreviation for the macOS menu bar (`→ MBP`).
String formatVibeKvmShortPeerName(String rawName) {
  final trimmed = rawName.trim();
  if (trimmed.isEmpty) return 'Mac';
  final lower = trimmed.toLowerCase();
  if (lower.contains('macbook pro') || lower.contains('mbp')) return 'MBP';
  if (lower.contains('macbook air') || lower.contains('mba')) return 'MBA';
  if (lower.contains('mac studio')) return 'Studio';
  if (lower.contains('mac mini')) return 'Mini';
  if (lower.contains('imac')) return 'iMac';
  if (trimmed.length <= 8) return trimmed;
  return '${trimmed.substring(0, 7)}…';
}

/// Formats localized route + RTT text (e.g. `LAN 11 ms`, `⚡ 雷雳 0 ms`).
String formatVibeKvmRouteLabel(
  VibeStrings l10n,
  String route,
  int? rttMs,
) {
  final r = route.trim().toLowerCase();
  if (r.isEmpty) return '';
  if (rttMs != null && rttMs >= 0) {
    return switch (r) {
      'thunderbolt' => l10n.kvmRouteThunderbolt(rttMs),
      'lan' => l10n.kvmRouteLan(rttMs),
      'p2p' => l10n.kvmRouteP2p(rttMs),
      'relay' => l10n.kvmRouteRelay(rttMs),
      _ => '$r $rttMs ms',
    };
  }
  return switch (r) {
    'thunderbolt' => l10n.kvmRouteThunderboltNoRtt,
    'lan' => l10n.kvmRouteLanNoRtt,
    'p2p' => l10n.kvmRouteP2pNoRtt,
    'relay' => l10n.kvmRouteRelayNoRtt,
    _ => r,
  };
}

/// Maps Rust KVM error codes to localized bilingual user messages.
String formatVibeKvmErrorMessage(VibeStrings l10n, VibeKvmState state) {
  return switch (state.errorCode) {
    'accessibility_permission_required' => l10n.kvmErrorAccessibilityRequired,
    'event_tap_failed' => l10n.kvmErrorEventTapFailed,
    'disconnected' => l10n.kvmErrorDisconnected,
    'heartbeat_timeout' => l10n.kvmErrorHeartbeatTimeout,
    'tap_disabled' => l10n.kvmErrorTapDisabled,
    'peer_unsupported' => l10n.kvmErrorPeerUnsupported,
    _ => (state.errorMessage?.trim().isNotEmpty ?? false)
        ? state.errorMessage!.trim()
        : l10n.kvmErrorSessionFailed,
  };
}

/// Maps K4 cross-edge native file drag error codes to localized bilingual strings.
String formatVibeKvmDragError(VibeStrings l10n, String? errorCode) {
  return switch (errorCode?.trim()) {
    'drag_too_many_files' => l10n.kvmDragErrorTooManyFiles,
    'drag_size_exceeded' => l10n.kvmDragErrorSizeExceeded,
    'drag_folder_too_large' => l10n.kvmDragErrorFolderTooLarge,
    'drag_symlink_rejected' => l10n.kvmDragErrorSymlinkRejected,
    'drag_permission_denied' => l10n.kvmDragErrorPermissionDenied,
    'drag_cancelled' => l10n.kvmDragErrorCancelled,
    'drag_failed' => l10n.kvmDragErrorFailed,
    _ => l10n.kvmDragErrorFailed,
  };
}

/// Formats bytes-per-second throughput for the K6 large-file drag overlay.
String formatVibeKvmTransferSpeed(int speedBps) {
  if (speedBps <= 0) return '';
  const int mib = 1024 * 1024;
  if (speedBps < mib) {
    return '${(speedBps / 1024).round()} KB/s';
  }
  if (speedBps < 100 * mib) {
    return '${(speedBps / mib).toStringAsFixed(1)} MB/s';
  }
  return '${(speedBps / mib).round()} MB/s';
}

String _formatVibeKvmSingleBytes(int bytes) {
  const int kib = 1024;
  const int mib = 1024 * 1024;
  const int gib = 1024 * 1024 * 1024;
  if (bytes >= gib) {
    final gb = bytes / gib;
    return gb >= 10
        ? '${gb.toStringAsFixed(1)} GB'
        : '${gb.toStringAsFixed(2)} GB';
  }
  if (bytes >= mib) {
    final mb = bytes / mib;
    return mb >= 10 ? '${mb.round()} MB' : '${mb.toStringAsFixed(1)} MB';
  }
  if (bytes >= kib) {
    return '${(bytes / kib).round()} KB';
  }
  return '$bytes B';
}

/// Formats compact byte transfer progress (e.g. `124 / 320 MB`, `512 KB / 1.2 MB`).
String formatVibeKvmByteProgress(int transferred, int total) {
  if (total <= 0) return '';
  final safeTransferred = transferred.clamp(0, total);
  const int kib = 1024;
  const int mib = 1024 * 1024;
  const int gib = 1024 * 1024 * 1024;

  if (total >= gib && safeTransferred >= gib) {
    final tGb = safeTransferred / gib;
    final totGb = total / gib;
    final fmtT =
        tGb >= 10 ? tGb.toStringAsFixed(1) : tGb.toStringAsFixed(2);
    final fmtTot =
        totGb >= 10 ? totGb.toStringAsFixed(1) : totGb.toStringAsFixed(2);
    return '$fmtT / $fmtTot GB';
  }
  if (total >= mib && total < gib && safeTransferred >= mib) {
    final tMb = safeTransferred / mib;
    final totMb = total / mib;
    final fmtT = totMb >= 10 ? '${tMb.round()}' : tMb.toStringAsFixed(1);
    final fmtTot = totMb >= 10 ? '${totMb.round()}' : totMb.toStringAsFixed(1);
    return '$fmtT / $fmtTot MB';
  }
  if (total >= kib && total < mib && safeTransferred >= kib) {
    return '${(safeTransferred / kib).round()} / ${(total / kib).round()} KB';
  }
  return '${_formatVibeKvmSingleBytes(safeTransferred)} / ${_formatVibeKvmSingleBytes(total)}';
}

/// Formats localized route badge for the drag progress floating bar.
String formatVibeKvmRouteTag(VibeStrings l10n, String route) {
  return switch (route.trim().toLowerCase()) {
    'thunderbolt' => l10n.kvmDragRouteTagThunderbolt,
    'lan' => l10n.kvmDragRouteTagLan,
    'p2p' => l10n.kvmDragRouteTagP2p,
    'relay' => l10n.kvmDragRouteTagRelay,
    _ => '',
  };
}

/// Formats the title line for the drag progress floating bar.
String formatVibeKvmDragTitle(VibeStrings l10n, VibeKvmDragProgress dp) {
  final primary = dp.primaryFileName.trim();
  if (primary.isEmpty) {
    return l10n.kvmDragPhaseTransferring;
  }
  if (dp.fileCount > 1) {
    return l10n.kvmDragMultiFileTitle(primary, dp.fileCount);
  }
  return primary;
}

/// Injectable platform bridge so [VibeKvmController] is 100% unit-testable
/// without native FFI or AppKit MethodChannels.
abstract interface class VibeKvmBridge {
  bool get isSupported;
  Future<String> getStateJson();
  Future<String> getLocalDisplaysJson();
  Future<String> getOption(String key);
  Future<void> setOption(String key, String value);
  String getLocalOption(String key);
  Future<void> setLocalOption(String key, String value);
  Future<void> sendCommand(String key, String value);
  void registerStateListener(void Function(Map<String, dynamic> evt) onEvent);
  void unregisterStateListener();
  Future<void> updateNativeStatusBar(Map<String, dynamic> payload);
  Future<void> showNativeEdgeGlow(Map<String, dynamic> payload);
  Future<void> hideNativeEdgeGlow(Map<String, dynamic> payload);
  Future<bool> triggerNativeDragSession(Map<String, dynamic> payload);
  Future<void> cancelNativeDragSession([String dragId = '']);
  Future<void> updateNativeDragProgress(Map<String, dynamic> payload);
  Future<void> hideNativeDragProgress();
}

/// Production bridge using existing `bind.mainGetCommon` / `bind.mainSetCommon`
/// / `platformFFI.registerEventHandler` and the macOS `viberemote/host`
/// `MethodChannel` (zero new FRB exports).
class RustVibeKvmBridge implements VibeKvmBridge {
  RustVibeKvmBridge({String listenerKey = 'vibe_kvm_controller'})
      : _listenerKey = listenerKey;

  static const MethodChannel _macHostChannel = MethodChannel('viberemote/host');

  final String _listenerKey;

  @override
  bool get isSupported => isMacOS && !isWeb;

  @override
  Future<String> getStateJson() async {
    if (!isSupported) return '{}';
    try {
      return await bind.mainGetCommon(key: 'kvm_get_state');
    } catch (_) {
      return '{}';
    }
  }

  @override
  Future<String> getLocalDisplaysJson() async {
    if (!isSupported) return '[]';
    try {
      return await bind.mainGetCommon(key: 'kvm_get_local_displays');
    } catch (_) {
      return '[]';
    }
  }

  @override
  Future<String> getOption(String key) async {
    if (!isSupported) return '';
    try {
      return await bind.mainGetOption(key: key);
    } catch (_) {
      return '';
    }
  }

  @override
  Future<void> setOption(String key, String value) async {
    if (!isSupported) return;
    try {
      await bind.mainSetOption(key: key, value: value);
    } catch (_) {}
  }

  @override
  String getLocalOption(String key) {
    if (!isSupported) return '';
    try {
      return bind.mainGetLocalOption(key: key);
    } catch (_) {
      return '';
    }
  }

  @override
  Future<void> setLocalOption(String key, String value) async {
    if (!isSupported) return;
    try {
      await bind.mainSetLocalOption(key: key, value: value);
    } catch (_) {}
  }

  @override
  Future<void> sendCommand(String key, String value) async {
    if (!isSupported) return;
    try {
      await bind.mainSetCommon(key: key, value: value);
    } catch (_) {}
  }

  @override
  void registerStateListener(void Function(Map<String, dynamic> evt) onEvent) {
    if (!isSupported) return;
    try {
      platformFFI.registerEventHandler(
        kVibeKvmStateEventName,
        _listenerKey,
        (evt) async => onEvent(evt),
        replace: true,
      );
    } catch (_) {}
  }

  @override
  void unregisterStateListener() {
    if (!isSupported) return;
    try {
      platformFFI.unregisterEventHandler(kVibeKvmStateEventName, _listenerKey);
    } catch (_) {}
  }

  @override
  Future<void> updateNativeStatusBar(Map<String, dynamic> payload) async {
    if (!isSupported) return;
    try {
      await _macHostChannel.invokeMethod<dynamic>('kvmUpdateStatusBar', payload);
    } catch (_) {}
  }

  @override
  Future<void> showNativeEdgeGlow(Map<String, dynamic> payload) async {
    if (!isSupported) return;
    try {
      await _macHostChannel.invokeMethod<dynamic>('kvmShowEdgeGlow', payload);
    } catch (_) {}
  }

  @override
  Future<void> hideNativeEdgeGlow(Map<String, dynamic> payload) async {
    if (!isSupported) return;
    try {
      await _macHostChannel.invokeMethod<dynamic>('kvmHideEdgeGlow', payload);
    } catch (_) {}
  }

  @override
  Future<bool> triggerNativeDragSession(Map<String, dynamic> payload) async {
    if (!isSupported) return false;
    try {
      final ok = await _macHostChannel.invokeMethod<dynamic>(
        'kvmTriggerLocalDragSession',
        payload,
      );
      return ok == true;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> cancelNativeDragSession([String dragId = '']) async {
    if (!isSupported) return;
    try {
      await _macHostChannel.invokeMethod<dynamic>(
        'kvmCancelLocalDragSession',
        {'dragId': dragId},
      );
    } catch (_) {}
  }

  @override
  Future<void> updateNativeDragProgress(Map<String, dynamic> payload) async {
    if (!isSupported) return;
    try {
      await _macHostChannel.invokeMethod<dynamic>(
        'kvmUpdateDragProgress',
        payload,
      );
    } catch (_) {}
  }

  @override
  Future<void> hideNativeDragProgress() async {
    if (!isSupported) return;
    try {
      await _macHostChannel.invokeMethod<dynamic>('kvmHideDragProgress');
    } catch (_) {}
  }
}

/// Live state controller for cross-Mac Input Share (K3 / K4 / K6).
///
/// Subscribes to Rust `kvm_state` global events, persists per-peer layouts in
/// `vibe-kvm-config-json`, caches last-seen remote display topologies, and
/// drives the native macOS menu bar KVM section, 3px edge breathing glow, and
/// non-activating 280x56 large-file drag progress floating bar.
class VibeKvmController extends ChangeNotifier {
  VibeKvmController({
    VibeKvmBridge? bridge,
    bool Function()? isDarkThemeProvider,
    Duration slowDragOverlayDelay = const Duration(milliseconds: 350),
    this.onDragFeedback,
  })  : _bridge = bridge ?? RustVibeKvmBridge(),
        _isDarkThemeProvider = isDarkThemeProvider,
        _slowDragOverlayDelay = slowDragOverlayDelay;

  final VibeKvmBridge _bridge;
  final bool Function()? _isDarkThemeProvider;
  final Duration _slowDragOverlayDelay;

  /// Optional callback invoked once per drag error to show a bilingual toast.
  void Function(String message, {required bool isError})? onDragFeedback;

  VibeKvmState _state = const VibeKvmState();
  List<VibeKvmDisplay> _localDisplays = const [];
  final Map<String, VibeKvmLayoutConfig> _savedLayouts = {};
  final Map<String, List<VibeKvmDisplay>> _cachedRemoteDisplays = {};
  bool _preferThunderboltBridge = true;
  bool _dragDropEnabled = true;
  bool _initialized = false;
  bool _disposed = false;
  bool _relayWarnShownForSession = false;
  Map<String, dynamic>? _lastStatusBarPayload;
  String _lastGlowSignature = '';
  Timer? _slowDragOverlayTimer;
  String _slowDragTimerDragId = '';
  bool _dragOverlayVisible = false;
  String _dragOverlayDragId = '';
  String _lastNotifiedDragErrorKey = '';

  bool get isSupported => _bridge.isSupported;
  VibeKvmState get state => _state;
  bool get preferThunderboltBridge => _preferThunderboltBridge;
  bool get dragDropEnabled => _dragDropEnabled;

  List<VibeKvmDisplay> get localDisplays =>
      _state.localDisplays.isNotEmpty ? _state.localDisplays : _localDisplays;

  bool hasSavedLayout(String peerId) {
    final norm = trimID(peerId);
    if (norm.isEmpty) return false;
    return _savedLayouts.containsKey(norm) || _savedLayouts.containsKey(peerId);
  }

  VibeKvmLayoutConfig layoutForPeer(String peerId) {
    if (_state.isRunningForPeer(peerId)) {
      return _state.layout;
    }
    final norm = trimID(peerId);
    final saved = _savedLayouts[norm] ?? _savedLayouts[peerId];
    if (saved != null) return saved;
    final displays = localDisplays;
    final preferredDisplay = _pickDefaultExitDisplay(displays);
    return VibeKvmLayoutConfig(
      targetDisplayId: preferredDisplay?.displayId,
      edge: VibeKvmEdge.right,
      toggleHotkey: kDefaultVibeKvmToggleHotkey,
    );
  }

  List<VibeKvmDisplay> remoteDisplaysForPeer(String peerId) {
    if (_state.isForPeer(peerId) && _state.remoteDisplays.isNotEmpty) {
      return _state.remoteDisplays;
    }
    final norm = trimID(peerId);
    return _cachedRemoteDisplays[norm] ??
        _cachedRemoteDisplays[peerId] ??
        const [];
  }

  Future<void> initialize() async {
    if (_initialized || _disposed) return;
    _initialized = true;
    if (!isSupported) return;

    _bridge.registerStateListener(_handleRawStateEvent);
    await _loadPersistedOptions();
    await refreshLocalDisplays();
    await _loadInitialState();
    _syncNativeStatusBar(force: true);
  }

  Future<void> _loadPersistedOptions() async {
    var rawLayouts = _bridge.getLocalOption(kOptionVibeKvmConfigJson);
    if (rawLayouts.trim().isEmpty) {
      rawLayouts = await _bridge.getOption(kOptionVibeKvmConfigJson);
    }
    _savedLayouts.clear();
    if (rawLayouts.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(rawLayouts);
        if (decoded is Map) {
          decoded.forEach((key, value) {
            final peerKey = trimID(key.toString());
            if (peerKey.isNotEmpty && value is Map) {
              _savedLayouts[peerKey] = VibeKvmLayoutConfig.fromJson(
                Map<String, dynamic>.from(value),
              );
            }
          });
        }
      } catch (_) {}
    }

    final rawTb = await _bridge.getOption(kOptionVibeKvmPreferTbBridge);
    _preferThunderboltBridge = rawTb.trim().isEmpty || rawTb.trim() != 'N';

    final rawDrag = await _bridge.getOption(kOptionVibeKvmDragDrop);
    _dragDropEnabled = rawDrag.trim().isEmpty || rawDrag.trim() != 'N';
    if (rawDrag.trim().isNotEmpty) {
      await _bridge.sendCommand(
        'kvm_set_drag_drop',
        _dragDropEnabled ? 'Y' : 'N',
      );
    }

    final rawCache =
        _bridge.getLocalOption(kLocalOptionVibeKvmRemoteDisplaysCache);
    _cachedRemoteDisplays.clear();
    if (rawCache.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(rawCache);
        if (decoded is Map) {
          decoded.forEach((key, value) {
            final peerKey = trimID(key.toString());
            if (peerKey.isNotEmpty && value is List) {
              final list = value
                  .whereType<Map>()
                  .map((e) =>
                      VibeKvmDisplay.fromJson(Map<String, dynamic>.from(e)))
                  .where((d) => d.isValid)
                  .toList(growable: false);
              if (list.isNotEmpty) {
                _cachedRemoteDisplays[peerKey] = list;
              }
            }
          });
        }
      } catch (_) {}
    }
  }

  Future<void> _loadInitialState() async {
    final raw = await _bridge.getStateJson();
    if (_disposed || raw.trim().isEmpty) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        _applyState(
          VibeKvmState.fromJson(Map<String, dynamic>.from(decoded)),
          isInitialHydration: true,
        );
      }
    } catch (_) {}
  }

  Future<List<VibeKvmDisplay>> refreshLocalDisplays() async {
    if (!isSupported || _disposed) return localDisplays;
    final raw = await _bridge.getLocalDisplaysJson();
    if (_disposed) return localDisplays;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        final parsed = decoded
            .whereType<Map>()
            .map((e) => VibeKvmDisplay.fromJson(Map<String, dynamic>.from(e)))
            .where((d) => d.isValid)
            .toList(growable: false);
        if (!listEquals(parsed, _localDisplays)) {
          _localDisplays = parsed;
          if (!_disposed) notifyListeners();
        }
      }
    } catch (_) {}
    return localDisplays;
  }

  /// Saves per-peer layout & global KVM toggles. If currently connected to
  /// [peerId], Rust applies the layout live without disconnecting.
  Future<void> saveLayout(
    String peerId,
    VibeKvmLayoutConfig layout, {
    bool? preferThunderboltBridge,
    bool? dragDropEnabled,
  }) async {
    final norm = trimID(peerId);
    if (norm.isEmpty) return;
    final sanitized = layout.sanitized();
    _savedLayouts[norm] = sanitized;

    if (preferThunderboltBridge != null &&
        preferThunderboltBridge != _preferThunderboltBridge) {
      _preferThunderboltBridge = preferThunderboltBridge;
      await _bridge.setOption(
        kOptionVibeKvmPreferTbBridge,
        preferThunderboltBridge ? 'Y' : 'N',
      );
    }
    if (dragDropEnabled != null && dragDropEnabled != _dragDropEnabled) {
      _dragDropEnabled = dragDropEnabled;
      final wireVal = dragDropEnabled ? 'Y' : 'N';
      await _bridge.setOption(kOptionVibeKvmDragDrop, wireVal);
      await _bridge.sendCommand('kvm_set_drag_drop', wireVal);
    }

    await _bridge.sendCommand(
      'kvm_update_layout',
      jsonEncode(sanitized.toJson(peerId: norm)),
    );
    if (!_disposed) notifyListeners();
  }

  Future<void> startSharing({
    required String peerId,
    required String peerName,
    VibeKvmLayoutConfig? layout,
    String password = '',
  }) async {
    final norm = trimID(peerId);
    if (norm.isEmpty) return;
    final chosenLayout = (layout ?? layoutForPeer(norm)).sanitized();
    _savedLayouts[norm] = chosenLayout;
    _relayWarnShownForSession = false;

    final payload = <String, dynamic>{
      'peer_id': norm,
      'peer_name': peerName.trim(),
      if (password.isNotEmpty) 'password': password,
      'layout': chosenLayout.toJson(),
    };
    await _bridge.sendCommand('kvm_start', jsonEncode(payload));
  }

  Future<void> stopSharing() async {
    _relayWarnShownForSession = false;
    await _bridge.sendCommand('kvm_stop', '');
  }

  Future<void> pauseSharing() async {
    await _bridge.sendCommand('kvm_pause', '');
  }

  Future<void> resumeSharing() async {
    await _bridge.sendCommand('kvm_resume', '');
  }

  Future<void> switchFocus([String target = 'toggle']) async {
    await _bridge.sendCommand('kvm_switch_focus', target);
  }

  Future<void> cancelDrag([String dragId = '']) async {
    await _bridge.sendCommand('kvm_cancel_drag', dragId.trim());
  }

  Future<void> submitPassword(String password, {bool remember = true}) async {
    await _bridge.sendCommand(
      'kvm_login_password',
      jsonEncode({'password': password, 'remember': remember}),
    );
  }

  void dismissError() {
    if (_state.status != VibeKvmStatus.error && _state.errorCode == null) {
      return;
    }
    _state = _state.copyWith(
      status: _state.status == VibeKvmStatus.error
          ? VibeKvmStatus.idle
          : _state.status,
      clearError: true,
    );
    _syncNativeStatusBar();
    if (!_disposed) notifyListeners();
  }

  /// Refreshes native status bar labels when the user switches UI language
  /// or light/dark theme.
  void syncNativePresentation() {
    if (!isSupported || _disposed) return;
    _syncNativeStatusBar(force: true);
    if (_state.isActiveRemote) {
      _pushEdgeGlow(showCapsule: false);
    }
    if (_dragOverlayVisible && _state.dragProgress != null) {
      _pushDragProgressOverlay(_state.dragProgress!);
    }
  }

  void _handleRawStateEvent(Map<String, dynamic> evt) {
    if (_disposed) return;
    _applyState(VibeKvmState.fromJson(evt), isInitialHydration: false);
  }

  @visibleForTesting
  void handleStateEventForTest(Map<String, dynamic> evt) {
    _handleRawStateEvent(evt);
  }

  void _applyState(VibeKvmState next, {required bool isInitialHydration}) {
    final prev = _state;
    _state = next;

    if (next.localDisplays.isNotEmpty) {
      _localDisplays = next.localDisplays;
    }

    if (next.peerId.isNotEmpty) {
      final norm = trimID(next.peerId);
      if (norm.isNotEmpty && next.isRunning) {
        _savedLayouts[norm] = next.layout;
      }
      if (norm.isNotEmpty && next.remoteDisplays.isNotEmpty) {
        final existing = _cachedRemoteDisplays[norm];
        if (!listEquals(existing, next.remoteDisplays)) {
          _cachedRemoteDisplays[norm] = next.remoteDisplays;
          _persistRemoteDisplaysCache();
        }
      }
    }

    if (!next.isRunning) {
      _relayWarnShownForSession = false;
    }

    if (!isInitialHydration) {
      _syncNativeEdgeGlowForTransition(prev, next);
    } else if (next.isActiveRemote) {
      _pushEdgeGlow(showCapsule: false);
    }
    _syncNativeDragProgress(
      prev,
      next,
      emitErrorFeedback: !isInitialHydration,
    );
    _syncNativeStatusBar();

    if (!_disposed) {
      notifyListeners();
    }
  }

  void _cancelSlowDragTimer() {
    _slowDragOverlayTimer?.cancel();
    _slowDragOverlayTimer = null;
    _slowDragTimerDragId = '';
  }

  void _hideDragProgressOverlayIfVisible() {
    if (!_dragOverlayVisible) return;
    _dragOverlayVisible = false;
    _dragOverlayDragId = '';
    unawaited(_bridge.hideNativeDragProgress());
  }

  void _syncNativeDragProgress(
    VibeKvmState prev,
    VibeKvmState next, {
    required bool emitErrorFeedback,
  }) {
    if (!isSupported || _disposed) return;
    final dp = next.dragProgress;
    if (dp == null) {
      _lastNotifiedDragErrorKey = '';
      _cancelSlowDragTimer();
      _hideDragProgressOverlayIfVisible();
      return;
    }

    if (dp.phase != VibeKvmDragPhase.error) {
      _lastNotifiedDragErrorKey = '';
    }

    switch (dp.phase) {
      case VibeKvmDragPhase.preparing:
        if (_slowDragTimerDragId.isNotEmpty &&
            _slowDragTimerDragId != dp.dragId) {
          _cancelSlowDragTimer();
        }
        if (_dragOverlayVisible && _dragOverlayDragId != dp.dragId) {
          _hideDragProgressOverlayIfVisible();
        }
      case VibeKvmDragPhase.transferring:
        final showImmediately =
            !dp.eagerTransfer || dp.totalBytes >= kVibeKvmLargeDragBytes;
        if (showImmediately) {
          _cancelSlowDragTimer();
          _dragOverlayVisible = true;
          _dragOverlayDragId = dp.dragId;
          _pushDragProgressOverlay(dp);
        } else if (_dragOverlayVisible && _dragOverlayDragId == dp.dragId) {
          _pushDragProgressOverlay(dp);
        } else {
          if (_dragOverlayVisible && _dragOverlayDragId != dp.dragId) {
            _hideDragProgressOverlayIfVisible();
          }
          if (_slowDragOverlayTimer == null ||
              _slowDragTimerDragId != dp.dragId) {
            _cancelSlowDragTimer();
            final targetDragId = dp.dragId;
            _slowDragTimerDragId = targetDragId;
            _slowDragOverlayTimer = Timer(_slowDragOverlayDelay, () {
              _slowDragOverlayTimer = null;
              _slowDragTimerDragId = '';
              if (_disposed) return;
              final current = _state.dragProgress;
              if (current == null ||
                  current.dragId != targetDragId ||
                  current.phase != VibeKvmDragPhase.transferring) {
                return;
              }
              _dragOverlayVisible = true;
              _dragOverlayDragId = current.dragId;
              _pushDragProgressOverlay(current);
            });
          }
        }
      case VibeKvmDragPhase.dragging:
        _cancelSlowDragTimer();
        _hideDragProgressOverlayIfVisible();
      case VibeKvmDragPhase.completed:
        _cancelSlowDragTimer();
        if (_dragOverlayVisible) {
          _pushDragProgressOverlay(dp, autoHideDelayMs: 1500);
          _dragOverlayVisible = false;
          _dragOverlayDragId = '';
        }
      case VibeKvmDragPhase.cancelled:
        _cancelSlowDragTimer();
        _hideDragProgressOverlayIfVisible();
      case VibeKvmDragPhase.error:
        _cancelSlowDragTimer();
        _hideDragProgressOverlayIfVisible();
        if (emitErrorFeedback) {
          final errKey = '${dp.dragId}|${dp.errorCode ?? ''}';
          if (errKey != _lastNotifiedDragErrorKey) {
            _lastNotifiedDragErrorKey = errKey;
            final errorText =
                formatVibeKvmDragError(VibeL10n.current, dp.errorCode);
            onDragFeedback?.call(errorText, isError: true);
          }
        }
    }
  }

  void _pushDragProgressOverlay(
    VibeKvmDragProgress dp, {
    int autoHideDelayMs = 0,
  }) {
    final l10n = VibeL10n.current;
    final isCompleted = dp.phase == VibeKvmDragPhase.completed;
    final fraction = isCompleted ? 1.0 : dp.fraction;

    String subtitle;
    if (isCompleted) {
      subtitle = l10n.kvmDragStatusCompleted;
    } else {
      final speedText = formatVibeKvmTransferSpeed(dp.speedBps);
      final bytesText =
          formatVibeKvmByteProgress(dp.bytesTransferred, dp.totalBytes);
      final primaryMetric = speedText.isNotEmpty ? speedText : bytesText;
      final routeTag = formatVibeKvmRouteTag(l10n, _state.route);
      final parts = <String>[
        if (primaryMetric.isNotEmpty) primaryMetric,
        if (routeTag.isNotEmpty) routeTag,
      ];
      subtitle =
          parts.isNotEmpty ? parts.join(' · ') : l10n.kvmDragPhaseTransferring;
    }

    final seg = computeVibeKvmOpenEdgeSegment(
      localDisplays,
      targetDisplayId: _state.layout.targetDisplayId,
      edge: _state.layout.edge,
      cornerDeadzonePx: _state.layout.cornerDeadzonePx,
    );
    final targetDisplayId =
        seg?.display.displayId ?? _state.layout.targetDisplayId ?? 0;

    unawaited(
      _bridge.updateNativeDragProgress({
        'dragId': dp.dragId,
        'title': formatVibeKvmDragTitle(l10n, dp),
        'subtitle': subtitle,
        'percentText': '${(fraction * 100).round()}%',
        'fraction': fraction,
        'phase': dp.phase.wireValue,
        'isDark': _isDarkTheme(),
        'isThunderbolt': _state.isThunderbolt,
        'displayId': targetDisplayId,
        'cancelTooltip': l10n.kvmDragProgressCancelTooltip,
        'autoHideDelayMs':
            isCompleted ? (autoHideDelayMs > 0 ? autoHideDelayMs : 1500) : 0,
      }),
    );
  }

  void _persistRemoteDisplaysCache() {
    final map = <String, dynamic>{};
    _cachedRemoteDisplays.forEach((peerId, displays) {
      map[peerId] = displays.map((d) => d.toJson()).toList(growable: false);
    });
    unawaited(
      _bridge.setLocalOption(
        kLocalOptionVibeKvmRemoteDisplaysCache,
        jsonEncode(map),
      ),
    );
  }

  void _syncNativeEdgeGlowForTransition(VibeKvmState prev, VibeKvmState next) {
    final l10n = VibeL10n.current;
    final wasRemote = prev.isActiveRemote;
    final isRemote = next.isActiveRemote;

    if (!wasRemote && isRemote) {
      final isRelayHighLatency =
          next.route == 'relay' && (next.rttMs ?? 0) > 60;
      String capsuleText;
      String capsuleTone;
      int durationMs;
      if (isRelayHighLatency && !_relayWarnShownForSession) {
        _relayWarnShownForSession = true;
        capsuleText = l10n.kvmCapsuleRelayWarn(next.rttMs!);
        capsuleTone = 'relay_warn';
        durationMs = 2400;
      } else {
        final peerLabel = next.peerName.isNotEmpty ? next.peerName : next.peerId;
        final routeLabel = formatVibeKvmRouteLabel(l10n, next.route, next.rttMs);
        capsuleText = l10n.kvmCapsuleSwitchedRemote(peerLabel, routeLabel);
        capsuleTone = next.isThunderbolt ? 'thunderbolt' : 'remote';
        durationMs = 1200;
      }
      _pushEdgeGlow(
        showCapsule: true,
        capsuleText: capsuleText,
        capsuleTone: capsuleTone,
        capsuleDurationMs: durationMs,
      );
      return;
    }

    if (wasRemote && !isRemote) {
      _lastGlowSignature = '';
      final reason = next.lastFocusReason ?? next.errorCode;
      final (String capsuleText, String capsuleTone, int durationMs) =
          switch (reason) {
        'hard_escape' => (l10n.kvmCapsuleHardEscape, 'escape', 2200),
        'heartbeat_timeout' => (
            l10n.kvmCapsuleHeartbeatTimeout,
            'relay_warn',
            2200,
          ),
        'tap_disabled' => (l10n.kvmErrorTapDisabled, 'relay_warn', 2200),
        'disconnected' => (l10n.kvmCapsuleDisconnected, 'relay_warn', 2200),
        _ => (l10n.kvmCapsuleReturnedLocal, 'local', 1200),
      };
      final seg = computeVibeKvmOpenEdgeSegment(
        localDisplays,
        targetDisplayId: prev.layout.targetDisplayId,
        edge: prev.layout.edge,
        cornerDeadzonePx: prev.layout.cornerDeadzonePx,
      );
      unawaited(
        _bridge.hideNativeEdgeGlow({
          'displayId': seg?.display.displayId ?? prev.layout.targetDisplayId ?? 0,
          'edge': prev.layout.edge.wireValue,
          'isDark': _isDarkTheme(),
          'capsuleText': capsuleText,
          'capsuleTone': capsuleTone,
          'capsuleDurationMs': durationMs,
        }),
      );
      return;
    }

    if (isRemote) {
      // Refresh glow position silently if displays or layout changed while remote.
      final seg = computeVibeKvmOpenEdgeSegment(
        localDisplays,
        targetDisplayId: next.layout.targetDisplayId,
        edge: next.layout.edge,
        cornerDeadzonePx: next.layout.cornerDeadzonePx,
      );
      final sig =
          '${seg?.display.displayId}|${next.layout.edge.wireValue}|${seg?.activeStart}|${seg?.activeEnd}|${_isDarkTheme()}';
      if (sig != _lastGlowSignature) {
        _pushEdgeGlow(showCapsule: false);
      }
    } else if (prev.isRunning &&
        !next.isRunning &&
        next.errorCode == 'disconnected') {
      unawaited(
        _bridge.hideNativeEdgeGlow({
          'displayId': prev.layout.targetDisplayId ?? 0,
          'edge': prev.layout.edge.wireValue,
          'isDark': _isDarkTheme(),
          'capsuleText': l10n.kvmCapsuleDisconnected,
          'capsuleTone': 'relay_warn',
          'capsuleDurationMs': 2200,
        }),
      );
    }
  }

  void _pushEdgeGlow({
    required bool showCapsule,
    String? capsuleText,
    String capsuleTone = 'remote',
    int capsuleDurationMs = 1200,
  }) {
    final seg = computeVibeKvmOpenEdgeSegment(
      localDisplays,
      targetDisplayId: _state.layout.targetDisplayId,
      edge: _state.layout.edge,
      cornerDeadzonePx: _state.layout.cornerDeadzonePx,
    );
    final isDark = _isDarkTheme();
    _lastGlowSignature =
        '${seg?.display.displayId}|${_state.layout.edge.wireValue}|${seg?.activeStart}|${seg?.activeEnd}|$isDark';

    unawaited(
      _bridge.showNativeEdgeGlow({
        'displayId': seg?.display.displayId ?? _state.layout.targetDisplayId ?? 0,
        'edge': _state.layout.edge.wireValue,
        if (seg != null) 'activeStart': seg.activeStart,
        if (seg != null) 'activeEnd': seg.activeEnd,
        if (seg != null) 'displayX': seg.display.x,
        if (seg != null) 'displayY': seg.display.y,
        if (seg != null) 'displayWidth': seg.display.width,
        if (seg != null) 'displayHeight': seg.display.height,
        'deadzonePx': seg?.effectiveDeadzonePx ?? _state.layout.cornerDeadzonePx,
        'isDark': isDark,
        'isThunderbolt': _state.isThunderbolt,
        'showCapsule': showCapsule,
        if (capsuleText != null) 'capsuleText': capsuleText,
        'capsuleTone': capsuleTone,
        'capsuleDurationMs': capsuleDurationMs,
      }),
    );
  }

  void _syncNativeStatusBar({bool force = false}) {
    if (!isSupported || _disposed) return;
    final l10n = VibeL10n.current;
    final peerLabel =
        _state.peerName.isNotEmpty ? _state.peerName : _state.peerId;
    final shortPeer = formatVibeKvmShortPeerName(peerLabel);
    final isRelayHigh = _state.route == 'relay' && (_state.rttMs ?? 0) > 60;
    final routeSummary = isRelayHigh
        ? l10n.kvmTrayRelayHighLatency(_state.rttMs!)
        : formatVibeKvmRouteLabel(l10n, _state.route, _state.rttMs);

    final headerTitle = switch (_state.status) {
      VibeKvmStatus.paused => l10n.kvmTrayHeaderPaused(peerLabel),
      VibeKvmStatus.connecting => l10n.kvmTrayHeaderConnecting(peerLabel),
      _ => l10n.kvmTrayHeaderSharing(peerLabel),
    };
    final switchTargetName = _state.isActiveRemote
        ? l10n.kvmLocalDeviceName
        : peerLabel;
    final hotkeyLabel = _state.layout.toggleHotkey?.compactLabel ?? '';
    final switchMenuTitle = hotkeyLabel.isNotEmpty
        ? '${l10n.kvmTraySwitchFocusTo(switchTargetName)}   $hotkeyLabel'
        : l10n.kvmTraySwitchFocusTo(switchTargetName);

    final payload = <String, dynamic>{
      'active': _state.isRunning,
      'status': _state.status.wireValue,
      'peerId': _state.peerId,
      'peerName': peerLabel,
      'shortPeerName': shortPeer,
      'focus': _state.focus.wireValue,
      'route': _state.route,
      if (_state.rttMs != null) 'rttMs': _state.rttMs,
      'labels': {
        'header': headerTitle,
        'routeSummary': routeSummary,
        'switchFocus': switchMenuTitle,
        'pause': l10n.kvmTrayPause,
        'resume': l10n.kvmTrayResume,
        'openSetup': l10n.kvmTrayOpenSetup,
        'disconnect': l10n.kvmTrayDisconnect,
      },
    };
    if (!force && _deepMapEquals(_lastStatusBarPayload, payload)) {
      return;
    }
    _lastStatusBarPayload = payload;
    unawaited(_bridge.updateNativeStatusBar(payload));
  }

  bool _isDarkTheme() {
    final provider = _isDarkThemeProvider;
    if (provider != null) {
      return provider();
    }
    try {
      return MyTheme.currentThemeMode() == ThemeMode.dark;
    } catch (_) {
      return false;
    }
  }

  VibeKvmDisplay? _pickDefaultExitDisplay(List<VibeKvmDisplay> displays) {
    final valid = displays.where((d) => d.isValid).toList(growable: false);
    if (valid.isEmpty) return null;
    // Prefer the rightmost open display for default Right-edge exit.
    valid.sort((a, b) => b.right.compareTo(a.right));
    return valid.first;
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelSlowDragTimer();
    _hideDragProgressOverlayIfVisible();
    if (_initialized && isSupported) {
      _bridge.unregisterStateListener();
    }
    super.dispose();
  }
}

bool _deepMapEquals(Map<String, dynamic>? a, Map<String, dynamic>? b) {
  if (identical(a, b)) return true;
  if (a == null || b == null || a.length != b.length) return false;
  for (final key in a.keys) {
    if (!b.containsKey(key)) return false;
    final va = a[key];
    final vb = b[key];
    if (va is Map<String, dynamic> && vb is Map<String, dynamic>) {
      if (!_deepMapEquals(va, vb)) return false;
    } else if (va != vb) {
      return false;
    }
  }
  return true;
}

// ---------------------------------------------------------------------------
// macOS CGKeyCode <-> Flutter LogicalKeyboardKey mapping (Carbon HIToolbox)
// ---------------------------------------------------------------------------

final Map<LogicalKeyboardKey, int> _kLogicalKeyToMacVk = {
  // Letters (ANSI layout)
  LogicalKeyboardKey.keyA: 0,
  LogicalKeyboardKey.keyS: 1,
  LogicalKeyboardKey.keyD: 2,
  LogicalKeyboardKey.keyF: 3,
  LogicalKeyboardKey.keyH: 4,
  LogicalKeyboardKey.keyG: 5,
  LogicalKeyboardKey.keyZ: 6,
  LogicalKeyboardKey.keyX: 7,
  LogicalKeyboardKey.keyC: 8,
  LogicalKeyboardKey.keyV: 9,
  LogicalKeyboardKey.keyB: 11,
  LogicalKeyboardKey.keyQ: 12,
  LogicalKeyboardKey.keyW: 13,
  LogicalKeyboardKey.keyE: 14,
  LogicalKeyboardKey.keyR: 15,
  LogicalKeyboardKey.keyY: 16,
  LogicalKeyboardKey.keyT: 17,
  LogicalKeyboardKey.digit1: 18,
  LogicalKeyboardKey.digit2: 19,
  LogicalKeyboardKey.digit3: 20,
  LogicalKeyboardKey.digit4: 21,
  LogicalKeyboardKey.digit6: 22,
  LogicalKeyboardKey.digit5: 23,
  LogicalKeyboardKey.equal: 24,
  LogicalKeyboardKey.digit9: 25,
  LogicalKeyboardKey.digit7: 26,
  LogicalKeyboardKey.minus: 27,
  LogicalKeyboardKey.digit8: 28,
  LogicalKeyboardKey.digit0: 29,
  LogicalKeyboardKey.bracketRight: 30,
  LogicalKeyboardKey.keyO: 31,
  LogicalKeyboardKey.keyU: 32,
  LogicalKeyboardKey.bracketLeft: 33,
  LogicalKeyboardKey.keyI: 34,
  LogicalKeyboardKey.keyP: 35,
  LogicalKeyboardKey.enter: 36,
  LogicalKeyboardKey.keyL: 37,
  LogicalKeyboardKey.keyJ: 38,
  LogicalKeyboardKey.quote: 39,
  LogicalKeyboardKey.keyK: 40,
  LogicalKeyboardKey.semicolon: 41,
  LogicalKeyboardKey.backslash: 42,
  LogicalKeyboardKey.comma: 43,
  LogicalKeyboardKey.slash: 44,
  LogicalKeyboardKey.keyN: 45,
  LogicalKeyboardKey.keyM: 46,
  LogicalKeyboardKey.period: 47,
  LogicalKeyboardKey.tab: 48,
  LogicalKeyboardKey.space: 49,
  LogicalKeyboardKey.backquote: 50,
  LogicalKeyboardKey.backspace: 51,
  LogicalKeyboardKey.escape: kMacVkEscape,
  // Function keys
  LogicalKeyboardKey.f1: 122,
  LogicalKeyboardKey.f2: 120,
  LogicalKeyboardKey.f3: 99,
  LogicalKeyboardKey.f4: 118,
  LogicalKeyboardKey.f5: 96,
  LogicalKeyboardKey.f6: 97,
  LogicalKeyboardKey.f7: 98,
  LogicalKeyboardKey.f8: 100,
  LogicalKeyboardKey.f9: 101,
  LogicalKeyboardKey.f10: 109,
  LogicalKeyboardKey.f11: 103,
  LogicalKeyboardKey.f12: 111,
  // Navigation & Arrows
  LogicalKeyboardKey.home: 115,
  LogicalKeyboardKey.pageUp: 116,
  LogicalKeyboardKey.delete: 117,
  LogicalKeyboardKey.end: 119,
  LogicalKeyboardKey.pageDown: 121,
  LogicalKeyboardKey.arrowLeft: 123,
  LogicalKeyboardKey.arrowRight: 124,
  LogicalKeyboardKey.arrowDown: 125,
  LogicalKeyboardKey.arrowUp: 126,
};

final Map<PhysicalKeyboardKey, int> _kPhysicalKeyToMacVk = {
  PhysicalKeyboardKey.keyA: 0,
  PhysicalKeyboardKey.keyS: 1,
  PhysicalKeyboardKey.keyD: 2,
  PhysicalKeyboardKey.keyF: 3,
  PhysicalKeyboardKey.keyH: 4,
  PhysicalKeyboardKey.keyG: 5,
  PhysicalKeyboardKey.keyZ: 6,
  PhysicalKeyboardKey.keyX: 7,
  PhysicalKeyboardKey.keyC: 8,
  PhysicalKeyboardKey.keyV: 9,
  PhysicalKeyboardKey.keyB: 11,
  PhysicalKeyboardKey.keyQ: 12,
  PhysicalKeyboardKey.keyW: 13,
  PhysicalKeyboardKey.keyE: 14,
  PhysicalKeyboardKey.keyR: 15,
  PhysicalKeyboardKey.keyY: 16,
  PhysicalKeyboardKey.keyT: 17,
  PhysicalKeyboardKey.digit1: 18,
  PhysicalKeyboardKey.digit2: 19,
  PhysicalKeyboardKey.digit3: 20,
  PhysicalKeyboardKey.digit4: 21,
  PhysicalKeyboardKey.digit6: 22,
  PhysicalKeyboardKey.digit5: 23,
  PhysicalKeyboardKey.equal: 24,
  PhysicalKeyboardKey.digit9: 25,
  PhysicalKeyboardKey.digit7: 26,
  PhysicalKeyboardKey.minus: 27,
  PhysicalKeyboardKey.digit8: 28,
  PhysicalKeyboardKey.digit0: 29,
  PhysicalKeyboardKey.bracketRight: 30,
  PhysicalKeyboardKey.keyO: 31,
  PhysicalKeyboardKey.keyU: 32,
  PhysicalKeyboardKey.bracketLeft: 33,
  PhysicalKeyboardKey.keyI: 34,
  PhysicalKeyboardKey.keyP: 35,
  PhysicalKeyboardKey.enter: 36,
  PhysicalKeyboardKey.keyL: 37,
  PhysicalKeyboardKey.keyJ: 38,
  PhysicalKeyboardKey.quote: 39,
  PhysicalKeyboardKey.keyK: 40,
  PhysicalKeyboardKey.semicolon: 41,
  PhysicalKeyboardKey.backslash: 42,
  PhysicalKeyboardKey.comma: 43,
  PhysicalKeyboardKey.slash: 44,
  PhysicalKeyboardKey.keyN: 45,
  PhysicalKeyboardKey.keyM: 46,
  PhysicalKeyboardKey.period: 47,
  PhysicalKeyboardKey.tab: 48,
  PhysicalKeyboardKey.space: 49,
  PhysicalKeyboardKey.backquote: 50,
  PhysicalKeyboardKey.backspace: 51,
  PhysicalKeyboardKey.escape: kMacVkEscape,
  PhysicalKeyboardKey.f1: 122,
  PhysicalKeyboardKey.f2: 120,
  PhysicalKeyboardKey.f3: 99,
  PhysicalKeyboardKey.f4: 118,
  PhysicalKeyboardKey.f5: 96,
  PhysicalKeyboardKey.f6: 97,
  PhysicalKeyboardKey.f7: 98,
  PhysicalKeyboardKey.f8: 100,
  PhysicalKeyboardKey.f9: 101,
  PhysicalKeyboardKey.f10: 109,
  PhysicalKeyboardKey.f11: 103,
  PhysicalKeyboardKey.f12: 111,
  PhysicalKeyboardKey.home: 115,
  PhysicalKeyboardKey.pageUp: 116,
  PhysicalKeyboardKey.delete: 117,
  PhysicalKeyboardKey.end: 119,
  PhysicalKeyboardKey.pageDown: 121,
  PhysicalKeyboardKey.arrowLeft: 123,
  PhysicalKeyboardKey.arrowRight: 124,
  PhysicalKeyboardKey.arrowDown: 125,
  PhysicalKeyboardKey.arrowUp: 126,
};

const Map<int, String> _kMacVkLabels = {
  0: 'A',
  1: 'S',
  2: 'D',
  3: 'F',
  4: 'H',
  5: 'G',
  6: 'Z',
  7: 'X',
  8: 'C',
  9: 'V',
  11: 'B',
  12: 'Q',
  13: 'W',
  14: 'E',
  15: 'R',
  16: 'Y',
  17: 'T',
  18: '1',
  19: '2',
  20: '3',
  21: '4',
  22: '6',
  23: '5',
  24: '=',
  25: '9',
  26: '7',
  27: '-',
  28: '8',
  29: '0',
  30: ']',
  31: 'O',
  32: 'U',
  33: '[',
  34: 'I',
  35: 'P',
  36: 'Return',
  37: 'L',
  38: 'J',
  39: "'",
  40: 'K',
  41: ';',
  42: r'\',
  43: ',',
  44: '/',
  45: 'N',
  46: 'M',
  47: '.',
  48: 'Tab',
  49: 'Space',
  50: '`',
  51: 'Delete',
  53: 'Esc',
  96: 'F5',
  97: 'F6',
  98: 'F7',
  99: 'F3',
  100: 'F8',
  101: 'F9',
  103: 'F11',
  109: 'F10',
  111: 'F12',
  115: 'Home',
  116: 'PgUp',
  117: 'FwdDel',
  118: 'F4',
  119: 'End',
  120: 'F2',
  121: 'PgDn',
  122: 'F1',
  123: 'Left',
  124: 'Right',
  125: 'Down',
  126: 'Up',
};

const Map<int, String> _kMacVkCompactLabels = {
  36: '↩',
  48: '⇥',
  49: 'Space',
  51: '⌫',
  53: 'Esc',
  123: '←',
  124: '→',
  125: '↓',
  126: '↑',
};

final Set<LogicalKeyboardKey> _kModifierOnlyKeys = {
  LogicalKeyboardKey.control,
  LogicalKeyboardKey.controlLeft,
  LogicalKeyboardKey.controlRight,
  LogicalKeyboardKey.alt,
  LogicalKeyboardKey.altLeft,
  LogicalKeyboardKey.altRight,
  LogicalKeyboardKey.meta,
  LogicalKeyboardKey.metaLeft,
  LogicalKeyboardKey.metaRight,
  LogicalKeyboardKey.shift,
  LogicalKeyboardKey.shiftLeft,
  LogicalKeyboardKey.shiftRight,
  LogicalKeyboardKey.capsLock,
  LogicalKeyboardKey.fn,
};

bool isVibeKvmModifierOnlyKey(LogicalKeyboardKey key) =>
    _kModifierOnlyKeys.contains(key);

/// Resolves macOS Carbon `CGKeyCode` from a Flutter [LogicalKeyboardKey].
int? vibeKvmLogicalKeyToMacKeyCode(LogicalKeyboardKey key) =>
    _kLogicalKeyToMacVk[key];

/// Resolves macOS Carbon `CGKeyCode` from a Flutter [KeyEvent], preferring
/// physical key when Option/Alt modifies the logical character on macOS.
int? vibeKvmMacKeyCodeFromEvent(KeyEvent event) {
  return _kPhysicalKeyToMacVk[event.physicalKey] ??
      _kLogicalKeyToMacVk[event.logicalKey];
}

String vibeKvmMacKeyCodeLabel(int keycode) =>
    _kMacVkLabels[keycode] ?? 'Key($keycode)';

String vibeKvmMacKeyCodeCompactLabel(int keycode) =>
    _kMacVkCompactLabels[keycode] ?? vibeKvmMacKeyCodeLabel(keycode);

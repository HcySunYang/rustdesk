import 'package:flutter/foundation.dart';

/// Capped exponential backoff schedule (seconds) for VibeRemote non-blocking
/// reconnects: `1s -> 2s -> 4s -> 5s` (never grows unbounded).
const List<int> kVibeReconnectBackoffSeconds = [1, 2, 4, 5];

/// Computes the reconnect countdown delay in seconds for zero-based [attempt].
int computeVibeReconnectDelaySeconds(int attempt) {
  if (attempt <= 0) return kVibeReconnectBackoffSeconds.first;
  if (attempt >= kVibeReconnectBackoffSeconds.length) {
    return kVibeReconnectBackoffSeconds.last;
  }
  return kVibeReconnectBackoffSeconds[attempt];
}

const List<String> _kNonRetryableDisconnectKeywords = [
  'wrong password',
  'password',
  'rejected',
  'disallowed',
  'no permission',
  'access denied',
  'incompatible',
  'invalid id',
  'not found',
  'not exist',
  'whitelist',
  '2fa',
  'audit',
  'expired',
  'banned',
  'stopped',
  'not allowed',
  'kicked',
  'manually',
  'incoming only',
  'restricted',
  'mismatch',
  'someone turns on privacy mode',
  'vibe_remote_occupied',
  'vibe_taken_over',
  'vibe_disconnected_by_owner',
  'taken over',
  'disconnected remotely',
  'remote occupied',
];

const Set<String> _kNonRetryableMsgTypes = {
  're-input-password',
  'input-password',
  'input-2fa',
  'wait-remote-accept-nook',
  'elevation-error',
  'on-uac',
  'on-foreground-elevated',
  'wait-uac',
  'vibe-remote-occupied',
  'vibe-taken-over',
  'vibe-disconnected-by-owner',
};

/// Returns `true` if a disconnect msgbox represents a transient network or
/// session interruption suitable for VibeRemote's non-blocking reconnect
/// capsule, and `false` for in-session notices (`custom-*`), manual peer
/// disconnects, or auth/policy/fatal rejections that require user intervention.
bool isVibeTransientDisconnectError({
  required String type,
  required String title,
  required String text,
  required bool hasRetry,
}) {
  final lowerType = type.trim().toLowerCase();
  if (lowerType.startsWith('custom-') ||
      _kNonRetryableMsgTypes.contains(lowerType)) {
    return false;
  }
  final combined =
      '$lowerType ${title.trim().toLowerCase()} ${text.trim().toLowerCase()}';
  for (final keyword in _kNonRetryableDisconnectKeywords) {
    if (combined.contains(keyword)) {
      return false;
    }
  }
  if (hasRetry) return true;
  return lowerType == 'error' && title.trim() == 'Connection Error';
}

/// Immutable UI state rendered by [VibeReconnectCapsule] over a frozen remote
/// video canvas during silent recovery.
@immutable
class VibeReconnectState {
  const VibeReconnectState({
    this.active = false,
    this.isConnecting = false,
    this.attempt = 0,
    this.countdownSeconds = 0,
    this.reasonText = '',
    this.triggerReason = '',
    this.forceRelay = false,
    this.pendingRelaySwitch = false,
  });

  static const VibeReconnectState idle = VibeReconnectState();

  final bool active;
  final bool isConnecting;
  final int attempt;
  final int countdownSeconds;
  final String reasonText;
  final String triggerReason;
  final bool forceRelay;
  final bool pendingRelaySwitch;

  VibeReconnectState copyWith({
    bool? active,
    bool? isConnecting,
    int? attempt,
    int? countdownSeconds,
    String? reasonText,
    String? triggerReason,
    bool? forceRelay,
    bool? pendingRelaySwitch,
  }) {
    return VibeReconnectState(
      active: active ?? this.active,
      isConnecting: isConnecting ?? this.isConnecting,
      attempt: attempt ?? this.attempt,
      countdownSeconds: countdownSeconds ?? this.countdownSeconds,
      reasonText: reasonText ?? this.reasonText,
      triggerReason: triggerReason ?? this.triggerReason,
      forceRelay: forceRelay ?? this.forceRelay,
      pendingRelaySwitch: pendingRelaySwitch ?? this.pendingRelaySwitch,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is VibeReconnectState &&
        other.active == active &&
        other.isConnecting == isConnecting &&
        other.attempt == attempt &&
        other.countdownSeconds == countdownSeconds &&
        other.reasonText == reasonText &&
        other.triggerReason == triggerReason &&
        other.forceRelay == forceRelay &&
        other.pendingRelaySwitch == pendingRelaySwitch;
  }

  @override
  int get hashCode => Object.hash(
        active,
        isConnecting,
        attempt,
        countdownSeconds,
        reasonText,
        triggerReason,
        forceRelay,
        pendingRelaySwitch,
      );
}

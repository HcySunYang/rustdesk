import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_dialogs.dart';
import 'package:flutter_hbb/common/vibe_reconnect_state.dart';

/// Centered Liquid Glass reconnect card for iOS / iPadOS (`VibeGlassReconnectCard`
/// with `>= 44×44pt` mobile touch targets and zero per-frame blur).
///
/// Shares the exact visual language of initial connection (`VibeGlassLoadingCard`)
/// so initial connect and automatic reconnection stay seamless and consistent.
class VibeIosReconnectCapsule extends StatelessWidget {
  const VibeIosReconnectCapsule({
    super.key,
    required this.state,
    required this.onRetryNow,
    required this.onSwitchRelay,
    required this.onClose,
    this.coverBytes,
  });

  final VibeReconnectState state;
  final VoidCallback onRetryNow;
  final VoidCallback onSwitchRelay;
  final VoidCallback onClose;
  final Uint8List? coverBytes;

  static const Key capsuleKey = Key('vibe_ios_reconnect_capsule');
  static const Key statusDotKey = Key('vibe_ios_reconnect_status_dot');
  static const Key retryButtonKey = Key('vibe_ios_reconnect_retry_btn');
  static const Key relayButtonKey = Key('vibe_ios_reconnect_relay_btn');
  static const Key closeButtonKey = Key('vibe_ios_reconnect_close_btn');

  @override
  Widget build(BuildContext context) {
    if (!state.active) return const SizedBox.shrink();
    return SafeArea(
      bottom: false,
      child: VibeGlassReconnectCard(
        state: state,
        coverBytes: coverBytes,
        onRetryNow: onRetryNow,
        onSwitchRelay: onSwitchRelay,
        onClose: onClose,
        cardKey: capsuleKey,
        retryButtonKey: retryButtonKey,
        relayButtonKey: relayButtonKey,
        closeButtonKey: closeButtonKey,
        ensureMobileTouchTarget: true,
      ),
    );
  }
}

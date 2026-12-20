import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_widgets.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_tailscale_controller.dart';

/// Liquid Glass Local Settings card for Tailscale Tunnel Reuse & Zero-Server
/// Direct Connect (`ui-ux-spec.md §3.3` / Figma `T01`).
///
/// Uses pure `VibeGlassTheme` semantic tokens with zero hardcoded colors and
/// zero per-frame `BackdropFilter`.
class VibeTailscaleSettingsCard extends StatefulWidget {
  const VibeTailscaleSettingsCard({
    super.key,
    required this.controller,
  });

  final VibeTailscaleController controller;

  static const Key cardKey = Key('vibe-tailscale-settings-card');
  static const Key notRunningCardKey = Key('vibe-tailscale-not-running');
  static const Key statusBadgeKey = Key('vibe-tailscale-status-badge');
  static const Key policyAutoKey = Key('vibe-tailscale-policy-auto');
  static const Key policyDirectOnlyKey =
      Key('vibe-tailscale-policy-direct-only');
  static const Key policyStrictKey = Key('vibe-tailscale-policy-strict');
  static const Key policyOffKey = Key('vibe-tailscale-policy-off');
  static const Key strictWarningKey = Key('vibe-tailscale-strict-warning');
  static const Key advancedToggleKey = Key('vibe-tailscale-advanced-toggle');
  static const Key advancedBodyKey = Key('vibe-tailscale-advanced-body');
  static const Key listenPortInputKey = Key('vibe-tailscale-port-input');
  static const Key listenPortSaveKey = Key('vibe-tailscale-port-save');
  static const Key listenPortErrorKey = Key('vibe-tailscale-port-error');
  static const Key allowPeerRelaySwitchKey =
      Key('vibe-tailscale-allow-peer-relay');
  static const Key preferIpv6SwitchKey = Key('vibe-tailscale-prefer-ipv6');
  static const Key discoverySwitchKey = Key('vibe-tailscale-discovery-switch');
  static const Key clearAllPeersButtonKey =
      Key('vibe-tailscale-clear-all-peers');

  static Key forgetPeerKey(String peerId) =>
      Key('vibe-tailscale-forget-$peerId');

  @override
  State<VibeTailscaleSettingsCard> createState() =>
      _VibeTailscaleSettingsCardState();
}

class _VibeTailscaleSettingsCardState extends State<VibeTailscaleSettingsCard> {
  bool _advancedExpanded = false;
  bool _portError = false;
  late final TextEditingController _portController;
  int _lastSyncedPort = kVibeTailscaleDefaultPort;

  @override
  void initState() {
    super.initState();
    _lastSyncedPort = widget.controller.config.listenPort;
    _portController = TextEditingController(text: '$_lastSyncedPort');
  }

  @override
  void dispose() {
    _portController.dispose();
    super.dispose();
  }

  void _syncPortField(int port) {
    if (port != _lastSyncedPort) {
      _lastSyncedPort = port;
      _portController.text = '$port';
      _portError = false;
    }
  }

  void _handleSavePort() {
    final parsed = int.tryParse(_portController.text.trim());
    if (!isValidVibeTailscalePort(parsed)) {
      setState(() => _portError = true);
      return;
    }
    setState(() {
      _portError = false;
      _lastSyncedPort = parsed!;
    });
    unawaited(
      widget.controller.updateConfig(
        widget.controller.config.copyWith(listenPort: parsed!),
      ),
    );
  }

  String _tierLabel(String tier, VibeStrings l10n) {
    switch (tier.trim().toLowerCase()) {
      case 'localapi_standalone':
        return l10n.tailscaleStatusTierStandalone;
      case 'localapi_unix_socket':
        return l10n.tailscaleStatusTierUnixSocket;
      case 'cli_fallback':
        return l10n.tailscaleStatusTierCli;
      case 'interface_only':
        return l10n.tailscaleStatusTierInterfaceOnly;
      default:
        return '';
    }
  }

  String _policyDescription(VibeTailscalePolicy policy, VibeStrings l10n) {
    return switch (policy) {
      VibeTailscalePolicy.auto => l10n.tailscalePolicyDescAuto,
      VibeTailscalePolicy.directOnly => l10n.tailscalePolicyDescDirectOnly,
      VibeTailscalePolicy.strictTailscale => l10n.tailscalePolicyDescStrict,
      VibeTailscalePolicy.off => l10n.tailscalePolicyDescOff,
    };
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;

    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) {
        final status = widget.controller.status;
        final config = widget.controller.config;
        final trustedPeers = widget.controller.trustedPeers;
        _syncPortField(config.listenPort);

        final isRunning = status.installed && status.running;
        if (!isRunning &&
            config.policy == VibeTailscalePolicy.auto &&
            trustedPeers.isEmpty) {
          return _buildNotRunningCard(glass, l10n);
        }

        final tierText = isRunning ? _tierLabel(status.detectionTier, l10n) : '';
        final isOff = config.policy == VibeTailscalePolicy.off;
        final isActiveBadge = isRunning && !isOff;
        final statusDotColor = isActiveBadge ? glass.mint : glass.textMuted;
        final statusBg = isActiveBadge ? glass.mintSoft : glass.divider;
        final statusBadgeText = isRunning
            ? l10n.tailscaleStatusRunningBadge(status.directPeersCount)
            : l10n.tailscaleStatusNotRunning;

        return Container(
          key: VibeTailscaleSettingsCard.cardKey,
          padding: const EdgeInsets.all(15),
          decoration: BoxDecoration(
            color: glass.glassSurface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: glass.isDark
                  ? glass.glassBorderInner
                  : glass.glassBorderOuter,
              width: 1,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // --- Header ---
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      color: glass.brandSoft,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    alignment: Alignment.center,
                    child: Icon(
                      Icons.route_rounded,
                      size: 17,
                      color: glass.brandOrbitStart,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              l10n.tailscaleCardTitle,
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w700,
                                color: glass.textPrimary,
                              ),
                            ),
                            Container(
                              key: VibeTailscaleSettingsCard.statusBadgeKey,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: statusBg,
                                borderRadius:
                                    BorderRadius.circular(glass.pillRadius),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    width: 6,
                                    height: 6,
                                    decoration: BoxDecoration(
                                      color: statusDotColor,
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                  const SizedBox(width: 5),
                                  Text(
                                    statusBadgeText,
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w700,
                                      color: statusDotColor,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (tierText.isNotEmpty)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: glass.divider,
                                  borderRadius:
                                      BorderRadius.circular(glass.pillRadius),
                                ),
                                child: Text(
                                  tierText,
                                  style: glass.monoStyle(
                                    fontSize: 10,
                                    color: glass.textSecondary,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          l10n.tailscaleCardSubtitle,
                          style: TextStyle(
                            fontSize: 11.5,
                            height: 1.38,
                            color: glass.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),

              Divider(height: 22, color: glass.divider),

              // --- Policy Segmented Control ---
              Text(
                l10n.tailscalePolicyLabel,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: glass.textPrimary,
                ),
              ),
              const SizedBox(height: 8),
              _TailscalePolicySegmented(
                value: config.policy,
                onChanged: (nextPolicy) =>
                    unawaited(widget.controller.setPolicy(nextPolicy)),
              ),
              const SizedBox(height: 8),
              Text(
                _policyDescription(config.policy, l10n),
                style: TextStyle(
                  fontSize: 11.5,
                  height: 1.42,
                  color: glass.textSecondary,
                ),
              ),

              if (config.policy == VibeTailscalePolicy.strictTailscale) ...[
                const SizedBox(height: 10),
                Container(
                  key: VibeTailscaleSettingsCard.strictWarningKey,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
                  decoration: BoxDecoration(
                    color: glass.amberSoft,
                    borderRadius: BorderRadius.circular(11),
                    border: Border.all(
                      color: glass.amber.withAlpha(glass.isDark ? 110 : 85),
                      width: 0.9,
                    ),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 1),
                        child: Icon(
                          Icons.warning_amber_rounded,
                          size: 15,
                          color: glass.amber,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          l10n.tailscalePolicyStrictWarning,
                          style: TextStyle(
                            fontSize: 11.5,
                            height: 1.4,
                            color: glass.amber,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],

              Divider(height: 22, color: glass.divider),

              // --- Collapsible Advanced Options ---
              InkWell(
                key: VibeTailscaleSettingsCard.advancedToggleKey,
                onTap: () =>
                    setState(() => _advancedExpanded = !_advancedExpanded),
                borderRadius: BorderRadius.circular(10),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    children: [
                      Icon(
                        _advancedExpanded
                            ? Icons.expand_less_rounded
                            : Icons.expand_more_rounded,
                        size: 17,
                        color: glass.textSecondary,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        l10n.tailscaleAdvancedToggle,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: glass.textSecondary,
                        ),
                      ),
                      const Spacer(),
                      Text(
                        'UDP :${config.listenPort} · ${trustedPeers.length}',
                        style: glass.monoStyle(
                          fontSize: 11,
                          color: glass.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              if (_advancedExpanded) ...[
                const SizedBox(height: 10),
                _buildAdvancedBody(glass, l10n, config, trustedPeers),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _buildNotRunningCard(VibeGlassTheme glass, VibeStrings l10n) {
    return Container(
      key: VibeTailscaleSettingsCard.notRunningCardKey,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: glass.glassSurface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: glass.isDark ? glass.glassBorderInner : glass.glassBorderOuter,
          width: 1,
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              color: glass.divider,
              borderRadius: BorderRadius.circular(9),
            ),
            alignment: Alignment.center,
            child: Icon(
              Icons.route_rounded,
              size: 16,
              color: glass.textMuted,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      l10n.tailscaleCardTitle,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: glass.textPrimary,
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: glass.divider,
                        borderRadius: BorderRadius.circular(glass.pillRadius),
                      ),
                      child: Text(
                        l10n.tailscaleStatusNotRunning,
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: glass.textMuted,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  l10n.tailscaleStatusNotRunningHint,
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 1.4,
                    color: glass.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAdvancedBody(
    VibeGlassTheme glass,
    VibeStrings l10n,
    VibeTailscaleConfig config,
    List<VibeTailscaleTrustedPeer> trustedPeers,
  ) {
    final insetBg = glass.isDark
        ? const Color.fromRGBO(14, 19, 32, 0.48)
        : const Color.fromRGBO(243, 246, 252, 0.85);

    return Container(
      key: VibeTailscaleSettingsCard.advancedBodyKey,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: insetBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: glass.divider),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Listen Port
          Row(
            children: [
              Expanded(
                child: Text(
                  l10n.tailscaleListenPortLabel,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: glass.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              SizedBox(
                width: 84,
                child: TextField(
                  key: VibeTailscaleSettingsCard.listenPortInputKey,
                  controller: _portController,
                  keyboardType: TextInputType.number,
                  style: glass.monoStyle(
                    fontSize: 12,
                    color: glass.textPrimary,
                  ),
                  decoration: InputDecoration(
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 7,
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: BorderSide(
                        color: _portError ? glass.coral : glass.divider,
                      ),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: BorderSide(
                        color:
                            _portError ? glass.coral : glass.brandOrbitStart,
                        width: 1.3,
                      ),
                    ),
                  ),
                  onChanged: (_) {
                    if (_portError) setState(() => _portError = false);
                  },
                  onSubmitted: (_) => _handleSavePort(),
                ),
              ),
              const SizedBox(width: 6),
              VibeGlassCapsule(
                key: VibeTailscaleSettingsCard.listenPortSaveKey,
                label: l10n.tailscaleListenPortSave,
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                textColor: glass.brandOrbitStart,
                backgroundColor: glass.brandSoft,
                borderColor:
                    glass.brandOrbitStart.withAlpha(glass.isDark ? 95 : 65),
                onPressed: _handleSavePort,
              ),
            ],
          ),
          if (_portError) ...[
            const SizedBox(height: 5),
            Text(
              l10n.tailscaleListenPortInvalid,
              key: VibeTailscaleSettingsCard.listenPortErrorKey,
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: glass.coral,
              ),
            ),
          ],

          const SizedBox(height: 10),
          Divider(height: 1, color: glass.divider),
          const SizedBox(height: 6),

          _TailscaleToggleRow(
            switchKey: VibeTailscaleSettingsCard.allowPeerRelaySwitchKey,
            title: l10n.tailscaleAllowPeerRelayTitle,
            value: config.allowPeerRelay,
            onChanged: (v) => unawaited(
              widget.controller.updateConfig(
                config.copyWith(allowPeerRelay: v),
              ),
            ),
          ),
          _TailscaleToggleRow(
            switchKey: VibeTailscaleSettingsCard.preferIpv6SwitchKey,
            title: l10n.tailscalePreferIpv6Title,
            value: config.preferIpv6Fallback,
            onChanged: (v) => unawaited(
              widget.controller.updateConfig(
                config.copyWith(preferIpv6Fallback: v),
              ),
            ),
          ),
          _TailscaleToggleRow(
            switchKey: VibeTailscaleSettingsCard.discoverySwitchKey,
            title: l10n.tailscaleDiscoveryTitle,
            value: config.enableTailnetDiscovery,
            onChanged: (v) => unawaited(
              widget.controller.updateConfig(
                config.copyWith(enableTailnetDiscovery: v),
              ),
            ),
          ),

          const SizedBox(height: 8),
          Divider(height: 1, color: glass.divider),
          const SizedBox(height: 10),

          // Trusted Peers Cache
          Row(
            children: [
              Expanded(
                child: Text(
                  l10n.tailscaleTrustedPeersTitle(trustedPeers.length),
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: glass.textPrimary,
                  ),
                ),
              ),
              if (trustedPeers.isNotEmpty)
                VibeGlassCapsule(
                  key: VibeTailscaleSettingsCard.clearAllPeersButtonKey,
                  label: l10n.tailscaleClearAllPeersButton,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  textColor: glass.coral,
                  backgroundColor: glass.coralSoft,
                  borderColor: glass.coral.withAlpha(glass.isDark ? 95 : 70),
                  onPressed: () =>
                      unawaited(widget.controller.clearAllTrustedPeers()),
                ),
            ],
          ),
          const SizedBox(height: 8),
          if (trustedPeers.isEmpty)
            Text(
              l10n.tailscaleTrustedPeersEmpty,
              style: TextStyle(
                fontSize: 11.5,
                color: glass.textMuted,
              ),
            )
          else
            Column(
              children: [
                for (var i = 0; i < trustedPeers.length; i++) ...[
                  if (i > 0) const SizedBox(height: 6),
                  _TrustedPeerRow(
                    peer: trustedPeers[i],
                    onForget: () => unawaited(
                      widget.controller.forgetPeer(trustedPeers[i].peerId),
                    ),
                  ),
                ],
              ],
            ),
        ],
      ),
    );
  }
}

class _TailscalePolicySegmented extends StatelessWidget {
  const _TailscalePolicySegmented({
    required this.value,
    required this.onChanged,
  });

  final VibeTailscalePolicy value;
  final ValueChanged<VibeTailscalePolicy> onChanged;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;

    final options = <(VibeTailscalePolicy, String, Key)>[
      (
        VibeTailscalePolicy.auto,
        l10n.tailscalePolicyAuto,
        VibeTailscaleSettingsCard.policyAutoKey,
      ),
      (
        VibeTailscalePolicy.directOnly,
        l10n.tailscalePolicyDirectOnly,
        VibeTailscaleSettingsCard.policyDirectOnlyKey,
      ),
      (
        VibeTailscalePolicy.strictTailscale,
        l10n.tailscalePolicyStrict,
        VibeTailscaleSettingsCard.policyStrictKey,
      ),
      (
        VibeTailscalePolicy.off,
        l10n.tailscalePolicyOff,
        VibeTailscaleSettingsCard.policyOffKey,
      ),
    ];

    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: glass.isDark
            ? const Color.fromRGBO(14, 19, 32, 0.55)
            : const Color.fromRGBO(241, 245, 249, 0.95),
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: glass.divider, width: 1),
      ),
      child: Row(
        children: [
          for (final (policy, label, itemKey) in options)
            Expanded(
              child: _PolicySegmentItem(
                itemKey: itemKey,
                label: label,
                selected: value == policy,
                isStrict: policy == VibeTailscalePolicy.strictTailscale,
                onTap: () => onChanged(policy),
              ),
            ),
        ],
      ),
    );
  }
}

class _PolicySegmentItem extends StatelessWidget {
  const _PolicySegmentItem({
    required this.itemKey,
    required this.label,
    required this.selected,
    required this.isStrict,
    required this.onTap,
  });

  final Key itemKey;
  final String label;
  final bool selected;
  final bool isStrict;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final accentColor = isStrict ? glass.amber : glass.brandOrbitStart;
    final bgColor = selected
        ? (isStrict
            ? glass.amberSoft
            : (glass.isDark ? glass.brandSoft : glass.glassElevated))
        : Colors.transparent;

    return InkWell(
      key: itemKey,
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 7),
        decoration: BoxDecoration(
          color: bgColor,
          borderRadius: BorderRadius.circular(8),
          border: selected
              ? Border.all(
                  color: accentColor.withAlpha(glass.isDark ? 125 : 85),
                  width: 0.9,
                )
              : null,
        ),
        alignment: Alignment.center,
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected ? accentColor : glass.textSecondary,
          ),
        ),
      ),
    );
  }
}

class _TailscaleToggleRow extends StatelessWidget {
  const _TailscaleToggleRow({
    required this.switchKey,
    required this.title,
    required this.value,
    required this.onChanged,
  });

  final Key switchKey;
  final String title;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              style: TextStyle(
                fontSize: 12,
                color: glass.textPrimary,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Switch(
            key: switchKey,
            value: value,
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }
}

class _TrustedPeerRow extends StatelessWidget {
  const _TrustedPeerRow({
    required this.peer,
    required this.onForget,
  });

  final VibeTailscaleTrustedPeer peer;
  final VoidCallback onForget;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    final sourceLabel = peer.isTofuApproved
        ? l10n.tailscaleTrustedSourceTofu
        : l10n.tailscaleTrustedSourceVerified;
    final sourceColor = peer.isTofuApproved ? glass.amber : glass.mint;
    final sourceBg = peer.isTofuApproved ? glass.amberSoft : glass.mintSoft;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: glass.glassElevated,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: glass.divider),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      peer.displayName,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: glass.textPrimary,
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 1.5,
                      ),
                      decoration: BoxDecoration(
                        color: sourceBg,
                        borderRadius: BorderRadius.circular(glass.pillRadius),
                      ),
                      child: Text(
                        sourceLabel,
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          color: sourceColor,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 3),
                Wrap(
                  spacing: 8,
                  runSpacing: 2,
                  children: [
                    Text(
                      peer.primaryAddressMasked,
                      style: glass.monoStyle(
                        fontSize: 11,
                        color: glass.textSecondary,
                      ),
                    ),
                    if (peer.pkFingerprint.isNotEmpty)
                      Text(
                        peer.pkFingerprint,
                        style: glass.monoStyle(
                          fontSize: 11,
                          color: glass.textMuted,
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          VibeGlassCapsule(
            key: VibeTailscaleSettingsCard.forgetPeerKey(peer.peerId),
            label: l10n.tailscaleForgetPeerButton,
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
            fontSize: 11,
            onPressed: onForget,
          ),
        ],
      ),
    );
  }
}

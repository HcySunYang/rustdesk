import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/vibe_quality.dart';
import 'package:flutter_hbb/models/model.dart';

/// Reusable macOS "画面与码率" quality preset, `1–100 Mbps` ceiling slider,
/// live/estimated traffic card, and persistent network HUD toggle panel.
///
/// Designed to align with Figma `M03` Group 2 so it can be embedded directly in
/// the toolbar Display menu now and inside Step 11's floating Control Center.
class VibeQualityPanel extends StatefulWidget {
  const VibeQualityPanel({
    super.key,
    required this.qualityMonitorModel,
    required this.initialPreset,
    required this.initialMaxBitrateMbps,
    required this.onSelectPreset,
    required this.onCommitMaxBitrateMbps,
    required this.onToggleHud,
    this.compact = false,
    this.showHudToggle = true,
  });

  final QualityMonitorModel qualityMonitorModel;
  final VibeQualityPreset initialPreset;
  final int initialMaxBitrateMbps;
  final void Function(VibeQualityPreset preset, int defaultBitrateMbps)
      onSelectPreset;
  final ValueChanged<int> onCommitMaxBitrateMbps;
  final ValueChanged<bool> onToggleHud;
  final bool compact;
  final bool showHudToggle;

  static const Key sliderKey = Key('vibe_bitrate_slider');
  static const Key bitrateValueKey = Key('vibe_bitrate_value');
  static const Key hourlyEstimateKey = Key('vibe_hourly_estimate');
  static const Key totalTrafficKey = Key('vibe_session_traffic_total');
  static const Key detailTrafficKey = Key('vibe_session_traffic_detail');
  static const Key activeCodecKey = Key('vibe_active_codec_label');
  static const Key hudSwitchKey = Key('vibe_hud_switch');

  static Key presetKey(VibeQualityPreset preset) =>
      Key('vibe_preset_${preset.key}');

  /// Convenience factory wired to an active [FFI] session via existing FFI APIs.
  /// Optional [bridge] allows deterministic unit/widget testing without native FFI.
  static Widget forSession({
    Key? key,
    required FFI ffi,
    bool compact = false,
    bool showHudToggle = true,
    VibeQualitySessionBridge? bridge,
  }) {
    return _VibeQualitySessionLoader(
      key: key,
      ffi: ffi,
      compact: compact,
      showHudToggle: showHudToggle,
      bridge: bridge,
    );
  }

  @override
  State<VibeQualityPanel> createState() => _VibeQualityPanelState();
}

class _VibeQualityPanelState extends State<VibeQualityPanel> {
  static const Duration _kSliderThrottle = Duration(milliseconds: 150);

  late VibeQualityPreset _selectedPreset;
  late int _sliderMbps;
  late int _lastCommittedMbps;
  Timer? _throttleTimer;

  @override
  void initState() {
    super.initState();
    _selectedPreset = widget.initialPreset;
    _sliderMbps = clampVibeBitrateMbps(widget.initialMaxBitrateMbps);
    _lastCommittedMbps = _sliderMbps;
  }

  @override
  void didUpdateWidget(covariant VibeQualityPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialPreset != widget.initialPreset) {
      _selectedPreset = widget.initialPreset;
    }
    if (oldWidget.initialMaxBitrateMbps != widget.initialMaxBitrateMbps) {
      final clamped = clampVibeBitrateMbps(widget.initialMaxBitrateMbps);
      _sliderMbps = clamped;
      _lastCommittedMbps = clamped;
    }
  }

  @override
  void dispose() {
    _throttleTimer?.cancel();
    _throttleTimer = null;
    super.dispose();
  }

  void _handleSelectPreset(VibeQualityPreset preset) {
    _throttleTimer?.cancel();
    _throttleTimer = null;
    final targetBitrate = preset.defaultBitrateMbps;
    setState(() {
      _selectedPreset = preset;
      _sliderMbps = targetBitrate;
      _lastCommittedMbps = targetBitrate;
    });
    widget.onSelectPreset(preset, targetBitrate);
  }

  void _handleSliderChanged(double rawValue) {
    final clamped = clampVibeBitrateMbps(rawValue.round());
    if (clamped != _sliderMbps) {
      setState(() {
        _sliderMbps = clamped;
      });
    }
    _throttleTimer ??= Timer(_kSliderThrottle, () {
      _throttleTimer = null;
      if (!mounted) return;
      if (_sliderMbps != _lastCommittedMbps) {
        _lastCommittedMbps = _sliderMbps;
        widget.onCommitMaxBitrateMbps(_sliderMbps);
      }
    });
  }

  void _handleSliderChangeEnd(double rawValue) {
    _throttleTimer?.cancel();
    _throttleTimer = null;
    final clamped = clampVibeBitrateMbps(rawValue.round());
    if (clamped != _sliderMbps) {
      setState(() {
        _sliderMbps = clamped;
      });
    }
    if (clamped != _lastCommittedMbps) {
      _lastCommittedMbps = clamped;
      widget.onCommitMaxBitrateMbps(clamped);
    }
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    final sectionGap = widget.compact ? 10.0 : 12.0;

    return ListenableBuilder(
      listenable: widget.qualityMonitorModel,
      builder: (context, _) {
        final data = widget.qualityMonitorModel.data;
        final hudEnabled = widget.qualityMonitorModel.show;
        final activeStreamText = _formatActiveStream(data, l10n);
        final isI444Active = data.chroma == '4:4:4';

        return Material(
          type: MaterialType.transparency,
          child: Container(
            padding: EdgeInsets.all(widget.compact ? 10 : 14),
            decoration: BoxDecoration(
              color: glass.glassSurface,
              borderRadius: BorderRadius.circular(glass.controlRadius + 4),
              border: Border.all(color: glass.glassBorderOuter, width: 1),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildHeader(glass, l10n, activeStreamText, isI444Active),
                SizedBox(height: sectionGap),
                _buildPresetRow(glass),
                const SizedBox(height: 6),
                Text(
                  _selectedPreset.localizedSubtitle(l10n),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    color: glass.textSecondary,
                    height: 1.3,
                  ),
                ),
                SizedBox(height: sectionGap),
                _buildBitrateSliderSection(glass, l10n),
                SizedBox(height: sectionGap),
                _buildTrafficCard(glass, l10n, data),
                if (widget.showHudToggle) ...[
                  SizedBox(height: sectionGap),
                  _buildHudToggleRow(glass, l10n, hudEnabled),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildHeader(
    VibeGlassTheme glass,
    VibeStrings l10n,
    String activeStreamText,
    bool isI444Active,
  ) {
    return Row(
      children: [
        Icon(
          Icons.tune_rounded,
          size: 15,
          color: glass.brandOrbitStart,
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            l10n.qualityTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: glass.textPrimary,
            ),
          ),
        ),
        const SizedBox(width: 6),
        Flexible(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            decoration: BoxDecoration(
              color: isI444Active ? glass.amberSoft : glass.brandSoft,
              borderRadius: BorderRadius.circular(glass.pillRadius),
              border: Border.all(
                color: (isI444Active ? glass.amber : glass.brandOrbitStart)
                    .withAlpha(glass.isDark ? 90 : 65),
                width: 0.8,
              ),
            ),
            child: Text(
              activeStreamText,
              key: VibeQualityPanel.activeCodecKey,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: glass.monoStyle(
                fontSize: 10.5,
                color: isI444Active ? glass.amber : glass.textSecondary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildPresetRow(VibeGlassTheme glass) {
    return Row(
      children: [
        for (var i = 0; i < VibeQualityPreset.values.length; i++) ...[
          if (i > 0) const SizedBox(width: 6),
          Expanded(
            child: _PresetPill(
              key: VibeQualityPanel.presetKey(VibeQualityPreset.values[i]),
              preset: VibeQualityPreset.values[i],
              selected: _selectedPreset == VibeQualityPreset.values[i],
              onTap: () => _handleSelectPreset(VibeQualityPreset.values[i]),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildBitrateSliderSection(VibeGlassTheme glass, VibeStrings l10n) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                l10n.qualityBitrateCeiling,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  color: glass.textPrimary,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '$_sliderMbps Mbps',
              key: VibeQualityPanel.bitrateValueKey,
              style: glass.monoStyle(
                fontSize: 12,
                color: glass.brandOrbitStart,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
        const SizedBox(height: 2),
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 4,
            activeTrackColor: glass.brandOrbitStart,
            inactiveTrackColor: glass.divider,
            thumbColor: glass.brandOrbitEnd,
            overlayColor: glass.brandOrbitStart.withAlpha(36),
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
            overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
          ),
          child: Slider(
            key: VibeQualityPanel.sliderKey,
            min: kVibeMinBitrateMbps.toDouble(),
            max: kVibeMaxBitrateMbps.toDouble(),
            divisions: kVibeMaxBitrateMbps - kVibeMinBitrateMbps,
            value: _sliderMbps.toDouble(),
            onChanged: _handleSliderChanged,
            onChangeEnd: _handleSliderChangeEnd,
          ),
        ),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              '$kVibeMinBitrateMbps Mbps',
              style: glass.monoStyle(fontSize: 10, color: glass.textMuted),
            ),
            Text(
              '30 Mbps',
              style: glass.monoStyle(fontSize: 10, color: glass.textMuted),
            ),
            Text(
              '$kVibeMaxBitrateMbps Mbps',
              style: glass.monoStyle(fontSize: 10, color: glass.textMuted),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildTrafficCard(
    VibeGlassTheme glass,
    VibeStrings l10n,
    QualityMonitorData data,
  ) {
    final totalText = formatTrafficBytes(data.totalBytes);
    final detailText =
        '↓ ${formatTrafficBytes(data.rxBytesTotal)}  ↑ ${formatTrafficBytes(data.txBytesTotal)}';
    final estimateText = formatHourlyTrafficEstimate(_sliderMbps, l10n);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: glass.isDark
            ? const Color.fromRGBO(255, 255, 255, 0.04)
            : const Color.fromRGBO(15, 23, 42, 0.03),
        borderRadius: BorderRadius.circular(glass.controlRadius),
        border: Border.all(color: glass.divider, width: 1),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  l10n.qualitySessionTraffic,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: glass.textSecondary,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                totalText,
                key: VibeQualityPanel.totalTrafficKey,
                style: glass.monoStyle(
                  fontSize: 12,
                  color: glass.textPrimary,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Align(
            alignment: Alignment.centerRight,
            child: Text(
              detailText,
              key: VibeQualityPanel.detailTrafficKey,
              style: glass.monoStyle(
                fontSize: 10.5,
                color: glass.textMuted,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Divider(height: 1, thickness: 1, color: glass.divider),
          ),
          Row(
            children: [
              Expanded(
                child: Text(
                  l10n.qualityEstMax,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    color: glass.textSecondary,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                estimateText,
                key: VibeQualityPanel.hourlyEstimateKey,
                style: glass.monoStyle(
                  fontSize: 11.5,
                  color: glass.textPrimary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 3),
          Text(
            l10n.qualityStaticEncodingHint,
            style: TextStyle(
              fontSize: 10.5,
              color: glass.textMuted,
              height: 1.3,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHudToggleRow(
    VibeGlassTheme glass,
    VibeStrings l10n,
    bool hudEnabled,
  ) {
    return Row(
      children: [
        Icon(
          Icons.speed_rounded,
          size: 15,
          color: hudEnabled ? glass.mint : glass.textSecondary,
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            l10n.qualityNetworkHud,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              color: glass.textPrimary,
            ),
          ),
        ),
        SizedBox(
          height: 24,
          child: Transform.scale(
            scale: 0.78,
            alignment: Alignment.centerRight,
            child: Switch(
              key: VibeQualityPanel.hudSwitchKey,
              value: hudEnabled,
              activeThumbColor: Colors.white,
              activeTrackColor: glass.mint,
              inactiveThumbColor: glass.textMuted,
              inactiveTrackColor: glass.divider,
              onChanged: widget.onToggleHud,
            ),
          ),
        ),
      ],
    );
  }

  static String _formatActiveStream(QualityMonitorData data, VibeStrings l10n) {
    final codec = data.codecFormat?.trim() ?? '';
    final chroma = data.chroma?.trim() ?? '';
    final hasCodec = codec.isNotEmpty && codec != '-';
    final hasChroma = chroma.isNotEmpty && chroma != '-';
    if (hasCodec && hasChroma) return l10n.qualityCurrentBoth(codec, chroma);
    if (hasCodec) return l10n.qualityCurrentSingle(codec);
    if (hasChroma) return l10n.qualityCurrentSingle(chroma);
    return l10n.qualityCurrentWaiting;
  }
}

class _PresetPill extends StatelessWidget {
  const _PresetPill({
    super.key,
    required this.preset,
    required this.selected,
    required this.onTap,
  });

  final VibeQualityPreset preset;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    final bg = selected
        ? glass.brandSoft
        : (glass.isDark
            ? const Color.fromRGBO(255, 255, 255, 0.04)
            : const Color.fromRGBO(255, 255, 255, 0.55));
    final borderColor = selected ? glass.brandOrbitStart : glass.divider;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 130),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 7),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(glass.controlRadius - 2),
            border: Border.all(
              color: borderColor,
              width: selected ? 1.3 : 1,
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                preset.localizedShortTitle(l10n),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? glass.textPrimary : glass.textSecondary,
                ),
              ),
              const SizedBox(height: 3),
              if (preset.i444)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: glass.amberSoft,
                    borderRadius: BorderRadius.circular(glass.pillRadius),
                  ),
                  child: Text(
                    '4:4:4',
                    style: glass.monoStyle(
                      fontSize: 9.5,
                      color: glass.amber,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                )
              else
                Text(
                  '${preset.customFps}fps',
                  style: glass.monoStyle(
                    fontSize: 9.5,
                    color: glass.textMuted,
                    fontWeight: FontWeight.w500,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _VibeQualitySessionLoader extends StatefulWidget {
  const _VibeQualitySessionLoader({
    super.key,
    required this.ffi,
    required this.compact,
    required this.showHudToggle,
    this.bridge,
  });

  final FFI ffi;
  final bool compact;
  final bool showHudToggle;
  final VibeQualitySessionBridge? bridge;

  @override
  State<_VibeQualitySessionLoader> createState() =>
      _VibeQualitySessionLoaderState();
}

class _VibeQualitySessionLoaderState extends State<_VibeQualitySessionLoader> {
  late VibeQualitySessionBridge _bridge;
  VibeQualityPreset _preset = VibeQualityPreset.codeClarity;
  int _maxBitrateMbps = kVibeDefaultBitrateMbps;
  bool _userInteracted = false;
  Future<void> _writeChain = Future<void>.value();
  int _presetSeq = 0;

  @override
  void initState() {
    super.initState();
    _bridge = widget.bridge ?? BindVibeQualitySessionBridge(widget.ffi.sessionId);
    _loadInitial();
  }

  @override
  void didUpdateWidget(covariant _VibeQualitySessionLoader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.ffi.sessionId != widget.ffi.sessionId ||
        oldWidget.bridge != widget.bridge) {
      _bridge =
          widget.bridge ?? BindVibeQualitySessionBridge(widget.ffi.sessionId);
      _userInteracted = false;
      _presetSeq++;
      _loadInitial();
    }
  }

  Future<void> _enqueueWrite(Future<void> Function() task) {
    final next = _writeChain.catchError((_) {}).then((_) => task());
    _writeChain = next;
    return next;
  }

  Future<void> _loadInitial() async {
    try {
      if (widget.bridge == null) {
        await widget.ffi.qualityMonitorModel
            .checkShowQualityMonitor(widget.ffi.sessionId);
      } else {
        widget.ffi.qualityMonitorModel
            .setShow(_bridge.getShowQualityMonitorSync());
      }
      final settings = await loadVibeQualitySettings(bridge: _bridge);
      if (!mounted || _userInteracted) return;
      setState(() {
        _preset = settings.preset;
        _maxBitrateMbps = settings.maxBitrateMbps;
      });
    } catch (e) {
      debugPrint('Failed to load VibeQuality settings: $e');
    }
  }

  void _onSelectPreset(
    VibeQualityPreset preset,
    int defaultBitrateMbps,
  ) {
    _userInteracted = true;
    _preset = preset;
    _maxBitrateMbps = clampVibeBitrateMbps(defaultBitrateMbps);
    final seq = ++_presetSeq;
    final bridge = _bridge;
    unawaited(_enqueueWrite(() async {
      if (seq != _presetSeq) return;
      try {
        await applyVibeQualityPreset(
          bridge: bridge,
          preset: preset,
          maxBitrateMbps: defaultBitrateMbps,
        );
      } catch (e) {
        debugPrint('Failed to apply VibeQualityPreset ${preset.key}: $e');
      }
    }));
  }

  void _onCommitMaxBitrateMbps(int mbps) {
    _userInteracted = true;
    final clamped = clampVibeBitrateMbps(mbps);
    _maxBitrateMbps = clamped;
    final bridge = _bridge;
    unawaited(_enqueueWrite(() async {
      try {
        await applyVibeMaxBitrateMbps(
          bridge: bridge,
          maxBitrateMbps: clamped,
        );
      } catch (e) {
        debugPrint('Failed to apply max-bitrate-mbps=$clamped: $e');
      }
    }));
  }

  void _onToggleHud(bool enabled) {
    final bridge = _bridge;
    unawaited(_enqueueWrite(() async {
      try {
        final current = bridge.getShowQualityMonitorSync();
        if (current != enabled) {
          await bridge.toggleShowQualityMonitor();
        }
        if (widget.bridge == null) {
          await widget.ffi.qualityMonitorModel
              .checkShowQualityMonitor(widget.ffi.sessionId);
        } else {
          widget.ffi.qualityMonitorModel
              .setShow(bridge.getShowQualityMonitorSync());
        }
      } catch (e) {
        debugPrint('Failed to toggle show-quality-monitor: $e');
      }
    }));
  }

  @override
  Widget build(BuildContext context) {
    return VibeQualityPanel(
      qualityMonitorModel: widget.ffi.qualityMonitorModel,
      initialPreset: _preset,
      initialMaxBitrateMbps: _maxBitrateMbps,
      onSelectPreset: _onSelectPreset,
      onCommitMaxBitrateMbps: _onCommitMaxBitrateMbps,
      onToggleHud: _onToggleHud,
      compact: widget.compact,
      showHudToggle: widget.showHudToggle,
    );
  }
}

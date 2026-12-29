import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_dialogs.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_widgets.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/desktop/pages/vibe_kvm_controller.dart';

/// Result returned when the user confirms [VibeKvmSetupDialog].
@immutable
class VibeKvmSetupResult {
  const VibeKvmSetupResult({
    required this.layout,
    required this.preferThunderboltBridge,
    required this.dragDropEnabled,
    required this.startOrApplyLive,
  });

  final VibeKvmLayoutConfig layout;
  final bool preferThunderboltBridge;
  final bool dragDropEnabled;
  final bool startOrApplyLive;
}

/// Presents the dual-Mac multi-display topology & preferences modal (`K02` /
/// `K02-Dark`). Uses pure translucent `VibeGlass` styling with zero
/// `BackdropFilter`.
Future<VibeKvmSetupResult?> showVibeKvmSetupDialog(
  BuildContext context, {
  required String peerId,
  required String peerName,
  required List<VibeKvmDisplay> localDisplays,
  required List<VibeKvmDisplay> remoteDisplays,
  required VibeKvmLayoutConfig initialLayout,
  required bool initialPreferThunderbolt,
  required bool initialDragDropEnabled,
  bool isLiveSession = false,
  Future<List<VibeKvmDisplay>> Function()? onRedetectDisplays,
  VoidCallback? onOpenDeskSyncSettings,
}) {
  return showDialog<VibeKvmSetupResult>(
    context: context,
    barrierColor: VibeGlassTheme.of(context).isDark
        ? const Color.fromRGBO(2, 6, 23, 0.62)
        : const Color.fromRGBO(15, 23, 42, 0.34),
    builder: (ctx) => VibeKvmSetupDialog(
      peerId: peerId,
      peerName: peerName,
      localDisplays: localDisplays,
      remoteDisplays: remoteDisplays,
      initialLayout: initialLayout,
      initialPreferThunderbolt: initialPreferThunderbolt,
      initialDragDropEnabled: initialDragDropEnabled,
      isLiveSession: isLiveSession,
      onRedetectDisplays: onRedetectDisplays,
      onOpenDeskSyncSettings: onOpenDeskSyncSettings,
    ),
  );
}

/// Interactive multi-display topology editor and Input Share preferences modal.
class VibeKvmSetupDialog extends StatefulWidget {
  const VibeKvmSetupDialog({
    super.key,
    required this.peerId,
    required this.peerName,
    required this.localDisplays,
    required this.remoteDisplays,
    required this.initialLayout,
    required this.initialPreferThunderbolt,
    required this.initialDragDropEnabled,
    this.isLiveSession = false,
    this.onRedetectDisplays,
    this.onOpenDeskSyncSettings,
  });

  final String peerId;
  final String peerName;
  final List<VibeKvmDisplay> localDisplays;
  final List<VibeKvmDisplay> remoteDisplays;
  final VibeKvmLayoutConfig initialLayout;
  final bool initialPreferThunderbolt;
  final bool initialDragDropEnabled;
  final bool isLiveSession;
  final Future<List<VibeKvmDisplay>> Function()? onRedetectDisplays;
  final VoidCallback? onOpenDeskSyncSettings;

  @override
  State<VibeKvmSetupDialog> createState() => _VibeKvmSetupDialogState();
}

class _VibeKvmSetupDialogState extends State<VibeKvmSetupDialog> {
  late List<VibeKvmDisplay> _localDisplays;
  late VibeKvmLayoutConfig _layout;
  late bool _preferThunderbolt;
  late bool _dragDropEnabled;
  late int _lastNonZeroDeadzonePx;
  bool _advancedExpanded = false;
  bool _redetecting = false;

  // Hotkey recording state
  bool _recordingHotkey = false;
  String? _hotkeyError;
  final FocusNode _hotkeyFocusNode = FocusNode(debugLabel: 'kvm-hotkey-record');

  @override
  void initState() {
    super.initState();
    _localDisplays = widget.localDisplays.isNotEmpty
        ? widget.localDisplays
        : const [
            VibeKvmDisplay(
              displayId: 1,
              x: 0,
              y: 0,
              width: 2560,
              height: 1440,
              isPrimary: true,
            ),
          ];
    _preferThunderbolt = widget.initialPreferThunderbolt;
    _dragDropEnabled = widget.initialDragDropEnabled;
    _layout = _normalizeLayoutToDisplays(widget.initialLayout, _localDisplays);
    _lastNonZeroDeadzonePx = _layout.cornerDeadzonePx > 0
        ? _layout.cornerDeadzonePx
        : kDefaultVibeKvmCornerDeadzonePx;
  }

  @override
  void dispose() {
    _hotkeyFocusNode.dispose();
    super.dispose();
  }

  VibeKvmLayoutConfig _normalizeLayoutToDisplays(
    VibeKvmLayoutConfig candidate,
    List<VibeKvmDisplay> displays,
  ) {
    final target = resolveVibeKvmTargetDisplay(displays, candidate.targetDisplayId);
    if (target == null) return candidate.sanitized();
    var edge = candidate.edge;
    if (!isVibeKvmDisplayEdgeOpen(displays, target, edge)) {
      for (final e in VibeKvmEdge.values) {
        if (isVibeKvmDisplayEdgeOpen(displays, target, e)) {
          edge = e;
          break;
        }
      }
    }
    return candidate.copyWith(
      targetDisplayId: target.displayId,
      edge: edge,
    );
  }

  VibeKvmDisplay get _selectedDisplay {
    return resolveVibeKvmTargetDisplay(
          _localDisplays,
          _layout.targetDisplayId,
        ) ??
        _localDisplays.first;
  }

  void _selectDisplayAndEdge(int displayId, VibeKvmEdge edge) {
    final target = resolveVibeKvmTargetDisplay(_localDisplays, displayId);
    if (target == null) return;
    var nextEdge = edge;
    if (!isVibeKvmDisplayEdgeOpen(_localDisplays, target, nextEdge)) {
      for (final e in VibeKvmEdge.values) {
        if (isVibeKvmDisplayEdgeOpen(_localDisplays, target, e)) {
          nextEdge = e;
          break;
        }
      }
    }
    setState(() {
      _layout = _layout.copyWith(
        targetDisplayId: target.displayId,
        edge: nextEdge,
      );
    });
  }

  Future<void> _handleRedetectDisplays() async {
    if (widget.onRedetectDisplays == null || _redetecting) return;
    setState(() => _redetecting = true);
    try {
      final refreshed = await widget.onRedetectDisplays!();
      if (!mounted) return;
      if (refreshed.isNotEmpty) {
        setState(() {
          _localDisplays = refreshed;
          _layout = _normalizeLayoutToDisplays(_layout, _localDisplays);
        });
      }
    } finally {
      if (mounted) {
        setState(() => _redetecting = false);
      }
    }
  }

  void _startRecordingHotkey() {
    setState(() {
      _recordingHotkey = true;
      _hotkeyError = null;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _hotkeyFocusNode.requestFocus();
    });
  }

  void _stopRecordingHotkey() {
    if (!_recordingHotkey) return;
    setState(() {
      _recordingHotkey = false;
    });
  }

  KeyEventResult _handleHotkeyKeyEvent(FocusNode node, KeyEvent event) {
    if (!_recordingHotkey) return KeyEventResult.ignored;
    if (event is! KeyDownEvent) return KeyEventResult.handled;

    if (isVibeKvmModifierOnlyKey(event.logicalKey)) {
      return KeyEventResult.handled;
    }

    final l10n = context.vibeL10n;
    final keycode = vibeKvmMacKeyCodeFromEvent(event);
    final ctrl = HardwareKeyboard.instance.isControlPressed;
    final opt = HardwareKeyboard.instance.isAltPressed;
    final cmd = HardwareKeyboard.instance.isMetaPressed;
    final shift = HardwareKeyboard.instance.isShiftPressed;

    // Bare Escape cancels recording cleanly.
    if (keycode == kMacVkEscape && !ctrl && !opt && !cmd && !shift) {
      setState(() {
        _recordingHotkey = false;
        _hotkeyError = null;
      });
      return KeyEventResult.handled;
    }

    if (keycode == null) {
      return KeyEventResult.handled;
    }

    final candidate = VibeKvmHotkey(
      keycode: keycode,
      control: ctrl,
      option: opt,
      command: cmd,
      shift: shift,
    );

    if (candidate.isForbiddenEscape) {
      setState(() {
        _hotkeyError = l10n.kvmHotkeyForbiddenEscapeError;
      });
      return KeyEventResult.handled;
    }

    if (!candidate.hasModifier) {
      setState(() {
        _hotkeyError = l10n.kvmHotkeyNeedModifierError;
      });
      return KeyEventResult.handled;
    }

    setState(() {
      _layout = _layout.copyWith(toggleHotkey: candidate);
      _recordingHotkey = false;
      _hotkeyError = null;
    });
    return KeyEventResult.handled;
  }

  void _submit({required bool startOrApplyLive}) {
    Navigator.of(context).pop(
      VibeKvmSetupResult(
        layout: _layout.sanitized(),
        preferThunderboltBridge: _preferThunderbolt,
        dragDropEnabled: _dragDropEnabled,
        startOrApplyLive: startOrApplyLive,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    final isDark = glass.isDark;
    final surfaceBg = isDark
        ? const Color.fromRGBO(22, 30, 48, 0.96)
        : const Color.fromRGBO(249, 251, 255, 0.97);
    final innerCardBg = isDark
        ? const Color.fromRGBO(32, 43, 66, 0.88)
        : const Color.fromRGBO(255, 255, 255, 0.92);
    final borderColor = isDark
        ? const Color.fromRGBO(255, 255, 255, 0.14)
        : const Color.fromRGBO(15, 23, 42, 0.09);

    final badgeText = widget.remoteDisplays.isNotEmpty
        ? l10n.kvmSetupDetectedDisplaysBadge(
            _localDisplays.length,
            widget.remoteDisplays.length,
          )
        : l10n.kvmSetupDetectedLocalOnlyBadge(_localDisplays.length);

    return Dialog(
      key: const ValueKey('vibe-kvm-setup-dialog'),
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 28, vertical: 20),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 920, maxHeight: 740),
        child: Container(
          decoration: BoxDecoration(
            color: surfaceBg,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: borderColor, width: 1),
            boxShadow: [
              BoxShadow(
                color: isDark
                    ? const Color.fromRGBO(2, 6, 23, 0.60)
                    : const Color.fromRGBO(15, 23, 42, 0.16),
                blurRadius: 34,
                offset: const Offset(0, 14),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(21),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildHeader(context, glass, l10n, badgeText),
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(22, 4, 22, 16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _VibeKvmTopologyCanvas(
                          localDisplays: _localDisplays,
                          remoteDisplays: widget.remoteDisplays,
                          peerName: widget.peerName,
                          selectedDisplayId: _selectedDisplay.displayId,
                          selectedEdge: _layout.edge,
                          cornerDeadzonePx: _layout.cornerDeadzonePx,
                          redetecting: _redetecting,
                          onSelectDisplayAndEdge: _selectDisplayAndEdge,
                          onRedetectDisplays: widget.onRedetectDisplays != null
                              ? _handleRedetectDisplays
                              : null,
                        ),
                        const SizedBox(height: 12),
                        _buildQuickEdgeBar(
                          context,
                          glass,
                          l10n,
                          innerCardBg,
                          borderColor,
                        ),
                        const SizedBox(height: 12),
                        LayoutBuilder(
                          builder: (ctx, box) {
                            final sideBySide = box.maxWidth >= 660;
                            final prefsCard = _buildPreferencesCard(
                              ctx,
                              glass,
                              l10n,
                              innerCardBg,
                              borderColor,
                            );
                            final hotkeyCard = _buildHotkeysCard(
                              ctx,
                              glass,
                              l10n,
                              innerCardBg,
                              borderColor,
                            );
                            if (!sideBySide) {
                              return Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  prefsCard,
                                  const SizedBox(height: 12),
                                  hotkeyCard,
                                ],
                              );
                            }
                            return Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(flex: 52, child: prefsCard),
                                const SizedBox(width: 12),
                                Expanded(flex: 48, child: hotkeyCard),
                              ],
                            );
                          },
                        ),
                        const SizedBox(height: 12),
                        _buildAdvancedSection(
                          context,
                          glass,
                          l10n,
                          innerCardBg,
                          borderColor,
                        ),
                        if (widget.onOpenDeskSyncSettings != null) ...[
                          const SizedBox(height: 12),
                          _buildDeskSyncQuickLinkBanner(
                            context,
                            glass,
                            l10n,
                            innerCardBg,
                            borderColor,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
                _buildFooter(context, glass, l10n, borderColor),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDeskSyncQuickLinkBanner(
    BuildContext context,
    VibeGlassTheme glass,
    VibeStrings l10n,
    Color cardBg,
    Color borderColor,
  ) {
    return Container(
      key: const ValueKey('vibe-kvm-desk-sync-quick-link'),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: borderColor, width: 1),
      ),
      child: Row(
        children: [
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              color: glass.brandSoft,
              borderRadius: BorderRadius.circular(8),
            ),
            alignment: Alignment.center,
            child: Icon(
              Icons.sync_lock_rounded,
              size: 15,
              color: glass.brandOrbitStart,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.deskSyncKvmQuickLinkTitle,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: glass.textPrimary,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  l10n.deskSyncKvmQuickLinkSubtitle,
                  style: TextStyle(
                    fontSize: 11,
                    color: glass.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          VibeGlassDialogButton(
            key: const ValueKey('vibe-kvm-open-desk-sync-btn'),
            label: l10n.deskSyncKvmQuickLinkAction,
            variant: VibeGlassButtonVariant.secondary,
            minHeight: 30,
            horizontalPadding: 11,
            onPressed: () {
              Navigator.of(context).pop();
              widget.onOpenDeskSyncSettings?.call();
            },
          ),
        ],
      ),
    );
  }

  Widget _buildHeader(
    BuildContext context,
    VibeGlassTheme glass,
    VibeStrings l10n,
    String badgeText,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 18, 18, 12),
      child: Row(
        children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              color: glass.brandSoft,
              borderRadius: BorderRadius.circular(9),
            ),
            alignment: Alignment.center,
            child: Icon(
              Icons.keyboard_alt_outlined,
              size: 17,
              color: glass.brandOrbitStart,
            ),
          ),
          const SizedBox(width: 10),
          Flexible(
            child: Text(
              l10n.kvmSetupDialogTitle(widget.peerName),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 16.5,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.2,
                color: glass.textPrimary,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: glass.mintSoft,
              borderRadius: BorderRadius.circular(glass.pillRadius),
              border: Border.all(
                color: glass.mint.withAlpha(glass.isDark ? 90 : 65),
                width: 1,
              ),
            ),
            child: Text(
              badgeText,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: glass.mint,
              ),
            ),
          ),
          const Spacer(),
          IconButton(
            key: const ValueKey('vibe-kvm-setup-close'),
            onPressed: () => Navigator.of(context).pop(),
            icon: Icon(Icons.close_rounded, size: 18, color: glass.textSecondary),
            splashRadius: 16,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints.tightFor(width: 30, height: 30),
          ),
        ],
      ),
    );
  }

  Widget _buildQuickEdgeBar(
    BuildContext context,
    VibeGlassTheme glass,
    VibeStrings l10n,
    Color cardBg,
    Color borderColor,
  ) {
    final selected = _selectedDisplay;
    final edges = <(VibeKvmEdge, String)>[
      (VibeKvmEdge.left, l10n.kvmEdgeLeft),
      (VibeKvmEdge.right, l10n.kvmEdgeRight),
      (VibeKvmEdge.top, l10n.kvmEdgeTop),
      (VibeKvmEdge.bottom, l10n.kvmEdgeBottom),
    ];

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: borderColor, width: 1),
      ),
      child: Wrap(
        spacing: 10,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        alignment: WrapAlignment.spaceBetween,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                l10n.kvmSetupQuickEdgeLabel,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: glass.textPrimary,
                ),
              ),
              const SizedBox(width: 10),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(
                  color: glass.isDark
                      ? const Color.fromRGBO(15, 23, 42, 0.65)
                      : const Color.fromRGBO(243, 246, 252, 0.95),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: borderColor, width: 1),
                ),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<int>(
                    key: const ValueKey('vibe-kvm-display-dropdown'),
                    value: selected.displayId,
                    isDense: true,
                    dropdownColor: cardBg,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: glass.textPrimary,
                    ),
                    items: [
                      for (var i = 0; i < _localDisplays.length; i++)
                        DropdownMenuItem<int>(
                          value: _localDisplays[i].displayId,
                          child: Text(
                            l10n.kvmSetupDisplayLabel(
                              i + 1,
                              _localDisplays[i].isPrimary,
                            ),
                          ),
                        ),
                    ],
                    onChanged: (nextId) {
                      if (nextId != null) {
                        _selectDisplayAndEdge(nextId, _layout.edge);
                      }
                    },
                  ),
                ),
              ),
            ],
          ),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final (edge, label) in edges)
                _buildEdgePill(
                  glass: glass,
                  l10n: l10n,
                  edge: edge,
                  label: label,
                  isOpen: isVibeKvmDisplayEdgeOpen(
                    _localDisplays,
                    selected,
                    edge,
                  ),
                  isSelected: _layout.edge == edge,
                  onTap: () => _selectDisplayAndEdge(selected.displayId, edge),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildEdgePill({
    required VibeGlassTheme glass,
    required VibeStrings l10n,
    required VibeKvmEdge edge,
    required String label,
    required bool isOpen,
    required bool isSelected,
    required VoidCallback onTap,
  }) {
    final pill = MouseRegion(
      cursor: isOpen ? SystemMouseCursors.click : SystemMouseCursors.forbidden,
      child: GestureDetector(
        key: ValueKey('vibe-kvm-edge-${edge.wireValue}'),
        onTap: isOpen ? onTap : null,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 130),
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
          decoration: BoxDecoration(
            gradient: isSelected && isOpen ? glass.orbitGradient : null,
            color: isSelected && isOpen
                ? null
                : (isOpen
                    ? (glass.isDark
                        ? const Color.fromRGBO(255, 255, 255, 0.06)
                        : const Color.fromRGBO(243, 246, 252, 0.90))
                    : glass.divider),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: isSelected && isOpen
                  ? Colors.transparent
                  : glass.glassBorderOuter,
              width: 1,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
              color: isSelected && isOpen
                  ? (glass.isDark ? const Color(0xFF0F172A) : Colors.white)
                  : (isOpen ? glass.textPrimary : glass.textMuted),
            ),
          ),
        ),
      ),
    );
    if (isOpen) return pill;
    return Tooltip(message: l10n.kvmEdgeBlockedTooltip, child: pill);
  }

  Widget _buildPreferencesCard(
    BuildContext context,
    VibeGlassTheme glass,
    VibeStrings l10n,
    Color cardBg,
    Color borderColor,
  ) {
    final deadzoneEnabled = _layout.cornerDeadzonePx > 0;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: borderColor, width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _KvmPrefSwitchRow(
            switchKey: const ValueKey('vibe-kvm-pref-edge-switch'),
            title: l10n.kvmPrefEdgeSwitchTitle,
            subtitle: l10n.kvmPrefEdgeSwitchDesc,
            value: _layout.edgeSwitchEnabled,
            onChanged: (v) => setState(
              () => _layout = _layout.copyWith(edgeSwitchEnabled: v),
            ),
          ),
          const SizedBox(height: 10),
          _KvmPrefSwitchRow(
            switchKey: const ValueKey('vibe-kvm-pref-corner-deadzone'),
            title: l10n.kvmPrefCornerDeadzoneTitle(
              deadzoneEnabled
                  ? _layout.cornerDeadzonePx
                  : _lastNonZeroDeadzonePx,
            ),
            subtitle: l10n.kvmPrefCornerDeadzoneDesc,
            value: deadzoneEnabled,
            onChanged: (v) => setState(() {
              if (v) {
                _layout = _layout.copyWith(
                  cornerDeadzonePx: _lastNonZeroDeadzonePx,
                );
              } else {
                if (_layout.cornerDeadzonePx > 0) {
                  _lastNonZeroDeadzonePx = _layout.cornerDeadzonePx;
                }
                _layout = _layout.copyWith(cornerDeadzonePx: 0);
              }
            }),
          ),
          const SizedBox(height: 10),
          _KvmPrefSwitchRow(
            switchKey: const ValueKey('vibe-kvm-pref-drag-drop'),
            title: l10n.kvmPrefDragDropTitle,
            subtitle: l10n.kvmPrefDragDropDesc,
            value: _dragDropEnabled,
            onChanged: (v) => setState(() => _dragDropEnabled = v),
          ),
          const SizedBox(height: 10),
          _KvmPrefSwitchRow(
            switchKey: const ValueKey('vibe-kvm-pref-thunderbolt'),
            title: l10n.kvmPrefPreferThunderboltTitle,
            subtitle: l10n.kvmPrefPreferThunderboltDesc,
            value: _preferThunderbolt,
            onChanged: (v) => setState(() => _preferThunderbolt = v),
          ),
        ],
      ),
    );
  }

  Widget _buildHotkeysCard(
    BuildContext context,
    VibeGlassTheme glass,
    VibeStrings l10n,
    Color cardBg,
    Color borderColor,
  ) {
    final hotkey = _layout.toggleHotkey;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: borderColor, width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l10n.kvmHotkeySectionTitle,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: glass.textPrimary,
            ),
          ),
          const SizedBox(height: 10),
          Focus(
            focusNode: _hotkeyFocusNode,
            onKeyEvent: _handleHotkeyKeyEvent,
            onFocusChange: (focused) {
              if (!focused && _recordingHotkey) {
                _stopRecordingHotkey();
              }
            },
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        l10n.kvmHotkeyToggleLabel,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: glass.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        l10n.kvmHotkeyToggleHint,
                        style: TextStyle(
                          fontSize: 11,
                          color: glass.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    key: const ValueKey('vibe-kvm-hotkey-recorder'),
                    onTap: _recordingHotkey
                        ? _stopRecordingHotkey
                        : _startRecordingHotkey,
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 120),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: _recordingHotkey
                            ? glass.brandSoft
                            : (glass.isDark
                                ? const Color.fromRGBO(255, 255, 255, 0.05)
                                : const Color.fromRGBO(243, 246, 252, 0.90)),
                        borderRadius: BorderRadius.circular(9),
                        border: Border.all(
                          color: _recordingHotkey
                              ? glass.brandOrbitStart
                              : borderColor,
                          width: _recordingHotkey ? 1.4 : 1,
                        ),
                      ),
                      child: _recordingHotkey
                          ? Text(
                              l10n.kvmHotkeyRecordingPrompt,
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: glass.brandOrbitStart,
                              ),
                            )
                          : hotkey == null
                              ? Text(
                                  l10n.kvmHotkeyNotSet,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: glass.textMuted,
                                  ),
                                )
                              : Wrap(
                                  spacing: 4,
                                  children: [
                                    for (final token in hotkey.keycapTokens)
                                      VibeKeycap(text: token),
                                  ],
                                ),
                    ),
                  ),
                ),
                if (hotkey != null && !_recordingHotkey) ...[
                  const SizedBox(width: 4),
                  Tooltip(
                    message: l10n.kvmHotkeyClearTooltip,
                    child: InkWell(
                      key: const ValueKey('vibe-kvm-hotkey-clear'),
                      borderRadius: BorderRadius.circular(6),
                      onTap: () => setState(() {
                        _layout = _layout.copyWith(clearToggleHotkey: true);
                        _hotkeyError = null;
                      }),
                      child: Padding(
                        padding: const EdgeInsets.all(4),
                        child: Icon(
                          Icons.close_rounded,
                          size: 14,
                          color: glass.textMuted,
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (_hotkeyError != null) ...[
            const SizedBox(height: 6),
            Text(
              _hotkeyError!,
              key: const ValueKey('vibe-kvm-hotkey-error'),
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: glass.coral,
              ),
            ),
          ],
          const SizedBox(height: 12),
          // Permanent Hard Local Escape box
          Container(
            key: const ValueKey('vibe-kvm-hard-escape-box'),
            padding: const EdgeInsets.all(11),
            decoration: BoxDecoration(
              color: glass.coralSoft,
              borderRadius: BorderRadius.circular(11),
              border: Border.all(
                color: glass.coral.withAlpha(glass.isDark ? 120 : 95),
                width: 1,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      l10n.kvmHotkeyHardEscapeTitle,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: glass.coral,
                      ),
                    ),
                    Wrap(
                      spacing: 4,
                      children: [
                        for (final cap in const ['⌃', '⌥', '⌘', '⎋'])
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: glass.isDark
                                  ? const Color.fromRGBO(251, 113, 133, 0.18)
                                  : Colors.white.withAlpha(220),
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(
                                color: glass.coral.withAlpha(110),
                                width: 1,
                              ),
                            ),
                            child: Text(
                              cap,
                              style: glass.monoStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w700,
                                color: glass.coral,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  l10n.kvmHotkeyHardEscapeDesc,
                  style: TextStyle(
                    fontSize: 11,
                    height: 1.35,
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

  Widget _buildAdvancedSliderRow({
    required VibeGlassTheme glass,
    required Key sliderKey,
    required String label,
    required double value,
    required double min,
    required double max,
    required int divisions,
    required String valueText,
    required ValueChanged<double> onChanged,
    bool emphasizeValue = false,
  }) {
    return Row(
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 96, maxWidth: 132),
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              color: glass.textPrimary,
            ),
          ),
        ),
        const SizedBox(width: 4),
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 3,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6.5),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 13),
            ),
            child: Slider(
              key: sliderKey,
              value: value.clamp(min, max).toDouble(),
              min: min,
              max: max,
              divisions: divisions,
              activeColor: glass.brandOrbitStart,
              inactiveColor: glass.divider,
              onChanged: onChanged,
            ),
          ),
        ),
        const SizedBox(width: 6),
        SizedBox(
          width: 56,
          child: Text(
            valueText,
            textAlign: TextAlign.right,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: glass.monoStyle(
              fontSize: 11.5,
              fontWeight: emphasizeValue ? FontWeight.w600 : FontWeight.w500,
              color: emphasizeValue
                  ? glass.brandOrbitStart
                  : glass.textSecondary,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildAdvancedSection(
    BuildContext context,
    VibeGlassTheme glass,
    VibeStrings l10n,
    Color cardBg,
    Color borderColor,
  ) {
    final summaryText =
        '${_layout.scrollMultiplier.toStringAsFixed(1)}x · ${_layout.edgePushThresholdPx} px · ${_layout.dwellMs} ms · ${_layout.cornerDeadzonePx} px';

    return Container(
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: borderColor, width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            key: const ValueKey('vibe-kvm-advanced-toggle'),
            borderRadius: BorderRadius.circular(14),
            onTap: () => setState(() => _advancedExpanded = !_advancedExpanded),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Row(
                children: [
                  Icon(
                    _advancedExpanded
                        ? Icons.keyboard_arrow_down_rounded
                        : Icons.keyboard_arrow_right_rounded,
                    size: 18,
                    color: glass.textSecondary,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      l10n.kvmAdvancedSectionTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: glass.textPrimary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Flexible(
                    child: Text(
                      summaryText,
                      key: const ValueKey('vibe-kvm-adv-summary'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.right,
                      style: glass.monoStyle(
                        fontSize: 11,
                        color: glass.textMuted,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (_advancedExpanded) ...[
            Divider(height: 1, color: glass.divider),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
              child: LayoutBuilder(
                builder: (ctx, box) {
                  final twoCols = box.maxWidth >= 560;
                  final scrollSpeedRow = _buildAdvancedSliderRow(
                    glass: glass,
                    sliderKey: const ValueKey('vibe-kvm-adv-scroll-speed'),
                    label: l10n.kvmAdvancedScrollSpeed,
                    value: _layout.scrollMultiplier.clamp(0.5, 2.0).toDouble(),
                    min: 0.5,
                    max: 2.0,
                    divisions: 15,
                    valueText: '${_layout.scrollMultiplier.toStringAsFixed(1)}x',
                    emphasizeValue: true,
                    onChanged: (v) => setState(
                      () => _layout = _layout.copyWith(
                        scrollMultiplier: (v * 10).round() / 10.0,
                      ),
                    ),
                  );
                  final edgePushRow = _buildAdvancedSliderRow(
                    glass: glass,
                    sliderKey: const ValueKey('vibe-kvm-adv-edge-push-px'),
                    label: l10n.kvmAdvancedEdgePushPx,
                    value: _layout.edgePushThresholdPx.toDouble().clamp(4, 48),
                    min: 4,
                    max: 48,
                    divisions: 11,
                    valueText: '${_layout.edgePushThresholdPx} px',
                    onChanged: (v) => setState(
                      () => _layout = _layout.copyWith(
                        edgePushThresholdPx: ((v / 4).round() * 4).clamp(4, 48),
                      ),
                    ),
                  );
                  final dwellRow = _buildAdvancedSliderRow(
                    glass: glass,
                    sliderKey: const ValueKey('vibe-kvm-adv-dwell-ms'),
                    label: l10n.kvmAdvancedDwellMs,
                    value: _layout.dwellMs.toDouble().clamp(0, 200),
                    min: 0,
                    max: 200,
                    divisions: 20,
                    valueText: '${_layout.dwellMs} ms',
                    onChanged: (v) => setState(
                      () => _layout = _layout.copyWith(
                        dwellMs: ((v / 10).round() * 10).clamp(0, 200),
                      ),
                    ),
                  );
                  final cornerDeadzoneRow = _buildAdvancedSliderRow(
                    glass: glass,
                    sliderKey: const ValueKey('vibe-kvm-adv-corner-deadzone-px'),
                    label: l10n.kvmAdvancedCornerDeadzonePx,
                    value: _layout.cornerDeadzonePx.toDouble().clamp(0, 120),
                    min: 0,
                    max: 120,
                    divisions: 12,
                    valueText: '${_layout.cornerDeadzonePx} px',
                    onChanged: (v) => setState(() {
                      final nextPx = ((v / 10).round() * 10).clamp(0, 120);
                      if (nextPx > 0) {
                        _lastNonZeroDeadzonePx = nextPx;
                      }
                      _layout = _layout.copyWith(cornerDeadzonePx: nextPx);
                    }),
                  );

                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Wrap(
                        spacing: 16,
                        runSpacing: 8,
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                l10n.kvmAdvancedScrollInvert,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w500,
                                  color: glass.textPrimary,
                                ),
                              ),
                              const SizedBox(width: 8),
                              SizedBox(
                                width: 40,
                                height: 24,
                                child: FittedBox(
                                  fit: BoxFit.contain,
                                  child: Switch(
                                    key: const ValueKey(
                                      'vibe-kvm-adv-scroll-invert',
                                    ),
                                    value: _layout.scrollInvert,
                                    activeThumbColor: Colors.white,
                                    activeTrackColor: glass.brandOrbitStart,
                                    onChanged: (v) => setState(
                                      () => _layout = _layout.copyWith(
                                        scrollInvert: v,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          InkWell(
                            key: const ValueKey('vibe-kvm-adv-reset'),
                            borderRadius: BorderRadius.circular(8),
                            onTap: () => setState(() {
                              _lastNonZeroDeadzonePx =
                                  kDefaultVibeKvmCornerDeadzonePx;
                              _layout = _layout.copyWith(
                                scrollInvert: false,
                                scrollMultiplier: 1.0,
                                edgePushThresholdPx:
                                    kDefaultVibeKvmEdgePushThresholdPx,
                                dwellMs: kDefaultVibeKvmDwellMs,
                                cornerDeadzonePx:
                                    kDefaultVibeKvmCornerDeadzonePx,
                              );
                            }),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 4,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    Icons.restart_alt_rounded,
                                    size: 14,
                                    color: glass.brandOrbitStart,
                                  ),
                                  const SizedBox(width: 4),
                                  Text(
                                    l10n.kvmAdvancedResetDefaults,
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                      color: glass.brandOrbitStart,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      if (twoCols) ...[
                        Row(
                          children: [
                            Expanded(child: scrollSpeedRow),
                            const SizedBox(width: 18),
                            Expanded(child: edgePushRow),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Row(
                          children: [
                            Expanded(child: dwellRow),
                            const SizedBox(width: 18),
                            Expanded(child: cornerDeadzoneRow),
                          ],
                        ),
                      ] else ...[
                        scrollSpeedRow,
                        const SizedBox(height: 4),
                        edgePushRow,
                        const SizedBox(height: 4),
                        dwellRow,
                        const SizedBox(height: 4),
                        cornerDeadzoneRow,
                      ],
                    ],
                  );
                },
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildFooter(
    BuildContext context,
    VibeGlassTheme glass,
    VibeStrings l10n,
    Color borderColor,
  ) {
    return Container(
      padding: const EdgeInsets.fromLTRB(22, 12, 22, 16),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: borderColor, width: 1)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              l10n.kvmSetupHotApplyHint,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11.5,
                color: glass.textMuted,
              ),
            ),
          ),
          const SizedBox(width: 14),
          VibeGlassDialogButton(
            key: const ValueKey('vibe-kvm-setup-save-only'),
            label: l10n.kvmSetupSaveOnly,
            variant: VibeGlassButtonVariant.secondary,
            onPressed: () => _submit(startOrApplyLive: false),
          ),
          const SizedBox(width: 10),
          VibeGlassDialogButton(
            key: const ValueKey('vibe-kvm-setup-save-and-start'),
            label: widget.isLiveSession
                ? l10n.kvmSetupApplyLive
                : l10n.kvmSetupSaveAndStart,
            variant: VibeGlassButtonVariant.primary,
            onPressed: () => _submit(startOrApplyLive: true),
          ),
        ],
      ),
    );
  }
}

class _KvmPrefSwitchRow extends StatelessWidget {
  const _KvmPrefSwitchRow({
    required this.switchKey,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final Key switchKey;
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: glass.textPrimary,
                ),
              ),
              const SizedBox(height: 1.5),
              Text(
                subtitle,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  color: glass.textMuted,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 10),
        SizedBox(
          width: 42,
          height: 25,
          child: FittedBox(
            fit: BoxFit.contain,
            child: Switch(
              key: switchKey,
              value: value,
              activeThumbColor: Colors.white,
              activeTrackColor: glass.brandOrbitStart,
              inactiveThumbColor: Colors.white,
              inactiveTrackColor: glass.textMuted.withAlpha(110),
              onChanged: onChanged,
            ),
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Interactive Dual-Machine Multi-Display Topology Canvas
// ---------------------------------------------------------------------------

class _CanvasLayout {
  const _CanvasLayout({
    required this.localRects,
    required this.remoteRects,
    required this.localGroupBounds,
    required this.remoteGroupBounds,
    required this.scale,
  });

  final Map<int, Rect> localRects;
  final List<(VibeKvmDisplay, Rect)> remoteRects;
  final Rect localGroupBounds;
  final Rect remoteGroupBounds;
  final double scale;
}

class _VibeKvmTopologyCanvas extends StatefulWidget {
  const _VibeKvmTopologyCanvas({
    required this.localDisplays,
    required this.remoteDisplays,
    required this.peerName,
    required this.selectedDisplayId,
    required this.selectedEdge,
    required this.cornerDeadzonePx,
    required this.redetecting,
    required this.onSelectDisplayAndEdge,
    this.onRedetectDisplays,
  });

  final List<VibeKvmDisplay> localDisplays;
  final List<VibeKvmDisplay> remoteDisplays;
  final String peerName;
  final int selectedDisplayId;
  final VibeKvmEdge selectedEdge;
  final int cornerDeadzonePx;
  final bool redetecting;
  final void Function(int displayId, VibeKvmEdge edge) onSelectDisplayAndEdge;
  final VoidCallback? onRedetectDisplays;

  @override
  State<_VibeKvmTopologyCanvas> createState() => _VibeKvmTopologyCanvasState();
}

class _VibeKvmTopologyCanvasState extends State<_VibeKvmTopologyCanvas> {
  Offset _dragOffset = Offset.zero;
  bool _isDraggingRemote = false;
  (int, VibeKvmEdge)? _hoverSnap;

  List<VibeKvmDisplay> get _effectiveRemoteDisplays {
    if (widget.remoteDisplays.isNotEmpty) return widget.remoteDisplays;
    return const [
      VibeKvmDisplay(
        displayId: 90001,
        x: 0,
        y: 0,
        width: 2560,
        height: 1440,
        isPrimary: true,
      ),
    ];
  }

  Rect _unionOf(List<VibeKvmDisplay> list) {
    var minX = list.first.left.toDouble();
    var minY = list.first.top.toDouble();
    var maxX = list.first.right.toDouble();
    var maxY = list.first.bottom.toDouble();
    for (final d in list.skip(1)) {
      minX = math.min(minX, d.left.toDouble());
      minY = math.min(minY, d.top.toDouble());
      maxX = math.max(maxX, d.right.toDouble());
      maxY = math.max(maxY, d.bottom.toDouble());
    }
    return Rect.fromLTRB(minX, minY, maxX, maxY);
  }

  _CanvasLayout _computeLayout(Size areaSize, int displayId, VibeKvmEdge edge) {
    final localUnion = _unionOf(widget.localDisplays);
    final remoteList = _effectiveRemoteDisplays;
    final remoteUnion = _unionOf(remoteList);

    final selected = resolveVibeKvmTargetDisplay(
          widget.localDisplays,
          displayId,
        ) ??
        widget.localDisplays.first;

    // Logical gap between local and remote display clusters to display the
    // shared-edge starlight connector arrow.
    final gapLogical = math.max(
      420.0,
      math.min(localUnion.width, localUnion.height) * 0.42,
    );

    // Place remote cluster next to the selected local display's chosen edge
    // in logical coordinate space.
    double remoteOriginX;
    double remoteOriginY;
    switch (edge) {
      case VibeKvmEdge.right:
        remoteOriginX = localUnion.right + gapLogical;
        remoteOriginY =
            selected.top + (selected.height - remoteUnion.height) / 2.0;
        break;
      case VibeKvmEdge.left:
        remoteOriginX = localUnion.left - gapLogical - remoteUnion.width;
        remoteOriginY =
            selected.top + (selected.height - remoteUnion.height) / 2.0;
        break;
      case VibeKvmEdge.top:
        remoteOriginX =
            selected.left + (selected.width - remoteUnion.width) / 2.0;
        remoteOriginY = localUnion.top - gapLogical - remoteUnion.height;
        break;
      case VibeKvmEdge.bottom:
        remoteOriginX =
            selected.left + (selected.width - remoteUnion.width) / 2.0;
        remoteOriginY = localUnion.bottom + gapLogical;
        break;
    }

    final shiftedRemoteUnion = Rect.fromLTWH(
      remoteOriginX,
      remoteOriginY,
      remoteUnion.width,
      remoteUnion.height,
    );
    final totalUnion = localUnion.expandToInclude(shiftedRemoteUnion);

    const padX = 28.0;
    const padTop = 36.0;
    const padBottom = 26.0;
    final availW = math.max(120.0, areaSize.width - padX * 2);
    final availH = math.max(90.0, areaSize.height - padTop - padBottom);
    final scale = math.min(
      availW / math.max(1.0, totalUnion.width),
      availH / math.max(1.0, totalUnion.height),
    );

    final drawW = totalUnion.width * scale;
    final drawH = totalUnion.height * scale;
    final offsetX = padX + (availW - drawW) / 2.0 - totalUnion.left * scale;
    final offsetY = padTop + (availH - drawH) / 2.0 - totalUnion.top * scale;

    Rect mapRect(double x, double y, double w, double h) => Rect.fromLTWH(
          offsetX + x * scale,
          offsetY + y * scale,
          math.max(44.0, w * scale),
          math.max(36.0, h * scale),
        );

    final localRects = <int, Rect>{};
    Rect? localBounds;
    for (final d in widget.localDisplays) {
      final r = mapRect(
        d.x.toDouble(),
        d.y.toDouble(),
        d.width.toDouble(),
        d.height.toDouble(),
      );
      localRects[d.displayId] = r;
      localBounds = localBounds == null ? r : localBounds.expandToInclude(r);
    }

    final remoteRects = <(VibeKvmDisplay, Rect)>[];
    Rect? remoteBounds;
    for (final d in remoteList) {
      final rx = remoteOriginX + (d.x - remoteUnion.left);
      final ry = remoteOriginY + (d.y - remoteUnion.top);
      final r = mapRect(rx, ry, d.width.toDouble(), d.height.toDouble());
      remoteRects.add((d, r));
      remoteBounds = remoteBounds == null ? r : remoteBounds.expandToInclude(r);
    }

    return _CanvasLayout(
      localRects: localRects,
      remoteRects: remoteRects,
      localGroupBounds: localBounds ?? Rect.zero,
      remoteGroupBounds: remoteBounds ?? Rect.zero,
      scale: scale,
    );
  }

  (int, VibeKvmEdge)? _findNearestOpenEdge(
    _CanvasLayout layout,
    Offset draggedRemoteCenter,
  ) {
    (int, VibeKvmEdge)? best;
    var bestDistSq = double.infinity;

    for (final d in widget.localDisplays) {
      final rect = layout.localRects[d.displayId];
      if (rect == null) continue;
      for (final edge in VibeKvmEdge.values) {
        if (!isVibeKvmDisplayEdgeOpen(widget.localDisplays, d, edge)) continue;
        final anchor = switch (edge) {
          VibeKvmEdge.left => Offset(rect.left - 24, rect.center.dy),
          VibeKvmEdge.right => Offset(rect.right + 24, rect.center.dy),
          VibeKvmEdge.top => Offset(rect.center.dx, rect.top - 24),
          VibeKvmEdge.bottom => Offset(rect.center.dx, rect.bottom + 24),
        };
        final dx = draggedRemoteCenter.dx - anchor.dx;
        final dy = draggedRemoteCenter.dy - anchor.dy;
        final distSq = dx * dx + dy * dy;
        if (distSq < bestDistSq) {
          bestDistSq = distSq;
          best = (d.displayId, edge);
        }
      }
    }
    return best;
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    final activeDisplayId = _hoverSnap?.$1 ?? widget.selectedDisplayId;
    final activeEdge = _hoverSnap?.$2 ?? widget.selectedEdge;
    final hasRealRemote = widget.remoteDisplays.isNotEmpty;

    return Container(
      key: const ValueKey('vibe-kvm-topology-canvas'),
      decoration: BoxDecoration(
        color: glass.isDark
            ? const Color.fromRGBO(14, 20, 34, 0.90)
            : const Color.fromRGBO(244, 247, 253, 0.95),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: glass.isDark
              ? const Color.fromRGBO(255, 255, 255, 0.12)
              : const Color.fromRGBO(15, 23, 42, 0.08),
          width: 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 224,
            child: LayoutBuilder(
              builder: (ctx, box) {
                final area = Size(box.maxWidth, box.maxHeight);
                final layout = _computeLayout(
                  area,
                  widget.selectedDisplayId,
                  widget.selectedEdge,
                );
                final activeRect = layout.localRects[activeDisplayId];
                final draggedRemoteBounds =
                    layout.remoteGroupBounds.shift(_dragOffset);

                return Stack(
                  clipBehavior: Clip.hardEdge,
                  children: [
                    // Grid + shared edge glow + corner deadzones + starlight arrow
                    Positioned.fill(
                      child: CustomPaint(
                        painter: _VibeKvmTopologyPainter(
                          glass: glass,
                          selectedLocalRect: activeRect,
                          remoteGroupBounds: draggedRemoteBounds,
                          edge: activeEdge,
                          cornerDeadzonePx: widget.cornerDeadzonePx,
                          scale: layout.scale,
                        ),
                      ),
                    ),

                    // Group headers
                    Positioned(
                      left: 14,
                      top: 10,
                      child: Text(
                        l10n.kvmSetupLocalGroupTitle(
                          widget.localDisplays.length,
                        ),
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: glass.textPrimary,
                        ),
                      ),
                    ),
                    Positioned(
                      right: 14,
                      top: 10,
                      child: Text(
                        hasRealRemote
                            ? l10n.kvmSetupRemoteGroupTitle(
                                widget.peerName,
                                widget.remoteDisplays.length,
                              )
                            : l10n.kvmSetupRemoteGroupPlaceholderTitle(
                                widget.peerName,
                              ),
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: glass.brandOrbitStart,
                        ),
                      ),
                    ),

                    // Local display tiles (clickable to switch exit display)
                    for (var i = 0; i < widget.localDisplays.length; i++)
                      _buildLocalDisplayTile(
                        glass: glass,
                        l10n: l10n,
                        display: widget.localDisplays[i],
                        index: i,
                        rect: layout.localRects[widget.localDisplays[i].displayId]!,
                        isSelected:
                            widget.localDisplays[i].displayId == activeDisplayId,
                      ),

                    // Draggable Remote display group
                    Positioned(
                      left: draggedRemoteBounds.left,
                      top: draggedRemoteBounds.top,
                      width: draggedRemoteBounds.width,
                      height: draggedRemoteBounds.height,
                      child: MouseRegion(
                        cursor: _isDraggingRemote
                            ? SystemMouseCursors.grabbing
                            : SystemMouseCursors.grab,
                        child: GestureDetector(
                          key: const ValueKey('vibe-kvm-remote-drag-group'),
                          onPanStart: (_) {
                            setState(() {
                              _isDraggingRemote = true;
                              _dragOffset = Offset.zero;
                            });
                          },
                          onPanUpdate: (details) {
                            final nextOffset = _dragOffset + details.delta;
                            final shiftedCenter = layout.remoteGroupBounds
                                .shift(nextOffset)
                                .center;
                            final snap = _findNearestOpenEdge(
                              layout,
                              shiftedCenter,
                            );
                            setState(() {
                              _dragOffset = nextOffset;
                              _hoverSnap = snap;
                            });
                          },
                          onPanEnd: (_) {
                            final committed = _hoverSnap;
                            setState(() {
                              _isDraggingRemote = false;
                              _dragOffset = Offset.zero;
                              _hoverSnap = null;
                            });
                            if (committed != null) {
                              widget.onSelectDisplayAndEdge(
                                committed.$1,
                                committed.$2,
                              );
                            }
                          },
                          onPanCancel: () {
                            setState(() {
                              _isDraggingRemote = false;
                              _dragOffset = Offset.zero;
                              _hoverSnap = null;
                            });
                          },
                          child: Stack(
                            children: [
                              for (var i = 0;
                                  i < layout.remoteRects.length;
                                  i++)
                                _buildRemoteDisplayTile(
                                  glass: glass,
                                  l10n: l10n,
                                  display: layout.remoteRects[i].$1,
                                  index: i,
                                  localRect: layout.remoteRects[i].$2.shift(
                                    -layout.remoteGroupBounds.topLeft,
                                  ),
                                  isPlaceholder: !hasRealRemote,
                                  isDragging: _isDraggingRemote,
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),

                    // Shared edge floating pill
                    if (activeRect != null)
                      _buildSharedEdgeLabel(
                        glass: glass,
                        l10n: l10n,
                        localRect: activeRect,
                        remoteBounds: draggedRemoteBounds,
                        canvasSize: area,
                      ),
                  ],
                );
              },
            ),
          ),
          // Bottom hint + Re-detect button
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: glass.divider, width: 1)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    widget.localDisplays.length > 1
                        ? '${l10n.kvmSetupCanvasHint} (${l10n.kvmSetupInternalSeamNote})'
                        : l10n.kvmSetupCanvasHint,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11, color: glass.textMuted),
                  ),
                ),
                if (widget.onRedetectDisplays != null) ...[
                  const SizedBox(width: 10),
                  InkWell(
                    key: const ValueKey('vibe-kvm-redetect-displays'),
                    borderRadius: BorderRadius.circular(8),
                    onTap: widget.redetecting ? null : widget.onRedetectDisplays,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.refresh_rounded,
                            size: 13,
                            color: glass.brandOrbitStart,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            l10n.kvmSetupRedetectDisplays,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: glass.brandOrbitStart,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLocalDisplayTile({
    required VibeGlassTheme glass,
    required VibeStrings l10n,
    required VibeKvmDisplay display,
    required int index,
    required Rect rect,
    required bool isSelected,
  }) {
    final compact = rect.height < 96 || rect.width < 118;
    final tiny = rect.height < 52;
    final tagText = isSelected
        ? l10n.kvmSetupDisplaySelectedExitTag
        : (display.isPrimary ? l10n.kvmSetupDisplayPrimaryTag : '');
    return Positioned(
      left: rect.left,
      top: rect.top,
      width: rect.width,
      height: rect.height,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          key: ValueKey('vibe-kvm-local-display-${display.displayId}'),
          onTap: () => widget.onSelectDisplayAndEdge(
            display.displayId,
            widget.selectedEdge,
          ),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            padding: EdgeInsets.all(tiny ? 4 : (compact ? 6 : 9)),
            decoration: BoxDecoration(
              color: glass.isDark
                  ? const Color.fromRGBO(30, 41, 64, 0.94)
                  : Colors.white,
              borderRadius: BorderRadius.circular(11),
              border: Border.all(
                color: isSelected
                    ? glass.brandOrbitStart
                    : (glass.isDark
                        ? const Color.fromRGBO(255, 255, 255, 0.16)
                        : const Color.fromRGBO(15, 23, 42, 0.12)),
                width: isSelected ? 1.8 : 1.0,
              ),
              boxShadow: [
                BoxShadow(
                  color: isSelected
                      ? glass.brandOrbitStart.withAlpha(glass.isDark ? 50 : 32)
                      : glass.glassShadow,
                  blurRadius: isSelected ? 12 : 6,
                  offset: const Offset(0, 3),
                ),
              ],
            ),
            child: ClipRect(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.max,
                children: [
                  Flexible(
                    child: Text(
                      l10n.kvmSetupDisplayLabel(index + 1, display.isPrimary),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: tiny ? 9.5 : (compact ? 10.5 : 11.5),
                        height: 1.15,
                        fontWeight: FontWeight.w700,
                        color: glass.textPrimary,
                      ),
                    ),
                  ),
                  if (!tiny) ...[
                    const SizedBox(height: 2),
                    Flexible(
                      child: Text(
                        display.resolutionText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: glass.monoStyle(
                          fontSize: compact ? 9.0 : 10.0,
                          height: 1.15,
                          color: glass.textMuted,
                        ),
                      ),
                    ),
                  ],
                  if (!compact && tagText.isNotEmpty) ...[
                    const Spacer(),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: isSelected ? glass.mintSoft : glass.divider,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        tagText,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 9.5,
                          height: 1.1,
                          fontWeight: FontWeight.w600,
                          color: isSelected ? glass.mint : glass.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildRemoteDisplayTile({
    required VibeGlassTheme glass,
    required VibeStrings l10n,
    required VibeKvmDisplay display,
    required int index,
    required Rect localRect,
    required bool isPlaceholder,
    required bool isDragging,
  }) {
    final compact = localRect.height < 96 || localRect.width < 118;
    final tiny = localRect.height < 52;
    return Positioned(
      left: localRect.left,
      top: localRect.top,
      width: localRect.width,
      height: localRect.height,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        padding: EdgeInsets.all(tiny ? 4 : (compact ? 6 : 9)),
        decoration: BoxDecoration(
          color: glass.isDark
              ? const Color.fromRGBO(36, 48, 80, 0.94)
              : const Color.fromRGBO(238, 243, 255, 0.96),
          borderRadius: BorderRadius.circular(11),
          border: Border.all(
            color: isDragging
                ? glass.brandOrbitEnd
                : glass.brandOrbitStart.withAlpha(glass.isDark ? 160 : 140),
            width: isDragging ? 2.0 : 1.4,
          ),
          boxShadow: [
            BoxShadow(
              color: glass.brandOrbitStart.withAlpha(isDragging ? 75 : 28),
              blurRadius: isDragging ? 18 : 8,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: ClipRect(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.max,
            children: [
              Flexible(
                child: Text(
                  isPlaceholder
                      ? widget.peerName
                      : l10n.kvmSetupDisplayLabel(index + 1, display.isPrimary),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: tiny ? 9.5 : (compact ? 10.5 : 11.5),
                    height: 1.15,
                    fontWeight: FontWeight.w700,
                    color: glass.textPrimary,
                  ),
                ),
              ),
              if (!tiny) ...[
                const SizedBox(height: 2),
                Flexible(
                  child: Text(
                    isPlaceholder
                        ? l10n.kvmSetupDisplayPlaceholderSubtitle
                        : display.resolutionText,
                    maxLines: compact ? 1 : 2,
                    overflow: TextOverflow.ellipsis,
                    style: isPlaceholder
                        ? TextStyle(
                            fontSize: 9.5,
                            height: 1.15,
                            color: glass.textSecondary,
                          )
                        : glass.monoStyle(
                            fontSize: compact ? 9.0 : 10.0,
                            height: 1.15,
                            color: glass.textSecondary,
                          ),
                  ),
                ),
              ],
              if (!compact && index == 0) ...[
                const Spacer(),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: glass.mintSoft,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    l10n.kvmSetupDisplayEntryReturnTag,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 9.5,
                      height: 1.1,
                      fontWeight: FontWeight.w600,
                      color: glass.mint,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSharedEdgeLabel({
    required VibeGlassTheme glass,
    required VibeStrings l10n,
    required Rect localRect,
    required Rect remoteBounds,
    required Size canvasSize,
  }) {
    final midX = (localRect.center.dx + remoteBounds.center.dx) / 2.0;
    final midY = (localRect.center.dy + remoteBounds.center.dy) / 2.0;
    const pillW = 148.0;
    final left = (midX - pillW / 2)
        .clamp(8.0, math.max(8.0, canvasSize.width - pillW - 8))
        .toDouble();
    final top = (midY + 12)
        .clamp(30.0, math.max(30.0, canvasSize.height - 28))
        .toDouble();

    return Positioned(
      left: left,
      top: top,
      child: IgnorePointer(
        child: Container(
          constraints: const BoxConstraints(maxWidth: pillW),
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
          decoration: BoxDecoration(
            gradient: glass.orbitGradient,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(
            l10n.kvmSetupSharedEdgePill,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 9.5,
              fontWeight: FontWeight.w700,
              color: glass.isDark ? const Color(0xFF0F172A) : Colors.white,
            ),
          ),
        ),
      ),
    );
  }
}

class _VibeKvmTopologyPainter extends CustomPainter {
  const _VibeKvmTopologyPainter({
    required this.glass,
    required this.selectedLocalRect,
    required this.remoteGroupBounds,
    required this.edge,
    required this.cornerDeadzonePx,
    required this.scale,
  });

  final VibeGlassTheme glass;
  final Rect? selectedLocalRect;
  final Rect remoteGroupBounds;
  final VibeKvmEdge edge;
  final int cornerDeadzonePx;
  final double scale;

  @override
  void paint(Canvas canvas, Size size) {
    // Subtle blueprint grid
    final gridPaint = Paint()
      ..color = glass.isDark
          ? const Color.fromRGBO(255, 255, 255, 0.035)
          : const Color.fromRGBO(15, 23, 42, 0.035)
      ..strokeWidth = 1;
    const step = 22.0;
    for (double x = step; x < size.width; x += step) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), gridPaint);
    }
    for (double y = step; y < size.height; y += step) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gridPaint);
    }

    final localRect = selectedLocalRect;
    if (localRect == null || localRect.isEmpty) return;

    // Draw highlighted active shared edge + amber corner deadzone caps.
    final isVertical = edge == VibeKvmEdge.left || edge == VibeKvmEdge.right;
    final edgeLen = isVertical ? localRect.height : localRect.width;
    final rawDz = cornerDeadzonePx * scale;
    final dz = cornerDeadzonePx <= 0
        ? 0.0
        : rawDz.clamp(4.0, math.max(4.0, edgeLen / 5.0));

    final fixedPos = switch (edge) {
      VibeKvmEdge.left => localRect.left - 2.0,
      VibeKvmEdge.right => localRect.right + 2.0,
      VibeKvmEdge.top => localRect.top - 2.0,
      VibeKvmEdge.bottom => localRect.bottom + 2.0,
    };

    Offset pt(double along) =>
        isVertical ? Offset(fixedPos, along) : Offset(along, fixedPos);

    final edgeStart = isVertical ? localRect.top : localRect.left;
    final edgeEnd = isVertical ? localRect.bottom : localRect.right;

    // Active starlight gradient segment
    final activeStartPt = pt(edgeStart + dz);
    final activeEndPt = pt(edgeEnd - dz);
    final glowPaint = Paint()
      ..shader = LinearGradient(
        colors: [glass.brandOrbitStart, glass.brandOrbitEnd],
      ).createShader(Rect.fromPoints(activeStartPt, activeEndPt).inflate(4))
      ..strokeWidth = 3.5
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(activeStartPt, activeEndPt, glowPaint);

    // Amber deadzone caps on both corners
    if (dz > 0) {
      final dzPaint = Paint()
        ..color = glass.amber
        ..strokeWidth = 3.0
        ..strokeCap = StrokeCap.round;
      canvas.drawLine(pt(edgeStart + 2), pt(edgeStart + dz - 1), dzPaint);
      canvas.drawLine(pt(edgeEnd - dz + 1), pt(edgeEnd - 2), dzPaint);
    }

    // Dashed double-arrow connector between local shared edge and remote cluster
    final from = switch (edge) {
      VibeKvmEdge.left => Offset(localRect.left - 8, localRect.center.dy),
      VibeKvmEdge.right => Offset(localRect.right + 8, localRect.center.dy),
      VibeKvmEdge.top => Offset(localRect.center.dx, localRect.top - 8),
      VibeKvmEdge.bottom => Offset(localRect.center.dx, localRect.bottom + 8),
    };
    final to = switch (edge) {
      VibeKvmEdge.left =>
        Offset(remoteGroupBounds.right + 8, remoteGroupBounds.center.dy),
      VibeKvmEdge.right =>
        Offset(remoteGroupBounds.left - 8, remoteGroupBounds.center.dy),
      VibeKvmEdge.top =>
        Offset(remoteGroupBounds.center.dx, remoteGroupBounds.bottom + 8),
      VibeKvmEdge.bottom =>
        Offset(remoteGroupBounds.center.dx, remoteGroupBounds.top - 8),
    };
    final delta = to - from;
    final dist = delta.distance;
    if (dist > 16) {
      final dir = delta / dist;
      final dashPaint = Paint()
        ..color = glass.brandOrbitEnd
        ..strokeWidth = 2.0
        ..strokeCap = StrokeCap.round;
      const dashLen = 6.0;
      const gapLen = 4.5;
      var cursor = 4.0;
      while (cursor < dist - 4.0) {
        final end = math.min(cursor + dashLen, dist - 4.0);
        canvas.drawLine(from + dir * cursor, from + dir * end, dashPaint);
        cursor += dashLen + gapLen;
      }
      _drawArrowHead(canvas, from, -dir, dashPaint);
      _drawArrowHead(canvas, to, dir, dashPaint);
    }
  }

  void _drawArrowHead(Canvas canvas, Offset tip, Offset dir, Paint paint) {
    final perp = Offset(-dir.dy, dir.dx);
    const len = 6.5;
    const halfW = 4.5;
    canvas.drawLine(tip, tip - dir * len + perp * halfW, paint);
    canvas.drawLine(tip, tip - dir * len - perp * halfW, paint);
  }

  @override
  bool shouldRepaint(covariant _VibeKvmTopologyPainter oldDelegate) {
    return oldDelegate.selectedLocalRect != selectedLocalRect ||
        oldDelegate.remoteGroupBounds != remoteGroupBounds ||
        oldDelegate.edge != edge ||
        oldDelegate.cornerDeadzonePx != cornerDeadzonePx ||
        oldDelegate.glass.isDark != glass.isDark;
  }
}

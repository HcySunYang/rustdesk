import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_dialogs.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_widgets.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/desktop/pages/vibe_desk_sync_controller.dart';
import 'package:flutter_hbb/desktop/pages/vibe_kvm_controller.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_desk_sync_shortcut_dialog.dart';

enum _DeskSyncHotkeySlot { meeting, lock }

/// Liquid Glass Desk Sync settings card embedded in Local Settings (`D02` /
/// `D02-Dark`). Uses pure `VibeGlassTheme` semantic tokens with zero hardcoded
/// colors and zero `BackdropFilter`.
class VibeDeskSyncSettingsCard extends StatefulWidget {
  const VibeDeskSyncSettingsCard({
    super.key,
    required this.controller,
    this.onOpenShortcutGuide,
  });

  final VibeDeskSyncController controller;
  final VoidCallback? onOpenShortcutGuide;

  static const Key cardKey = Key('vibe-desk-sync-settings-card');
  static const Key masterSwitchKey = Key('vibe-desk-sync-master-switch');
  static const Key directionBidirectionalKey =
      Key('vibe-desk-sync-dir-bidirectional');
  static const Key directionSendOnlyKey = Key('vibe-desk-sync-dir-send-only');
  static const Key directionReceiveOnlyKey =
      Key('vibe-desk-sync-dir-receive-only');
  static const Key syncLockSwitchKey = Key('vibe-desk-sync-lock-switch');
  static const Key muteOnLockSwitchKey = Key('vibe-desk-sync-mute-lock-switch');
  static const Key turnOffPrivacySwitchKey =
      Key('vibe-desk-sync-privacy-lock-switch');
  static const Key syncWakeSwitchKey = Key('vibe-desk-sync-wake-switch');
  static const Key keepAwakeLockDropdownKey =
      Key('vibe-desk-sync-keep-awake-lock');
  static const Key keepAwakeLunchDropdownKey =
      Key('vibe-desk-sync-keep-awake-lunch');
  static const Key wolSwitchKey = Key('vibe-desk-sync-wol-switch');
  static const Key dndReadyPillKey = Key('vibe-desk-sync-dnd-ready-pill');
  static const Key dndMissingPillKey = Key('vibe-desk-sync-dnd-missing-pill');
  static const Key dndSetupButtonKey = Key('vibe-desk-sync-dnd-setup-btn');
  static const Key meetingDefaultDropdownKey =
      Key('vibe-desk-sync-meeting-default');
  static const Key followSystemDndSwitchKey =
      Key('vibe-desk-sync-follow-dnd-switch');
  static const Key hotkeyMeetingRecorderKey =
      Key('vibe-desk-sync-hotkey-meeting');
  static const Key hotkeyMeetingClearKey =
      Key('vibe-desk-sync-hotkey-meeting-clear');
  static const Key hotkeyLockRecorderKey = Key('vibe-desk-sync-hotkey-lock');
  static const Key hotkeyLockClearKey = Key('vibe-desk-sync-hotkey-lock-clear');
  static const Key hotkeyErrorTextKey = Key('vibe-desk-sync-hotkey-error');

  @override
  State<VibeDeskSyncSettingsCard> createState() =>
      _VibeDeskSyncSettingsCardState();
}

class _VibeDeskSyncSettingsCardState extends State<VibeDeskSyncSettingsCard> {
  _DeskSyncHotkeySlot? _recordingSlot;
  VibeDeskSyncHotkeyError? _hotkeyError;
  final FocusNode _meetingFocusNode =
      FocusNode(debugLabel: 'desk-sync-hotkey-meeting');
  final FocusNode _lockFocusNode =
      FocusNode(debugLabel: 'desk-sync-hotkey-lock');

  @override
  void didUpdateWidget(covariant VibeDeskSyncSettingsCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller && _recordingSlot != null) {
      oldWidget.controller.setHotkeyRecordingSuspended(false);
      widget.controller.setHotkeyRecordingSuspended(true);
    }
  }

  @override
  void dispose() {
    if (_recordingSlot != null) {
      widget.controller.setHotkeyRecordingSuspended(false);
    }
    _meetingFocusNode.dispose();
    _lockFocusNode.dispose();
    super.dispose();
  }

  void _updateConfig(VibeDeskSyncConfig next) {
    unawaited(widget.controller.updateConfig(next));
  }

  void _openShortcutGuide(BuildContext context) {
    final cb = widget.onOpenShortcutGuide;
    if (cb != null) {
      cb();
      return;
    }
    unawaited(
      showVibeDeskSyncShortcutDialog(context, controller: widget.controller),
    );
  }

  void _startRecording(_DeskSyncHotkeySlot slot) {
    widget.controller.setHotkeyRecordingSuspended(true);
    setState(() {
      _recordingSlot = slot;
      _hotkeyError = null;
    });
    final targetNode = slot == _DeskSyncHotkeySlot.meeting
        ? _meetingFocusNode
        : _lockFocusNode;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) targetNode.requestFocus();
    });
  }

  void _stopRecording() {
    if (_recordingSlot == null) return;
    widget.controller.setHotkeyRecordingSuspended(false);
    setState(() {
      _recordingSlot = null;
    });
  }

  KeyEventResult _handleHotkeyKeyEvent(
    _DeskSyncHotkeySlot slot,
    FocusNode node,
    KeyEvent event,
  ) {
    if (_recordingSlot != slot) return KeyEventResult.ignored;
    if (event is! KeyDownEvent) return KeyEventResult.handled;

    if (isVibeKvmModifierOnlyKey(event.logicalKey)) {
      return KeyEventResult.handled;
    }

    final keycode = vibeDeskSyncKeyCodeFromEvent(event);
    if (keycode == null) return KeyEventResult.handled;

    final ctrl = HardwareKeyboard.instance.isControlPressed;
    final opt = HardwareKeyboard.instance.isAltPressed;
    final cmd = HardwareKeyboard.instance.isMetaPressed;
    final shift = HardwareKeyboard.instance.isShiftPressed;

    final candidate = VibeDeskSyncHotkey(
      keycode: keycode,
      control: ctrl,
      option: opt,
      command: cmd,
      shift: shift,
    );
    final cfg = widget.controller.config;
    final otherSlot = slot == _DeskSyncHotkeySlot.meeting
        ? cfg.hotkeyLockDesk
        : cfg.hotkeyMeetingMode;

    final err = validateVibeDeskSyncHotkey(candidate, otherSlot: otherSlot);
    if (err != null) {
      setState(() {
        _hotkeyError = err;
      });
      return KeyEventResult.handled;
    }

    setState(() {
      _recordingSlot = null;
      _hotkeyError = null;
    });
    final nextCfg = slot == _DeskSyncHotkeySlot.meeting
        ? cfg.copyWith(hotkeyMeetingMode: candidate)
        : cfg.copyWith(hotkeyLockDesk: candidate);
    _updateConfig(nextCfg);
    widget.controller.setHotkeyRecordingSuspended(false);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;

    return AnimatedBuilder(
      animation: widget.controller,
      builder: (context, _) {
        final state = widget.controller.state;
        final cfg = state.config;
        final enabled = cfg.enabled;

        final statusColor = state.meetingActive
            ? glass.amber
            : (enabled ? glass.mint : glass.textMuted);
        final statusBg = state.meetingActive
            ? glass.amberSoft
            : (enabled ? glass.mintSoft : glass.divider);
        final statusLabel = state.meetingActive
            ? l10n.deskSyncStatusMeetingActive
            : (enabled
                ? l10n.deskSyncStatusEnabled
                : l10n.deskSyncStatusDisabled);

        final effectiveDirection = cfg.direction == VibeDeskSyncDirection.off
            ? VibeDeskSyncDirection.bidirectional
            : cfg.direction;

        return Container(
          key: VibeDeskSyncSettingsCard.cardKey,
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
              // --- Card Header ---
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
                      Icons.sync_lock_rounded,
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
                              l10n.deskSyncCardTitle,
                              style: TextStyle(
                                fontSize: 13.5,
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
                                      color: statusColor,
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                  const SizedBox(width: 5),
                                  Text(
                                    statusLabel,
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w700,
                                      color: statusColor,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          l10n.deskSyncCardSubtitle,
                          style: TextStyle(
                            fontSize: 11.5,
                            height: 1.38,
                            color: glass.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  Switch(
                    key: VibeDeskSyncSettingsCard.masterSwitchKey,
                    value: enabled,
                    onChanged: (v) {
                      if (!v) {
                        _stopRecording();
                      }
                      final nextDir = v &&
                              cfg.direction == VibeDeskSyncDirection.off
                          ? VibeDeskSyncDirection.bidirectional
                          : cfg.direction;
                      _updateConfig(
                        cfg.copyWith(enabled: v, direction: nextDir),
                      );
                    },
                  ),
                ],
              ),
              Divider(height: 22, color: glass.divider),

              // --- Body (dimmed & disabled cleanly when master switch is off) ---
              IgnorePointer(
                ignoring: !enabled,
                child: AnimatedOpacity(
                  duration: const Duration(milliseconds: 140),
                  opacity: enabled ? 1.0 : 0.45,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // 1. Sync Direction
                      Wrap(
                        spacing: 12,
                        runSpacing: 8,
                        alignment: WrapAlignment.spaceBetween,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            l10n.deskSyncDirectionLabel,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: glass.textPrimary,
                            ),
                          ),
                          _DeskSyncDirectionSegmented(
                            value: effectiveDirection,
                            onChanged: (dir) =>
                                _updateConfig(cfg.copyWith(direction: dir)),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),

                      // 2. Lock & Wake Sync
                      _DeskSyncSectionHeader(
                        label: l10n.deskSyncSectionLockWake,
                      ),
                      const SizedBox(height: 8),
                      _DeskSyncToggleRow(
                        switchKey: VibeDeskSyncSettingsCard.syncLockSwitchKey,
                        title: l10n.deskSyncSyncLockTitle,
                        subtitle: l10n.deskSyncSyncLockSubtitle,
                        value: cfg.syncLock,
                        onChanged: (v) =>
                            _updateConfig(cfg.copyWith(syncLock: v)),
                      ),
                      const SizedBox(height: 6),
                      Padding(
                        padding: const EdgeInsets.only(left: 16),
                        child: Container(
                          padding: const EdgeInsets.fromLTRB(12, 8, 10, 8),
                          decoration: BoxDecoration(
                            color: glass.glassElevated,
                            borderRadius: BorderRadius.circular(11),
                            border: Border.all(color: glass.divider, width: 1),
                          ),
                          child: Column(
                            children: [
                              _DeskSyncCompactToggleRow(
                                switchKey:
                                    VibeDeskSyncSettingsCard.muteOnLockSwitchKey,
                                title: l10n.deskSyncMuteOnLockTitle,
                                value: cfg.muteOnLock,
                                enabled: cfg.syncLock,
                                onChanged: (v) =>
                                    _updateConfig(cfg.copyWith(muteOnLock: v)),
                              ),
                              Divider(height: 12, color: glass.divider),
                              _DeskSyncCompactToggleRow(
                                switchKey: VibeDeskSyncSettingsCard
                                    .turnOffPrivacySwitchKey,
                                title: l10n.deskSyncTurnOffPrivacyOnLockTitle,
                                value: cfg.turnOffPrivacyOnLock,
                                enabled: cfg.syncLock,
                                onChanged: (v) => _updateConfig(
                                  cfg.copyWith(turnOffPrivacyOnLock: v),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                      _DeskSyncToggleRow(
                        switchKey: VibeDeskSyncSettingsCard.syncWakeSwitchKey,
                        title: l10n.deskSyncSyncWakeTitle,
                        subtitle: l10n.deskSyncSyncWakeSubtitle,
                        value: cfg.syncWakeOnUnlock,
                        onChanged: (v) =>
                            _updateConfig(cfg.copyWith(syncWakeOnUnlock: v)),
                      ),
                      const SizedBox(height: 10),
                      _DeskSyncDropdownRow(
                        dropdownKey:
                            VibeDeskSyncSettingsCard.keepAwakeLockDropdownKey,
                        label: l10n.deskSyncKeepAwakeLockLabel,
                        hint: l10n.deskSyncKeepAwakeLockHint,
                        value: _normalizeDropdownValue(
                          cfg.keepAwakeLockMins,
                          const [0, 15, 30, 60],
                          fallback: 30,
                        ),
                        items: [
                          (0, l10n.deskSyncKeepAwakeOff),
                          (15, l10n.deskSyncDurationMinutes(15)),
                          (30, l10n.deskSyncDurationMinutes(30)),
                          (60, l10n.deskSyncDurationMinutes(60)),
                        ],
                        onChanged: (v) => _updateConfig(
                          cfg.copyWith(keepAwakeLockMins: v),
                        ),
                      ),
                      const SizedBox(height: 8),
                      _DeskSyncDropdownRow(
                        dropdownKey:
                            VibeDeskSyncSettingsCard.keepAwakeLunchDropdownKey,
                        label: l10n.deskSyncKeepAwakeLunchLabel,
                        hint: l10n.deskSyncKeepAwakeLunchHint,
                        value: _normalizeDropdownValue(
                          cfg.keepAwakeLunchMins,
                          const [0, 60, 120, 240],
                          fallback: 120,
                        ),
                        items: [
                          (0, l10n.deskSyncKeepAwakeOff),
                          (60, l10n.deskSyncDurationHours(1)),
                          (120, l10n.deskSyncDurationHours(2)),
                          (240, l10n.deskSyncDurationHours(4)),
                        ],
                        onChanged: (v) => _updateConfig(
                          cfg.copyWith(keepAwakeLunchMins: v),
                        ),
                      ),
                      const SizedBox(height: 10),
                      _DeskSyncToggleRow(
                        switchKey: VibeDeskSyncSettingsCard.wolSwitchKey,
                        title: l10n.deskSyncWolTitle,
                        subtitle: l10n.deskSyncWolSubtitle,
                        value: cfg.wolEnabled,
                        onChanged: (v) =>
                            _updateConfig(cfg.copyWith(wolEnabled: v)),
                      ),

                      const SizedBox(height: 16),

                      // 3. Meeting Mode & System DND
                      _DeskSyncSectionHeader(
                        label: l10n.deskSyncSectionMeetingDnd,
                      ),
                      const SizedBox(height: 8),
                      _buildDndStatusRow(context, glass, l10n, state),
                      const SizedBox(height: 10),
                      _DeskSyncDropdownRow(
                        dropdownKey:
                            VibeDeskSyncSettingsCard.meetingDefaultDropdownKey,
                        label: l10n.deskSyncMeetingDefaultLabel,
                        hint: l10n.deskSyncMeetingDefaultHint,
                        value: _normalizeDropdownValue(
                          cfg.meetingDefaultMins,
                          const [0, 30, 60],
                          fallback: 0,
                        ),
                        items: [
                          (0, l10n.deskSyncMeetingManualOption),
                          (30, l10n.deskSyncDurationMinutes(30)),
                          (60, l10n.deskSyncDurationMinutes(60)),
                        ],
                        onChanged: (v) => _updateConfig(
                          cfg.copyWith(meetingDefaultMins: v),
                        ),
                      ),
                      const SizedBox(height: 10),
                      _DeskSyncToggleRow(
                        switchKey:
                            VibeDeskSyncSettingsCard.followSystemDndSwitchKey,
                        title: l10n.deskSyncFollowSystemDndTitle,
                        subtitle: l10n.deskSyncFollowSystemDndSubtitle,
                        value: cfg.followSystemDnd,
                        onChanged: (v) =>
                            _updateConfig(cfg.copyWith(followSystemDnd: v)),
                      ),

                      const SizedBox(height: 16),

                      // 4. Global Hotkeys (0 TCC)
                      _DeskSyncSectionHeader(
                        label: l10n.deskSyncSectionHotkeys,
                        trailingNote: l10n.deskSyncSectionHotkeysNote,
                      ),
                      const SizedBox(height: 8),
                      _buildHotkeyRow(
                        glass: glass,
                        l10n: l10n,
                        slot: _DeskSyncHotkeySlot.meeting,
                        focusNode: _meetingFocusNode,
                        recorderKey:
                            VibeDeskSyncSettingsCard.hotkeyMeetingRecorderKey,
                        clearKey:
                            VibeDeskSyncSettingsCard.hotkeyMeetingClearKey,
                        title: l10n.deskSyncHotkeyMeetingTitle,
                        subtitle: l10n.deskSyncHotkeyMeetingSubtitle,
                        hotkey: cfg.hotkeyMeetingMode,
                        onClear: () {
                          setState(() => _hotkeyError = null);
                          _updateConfig(
                            cfg.copyWith(clearHotkeyMeetingMode: true),
                          );
                        },
                      ),
                      const SizedBox(height: 8),
                      _buildHotkeyRow(
                        glass: glass,
                        l10n: l10n,
                        slot: _DeskSyncHotkeySlot.lock,
                        focusNode: _lockFocusNode,
                        recorderKey:
                            VibeDeskSyncSettingsCard.hotkeyLockRecorderKey,
                        clearKey: VibeDeskSyncSettingsCard.hotkeyLockClearKey,
                        title: l10n.deskSyncHotkeyLockTitle,
                        subtitle: l10n.deskSyncHotkeyLockSubtitle,
                        hotkey: cfg.hotkeyLockDesk,
                        onClear: () {
                          setState(() => _hotkeyError = null);
                          _updateConfig(
                            cfg.copyWith(clearHotkeyLockDesk: true),
                          );
                        },
                      ),
                      if (_hotkeyError != null) ...[
                        const SizedBox(height: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 7,
                          ),
                          decoration: BoxDecoration(
                            color: glass.coralSoft,
                            borderRadius: BorderRadius.circular(9),
                            border: Border.all(
                              color:
                                  glass.coral.withAlpha(glass.isDark ? 120 : 90),
                              width: 1,
                            ),
                          ),
                          child: Text(
                            formatVibeDeskSyncHotkeyError(l10n, _hotkeyError!),
                            key: VibeDeskSyncSettingsCard.hotkeyErrorTextKey,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: glass.coral,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildDndStatusRow(
    BuildContext context,
    VibeGlassTheme glass,
    VibeStrings l10n,
    VibeDeskSyncState state,
  ) {
    final ready = state.localShortcutsReady;
    final accent = ready ? glass.mint : glass.amber;
    final softBg = ready ? glass.mintSoft : glass.amberSoft;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: softBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: accent.withAlpha(glass.isDark ? 110 : 75),
          width: 1,
        ),
      ),
      child: Row(
        children: [
          Icon(
            ready ? Icons.check_circle_rounded : Icons.warning_amber_rounded,
            size: 16,
            color: accent,
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.deskSyncDndStatusLabel,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: glass.textSecondary,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  ready
                      ? l10n.deskSyncDndStatusReady
                      : l10n.deskSyncDndStatusMissing,
                  key: ready
                      ? VibeDeskSyncSettingsCard.dndReadyPillKey
                      : VibeDeskSyncSettingsCard.dndMissingPillKey,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: accent,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          VibeGlassDialogButton(
            key: VibeDeskSyncSettingsCard.dndSetupButtonKey,
            label: ready
                ? l10n.deskSyncDndManageAction
                : l10n.deskSyncDndSetupAction,
            variant: ready
                ? VibeGlassButtonVariant.secondary
                : VibeGlassButtonVariant.primary,
            minHeight: 30,
            horizontalPadding: 11,
            icon: ready
                ? null
                : const Icon(
                    Icons.auto_awesome_rounded,
                    size: 13,
                    color: Colors.white,
                  ),
            onPressed: () => _openShortcutGuide(context),
          ),
        ],
      ),
    );
  }

  Widget _buildHotkeyRow({
    required VibeGlassTheme glass,
    required VibeStrings l10n,
    required _DeskSyncHotkeySlot slot,
    required FocusNode focusNode,
    required Key recorderKey,
    required Key clearKey,
    required String title,
    required String subtitle,
    required VibeDeskSyncHotkey? hotkey,
    required VoidCallback onClear,
  }) {
    final recording = _recordingSlot == slot;
    final borderColor = recording
        ? glass.brandOrbitStart
        : (glass.isDark ? glass.glassBorderInner : glass.glassBorderOuter);

    return Focus(
      focusNode: focusNode,
      onKeyEvent: (node, event) => _handleHotkeyKeyEvent(slot, node, event),
      onFocusChange: (focused) {
        if (!focused && _recordingSlot == slot) {
          _stopRecording();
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
                  title,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: glass.textPrimary,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  subtitle,
                  style: TextStyle(
                    fontSize: 11,
                    color: glass.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              key: recorderKey,
              onTap: () =>
                  recording ? _stopRecording() : _startRecording(slot),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 120),
                padding: const EdgeInsets.symmetric(
                  horizontal: 9,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: recording ? glass.brandSoft : glass.glassElevated,
                  borderRadius: BorderRadius.circular(9),
                  border: Border.all(
                    color: borderColor,
                    width: recording ? 1.4 : 1,
                  ),
                ),
                child: recording
                    ? Text(
                        l10n.deskSyncHotkeyRecordingPrompt,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: glass.brandOrbitStart,
                        ),
                      )
                    : hotkey == null
                        ? Text(
                            l10n.deskSyncHotkeyNotSet,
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
          if (hotkey != null && !recording) ...[
            const SizedBox(width: 4),
            Tooltip(
              message: l10n.deskSyncHotkeyClearTooltip,
              child: InkWell(
                key: clearKey,
                borderRadius: BorderRadius.circular(6),
                onTap: onClear,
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
    );
  }
}

int _normalizeDropdownValue(
  int raw,
  List<int> allowed, {
  required int fallback,
}) {
  if (allowed.contains(raw)) return raw;
  return fallback;
}

class _DeskSyncSectionHeader extends StatelessWidget {
  const _DeskSyncSectionHeader({
    required this.label,
    this.trailingNote,
  });

  final String label;
  final String? trailingNote;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return Wrap(
      spacing: 8,
      runSpacing: 2,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.2,
            color: glass.brandOrbitStart,
          ),
        ),
        if (trailingNote != null && trailingNote!.isNotEmpty)
          Text(
            trailingNote!,
            style: TextStyle(
              fontSize: 11,
              color: glass.textMuted,
            ),
          ),
      ],
    );
  }
}

class _DeskSyncDirectionSegmented extends StatelessWidget {
  const _DeskSyncDirectionSegmented({
    required this.value,
    required this.onChanged,
  });

  final VibeDeskSyncDirection value;
  final ValueChanged<VibeDeskSyncDirection> onChanged;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    final options = <(VibeDeskSyncDirection, String, Key)>[
      (
        VibeDeskSyncDirection.bidirectional,
        l10n.deskSyncDirectionBidirectional,
        VibeDeskSyncSettingsCard.directionBidirectionalKey,
      ),
      (
        VibeDeskSyncDirection.sendOnly,
        l10n.deskSyncDirectionSendOnly,
        VibeDeskSyncSettingsCard.directionSendOnlyKey,
      ),
      (
        VibeDeskSyncDirection.receiveOnly,
        l10n.deskSyncDirectionReceiveOnly,
        VibeDeskSyncSettingsCard.directionReceiveOnlyKey,
      ),
    ];

    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: glass.glassElevated,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: glass.divider, width: 1),
      ),
      child: Wrap(
        spacing: 2,
        runSpacing: 2,
        children: [
          for (final (dir, label, key) in options)
            _buildOption(glass, dir, label, key),
        ],
      ),
    );
  }

  Widget _buildOption(
    VibeGlassTheme glass,
    VibeDeskSyncDirection dir,
    String label,
    Key key,
  ) {
    final selected = value == dir;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        key: key,
        onTap: () => onChanged(dir),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: selected ? glass.brandSoft : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: selected
                  ? glass.brandOrbitStart.withAlpha(glass.isDark ? 140 : 100)
                  : Colors.transparent,
              width: 1,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected ? glass.brandOrbitStart : glass.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

class _DeskSyncToggleRow extends StatelessWidget {
  const _DeskSyncToggleRow({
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
      crossAxisAlignment: CrossAxisAlignment.center,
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
              const SizedBox(height: 1),
              Text(
                subtitle,
                style: TextStyle(
                  fontSize: 11,
                  height: 1.35,
                  color: glass.textSecondary,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 10),
        Switch(
          key: switchKey,
          value: value,
          onChanged: onChanged,
        ),
      ],
    );
  }
}

class _DeskSyncCompactToggleRow extends StatelessWidget {
  const _DeskSyncCompactToggleRow({
    required this.switchKey,
    required this.title,
    required this.value,
    required this.enabled,
    required this.onChanged,
  });

  final Key switchKey;
  final String title;
  final bool value;
  final bool enabled;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return Opacity(
      opacity: enabled ? 1.0 : 0.45,
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: glass.textPrimary,
              ),
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            height: 28,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Switch(
                key: switchKey,
                value: value,
                onChanged: enabled ? onChanged : null,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _DeskSyncDropdownRow extends StatelessWidget {
  const _DeskSyncDropdownRow({
    required this.dropdownKey,
    required this.label,
    required this.hint,
    required this.value,
    required this.items,
    required this.onChanged,
  });

  final Key dropdownKey;
  final String label;
  final String hint;
  final int value;
  final List<(int, String)> items;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: glass.textPrimary,
                ),
              ),
              const SizedBox(height: 1),
              Text(
                hint,
                style: TextStyle(
                  fontSize: 11,
                  height: 1.35,
                  color: glass.textSecondary,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: 12),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
          decoration: BoxDecoration(
            color: glass.glassElevated,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: glass.isDark
                  ? glass.glassBorderInner
                  : glass.glassBorderOuter,
              width: 1,
            ),
          ),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<int>(
              key: dropdownKey,
              value: value,
              isDense: true,
              dropdownColor: glass.windowBg,
              iconEnabledColor: glass.textSecondary,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: glass.textPrimary,
              ),
              items: [
                for (final (optVal, optLabel) in items)
                  DropdownMenuItem<int>(
                    value: optVal,
                    child: Text(optLabel),
                  ),
              ],
              onChanged: (next) {
                if (next != null) onChanged(next);
              },
            ),
          ),
        ),
      ],
    );
  }
}

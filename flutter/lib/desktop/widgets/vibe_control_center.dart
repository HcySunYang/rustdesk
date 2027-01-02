import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart' hide Dialog;
import 'package:flutter_hbb/common/shared_state.dart';
import 'package:flutter_hbb/common/vibe_control_center_state.dart';
import 'package:flutter_hbb/common/vibe_display_utils.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_widgets.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/widgets/toolbar.dart'
    show allowDisplaySwitchInPrivacyMode, togglePrivacyModeTime;
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/pages/desktop_keyboard_shortcuts_page.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_quality_panel.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';

/// Single source of truth for toggling macOS remote privacy shield from either
/// the Control Center menu or the unified top-bar shield button.
void toggleVibePrivacyMode({
  required String id,
  required FFI ffi,
  required bool targetOn,
}) {
  final ffiModel = ffi.ffiModel;
  final pi = ffiModel.pi;
  final sessionId = ffi.sessionId;
  final privacyModeState = PrivacyModeState.find(id);
  final hasPerm = ffiModel.permissions['privacy_mode'] != false;
  if (ffiModel.viewOnly) return;
  if (targetOn && !hasPerm) return;
  if (!hasPerm && privacyModeState.isEmpty) return;

  bool checkDisplayAllowed(String implKey) {
    if (!targetOn ||
        allowDisplaySwitchInPrivacyMode(pi, implKey) ||
        (pi.currentDisplay == 0 &&
            !bind.sessionIsMultiUiSession(sessionId: sessionId))) {
      return true;
    }
    msgBox(
      sessionId,
      'custom-nook-nocancel-hasclose',
      'info',
      VibeL10n.current.ccPrivacySwitchToPrimaryFirst,
      '',
      ffi.dialogManager,
    );
    return false;
  }

  final privacyModeImpls =
      pi.platformAdditions[kPlatformAdditionsSupportedPrivacyModeImpl]
          as List<dynamic>?;
  if (privacyModeImpls == null) {
    if (!checkDisplayAllowed(kPrivacyModeImplMag)) return;
    togglePrivacyModeTime = DateTime.now();
    ffiModel.recordManualPrivacyToggleIntent(targetOn);
    unawaited(
      bind.sessionToggleOption(sessionId: sessionId, value: 'privacy-mode'),
    );
    return;
  }
  if (privacyModeImpls.isEmpty) return;

  String implKey;
  if (!targetOn && privacyModeState.isNotEmpty) {
    implKey = privacyModeState.value;
  } else {
    implKey = (privacyModeImpls.first as List<dynamic>)[0] as String;
  }
  if (!checkDisplayAllowed(implKey)) return;
  togglePrivacyModeTime = DateTime.now();
  ffiModel.recordManualPrivacyToggleIntent(targetOn);
  unawaited(
    bind.sessionTogglePrivacyMode(
      sessionId: sessionId,
      implKey: implKey,
      on: targetOn,
    ),
  );
}

/// Session-wired macOS floating star-core orb + 5-group Liquid Glass Control
/// Center (M03) that replaces the legacy `RemoteToolbar` on macOS default
/// desktop sessions.
class VibeFloatingControlCenter extends StatefulWidget {
  const VibeFloatingControlCenter({
    super.key,
    required this.id,
    required this.ffi,
    required this.orbState,
    required this.hotkeyConfig,
    required this.expanded,
    required this.onExpandedChanged,
    required this.onOrbStateChanged,
    required this.onHotkeyConfigChanged,
    required this.onTogglePip,
    required this.onHotkeyRecordingChanged,
    this.onEnsureGrabInputSource,
    this.onOpenPortForward,
    this.onOpenDiagnostics,
    this.onCopyDiagnostics,
    this.onNativeMetalConfigChanged,
    this.onDisconnect,
    this.onSwitchNextDisplay,
    this.topOffset = 8.0,
    this.backupRelayEnabled = false,
    this.backupRelayAvailable = true,
    this.onToggleBackupRelay,
    this.activePortForwardCount = 0,
    this.forceRelay,
    this.loginMethod = '',
  });

  final String id;
  final FFI ffi;
  final VibeOrbState orbState;
  final VibeHotkeyConfig hotkeyConfig;
  final bool expanded;
  final ValueChanged<bool> onExpandedChanged;
  final ValueChanged<VibeOrbState> onOrbStateChanged;
  final ValueChanged<VibeHotkeyConfig> onHotkeyConfigChanged;
  final VoidCallback onTogglePip;
  final ValueChanged<bool> onHotkeyRecordingChanged;
  final Future<void> Function()? onEnsureGrabInputSource;
  final VoidCallback? onOpenPortForward;
  final VoidCallback? onOpenDiagnostics;
  final VoidCallback? onCopyDiagnostics;
  final VoidCallback? onNativeMetalConfigChanged;
  final VoidCallback? onDisconnect;
  final VoidCallback? onSwitchNextDisplay;
  final double topOffset;
  final bool backupRelayEnabled;
  final bool backupRelayAvailable;
  final ValueChanged<bool>? onToggleBackupRelay;
  final int activePortForwardCount;
  final bool? forceRelay;
  final String loginMethod;

  @override
  State<VibeFloatingControlCenter> createState() =>
      _VibeFloatingControlCenterState();
}

class _VibeFloatingControlCenterState extends State<VibeFloatingControlCenter> {
  String _viewStyle = kRemoteViewStyleAdaptive;
  bool _passThrough = true;
  bool _capsLockPassthrough = true;
  bool _autoMatchHiDpi = false;
  bool _fullscreenAutoHideTopBar = true;
  VibeInputMonitoringStatus _inputMonitoringStatus =
      VibeInputMonitoringStatus.ready;
  bool _clipboardSyncEnabled = true;
  bool _fileCopyPasteEnabled = false;
  bool _muteEnabled = false;
  bool _lockAfterEndEnabled = false;

  @override
  void initState() {
    super.initState();
    _refreshSessionOptions();
  }

  @override
  void didUpdateWidget(covariant VibeFloatingControlCenter oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.expanded && !oldWidget.expanded) {
      _refreshSessionOptions();
    }
  }

  void _refreshInputMonitoringWarning() {
    if (!isMacOS || !_passThrough) {
      _inputMonitoringStatus = VibeInputMonitoringStatus.ready;
      return;
    }
    var hasInputMonitoring = true;
    try {
      hasInputMonitoring = bind.mainIsCanInputMonitoring(prompt: false);
    } catch (_) {
      hasInputMonitoring = true;
    }
    var usingFlutterInputSource = false;
    try {
      stateGlobal.getInputSource(force: true);
      usingFlutterInputSource = isInputSourceFlutter;
    } catch (_) {
      usingFlutterInputSource = false;
    }
    _inputMonitoringStatus = resolveVibeInputMonitoringStatus(
      isMacOSHost: isMacOS,
      passthroughEnabled: _passThrough,
      hasInputMonitoring: hasInputMonitoring,
      usingFlutterInputSource: usingFlutterInputSource,
    );
    // Silently ensure system keyboard grab whenever shortcut passthrough is on.
    if (_inputMonitoringStatus ==
        VibeInputMonitoringStatus.flutterInputSource) {
      unawaited(_switchToGrabInputSource().then((_) {
        if (mounted) {
          setState(() {
            _inputMonitoringStatus = VibeInputMonitoringStatus.ready;
          });
        }
      }));
    }
  }

  Future<void> _switchToGrabInputSource() async {
    if (!isMacOS) return;
    if (widget.onEnsureGrabInputSource != null) {
      await widget.onEnsureGrabInputSource!();
      return;
    }
    var hasInputMonitoring = false;
    try {
      hasInputMonitoring = bind.mainIsCanInputMonitoring(prompt: false);
    } catch (_) {
      hasInputMonitoring = false;
    }
    var usingFlutterInputSource = false;
    try {
      stateGlobal.getInputSource(force: true);
      usingFlutterInputSource = isInputSourceFlutter;
    } catch (_) {
      usingFlutterInputSource = false;
    }
    if (hasInputMonitoring && usingFlutterInputSource) {
      try {
        await bind.mainSetInputSource(
          sessionId: widget.ffi.sessionId,
          value: kVibeInputSourceGrab,
        );
        stateGlobal.getInputSource(force: true);
        if (widget.expanded) {
          widget.ffi.inputModel.enterOrLeave(false);
        }
      } catch (e) {
        debugPrint('Failed to switch to $kVibeInputSourceGrab: $e');
      }
    }
  }

  void _refreshSessionOptions() {
    final sessionId = widget.ffi.sessionId;
    _passThrough = VibeSystemShortcutPassthrough.load();
    _capsLockPassthrough = VibeCapsLockPassthrough.load();
    _autoMatchHiDpi = VibeAutoMatchHiDpi.load();
    _fullscreenAutoHideTopBar = VibeFullscreenAutoHideTopBarPreference.load();
    if (stateGlobal.vibeFullscreenAutoHideTopBar.value !=
        _fullscreenAutoHideTopBar) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        stateGlobal.setVibeFullscreenAutoHideTopBar(_fullscreenAutoHideTopBar);
      });
    }
    _refreshInputMonitoringWarning();
    try {
      final disabled = bind.sessionGetToggleOptionSync(
        sessionId: sessionId,
        arg: 'disable-clipboard',
      );
      _clipboardSyncEnabled = !disabled;
    } catch (_) {
      _clipboardSyncEnabled = true;
    }
    try {
      _fileCopyPasteEnabled = bind.sessionGetToggleOptionSync(
        sessionId: sessionId,
        arg: kOptionEnableFileCopyPaste,
      );
    } catch (_) {
      _fileCopyPasteEnabled = false;
    }
    try {
      _muteEnabled = bind.sessionGetToggleOptionSync(
        sessionId: sessionId,
        arg: 'disable-audio',
      );
    } catch (_) {
      _muteEnabled = false;
    }
    try {
      _lockAfterEndEnabled = bind.sessionGetToggleOptionSync(
        sessionId: sessionId,
        arg: 'lock-after-session-end',
      );
    } catch (_) {
      _lockAfterEndEnabled = false;
    }
    unawaited(
      bind.sessionGetViewStyle(sessionId: sessionId).then((value) {
        if (!mounted) return;
        final resolved =
            (value == null || value.isEmpty) ? kRemoteViewStyleAdaptive : value;
        if (resolved != _viewStyle) {
          setState(() => _viewStyle = resolved);
        }
      }).catchError((_) {}),
    );
  }

  Resolution? _resolveLocalLogical(BuildContext context) {
    final flutterView = View.maybeOf(context);
    final displaySize = flutterView?.display.size;
    final dpr = flutterView?.display.devicePixelRatio ??
        MediaQuery.maybeDevicePixelRatioOf(context) ??
        1.0;
    String? mainDisplayJson;
    if (displaySize == null || displaySize.isEmpty) {
      try {
        mainDisplayJson = bind.mainGetMainDisplay();
      } catch (_) {
        mainDisplayJson = null;
      }
    }
    return resolveLocalLogicalResolution(
      displayPhysicalSize: displaySize,
      devicePixelRatio: dpr,
      mainDisplayJson: mainDisplayJson,
      isMacOSHost: isMacOS,
    );
  }

  void _handleToggleFullscreen() {
    widget.onExpandedChanged(false);
    stateGlobal.setFullscreen(!stateGlobal.fullscreen.value);
  }

  Future<void> _handleToggleViewStyle() async {
    final next = _viewStyle == kRemoteViewStyleOriginal
        ? kRemoteViewStyleAdaptive
        : kRemoteViewStyleOriginal;
    setState(() => _viewStyle = next);
    try {
      await bind.sessionSetViewStyle(
        sessionId: widget.ffi.sessionId,
        value: next,
      );
      widget.ffi.canvasModel.updateViewStyle();
    } catch (e) {
      debugPrint('Failed to switch view style to $next: $e');
    }
  }

  void _handleEnterPip() {
    widget.onExpandedChanged(false);
    widget.onTogglePip();
  }

  void _handleChangeResolution(int width, int height) {
    final pi = widget.ffi.ffiModel.pi;
    if (pi.currentDisplay == kAllDisplayValue) return;
    unawaited(
      bind.sessionChangeResolution(
        sessionId: widget.ffi.sessionId,
        display: pi.currentDisplay,
        width: width,
        height: height,
      ),
    );
  }

  Future<void> _handleTogglePassThrough(bool enabled) async {
    setState(() => _passThrough = enabled);
    try {
      await VibeSystemShortcutPassthrough.save(enabled);
      if (enabled && isMacOS) {
        await _switchToGrabInputSource();
      }
      if (mounted) {
        setState(_refreshInputMonitoringWarning);
      }
    } catch (e) {
      debugPrint('Failed to update vibe-system-shortcut-passthrough: $e');
      if (mounted) {
        setState(() {
          _passThrough = VibeSystemShortcutPassthrough.load();
          _refreshInputMonitoringWarning();
        });
      }
    }
  }

  Future<void> _handleToggleCapsLockPassthrough(bool enabled) async {
    setState(() => _capsLockPassthrough = enabled);
    try {
      await VibeCapsLockPassthrough.save(enabled);
    } catch (e) {
      debugPrint('Failed to update $kOptionVibeCapsLockPassthrough: $e');
      if (mounted) {
        setState(() => _capsLockPassthrough = VibeCapsLockPassthrough.load());
      }
    }
  }

  Future<void> _handleToggleAutoMatchHiDpi(bool enabled) async {
    setState(() => _autoMatchHiDpi = enabled);
    try {
      await VibeAutoMatchHiDpi.save(enabled);
    } catch (e) {
      debugPrint('Failed to update $kOptionVibeAutoMatchHiDpi: $e');
      if (mounted) {
        setState(() => _autoMatchHiDpi = VibeAutoMatchHiDpi.load());
      }
    }
  }

  Future<void> _handleToggleFullscreenAutoHideTopBar(bool enabled) async {
    setState(() => _fullscreenAutoHideTopBar = enabled);
    stateGlobal.setVibeFullscreenAutoHideTopBar(enabled);
    try {
      await VibeFullscreenAutoHideTopBarPreference.save(enabled);
    } catch (e) {
      debugPrint('Failed to update $kOptionVibeFullscreenAutoHideTopBar: $e');
      if (mounted) {
        final fallback = VibeFullscreenAutoHideTopBarPreference.load();
        setState(() => _fullscreenAutoHideTopBar = fallback);
        stateGlobal.setVibeFullscreenAutoHideTopBar(fallback);
      }
    }
  }

  Future<void> _handleToggleClipboardSync(bool enabled) async {
    final ffiModel = widget.ffi.ffiModel;
    if (ffiModel.viewOnly || ffiModel.permissions['clipboard'] == false) return;
    setState(() => _clipboardSyncEnabled = enabled);
    try {
      await bind.sessionToggleOption(
        sessionId: widget.ffi.sessionId,
        value: 'disable-clipboard',
      );
      if (mounted) {
        final disabled = bind.sessionGetToggleOptionSync(
          sessionId: widget.ffi.sessionId,
          arg: 'disable-clipboard',
        );
        setState(() => _clipboardSyncEnabled = !disabled);
      }
    } catch (e) {
      debugPrint('Failed to toggle disable-clipboard: $e');
    }
  }

  Future<void> _handleToggleFileCopyPaste(bool enabled) async {
    final ffiModel = widget.ffi.ffiModel;
    if (ffiModel.viewOnly ||
        !_clipboardSyncEnabled ||
        ffiModel.permissions['file'] == false) {
      return;
    }
    setState(() => _fileCopyPasteEnabled = enabled);
    try {
      await bind.sessionToggleOption(
        sessionId: widget.ffi.sessionId,
        value: kOptionEnableFileCopyPaste,
      );
      if (mounted) {
        final value = bind.sessionGetToggleOptionSync(
          sessionId: widget.ffi.sessionId,
          arg: kOptionEnableFileCopyPaste,
        );
        setState(() => _fileCopyPasteEnabled = value);
      }
    } catch (e) {
      debugPrint('Failed to toggle $kOptionEnableFileCopyPaste: $e');
    }
  }

  void _handleTogglePrivacyMode(bool targetOn) {
    toggleVibePrivacyMode(id: widget.id, ffi: widget.ffi, targetOn: targetOn);
  }

  Future<void> _handleToggleMute(bool enabled) async {
    setState(() => _muteEnabled = enabled);
    try {
      await bind.sessionToggleOption(
        sessionId: widget.ffi.sessionId,
        value: 'disable-audio',
      );
    } catch (e) {
      debugPrint('Failed to toggle disable-audio: $e');
    }
  }

  Future<void> _handleToggleLockAfterEnd(bool enabled) async {
    setState(() => _lockAfterEndEnabled = enabled);
    try {
      await bind.sessionToggleOption(
        sessionId: widget.ffi.sessionId,
        value: 'lock-after-session-end',
      );
    } catch (e) {
      debugPrint('Failed to toggle lock-after-session-end: $e');
    }
  }

  Future<void> _openCompanionTool({
    bool isFileTransfer = false,
    bool isTerminal = false,
    bool isTcpTunneling = false,
  }) async {
    widget.onExpandedChanged(false);
    try {
      final connToken =
          bind.sessionGetConnToken(sessionId: widget.ffi.sessionId);
      final sessionLoginMethod = bind.sessionGetCommonSync(
        sessionId: widget.ffi.sessionId,
        key: 'login_method',
        param: '',
      );
      final resolvedLoginMethod =
          (sessionLoginMethod != null && sessionLoginMethod.isNotEmpty)
              ? sessionLoginMethod
              : widget.loginMethod;
      await connect(
        context,
        widget.id,
        isFileTransfer: isFileTransfer,
        isTerminal: isTerminal,
        isTcpTunneling: isTcpTunneling,
        forceRelay: widget.forceRelay ?? false,
        connToken: connToken,
        loginMethod: resolvedLoginMethod,
      );
    } catch (e) {
      debugPrint('Failed to launch companion tool: $e');
    }
  }

  Future<void> _handleToggleHud(bool enabled) async {
    final sessionId = widget.ffi.sessionId;
    try {
      final current = bind.sessionGetToggleOptionSync(
        sessionId: sessionId,
        arg: 'show-quality-monitor',
      );
      if (current != enabled) {
        await bind.sessionToggleOption(
          sessionId: sessionId,
          value: 'show-quality-monitor',
        );
      }
      await widget.ffi.qualityMonitorModel.checkShowQualityMonitor(sessionId);
    } catch (e) {
      debugPrint('Failed to toggle HUD: $e');
    }
  }

  Future<void> _handleOpenHotkeyEditor() {
    return runVibeHotkeyEditorFlow(
      context: context,
      initialConfig: widget.hotkeyConfig,
      passThroughEnabled: _passThrough,
      onHotkeyRecordingChanged: widget.onHotkeyRecordingChanged,
      onHotkeyConfigChanged: widget.onHotkeyConfigChanged,
      onExpandedChanged: widget.onExpandedChanged,
    );
  }

  @override
  Widget build(BuildContext context) {
    final ffiModel = Provider.of<FfiModel>(context);
    final pi = ffiModel.pi;
    final privacyModeState = PrivacyModeState.find(widget.id);
    final currentDisplayState = CurrentDisplayState.find(widget.id);

    return Obx(() {
      final isFullscreen = stateGlobal.fullscreen.value;
      final privacyActive = privacyModeState.value.isNotEmpty;
      final privacyAvailable = isVibePrivacyModeAvailable(
        viewOnly: ffiModel.viewOnly,
        permissions: ffiModel.permissions,
        platformAdditions: pi.platformAdditions,
        privacyActive: privacyActive,
      );
      final muteAvailable = ffiModel.permissions['audio'] != false;
      final lockAvailable =
          ffiModel.keyboard && !ffiModel.isPeerAndroid && !ffiModel.viewOnly;
      final clipboardAvailable = ffiModel.keyboard &&
          !ffiModel.viewOnly &&
          ffiModel.permissions['clipboard'] != false;
      final rawHasFileClipboard =
          pi.platformAdditions[kPlatformAdditionsHasFileClipboard];
      final peerHasFileClipboard = rawHasFileClipboard == true ||
          (rawHasFileClipboard != null && rawHasFileClipboard != false);
      var localHasFileClipboard = false;
      try {
        localHasFileClipboard = bind.mainHasFileClipboard();
      } catch (_) {
        localHasFileClipboard = false;
      }
      final fileClipboardAvailable =
          localHasFileClipboard && peerHasFileClipboard;
      final fileClipboardInteractive = clipboardAvailable &&
          _clipboardSyncEnabled &&
          ffiModel.permissions['file'] != false;

      final currentIdx = currentDisplayState.value;
      final activeDisplay = (currentIdx != kAllDisplayValue &&
              currentIdx >= 0 &&
              currentIdx < pi.displays.length)
          ? pi.displays[currentIdx]
          : null;
      final activeDisplayPhysicalHiDpi = activeDisplay == null
          ? null
          : resolveDisplayPhysicalHiDpi(
              display: activeDisplay,
              displayIndex: currentIdx,
              platformAdditions: pi.platformAdditions,
            );

      Widget buildControlCenter(BuildContext context) {
        return VibeControlCenterView(
          orbState: widget.orbState,
          hotkeyConfig: widget.hotkeyConfig,
          expanded: widget.expanded,
          isFullscreen: isFullscreen,
          isOriginalViewStyle: _viewStyle == kRemoteViewStyleOriginal,
          activeDisplay: activeDisplay,
          activeDisplayPhysicalHiDpi: activeDisplayPhysicalHiDpi,
          displayCount: pi.displays.length,
          currentDisplayLabel: currentIdx >= 0 && currentIdx < pi.displays.length
              ? formatDisplayTabLabel(
                  currentIdx,
                  isPrimary: currentIdx ==
                      resolvePrimaryDisplayIndex(
                        pi.displays.toList(growable: false),
                      ),
                )
              : null,
          onSwitchNextDisplay:
              pi.displays.length > 1 ? widget.onSwitchNextDisplay : null,
          onDisconnect: widget.onDisconnect,
          topOffset: widget.topOffset,
          backupRelayEnabled: widget.backupRelayEnabled,
          backupRelayAvailable: widget.backupRelayAvailable,
          onToggleBackupRelay: widget.onToggleBackupRelay,
          resolutions: pi.resolutions,
          localLogicalResolution: _resolveLocalLogical(context),
          canChangeResolution:
              ffiModel.keyboard && currentIdx != kAllDisplayValue,
          isVirtualDisplayResolution: ffiModel.isVirtualDisplayResolution,
          isOriginalResolutionSet: ffiModel.isOriginalResolutionSet,
          isOriginalResolution: ffiModel.isOriginalResolution,
          autoMatchHiDpiEnabled: _autoMatchHiDpi,
          onToggleAutoMatchHiDpi: _handleToggleAutoMatchHiDpi,
          fullscreenAutoHideTopBarEnabled: _fullscreenAutoHideTopBar,
          onToggleFullscreenAutoHideTopBar:
              _handleToggleFullscreenAutoHideTopBar,
          passThroughEnabled: _passThrough,
          capsLockPassthroughEnabled: _capsLockPassthrough,
          onToggleCapsLockPassthrough: _handleToggleCapsLockPassthrough,
          inputMonitoringStatus: _inputMonitoringStatus,
          clipboardSyncEnabled:
              clipboardAvailable ? _clipboardSyncEnabled : false,
          clipboardSyncAvailable: clipboardAvailable,
          fileCopyPasteEnabled: _fileCopyPasteEnabled,
          fileCopyPasteAvailable: fileClipboardAvailable,
          fileCopyPasteInteractive: fileClipboardInteractive,
          privacyModeEnabled: privacyActive,
          privacyModeAvailable: privacyAvailable,
          muteEnabled: _muteEnabled,
          muteAvailable: muteAvailable,
          lockAfterSessionEndEnabled: _lockAfterEndEnabled,
          lockAfterSessionEndAvailable: lockAvailable,
          hudEnabled: widget.ffi.qualityMonitorModel.show,
          qualityPanelBuilder: (ctx) => VibeQualityPanel.forSession(
            ffi: widget.ffi,
            compact: true,
            showHudToggle: false,
          ),
          onExpandedChanged: widget.onExpandedChanged,
          onOrbStateChanged: widget.onOrbStateChanged,
          onToggleFullscreen: _handleToggleFullscreen,
          onToggleViewStyle: _handleToggleViewStyle,
          onEnterPip: _handleEnterPip,
          onChangeResolution: _handleChangeResolution,
          onTogglePassThrough: _handleTogglePassThrough,
          onToggleClipboardSync: _handleToggleClipboardSync,
          onToggleFileCopyPaste: _handleToggleFileCopyPaste,
          onOpenHotkeyEditor: _handleOpenHotkeyEditor,
          onTogglePrivacyMode: _handleTogglePrivacyMode,
          onToggleMute: _handleToggleMute,
          onToggleLockAfterSessionEnd: _handleToggleLockAfterEnd,
          onOpenPortForward: widget.onOpenPortForward != null
              ? () {
                  widget.onExpandedChanged(false);
                  widget.onOpenPortForward!();
                }
              : () => _openCompanionTool(isTcpTunneling: true),
          activePortForwardCount: widget.activePortForwardCount,
          onOpenFileTransfer: () => _openCompanionTool(isFileTransfer: true),
          onOpenTerminal: () => _openCompanionTool(isTerminal: true),
          onOpenDiagnostics: widget.onOpenDiagnostics == null
              ? null
              : () {
                  widget.onExpandedChanged(false);
                  widget.onOpenDiagnostics!();
                },
          onCopyDiagnostics: widget.onCopyDiagnostics == null
              ? null
              : () {
                  widget.onExpandedChanged(false);
                  widget.onCopyDiagnostics!();
                },
          onToggleHud: _handleToggleHud,
        );
      }

      if (!widget.expanded) {
        return buildControlCenter(context);
      }
      final listenables = <Listenable>[widget.ffi.qualityMonitorModel];
      try {
        listenables.add(widget.ffi.canvasModel);
      } catch (_) {}
      return ListenableBuilder(
        listenable: listenables.length == 1
            ? listenables.first
            : Listenable.merge(listenables),
        builder: (context, _) => buildControlCenter(context),
      );
    });
  }
}

/// Categories in the top-right cascading macOS Control Center menu (`S06b`).
enum VibeControlCenterSubmenu {
  quality,
  window,
  audio,
  security,
  keyboard,
  devTools,
}

/// Pure, testable top-right cascading Liquid Glass Control Center menu (`S06b`).
///
/// Replaces the legacy right-edge floating orb so the remote desktop and right
/// scrollbar remain 100% unobstructed. Uses ZERO per-frame [BackdropFilter]
/// layers so 60fps remote video and native `CAMetalLayer` stay stutter-free.
class VibeControlCenterView extends StatefulWidget {
  const VibeControlCenterView({
    super.key,
    required this.orbState,
    required this.hotkeyConfig,
    required this.expanded,
    required this.isFullscreen,
    required this.isOriginalViewStyle,
    required this.passThroughEnabled,
    required this.privacyModeEnabled,
    required this.muteEnabled,
    required this.lockAfterSessionEndEnabled,
    required this.hudEnabled,
    required this.qualityPanelBuilder,
    required this.onExpandedChanged,
    required this.onOrbStateChanged,
    required this.onToggleFullscreen,
    required this.onToggleViewStyle,
    required this.onEnterPip,
    required this.onTogglePassThrough,
    required this.onOpenHotkeyEditor,
    required this.onTogglePrivacyMode,
    required this.onToggleMute,
    required this.onToggleLockAfterSessionEnd,
    required this.onOpenPortForward,
    required this.onOpenFileTransfer,
    required this.onOpenTerminal,
    this.onOpenDiagnostics,
    this.onCopyDiagnostics,
    required this.onToggleHud,
    this.activeDisplay,
    this.activeDisplayPhysicalHiDpi,
    this.displayCount = 1,
    this.currentDisplayLabel,
    this.onSwitchNextDisplay,
    this.onDisconnect,
    this.topOffset = 8.0,
    this.backupRelayEnabled = false,
    this.backupRelayAvailable = true,
    this.onToggleBackupRelay,
    this.initialSubmenu = VibeControlCenterSubmenu.quality,
    this.resolutions = const [],
    this.localLogicalResolution,
    this.canChangeResolution = false,
    this.isVirtualDisplayResolution = false,
    this.isOriginalResolutionSet = false,
    this.isOriginalResolution = true,
    this.onChangeResolution,
    this.autoMatchHiDpiEnabled = false,
    this.onToggleAutoMatchHiDpi,
    this.fullscreenAutoHideTopBarEnabled = true,
    this.onToggleFullscreenAutoHideTopBar,
    this.capsLockPassthroughEnabled = true,
    this.onToggleCapsLockPassthrough,
    this.privacyModeAvailable = true,
    this.muteAvailable = true,
    this.lockAfterSessionEndAvailable = true,
    this.inputMonitoringRequiredWarning = false,
    this.inputMonitoringStatus,
    this.clipboardSyncEnabled = true,
    this.clipboardSyncAvailable = true,
    this.onToggleClipboardSync,
    this.fileCopyPasteEnabled = true,
    this.fileCopyPasteAvailable = false,
    this.fileCopyPasteInteractive = true,
    this.onToggleFileCopyPaste,
    this.activePortForwardCount = 0,
    this.idleDockDuration = kVibeOrbIdleDuration,
  });

  final VibeOrbState orbState;
  final VibeHotkeyConfig hotkeyConfig;
  final bool expanded;
  final bool isFullscreen;
  final bool isOriginalViewStyle;
  final Display? activeDisplay;
  final bool? activeDisplayPhysicalHiDpi;
  final int displayCount;
  final String? currentDisplayLabel;
  final VoidCallback? onSwitchNextDisplay;
  final VoidCallback? onDisconnect;
  final double topOffset;
  final bool backupRelayEnabled;
  final bool backupRelayAvailable;
  final ValueChanged<bool>? onToggleBackupRelay;
  final VibeControlCenterSubmenu initialSubmenu;
  final List<Resolution> resolutions;
  final Resolution? localLogicalResolution;
  final bool canChangeResolution;
  final bool isVirtualDisplayResolution;
  final bool isOriginalResolutionSet;
  final bool isOriginalResolution;
  final void Function(int width, int height)? onChangeResolution;
  final bool autoMatchHiDpiEnabled;
  final ValueChanged<bool>? onToggleAutoMatchHiDpi;
  final bool fullscreenAutoHideTopBarEnabled;
  final ValueChanged<bool>? onToggleFullscreenAutoHideTopBar;
  final bool passThroughEnabled;
  final bool capsLockPassthroughEnabled;
  final ValueChanged<bool>? onToggleCapsLockPassthrough;
  final bool inputMonitoringRequiredWarning;
  final VibeInputMonitoringStatus? inputMonitoringStatus;
  final bool clipboardSyncEnabled;
  final bool clipboardSyncAvailable;
  final ValueChanged<bool>? onToggleClipboardSync;
  final bool fileCopyPasteEnabled;
  final bool fileCopyPasteAvailable;
  final bool fileCopyPasteInteractive;
  final ValueChanged<bool>? onToggleFileCopyPaste;
  final bool privacyModeEnabled;
  final bool privacyModeAvailable;
  final bool muteEnabled;
  final bool muteAvailable;
  final bool lockAfterSessionEndEnabled;
  final bool lockAfterSessionEndAvailable;
  final bool hudEnabled;
  final WidgetBuilder qualityPanelBuilder;
  final ValueChanged<bool> onExpandedChanged;
  final ValueChanged<VibeOrbState> onOrbStateChanged;
  final VoidCallback onToggleFullscreen;
  final VoidCallback onToggleViewStyle;
  final VoidCallback onEnterPip;
  final ValueChanged<bool> onTogglePassThrough;
  final VoidCallback onOpenHotkeyEditor;
  final ValueChanged<bool> onTogglePrivacyMode;
  final ValueChanged<bool> onToggleMute;
  final ValueChanged<bool> onToggleLockAfterSessionEnd;
  final VoidCallback onOpenPortForward;
  final VoidCallback onOpenFileTransfer;
  final VoidCallback onOpenTerminal;
  final VoidCallback? onOpenDiagnostics;
  final VoidCallback? onCopyDiagnostics;
  final ValueChanged<bool> onToggleHud;
  final int activePortForwardCount;
  final Duration idleDockDuration;

  static const Key orbKey = Key('vibe_star_core_orb');
  static const Key orbPrivacyBadgeKey = Key('vibe_orb_privacy_badge');
  static const Key panelKey = Key('vibe_control_center_panel');
  static const Key submenuPanelKey = Key('vibe_control_center_submenu');
  static const Key scrimKey = Key('vibe_control_center_scrim');
  static const Key hideOrbButtonKey = Key('vibe_control_hide_orb');
  static const Key closePanelButtonKey = Key('vibe_control_close_panel');
  static const Key disconnectButtonKey = Key('vibe_cc_disconnect');
  static const Key switchNextDisplayKey = Key('vibe_cc_switch_next_display');

  static Key submenuTriggerKey(VibeControlCenterSubmenu sub) =>
      Key('vibe_cc_submenu_${sub.name}');

  // Group 1: Window
  static const Key fullscreenButtonKey = Key('vibe_cc_window_fullscreen');
  static const Key viewStyleButtonKey = Key('vibe_cc_window_view_style');
  static const Key pipButtonKey = Key('vibe_cc_window_pip');
  static const Key fullscreenAutoHideTopBarSwitchKey =
      Key('vibe_cc_window_fullscreen_autohide_topbar');

  // Group 2: Display & HiDPI
  static const Key hidpiRowKey = Key('vibe_cc_hidpi_row');
  static const Key hidpiMatchButtonKey = Key('vibe_cc_hidpi_match');
  static const Key hidpiRestoreButtonKey = Key('vibe_cc_hidpi_restore');
  static const Key resolutionSelectorKey = Key('vibe_cc_resolution_selector');
  static const Key autoMatchHiDpiSwitchKey = Key('vibe_cc_auto_hidpi_switch');
  static const Key backupRelaySwitchKey = Key('vibe_cc_backup_relay_switch');

  // Group 3: Peripherals & Shortcuts
  static const Key passThroughSwitchKey = Key('vibe_cc_passthrough_switch');
  static const Key capsLockSwitchKey = Key('vibe_cc_capslock_switch');
  static const Key inputMonitoringHintKey = Key('vibe_cc_input_monitoring_hint');
  static const Key clipboardSwitchKey = Key('vibe_cc_clipboard_switch');
  static const Key fileClipboardSwitchKey = Key('vibe_cc_file_clipboard_switch');
  static const Key customHotkeysButtonKey = Key('vibe_cc_custom_hotkeys');

  // Group 4: Privacy Shield
  static const Key privacyShieldBannerKey = Key('vibe_cc_privacy_banner');
  static const Key privacySwitchKey = Key('vibe_cc_privacy_switch');
  static const Key muteSwitchKey = Key('vibe_cc_mute_switch');
  static const Key lockAfterEndSwitchKey = Key('vibe_cc_lock_after_end_switch');

  // Group 5: Dev Tools
  static const Key portForwardButtonKey = Key('vibe_cc_dev_port_forward');
  static const Key fileTransferButtonKey = Key('vibe_cc_dev_file_transfer');
  static const Key terminalButtonKey = Key('vibe_cc_dev_terminal');
  static const Key diagnosticsButtonKey = Key('vibe_cc_dev_diagnostics');
  static const Key copyDiagnosticsButtonKey =
      Key('vibe_cc_dev_copy_diagnostics');
  static const Key hudSwitchKey = Key('vibe_cc_dev_hud_switch');

  @override
  State<VibeControlCenterView> createState() => _VibeControlCenterViewState();
}

class _VibeControlCenterViewState extends State<VibeControlCenterView> {
  static const Duration _hoverIntentDelay = Duration(milliseconds: 140);

  late VibeControlCenterSubmenu _activeSubmenu;
  Timer? _hoverIntentTimer;
  VibeControlCenterSubmenu? _pendingHoverSubmenu;

  @override
  void initState() {
    super.initState();
    _activeSubmenu = widget.initialSubmenu;
  }

  @override
  void didUpdateWidget(covariant VibeControlCenterView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.expanded && widget.expanded) {
      _cancelHoverIntent();
      _activeSubmenu = widget.initialSubmenu;
    } else if (oldWidget.expanded && !widget.expanded) {
      _cancelHoverIntent();
    }
  }

  @override
  void dispose() {
    _cancelHoverIntent();
    super.dispose();
  }

  void _cancelHoverIntent() {
    _hoverIntentTimer?.cancel();
    _hoverIntentTimer = null;
    _pendingHoverSubmenu = null;
  }

  void _scheduleHoverSubmenu(VibeControlCenterSubmenu submenu) {
    if (_activeSubmenu == submenu) {
      _cancelHoverIntent();
      return;
    }
    if (_pendingHoverSubmenu == submenu && _hoverIntentTimer?.isActive == true) {
      return;
    }
    _cancelHoverIntent();
    _pendingHoverSubmenu = submenu;
    _hoverIntentTimer = Timer(_hoverIntentDelay, () {
      if (!mounted || _pendingHoverSubmenu != submenu) return;
      _hoverIntentTimer = null;
      _pendingHoverSubmenu = null;
      if (_activeSubmenu != submenu) {
        setState(() => _activeSubmenu = submenu);
      }
    });
  }

  void _selectSubmenuImmediately(VibeControlCenterSubmenu submenu) {
    _cancelHoverIntent();
    if (_activeSubmenu != submenu) {
      setState(() => _activeSubmenu = submenu);
    }
  }

  double _resolveSubmenuTopOffset({
    required double edgeTop,
    required double viewportHeight,
  }) {
    final hasSwitchDisplayRow =
        widget.displayCount > 1 && widget.onSwitchNextDisplay != null;
    // Main menu top padding (6) + display header (~28) + optional switch row (~34) + divider (9).
    final double triggerListStart =
        edgeTop + 43.0 + (hasSwitchDisplayRow ? 34.0 : 0.0);
    const double rowHeight = 34.0;
    final (int index, double estimatedHeight) = switch (_activeSubmenu) {
      VibeControlCenterSubmenu.quality => (0, 390.0),
      VibeControlCenterSubmenu.window => (1, 220.0),
      VibeControlCenterSubmenu.audio => (2, 160.0),
      VibeControlCenterSubmenu.security => (3, 250.0),
      VibeControlCenterSubmenu.keyboard => (4, 260.0),
      VibeControlCenterSubmenu.devTools => (5, 310.0),
    };
    final double triggerTop = triggerListStart + index * rowHeight;
    // Align the submenu panel slightly above its trigger row so straight
    // horizontal pointer movement always lands comfortably inside the submenu.
    final double desiredTop = triggerTop - 16.0;
    final double maxTop =
        math.max(edgeTop, viewportHeight - estimatedHeight - 16.0);
    return desiredTop.clamp(edgeTop, maxTop);
  }

  Widget _buildGlassMenuSurface({
    required VibeGlassTheme glass,
    required Widget child,
    Key? key,
    double borderRadius = 14,
    EdgeInsetsGeometry padding = const EdgeInsets.all(6),
  }) {
    final bgColor = glass.isDark
        ? const Color.fromRGBO(24, 27, 34, 0.96)
        : const Color.fromRGBO(255, 255, 255, 0.97);
    final outerBorder = glass.isDark
        ? const Color.fromRGBO(255, 255, 255, 0.14)
        : const Color.fromRGBO(15, 23, 42, 0.10);
    final innerRim = glass.isDark
        ? const Color.fromRGBO(255, 255, 255, 0.06)
        : const Color.fromRGBO(255, 255, 255, 0.85);

    return Material(
      type: MaterialType.transparency,
      child: Container(
        key: key,
        decoration: BoxDecoration(
          color: bgColor,
          borderRadius: BorderRadius.circular(borderRadius),
          border: Border.all(color: outerBorder, width: 1),
          boxShadow: [
            BoxShadow(
              color: glass.isDark
                  ? const Color.fromRGBO(0, 0, 0, 0.56)
                  : const Color.fromRGBO(15, 23, 42, 0.16),
              blurRadius: 28,
              offset: const Offset(0, 12),
            ),
          ],
        ),
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(borderRadius - 1),
            border: Border.all(color: innerRim, width: 0.75),
          ),
          child: Padding(
            padding: padding,
            child: child,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Pure Liquid Glass V2.1: zero right-edge floating orb occlusion.
    if (!widget.expanded) {
      return const SizedBox.shrink();
    }

    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;

    return LayoutBuilder(
      builder: (context, constraints) {
        final vw = constraints.maxWidth.isFinite ? constraints.maxWidth : 1280.0;
        final vh =
            constraints.maxHeight.isFinite ? constraints.maxHeight : 720.0;
        const double edgeRight = 12.0;
        final double edgeTop = widget.topOffset;
        const double gap = 8.0;
        final double mainWidth = (vw - edgeRight * 2).clamp(200.0, 238.0);
        final double availableLeftForSubmenu =
            vw - edgeRight - mainWidth - gap - 12.0;
        final bool stackSideBySide = availableLeftForSubmenu >= 250.0;
        final double submenuWidth = stackSideBySide
            ? availableLeftForSubmenu.clamp(250.0, 316.0)
            : (vw - 24.0).clamp(220.0, 316.0);
        final double maxMenuHeight = (vh - edgeTop - 16.0).clamp(180.0, 620.0);
        final double submenuTop = _resolveSubmenuTopOffset(
          edgeTop: edgeTop,
          viewportHeight: vh,
        );
        final double submenuMaxHeight =
            (vh - submenuTop - 16.0).clamp(160.0, 620.0);

        return Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned.fill(
              child: GestureDetector(
                key: VibeControlCenterView.scrimKey,
                behavior: HitTestBehavior.translucent,
                onTap: () => widget.onExpandedChanged(false),
                child: const SizedBox.expand(),
              ),
            ),

            // Left-cascading submenu panel (vertically anchored near active trigger)
            if (stackSideBySide)
              Positioned(
                top: submenuTop,
                right: edgeRight + mainWidth + gap,
                width: submenuWidth,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: submenuMaxHeight),
                  child: _buildSubmenuPanel(context, glass, l10n),
                ),
              ),

            // Top-right main cascading menu
            Positioned(
              top: edgeTop,
              right: edgeRight,
              width: mainWidth,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: maxMenuHeight),
                child: _buildMainMenu(context, glass, l10n,
                    embedSubmenuBelow: !stackSideBySide),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildMainMenu(
    BuildContext context,
    VibeGlassTheme glass,
    VibeStrings l10n, {
    required bool embedSubmenuBelow,
  }) {
    final displayText = (widget.currentDisplayLabel?.trim().isNotEmpty ?? false)
        ? widget.currentDisplayLabel!.trim()
        : l10n.ccMenuDisplays;

    return _buildGlassMenuSurface(
      glass: glass,
      key: VibeControlCenterView.panelKey,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Current display header
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Row(
                children: [
                  Icon(
                    Icons.desktop_mac_outlined,
                    size: 14,
                    color: glass.textSecondary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      displayText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: glass.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (widget.displayCount > 1 &&
                widget.onSwitchNextDisplay != null) ...[
              _CascadingActionRow(
                key: VibeControlCenterView.switchNextDisplayKey,
                icon: Icons.swap_horiz_rounded,
                label: l10n.ccMenuSwitchNextDisplay,
                shortcut: widget.hotkeyConfig.switchDisplayNext
                    ?.formatMacKeycaps(separator: ''),
                onTap: () {
                  widget.onSwitchNextDisplay?.call();
                },
              ),
            ],
            _buildMenuDivider(glass),

            // 6 Left-Cascading Submenu Triggers
            _buildSubmenuTrigger(
              glass: glass,
              submenu: VibeControlCenterSubmenu.quality,
              icon: Icons.high_quality_outlined,
              label: l10n.ccMenuQuality,
            ),
            _buildSubmenuTrigger(
              glass: glass,
              submenu: VibeControlCenterSubmenu.window,
              icon: Icons.picture_in_picture_alt_rounded,
              label: l10n.ccMenuWindowPip,
            ),
            _buildSubmenuTrigger(
              glass: glass,
              submenu: VibeControlCenterSubmenu.audio,
              icon: widget.muteEnabled
                  ? Icons.volume_off_rounded
                  : Icons.volume_up_rounded,
              label: l10n.ccMenuAudio,
            ),
            _buildSubmenuTrigger(
              glass: glass,
              submenu: VibeControlCenterSubmenu.security,
              icon: Icons.shield_outlined,
              label: widget.privacyModeEnabled
                  ? l10n.ccMenuPrivacyShieldActive
                  : l10n.ccMenuPrivacyShield,
              accentColor: widget.privacyModeEnabled ? glass.coral : null,
            ),
            _buildSubmenuTrigger(
              glass: glass,
              submenu: VibeControlCenterSubmenu.keyboard,
              icon: Icons.keyboard_command_key_rounded,
              label: l10n.ccMenuKeyboardClipboard,
            ),
            _buildSubmenuTrigger(
              glass: glass,
              submenu: VibeControlCenterSubmenu.devTools,
              icon: Icons.terminal_rounded,
              label: l10n.ccMenuDevTools,
            ),

            if (embedSubmenuBelow) ...[
              _buildMenuDivider(glass),
              Padding(
                padding: const EdgeInsets.all(6),
                child: _buildActiveSubmenuContent(context, glass, l10n),
              ),
            ],

            _buildMenuDivider(glass),

            // Direct footer actions
            _CascadingActionRow(
              key: VibeControlCenterView.fullscreenButtonKey,
              icon: widget.isFullscreen
                  ? Icons.fullscreen_exit_rounded
                  : Icons.fullscreen_rounded,
              label: widget.isFullscreen
                  ? l10n.ccExitFullscreen
                  : l10n.ccFullscreen,
              onTap: widget.onToggleFullscreen,
            ),
            if (widget.onDisconnect != null)
              _CascadingActionRow(
                key: VibeControlCenterView.disconnectButtonKey,
                icon: Icons.logout_rounded,
                label: l10n.ccMenuDisconnect,
                danger: true,
                onTap: () {
                  widget.onExpandedChanged(false);
                  widget.onDisconnect!();
                },
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildMenuDivider(VibeGlassTheme glass) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 6),
      child: Container(
        height: 1,
        color: glass.borderHairline,
      ),
    );
  }

  Widget _buildSubmenuTrigger({
    required VibeGlassTheme glass,
    required VibeControlCenterSubmenu submenu,
    required IconData icon,
    required String label,
    Color? accentColor,
  }) {
    final active = _activeSubmenu == submenu;
    final fg = active
        ? glass.primaryCtaFg
        : (accentColor ?? glass.textPrimary);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => _scheduleHoverSubmenu(submenu),
      onExit: (_) {
        if (_pendingHoverSubmenu == submenu) {
          _cancelHoverIntent();
        }
      },
      child: GestureDetector(
        key: VibeControlCenterView.submenuTriggerKey(submenu),
        behavior: HitTestBehavior.opaque,
        onTap: () => _selectSubmenuImmediately(submenu),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 110),
          margin: const EdgeInsets.symmetric(vertical: 1),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7.5),
          decoration: BoxDecoration(
            gradient: active ? glass.primaryCtaGradient : null,
            borderRadius: BorderRadius.circular(9),
          ),
          child: Row(
            children: [
              Icon(
                Icons.chevron_left_rounded,
                size: 14,
                color: active
                    ? glass.primaryCtaFg.withAlpha(200)
                    : glass.textMuted,
              ),
              const SizedBox(width: 4),
              Icon(icon, size: 14.5, color: fg),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                    color: fg,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSubmenuPanel(
    BuildContext context,
    VibeGlassTheme glass,
    VibeStrings l10n,
  ) {
    return _buildGlassMenuSurface(
      glass: glass,
      key: VibeControlCenterView.submenuPanelKey,
      padding: const EdgeInsets.all(12),
      child: SingleChildScrollView(
        child: _buildActiveSubmenuContent(context, glass, l10n),
      ),
    );
  }

  Widget _buildActiveSubmenuContent(
    BuildContext context,
    VibeGlassTheme glass,
    VibeStrings l10n,
  ) {
    return switch (_activeSubmenu) {
      VibeControlCenterSubmenu.quality =>
        _buildQualitySubmenu(context, glass, l10n),
      VibeControlCenterSubmenu.window => _buildWindowSubmenu(glass, l10n),
      VibeControlCenterSubmenu.audio => _buildAudioSubmenu(glass, l10n),
      VibeControlCenterSubmenu.security => _buildSecuritySubmenu(glass, l10n),
      VibeControlCenterSubmenu.keyboard => _buildKeyboardSubmenu(glass, l10n),
      VibeControlCenterSubmenu.devTools => _buildDevToolsSubmenu(glass, l10n),
    };
  }

  Widget _buildQualitySubmenu(
    BuildContext context,
    VibeGlassTheme glass,
    VibeStrings l10n,
  ) {
    final showHiDpiRow = widget.canChangeResolution &&
        widget.activeDisplay != null &&
        (widget.isVirtualDisplayResolution || widget.resolutions.length > 1);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        widget.qualityPanelBuilder(context),
        if (showHiDpiRow) ...[
          Divider(height: 18, color: glass.borderHairline),
          _buildHiDpiRow(glass, l10n),
        ],
        if (widget.onToggleAutoMatchHiDpi != null) ...[
          const SizedBox(height: 10),
          _SwitchRow(
            switchKey: VibeControlCenterView.autoMatchHiDpiSwitchKey,
            title: l10n.ccAutoHiDpiTitle,
            subtitle: l10n.ccAutoHiDpiSubtitle,
            value: widget.autoMatchHiDpiEnabled,
            onChanged: widget.onToggleAutoMatchHiDpi,
          ),
        ],
        if (widget.onToggleBackupRelay != null) ...[
          Divider(height: 18, color: glass.borderHairline),
          _SwitchRow(
            switchKey: VibeControlCenterView.backupRelaySwitchKey,
            title: l10n.ccMenuUseBackupRelay,
            subtitle: l10n.ccMenuUseBackupRelayHint,
            value: widget.backupRelayEnabled,
            enabled: widget.backupRelayAvailable,
            onChanged: widget.onToggleBackupRelay,
          ),
        ],
      ],
    );
  }

  Widget _buildHiDpiRow(VibeGlassTheme glass, VibeStrings l10n) {
    final display = widget.activeDisplay!;
    final currentLogical = logicalResolutionOfDisplay(display);
    final currentLabel =
        formatResolutionLabel(currentLogical.width, currentLogical.height);
    final bestFit = pickBestFitResolution(
      widget.localLogicalResolution,
      widget.resolutions,
      isVirtualDisplay: widget.isVirtualDisplayResolution,
    );
    final matched = isCurrentResolutionMatched(
      currentDisplay: display,
      targetResolution: bestFit,
      requireHiDpi: !widget.isVirtualDisplayResolution,
      isPhysicalHiDpi: widget.activeDisplayPhysicalHiDpi,
    );
    final canRestore = widget.isOriginalResolutionSet &&
        !widget.isOriginalResolution &&
        display.originalWidth != kInvalidResolutionValue &&
        display.originalHeight != kInvalidResolutionValue;

    final effectiveHiDpi =
        widget.activeDisplayPhysicalHiDpi ?? isDisplayHiDpi(display);
    final hidpiBadgeLabel = effectiveHiDpi ? 'HiDPI' : '1x';
    final showManualResolutionPicker =
        widget.resolutions.length > 1 && widget.onChangeResolution != null;

    return Column(
      key: VibeControlCenterView.hidpiRowKey,
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          l10n.ccHiDpiTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: glass.textPrimary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5.5,
                          vertical: 1.5,
                        ),
                        decoration: BoxDecoration(
                          color: effectiveHiDpi
                              ? glass.mintSoft
                              : glass.surfaceInset,
                          borderRadius: BorderRadius.circular(5),
                          border: Border.all(
                            color: effectiveHiDpi
                                ? glass.mint.withAlpha(90)
                                : glass.borderHairline,
                            width: 0.75,
                          ),
                        ),
                        child: Text(
                          hidpiBadgeLabel,
                          style: glass.monoStyle(
                            fontSize: 9.5,
                            fontWeight: FontWeight.w700,
                            color: effectiveHiDpi
                                ? glass.mint
                                : glass.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (currentLabel.isNotEmpty)
                    Text(
                      l10n.ccHiDpiCurrent(currentLabel),
                      style: glass.monoStyle(
                        fontSize: 10.5,
                        color: glass.textSecondary,
                      ),
                    ),
                ],
              ),
            ),
            if (canRestore) ...[
              _CompactActionPill(
                key: VibeControlCenterView.hidpiRestoreButtonKey,
                label: l10n.ccHiDpiRestore,
                tint: glass.textSecondary,
                softBg: glass.surfaceInset,
                onPressed: widget.onChangeResolution == null
                    ? null
                    : () => widget.onChangeResolution!(
                          display.originalWidth,
                          display.originalHeight,
                        ),
              ),
              const SizedBox(width: 6),
            ],
            if (bestFit != null)
              _CompactActionPill(
                key: VibeControlCenterView.hidpiMatchButtonKey,
                label: matched ? l10n.ccHiDpiMatched : l10n.ccHiDpiMatch,
                tint: matched ? glass.mint : glass.textPrimary,
                softBg: matched ? glass.mintSoft : glass.surfaceInset,
                onPressed: matched || widget.onChangeResolution == null
                    ? null
                    : () => widget.onChangeResolution!(
                          bestFit.width,
                          bestFit.height,
                        ),
              ),
          ],
        ),
        if (showManualResolutionPicker) ...[
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Text(
                  l10n.ccResolutionSelectLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w500,
                    color: glass.textSecondary,
                  ),
                ),
              ),
              PopupMenuButton<Resolution>(
                key: VibeControlCenterView.resolutionSelectorKey,
                tooltip: '',
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 168, maxWidth: 220),
                offset: const Offset(0, 28),
                color: glass.isDark
                    ? const Color(0xFF1A1E29)
                    : const Color(0xFFFBFCFF),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                  side: BorderSide(color: glass.borderHairline),
                ),
                onSelected: (r) =>
                    widget.onChangeResolution?.call(r.width, r.height),
                itemBuilder: (_) {
                  return [
                    for (final r in widget.resolutions)
                      () {
                        final isCurrent = r.width == currentLogical.width &&
                            r.height == currentLogical.height;
                        return PopupMenuItem<Resolution>(
                          value: r,
                          height: 30,
                          enabled: !(isCurrent && effectiveHiDpi),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              SizedBox(
                                width: 15,
                                child: isCurrent
                                    ? Icon(
                                        Icons.check_rounded,
                                        size: 13.5,
                                        color: glass.textPrimary,
                                      )
                                    : null,
                              ),
                              const SizedBox(width: 6),
                              Text(
                                formatResolutionLabel(r.width, r.height),
                                style: glass.monoStyle(
                                  fontSize: 11.5,
                                  color: isCurrent
                                      ? glass.textPrimary
                                      : glass.textSecondary,
                                  fontWeight: isCurrent
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                ),
                              ),
                            ],
                          ),
                        );
                      }(),
                  ];
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: glass.surfaceInset,
                    borderRadius: BorderRadius.circular(7),
                    border: Border.all(color: glass.borderHairline, width: 0.8),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        currentLabel.isNotEmpty
                            ? currentLabel
                            : l10n.displayResolutionFallback,
                        style: glass.monoStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: glass.textPrimary,
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(
                        Icons.keyboard_arrow_down_rounded,
                        size: 13.5,
                        color: glass.textSecondary,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildWindowSubmenu(VibeGlassTheme glass, VibeStrings l10n) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _CascadingActionRow(
          key: VibeControlCenterView.pipButtonKey,
          icon: Icons.picture_in_picture_alt_rounded,
          label: l10n.ccMiniWindow,
          shortcut: widget.hotkeyConfig.togglePip.formatMacKeycaps(separator: ''),
          onTap: widget.onEnterPip,
        ),
        const SizedBox(height: 4),
        _CascadingActionRow(
          key: VibeControlCenterView.viewStyleButtonKey,
          icon: widget.isOriginalViewStyle
              ? Icons.fit_screen_rounded
              : Icons.aspect_ratio_rounded,
          label: widget.isOriginalViewStyle
              ? l10n.ccViewOriginal
              : l10n.ccViewFit,
          onTap: widget.onToggleViewStyle,
        ),
        if (widget.onToggleFullscreenAutoHideTopBar != null) ...[
          Divider(height: 16, color: glass.borderHairline),
          _SwitchRow(
            switchKey: VibeControlCenterView.fullscreenAutoHideTopBarSwitchKey,
            title: l10n.ccFullscreenAutoHideTopBarTitle,
            subtitle: l10n.ccFullscreenAutoHideTopBarSubtitle,
            value: widget.fullscreenAutoHideTopBarEnabled,
            onChanged: widget.onToggleFullscreenAutoHideTopBar,
          ),
        ],
      ],
    );
  }

  Widget _buildAudioSubmenu(VibeGlassTheme glass, VibeStrings l10n) {
    return _SwitchRow(
      switchKey: VibeControlCenterView.muteSwitchKey,
      title: l10n.ccMuteRemoteTitle,
      subtitle: widget.muteEnabled ? l10n.ccMuteRemoteOn : l10n.ccMuteRemoteOff,
      value: widget.muteEnabled,
      enabled: widget.muteAvailable,
      onChanged: widget.onToggleMute,
    );
  }

  Widget _buildSecuritySubmenu(VibeGlassTheme glass, VibeStrings l10n) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.privacyModeEnabled) ...[
          Container(
            key: VibeControlCenterView.privacyShieldBannerKey,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            margin: const EdgeInsets.only(bottom: 10),
            decoration: BoxDecoration(
              color: glass.coralSoft,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: glass.coral.withAlpha(90), width: 1),
            ),
            child: Row(
              children: [
                Icon(Icons.shield_rounded, size: 14, color: glass.coral),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    l10n.ccPrivacyActiveBadge,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: glass.coral,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
        _SwitchRow(
          switchKey: VibeControlCenterView.privacySwitchKey,
          title: l10n.ccPrivacyTitle,
          subtitle: widget.privacyModeAvailable
              ? l10n.ccPrivacySubtitleAvailable
              : l10n.ccPrivacySubtitleUnavailable,
          value: widget.privacyModeEnabled,
          enabled: widget.privacyModeAvailable,
          activeTrackColor: glass.coral,
          onChanged: widget.onTogglePrivacyMode,
        ),
        Divider(height: 16, color: glass.borderHairline),
        _SwitchRow(
          switchKey: VibeControlCenterView.muteSwitchKey,
          title: l10n.ccMuteRemoteTitle,
          subtitle:
              widget.muteEnabled ? l10n.ccMuteRemoteOn : l10n.ccMuteRemoteOff,
          value: widget.muteEnabled,
          enabled: widget.muteAvailable,
          onChanged: widget.onToggleMute,
        ),
        Divider(height: 16, color: glass.borderHairline),
        _SwitchRow(
          switchKey: VibeControlCenterView.lockAfterEndSwitchKey,
          title: l10n.ccLockAfterEndTitle,
          subtitle: l10n.ccLockAfterEndSubtitle,
          value: widget.lockAfterSessionEndEnabled,
          enabled: widget.lockAfterSessionEndAvailable,
          onChanged: widget.onToggleLockAfterSessionEnd,
        ),
      ],
    );
  }

  Widget _buildKeyboardSubmenu(VibeGlassTheme glass, VibeStrings l10n) {
    final showInputMonitoringHint = widget.passThroughEnabled &&
        (widget.inputMonitoringRequiredWarning ||
            widget.inputMonitoringStatus ==
                VibeInputMonitoringStatus.missingPermission);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SwitchRow(
          switchKey: VibeControlCenterView.passThroughSwitchKey,
          title: l10n.ccPassthroughTitle,
          subtitle: l10n.workbenchSettingsPassthroughSubtitle,
          value: widget.passThroughEnabled,
          onChanged: widget.onTogglePassThrough,
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Text(
              l10n.ccEscapeHotkeyLabel,
              style: TextStyle(
                fontSize: 10.5,
                color: glass.textMuted,
              ),
            ),
            const Spacer(),
            _KeycapBadge(
              label: widget.hotkeyConfig.escapeGrab.formatMacKeycaps(),
            ),
          ],
        ),
        if (showInputMonitoringHint) ...[
          const SizedBox(height: 8),
          Container(
            key: VibeControlCenterView.inputMonitoringHintKey,
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
            decoration: BoxDecoration(
              color: glass.amberSoft,
              borderRadius: BorderRadius.circular(9),
              border: Border.all(color: glass.amber.withAlpha(85), width: 1),
            ),
            child: Text(
              l10n.ccInputMonitoringHint,
              style: TextStyle(
                fontSize: 11,
                color: glass.amber,
                height: 1.35,
              ),
            ),
          ),
        ],
        if (widget.onToggleCapsLockPassthrough != null) ...[
          Divider(height: 16, color: glass.borderHairline),
          _SwitchRow(
            switchKey: VibeControlCenterView.capsLockSwitchKey,
            title: l10n.ccCapsLockPassthroughTitle,
            subtitle: l10n.ccCapsLockPassthroughSubtitle,
            value: widget.capsLockPassthroughEnabled,
            onChanged: widget.onToggleCapsLockPassthrough,
          ),
        ],
        if (widget.onToggleClipboardSync != null) ...[
          Divider(height: 16, color: glass.borderHairline),
          _SwitchRow(
            switchKey: VibeControlCenterView.clipboardSwitchKey,
            title: l10n.ccClipboardTitle,
            subtitle: l10n.ccClipboardSubtitle,
            value: widget.clipboardSyncEnabled,
            enabled: widget.clipboardSyncAvailable,
            onChanged: widget.onToggleClipboardSync,
          ),
        ],
        if (widget.fileCopyPasteAvailable &&
            widget.onToggleFileCopyPaste != null) ...[
          Divider(height: 16, color: glass.borderHairline),
          _SwitchRow(
            switchKey: VibeControlCenterView.fileClipboardSwitchKey,
            title: l10n.ccFileCopyPasteTitle,
            subtitle: l10n.ccFileCopyPasteSubtitle,
            value: widget.fileCopyPasteEnabled,
            enabled: widget.clipboardSyncEnabled &&
                widget.fileCopyPasteInteractive,
            onChanged: widget.onToggleFileCopyPaste,
          ),
        ],
        Divider(height: 16, color: glass.borderHairline),
        _CascadingActionRow(
          key: VibeControlCenterView.customHotkeysButtonKey,
          icon: Icons.keyboard_command_key_rounded,
          label: l10n.ccCustomHotkeys,
          shortcut: widget.hotkeyConfig.toggleOrb.formatMacKeycaps(separator: ''),
          onTap: widget.onOpenHotkeyEditor,
        ),
      ],
    );
  }

  Widget _buildDevToolsSubmenu(VibeGlassTheme glass, VibeStrings l10n) {
    final pfLabel = widget.activePortForwardCount > 0
        ? l10n.ccPortForwardCount(widget.activePortForwardCount)
        : l10n.ccPortForward;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _CascadingActionRow(
          key: VibeControlCenterView.portForwardButtonKey,
          icon: Icons.swap_horiz_rounded,
          label: pfLabel,
          onTap: widget.onOpenPortForward,
        ),
        const SizedBox(height: 4),
        _CascadingActionRow(
          key: VibeControlCenterView.fileTransferButtonKey,
          icon: Icons.folder_outlined,
          label: l10n.ccFileTransfer,
          shortcut: widget.hotkeyConfig.openFileTransfer
              ?.formatMacKeycaps(separator: ''),
          onTap: widget.onOpenFileTransfer,
        ),
        const SizedBox(height: 4),
        _CascadingActionRow(
          key: VibeControlCenterView.terminalButtonKey,
          icon: Icons.terminal_rounded,
          label: l10n.ccTerminal,
          onTap: widget.onOpenTerminal,
        ),
        if (widget.onOpenDiagnostics != null ||
            widget.onCopyDiagnostics != null) ...[
          Divider(height: 16, color: glass.borderHairline),
          if (widget.onOpenDiagnostics != null)
            _CascadingActionRow(
              key: VibeControlCenterView.diagnosticsButtonKey,
              icon: Icons.network_check_rounded,
              label: l10n.ccViewDiagnostics,
              onTap: widget.onOpenDiagnostics!,
            ),
          if (widget.onCopyDiagnostics != null) ...[
            if (widget.onOpenDiagnostics != null) const SizedBox(height: 4),
            _CascadingActionRow(
              key: VibeControlCenterView.copyDiagnosticsButtonKey,
              icon: Icons.content_copy_rounded,
              label: l10n.ccCopyDiagnostics,
              onTap: widget.onCopyDiagnostics!,
            ),
          ],
        ],
        Divider(height: 16, color: glass.borderHairline),
        _SwitchRow(
          switchKey: VibeControlCenterView.hudSwitchKey,
          title: l10n.qualityNetworkHud,
          subtitle: l10n.ccHudSubtitle,
          value: widget.hudEnabled,
          onChanged: widget.onToggleHud,
        ),
      ],
    );
  }
}

class _CascadingActionRow extends StatefulWidget {
  const _CascadingActionRow({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.shortcut,
    this.danger = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final String? shortcut;
  final bool danger;

  @override
  State<_CascadingActionRow> createState() => _CascadingActionRowState();
}

class _CascadingActionRowState extends State<_CascadingActionRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final fg = widget.danger ? glass.coral : glass.textPrimary;
    final bg = !_hovered
        ? Colors.transparent
        : (widget.danger
            ? glass.coralSoft
            : (glass.isDark
                ? const Color.fromRGBO(255, 255, 255, 0.09)
                : const Color.fromRGBO(15, 23, 42, 0.06)));

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 110),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7.5),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(9),
          ),
          child: Row(
            children: [
              Icon(widget.icon, size: 14.5, color: fg),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  widget.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    color: fg,
                  ),
                ),
              ),
              if (widget.shortcut != null && widget.shortcut!.isNotEmpty) ...[
                const SizedBox(width: 8),
                _KeycapBadge(label: widget.shortcut!),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Custom Hotkey Recording Flow & Dialog
// ---------------------------------------------------------------------------

/// Runs the hotkey editor dialog and optional full shortcuts page push inside
/// a single `try / finally` scope so `hotkey_editor` stays paused for the
/// entire lifetime of the pushed [DesktopKeyboardShortcutsPage].
Future<void> runVibeHotkeyEditorFlow({
  required BuildContext context,
  required VibeHotkeyConfig initialConfig,
  required ValueChanged<bool> onHotkeyRecordingChanged,
  required ValueChanged<VibeHotkeyConfig> onHotkeyConfigChanged,
  required ValueChanged<bool> onExpandedChanged,
  bool passThroughEnabled = true,
  WidgetBuilder? moreShortcutsPageBuilder,
}) async {
  onHotkeyRecordingChanged(true);
  var openMoreShortcuts = false;
  try {
    final updated = await showDialog<VibeHotkeyConfig>(
      context: context,
      barrierColor: const Color.fromRGBO(10, 14, 24, 0.36),
      builder: (ctx) => VibeHotkeyEditorDialog(
        initialConfig: initialConfig,
        passThroughEnabled: passThroughEnabled,
        onOpenMoreShortcuts: () {
          openMoreShortcuts = true;
          Navigator.of(ctx).pop();
        },
      ),
    );
    if (!context.mounted) return;
    if (updated != null) {
      onHotkeyConfigChanged(updated);
    }
    if (openMoreShortcuts) {
      onExpandedChanged(false);
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: moreShortcutsPageBuilder ??
              (_) => const DesktopKeyboardShortcutsPage(),
        ),
      );
    }
  } finally {
    onHotkeyRecordingChanged(false);
  }
}

class VibeHotkeyEditorDialog extends StatefulWidget {
  const VibeHotkeyEditorDialog({
    super.key,
    required this.initialConfig,
    this.passThroughEnabled = true,
    this.onOpenMoreShortcuts,
  });

  final VibeHotkeyConfig initialConfig;
  final bool passThroughEnabled;
  final VoidCallback? onOpenMoreShortcuts;

  static const Key dialogKey = Key('vibe_hotkey_editor_dialog');
  static const Key orbRecordButtonKey = Key('vibe_hotkey_record_orb');
  static const Key pipRecordButtonKey = Key('vibe_hotkey_record_pip');
  static const Key escapeRecordButtonKey = Key('vibe_hotkey_record_escape');
  static const Key prevDisplayRecordButtonKey =
      Key('vibe_hotkey_record_prev_display');
  static const Key nextDisplayRecordButtonKey =
      Key('vibe_hotkey_record_next_display');
  static const Key clearPrevDisplayButtonKey =
      Key('vibe_hotkey_clear_prev_display');
  static const Key clearNextDisplayButtonKey =
      Key('vibe_hotkey_clear_next_display');
  static const Key fileTransferRecordButtonKey =
      Key('vibe_hotkey_record_file_transfer');
  static const Key hudRecordButtonKey = Key('vibe_hotkey_record_hud');
  static const Key clearFileTransferButtonKey =
      Key('vibe_hotkey_clear_file_transfer');
  static const Key clearHudButtonKey = Key('vibe_hotkey_clear_hud');
  static const Key passthroughInfoBoxKey =
      Key('vibe_hotkey_passthrough_info_box');
  static const Key resetDefaultsButtonKey = Key('vibe_hotkey_reset_defaults');
  static const Key saveButtonKey = Key('vibe_hotkey_save');
  static const Key moreShortcutsButtonKey = Key('vibe_hotkey_more_shortcuts');
  static const Key errorTextKey = Key('vibe_hotkey_error_text');

  @override
  State<VibeHotkeyEditorDialog> createState() => _VibeHotkeyEditorDialogState();
}

enum _HotkeyRecordError { missingModifier, unsupportedKey }

class _VibeHotkeyEditorDialogState extends State<VibeHotkeyEditorDialog> {
  late VibeHotkeyConfig _draft;
  VibeHotkeyAction? _recordingAction;
  _HotkeyRecordError? _recordError;
  VibeHotkeyValidationError? _validationError;
  bool _suppressNextDismiss = false;

  void _clearErrors() {
    _recordError = null;
    _validationError = null;
  }

  String? _resolveErrorText(VibeStrings l10n) {
    final rec = _recordError;
    if (rec != null) {
      return switch (rec) {
        _HotkeyRecordError.missingModifier =>
          l10n.hotkeyRecordErrMissingModifier,
        _HotkeyRecordError.unsupportedKey => l10n.hotkeyRecordErrUnsupportedKey,
      };
    }
    final err = _validationError ?? _draft.validateStructured();
    return err?.localize(l10n);
  }

  @override
  void initState() {
    super.initState();
    _draft = widget.initialConfig;
    HardwareKeyboard.instance.addHandler(_handleRecordKey);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleRecordKey);
    super.dispose();
  }

  bool _handleRecordKey(KeyEvent event) {
    final action = _recordingAction;
    if (action == null || event is! KeyDownEvent) return false;

    final pressed = HardwareKeyboard.instance.logicalKeysPressed;
    final normalized = normalizeVibeEventKey(event);
    if (isVibeModifierKey(normalized)) {
      return true;
    }

    // Bare Escape cancels active recording without modifying bindings or
    // letting Flutter's route DismissIntent close the dialog on the same key.
    if (normalized == LogicalKeyboardKey.escape &&
        !pressed.contains(LogicalKeyboardKey.controlLeft) &&
        !pressed.contains(LogicalKeyboardKey.controlRight) &&
        !pressed.contains(LogicalKeyboardKey.altLeft) &&
        !pressed.contains(LogicalKeyboardKey.altRight) &&
        !pressed.contains(LogicalKeyboardKey.metaLeft) &&
        !pressed.contains(LogicalKeyboardKey.metaRight)) {
      _suppressNextDismiss = true;
      scheduleMicrotask(() => _suppressNextDismiss = false);
      setState(() {
        _recordingAction = null;
        _clearErrors();
      });
      return true;
    }

    final captured = VibeHotkeyBinding.fromKeyEvent(
      event,
      pressedKeys: pressed,
    );
    if (captured == null) return true;

    if (!captured.hasPrimaryModifier) {
      setState(() {
        _recordError = _HotkeyRecordError.missingModifier;
        _validationError = null;
      });
      return true;
    }
    if (captured.rustKey == null || !captured.isValid) {
      setState(() {
        _recordError = _HotkeyRecordError.unsupportedKey;
        _validationError = null;
      });
      return true;
    }

    final VibeHotkeyConfig candidate;
    switch (action) {
      case VibeHotkeyAction.toggleOrb:
        candidate = _draft.copyWith(toggleOrb: captured);
        break;
      case VibeHotkeyAction.togglePip:
        candidate = _draft.copyWith(togglePip: captured);
        break;
      case VibeHotkeyAction.escapeGrab:
        candidate = _draft.copyWith(escapeGrab: captured);
        break;
      case VibeHotkeyAction.switchDisplayPrev:
        candidate = _draft.copyWith(switchDisplayPrev: captured);
        break;
      case VibeHotkeyAction.switchDisplayNext:
        candidate = _draft.copyWith(switchDisplayNext: captured);
        break;
      case VibeHotkeyAction.openFileTransfer:
        candidate = _draft.copyWith(openFileTransfer: captured);
        break;
      case VibeHotkeyAction.toggleHud:
        candidate = _draft.copyWith(toggleHud: captured);
        break;
    }
    final err = candidate.validateStructured();
    setState(() {
      if (err != null) {
        _recordError = null;
        _validationError = err;
      } else {
        _draft = candidate;
        _recordingAction = null;
        _clearErrors();
      }
    });
    return true;
  }

  void _toggleRecording(VibeHotkeyAction action) {
    setState(() {
      _clearErrors();
      _recordingAction = _recordingAction == action ? null : action;
    });
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final l10n = context.vibeL10n;
    final validationError = _resolveErrorText(l10n);
    final maxDialogHeight =
        (MediaQuery.sizeOf(context).height - 64).clamp(360.0, 700.0);

    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      child: Actions(
        actions: <Type, Action<Intent>>{
          DismissIntent: CallbackAction<DismissIntent>(
            onInvoke: (_) {
              if (_recordingAction != null || _suppressNextDismiss) {
                _suppressNextDismiss = false;
                if (_recordingAction != null) {
                  setState(() {
                    _recordingAction = null;
                    _clearErrors();
                  });
                }
                return null;
              }
              Navigator.of(context).maybePop();
              return null;
            },
          ),
        },
        child: Focus(
          autofocus: true,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: 472,
              maxHeight: maxDialogHeight,
            ),
            // Zero-BackdropFilter layered frosted glass surface over 60/120fps canvas.
            child: Container(
              key: VibeHotkeyEditorDialog.dialogKey,
              decoration: BoxDecoration(
                color: glass.isDark
                    ? const Color.fromRGBO(24, 27, 34, 0.96)
                    : const Color.fromRGBO(255, 255, 255, 0.97),
                borderRadius: BorderRadius.circular(glass.panelRadius),
                border: Border.all(
                  color: glass.isDark
                      ? const Color.fromRGBO(255, 255, 255, 0.14)
                      : const Color.fromRGBO(15, 23, 42, 0.10),
                  width: 1,
                ),
                boxShadow: [
                  BoxShadow(
                    color: glass.isDark
                        ? const Color.fromRGBO(0, 0, 0, 0.56)
                        : const Color.fromRGBO(15, 23, 42, 0.16),
                    blurRadius: 28,
                    offset: const Offset(0, 12),
                  ),
                ],
              ),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(glass.panelRadius - 1),
                  border: Border.all(
                    color: glass.isDark
                        ? const Color.fromRGBO(255, 255, 255, 0.06)
                        : const Color.fromRGBO(255, 255, 255, 0.85),
                    width: 0.75,
                  ),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(18),
                  child: Material(
                    type: MaterialType.transparency,
                    child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            color: glass.brandSoft,
                            borderRadius: BorderRadius.circular(11),
                            border: Border.all(
                              color: glass.brandOrbitStart.withAlpha(75),
                            ),
                          ),
                          child: Icon(
                            Icons.keyboard_command_key_rounded,
                            size: 18,
                            color: glass.brandOrbitStart,
                          ),
                        ),
                        const SizedBox(width: 11),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                l10n.ccCustomHotkeys,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 15.5,
                                  fontWeight: FontWeight.w700,
                                  color: glass.textPrimary,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                l10n.ccHotkeyEditorSubtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: glass.textSecondary,
                                ),
                              ),
                            ],
                          ),
                        ),
                        _PanelHeaderIconButton(
                          icon: Icons.close_rounded,
                          onPressed: () => Navigator.of(context).pop(),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Flexible(
                      child: SingleChildScrollView(
                        physics: const ClampingScrollPhysics(),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _buildDualDisplaySwitchRow(glass, l10n),
                            const SizedBox(height: 8),
                            _buildBindingRow(
                              glass: glass,
                              l10n: l10n,
                              buttonKey:
                                  VibeHotkeyEditorDialog.orbRecordButtonKey,
                              title: l10n.ccHotkeyOrbTitle,
                              subtitle: l10n.ccHotkeyOrbSubtitle,
                              binding: _draft.toggleOrb,
                              recording: _recordingAction ==
                                  VibeHotkeyAction.toggleOrb,
                              onTap: () =>
                                  _toggleRecording(VibeHotkeyAction.toggleOrb),
                            ),
                            const SizedBox(height: 8),
                            _buildBindingRow(
                              glass: glass,
                              l10n: l10n,
                              buttonKey:
                                  VibeHotkeyEditorDialog.pipRecordButtonKey,
                              title: l10n.ccHotkeyPipTitle,
                              subtitle: l10n.ccHotkeyPipSubtitle,
                              binding: _draft.togglePip,
                              recording: _recordingAction ==
                                  VibeHotkeyAction.togglePip,
                              onTap: () =>
                                  _toggleRecording(VibeHotkeyAction.togglePip),
                            ),
                            const SizedBox(height: 8),
                            _buildBindingRow(
                              glass: glass,
                              l10n: l10n,
                              buttonKey:
                                  VibeHotkeyEditorDialog.escapeRecordButtonKey,
                              title: l10n.ccHotkeyEscapeTitle,
                              subtitle: l10n.ccHotkeyEscapeSubtitle,
                              binding: _draft.escapeGrab,
                              recording: _recordingAction ==
                                  VibeHotkeyAction.escapeGrab,
                              onTap: () =>
                                  _toggleRecording(VibeHotkeyAction.escapeGrab),
                            ),
                            const SizedBox(height: 8),
                            _buildBindingRow(
                              glass: glass,
                              l10n: l10n,
                              buttonKey: VibeHotkeyEditorDialog
                                  .fileTransferRecordButtonKey,
                              title: l10n.ccHotkeyFileTransferTitle,
                              subtitle: l10n.ccHotkeyFileTransferSubtitle,
                              binding: _draft.openFileTransfer,
                              recording: _recordingAction ==
                                  VibeHotkeyAction.openFileTransfer,
                              onTap: () => _toggleRecording(
                                VibeHotkeyAction.openFileTransfer,
                              ),
                              clearButtonKey: VibeHotkeyEditorDialog
                                  .clearFileTransferButtonKey,
                              onClear: () {
                                setState(() {
                                  _draft = _draft.copyWith(
                                    clearOpenFileTransfer: true,
                                  );
                                  if (_recordingAction ==
                                      VibeHotkeyAction.openFileTransfer) {
                                    _recordingAction = null;
                                  }
                                  _clearErrors();
                                });
                              },
                            ),
                            const SizedBox(height: 8),
                            _buildBindingRow(
                              glass: glass,
                              l10n: l10n,
                              buttonKey:
                                  VibeHotkeyEditorDialog.hudRecordButtonKey,
                              title: l10n.ccHotkeyHudTitle,
                              subtitle: l10n.ccHotkeyHudSubtitle,
                              binding: _draft.toggleHud,
                              recording: _recordingAction ==
                                  VibeHotkeyAction.toggleHud,
                              onTap: () =>
                                  _toggleRecording(VibeHotkeyAction.toggleHud),
                              clearButtonKey:
                                  VibeHotkeyEditorDialog.clearHudButtonKey,
                              onClear: () {
                                setState(() {
                                  _draft = _draft.copyWith(
                                    clearToggleHud: true,
                                  );
                                  if (_recordingAction ==
                                      VibeHotkeyAction.toggleHud) {
                                    _recordingAction = null;
                                  }
                                  _clearErrors();
                                });
                              },
                            ),
                            const SizedBox(height: 10),
                            _buildPassthroughInfoBox(glass, l10n),
                          ],
                        ),
                      ),
                    ),
                    if (validationError != null) ...[
                      const SizedBox(height: 10),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 7,
                        ),
                        decoration: BoxDecoration(
                          color: glass.coralSoft,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: glass.coral.withAlpha(100)),
                        ),
                        child: Text(
                          validationError,
                          key: VibeHotkeyEditorDialog.errorTextKey,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: glass.coral,
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        TextButton(
                          key: VibeHotkeyEditorDialog.resetDefaultsButtonKey,
                          onPressed: () {
                            setState(() {
                              _draft = VibeHotkeyConfig.defaults;
                              _recordingAction = null;
                              _clearErrors();
                            });
                          },
                          child: Text(
                            l10n.ccHotkeyResetDefaults,
                            style: TextStyle(
                              fontSize: 12.5,
                              color: glass.textSecondary,
                            ),
                          ),
                        ),
                        if (widget.onOpenMoreShortcuts != null)
                          TextButton(
                            key: VibeHotkeyEditorDialog.moreShortcutsButtonKey,
                            onPressed: widget.onOpenMoreShortcuts,
                            child: Text(
                              l10n.ccHotkeyMoreShortcuts,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                                color: glass.brandOrbitStart,
                              ),
                            ),
                          ),
                        const Spacer(),
                        VibeOrbitButton(
                          key: VibeHotkeyEditorDialog.saveButtonKey,
                          label: l10n.ccHotkeySaveApply,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 8,
                          ),
                          onPressed: _draft.validateStructured() == null
                              ? () => Navigator.of(context).pop(_draft)
                              : null,
                        ),
                      ],
                    ),
                  ],
                ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDualDisplaySwitchRow(VibeGlassTheme glass, VibeStrings l10n) {
    final prevRecording =
        _recordingAction == VibeHotkeyAction.switchDisplayPrev;
    final nextRecording =
        _recordingAction == VibeHotkeyAction.switchDisplayNext;
    final anyRecording = prevRecording || nextRecording;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
      decoration: BoxDecoration(
        color: glass.isDark
            ? const Color.fromRGBO(255, 255, 255, 0.04)
            : const Color.fromRGBO(15, 23, 42, 0.03),
        borderRadius: BorderRadius.circular(glass.controlRadius),
        border: Border.all(
          color: anyRecording ? glass.brandOrbitStart : glass.divider,
          width: anyRecording ? 1.3 : 1,
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l10n.ccHotkeySwitchDisplaysTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: glass.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  l10n.ccHotkeySwitchDisplaysSubtitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: glass.textMuted),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          _buildKeycapRecorderSlot(
            glass: glass,
            l10n: l10n,
            buttonKey: VibeHotkeyEditorDialog.prevDisplayRecordButtonKey,
            clearButtonKey: VibeHotkeyEditorDialog.clearPrevDisplayButtonKey,
            binding: _draft.switchDisplayPrev,
            recording: prevRecording,
            onTap: () => _toggleRecording(VibeHotkeyAction.switchDisplayPrev),
            onClear: () {
              setState(() {
                _draft = _draft.copyWith(clearSwitchDisplayPrev: true);
                if (_recordingAction == VibeHotkeyAction.switchDisplayPrev) {
                  _recordingAction = null;
                }
                _clearErrors();
              });
            },
          ),
          const SizedBox(width: 6),
          _buildKeycapRecorderSlot(
            glass: glass,
            l10n: l10n,
            buttonKey: VibeHotkeyEditorDialog.nextDisplayRecordButtonKey,
            clearButtonKey: VibeHotkeyEditorDialog.clearNextDisplayButtonKey,
            binding: _draft.switchDisplayNext,
            recording: nextRecording,
            onTap: () => _toggleRecording(VibeHotkeyAction.switchDisplayNext),
            onClear: () {
              setState(() {
                _draft = _draft.copyWith(clearSwitchDisplayNext: true);
                if (_recordingAction == VibeHotkeyAction.switchDisplayNext) {
                  _recordingAction = null;
                }
                _clearErrors();
              });
            },
          ),
        ],
      ),
    );
  }

  Widget _buildKeycapRecorderSlot({
    required VibeGlassTheme glass,
    required VibeStrings l10n,
    required Key buttonKey,
    required VibeHotkeyBinding? binding,
    required bool recording,
    required VoidCallback onTap,
    Key? clearButtonKey,
    VoidCallback? onClear,
  }) {
    final hasBinding = binding != null;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            key: buttonKey,
            onTap: onTap,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
              decoration: BoxDecoration(
                color: recording ? glass.brandSoft : glass.glassSurface,
                borderRadius: BorderRadius.circular(9),
                border: Border.all(
                  color: recording
                      ? glass.brandOrbitStart
                      : glass.glassBorderOuter,
                ),
              ),
              child: Text(
                recording
                    ? l10n.ccHotkeyRecordingPrompt
                    : (binding?.formatMacKeycaps() ?? l10n.ccHotkeyUnset),
                style: glass.monoStyle(
                  fontSize: 11.5,
                  color: recording
                      ? glass.brandOrbitStart
                      : (hasBinding ? glass.textPrimary : glass.textMuted),
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ),
        if (onClear != null && hasBinding) ...[
          const SizedBox(width: 4),
          Tooltip(
            message: l10n.ccHotkeyClearTooltip,
            child: _PanelHeaderIconButton(
              key: clearButtonKey,
              icon: Icons.close_rounded,
              onPressed: onClear,
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildPassthroughInfoBox(VibeGlassTheme glass, VibeStrings l10n) {
    final enabled = widget.passThroughEnabled;
    final accent = enabled ? glass.mint : glass.textMuted;
    final softBg = enabled
        ? glass.mintSoft
        : (glass.isDark
            ? const Color.fromRGBO(255, 255, 255, 0.04)
            : const Color.fromRGBO(15, 23, 42, 0.04));

    return Container(
      key: VibeHotkeyEditorDialog.passthroughInfoBoxKey,
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
      decoration: BoxDecoration(
        color: softBg,
        borderRadius: BorderRadius.circular(11),
        border: Border.all(
          color: enabled ? glass.mint.withAlpha(85) : glass.divider,
        ),
      ),
      child: Row(
        children: [
          Icon(
            enabled ? Icons.verified_rounded : Icons.pause_circle_outline,
            size: 16,
            color: accent,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  enabled
                      ? l10n.ccHotkeyPassthroughOn
                      : l10n.ccHotkeyPassthroughOff,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: enabled ? glass.mint : glass.textSecondary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '⌘Tab · ⌘Space · ⌘~ · ⌃← / ⌃→',
                  style: glass.monoStyle(
                    fontSize: 10.5,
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

  Widget _buildBindingRow({
    required VibeGlassTheme glass,
    required VibeStrings l10n,
    required Key buttonKey,
    required String title,
    required String subtitle,
    required VibeHotkeyBinding? binding,
    required bool recording,
    required VoidCallback onTap,
    Key? clearButtonKey,
    VoidCallback? onClear,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
      decoration: BoxDecoration(
        color: glass.isDark
            ? const Color.fromRGBO(255, 255, 255, 0.04)
            : const Color.fromRGBO(15, 23, 42, 0.03),
        borderRadius: BorderRadius.circular(glass.controlRadius),
        border: Border.all(
          color: recording ? glass.brandOrbitStart : glass.divider,
          width: recording ? 1.3 : 1,
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: glass.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: glass.textMuted),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          _buildKeycapRecorderSlot(
            glass: glass,
            l10n: l10n,
            buttonKey: buttonKey,
            clearButtonKey: clearButtonKey,
            binding: binding,
            recording: recording,
            onTap: onTap,
            onClear: onClear,
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Internal UI Building Blocks
// ---------------------------------------------------------------------------

class _SwitchRow extends StatelessWidget {
  const _SwitchRow({
    this.switchKey,
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
    this.enabled = true,
    this.activeTrackColor,
  });

  final Key? switchKey;
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final bool enabled;
  final Color? activeTrackColor;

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
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: enabled ? glass.textPrimary : glass.textMuted,
                ),
              ),
              if (subtitle.trim().isNotEmpty) ...[
                const SizedBox(height: 1.5),
                Text(
                  subtitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10.5,
                    color: glass.textSecondary,
                    height: 1.3,
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(width: 10),
        VibeGlassSwitch(
          key: switchKey,
          value: value,
          activeTrackColor: activeTrackColor,
          width: 36,
          height: 21,
          onChanged: enabled ? onChanged : null,
        ),
      ],
    );
  }
}

class _CompactActionPill extends StatelessWidget {
  const _CompactActionPill({
    super.key,
    required this.label,
    required this.tint,
    required this.softBg,
    required this.onPressed,
  });

  final String label;
  final Color tint;
  final Color softBg;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final clickable = onPressed != null;
    return MouseRegion(
      cursor: clickable ? SystemMouseCursors.click : SystemMouseCursors.basic,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: clickable ? onPressed : null,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: softBg,
            borderRadius: BorderRadius.circular(glass.pillRadius),
            border: Border.all(
              color: tint.withAlpha(clickable ? 130 : 60),
              width: 0.85,
            ),
          ),
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
              color: tint,
            ),
          ),
        ),
      ),
    );
  }
}

class _KeycapBadge extends StatelessWidget {
  const _KeycapBadge({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: glass.isDark
            ? const Color.fromRGBO(255, 255, 255, 0.08)
            : const Color.fromRGBO(15, 23, 42, 0.06),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: glass.divider, width: 0.8),
      ),
      child: Text(
        label,
        style: glass.monoStyle(
          fontSize: 10,
          color: glass.textSecondary,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _PanelHeaderIconButton extends StatelessWidget {
  const _PanelHeaderIconButton({
    super.key,
    required this.icon,
    required this.onPressed,
  });

  final IconData icon;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onPressed,
        child: Container(
          width: 24,
          height: 24,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: glass.isDark
                ? const Color.fromRGBO(255, 255, 255, 0.07)
                : const Color.fromRGBO(15, 23, 42, 0.05),
          ),
          child: Icon(
            icon,
            size: 14,
            color: glass.textSecondary,
          ),
        ),
      ),
    );
  }
}


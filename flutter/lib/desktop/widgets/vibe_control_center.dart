import 'dart:async';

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
import 'package:flutter_hbb/models/desktop_render_texture.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';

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
    this.onNativeMetalConfigChanged,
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
  final VoidCallback? onNativeMetalConfigChanged;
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
  bool _nativeMetalCanvasEnabled = true;
  String _metalScalingFilter = 'bicubic';
  int _metalCasPercent = 0;
  Timer? _casLiveThrottleTimer;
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
  void dispose() {
    _casLiveThrottleTimer?.cancel();
    _casLiveThrottleTimer = null;
    super.dispose();
  }

  static String _safeLocalOption(String key) {
    try {
      return bind.mainGetLocalOption(key: key);
    } catch (_) {
      return '';
    }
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

  Future<void> _handleSwitchToGrabInputSource() async {
    await _switchToGrabInputSource();
    if (mounted) {
      setState(_refreshInputMonitoringWarning);
    }
  }

  void _refreshSessionOptions() {
    final sessionId = widget.ffi.sessionId;
    _passThrough = VibeSystemShortcutPassthrough.load();
    _capsLockPassthrough = VibeCapsLockPassthrough.load();
    _autoMatchHiDpi = VibeAutoMatchHiDpi.load();
    _fullscreenAutoHideTopBar = VibeFullscreenAutoHideTopBarPreference.load();
    _nativeMetalCanvasEnabled = isVibeNativeMetalCanvasOptionEnabled();
    _metalScalingFilter = parseVibeMetalScalingFilter(
      _safeLocalOption(kOptionVibeMetalScalingFilter),
    );
    _metalCasPercent = (parseVibeMetalCasStrength(
              _safeLocalOption(kOptionVibeMetalCasStrength),
            ) *
            100)
        .round()
        .clamp(0, 50);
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

  void _pushMetalShaderOptionsLive() {
    final curDisplay = CurrentDisplayState.find(widget.id).value;
    if (curDisplay < 0 || curDisplay == kAllDisplayValue) {
      return;
    }
    unawaited(
      widget.ffi.textureModel.setMetalCanvasShaderOptions(
        display: curDisplay,
        filter: _metalScalingFilter,
        casStrength: _metalCasPercent / 100.0,
      ),
    );
  }

  Future<void> _handleToggleNativeMetalCanvas(bool enabled) async {
    setState(() => _nativeMetalCanvasEnabled = enabled);
    try {
      await bind.mainSetLocalOption(
        key: kOptionVibeNativeMetalCanvas,
        value: enabled ? 'Y' : 'N',
      );
      widget.ffi.textureModel.refreshNativeMetalCanvasOption();
      // Re-sync custom-fps to the remote host so 120 fps immediately falls back to 60 fps
      // when Native Metal Canvas is disabled (and restores 120 fps when re-enabled) while
      // preserving the persisted `custom-fps` preference.
      final rawCustomFps = await bind.sessionGetPeerOption(
        sessionId: widget.ffi.sessionId,
        name: kOptionCustomFps,
      );
      final parsedCustomFps = int.tryParse(rawCustomFps.trim());
      if (parsedCustomFps != null && parsedCustomFps > 60) {
        await bind.sessionSetCustomFps(
          sessionId: widget.ffi.sessionId,
          fps: parsedCustomFps,
        );
      }
      widget.onNativeMetalConfigChanged?.call();
    } catch (e) {
      debugPrint('Failed to update $kOptionVibeNativeMetalCanvas: $e');
      if (mounted) {
        setState(
          () => _nativeMetalCanvasEnabled =
              isVibeNativeMetalCanvasOptionEnabled(),
        );
      }
    }
  }

  Future<void> _handleSelectMetalScalingFilter(String filter) async {
    final normalized = parseVibeMetalScalingFilter(filter);
    if (_metalScalingFilter == normalized) return;
    setState(() => _metalScalingFilter = normalized);
    _pushMetalShaderOptionsLive();
    try {
      await bind.mainSetLocalOption(
        key: kOptionVibeMetalScalingFilter,
        value: normalized,
      );
    } catch (e) {
      debugPrint('Failed to update $kOptionVibeMetalScalingFilter: $e');
      if (mounted) {
        setState(
          () => _metalScalingFilter = parseVibeMetalScalingFilter(
            _safeLocalOption(kOptionVibeMetalScalingFilter),
          ),
        );
        _pushMetalShaderOptionsLive();
      }
    }
  }

  void _handleChangeMetalCasPercent(int percent) {
    final clamped = percent.clamp(0, 50);
    if (clamped != _metalCasPercent) {
      setState(() => _metalCasPercent = clamped);
    }
    _casLiveThrottleTimer ??= Timer(const Duration(milliseconds: 50), () {
      _casLiveThrottleTimer = null;
      if (!mounted) return;
      _pushMetalShaderOptionsLive();
    });
  }

  Future<void> _handleCommitMetalCasPercent(int percent) async {
    _casLiveThrottleTimer?.cancel();
    _casLiveThrottleTimer = null;
    final clamped = percent.clamp(0, 50);
    if (clamped != _metalCasPercent) {
      setState(() => _metalCasPercent = clamped);
    }
    _pushMetalShaderOptionsLive();
    try {
      await bind.mainSetLocalOption(
        key: kOptionVibeMetalCasStrength,
        value: '$clamped',
      );
    } catch (e) {
      debugPrint('Failed to update $kOptionVibeMetalCasStrength: $e');
      if (mounted) {
        final fallback = (parseVibeMetalCasStrength(
                  _safeLocalOption(kOptionVibeMetalCasStrength),
                ) *
                100)
            .round()
            .clamp(0, 50);
        setState(() => _metalCasPercent = fallback);
        _pushMetalShaderOptionsLive();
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
    final ffiModel = widget.ffi.ffiModel;
    final pi = ffiModel.pi;
    final sessionId = widget.ffi.sessionId;
    final privacyModeState = PrivacyModeState.find(widget.id);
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
        'Please switch to Display 1 first',
        '',
        widget.ffi.dialogManager,
      );
      return false;
    }

    final privacyModeImpls =
        pi.platformAdditions[kPlatformAdditionsSupportedPrivacyModeImpl]
            as List<dynamic>?;
    if (privacyModeImpls == null) {
      if (!checkDisplayAllowed(kPrivacyModeImplMag)) return;
      togglePrivacyModeTime = DateTime.now();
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
    unawaited(
      bind.sessionTogglePrivacyMode(
        sessionId: sessionId,
        implKey: implKey,
        on: targetOn,
      ),
    );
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
      final hasPrivacyPerm = ffiModel.permissions['privacy_mode'] != false;
      final privacyImpls =
          pi.platformAdditions[kPlatformAdditionsSupportedPrivacyModeImpl]
              as List<dynamic>?;
      final privacyAvailable = !ffiModel.viewOnly &&
          (hasPrivacyPerm || privacyActive) &&
          (privacyImpls == null || privacyImpls.isNotEmpty);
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
        double? metalPhysicalScale;
        var showNativeMetalControls = false;
        if (widget.expanded && isMacOS) {
          try {
            showNativeMetalControls =
                widget.ffi.textureModel.isGpuTextureSupported;
          } catch (_) {
            showNativeMetalControls = false;
          }
          if (activeDisplay != null) {
            try {
              final c = widget.ffi.canvasModel;
              final sizeScale = ffiModel.isPeerLinux
                  ? c.scale / activeDisplay.scale
                  : c.scale;
              final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ??
                  c.devicePixelRatio;
              final computed = sizeScale * (dpr > 0 ? dpr : 1.0);
              if (computed.isFinite && computed > 0) {
                metalPhysicalScale = computed;
              }
            } catch (_) {
              metalPhysicalScale = null;
            }
          }
        }
        return VibeControlCenterView(
          orbState: widget.orbState,
          hotkeyConfig: widget.hotkeyConfig,
          expanded: widget.expanded,
          isFullscreen: isFullscreen,
          isOriginalViewStyle: _viewStyle == kRemoteViewStyleOriginal,
          activeDisplay: activeDisplay,
          activeDisplayPhysicalHiDpi: activeDisplayPhysicalHiDpi,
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
          showNativeMetalControls: showNativeMetalControls,
          nativeMetalCanvasEnabled: _nativeMetalCanvasEnabled,
          metalScalingFilter: _metalScalingFilter,
          metalCasPercent: _metalCasPercent,
          metalPhysicalScale: metalPhysicalScale,
          onToggleNativeMetalCanvas: _handleToggleNativeMetalCanvas,
          onSelectMetalScalingFilter: _handleSelectMetalScalingFilter,
          onChangeMetalCasPercent: _handleChangeMetalCasPercent,
          onCommitMetalCasPercent: _handleCommitMetalCasPercent,
          passThroughEnabled: _passThrough,
          capsLockPassthroughEnabled: _capsLockPassthrough,
          onToggleCapsLockPassthrough: _handleToggleCapsLockPassthrough,
          inputMonitoringStatus: _inputMonitoringStatus,
          onSwitchToGrabInputSource: _handleSwitchToGrabInputSource,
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

/// Pure, testable star-core floating orb + 5-group Liquid Glass Control Center.
///
/// Performance contract:
/// - Both the collapsed star-core orb and the expanded control panel render
///   ZERO per-frame [BackdropFilter] layers so 60fps remote video and the
///   transparent native `CAMetalLayer` underlay stay smooth and readable.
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
    required this.onToggleHud,
    this.activeDisplay,
    this.activeDisplayPhysicalHiDpi,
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
    this.showNativeMetalControls = false,
    this.nativeMetalCanvasEnabled = true,
    this.metalScalingFilter = 'bicubic',
    this.metalCasPercent = 0,
    this.metalPhysicalScale,
    this.onToggleNativeMetalCanvas,
    this.onSelectMetalScalingFilter,
    this.onChangeMetalCasPercent,
    this.onCommitMetalCasPercent,
    this.capsLockPassthroughEnabled = true,
    this.onToggleCapsLockPassthrough,
    this.privacyModeAvailable = true,
    this.muteAvailable = true,
    this.lockAfterSessionEndAvailable = true,
    this.inputMonitoringRequiredWarning = false,
    this.inputMonitoringStatus,
    this.onSwitchToGrabInputSource,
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
  final bool showNativeMetalControls;
  final bool nativeMetalCanvasEnabled;
  final String metalScalingFilter;
  final int metalCasPercent;
  final double? metalPhysicalScale;
  final ValueChanged<bool>? onToggleNativeMetalCanvas;
  final ValueChanged<String>? onSelectMetalScalingFilter;
  final ValueChanged<int>? onChangeMetalCasPercent;
  final ValueChanged<int>? onCommitMetalCasPercent;
  final bool passThroughEnabled;
  final bool capsLockPassthroughEnabled;
  final ValueChanged<bool>? onToggleCapsLockPassthrough;
  final bool inputMonitoringRequiredWarning;
  final VibeInputMonitoringStatus? inputMonitoringStatus;
  final VoidCallback? onSwitchToGrabInputSource;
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
  final ValueChanged<bool> onToggleHud;
  final int activePortForwardCount;
  final Duration idleDockDuration;

  static const Key orbKey = Key('vibe_star_core_orb');
  static const Key orbPrivacyBadgeKey = Key('vibe_orb_privacy_badge');
  static const Key panelKey = Key('vibe_control_center_panel');
  static const Key scrimKey = Key('vibe_control_center_scrim');
  static const Key hideOrbButtonKey = Key('vibe_control_hide_orb');
  static const Key closePanelButtonKey = Key('vibe_control_close_panel');

  // Group 1: Window
  static const Key fullscreenButtonKey = Key('vibe_cc_window_fullscreen');
  static const Key viewStyleButtonKey = Key('vibe_cc_window_view_style');
  static const Key pipButtonKey = Key('vibe_cc_window_pip');
  static const Key fullscreenAutoHideTopBarSwitchKey =
      Key('vibe_cc_window_fullscreen_autohide_topbar');

  // Group 2: Display & HiDPI + Native Metal Canvas
  static const Key hidpiRowKey = Key('vibe_cc_hidpi_row');
  static const Key hidpiMatchButtonKey = Key('vibe_cc_hidpi_match');
  static const Key hidpiRestoreButtonKey = Key('vibe_cc_hidpi_restore');
  static const Key autoMatchHiDpiSwitchKey = Key('vibe_cc_auto_hidpi_switch');
  static const Key metalSectionKey = Key('vibe_cc_metal_section');
  static const Key nativeMetalSwitchKey = Key('vibe_cc_native_metal_switch');
  static const Key metalOneToOneHintKey = Key('vibe_cc_metal_one_to_one_hint');
  static const Key metalFilterBicubicKey = Key('vibe_cc_metal_filter_bicubic');
  static const Key metalFilterBilinearKey =
      Key('vibe_cc_metal_filter_bilinear');
  static const Key metalCasSliderKey = Key('vibe_cc_metal_cas_slider');
  static const Key metalCasValueKey = Key('vibe_cc_metal_cas_value');

  // Group 3: Peripherals & Shortcuts
  static const Key passThroughSwitchKey = Key('vibe_cc_passthrough_switch');
  static const Key capsLockSwitchKey = Key('vibe_cc_capslock_switch');
  static const Key inputMonitoringHintKey = Key('vibe_cc_input_monitoring_hint');
  static const Key flutterInputSourceHintKey =
      Key('vibe_cc_flutter_input_source_hint');
  static const Key switchGrabInputSourceButtonKey =
      Key('vibe_cc_switch_grab_source_button');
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
  static const Key hudSwitchKey = Key('vibe_cc_dev_hud_switch');

  @override
  State<VibeControlCenterView> createState() => _VibeControlCenterViewState();
}

class _VibeControlCenterViewState extends State<VibeControlCenterView> {
  Timer? _idleTimer;
  bool _idleDocked = false;
  bool _orbHovered = false;
  Offset? _dragPosition;
  double _dragDistance = 0.0;

  @override
  void initState() {
    super.initState();
    _scheduleIdleDock();
  }

  @override
  void didUpdateWidget(covariant VibeControlCenterView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.expanded) {
      _cancelIdleDock(undock: true);
    } else if (oldWidget.expanded && !widget.expanded) {
      _scheduleIdleDock();
    }
    if (oldWidget.orbState.hidden && !widget.orbState.hidden) {
      _cancelIdleDock(undock: true);
      _scheduleIdleDock();
    }
  }

  @override
  void dispose() {
    _idleTimer?.cancel();
    _idleTimer = null;
    super.dispose();
  }

  void _cancelIdleDock({bool undock = false}) {
    _idleTimer?.cancel();
    _idleTimer = null;
    if (undock && _idleDocked && mounted) {
      setState(() => _idleDocked = false);
    }
  }

  void _scheduleIdleDock() {
    _idleTimer?.cancel();
    if (widget.expanded || _orbHovered || _dragPosition != null) return;
    _idleTimer = Timer(widget.idleDockDuration, () {
      if (!mounted) return;
      if (widget.expanded || _orbHovered || _dragPosition != null) return;
      setState(() => _idleDocked = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final showOrb = !widget.orbState.hidden || widget.expanded;

    if (!showOrb && !widget.expanded) {
      return const SizedBox.shrink();
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final viewport = Size(
          constraints.maxWidth.isFinite ? constraints.maxWidth : 1280.0,
          constraints.maxHeight.isFinite ? constraints.maxHeight : 720.0,
        );
        final isDocked =
            _idleDocked && !widget.expanded && !_orbHovered && _dragPosition == null;
        final orbPos = _dragPosition ??
            widget.orbState.resolvePosition(viewport, dockedIdle: isDocked);
        final placement = VibeOrbState.computePanelPlacement(
          orb: widget.orbState,
          viewport: viewport,
        );

        return Stack(
          clipBehavior: Clip.none,
          children: [
            if (widget.expanded)
              Positioned.fill(
                child: GestureDetector(
                  key: VibeControlCenterView.scrimKey,
                  behavior: HitTestBehavior.translucent,
                  onTap: () => widget.onExpandedChanged(false),
                  child: const SizedBox.expand(),
                ),
              ),
            if (widget.expanded)
              Positioned(
                left: placement.left,
                top: placement.top,
                width: placement.width,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: placement.maxHeight),
                  child: _buildPanel(context, glass),
                ),
              ),
            if (showOrb)
              AnimatedPositioned(
                duration: _dragPosition != null
                    ? Duration.zero
                    : const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                left: orbPos.dx,
                top: orbPos.dy,
                child: _buildStarCoreOrb(glass, viewport, isDocked),
              ),
          ],
        );
      },
    );
  }

  Widget _buildStarCoreOrb(
    VibeGlassTheme glass,
    Size viewport,
    bool isDocked,
  ) {
    final l10n = context.vibeL10n;
    final orbTooltip = widget.expanded
        ? l10n.ccCollapseTooltip
        : l10n.ccOrbTooltip(widget.hotkeyConfig.toggleOrb.formatMacKeycaps());

    return Tooltip(
      message: orbTooltip,
      waitDuration: const Duration(milliseconds: 500),
      child: MouseRegion(
        cursor: _dragPosition != null
            ? SystemMouseCursors.grabbing
            : SystemMouseCursors.click,
        onEnter: (_) {
          setState(() {
            _orbHovered = true;
            _idleDocked = false;
          });
          _cancelIdleDock();
        },
        onExit: (_) {
          setState(() => _orbHovered = false);
          _scheduleIdleDock();
        },
        child: GestureDetector(
          key: VibeControlCenterView.orbKey,
          behavior: HitTestBehavior.opaque,
          onTap: () {
            if (_dragDistance > 6.0) return;
            _cancelIdleDock(undock: true);
            widget.onExpandedChanged(!widget.expanded);
          },
          onPanStart: (_) {
            _cancelIdleDock(undock: true);
            final startPos =
                widget.orbState.resolvePosition(viewport, dockedIdle: false);
            setState(() {
              _dragDistance = 0.0;
              _dragPosition = startPos;
            });
          },
          onPanUpdate: (details) {
            final current = _dragPosition ??
                widget.orbState.resolvePosition(viewport, dockedIdle: false);
            final next = VibeOrbState.clampDragPosition(
              current + details.delta,
              viewport,
            );
            setState(() {
              _dragDistance += details.delta.distance;
              _dragPosition = next;
            });
          },
          onPanEnd: (_) {
            final finalPos = _dragPosition;
            final moved = _dragDistance;
            setState(() {
              _dragPosition = null;
              _dragDistance = 0.0;
            });
            if (finalPos != null && moved > 6.0) {
              final snapped = VibeOrbState.snapFromDragOffset(
                finalPos,
                viewport,
                hidden: widget.orbState.hidden,
              );
              widget.onOrbStateChanged(snapped);
              _scheduleIdleDock();
            } else {
              // Desktop mouse pan slop is ~1px, so a slightly jittery click can
              // win the pan arena instead of firing `onTap`. Treat micro-pan as tap.
              _cancelIdleDock(undock: true);
              widget.onExpandedChanged(!widget.expanded);
            }
          },
          onPanCancel: () {
            setState(() {
              _dragPosition = null;
              _dragDistance = 0.0;
            });
            _scheduleIdleDock();
          },
          child: AnimatedOpacity(
            duration: const Duration(milliseconds: 220),
            opacity: isDocked ? 0.52 : 1.0,
            child: _VibeStarCoreOrbGraphic(
              expanded: widget.expanded,
              hovered: _orbHovered,
              privacyActive: widget.privacyModeEnabled,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPanel(BuildContext context, VibeGlassTheme glass) {
    final l10n = context.vibeL10n;
    final radius = glass.panelRadius;
    final panelFill = glass.isDark
        ? const Color.fromRGBO(20, 27, 45, 0.95)
        : const Color.fromRGBO(255, 255, 255, 0.96);
    return RepaintBoundary(
      child: Container(
        key: VibeControlCenterView.panelKey,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(radius),
          border: Border.all(color: glass.glassBorderOuter, width: 1),
          boxShadow: [
            BoxShadow(
              color: glass.glassShadow,
              blurRadius: 24,
              offset: const Offset(0, 10),
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(radius - 0.5),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: panelFill,
              borderRadius: BorderRadius.circular(radius - 0.5),
              border: Border.all(color: glass.glassBorderInner, width: 1),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
              child: Material(
                type: MaterialType.transparency,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildPanelHeader(glass, l10n),
                    const SizedBox(height: 10),
                    Flexible(
                      child: SingleChildScrollView(
                        physics: const ClampingScrollPhysics(),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _buildWindowGroup(glass, l10n),
                            const SizedBox(height: 12),
                            _buildDisplayQualityGroup(context, glass, l10n),
                            const SizedBox(height: 12),
                            _buildPeripheralsGroup(glass, l10n),
                            const SizedBox(height: 12),
                            _buildSecurityShieldGroup(glass, l10n),
                            const SizedBox(height: 12),
                            _buildDevToolsGroup(glass, l10n),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPanelHeader(VibeGlassTheme glass, VibeStrings l10n) {
    final keycaps = widget.hotkeyConfig.toggleOrb.formatMacKeycaps();
    return Row(
      children: [
        Container(
          width: 24,
          height: 24,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: glass.orbitGradient,
          ),
          child: const Icon(
            Icons.blur_circular_rounded,
            size: 14,
            color: Colors.white,
          ),
        ),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            l10n.ccTitle,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: glass.textPrimary,
            ),
          ),
        ),
        const SizedBox(width: 8),
        _KeycapBadge(label: keycaps),
        const Spacer(),
        Tooltip(
          message: l10n.ccHideOrbTooltip(keycaps),
          child: _PanelHeaderIconButton(
            key: VibeControlCenterView.hideOrbButtonKey,
            icon: Icons.visibility_off_outlined,
            onPressed: () {
              widget.onExpandedChanged(false);
              widget.onOrbStateChanged(widget.orbState.copyWith(hidden: true));
            },
          ),
        ),
        const SizedBox(width: 4),
        Tooltip(
          message: l10n.ccCollapseTooltip,
          child: _PanelHeaderIconButton(
            key: VibeControlCenterView.closePanelButtonKey,
            icon: Icons.close_rounded,
            onPressed: () => widget.onExpandedChanged(false),
          ),
        ),
      ],
    );
  }

  // Group 1: Window
  Widget _buildWindowGroup(VibeGlassTheme glass, VibeStrings l10n) {
    return _SectionContainer(
      title: l10n.ccGroupWindow,
      icon: Icons.web_asset_rounded,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: _ModePillButton(
                  key: VibeControlCenterView.fullscreenButtonKey,
                  icon: widget.isFullscreen
                      ? Icons.fullscreen_exit_rounded
                      : Icons.fullscreen_rounded,
                  label: widget.isFullscreen
                      ? l10n.ccExitFullscreen
                      : l10n.ccFullscreen,
                  selected: widget.isFullscreen,
                  onPressed: widget.onToggleFullscreen,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: _ModePillButton(
                  key: VibeControlCenterView.viewStyleButtonKey,
                  icon: widget.isOriginalViewStyle
                      ? Icons.crop_original_rounded
                      : Icons.fit_screen_rounded,
                  label: widget.isOriginalViewStyle
                      ? l10n.ccViewOriginal
                      : l10n.ccViewFit,
                  selected: !widget.isOriginalViewStyle,
                  onPressed: widget.onToggleViewStyle,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: _ModePillButton(
                  key: VibeControlCenterView.pipButtonKey,
                  icon: Icons.picture_in_picture_alt_rounded,
                  label: l10n.ccMiniWindow,
                  subLabel: widget.hotkeyConfig.togglePip.formatMacKeycaps(),
                  selected: false,
                  accentHighlight: true,
                  onPressed: widget.onEnterPip,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: glass.isDark
                  ? const Color.fromRGBO(255, 255, 255, 0.04)
                  : const Color.fromRGBO(15, 23, 42, 0.03),
              borderRadius: BorderRadius.circular(glass.controlRadius),
              border: Border.all(color: glass.divider, width: 1),
            ),
            child: _SwitchRow(
              switchKey: VibeControlCenterView.fullscreenAutoHideTopBarSwitchKey,
              title: l10n.ccFullscreenAutoHideTopBarTitle,
              subtitle: l10n.ccFullscreenAutoHideTopBarSubtitle,
              value: widget.fullscreenAutoHideTopBarEnabled,
              activeColor: glass.brandOrbitStart,
              onChanged: widget.onToggleFullscreenAutoHideTopBar ?? (_) {},
            ),
          ),
        ],
      ),
    );
  }

  // Group 2: Display & Bitrate + HiDPI
  Widget _buildDisplayQualityGroup(
    BuildContext context,
    VibeGlassTheme glass,
    VibeStrings l10n,
  ) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        widget.qualityPanelBuilder(context),
        if (widget.activeDisplay != null) ...[
          const SizedBox(height: 8),
          _buildHiDpiRow(glass, l10n, widget.activeDisplay!),
        ],
        const SizedBox(height: 6),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: glass.isDark
                ? const Color.fromRGBO(255, 255, 255, 0.04)
                : const Color.fromRGBO(15, 23, 42, 0.03),
            borderRadius: BorderRadius.circular(glass.controlRadius),
            border: Border.all(color: glass.divider, width: 1),
          ),
          child: _SwitchRow(
            switchKey: VibeControlCenterView.autoMatchHiDpiSwitchKey,
            title: l10n.ccAutoHiDpiTitle,
            subtitle: l10n.ccAutoHiDpiSubtitle,
            value: widget.autoMatchHiDpiEnabled,
            activeColor: glass.brandOrbitStart,
            onChanged: widget.onToggleAutoMatchHiDpi ?? (_) {},
          ),
        ),
        if (widget.showNativeMetalControls) ...[
          const SizedBox(height: 6),
          _buildNativeMetalSection(glass, l10n),
        ],
      ],
    );
  }

  Widget _buildNativeMetalSection(VibeGlassTheme glass, VibeStrings l10n) {
    final enabled = widget.nativeMetalCanvasEnabled;
    final isOneToOne = isVibePhysicalOneToOneScale(widget.metalPhysicalScale);
    final normalizedFilter = parseVibeMetalScalingFilter(
      widget.metalScalingFilter,
    );
    final casPct = widget.metalCasPercent.clamp(0, 50);
    final tuningEnabled = enabled && !isOneToOne;

    Widget buildFilterPill({
      required Key key,
      required String value,
      required String label,
    }) {
      final selected = normalizedFilter == value;
      final bg = selected ? glass.brandSoft : Colors.transparent;
      final fg = selected ? glass.brandOrbitStart : glass.textSecondary;
      final border = selected
          ? glass.brandOrbitStart.withAlpha(glass.isDark ? 140 : 115)
          : glass.divider;
      return Expanded(
        child: InkWell(
          key: key,
          borderRadius: BorderRadius.circular(glass.pillRadius),
          onTap: tuningEnabled
              ? () => widget.onSelectMetalScalingFilter?.call(value)
              : null,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(glass.pillRadius),
              border: Border.all(color: border, width: selected ? 1.1 : 0.9),
            ),
            child: Center(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: fg,
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      key: VibeControlCenterView.metalSectionKey,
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
          _SwitchRow(
            switchKey: VibeControlCenterView.nativeMetalSwitchKey,
            title: l10n.ccNativeMetalTitle,
            subtitle: enabled
                ? l10n.ccNativeMetalSubtitleOn
                : l10n.ccNativeMetalSubtitleOff,
            value: enabled,
            activeColor: glass.mint,
            onChanged: widget.onToggleNativeMetalCanvas ?? (_) {},
          ),
          if (enabled) ...[
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Divider(height: 1, thickness: 1, color: glass.divider),
            ),
            if (isOneToOne) ...[
              Container(
                key: VibeControlCenterView.metalOneToOneHintKey,
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                decoration: BoxDecoration(
                  color: glass.mintSoft,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: glass.mint.withAlpha(glass.isDark ? 115 : 90),
                    width: 0.85,
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.check_circle_outline_rounded,
                      size: 13,
                      color: glass.mint,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        l10n.ccNativeMetalOneToOneHint,
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: glass.mint,
                          height: 1.25,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 7),
            ],
            Opacity(
              opacity: tuningEnabled ? 1.0 : 0.48,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          l10n.ccNativeMetalFilterTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: glass.textPrimary,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 5),
                  Row(
                    children: [
                      buildFilterPill(
                        key: VibeControlCenterView.metalFilterBicubicKey,
                        value: 'bicubic',
                        label: l10n.ccNativeMetalFilterBicubic,
                      ),
                      const SizedBox(width: 6),
                      buildFilterPill(
                        key: VibeControlCenterView.metalFilterBilinearKey,
                        value: 'bilinear',
                        label: l10n.ccNativeMetalFilterBilinear,
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          l10n.ccNativeMetalCasTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: glass.textPrimary,
                          ),
                        ),
                      ),
                      Container(
                        key: VibeControlCenterView.metalCasValueKey,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 1.5,
                        ),
                        decoration: BoxDecoration(
                          color: casPct > 0 ? glass.brandSoft : glass.divider,
                          borderRadius: BorderRadius.circular(glass.pillRadius),
                        ),
                        child: Text(
                          '$casPct%',
                          style: glass.monoStyle(
                            fontSize: 10,
                            color: casPct > 0
                                ? glass.brandOrbitStart
                                : glass.textSecondary,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                  SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      trackHeight: 3,
                      thumbShape: const RoundSliderThumbShape(
                        enabledThumbRadius: 6,
                      ),
                      overlayShape: const RoundSliderOverlayShape(
                        overlayRadius: 12,
                      ),
                      activeTrackColor: glass.brandOrbitStart,
                      inactiveTrackColor: glass.divider,
                      thumbColor: glass.brandOrbitStart,
                    ),
                    child: Slider(
                      key: VibeControlCenterView.metalCasSliderKey,
                      value: casPct.toDouble(),
                      min: 0,
                      max: 50,
                      divisions: 50,
                      onChanged: tuningEnabled
                          ? (v) => widget.onChangeMetalCasPercent?.call(
                                v.round().clamp(0, 50),
                              )
                          : null,
                      onChangeEnd: tuningEnabled
                          ? (v) => widget.onCommitMetalCasPercent?.call(
                                v.round().clamp(0, 50),
                              )
                          : null,
                    ),
                  ),
                  Text(
                    l10n.ccNativeMetalCasHint,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10,
                      color: glass.textMuted,
                      height: 1.25,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildHiDpiRow(
    VibeGlassTheme glass,
    VibeStrings l10n,
    Display activeDisplay,
  ) {
    final logical = logicalResolutionOfDisplay(activeDisplay);
    final resLabel = formatResolutionLabel(logical.width, logical.height);
    final isHiDpi =
        widget.activeDisplayPhysicalHiDpi ?? isDisplayHiDpi(activeDisplay);
    final bestFit = pickBestFitResolution(
      widget.localLogicalResolution,
      widget.resolutions,
      isVirtualDisplay: widget.isVirtualDisplayResolution,
    );
    final alreadyMatched = isCurrentResolutionMatched(
      currentDisplay: activeDisplay,
      targetResolution: bestFit,
      isPhysicalHiDpi: widget.activeDisplayPhysicalHiDpi,
    );
    final canRestoreOriginal = widget.canChangeResolution &&
        widget.isOriginalResolutionSet &&
        !widget.isOriginalResolution &&
        activeDisplay.originalWidth > 0 &&
        activeDisplay.originalHeight > 0;
    final canMatchNow = widget.canChangeResolution &&
        bestFit != null &&
        !alreadyMatched &&
        widget.onChangeResolution != null;

    return Container(
      key: VibeControlCenterView.hidpiRowKey,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: glass.isDark
            ? const Color.fromRGBO(255, 255, 255, 0.04)
            : const Color.fromRGBO(15, 23, 42, 0.03),
        borderRadius: BorderRadius.circular(glass.controlRadius),
        border: Border.all(color: glass.divider, width: 1),
      ),
      child: Row(
        children: [
          Icon(
            Icons.display_settings_rounded,
            size: 15,
            color: isHiDpi ? glass.mint : glass.amber,
          ),
          const SizedBox(width: 7),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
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
                    const SizedBox(width: 5),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: isHiDpi ? glass.mintSoft : glass.amberSoft,
                        borderRadius: BorderRadius.circular(glass.pillRadius),
                      ),
                      child: Text(
                        isHiDpi ? 'HiDPI' : '1x',
                        style: glass.monoStyle(
                          fontSize: 9.5,
                          color: isHiDpi ? glass.mint : glass.amber,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
                if (resLabel.isNotEmpty)
                  Text(
                    l10n.ccHiDpiCurrent(resLabel),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: glass.monoStyle(
                      fontSize: 10.5,
                      color: glass.textMuted,
                    ),
                  ),
              ],
            ),
          ),
          if (canRestoreOriginal && widget.onChangeResolution != null) ...[
            _CompactActionPill(
              key: VibeControlCenterView.hidpiRestoreButtonKey,
              label: l10n.ccHiDpiRestore,
              tint: glass.amber,
              softBg: glass.amberSoft,
              onPressed: () => widget.onChangeResolution!(
                activeDisplay.originalWidth,
                activeDisplay.originalHeight,
              ),
            ),
            const SizedBox(width: 5),
          ],
          _CompactActionPill(
            key: VibeControlCenterView.hidpiMatchButtonKey,
            label: alreadyMatched ? l10n.ccHiDpiMatched : l10n.ccHiDpiMatch,
            tint: alreadyMatched ? glass.mint : glass.brandOrbitStart,
            softBg: alreadyMatched ? glass.mintSoft : glass.brandSoft,
            enabled: canMatchNow,
            onPressed: canMatchNow
                ? () => widget.onChangeResolution!(bestFit.width, bestFit.height)
                : null,
          ),
        ],
      ),
    );
  }

  // Group 3: Peripherals & Shortcuts
  Widget _buildPeripheralsGroup(VibeGlassTheme glass, VibeStrings l10n) {
    final hotkeySummary =
        '${widget.hotkeyConfig.toggleOrb.formatMacKeycaps(separator: '')} · ${widget.hotkeyConfig.togglePip.formatMacKeycaps(separator: '')}';
    final fileCopyPasteEnabledInteractive = widget.clipboardSyncAvailable &&
        widget.clipboardSyncEnabled &&
        widget.fileCopyPasteInteractive;
    final effectiveInputMonitoringStatus = widget.inputMonitoringStatus ??
        (widget.inputMonitoringRequiredWarning
            ? VibeInputMonitoringStatus.missingPermission
            : VibeInputMonitoringStatus.ready);

    return _SectionContainer(
      title: l10n.ccGroupPeripherals,
      icon: Icons.keyboard_command_key_rounded,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _SwitchRow(
            switchKey: VibeControlCenterView.passThroughSwitchKey,
            title: l10n.ccPassthroughTitle,
            badgeText: 'Cmd+Tab / Ctrl+←→',
            subtitleWidget: Row(
              children: [
                Flexible(
                  child: Text(
                    l10n.ccEscapeHotkeyLabel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 10.5, color: glass.textMuted),
                  ),
                ),
                const SizedBox(width: 5),
                _KeycapBadge(
                  label: widget.hotkeyConfig.escapeGrab.formatMacKeycaps(),
                ),
              ],
            ),
            value: widget.passThroughEnabled,
            activeColor: glass.brandOrbitStart,
            onChanged: widget.onTogglePassThrough,
          ),
          if (widget.passThroughEnabled &&
              effectiveInputMonitoringStatus ==
                  VibeInputMonitoringStatus.missingPermission) ...[
            const SizedBox(height: 6),
            Container(
              key: VibeControlCenterView.inputMonitoringHintKey,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
              decoration: BoxDecoration(
                color: glass.amberSoft,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: glass.amber.withAlpha(115),
                  width: 0.8,
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: Icon(
                      Icons.warning_amber_rounded,
                      size: 13.5,
                      color: glass.amber,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      l10n.ccInputMonitoringHint,
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                        color: glass.amber,
                        height: 1.3,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (widget.passThroughEnabled &&
              effectiveInputMonitoringStatus ==
                  VibeInputMonitoringStatus.flutterInputSource) ...[
            const SizedBox(height: 6),
            Container(
              key: VibeControlCenterView.flutterInputSourceHintKey,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
              decoration: BoxDecoration(
                color: glass.amberSoft,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: glass.amber.withAlpha(115),
                  width: 0.8,
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Icon(
                    Icons.sync_problem_rounded,
                    size: 13.5,
                    color: glass.amber,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      l10n.ccFlutterInputSourceHint,
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                        color: glass.amber,
                        height: 1.3,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  _CompactActionPill(
                    key: VibeControlCenterView.switchGrabInputSourceButtonKey,
                    label: l10n.ccSwitchNow,
                    tint: glass.brandOrbitStart,
                    softBg: glass.brandSoft,
                    onPressed: widget.onSwitchToGrabInputSource,
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 6),
          _SwitchRow(
            switchKey: VibeControlCenterView.capsLockSwitchKey,
            title: l10n.ccCapsLockPassthroughTitle,
            subtitle: l10n.ccCapsLockPassthroughSubtitle,
            value: widget.capsLockPassthroughEnabled,
            activeColor: glass.brandOrbitStart,
            onChanged: widget.onToggleCapsLockPassthrough ?? (_) {},
          ),
          const SizedBox(height: 6),
          _SwitchRow(
            switchKey: VibeControlCenterView.clipboardSwitchKey,
            title: l10n.ccClipboardTitle,
            subtitle: l10n.ccClipboardSubtitle,
            value: widget.clipboardSyncEnabled,
            enabled: widget.clipboardSyncAvailable,
            activeColor: glass.mint,
            onChanged: widget.onToggleClipboardSync ?? (_) {},
          ),
          if (widget.fileCopyPasteAvailable) ...[
            const SizedBox(height: 4),
            _SwitchRow(
              switchKey: VibeControlCenterView.fileClipboardSwitchKey,
              title: l10n.ccFileCopyPasteTitle,
              subtitle: l10n.ccFileCopyPasteSubtitle,
              value: widget.fileCopyPasteEnabled,
              enabled: fileCopyPasteEnabledInteractive,
              activeColor: glass.brandOrbitStart,
              onChanged: widget.onToggleFileCopyPaste ?? (_) {},
            ),
          ],
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Divider(height: 1, thickness: 1, color: glass.divider),
          ),
          InkWell(
            key: VibeControlCenterView.customHotkeysButtonKey,
            borderRadius: BorderRadius.circular(10),
            onTap: widget.onOpenHotkeyEditor,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
              child: Row(
                children: [
                  Icon(
                    Icons.tune_rounded,
                    size: 14,
                    color: glass.textSecondary,
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      l10n.ccCustomHotkeys,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color: glass.textPrimary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  _KeycapBadge(label: hotkeySummary),
                  const SizedBox(width: 4),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 16,
                    color: glass.textMuted,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // Group 4: Workstation Security Shield
  Widget _buildSecurityShieldGroup(VibeGlassTheme glass, VibeStrings l10n) {
    return _SectionContainer(
      title: l10n.ccGroupSecurity,
      icon: Icons.shield_rounded,
      iconColor: widget.privacyModeEnabled ? glass.coral : null,
      trailing: widget.privacyModeEnabled
          ? Container(
              key: VibeControlCenterView.privacyShieldBannerKey,
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: glass.coralSoft,
                borderRadius: BorderRadius.circular(glass.pillRadius),
                border: Border.all(
                  color: glass.coral.withAlpha(110),
                  width: 0.8,
                ),
              ),
              child: Text(
                l10n.ccPrivacyActiveBadge,
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  color: glass.coral,
                ),
              ),
            )
          : null,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _SwitchRow(
            switchKey: VibeControlCenterView.privacySwitchKey,
            title: l10n.ccPrivacyTitle,
            subtitle: widget.privacyModeAvailable
                ? l10n.ccPrivacySubtitleAvailable
                : l10n.ccPrivacySubtitleUnavailable,
            value: widget.privacyModeEnabled,
            enabled: widget.privacyModeAvailable,
            activeColor: glass.coral,
            onChanged: widget.onTogglePrivacyMode,
          ),
          const SizedBox(height: 4),
          _SwitchRow(
            switchKey: VibeControlCenterView.muteSwitchKey,
            title: l10n.ccMuteRemoteTitle,
            subtitle: widget.muteEnabled
                ? l10n.ccMuteRemoteOn
                : l10n.ccMuteRemoteOff,
            value: widget.muteEnabled,
            enabled: widget.muteAvailable,
            activeColor: glass.brandOrbitStart,
            onChanged: widget.onToggleMute,
          ),
          const SizedBox(height: 4),
          _SwitchRow(
            switchKey: VibeControlCenterView.lockAfterEndSwitchKey,
            title: l10n.ccLockAfterEndTitle,
            subtitle: l10n.ccLockAfterEndSubtitle,
            value: widget.lockAfterSessionEndEnabled,
            enabled: widget.lockAfterSessionEndAvailable,
            activeColor: glass.mint,
            onChanged: widget.onToggleLockAfterSessionEnd,
          ),
        ],
      ),
    );
  }

  // Group 5: Dev Quick Tools
  Widget _buildDevToolsGroup(VibeGlassTheme glass, VibeStrings l10n) {
    final portLabel = widget.activePortForwardCount > 0
        ? l10n.ccPortForwardCount(widget.activePortForwardCount)
        : l10n.ccPortForward;
    return _SectionContainer(
      title: l10n.ccGroupDevTools,
      icon: Icons.terminal_rounded,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: _DevToolPill(
                  key: VibeControlCenterView.portForwardButtonKey,
                  icon: Icons.swap_horiz_rounded,
                  label: portLabel,
                  highlighted: widget.activePortForwardCount > 0,
                  onPressed: widget.onOpenPortForward,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: _DevToolPill(
                  key: VibeControlCenterView.fileTransferButtonKey,
                  icon: Icons.folder_copy_outlined,
                  label: l10n.ccFileTransfer,
                  onPressed: widget.onOpenFileTransfer,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: _DevToolPill(
                  key: VibeControlCenterView.terminalButtonKey,
                  icon: Icons.code_rounded,
                  label: l10n.ccTerminal,
                  onPressed: widget.onOpenTerminal,
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Divider(height: 1, thickness: 1, color: glass.divider),
          ),
          _SwitchRow(
            switchKey: VibeControlCenterView.hudSwitchKey,
            title: l10n.qualityNetworkHud,
            subtitle: l10n.ccHudSubtitle,
            value: widget.hudEnabled,
            activeColor: glass.mint,
            onChanged: widget.onToggleHud,
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Star-Core Floating Orb Graphic (Zero BackdropFilter)
// ---------------------------------------------------------------------------

class _VibeStarCoreOrbGraphic extends StatelessWidget {
  const _VibeStarCoreOrbGraphic({
    required this.expanded,
    required this.hovered,
    required this.privacyActive,
  });

  final bool expanded;
  final bool hovered;
  final bool privacyActive;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final ringColor = privacyActive
        ? glass.coral
        : (expanded ? glass.brandOrbitEnd : glass.brandOrbitStart);

    return SizedBox(
      width: kVibeOrbSize,
      height: kVibeOrbSize,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            width: kVibeOrbSize,
            height: kVibeOrbSize,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: LinearGradient(
                colors: privacyActive
                    ? [glass.coral, glass.brandOrbitStart]
                    : [glass.brandOrbitStart, glass.brandOrbitEnd],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              border: Border.all(
                color: Colors.white.withAlpha(hovered || expanded ? 220 : 150),
                width: 1.5,
              ),
              boxShadow: [
                BoxShadow(
                  color: ringColor.withAlpha(hovered || expanded ? 140 : 95),
                  blurRadius: hovered || expanded ? 18 : 12,
                  spreadRadius: privacyActive ? 1.5 : 0.5,
                  offset: const Offset(0, 4),
                ),
              ],
            ),
            child: Center(
              child: Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: glass.isDark
                      ? const Color.fromRGBO(14, 19, 32, 0.72)
                      : const Color.fromRGBO(15, 23, 42, 0.24),
                  border: Border.all(
                    color: Colors.white.withAlpha(110),
                    width: 0.9,
                  ),
                ),
                child: Icon(
                  expanded
                      ? Icons.close_rounded
                      : Icons.blur_circular_rounded,
                  size: 18,
                  color: Colors.white,
                ),
              ),
            ),
          ),
          if (privacyActive)
            Positioned(
              right: -2,
              top: -2,
              child: Container(
                key: VibeControlCenterView.orbPrivacyBadgeKey,
                width: 16,
                height: 16,
                decoration: BoxDecoration(
                  color: glass.coral,
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white, width: 1.4),
                ),
                child: const Icon(
                  Icons.shield_rounded,
                  size: 9.5,
                  color: Colors.white,
                ),
              ),
            ),
        ],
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
            child: VibeGlassCard(
              key: VibeHotkeyEditorDialog.dialogKey,
              elevated: true,
              borderRadius: glass.panelRadius,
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

class _SectionContainer extends StatelessWidget {
  const _SectionContainer({
    required this.title,
    required this.icon,
    required this.child,
    this.iconColor,
    this.trailing,
  });

  final String title;
  final IconData icon;
  final Color? iconColor;
  final Widget? trailing;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: glass.glassSurface,
        borderRadius: BorderRadius.circular(glass.controlRadius + 4),
        border: Border.all(color: glass.glassBorderOuter, width: 1),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                icon,
                size: 14.5,
                color: iconColor ?? glass.brandOrbitStart,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: glass.textPrimary,
                  ),
                ),
              ),
              if (trailing != null) ...[
                const SizedBox(width: 6),
                trailing!,
              ],
            ],
          ),
          const SizedBox(height: 8),
          child,
        ],
      ),
    );
  }
}

class _ModePillButton extends StatefulWidget {
  const _ModePillButton({
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onPressed,
    this.subLabel,
    this.accentHighlight = false,
  });

  final IconData icon;
  final String label;
  final String? subLabel;
  final bool selected;
  final bool accentHighlight;
  final VoidCallback onPressed;

  @override
  State<_ModePillButton> createState() => _ModePillButtonState();
}

class _ModePillButtonState extends State<_ModePillButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final bg = widget.selected
        ? glass.brandSoft
        : (_hovered
            ? (glass.isDark
                ? const Color.fromRGBO(255, 255, 255, 0.09)
                : const Color.fromRGBO(255, 255, 255, 0.85))
            : (glass.isDark
                ? const Color.fromRGBO(255, 255, 255, 0.04)
                : const Color.fromRGBO(255, 255, 255, 0.58)));
    final borderColor = widget.selected
        ? glass.brandOrbitStart
        : (widget.accentHighlight && _hovered
            ? glass.brandOrbitStart.withAlpha(150)
            : glass.divider);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onPressed,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(glass.controlRadius - 1),
            border: Border.all(
              color: borderColor,
              width: widget.selected ? 1.2 : 1,
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                widget.icon,
                size: 16,
                color: widget.selected || widget.accentHighlight
                    ? glass.brandOrbitStart
                    : glass.textSecondary,
              ),
              const SizedBox(height: 4),
              Text(
                widget.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight:
                      widget.selected ? FontWeight.w700 : FontWeight.w500,
                  color: glass.textPrimary,
                ),
              ),
              if (widget.subLabel != null && widget.subLabel!.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  widget.subLabel!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: glass.monoStyle(
                    fontSize: 9.5,
                    color: glass.textMuted,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _DevToolPill extends StatefulWidget {
  const _DevToolPill({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.highlighted = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;
  final bool highlighted;

  @override
  State<_DevToolPill> createState() => _DevToolPillState();
}

class _DevToolPillState extends State<_DevToolPill> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final bg = _hovered
        ? glass.brandSoft
        : (widget.highlighted
            ? glass.mintSoft
            : (glass.isDark
                ? const Color.fromRGBO(255, 255, 255, 0.04)
                : const Color.fromRGBO(255, 255, 255, 0.62)));

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onPressed,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(glass.controlRadius - 1),
            border: Border.all(
              color: _hovered
                  ? glass.brandOrbitStart.withAlpha(140)
                  : (widget.highlighted
                      ? glass.mint.withAlpha(110)
                      : glass.divider),
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                widget.icon,
                size: 15.5,
                color: _hovered
                    ? glass.brandOrbitStart
                    : (widget.highlighted ? glass.mint : glass.textSecondary),
              ),
              const SizedBox(height: 4),
              Text(
                widget.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: widget.highlighted && !_hovered
                      ? glass.mint
                      : glass.textPrimary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SwitchRow extends StatelessWidget {
  const _SwitchRow({
    required this.switchKey,
    required this.title,
    required this.value,
    required this.activeColor,
    required this.onChanged,
    this.subtitle,
    this.subtitleWidget,
    this.badgeText,
    this.enabled = true,
  });

  final Key switchKey;
  final String title;
  final String? subtitle;
  final Widget? subtitleWidget;
  final String? badgeText;
  final bool value;
  final bool enabled;
  final Color activeColor;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    return Opacity(
      opacity: enabled ? 1.0 : 0.48,
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 2,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color: glass.textPrimary,
                      ),
                    ),
                    if (badgeText != null)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          color: glass.mintSoft,
                          borderRadius: BorderRadius.circular(glass.pillRadius),
                        ),
                        child: Text(
                          badgeText!,
                          style: glass.monoStyle(
                            fontSize: 9.5,
                            color: glass.mint,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                  ],
                ),
                if (subtitleWidget != null) ...[
                  const SizedBox(height: 2),
                  subtitleWidget!,
                ] else if (subtitle != null) ...[
                  const SizedBox(height: 1),
                  Text(
                    subtitle!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10.5,
                      color: glass.textMuted,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            height: 24,
            child: Transform.scale(
              scale: 0.76,
              alignment: Alignment.centerRight,
              child: Switch(
                key: switchKey,
                value: value,
                activeThumbColor: Colors.white,
                activeTrackColor: activeColor,
                inactiveThumbColor: glass.textMuted,
                inactiveTrackColor: glass.divider,
                onChanged: enabled ? onChanged : null,
              ),
            ),
          ),
        ],
      ),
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
    this.enabled = true,
  });

  final String label;
  final Color tint;
  final Color softBg;
  final VoidCallback? onPressed;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final clickable = enabled && onPressed != null;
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

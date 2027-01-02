import 'dart:async';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_dialogs.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_menu.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/common/widgets/dialog.dart';
import 'package:flutter_hbb/models/input_modifier_utils.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/terminal_copy_shortcut.dart';
import 'package:flutter_hbb/models/terminal_model.dart';
import 'package:flutter_hbb/models/terminal_mouse_handler.dart';
import 'package:flutter_hbb/mobile/terminal_keyboard_utils.dart';
import 'package:flutter_hbb/web/dummy.dart'
    if (dart.library.html) 'package:flutter_hbb/web/terminal_font.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:xterm/xterm.dart';
import '../../desktop/pages/terminal_connection_manager.dart';
import '../../consts.dart';

const _terminalBackgroundOpacity = 1.0;

Widget _buildTerminalViewForPlatform({
  required bool reportMouseInput,
  required bool reportTouchInput,
  required Terminal terminal,
  required TerminalController controller,
  required TerminalStyle textStyle,
  required EdgeInsets padding,
  required bool deleteDetection,
  required Map<ShortcutActivator, Intent>? shortcuts,
  required FocusOnKeyEventCallback onKeyEvent,
  required void Function(TapDownDetails, CellOffset) onSecondaryTapDown,
}) {
  if (reportMouseInput || reportTouchInput) {
    return TerminalMouseInteraction(
      terminal,
      controller: controller,
      autofocus: true,
      textStyle: textStyle,
      deleteDetection: deleteDetection,
      reportTouchInput: reportTouchInput,
      shortcuts: shortcuts,
      onKeyEvent: onKeyEvent,
      backgroundOpacity: isMobile ? 0.0 : _terminalBackgroundOpacity,
      padding: padding,
      onSecondaryTapDown: onSecondaryTapDown,
    );
  }
  return TerminalView(
    terminal,
    controller: controller,
    autofocus: true,
    textStyle: textStyle,
    deleteDetection: deleteDetection,
    shortcuts: shortcuts,
    onKeyEvent: onKeyEvent,
    backgroundOpacity: isMobile ? 0.0 : _terminalBackgroundOpacity,
    padding: padding,
    onSecondaryTapDown: onSecondaryTapDown,
  );
}

class TerminalPage extends StatefulWidget {
  const TerminalPage({
    Key? key,
    required this.id,
    required this.password,
    required this.isSharedPassword,
    this.forceRelay,
    this.connToken,
    this.loginMethod = '',
    this.onClose,
  }) : super(key: key);
  final String id;
  final String loginMethod;
  final String? password;
  final bool? forceRelay;
  final bool? isSharedPassword;
  final String? connToken;
  final VoidCallback? onClose;
  final terminalId = 0;

  @override
  State<TerminalPage> createState() => _TerminalPageState();
}

class _TerminalPageState extends State<TerminalPage>
    with AutomaticKeepAliveClientMixin, WidgetsBindingObserver {
  bool get _canConfigureTerminalClipboardPermission =>
      canConfigureTerminalClipboardPermission(
        settingsDisabled: bind.isDisableSettings(),
        optionFixed: isOptionFixed(kOptionAllowTerminalClipboardWrite),
      );
  bool get _canHandleTerminalClipboardWriteRequest =>
      canHandleTerminalClipboardWriteRequest(
        localOption: bind.mainGetLocalOption(
          key: kOptionAllowTerminalClipboardWrite,
        ),
        canConfigurePermission: _canConfigureTerminalClipboardPermission,
      );

  late FFI _ffi;
  late TerminalModel _terminalModel;
  double? _cellHeight;
  double _sysKeyboardHeight = 0;
  Timer? _keyboardDebounce;
  final GlobalKey _keyboardKey = GlobalKey();
  double _keyboardHeight = 0;
  late bool _showTerminalExtraKeys;
  // Ctrl lock state for virtual keyboard: active key presses are mapped to control codes
  bool _ctrlLocked = false;
  bool _altLocked = false;
  // Row3 expand/collapse state for compact keyboard layout
  bool _row3Expanded = false;
  // For iOS edge swipe gesture
  double _swipeStartX = 0;
  double _swipeCurrentX = 0;
  ScaffoldFeatureController<MaterialBanner, MaterialBannerClosedReason>?
      _terminalClipboardNoticeController;
  TerminalClipboardNoticeRequest<int>? _iosClipboardNoticeRequest;
  final _terminalClipboardNotice = TerminalClipboardNoticeCoordinator<int>();

  // For web only.
  // 'monospace' does not work on web, use Google Fonts, `??` is only for null safety.
  final String _robotoMonoFontFamily = isWeb
      ? (GoogleFonts.robotoMono().fontFamily ?? 'monospace')
      : 'monospace';

  SessionID get sessionId => _ffi.sessionId;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    if (isWeb) {
      loadLocalTerminalFontIfNeeded();
    }

    debugPrint(
        '[TerminalPage] Initializing terminal ${widget.terminalId} for peer ${widget.id}');

    // Use shared FFI instance from connection manager
    _ffi = TerminalConnectionManager.getConnection(
      peerId: widget.id,
      loginMethod: widget.loginMethod,
      password: widget.password,
      isSharedPassword: widget.isSharedPassword,
      forceRelay: widget.forceRelay,
      connToken: widget.connToken,
    );

    // Create terminal model with specific terminal ID
    _terminalModel = TerminalModel(_ffi, widget.terminalId);
    if (_canHandleTerminalClipboardWriteRequest) {
      _terminalModel.onClipboardWriteBlocked =
          _handleTerminalClipboardWriteBlocked;
      _terminalModel.onClipboardWriteSucceeded =
          _handleTerminalClipboardWriteSucceeded;
    }
    debugPrint(
        '[TerminalPage] Terminal model created for terminal ${widget.terminalId}');

    _terminalModel.onResizeExternal = (w, h, pw, ph) {
      _cellHeight = ph * 1.0;
    };

    // Register this terminal model with FFI for event routing
    _ffi.registerTerminalModel(widget.terminalId, _terminalModel);

    // Auto-close connection when shell exits
    _terminalModel.onClosed = () {
      if (mounted) {
        _closeTerminalImmediate();
      }
    };

    // Web desktop users have full hardware keyboard access, so the on-screen
    // terminal extra keys bar is unnecessary and disabled.
    _showTerminalExtraKeys = !isWebDesktop &&
        mainGetLocalBoolOptionSync(kOptionEnableShowTerminalExtraKeys);
    _terminalModel.isCtrlLocked = () => _ctrlLocked;
    _terminalModel.clearCtrlLock = () {
      if (_ctrlLocked) setState(() => _ctrlLocked = false);
    };
    _terminalModel.isAltLocked = () => _altLocked;
    _terminalModel.clearAltLock = () {
      if (_altLocked) setState(() => _altLocked = false);
    };
    // Load Row3 expand/collapse state from persistent storage. The raw option
    // read keeps Row3 collapsed when no value has been saved yet.
    _row3Expanded =
        bind.mainGetLocalOption(key: kOptionShowTerminalCtrlKeys) == 'Y';
    // Initialize terminal connection
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _ffi.dialogManager.showLoading(
        translate('Connecting...'),
        onCancel: _closeTerminalImmediate,
      );

      if (_showTerminalExtraKeys) {
        _updateKeyboardHeight();
      }
    });
    if (widget.onClose == null) {
      _ffi.ffiModel.updateEventListener(_ffi.sessionId, widget.id);
    }
  }

  void _closeTerminalImmediate() {
    final customClose = widget.onClose;
    if (customClose != null) {
      _ffi.dialogManager.dismissAll();
      customClose();
      return;
    }
    closeConnection(id: widget.id);
  }

  void _requestCloseTerminal() {
    final customClose = widget.onClose;
    if (customClose != null) {
      msgBox(
        sessionId,
        'info',
        'Close',
        'Are you sure to close the connection?',
        '',
        _ffi.dialogManager,
        onSubmit: customClose,
      );
      return;
    }
    clientClose(sessionId, _ffi);
  }

  void _handleTerminalClipboardWriteBlocked(String clipboardText) {
    if (!mounted) return;
    final option = bind.mainGetLocalOption(
      key: kOptionAllowTerminalClipboardWrite,
    );
    final request = _terminalClipboardNotice.recordBlocked(
      source: widget.terminalId,
      text: clipboardText,
      option: option,
      canWrite: (_) => _canWriteTerminalClipboard,
    );
    if (request != null) _showTerminalClipboardNotice(request);
  }

  void _showTerminalClipboardNotice(
    TerminalClipboardNoticeRequest<int> request,
  ) {
    if (isMobile) {
      if (mounted) {
        setState(() => _iosClipboardNoticeRequest = request);
      }
      return;
    }
    final controller = ScaffoldMessenger.of(context).showMaterialBanner(
      MaterialBanner(
        leading: const Icon(Icons.content_copy_outlined),
        content: Text(translate(kTerminalClipboardNoticeMessageKey)),
        actions: [
          AnimatedBuilder(
            animation: _terminalClipboardNotice,
            builder: (_, __) => TextButton(
              onPressed: _terminalClipboardNotice.canClaimAction
                  ? _handleTerminalClipboardNegativeAction
                  : null,
              child: Text(translate(request.negativeActionKey)),
            ),
          ),
          AnimatedBuilder(
            animation: _terminalClipboardNotice,
            builder: (_, __) => TextButton(
              onPressed: _terminalClipboardNotice.canClaimAction
                  ? _handleTerminalClipboardPositiveAction
                  : null,
              child: Text(translate(request.actionKey)),
            ),
          ),
        ],
      ),
    );
    _terminalClipboardNoticeController = controller;
    unawaited(controller.closed.then<void>((_) {
      if (identical(_terminalClipboardNoticeController, controller)) {
        _terminalClipboardNoticeController = null;
        _terminalClipboardNotice.noticeClosed();
      }
    }));
  }

  void _handleTerminalClipboardNegativeAction() {
    final request = _terminalClipboardNotice.claimCurrentAction();
    if (request == null) return;
    if (request.persistAllowed) {
      unawaited(_declineTerminalClipboardWrite());
    } else {
      _closeTerminalClipboardNotice();
    }
  }

  void _handleTerminalClipboardPositiveAction() {
    final request = _terminalClipboardNotice.claimCurrentAction();
    if (request == null) return;
    unawaited(_completeTerminalClipboardWrite(request));
  }

  bool get _canWriteTerminalClipboard =>
      _canHandleTerminalClipboardWriteRequest &&
      !_ffi.closed &&
      _ffi.ffiModel.permissions['clipboard'] != false;

  void _handleTerminalClipboardWriteSucceeded(String _) {
    _closeTerminalClipboardNotice();
  }

  Future<void> _declineTerminalClipboardWrite() async {
    try {
      await bind.mainSetLocalOption(
        key: kOptionAllowTerminalClipboardWrite,
        value: kTerminalClipboardWriteDenied,
      );
    } catch (error) {
      debugPrint(
          '[TerminalPage] Failed to save terminal clipboard permission: $error');
      return;
    } finally {
      _terminalClipboardNotice.releaseAction();
    }
    _closeTerminalClipboardNotice();
  }

  Future<void> _completeTerminalClipboardWrite(
    TerminalClipboardNoticeRequest<int> request,
  ) async {
    var completed = false;
    try {
      completed = await completeTerminalClipboardWrite(
        clipboardText: request.text,
        canWrite: () => _canWriteTerminalClipboard,
        writeClipboard: writeTerminalClipboard,
        persistAllowed: request.persistAllowed
            ? () => bind.mainSetLocalOption(
                  key: kOptionAllowTerminalClipboardWrite,
                  value: kTerminalClipboardWriteAllowed,
                )
            : null,
      );
    } catch (error) {
      debugPrint(
          '[TerminalPage] Failed to complete terminal clipboard write: $error');
    } finally {
      _terminalClipboardNotice.releaseAction();
    }
    if (!completed) return;
    _closeTerminalClipboardNotice();
  }

  void _closeTerminalClipboardNotice() {
    if (!_terminalClipboardNotice.beginClose()) return;
    if (isMobile) {
      if (mounted) {
        setState(() => _iosClipboardNoticeRequest = null);
      }
      _terminalClipboardNotice.noticeClosed();
      return;
    }
    final controller = _terminalClipboardNoticeController;
    if (controller == null) {
      debugPrint('[TerminalPage] Clipboard notice controller is missing');
      _terminalClipboardNotice.noticeClosed();
      return;
    }
    controller.close();
  }

  @override
  void dispose() {
    // Unregister terminal model from FFI
    _ffi.unregisterTerminalModel(widget.terminalId);
    _terminalModel.dispose();
    _keyboardDebounce?.cancel();
    _terminalClipboardNotice.clear();
    _terminalClipboardNoticeController?.close();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
    TerminalConnectionManager.releaseConnection(widget.id);
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();

    _keyboardDebounce?.cancel();
    _keyboardDebounce = Timer(const Duration(milliseconds: 20), () {
      final bottomInset = MediaQuery.of(context).viewInsets.bottom;
      setState(() {
        _sysKeyboardHeight = bottomInset;
      });
    });
  }

  void _updateKeyboardHeight() {
    if (_keyboardKey.currentContext != null) {
      final renderBox = _keyboardKey.currentContext!.findRenderObject() as RenderBox;
      _keyboardHeight = renderBox.size.height;
    }
  }

  EdgeInsets _calculatePadding(double heightPx) {
    final topExtra = isMobile ? kVibeIosTerminalTopBarHeight : 0.0;
    if (_cellHeight == null) {
      return EdgeInsets.fromLTRB(
        5.0,
        topExtra + 2.0,
        5.0,
        2.0 + _sysKeyboardHeight + _keyboardHeight,
      );
    }
    final realHeight = heightPx - topExtra - _sysKeyboardHeight - _keyboardHeight;
    final rows = (realHeight / _cellHeight!).floor();
    final extraSpace = realHeight - rows * _cellHeight!;
    final topBottom = max(0.0, extraSpace / 2.0);
    return EdgeInsets.only(
      left: 5.0,
      right: 5.0,
      top: topExtra + topBottom,
      bottom: topBottom + _sysKeyboardHeight + _keyboardHeight,
    );
  }

  /// Pastes clipboard text through TerminalModel so keyboard-only modifiers and
  /// mobile Enter normalization never alter clipboard data.
  Future<void> _pasteClipboardText({bool showFeedback = false}) async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (text == null || text.isEmpty || !mounted) {
      if (showFeedback && mounted) {
        showToast(VibeL10n.current.iosTermClipboardEmptyToast);
      }
      return;
    }

    await _terminalModel.pasteText(text);
    if (mounted) {
      _terminalModel.terminalController.clearSelection();
      if (showFeedback) {
        showToast(
          VibeL10n.current.iosTermClipboardPastedToast,
          tone: VibeToastTone.success,
        );
      }
    }
  }

  KeyEventResult _handleTerminalKeyEvent(FocusNode _, KeyEvent event) {
    final hardwareKeyboard = HardwareKeyboard.instance;
    final shouldPaste = shouldHandleTerminalPasteShortcut(
      platform: defaultTargetPlatform,
      logicalKey: event.logicalKey,
      isKeyDown: event is KeyDownEvent,
      isKeyRepeat: event is KeyRepeatEvent,
      controlPressed: hardwareKeyboard.isControlPressed,
      metaPressed: hardwareKeyboard.isMetaPressed,
      altPressed: hardwareKeyboard.isAltPressed,
      shiftPressed: hardwareKeyboard.isShiftPressed,
      modifierLockActive: _ctrlLocked || _altLocked,
    );
    if (!shouldPaste) return KeyEventResult.ignored;

    // Only locked virtual modifiers need interception. Without a lock, keep
    // xterm's default hardware paste behavior, including bracketed paste mode.
    unawaited(_pasteClipboardText());
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          _requestCloseTerminal();
        }
      },
      child: buildBody(),
    );
  }

  Widget buildBody() {
    final scaffold = Scaffold(
      resizeToAvoidBottomInset: false, // Disable automatic layout adjustment; manually control UI updates to prevent flickering when the keyboard shows/hides
      backgroundColor: isMobile
          ? kVibeIosTerminalBackgroundColor
          : Theme.of(context).scaffoldBackgroundColor,
      body: Stack(
        children: [
          Positioned.fill(
            child: SafeArea(
              top: true,
              bottom: false,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final heightPx = constraints.maxHeight;
                  return _buildTerminalViewForPlatform(
                    reportMouseInput: isWebDesktop || isAndroid,
                    reportTouchInput: isMobile,
                    terminal: _terminalModel.terminal,
                    controller: _terminalModel.terminalController,
                    textStyle: _getTerminalStyle(),
                    // The following comment is from xterm.dart source code:
                    // Workaround to detect delete key for platforms and IMEs that do not
                    // emit a hardware delete event. Preferred on mobile platforms. [false] by
                    // default.
                    //
                    // Android works fine without this workaround.
                    deleteDetection: isIOS,
                    shortcuts: platformTerminalShortcuts(),
                    onKeyEvent: terminalCopyHandler(
                      _terminalModel.terminal,
                      _terminalModel.terminalController,
                      fallback: _handleTerminalKeyEvent,
                    ),
                    padding: _calculatePadding(heightPx),
                    onSecondaryTapDown: (details, offset) async {
                      final selection = _terminalModel.terminalController.selection;
                      if (selection != null) {
                        final text = _terminalModel.terminal.buffer.getText(selection);
                        _terminalModel.terminalController.clearSelection();
                        await Clipboard.setData(ClipboardData(text: text));
                      } else {
                        await _pasteClipboardText();
                      }
                    },
                  );
                },
              ),
            ),
          ),
          if (isMobile)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: VibeIosTerminalTopBar(
                peerTitle: _ffi.ffiModel.pi.hostname.isNotEmpty
                    ? _ffi.ffiModel.pi.hostname
                    : widget.id,
                extraKeysVisible: _showTerminalExtraKeys,
                onClose: _requestCloseTerminal,
                onPaste: () => unawaited(_pasteClipboardText(showFeedback: true)),
                onToggleExtraKeys: () {
                  setState(() {
                    _showTerminalExtraKeys = !_showTerminalExtraKeys;
                    if (!_showTerminalExtraKeys) {
                      _keyboardHeight = 0;
                    }
                  });
                  mainSetLocalBoolOption(
                    kOptionEnableShowTerminalExtraKeys,
                    _showTerminalExtraKeys,
                  );
                  if (_showTerminalExtraKeys) {
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      if (mounted) setState(_updateKeyboardHeight);
                    });
                  }
                },
              ),
            ),
          if (isMobile && _iosClipboardNoticeRequest != null)
            Positioned(
              top: MediaQuery.paddingOf(context).top +
                  kVibeIosTerminalTopBarHeight +
                  10,
              left: 12,
              right: 12,
              child: Align(
                alignment: Alignment.topCenter,
                child: AnimatedBuilder(
                  animation: _terminalClipboardNotice,
                  builder: (_, __) {
                    final req = _iosClipboardNoticeRequest;
                    if (req == null) return const SizedBox.shrink();
                    return Theme(
                      data: ThemeData.dark(useMaterial3: true).copyWith(
                        extensions: const [VibeGlassTheme.dark],
                      ),
                      child: VibeGlassTerminalClipboardNotice(
                        message: translate(kTerminalClipboardNoticeMessageKey),
                        persistAllowed: req.persistAllowed,
                        canClaimAction: _terminalClipboardNotice.canClaimAction,
                        onPositive: _handleTerminalClipboardPositiveAction,
                        onNegative: _handleTerminalClipboardNegativeAction,
                      ),
                    );
                  },
                ),
              ),
            ),
          if (_showTerminalExtraKeys)
            isMobile ? _buildIosFloatingKeyboard() : _buildFloatingKeyboard(),
        ],
      ),
    );

    // Add iOS edge swipe gesture to exit (similar to Android back button)
    if (isIOS) {
      return LayoutBuilder(
        builder: (context, constraints) {
          final screenWidth = constraints.maxWidth;
          // Base thresholds on screen width but clamp to reasonable logical pixel ranges
          // Edge detection region: ~10% of width, clamped between 20 and 80 logical pixels
          final edgeThreshold = (screenWidth * 0.1).clamp(20.0, 80.0);
          // Required horizontal movement: ~25% of width, clamped between 80 and 300 logical pixels
          final swipeThreshold = (screenWidth * 0.25).clamp(80.0, 300.0);

          return RawGestureDetector(
            behavior: HitTestBehavior.translucent,
            gestures: <Type, GestureRecognizerFactory>{
              HorizontalDragGestureRecognizer: GestureRecognizerFactoryWithHandlers<HorizontalDragGestureRecognizer>(
                () => HorizontalDragGestureRecognizer(
                  debugOwner: this,
                  // Only respond to touch input, exclude mouse/trackpad
                  supportedDevices: kTouchBasedDeviceKinds,
                ),
                (HorizontalDragGestureRecognizer instance) {
                  instance
                    // Capture initial touch-down position (before touch slop)
                    ..onDown = (details) {
                      _swipeStartX = details.localPosition.dx;
                      _swipeCurrentX = details.localPosition.dx;
                    }
                    ..onUpdate = (details) {
                      _swipeCurrentX = details.localPosition.dx;
                    }
                    ..onEnd = (details) {
                      // Check if swipe started from left edge and moved right
                      if (_swipeStartX < edgeThreshold && (_swipeCurrentX - _swipeStartX) > swipeThreshold) {
                        _requestCloseTerminal();
                      }
                      _swipeStartX = 0;
                      _swipeCurrentX = 0;
                    }
                    ..onCancel = () {
                      _swipeStartX = 0;
                      _swipeCurrentX = 0;
                    };
                },
              ),
            },
            child: scaffold,
          );
        },
      );
    }

    return scaffold;
  }

  Widget _buildIosFloatingKeyboard() {
    return AnimatedPositioned(
      duration: const Duration(milliseconds: 180),
      left: 0,
      right: 0,
      bottom: _sysKeyboardHeight,
      child: KeyedSubtree(
        key: _keyboardKey,
        child: VibeIosTerminalExtraKeysBar(
          ctrlLocked: _ctrlLocked,
          metaLocked: _altLocked,
          expanded: _row3Expanded,
          useBottomSafeArea: _sysKeyboardHeight <= 0,
          onToggleCtrl: () => setState(() => _ctrlLocked = !_ctrlLocked),
          onToggleMeta: () => setState(() => _altLocked = !_altLocked),
          onToggleExpanded: _toggleRow3Expanded,
          onKeyPressed: _sendKeyToTerminal,
        ),
      ),
    );
  }

  Widget _buildFloatingKeyboard() {
    return AnimatedPositioned(
      duration: const Duration(milliseconds: 200),
      left: 0,
      right: 0,
      bottom: _sysKeyboardHeight,
      child: Container(
        key: _keyboardKey,
        color: Theme.of(context).scaffoldBackgroundColor,
        padding: EdgeInsets.zero,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            // Row 1 follows the latest reviewed PR layout.
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: _buildKeyboardKeyButtons(terminalKeyboardRow1Keys),
            ),
            // Row 2 ends with the full-width Row3 collapse/expand toggle.
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                ..._buildKeyboardKeyButtons(terminalKeyboardRow2Keys),
                const SizedBox(width: terminalKeyboardKeySpacing),
                _buildCollapseButton(),
              ],
            ),
            // Row 3 restores paging keys and trailing alignment placeholders.
            if (_row3Expanded)
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  ..._buildKeyboardKeyButtons(terminalKeyboardRow3Keys),
                  for (var i = 0;
                      i < terminalKeyboardRow3TrailingPlaceholderCount;
                      i++) ...[
                    const SizedBox(width: terminalKeyboardKeySpacing),
                    const SizedBox(width: terminalKeyboardKeyWidth),
                  ],
                ],
              ),
          ],
        ),
      ),
    );
  }

  // Ctrl toggle button with highlighted locked state
  Widget _buildCtrlKeyButton() {
    return _buildModifierToggleButton(
      text: 'Ctrl',
      semanticsLabel: 'Ctrl',
      isLocked: _ctrlLocked,
      onPressed: () => setState(() => _ctrlLocked = !_ctrlLocked),
    );
  }

  // Alt toggle button with highlighted locked state
  Widget _buildAltKeyButton() {
    return _buildModifierToggleButton(
      text: 'Alt',
      semanticsLabel: 'Alt',
      isLocked: _altLocked,
      onPressed: () => setState(() => _altLocked = !_altLocked),
    );
  }

  // Collapse/expand toggle button for Row3
  void _toggleRow3Expanded() {
    final willExpand = !_row3Expanded;
    final shouldClearModifiers = shouldClearTerminalModifiersWhenRow3Collapses(
      wasExpanded: _row3Expanded,
      willExpand: willExpand,
      ctrlLocked: _ctrlLocked,
      altLocked: _altLocked,
    );
    setState(() {
      _row3Expanded = willExpand;
      if (shouldClearModifiers) {
        _ctrlLocked = false;
        _altLocked = false;
      }
    });
    mainSetLocalBoolOption(kOptionShowTerminalCtrlKeys, willExpand);

    // The floating keyboard height changes after Row3 is inserted/removed.
    // Re-measure on the next frame so terminal padding uses the new height.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_showTerminalExtraKeys) return;
      setState(() {
        _updateKeyboardHeight();
      });
    });
  }

  Widget _buildCollapseButton() {
    return Semantics(
      label: translate('Show terminal extra keys'),
      toggled: _row3Expanded,
      child: ElevatedButton(
        onPressed: _toggleRow3Expanded,
        child: Text(_row3Expanded ? '∧' : '∨'),
        style: ElevatedButton.styleFrom(
          minimumSize: const Size(terminalKeyboardKeyWidth, 32),
          padding: EdgeInsets.zero,
          textStyle: const TextStyle(fontSize: 12),
          backgroundColor:
              Theme.of(context).colorScheme.surfaceContainerHighest,
          foregroundColor: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  /// Builds a fixed-width key sequence with the reviewed 2dp spacing.
  List<Widget> _buildKeyboardKeyButtons(List<String> labels) {
    return [
      for (var i = 0; i < labels.length; i++) ...[
        _buildKeyButton(labels[i]),
        if (i < labels.length - 1)
          const SizedBox(width: terminalKeyboardKeySpacing),
      ],
    ];
  }

  /// Build a modifier toggle button (Ctrl/Alt) with one-shot behavior.
  /// When [isLocked] is true, the button highlights in blue and the next
  /// single-character input is mapped to its modified equivalent.
  Widget _buildModifierToggleButton({
    required String text,
    required String semanticsLabel,
    required bool isLocked,
    required VoidCallback onPressed,
  }) {
    return Semantics(
      // Ctrl and Alt are technical key names and intentionally stay unchanged.
      label: semanticsLabel,
      toggled: isLocked,
      child: ElevatedButton(
        onPressed: onPressed,
        child: Text(text),
        style: ElevatedButton.styleFrom(
          minimumSize: const Size(terminalKeyboardKeyWidth, 32),
          padding: EdgeInsets.zero,
          textStyle: const TextStyle(fontSize: 12),
          backgroundColor: isLocked
              ? Colors.blue
              : Theme.of(context).colorScheme.surfaceContainerHighest,
          foregroundColor: isLocked
              ? Colors.white
              : Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  Widget _buildKeyButton(String label) {
    if (label == 'Ctrl') return _buildCtrlKeyButton();
    if (label == 'Alt') return _buildAltKeyButton();

    return ElevatedButton(
      onPressed: () {
        _sendKeyToTerminal(label);
      },
      child: Text(label),
      style: ElevatedButton.styleFrom(
        minimumSize: const Size(terminalKeyboardKeyWidth, 32),
        padding: EdgeInsets.zero,
        textStyle: const TextStyle(fontSize: 12),
        backgroundColor:
            Theme.of(context).colorScheme.surfaceContainerHighest,
        foregroundColor: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    );
  }

  void _sendKeyToTerminal(String key) {
    final send = resolveVibeIosTerminalKeySequence(key);
    _terminalModel.sendVirtualKey(send);
  }

  // https://github.com/TerminalStudio/xterm.dart/issues/42#issuecomment-877495472
  // https://github.com/TerminalStudio/xterm.dart/issues/198#issuecomment-2526548458
  TerminalStyle _getTerminalStyle() {
    if (isIOS) {
      return const TerminalStyle(
        fontFamily: 'Menlo',
        fontSize: 13.5,
      );
    }
    if (isAndroid) {
      return const TerminalStyle(
        fontFamily: 'monospace',
        fontSize: 13.5,
      );
    }
    return isWeb
        ? TerminalStyle(
            fontFamily: _robotoMonoFontFamily,
            fontSize: 14,
          )
        : const TerminalStyle();
  }

  @override
  bool get wantKeepAlive => true;
}

/// Pure OLED black background for iOS Pure Liquid Glass mobile terminal (`I07c`).
const Color kVibeIosTerminalBackgroundColor = Color(0xFF000000);
const double kVibeIosTerminalTopBarHeight = 46.0;

/// Primary & expanded key rows for iOS `VibeGlass` mobile terminal extra-keys bar
/// (`Esc`/`Tab`/`Ctrl`/`⌘`/`|`/`~`/arrows + common dev control chords).
const List<String> kVibeIosTerminalPrimaryKeys = [
  'Esc',
  'Tab',
  'Ctrl',
  '⌘',
  '|',
  '~',
  '←',
  '↑',
  '↓',
  '→',
];

const List<String> kVibeIosTerminalExpandedKeys = [
  'Ctrl+C',
  'Ctrl+D',
  'Ctrl+Z',
  'Ctrl+L',
  '/',
  r'\',
  '-',
  'Home',
  'End',
  'PgUp',
  'PgDn',
];

/// Resolves a terminal extra-key label to its VT100/ANSI sequence.
String resolveVibeIosTerminalKeySequence(String key) {
  return switch (key) {
    'Esc' => '\x1B',
    'Tab' => '\t',
    'Ctrl+C' => '\x03',
    'Ctrl+D' => '\x04',
    'Ctrl+Z' => '\x1A',
    'Ctrl+L' => '\x0C',
    '↑' => '\x1B[A',
    '↓' => '\x1B[B',
    '→' => '\x1B[C',
    '←' => '\x1B[D',
    'Home' => '\x1B[H',
    'End' => '\x1B[F',
    'PgUp' => '\x1B[5~',
    'PgDn' => '\x1B[6~',
    _ => key,
  };
}

/// Dark `VibeGlass` compact top header for iOS Mobile Terminal (`P05` Panel 3).
/// Zero per-frame `BackdropFilter`, `>= 44pt` touch targets, 100% [VibeL10n].
class VibeIosTerminalTopBar extends StatelessWidget {
  const VibeIosTerminalTopBar({
    super.key,
    required this.peerTitle,
    required this.extraKeysVisible,
    required this.onClose,
    required this.onPaste,
    required this.onToggleExtraKeys,
  });

  final String peerTitle;
  final bool extraKeysVisible;
  final VoidCallback onClose;
  final VoidCallback onPaste;
  final VoidCallback onToggleExtraKeys;

  static const Key topBarKey = Key('vibe_ios_term_top_bar');
  static const Key closeButtonKey = Key('vibe_ios_term_close');
  static const Key pasteButtonKey = Key('vibe_ios_term_paste');
  static const Key toggleExtraKeysButtonKey = Key('vibe_ios_term_toggle_keys');

  @override
  Widget build(BuildContext context) {
    final l10n = context.vibeL10n;
    const glass = VibeGlassTheme.cinema;

    return Container(
      key: topBarKey,
      decoration: const BoxDecoration(
        color: Color(0xFF0C0E12),
        border: Border(
          bottom: BorderSide(
            color: Color.fromRGBO(255, 255, 255, 0.10),
            width: 0.75,
          ),
        ),
      ),
      child: SafeArea(
        bottom: false,
        child: SizedBox(
          height: kVibeIosTerminalTopBarHeight,
          child: Row(
            children: [
              SizedBox(
                width: 44,
                height: 44,
                child: IconButton(
                  key: closeButtonKey,
                  tooltip: l10n.iosTermBackTooltip,
                  onPressed: onClose,
                  icon: const Icon(
                    Icons.arrow_back_ios_new_rounded,
                    size: 18,
                    color: Colors.white,
                  ),
                ),
              ),
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: glass.mint,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  '${l10n.iosTermHeaderTag} · $peerTitle',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: glass.monoStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: glass.textPrimary,
                  ),
                ),
              ),
              SizedBox(
                width: 44,
                height: 44,
                child: IconButton(
                  key: pasteButtonKey,
                  tooltip: l10n.iosTermPasteTooltip,
                  onPressed: onPaste,
                  icon: Icon(
                    Icons.content_paste_rounded,
                    size: 18,
                    color: glass.textSecondary,
                  ),
                ),
              ),
              SizedBox(
                width: 44,
                height: 44,
                child: IconButton(
                  key: toggleExtraKeysButtonKey,
                  tooltip: l10n.iosTermToggleExtraKeysTooltip,
                  onPressed: onToggleExtraKeys,
                  icon: Icon(
                    extraKeysVisible
                        ? Icons.keyboard_hide_outlined
                        : Icons.keyboard_alt_outlined,
                    size: 19,
                    color: extraKeysVisible
                        ? glass.brandOrbitStart
                        : glass.textSecondary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Dark `VibeGlass` above-keyboard developer shortcut bar for iOS Mobile
/// Terminal (`P05` Panel 3). Zero per-frame `BackdropFilter`.
class VibeIosTerminalExtraKeysBar extends StatelessWidget {
  const VibeIosTerminalExtraKeysBar({
    super.key,
    required this.ctrlLocked,
    required this.metaLocked,
    required this.expanded,
    required this.onToggleCtrl,
    required this.onToggleMeta,
    required this.onToggleExpanded,
    required this.onKeyPressed,
    this.useBottomSafeArea = true,
  });

  final bool ctrlLocked;
  final bool metaLocked;
  final bool expanded;
  final bool useBottomSafeArea;
  final VoidCallback onToggleCtrl;
  final VoidCallback onToggleMeta;
  final VoidCallback onToggleExpanded;
  final ValueChanged<String> onKeyPressed;

  static const Key barKey = Key('vibe_ios_term_extra_keys_bar');
  static const Key expandToggleKey = Key('vibe_ios_term_extra_keys_expand');
  static Key keyCapKey(String label) => Key('vibe_ios_term_key_$label');

  @override
  Widget build(BuildContext context) {
    final l10n = context.vibeL10n;
    const glass = VibeGlassTheme.cinema;

    return Container(
      key: barKey,
      decoration: const BoxDecoration(
        color: Color(0xFF0C0E12),
        border: Border(
          top: BorderSide(
            color: Color.fromRGBO(255, 255, 255, 0.10),
            width: 0.75,
          ),
        ),
      ),
      child: SafeArea(
        top: false,
        bottom: useBottomSafeArea,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                height: 40,
                child: Row(
                  children: [
                    Expanded(
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: kVibeIosTerminalPrimaryKeys.length,
                        separatorBuilder: (_, __) => const SizedBox(width: 5),
                        itemBuilder: (context, idx) {
                          final label = kVibeIosTerminalPrimaryKeys[idx];
                          final isCtrl = label == 'Ctrl';
                          final isMeta = label == '⌘';
                          final active =
                              (isCtrl && ctrlLocked) || (isMeta && metaLocked);
                          return _buildCap(
                            glass: glass,
                            label: label,
                            active: active,
                            onTap: isCtrl
                                ? onToggleCtrl
                                : (isMeta
                                    ? onToggleMeta
                                    : () => onKeyPressed(label)),
                          );
                        },
                      ),
                    ),
                    const SizedBox(width: 6),
                    Tooltip(
                      message: expanded
                          ? l10n.iosTermCollapseMoreKeysTooltip
                          : l10n.iosTermExpandMoreKeysTooltip,
                      child: _buildCap(
                        key: expandToggleKey,
                        glass: glass,
                        label: expanded ? '∧' : '∨',
                        active: expanded,
                        onTap: onToggleExpanded,
                      ),
                    ),
                  ],
                ),
              ),
              if (expanded) ...[
                const SizedBox(height: 6),
                SizedBox(
                  height: 38,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: kVibeIosTerminalExpandedKeys.length,
                    separatorBuilder: (_, __) => const SizedBox(width: 6),
                    itemBuilder: (context, idx) {
                      final label = kVibeIosTerminalExpandedKeys[idx];
                      return _buildCap(
                        glass: glass,
                        label: label,
                        active: false,
                        onTap: () => onKeyPressed(label),
                      );
                    },
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCap({
    Key? key,
    required VibeGlassTheme glass,
    required String label,
    required bool active,
    required VoidCallback onTap,
  }) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: key ?? keyCapKey(label),
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          constraints: const BoxConstraints(minWidth: 44, minHeight: 38),
          padding: const EdgeInsets.symmetric(horizontal: 8),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            gradient: active ? glass.primaryCtaGradient : null,
            color: active ? null : const Color(0xFF232630),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: active
                  ? const Color.fromRGBO(255, 255, 255, 0.45)
                  : const Color.fromRGBO(255, 255, 255, 0.10),
              width: 0.75,
            ),
          ),
          child: Text(
            label,
            style: glass.monoStyle(
              fontSize: 12.5,
              fontWeight: active ? FontWeight.w700 : FontWeight.w600,
              color: active ? glass.primaryCtaFg : glass.textPrimary,
            ),
          ),
        ),
      ),
    );
  }
}

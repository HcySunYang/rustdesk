import 'dart:math' as math;

import 'package:dash_chat_2/dash_chat_2.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../vibe_l10n/vibe_l10n.dart';
import '../../models/chat_model.dart';
import 'vibe_glass_theme.dart';

const double kVibeChatExpandedWidth = 320.0;
const double kVibeChatExpandedHeight = 336.0;
const double kVibeChatCollapsedWidth = 304.0;
const double kVibeChatCollapsedHeight = 44.0;
const double kVibeChatTopSafeInset = 56.0;
const double kVibeChatEdgeMargin = 12.0;

/// Returns `true` when [message] was sent by the local user [me].
bool isVibeOwnChatMessage(ChatMessage message, ChatUser me) {
  final id = message.user.id.trim();
  return id.isEmpty || id == me.id;
}

/// Resolves a friendly peer title for the chat header without exposing blank
/// labels when peer metadata has not yet arrived.
String resolveVibeChatPeerTitle({
  String? peerName,
  String? peerId,
  required String fallback,
}) {
  final name = peerName?.trim() ?? '';
  if (name.isNotEmpty) return name;
  final id = peerId?.trim() ?? '';
  if (id.isNotEmpty) return id;
  return fallback;
}

/// Clamps the floating chat overlay within the visible remote viewport while
/// avoiding the top remote titlebar (`kVibeChatTopSafeInset`).
Offset clampVibeChatOverlayOffset({
  required Offset current,
  required Size viewport,
  required Size overlaySize,
  double topInset = kVibeChatTopSafeInset,
  double margin = kVibeChatEdgeMargin,
}) {
  final maxX = math.max(margin, viewport.width - overlaySize.width - margin);
  final minY = math.min(topInset, math.max(0.0, viewport.height - overlaySize.height));
  final maxY = math.max(minY, viewport.height - overlaySize.height - margin);
  return Offset(
    current.dx.clamp(margin, maxX).toDouble(),
    current.dy.clamp(minY, maxY).toDouble(),
  );
}

/// Computes the default first-open position on the right side of the remote
/// canvas (leaving breathing room for the right-edge StarOrb).
Offset defaultVibeChatOverlayOffset(Size viewport) {
  final raw = Offset(
    viewport.width - kVibeChatExpandedWidth - 56.0,
    kVibeChatTopSafeInset + 4.0,
  );
  return clampVibeChatOverlayOffset(
    current: raw,
    viewport: viewport,
    overlaySize: const Size(kVibeChatExpandedWidth, kVibeChatExpandedHeight),
  );
}

LinearGradient _chatOrbitGradient(VibeGlassTheme glass) {
  // Deepened Dark-mode teal stop matches L04-Dark for WCAG AA+ white-text contrast.
  if (glass.isDark) {
    return const LinearGradient(
      colors: [Color(0xFF6366F1), Color(0xFF0D9488)],
      begin: Alignment.centerLeft,
      end: Alignment.centerRight,
    );
  }
  return glass.orbitGradient;
}

String _formatChatTimestamp(DateTime dt) {
  final hh = dt.hour.toString().padLeft(2, '0');
  final mm = dt.minute.toString().padLeft(2, '0');
  return '$hh:$mm';
}

/// Draggable, collapsible zero-blur `VibeGlass` floating chat popover for
/// macOS remote desktop sessions (`L04` / `L04-Dark`).
///
/// Uses high-opacity translucent surfaces + double refractive borders + soft
/// shadow without per-frame blurs so 60fps remote video stays stutter-free.
class VibeGlassDraggableChatOverlay extends StatefulWidget {
  const VibeGlassDraggableChatOverlay({
    super.key,
    required this.chatModel,
    this.initialPosition,
    this.onPositionChanged,
    this.onClose,
    this.onReleaseFocus,
    this.initialCollapsed = false,
  });

  final ChatModel chatModel;
  final Offset? initialPosition;
  final ValueChanged<Offset>? onPositionChanged;
  final VoidCallback? onClose;
  final VoidCallback? onReleaseFocus;
  final bool initialCollapsed;

  @override
  State<VibeGlassDraggableChatOverlay> createState() =>
      _VibeGlassDraggableChatOverlayState();
}

class _VibeGlassDraggableChatOverlayState
    extends State<VibeGlassDraggableChatOverlay> {
  Offset? _position;
  late bool _collapsed;
  int _unreadWhileCollapsed = 0;
  int _lastObservedPeerMsgCount = 0;

  @override
  void initState() {
    super.initState();
    _collapsed = widget.initialCollapsed;
    _position = widget.initialPosition;
    _lastObservedPeerMsgCount = _countPeerMessages();
    widget.chatModel.addListener(_onChatModelChanged);
  }

  @override
  void didUpdateWidget(covariant VibeGlassDraggableChatOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.chatModel != widget.chatModel) {
      oldWidget.chatModel.removeListener(_onChatModelChanged);
      _lastObservedPeerMsgCount = _countPeerMessages();
      widget.chatModel.addListener(_onChatModelChanged);
    }
  }

  @override
  void dispose() {
    widget.chatModel.removeListener(_onChatModelChanged);
    super.dispose();
  }

  int _countPeerMessages() {
    final body = widget.chatModel.messages[widget.chatModel.currentKey];
    if (body == null) return 0;
    var count = 0;
    for (final msg in body.chatMessages) {
      if (!isVibeOwnChatMessage(msg, widget.chatModel.me)) {
        count++;
      }
    }
    return count;
  }

  void _onChatModelChanged() {
    final currentPeerCount = _countPeerMessages();
    if (_collapsed && currentPeerCount > _lastObservedPeerMsgCount) {
      _unreadWhileCollapsed += (currentPeerCount - _lastObservedPeerMsgCount);
    }
    _lastObservedPeerMsgCount = currentPeerCount;
    if (mounted) {
      setState(() {});
    }
  }

  Size get _currentOverlaySize => _collapsed
      ? const Size(kVibeChatCollapsedWidth, kVibeChatCollapsedHeight)
      : const Size(kVibeChatExpandedWidth, kVibeChatExpandedHeight);

  void _handlePanUpdate(DragUpdateDetails details, Size viewport) {
    final base = _position ?? defaultVibeChatOverlayOffset(viewport);
    final next = clampVibeChatOverlayOffset(
      current: base + details.delta,
      viewport: viewport,
      overlaySize: _currentOverlaySize,
    );
    setState(() {
      _position = next;
    });
    widget.onPositionChanged?.call(next);
  }

  void _collapse(Size viewport) {
    if (_collapsed) return;
    final base = _position ?? defaultVibeChatOverlayOffset(viewport);
    final next = clampVibeChatOverlayOffset(
      current: base,
      viewport: viewport,
      overlaySize: const Size(kVibeChatCollapsedWidth, kVibeChatCollapsedHeight),
    );
    setState(() {
      _collapsed = true;
      _unreadWhileCollapsed = 0;
      _lastObservedPeerMsgCount = _countPeerMessages();
      _position = next;
    });
    _releaseFocus();
  }

  void _expand(Size viewport) {
    if (!_collapsed) return;
    final base = _position ?? defaultVibeChatOverlayOffset(viewport);
    final next = clampVibeChatOverlayOffset(
      current: base,
      viewport: viewport,
      overlaySize: const Size(kVibeChatExpandedWidth, kVibeChatExpandedHeight),
    );
    setState(() {
      _collapsed = false;
      _unreadWhileCollapsed = 0;
      _lastObservedPeerMsgCount = _countPeerMessages();
      _position = next;
    });
    widget.chatModel.requestChatInputFocus();
  }

  void _close() {
    if (widget.onClose != null) {
      widget.onClose!();
    } else {
      widget.chatModel.hideChatWindowOverlay();
    }
  }

  void _releaseFocus() {
    if (widget.onReleaseFocus != null) {
      widget.onReleaseFocus!();
    } else {
      widget.chatModel.releaseChatOverlayFocus();
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final viewport = Size(
          constraints.maxWidth.isFinite
              ? constraints.maxWidth
              : MediaQuery.of(context).size.width,
          constraints.maxHeight.isFinite
              ? constraints.maxHeight
              : MediaQuery.of(context).size.height,
        );
        final resolvedPos = clampVibeChatOverlayOffset(
          current: _position ?? defaultVibeChatOverlayOffset(viewport),
          viewport: viewport,
          overlaySize: _currentOverlaySize,
        );

        final l10n = context.vibeL10n;
        final peerTitle = resolveVibeChatPeerTitle(
          peerName: widget.chatModel.currentUser?.firstName,
          peerId: widget.chatModel.currentKey.peerId,
          fallback: l10n.chatDefaultTitle,
        );

        return Stack(
          children: [
            Positioned(
              left: resolvedPos.dx,
              top: resolvedPos.dy,
              width: _currentOverlaySize.width,
              height: _currentOverlaySize.height,
              child: Material(
                type: MaterialType.transparency,
                child: _collapsed
                    ? _VibeGlassCollapsedChatPill(
                        peerTitle: peerTitle,
                        unreadCount: _unreadWhileCollapsed,
                        onPanUpdate: (d) => _handlePanUpdate(d, viewport),
                        onPanEnd: (_) => _releaseFocus(),
                        onExpand: () => _expand(viewport),
                        onClose: _close,
                      )
                    : _VibeGlassExpandedChatCard(
                        chatModel: widget.chatModel,
                        peerTitle: peerTitle,
                        onPanUpdate: (d) => _handlePanUpdate(d, viewport),
                        onCollapse: () => _collapse(viewport),
                        onClose: _close,
                        onReleaseFocus: _releaseFocus,
                      ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _VibeGlassExpandedChatCard extends StatelessWidget {
  const _VibeGlassExpandedChatCard({
    required this.chatModel,
    required this.peerTitle,
    required this.onPanUpdate,
    required this.onCollapse,
    required this.onClose,
    required this.onReleaseFocus,
  });

  final ChatModel chatModel;
  final String peerTitle;
  final GestureDragUpdateCallback onPanUpdate;
  final VoidCallback onCollapse;
  final VoidCallback onClose;
  final VoidCallback onReleaseFocus;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final isDark = glass.isDark;
    final l10n = context.vibeL10n;

    final shellFill = isDark
        ? const Color.fromRGBO(28, 36, 56, 0.94)
        : const Color.fromRGBO(255, 255, 255, 0.94);
    final shellBorder = isDark
        ? const Color.fromRGBO(255, 255, 255, 0.18)
        : const Color.fromRGBO(15, 23, 42, 0.11);
    final headerBg = isDark
        ? const Color.fromRGBO(36, 48, 76, 0.72)
        : const Color.fromRGBO(248, 250, 252, 0.86);

    return Container(
      key: const ValueKey('vibe-chat-expanded-card'),
      decoration: BoxDecoration(
        color: shellFill,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: shellBorder, width: 1),
        boxShadow: [
          BoxShadow(
            color: isDark
                ? const Color.fromRGBO(0, 0, 0, 0.50)
                : const Color.fromRGBO(15, 23, 42, 0.16),
            blurRadius: 28,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(17),
        child: Column(
          children: [
            // Draggable header bar
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanUpdate: onPanUpdate,
              child: MouseRegion(
                cursor: SystemMouseCursors.grab,
                child: Container(
                  height: 44,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  decoration: BoxDecoration(
                    color: headerBg,
                    border: Border(
                      bottom: BorderSide(color: glass.divider, width: 1),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.drag_indicator_rounded,
                        size: 14,
                        color: glass.textMuted,
                      ),
                      const SizedBox(width: 4),
                      Container(
                        width: 24,
                        height: 24,
                        decoration: BoxDecoration(
                          color: glass.brandSoft,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Icon(
                          Icons.laptop_mac_rounded,
                          size: 13,
                          color: glass.brandOrbitStart,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    peerTitle,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                      color: glass.textPrimary,
                                      height: 1.15,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 5),
                                Container(
                                  width: 6,
                                  height: 6,
                                  decoration: BoxDecoration(
                                    color: glass.mint,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                              ],
                            ),
                            Text(
                              l10n.chatHeaderSubtitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 9.5,
                                color: glass.textSecondary,
                                height: 1.2,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 4),
                      _ChatHeaderIconButton(
                        key: const ValueKey('vibe-chat-collapse-btn'),
                        tooltip: l10n.chatCollapseTooltip,
                        icon: Icons.remove_rounded,
                        onTap: onCollapse,
                      ),
                      const SizedBox(width: 4),
                      _ChatHeaderIconButton(
                        key: const ValueKey('vibe-chat-close-btn'),
                        tooltip: l10n.chatCloseTooltip,
                        icon: Icons.close_rounded,
                        onTap: onClose,
                      ),
                    ],
                  ),
                ),
              ),
            ),
            // Messages + input body
            Expanded(
              child: VibeGlassChatBody(
                chatModel: chatModel,
                onReleaseFocus: onReleaseFocus,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _VibeGlassCollapsedChatPill extends StatelessWidget {
  const _VibeGlassCollapsedChatPill({
    required this.peerTitle,
    required this.unreadCount,
    required this.onPanUpdate,
    required this.onPanEnd,
    required this.onExpand,
    required this.onClose,
  });

  final String peerTitle;
  final int unreadCount;
  final GestureDragUpdateCallback onPanUpdate;
  final GestureDragEndCallback onPanEnd;
  final VoidCallback onExpand;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final isDark = glass.isDark;
    final l10n = context.vibeL10n;

    final pillFill = isDark
        ? const Color.fromRGBO(28, 36, 56, 0.94)
        : const Color.fromRGBO(255, 255, 255, 0.95);
    final pillBorder = isDark
        ? const Color.fromRGBO(255, 255, 255, 0.20)
        : const Color.fromRGBO(15, 23, 42, 0.12);

    return GestureDetector(
      key: const ValueKey('vibe-chat-collapsed-pill'),
      behavior: HitTestBehavior.opaque,
      onPanUpdate: onPanUpdate,
      onPanEnd: onPanEnd,
      onTap: onExpand,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: Container(
          padding: const EdgeInsets.only(left: 10, right: 8),
          decoration: BoxDecoration(
            color: pillFill,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: pillBorder, width: 1),
            boxShadow: [
              BoxShadow(
                color: isDark
                    ? const Color.fromRGBO(0, 0, 0, 0.46)
                    : const Color.fromRGBO(15, 23, 42, 0.14),
                blurRadius: 20,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          child: Row(
            children: [
              Container(
                width: 24,
                height: 24,
                decoration: BoxDecoration(
                  color: glass.brandSoft,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  Icons.chat_bubble_outline_rounded,
                  size: 12.5,
                  color: glass.brandOrbitStart,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  peerTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: glass.textPrimary,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              if (unreadCount > 0)
                Container(
                  key: const ValueKey('vibe-chat-unread-badge'),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                  decoration: BoxDecoration(
                    color: glass.mintSoft,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    l10n.chatUnreadBadge(unreadCount),
                    style: glass.monoStyle(
                      fontSize: 9.5,
                      fontWeight: FontWeight.w600,
                      color: glass.mint,
                    ),
                  ),
                )
              else
                Text(
                  l10n.chatCollapsedHint,
                  style: TextStyle(
                    fontSize: 10,
                    color: glass.textMuted,
                  ),
                ),
              const SizedBox(width: 6),
              _ChatHeaderIconButton(
                key: const ValueKey('vibe-chat-expand-btn'),
                tooltip: l10n.chatExpandTooltip,
                icon: Icons.keyboard_arrow_up_rounded,
                circular: true,
                onTap: onExpand,
              ),
              const SizedBox(width: 3),
              _ChatHeaderIconButton(
                key: const ValueKey('vibe-chat-pill-close-btn'),
                tooltip: l10n.chatCloseTooltip,
                icon: Icons.close_rounded,
                circular: true,
                onTap: onClose,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ChatHeaderIconButton extends StatefulWidget {
  const _ChatHeaderIconButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.onTap,
    this.circular = false,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback onTap;
  final bool circular;

  @override
  State<_ChatHeaderIconButton> createState() => _ChatHeaderIconButtonState();
}

class _ChatHeaderIconButtonState extends State<_ChatHeaderIconButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final isDark = glass.isDark;
    final bg = _hovered
        ? (isDark
            ? const Color.fromRGBO(255, 255, 255, 0.16)
            : const Color.fromRGBO(15, 23, 42, 0.10))
        : (isDark
            ? const Color.fromRGBO(255, 255, 255, 0.08)
            : const Color.fromRGBO(15, 23, 42, 0.05));

    return Tooltip(
      message: widget.tooltip,
      waitDuration: const Duration(milliseconds: 350),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: Container(
            width: 24,
            height: 24,
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(widget.circular ? 999 : 7),
            ),
            alignment: Alignment.center,
            child: Icon(
              widget.icon,
              size: 14,
              color: glass.textPrimary,
            ),
          ),
        ),
      ),
    );
  }
}

/// Reusable `VibeGlass` message list + rounded input bar used by both
/// [VibeGlassDraggableChatOverlay] and macOS [ChatPage].
class VibeGlassChatBody extends StatelessWidget {
  const VibeGlassChatBody({
    super.key,
    required this.chatModel,
    this.readOnly = false,
    this.onReleaseFocus,
  });

  final ChatModel chatModel;
  final bool readOnly;
  final VoidCallback? onReleaseFocus;

  void _sendCurrentInput() {
    if (readOnly) return;
    final raw = chatModel.textController.text.trim();
    if (raw.isEmpty) return;
    final msg = ChatMessage(
      text: raw,
      user: chatModel.me,
      createdAt: DateTime.now(),
    );
    void dispatch() {
      chatModel.send(msg);
      chatModel.textController.clear();
    }

    if (chatModel.isConnManager) {
      chatModel.checkSend(dispatch);
    } else {
      dispatch();
    }
  }

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final isDark = glass.isDark;
    final l10n = context.vibeL10n;

    final inputBarBg = isDark
        ? const Color.fromRGBO(22, 30, 48, 0.85)
        : const Color.fromRGBO(248, 250, 252, 0.85);
    final inputFieldFill = isDark
        ? const Color.fromRGBO(15, 23, 42, 0.78)
        : const Color.fromRGBO(255, 255, 255, 0.92);
    final inputBorder = isDark
        ? const Color.fromRGBO(129, 140, 248, 0.34)
        : const Color.fromRGBO(99, 102, 241, 0.28);

    return ChangeNotifierProvider<ChatModel>.value(
      value: chatModel,
      child: Consumer<ChatModel>(
        builder: (context, model, _) {
          final messages =
              model.messages[model.currentKey]?.chatMessages ?? const [];
          return Column(
            children: [
              Expanded(
                child: messages.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 20),
                          child: Text(
                            l10n.chatEmptyHint,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 11.5,
                              height: 1.45,
                              color: glass.textMuted,
                            ),
                          ),
                        ),
                      )
                    : SelectionArea(
                        child: ListView.separated(
                          reverse: true,
                          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                          itemCount: messages.length,
                          separatorBuilder: (_, __) =>
                              const SizedBox(height: 8),
                          itemBuilder: (context, index) {
                            final msg = messages[index];
                            final isOwn = isVibeOwnChatMessage(msg, model.me);
                            return _VibeGlassChatBubble(
                              message: msg,
                              isOwn: isOwn,
                            );
                          },
                        ),
                      ),
              ),
              Container(
                padding: const EdgeInsets.fromLTRB(10, 7, 10, 7),
                decoration: BoxDecoration(
                  color: inputBarBg,
                  border: Border(
                    top: BorderSide(color: glass.divider, width: 1),
                  ),
                ),
                child: Focus(
                  skipTraversal: true,
                  onKeyEvent: (_, event) {
                    if (event is KeyDownEvent &&
                        event.logicalKey == LogicalKeyboardKey.escape) {
                      if (onReleaseFocus != null) {
                        onReleaseFocus!();
                      } else {
                        model.releaseChatOverlayFocus();
                      }
                      return KeyEventResult.handled;
                    }
                    return KeyEventResult.ignored;
                  },
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Expanded(
                        child: Container(
                          constraints: const BoxConstraints(
                            minHeight: 32,
                            maxHeight: 68,
                          ),
                          decoration: BoxDecoration(
                            color: inputFieldFill,
                            borderRadius: BorderRadius.circular(11),
                            border: Border.all(color: inputBorder, width: 1),
                          ),
                          alignment: Alignment.centerLeft,
                          child: TextField(
                            key: const ValueKey('vibe-chat-input'),
                            controller: model.textController,
                            focusNode: model.inputNode,
                            readOnly: readOnly,
                            minLines: 1,
                            maxLines: 3,
                            // Keep newline action so macOS Shift+Enter inserts
                            // '\n' and IME insertNewline never bypasses
                            // ChatModel.inputNode.onKey.
                            textInputAction: TextInputAction.newline,
                            style: TextStyle(
                              fontSize: 12,
                              color: glass.textPrimary,
                              height: 1.35,
                            ),
                            decoration: InputDecoration(
                              isDense: true,
                              filled: false,
                              hintText: l10n.chatInputHint,
                              hintStyle: TextStyle(
                                fontSize: 11.5,
                                color: glass.textMuted,
                              ),
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 11,
                                vertical: 8,
                              ),
                              border: InputBorder.none,
                              enabledBorder: InputBorder.none,
                              focusedBorder: InputBorder.none,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Tooltip(
                        message: l10n.chatSendTooltip,
                        waitDuration: const Duration(milliseconds: 350),
                        child: MouseRegion(
                          cursor: readOnly
                              ? SystemMouseCursors.basic
                              : SystemMouseCursors.click,
                          child: GestureDetector(
                            key: const ValueKey('vibe-chat-send-btn'),
                            behavior: HitTestBehavior.opaque,
                            onTap: readOnly ? null : _sendCurrentInput,
                            child: Opacity(
                              opacity: readOnly ? 0.45 : 1.0,
                              child: Container(
                                width: 32,
                                height: 32,
                                decoration: BoxDecoration(
                                  gradient: _chatOrbitGradient(glass),
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                alignment: Alignment.center,
                                child: const Icon(
                                  Icons.send_rounded,
                                  size: 14.5,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _VibeGlassChatBubble extends StatelessWidget {
  const _VibeGlassChatBubble({
    required this.message,
    required this.isOwn,
  });

  final ChatMessage message;
  final bool isOwn;

  @override
  Widget build(BuildContext context) {
    final glass = VibeGlassTheme.of(context);
    final isDark = glass.isDark;
    final l10n = context.vibeL10n;
    final timeStr = _formatChatTimestamp(message.createdAt);

    final peerFill = isDark
        ? const Color(0xFF26324D)
        : const Color.fromRGBO(241, 245, 249, 0.92);
    final peerBorder = isDark
        ? const Color.fromRGBO(255, 255, 255, 0.10)
        : const Color.fromRGBO(15, 23, 42, 0.08);

    final radius = isOwn
        ? const BorderRadius.only(
            topLeft: Radius.circular(14),
            topRight: Radius.circular(14),
            bottomLeft: Radius.circular(14),
            bottomRight: Radius.circular(4),
          )
        : const BorderRadius.only(
            topLeft: Radius.circular(14),
            topRight: Radius.circular(14),
            bottomRight: Radius.circular(14),
            bottomLeft: Radius.circular(4),
          );

    return Align(
      alignment: isOwn ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: isOwn ? 224 : 236),
        child: Container(
          padding: const EdgeInsets.fromLTRB(11, 7, 11, 6),
          decoration: BoxDecoration(
            color: isOwn ? null : peerFill,
            gradient: isOwn ? _chatOrbitGradient(glass) : null,
            borderRadius: radius,
            border: isOwn ? null : Border.all(color: peerBorder, width: 1),
          ),
          child: Column(
            crossAxisAlignment:
                isOwn ? CrossAxisAlignment.end : CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                message.text,
                style: TextStyle(
                  fontSize: 12,
                  height: 1.4,
                  color: isOwn ? Colors.white : glass.textPrimary,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                isOwn ? '$timeStr · ${l10n.chatDeliveredLabel}' : timeStr,
                style: glass.monoStyle(
                  fontSize: 9,
                  color: isOwn
                      ? const Color.fromRGBO(255, 255, 255, 0.82)
                      : glass.textMuted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

import 'dart:io';

import 'package:dash_chat_2/dash_chat_2.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart' show ColorThemeExtension, MyTheme;
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_chat_overlay.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_dialogs.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/models/chat_model.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeChatModel extends ChangeNotifier implements ChatModel {
  _FakeChatModel({
    String peerId = 'mac-company',
    String peerName = 'Company MacBook Pro',
  })  : _currentKey = MessageKey(peerId, ChatModel.clientModeID),
        me = ChatUser(id: 'local-me-uuid', firstName: 'Me') {
    _messages[_currentKey] = MessageBody(
      ChatUser(id: peerId, firstName: peerName),
      [],
    );
  }

  @override
  final ChatUser me;

  @override
  bool isConnManager = false;

  @override
  final TextEditingController textController = TextEditingController();

  @override
  FocusNode inputNode = FocusNode();

  final Map<MessageKey, MessageBody> _messages = {};
  final MessageKey _currentKey;

  int hideOverlayCount = 0;
  int releaseFocusCount = 0;
  int requestFocusCount = 0;
  final List<String> sentTexts = [];

  @override
  Map<MessageKey, MessageBody> get messages => _messages;

  @override
  MessageKey get currentKey => _currentKey;

  @override
  ChatUser? get currentUser => _messages[_currentKey]?.chatUser;

  void addPeerMessage(String text, {DateTime? at}) {
    final body = _messages[_currentKey]!;
    body.insert(
      ChatMessage(
        text: text,
        user: body.chatUser,
        createdAt: at ?? DateTime(2026, 12, 9, 16, 28),
      ),
    );
    notifyListeners();
  }

  @override
  dynamic send(ChatMessage message) {
    final trimmed = message.text.trim();
    if (trimmed.isEmpty) return null;
    message.text = trimmed;
    _messages[_currentKey]!.insert(message);
    sentTexts.add(trimmed);
    notifyListeners();
    return null;
  }

  @override
  dynamic hideChatWindowOverlay() {
    hideOverlayCount++;
    return null;
  }

  @override
  void releaseChatOverlayFocus() {
    releaseFocusCount++;
    inputNode.unfocus();
  }

  @override
  void requestChatInputFocus() {
    requestFocusCount++;
  }

  @override
  void dispose() {
    textController.dispose();
    inputNode.dispose();
    super.dispose();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget _wrapWithTheme(
  Widget child, {
  Brightness brightness = Brightness.light,
  VibeLocale locale = VibeLocale.zhCn,
  Size size = const Size(1280, 800),
}) {
  final glass =
      brightness == Brightness.dark ? VibeGlassTheme.dark : VibeGlassTheme.light;
  final base = ThemeData(
    brightness: brightness,
    useMaterial3: false,
    extensions: [glass],
  );
  return VibeL10nScope(
    locale: locale,
    child: MaterialApp(
      theme: applyVibeGlassMacOSTheme(base, glass),
      home: MediaQuery(
        data: MediaQueryData(size: size),
        child: Scaffold(
          body: SizedBox(
            width: size.width,
            height: size.height,
            child: child,
          ),
        ),
      ),
    ),
  );
}

void main() {
  tearDown(() {
    VibeL10n.setTestLocale(null);
  });

  group('chat overlay pure helpers', () {
    test('isVibeOwnChatMessage matches local UUID and legacy empty user id',
        () {
      final me = ChatUser(id: 'uuid-me');
      final peer = ChatUser(id: 'peer-123');
      final legacyOwn = ChatUser(id: '   ');

      expect(
        isVibeOwnChatMessage(
          ChatMessage(text: 'hi', user: me, createdAt: DateTime(2026)),
          me,
        ),
        isTrue,
      );
      expect(
        isVibeOwnChatMessage(
          ChatMessage(text: 'hi', user: legacyOwn, createdAt: DateTime(2026)),
          me,
        ),
        isTrue,
      );
      expect(
        isVibeOwnChatMessage(
          ChatMessage(text: 'hi', user: peer, createdAt: DateTime(2026)),
          me,
        ),
        isFalse,
      );
    });

    test('clampVibeChatOverlayOffset keeps overlay below top bar and in bounds',
        () {
      const viewport = Size(1000, 700);
      const overlay = Size(kVibeChatExpandedWidth, kVibeChatExpandedHeight);

      final tooTopLeft = clampVibeChatOverlayOffset(
        current: const Offset(-50, 10),
        viewport: viewport,
        overlaySize: overlay,
      );
      expect(tooTopLeft.dx, kVibeChatEdgeMargin);
      expect(tooTopLeft.dy, kVibeChatTopSafeInset);

      final tooBottomRight = clampVibeChatOverlayOffset(
        current: const Offset(2000, 2000),
        viewport: viewport,
        overlaySize: overlay,
      );
      expect(
        tooBottomRight.dx,
        viewport.width - overlay.width - kVibeChatEdgeMargin,
      );
      expect(
        tooBottomRight.dy,
        viewport.height - overlay.height - kVibeChatEdgeMargin,
      );
    });

    test('resolveVibeChatPeerTitle prefers name, then id, then fallback', () {
      expect(
        resolveVibeChatPeerTitle(
          peerName: '  Mac Studio  ',
          peerId: '998877',
          fallback: 'Remote Chat',
        ),
        'Mac Studio',
      );
      expect(
        resolveVibeChatPeerTitle(
          peerName: '   ',
          peerId: '998877',
          fallback: 'Remote Chat',
        ),
        '998877',
      );
      expect(
        resolveVibeChatPeerTitle(
          peerName: null,
          peerId: '',
          fallback: 'Remote Chat',
        ),
        'Remote Chat',
      );
    });
  });

  group('VibeGlassDraggableChatOverlay widget behavior', () {
    testWidgets(
        'renders expanded Light & Dark card with bubbles, sends message, and uses zero BackdropFilter',
        (tester) async {
      final model = _FakeChatModel(peerName: 'Work MacBook Pro');
      model.addPeerMessage('Port 5173 is live now.');
      addTearDown(model.dispose);

      for (final brightness in [Brightness.light, Brightness.dark]) {
        await tester.pumpWidget(
          _wrapWithTheme(
            VibeGlassDraggableChatOverlay(chatModel: model),
            brightness: brightness,
            locale: VibeLocale.en,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('vibe-chat-expanded-card')),
            findsOneWidget);
        expect(find.text('Work MacBook Pro'), findsOneWidget);
        expect(find.text('Port 5173 is live now.'), findsOneWidget);
        expect(find.byType(BackdropFilter), findsNothing);
      }

      // Whitespace-only input must not send
      await tester.enterText(
          find.byKey(const ValueKey('vibe-chat-input')), '   ');
      await tester.tap(find.byKey(const ValueKey('vibe-chat-send-btn')));
      await tester.pump();
      expect(model.sentTexts, isEmpty);

      // Valid message sends, renders self bubble, and clears input
      await tester.enterText(
        find.byKey(const ValueKey('vibe-chat-input')),
        'Checking logs now',
      );
      await tester.tap(find.byKey(const ValueKey('vibe-chat-send-btn')));
      await tester.pump();

      expect(model.sentTexts, ['Checking logs now']);
      expect(model.textController.text, isEmpty);
      expect(find.text('Checking logs now'), findsOneWidget);
    });

    testWidgets(
        'collapses into draggable pill, tracks unread incoming peer messages, expands, and closes',
        (tester) async {
      final model = _FakeChatModel(peerName: 'Mac Studio');
      model.addPeerMessage('Initial message');
      addTearDown(model.dispose);

      await tester.pumpWidget(
        _wrapWithTheme(
          VibeGlassDraggableChatOverlay(chatModel: model),
          brightness: Brightness.dark,
          locale: VibeLocale.zhCn,
        ),
      );
      await tester.pumpAndSettle();

      // Collapse into pill — must release remote focus
      await tester.tap(find.byKey(const ValueKey('vibe-chat-collapse-btn')));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('vibe-chat-collapsed-pill')),
          findsOneWidget);
      expect(find.byKey(const ValueKey('vibe-chat-unread-badge')),
          findsNothing);
      expect(model.releaseFocusCount, 1);

      // Peer sends a message while collapsed -> unread badge appears
      model.addPeerMessage('Build finished!');
      await tester.pump();
      expect(find.byKey(const ValueKey('vibe-chat-unread-badge')),
          findsOneWidget);
      expect(find.text('1 条未读'), findsOneWidget);

      // Expanding clears unread and restores full card
      await tester.tap(find.byKey(const ValueKey('vibe-chat-expand-btn')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('vibe-chat-expanded-card')),
          findsOneWidget);
      expect(find.text('Build finished!'), findsOneWidget);
      expect(model.requestFocusCount, 1);

      // Close invokes hideChatWindowOverlay
      await tester.tap(find.byKey(const ValueKey('vibe-chat-close-btn')));
      await tester.pump();
      expect(model.hideOverlayCount, 1);
    });

    testWidgets('pressing Escape releases focus back to remote canvas',
        (tester) async {
      final model = _FakeChatModel();
      addTearDown(model.dispose);

      await tester.pumpWidget(
        _wrapWithTheme(
          VibeGlassDraggableChatOverlay(chatModel: model),
          locale: VibeLocale.en,
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('vibe-chat-input')));
      await tester.pump();
      expect(model.inputNode.hasFocus, isTrue);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.escape);
      await tester.pump();

      expect(model.releaseFocusCount, greaterThanOrEqualTo(1));
      expect(model.inputNode.hasFocus, isFalse);
    });

    testWidgets(
        'multiline chat input uses TextInputAction.newline with no onSubmitted so Shift+Enter inserts newline without premature send',
        (tester) async {
      final model = _FakeChatModel();
      addTearDown(model.dispose);

      await tester.pumpWidget(
        _wrapWithTheme(
          VibeGlassDraggableChatOverlay(chatModel: model),
          locale: VibeLocale.zhCn,
        ),
      );
      await tester.pumpAndSettle();

      final textField = tester.widget<TextField>(
        find.byKey(const ValueKey('vibe-chat-input')),
      );
      expect(textField.textInputAction, TextInputAction.newline);
      expect(textField.onSubmitted, isNull);
      expect(textField.maxLines, greaterThan(1));
    });
  });

  group('vibeSubWindowBorderColor', () {
    testWidgets('returns refractive VibeGlass border in Light & Dark modes',
        (tester) async {
      late Color lightBorder;
      late Color darkBorder;

      await tester.pumpWidget(
        _wrapWithTheme(
          Builder(builder: (context) {
            lightBorder = vibeSubWindowBorderColor(context);
            return const SizedBox.shrink();
          }),
          brightness: Brightness.light,
        ),
      );
      await tester.pumpAndSettle();

      await tester.pumpWidget(
        _wrapWithTheme(
          Builder(builder: (context) {
            darkBorder = vibeSubWindowBorderColor(context);
            return const SizedBox.shrink();
          }),
          brightness: Brightness.dark,
        ),
      );
      await tester.pumpAndSettle();

      expect(lightBorder, VibeGlassTheme.light.glassBorderOuter);
      expect(darkBorder, VibeGlassTheme.dark.glassBorderInner);
      expect(lightBorder, isNot(const Color(0xFFCCCCCC)));
      expect(darkBorder, isNot(const Color(0xFF555555)));
    });

    test('MyTheme macOS ColorThemeExtension uses refractive borders', () {
      if (!Platform.isMacOS) return;
      final lightExt = MyTheme.lightTheme.extension<ColorThemeExtension>();
      final darkExt = MyTheme.darkTheme.extension<ColorThemeExtension>();
      expect(lightExt?.border, VibeGlassTheme.light.glassBorderOuter);
      expect(darkExt?.border, VibeGlassTheme.dark.glassBorderInner);
    });
  });
}

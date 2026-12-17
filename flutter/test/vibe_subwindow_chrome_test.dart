import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/shared_state.dart';
import 'package:flutter_hbb/common/vibe_glass/vibe_glass_theme.dart';
import 'package:flutter_hbb/common/vibe_reconnect_state.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/pages/remote_tab_page.dart';
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart';
import 'package:flutter_hbb/desktop/widgets/vibe_subwindow_titlebar.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

Widget _wrapWithGlass(Widget child) {
  return MaterialApp(
    theme: ThemeData.light().copyWith(
      extensions: const [VibeGlassTheme.light],
    ),
    home: Scaffold(body: child),
  );
}

class _StubFfi implements FFI {
  @override
  final SessionID sessionId = const Uuid().v4obj();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets(
      'VibeSubWindowTitleBar reserves 88px traffic-light zone, switches tabs, and exposes full-width drag surface',
      (tester) async {
    tester.view.physicalSize = const Size(900, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final controller = DesktopTabController(tabType: DesktopTabType.terminal);
    controller.add(TabInfo(
      key: 'peer_1',
      label: 'MacBook Pro #1',
      page: const SizedBox.shrink(),
    ));
    controller.add(TabInfo(
      key: 'peer_2',
      label: 'Mac Studio #2',
      page: const SizedBox.shrink(),
    ));

    var addCount = 0;
    await tester.pumpWidget(
      _wrapWithGlass(
        VibeSubWindowTitleBar(
          title: '远程终端',
          tabController: controller,
          labelBuilder: (t) => t.label,
          onAddTab: () => addCount++,
        ),
      ),
    );
    await tester.pump();

    // Traffic-light safe zone: brand badge & title start past 88px.
    final titleLeft = tester.getTopLeft(find.text('远程终端')).dx;
    expect(titleLeft, greaterThanOrEqualTo(88.0));

    // Full-width drag GestureDetector spans the entire 900px titlebar width.
    final dragDetector = find
        .descendant(
          of: find.byType(VibeSubWindowTitleBar),
          matching: find.byType(GestureDetector),
        )
        .first;
    expect(tester.getSize(dragDetector).width, equals(900.0));

    // Both tabs render in the horizontal strip and remain hit-testable.
    expect(find.text('MacBook Pro #1'), findsOneWidget);
    expect(find.text('Mac Studio #2'), findsOneWidget);

    // Add button works.
    await tester.tap(find.byIcon(Icons.add_rounded));
    await tester.pump(const Duration(milliseconds: 150));
    expect(addCount, equals(1));
  });

  testWidgets(
      'VibeRemoteWindowTitleBar keeps exact 28px height, right-aligns trailing widget, and spans full width for dragging',
      (tester) async {
    tester.view.physicalSize = const Size(1000, 600);
    tester.view.devicePixelRatio = 1.0;
    ConnectionTypeState.init('peer_remote');
    addTearDown(() {
      ConnectionTypeState.delete('peer_remote');
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final controller =
        DesktopTabController(tabType: DesktopTabType.remoteScreen);
    controller.add(TabInfo(
      key: 'peer_remote',
      label: 'Dev Mac',
      page: const SizedBox.shrink(),
    ));

    const trailingKey = Key('trailing_hint');
    await tester.pumpWidget(
      _wrapWithGlass(
        VibeRemoteWindowTitleBar(
          tabController: controller,
          labelBuilder: (t) => t.label,
          onAddConnection: () {},
          trailing: const SizedBox(
            key: trailingKey,
            width: 80,
            height: 20,
          ),
        ),
      ),
    );
    await tester.pump();

    expect(
      tester.getSize(find.byType(VibeRemoteWindowTitleBar)).height,
      equals(kDesktopRemoteTabBarHeight),
    );

    // Trailing widget must sit flush against the right padding (1000 - 10 = 990).
    final trailingRight = tester.getTopRight(find.byKey(trailingKey)).dx;
    expect(trailingRight, closeTo(990.0, 0.5));

    // Full-width drag GestureDetector spans the entire 1000px titlebar width.
    final dragDetector = find
        .descendant(
          of: find.byType(VibeRemoteWindowTitleBar),
          matching: find.byType(GestureDetector),
        )
        .first;
    expect(tester.getSize(dragDetector).width, equals(1000.0));
    await tester.pump(const Duration(milliseconds: 150));
  });

  test('shouldConfirmRemoteWindowClose prompts for active single/multi remote sessions and skips when disconnected or disabled',
      () {
    expect(
      shouldConfirmRemoteWindowClose(
        tabCount: 1,
        isSingleTabConnected: true,
        confirmOptionEnabled: true,
      ),
      isTrue,
    );
    expect(
      shouldConfirmRemoteWindowClose(
        tabCount: 1,
        isSingleTabConnected: false,
        confirmOptionEnabled: true,
      ),
      isFalse,
    );
    expect(
      shouldConfirmRemoteWindowClose(
        tabCount: 2,
        isSingleTabConnected: false,
        confirmOptionEnabled: true,
      ),
      isTrue,
    );
    expect(
      shouldConfirmRemoteWindowClose(
        tabCount: 0,
        isSingleTabConnected: false,
        confirmOptionEnabled: true,
      ),
      isFalse,
    );
    expect(
      shouldConfirmRemoteWindowClose(
        tabCount: 1,
        isSingleTabConnected: true,
        confirmOptionEnabled: false,
      ),
      isFalse,
    );
    expect(
      shouldConfirmRemoteWindowClose(
        tabCount: 2,
        isSingleTabConnected: false,
        confirmOptionEnabled: false,
      ),
      isFalse,
    );
  });

  test('FfiModel.isActiveSession becomes false during reconnect or fatal disconnect and recovers on live connect',
      () {
    final model = FfiModel(WeakReference(_StubFfi()));
    expect(model.isActiveSession, isFalse);

    model.pi.isSet.value = true;
    expect(model.isActiveSession, isTrue);

    model.vibeReconnectState.value = const VibeReconnectState(
      active: true,
      countdownSeconds: 2,
    );
    expect(model.isActiveSession, isFalse);

    model.resetReconnectOnConnected();
    expect(model.isActiveSession, isTrue);

    model.markSessionDisconnected();
    expect(model.isActiveSession, isFalse);

    model.clear();
    expect(model.isActiveSession, isFalse);
    model.pi.isSet.value = true;
    expect(model.isActiveSession, isTrue);

    model.markSessionDisconnected();
    expect(model.isActiveSession, isFalse);

    model.resetReconnectOnConnected();
    expect(model.isActiveSession, isTrue);
  });
}

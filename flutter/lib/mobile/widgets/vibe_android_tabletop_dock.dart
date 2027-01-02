import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/vibe_l10n/vibe_l10n.dart';
import 'package:flutter_hbb/mobile/widgets/vibe_ios_virtual_mac_keyboard.dart';

/// Immutable foldable device posture parsed from Android Jetpack WindowManager
/// `postureChanged` events (`spec.md` §3.3 & §3.5 C).
@immutable
class VibeAndroidPostureState {
  const VibeAndroidPostureState({
    required this.isHalfOpened,
    required this.isHorizontalHinge,
    required this.hingeTop,
    required this.hingeBottom,
    required this.hingeLeft,
    required this.hingeRight,
  });

  static const VibeAndroidPostureState flat = VibeAndroidPostureState(
    isHalfOpened: false,
    isHorizontalHinge: true,
    hingeTop: 0.0,
    hingeBottom: 0.0,
    hingeLeft: 0.0,
    hingeRight: 0.0,
  );

  final bool isHalfOpened;
  final bool isHorizontalHinge;
  final double hingeTop;
  final double hingeBottom;
  final double hingeLeft;
  final double hingeRight;

  /// True when the device is folded horizontally into Tabletop (laptop) posture
  /// with a valid positive hinge position splitting upper & lower halves.
  bool get isTabletopActive =>
      isHalfOpened && isHorizontalHinge && hingeTop > 0.0;

  double get hingeHeight => (hingeBottom - hingeTop).clamp(0.0, 64.0);

  factory VibeAndroidPostureState.fromMap(Map<dynamic, dynamic> map) {
    double asDouble(dynamic value) {
      if (value is num) return value.toDouble();
      return double.tryParse(value?.toString() ?? '') ?? 0.0;
    }

    final posture = map['posture']?.toString() ?? 'flat';
    final orientation = map['orientation']?.toString() ?? 'horizontal';
    return VibeAndroidPostureState(
      isHalfOpened: posture == 'halfOpened',
      isHorizontalHinge: orientation == 'horizontal',
      hingeTop: asDouble(map['hingeTop']),
      hingeBottom: asDouble(map['hingeBottom']),
      hingeLeft: asDouble(map['hingeLeft']),
      hingeRight: asDouble(map['hingeRight']),
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is VibeAndroidPostureState &&
        other.isHalfOpened == isHalfOpened &&
        other.isHorizontalHinge == isHorizontalHinge &&
        other.hingeTop == hingeTop &&
        other.hingeBottom == hingeBottom &&
        other.hingeLeft == hingeLeft &&
        other.hingeRight == hingeRight;
  }

  @override
  int get hashCode => Object.hash(
        isHalfOpened,
        isHorizontalHinge,
        hingeTop,
        hingeBottom,
        hingeLeft,
        hingeRight,
      );
}

/// Normalized raw relative pointer event emitted by Android
/// `VibeAndroidInputObserver` (`View.requestPointerCapture()`).
enum VibeAndroidCapturedPointerKind { move, down, up, scroll }

@immutable
class VibeAndroidCapturedPointerEvent {
  const VibeAndroidCapturedPointerEvent({
    required this.kind,
    this.dx = 0.0,
    this.dy = 0.0,
    this.scrollX = 0.0,
    this.scrollY = 0.0,
    this.buttons = 0,
    this.buttonName,
  });

  final VibeAndroidCapturedPointerKind kind;
  final double dx;
  final double dy;
  final double scrollX;
  final double scrollY;
  final int buttons;
  final String? buttonName;

  static VibeAndroidCapturedPointerEvent? fromMap(Map<dynamic, dynamic> map) {
    if (map['type']?.toString() != 'capturedPointer') return null;
    double asDouble(dynamic value) {
      if (value is num) return value.toDouble();
      return double.tryParse(value?.toString() ?? '') ?? 0.0;
    }

    int asInt(dynamic value) {
      if (value is int) return value;
      if (value is num) return value.toInt();
      return int.tryParse(value?.toString() ?? '') ?? 0;
    }

    final event = map['event']?.toString() ?? '';
    return switch (event) {
      'move' => VibeAndroidCapturedPointerEvent(
          kind: VibeAndroidCapturedPointerKind.move,
          dx: asDouble(map['dx']),
          dy: asDouble(map['dy']),
          buttons: asInt(map['buttons']),
        ),
      'down' => VibeAndroidCapturedPointerEvent(
          kind: VibeAndroidCapturedPointerKind.down,
          buttonName: map['button']?.toString(),
        ),
      'up' => VibeAndroidCapturedPointerEvent(
          kind: VibeAndroidCapturedPointerKind.up,
          buttonName: map['button']?.toString(),
        ),
      'scroll' => VibeAndroidCapturedPointerEvent(
          kind: VibeAndroidCapturedPointerKind.scroll,
          scrollX: asDouble(map['scrollX']),
          scrollY: asDouble(map['scrollY']),
        ),
      _ => null,
    };
  }
}

enum VibeAndroidTabletopPanelMode { trackpad, keyboard }

/// Root split-screen layout for Android Foldable Tabletop Mode (`spec.md` §3.5 C)
/// that mounts the upper remote viewport and lower interactive dock inside a
/// [Stack] so shared reconnect cards and full-screen modal sheets (diagnostics,
/// shortcuts, long prompt drawer) render and dismiss cleanly above the split.
class VibeAndroidTabletopLayout extends StatelessWidget {
  const VibeAndroidTabletopLayout({
    super.key,
    required this.topHeight,
    required this.hingeHeight,
    required this.upperChild,
    required this.lowerChild,
    this.overlays = const <Widget>[],
  });

  final double topHeight;
  final double hingeHeight;
  final Widget upperChild;
  final Widget lowerChild;
  final List<Widget> overlays;

  static const Key layoutKey = Key('vibe_android_tabletop_layout');

  @override
  Widget build(BuildContext context) {
    return Stack(
      key: layoutKey,
      fit: StackFit.expand,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: topHeight,
              child: upperChild,
            ),
            if (hingeHeight > 0)
              SizedBox(
                height: hingeHeight,
                child: const ColoredBox(color: Colors.black),
              ),
            Expanded(child: lowerChild),
          ],
        ),
        ...overlays,
      ],
    );
  }
}

/// Lower-screen interactive dock for Android Foldable Tabletop Mode (`spec.md` §3.5 C).
///
/// Renders below the horizontal hinge while the upper half displays the remote
/// desktop canvas. Zero `BackdropFilter` and zero `VibeGlassCard` so remote
/// video remains at 60/120fps.
class VibeAndroidTabletopDock extends StatelessWidget {
  const VibeAndroidTabletopDock({
    super.key,
    required this.mode,
    required this.onSelectMode,
    required this.virtualController,
    required this.onVirtualSendKey,
    required this.onVirtualSendString,
    required this.onTrackpadDelta,
    required this.onTrackpadLeftClick,
    required this.onTrackpadRightClick,
    this.isViewOnly = false,
  });

  final VibeAndroidTabletopPanelMode mode;
  final ValueChanged<VibeAndroidTabletopPanelMode> onSelectMode;
  final VibeIosVirtualMacKeyboardController virtualController;
  final VibeIosVirtualSendKey onVirtualSendKey;
  final VibeIosVirtualSendString onVirtualSendString;
  final ValueChanged<Offset> onTrackpadDelta;
  final VoidCallback onTrackpadLeftClick;
  final VoidCallback onTrackpadRightClick;
  final bool isViewOnly;

  static const Key dockKey = Key('vibe_android_tabletop_dock');
  static const Key trackpadTabKey = Key('vibe_android_tabletop_tab_trackpad');
  static const Key keyboardTabKey = Key('vibe_android_tabletop_tab_keyboard');
  static const Key trackpadSurfaceKey = Key('vibe_android_tabletop_trackpad');

  @override
  Widget build(BuildContext context) {
    final l10n = VibeL10n.of(context);
    return Container(
      key: dockKey,
      color: const Color(0xFF0A0F1A),
      child: SafeArea(
        top: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              height: 40,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: const BoxDecoration(
                border: Border(
                  top: BorderSide(
                    color: Color.fromRGBO(255, 255, 255, 0.12),
                    width: 0.75,
                  ),
                  bottom: BorderSide(
                    color: Color.fromRGBO(255, 255, 255, 0.08),
                    width: 0.75,
                  ),
                ),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.laptop_rounded,
                    size: 15,
                    color: Color.fromRGBO(255, 255, 255, 0.65),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    l10n.androidTabletopModeLabel,
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: Color.fromRGBO(255, 255, 255, 0.75),
                    ),
                  ),
                  const Spacer(),
                  _TabletopTabPill(
                    key: trackpadTabKey,
                    label: l10n.androidTabletopTrackpadTab,
                    selected: mode == VibeAndroidTabletopPanelMode.trackpad,
                    onTap: () =>
                        onSelectMode(VibeAndroidTabletopPanelMode.trackpad),
                  ),
                  const SizedBox(width: 6),
                  _TabletopTabPill(
                    key: keyboardTabKey,
                    label: l10n.androidTabletopKeyboardTab,
                    selected: mode == VibeAndroidTabletopPanelMode.keyboard,
                    onTap: () =>
                        onSelectMode(VibeAndroidTabletopPanelMode.keyboard),
                  ),
                ],
              ),
            ),
            Expanded(
              child: mode == VibeAndroidTabletopPanelMode.keyboard
                  ? SingleChildScrollView(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: VibeIosVirtualMacKeyboard(
                        controller: virtualController,
                        onSendKey: onVirtualSendKey,
                        onSendString: onVirtualSendString,
                      ),
                    )
                  : Padding(
                      padding: const EdgeInsets.all(12),
                      child: GestureDetector(
                        key: trackpadSurfaceKey,
                        behavior: HitTestBehavior.opaque,
                        onPanUpdate: isViewOnly
                            ? null
                            : (details) => onTrackpadDelta(details.delta),
                        onTap: isViewOnly ? null : onTrackpadLeftClick,
                        onLongPress: isViewOnly ? null : onTrackpadRightClick,
                        child: Container(
                          decoration: BoxDecoration(
                            color: const Color.fromRGBO(255, 255, 255, 0.05),
                            borderRadius: BorderRadius.circular(18),
                            border: Border.all(
                              color: const Color.fromRGBO(255, 255, 255, 0.14),
                            ),
                          ),
                          alignment: Alignment.center,
                          child: Icon(
                            Icons.mouse_outlined,
                            size: 26,
                            color: const Color.fromRGBO(255, 255, 255, 0.24),
                          ),
                        ),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TabletopTabPill extends StatelessWidget {
  const _TabletopTabPill({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 28,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: selected
              ? const Color.fromRGBO(255, 255, 255, 0.18)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: selected
                ? const Color.fromRGBO(255, 255, 255, 0.30)
                : const Color.fromRGBO(255, 255, 255, 0.12),
          ),
        ),
        alignment: Alignment.center,
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected
                ? Colors.white
                : const Color.fromRGBO(255, 255, 255, 0.65),
          ),
        ),
      ),
    );
  }
}

import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../../core/keymap.dart';
import '../../core/settings.dart';

/// The pages, zoomable. At their own size they're just the pages: one finger
/// swipes them, and two pinch. Zoomed ([active], which also stops the swipe),
/// one finger pans; a mouse wheel pans too, and a trackpad pinches.
///
/// No mode to turn on: a pinch, or Ctrl (⌘) and the wheel about the pointer,
/// turns zoom on ([onActive]) and — back at 1× — off again.
class MushafZoom extends StatefulWidget {
  final bool active;
  final ValueChanged<bool> onActive;
  final TransformationController controller;

  /// The pages: kept by its key as zoom wraps and unwraps it, so the pager
  /// stays where it was.
  final Widget child;
  const MushafZoom({
    super.key,
    required this.active,
    required this.onActive,
    required this.controller,
    required this.child,
  });

  static const maxScale = 4.0;

  /// Whether the keys held now zoom (Ctrl, unless it's been changed).
  static bool Function() zoomHeld = () =>
      HardwareKeyboard.instance.isControlPressed ||
      HardwareKeyboard.instance.isMetaPressed;

  @override
  State<MushafZoom> createState() => _MushafZoomState();
}

class _MushafZoomState extends State<MushafZoom> {
  TransformationController get _t => widget.controller;

  /// [m], kept to the window: no smaller than it, no gap at an edge.
  Matrix4 _clamp(Matrix4 m, Size size) {
    final s = m.getMaxScaleOnAxis().clamp(1.0, MushafZoom.maxScale);
    final tx = m.getTranslation().x.clamp(size.width * (1 - s), 0.0);
    final ty = m.getTranslation().y.clamp(size.height * (1 - s), 0.0);
    return Matrix4.identity()
      ..translateByDouble(tx, ty, 0, 1)
      ..scaleByDouble(s, s, 1, 1);
  }

  /// By [f], about [global]: the point under it stays under it.
  void _zoomAbout(Offset global, double f) {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null) return;
    final at = box.globalToLocal(global);
    // Kept to 1×–max before moving about the point: past the end the step
    // is nothing, not a shift (clamping the scale after left the shift of
    // the bigger one, and the page slid away at full zoom).
    final now = _t.value.getMaxScaleOnAxis();
    f = (now * f).clamp(1.0, MushafZoom.maxScale) / now;
    if ((f - 1).abs() < 1e-6) return;
    final next = Matrix4.identity()
      ..translateByDouble(at.dx, at.dy, 0, 1)
      ..scaleByDouble(f, f, 1, 1)
      ..translateByDouble(-at.dx, -at.dy, 0, 1)
      ..multiply(_t.value);
    _t.value = _clamp(next, box.size);
    final zoomed = _t.value.getMaxScaleOnAxis() > 1.001;
    if (zoomed != widget.active) widget.onActive(zoomed);
  }

  // ── two fingers on the page at its own size ──

  /// Moved by [by] and zoomed by [f] about [global]. Zoom goes on once
  /// there's some, and stays on until the fingers lift ([_onLift]).
  void _pinchBy(Offset by, Offset global, double f) {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null) return;
    final at = box.globalToLocal(global);
    final now = _t.value.getMaxScaleOnAxis();
    f = (now * f).clamp(1.0, MushafZoom.maxScale) / now;
    _t.value = _clamp(
      Matrix4.identity()
        ..translateByDouble(at.dx, at.dy, 0, 1)
        ..scaleByDouble(f, f, 1, 1)
        ..translateByDouble(by.dx - at.dx, by.dy - at.dy, 0, 1)
        ..multiply(_t.value),
      box.size,
    );
    if (!widget.active && _t.value.getMaxScaleOnAxis() > 1.001) widget.onActive(true);
  }

  final _fingers = <int>{};

  /// The last finger lifted: as good as its own size is its own size, and the
  /// pages swipe again.
  void _onLift(PointerEvent e) {
    _panning = false;
    if (_fingers.remove(e.pointer) && _fingers.isEmpty && _t.value.getMaxScaleOnAxis() < 1.06) {
      _off();
    }
  }

  /// Or a pinch let go of still closing, and come to rest there.
  void _onZoom() {
    if (_fingers.isEmpty && _t.value.getMaxScaleOnAxis() <= 1.001) _off();
  }

  void _off() {
    if (mounted && widget.active) widget.onActive(false);
  }

  void _onSignal(PointerSignalEvent e) {
    if (e is! PointerScrollEvent) return;
    final zoomKey = MushafZoom.zoomHeld();
    if (!zoomKey && !widget.active) return;
    // A trackpad's scrolling, zoomed: the viewer moves the page for that.
    if (!zoomKey && e.kind == PointerDeviceKind.trackpad) return;
    GestureBinding.instance.pointerSignalResolver.register(e, (e) {
      final box = context.findRenderObject() as RenderBox?;
      if (box == null) return;
      final d = (e as PointerScrollEvent).scrollDelta;
      if (zoomKey) {
        _zoomAbout(e.position, d.dy > 0 ? 1 / 1.12 : 1.12);
      } else {
        _t.value = _clamp(
          Matrix4.identity()
            ..translateByDouble(-d.dx, -d.dy, 0, 1)
            ..multiply(_t.value),
          box.size,
        );
      }
    });
  }

  // ── a trackpad: two fingers up and down with the zoom key, or a pinch ──

  double _pinch = 1;

  void _panZoomUpdate(PointerPanZoomUpdateEvent e) {
    if (MushafZoom.zoomHeld()) {
      // As the wheel goes: scrolling up zooms in.
      if (e.panDelta.dy != 0) _zoomAbout(e.position, math.exp(e.panDelta.dy / 150));
    } else if (!widget.active && e.scale != _pinch && _pinch > 0) {
      // (Zoomed, the viewer has the pinch.)
      _zoomAbout(e.position, e.scale / _pinch);
    }
    _pinch = e.scale;
  }

  // ── Ctrl and the wheel's button, dragged: the zoomed page moves ──

  bool _panning = false;

  bool _isPan(PointerDownEvent e) {
    if (e.kind != PointerDeviceKind.mouse) return false;
    final keymap = SettingsScope.maybeOf(context)?.keymap;
    if (keymap != null) return keymap.mouseActionFor(e.buttons) == MouseAction.pan;
    return e.buttons == kMiddleMouseButton && MushafZoom.zoomHeld();
  }

  void _panBy(Offset d) {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null) return;
    _t.value = _clamp(
      Matrix4.identity()
        ..translateByDouble(d.dx, d.dy, 0, 1)
        ..multiply(_t.value),
      box.size,
    );
  }

  // The viewer mustn't also move the page while the zoom key's held.
  bool _held = false;

  bool _onKey(KeyEvent _) {
    final now = MushafZoom.zoomHeld();
    if (now != _held && mounted) setState(() => _held = now);
    return false;
  }

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_onKey);
    _t.addListener(_onZoom);
  }

  @override
  void dispose() {
    _t.removeListener(_onZoom);
    HardwareKeyboard.instance.removeHandler(_onKey);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Inside the viewer, so it's asked before the viewer's own wheel zoom.
    final pages = Listener(
      onPointerDown: (e) {
        if (e.kind != PointerDeviceKind.mouse) _fingers.add(e.pointer);
        _panning = widget.active && _isPan(e);
      },
      onPointerMove: (e) {
        if (_panning) _panBy(e.delta);
      },
      onPointerUp: _onLift,
      onPointerCancel: _onLift,
      onPointerSignal: _onSignal,
      onPointerPanZoomStart: (_) => _pinch = 1,
      onPointerPanZoomUpdate: _panZoomUpdate,
      child: widget.child,
    );
    // Always around them, so a pinch goes on as zoom wraps the pages.
    return RawGestureDetector(
      gestures: {
        PinchRecognizer: GestureRecognizerFactoryWithHandlers<PinchRecognizer>(
            PinchRecognizer.new,
            (r) => r
              // (Zoomed, the viewer has the fingers.)
              ..enabled = (() => !widget.active)
              ..onPinch = _pinchBy),
      },
      child: widget.active ? _viewer(pages) : pages,
    );
  }

  Widget _viewer(Widget pages) {
    return InteractiveViewer(
      transformationController: _t,
      minScale: 1,
      maxScale: MushafZoom.maxScale,
      panEnabled: !_held,
      // The wheel is [_onSignal]'s: left alone it would zoom out here too.
      scaleFactor: double.maxFinite,
      // The wheel's button is the comment's (or, with Ctrl, [_panBy]'s):
      // never the viewer's drag as well.
      child: RawGestureDetector(
        gestures: {
          MiddleButtonClaim: GestureRecognizerFactoryWithHandlers<MiddleButtonClaim>(
              MiddleButtonClaim.new, (_) {}),
        },
        child: pages,
      ),
    );
  }
}

/// Two fingers, from the moment the second is down: before either has moved
/// far enough to be a swipe, and instead of a tap or a hold of the words under
/// them. One finger is never its own; one that's already swiping stays so.
class PinchRecognizer extends OneSequenceGestureRecognizer {
  PinchRecognizer()
      : super(supportedDevices: const {
          PointerDeviceKind.touch,
          PointerDeviceKind.stylus,
          PointerDeviceKind.invertedStylus,
        });

  /// Asked as the first finger comes down.
  bool Function() enabled = () => true;

  /// How far the middle of the fingers moved, where it is (global), and how
  /// much further apart they are, as a factor.
  void Function(Offset by, Offset at, double f)? onPinch;

  final _at = <int, Offset>{};
  bool _pinching = false;

  @override
  bool isPointerAllowed(PointerDownEvent event) =>
      (_at.isNotEmpty || enabled()) && super.isPointerAllowed(event);

  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    _at[event.pointer] = event.position;
    if (_at.length >= 2) {
      _pinching = true;
      resolve(GestureDisposition.accepted);
    }
  }

  /// The fingers' middle, and how far from it they are.
  (Offset, double) _spread() {
    final mid = _at.values.reduce((a, b) => a + b) / _at.length.toDouble();
    return (mid, _at.values.fold(0.0, (d, p) => d + (p - mid).distance) / _at.length);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerMoveEvent && _at.containsKey(event.pointer)) {
      final (was, apart) = _spread();
      _at[event.pointer] = event.position;
      if (!_pinching) return;
      final (now, next) = _spread();
      onPinch?.call(now - was, now, apart > 1 && next > 1 ? next / apart : 1);
    } else if (event is PointerUpEvent || event is PointerCancelEvent) {
      if (!_pinching) resolvePointer(event.pointer, GestureDisposition.rejected);
      _at.remove(event.pointer);
      stopTrackingPointer(event.pointer);
    }
  }

  /// Another's: a swipe under way.
  @override
  void rejectGesture(int pointer) {
    _at.remove(pointer);
    stopTrackingPointer(pointer);
  }

  @override
  void didStopTrackingLastPointer(int pointer) {
    _pinching = false;
    _at.clear();
  }

  @override
  String get debugDescription => 'pinch';
}

/// Wins every press of a mouse's middle button outright, so no drag or
/// scale recogniser (the zoomed viewer's) takes it too. Does nothing with
/// it: what's under the pointer still sees the press, and [Listener]s
/// still see it move.
class MiddleButtonClaim extends OneSequenceGestureRecognizer {
  MiddleButtonClaim()
      : super(allowedButtonsFilter: (b) => b & kMiddleMouseButton != 0);

  @override
  void addAllowedPointer(PointerDownEvent event) {
    if (event.kind != PointerDeviceKind.mouse) return;
    startTrackingPointer(event.pointer, event.transform);
    resolve(GestureDisposition.accepted);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerUpEvent || event is PointerCancelEvent) {
      stopTrackingPointer(event.pointer);
    }
  }

  @override
  void didStopTrackingLastPointer(int pointer) {}

  @override
  String get debugDescription => 'middle button';
}

/// A scroll that stands aside while Ctrl (⌘) is held, so Ctrl and the
/// wheel reach [MushafZoom] rather than scrolling the page under it.
class CtrlYieldsScrollPhysics extends ScrollPhysics {
  const CtrlYieldsScrollPhysics({super.parent});

  @override
  CtrlYieldsScrollPhysics applyTo(ScrollPhysics? ancestor) =>
      CtrlYieldsScrollPhysics(parent: buildParent(ancestor));

  @override
  bool shouldAcceptUserOffset(ScrollMetrics position) {
    if (MushafZoom.zoomHeld()) return false;
    return super.shouldAcceptUserOffset(position);
  }
}

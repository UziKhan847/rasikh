import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../../core/fluency/fluency_store.dart' show FluencyVisual;
import '../../core/marks/marks_model.dart';
import '../../core/tap_longpress.dart';
import '../../data/wasl.dart' show StartVowel;
import '../../ui/fluency_style.dart';
import '../../ui/mark_style.dart';
import '../../ui/wasl_arrow.dart';

/// The connection arrows over an āyah's text, and the vowels to begin with:
/// characters of its words.
class AyahWasl {
  /// (word, letter start, its signs' end, the word reached (the next, or the
  /// same), its letter, its end)
  final List<(int, int, int, int, int, int)> joins;

  /// (word, its alif's start, its end, the vowel)
  final List<(int, int, int, StartVowel)> starts;
  final Color color;
  final double fontSize;
  const AyahWasl(this.joins, this.color, this.fontSize, {this.starts = const []});
}

/// An āyah's words as ONE paragraph, shaped once: the word being recited
/// and the words' marks are painted around the text (rectangles and pattern
/// lines), so a recitation tick or a new mark repaints it without shaping
/// it again — where a widget per word reshaped its word on every change.
/// Taps and holds find their word from where they land.
///
/// [child] (the flow layout's āyah marker) is set inline after the last
/// word, and takes its own taps.
class AyahText extends SingleChildRenderObjectWidget {
  /// One span per word, in order (their styles: tajwīd colours and the
  /// like); a space is set between them.
  final List<InlineSpan> words;

  /// What [words] look like, as a key: when it changes, the paragraph is
  /// shaped anew; otherwise it's only repainted.
  final String textKey;

  /// The word being recited (-1: none), on [highlight].
  final int playWord;
  final Color highlight;

  /// Each word's marks (null: none), drawn with [markPal].
  final List<MarkVisual?> marks;
  final MarkPalette? markPal;

  /// Each word's fluency marks (the Reader's), in [fluencyColor].
  final List<FluencyVisual?> fluency;
  final Color fluencyColor;

  /// The connection arrows, when they're on; [textKey] changes with them.
  final AyahWasl? wasl;

  final void Function(int word) onTap;
  final void Function(int word) onLongPress;

  /// A mouse button pressed on a word, and where on the screen: whether that
  /// was something of its own, and so isn't a tap.
  final bool Function(int word, int buttons, Offset at)? onMouse;
  const AyahText({
    super.key,
    required this.words,
    required this.textKey,
    required this.playWord,
    required this.highlight,
    required this.marks,
    required this.markPal,
    this.fluency = const [],
    this.fluencyColor = const Color(0xFFC27C12),
    this.wasl,
    required this.onTap,
    required this.onLongPress,
    this.onMouse,
    super.child,
  });

  @override
  RenderAyahText createRenderObject(BuildContext context) => RenderAyahText(this);

  @override
  void updateRenderObject(BuildContext context, RenderAyahText renderObject) =>
      renderObject.update(this);
}

class RenderAyahText extends RenderBox
    with RenderObjectWithChildMixin<RenderBox> {
  RenderAyahText(AyahText w) : _w = w {
    _setText(w);
  }

  AyahText _w;
  final TextPainter _tp = TextPainter(textDirection: TextDirection.rtl);

  /// The ink the first word is laid out in (for tests).
  @visibleForTesting
  Color? get debugInk {
    final spans = (_tp.text as TextSpan?)?.children;
    final first = spans?.whereType<TextSpan>().where((t) => (t.text ?? '').trim().isNotEmpty).firstOrNull;
    return first?.style?.color;
  }

  /// The child's place in the text, once laid out.
  Offset _childAt = Offset.zero;

  /// Each word's [start, end) in the paragraph's characters.
  final List<(int, int)> _ranges = [];

  /// Each word's boxes once laid out.
  List<List<Rect>> _boxes = const [];

  /// Paragraphs shaped, for the tests' budgets.
  @visibleForTesting
  static int debugLayouts = 0;

  void _setText(AyahText w) {
    final spans = <InlineSpan>[];
    _ranges.clear();
    var at = 0;
    for (var i = 0; i < w.words.length; i++) {
      if (i > 0) {
        spans.add(const TextSpan(text: ' '));
        at++;
      }
      final n = w.words[i].toPlainText(includeSemanticsLabels: false).length;
      spans.add(w.words[i]);
      _ranges.add((at, at + n));
      at += n;
    }
    // The child's slot: the painter only needs a placeholder there.
    if (w.child != null) {
      spans.add(const TextSpan(text: ' '));
      spans.add(const WidgetSpan(
          child: SizedBox.shrink(), alignment: PlaceholderAlignment.middle));
    }
    _tp.text = TextSpan(children: spans);
  }

  void update(AyahText w) {
    final old = _w;
    _w = w;
    if (w.textKey != old.textKey || (w.child != null) != (old.child != null)) {
      _setText(w);
      markNeedsLayout();
      markNeedsSemanticsUpdate();
    } else if (w.playWord != old.playWord ||
        w.highlight != old.highlight ||
        !_sameMarks(w.marks, old.marks) ||
        !_sameMarks(w.fluency, old.fluency) ||
        w.fluencyColor != old.fluencyColor ||
        w.wasl?.color != old.wasl?.color ||
        w.markPal != old.markPal) {
      markNeedsPaint();
    }
  }

  static bool _sameMarks(List<Object?> a, List<Object?> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// Sizes the child and gives its slot that size.
  void _layoutChild(double maxWidth, {required bool dry}) {
    final c = child;
    if (c == null) return;
    final loose = BoxConstraints(maxWidth: maxWidth);
    final size = dry ? c.getDryLayout(loose) : (c..layout(loose, parentUsesSize: true)).size;
    _tp.setPlaceholderDimensions(
        [PlaceholderDimensions(size: size, alignment: PlaceholderAlignment.middle)]);
  }

  @override
  void performLayout() {
    if (kDebugMode) debugLayouts++;
    _layoutChild(constraints.maxWidth, dry: false);
    _tp.layout(maxWidth: constraints.maxWidth);
    size = constraints.constrain(Size(constraints.maxWidth, _tp.height));
    if (child != null) {
      final slot = _tp.inlinePlaceholderBoxes;
      _childAt = slot == null || slot.isEmpty
          ? Offset.zero
          : Offset(slot.first.left, slot.first.top);
    }
    _boxes = [
      for (final (a, b) in _ranges)
        [
          for (final box in _tp.getBoxesForSelection(TextSelection(baseOffset: a, extentOffset: b)))
            box.toRect(),
        ],
    ];
    _arcs = _w.wasl == null ? const [] : _waslArcs(_w.wasl!);
    _vowels = _w.wasl == null ? const [] : _startVowels(_w.wasl!);
  }

  List<WaslArc> _arcs = const [];

  /// The connection arrows, as drawn (tests).
  @visibleForTesting
  List<WaslArc> get debugArcs => _arcs;

  /// How many there should be (tests).
  @visibleForTesting
  int get debugJoins => _w.wasl?.joins.length ?? 0;

  List<(Offset, StartVowel)> _vowels = const [];

  /// The vowels to begin with, as drawn (tests).
  @visibleForTesting
  List<(Offset, StartVowel)> get debugVowels => _vowels;

  List<(Offset, StartVowel)> _startVowels(AyahWasl wasl) {
    if (wasl.starts.isEmpty) return const [];
    final fs = wasl.fontSize, lines = _tp.computeLineMetrics();
    return [
      for (final (w, a, b, v) in wasl.starts)
        if (w < _ranges.length)
          if (_underLetter(w, a, b, lines, fs, last: false) case (final at, final line))
            // Over the alif and the waṣl's sign on it, or under it.
            (Offset(at.dx, lines[line].baseline + fs * (v == StartVowel.kasra ? .2 : -1.12)), v),
    ];
  }

  // How far letters and their signs reach below the line, in em: running
  // text tells only its letters' widths.
  static const _tails = 'جحخعغىيیصضسشنقلم', _always = 'رزوؤ';
  static const _below = '\u0650\u064d\u0656\u08f2\u06ed\u0655';

  /// Word [w]'s characters [a, b): the middle of their box, below their ink.
  (Offset, int)? _underLetter(int w, int a, int b, List<LineMetrics> lines, double fs,
      {required bool last}) {
    final at = _ranges[w].$1;
    var boxes = _tp.getBoxesForSelection(TextSelection(baseOffset: at + a, extentOffset: at + b));
    // (No box for a letter without all that's on it: هِۗ with its stop's sign.)
    for (var e = at + b + 1; boxes.isEmpty && e <= _ranges[w].$2; e++) {
      boxes = _tp.getBoxesForSelection(TextSelection(baseOffset: at + a, extentOffset: e));
    }
    if (boxes.isEmpty) return null;
    final r = boxes.first.toRect();
    final text = _tp.plainText.substring(at + a, at + b);
    var line = 0;
    while (line < lines.length - 1 &&
        r.center.dy > lines[line].baseline + lines[line].descent) {
      line++;
    }
    final tail = _always.contains(text[0]) || last && _tails.contains(text[0]);
    final low = (tail ? .38 : .04) + (text.split('').any(_below.contains) ? .24 : 0);
    return (Offset(r.center.dx, lines[line].baseline + fs * (low + .1)), line);
  }

  List<WaslArc> _waslArcs(AyahWasl wasl) {
    final fs = wasl.fontSize;
    final lines = _tp.computeLineMetrics();
    final out = <WaslArc>[];
    for (final (w, a, b, w2, c, d) in wasl.joins) {
      if (w2 >= _ranges.length) continue;
      final end = _ranges[w].$2 - _ranges[w].$1;
      final from = _underLetter(w, a, b, lines, fs, last: b >= end);
      var to = _underLetter(w2, c, d, lines, fs, last: false);
      if (from == null || to == null) continue;
      // Below the kasrah to begin with, where that's shown too.
      if (w2 != w && wasl.starts.any((s) => s.$1 == w2 && s.$4 == StartVowel.kasra)) {
        final (at, line) = to;
        to = (Offset(at.dx, math.max(at.dy, lines[line].baseline + fs * .42)), line);
      }
      double low(Offset p, int line) =>
          math.max(p.dy + fs * .12, lines[line].baseline + fs * .55);
      if (from.$2 == to.$2) {
        out.add(WaslArc(from.$1, to.$1, low: math.max(low(from.$1, from.$2), low(to.$1, to.$2))));
        continue;
      }
      // Over the line's end: out at its left edge, and in from the next's right.
      final l = lines[from.$2], m = lines[to.$2];
      out
        ..add(WaslArc(from.$1, null, low: low(from.$1, from.$2), edge: l.left - fs * .15))
        ..add(WaslArc(null, to.$1, low: low(to.$1, to.$2), edge: m.left + m.width + fs * .15));
    }
    return out;
  }

  /// The text's offset in the box: right-aligned, as Arabic runs.
  Offset get _origin => Offset(size.width - _tp.width, 0);

  @override
  void paint(PaintingContext context, Offset offset) {
    final canvas = context.canvas;
    final o = offset + _origin;
    final mp = _w.markPal;
    for (var i = 0; i < _boxes.length; i++) {
      final v = i < _w.marks.length ? _w.marks[i] : null;
      final on = i == _w.playWord;
      if (!on && (v == null || mp == null)) continue;
      for (final r in _boxes[i]) {
        final box = r.shift(o).inflate(2);
        if (on) {
          canvas.drawRRect(RRect.fromRectAndRadius(box, const Radius.circular(8)),
              Paint()..color = _w.highlight);
        }
        if (v != null && mp != null) {
          canvas.drawRRect(RRect.fromRectAndRadius(box, const Radius.circular(6)),
              Paint()..color = mp.colorFor(v).withValues(alpha: mp.tintAlpha));
        }
      }
    }
    _tp.paint(canvas, o);
    if (_w.wasl case final wasl?) {
      for (final a in _arcs) {
        paintWaslArc(canvas, o, a, wasl.color, wasl.fontSize);
      }
      for (final (at, v) in _vowels) {
        paintStartVowel(canvas, o + at, v, wasl.color, wasl.fontSize);
      }
    }
    if (child case final c?) context.paintChild(c, o + _childAt);
    // A word's box is a line of text tall; its font size, about half.
    var endDrawn = false;
    for (var i = 0; i < _boxes.length && i < _w.fluency.length; i++) {
      final v = _w.fluency[i];
      final drawn = endDrawn;
      endDrawn = false;
      if (v == null || _boxes[i].isEmpty) continue;
      final r = _boxes[i].first.shift(o);
      Rect? to;
      if (v.pairStart && i + 1 < _boxes.length && _boxes[i + 1].isNotEmpty) {
        final n = _boxes[i + 1].first.shift(o);
        if ((n.center.dy - r.center.dy).abs() < r.height / 2) {
          to = n;
          endDrawn = true;
        }
      }
      paintFluency(canvas, r, v,
          fs: r.height * .5, color: _w.fluencyColor, pairTo: to, endDrawn: drawn);
    }
    if (mp == null) return;
    for (var i = 0; i < _boxes.length && i < _w.marks.length; i++) {
      final v = _w.marks[i];
      if (v == null) continue;
      for (final r in _boxes[i]) {
        final box = r.shift(o);
        paintMarkLine(canvas, Offset(box.left + 2, box.bottom - 2), box.width - 4, v, mp);
        paintBreathSigns(canvas, v, mp,
            left: box.left,
            right: box.right,
            top: box.top + 1,
            size: (box.height * .26).clamp(8.0, 18.0));
      }
    }
  }

  /// Word [w]'s middle, in this box (tests tap it).
  @visibleForTesting
  Offset? wordCenter(int w) =>
      w < _boxes.length && _boxes[w].isNotEmpty ? _boxes[w].first.center + _origin : null;

  // ── taps ──

  TapAndLongPressGestureRecognizer? _recognizer;
  int? _down;

  /// The word under [p] (or the nearest on its line).
  int? _wordAt(Offset p) {
    final q = p - _origin;
    for (var i = 0; i < _boxes.length; i++) {
      for (final r in _boxes[i]) {
        if (r.inflate(3).contains(q)) return i;
      }
    }
    final c = _tp.getPositionForOffset(q).offset;
    for (var i = 0; i < _ranges.length; i++) {
      if (c >= _ranges[i].$1 && c <= _ranges[i].$2) return i;
    }
    return null;
  }

  @override
  bool hitTestSelf(Offset position) => true;

  /// The child's box, in this box.
  Rect? get _childRect =>
      child == null ? null : (_origin + _childAt) & child!.size;

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    final c = child;
    if (c == null) return false;
    return result.addWithPaintOffset(
      offset: _origin + _childAt,
      position: position,
      hitTest: (result, p) => c.hitTest(result, position: p),
    );
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) =>
      transform.translateByDouble(_origin.dx + _childAt.dx, _origin.dy + _childAt.dy, 0, 1);

  @override
  void handleEvent(PointerEvent event, covariant BoxHitTestEntry entry) {
    if (event is! PointerDownEvent) return;
    // The child takes its own taps.
    if (_childRect?.contains(event.localPosition) ?? false) return;
    _down = _wordAt(event.localPosition);
    if (_down == null) return;
    if (event.kind == PointerDeviceKind.mouse &&
        (_w.onMouse?.call(_down!, event.buttons, event.position) ?? false)) {
      return;
    }
    (_recognizer ??= TapAndLongPressGestureRecognizer(
      onTap: () {
        final w = _down;
        if (w != null) _w.onTap(w);
      },
      onLongPress: () {
        final w = _down;
        if (w != null) _w.onLongPress(w);
      },
    ))
        .addPointer(event);
  }

  @override
  void detach() {
    _recognizer?.dispose();
    _recognizer = null;
    super.detach();
  }

  @override
  void dispose() {
    _tp.dispose();
    super.dispose();
  }

  @override
  double computeMinIntrinsicHeight(double width) {
    _layoutChild(width, dry: true);
    _tp.layout(maxWidth: width);
    return _tp.height;
  }

  @override
  double computeMaxIntrinsicHeight(double width) => computeMinIntrinsicHeight(width);

  @override
  void describeSemanticsConfiguration(SemanticsConfiguration config) {
    super.describeSemanticsConfiguration(config);
    config
      ..label = _tp.plainText
      ..textDirection = TextDirection.rtl;
  }
}

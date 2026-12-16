import 'dart:math' as math;

import 'package:flutter/rendering.dart';

/// A connection arrow under the words, right to left: from the last letter
/// read to the next one read past a hamzat al-waṣl. Where the line breaks
/// between them, one end is missing: the arrow runs out at the line's edge,
/// or comes in from it.
class WaslArc {
  /// Under the letter it leaves, and the one it reaches.
  final Offset? from, to;

  /// The line's edge, for the end that's on another line.
  final double edge;

  /// How far down the arc may and should go.
  final double low;
  const WaslArc(this.from, this.to, {required this.low, this.edge = 0});
}

void paintWaslArc(Canvas canvas, Offset o, WaslArc a, Color color, double fs) {
  final paint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = (fs * .05).clamp(1.0, 3.5)
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round
    ..color = color;
  final p = Path();
  Offset? tip, before;
  if (a.from case final s?) {
    if (a.to case final e?) {
      // Lowest in the middle, at [low].
      final y = (8 * a.low - s.dy - e.dy) / 6;
      final w = s.dx - e.dx;
      p.moveTo(s.dx, s.dy);
      before = Offset(e.dx + w * .12, y);
      p.cubicTo(s.dx - w * .12, y, before.dx, before.dy, e.dx, e.dy);
      tip = e;
    } else {
      p.moveTo(s.dx, s.dy);
      p.quadraticBezierTo(s.dx - (s.dx - a.edge) * .3, a.low, a.edge, a.low);
    }
  } else {
    final e = tip = a.to!;
    p.moveTo(a.edge, a.low);
    before = Offset(e.dx + (a.edge - e.dx) * .3, a.low);
    p.quadraticBezierTo(before.dx, before.dy, e.dx, e.dy);
  }
  if (tip != null && before != null) {
    // An open head, along the way the arc comes in.
    final back = (before - tip).direction, r = fs * .17;
    for (final t in const [-.55, .55]) {
      p.moveTo(tip.dx, tip.dy);
      p.lineTo(tip.dx + r * math.cos(back + t), tip.dy + r * math.sin(back + t));
    }
  }
  canvas.drawPath(p.shift(o), paint);
}

/// The arrows' button: a letter, one passed over, and the next, with the
/// arrow under them.
class WaslIconPainter extends CustomPainter {
  final Color color;
  const WaslIconPainter(this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final u = size.width / 22;
    void letter(double x, double alpha) => canvas.drawLine(
        Offset(x * u, 1.5 * u),
        Offset(x * u, 11 * u),
        Paint()
          ..strokeWidth = 2 * u
          ..strokeCap = StrokeCap.round
          ..color = color.withValues(alpha: alpha));
    letter(18, 1);
    letter(11, .4);
    letter(4, 1);
    paintWaslArc(
        canvas,
        Offset.zero,
        WaslArc(Offset(18 * u, 14 * u), Offset(4 * u, 14 * u), low: 20.5 * u),
        color,
        25 * u);
  }

  @override
  bool shouldRepaint(WaslIconPainter old) => old.color != color;
}

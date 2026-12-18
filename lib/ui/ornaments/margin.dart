import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import 'art.dart';
import 'surah_headers.dart' show fillBoxes;

/// Each lantern's window (where its text goes), as fractions of its box;
/// a white-filled paper fills it.
const _windows = {
  'lantern1': Rect.fromLTRB(.146, .601, .841, .944),
  'lantern2': Rect.fromLTRB(.164, .386, .848, .612),
  'lantern3': Rect.fromLTRB(.058, .336, .946, .664),
};

/// A lantern in the Madani muṣḥaf's margin (where a ḥizb quarter starts):
/// [kind] 'lantern1' (a lantern over a box) or 'lantern2' (a box between
/// two knots), [width] wide, its [text] (one line or more) in its window.
/// It's drawn in [ink] — black on a light page, as printed, never in a
/// colour — and [fill] fills its window on white-filled papers.
class MarginLantern extends StatelessWidget {
  final String kind;
  final double width;
  final String text;
  final Color ink;
  final Color? fill;

  /// The text's colour, when not the lantern's own [ink].
  final Color? textColor;

  /// The text's own style (its colour aside), set at its size — shrunk
  /// only to fit — rather than filling the window in Naskh.
  final TextStyle? textStyle;
  const MarginLantern({
    super.key,
    required this.kind,
    required this.width,
    required this.text,
    required this.ink,
    this.fill,
    this.textColor,
    this.textStyle,
  });

  @override
  Widget build(BuildContext context) {
    final art = switch (kind) {
      'lantern2' => ClassicArt.lantern2,
      'lantern3' => ClassicArt.lantern3,
      _ => ClassicArt.lantern1,
    };
    final win = _windows[kind] ?? _windows['lantern1']!;
    final h = width / art.ratio;
    // A little inside the window's rule.
    final pad = width * .06;
    return SizedBox(
      width: width,
      height: h,
      child: CustomPaint(
        painter: _LanternPainter(art, win, ink, fill,
            // The rail's is small and never zoomed: its lines are under a
            // pixel on an ordinary screen.
            dpr: kind == 'lantern3' ? MediaQuery.devicePixelRatioOf(context) : null),
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            win.left * width + pad,
            win.top * h + pad,
            (1 - win.right) * width + pad,
            (1 - win.bottom) * h + pad,
          ),
          child: FittedBox(
            fit: textStyle == null ? BoxFit.contain : BoxFit.scaleDown,
            child: Text(
              text,
              textAlign: TextAlign.center,
              textDirection: TextDirection.rtl,
              style: (textStyle ??
                      const TextStyle(
                        fontFamily: 'NotoNaskhArabic',
                        fontSize: 12,
                        height: 1.25,
                        fontWeight: FontWeight.w600,
                      ))
                  .copyWith(color: textColor ?? ink),
            ),
          ),
        ),
      ),
    );
  }
}

class _LanternPainter extends CustomPainter {
  final ClassicArt art;
  final Rect window;
  final Color ink;
  final Color? fill;

  /// Set: drawn from a smooth image made for this many pixels to the point
  /// ([_smooth]), not as paths.
  final double? dpr;
  _LanternPainter(this.art, this.window, this.ink, this.fill, {this.dpr});

  @override
  void paint(Canvas canvas, Size size) {
    final r = Offset.zero & size;
    if (fill != null) fillBoxes(canvas, r, [window], fill!);
    final dpr = this.dpr;
    if (dpr == null) return art.paint(canvas, r, ink);
    final w = (size.width * dpr).round(), h = (size.height * dpr).round();
    if (w < 1 || h < 1) return;
    // On whole pixels, so it isn't blurred.
    final m = canvas.getTransform();
    double snap(double at) => (at * dpr).round() / dpr - at;
    canvas.drawImageRect(
      _smooth(art, ink, w, h),
      Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
      Rect.fromLTWH(snap(m[12]), snap(m[13]), w / dpr, h / dpr),
      Paint()..filterQuality = FilterQuality.low,
    );
  }

  static final _images = <(ClassicArt, Color, int, int), ui.Image>{};

  /// [art] in [ink], [w] × [h] pixels. A window drawn without smoothing
  /// drops lines thinner than a pixel (they fall between two): this is
  /// drawn four times the size, its lines at least a pixel thick, and
  /// halved twice.
  static ui.Image _smooth(ClassicArt art, Color ink, int w, int h) {
    final key = (art, ink, w, h);
    final kept = _images.remove(key);
    if (kept != null) return _images[key] = kept;
    const up = 4;
    ui.Image draw(int w, int h, void Function(Canvas c, Rect r) paint) {
      final rec = ui.PictureRecorder();
      final r = Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble());
      paint(Canvas(rec, r), r);
      final pic = rec.endRecording();
      final image = pic.toImageSync(w, h);
      pic.dispose();
      return image;
    }

    final scale = w * up / art.width;
    final more = up - _rule * scale;
    var image = draw(w * up, h * up, (c, r) {
      // Room at the edges for the thicker lines.
      final box = more > 0 ? r.deflate(more / 2) : r;
      art.paint(c, box, ink);
      if (more <= 0) return;
      c
        ..translate(box.left, box.top)
        ..scale(box.width / art.width, box.height / art.height);
      final line = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = more / scale
        ..color = ink;
      for (final p in art.paths) {
        c.drawPath(p, line);
      }
    });
    for (var f = up ~/ 2; f >= 1; f ~/= 2) {
      final big = image;
      image = draw(
          w * f,
          h * f,
          (c, r) => c.drawImageRect(
              big,
              Rect.fromLTWH(0, 0, big.width.toDouble(), big.height.toDouble()),
              r,
              Paint()..filterQuality = FilterQuality.low));
      big.dispose();
    }
    if (_images.length >= 8) _images.remove(_images.keys.first)!.dispose();
    return _images[key] = image;
  }

  /// How thick the lantern's lines are, in its own units.
  static const _rule = .32;

  @override
  bool shouldRepaint(_LanternPainter o) =>
      o.art != art || o.ink != ink || o.fill != fill || o.dpr != dpr;
}

/// A line of the page's details outside its frame, running along it:
/// upright above and below the frame, turned on its side beside it
/// ([quarterTurns] 1 or 3, so it reads from the frame's top or bottom).
class EdgeLabel extends StatelessWidget {
  final String text;
  final double size;
  final Color color;
  final int quarterTurns;
  final String? fontFamily;
  const EdgeLabel({
    super.key,
    required this.text,
    required this.size,
    required this.color,
    this.quarterTurns = 0,
    this.fontFamily,
  });

  @override
  Widget build(BuildContext context) {
    final t = Text(
      text,
      maxLines: 1,
      softWrap: false,
      textDirection: TextDirection.rtl,
      style: TextStyle(
        fontFamily: fontFamily ?? 'NotoNaskhArabic',
        fontSize: size,
        height: 1.3,
        color: color,
      ),
    );
    return quarterTurns == 0 ? t : RotatedBox(quarterTurns: quarterTurns, child: t);
  }
}

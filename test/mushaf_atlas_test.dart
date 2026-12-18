import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:rasikh/data/mushaf.dart';
import 'package:rasikh/data/mushaf_atlas.dart';
import 'package:rasikh/data/quran.dart';
import 'package:rasikh/screens/mushaf/mushaf_line.dart';
import 'package:rasikh/ui/tajwid_colors.dart';

import 'shots/shots_test.dart' show loadFonts;
import 'test_support.dart';

/// The glyph atlas (tool/mushaf_atlas/gen_atlas.py) draws the muṣḥaf's
/// lines: the Madani set justified by digitalkhatt's engine, the Indo-Pak
/// as the text path would (same token positions, baseline, justification)
/// — and adds tajwīd colours letter by letter.
const _ink = Color(0xFF111111);
const _accent = Color(0xFF00AA00);

MushafLineSpec _spec(
  String script,
  int page,
  int index, {
  double fs = 22,
  double targetW = 380,
  List<Color>? tajwid,
  int playAyah = -1,
  int playWord = -1,
  MushafLine? line,
}) {
  final lines = MushafRepo.pageSync(script, page)!;
  return MushafLineSpec(
    script: script,
    page: page,
    index: index,
    line: line ?? lines[index],
    fontSize: fs,
    slotH: fs * 1.8,
    targetW: targetW,
    ink: _ink,
    accent: _accent,
    strongBg: const Color(0x3300AA00),
    verseBg: const Color(0x1100AA00),
    tajwid: tajwid,
    playAyah: playAyah,
    playWord: playWord,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await loadFonts();
    await QuranRepo.meta();
    await loadMushaf('uthmani');
    await loadMushaf('indopak');
  });

  test('both scripts load an atlas built from their text', () {
    for (final script in ['uthmani', 'indopak']) {
      final a = MushafAtlas.of(script);
      expect(a, isNotNull, reason: script);
      expect(a!.tokenWord.length, MushafRepo.tokensSync(script).length);
      expect(a.tiers.first.images, isNotNull);
    }
  });

  test('the Madani lines come justified: a page\'s full lines fill the measure, '
      'its narrow ones keep their width', () {
    final atlas = MushafAtlas.of('uthmani')!;
    expect(atlas.justified, isTrue);
    expect(MushafAtlas.of('indopak')!.justified, isFalse);
    // (Pages 1–2: their circle, below.)
    for (final page in [3, 50, 300, 604]) {
      final lines = MushafRepo.pageSync('uthmani', page)!;
      final text = [for (var i = 0; i < lines.length; i++) if (lines[i].isText) i];
      // Each line as set, unstretched; the page's measure is its widest.
      final natural = {
        for (final i in text) i: buildAtlasLine(_spec('uthmani', page, i, targetW: 1e6), atlas, 0).width,
      };
      final measure = natural.values.reduce((a, b) => a > b ? a : b);
      var full = 0;
      for (final i in text) {
        final drawn = buildAtlasLine(_spec('uthmani', page, i, targetW: measure), atlas, 0);
        final where = 'p.$page line $i';
        if (natural[i]! >= measure * .97) {
          full++;
          expect(drawn.width, closeTo(measure, 1.5), reason: where);
          expect(natural[i]!, greaterThan(measure * .98), reason: '$where: set near the measure');
        } else {
          expect(drawn.width, closeTo(natural[i]!, .01), reason: '$where: not stretched');
        }
        expect(drawn.boxes.length, lines[i].words.length, reason: where);
        // Right to left. A word may tuck a little under the next, as
        // DigitalKhatt sets them (boxes are each word's ink), and on a
        // narrowed line an āyah frame keeps its full width between squeezed
        // words: never by more than 0.3 em.
        final fs = _spec('uthmani', page, i).fontSize;
        for (var k = 1; k < drawn.boxes.length; k++) {
          expect(drawn.boxes[k].$2, lessThanOrEqualTo(drawn.boxes[k - 1].$1 + fs * .3),
              reason: '$where token $k: right to left');
          expect(drawn.boxes[k].$1, lessThan(drawn.boxes[k - 1].$1), reason: '$where token $k: in order');
        }
      }
      // Bar the last page's short sūrahs, all but a sūrah's last line
      // fill it.
      if (page < 600) expect(full, greaterThan(text.length - 3), reason: 'p.$page');
    }
  });

  test('a line written smaller is drawn at its size, across and down, its '
      'boxes with it; re-wrapped onto a card, its words are full size', () {
    final atlas = MushafAtlas.of('uthmani')!;
    var smaller = 0;
    for (final page in [41, 156, 251, 293, 511]) {
      final lines = MushafRepo.pageSync('uthmani', page)!;
      for (final (i, l) in lines.indexed) {
        final q = l.isText ? atlas.squeeze[l.firstTok] : null;
        if (q == null) continue;
        expect(q.$1, l.words.length, reason: 'p.$page line $i');
        final d = buildAtlasLine(_spec('uthmani', page, i, targetW: 1e6), atlas, 0);
        expect(d.geometry.squeeze, q.$2);
        expect(d.geometry.squeezeY, q.$3);
        // Never more than a little smaller, and narrowed no less than that.
        expect(q.$3, inInclusiveRange(.85, 1.0));
        expect(q.$2, lessThanOrEqualTo(q.$3 + 1e-3));
        expect(d.boxes.first.$2, closeTo(d.width, .01));
        if (q.$3 < 1) smaller++;
      }
    }
    expect(smaller, greaterThan(5));
  });

  test('the opening pages are set as DigitalKhatt sets them in the New Madani '
      'layout: row 4 widest, one block on both pages', () {
    final atlas = MushafAtlas.of('uthmani')!;
    double width(int page, int row) => buildAtlasLine(
            _spec('uthmani', page, row, targetW: 1e6), atlas, 0)
        .width;
    // Each row's share of the widest, from DigitalKhatt's atlas
    // (tool/mushaf_atlas/from_dk_atlas.py; its line-width table).
    const fatihah = [.619, .773, .980, 1.0, .953, .751, .450];
    const baqarah = [.787, .997, 1.020, .972, .759, .456];
    final widest = width(1, 4);
    for (var i = 0; i < 7; i++) {
      expect(width(1, i + 1) / widest, closeTo(fatihah[i], .012), reason: 'Fātiḥah ${i + 1}');
    }
    for (var i = 0; i < 6; i++) {
      expect(width(2, i + 2) / widest, closeTo(baqarah[i], .012), reason: 'Baqarah ${i + 2}');
    }
  });

  test('al-Baqarah\'s basmala is al-Fātiḥah\'s words, without the number; '
      'nowhere else', () {
    final atlas = MushafAtlas.of('uthmani')!;
    final b = MushafRepo.openingBasmala('uthmani', 2)!;
    final first = MushafRepo.pageSync('uthmani', 1)![1];
    expect(b.isText, isTrue);
    expect(b.words.any((w) => w.isMarker), isFalse);
    expect(b.words.length, first.words.length - 1);
    expect(b.firstTok, first.firstTok);
    // Fātiḥah's first row without its number: .565 of the widest row.
    final w = buildAtlasLine(
            _spec('uthmani', 2, 1, targetW: 1e6, line: b), atlas, 0)
        .width;
    final widest = buildAtlasLine(_spec('uthmani', 1, 4, targetW: 1e6), atlas, 0).width;
    expect(w / widest, closeTo(.565, .02));
    expect(MushafRepo.openingBasmala('uthmani', 3), isNull);
    expect(MushafRepo.openingBasmala('indopak', 2), isNull);
  });

  test('Indo-Pak closes its spaces to fit the page\'s longest line, never past '
      'half; Madani\'s are never closed', () {
    final atlas = MushafAtlas.of('indopak')!;
    const w = 370.0;
    var closed = 0;
    for (final page in [3, 30, 31, 100, 300]) {
      final lines = MushafRepo.pageSync('indopak', page)!;
      final fs = w / MushafGeometry.widestEm('indopak', page, lines);
      for (var i = 0; i < lines.length; i++) {
        if (!lines[i].isText) continue;
        final l = buildAtlasLine(_spec('indopak', page, i, fs: fs, targetW: w), atlas, 0);
        expect(l.width, lessThanOrEqualTo(w + 1), reason: 'p.$page line $i');
        expect(l.gapExtra, greaterThanOrEqualTo(-.1 * fs - 1e-6), reason: 'p.$page line $i');
        if (l.gapExtra < 0) closed++;
      }
    }
    expect(closed, greaterThan(0));
    final madani = MushafAtlas.of('uthmani')!;
    final lines = MushafRepo.pageSync('uthmani', 50)!;
    for (var i = 0; i < lines.length; i++) {
      if (!lines[i].isText) continue;
      final l = buildAtlasLine(_spec('uthmani', 50, i, targetW: 200), madani, 0);
      expect(l.gapExtra, greaterThanOrEqualTo(0));
    }
  });

  test('a line is laid out once: another size, a mark or a tick reuses its '
      'geometry and only recolours it', () {
    final atlas = MushafAtlas.of('uthmani')!;
    final a = buildAtlasLine(_spec('uthmani', 50, 3), atlas, 0);
    final bigger = buildAtlasLine(_spec('uthmani', 50, 3, fs: 33, targetW: 570), atlas, 0);
    final line = MushafRepo.pageSync('uthmani', 50)![3];
    final w = line.words.firstWhere((w) => !w.isMarker);
    final ticked = buildAtlasLine(
        _spec('uthmani', 50, 3, playAyah: w.ayah, playWord: w.wordIdx), atlas, 0);
    expect(identical(a.geometry, bigger.geometry), isTrue, reason: 'resized');
    expect(identical(a.geometry, ticked.geometry), isTrue, reason: 'a tick');
    expect(bigger.width, closeTo(a.width * 33 / 22, .5));
  });

  test('atlas lines match the text path: positions, width, baseline', () {
    for (final (script, pages) in [
      ('indopak', [3, 50, 300]),
    ]) {
      final atlas = MushafAtlas.of(script)!;
      for (final page in pages) {
        final lines = MushafRepo.pageSync(script, page)!;
        for (var i = 0; i < lines.length; i++) {
          if (!lines[i].isText) continue;
          final spec = _spec(script, page, i);
          final text = MushafLineCache.get(spec);
          final drawn = buildAtlasLine(spec, atlas, 0);
          final where = '$script p.$page line $i';
          expect(drawn.width, closeTo(text.width, 1.5), reason: where);
          expect(drawn.baseline, closeTo(text.baseline, 0.75), reason: where);
          expect(drawn.boxes.length, text.boxes.length, reason: where);
          for (var k = 0; k < text.boxes.length; k++) {
            final (tl, tr) = text.boxes[k];
            final (al, ar) = drawn.boxes[k];
            expect(al, closeTo(tl, 1.5), reason: '$where token $k left');
            expect(ar, closeTo(tr, 1.5), reason: '$where token $k right');
          }
        }
      }
    }
  });

  test('tajwīd colours single letters; the recited word stays in accent', () {
    final atlas = MushafAtlas.of('uthmani')!;
    final colors = tajwidColorsForDark(false);
    // Find a line on page 50 with tajwīd on some, not all, of a word.
    final lines = MushafRepo.pageSync('uthmani', 50)!;
    var found = false;
    for (var i = 0; i < lines.length && !found; i++) {
      if (!lines[i].isText) continue;
      final on = buildAtlasLine(
        _spec('uthmani', 50, i, tajwid: colors),
        atlas,
        0,
      );
      final off = buildAtlasLine(_spec('uthmani', 50, i), atlas, 0);
      for (var k = 0; k < on.glyphColors.length; k++) {
        final g = on.glyphColors[k];
        final ruled = g.where((c) => c != _ink).toList();
        if (ruled.isEmpty || ruled.length == g.length) continue;
        found = true;
        expect(ruled.every(colors.contains), isTrue);
        expect(off.glyphColors[k].every((c) => c == _ink), isTrue);
        // Recited: the whole word in the accent colour, no tajwīd.
        final w = lines[i].words[k];
        if (w.isMarker) continue;
        final playing = buildAtlasLine(
          _spec(
            'uthmani',
            50,
            i,
            tajwid: colors,
            playAyah: w.ayah,
            playWord: w.wordIdx,
          ),
          atlas,
          0,
        );
        expect(playing.glyphColors[k].every((c) => c == _accent), isTrue);
        break;
      }
    }
    expect(found, isTrue, reason: 'no partly-coloured word on page 50');
  });

  test('a large page draws from the larger glyphs', () {
    final atlas = MushafAtlas.of('uthmani')!;
    expect(atlas.tierFor(50), 0);
    expect(atlas.tierFor(140), atlas.tiers.length - 1);
  });

  testWidgets('without the atlas the line is shaped as text', (tester) async {
    MushafAtlas.debugDisabled = true;
    addTearDown(() => MushafAtlas.debugDisabled = false);
    tester.view.physicalSize = const Size(420, 200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: MushafLineView(
            handlers: MushafTapHandlers(),
            spec: _spec('uthmani', 50, 3),
          ),
        ),
      ),
    );
    final r = tester.renderObject<RenderMushafLine>(
      find.byType(MushafLineView),
    );
    expect(r.laidLine, isA<LaidLine>());
    MushafLineScheduler.reset(); // the text path's background shaping
  });

  test('the phone spread\'s compact page chrome leaves more room', () {
    const avail = Size(380, 380);
    Size box(bool compact) => MushafGeometry.pageBox(
      avail,
      'uthmani',
      look: MushafLook.framed,
      header: true,
      page: 50,
      compact: compact,
    );
    expect(box(true).width, greaterThan(box(false).width));
  });
}

import 'dart:async';
import 'dart:ui' as ui;
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:rasikh/core/marks/word_ref.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:rasikh/core/l10n.dart';
import 'package:rasikh/core/settings.dart';
import 'package:rasikh/data/mushaf.dart';
import 'package:rasikh/data/original/mushaf_manifest_format.dart';
import 'package:rasikh/data/original/mushaf_packs.dart';
import 'package:rasikh/data/original/original_atlas.dart';
import 'package:rasikh/data/quran.dart';
import 'package:rasikh/screens/mushaf/edition_picker.dart';
import 'package:rasikh/screens/mushaf/mushaf_line.dart' show MushafTapHandlers;
import 'package:rasikh/screens/mushaf_screen.dart' show MushafPageScreen;
import 'package:rasikh/screens/mushaf/original_page.dart';
import 'package:rasikh/ui/mark_style.dart' show markPaletteForPaper;
import 'package:rasikh/core/theme.dart';
import 'package:rasikh/ui/tajwid_colors.dart';

import 'test_support.dart';

Future<ui.Image> _image() async {
  final r = ui.PictureRecorder();
  ui.Canvas(r).drawRect(const ui.Rect.fromLTWH(0, 0, 1, 1), ui.Paint());
  final p = r.endRecording();
  final i = await p.toImage(1, 1);
  p.dispose();
  return i;
}

/// A window whose images are all kept, to see which were disposed.
class _Rig {
  final made = <int, ui.Image>{};
  late final window = PageImageWindow((page) async {
    final i = await _image();
    made[page] = i;
    return i;
  });

  /// Holds what a reader on [first]..[last] holds, and waits for it.
  Future<void> at(int first, int last, {int total = 604}) async {
    final (a, b) = originalWindow(first, last, total);
    window.hold(this, a, b, focus: first);
    for (var i = 0; i < 300 && !(window.loaded.length == b - a + 1 && window.loading.isEmpty); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
  }

  List<int> get pages => window.loaded.toList()..sort();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // The print isn't bundled: its files are the repo's folder of them.
  setUpAll(() => MushafPacks.debugDir = 'assets/quran/old_madani');
  tearDownAll(() => MushafPacks.debugDir = null);

  group('the window', () {
    test('one page: it and 3 each way; a swipe frees the far side, loads the near',
        () async {
      final r = _Rig();
      await r.at(100, 100);
      expect(r.pages, [97, 98, 99, 100, 101, 102, 103]);
      final far = r.made[97]!;
      await r.at(101, 101);
      expect(r.pages, [98, 99, 100, 101, 102, 103, 104]);
      expect(far.debugDisposed, isTrue);
      final near = r.made[104]!;
      await r.at(100, 100);
      expect(r.pages, [97, 98, 99, 100, 101, 102, 103]);
      expect(near.debugDisposed, isTrue);
      r.window.dispose();
    });

    test('two pages: a swipe changes two', () async {
      final r = _Rig();
      await r.at(101, 102);
      expect(r.pages, [98, 99, 100, 101, 102, 103, 104, 105]);
      final a = r.made[98]!, b = r.made[99]!;
      await r.at(103, 104);
      expect(r.pages, [100, 101, 102, 103, 104, 105, 106, 107]);
      expect(a.debugDisposed && b.debugDisposed, isTrue);
      expect(r.made[100]!.debugDisposed, isFalse);
      r.window.dispose();
    });

    test('at the book\'s ends it stays inside it', () async {
      final r = _Rig();
      await r.at(1, 1);
      expect(r.pages, [1, 2, 3, 4]);
      await r.at(604, 604);
      expect(r.pages, [601, 602, 603, 604]);
      r.window.dispose();
    });

    test('a jump frees all the old pages', () async {
      final r = _Rig();
      await r.at(100, 100);
      final old = r.made.values.toList();
      await r.at(400, 400);
      expect(old.every((i) => i.debugDisposed), isTrue);
      expect(r.pages, [397, 398, 399, 400, 401, 402, 403]);
      r.window.dispose();
    });

    test('a page that arrives after it left the window is disposed', () async {
      final gate = Completer<void>();
      final made = <ui.Image>[];
      final w = PageImageWindow((p) async {
        final i = await _image();
        made.add(i);
        await gate.future;
        return i;
      });
      final owner = Object();
      w.hold(owner, 10, 10, focus: 10);
      await Future<void>.delayed(const Duration(milliseconds: 5));
      w.release(owner);
      gate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 5));
      expect(w.loaded, isEmpty);
      expect(made.single.debugDisposed, isTrue);
      w.dispose();
    });

    test('the visible page loads first, then the way the reader is heading',
        () async {
      final order = <int>[];
      final w = PageImageWindow((p) async {
        order.add(p);
        return _image();
      });
      w.hold(Object(), 97, 103, focus: 100);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(order.first, 100);
      expect(order[1], 101, reason: 'ahead before behind');
      w.dispose();
    });

    test('a few load at once, no more, and the visible page first', () async {
      final waiting = <Completer<void>>[];
      final order = <int>[];
      final w = PageImageWindow((p) async {
        order.add(p);
        final c = Completer<void>();
        waiting.add(c);
        await c.future;
        return _image();
      });
      w.hold(Object(), 97, 103, focus: 100);
      expect(order, [100, 101, 99]);
      expect(w.loading.length, PageImageWindow.maxLoads);
      waiting.first.complete();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(order.length, 4, reason: 'one done, one more starts');
      expect(w.loading.length, PageImageWindow.maxLoads);
      w.dispose();
      for (final c in waiting.where((c) => !c.isCompleted)) {
        c.complete();
      }
    });

    test('the far page stays until the near one has arrived, then goes', () async {
      final gate = <int, Completer<void>>{};
      final made = <int, ui.Image>{};
      final w = PageImageWindow((p) async {
        final c = gate[p];
        if (c != null) await c.future;
        return made[p] = await _image();
      });
      final me = Object();
      w.hold(me, 97, 103, focus: 100);
      for (var i = 0; i < 100 && w.loaded.length < 7; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      gate[104] = Completer<void>();
      w.hold(me, 98, 104, focus: 101);
      expect(made[97]!.debugDisposed, isFalse, reason: 'still loading the near one');
      expect(w.imageOf(97), isNotNull);
      gate[104]!.complete();
      for (var i = 0; i < 100 && w.imageOf(104) == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      await Future<void>.delayed(const Duration(milliseconds: 5));
      expect(made[97]!.debugDisposed, isTrue);
      expect(w.loaded.length, 7);
      w.dispose();
    });

    test('a page that failed gets another try at the next hold', () async {
      var failing = true;
      final w = PageImageWindow((p) async {
        if (failing) throw StateError('no');
        return _image();
      });
      final me = Object();
      w.hold(me, 10, 10, focus: 10);
      await Future<void>.delayed(const Duration(milliseconds: 5));
      expect(w.imageOf(10), isNull);
      failing = false;
      w.hold(me, 10, 10, focus: 10);
      for (var i = 0; i < 100 && w.imageOf(10) == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      expect(w.imageOf(10), isNotNull);
      w.dispose();
    });

    test('a page on screen with no image asks for itself, and hears it came', () async {
      final w = PageImageWindow((_) => _image());
      var pinged = 0;
      w.signal(55).addListener(() => pinged++);
      w.hold(Object(), 10, 12, focus: 10);
      w.ask(55);
      for (var i = 0; i < 100 && w.imageOf(55) == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      expect(w.imageOf(55), isNotNull);
      expect(pinged, 1);
      w.dispose();
    });

    test('two holders keep both their pages', () async {
      final w = PageImageWindow((_) => _image());
      final a = Object(), b = Object();
      w.hold(a, 10, 10, focus: 10);
      w.hold(b, 50, 50, focus: 50);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(w.loaded.toSet(), {10, 50});
      w.release(a);
      expect(w.loaded.toSet(), {50});
      w.dispose();
    });
  });

  test('which set: Lite, little memory and small screens get low', () {
    OriginalTier t({bool lite = false, int? ram, int s = 1440, int l = 3120}) =>
        originalTierFor(lite: lite, shortPx: s, longPx: l, ramMb: ram);
    expect(t(), OriginalTier.high);
    expect(t(lite: true), OriginalTier.low);
    expect(t(ram: 4096), OriginalTier.low);
    expect(t(ram: 8192), OriginalTier.high);
    expect(t(s: 1080, l: 2400), OriginalTier.low);
    expect(t(s: 1600, l: 2560), OriginalTier.high, reason: 'a tablet');
  });

  group('the print', () {
    late OriginalAtlas high, low;
    setUpAll(() async {
      mockAudioPlugins();
      await QuranRepo.meta();
      await MushafRepo.ensure(kOldMadani);
      high = await OriginalAtlas.open(kOldMadani, OriginalTier.high);
      low = await OriginalAtlas.open(kOldMadani, OriginalTier.low);
    });

    test('a sūrah header on the first or last line is given room, whole', () {
      // At-Tawbah's, on the first line, stands above the lines' block; the
      // last line's on 586 below it. A page of lines only needs none.
      expect(high.dataOf(187).overTop, greaterThan(0));
      expect(high.dataOf(586).overBottom, greaterThan(0));
      expect(high.dataOf(100).overTop, 0);
      expect(high.dataOf(100).overBottom, 0);
      // With margins, the page is whole already.
      expect(high.dataOf(187, margins: high.hasMargins).overTop,
          high.hasMargins ? 0 : greaterThan(0));
    });

    test('۞ and the sajdah sign are the set\'s own shared shapes, every one, on its āyah', () {
      for (final atlas in [high, low]) {
        expect(atlas.hizbSign, isNull, reason: 'nothing is swapped in');
        var hizb = 0, sajdah = 0;
        for (var p = 1; p <= 604; p++) {
          final manifest = atlas.reader.page(p);
          final d = atlas.dataOf(p);
          expect(d.pageToken.length, manifest.sprites.length);
          for (final e in manifest.instances.indexed) {
            final (i, q) = e;
            final kind = atlas.reader.shared[q.shared].kind;
            if (kind != SharedKind.hizb && kind != SharedKind.sajdah) continue;
            kind == SharedKind.hizb ? hizb++ : sajdah++;
            expect(d.sharedToken[i], greaterThanOrEqualTo(0), reason: 'p.$p');
            expect(d.sharedOrnament[i], 0, reason: 'in ink');
          }
        }
        expect(hizb, 199);
        expect(sajdah, 15);
      }
    });

    test('the colours: every part of a word on its line; off all ink, on the print\'s', () {
      final d = high.dataOf(3);
      expect(d.coloured, isTrue);
      final paper = kMushafPapers['white']!;
      OriginalPageSpec spec(List<Color>? tajwid) => OriginalPageSpec(
          atlas: high,
          page: 3,
          ink: paper.ink,
          ornament: paper.frame,
          accent: paper.acc,
          strongBg: paper.hl2,
          verseBg: paper.hl,
          tajwid: tajwid,
          paper: paper.paper);
      final off = spec(null), on = spec(printTajwidColours(false));
      final rows = <int, Set<int>>{};
      final sprites = high.reader.page(3).sprites;
      var rules = 0;
      for (var i = 0; i < d.pageLayer.length; i++) {
        (rows[sprites[i].id] ??= {}).add(d.pageRow[i]);
        final layer = d.pageLayer[i];
        final ink = paper.ink.toARGB32();
        if (layer >= SpriteLayer.firstRule && layer <= SpriteLayer.lastRule) {
          rules++;
          expect(pageSpriteColour(off, d, i), ink);
          expect(pageSpriteColour(on, d, i), printTajwidColours(false)[layer - 1].toARGB32());
        } else if (layer == SpriteLayer.ink) {
          expect(pageSpriteColour(on, d, i), ink);
        }
      }
      expect(rules, greaterThan(50));
      expect(rows.values.where((r) => r.length > 1), isEmpty);

      // A sūrah header (page 106, an-Nisāʼ to al-Māʼidah): its green and
      // gold only with colours on, its labels in ink or on the green.
      final h = high.dataOf(106);
      final layers = {for (var i = 0; i < h.pageLayer.length; i++) h.pageLayer[i]: i};
      final hOff = spec(null), hOn = spec(printTajwidColours(false));
      OriginalPageSpec at106(OriginalPageSpec s) => OriginalPageSpec(
          atlas: high, page: 106, ink: s.ink, ornament: s.ornament, accent: s.accent,
          strongBg: s.strongBg, verseBg: s.verseBg, tajwid: s.tajwid, paper: s.paper);
      for (final l in [SpriteLayer.headerGreen, SpriteLayer.headerGold]) {
        expect(pageSpriteColour(at106(hOff), h, layers[l]!), 0);
        expect(pageSpriteColour(at106(hOn), h, layers[l]!), isNot(0));
      }
      expect(pageSpriteColour(at106(hOff), h, layers[SpriteLayer.headerLabel]!), paper.ink.toARGB32());
      expect(pageSpriteColour(at106(hOn), h, layers[SpriteLayer.headerLabel]!), paper.paper.toARGB32());
    });

    test('a word drawn all in colour: its empty black part (1 x 1 at the corner) is left out', () {
      for (final atlas in [high, low]) {
        for (var p = 1; p <= 604; p++) {
          for (final r in atlas.reader.page(p).sprites) {
            expect(r.left == 0 && r.top == 0 && r.width <= 1 && r.height <= 1, isFalse,
                reason: '${atlas.tier} p.$p');
          }
        }
      }
      // 23:1's first word on page 342 is all colour: on its line, at its place.
      final d = high.dataOf(342);
      final t = MushafRepo.tokenOf(kOldMadani, MushafRepo.globalAyahOf(23, 1), 0);
      expect(d.tokens[t]!.left, greaterThan(d.blockW / 2), reason: 'right of the middle');
      expect(d.tokens[t]!.row, greaterThan(0), reason: 'not the header\'s line');
    });

    test('a set without colours (1422) draws as before', () async {
      expect(canShowTajwid(kOldMadani), isTrue);
      expect(canShowTajwid(kNewMadaniPrint), isFalse);
      expect(canShowTajwid('uthmani'), isTrue);
    });

    test('every token of the muṣḥaf has its place on its page, in both sets', () {
      for (final atlas in [high, low]) {
        var seen = 0;
        for (var p = 1; p <= 604; p++) {
          final d = atlas.dataOf(p);
          final (first, end) = MushafRepo.pageTokens(kOldMadani, p);
          for (var t = first; t < end; t++) {
            expect(d.tokens[t], isNotNull, reason: '${atlas.tier} p.$p token $t');
            seen++;
          }
        }
        expect(seen, MushafRepo.tokenCount(kOldMadani));
      }
    });

    test('every page has its lines; the opening pages their own', () {
      for (var p = 3; p <= 604; p++) {
        expect(MushafRepo.pageSync(kOldMadani, p)!.length, 15, reason: 'p.$p');
      }
      expect(MushafRepo.pageSync(kOldMadani, 1)!.length, 8);
      expect(MushafRepo.pageSync(kOldMadani, 2)!.length, 8);
    });

    test('its own pages: 5:77 is on page 121, not New Madani\'s 120', () async {
      await MushafRepo.ensure('uthmani');
      final g = MushafRepo.globalAyahOf(5, 77);
      expect(MushafRepo.pageForGlobalAyah(kOldMadani, g), 121);
      expect(MushafRepo.pageForGlobalAyah('uthmani', g), 120);
    });

    test('the same words as New Madani, so marks carry over', () async {
      await MushafRepo.ensure('uthmani');
      expect(MushafRepo.tokensSync(kOldMadani), MushafRepo.tokensSync('uthmani'));
    });

    test('where the print divides words differently', () {
      final d254 = high.dataOf(254), d451 = high.dataOf(451);
      // بعدما: one word in the print, two tokens in one place.
      final g = MushafRepo.globalAyahOf(13, 37);
      final a = MushafRepo.tokenOf(kOldMadani, g, 7), b = MushafRepo.tokenOf(kOldMadani, g, 8);
      expect(d254.tokens[a]!.left, d254.tokens[b]!.left);
      expect(d254.tokens[a]!.right, d254.tokens[b]!.right);
      // إل ياسين: two words in the print, one token over both.
      final y = MushafRepo.tokenOf(kOldMadani, MushafRepo.globalAyahOf(37, 130), 2);
      final box = d451.tokens[y]!;
      expect(box.right - box.left, greaterThan(150), reason: 'both words');
    });

    test('7:58 has its لَا (page 158, from the corrected SVG)', () {
      final t = MushafRepo.tokenOf(kOldMadani, MushafRepo.globalAyahOf(7, 58), 8);
      expect(MushafRepo.pageOfToken(kOldMadani, t), 158);
      final box = high.dataOf(158).tokens[t]!;
      expect(box.right, greaterThan(box.left));
    });

    test('the classic circle: the same opening, on the shared atlas, in both sets',
        () {
      for (final atlas in [high, low]) {
        final plain = atlas.dataOf(3), classic = atlas.dataOf(3, classic: true);
        expect(classic.sharedX.length, plain.sharedX.length);
        final c = atlas.classicCircle!;
        var swapped = 0;
        for (var i = 0; i < plain.sharedX.length; i++) {
          final isClassic = classic.sharedRects[i * 4 + 1] == c.y;
          if (!isClassic) {
            // Everything else, the digits too, stays exactly where it was.
            expect(classic.sharedX[i], plain.sharedX[i]);
            expect(classic.sharedY[i], plain.sharedY[i]);
            continue;
          }
          swapped++;
          final s = classic.sharedScale[i];
          // Its centre is where the frame's opening centre is.
          expect(classic.sharedX[i] + c.w * s / 2, closeTo(plain.sharedX[i] + c.cx * s, .01));
          expect(classic.sharedY[i] + c.h * s / 2, closeTo(plain.sharedY[i] + c.cy * s, .01));
        }
        expect(swapped, greaterThan(0));
        expect(classic.sharedRow, plain.sharedRow, reason: 'the same lines');
      }
    });

    group('on the muṣḥaf', () {
      Future<(OriginalAtlas, AppSettings)> open(WidgetTester tester, int page) async {
        tester.view.physicalSize = const Size(430, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        SharedPreferences.setMockInitialValues({});
        final s = AppSettings();
        final p = ProgressStore();
        await s.load();
        await p.load();
        s
          ..onboarded = true
          ..toolHintSeen = true
          ..desktopMode = 'off';
        final tier = await originalTierOfDevice(lite: false);
        final a = tier == OriginalTier.high ? high : low;
        await tester.pumpWidget(SettingsScope(
          settings: s,
          child: ProgressScope(
            progress: p,
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              locale: const Locale('en'),
              home: MushafPageScreen(startPage: page, script: kOldMadani),
            ),
          ),
        ));
        for (var i = 0; i < 40 && a.window.imageOf(page) == null; i++) {
          await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
          await tester.pump(const Duration(milliseconds: 60));
        }
        await tester.pump(const Duration(milliseconds: 300));
        return (a, s);
      }

      Future<void> close(WidgetTester tester) async {
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(milliseconds: 600));
      }

      testWidgets('its page is ready when it\'s shown', (tester) async {
        final (a, _) = await open(tester, 100);
        expect(a.window.imageOf(100), isNotNull);
        expect(a.window.held, {for (var p = 97; p <= 103; p++) p});
        await close(tester);
      });

      testWidgets('half-way through a swipe the window has already moved',
          (tester) async {
        final (a, _) = await open(tester, 100);
        // The pages run right to left: a drag to the right turns on.
        final g = await tester.startGesture(const Offset(60, 450));
        await g.moveBy(const Offset(20, 0));
        await tester.pump();
        await g.moveBy(const Offset(280, 0));
        await tester.pump();
        expect(a.window.held, {for (var p = 98; p <= 104; p++) p}, reason: 'finger still down');
        await g.up();
        await tester.pumpAndSettle();
        await close(tester);
      });

      testWidgets('a memory warning keeps the next pages; the next page change '
          'widens it again', (tester) async {
        final (a, _) = await open(tester, 100);
        tester.binding.handleMemoryPressure();
        await tester.pump();
        expect(a.window.held, {99, 100, 101});
        await tester.flingFrom(const Offset(60, 450), const Offset(330, 0), 1500);
        await tester.pumpAndSettle();
        expect(a.window.held, {for (var p = 98; p <= 104; p++) p});
        await close(tester);
      });
    });

    testWidgets('a tap on a word and on an āyah\'s marker reach their handlers',
        (tester) async {
      tester.view.physicalSize = const Size(400, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final paper = kMushafPapers['white']!;
      final words = <int>[], verses = <int>[];
      await tester.pumpWidget(Directionality(
        textDirection: TextDirection.ltr,
        child: OriginalPageView(
          handlers: MushafTapHandlers()
            ..onTapWord = ((w) => words.add(w.wordIdx))
            ..onTapVerse = verses.add,
          spec: OriginalPageSpec(
            atlas: high,
            page: 3,
            ink: paper.ink,
            ornament: paper.frame,
            accent: paper.acc,
            strongBg: paper.hl2,
            verseBg: paper.hl,
            markPal: markPaletteForPaper(paper),
          ),
        ),
      ));
      final r = tester.renderObject<RenderOriginalPage>(find.byType(OriginalPageView));
      final (first, _) = MushafRepo.pageTokens(kOldMadani, 3);
      await tester.tapAt(r.tokenRect(first)!.center);
      await tester.pump(const Duration(milliseconds: 600));
      expect(words, [MushafRepo.wordAtToken(kOldMadani, first)!.wordIdx]);
      final g = MushafRepo.globalAyahOf(2, 6);
      await tester.tapAt(r.tokenRect(MushafRepo.tokenOf(kOldMadani, g, -1))!.center);
      await tester.pump(const Duration(milliseconds: 600));
      expect(verses, [g]);
    });

    testWidgets('a reviewed mark over several words: one box a line', (tester) async {
      tester.view.physicalSize = const Size(400, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final paper = kMushafPapers['white']!;
      final key = GlobalKey();
      final hold = Object();
      await tester.runAsync(() async {
        high.window.hold(hold, 442, 442, focus: 442);
        for (var i = 0; i < 200 && high.window.imageOf(442) == null; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      });
      addTearDown(() => high.window.release(hold));
      Future<RenderOriginalPage> show(WordRef from, WordRef? to, [List<WordRef> also = const []]) async {
        await tester.pumpWidget(Directionality(
          textDirection: TextDirection.ltr,
          child: RepaintBoundary(
            key: key,
            child: ColoredBox(
              color: paper.paper,
              child: OriginalPageView(
                handlers: MushafTapHandlers(),
                spec: OriginalPageSpec(
                    atlas: high,
                    page: 442,
                    ink: paper.ink,
                    ornament: paper.frame,
                    accent: paper.acc,
                    strongBg: paper.hl2,
                    verseBg: paper.hl,
                    tajwid: printTajwidColours(false),
                    focus: from.key,
                    focusTo: to?.key ?? -1,
                    focusAlso: [for (final w in also) w.key]),
              ),
            ),
          ),
        ));
        return tester.renderObject<RenderOriginalPage>(find.byType(OriginalPageView));
      }

      Rect box(RenderOriginalPage r, WordRef w) =>
          r.tokenRect(MushafRepo.tokenOf(kOldMadani, w.globalAyah, w.word0))!;
      const a = WordRef(36, 31, 2), b = WordRef(36, 31, 5);
      var r = await show(a, b);
      expect(r.debugFocusRects, [box(r, a).expandToInclude(box(r, b))]);
      if (Platform.environment['SHOTS'] case final dir?) {
        await tester.runAsync(() async {
          final img = await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary)
              .toImage(pixelRatio: 2);
          final d = await img.toByteData(format: ui.ImageByteFormat.png);
          File('$dir/outline_1405.png').writeAsBytesSync(d!.buffer.asUint8List());
        });
      }
      // Over several lines: a box on each, a ۝ between two āyāt inside.
      r = await show(a, const WordRef(36, 33, 2));
      final tops = {for (final x in r.debugFocusRects) x.top};
      expect(tops.length, r.debugFocusRects.length);
      expect(tops.length, greaterThan(1));
      // One word; and a word paired from apart, each its own.
      r = await show(a, null);
      expect(r.debugFocusRects, [box(r, a)]);
      r = await show(a, null, [b]);
      expect(r.debugFocusRects, unorderedEquals([box(r, a), box(r, b)]));
    });

    testWidgets('every page shares one scale and one grid', (tester) async {
      tester.view.physicalSize = const Size(400, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final paper = kMushafPapers['white']!;
      Rect first(int page) {
        final r = tester.renderObject<RenderOriginalPage>(find.byType(OriginalPageView));
        final (t, _) = MushafRepo.pageTokens(kOldMadani, page);
        return r.tokenRect(t)!;
      }

      Future<void> show(int page) => tester.pumpWidget(Directionality(
            textDirection: TextDirection.ltr,
            child: OriginalPageView(
              handlers: MushafTapHandlers(),
              spec: OriginalPageSpec(
                  atlas: high,
                  page: page,
                  ink: paper.ink,
                  ornament: paper.frame,
                  accent: paper.acc,
                  strongBg: paper.hl2,
                  verseBg: paper.hl),
            ),
          ));
      await show(30);
      final a = first(30);
      await show(31);
      final b = first(31);
      expect(b.top, closeTo(a.top, .01));
      expect(b.height, closeTo(a.height, .01));
    });
  });

  testWidgets('the picker: two styles; what isn\'t ready can\'t be picked', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final picked = <String>[];
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: const Locale('en'),
      home: SettingsScope(
        settings: AppSettings(),
        child: Scaffold(body: MushafEditionPicker(value: 'uthmani', onChanged: picked.add)),
      ),
    ));
    expect(find.text('Generated'), findsOneWidget);
    expect(find.text('Original'), findsOneWidget);
    final chips = tester.widgetList<ChoiceChip>(find.byType(ChoiceChip)).toList();
    expect(chips, hasLength(6));
    // (A phone: the original New Madani, the Bahrainy and Indo-Pak, their
    // files not here — Old Madani's folder isn't theirs — and no way yet to
    // get them there, are greyed out.)
    expect([for (final c in chips) c.onSelected != null], [true, true, true, false, false, false]);
    await tester.tap(find.text('Madani 1405'));
    await tester.pump();
    expect(picked, [kOldMadani]);
    await tester.tap(find.text('Madani 1422').last);
    await tester.pumpAndSettle();
    expect(picked, [kOldMadani]);
    expect(find.text("New Madani isn't on this device"), findsNothing);

    // Old Madani, held: which circle.
    final s = SettingsScope.of(tester.element(find.byType(MushafEditionPicker)));
    expect(s.oldMadaniCircle, 'classic', reason: 'the default');
    expect(find.text('Classic circle'), findsNothing, reason: 'no label: holding is for those who know');
    await tester.longPress(find.text('Madani 1405'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Modern circle'));
    await tester.pumpAndSettle();
    expect(s.oldMadaniCircle, 'modern');
    expect(picked, [kOldMadani, kOldMadani]);
  });
}

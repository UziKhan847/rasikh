import 'dart:io';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:rasikh/core/l10n.dart';
import 'package:rasikh/core/settings.dart';

import 'package:rasikh/core/theme.dart';
import 'package:rasikh/data/mushaf.dart';
import 'package:rasikh/data/original/mushaf_manifest_format.dart';
import 'package:rasikh/data/original/mushaf_packs.dart';
import 'package:rasikh/data/original/original_atlas.dart';
import 'package:rasikh/data/quran.dart';
import 'package:rasikh/screens/mushaf/mushaf_line.dart' show MushafTapHandlers;
import 'package:rasikh/screens/mushaf/original_page.dart';
import 'package:rasikh/screens/mushaf_screen.dart' show MushafPageScreen;

import 'test_support.dart';

/// The Indo-Pak print (the 13-line Taj Company muṣḥaf): whole scanned pages,
/// shown as the text alone (filling the room) or with their border and
/// margins.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const dir = 'assets/quran/indopak_print';
  // The print isn't bundled (nor in git): its folder, where it's been put.
  final here = File('$dir/pages.json').existsSync();
  setUpAll(() => MushafPacks.debugDir = dir);
  tearDownAll(() => MushafPacks.debugDir = null);

  late OriginalAtlas high, low;
  setUpAll(() async {
    if (!here) return;
    mockAudioPlugins();
    await QuranRepo.meta();
    await MushafRepo.ensure(kIndoPakPrint);
    high = await OriginalAtlas.open(kIndoPakPrint, OriginalTier.high);
    low = await OriginalAtlas.open(kIndoPakPrint, OriginalTier.low);
  });

  test('a print with margins; its folder is one without a shared atlas', () {
    expect(isOriginalScript(kIndoPakPrint), isTrue);
    expect(hasPrintMargins(kIndoPakPrint), isTrue);
    expect(hasPrintMargins(kOldMadani), isFalse);
    expect(canShowTajwid(kIndoPakPrint), isFalse);
    expect(MushafPacks.available(kIndoPakPrint), isTrue);
  }, skip: !here);

  test('847 pages of 13 lines; the opening two their own', () async {
    await MushafRepo.ensure('uthmani');
    expect(MushafRepo.pageCountSync(kIndoPakPrint), 847);
    for (var p = 3; p <= 847; p++) {
      final lines = MushafRepo.pageSync(kIndoPakPrint, p)!.length;
      expect(lines, p == 847 ? 7 : 13, reason: 'p.$p');
    }
    expect(high.pages.isOpening(1), isTrue);
    expect(high.pages.isOpening(3), isFalse);
    // Its text is the Indo-Pak text's; its words the same, so marks carry over.
    expect(MushafRepo.tokenCount(kIndoPakPrint), MushafRepo.tokenCount('uthmani'));
  }, skip: !here);

  test('every token has its place on its page, in both tiers, with margins or without', () {
    for (final atlas in [high, low]) {
      for (final margins in [false, true]) {
        var seen = 0;
        for (var p = 1; p <= 847; p++) {
          final d = atlas.dataOf(p, margins: margins);
          final (first, end) = MushafRepo.pageTokens(kIndoPakPrint, p);
          for (var t = first; t < end; t++) {
            expect(d.tokens[t], isNotNull, reason: '${atlas.tier} p.$p token $t');
            seen++;
          }
          expect(d.tokens.keys.where((t) => t < first || t >= end), isEmpty,
              reason: 'p.$p: nothing of another page');
        }
        expect(seen, MushafRepo.tokenCount(kIndoPakPrint));
      }
    }
  }, skip: !here);

  test('without margins the text alone, its lines on the grid; with them, the whole page', () {
    final text = high.dataOf(50), whole = high.dataOf(50, margins: true);
    final sprites = high.reader.page(50).sprites;
    expect(whole.pageToken.length, sprites.length);
    expect(text.pageToken.length, sprites.where((r) => PageGroup.inLines(r.group)).length);
    expect(text.frameW, text.blockW);
    expect(text.frameH, closeTo(13 * text.pitch, .01));
    expect(whole.frameW, 2125);
    expect(whole.frameH, 3036);
    expect(text.spreads, isTrue);
    expect(whole.spreads, isFalse, reason: 'its rules are between the lines');
    // The margins: drawn, no word's, the border in the ornament colour.
    for (var i = 0; i < whole.pageToken.length; i++) {
      if (!PageGroup.inLines(sprites[i].group)) {
        expect(whole.pageToken[i], -1);
        if (sprites[i].group == PageGroup.border) expect(whole.pageOrnament[i], 1);
      }
    }
    // The low tier: the same page, smaller.
    final lowText = low.dataOf(50);
    expect(lowText.blockW / text.blockW, closeTo(.72, .001));
    expect(lowText.rowCentres.length, 13);
  }, skip: !here);

  test('v4: the ornaments shared, turned as printed; the frame only with the margins', () {
    final shared = high.reader.shared;
    int count(OriginalPageData d, SharedKind k) => [
          for (var i = 0; i < d.sharedRects.length ~/ 4; i++)
            if (shared.indexWhere((e) => e.sprX == d.sharedRects[i * 4] && e.sprY == d.sharedRects[i * 4 + 1]) case final j
                when j >= 0 && shared[j].kind == k)
              j
        ].length;
    // Page 50: its āyah circles, each a ring and its digits, in the
    // ornament colour and the ink; its frame and rules only with the margins.
    final text = high.dataOf(50), whole = high.dataOf(50, margins: true);
    final ends = MushafRepo.pageSync(kIndoPakPrint, 50)!
        .expand((l) => l.words)
        .where((w) => w.isMarker)
        .length;
    expect(count(text, SharedKind.ayahFrame), ends);
    expect(count(text, SharedKind.digit), greaterThanOrEqualTo(ends));
    expect(count(text, SharedKind.pageFrame), 0);
    expect(count(whole, SharedKind.pageFrame), greaterThan(12), reason: 'the frame and its 12 rules');
    for (var i = 0; i < text.sharedToken.length; i++) {
      expect(text.sharedToken[i], greaterThanOrEqualTo(0), reason: 'each circle its āyah\'s');
      expect(text.sharedSin[i], 0, reason: 'the lines\' circles upright');
    }
    // The frame's sides: its corners and centres turned a quarter.
    expect(whole.sharedSin.where((s) => s.abs() > .99), isNotEmpty);
    // Page 67 (Āl ʿImrān's banner): its frame in shared pieces, on the
    // banner's line, all in the ornament colour.
    final banner = high.dataOf(67);
    expect(count(banner, SharedKind.border), greaterThan(10));
    final rows = {
      for (var i = 0; i < banner.sharedToken.length; i++)
        if (banner.sharedOrnament[i] == 2) banner.sharedRow[i],
    };
    expect(rows, hasLength(1));
    // The low tier: the same pieces at 0.72, from the same atlas.
    final lowBanner = low.dataOf(67);
    expect(lowBanner.sharedRects, banner.sharedRects);
    expect(lowBanner.sharedScale.first, closeTo(.72, .72 * .003), reason: 'each piece fitted, ±0.2%');
    for (final atlas in [high, low]) {
      expect(File('$dir/${atlas.tier.name}/shared.webp').existsSync(), isTrue);
    }
  }, skip: !here);

  testWidgets('two pages on a phone: the last page (847, none facing it) alone, in the middle',
      (tester) async {
    tester.view.physicalSize = const Size(900, 420);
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
      ..desktopMode = 'off'
      ..mushafPhoneSpread = true;
    await tester.pumpWidget(SettingsScope(
      settings: s,
      child: ProgressScope(
        progress: p,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: const MushafPageScreen(startPage: 847, script: kIndoPakPrint),
        ),
      ),
    ));
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump(const Duration(milliseconds: 60));
    }
    final shown = [
      for (final r in tester.renderObjectList<RenderOriginalPage>(find.byType(OriginalPageView)))
        if (r.attached && r.hasSize) r
    ];
    final last = shown.where((r) => r.spec.page == 847).toList();
    expect(last, hasLength(1));
    expect(shown.where((r) => r.spec.page == 846), isEmpty, reason: '846 is the spread before');
    final box = last.single.localToGlobal(Offset.zero) & last.single.size;
    expect(box.center.dx, closeTo(450, 2), reason: 'centred');
    // Black and white, as printed: its frames and circles in the ink.
    expect(last.single.spec.ornament, last.single.spec.ink);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 600));
  }, skip: !here);

  test('a word split over two lines: its box its first part\'s; the second goes with its line', () {
    // 2:8:7 وَبِالۡيَوۡمِ: وَ ends line 5 of page 3, the rest starts line 6.
    final d = high.dataOf(3);
    final t = MushafRepo.tokenOf(kIndoPakPrint, MushafRepo.globalAyahOf(2, 8), 6);
    final parts = [
      for (var i = 0; i < d.pageToken.length; i++)
        if (d.pageToken[i] == t && d.pageLayer[i] == SpriteLayer.ink) i,
    ];
    expect(parts.length, greaterThanOrEqualTo(2));
    final rows = {for (final i in parts) d.pageRow[i]};
    expect(rows.length, 2, reason: 'on two lines');
    final second = parts.firstWhere((i) => d.pageRow[i] != d.tokens[t]!.row);
    expect(d.pageHideToken[second], t + 1, reason: 'hidden with the next line');
    expect(d.pageRow[second], d.tokens[t]!.row + 1);
    // 113:3:1's second part opens the last page: drawn, not one of its words.
    final last = high.dataOf(847);
    final w = MushafRepo.tokenOf(kIndoPakPrint, MushafRepo.globalAyahOf(113, 3), 0);
    expect(last.tokens[w], isNull);
    expect(last.pageToken, contains(w));
    // Its closing duʿāʾ stands under the last sūrah, margins or not: the
    // page's own (no word's), below the last line, filling the page.
    final end = MushafRepo.tokenOf(kIndoPakPrint, MushafRepo.globalAyahOf(114, 6), -1);
    final lastRow = last.tokens[end]!.row;
    for (final d in [last, high.dataOf(847, margins: true)]) {
      final below = [
        for (var i = 0; i < d.pageY.length; i++)
          if (d.pageRow[i] > lastRow && d.pageToken[i] < 0) i,
      ];
      expect(below.length, greaterThan(50), reason: 'the duʿāʾ, margins ${d.margins}');
    }
    final bottom = [for (var i = 0; i < last.pageY.length; i++) last.pageY[i]].reduce(math.max);
    expect(bottom, greaterThan(last.frameH * .8), reason: 'no gap at the foot of the page');
  }, skip: !here);

  test('where the print\'s outlines and the tokens differ', () {
    // لَوۡمَا (15:7): one outline over two tokens.
    final g = MushafRepo.globalAyahOf(15, 7);
    final p = MushafRepo.pageForGlobalAyah(kIndoPakPrint, g);
    final d = high.dataOf(p);
    final a = MushafRepo.tokenOf(kIndoPakPrint, g, 0), b = MushafRepo.tokenOf(kIndoPakPrint, g, 1);
    expect(d.tokens[a]!.left, d.tokens[b]!.left);
    // The rest one behind: the builder's word 7 is the eighth token.
    final c = MushafRepo.tokenOf(kIndoPakPrint, g, 7);
    expect(d.tokens[c], isNotNull);
  }, skip: !here);

  testWidgets('the page fills the room without margins; with them, it\'s the page\'s shape',
      (tester) async {
    if (!here) return;
    final paper = kMushafPapers['white']!;
    Widget page(bool margins) => Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: SizedBox(
              width: 400,
              height: 800,
              child: OriginalPageView(
                handlers: MushafTapHandlers(),
                spec: OriginalPageSpec(
                  atlas: high,
                  page: 50,
                  ink: paper.ink,
                  ornament: paper.frame,
                  accent: paper.acc,
                  strongBg: paper.hl2,
                  verseBg: paper.hl,
                  margins: margins,
                ),
              ),
            ),
          ),
        );
    await tester.pumpWidget(page(false));
    final r = tester.renderObject<RenderOriginalPage>(find.byType(OriginalPageView));
    final t = MushafRepo.pageTokens(kIndoPakPrint, 50).$1;
    final alone = r.tokenRect(t)!;
    await tester.pumpWidget(page(true));
    final whole = r.tokenRect(t)!;
    // The text alone is larger: the block is narrower than the page.
    expect(alone.width / whole.width, closeTo(2125 / high.dataOf(50).blockW, .02));
    expect(r.tokenAt(whole.center), t);
  });
}

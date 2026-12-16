import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:rasikh/core/l10n.dart';
import 'package:rasikh/core/marks/marks_persistence.dart';
import 'package:rasikh/core/marks/marks_store.dart';
import 'package:rasikh/core/settings.dart';
import 'package:rasikh/data/mushaf.dart';
import 'package:rasikh/data/mushaf_atlas.dart';
import 'package:rasikh/data/quran.dart';
import 'package:rasikh/data/wasl.dart';
import 'package:rasikh/screens/mushaf/mushaf_line.dart';
import 'package:rasikh/screens/quran_screen.dart';
import 'package:rasikh/screens/reader/ayah_text.dart';

import 'test_support.dart';

/// The connection arrows (tool/mushaf_atlas/gen_wasl.py): from the last
/// letter read to the first read past a hamzat al-waṣl.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const arrow = Color(0xFF123456), grey = Color(0xFFABCDEF), ink = Color(0xFF000000);

  setUpAll(() async {
    mockAudioPlugins();
    await QuranRepo.meta();
    await loadMushaf('uthmani');
    await loadMushaf('indopak');
  });

  Future<List<String>> ends(String script, int surah, int ayah) async {
    final metas = await QuranRepo.meta();
    final g = metas.take(surah - 1).fold(0, (a, m) => a + m.ayahs) + ayah - 1;
    final text = (await QuranRepo.ayahs(surah, script))[ayah - 1];
    final j = (await ReaderWasl.load(script))[g];
    return [for (var i = 0; i < j.length; i += 3) text[j[i]] + text[j[i + 2]]];
  }

  test('the letters joined: past dropped vowels, a sun letter\'s lām, a tanwīn\'s alif', () async {
    // أَطِيعُواْ ٱللَّهَ … أَطِيعُواْ ٱلرَّسُولَ: from the ʿayn.
    expect(await ends('uthmani', 4, 59), ['هل', 'عل', 'عر', 'لل', 'لل', 'مل']);
    expect(await ends('indopak', 4, 59), ['هل', 'عل', 'عر', 'لل', 'لل', 'مل']);
    expect(await ends('uthmani', 112, 1), ['ول']);
    // An āyah's first word has none before it; ٱلصَّمَدُ: the ṣād.
    expect(await ends('uthmani', 112, 2), ['هص']);
    // خَيۡرًا ٱلۡوَصِيَّةُ: from the rāʾ.
    expect(await ends('uthmani', 2, 180), contains('رل'));
  });

  MushafLineSpec spec(String script, int page, int i, {bool on = true, int hideFrom = -1, int word = -1, int ayah = -1}) =>
      MushafLineSpec(
        script: script,
        page: page,
        index: i,
        line: MushafRepo.pageSync(script, page)![i],
        fontSize: 22,
        slotH: 40,
        targetW: 380,
        ink: ink,
        accent: const Color(0xFF00AA00),
        strongBg: const Color(0x3300AA00),
        verseBg: const Color(0x1100AA00),
        playAyah: ayah,
        playWord: word,
        hideFrom: hideFrom,
        wasl: on ? (arrow: arrow, silent: grey) : null,
      );

  test('both generated muṣḥafs have joins made for their atlas; every arrow runs right to left', () {
    for (final script in ['uthmani', 'indopak']) {
      final atlas = MushafAtlas.of(script)!;
      expect(atlas.wasl, isNotNull, reason: 'run tool/mushaf_atlas/gen_wasl.py');
      expect(atlas.wasl!.length, greaterThan(10400));
      var whole = 0, out = 0, into = 0;
      for (var page = 1; page <= 620; page++) {
        final lines = MushafRepo.pageSync(script, page) ?? const [];
        for (var i = 0; i < lines.length; i++) {
          if (!lines[i].isText) continue;
          for (final a in buildAtlasLine(spec(script, page, i), atlas, 0).wasl) {
            if (a.from != null && a.to != null) {
              whole++;
              expect(a.from!.dx, greaterThan(a.to!.dx), reason: '$script $page:$i');
            } else {
              a.to == null ? out++ : into++;
            }
          }
        }
      }
      // One broken over two lines goes out of one and comes into the next.
      expect(out, into);
      expect(whole + out, atlas.wasl!.length);
    }
  });

  test('the letters passed over are grey, only with the arrows on; not on the word recited; '
      'none of a hidden word', () {
    final atlas = MushafAtlas.of('uthmani')!;
    // Page 87: وَأَطِيعُواْ ٱلرَّسُولَ.
    final lines = MushafRepo.pageSync('uthmani', 87)!;
    bool rasul(MushafWord w) => stripTashkil(w.text) == 'ٱلرسول';
    final i = lines.indexWhere((l) => l.isText && l.words.any(rasul));
    final at = lines[i].words.indexWhere(rasul);
    bool greyed(AtlasLine l, int w) => l.glyphColors[w].contains(grey);
    final on = buildAtlasLine(spec('uthmani', 87, i), atlas, 0);
    expect(greyed(on, at), isTrue);
    expect(greyed(on, at - 1), isTrue);
    expect(on.glyphColors[at], contains(ink));
    final off = buildAtlasLine(spec('uthmani', 87, i, on: false), atlas, 0);
    expect(off.wasl, isEmpty);
    expect(off.glyphColors.expand((c) => c), isNot(contains(grey)));
    final w = lines[i].words[at];
    final recited = buildAtlasLine(spec('uthmani', 87, i, ayah: w.ayah, word: w.wordIdx), atlas, 0);
    expect(greyed(recited, at), isFalse);
    final hidden =
        buildAtlasLine(spec('uthmani', 87, i, hideFrom: lines[i].firstTok + at), atlas, 0);
    expect(hidden.wasl.length, lessThan(on.wasl.length));
    expect(greyed(hidden, at - 1), isFalse);
  });

  testWidgets('the Reader: arrows when they\'re on, gone when off', (tester) async {
    tester.view.physicalSize = const Size(1000, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final s = AppSettings();
    final p = ProgressStore();
    await s.load();
    await p.load();
    expect(s.waslArrows, isFalse);
    s
      ..onboarded = true
      ..desktopMode = 'on'
      ..waslArrows = true;
    final m = MarksStore(persistence: MemoryMarksPersistence(), saveDelay: Duration.zero);
    await m.load();
    final meta = (await tester.runAsync(QuranRepo.meta))![111];
    await tester.pumpWidget(MarksScope(
      store: m,
      child: SettingsScope(
        settings: s,
        child: ProgressScope(
          progress: p,
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            locale: const Locale('en'),
            home: SurahReaderScreen(meta: meta),
          ),
        ),
      ),
    ));
    Future<void> settle() async {
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
        await tester.pump(const Duration(milliseconds: 60));
      }
    }

    await settle();
    int arcs() => tester
        .renderObjectList<RenderAyahText>(find.byType(AyahText))
        .fold(0, (n, r) => n + r.debugArcs.length);
    // قُلۡ هُوَ ٱللَّهُ أَحَدٌ · ٱللَّهُ ٱلصَّمَدُ
    expect(arcs(), 2);
    // Its button, beside the tajwīd colours'.
    await tester.tap(find.byKey(const ValueKey('wasl-button')));
    expect(s.waslArrows, isFalse);
    await settle();
    expect(arcs(), 0);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  });
}

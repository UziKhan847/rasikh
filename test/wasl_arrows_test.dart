import 'dart:convert';

import 'package:material_ui/material_ui.dart';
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

  Future<List<String>> ends(String script, int surah, int ayah, {bool inner = false}) async {
    final metas = await QuranRepo.meta();
    final g = metas.take(surah - 1).fold(0, (a, m) => a + m.ayahs) + ayah - 1;
    final text = (await QuranRepo.ayahs(surah, script))[ayah - 1];
    final all = (await ReaderWasl.load(script))[g];
    final j = inner ? all.inner : all.joins;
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

  test('within words: وَٱلشَّمۡسِ to the shīn, بِٱللَّهِ to the lām, وَٱتَّقُواْ to the tāʾ', () async {
    for (final script in ['uthmani', 'indopak']) {
      expect(await ends(script, 91, 1, inner: true), ['وش']);
      expect(await ends(script, 91, 2, inner: true), ['ول']);
      expect(await ends(script, 5, 35, inner: true), ['وب']);
      // Long vowels aren't: وَلَا ٱلضَّآلِّينَ.
      expect(await ends(script, 1, 7, inner: true), isEmpty);
    }
  });

  test('the vowel to begin with: the article\'s, the verb\'s own third letter\'s', () async {
    Future<List<int>> of(int surah, int ayah) async {
      final metas = await QuranRepo.meta();
      final g = metas.take(surah - 1).fold(0, (a, m) => a + m.ayahs) + ayah - 1;
      final j = (await ReaderWasl.load('uthmani'))[g].starts;
      return [for (var i = 1; i < j.length; i += 2) j[i]];
    }

    expect(await of(1, 2), [0]); // ٱلۡحَمۡدُ
    expect(await of(9, 31), [1]); // ٱتَّخَذُوٓاْ: not the plural's ḍammah
    expect(await of(1, 6), [1]); // ٱهۡدِنَا
    expect(await of(16, 125), [2]); // ٱدۡعُ
    expect(await of(46, 4), isEmpty); // ٱئۡتُونِي: إِيتُونِي, more than a vowel
    expect(await of(1, 1), isEmpty);
  });

  test('a setting saved before there were levels', () async {
    Future<int> levelOf(Map<String, Object> saved) async {
      SharedPreferences.setMockInitialValues({'noor.settings.v1': jsonEncode(saved)});
      final s = AppSettings();
      await s.load();
      return s.waslLevel;
    }

    expect(await levelOf({'waslArrows': true}), 1);
    expect(await levelOf({'waslArrows': false}), 0);
    expect(await levelOf({'waslLevel': 2}), 2);
  });

  MushafLineSpec spec(String script, int page, int i, {bool on = true, int hideFrom = -1, int word = -1, int ayah = -1, int level = 1, bool vowels = false}) =>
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
        wasl: on ? (arrow: arrow, silent: grey, level: level, vowels: vowels) : null,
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

  for (final (script, within, starts) in [('uthmani', 2711, 264), ('indopak', 2711, 83)]) {
    test('on the page, $script: arrows within words at the second level only; vowels on their own', () {
      final atlas = MushafAtlas.of(script)!;
      expect(atlas.wasl!.inner!.length, within);
      expect(atlas.wasl!.starts.length, starts);
      var one = 0, two = 0, begun = 0;
      final narrow = <String>[];
      for (var page = 1; page <= MushafRepo.pageCountSync(script); page++) {
        for (final (i, l) in MushafRepo.pageSync(script, page)!.indexed) {
          if (!l.isText) continue;
          one += buildAtlasLine(spec(script, page, i), atlas, 0).wasl.length;
          final all = buildAtlasLine(spec(script, page, i, level: 2), atlas, 0);
          two += all.wasl.length;
          expect(all.startVowels, isEmpty);
          for (final a in all.wasl) {
            if (a.from == null || a.to == null) continue;
            final w = a.from!.dx - a.to!.dx;
            if (w < 3) narrow.add('$page:$i $w');
          }
          final v = buildAtlasLine(spec(script, page, i, level: 0, vowels: true), atlas, 0);
          expect(v.wasl, isEmpty);
          begun += v.startVowels.length;
          // Over the line's letters, or under them.
          for (final (at, vowel) in v.startVowels) {
            expect(at.dy, vowel == StartVowel.kasra ? greaterThan(0) : lessThan(-10));
          }
        }
      }
      // Right to left, and wide enough to see.
      expect(narrow, isEmpty);
      expect(two - one, within);
      expect(begun, starts);
    });
  }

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
    expect(s.waslLevel, 0);
    s
      ..onboarded = true
      ..desktopMode = 'on'
      ..waslLevel = 1;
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
    // Within words next (no such word here), then off.
    await tester.tap(find.byKey(const ValueKey('wasl-button')));
    expect(s.waslLevel, 2);
    await settle();
    expect(arcs(), 2);
    await tester.tap(find.byKey(const ValueKey('wasl-button')));
    expect(s.waslLevel, 0);
    await settle();
    expect(arcs(), 0);
    // ٱللَّهُ ٱلصَّمَدُ begins with a fatḥah, the arrows off.
    List<StartVowel> vowels() => [
          for (final r in tester.renderObjectList<RenderAyahText>(find.byType(AyahText)))
            ...r.debugVowels.map((v) => v.$2),
        ];
    expect(vowels(), isEmpty);
    await tester.tap(find.byKey(const ValueKey('start-vowel-button')));
    await settle();
    expect(vowels(), [StartVowel.fatha]);
    expect(arcs(), 0);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
  });

  for (final script in ['uthmani', 'indopak']) {
    for (final bare in [false, true]) {
      testWidgets('the Reader, $script${bare ? ', without signs' : ''}: no arrow lost after a stop\'s sign', (tester) async {
        tester.view.physicalSize = const Size(1000, 1600);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        SharedPreferences.setMockInitialValues({});
        final s = AppSettings();
        final p = ProgressStore();
        await s.load();
        await p.load();
        s
          ..onboarded = true
          ..desktopMode = 'on'
          ..quranScript = script
          ..stripTashkil = bare
          ..waslVowels = true
          ..waslLevel = 2;
        final metas = (await tester.runAsync(QuranRepo.meta))!;
        // بِهِۗ ٱنظُرۡ · ٱلسَّيِّئَةُۚ ٱدۡفَعۡ
        for (final (surah, ayah) in [(6, 46), (41, 34)]) {
          await tester.pumpWidget(SettingsScope(
            settings: s,
            child: ProgressScope(
              progress: p,
              child: MaterialApp(
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                locale: const Locale('en'),
                home: SurahReaderScreen(key: ValueKey(surah), meta: metas[surah - 1], startAyah: ayah),
              ),
            ),
          ));
          for (var i = 0; i < 15; i++) {
            await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
            await tester.pump(const Duration(milliseconds: 60));
          }
          final all = tester.renderObjectList<RenderAyahText>(find.byType(AyahText)).toList();
          expect(all.fold(0, (n, r) => n + r.debugJoins), greaterThan(3));
          for (final r in all) {
            expect(r.debugArcs.where((a) => a.from != null).length, r.debugJoins);
          }
        }
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 5));
      });
    }
  }
}

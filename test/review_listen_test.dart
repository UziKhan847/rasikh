import 'dart:io';
import 'dart:ui' show ImageByteFormat;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:rasikh/core/audio.dart';
import 'package:rasikh/core/follow/follow_model.dart';
import 'package:rasikh/core/follow/follow_session.dart';
import 'package:rasikh/core/l10n.dart';
import 'package:rasikh/core/marks/marks_model.dart';
import 'package:rasikh/core/marks/marks_persistence.dart';
import 'package:rasikh/core/marks/marks_store.dart';
import 'package:rasikh/core/marks/review.dart';
import 'package:rasikh/core/marks/word_ref.dart';
import 'package:rasikh/core/memorize.dart';
import 'package:rasikh/core/memorize_repeat.dart';
import 'package:rasikh/core/settings.dart';
import 'package:rasikh/data/divisions.dart';
import 'package:rasikh/data/mushaf.dart';
import 'package:rasikh/data/mushaf_atlas.dart';
import 'package:rasikh/data/quran.dart';
import 'package:rasikh/screens/marks/review_cards_screen.dart';
import 'package:rasikh/screens/marks/review_listen.dart';
import 'package:rasikh/screens/marks/review_setup_sheet.dart';
import 'package:rasikh/screens/mushaf/memorize_cards_screen.dart';
import 'package:rasikh/screens/mushaf/mushaf_line.dart';
import 'package:rasikh/screens/mushaf_screen.dart';

import 'follow_test.dart' show FakeEngine;
import 'shots/shots_test.dart' show loadFonts;
import 'test_support.dart';

/// Reviewing and memorizing by ear: each time the mark's words (or the
/// āyah) are said counts, and at the number it goes on; choosing the places
/// to review; one outline around a mark over several words.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakeEngine engine;
  late Directory tmp;
  final shots = Platform.environment['SHOTS'];

  setUpAll(() async {
    mockAudioPlugins();
    await loadFonts();
    await QuranRepo.meta();
    await loadMushaf('uthmani');
    tmp = Directory.systemTemp.createTempSync('rasikh_rlisten');
    final dir = '${tmp.path}/low';
    Directory(dir).createSync(recursive: true);
    File('$dir/${FollowModel.model}').openSync(mode: FileMode.write)
      ..truncateSync(FollowModel.files[FollowTier.low]!.first.bytes)
      ..closeSync();
    File('$dir/${FollowModel.tokens}').writeAsStringSync([
      for (final (i, c) in ['<blk>', ...FollowModel.vocabulary.substring(5).split('')].indexed)
        '$c $i',
    ].join('\n'));
    File('$dir/${FollowModel.vad}').writeAsBytesSync([0]);
  });
  tearDownAll(() => tmp.deleteSync(recursive: true));
  setUp(() {
    FollowModel.debugRoot = tmp.path;
    engine = FakeEngine();
    FollowSession.debugEngine = (_, _) async => engine;
  });
  tearDown(() async {
    await FollowSession.instance.stop();
    FollowModel.debugRoot = null;
    FollowSession.debugEngine = null;
  });

  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 8; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
      await t.pump(const Duration(milliseconds: 40));
    }
  }

  Future<(AppSettings, ProgressStore, MarksStore, String)> boot(WidgetTester t, {Size size = const Size(430, 900)}) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues({});
    final s = AppSettings(), p = ProgressStore();
    await s.load();
    await p.load();
    s
      ..onboarded = true
      ..followWarned = true
      ..desktopMode = 'off';
    final m = MarksStore(persistence: MemoryMarksPersistence(), saveDelay: Duration.zero);
    await m.load();
    return (s, p, m, m.ensureActiveBook('Me').id);
  }

  final shotKey = GlobalKey();
  Widget app(AppSettings s, ProgressStore p, MarksStore m, Widget home) => MarksScope(
        store: m,
        child: SettingsScope(
          settings: s,
          child: ProgressScope(
            progress: p,
            child: RepaintBoundary(
              key: shotKey,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                locale: const Locale('en'),
                home: home,
              ),
            ),
          ),
        ),
      );
  Future<void> shot(WidgetTester t, String name) async {
    if (shots == null) return;
    await t.runAsync(() async {
      final b = shotKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final img = await b.toImage(pixelRatio: 2);
      final d = await img.toByteData(format: ImageByteFormat.png);
      File('$shots/$name.png').writeAsBytesSync(d!.buffer.asUint8List());
    });
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 30));
  }

  Future<void> said(WidgetTester t, [int times = 1]) async {
    for (var i = 0; i < times; i++) {
      engine.events_.add(('said', engine.portions.last!.$1));
      await t.pump(const Duration(milliseconds: 20));
    }
  }

  const a = WordRef(36, 31, 2), aTo = WordRef(36, 31, 5), b = WordRef(36, 33, 1);

  group('reviewing', () {
    test('the words listened for: the word, the whole of a run, the āyah, a pair', () async {
      Mark mark(WordRef r, {WordRef? to, List<WordRef>? also, MarkType t = MarkType.mistake}) =>
          Mark(id: 'x', bookId: 'b', ref: r, to: to, also: also, type: t, authorId: '', createdAt: 0, clientUpdated: 0);
      final g = a.globalAyah;
      expect(reviewPortion(mark(a)), ((g, 1), (g, 1)));
      expect(reviewPortion(mark(a, to: aTo)), ((g, 1), (g, 4)));
      final last = MushafRepo.wordCount('uthmani', g) - 1;
      expect(reviewPortion(mark(const WordRef(36, 31, 0))), ((g, 0), (g, last)));
      expect(reviewPortion(mark(a, to: b)), ((g, 1), (b.globalAyah, 0)));
      // Paired words: from the first to the last in one āyah, else its own.
      expect(reviewPortion(mark(a, also: [const WordRef(36, 31, 6)])), ((g, 1), (g, 5)));
      expect(reviewPortion(mark(a, also: [b])), ((g, 1), (g, 1)));
      expect(reviewPortion(mark(a, t: MarkType.fluencyPair)), ((g, 1), (g, 2)));
    });

    Future<(AppSettings, MarksStore, ReviewController)> open(WidgetTester t,
        {bool cards = false, int target = 2, Size size = const Size(430, 900)}) async {
      final (s, p, m, book) = await boot(t, size: size);
      s.reviewRepTarget = target;
      m.addMark(book, a, MarkType.mistake, to: aTo);
      m.addMark(book, b, MarkType.doubt);
      final c = ReviewController.start(m, book, const ReviewQuery(), session: false);
      await t.pumpWidget(app(
          s,
          p,
          m,
          cards
              ? ReviewCardsScreen(controller: c, script: 'uthmani')
              : MushafPageScreen(
                  startPage: MushafRepo.pageOfWord('uthmani', a.globalAyah, 1),
                  script: 'uthmani',
                  home: true,
                  review: c)));
      await settle(t);
      return (s, m, c);
    }

    for (final cards in [false, true]) {
      testWidgets('${cards ? 'cards' : 'the page'}: held, the counter listens; at the number, on; '
          'after the last, off', (t) async {
        final (_, m, c) = await open(t, cards: cards);
        expect(FollowSession.instance.active, isFalse, reason: 'never by itself');
        final first = c.current!;
        m.addRep(first); // counted already today
        await t.pump();
        await t.longPress(find.byKey(const ValueKey('rep-counter')));
        await t.pumpAndSettle();
        await t.tap(find.byKey(const ValueKey('rep-listen')));
        await settle(t);
        final words = FollowSession.instance.words!;
        expect(engine.portions.last,
            (words.indexOf(a.globalAyah, 1), words.indexOf(a.globalAyah, 4)));
        expect(find.byKey(const ValueKey('rep-mic')), findsOneWidget);
        expect(find.byKey(const ValueKey('follow-strip')), findsOneWidget);
        expect(find.text('0/2'), findsWidgets, reason: 'this round, not today');
        await said(t);
        await t.pump();
        expect(find.text('1/2'), findsWidgets);
        expect(m.repsOf(first).today, 2);
        await shot(t, cards ? 'review_cards' : 'review_page');
        await said(t);
        expect(m.repsOf(first).today, 3);
        await t.pump(const Duration(milliseconds: 500));
        expect(c.current!.ref, b);
        expect(engine.portions.last, (words.indexOf(b.globalAyah, 0), words.indexOf(b.globalAyah, 0)));
        await t.pump();
        expect(FollowSession.instance.rounds.value, 0);
        await said(t, 2);
        await t.pump(const Duration(milliseconds: 500));
        await settle(t);
        expect(FollowSession.instance.active, isFalse);
        expect(engine.disposed, isTrue);
        expect(find.textContaining('last mark'), findsOneWidget);
        expect(m.repsOf(c.current!).today, 2);
        await close(t);
      });
    }

    testWidgets('no limit: it stays; a tap counts too; moved by hand, it listens for that',
        (t) async {
      final (_, m, c) = await open(t, target: 0);
      final first = c.current!;
      ReviewListen.of(c).toggle(t.element(find.byKey(const ValueKey('rep-counter'))));
      await settle(t);
      await said(t, 12);
      await t.pump(const Duration(seconds: 1));
      expect(c.current!.id, first.id);
      await t.tap(find.byKey(const ValueKey('rep-counter')));
      await t.pump();
      expect(m.repsOf(first).today, 13);
      expect(ReviewListen.of(c).round, 13);
      c.next();
      await t.pump();
      expect(ReviewListen.of(c).round, 0);
      expect(m.repsOf(c.current!).today, 0);
      // The review ended: the microphone too.
      c.end();
      await settle(t);
      expect(FollowSession.instance.active, isFalse);
      await close(t);
    });

    testWidgets('the reciter playing: not listening until he\'s done', (t) async {
      final (_, _, c) = await open(t);
      ReviewListen.of(c).toggle(t.element(find.byKey(const ValueKey('rep-counter'))));
      await settle(t);
      expect(engine.listening, isTrue);
      AyahAudio.instance.playing.value = true;
      await settle(t);
      expect(engine.listening, isFalse);
      expect(FollowSession.instance.status.value, FollowStatus.paused);
      AyahAudio.instance.playing.value = false;
      await settle(t);
      expect(engine.listening, isTrue);
      expect(FollowSession.instance.status.value, FollowStatus.listening);
      c.end();
      await settle(t);
      await close(t);
    });

    testWidgets('another number, typed', (t) async {
      final (s, _, c) = await open(t);
      await t.longPress(find.byKey(const ValueKey('rep-counter')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('rep-target-other')));
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const ValueKey('repeat-number')), '12');
      await t.pump();
      await t.tap(find.byKey(const ValueKey('repeat-number-ok')));
      await t.pumpAndSettle();
      expect(s.reviewRepTarget, 12);
      c.end();
      await close(t);
    });

    testWidgets('a mark over several words: one outline a line', (t) async {
      for (final size in [const Size(430, 900), const Size(900, 430)]) {
        final (_, _, c) = await open(t, size: size);
        final lines = [
          for (final el in find.byType(MushafLineView).evaluate())
            if ((el.renderObject! as RenderMushafLine).laidLine case final l?
                when l.focusBoxes.isNotEmpty)
              (el.renderObject! as RenderMushafLine, l),
        ];
        expect(lines, isNotEmpty);
        for (final (r, l) in lines) {
          expect(l.focusBoxes, hasLength(1));
          final on = [
            for (final (i, w) in r.spec.line.words.indexed)
              if (r.spec.isFocus(w)) l.boxes[i],
          ];
          expect(l.focusBoxes.single.$1, on.map((b) => b.$1).reduce((a, b) => a < b ? a : b));
          expect(l.focusBoxes.single.$2, on.map((b) => b.$2).reduce((a, b) => a > b ? a : b));
        }
        await shot(t, 'outline_${size.width.round()}');
        c.end();
        await close(t);
      }
    });
  });

  test('runs: neighbours join, over a ۝ between; words apart don\'t', () {
    List<(int, int)> runs(String s) => MushafLineSpec.runsOf(s.length,
        focused: (i) => s[i] == 'x', marker: (i) => s[i] == 'o');
    expect(runs('.xxx.'), [(1, 3)]);
    expect(runs('.xxoxx'), [(1, 5)]);
    expect(runs('x.x'), [(0, 0), (2, 2)]);
    expect(runs('.xo.'), [(1, 1)]);
    expect(runs('....'), isEmpty);
  });

  group('memorizing', () {
    testWidgets('each āyah hidden again after each time, and at the number on to the next '
        '(the page turned)', (t) async {
      final (s, p, m, _) = await boot(t);
      s.memorizeRepeat = 2;
      // From the last āyah of page 440's, so the next is on 441.
      final (_, end) = MushafRepo.pageTokens('uthmani', 440);
      final g = MushafRepo.tokenAt('uthmani', end - 1).$1;
      final memo = MemorizeController.startAtToken('uthmani', MushafRepo.tokenOf('uthmani', g, 0));
      await t.pumpWidget(app(s, p, m,
          MushafPageScreen(startPage: 440, script: 'uthmani', home: true, memorize: memo)));
      await settle(t);
      // Two words in by hand: it begins at the āyah's start all the same.
      memo.nextWord();
      memo.nextWord();
      await t.tap(find.byKey(const ValueKey('memo-listen')).first);
      await settle(t);
      final words = FollowSession.instance.words!;
      final t0 = MushafRepo.tokenOf('uthmani', g, 0), t1 = MushafRepo.tokenOf('uthmani', g, -1) + 1;
      expect(memo.revealedEnd, t0);
      final first = words.indexOf(g, 0);
      expect(engine.portions.last, (first, words.indexOf(g, 999)));
      engine.events_.add(('progress', first + 1));
      await t.pump();
      expect(memo.revealedEnd, greaterThanOrEqualTo(t0 + 2));
      await said(t);
      expect(memo.revealedEnd, t1, reason: 'said: all of it shows');
      expect(find.text('1/2'), findsOneWidget);
      await shot(t, 'memo_said');
      await t.pump(const Duration(milliseconds: 1200));
      expect(memo.revealedEnd, t0, reason: 'and is hidden again');
      expect(memo.viewPage, 440);
      await said(t);
      await settle(t);
      expect(memo.revealedEnd, t1, reason: 'left showing');
      expect(engine.portions.last!.$1, words.indexOf(g + 1, 0));
      expect(memo.viewPage, 441);
      expect(FollowSession.instance.rounds.value, 0);
      // On by hand: the āyah after, from 0.
      await said(t);
      await t.pump();
      memo.nextVerse();
      await t.pump();
      expect(MemorizeRepeat.of(memo)!.ayah, g + 2);
      expect(FollowSession.instance.rounds.value, 0);
      expect(memo.revealedEnd, MushafRepo.tokenOf('uthmani', g + 2, 0));
      await t.pump(const Duration(seconds: 2));
      memo.prevVerse();
      await t.pump();
      expect(MemorizeRepeat.of(memo)!.ayah, g + 1);
      await close(t);
    });

    testWidgets('cards: no limit, it stays; held, the microphone turns it off and on',
        (t) async {
      final (s, p, m, _) = await boot(t);
      final g = MushafRepo.globalAyahOf(112, 1);
      final memo = MemorizeController.startAtToken('uthmani', MushafRepo.tokenOf('uthmani', g, 0));
      await t.pumpWidget(app(s, p, m, MemorizeCardsScreen(controller: memo)));
      await settle(t);
      await t.longPress(find.byKey(const ValueKey('memo-listen')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('verse-repeat--1')));
      await settle(t);
      await t.pumpAndSettle(const Duration(milliseconds: 50));
      expect(s.memorizeRepeat, -1);
      expect(FollowSession.instance.active, isTrue, reason: 'chosen, it begins');
      for (var i = 0; i < 12; i++) {
        await said(t);
        await t.pump(const Duration(milliseconds: 1200));
      }
      expect(MemorizeRepeat.of(memo)!.ayah, g);
      expect(FollowSession.instance.rounds.value, 12);
      await shot(t, 'memo_cards');
      await t.longPress(find.byKey(const ValueKey('memo-listen')));
      await t.pump(const Duration(milliseconds: 400));
      await t.tap(find.byKey(const ValueKey('verse-repeat-0')));
      await settle(t);
      expect(engine.portions.last, isNull, reason: 'following as before');
      expect(MemorizeRepeat.of(memo), isNull);
      expect(FollowSession.instance.active, isTrue);
      await close(t);
    });

    test('kept with the settings', () async {
      SharedPreferences.setMockInitialValues({});
      final s = AppSettings();
      await s.load();
      s.update(() => s.memorizeRepeat = -1);
      await Future<void>.delayed(const Duration(seconds: 1));
      final copy = AppSettings();
      await copy.load();
      expect(copy.memorizeRepeat, -1);
    });
  });

  group('choosing what to review', () {
    test('several numbers of a division, or āyāt', () async {
      final m = MarksStore(persistence: MemoryMarksPersistence(), saveDelay: Duration.zero);
      await m.load();
      final book = m.ensureActiveBook('Me').id;
      for (final r in const [WordRef(2, 5, 1), WordRef(2, 255, 1), WordRef(36, 31, 2), WordRef(114, 1, 1)]) {
        m.addMark(book, r, MarkType.mistake);
      }
      List<String> refs(ReviewQuery q) =>
          [for (final x in buildReviewQueue(m, book, q)) '${x.ref.surah}:${x.ref.ayah}'];
      expect(refs(const ReviewQuery(division: Division.surah, numbers: {36, 114})), ['36:31', '114:1']);
      expect(refs(const ReviewQuery(division: Division.surah, number: 2)), ['2:5', '2:255']);
      final v = ReviewQuery(
          verses: {ReviewQuery.verseKey(2, 255), ReviewQuery.verseKey(114, 1)});
      expect(refs(v), ['2:255', '114:1']);
      expect(refs(v.copyWith(status: ReviewStatus.any)), ['2:255', '114:1']);
      expect(refs(v.copyWith(everywhere: true)), hasLength(4));
    });

    for (final size in [const Size(400, 860), const Size(860, 400)]) {
      testWidgets('only places with marks, several at once (${size.width.round()})', (t) async {
        final (s, p, m, book) = await boot(t, size: size);
        m.addMark(book, a, MarkType.mistake, to: aTo);
        m.addMark(book, b, MarkType.doubt);
        m.addMark(book, const WordRef(2, 5, 1), MarkType.mistake);
        for (var n = 78; n < 92; n++) {
          m.addMark(book, WordRef(n, 2, 1), MarkType.doubt);
        }
        (ReviewQuery, ReviewView)? got;
        await t.pumpWidget(app(
            s,
            p,
            m,
            Builder(
                builder: (context) => Scaffold(
                    body: TextButton(
                        onPressed: () async => got = await showReviewSetup(context,
                            store: m,
                            bookId: book,
                            script: 'uthmani',
                            page: MushafRepo.pageOfWord('uthmani', a.globalAyah, 1)),
                        child: const Text('go'))))));
        await t.tap(find.text('go'));
        await t.pumpAndSettle();
        Future<void> tap(String key) async {
          await t.ensureVisible(find.byKey(ValueKey(key)));
          await t.pumpAndSettle();
          await t.tap(find.byKey(ValueKey(key)));
          await t.pumpAndSettle();
        }

        // The verses of the page in view with marks: ticked.
        await tap('where-verse');
        expect(find.textContaining('Start'), findsOneWidget);
        expect(find.textContaining('2 marks'), findsOneWidget);
        // Sūrahs: many, so a list with a search; Yā-Sīn ticked.
        await tap('where-surah');
        await shot(t, 'setup_${size.width.round()}');
        bool ticked(int n) =>
            t.widget<CheckboxListTile>(find.byKey(ValueKey('place-$n'))).value!;
        await t.ensureVisible(find.byKey(const ValueKey('place-find')));
        await t.enterText(find.byKey(const ValueKey('place-find')), 'yasin');
        await t.pumpAndSettle();
        expect(ticked(36), isTrue);
        expect(find.byKey(const ValueKey('place-2')), findsNothing);
        await t.enterText(find.byKey(const ValueKey('place-find')), '2');
        await t.pumpAndSettle();
        await tap('place-2');
        expect(find.byKey(const ValueKey('place-3')), findsNothing, reason: 'no marks there');
        expect(find.textContaining('3 marks'), findsOneWidget);
        await t.ensureVisible(find.textContaining('Start'));
        await t.tap(find.textContaining('Start'));
        await t.pumpAndSettle();
        expect(got!.$1.numbers, {2, 36});
        expect([for (final x in buildReviewQueue(m, book, got!.$1)) x.ref.surah], [2, 36, 36]);
        await close(t);
      });
    }
  });

  test('atlas there for the renders', () => expect(MushafAtlas.of('uthmani'), isNotNull));
}

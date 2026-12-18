import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:rasikh/core/l10n.dart';
import 'package:rasikh/core/marks/marks_model.dart';
import 'package:rasikh/core/marks/marks_persistence.dart';
import 'package:rasikh/core/marks/marks_store.dart';
import 'package:rasikh/core/marks/print_code.dart';
import 'package:rasikh/core/marks/word_ref.dart';
import 'package:rasikh/core/settings.dart';
import 'package:rasikh/core/sync/wire.dart';
import 'package:rasikh/data/mushaf.dart';
import 'package:rasikh/data/quran.dart';
import 'package:rasikh/screens/mushaf/mushaf_line.dart';
import 'package:rasikh/screens/mushaf_screen.dart';

import 'test_support.dart';

/// Words apart, one mistake: a mark's paired words ([Mark.also]) — kept,
/// synced, printed, drawn and reviewed with it, nothing between.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    mockAudioPlugins();
    await QuranRepo.meta();
    await MushafRepo.ensure('uthmani');
    MarksStore.ayahWords = (g) => MushafRepo.wordCount('uthmani', g);
  });

  Future<(MarksStore, String)> store() async {
    final m = MarksStore(
      persistence: MemoryMarksPersistence(),
      saveDelay: Duration.zero,
    );
    await m.load();
    return (m, m.ensureActiveBook('Me').id);
  }

  const a = WordRef(2, 255, 3), b = WordRef(2, 255, 9), c = WordRef(2, 256, 2);

  test(
    'a pair: its words and none between, under each word; kept and read back',
    () async {
      final (m, book) = await store();
      m.addMark(book, a, MarkType.mistake, also: [c, b, a, c]);
      final mark = m.marksOf(book).single;
      expect(mark.also, [
        b,
        c,
      ], reason: 'in order, its own word and repeats left off');
      expect(mark.isPair && mark.isMulti && !mark.isSpan, isTrue);
      expect(mark.spanWords(MarksStore.ayahWords), [a, b, c]);
      for (final w in [a, b, c]) {
        expect(m.marksAt(book, w), [mark], reason: '$w');
      }
      expect(
        m.marksAt(book, const WordRef(2, 255, 4)),
        isEmpty,
        reason: 'nothing between',
      );
      // Saved and read back; on the wire and back.
      expect(Mark.fromJson(mark.toJson()).also, [b, c]);
      final wire = Wire.toWire(MarkKinds.mark, mark);
      expect(wire['also'], '2:255:9,2:256:2');
      expect((Wire.fromWire(MarkKinds.mark, wire) as Mark).also, [b, c]);
      // A mark from before pairs (or an old app): none.
      expect(
        (Wire.fromWire(MarkKinds.mark, {...wire}..remove('also')) as Mark).also,
        isEmpty,
      );
      await m.flush();
    },
  );

  test('bad text is left out; never more than six words', () {
    expect(decodeAlso('2:255:9,x,0:1:1,2:255,1:1:1'), const [
      WordRef(1, 1, 1),
      b,
    ]);
    expect(
      decodeAlso([for (var w = 1; w < 12; w++) '2:255:$w'].join(',')),
      hasLength(5),
    );
    expect(
      MarksStore.pairOf(a, null, [
        for (var w = 1; w < 12; w++) WordRef(2, 255, w),
      ]),
      hasLength(Mark.maxPair - 1),
    );
  });

  test('pairing an existing mark: the words given are its pair; an earlier '
      'one becomes its first', () async {
    final (m, book) = await store();
    m.addMark(book, b, MarkType.tajwid);
    final mark = m.marksOf(book).single;
    final op = m.setPair(mark, [c, a]);
    expect(mark.ref, a);
    expect(mark.also, [b, c]);
    expect(m.marksAt(book, b), [mark]);
    m.setPair(mark, [b]);
    expect(mark.also, [b], reason: 'c taken off');
    m.setPair(mark, const []);
    expect((mark.ref, mark.also.isEmpty), (a, true));
    expect(op.changes.single.$1, MarkKinds.mark);
    // A run keeps its first word; the paired one apart from it.
    m.addMark(
      book,
      const WordRef(3, 1, 1),
      MarkType.mistake,
      to: const WordRef(3, 1, 3),
    );
    final run = m.marksOf(book).firstWhere((x) => x.isSpan);
    m.setPair(run, const [WordRef(3, 1, 2), WordRef(3, 2, 1)]);
    expect(run.also, const [
      WordRef(3, 2, 1),
    ], reason: 'a word of its run isn\'t paired again');
    expect(run.spanWords(MarksStore.ayahWords), hasLength(4));
    await m.flush();
  });

  test(
    'a printed page\'s code keeps the pair; one without stays the old format',
    () {
      final with2 = encodePageCode(
        PageCode(
          bookId: 'b1',
          bookName: 'Me',
          script: 'uthmani',
          page: 42,
          marks: [
            CodedMark(
              a,
              MarkType.mistake,
              also: const [b, c],
              comment: 'swapped',
            ),
            const CodedMark(WordRef(2, 257, 1), MarkType.doubt),
          ],
        ),
      );
      final back = decodePageCode(with2)!;
      expect(back.marks.first.also, [b, c]);
      expect(back.marks.first.type, MarkType.mistake);
      expect(back.marks.first.comment, 'swapped');
      expect(back.marks.last.also, isEmpty);
      expect(back.marks.last.type, MarkType.doubt);
      final plain = encodePageCode(
        const PageCode(
          bookId: 'b1',
          bookName: 'Me',
          script: 'uthmani',
          page: 42,
          marks: [CodedMark(a, MarkType.mistake)],
        ),
      );
      expect(
        base45Decode(plain.substring(5)).first,
        1,
        reason: 'older apps still read it',
      );
      expect(base45Decode(with2.substring(5)).first, 2);
    },
  );

  test('review focus: the paired words too, nothing between', () {
    bool f(WordRef w) =>
        MushafLineSpec.inFocus(w.key, a.key, -1, [b.key, c.key]);
    expect([a, b, c].every(f), isTrue);
    expect(f(const WordRef(2, 255, 4)), isFalse);
    expect(f(const WordRef(2, 256, 1)), isFalse);
  });

  Future<(MarksStore, String)> home(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1400, 900);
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
      ..desktopMode = 'on';
    final (m, book) = await store();
    await tester.pumpWidget(
      MarksScope(
        store: m,
        child: SettingsScope(
          settings: s,
          child: ProgressScope(
            progress: p,
            child: MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              locale: const Locale('en'),
              home: const MushafPageScreen(
                home: true,
                startPage: 50,
                script: 'uthmani',
              ),
            ),
          ),
        ),
      ),
    );
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pump(const Duration(milliseconds: 80));
    }
    return (m, book);
  }

  Map<(int, int), Offset> wordsOnScreen(WidgetTester tester) {
    final out = <(int, int), Offset>{};
    void visit(RenderObject o) {
      if (o is RenderMushafLine && o.attached && o.spec.page == 50) {
        final ws = o.spec.line.words;
        for (var i = 0; i < ws.length; i++) {
          final r = o.wordRect(i);
          if (r != null && !ws[i].isMarker) {
            out[(ws[i].ayah, ws[i].wordIdx)] = o.localToGlobal(r.center);
          }
        }
      }
      o.visitChildren(visit);
    }

    visit(tester.binding.rootElement!.renderObject!);
    return out;
  }

  testWidgets('Ctrl held and words clicked: they show picked; let go of Ctrl, '
      'the menu; a kind marks them alone as one mark', (tester) async {
    final (m, book) = await home(tester);
    final words = wordsOnScreen(tester);
    final g = words.keys
        .map((k) => k.$1)
        .firstWhere(
          (g) => words.containsKey((g, 0)) && words.containsKey((g, 4)),
        );
    final screen = tester.state<State<MushafPageScreen>>(
      find.byType(MushafPageScreen),
    );
    Map<int, MarkVisual> drawn() =>
        (screen as dynamic).debugMarkVisuals as Map<int, MarkVisual>;
    Future<void> click(Offset at) async {
      final mouse = await tester.startGesture(
        at,
        kind: PointerDeviceKind.mouse,
      );
      await mouse.up();
      await tester.pump();
    }

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await click(words[(g, 0)]!);
    await click(words[(g, 4)]!);
    await click(words[(g, 2)]!);
    await click(words[(g, 2)]!); // again: unpicked
    expect(
      drawn()[WordRef.fromGlobal(g, 0).key]?.open,
      MarkType.mistake,
      reason: 'picked',
    );
    expect(drawn()[WordRef.fromGlobal(g, 4).key]?.open, MarkType.mistake);
    expect(drawn()[WordRef.fromGlobal(g, 2).key], isNull, reason: 'unpicked');
    expect(
      find.text('Tajwīd'),
      findsNothing,
      reason: 'no menu while Ctrl is held',
    );
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.text('Tajwīd'), findsOneWidget);
    expect(
      find.text('Pair'),
      findsNothing,
      reason: 'no fluency pairs for words apart',
    );
    expect(m.marksOf(book), isEmpty);
    await tester.tap(find.text('Tajwīd'));
    await tester.pumpAndSettle();
    final mark = m.marksOf(book).single;
    expect(mark.type, MarkType.tajwid);
    expect((mark.ref, mark.to), (WordRef.fromGlobal(g, 0), null));
    expect(mark.also, [WordRef.fromGlobal(g, 4)]);
    for (final w in [1, 2, 3]) {
      expect(
        drawn()[WordRef.fromGlobal(g, w).key],
        isNull,
        reason: 'nothing between',
      );
    }
    expect(drawn()[WordRef.fromGlobal(g, 4).key]?.open, MarkType.tajwid);

    // One word with Ctrl: its own menu; Esc while picking: nothing.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await click(words[(g, 1)]!);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.text('Tajwīd'), findsNothing);
    expect(drawn()[WordRef.fromGlobal(g, 1).key], isNull);
    await tester.pump(const Duration(seconds: 3));
    await m.flush();
  });

  testWidgets(
    '"Pair with…" on a mark\'s sheet: taps pick words, Done keeps them',
    (tester) async {
      final (m, book) = await home(tester);
      final words = wordsOnScreen(tester);
      final g = words.keys
          .map((k) => k.$1)
          .firstWhere(
            (g) => words.containsKey((g, 0)) && words.containsKey((g, 3)),
          );
      m.addMark(book, WordRef.fromGlobal(g, 0), MarkType.mistake);
      await tester.pump();
      final mark = m.marksOf(book).single;
      // The mark's sheet (held on a touch screen; More… here).
      final menu = await tester.startGesture(
        words[(g, 0)]!,
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await menu.up();
      await tester.pumpAndSettle();
      await tester.tap(find.text('More…'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Pair with…'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('pair-bar')), findsOneWidget);
      await tester.tapAt(words[(g, 3)]!);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.textContaining('2 words'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('pair-done')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('pair-bar')), findsNothing);
      expect(mark.also, [WordRef.fromGlobal(g, 3)]);
      expect(m.marksAt(book, WordRef.fromGlobal(g, 3)), [mark]);
      await tester.pump(const Duration(seconds: 3));
      await m.flush();
    },
  );
}

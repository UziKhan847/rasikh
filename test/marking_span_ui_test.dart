import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:rasikh/core/l10n.dart';
import 'package:rasikh/core/marks/marks_model.dart';
import 'package:rasikh/core/marks/marks_persistence.dart';
import 'package:rasikh/core/marks/marks_store.dart';
import 'package:rasikh/core/marks/review.dart';
import 'package:rasikh/core/marks/word_ref.dart';
import 'package:rasikh/core/settings.dart';
import 'package:rasikh/core/theme.dart';
import 'package:rasikh/data/divisions.dart';
import 'package:rasikh/data/mushaf.dart';
import 'package:rasikh/data/quran.dart';
import 'package:rasikh/screens/marks/review_bar.dart';
import 'package:rasikh/screens/mushaf/mushaf_line.dart';
import 'package:rasikh/screens/mushaf/mushaf_zoom.dart';
import 'package:rasikh/screens/mushaf_screen.dart';
import 'package:rasikh/ui/mark_style.dart';

import 'test_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    mockAudioPlugins();
    await QuranRepo.meta();
    await MushafRepo.ensure('uthmani');
    MarksStore.ayahWords = (g) => MushafRepo.wordCount('uthmani', g);
  });

  Future<(MarksStore, String)> home(WidgetTester tester, {void Function(AppSettings)? set}) async {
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
    set?.call(s);
    final m = MarksStore(persistence: MemoryMarksPersistence(), saveDelay: Duration.zero);
    await m.load();
    final b = m.ensureActiveBook('Me').id;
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
            home: const MushafPageScreen(home: true, startPage: 50, script: 'uthmani'),
          ),
        ),
      ),
    ));
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump(const Duration(milliseconds: 80));
    }
    return (m, b);
  }

  /// Where each word of page 50's lines is on the screen.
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

  testWidgets('Shift and a drag from one word to one in the next āyah: the '
      'words show as they\'ll be marked; let go, the right-click menu for them '
      'all, one mark over all of them; Shift and a click, one word as ever', (tester) async {
    final (m, b) = await home(tester);
    final words = wordsOnScreen(tester);
    // Two āyāt on screen, one after the other.
    final g = words.keys
        .map((k) => k.$1)
        .firstWhere((g) => words.containsKey((g, 0)) && words.containsKey((g, 1)) &&
            words.containsKey((g + 1, 1)) && words.containsKey((g + 1, 3)));
    final from = words[(g, 1)]!, to = words[(g + 1, 1)]!;

    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    final mouse = await tester.startGesture(from, kind: PointerDeviceKind.mouse);
    await tester.pump();
    await mouse.moveTo(Offset.lerp(from, to, .5)!);
    await mouse.moveTo(to);
    await tester.pump();
    expect(find.byKey(const ValueKey('span-label')), findsOneWidget, reason: 'where it runs');
    // Every word it will mark shows as marked while dragging, nothing yet saved.
    final screen = tester.state<State<MushafPageScreen>>(find.byType(MushafPageScreen));
    Map<int, MarkVisual> drawn() => (screen as dynamic).debugMarkVisuals as Map<int, MarkVisual>;
    expect(m.marksOf(b), isEmpty);
    for (final k in [WordRef.fromGlobal(g, 1), WordRef.fromGlobal(g, 2), WordRef.fromGlobal(g + 1, 1)]) {
      expect(drawn()[k.key]?.open, MarkType.mistake, reason: '$k');
    }
    expect(drawn()[WordRef.fromGlobal(g + 1, 3).key], isNull, reason: 'past the end');
    await mouse.up();
    await tester.pump();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('span-label')), findsNothing);
    // The right-click menu, for all the words (no single word's sheet);
    // they stay lit while it's open.
    expect(find.text('Tajwīd'), findsOneWidget);
    expect(find.text('Copy'), findsOneWidget);
    expect(find.text('More…'), findsNothing);
    expect(m.marksOf(b), isEmpty, reason: 'nothing marked until it\'s chosen');
    expect(drawn()[WordRef.fromGlobal(g, 2).key], isNotNull);
    await tester.tap(find.text('Mistake'));
    await tester.pumpAndSettle();
    expect(find.text('Tajwīd'), findsNothing);
    expect(drawn()[WordRef.fromGlobal(g + 1, 3).key], isNull, reason: 'the preview gone');

    final mark = m.marksOf(b).single;
    expect(mark.type, MarkType.mistake);
    expect(mark.ref, WordRef.fromGlobal(g, 1));
    expect(mark.to, WordRef.fromGlobal(g + 1, 1));
    final n = MushafRepo.wordCount('uthmani', g);
    for (var w = 1; w < n; w++) {
      expect(m.marksAt(b, WordRef.fromGlobal(g, w)), hasLength(1));
    }
    expect(m.marksAt(b, WordRef.fromGlobal(g + 1, 0)), hasLength(1));
    expect(m.marksAt(b, WordRef.fromGlobal(g, 0)), isEmpty);

    // A click (no drag) with Shift: that word alone, as before.
    final other = words[(g + 1, 3)]!;
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    final click = await tester.startGesture(other, kind: PointerDeviceKind.mouse);
    await click.up();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(m.marksOf(b), hasLength(2));
    expect(m.marksAt(b, WordRef.fromGlobal(g + 1, 3)).single.to, isNull);
    await tester.pump(const Duration(seconds: 3));
    await m.flush();
  });

  testWidgets('Mark mode, a finger held on a word and dragged: the same — the '
      'words shown, the menu for them all; held and let go without moving, '
      'the word\'s sheet; Esc marks nothing', (tester) async {
    final (m, b) = await home(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyM); // Mark mode
    await tester.pumpAndSettle();
    final words = wordsOnScreen(tester);
    final g = words.keys
        .map((k) => k.$1)
        .firstWhere((g) => words.containsKey((g, 1)) && words.containsKey((g, 3)));
    final from = words[(g, 1)]!, to = words[(g, 3)]!;
    final screen = tester.state<State<MushafPageScreen>>(find.byType(MushafPageScreen));
    Map<int, MarkVisual> drawn() => (screen as dynamic).debugMarkVisuals as Map<int, MarkVisual>;

    final finger = await tester.startGesture(from);
    await tester.pump(const Duration(milliseconds: 600)); // held
    expect(drawn()[WordRef.fromGlobal(g, 1).key]?.open, MarkType.mistake,
        reason: 'held: the word shows as it would be marked');
    await finger.moveTo(Offset.lerp(from, to, .5)!);
    await finger.moveTo(to);
    await tester.pump();
    expect(drawn()[WordRef.fromGlobal(g, 2).key]?.open, MarkType.mistake);
    await finger.up();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Doubt'));
    await tester.pumpAndSettle();
    final mark = m.marksOf(b).single;
    expect(mark.type, MarkType.doubt);
    expect((mark.ref, mark.to), (WordRef.fromGlobal(g, 1), WordRef.fromGlobal(g, 3)));

    // Held without moving: the word's sheet, nothing marked.
    final hold = await tester.startGesture(words[(g, 3)]!);
    await tester.pump(const Duration(milliseconds: 600));
    await hold.up();
    await tester.pumpAndSettle();
    expect(find.byType(PopupMenuItem<String>), findsNothing, reason: 'its sheet, not the menu');
    expect(m.marksOf(b), hasLength(1));
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();

    // Dragged, then Esc: nothing.
    final again = await tester.startGesture(from);
    await tester.pump(const Duration(milliseconds: 600));
    await again.moveTo(to);
    await again.up();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(m.marksOf(b), hasLength(1));
    expect(drawn()[WordRef.fromGlobal(g, 2).key]?.open, MarkType.doubt,
        reason: 'only the mark made before; no preview left');
    await tester.pump(const Duration(seconds: 3));
    await m.flush();
  });

  testWidgets('one page across the width, which scrolls: Shift and a drag takes '
      'the words and leaves the page where it is; a plain drag still scrolls it', (tester) async {
    final (m, b) = await home(tester, set: (s) => s.hifzLandscapePages = 'wide');
    ScrollableState page() => tester
        .stateList<ScrollableState>(find.byType(Scrollable))
        .firstWhere((s) => s.position.axis == Axis.vertical && s.position.maxScrollExtent > 100);
    // Words of two lines that are on the screen.
    final words = {
      for (final e in wordsOnScreen(tester).entries)
        if (e.value.dy > 150 && e.value.dy < 700 && e.value.dx > 200 && e.value.dx < 1200) e.key: e.value,
    };
    final from = words.entries.first;
    final to = words.entries.firstWhere((e) => e.value.dy > from.value.dy + 100);
    final at = page().position.pixels;

    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    final mouse = await tester.startGesture(from.value, kind: PointerDeviceKind.mouse);
    await tester.pump();
    for (var i = 1; i <= 8; i++) {
      await mouse.moveTo(Offset.lerp(from.value, to.value, i / 8)!);
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(page().position.pixels, at, reason: 'the page stays');
    await mouse.up();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
    expect(page().position.pixels, at);
    await tester.tap(find.text('Mistake'));
    await tester.pumpAndSettle();
    final mark = m.marksOf(b).single;
    expect(mark.ref, WordRef.fromGlobal(from.key.$1, from.key.$2));
    expect(mark.to, WordRef.fromGlobal(to.key.$1, to.key.$2));

    final plain = await tester.startGesture(to.value, kind: PointerDeviceKind.mouse);
    for (var i = 0; i < 5; i++) {
      await plain.moveBy(const Offset(0, -30));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(page().position.pixels, greaterThan(at), reason: 'without Shift it scrolls');
    await plain.up();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 3));
    await m.flush();
  });

  testWidgets('a note over several words asks for its text', (tester) async {
    final (m, b) = await home(tester);
    final words = wordsOnScreen(tester);
    final g = words.keys
        .map((k) => k.$1)
        .firstWhere((g) => words.containsKey((g, 1)) && words.containsKey((g, 3)));
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    final mouse = await tester.startGesture(words[(g, 1)]!, kind: PointerDeviceKind.mouse);
    await mouse.moveTo(words[(g, 3)]!);
    await mouse.up();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Note'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Read these together');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    final mark = m.marksOf(b).single;
    expect(mark.type, MarkType.note);
    expect(mark.comment, 'Read these together');
    expect(mark.to, WordRef.fromGlobal(g, 3));
    await tester.pump(const Duration(seconds: 3));
    await m.flush();
  });

  testWidgets('the review bar: next on the left, previous on the right, as '
      'the text reads', (tester) async {
    final m = MarksStore(persistence: MemoryMarksPersistence(), saveDelay: Duration.zero);
    await m.load();
    final b = m.ensureActiveBook('Me').id;
    m.addMark(b, const WordRef(2, 10, 1), MarkType.mistake);
    m.addMark(b, const WordRef(2, 20, 1), MarkType.mistake);
    final c = ReviewController.start(m, b, const ReviewQuery(), session: false);
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: const Locale('en'),
      home: Scaffold(
        body: ReviewBar(
          controller: c,
          pal: markPaletteFor(paletteOf(AppTheme.light)),
          bg: Colors.white,
          ink: Colors.black,
          sub: Colors.grey,
          line: Colors.grey,
          accent: Colors.teal,
          onRepeatWord: () {},
          onRepeatVerse: () {},
          onOpenWord: () {},
          onEnd: () {},
        ),
      ),
    ));
    final next = tester.getCenter(find.byTooltip('Next')).dx;
    final prev = tester.getCenter(find.byTooltip('Previous')).dx;
    expect(next, lessThan(prev));
    // And where: the menu of places.
    await tester.tap(find.byKey(const ValueKey('review-where')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('where-surah')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('where-surah')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('where-surah-2')));
    await tester.pumpAndSettle();
    expect(c.where, (Division.surah, 2));
    expect(find.text('Sūrah 2'), findsOneWidget);
  });

  testWidgets('Ctrl and the wheel\'s button, dragged: the zoomed page moves', (tester) async {
    tester.view.physicalSize = const Size(1000, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final t = TransformationController(
        Matrix4.identity()..scaleByDouble(2, 2, 1, 1)..translateByDouble(-200, -200, 0, 1));
    await tester.pumpWidget(MaterialApp(
      home: MushafZoom(
        active: true,
        onActive: (_) {},
        controller: t,
        child: const ColoredBox(color: Colors.white, child: SizedBox.expand()),
      ),
    ));
    final before = t.value.getTranslation();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    final g = await tester.startGesture(const Offset(500, 400),
        kind: PointerDeviceKind.mouse, buttons: kMiddleMouseButton);
    await g.moveBy(const Offset(60, 30));
    await g.up();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    final after = t.value.getTranslation();
    expect(after.x - before.x, closeTo(60, .01));
    expect(after.y - before.y, closeTo(30, .01));
  });
}

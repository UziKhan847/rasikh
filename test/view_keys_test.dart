import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:rasikh/core/keymap.dart';
import 'package:rasikh/core/l10n.dart';
import 'package:rasikh/core/marks/marks_model.dart';
import 'package:rasikh/core/marks/marks_persistence.dart';
import 'package:rasikh/core/marks/marks_store.dart';
import 'package:rasikh/core/marks/review.dart';
import 'package:rasikh/core/marks/word_ref.dart';
import 'package:rasikh/core/settings.dart';
import 'package:rasikh/data/mushaf.dart';
import 'package:rasikh/data/quran.dart';
import 'package:rasikh/screens/keyboard_sheet.dart';
import 'package:rasikh/screens/mushaf/mushaf_line.dart';
import 'package:rasikh/screens/mushaf_screen.dart';

import 'test_support.dart';

/// The keys for the view and the marks: the paper, tajwīd, marks shown,
/// stepping through the marks, and counting a mark's repetitions in review.
const _a = WordRef(2, 255, 3);
const _c = WordRef(3, 2, 1); // a few pages on

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    mockAudioPlugins();
    await QuranRepo.meta();
    await MushafRepo.ensure('uthmani');
    MarksStore.ayahWords = (g) => MushafRepo.wordCount('uthmani', g);
  });

  int page(WordRef r) =>
      MushafRepo.pageOfWord('uthmani', r.globalAyah, r.word0);

  Future<(AppSettings, MarksStore, String)> open(
    WidgetTester tester, {
    ReviewController Function(MarksStore, String)? review,
    bool home = true,
  }) async {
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
    final m = MarksStore(
      persistence: MemoryMarksPersistence(),
      saveDelay: Duration.zero,
    );
    await m.load();
    final b = m.ensureActiveBook('Me').id;
    m.addMark(b, _a, MarkType.mistake);
    m.addMark(b, _c, MarkType.doubt);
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
              home: MushafPageScreen(
                home: home,
                startPage: 50,
                script: 'uthmani',
                review: review?.call(m, b),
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
    return (s, m, b);
  }

  /// The page numbers of the lines on screen with a word in focus.
  Set<int> focusedPages(WidgetTester tester) => {
    for (final el in find.byType(MushafLineView).evaluate())
      if ((el.renderObject! as RenderMushafLine).spec.focus >= 0)
        (el.renderObject! as RenderMushafLine).spec.page,
  };

  Future<void> key(
    WidgetTester tester,
    LogicalKeyboardKey k, {
    bool shift = false,
  }) async {
    if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(k);
    if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  testWidgets('Shift+T the next paper, C tajwīd, Shift+M the marks', (
    tester,
  ) async {
    final (s, m, _) = await open(tester);
    final before = s.mushafPaper;
    await key(tester, LogicalKeyboardKey.keyT, shift: true);
    expect(s.mushafPaper, isNot(before));
    expect(s.isDarkTheme, isFalse, reason: 'T alone is dark mode, not this');
    final tajwid = s.mushafTajwid;
    await key(tester, LogicalKeyboardKey.keyC);
    expect(s.mushafTajwid, !tajwid);
    expect(s.showMarks, isTrue);
    await key(tester, LogicalKeyboardKey.keyM, shift: true);
    expect(s.showMarks, isFalse);
    await tester.pump(const Duration(seconds: 3));
    await m.flush();
  });

  testWidgets('J goes to the next mark and puts it in focus, K back; Esc out '
      'of focus', (tester) async {
    final (_, m, _) = await open(tester);
    // From page 50: its own mark first; past the last, round to the first.
    expect(page(_c), 50);
    await key(tester, LogicalKeyboardKey.keyJ);
    expect(focusedPages(tester), {page(_c)});
    await key(tester, LogicalKeyboardKey.keyJ);
    expect(focusedPages(tester), {page(_a)});
    await key(tester, LogicalKeyboardKey.keyK);
    expect(focusedPages(tester), {
      page(_c),
    }, reason: 'before the first: round to the last');
    await key(tester, LogicalKeyboardKey.escape);
    expect(focusedPages(tester), isEmpty);
    await tester.pump(const Duration(seconds: 3));
    await m.flush();
  });

  testWidgets('reviewing: Enter counts a repetition, Shift+Enter one fewer, '
      'Ctrl+Backspace today\'s back to 0', (tester) async {
    final (_, m, b) = await open(
      tester,
      home: false,
      review: (m, b) =>
          ReviewController.start(m, b, const ReviewQuery(), session: false),
    );
    final mark = m.marksOf(b).firstWhere((x) => x.ref == _a);
    await key(tester, LogicalKeyboardKey.enter);
    await key(tester, LogicalKeyboardKey.enter);
    expect(m.repsOf(mark).today, 2);
    await key(tester, LogicalKeyboardKey.enter, shift: true);
    expect(m.repsOf(mark).today, 1);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await key(tester, LogicalKeyboardKey.backspace);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    expect(m.repsOf(mark).today, 0);
    await tester.pump(const Duration(seconds: 3));
    await m.flush();
  });

  test('every new key is in the shortcuts list, with its name', () {
    const km = Keymap({});
    expect(km.label(KeyAction.nextMushaf), 'Ctrl+Shift+M');
    expect(km.label(KeyAction.mushaf3), 'Alt+3');
    expect(km.allLabels(KeyAction.repCount), 'Enter  ·  Num Enter');
    expect(km.mouseOf(MouseAction.pickWord).label, 'Ctrl+Left click');
    expect(kMushafKeyEditions, hasLength(6));
  });
}

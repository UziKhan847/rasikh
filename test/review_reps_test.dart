import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:rasikh/core/l10n.dart';
import 'package:rasikh/core/marks/marks_model.dart';
import 'package:rasikh/core/marks/marks_persistence.dart';
import 'package:rasikh/core/marks/marks_store.dart';
import 'package:rasikh/core/marks/review.dart';
import 'package:rasikh/core/marks/word_ref.dart';
import 'package:rasikh/core/settings.dart';
import 'package:rasikh/core/sync/memory_backend.dart';
import 'package:rasikh/core/sync/sync_engine.dart';
import 'package:rasikh/core/theme.dart';
import 'package:rasikh/screens/marks/review_bar.dart';
import 'package:rasikh/ui/mark_style.dart';

/// Reviewing: a count of how many times each mark was recited over — today
/// and in all, everyone's, from every device — and a target that moves on.
void main() {
  const w1 = WordRef(2, 255, 3);
  const w2 = WordRef(67, 1, 2);

  group('the store', () {
    late MarksStore m;
    late int clock;
    setUp(() async {
      clock = DateTime(2026, 12, 8, 10).millisecondsSinceEpoch;
      m = MarksStore(
          persistence: MemoryMarksPersistence(), clock: () => clock += 1000, saveDelay: Duration.zero);
      await m.load();
    });

    test('a tap one more; one fewer never below 0; today and in all', () {
      final b = m.ensureActiveBook('Me').id;
      m.addMark(b, w1, MarkType.mistake);
      final mark = m.marksOf(b).single;
      expect(m.repsOf(mark), (today: 0, total: 0));
      m.addRep(mark);
      m.addRep(mark);
      m.addRep(mark);
      expect(m.repsOf(mark), (today: 3, total: 3));
      m.addRep(mark, by: -1);
      expect(m.repsOf(mark).today, 2);
      // The next day: today starts again, the total keeps.
      clock = DateTime(2026, 12, 9, 10).millisecondsSinceEpoch;
      expect(m.repsOf(mark), (today: 0, total: 2));
      m.addRep(mark, by: -1);
      expect(m.repsOf(mark), (today: 0, total: 2));
      m.addRep(mark);
      m.resetRepsToday(mark);
      expect(m.repsOf(mark), (today: 0, total: 2));
      // One row a day.
      expect(m.dirtyRecords(b)[MarkKinds.rep], hasLength(2));
    });

    test('kept, and in a book file; gone with the mark', () async {
      final b = m.ensureActiveBook('Me').id;
      m.addMark(b, w1, MarkType.mistake);
      final mark = m.marksOf(b).single;
      m.addRep(mark);
      m.addRep(mark);
      final copy = MarksStore(persistence: MemoryMarksPersistence(), saveDelay: Duration.zero);
      await copy.load();
      copy.importJson(m.exportJson());
      expect(copy.repsOf(copy.marksOf(b).single).total, 2);
      final added = copy.addCopy(MarksStore.readBooks(m.exportJson()).single);
      expect(copy.repsOf(copy.marksOf(added.id).single).total, 2);
      m.deleteMark(mark);
      expect(m.repsOf(mark).total, 0);
    });
  });

  group('synced', () {
    late MemoryServer server;
    var clock = DateTime(2026, 12, 8, 9).millisecondsSinceEpoch;
    Future<(MarksStore, SyncEngine)> device() async {
      final s = MarksStore(
          persistence: MemoryMarksPersistence(),
          clock: () => clock += 1000,
          saveDelay: const Duration(hours: 1));
      await s.load();
      return (s, SyncEngine(store: s, backend: MemorySyncBackend(server)));
    }

    setUp(() => server = MemoryServer());

    test('the teacher sees the student\'s count; two devices add up', () async {
      final (student, sEngine) = await device();
      final (teacher, tEngine) = await device();
      final (phone2, pEngine) = await device();
      await sEngine.signUp('zayd', 'pw-zayd-1');
      final b = student.ensureActiveBook('Zayd').id;
      await sEngine.enableSync(b);
      final inv = await sEngine.invite(b, BookRole.checker);
      await tEngine.signUp('ustadh', 'pw-ustadh-1');
      await tEngine.join(inv.code);

      student.addMark(b, w1, MarkType.mistake);
      final mark = student.marksOf(b).single;
      await sEngine.syncNow();
      // The same account on a second phone, counting apart before they sync.
      await pEngine.signIn('zayd', 'pw-zayd-1');
      await pEngine.syncNow();
      final there = phone2.marksOf(b).single;
      for (var i = 0; i < 3; i++) {
        student.addRep(mark);
      }
      phone2.addRep(there);
      phone2.addRep(there);
      await sEngine.syncNow();
      await pEngine.syncNow();
      await sEngine.syncNow();
      expect(student.repsOf(mark).total, 5);
      expect(phone2.repsOf(there).total, 5);

      await tEngine.syncNow();
      final seen = teacher.marksOf(b).single;
      expect(teacher.repsOf(seen).total, 5);

      // A checker reads them but can't count: the server takes none.
      teacher.addRep(seen);
      await tEngine.syncNow();
      expect(server.tables['mark_reps']!.values.map((r) => r['count']).fold<int>(0, (a, n) => a + (n as int)),
          5);
      sEngine.dispose();
      tEngine.dispose();
      pEngine.dispose();
    });

    test('a server from before repetitions: the rest syncs, and they wait', () async {
      final (student, engine) = await device();
      await engine.signUp('zayd', 'pw-zayd-1');
      final b = student.ensureActiveBook('Zayd').id;
      await engine.enableSync(b);
      student.addMark(b, w2, MarkType.mistake);
      student.addRep(student.marksOf(b).single);
      final reps = server.tables.remove('mark_reps')!;
      server.missing.add('mark_reps');
      await engine.syncNow();
      expect(engine.status, SyncStatus.idle);
      expect(server.tables['marks'], hasLength(1));
      expect(student.dirtyRecords(b)[MarkKinds.rep], hasLength(1));
      // Then it has them: they go.
      server.missing.remove('mark_reps');
      server.tables['mark_reps'] = reps;
      await engine.syncNow();
      expect(server.tables['mark_reps'], hasLength(1));
      expect(student.dirtyRecords(b)[MarkKinds.rep], isEmpty);
      engine.dispose();
    });
  });

  testWidgets('the counter: a tap counts; at the target, on to the next mark', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final m = MarksStore(persistence: MemoryMarksPersistence(), saveDelay: Duration.zero);
    await m.load();
    final b = m.ensureActiveBook('Me').id;
    m.addMark(b, w1, MarkType.mistake);
    m.addMark(b, w2, MarkType.mistake);
    final c = ReviewController.start(m, b, const ReviewQuery(), session: false);
    final s = AppSettings()..reviewRepTarget = 3;
    await tester.pumpWidget(SettingsScope(
      settings: s,
      child: MaterialApp(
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
      ),
    ));
    final first = c.current!;
    expect(find.text('0/3'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('rep-counter')));
    await tester.tap(find.byKey(const ValueKey('rep-counter')));
    await tester.pump();
    expect(find.text('2/3'), findsOneWidget);
    expect(c.current!.id, first.id);
    await tester.tap(find.byKey(const ValueKey('rep-counter')));
    await tester.pump();
    expect(find.text('3/3'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 500));
    expect(c.current!.id, isNot(first.id));
    expect(m.repsOf(first).today, 3);

    // Held: the target off; then it only counts.
    await tester.longPress(find.byKey(const ValueKey('rep-counter')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('rep-target-0')));
    await tester.pumpAndSettle();
    expect(s.reviewRepTarget, 0);
    expect(find.text('0'), findsOneWidget);
  });
}

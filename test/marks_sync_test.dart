import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rasikh/core/accounts.dart';
import 'package:rasikh/core/l10n.dart';
import 'package:rasikh/core/profiles.dart';
import 'package:rasikh/screens/marks/books_screen.dart';
import 'package:rasikh/core/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:rasikh/screens/marks/sync_section.dart';
import 'package:rasikh/core/marks/marks_model.dart';
import 'package:rasikh/core/marks/marks_persistence.dart';
import 'package:rasikh/core/marks/marks_store.dart';
import 'package:rasikh/core/marks/word_ref.dart';
import 'package:rasikh/core/sync/memory_backend.dart';
import 'package:rasikh/core/sync/sync_backend.dart';
import 'package:rasikh/core/sync/sync_engine.dart';

/// One device: its own store and engine, talking to a shared server.
class _Device {
  final MarksStore store;
  final MemorySyncBackend backend;
  final SyncEngine engine;
  _Device._(this.store, this.backend, this.engine);

  static int _clock = DateTime(2026, 10, 1).millisecondsSinceEpoch;

  static Future<_Device> make(MemoryServer server) async {
    final store = MarksStore(
        persistence: MemoryMarksPersistence(),
        clock: () => _clock += 1000,
        saveDelay: const Duration(hours: 1));
    await store.load();
    final backend = MemorySyncBackend(server);
    final engine = SyncEngine(store: store, backend: backend);
    return _Device._(store, backend, engine);
  }

  void dispose() => engine.dispose();
}

const w1 = WordRef(2, 255, 3);
const w2 = WordRef(67, 1, 2);

void main() {
  late MemoryServer server;
  late _Device reciter, listener;

  setUp(() async {
    server = MemoryServer();
    reciter = await _Device.make(server);
    listener = await _Device.make(server);
  });

  tearDown(() {
    reciter.dispose();
    listener.dispose();
  });

  Future<String> sharedBook() async {
    await reciter.engine.signUp('zayd', 'pw-zayd-1', displayName: 'Zayd');
    final book = reciter.store.ensureActiveBook('Zayd').id;
    await reciter.engine.enableSync(book);
    final inv = await reciter.engine.invite(book, BookRole.listener);
    await listener.engine.signUp('ustadh', 'pw-ustadh-1', displayName: 'Ustadh');
    await listener.engine.join(inv.code);
    return book;
  }

  test('sign-up keeps the local id; a local book uploads with its marks',
      () async {
    final b = reciter.store.ensureActiveBook('Mine').id;
    reciter.store.addMark(b, w1, MarkType.mistake);
    await reciter.engine.signUp('zayd', 'pw-zayd-1');
    expect(reciter.engine.account!.id, reciter.store.me.id);
    await reciter.engine.enableSync(b);
    expect(server.tables['marks']!.values.single['author'],
        reciter.store.me.id);
    expect(reciter.store.dirtyRecords(b)['marks'], isEmpty);
    expect(reciter.engine.status, SyncStatus.idle);
  });

  test('a listener joins by code, marks; the reciter receives them', () async {
    final book = await sharedBook();
    expect(listener.store.book(book)!.myRole, BookRole.listener);
    expect(listener.store.activeBookId, book);

    final s = listener.store
        .startSession(bookId: book, script: 'indopak', listenerName: 'Ustadh');
    listener.store.toggle(book, w1, MarkType.doubt, sessionId: s.id);
    listener.store.addMark(book, w2, MarkType.tajwid, sessionId: s.id);
    await listener.engine.syncNow();
    await reciter.engine.syncNow();

    final got = reciter.store.marksAt(book, w1).single;
    expect(got.type, MarkType.doubt);
    expect(got.authorId, listener.engine.account!.id);
    expect(reciter.store.sessionsOf(book).single.listenerName, 'Ustadh');
    expect(reciter.store.marksAt(book, w2), hasLength(1));
  });

  test('a fix by the listener and a comment edit by the author both survive',
      () async {
    final book = await sharedBook();
    reciter.store.addMark(book, w1, MarkType.mistake);
    await reciter.engine.syncNow();
    await listener.engine.syncNow();

    // Concurrently: listener fixes it, reciter (author) comments on it.
    listener.store.fix(book, w1);
    final mine = reciter.store.marksAt(book, w1).single;
    reciter.store.setComment(mine, 'ā, not a');
    await listener.engine.syncNow();
    await reciter.engine.syncNow();
    await listener.engine.syncNow();

    for (final d in [reciter, listener]) {
      final m = d.store.marksAt(book, w1).single;
      expect(m.comment, 'ā, not a');
      expect(d.store.isFixed(m), isTrue);
    }
  });

  test('a listener cannot edit or delete the reciter\'s mark', () async {
    final book = await sharedBook();
    reciter.store.addMark(book, w1, MarkType.mistake);
    await reciter.engine.syncNow();
    await listener.engine.syncNow();

    final theirs = listener.store.marksAt(book, w1).single;
    listener.store.setType(theirs, MarkType.hesitation);
    await listener.engine.syncNow();
    expect(server.tables['marks']!.values.single['type'], 'mistake');
    // The refused edit isn't retried forever.
    expect(listener.store.dirtyRecords(book)['marks'], isEmpty);
  });

  test('checkers may comment but not mark', () async {
    await reciter.engine.signUp('zayd', 'pw-zayd-1');
    final book = reciter.store.ensureActiveBook('Zayd').id;
    reciter.store.addMark(book, w1, MarkType.mistake);
    await reciter.engine.enableSync(book);
    final inv = await reciter.engine.invite(book, BookRole.checker);
    final checker = await _Device.make(server);
    addTearDown(checker.dispose);
    await checker.engine.signUp('mum', 'pw-mum-123');
    await checker.engine.join(inv.code);
    expect(checker.store.book(book)!.myRole, BookRole.checker);

    final m = checker.store.marksAt(book, w1).single;
    checker.store.addComment(m, 'Practise this tonight');
    checker.store.addMark(book, w2, MarkType.mistake);
    await checker.engine.syncNow();
    await reciter.engine.syncNow();
    expect(reciter.store.commentsOn(reciter.store.marksAt(book, w1).single)
        .single.text, 'Practise this tonight');
    expect(reciter.store.marksAt(book, w2), isEmpty);
  });

  test('deletions propagate as tombstones; offline edits replay', () async {
    final book = await sharedBook();
    reciter.store.addMark(book, w1, MarkType.mistake);
    await reciter.engine.syncNow();
    await listener.engine.syncNow();
    expect(listener.store.marksAt(book, w1), hasLength(1));

    reciter.backend.offline = true;
    reciter.store.deleteMark(reciter.store.marksAt(book, w1).single);
    reciter.store.addMark(book, w2, MarkType.hesitation);
    await reciter.engine.syncNow();
    expect(reciter.engine.status, SyncStatus.offline);

    reciter.backend.offline = false;
    await reciter.engine.syncNow();
    await listener.engine.syncNow();
    expect(listener.store.marksAt(book, w1), isEmpty);
    expect(listener.store.marksAt(book, w2), hasLength(1));
  });

  test('pulling twice changes nothing (idempotent, overlapping cursor)',
      () async {
    final book = await sharedBook();
    reciter.store.addMark(book, w1, MarkType.mistake);
    await reciter.engine.syncNow();
    await listener.engine.syncNow();
    final v = listener.store.version;
    await listener.engine.syncNow();
    expect(listener.store.marksAt(book, w1), hasLength(1));
    // Only sync bookkeeping, no new data.
    expect(listener.store.marksOf(book).length, 1);
    expect(listener.store.version - v, lessThan(3));
  });

  test('live: the reciter sees a listener\'s mark without polling', () async {
    final book = await sharedBook();
    await reciter.engine.syncNow(); // starts watching the active book
    listener.store.addMark(book, w2, MarkType.doubt);
    await listener.engine.syncNow();
    await Future<void>.delayed(Duration.zero);
    expect(reciter.store.marksAt(book, w2), hasLength(1));
  });

  test('revoked access removes the book from the listener', () async {
    final book = await sharedBook();
    await reciter.engine
        .removeMember(book, listener.engine.account!.id);
    await listener.engine.syncNow();
    expect(listener.store.book(book), isNull);
  });

  group('how long a share lasts', () {
    Future<String> sharedFor(ShareLength length) async {
      await reciter.engine.signUp('zayd', 'pw-zayd-1', displayName: 'Zayd');
      final book = reciter.store.ensureActiveBook('Zayd').id;
      await reciter.engine.enableSync(book);
      final inv = await reciter.engine.invite(book, BookRole.listener, length: length);
      expect(inv.length, length);
      await listener.engine.signUp('ustadh', 'pw-ustadh-1', displayName: 'Ustadh');
      await listener.engine.join(inv.code);
      return book;
    }

    BookMember them(List<BookMember> all) =>
        all.singleWhere((m) => m.role != BookRole.owner);

    test('no end: the member stays, whatever the time', () async {
      final book = await sharedFor(const ShareLength.forever());
      expect(them(await reciter.engine.members(book)).until, isNull);
      server.now = () => DateTime.now().add(const Duration(days: 4000));
      await listener.engine.syncNow();
      expect(listener.store.book(book), isNotNull);
    });

    test('so many days from joining; then the book leaves the member', () async {
      final book = await sharedFor(const ShareLength.days(7));
      final until = them(await listener.engine.members(book)).until!;
      expect(until.difference(DateTime.now()).inHours, closeTo(7 * 24, 1));
      server.now = () => DateTime.now().add(const Duration(days: 6));
      await listener.engine.syncNow();
      expect(listener.store.book(book), isNotNull);
      server.now = () => DateTime.now().add(const Duration(days: 8));
      await listener.engine.syncNow();
      expect(listener.store.book(book), isNull);
      expect(await reciter.engine.members(book), hasLength(1));
    });

    test('until a set date; the owner can move it, or take the end away', () async {
      final end = DateTime.now().add(const Duration(days: 3));
      final book = await sharedFor(ShareLength.until(end));
      final id = listener.engine.account!.id;
      expect(them(await reciter.engine.members(book)).until, end);
      await reciter.engine.setMemberEnd(book, id, end.add(const Duration(days: 30)));
      server.now = () => DateTime.now().add(const Duration(days: 10));
      await listener.engine.syncNow();
      expect(listener.store.book(book), isNotNull);
      await reciter.engine.setMemberEnd(book, id, null);
      server.now = () => DateTime.now().add(const Duration(days: 400));
      await listener.engine.syncNow();
      expect(listener.store.book(book), isNotNull);
      // Only the owner sets it.
      await expectLater(listener.engine.setMemberEnd(book, id, null), throwsA(isA<SyncException>()));
    });

    test('leaving or being removed takes the end with it', () async {
      final book = await sharedFor(const ShareLength.days(30));
      expect(server.terms, hasLength(1));
      await reciter.engine.removeMember(book, listener.engine.account!.id);
      expect(server.terms, isEmpty);
    });

    test('the default is no end', () {
      expect(AppSettings().shareLength, 'forever');
      expect(ShareLength.ofSetting('forever').forever, isTrue);
      expect(ShareLength.ofSetting('30'), const ShareLength.days(30));
    });
  });

  test('deleting an account anonymises its marks in others\' books',
      () async {
    final book = await sharedBook();
    listener.store.addMark(book, w1, MarkType.doubt);
    await listener.engine.syncNow();
    await listener.engine.deleteAccount();
    expect(listener.engine.status, SyncStatus.signedOut);
    expect(listener.store.book(book), isNull);
    final row = server.tables['marks']!.values.single;
    expect(row['author'], '');
    expect(row['author_name'], 'Deleted user');
    await reciter.engine.syncNow();
    expect(reciter.store.marksAt(book, w1), hasLength(1));
  });

  test('mutashābih links sync, unlinking too', () async {
    final book = await sharedBook();
    reciter.store.addMark(book, w1, MarkType.mutashabih);
    final m = reciter.store.mutashabihatOf(book).single;
    reciter.store.toggleLink(m, w2);
    reciter.store.toggleLink(m, const WordRef(3, 2, 0));
    await reciter.engine.syncNow();
    await listener.engine.syncNow();
    final got = listener.store.mutashabihatOf(book).single;
    expect(listener.store.linksOf(got).map((l) => l.ref),
        [w2, const WordRef(3, 2, 0)]);

    reciter.store.toggleLink(m, w2);
    await reciter.engine.syncNow();
    await listener.engine.syncNow();
    expect(listener.store.linksOf(got).single.ref, const WordRef(3, 2, 0));
  });

  test('usernames are unique; wrong passwords fail', () async {
    await reciter.engine.signUp('zayd', 'pw-zayd-1');
    expect(() => listener.engine.signUp('zayd', 'x'),
        throwsA(isA<SyncException>()
            .having((e) => e.error, 'error', SyncError.taken)));
    expect(() => listener.engine.signIn('zayd', 'wrong'),
        throwsA(isA<SyncException>()
            .having((e) => e.error, 'error', SyncError.invalid)));
  });

  testWidgets('"Share with a student": what they may do, then the book is '
      'synced and their code shown', (tester) async {
    await reciter.engine.signUp('ustadh', 'pw-ustadh-1');
    final book = reciter.store.createBook('Ahmad').id;
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: const Locale('en'),
      home: Scaffold(
        body: MarksScope(
          store: reciter.store,
          child: SyncScope(
              engine: reciter.engine,
              child: BookScreen(bookId: book)),
        ),
      ),
    ));
    await tester.tap(find.byKey(const ValueKey('share-student')));
    await tester.pumpAndSettle();
    expect(find.text('To read'), findsOneWidget);
    expect(find.text('To read and mark'), findsOneWidget);
    // How long: no end unless chosen; here a month.
    expect(tester.widget<ChoiceChip>(find.byKey(const ValueKey('share-length-0'))).selected,
        isTrue);
    await tester.tap(find.byKey(const ValueKey('share-length-30')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('share-checker')));
    await tester.pumpAndSettle();
    expect(reciter.store.book(book)!.synced, isTrue);
    expect(find.text('Share code'), findsOneWidget);
    expect(find.text("Once they join, it's shared: 1 month."), findsOneWidget);
    expect(server.invites.values.single['role'], 'checker');
    expect(server.invites.values.single['length'], const ShareLength.days(30));
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    await reciter.engine.pause();
    await reciter.store.flush();
  });

  test('a book of one\'s own syncs by itself; on the second device signed in '
      'to the same account, in place of its empty one', () async {
    await reciter.engine.signUp('zayd', 'pw-zayd-1');
    final book = reciter.store.createBook('Zayd').id;
    await reciter.engine.syncNow();
    expect(reciter.store.book(book)!.synced, isTrue);
    expect(server.invites, isEmpty);
    listener.store.ensureActiveBook('My marks');
    await listener.engine.signIn('zayd', 'pw-zayd-1');
    await listener.engine.syncNow();
    expect(listener.store.books.single.id, book);
    expect(listener.store.activeBookId, book);
    expect(server.books, hasLength(1), reason: 'the empty one not uploaded');
  });

  testWidgets('Create account: the eye shows both passwords; they must match',
      (tester) async {
    tester.view.physicalSize = const Size(900, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final s = AppSettings();
    await s.load();
    s.syncServer = 'https://sync.example.com';
    final profiles = ProfileStore(persistenceFor: (_) => MemoryMarksPersistence());
    await profiles.load(s);
    final b = MemorySyncBackend(server);
    Accounts.debugBackendFor = (_) async => b;
    Accounts.debugMoveSession = (_, _) async {};
    addTearDown(() => Accounts.debugBackendFor = Accounts.debugMoveSession = null);
    addTearDown(() => ProgressStore.profileSuffix = '');
    await tester.pumpWidget(SettingsScope(
      settings: s,
      child: ProgressScope(progress: ProgressStore(), child: ProfileScope(profiles: profiles, child: MarksScope(
        store: reciter.store,
        child: SyncScope(
          engine: reciter.engine,
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            locale: const Locale('en'),
            home: Builder(
                builder: (c) => Scaffold(
                    body: TextButton(
                        onPressed: () => showAccountSheet(c, signUp: true),
                        child: const Text('open')))),
          ),
        ),
      ))),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    Finder field(String label) => find.widgetWithText(TextField, label);
    bool hidden(String label) =>
        tester.widget<TextField>(field(label)).obscureText;
    expect(field('Server address'), findsNothing);
    expect(hidden('Password') && hidden('Repeat password'), isTrue);
    await tester.tap(find.byTooltip('Show password').first);
    await tester.pumpAndSettle();
    expect(hidden('Password') || hidden('Repeat password'), isFalse);
    await tester.tap(find.byTooltip('Hide password').first);
    await tester.pumpAndSettle();
    expect(hidden('Password'), isTrue);

    await tester.enterText(field('Username'), 'zayd');
    await tester.enterText(field('Password'), 'pw-zayd-101');
    await tester.enterText(field('Repeat password'), 'pw-zayd-202');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.text("The two passwords don't match."), findsOneWidget);
    expect(reciter.engine.account, isNull);

    await tester.enterText(field('Repeat password'), 'pw-zayd-101');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(reciter.engine.account, isNotNull);
    await tester.pumpWidget(const SizedBox());
    await reciter.engine.pause();
    await reciter.store.flush();
  });

  testWidgets('Books: a new one, marking in it, put away, deleted', (tester) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final s = AppSettings();
    await s.load();
    final st = reciter.store;
    final first = st.createBook('2026').id;
    st.addMark(first, w1, MarkType.mistake);
    await tester.pumpWidget(SettingsScope(
      settings: s,
      child: MarksScope(
        store: st,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: const BooksScreen(),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('1 mark · on this device'), findsOneWidget);
    await tester.tap(find.text('New book'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Competition');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(st.activeBook!.name, 'Competition');
    await tester.tap(find.byKey(ValueKey('book-$first')));
    await tester.pumpAndSettle();
    expect(st.activeBookId, first);
    await tester.tap(find.byKey(ValueKey('book-more-$first')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('book-archive')));
    await tester.pumpAndSettle();
    expect(st.activeBook!.name, 'Competition');
    expect(st.markCount(first), 1);
    await tester.tap(find.byKey(const ValueKey('book-delete')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('confirm-yes')));
    await tester.pumpAndSettle();
    expect(st.books.single.name, 'Competition');
    await tester.pumpWidget(const SizedBox());
    await st.flush();
  });
}

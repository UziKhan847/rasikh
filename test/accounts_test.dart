import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:rasikh/core/accounts.dart';
import 'package:rasikh/core/fluency/fluency_store.dart';
import 'package:rasikh/core/marks/marks_model.dart';
import 'package:rasikh/core/marks/marks_persistence.dart';
import 'package:rasikh/core/marks/marks_store.dart';
import 'package:rasikh/core/marks/word_ref.dart';
import 'package:rasikh/core/profiles.dart';
import 'package:rasikh/core/settings.dart';
import 'package:rasikh/core/sync/lww_map.dart';
import 'package:rasikh/core/sync/memory_backend.dart';
import 'package:rasikh/core/sync/sync_backend.dart';
import 'package:rasikh/core/sync/sync_engine.dart';
import 'package:rasikh/screens/marks/book_files.dart';

/// One device: its prefs (shared by the test's devices: each has its own
/// account, or the same one after the other), its files, its sessions.
class Device {
  final MemoryServer server;
  final disks = <String, MemoryMarksPersistence>{};
  final sessions = <String, MemorySyncBackend>{};
  final settings = AppSettings();
  final progress = ProgressStore();
  late final ProfileStore profiles;
  late final MarksStore marks;
  late final SyncEngine sync;
  late final Accounts accounts;
  Accounts? live;
  Device(this.server);

  Future<Device> start() async {
    profiles = ProfileStore(
        persistenceFor: (d) => disks.putIfAbsent(d, MemoryMarksPersistence.new));
    await profiles.load(settings);
    await progress.load();
    marks = MarksStore(persistence: profiles.marksPersistence, saveDelay: Duration.zero);
    await marks.load();
    sync = SyncEngine(store: marks, backend: const NoServerBackend());
    sync.stateParts = {
      'bookmarks': StatePart(read: () => progress.bookmarkState, merge: progress.mergeBookmarks),
      'place': StatePart(read: () => progress.placeState, merge: progress.mergePlace),
      'archived': StatePart(read: () => marks.archivedState, merge: marks.mergeArchived),
    };
    accounts = Accounts(
      settings: settings,
      progress: progress,
      marks: marks,
      sync: sync,
      profiles: profiles,
      backendFor: (k) async => sessions.putIfAbsent(k, () => MemorySyncBackend(server)),
      moveSession: (a, b) async => sessions[b] = sessions.remove(a)!,
    );
    addTearDown(sync.dispose);
    return this;
  }

  void mark(String book, [int word = 1]) =>
      marks.addMark(book, WordRef(2, 255, word), MarkType.mistake, comment: 'c$word');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late MemoryServer server;

  Future<Device> device([Map<String, Object> prefs = const {}]) async {
    ProgressStore.profileSuffix = '';
    SharedPreferences.setMockInitialValues(prefs);
    return Device(server).start();
  }

  setUp(() => server = MemoryServer());
  tearDown(() => ProgressStore.profileSuffix = '');

  test('the app opens with no account; creating one moves the marks in, '
      'under the name given', () async {
    final d = await device();
    expect(d.profiles.offline, isTrue);
    expect(d.sync.signedIn, isFalse);
    final b = d.marks.ensureActiveBook('My marks').id;
    d.mark(b);
    d.progress.toggleBookmark(2, 255);
    d.progress.report('qaidah.letters', 3);
    final p = await d.accounts.signUp('zayd', 'pw-zayd-1', displayName: 'Zayd');
    expect(d.accounts.offlineBooks, hasLength(1));
    await d.accounts.finish(p, offline: OfflineMarks.add, name: 'Revision');
    await d.sync.syncNow();
    expect(d.profiles.offline, isFalse);
    expect(d.sync.account!.username, 'zayd');
    final moved = d.marks.books.single;
    expect(moved.name, 'Revision');
    expect(moved.synced, isTrue);
    expect(d.marks.marksOf(moved.id).single.comment, 'c1');
    expect(d.marks.marksOf(moved.id).single.authorId, d.sync.account!.id);
    expect(server.tables['marks'], hasLength(1));
    expect(d.progress.isBookmarked(2, 255), isTrue);
    expect(d.progress.starsFor('qaidah.letters'), 3);
    expect(d.disks['marks']!.files, isEmpty, reason: 'gone from where it was');
    // After a restart: still signed in to it.
    final again = ProfileStore(persistenceFor: d.profiles.persistenceFor);
    await again.load(d.settings);
    expect(again.active.username, 'zayd');
  });

  test('not now: the marks stay without an account, back on signing out', () async {
    final d = await device();
    d.mark(d.marks.ensureActiveBook('My marks').id);
    await d.accounts.finish(await d.accounts.signUp('zayd', 'pw-zayd-1'));
    expect(d.marks.books, isEmpty);
    await d.sync.syncNow();
    expect(await d.accounts.signOut(), 0);
    expect(d.profiles.offline, isTrue);
    expect(d.marks.filledBooks, hasLength(1));
  });

  test('signing in on a second device: its books, bookmarks and page; '
      'marks made there become a book beside them', () async {
    final a = await device();
    final b = a.marks.ensureActiveBook('My marks').id;
    a.mark(b);
    a.progress.toggleBookmark(1, 1);
    a.progress.setLastMushafPage(300, 'uthmani');
    await a.accounts.finish(await a.accounts.signUp('zayd', 'pw-zayd-1'),
        offline: OfflineMarks.add, name: '2026');
    final empty = a.marks.createBook('Competition').id;
    a.marks.setArchived(empty, true);
    await a.sync.syncNow();
    await a.sync.pause();

    final c = await device();
    // Not an empty book of its own making beside the account's.
    c.mark(c.marks.ensureActiveBook('My marks').id, 2);
    c.progress.toggleBookmark(112, 1);
    await c.accounts.finish(await c.accounts.signIn('zayd', 'pw-zayd-1'),
        offline: OfflineMarks.add, name: 'Phone');
    await c.sync.syncNow();
    expect({for (final x in c.marks.books) x.name}, {'2026', 'Competition', 'Phone'});
    expect(c.marks.isArchived(empty), isTrue);
    expect({for (final x in c.marks.openBooks) x.name}, {'2026', 'Phone'});
    expect(c.progress.isBookmarked(1, 1) && c.progress.isBookmarked(112, 1), isTrue);
    expect(c.progress.lastMushafPage, 300);

    // A mark there reaches the first; so does a bookmark taken off.
    final there = c.marks.books.firstWhere((x) => x.name == '2026').id;
    c.mark(there, 3);
    c.progress.toggleBookmark(1, 1);
    await c.sync.syncNow();
    await c.sync.pause();
    await a.sync.replaceBackend(a.sync.backend);
    await a.sync.syncNow();
    expect(a.marks.marksOf(b), isEmpty, reason: 'moved, not left behind');
    final here = a.marks.books.firstWhere((x) => x.name == '2026').id;
    expect(a.marks.marksOf(here), hasLength(2));
    expect(a.progress.isBookmarked(1, 1), isFalse);
    expect(a.progress.isBookmarked(112, 1), isTrue);
  });

  test('replace: what was there without an account is gone', () async {
    final d = await device();
    d.mark(d.marks.ensureActiveBook('My marks').id);
    d.progress.toggleBookmark(2, 255);
    await d.accounts.finish(await d.accounts.signUp('zayd', 'pw-zayd-1'),
        offline: OfflineMarks.discard);
    expect(d.marks.books, isEmpty);
    expect(d.progress.bookmarks, isEmpty);
    await d.sync.syncNow();
    await d.accounts.signOut();
    expect(d.marks.books, isEmpty);
    expect(d.progress.bookmarks, isEmpty);
  });

  test('signing out: nothing lost while offline; then off this device, and '
      'there again on signing in', () async {
    final d = await device();
    await d.accounts.finish(await d.accounts.signUp('zayd', 'pw-zayd-1'));
    final b = d.marks.createBook('2026').id;
    d.mark(b);
    final mine = d.sync.backend as MemorySyncBackend;
    mine.offline = true;
    expect(await d.accounts.signOut(), greaterThan(0));
    expect(d.profiles.offline, isFalse, reason: 'still signed in');
    expect(d.marks.marksOf(b), hasLength(1));
    mine.offline = false;
    expect(await d.accounts.signOut(), 0);
    expect(d.profiles.accounts, isEmpty);
    expect(d.disks.values.expand((x) => x.files.values).join(), isNot(contains('2026')));
    await d.accounts.finish(await d.accounts.signIn('zayd', 'pw-zayd-1'));
    await d.sync.syncNow();
    expect(d.marks.marksOf(b), hasLength(1));
  });

  test('two accounts on one device: each its own', () async {
    final d = await device();
    await d.accounts.finish(await d.accounts.signUp('zayd', 'pw-zayd-1'));
    d.mark(d.marks.createBook('Z').id);
    await d.sync.syncNow();
    final zayd = d.profiles.active.id;
    await d.accounts.finish(await d.accounts.signUp('aisha', 'pw-aisha-1'));
    expect(d.marks.books, isEmpty);
    d.mark(d.marks.createBook('A').id);
    await d.sync.syncNow();
    await d.accounts.switchTo(zayd);
    await d.sync.syncNow();
    expect(d.sync.account!.username, 'zayd');
    expect(d.marks.books.single.name, 'Z');
  });

  test('deleting the account: its books stay here, without one', () async {
    final d = await device();
    await d.accounts.finish(await d.accounts.signUp('zayd', 'pw-zayd-1'));
    d.mark(d.marks.createBook('2026').id);
    await d.sync.syncNow();
    await d.accounts.deleteAccount();
    expect(d.profiles.offline, isTrue);
    expect(server.users, isEmpty);
    expect(d.marks.books.single.name, '2026');
    expect(d.marks.marksOf(d.marks.books.single.id), hasLength(1));
  });

  test('a book to a file and back: a new book, the first untouched; another '
      'file is refused', () async {
    final d = await device();
    final b = d.marks.createBook('Nās').id;
    d.mark(b);
    final m = d.marks.marksOf(b).single;
    d.marks.setFixed(m, true);
    d.marks.addComment(m, 'again');
    final text = jsonEncode({'type': 'rasikh-books', ...d.marks.exportJson(bookId: b)});
    expect(importBookText(d.marks, text), 1);
    expect(d.marks.books, hasLength(2));
    final c = d.marks.books.firstWhere((x) => x.id != b);
    expect(c.name, 'Nās');
    expect(d.marks.markCount(c.id), 1);
    expect(d.marks.marksOf(c.id).single.id, isNot(m.id));
    expect(d.marks.fixesOf(c.id).single.markId, d.marks.marksOf(c.id).single.id);
    expect(d.marks.markCount(b), 1);
    for (final bad in ['{}', '[]', 'x', '{"books":[{"book":3}]}', '{"books":[]}']) {
      expect(() => importBookText(d.marks, bad), throwsFormatException, reason: bad);
    }
    expect(d.marks.books, hasLength(2));
  });

  test('fluency marks are the book\'s: another book, others; synced, copied, '
      'undone in their own', () async {
    final f = FluencyStore();
    final d = await device({
      'fluency.v1': jsonEncode({
        'marks': [
          const FluencyMark(
                  kind: FluencyKind.pair, ref: WordRef(1, 2, 1), form: 'a b', join: 'wasl', addedAt: 5)
              .toJson()
        ]
      }),
    });
    await f.load();
    final one = d.marks.createBook('One').id;
    f.bind(d.marks, name: () => 'My marks');
    addTearDown(f.dispose);
    // From before they were a book's: moved into the open one, once.
    expect(f.markAt(FluencyKind.pair, const WordRef(1, 2, 1))!.join, 'wasl');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(f.toJson()['marks'], isEmpty);
    await f.reload();
    expect(d.marks.fluencyOf(one), hasLength(1));

    const w = WordRef(2, 255, 1);
    f.toggleSlow(w, 'x');
    final before = f.snapshotAt(w);
    f.setChunk(w, 'word', 1, 2);
    expect(d.marks.marksOf(one), isEmpty, reason: 'not mistakes');
    expect(d.marks.marksAt(one, w), isEmpty);
    expect(f.visuals((_) => null)[w.key], const FluencyVisual(slow: true, chunk: true));
    // Mutashābihāt, and every other kind, likewise.
    d.marks.addMark(one, const WordRef(2, 5, 1), MarkType.mutashabih);
    d.marks.addMark(one, const WordRef(2, 6, 1), MarkType.breathStop);
    final two = d.marks.createBook('Two').id;
    expect(d.marks.mutashabihatOf(d.marks.activeBookId!), isEmpty);
    expect(d.marks.visuals(d.marks.activeBookId!), isEmpty);
    expect(d.marks.mutashabihatOf(one), hasLength(1));
    expect(f.marks, isEmpty);
    f.toggleSlow(const WordRef(3, 1, 1), 'y');
    // Undo of the first book's, with the second open.
    f.restoreSnapshot(before, one);
    expect(f.marks, hasLength(1));
    d.marks.setActiveBook(one);
    expect(f.marks, hasLength(2));
    expect(f.isSlow(w), isTrue);
    expect(d.marks.fluencyOf(two), hasLength(1));
    await d.accounts.finish(await d.accounts.signUp('zayd', 'pw-zayd-1'), offline: OfflineMarks.add);
    await d.sync.syncNow();
    expect(d.sync.status, SyncStatus.idle);
    final moved = d.marks.books.firstWhere((b) => b.name == 'One').id;
    final far = d.marks.fluencyOf(moved);
    expect(far, hasLength(2));
    expect(far.every((m) => m.serverUpdated != null), isTrue);
    expect(f.markAt(FluencyKind.pair, const WordRef(1, 2, 1))!.form, 'a b');
  });

  group('from profiles', () {
    String session(String id, String name) =>
        jsonEncode({'token': 't', 'model': {'id': id, 'username': name, 'displayName': ''}});

    Future<MemoryMarksPersistence> disk(String account, List<(String, int)> books,
        {bool synced = false}) async {
      final p = MemoryMarksPersistence();
      final m = MarksStore(persistence: p, saveDelay: Duration.zero);
      await m.load();
      if (account.isNotEmpty) m.setAccount(accountId: account, username: 'x');
      for (final (name, n) in books) {
        final b = m.createBook(name).id;
        for (var i = 1; i <= n; i++) {
          m.addMark(b, WordRef(2, 255, i), MarkType.mistake);
        }
        if (synced) m.setBookSynced(b, ownerAccountId: account);
      }
      await m.flush();
      m.dispose();
      return p;
    }

    test('signed in: its account\'s; a second one signed in to the same, its '
        'marks together; the rest deleted', () async {
      ProgressStore.profileSuffix = '';
      SharedPreferences.setMockInitialValues({
        'noor.profiles.v1': jsonEncode({
          'active': 'two',
          'profiles': [
            {'id': 'default', 'name': '', 'hue': 165},
            {'id': 'two', 'name': 'Two', 'hue': 25},
            {'id': 'adnan', 'name': 'Adnan', 'hue': 25},
          ],
        }),
        'noor.pb_auth': session('acc1', 'test12345'),
        'noor.pb_auth@two': session('acc1', 'test12345'),
        'noor.reading.v1': '{"page":245,"pageScript":"uthmani","marks":[[2,255]]}',
        'noor.progress.v1@adnan': '{"a":1}',
      });
      final disks = {
        'marks': await disk('acc1', [('Me', 0), ('You', 3)], synced: true),
        'profiles/two/marks': await disk('acc1', [('Mine', 2)]),
        'profiles/adnan/marks': await disk('', [('Me', 5)]),
      };
      ProfileStore make() => ProfileStore(
          persistenceFor: (d) => disks.putIfAbsent(d, MemoryMarksPersistence.new));
      final s = make();
      await s.load(AppSettings());
      for (var run = 0; run < 2; run++) {
        final ps = run == 0 ? s : make();
        if (run == 1) await ps.load(AppSettings());
        expect(ps.profiles.map((p) => p.id), ['default', 'acc1']);
        expect(ps.active.username, 'test12345');
        final m = MarksStore(persistence: ps.marksPersistence);
        await m.load();
        expect({for (final b in m.books) b.name: m.markCount(b.id)},
            {'Me': 0, 'You': 3, 'Mine': 2});
        expect(m.activeBook!.name, isNot('Me'), reason: 'one with marks in it');
        expect(m.books.firstWhere((b) => b.name == 'You').synced, isTrue);
        m.dispose();
        expect(disks['marks']!.files, isEmpty);
        expect(disks['profiles/two/marks']!.files, isEmpty);
        expect(disks['profiles/adnan/marks']!.files, isEmpty);
        final p = await SharedPreferences.getInstance();
        expect(p.getKeys().where((k) => k.endsWith('@adnan') || k.endsWith('@two')), isEmpty);
        expect(p.getString('noor.pb_auth@acc1'), contains('acc1'));
        expect(p.getString('noor.reading.v1@acc1'), contains('245'));
        expect(p.containsKey('noor.pb_auth'), isFalse);
      }
    });

    test('not signed in: the first one\'s is as it was', () async {
      ProgressStore.profileSuffix = '';
      SharedPreferences.setMockInitialValues({
        'noor.profiles.v1': jsonEncode({
          'active': 'adnan',
          'profiles': [
            {'id': 'default', 'name': '', 'hue': 165},
            {'id': 'adnan', 'name': 'Adnan', 'hue': 25},
          ],
        }),
      });
      final disks = {
        'marks': await disk('', [('Me', 3)]),
        'profiles/adnan/marks': await disk('', [('Me', 5)]),
      };
      final s = ProfileStore(
          persistenceFor: (d) => disks.putIfAbsent(d, MemoryMarksPersistence.new));
      await s.load(AppSettings());
      expect(s.offline, isTrue);
      final m = MarksStore(persistence: s.marksPersistence);
      await m.load();
      expect(m.markCount(m.books.single.id), 3);
      expect(disks['profiles/adnan/marks']!.files, isEmpty);
      m.dispose();
    });
  });

  test('things merge one by one, the later change of each', () {
    final a = LwwMap({'x': (true, 1), 'y': (null, 9)});
    final b = LwwMap({'x': (null, 5), 'y': (true, 3), 'z': (true, 2)});
    final m = LwwMap({...a.items})..merge(b);
    final n = LwwMap({...b.items})..merge(a);
    expect(m.sameAs(n), isTrue);
    expect(m.items['x']!.$1, isNull);
    expect(m.items['y']!.$1, isNull);
    expect(m.items['z']!.$1, true);
    expect(LwwMap.fromJson(jsonDecode(jsonEncode(m.toJson()))).sameAs(m), isTrue);
  });

  // Against a real server:  flutter test test/accounts_test.dart --dart-define=PB_URL=http://127.0.0.1:8090
  const url = String.fromEnvironment('PB_URL');
  test('a real server: two devices, one account', () async {
    final was = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = was);
    final name = 'u${DateTime.now().millisecondsSinceEpoch}';
    Future<Device> real() async {
      final d = await device();
      d.settings.syncServer = url;
      d.live = Accounts(
          settings: d.settings,
          progress: d.progress,
          marks: d.marks,
          sync: d.sync,
          profiles: d.profiles);
      return d;
    }

    final a = await real();
    a.mark(a.marks.ensureActiveBook('My marks').id);
    a.progress.toggleBookmark(2, 255);
    await a.live!.finish(await a.live!.signUp(name, 'pw-zayd-123'),
        offline: OfflineMarks.add, name: '2026');
    await a.sync.syncNow();
    expect(a.sync.status, SyncStatus.idle);
    expect(a.marks.unsyncedCount, 0);
    final token = (jsonDecode((await SharedPreferences.getInstance())
        .getString(a.profiles.syncAuthKey)!) as Map)['token'] as String;
    final body = jsonDecode(utf8.decode(
        base64Url.decode(base64Url.normalize(token.split('.')[1])))) as Map;
    expect((body['exp'] as int) - DateTime.now().millisecondsSinceEpoch ~/ 1000,
        greaterThan(360 * 24 * 3600), reason: 'a session lasts a year');
    await a.sync.pause();

    final c = await real();
    await c.live!.finish(await c.live!.signIn(name, 'pw-zayd-123'));
    await c.sync.syncNow();
    expect(c.marks.books.single.name, '2026');
    expect(c.marks.marksOf(c.marks.books.single.id).single.comment, 'c1');
    expect(c.progress.isBookmarked(2, 255), isTrue);
    expect(await c.live!.signOut(), 0);
    expect(c.marks.books, isEmpty);
    expect(c.profiles.offline, isTrue);
  }, skip: url.isEmpty ? 'no PB_URL' : false);
}

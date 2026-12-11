// Runs the sync engine against a real PocketBase with server/pb_migrations
// and server/pb_hooks — the rules, routes and hooks as deployed. Off by
// default. Start a throwaway server and run:
//   server/dev.sh superuser admin@example.com admin-pass-123
//   server/dev.sh &
//   flutter test test/server --dart-define=PB_URL=http://127.0.0.1:8090 \
//     --dart-define=PB_ADMIN=admin@example.com --dart-define=PB_ADMIN_PASS=admin-pass-123
@Tags(['server'])
library;

import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:rasikh/core/marks/marks_model.dart';
import 'package:rasikh/core/marks/marks_persistence.dart';
import 'package:rasikh/core/marks/marks_store.dart';
import 'package:rasikh/core/marks/word_ref.dart';
import 'package:rasikh/core/sync/pocketbase_backend.dart';
import 'package:rasikh/core/sync/sync_backend.dart';
import 'package:rasikh/core/sync/sync_engine.dart';

const _url = String.fromEnvironment('PB_URL');
const _admin = String.fromEnvironment('PB_ADMIN');
const _adminPass = String.fromEnvironment('PB_ADMIN_PASS');

class _Device {
  final MarksStore store;
  final SyncEngine engine;
  _Device(this.store, this.engine);

  static Future<_Device> make() async {
    final store = MarksStore(
        persistence: MemoryMarksPersistence(),
        saveDelay: const Duration(hours: 1));
    await store.load();
    final backend = await PocketBaseSyncBackend.create(_url);
    return _Device(store, SyncEngine(store: store, backend: backend));
  }
}

/// Superuser call (test setup only).
Future<Map<String, dynamic>> _admin_(String method, String path,
    [Map<String, dynamic>? body]) async {
  final auth = await http.post(
      Uri.parse('$_url/api/collections/_superusers/auth-with-password'),
      headers: {'content-type': 'application/json'},
      body: jsonEncode({'identity': _admin, 'password': _adminPass}));
  final token = (jsonDecode(auth.body) as Map)['token'] as String;
  final req = http.Request(method, Uri.parse('$_url$path'))
    ..headers.addAll({'Authorization': token, 'content-type': 'application/json'});
  if (body != null) req.body = jsonEncode(body);
  final res = await http.Response.fromStream(await req.send());
  return res.body.isEmpty ? {} : (jsonDecode(res.body) as Map).cast();
}

String _user(String base) =>
    '$base${Random().nextInt(1 << 30).toRadixString(36)}';

const w1 = WordRef(2, 255, 3);
const w2 = WordRef(67, 1, 2);

void main() {
  if (_url.isEmpty) {
    test('server tests are off (pass --dart-define=PB_URL=…)', () {});
    return;
  }

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    // Many sign-ups in a few seconds: lift the rate limits for the run.
    await _admin_('PATCH', '/api/settings', {
      'rateLimits': {'enabled': false}
    });
  });
  tearDownAll(() async {
    await _admin_('PATCH', '/api/settings', {
      'rateLimits': {'enabled': true}
    });
  });

  Future<(_Device, _Device, String)> shared() async {
    final reciter = await _Device.make();
    final listener = await _Device.make();
    // Username only — no email.
    await reciter.engine.signUp(_user('zayd'), 'pw-zayd-123', displayName: 'Zayd');
    final book = reciter.store.ensureActiveBook('Zayd').id;
    await reciter.engine.enableSync(book);
    final inv = await reciter.engine.invite(book, BookRole.listener);
    await listener.engine.signUp(_user('ustadh'), 'pw-ustadh-1', displayName: 'Ustadh');
    await listener.engine.join(inv.code);
    return (reciter, listener, book);
  }

  test('username-only sign-up; local id becomes the account id', () async {
    final d = await _Device.make();
    final name = _user('only');
    await d.engine.signUp(name, 'pw-only-123');
    expect(d.engine.account!.id, d.store.me.id);
    expect(d.engine.account!.username, name);
    await d.engine.signOut();
    await d.engine.signIn(name, 'pw-only-123');
    expect(d.engine.signedIn, isTrue);
    await expectLater(d.engine.signIn(name, 'wrong-pass'),
        throwsA(isA<SyncException>().having((e) => e.error, 'error', SyncError.invalid)));
    final e = await _Device.make();
    await expectLater(e.engine.signUp(name, 'pw-other-12'),
        throwsA(isA<SyncException>().having((e) => e.error, 'error', SyncError.taken)));
  });

  test('share code → listener marks → reciter receives (incl. live)', () async {
    final (reciter, listener, book) = await shared();
    expect(listener.store.book(book)!.myRole, BookRole.listener);
    final members = await reciter.engine.members(book);
    expect(members.map((m) => m.role), [BookRole.owner, BookRole.listener]);

    final s = listener.store.startSession(bookId: book, script: 'indopak');
    listener.store.toggle(book, w1, MarkType.doubt, sessionId: s.id);
    await listener.engine.syncNow();
    await reciter.engine.syncNow();
    expect(reciter.store.marksAt(book, w1).single.type, MarkType.doubt);

    // Live: the reciter is watching its active book over SSE.
    listener.store.addMark(book, w2, MarkType.tajwid, sessionId: s.id);
    await listener.engine.syncNow();
    for (var i = 0; i < 30 && reciter.store.marksAt(book, w2).isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(reciter.store.marksAt(book, w2), hasLength(1));
  });

  test('how long a share lasts: from the code, changed by the owner only', () async {
    final reciter = await _Device.make();
    final listener = await _Device.make();
    await reciter.engine.signUp(_user('zayd'), 'pw-zayd-123', displayName: 'Zayd');
    final book = reciter.store.ensureActiveBook('Zayd').id;
    await reciter.engine.enableSync(book);
    final inv = await reciter.engine
        .invite(book, BookRole.listener, length: const ShareLength.days(30));
    expect(inv.length, const ShareLength.days(30));
    await listener.engine.signUp(_user('ustadh'), 'pw-ustadh-1', displayName: 'Ustadh');
    await listener.engine.join(inv.code);
    final id = listener.engine.account!.id;
    BookMember them(List<BookMember> all) => all.singleWhere((m) => m.id == id);
    final until = them(await reciter.engine.members(book)).until!;
    expect(until.difference(DateTime.now()).inHours, closeTo(30 * 24, 1));
    // The member sees it too.
    expect(them(await listener.engine.members(book)).until, until);

    final later = DateTime.now().add(const Duration(days: 90));
    await reciter.engine.setMemberEnd(book, id, later);
    expect(them(await reciter.engine.members(book)).until!.difference(later).inSeconds.abs(),
        lessThan(2));
    await reciter.engine.setMemberEnd(book, id, null);
    expect(them(await reciter.engine.members(book)).until, isNull);
    await expectLater(listener.engine.setMemberEnd(book, id, later),
        throwsA(isA<SyncException>()));
    await expectLater(
        reciter.engine.setMemberEnd(book, id, DateTime.now().subtract(const Duration(days: 1))),
        throwsA(isA<SyncException>()));

    // Leaving takes the end with it: joining again by a code with none.
    await reciter.engine.setMemberEnd(book, id, later);
    await listener.engine.leave(book);
    final again = await reciter.engine.invite(book, BookRole.checker);
    await listener.engine.join(again.code);
    expect(them(await reciter.engine.members(book)).until, isNull);

    // Its end passes (set back by hand): the job every 10 minutes takes
    // them out, and the book leaves their device.
    await reciter.engine.setMemberEnd(book, id, later);
    final term = await _admin_('GET',
        '/api/collections/share_terms/records?filter=${Uri.encodeQueryComponent("book='$book'")}');
    final termId = ((term['items'] as List).single as Map)['id'] as String;
    await _admin_('PATCH', '/api/collections/share_terms/records/$termId',
        {'until': DateTime.now().subtract(const Duration(minutes: 1)).toUtc().toIso8601String()});
    await _admin_('POST', '/api/crons/hifz_share_ends');
    expect((await reciter.engine.members(book)).map((m) => m.id), isNot(contains(id)));
    await listener.engine.syncNow();
    expect(listener.store.book(book), isNull);
  });

  test('repetitions: the reciter counts, a teacher sees them, a checker cannot count',
      () async {
    final reciter = await _Device.make();
    final teacher = await _Device.make();
    await reciter.engine.signUp(_user('zayd'), 'pw-zayd-123', displayName: 'Zayd');
    final book = reciter.store.ensureActiveBook('Zayd').id;
    await reciter.engine.enableSync(book);
    final inv = await reciter.engine.invite(book, BookRole.checker);
    await teacher.engine.signUp(_user('ustadh'), 'pw-ustadh-1', displayName: 'Ustadh');
    await teacher.engine.join(inv.code);
    reciter.store.addMark(book, w1, MarkType.mistake);
    final mark = reciter.store.marksOf(book).single;
    for (var i = 0; i < 4; i++) {
      reciter.store.addRep(mark);
    }
    await reciter.engine.syncNow();
    expect(reciter.store.dirtyRecords(book)[MarkKinds.rep], isEmpty);
    reciter.store.addRep(mark, by: -1);
    await reciter.engine.syncNow();
    await teacher.engine.syncNow();
    final seen = teacher.store.marksOf(book).single;
    expect(teacher.store.repsOf(seen).total, 3);
    // The checker's own count is refused (and not sent again).
    teacher.store.addRep(seen);
    await teacher.engine.syncNow();
    await reciter.engine.syncNow();
    expect(reciter.store.repsOf(mark).total, 3);
  });

  test('a mark over words apart: its pair reaches the other side, and a change to it', () async {
    final (reciter, listener, book) = await shared();
    reciter.store.addMark(book, w1, MarkType.mistake,
        also: const [WordRef(2, 255, 9), WordRef(2, 256, 2)]);
    await reciter.engine.syncNow();
    await listener.engine.syncNow();
    final seen = listener.store.marksOf(book).single;
    expect(seen.also, const [WordRef(2, 255, 9), WordRef(2, 256, 2)]);
    expect(listener.store.marksAt(book, const WordRef(2, 256, 2)), [seen]);
    reciter.store.setPair(reciter.store.marksOf(book).single, const [WordRef(2, 255, 9)]);
    await reciter.engine.syncNow();
    await listener.engine.syncNow();
    expect(listener.store.marksOf(book).single.also, const [WordRef(2, 255, 9)]);
  });

  test('a book\'s muṣḥaf reaches its members; only the owner sets it', () async {
    final (reciter, listener, book) = await shared();
    reciter.store.setBookMushaf(book, 'oldmadani');
    await reciter.engine.syncNow();
    await listener.engine.syncNow();
    expect(listener.store.book(book)!.mushaf, 'oldmadani');
    listener.store.setBookMushaf(book, 'uthmani');
    expect(listener.store.book(book)!.mushaf, 'oldmadani', reason: 'not theirs');
  });

  test('nobody signed in reads nothing, not even a book with no members yet', () async {
    final owner = await _Device.make();
    await owner.engine.signUp(_user('alone'), 'pw-alone-123', displayName: 'Alone');
    final book = owner.store.ensureActiveBook('Alone').id;
    await owner.engine.enableSync(book);
    owner.store.addMark(book, w1, MarkType.mistake);
    await owner.engine.syncNow();
    for (final c in ['books', 'sessions', 'marks', 'mark_fixes', 'mark_comments', 'mark_links', 'mark_reps']) {
      final r = await http.get(Uri.parse('$_url/api/collections/$c/records'));
      expect(r.statusCode, 200, reason: c);
      expect((jsonDecode(r.body) as Map)['totalItems'], 0, reason: c);
    }
  });

  /// A user's own token, signed in by hand (for calls the app never makes).
  Future<String> tokenOf(String username, String password) async {
    final r = await http.post(Uri.parse('$_url/api/collections/users/auth-with-password'),
        headers: {'content-type': 'application/json'},
        body: jsonEncode({'identity': username, 'password': password}));
    return (jsonDecode(r.body) as Map)['token'] as String;
  }

  test('someone removed: not back by the same code, nor changing what they wrote',
      () async {
    final reciter = await _Device.make();
    final listener = await _Device.make();
    await reciter.engine.signUp(_user('zayd'), 'pw-zayd-123', displayName: 'Zayd');
    final book = reciter.store.ensureActiveBook('Zayd').id;
    await reciter.engine.enableSync(book);
    final inv = await reciter.engine.invite(book, BookRole.listener);
    final name = _user('gone');
    await listener.engine.signUp(name, 'pw-gone-1234');
    await listener.engine.join(inv.code);
    final s = listener.store.startSession(bookId: book, script: 'indopak');
    listener.store.addMark(book, w1, MarkType.doubt, sessionId: s.id);
    await listener.engine.syncNow();
    final mark = listener.store.marksAt(book, w1).single;

    final id = listener.engine.account!.id;
    await reciter.engine.removeMember(book, id);
    await expectLater(listener.engine.join(inv.code), throwsA(isA<SyncException>()));

    // Their mark, changed by hand: refused (they're not in the book now).
    final token = await tokenOf(name, 'pw-gone-1234');
    final r = await http.patch(Uri.parse('$_url/api/collections/marks/records/${mark.id}'),
        headers: {'Authorization': token, 'content-type': 'application/json'},
        body: jsonEncode({'comment': 'changed', 'client_updated': DateTime.now().millisecondsSinceEpoch}));
    expect(r.statusCode, isNot(200));

    // A new code from the owner lets them in again.
    final again = await reciter.engine.invite(book, BookRole.listener);
    await listener.engine.join(again.code);
    expect((await reciter.engine.members(book)).map((m) => m.id), contains(id));
  });

  test('the same code again does not start one\'s time again; a past end is refused',
      () async {
    final reciter = await _Device.make();
    final listener = await _Device.make();
    await reciter.engine.signUp(_user('zayd'), 'pw-zayd-123', displayName: 'Zayd');
    final book = reciter.store.ensureActiveBook('Zayd').id;
    await reciter.engine.enableSync(book);
    final inv = await reciter.engine
        .invite(book, BookRole.listener, length: const ShareLength.days(30));
    await listener.engine.signUp(_user('ustadh'), 'pw-ustadh-1');
    await listener.engine.join(inv.code);
    final id = listener.engine.account!.id;
    Future<DateTime?> end() async =>
        (await reciter.engine.members(book)).singleWhere((m) => m.id == id).until;
    final first = (await end())!;
    await reciter.engine.setMemberEnd(book, id, DateTime.now().add(const Duration(days: 1)));
    await listener.engine.join(inv.code);
    expect((await end())!.isBefore(first), isTrue);

    final soon = await reciter.engine.invite(book, BookRole.listener,
        length: ShareLength.until(DateTime.now().add(const Duration(seconds: 2))));
    await Future<void>.delayed(const Duration(seconds: 3));
    final late = await _Device.make();
    await late.engine.signUp(_user('late'), 'pw-late-1234');
    await expectLater(late.engine.join(soon.code), throwsA(isA<SyncException>()));
  });

  test('other members\' usernames are the owner\'s to see', () async {
    final (reciter, listener, book) = await shared();
    final checker = await _Device.make();
    await checker.engine.signUp(_user('checker'), 'pw-checker-1', displayName: 'Checker');
    await checker.engine.join((await reciter.engine.invite(book, BookRole.checker)).code);
    final seen = {for (final m in await listener.engine.members(book)) m.role: m.username};
    expect(seen[BookRole.owner], isNotEmpty);
    expect(seen[BookRole.listener], listener.engine.account!.username);
    expect(seen[BookRole.checker], isEmpty);
    final all = await reciter.engine.members(book);
    expect(all.every((m) => m.username.isNotEmpty), isTrue);
  });

  test('a new password needs 10 characters', () async {
    final d = await _Device.make();
    await expectLater(d.engine.signUp(_user('short'), 'pw-shrt-9'), throwsA(isA<SyncException>()));
  });

  test('every rule asks for a signed-in user', () async {
    final list = await _admin_('GET', '/api/collections?perPage=200');
    const guard = '@request.auth.id != ""';
    for (final c in (list['items'] as List).cast<Map>()) {
      final name = c['name'] as String;
      if (name.startsWith('_') || name == 'users') continue;
      for (final r in ['listRule', 'viewRule', 'createRule', 'updateRule', 'deleteRule']) {
        final rule = c[r] as String?;
        if (rule == null) continue; // superusers only
        expect(rule.startsWith(guard), isTrue, reason: '$name.$r: $rule');
      }
    }
  });

  test('a fix and a comment edit made at once both survive', () async {
    final (reciter, listener, book) = await shared();
    reciter.store.addMark(book, w1, MarkType.mistake);
    await reciter.engine.syncNow();
    await listener.engine.syncNow();
    listener.store.fix(book, w1);
    reciter.store.setComment(reciter.store.marksAt(book, w1).single, 'ā, not a');
    await listener.engine.syncNow();
    await reciter.engine.syncNow();
    await listener.engine.syncNow();
    for (final d in [reciter, listener]) {
      final m = d.store.marksAt(book, w1).single;
      expect(m.comment, 'ā, not a');
      expect(d.store.isFixed(m), isTrue);
    }
  });

  test('rules: a listener cannot change the reciter\'s mark; checkers only comment',
      () async {
    final (reciter, listener, book) = await shared();
    reciter.store.addMark(book, w1, MarkType.mistake);
    await reciter.engine.syncNow();
    await listener.engine.syncNow();
    listener.store.setType(listener.store.marksAt(book, w1).single, MarkType.note);
    await listener.engine.syncNow();
    await reciter.engine.syncNow();
    expect(reciter.store.marksAt(book, w1).single.type, MarkType.mistake);

    final inv = await reciter.engine.invite(book, BookRole.checker);
    final checker = await _Device.make();
    await checker.engine.signUp(_user('mum'), 'pw-mum-1234');
    await checker.engine.join(inv.code);
    final m = checker.store.marksAt(book, w1).single;
    checker.store.addComment(m, 'Practise tonight');
    checker.store.addMark(book, w2, MarkType.mistake);
    await checker.engine.syncNow();
    await reciter.engine.syncNow();
    expect(reciter.store.commentsOn(reciter.store.marksAt(book, w1).single)
        .single.text, 'Practise tonight');
    expect(reciter.store.marksAt(book, w2), isEmpty);
  });

  test('a stale write gets 409 and the newer copy wins', () async {
    final (reciter, listener, book) = await shared();
    reciter.store.addMark(book, w1, MarkType.mistake);
    await reciter.engine.syncNow();
    final row = Map<String, dynamic>.from(
        (await reciter.engine.backend.pull('marks', book, null)).single);
    final older = {...row, 'client_updated': (row['client_updated'] as int) - 1000, 'comment': 'old'};
    final res = await reciter.engine.backend.push('marks', [older]);
    expect(res.rejected.single.$2, SyncError.stale);
  });

  test('revoking access and deleting an account', () async {
    final (reciter, listener, book) = await shared();
    listener.store.addMark(book, w1, MarkType.doubt);
    await listener.engine.syncNow();

    // Delete the listener's account: their mark stays, anonymised.
    await listener.engine.deleteAccount();
    await reciter.engine.syncNow();
    final m = reciter.store.marksAt(book, w1).single;
    expect(m.authorName, 'Deleted user');
    expect(m.authorId, '');
    expect((await reciter.engine.members(book)).length, 1);

    // A bad code is refused.
    final other = await _Device.make();
    await other.engine.signUp(_user('x'), 'pw-x-123456');
    await expectLater(other.engine.join('NOTACODE'),
        throwsA(isA<SyncException>()));
  });
}

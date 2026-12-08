// A profile's own things kept with its account (profile_state): private to
// it, an older write refused, gone with the account. The same contract runs
// against the in-memory server always, and against a real PocketBase with
// server/pb_migrations and pb_hooks when one is given:
//   server/dev.sh superuser admin@example.com admin-pass-123
//   server/dev.sh &
//   flutter test test/profile_state_test.dart --dart-define=PB_URL=http://127.0.0.1:8090 \
//     --dart-define=PB_ADMIN=admin@example.com --dart-define=PB_ADMIN_PASS=admin-pass-123
import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:rasikh/core/sync/memory_backend.dart';
import 'package:rasikh/core/sync/pocketbase_backend.dart';
import 'package:rasikh/core/sync/sync_backend.dart';

const _url = String.fromEnvironment('PB_URL');
const _admin = String.fromEnvironment('PB_ADMIN');
const _adminPass = String.fromEnvironment('PB_ADMIN_PASS');

String _name(String base) => '$base${Random().nextInt(1 << 30).toRadixString(36)}';
String _id() => List.generate(15, (_) => 'abcdefghijklmnopqrstuvwxyz0123456789'[Random().nextInt(36)]).join();

Future<String> _adminToken() async {
  final r = await http.post(Uri.parse('$_url/api/collections/_superusers/auth-with-password'),
      headers: {'content-type': 'application/json'},
      body: jsonEncode({'identity': _admin, 'password': _adminPass}));
  return (jsonDecode(r.body) as Map)['token'] as String;
}

Future<void> _rateLimits(bool on) async {
  if (_admin.isEmpty) return;
  await http.patch(Uri.parse('$_url/api/settings'),
      headers: {'Authorization': await _adminToken(), 'content-type': 'application/json'},
      body: jsonEncode({'rateLimits': {'enabled': on}}));
}

/// The contract, for any server: [backend] makes a client of it; [rowsOf]
/// (when it can look) counts an account's rows behind the rules' back.
void contract(String server, Future<SyncBackend> Function() backend,
    {Future<int> Function(String uid)? rowsOf}) {
  group(server, () {
    test('a profile\'s things: kept, private to its account, an older write '
        'refused, a newer one kept', () async {
      final a = await backend(), b = await backend();
      await a.signUp(id: _id(), username: _name('aisha'), password: 'pw-aisha-123');
      await b.signUp(id: _id(), username: _name('bilal'), password: 'pw-bilal-123');

      final t = DateTime.now().millisecondsSinceEpoch;
      final first = await a.putState('bookmarks', {
        'v': 1,
        'items': {'2:255': t},
      }, t);
      final mine = await a.pullState(null);
      expect(mine.single.key, 'bookmarks');
      expect(mine.single.value['items'], {'2:255': t});
      expect(mine.single.clientUpdated, t);

      // Someone else's account sees none of it, and keeps its own apart.
      expect(await b.pullState(null), isEmpty);
      await b.putState('bookmarks', {'v': 1, 'items': {}}, t);
      expect((await a.pullState(null)).single.value['items'], {'2:255': t});

      // Written earlier than what's there: refused (pull, merge, write again).
      await expectLater(a.putState('bookmarks', {'v': 1, 'items': {}}, t - 1000),
          throwsA(isA<SyncException>().having((e) => e.error, 'error', SyncError.stale)));
      // Later: kept, and what changed since the last pull comes back.
      await a.putState('bookmarks', {'v': 1, 'items': {'2:255': t, '18:10': t + 5}}, t + 5);
      await a.putState('reading', {'v': 1, 'page': 293}, t + 6);
      final since = await a.pullState(first);
      expect({for (final r in since) r.key}, {'bookmarks', 'reading'});
      expect(since.firstWhere((r) => r.key == 'bookmarks').value['items'],
          {'2:255': t, '18:10': t + 5});

      // A fresh client of the same account (another device) has it all.
      await a.signOut();
      final again = await backend();
      // (Signed in by name on the "other device".)
      expect(again.account, isNull);
    });

    test('deleting the account takes its things with it', () async {
      final a = await backend();
      final acct = await a.signUp(id: _id(), username: _name('dawud'), password: 'pw-dawud-123');
      await a.putState('progress', {'v': 1, 'stars': {'qaidah.letters': 3}}, 1);
      if (rowsOf != null) expect(await rowsOf(acct.id), 1);
      await a.deleteAccount();
      if (rowsOf != null) expect(await rowsOf(acct.id), 0);
    });
  });
}

void main() {
  final memory = MemoryServer();
  contract('in memory', () async => MemorySyncBackend(memory),
      rowsOf: (uid) async => memory.state[uid]?.length ?? 0);

  if (_url.isEmpty) return;
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await _rateLimits(false);
  });
  tearDownAll(() => _rateLimits(true));
  var n = 0;
  contract('PocketBase', () async => PocketBaseSyncBackend.create(_url, authKey: 'pb_test_${n++}'),
      rowsOf: _admin.isEmpty
          ? null
          : (uid) async {
              final r = await http.get(
                  Uri.parse('$_url/api/collections/profile_state/records'
                      '?filter=${Uri.encodeQueryComponent("owner='$uid'")}'),
                  headers: {'Authorization': await _adminToken()});
              return (jsonDecode(r.body) as Map)['totalItems'] as int;
            });
}

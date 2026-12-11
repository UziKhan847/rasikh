import 'dart:async';

import 'package:flutter/widgets.dart';

import '../marks/marks_model.dart';
import '../marks/marks_store.dart';
import 'lww_map.dart';
import 'sync_backend.dart';
import 'wire.dart';

enum SyncStatus { signedOut, idle, syncing, offline, error }

/// Keeps the local [MarksStore] and the server in step. Strictly opt-in:
/// nothing touches the network until someone signs in, and everything keeps
/// working offline — edits queue up as dirty records and go out on the next
/// sync.
///
/// A sync: books first (the server's list decides membership), then for each
/// synced book push its dirty records, then pull what changed since the last
/// cursor (rewound a few seconds; merging is idempotent).
class SyncEngine extends ChangeNotifier {
  SyncEngine({required this.store, required SyncBackend backend})
      : _backend = backend {
    store.onLocalEdit = _onLocalEdit;
    store.onStateEdit = noteState;
    store.addListener(_onStore);
  }

  final MarksStore store;
  SyncBackend _backend;
  SyncBackend get backend => _backend;

  SyncStatus _status = SyncStatus.signedOut;
  SyncStatus get status => _status;
  DateTime? lastSync;
  SyncError? lastError;

  Account? get account => _backend.account;
  bool get signedIn => account != null;

  /// The account's own things besides its books, by their key on the server.
  Map<String, StatePart> stateParts = const {};

  Timer? _debounce, _poll, _retry;
  int _backoff = 0;
  Future<void>? _running;
  bool _again = false;
  String? _watching;
  StreamSubscription<(String, Map<String, dynamic>)>? _watchSub;

  /// Delay between a local edit and pushing it.
  static const pushDelay = Duration(seconds: 2);

  /// Polling while a synced book is open (realtime may be unavailable).
  static const pollEvery = Duration(seconds: 30);

  void _set(SyncStatus s, [SyncError? e]) {
    if (s == _status && e == lastError) return;
    _status = s;
    lastError = e;
    notifyListeners();
  }

  /// Switch servers (e.g. the server address changed). Signs out locally.
  Future<void> replaceBackend(SyncBackend b) async {
    _stopWatch();
    _stopPoll();
    _paused = false;
    lastSync = null;
    _backend = b;
    await start();
  }

  /// While the store changes hands (another profile's marks): no syncing.
  bool _paused = false;

  /// Stops everything — the timers, the live updates — and waits out a sync
  /// under way, so nothing of one profile's account lands in another's
  /// marks. [replaceBackend] (the next profile's account) starts it again.
  Future<void> pause() async {
    _paused = true;
    _debounce?.cancel();
    _retry?.cancel();
    _stopWatch();
    _stopPoll();
    await _running;
  }

  /// Restore a saved session (no network if there is none) and sync.
  Future<void> start() async {
    final a = await _backend.restore();
    if (a == null) {
      _set(SyncStatus.signedOut);
      return;
    }
    store.setAccount(accountId: a.id, username: a.username);
    _set(SyncStatus.idle);
    unawaited(syncNow());
  }

  // ── account ────────────────────────────────────────────────────────────

  Future<void> signUp(String username, String password,
      {String displayName = '', String? email}) async {
    final a = await _backend.signUp(
        id: store.me.id,
        username: username.trim().toLowerCase(),
        password: password,
        displayName: displayName.trim(),
        email: email == null || email.trim().isEmpty ? null : email.trim());
    _signedIn(a, displayName);
  }

  Future<void> signIn(String username, String password) async {
    final a = await _backend.signIn(username.trim().toLowerCase(), password);
    _signedIn(a, a.displayName);
  }

  void _signedIn(Account a, String displayName) {
    store.setAccount(accountId: a.id, username: a.username);
    if (displayName.trim().isNotEmpty && store.me.displayName.isEmpty) {
      store.renameMe(displayName);
    }
    _set(SyncStatus.idle);
    unawaited(syncNow());
  }

  Future<void> signOut() async {
    _stopWatch();
    _stopPoll();
    await _backend.signOut();
    // Shared books (someone else's) leave this device with the account;
    // the user's own books stay as local copies.
    for (final b in store.syncedBooks.toList()) {
      b.myRole == BookRole.owner ? store.unsyncBook(b.id) : store.forgetBook(b.id);
    }
    store.setAccount(accountId: null);
    _set(SyncStatus.signedOut);
  }

  /// Deletes the account on the server (its own books with it; what it wrote
  /// in others' books is anonymised there). Local data stays, unsynced.
  Future<void> deleteAccount() async {
    _stopWatch();
    _stopPoll();
    await _backend.deleteAccount();
    for (final b in store.syncedBooks.toList()) {
      b.myRole == BookRole.owner ? store.unsyncBook(b.id) : store.forgetBook(b.id);
    }
    store.setAccount(accountId: null);
    _set(SyncStatus.signedOut);
  }

  // ── sharing ────────────────────────────────────────────────────────────

  /// Starts syncing a local book under this account.
  Future<void> enableSync(String bookId) async {
    final a = account;
    if (a == null || store.book(bookId) == null) return;
    store.setBookSynced(bookId, ownerAccountId: a.id);
    await syncNow();
  }

  Future<Invite> invite(String bookId, BookRole role,
          {ShareLength length = const ShareLength.forever()}) =>
      _backend.createInvite(bookId, role, length: length);

  /// Joins a book by its share code; it becomes the active book.
  Future<void> join(String code) async {
    final id = await _backend.acceptInvite(code);
    await syncNow();
    if (store.book(id) != null) store.setActiveBook(id);
  }

  Future<List<BookMember>> members(String bookId) => _backend.members(bookId);
  Future<void> removeMember(String bookId, String userId) =>
      _backend.removeMember(bookId, userId);

  /// When [userId]'s share of [bookId] ends (null: no end).
  Future<void> setMemberEnd(String bookId, String userId, DateTime? until) =>
      _backend.setMemberEnd(bookId, userId, until);

  Future<void> leave(String bookId) async {
    await _backend.leaveBook(bookId);
    store.forgetBook(bookId);
  }

  // ── syncing ────────────────────────────────────────────────────────────

  void _onLocalEdit(String bookId) {
    // (A book deleted here is gone from book(), and still to be told.)
    if (_paused || !signedIn) return;
    _pushSoon();
  }

  /// A bookmark, or a book put away: out soon.
  void noteState() {
    if (_paused || !signedIn) return;
    _pushSoon();
  }

  void _pushSoon() {
    _debounce?.cancel();
    _debounce = Timer(pushDelay, () => unawaited(syncNow()));
  }

  void _onStore() {
    // Follow the active book for live updates.
    if (_paused) return;
    // Signed in: look now and then, so a book shared or made elsewhere
    // arrives without asking.
    if (signedIn && store.ready) {
      _poll ??= Timer.periodic(pollEvery, (_) => unawaited(syncNow(quiet: true)));
    } else {
      _stopPoll();
    }
    final b = store.activeBook;
    final want = signedIn && b != null && b.synced ? b.id : null;
    if (want != _watching) _startWatch(want);
  }

  void _startWatch(String? bookId) {
    _stopWatch();
    _watching = bookId;
    if (bookId == null) return;
    _watchSub = _backend.watch(bookId).listen((e) {
      final (collection, row) = e;
      store.merge(Wire.changeSet(collection, [row]), fromServer: true);
    }, onError: (_) {});
  }

  void _stopWatch() {
    _watchSub?.cancel();
    _watchSub = null;
    _watching = null;
  }

  void _stopPoll() {
    _poll?.cancel();
    _poll = null;
  }

  /// Runs a full sync (coalescing overlapping requests). A [quiet] sync —
  /// the background poll — doesn't flip the status to "syncing" and back,
  /// so it rebuilds nothing unless data actually changed.
  Future<void> syncNow({bool quiet = false}) async {
    if (_paused || !signedIn || !store.ready) return;
    if (_running != null) {
      _again = true;
      return _running;
    }
    final c = Completer<void>();
    _running = c.future;
    try {
      do {
        _again = false;
        await _syncOnce(quiet: quiet);
      } while (_again);
    } finally {
      _running = null;
      c.complete();
    }
  }

  Future<void> _syncOnce({bool quiet = false}) async {
    if (!quiet) _set(SyncStatus.syncing);
    try {
      _adoptBooks();
      await _syncBooks();
      store.dropEmptyAutoBook();
      // Only books the server has: one shared mid-sync is uploaded (and its
      // records pushed) on the next pass, not refused now.
      for (final b in store.syncedBooks.toList()) {
        if (!b.deleted && b.serverUpdated != null) await _syncBook(b.id);
      }
      await _syncState();
      lastSync = DateTime.now();
      _backoff = 0;
      _set(SyncStatus.idle);
      _onStore();
    } on SyncException catch (e) {
      if (e.error == SyncError.auth) {
        _set(SyncStatus.signedOut, e.error);
        return;
      }
      _set(e.error == SyncError.network ? SyncStatus.offline : SyncStatus.error,
          e.error);
      _scheduleRetry();
    }
  }

  void _scheduleRetry() {
    _retry?.cancel();
    _backoff = (_backoff + 1).clamp(1, 6);
    _retry = Timer(Duration(seconds: 5 << _backoff), () => unawaited(syncNow()));
  }

  /// Every book of one's own is the account's: those made since, synced.
  void _adoptBooks() {
    final me = account!.id;
    for (final b in store.books) {
      if (b.synced || b.myRole != BookRole.owner) continue;
      if (b.auto && store.isBookEmpty(b.id)) continue;
      store.setBookSynced(b.id, ownerAccountId: me);
    }
  }

  /// The account's own things: the server's copy and this one merged, and
  /// sent back if that's more than it had.
  Future<void> _syncState() async {
    if (stateParts.isEmpty) return;
    try {
      final rows = {for (final r in await _backend.pullState(null)) r.key: r};
      for (final e in stateParts.entries) {
        final there = LwwMap.fromJson(rows[e.key]?.value['items']);
        e.value.merge(there);
        final here = e.value.read();
        if (here.isEmpty || here.sameAs(there)) continue;
        try {
          await _backend.putState(e.key, {'v': 1, 'items': here.toJson()},
              [here.latest, rows[e.key]?.clientUpdated ?? 0].reduce((a, b) => a > b ? a : b));
        } on SyncException catch (x) {
          // Another device's copy came first: merged next time.
          if (x.error != SyncError.stale) rethrow;
        }
      }
    } on SyncException catch (x) {
      // A server without it yet doesn't keep the marks from syncing.
      if (x.error == SyncError.network || x.error == SyncError.auth) rethrow;
    }
  }

  Future<void> _syncBooks() async {
    final me = account!.id;
    // Local changes to books first: deletions, new and renamed books.
    for (final b in store.syncedBooks.toList()) {
      if (b.myRole != BookRole.owner) continue;
      if (b.deleted) {
        await _backend.deleteBook(b.id);
        store.forgetBook(b.id);
      } else if (b.dirty) {
        final cu = b.clientUpdated;
        try {
          final upd = await _backend.upsertBook(Wire.book(b, me));
          store.markPushed('books', b.id, b.id, cu, upd);
        } on SyncException catch (e) {
          if (e.error != SyncError.stale) rethrow;
        }
      }
    }
    final remote = await _backend.listBooks();
    final ids = <String>{};
    for (final w in remote) {
      final b = Wire.bookFrom(w, me);
      ids.add(b.id);
      store.upsertRemoteBook(b);
    }
    // Synced books the server no longer lists: deleted by their owner, or
    // our access was revoked. (Not one that has never reached the server —
    // it may have been shared a moment ago, mid-sync.)
    for (final b in store.syncedBooks.toList()) {
      if (!ids.contains(b.id) && !b.deleted && b.serverUpdated != null) {
        store.forgetBook(b.id);
      }
    }
  }

  Future<void> _syncBook(String bookId) async {
    final dirty = store.dirtyRecords(bookId);
    for (final kind in Wire.collections) {
      final recs = dirty[kind] ?? const <SyncRecord>[];
      if (recs.isEmpty) continue;
      final cu = {for (final r in recs) r.id: r.clientUpdated};
      for (var i = 0; i < recs.length; i += 200) {
        final chunk = recs.sublist(i, (i + 200).clamp(0, recs.length));
        final res = await _backend.push(
            kind, [for (final r in chunk) Wire.toWire(kind, r)]);
        for (final (id, updated) in res.accepted) {
          store.markPushed(kind, bookId, id, cu[id]!, updated);
        }
        for (final (id, err) in res.rejected) {
          // Stale: the pull below brings the newer copy. Anything else won't
          // succeed on retry; stop resending it. (Repetitions refused by a
          // server from before them stay to send once it has them.)
          if (err != SyncError.stale && !(_optional(kind) && err == SyncError.forbidden)) {
            store.markPushed(kind, bookId, id, cu[id]!, null);
          }
        }
      }
    }
    for (final kind in Wire.collections) {
      final cursor = store.cursor(bookId, kind);
      final List<Map<String, dynamic>> rows;
      try {
        rows = await _backend.pull(kind, bookId, rewind(cursor));
      } on SyncException catch (e) {
        // A server from before this kind: the rest syncs all the same.
        if (_optional(kind) && e.error == SyncError.forbidden) continue;
        rethrow;
      }
      if (rows.isEmpty) continue;
      store.merge(Wire.changeSet(kind, rows), fromServer: true);
      var max = cursor ?? '';
      for (final r in rows) {
        final u = r['updated'] as String? ?? '';
        if (u.compareTo(max) > 0) max = u;
      }
      if (max.isNotEmpty) store.setCursor(bookId, kind, max);
    }
  }

  /// Kinds a server from before them doesn't have (it says "not found"):
  /// skipped there rather than failing the sync.
  static bool _optional(String kind) => kind == MarkKinds.rep;

  @override
  void dispose() {
    _debounce?.cancel();
    _retry?.cancel();
    _stopWatch();
    _stopPoll();
    store.removeListener(_onStore);
    if (store.onLocalEdit == _onLocalEdit) store.onLocalEdit = null;
    if (store.onStateEdit == noteState) store.onStateEdit = null;
    super.dispose();
  }
}

/// Puts the [SyncEngine] in the widget tree.
class SyncScope extends InheritedNotifier<SyncEngine> {
  const SyncScope({super.key, required SyncEngine engine, required super.child})
      : super(notifier: engine);

  static SyncEngine? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SyncScope>()?.notifier;
}

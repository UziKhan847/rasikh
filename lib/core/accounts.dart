import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fluency/fluency_store.dart';
import 'marks/marks_model.dart';
import 'marks/marks_store.dart';
import 'profiles.dart';
import 'settings.dart';
import 'sync/pocketbase_backend.dart';
import 'sync/sync_backend.dart';
import 'sync/sync_engine.dart';

/// What becomes of the marks made without an account, on signing in.
enum OfflineMarks {
  /// Stay where they are, seen again when signed out.
  keep,

  /// Go into the account, each as a book of its own.
  add,

  /// Are deleted (the app offers a backup first).
  discard,
}

/// Signed in on the server, the app not yet switched to it.
class PendingAccount {
  final SyncBackend backend;
  final Account account;
  const PendingAccount(this.backend, this.account);
}

/// Signing in and out, and moving between the spaces on this device: the one
/// with no account, and each account's own (see [ProfileStore]).
class Accounts {
  final AppSettings settings;
  final ProgressStore progress;
  final MarksStore marks;
  final SyncEngine sync;
  final ProfileStore profiles;
  final FluencyStore? fluency;

  /// A client whose session is kept under a key (tests: an in-memory server).
  final Future<SyncBackend> Function(String authKey) backendFor;

  /// A session moved from one key to another.
  final Future<void> Function(String from, String to) moveSession;

  Accounts({
    required this.settings,
    required this.progress,
    required this.marks,
    required this.sync,
    required this.profiles,
    this.fluency,
    Future<SyncBackend> Function(String authKey)? backendFor,
    Future<void> Function(String from, String to)? moveSession,
  })  : backendFor = backendFor ?? debugBackendFor ?? ((k) => syncBackendFor(settings.syncServer, authKey: k)),
        moveSession = moveSession ?? debugMoveSession ?? _moveSession;

  /// Widget tests: an in-memory server for every [Accounts] made.
  static Future<SyncBackend> Function(String authKey)? debugBackendFor;
  static Future<void> Function(String from, String to)? debugMoveSession;

  /// From what's in the tree (null without marks, sync or spaces).
  static Accounts? of(BuildContext context) {
    final marks = MarksScope.read(context);
    final sync = context.getInheritedWidgetOfExactType<SyncScope>()?.notifier;
    final profiles = context.getInheritedWidgetOfExactType<ProfileScope>()?.notifier;
    if (marks == null || sync == null || profiles == null) return null;
    return Accounts(
        settings: SettingsScope.of(context),
        progress: ProgressScope.read(context),
        marks: marks,
        sync: sync,
        profiles: profiles,
        fluency: FluencyScope.read(context));
  }

  static final _pendingKey = PocketBaseSyncBackend.authKeyFor('@new');

  static Future<void> _moveSession(String from, String to) async {
    final p = await SharedPreferences.getInstance();
    final v = p.getString(from);
    if (v == null) return;
    await p.setString(to, v);
    await p.remove(from);
  }

  Future<PendingAccount> signUp(String username, String password,
      {String displayName = '', String? email}) async {
    final b = await backendFor(_pendingKey);
    final a = await b.signUp(
        id: newRecordId(),
        username: username.trim().toLowerCase(),
        password: password,
        displayName: displayName.trim(),
        email: email == null || email.trim().isEmpty ? null : email.trim());
    return PendingAccount(b, a);
  }

  Future<PendingAccount> signIn(String username, String password) async {
    final b = await backendFor(_pendingKey);
    return PendingAccount(b, await b.signIn(username.trim().toLowerCase(), password));
  }

  /// Not signing in after all.
  Future<void> cancel(PendingAccount p) => p.backend.signOut();

  /// The books made without an account that hold anything, when they're
  /// what's open (else none: nothing to ask).
  List<MarkBook> get offlineBooks => profiles.offline ? marks.filledBooks : const [];

  /// To the account signed in: its own space, from now on and after a
  /// restart. [name]: the book the marks made without one become.
  Future<void> finish(PendingAccount p,
      {OfflineMarks offline = OfflineMarks.keep, String? name}) async {
    final a = p.account;
    final fromOffline = profiles.offline;
    final was = profiles.active.id;
    final move = fromOffline ? offline : OfflineMarks.keep;
    final books = move == OfflineMarks.add
        ? MarksStore.readBooks(jsonDecode(jsonEncode(marks.exportJson())))
            .where((b) => MarksStore.countOf(b) > 0)
            .toList()
        : const <Map<String, dynamic>>[];
    final bookmarks = progress.bookmarkState, place = progress.placeState;
    await moveSession(_pendingKey, PocketBaseSyncBackend.authKeyFor(ProfileStore.suffixOf(a.id)));
    if (move != OfflineMarks.keep) await _carryProgress(a.id);
    await profiles.addAccount(a.id,
        name: a.displayName.isEmpty ? a.username : a.displayName, username: a.username);
    if (was == a.id) {
      // Signed in again: the same space.
      await sync.pause();
      await sync.replaceBackend(await backendFor(profiles.syncAuthKey));
      return;
    }
    await _open(a.id);
    if (a.displayName.isNotEmpty && marks.me.displayName.isEmpty) marks.renameMe(a.displayName);
    if (move == OfflineMarks.add) {
      for (final (i, b) in books.indexed) {
        final c = marks.addCopy(b, name: books.length == 1 ? name : null, activate: i == 0);
        final got = MarksStore.countOf(
            (marks.exportJson(bookId: c.id)['books'] as List).single as Map<String, dynamic>);
        if (got != MarksStore.countOf(b)) throw StateError('book not copied whole');
      }
      progress.mergeBookmarks(bookmarks);
      progress.mergePlace(place);
    }
    if (move == OfflineMarks.keep) return;
    // On disk here before it goes there.
    await marks.flush();
    await profiles.clearOffline();
  }

  /// Stars, streak and lessons go along where the account has none yet here
  /// (they aren't on the server).
  Future<void> _carryProgress(String id) async {
    await fluency?.flush();
    final p = await SharedPreferences.getInstance();
    final to = ProfileStore.suffixOf(id);
    final keep = ProgressStore.readingKeyOf('');
    for (final k in [...ProgressStore.keysOf(''), FluencyStore.keyBase]) {
      if (k == keep || p.containsKey('$k$to')) continue;
      final v = p.getString(k);
      if (v == null) continue;
      await p.setString('$k$to', v);
      await p.remove(k);
    }
  }

  Future<void> _open(String id) async {
    await sync.pause();
    await profiles.switchTo(id,
        settings: settings, progress: progress, marks: marks, fluency: fluency);
    await sync.replaceBackend(profiles.offline
        ? const NoServerBackend()
        : await backendFor(profiles.syncAuthKey));
  }

  /// To another space on this device.
  Future<void> switchTo(String id) async {
    if (id != profiles.active.id) await _open(id);
  }

  /// Signs out: what isn't on the server goes there first. If some can't
  /// (and not [anyway]), nothing happens and how many there are comes back;
  /// 0: done, the account's books are off this device.
  Future<int> signOut({bool anyway = false}) async {
    if (profiles.offline) return 0;
    if (!anyway) {
      await sync.syncNow();
      final left = marks.unsyncedCount;
      if (left > 0) return left;
      // The bookmarks didn't get there.
      if (sync.status != SyncStatus.idle) return 1;
    }
    final id = profiles.active.id;
    await sync.pause();
    await sync.backend.signOut();
    await _open(ProfileStore.defaultId);
    await profiles.removeAccount(id);
    return 0;
  }

  /// Deletes the account on the server. Its own books stay on this device,
  /// without an account.
  Future<void> deleteAccount() async {
    final id = profiles.active.id;
    await sync.pause();
    try {
      await sync.backend.deleteAccount();
    } catch (_) {
      await sync.replaceBackend(await backendFor(profiles.syncAuthKey));
      rethrow;
    }
    final own = {
      for (final b in marks.filledBooks)
        if (b.myRole == BookRole.owner) b.id
    };
    final books = MarksStore.readBooks(jsonDecode(jsonEncode(marks.exportJson())))
        .where((b) => own.contains((b['book'] as Map)['id']))
        .toList();
    await _open(ProfileStore.defaultId);
    for (final b in books) {
      marks.addCopy(b);
    }
    await marks.flush();
    await profiles.removeAccount(id);
  }
}

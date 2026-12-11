import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';

import '../sync/lww_map.dart';
import 'marks_model.dart';
import 'marks_persistence.dart';
import 'word_ref.dart';

/// An undoable edit: every record it touched, as it was before.
class MarkOp {
  final String bookId;
  final List<(String kind, String id, Map<String, dynamic>? before)> changes;
  const MarkOp(this.bookId, this.changes);
  bool get isEmpty => changes.isEmpty;
}

/// Records arriving from elsewhere (the server, or a backup / shared file).
class ChangeSet {
  final List<MarkBook> books;
  final List<RecitationSession> sessions;
  final List<Mark> marks;
  final List<MarkFix> fixes;
  final List<MarkComment> comments;
  final List<MarkLink> links;
  final List<MarkRep> reps;
  ChangeSet({
    this.books = const [],
    this.sessions = const [],
    this.marks = const [],
    this.fixes = const [],
    this.comments = const [],
    this.links = const [],
    this.reps = const [],
  });
  bool get isEmpty =>
      books.isEmpty &&
      sessions.isEmpty &&
      marks.isEmpty &&
      fixes.isEmpty &&
      comments.isEmpty &&
      links.isEmpty &&
      reps.isEmpty;
}

class MergeResult {
  int added = 0, updated = 0, kept = 0;
  int get changed => added + updated;
}

/// Kinds as used in [MarkOp] and in the sync layer.
abstract final class MarkKinds {
  static const session = 'sessions';
  static const mark = 'marks';
  static const fix = 'mark_fixes';
  static const comment = 'mark_comments';
  static const link = 'mark_links';
  static const rep = 'mark_reps';
  static const all = [session, mark, fix, comment, link, rep];
}

class _BookData {
  MarkBook book;
  final sessions = <String, RecitationSession>{};
  final marks = <String, Mark>{};
  final fixes = <String, MarkFix>{};
  final comments = <String, MarkComment>{};
  final links = <String, MarkLink>{};
  final reps = <String, MarkRep>{};

  /// Pull cursor per collection kind (opaque to the store).
  final cursors = <String, String>{};

  _BookData(this.book);

  // ── derived, rebuilt lazily after any change ──
  Map<int, List<Mark>>? _byWord;
  Map<String, MarkFix>? _fixByMark;
  Map<String, List<MarkLink>>? _linksByMark;
  Map<String, List<MarkRep>>? _repsByMark;
  final Map<(bool, bool, bool), Map<int, MarkVisual>> _visuals = {};

  void invalidate() {
    _byWord = null;
    _fixByMark = null;
    _linksByMark = null;
    _repsByMark = null;
    _fluency = null;
    _visuals.clear();
  }

  /// The fluency marks, oldest first (cached: the same list until a change).
  List<Mark>? _fluency;
  List<Mark> get fluency => _fluency ??= [
        for (final m in marks.values)
          if (!m.deleted && m.type.isFluency) m
      ]..sort((a, b) => a.createdAt.compareTo(b.createdAt));

  /// Each mark's live links, oldest first.
  Map<String, List<MarkLink>> get linksByMark {
    final cached = _linksByMark;
    if (cached != null) return cached;
    final out = <String, List<MarkLink>>{};
    for (final l in links.values) {
      if (l.deleted) continue;
      (out[l.markId] ??= []).add(l);
    }
    for (final l in out.values) {
      l.sort((a, b) => a.createdAt.compareTo(b.createdAt));
    }
    return _linksByMark = out;
  }

  /// Each mark's live repetition rows.
  Map<String, List<MarkRep>> get repsByMark {
    final cached = _repsByMark;
    if (cached != null) return cached;
    final out = <String, List<MarkRep>>{};
    for (final r in reps.values) {
      if (!r.deleted) (out[r.markId] ??= []).add(r);
    }
    return _repsByMark = out;
  }

  /// Each word's marks — a mark over several words under each of them.
  Map<int, List<Mark>> get byWord {
    final cached = _byWord;
    if (cached != null) return cached;
    final out = <int, List<Mark>>{};
    var whole = true;
    for (final m in marks.values) {
      if (m.deleted || m.type.isFluency) continue;
      if (!m.isMulti) {
        (out[m.ref.key] ??= []).add(m);
        continue;
      }
      final words = m.spanWords(MarksStore.ayahWords);
      if (words == null) {
        // The text isn't loaded yet: its ends for now (see [respan]).
        whole = false;
        for (final w in {m.ref.key, m.to!.key, for (final a in m.also) a.key}) {
          (out[w] ??= []).add(m);
        }
      } else {
        for (final w in words) {
          (out[w.key] ??= []).add(m);
        }
      }
    }
    for (final l in out.values) {
      l.sort((a, b) => a.createdAt.compareTo(b.createdAt));
    }
    spansWhole = whole;
    return _byWord = out;
  }

  /// Whether every mark over several words was laid on all of them.
  bool spansWhole = true;

  Map<String, MarkFix> get fixByMark {
    final cached = _fixByMark;
    if (cached != null) return cached;
    final out = <String, MarkFix>{};
    for (final f in fixes.values) {
      if (f.deleted) continue;
      final prev = out[f.markId];
      if (prev == null || f.fixedAt < prev.fixedAt) out[f.markId] = f;
    }
    return _fixByMark = out;
  }

  Map<String, Map<String, dynamic>> recordMap(String kind) => switch (kind) {
        MarkKinds.session => {
            for (final e in sessions.entries) e.key: e.value.toJson()
          },
        MarkKinds.mark => {for (final e in marks.entries) e.key: e.value.toJson()},
        MarkKinds.fix => {for (final e in fixes.entries) e.key: e.value.toJson()},
        MarkKinds.link => {for (final e in links.entries) e.key: e.value.toJson()},
        MarkKinds.rep => {for (final e in reps.entries) e.key: e.value.toJson()},
        _ => {for (final e in comments.entries) e.key: e.value.toJson()},
      };

  SyncRecord? find(String kind, String id) => switch (kind) {
        MarkKinds.session => sessions[id],
        MarkKinds.mark => marks[id],
        MarkKinds.fix => fixes[id],
        MarkKinds.link => links[id],
        MarkKinds.rep => reps[id],
        _ => comments[id],
      };

  void put(String kind, Map<String, dynamic> j) {
    switch (kind) {
      case MarkKinds.session:
        final r = RecitationSession.fromJson(j);
        sessions[r.id] = r;
      case MarkKinds.mark:
        final r = Mark.fromJson(j);
        marks[r.id] = r;
      case MarkKinds.fix:
        final r = MarkFix.fromJson(j);
        fixes[r.id] = r;
      case MarkKinds.link:
        final r = MarkLink.fromJson(j);
        links[r.id] = r;
      case MarkKinds.rep:
        final r = MarkRep.fromJson(j);
        reps[r.id] = r;
      default:
        final r = MarkComment.fromJson(j);
        comments[r.id] = r;
    }
  }

  void remove(String kind, String id) {
    switch (kind) {
      case MarkKinds.session:
        sessions.remove(id);
      case MarkKinds.mark:
        marks.remove(id);
      case MarkKinds.fix:
        fixes.remove(id);
      case MarkKinds.link:
        links.remove(id);
      case MarkKinds.rep:
        reps.remove(id);
      default:
        comments.remove(id);
    }
  }

  Map<String, dynamic> toJson() => {
        'v': 1,
        'wordScheme': wordScheme,
        'sessions': [for (final r in sessions.values) r.toJson()],
        'marks': [for (final r in marks.values) r.toJson()],
        'fixes': [for (final r in fixes.values) r.toJson()],
        'comments': [for (final r in comments.values) r.toJson()],
        if (links.isNotEmpty)
          'links': [for (final r in links.values) r.toJson()],
        if (reps.isNotEmpty)
          'reps': [for (final r in reps.values) r.toJson()],
        if (cursors.isNotEmpty) 'cursors': cursors,
      };

  void readJson(Map<String, dynamic> j) {
    for (final r in (j['sessions'] as List? ?? const [])) {
      put(MarkKinds.session, (r as Map).cast<String, dynamic>());
    }
    for (final r in (j['marks'] as List? ?? const [])) {
      put(MarkKinds.mark, (r as Map).cast<String, dynamic>());
    }
    for (final r in (j['fixes'] as List? ?? const [])) {
      put(MarkKinds.fix, (r as Map).cast<String, dynamic>());
    }
    for (final r in (j['comments'] as List? ?? const [])) {
      put(MarkKinds.comment, (r as Map).cast<String, dynamic>());
    }
    for (final r in (j['links'] as List? ?? const [])) {
      put(MarkKinds.link, (r as Map).cast<String, dynamic>());
    }
    for (final r in (j['reps'] as List? ?? const [])) {
      put(MarkKinds.rep, (r as Map).cast<String, dynamic>());
    }
    final c = j['cursors'];
    if (c is Map) cursors.addAll(c.cast<String, String>());
    invalidate();
  }
}

/// Every reciter's marks on this device: books, sessions, marks, fixes,
/// comments and mutashābih links. Local-first — it works fully offline; the sync engine (if the
/// user signs in) pushes and merges through [merge] / [dirtyRecords].
class MarksStore extends ChangeNotifier {
  MarksStore({
    MarksPersistence? persistence,
    int Function()? clock,
    String Function()? newId,
    this.saveDelay = const Duration(milliseconds: 400),
  })  : _persist = persistence ?? MarksPersistence.platformDefault(),
        _clock = clock ?? (() => DateTime.now().millisecondsSinceEpoch),
        _newId = newId ?? newRecordId;

  MarksPersistence _persist;
  final int Function() _clock;
  final String Function() _newId;
  final Duration saveDelay;

  /// A session with no marks for this long is treated as over.
  static const sessionIdle = Duration(hours: 2);

  static const _indexFile = 'index.json';
  static String _bookFile(String id) => 'book_$id.json';

  final Map<String, _BookData> _books = {};
  LocalIdentity _me = LocalIdentity(id: '');
  String? _activeBookId;
  bool _ready = false;
  int _version = 0;

  // pending writes
  final Set<String> _dirtyFiles = {};
  Timer? _saveTimer;
  Future<void>? _saving;

  bool get ready => _ready;

  /// Bumps on every change; a cheap memo key for derived data.
  int get version => _version;
  int now() => _clock();

  /// Called after every local edit (the sync engine listens to schedule a
  /// push for synced books).
  void Function(String bookId)? onLocalEdit;

  // ── load / save ────────────────────────────────────────────────────────

  Future<void> load() async {
    Map<String, dynamic>? index;
    final raw = await _persist.read(_indexFile);
    if (raw != null) {
      try {
        index = (jsonDecode(raw) as Map).cast<String, dynamic>();
      } catch (_) {
        await _persist.quarantine(_indexFile);
      }
    }
    if (index != null) {
      final me = index['me'];
      if (me is Map) _me = LocalIdentity.fromJson(me.cast<String, dynamic>());
      _activeBookId = index['active'] as String?;
      _archived = LwwMap.fromJson(index['archived']);
      for (final b in (index['books'] as List? ?? const [])) {
        final book = MarkBook.fromJson((b as Map).cast<String, dynamic>());
        final data = _BookData(book);
        final braw = await _persist.read(_bookFile(book.id));
        if (braw != null) {
          try {
            data.readJson((jsonDecode(braw) as Map).cast<String, dynamic>());
          } catch (_) {
            await _persist.quarantine(_bookFile(book.id));
          }
        }
        _books[book.id] = data;
      }
    }
    if (_me.id.isEmpty) {
      _me = LocalIdentity(id: _newId());
      _dirtyFiles.add(_indexFile);
      _scheduleSave();
    }
    _ready = true;
    _version++;
    notifyListeners();
  }

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(saveDelay, () => unawaited(flush()));
  }

  /// Write any pending changes now (app paused, tests).
  Future<void> flush() async {
    _saveTimer?.cancel();
    _saveTimer = null;
    while (_saving != null) {
      await _saving;
    }
    if (_dirtyFiles.isEmpty) return;
    final files = _dirtyFiles.toList();
    _dirtyFiles.clear();
    final done = Completer<void>();
    _saving = done.future;
    try {
      for (final f in files) {
        if (f == _indexFile) {
          await _persist.write(_indexFile, jsonEncode(_indexJson()));
        } else {
          final id = f.substring(5, f.length - 5); // book_<id>.json
          final data = _books[id];
          if (data == null) {
            await _persist.delete(f);
          } else {
            await _persist.write(f, jsonEncode(data.toJson()));
          }
        }
      }
    } finally {
      _saving = null;
      done.complete();
    }
  }

  Map<String, dynamic> _indexJson() => {
        'v': 1,
        'wordScheme': wordScheme,
        'me': _me.toJson(),
        if (_activeBookId != null) 'active': _activeBookId,
        if (!_archived.isEmpty) 'archived': _archived.toJson(),
        'books': [for (final d in _books.values) d.book.toJson()],
      };

  /// How many words āyah g has (the muṣḥaf's text; -1 until it's loaded):
  /// what a mark over several words is laid on.
  static int Function(int globalAyah) ayahWords = (_) => -1;

  /// The text has loaded: marks over several words, laid on all of them.
  void respan() {
    var any = false;
    for (final d in _books.values) {
      if (!d.spansWhole || d._byWord == null) {
        d.invalidate();
        any = true;
      }
    }
    if (any) {
      _version++;
      notifyListeners();
    }
  }

  void _changed(String? bookId, {bool index = false, bool local = true}) {
    _version++;
    if (bookId != null) {
      _books[bookId]?.invalidate();
      _dirtyFiles.add(_bookFile(bookId));
    }
    if (index) _dirtyFiles.add(_indexFile);
    _scheduleSave();
    notifyListeners();
    if (local && bookId != null) onLocalEdit?.call(bookId);
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    super.dispose();
  }

  /// Another profile's marks: what's pending here is written first, then
  /// the store empties and loads [persistence] (`ready` is false between).
  Future<void> reopen(MarksPersistence persistence) async {
    await flush();
    _books.clear();
    _archived = LwwMap();
    _me = LocalIdentity(id: '');
    _activeBookId = null;
    _ready = false;
    _version++;
    notifyListeners();
    _persist = persistence;
    await load();
  }

  /// This store's files gone (its profile deleted), and the store empty.
  Future<void> wipe() async {
    _saveTimer?.cancel();
    _dirtyFiles.clear();
    await _persist.wipe();
    _books.clear();
    _activeBookId = null;
    _version++;
    notifyListeners();
  }

  // ── identity ───────────────────────────────────────────────────────────

  LocalIdentity get me => _me;

  /// The author id stamped on new records.
  String get authorId => _me.accountId ?? _me.id;

  void renameMe(String name) {
    _me.displayName = name.trim();
    _changed(null, index: true, local: false);
  }

  /// Signed in (or out). On first sign-in with a different account id, every
  /// record this device authored is re-stamped with the account id.
  void setAccount({String? accountId, String? username}) {
    final old = authorId;
    _me.accountId = accountId;
    _me.username = username;
    final neu = authorId;
    if (old != neu && accountId != null) {
      for (final d in _books.values) {
        var touched = false;
        for (final m in d.marks.values.toList()) {
          if (m.authorId == old) {
            d.marks[m.id] = Mark.fromJson({...m.toJson(), 'author': neu})
              ..dirty = true;
            touched = true;
          }
        }
        for (final f in d.fixes.values.toList()) {
          if (f.fixedBy == old) {
            d.fixes[f.id] = MarkFix.fromJson({...f.toJson(), 'by': neu})
              ..dirty = true;
            touched = true;
          }
        }
        for (final l in d.links.values.toList()) {
          if (l.authorId == old) {
            d.links[l.id] = MarkLink.fromJson({...l.toJson(), 'author': neu})
              ..dirty = true;
            touched = true;
          }
        }
        for (final r in d.reps.values.toList()) {
          if (r.authorId == old) {
            d.reps[r.id] = MarkRep.fromJson({...r.toJson(), 'author': neu})
              ..dirty = true;
            touched = true;
          }
        }
        for (final s in d.sessions.values.toList()) {
          if (s.createdBy == old) {
            d.sessions[s.id] =
                RecitationSession.fromJson({...s.toJson(), 'by': neu})
                  ..dirty = true;
            touched = true;
          }
        }
        if (touched) {
          d.invalidate();
          _dirtyFiles.add(_bookFile(d.book.id));
        }
      }
    }
    _changed(null, index: true, local: false);
  }

  // ── books ──────────────────────────────────────────────────────────────

  List<MarkBook> get books => [
        for (final d in _books.values)
          if (!d.book.deleted) d.book
      ]..sort((a, b) => a.createdAt.compareTo(b.createdAt));

  MarkBook? book(String id) {
    final b = _books[id]?.book;
    return b == null || b.deleted ? null : b;
  }

  String? get activeBookId {
    final id = _activeBookId;
    if (id != null && book(id) != null && !isArchived(id)) return id;
    final all = openBooks;
    return all.isEmpty ? null : all.first.id;
  }

  MarkBook? get activeBook {
    final id = activeBookId;
    return id == null ? null : book(id);
  }

  /// The active book, creating a first one ([defaultName]) if there is none —
  /// no setup screen before the first mark.
  MarkBook ensureActiveBook(String defaultName) =>
      activeBook ?? createBook(defaultName, auto: true);

  MarkBook createBook(String name, {bool activate = true, bool auto = false}) {
    final t = now();
    final b = MarkBook(
        id: _newId(), name: name.trim(), createdAt: t, clientUpdated: t, auto: auto);
    _books[b.id] = _BookData(b);
    if (activate) _activeBookId = b.id;
    _changed(b.id, index: true);
    return b;
  }

  void renameBook(String id, String name) {
    final b = book(id);
    if (b == null) return;
    b.name = name.trim();
    b.auto = false;
    b.touch(now());
    _changed(id, index: true);
  }

  /// [script] as the muṣḥaf book [id] is read in (its owner's: a shared
  /// book's is theirs to set).
  void setBookMushaf(String id, String script) {
    final b = book(id);
    if (b == null || b.mushaf == script || b.myRole != BookRole.owner) return;
    b.mushaf = script;
    b.touch(now());
    _changed(id, index: true);
  }

  void setActiveBook(String id) {
    if (book(id) == null || _activeBookId == id) return;
    _activeBookId = id;
    _changed(null, index: true, local: false);
  }

  // Books put away: hidden from marking, nothing in them lost. Kept apart
  // from the book: a shared book is put away for oneself only.
  LwwMap _archived = LwwMap();

  bool isArchived(String id) => _archived.items[id]?.$1 == true;

  /// The books not put away.
  List<MarkBook> get openBooks => [
        for (final b in books)
          if (!isArchived(b.id)) b
      ];

  void setArchived(String id, bool on) {
    if (isArchived(id) == on) return;
    _archived.items[id] = (on ? true : null, now());
    _changed(null, index: true, local: false);
    onStateEdit?.call();
  }

  LwwMap get archivedState => LwwMap({..._archived.items});

  void mergeArchived(LwwMap o) {
    if (_archived.merge(o).isNotEmpty) _changed(null, index: true, local: false);
  }

  /// Called when something of the account's own (not in a book) changes.
  void Function()? onStateEdit;

  /// Nothing in it: no marks, no sessions.
  bool isBookEmpty(String id) {
    final d = _books[id];
    if (d == null) return true;
    return d.marks.values.every((m) => m.deleted) &&
        d.sessions.values.every((s) => s.deleted);
  }

  int markCount(String id) =>
      _books[id]?.marks.values.where((m) => !m.deleted).length ?? 0;

  /// Books with something in them.
  List<MarkBook> get filledBooks => [
        for (final b in books)
          if (!isBookEmpty(b.id)) b
      ];

  int _lastEdit(_BookData d) => d.marks.values
      .fold(d.book.createdAt, (t, m) => m.createdAt > t ? m.createdAt : t);

  /// The book the app made for a first mark, still empty, when the account
  /// has others: gone, the one last marked in is open instead.
  void dropEmptyAutoBook() {
    final b = activeBook;
    if (b == null || !b.auto || b.synced || !isBookEmpty(b.id)) return;
    final others = [
      for (final o in openBooks)
        if (o.id != b.id) o
    ];
    if (others.isEmpty) return;
    _books.remove(b.id);
    _dirtyFiles.add(_bookFile(b.id));
    others.sort((x, y) => _lastEdit(_books[y.id]!).compareTo(_lastEdit(_books[x.id]!)));
    _activeBookId = others.first.id;
    _changed(null, index: true, local: false);
  }

  /// Opened on an empty book while another has marks: that one instead.
  void openFilledBook() {
    final id = activeBookId;
    if (id == null || !isBookEmpty(id)) return;
    final full = [
      for (final b in openBooks)
        if (!isBookEmpty(b.id)) b
    ]..sort((x, y) => _lastEdit(_books[y.id]!).compareTo(_lastEdit(_books[x.id]!)));
    if (full.isNotEmpty) setActiveBook(full.first.id);
  }

  /// How many records (books among them) the server doesn't have as they are
  /// here — one it refused counts too.
  int get unsyncedCount {
    var n = 0;
    for (final d in _books.values) {
      if (d.book.auto && !d.book.synced && isBookEmpty(d.book.id)) continue;
      if (d.book.myRole == BookRole.owner && (d.book.dirty || !d.book.synced)) n++;
      for (final kind in MarkKinds.all) {
        for (final id in d.recordMap(kind).keys) {
          final r = d.find(kind, id)!;
          if (r.dirty || (r.serverUpdated == null && !r.deleted)) n++;
        }
      }
    }
    return n;
  }

  /// Deletes a book and everything in it. A synced book leaves a tombstone so
  /// the sync engine can remove it on the server too.
  void deleteBook(String id) {
    final d = _books[id];
    if (d == null) return;
    if (d.book.synced) {
      d.book
        ..deleted = true
        ..touch(now());
      d.sessions.clear();
      d.marks.clear();
      d.fixes.clear();
      d.comments.clear();
      d.links.clear();
      d.reps.clear();
      d.cursors.clear();
    } else {
      _books.remove(id);
    }
    if (_activeBookId == id) _activeBookId = null;
    _changed(id, index: true);
  }

  /// Drops a book from this device only (e.g. after leaving a shared book).
  void forgetBook(String id) {
    if (_books.remove(id) == null) return;
    if (_activeBookId == id) _activeBookId = null;
    _changed(id, index: true, local: false);
  }

  // ── sessions ───────────────────────────────────────────────────────────

  List<RecitationSession> sessionsOf(String bookId) => [
        for (final s in _books[bookId]?.sessions.values ?? const <RecitationSession>[])
          if (!s.deleted) s
      ]..sort((a, b) => b.startedAt.compareTo(a.startedAt));

  RecitationSession? session(String bookId, String id) {
    final s = _books[bookId]?.sessions[id];
    return s == null || s.deleted ? null : s;
  }

  int _lastActivity(_BookData d, RecitationSession s) {
    var last = s.startedAt;
    for (final m in d.marks.values) {
      if (m.sessionId == s.id && m.createdAt > last) last = m.createdAt;
    }
    for (final f in d.fixes.values) {
      if (f.sessionId == s.id && f.fixedAt > last) last = f.fixedAt;
    }
    return last;
  }

  /// This device's open session in [bookId], if any. Sessions idle for over
  /// [sessionIdle] are closed here (at their last activity).
  RecitationSession? openSession(String bookId) {
    final d = _books[bookId];
    if (d == null) return null;
    RecitationSession? open;
    for (final s in d.sessions.values) {
      if (s.deleted || !s.isOpen || s.createdBy != authorId) continue;
      final last = _lastActivity(d, s);
      if (now() - last > sessionIdle.inMilliseconds) {
        s.endedAt = last;
        s.touch(now());
        d.invalidate();
        _dirtyFiles.add(_bookFile(bookId));
        _scheduleSave();
        continue;
      }
      if (open == null || s.startedAt > open.startedAt) open = s;
    }
    return open;
  }

  RecitationSession startSession({
    required String bookId,
    String listenerName = '',
    SessionKind kind = SessionKind.none,
    required String script,
  }) {
    final d = _books[bookId]!;
    final t = now();
    for (final s in d.sessions.values) {
      if (!s.deleted && s.isOpen && s.createdBy == authorId) {
        s.endedAt = t;
        s.touch(t);
      }
    }
    final s = RecitationSession(
      id: _newId(),
      bookId: bookId,
      createdBy: authorId,
      startedAt: t,
      listenerName: listenerName.trim(),
      kind: kind,
      script: script,
      clientUpdated: t,
    );
    d.sessions[s.id] = s;
    _changed(bookId);
    return s;
  }

  void endSession(String bookId, String id,
      {int? fromGlobalAyah, int? toGlobalAyah, String? note}) {
    final s = session(bookId, id);
    if (s == null) return;
    s.endedAt ??= now();
    if (fromGlobalAyah != null) s.fromGlobalAyah = fromGlobalAyah;
    if (toGlobalAyah != null) s.toGlobalAyah = toGlobalAyah;
    if (note != null) s.note = note.trim();
    s.touch(now());
    _changed(bookId);
  }

  void updateSession(String bookId, String id,
      {String? listenerName, SessionKind? kind, String? note}) {
    final s = session(bookId, id);
    if (s == null) return;
    if (listenerName != null) s.listenerName = listenerName.trim();
    if (kind != null) s.kind = kind;
    if (note != null) s.note = note.trim();
    s.touch(now());
    _changed(bookId);
  }

  void deleteSession(String bookId, String id) {
    final d = _books[bookId];
    final s = d?.sessions[id];
    if (d == null || s == null) return;
    _drop(d, MarkKinds.session, s);
    _changed(bookId);
  }

  // ── reading marks ──────────────────────────────────────────────────────

  /// (Breath marks aren't marks: see [breathAt].)
  Iterable<Mark> marksOf(String bookId) =>
      (_books[bookId]?.marks.values ?? const <Mark>[])
          .where((m) => !m.deleted && !m.type.isBreath && !m.type.isFluency);
  Iterable<MarkFix> fixesOf(String bookId) =>
      (_books[bookId]?.fixes.values ?? const <MarkFix>[]).where((f) => !f.deleted);
  Iterable<MarkComment> commentsOf(String bookId) =>
      (_books[bookId]?.comments.values ?? const <MarkComment>[])
          .where((c) => !c.deleted);

  /// Marks on one word (oldest first).
  List<Mark> marksAt(String bookId, WordRef ref) {
    final all = _books[bookId]?.byWord[ref.key] ?? const <Mark>[];
    return all.any((m) => m.type.isBreath)
        ? [for (final m in all) if (!m.type.isBreath) m]
        : all;
  }

  /// [bookId]'s fluency marks, oldest first: the same list until they change.
  List<Mark> fluencyOf(String bookId) => _books[bookId]?.fluency ?? const [];

  /// Adds one: what it's of goes in [detail].
  void addFluency(String bookId, WordRef ref, MarkType type, String detail, int createdAt) {
    final t = now();
    final m = Mark(
      id: _newId(),
      bookId: bookId,
      ref: ref,
      type: type,
      comment: detail,
      authorId: authorId,
      authorName: _me.displayName,
      createdAt: createdAt,
      clientUpdated: t,
    );
    _data(bookId).marks[m.id] = m;
    _changed(bookId);
  }

  /// The breath marks on one word (oldest first).
  List<Mark> breathAt(String bookId, WordRef ref) => [
        for (final m in _books[bookId]?.byWord[ref.key] ?? const <Mark>[])
          if (m.type.isBreath) m
      ];

  /// A tap of the breath tool on [ref]: takes off a sign that's there, or puts
  /// [next] there. Returns the edit and what came off (null: [next] went on).
  (MarkOp, MarkType?) breathTap(String bookId, WordRef ref, MarkType next) {
    final there = breathAt(bookId, ref);
    if (there.isNotEmpty) {
      final last = there.last;
      return (deleteMark(last), last.type);
    }
    return (addMark(bookId, ref, next), null);
  }

  MarkFix? fixOf(Mark m) => _books[m.bookId]?.fixByMark[m.id];
  bool isFixed(Mark m) => fixOf(m) != null;

  List<MarkComment> commentsOn(Mark m) => [
        for (final c in _books[m.bookId]?.comments.values ?? const <MarkComment>[])
          if (!c.deleted && c.markId == m.id) c
      ]..sort((a, b) => a.createdAt.compareTo(b.createdAt));

  bool hasMarks(String bookId) => marksOf(bookId).isNotEmpty;

  /// The passages mutashābih mark [m] is linked to, oldest first.
  List<MarkLink> linksOf(Mark m) =>
      _books[m.bookId]?.linksByMark[m.id] ?? const [];

  /// The open mutashābih marks in [bookId], oldest first.
  List<Mark> mutashabihatOf(String bookId) => [
        for (final m in marksOf(bookId))
          if (m.type == MarkType.mutashabih) m
      ]..sort((a, b) => a.createdAt.compareTo(b.createdAt));

  /// How each marked word in [bookId] should be drawn, by [WordRef.key].
  Map<int, MarkVisual> visuals(String bookId,
      {bool showFixed = true, bool showMarks = true, bool showBreath = true}) {
    final d = _books[bookId];
    if (d == null) return const {};
    final cacheKey = (showFixed, showMarks, showBreath);
    final cached = d._visuals[cacheKey];
    if (cached != null) return cached;
    final fixed = d.fixByMark;
    final out = <int, MarkVisual>{};
    d.byWord.forEach((key, list) {
      MarkType? open;
      var anyFixed = false, comment = false, stop = false, start = false;
      var count = 0;
      for (final m in list) {
        if (m.type.isBreath) {
          if (showBreath) {
            stop = stop || m.type == MarkType.breathStop;
            start = start || m.type == MarkType.breathStart;
          }
          continue;
        }
        if (!showMarks) continue;
        count++;
        if (m.comment.isNotEmpty || m.type == MarkType.note) comment = true;
        if (fixed.containsKey(m.id)) {
          anyFixed = true;
        } else if (open == null ||
            MarkVisual.priority.indexOf(m.type) <
                MarkVisual.priority.indexOf(open)) {
          open = m.type;
        }
      }
      if (open == null && !(anyFixed && showFixed) && !stop && !start) return;
      out[key] = MarkVisual(
          open: open,
          fixed: anyFixed && showFixed,
          hasComment: comment,
          count: count,
          stop: stop,
          start: start);
    });
    // The passages an open mutashābih is confused with show as mutashābih
    // too, so the likeness is seen from either side.
    if (showMarks) {
      d.linksByMark.forEach((markId, links) {
        final m = d.marks[markId];
        if (m == null || m.deleted || fixed.containsKey(markId)) return;
        for (final l in links) {
          out.putIfAbsent(
              l.ref.key, () => const MarkVisual(open: MarkType.mutashabih));
        }
      });
    }
    d._visuals[cacheKey] = out;
    return out;
  }

  // ── editing ────────────────────────────────────────────────────────────

  _BookData _data(String bookId) {
    final d = _books[bookId];
    if (d == null || d.book.deleted) {
      throw StateError('no such mark book: $bookId');
    }
    return d;
  }

  /// Delete: a record the server has seen becomes a tombstone (so the
  /// deletion syncs); one that never left this device is simply dropped.
  void _drop(_BookData d, String kind, SyncRecord r) {
    if (r.serverUpdated == null && !d.book.synced) {
      d.remove(kind, r.id);
    } else {
      r.deleted = true;
      r.touch(now());
    }
  }

  (String, String, Map<String, dynamic>?) _snap(
          _BookData d, String kind, String id) =>
      (kind, id, d.find(kind, id)?.toJson());

  /// Adds a mark of [type] on [ref] — or, if this same pen already marked
  /// this word in this session, takes that mark off again.
  MarkOp toggle(String bookId, WordRef ref, MarkType type,
      {String? sessionId}) {
    final d = _data(bookId);
    for (final m in d.byWord[ref.key] ?? const <Mark>[]) {
      if (m.type == type &&
          m.sessionId == sessionId &&
          m.authorId == authorId &&
          !d.fixByMark.containsKey(m.id)) {
        final op = MarkOp(bookId, [_snap(d, MarkKinds.mark, m.id)]);
        _drop(d, MarkKinds.mark, m);
        _changed(bookId);
        return op;
      }
    }
    return addMark(bookId, ref, type, sessionId: sessionId);
  }

  /// Marking mode's tap: steps this session's own open mark on [ref] through
  /// [MarkType.pens] — none → mistake → tajwīd → hesitation → doubt → none.
  /// Returns the edit (for undo) and the type the word now carries from this
  /// session (null: cleared).
  (MarkOp, MarkType?) cycle(String bookId, WordRef ref, {String? sessionId}) {
    final d = _data(bookId);
    Mark? mine;
    for (final m in d.byWord[ref.key] ?? const <Mark>[]) {
      if (m.sessionId == sessionId &&
          m.authorId == authorId &&
          MarkType.pens.contains(m.type) &&
          !d.fixByMark.containsKey(m.id)) {
        mine = m; // the newest wins (oldest first)
      }
    }
    if (mine == null) {
      return (
        addMark(bookId, ref, MarkType.pens.first, sessionId: sessionId),
        MarkType.pens.first,
      );
    }
    final i = MarkType.pens.indexOf(mine.type);
    if (i == MarkType.pens.length - 1) {
      final op = MarkOp(bookId, [_snap(d, MarkKinds.mark, mine.id)]);
      _drop(d, MarkKinds.mark, mine);
      _changed(bookId);
      return (op, null);
    }
    final next = MarkType.pens[i + 1];
    return (setType(mine, next), next);
  }

  /// A pen's tap: [pen] on a word without this session's mark; taken off if
  /// it's already this pen's; another pen's mark changes to it. Returns the
  /// edit and the type the word now carries (null: cleared).
  (MarkOp, MarkType?) applyPen(String bookId, WordRef ref, MarkType pen,
      {String? sessionId, String comment = ''}) {
    final d = _data(bookId);
    final mine = ownMarkAt(bookId, ref, sessionId: sessionId);
    if (mine == null) {
      return (addMark(bookId, ref, pen, sessionId: sessionId, comment: comment), pen);
    }
    if (mine.type == pen) {
      final op = MarkOp(bookId, [_snap(d, MarkKinds.mark, mine.id)]);
      _drop(d, MarkKinds.mark, mine);
      _changed(bookId);
      return (op, null);
    }
    return (
      _editMark(mine, (m) {
        m.type = pen;
        if (comment.trim().isNotEmpty) m.comment = comment.trim();
      }),
      pen,
    );
  }

  /// This session's own open mark on [ref] that a pen can change, if any.
  Mark? ownMarkAt(String bookId, WordRef ref, {String? sessionId}) {
    final d = _data(bookId);
    Mark? mine;
    for (final m in d.byWord[ref.key] ?? const <Mark>[]) {
      if (m.sessionId == sessionId &&
          m.authorId == authorId &&
          (MarkType.pens.contains(m.type) || m.type == MarkType.note) &&
          !d.fixByMark.containsKey(m.id)) {
        mine = m; // the newest wins (oldest first)
      }
    }
    return mine;
  }

  MarkOp addMark(String bookId, WordRef ref, MarkType type,
      {String? sessionId, String comment = '', WordRef? to, List<WordRef> also = const []}) {
    final d = _data(bookId);
    final t = now();
    final m = Mark(
      id: _newId(),
      bookId: bookId,
      sessionId: sessionId,
      ref: ref,
      to: to == null || to.key == ref.key ? null : to,
      also: pairOf(ref, to, also),
      type: type,
      comment: comment.trim(),
      authorId: authorId,
      authorName: _me.displayName,
      createdAt: t,
      clientUpdated: t,
    );
    d.marks[m.id] = m;
    _changed(bookId);
    return MarkOp(bookId, [(MarkKinds.mark, m.id, null)]);
  }

  /// Marks every open (unfixed) mark on [ref] as fixed. Null if none.
  MarkOp? fix(String bookId, WordRef ref, {String? sessionId}) {
    final d = _data(bookId);
    final changes = <(String, String, Map<String, dynamic>?)>[];
    final t = now();
    for (final m in d.byWord[ref.key] ?? const <Mark>[]) {
      if (!m.type.fixable || d.fixByMark.containsKey(m.id)) continue;
      final f = MarkFix(
        id: _newId(),
        markId: m.id,
        bookId: bookId,
        sessionId: sessionId,
        fixedBy: authorId,
        fixedByName: _me.displayName,
        fixedAt: t,
        clientUpdated: t,
      );
      d.fixes[f.id] = f;
      changes.add((MarkKinds.fix, f.id, null));
    }
    if (changes.isEmpty) return null;
    _changed(bookId);
    return MarkOp(bookId, changes);
  }

  /// Fix (or un-fix) one mark.
  MarkOp? setFixed(Mark m, bool fixed, {String? sessionId}) {
    final d = _data(m.bookId);
    if (fixed) {
      if (!m.type.fixable || d.fixByMark.containsKey(m.id)) return null;
      final t = now();
      final f = MarkFix(
        id: _newId(),
        markId: m.id,
        bookId: m.bookId,
        sessionId: sessionId,
        fixedBy: authorId,
        fixedByName: _me.displayName,
        fixedAt: t,
        clientUpdated: t,
      );
      d.fixes[f.id] = f;
      _changed(m.bookId);
      return MarkOp(m.bookId, [(MarkKinds.fix, f.id, null)]);
    }
    final changes = <(String, String, Map<String, dynamic>?)>[];
    for (final f in d.fixes.values.toList()) {
      if (f.markId != m.id || f.deleted) continue;
      changes.add(_snap(d, MarkKinds.fix, f.id));
      _drop(d, MarkKinds.fix, f);
    }
    if (changes.isEmpty) return null;
    _changed(m.bookId);
    return MarkOp(m.bookId, changes);
  }

  MarkOp setComment(Mark m, String text) => _editMark(m, (m) {
        m.comment = text.trim();
      });

  MarkOp setType(Mark m, MarkType type) => _editMark(m, (m) => m.type = type);

  /// [m] stretched to cover every word from its first to [end] (or from
  /// [end] to its last, if [end] comes before it): one mark over them all.
  /// [end] on its own word: back to one word.
  MarkOp setSpanEnd(Mark m, WordRef end) => _editMark(m, (m) {
        final first = m.ref, last = m.to ?? m.ref;
        bool before(WordRef a, WordRef b) =>
            a.globalAyah < b.globalAyah || (a.globalAyah == b.globalAyah && a.word0 < b.word0);
        if (before(end, first)) {
          m.ref = end;
          m.to = last;
        } else {
          m.to = end.key == first.key ? null : end;
        }
      });

  /// [m]'s paired words made [words] (none: one word, or its run, again).
  /// With no run, its first word in reading order is its [Mark.ref].
  MarkOp setPair(Mark m, List<WordRef> words) => _editMark(m, (m) {
        final first = m.to == null
            ? ([m.ref, ...words.where((w) => !w.isWholeAyah)]..sort()).first
            : m.ref;
        m.also = pairOf(first, m.to, [m.ref, ...words]);
        m.ref = first;
      });

  /// The words of [words] that pair with a mark on [ref] (to [to]): none of
  /// its own, none twice, in order, at most [Mark.maxPair] with its own.
  static List<WordRef> pairOf(WordRef ref, WordRef? to, Iterable<WordRef> words) {
    bool inRun(WordRef w) =>
        w.key == ref.key ||
        (to != null && w.key > ref.key && w.key <= to.key);
    final seen = <int>{};
    final out = [
      for (final w in words)
        if (!w.isWholeAyah && !inRun(w) && seen.add(w.key)) w
    ]..sort();
    return out.length < Mark.maxPair ? out : out.sublist(0, Mark.maxPair - 1);
  }

  MarkOp _editMark(Mark m, void Function(Mark) edit) {
    final d = _data(m.bookId);
    final op = MarkOp(m.bookId, [_snap(d, MarkKinds.mark, m.id)]);
    final live = d.marks[m.id];
    if (live == null) return const MarkOp('', []);
    edit(live);
    live.touch(now());
    _changed(m.bookId);
    return op;
  }

  MarkOp deleteMark(Mark m) {
    final d = _data(m.bookId);
    final live = d.marks[m.id];
    if (live == null) return const MarkOp('', []);
    final changes = [_snap(d, MarkKinds.mark, m.id)];
    for (final f in d.fixes.values.toList()) {
      if (f.markId == m.id && !f.deleted) {
        changes.add(_snap(d, MarkKinds.fix, f.id));
        _drop(d, MarkKinds.fix, f);
      }
    }
    for (final l in d.links.values.toList()) {
      if (l.markId == m.id && !l.deleted) {
        changes.add(_snap(d, MarkKinds.link, l.id));
        _drop(d, MarkKinds.link, l);
      }
    }
    for (final r in d.reps.values.toList()) {
      if (r.markId == m.id && !r.deleted) {
        changes.add(_snap(d, MarkKinds.rep, r.id));
        _drop(d, MarkKinds.rep, r);
      }
    }
    _drop(d, MarkKinds.mark, live);
    _changed(m.bookId);
    return MarkOp(m.bookId, changes);
  }

  /// Links mutashābih mark [m] to [ref] (a passage it's confused with) —
  /// or, if it's linked there already, takes the link off.
  MarkOp toggleLink(Mark m, WordRef ref) {
    final d = _data(m.bookId);
    for (final l in d.linksByMark[m.id] ?? const <MarkLink>[]) {
      if (l.ref == ref) {
        final op = MarkOp(m.bookId, [_snap(d, MarkKinds.link, l.id)]);
        _drop(d, MarkKinds.link, l);
        _changed(m.bookId);
        return op;
      }
    }
    final t = now();
    final l = MarkLink(
      id: _newId(),
      markId: m.id,
      bookId: m.bookId,
      ref: ref,
      authorId: authorId,
      createdAt: t,
      clientUpdated: t,
    );
    d.links[l.id] = l;
    _changed(m.bookId);
    return MarkOp(m.bookId, [(MarkKinds.link, l.id, null)]);
  }

  /// How many times [m] has been recited over: today, and in all (everyone's
  /// counts, from every device).
  ({int today, int total}) repsOf(Mark m) {
    final today = MarkRep.dayOf(now());
    var t = 0, all = 0;
    for (final r in _books[m.bookId]?.repsByMark[m.id] ?? const <MarkRep>[]) {
      all += r.count;
      if (r.day == today) t += r.count;
    }
    return (today: t, total: all);
  }

  /// One more repetition of [m] today ([by] -1: one fewer; never below 0) —
  /// on this person's row for today.
  void addRep(Mark m, {int by = 1}) {
    final d = _data(m.bookId);
    final day = MarkRep.dayOf(now());
    final mine = (d.repsByMark[m.id] ?? const <MarkRep>[])
        .where((r) => r.day == day && r.authorId == authorId)
        .firstOrNull;
    final t = now();
    if (mine == null) {
      if (by <= 0) return;
      final r = MarkRep(
        id: _newId(),
        markId: m.id,
        bookId: m.bookId,
        day: day,
        count: by,
        authorId: authorId,
        clientUpdated: t,
      );
      d.reps[r.id] = r;
    } else {
      final n = (mine.count + by).clamp(0, 1 << 30);
      if (n == mine.count) return;
      mine
        ..count = n
        ..touch(t);
    }
    _changed(m.bookId);
  }

  /// Today's count of [m] (this person's) back to 0.
  void resetRepsToday(Mark m) {
    final n = (_books[m.bookId]?.repsByMark[m.id] ?? const <MarkRep>[])
        .where((r) => r.day == MarkRep.dayOf(now()) && r.authorId == authorId)
        .fold(0, (a, r) => a + r.count);
    if (n > 0) addRep(m, by: -n);
  }

  void removeLink(MarkLink l) {
    final d = _data(l.bookId);
    final live = d.links[l.id];
    if (live == null) return;
    _drop(d, MarkKinds.link, live);
    _changed(l.bookId);
  }

  MarkComment addComment(Mark m, String text) {
    final d = _data(m.bookId);
    final t = now();
    final c = MarkComment(
      id: _newId(),
      markId: m.id,
      bookId: m.bookId,
      authorId: authorId,
      authorName: _me.displayName,
      text: text.trim(),
      createdAt: t,
      clientUpdated: t,
    );
    d.comments[c.id] = c;
    _changed(m.bookId);
    return c;
  }

  void deleteComment(MarkComment c) {
    final d = _data(c.bookId);
    _drop(d, MarkKinds.comment, c);
    _changed(c.bookId);
  }

  /// Reverts [op]: each touched record goes back to how it was (records the
  /// op created are removed again). Returns the edit that puts it back (redo).
  MarkOp undo(MarkOp op) {
    if (op.isEmpty) return op;
    final d = _books[op.bookId];
    if (d == null) return MarkOp(op.bookId, const []);
    final back = <(String, String, Map<String, dynamic>?)>[];
    for (final (kind, id, before) in op.changes.reversed) {
      final cur = d.find(kind, id);
      back.add((kind, id, cur?.toJson()));
      if (before == null) {
        if (cur != null) _drop(d, kind, cur);
      } else {
        d.put(kind, before);
        // Restoring is itself an edit that must win over the deletion.
        d.find(kind, id)!.touch(now());
      }
    }
    _changed(op.bookId);
    return MarkOp(op.bookId, back);
  }

  // ── merge / sync support ───────────────────────────────────────────────

  /// Merges records from the server or a backup. Last writer wins on
  /// `clientUpdated`; a local copy with unpushed edits that are newer is kept.
  /// Idempotent: merging the same set twice changes nothing.
  MergeResult merge(ChangeSet cs, {bool fromServer = false}) {
    final res = MergeResult();
    final touched = <String>{};
    var index = false;
    for (final b in cs.books) {
      final cur = _books[b.id];
      if (cur == null) {
        if (b.deleted) continue;
        b.dirty = !fromServer;
        _books[b.id] = _BookData(b);
        res.added++;
        index = true;
      } else if (_wins(cur.book, b)) {
        b.dirty = !fromServer;
        cur.book = b;
        res.updated++;
        index = true;
      } else {
        if (fromServer) cur.book.serverUpdated ??= b.serverUpdated;
        res.kept++;
      }
    }
    void mergeKind(String kind, Iterable<SyncRecord> incoming) {
      for (final r in incoming) {
        final d = _books[r.bookId];
        if (d == null || d.book.deleted) continue;
        final cur = d.find(kind, r.id);
        if (cur == null) {
          if (r.deleted && !fromServer) continue;
          r.dirty = !fromServer;
          d.put(kind, r.toJson());
          res.added++;
          touched.add(r.bookId);
        } else if (_wins(cur, r)) {
          r.dirty = !fromServer;
          d.put(kind, r.toJson());
          res.updated++;
          touched.add(r.bookId);
        } else {
          if (fromServer && cur.serverUpdated == null) {
            cur.serverUpdated = r.serverUpdated;
            touched.add(r.bookId);
          }
          res.kept++;
        }
      }
    }

    mergeKind(MarkKinds.session, cs.sessions);
    mergeKind(MarkKinds.mark, cs.marks);
    mergeKind(MarkKinds.fix, cs.fixes);
    mergeKind(MarkKinds.comment, cs.comments);
    mergeKind(MarkKinds.link, cs.links);
    mergeKind(MarkKinds.rep, cs.reps);
    if (touched.isEmpty && !index) return res;
    _version++;
    for (final id in touched) {
      _books[id]?.invalidate();
      _dirtyFiles.add(_bookFile(id));
    }
    if (index) _dirtyFiles.add(_indexFile);
    _scheduleSave();
    notifyListeners();
    return res;
  }

  static bool _wins(SyncRecord local, SyncRecord incoming) {
    if (local.dirty && local.clientUpdated >= incoming.clientUpdated) {
      return false;
    }
    if (incoming.clientUpdated != local.clientUpdated) {
      return incoming.clientUpdated > local.clientUpdated;
    }
    // Same timestamp: identical content is a no-op; otherwise take the
    // incoming copy only if the local one has nothing unpushed.
    if (jsonEncode(local.toJson()..removeWhere(_syncKey)) ==
        jsonEncode(incoming.toJson()..removeWhere(_syncKey))) {
      return local.deleted != incoming.deleted;
    }
    return !local.dirty;
  }

  static bool _syncKey(String k, Object? _) =>
      k == 'su' || k == 'dirty' || k == 'cu';

  /// Records in [bookId] with unpushed edits, by kind.
  Map<String, List<SyncRecord>> dirtyRecords(String bookId) {
    final d = _books[bookId];
    if (d == null) return const {};
    return {
      MarkKinds.session: [...d.sessions.values.where((r) => r.dirty)],
      MarkKinds.mark: [...d.marks.values.where((r) => r.dirty)],
      MarkKinds.fix: [...d.fixes.values.where((r) => r.dirty)],
      MarkKinds.comment: [...d.comments.values.where((r) => r.dirty)],
      MarkKinds.link: [...d.links.values.where((r) => r.dirty)],
      MarkKinds.rep: [...d.reps.values.where((r) => r.dirty)],
    };
  }

  /// The server accepted [r] (as of [serverUpdated]); clear its dirty flag
  /// unless it was edited again meanwhile.
  void markPushed(String kind, String bookId, String id, int clientUpdated,
      String? serverUpdated) {
    final d = _books[bookId];
    final r = kind == 'books' ? d?.book : d?.find(kind, id);
    if (r == null) return;
    if (r.clientUpdated == clientUpdated) r.dirty = false;
    r.serverUpdated = serverUpdated ?? r.serverUpdated;
    _dirtyFiles.add(kind == 'books' ? _indexFile : _bookFile(bookId));
    _scheduleSave();
  }

  /// Marks a local book as synced (owned by [ownerAccountId]).
  void setBookSynced(String bookId, {required String ownerAccountId}) {
    final b = book(bookId);
    if (b == null) return;
    b.synced = true;
    b.ownerAccountId = ownerAccountId;
    b.touch(now());
    final d = _books[bookId]!;
    for (final kind in MarkKinds.all) {
      for (final id in d.recordMap(kind).keys) {
        d.find(kind, id)!.dirty = true;
      }
    }
    _changed(bookId, index: true);
  }

  /// Synced books, including deleted ones still to be removed on the server.
  List<MarkBook> get syncedBooks => [
        for (final d in _books.values)
          if (d.book.synced) d.book
      ];

  /// A book as the server lists it: added if new; its role, owner and (unless
  /// renamed here since) name brought up to date.
  void upsertRemoteBook(MarkBook remote) {
    final cur = _books[remote.id];
    if (cur == null) {
      _books[remote.id] = _BookData(remote..dirty = false);
    } else {
      final b = cur.book;
      if (b.deleted) return; // our deletion is on its way
      final before = jsonEncode(b.toJson());
      b
        ..synced = true
        ..myRole = remote.myRole
        ..ownerAccountId = remote.ownerAccountId;
      if (!b.dirty || remote.clientUpdated > b.clientUpdated) {
        b
          ..name = remote.name
          ..mushaf = remote.mushaf
          ..clientUpdated = remote.clientUpdated
          ..dirty = false;
      }
      b.serverUpdated = remote.serverUpdated;
      // Every sync poll lists the books: only a real change may notify
      // (and rebuild every screen showing marks).
      if (jsonEncode(b.toJson()) == before) return;
    }
    _version++;
    _dirtyFiles.add(_indexFile);
    _scheduleSave();
    notifyListeners();
  }

  /// Back to a local-only book (account deleted / signed out of a server):
  /// its data stays, sync state is cleared.
  void unsyncBook(String bookId) {
    final d = _books[bookId];
    if (d == null) return;
    if (d.book.deleted) {
      forgetBook(bookId);
      return;
    }
    d.book
      ..synced = false
      ..ownerAccountId = null
      ..myRole = BookRole.owner
      ..serverUpdated = null;
    for (final kind in MarkKinds.all) {
      for (final id in d.recordMap(kind).keys) {
        d.find(kind, id)!
          ..serverUpdated = null
          ..dirty = true;
      }
    }
    d.cursors.clear();
    _changed(bookId, index: true, local: false);
  }

  String? cursor(String bookId, String kind) => _books[bookId]?.cursors[kind];
  void setCursor(String bookId, String kind, String cursor) {
    final d = _books[bookId];
    if (d == null) return;
    d.cursors[kind] = cursor;
    _dirtyFiles.add(_bookFile(bookId));
    _scheduleSave();
  }

  // ── backup / share ─────────────────────────────────────────────────────

  /// Everything (or one book) as JSON, for backups and sharing a book file.
  Map<String, dynamic> exportJson({String? bookId}) => {
        'v': 1,
        'wordScheme': wordScheme,
        'books': [
          for (final d in _books.values)
            if (!d.book.deleted && (bookId == null || d.book.id == bookId))
              {'book': d.book.toJson(), ...d.toJson()..remove('cursors')}
        ],
      };

  /// The books in an [exportJson] payload, checked: a [FormatException] if
  /// it isn't one this app can read.
  static List<Map<String, dynamic>> readBooks(Object? j) {
    if (j is! Map || j['books'] is! List || (j['wordScheme'] ?? wordScheme) != wordScheme) {
      throw const FormatException('not a mark book');
    }
    try {
      return [
        for (final raw in j['books'] as List)
          () {
            final b = (raw as Map).cast<String, dynamic>();
            MarkBook.fromJson((b['book'] as Map).cast<String, dynamic>());
            for (final r in (b['sessions'] as List? ?? const [])) {
              RecitationSession.fromJson((r as Map).cast());
            }
            for (final r in (b['marks'] as List? ?? const [])) {
              Mark.fromJson((r as Map).cast());
            }
            for (final r in (b['fixes'] as List? ?? const [])) {
              MarkFix.fromJson((r as Map).cast());
            }
            for (final r in (b['comments'] as List? ?? const [])) {
              MarkComment.fromJson((r as Map).cast());
            }
            for (final r in (b['links'] as List? ?? const [])) {
              MarkLink.fromJson((r as Map).cast());
            }
            for (final r in (b['reps'] as List? ?? const [])) {
              MarkRep.fromJson((r as Map).cast());
            }
            return b;
          }()
      ];
    } on FormatException {
      rethrow;
    } catch (_) {
      throw const FormatException('not a mark book');
    }
  }

  static const _recordLists = ['sessions', 'marks', 'fixes', 'comments', 'links'];

  /// One of [readBooks]' books as a new book of one's own, named [name]:
  /// every id new (the original may be on a server, or here), every record
  /// one's own (the server takes no one else's) — who made a mark is still
  /// written on it.
  MarkBook addCopy(Map<String, dynamic> raw, {String? name, bool activate = true}) {
    final ids = <String, String>{};
    // (With the repetitions, which [countOf] doesn't count as records.)
    final lists = <String, List<Map<String, dynamic>>>{
      for (final k in [..._recordLists, 'reps'])
        k: [
          for (final r in (raw[k] as List? ?? const []))
            if ((r as Map)['del'] != true) r.cast<String, dynamic>()
        ]
    };
    final from = (raw['book'] as Map).cast<String, dynamic>();
    ids[from['id'] as String] = _newId();
    for (final l in lists.values) {
      for (final r in l) {
        ids[r['id'] as String] = _newId();
      }
    }
    final t = now();
    final b = MarkBook(
        id: ids[from['id']]!,
        name: (name ?? from['name'] as String? ?? '').trim(),
        createdAt: (from['createdAt'] as num?)?.toInt() ?? t,
        clientUpdated: t);
    final d = _BookData(b);
    Map<String, dynamic> copy(String kind, Map<String, dynamic> r) {
      final c = {...r}
        ..remove('su')
        ..['dirty'] = true
        ..['id'] = ids[r['id']]
        ..['book'] = b.id;
      for (final k in const ['mark', 'session']) {
        final v = c[k];
        if (v is! String) continue;
        final to = ids[v];
        to == null && k == 'session' ? c.remove(k) : c[k] = to ?? v;
      }
      for (final k in const ['author', 'by']) {
        if (c.containsKey(k)) c[k] = authorId;
      }
      if (kind == 'sessions') c['end'] ??= c['start'];
      return c;
    }

    d.readJson({
      for (final e in lists.entries) e.key: [for (final r in e.value) copy(e.key, r)]
    });
    _books[b.id] = d;
    if (activate) _activeBookId = b.id;
    _changed(b.id, index: true);
    return b;
  }

  /// The marks of [raw] (one of [readBooks]' books) added to the book
  /// [bookId], each with its fix, replies and links — but not one it already
  /// has (the same words and kind). Every id new; [authorId] as their author.
  /// How many marks were added.
  int addInto(Map<String, dynamic> raw, String bookId) {
    final d = _books[bookId];
    if (d == null) return 0;
    String same(Mark m) =>
        '${m.ref.key}-${m.isSpan ? m.to!.key : null}-${encodeAlso(m.also)}-${m.type.code}';
    final have = {for (final m in d.marks.values) if (!m.deleted) same(m)};
    final ids = <String, String>{};
    final marks = <Map<String, dynamic>>[];
    for (final r in (raw['marks'] as List? ?? const [])) {
      final j = (r as Map).cast<String, dynamic>();
      if (j['del'] == true) continue;
      if (!have.add(same(Mark.fromJson(j)))) continue;
      ids[j['id'] as String] = _newId();
      marks.add(j);
    }
    if (marks.isEmpty) return 0;
    Map<String, dynamic> copy(Map<String, dynamic> r) {
      final c = {...r}
        ..remove('su')
        ..remove('session')
        ..['dirty'] = true
        ..['id'] = ids[r['id']] ?? _newId()
        ..['book'] = bookId;
      if (c['mark'] is String) c['mark'] = ids[c['mark']];
      for (final k in const ['author', 'by']) {
        if (c.containsKey(k)) c[k] = authorId;
      }
      return c;
    }

    List<Map<String, dynamic>> along(String k) => [
          for (final r in (raw[k] as List? ?? const []))
            if ((r as Map)['del'] != true && ids.containsKey(r['mark'])) copy(r.cast())
        ];
    d.readJson({
      'marks': [for (final m in marks) copy(m)],
      'fixes': along('fixes'),
      'comments': along('comments'),
      'links': along('links'),
      'reps': along('reps'),
    });
    d.invalidate();
    _changed(bookId, index: true);
    return marks.length;
  }

  /// Everything in [o] merged in (the same account's, from another place on
  /// this device). What the server has of it is still known to be there.
  Future<void> absorb(MarksStore o) async {
    for (final d in o._books.values) {
      final cur = _books[d.book.id];
      if (cur == null) {
        _books[d.book.id] = _BookData(MarkBook.fromJson(d.book.toJson()))
          ..readJson((jsonDecode(jsonEncode(d.toJson())) as Map).cast<String, dynamic>());
      } else {
        for (final kind in MarkKinds.all) {
          for (final e in d.recordMap(kind).entries) {
            final have = cur.find(kind, e.key), inc = d.find(kind, e.key)!;
            if (have == null || _wins(have, inc)) cur.put(kind, e.value);
          }
        }
        // Pulled again from the start: merging it twice changes nothing.
        cur.cursors.clear();
      }
      _dirtyFiles.add(_bookFile(d.book.id));
    }
    if (_me.accountId == null && o._me.accountId != null) _me = o._me;
    _activeBookId ??= o._activeBookId;
    _archived.merge(o._archived);
    _changed(null, index: true, local: false);
    for (final id in _books.keys) {
      _books[id]!.invalidate();
    }
    await flush();
  }

  /// How many live records a [readBooks] book holds.
  static int countOf(Map<String, dynamic> raw) => [
        for (final k in _recordLists)
          (raw[k] as List? ?? const []).where((r) => (r as Map)['del'] != true).length
      ].fold(0, (a, b) => a + b);

  /// Merges an [exportJson] payload (never replaces what's here).
  MergeResult importJson(Map<String, dynamic> j) {
    final books = <MarkBook>[];
    final sessions = <RecitationSession>[];
    final marks = <Mark>[];
    final fixes = <MarkFix>[];
    final comments = <MarkComment>[];
    final links = <MarkLink>[];
    final reps = <MarkRep>[];
    for (final raw in (j['books'] as List? ?? const [])) {
      final b = (raw as Map).cast<String, dynamic>();
      books.add(MarkBook.fromJson((b['book'] as Map).cast<String, dynamic>())
        ..synced = false);
      for (final r in (b['sessions'] as List? ?? const [])) {
        sessions.add(RecitationSession.fromJson((r as Map).cast()));
      }
      for (final r in (b['marks'] as List? ?? const [])) {
        marks.add(Mark.fromJson((r as Map).cast()));
      }
      for (final r in (b['fixes'] as List? ?? const [])) {
        fixes.add(MarkFix.fromJson((r as Map).cast()));
      }
      for (final r in (b['comments'] as List? ?? const [])) {
        comments.add(MarkComment.fromJson((r as Map).cast()));
      }
      for (final r in (b['links'] as List? ?? const [])) {
        links.add(MarkLink.fromJson((r as Map).cast()));
      }
      for (final r in (b['reps'] as List? ?? const [])) {
        reps.add(MarkRep.fromJson((r as Map).cast()));
      }
    }
    // A book we already have keeps its own sync state.
    for (final b in books) {
      final cur = _books[b.id]?.book;
      if (cur != null) {
        b
          ..synced = cur.synced
          ..ownerAccountId = cur.ownerAccountId
          ..myRole = cur.myRole;
      }
    }
    return merge(ChangeSet(
        books: books,
        sessions: sessions,
        marks: marks,
        fixes: fixes,
        comments: comments,
        links: links,
        reps: reps));
  }
}

/// Puts the [MarksStore] in the widget tree.
class MarksScope extends InheritedNotifier<MarksStore> {
  const MarksScope({super.key, required MarksStore store, required super.child})
      : super(notifier: store);

  /// Null where no store is provided (e.g. widget tests of other screens):
  /// marks UI then simply doesn't show.
  static MarksStore? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<MarksScope>()?.notifier;

  static MarksStore of(BuildContext context) => maybeOf(context)!;

  /// The store, without rebuilding on its every change (a screen that
  /// listens to it itself, and updates only what changed).
  static MarksStore? read(BuildContext context) =>
      context.getInheritedWidgetOfExactType<MarksScope>()?.notifier;
}

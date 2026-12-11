import '../marks/marks_model.dart';

/// The signed-in account.
class Account {
  final String id;
  final String username;
  final String displayName;
  final String? email;
  const Account(
      {required this.id,
      required this.username,
      this.displayName = '',
      this.email});
}

/// A member of a shared mark book (for the members list).
class BookMember {
  final String id;
  final String username;
  final String displayName;
  final BookRole role;

  /// When the book stops being shared with them; null: not until the owner
  /// removes them or they leave.
  final DateTime? until;
  const BookMember(
      {required this.id,
      required this.username,
      required this.displayName,
      required this.role,
      this.until});
}

/// How long a book stays shared with whoever joins by a code: so many
/// [days] from joining, until a set date, or (neither) until the owner
/// stops it.
class ShareLength {
  final int days;
  final DateTime? until;
  const ShareLength.forever()
      : days = 0,
        until = null;
  const ShareLength.days(this.days) : until = null;
  const ShareLength.until(DateTime this.until) : days = 0;
  bool get forever => days <= 0 && until == null;

  /// The end for one joining at [now]; null: none.
  DateTime? endFrom(DateTime now) =>
      until ?? (days > 0 ? now.add(Duration(days: days)) : null);

  /// A setting's value ('forever', or days) as a length.
  static ShareLength ofSetting(String v) {
    final d = int.tryParse(v) ?? 0;
    return d > 0 ? ShareLength.days(d) : const ShareLength.forever();
  }

  @override
  bool operator ==(Object other) =>
      other is ShareLength && other.days == days && other.until == until;
  @override
  int get hashCode => Object.hash(days, until);
}

class Invite {
  final String code;
  final BookRole role;

  /// Until when the code can be used (not how long the share lasts).
  final DateTime expires;

  /// How long the book stays shared with whoever joins by it.
  final ShareLength length;
  const Invite(this.code, this.role, this.expires,
      {this.length = const ShareLength.forever()});
}

class PushResult {
  /// (id, server `updated`) of each row the server stored.
  final List<(String, String)> accepted;

  /// Rows the server refused, with why.
  final List<(String, SyncError)> rejected;
  const PushResult(this.accepted, this.rejected);
}

enum SyncError {
  /// No connection / server unreachable — retry later.
  network,

  /// Not signed in, or the session expired.
  auth,

  /// The server has a newer copy of this row (pull it).
  stale,

  /// Not allowed (not a member, someone else's mark…).
  forbidden,

  /// Wrong username/password, bad invite code, invalid data.
  invalid,

  /// Username already taken.
  taken,
}

class SyncException implements Exception {
  final SyncError error;
  final String message;
  const SyncException(this.error, [this.message = '']);
  @override
  String toString() => 'SyncException($error, $message)';
}

/// One of a profile's own things, kept with its account (bookmarks, the
/// last page, progress…): [value] as the app wrote it, when ([clientUpdated],
/// the writer's clock), and the server's [updated] stamp.
class StateRow {
  final String key;
  final Map<String, dynamic> value;
  final int clientUpdated;
  final String updated;
  const StateRow(this.key, this.value, this.clientUpdated, this.updated);
}

/// What the sync engine needs from a server. The real one is
/// PocketBaseSyncBackend (self-hosted PocketBase); MemorySyncBackend
/// implements the same rules in memory for tests.
///
/// Rows travel as "wire" maps (see wire.dart) with snake_case fields; pulled
/// rows also carry the server's `updated` stamp.
abstract interface class SyncBackend {
  Account? get account;

  /// Restores a saved session (no network unless one exists).
  Future<Account?> restore();

  Future<Account> signUp(
      {required String id,
      required String username,
      required String password,
      String displayName = '',
      String? email});
  Future<Account> signIn(String username, String password);
  Future<void> signOut();
  Future<void> deleteAccount();
  Future<void> requestPasswordReset(String email);

  /// Books this account owns or is a member of (wire maps).
  Future<List<Map<String, dynamic>>> listBooks();
  Future<String> upsertBook(Map<String, dynamic> wire);
  Future<void> deleteBook(String id);

  Future<PushResult> push(String collection, List<Map<String, dynamic>> rows);

  /// Rows of [bookId] changed at or after [since] (a server `updated`
  /// stamp; null = everything), oldest first.
  Future<List<Map<String, dynamic>>> pull(
      String collection, String bookId, String? since);

  Future<Invite> createInvite(String bookId, BookRole role,
      {ShareLength length = const ShareLength.forever()});
  Future<String> acceptInvite(String code);
  Future<List<BookMember>> members(String bookId);
  Future<void> removeMember(String bookId, String userId);

  /// The owner sets when [userId]'s share ends (null: no end).
  Future<void> setMemberEnd(String bookId, String userId, DateTime? until);
  Future<void> leaveBook(String bookId);

  /// Live changes to [bookId] (collection, wire row). May never emit, in
  /// which case the engine's polling still catches up.
  Stream<(String, Map<String, dynamic>)> watch(String bookId);

  /// This account's own things changed at or after [since] (null: all),
  /// oldest first. Nobody else's: they're private.
  Future<List<StateRow>> pullState(String? since);

  /// Stores [key]'s [value], written at [clientUpdated]; the server's
  /// `updated` stamp. Throws [SyncError.stale] if the server has a newer
  /// one (pull it, merge, and write again).
  Future<String> putState(String key, Map<String, dynamic> value, int clientUpdated);
}

/// Before a server address is set: signed out, and every call says so.
class NoServerBackend implements SyncBackend {
  const NoServerBackend();
  static const _e = SyncException(SyncError.invalid, 'no server');
  @override
  Account? get account => null;
  @override
  Future<Account?> restore() async => null;
  @override
  Future<Account> signUp(
          {required String id,
          required String username,
          required String password,
          String displayName = '',
          String? email}) =>
      throw _e;
  @override
  Future<Account> signIn(String username, String password) => throw _e;
  @override
  Future<void> signOut() async {}
  @override
  Future<void> deleteAccount() => throw _e;
  @override
  Future<void> requestPasswordReset(String email) => throw _e;
  @override
  Future<List<Map<String, dynamic>>> listBooks() => throw _e;
  @override
  Future<String> upsertBook(Map<String, dynamic> wire) => throw _e;
  @override
  Future<void> deleteBook(String id) => throw _e;
  @override
  Future<PushResult> push(String collection, List<Map<String, dynamic>> rows) =>
      throw _e;
  @override
  Future<List<Map<String, dynamic>>> pull(
          String collection, String bookId, String? since) =>
      throw _e;
  @override
  Future<Invite> createInvite(String bookId, BookRole role,
          {ShareLength length = const ShareLength.forever()}) =>
      throw _e;
  @override
  Future<String> acceptInvite(String code) => throw _e;
  @override
  Future<List<BookMember>> members(String bookId) => throw _e;
  @override
  Future<void> removeMember(String bookId, String userId) => throw _e;
  @override
  Future<void> setMemberEnd(String bookId, String userId, DateTime? until) => throw _e;
  @override
  Future<void> leaveBook(String bookId) => throw _e;
  @override
  Stream<(String, Map<String, dynamic>)> watch(String bookId) =>
      const Stream.empty();
  @override
  Future<List<StateRow>> pullState(String? since) => throw _e;
  @override
  Future<String> putState(String key, Map<String, dynamic> value, int clientUpdated) =>
      throw _e;
}

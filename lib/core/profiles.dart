import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fluency/fluency_store.dart';
import 'marks/marks_persistence.dart';
import 'marks/marks_store.dart';
import 'settings.dart';

/// A space on this device: the one with no account, or an account's own —
/// its mark books, place, bookmarks, learning and streak. The theme,
/// language and muṣḥaf look are the device's, shared.
class Profile {
  /// The account's id on the server ([ProfileStore.defaultId]: no account).
  final String id;
  String name;
  String username;
  int hue;

  /// The mode this profile opens to ('' until chosen).
  String mode;
  int lastUsedAt;
  Profile({
    required this.id,
    required this.name,
    required this.hue,
    this.username = '',
    this.mode = '',
    this.lastUsedAt = 0,
  });

  factory Profile.fromJson(Map<String, dynamic> j) => Profile(
        id: j['id'] as String,
        name: (j['name'] ?? '') as String,
        username: (j['username'] ?? '') as String,
        hue: (j['hue'] ?? 165) as int,
        mode: (j['mode'] ?? '') as String,
        lastUsedAt: (j['used'] ?? 0) as int,
      );

  Map<String, dynamic> toJson() =>
      {'id': id, 'name': name, if (username.isNotEmpty) 'username': username, 'hue': hue, 'mode': mode, 'used': lastUsedAt};
}

/// The spaces on this device, and which is open. The first needs no account
/// (the plain keys, the `marks/` folder): the app opens there. An account's
/// keys end in `@<id>`, and its marks live in `profiles/<id>/marks/`.
class ProfileStore extends ChangeNotifier {
  static const key = 'noor.profiles.v1';
  static const defaultId = 'default';

  final List<Profile> profiles = [];
  String _active = defaultId;

  /// Where a profile's marks are kept (tests pass memory).
  final MarksPersistence Function(String dir) persistenceFor;
  ProfileStore({MarksPersistence Function(String dir)? persistenceFor})
      : persistenceFor =
            persistenceFor ?? ((dir) => MarksPersistence.platformDefault(dir: dir));

  Profile get active =>
      profiles.firstWhere((p) => p.id == _active, orElse: () => profiles.first);

  /// Nobody signed in.
  bool get offline => _active == defaultId;

  List<Profile> get accounts => [
        for (final p in profiles)
          if (p.id != defaultId) p
      ];

  static String suffixOf(String id) => id == defaultId ? '' : '@$id';
  static String marksDirOf(String id) =>
      id == defaultId ? 'marks' : 'profiles/$id/marks';

  /// Where the active profile's sign-in to the marks server is kept (see
  /// PocketBaseSyncBackend.authKeyFor): each profile its own account.
  String get syncAuthKey => authKeyOf(_active);
  static String authKeyOf(String id) => 'noor.pb_auth${suffixOf(id)}';

  /// The active profile's marks persistence.
  MarksPersistence get marksPersistence => persistenceFor(marksDirOf(_active));

  /// Reads the spaces and points the progress keys at the open one. Before
  /// the progress and marks load.
  Future<void> load(AppSettings settings) async {
    final p = await SharedPreferences.getInstance();
    final raw = p.getString(key);
    profiles.clear();
    var version = 2;
    if (raw != null) {
      try {
        final j = jsonDecode(raw) as Map<String, dynamic>;
        for (final e in (j['profiles'] as List? ?? const [])) {
          profiles.add(Profile.fromJson((e as Map).cast<String, dynamic>()));
        }
        _active = (j['active'] ?? defaultId) as String;
        version = (j['v'] as num?)?.toInt() ?? 1;
        _purge = [for (final x in (j['purge'] as List? ?? const [])) x as String];
      } catch (_) {}
    }
    if (!profiles.any((x) => x.id == defaultId)) {
      profiles.insert(0, Profile(id: defaultId, name: '', hue: 165));
    }
    if (!profiles.any((x) => x.id == _active)) _active = defaultId;
    // Profiles, before accounts took their place; or a sign-in from before
    // them, with no profiles kept.
    if (version < 2 || p.containsKey(authKeyOf(defaultId))) await _upgrade(p);
    await _runPurge(p);
    ProgressStore.profileSuffix = suffixOf(_active);
  }

  Future<void> _save() async {
    final p = await SharedPreferences.getInstance();
    await p.setString(key, jsonEncode({
      'v': 2,
      'active': _active,
      if (_purge.isNotEmpty) 'purge': _purge,
      'profiles': [for (final x in profiles) x.toJson()],
    }));
  }

  // Spaces to delete: written down before anything is, so a crash halfway
  // neither leaves them behind nor deletes what wasn't copied.
  List<String> _purge = [];

  Future<void> _runPurge(SharedPreferences p) async {
    if (_purge.isEmpty) return;
    for (final id in _purge) {
      await _wipe(p, id, progress: true);
    }
    _purge = [];
    await _save();
  }

  Future<void> _wipe(SharedPreferences p, String id, {required bool progress}) async {
    final s = suffixOf(id);
    for (final k in progress
        ? [...ProgressStore.keysOf(s), '${FluencyStore.keyBase}$s']
        : [ProgressStore.readingKeyOf(s)]) {
      await p.remove(k);
    }
    await p.remove(authKeyOf(id));
    await persistenceFor(marksDirOf(id)).wipe();
  }

  /// From profiles to accounts: one that's signed in becomes its account's
  /// space (two signed in to one: their books together); any other besides
  /// the first is deleted with what it kept.
  Future<void> _upgrade(SharedPreferences p) async {
    final out = <Profile>[Profile(id: defaultId, name: '', hue: 165)];
    final purge = <String>{};
    var active = defaultId;
    for (final old in [...profiles]) {
      final who = _accountIn(p.getString(authKeyOf(old.id)));
      if (old.username.isNotEmpty) {
        out.add(old); // already an account's
        if (old.id == _active) active = old.id;
        continue;
      }
      if (who == null) {
        if (old.id != defaultId) purge.add(old.id);
        continue;
      }
      final (id, username, name) = who;
      if (id != old.id) {
        await _copySpace(p, old.id, id);
        purge.add(old.id);
      }
      if (!out.any((x) => x.id == id)) {
        out.add(Profile(
            id: id,
            name: name.isEmpty ? username : name,
            username: username,
            hue: old.hue,
            lastUsedAt: old.lastUsedAt));
      }
      if (old.id == _active) active = id;
    }
    profiles
      ..clear()
      ..addAll(out);
    _active = active;
    _purge = [..._purge, ...purge.where((id) => !out.any((x) => x.id == id && id != defaultId))];
    // The first profile, when it wasn't signed in, is the space without an
    // account: not among these.
    await _save();
  }

  /// The account a saved session is for (id, username, name).
  static (String, String, String)? _accountIn(String? session) {
    if (session == null) return null;
    try {
      final j = jsonDecode(session) as Map;
      final r = (j['record'] ?? j['model']) as Map;
      final id = r['id'] as String;
      if (id.isEmpty) return null;
      return (id, (r['username'] ?? '') as String, (r['displayName'] ?? '') as String);
    } catch (_) {
      return null;
    }
  }

  Future<void> _copySpace(SharedPreferences p, String from, String to) async {
    final a = suffixOf(from), b = suffixOf(to);
    final keys = [...ProgressStore.keysOf('').map((k) => k), FluencyStore.keyBase, 'noor.pb_auth'];
    for (final k in keys) {
      final v = p.getString('$k$a');
      if (v != null && !p.containsKey('$k$b')) await p.setString('$k$b', v);
    }
    final src = MarksStore(persistence: persistenceFor(marksDirOf(from)), saveDelay: Duration.zero);
    final dst = MarksStore(persistence: persistenceFor(marksDirOf(to)), saveDelay: Duration.zero);
    await src.load();
    await dst.load();
    await dst.absorb(src);
    for (final s in src.books) {
      if (dst.book(s.id) == null || dst.markCount(s.id) < src.markCount(s.id)) {
        throw StateError('marks not copied whole');
      }
    }
    dst.openFilledBook();
    await dst.flush();
    src.dispose();
    dst.dispose();
  }

  /// An account's space (its name brought up to date if it's here already).
  Future<void> addAccount(String id, {required String name, required String username}) async {
    const hues = [165, 25, 280, 220, 50, 330, 140, 75];
    final cur = profiles.where((p) => p.id == id).firstOrNull;
    if (cur == null) {
      profiles.add(Profile(
          id: id, name: name.trim(), username: username, hue: hues[profiles.length % hues.length]));
    } else {
      cur
        ..name = name.trim()
        ..username = username;
    }
    notifyListeners();
    await _save();
  }

  /// Makes [id] the profile in use: what's pending is saved, then the
  /// progress and marks are the other profile's.
  Future<void> switchTo(
    String id, {
    required AppSettings settings,
    required ProgressStore progress,
    MarksStore? marks,
    FluencyStore? fluency,
  }) async {
    if (id == _active || !profiles.any((p) => p.id == id)) return;
    _active = id;
    active.lastUsedAt = DateTime.now().millisecondsSinceEpoch;
    ProgressStore.profileSuffix = suffixOf(id);
    await progress.reload();
    await marks?.reopen(marksPersistence);
    await fluency?.reload();
    settings.update(() {});
    notifyListeners();
    await _save();
  }

  /// Takes [id]'s account off this device: its books, bookmarks and
  /// session. Its stars and streak, kept only here, wait for it to return.
  Future<void> removeAccount(String id) async {
    if (id == defaultId || id == _active) return;
    profiles.removeWhere((p) => p.id == id);
    await _wipe(await SharedPreferences.getInstance(), id, progress: false);
    notifyListeners();
    await _save();
  }

  /// The space without an account emptied (its marks moved to one, or
  /// replaced by one's); what progress it still has stays.
  Future<void> clearOffline() async {
    if (offline) return;
    await _wipe(await SharedPreferences.getInstance(), defaultId, progress: false);
  }
}

class ProfileScope extends InheritedNotifier<ProfileStore> {
  const ProfileScope({super.key, required ProfileStore profiles, required super.child})
      : super(notifier: profiles);

  static ProfileStore? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ProfileScope>()?.notifier;
}

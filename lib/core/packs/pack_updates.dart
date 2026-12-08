import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../data/original/mushaf_packs.dart';
import '../../data/original/original_atlas.dart' show OriginalAtlas, OriginalTier;
import 'pack_catalog.dart';
import 'pack_install.dart';

/// A newer version of a downloaded print: every tier this device has that
/// the catalog has newer, taken together (they share one pages.json).
@immutable
class PackUpdate {
  final String edition;
  final List<PackEntry> packs;

  /// Below the catalog's oldest acceptable version: asked for firmly.
  final bool required;
  const PackUpdate(this.edition, this.packs, {this.required = false});

  int get version => packs.map((p) => p.version).reduce((a, b) => a > b ? a : b);
  int get bytes => packs.fold(0, (a, p) => a + p.bytes);
}

/// Whether the downloaded prints have updates: the catalog looked at once a
/// day (when the muṣḥaf opens) or when asked (the edition picker), and an
/// update put in on request — the old pages in use until the new ones are
/// all downloaded and checked. Folders chosen on a desktop are the user's
/// own and aren't touched.
class PackUpdates extends ChangeNotifier {
  PackUpdates._();
  static final instance = PackUpdates._();

  static const _lastKey = 'packs.updateChecked';
  static const _notedKey = 'packs.updateNoted';

  /// Editions with an update found and not yet put in: looked for again at
  /// every start, whatever the day (the catalog is small), so the dot and a
  /// required update's notice don't wait a day.
  static const _pendingKey = 'packs.updatePending';
  static const day = Duration(hours: 24);

  final Map<String, PackUpdate> _available = {};
  Future<void>? _checking;
  DateTime? _lastHere;

  /// The updates found, by edition.
  Map<String, PackUpdate> get available => Map.unmodifiable(_available);
  PackUpdate? of(String edition) => _available[edition];

  /// Bumped once an update is in: a screen showing that print opens it again.
  final installed = ValueNotifier<int>(0);

  /// The update being put in, and how far (0..1).
  String? updating;
  double progress = 0;

  /// Looks at the catalog, unless it was looked at within [maxAge].
  Future<void> check({Duration maxAge = day}) {
    return _checking ??= _check(maxAge).whenComplete(() => _checking = null);
  }

  Future<void> _check(Duration maxAge) async {
    if (!PackCatalog.configured || PackInstall.root == null) return;
    final editions = [
      for (final e in MushafPacks.scripts)
        if (PackInstall.installedTiers(e).isNotEmpty) e,
    ];
    if (editions.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    final now = DateTime.now();
    final last = _lastHere ??
        DateTime.fromMillisecondsSinceEpoch(prefs.getInt(_lastKey) ?? 0);
    final pending = prefs.getStringList(_pendingKey) ?? const [];
    if (pending.isEmpty && now.difference(last) < maxAge) return;
    if (pending.isNotEmpty && _lastHere != null && now.difference(_lastHere!) < maxAge) return;
    final List<PackEntry> all;
    try {
      all = await PackCatalog.packs(refresh: true);
    } catch (e) {
      debugPrint('pack updates: $e');
      return;
    }
    _lastHere = now;
    await prefs.setInt(_lastKey, now.millisecondsSinceEpoch);
    _available
      ..clear()
      ..addAll(updatesIn(all));
    await prefs.setStringList(_pendingKey, _available.keys.toList());
    notifyListeners();
  }

  /// What [catalog] has newer than what's downloaded here.
  @visibleForTesting
  static Map<String, PackUpdate> updatesIn(List<PackEntry> catalog) {
    final out = <String, PackUpdate>{};
    for (final e in MushafPacks.scripts) {
      final have = PackInstall.installedTiers(e);
      if (have.isEmpty) continue;
      final newer = <PackEntry>[];
      var required = false;
      for (final MapEntry(key: t, value: v) in have.entries) {
        final p = catalog.where((p) => p.edition == e && p.tier == t.name).firstOrNull;
        if (p == null || p.version <= v) continue;
        newer.add(p);
        if (v < p.min) required = true;
      }
      if (newer.isNotEmpty) out[e] = PackUpdate(e, newer, required: required);
    }
    return out;
  }

  /// Whether [u]'s notice has been shown (once per version, unless it's
  /// required: then each time the muṣḥaf opens).
  Future<bool> noted(PackUpdate u) async {
    if (u.required) return false;
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt('$_notedKey.${u.edition}') == u.version;
  }

  Future<void> markNoted(PackUpdate u) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('$_notedKey.${u.edition}', u.version);
  }

  /// Puts [u] in. The old pages stay until all of it is downloaded and
  /// checked; on any failure (or [cancel]) nothing here changes.
  Future<void> install(PackUpdate u, {Future<void>? cancel}) async {
    updating = u.edition;
    progress = 0;
    notifyListeners();
    try {
      await PackInstall.installAll(u.packs, cancel: cancel, onProgress: (done, total) {
        progress = done / total;
        notifyListeners();
      });
      _available.remove(u.edition);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_pendingKey, _available.keys.toList());
      OriginalAtlas.reset();
      installed.value++;
    } finally {
      updating = null;
      notifyListeners();
    }
  }

  /// Tests: forget what was found.
  @visibleForTesting
  void debugReset() {
    _available.clear();
    _lastHere = null;
    updating = null;
  }

  /// Tests: the tiers wanted for [edition]'s update.
  @visibleForTesting
  static Set<OriginalTier> tiersOf(PackUpdate u) =>
      {for (final p in u.packs) OriginalTier.values.byName(p.tier)};
}

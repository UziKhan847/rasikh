import 'dart:convert';

/// Things kept by name, each with when it last changed: two devices' copies
/// merge thing by thing, the later change of each kept — so a bookmark made
/// on one and another made on the other are both kept. A thing taken away
/// stays, as null, so its removal reaches the other device.
class LwwMap {
  final Map<String, (Object?, int)> items;
  LwwMap([Map<String, (Object?, int)>? items]) : items = items ?? {};

  factory LwwMap.fromJson(Object? j) {
    final m = LwwMap();
    if (j is! Map) return m;
    for (final e in j.entries) {
      final v = e.value;
      if (v is List && v.length == 2 && v[1] is num) {
        m.items[e.key as String] = (v[0], (v[1] as num).toInt());
      }
    }
    return m;
  }

  Map<String, dynamic> toJson() => {
        for (final k in items.keys.toList()..sort()) k: [items[k]!.$1, items[k]!.$2],
      };

  bool get isEmpty => items.isEmpty;

  /// The latest change.
  int get latest => items.values.fold(0, (t, v) => v.$2 > t ? v.$2 : t);

  bool sameAs(LwwMap o) => jsonEncode(toJson()) == jsonEncode(o.toJson());

  /// Takes what's later in [o] (of two at the same time, always the same
  /// one, so devices agree). The names that changed.
  List<String> merge(LwwMap o) {
    final changed = <String>[];
    for (final e in o.items.entries) {
      final cur = items[e.key];
      if (cur != null) {
        if (cur.$2 > e.value.$2) continue;
        if (cur.$2 == e.value.$2 &&
            jsonEncode(cur.$1).compareTo(jsonEncode(e.value.$1)) >= 0) {
          continue;
        }
      }
      items[e.key] = e.value;
      changed.add(e.key);
    }
    return changed;
  }
}

/// One of an account's own things the sync engine keeps in step.
class StatePart {
  /// What's here (a copy).
  final LwwMap Function() read;

  /// Takes what's later in the server's copy.
  final void Function(LwwMap) merge;
  const StatePart({required this.read, required this.merge});
}

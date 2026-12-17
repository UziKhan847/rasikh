import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' show Color;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;

/// The connection arrows: where a word is read straight into a hamzat
/// al-waṣl, from which letter to which (وَأَطِيعُواْ ٱللَّهَ: from the ʿayn to the
/// lām), worked out from the texts by tool/mushaf_atlas/gen_wasl.py.

/// And the vowel a reader begins with on a hamzat al-waṣl, where they may: an
/// āyah's first word, or one after a stop.

/// The arrows' colour, and that of the letters they pass over (not read);
/// which arrows ([level] 0: none, 1: between words, 2: within them too); and
/// whether the starting vowels are shown.
typedef WaslLook = ({Color arrow, Color silent, int level, bool vowels});

/// A vowel a reader begins with.
enum StartVowel { fatha, kasra, damma }

/// A generated muṣḥaf's joins, by its atlas's tokens and glyphs.
class WaslJoins {
  final Uint32List token; // the word each arrow leaves, in order
  final Uint32List _greyStart;
  final Uint8List src, dst; // glyphs: of the token, of the one after
  final Uint8List _grey;

  /// The joins within a word: [token] is it, for both ends.
  final WaslJoins? inner;

  /// The words a reader may begin on at a waṣl, by token: its alif's glyph,
  /// and the vowel.
  final Map<int, (int, StartVowel)> starts;
  const WaslJoins._(this.token, this._greyStart, this.src, this.dst, this._grey,
      {this.inner, this.starts = const {}});

  static (WaslJoins, int) _read(Uint8List b, int o, int n, {WaslJoins? inner, Map<int, (int, StartVowel)> starts = const {}}) {
    final token = b.buffer.asUint32List(o, n);
    o += n * 4;
    final start = b.buffer.asUint32List(o, n + 1);
    o += (n + 1) * 4;
    final src = b.buffer.asUint8List(o, n), dst = b.buffer.asUint8List(o + n, n);
    final grey = b.buffer.asUint8List(o + n * 2, start[n]);
    return (
      WaslJoins._(token, start, src, dst, grey, inner: inner, starts: starts),
      (o + n * 2 + start[n] + 3) & ~3,
    );
  }

  int get length => token.length;

  /// The join leaving token [t] (or within it), or -1.
  int leaving(int t) {
    var lo = 0, hi = token.length - 1;
    while (lo <= hi) {
      final m = (lo + hi) >> 1;
      if (token[m] == t) return m;
      token[m] < t ? lo = m + 1 : hi = m - 1;
    }
    return -1;
  }

  /// Join [j]'s glyphs that aren't read: of the word it leaves, or with
  /// [next], of the one it reaches.
  Iterable<int> silent(int j, {required bool next}) sync* {
    for (var i = _greyStart[j]; i < _greyStart[j + 1]; i++) {
      if ((_grey[i] >= 0x80) == next) yield _grey[i] & 0x7F;
    }
  }

  /// [script]'s joins, made for the atlas of text [crc] and [glyphs] glyphs
  /// (null: for another, or none).
  static Future<WaslJoins?> load(String script, int crc, int glyphs) async {
    try {
      final raw = await rootBundle.load('assets/quran/wasl/atlas_$script.bin');
      // A fresh, aligned copy: the typed views need it.
      final b = Uint8List.fromList(raw.buffer.asUint8List(raw.offsetInBytes, raw.lengthInBytes));
      final head = b.buffer.asUint32List(0, 6);
      if (String.fromCharCodes(b.sublist(0, 4)) != 'WSL2' || head[1] != crc || head[2] != glyphs) {
        debugPrint('waṣl joins $script: made for another atlas — not used');
        return null;
      }
      final (_, second) = _read(b, 24, head[3]);
      final (inner, third) = _read(b, second, head[4]);
      final n = head[5], at = b.buffer.asUint32List(third, n);
      final starts = {
        for (var i = 0; i < n; i++)
          at[i]: (b[third + n * 4 + i], StartVowel.values[b[third + n * 5 + i]]),
      };
      return _read(b, 24, head[3], inner: inner, starts: starts).$1;
    } catch (e) {
      debugPrint('waṣl joins $script: $e — not used');
      return null;
    }
  }
}

/// An āyah's, in its text's characters. [joins]: the last letter read, where
/// its signs end, the next letter read; and so on. [inner]: the same, within
/// its words. [starts]: an alif that may be begun on, its vowel; and so on.
typedef AyahJoins = ({List<int> joins, List<int> inner, List<int> starts});

/// The Reader's joins.
abstract final class ReaderWasl {
  static final Map<String, List<AyahJoins>> _cache = {};

  /// Every āyah's, in the Qurʼān's order.
  static Future<List<AyahJoins>> load(String script) async {
    final s = script == 'indopak' ? 'indopak' : 'uthmani';
    return _cache[s] ??=
        await compute(_decode, await rootBundle.loadString('assets/quran/wasl/reader_$s.json'));
  }

  static List<AyahJoins> _decode(String raw) {
    final m = jsonDecode(raw) as Map<String, dynamic>;
    List<List<int>> of(String k) => [for (final a in m[k] as List) (a as List).cast<int>()];
    final joins = of('joins'), inner = of('inner'), starts = of('starts');
    return [
      for (var i = 0; i < joins.length; i++) (joins: joins[i], inner: inner[i], starts: starts[i]),
    ];
  }
}

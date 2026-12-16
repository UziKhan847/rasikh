import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' show Color;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;

/// The connection arrows: where a word is read straight into a hamzat
/// al-waṣl, from which letter to which (وَأَطِيعُواْ ٱللَّهَ: from the ʿayn to the
/// lām), worked out from the texts by tool/mushaf_atlas/gen_wasl.py.

/// The arrows' colour, and that of the letters they pass over (not read).
typedef WaslLook = ({Color arrow, Color silent});

/// A generated muṣḥaf's joins, by its atlas's tokens and glyphs.
class WaslJoins {
  final Uint32List token; // the word each arrow leaves, in order
  final Uint32List _greyStart;
  final Uint8List src, dst; // glyphs: of the token, of the one after
  final Uint8List _grey;
  const WaslJoins._(this.token, this._greyStart, this.src, this.dst, this._grey);

  int get length => token.length;

  /// The join leaving token [t], or -1.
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
      final head = b.buffer.asUint32List(0, 4);
      if (String.fromCharCodes(b.sublist(0, 4)) != 'WSL1' || head[1] != crc || head[2] != glyphs) {
        debugPrint('waṣl joins $script: made for another atlas — not used');
        return null;
      }
      final n = head[3];
      var o = 16;
      final token = b.buffer.asUint32List(o, n);
      o += n * 4;
      final start = b.buffer.asUint32List(o, n + 1);
      o += (n + 1) * 4;
      return WaslJoins._(token, start, b.buffer.asUint8List(o, n), b.buffer.asUint8List(o + n, n),
          b.buffer.asUint8List(o + n * 2, start[n]));
    } catch (e) {
      debugPrint('waṣl joins $script: $e — not used');
      return null;
    }
  }
}

/// The Reader's joins.
abstract final class ReaderWasl {
  static final Map<String, List<List<int>>> _cache = {};

  /// Every āyah's (in the Qurʼān's order), in its text's characters: the
  /// last letter read, where its signs end, the next letter read; and so on.
  static Future<List<List<int>>> load(String script) async {
    final s = script == 'indopak' ? 'indopak' : 'uthmani';
    return _cache[s] ??=
        await compute(_decode, await rootBundle.loadString('assets/quran/wasl/reader_$s.json'));
  }

  static List<List<int>> _decode(String raw) =>
      [for (final a in jsonDecode(raw) as List) (a as List).cast<int>()];
}

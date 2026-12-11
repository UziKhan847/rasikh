import 'dart:convert';
import 'dart:typed_data';

import 'marks_model.dart';
import 'word_ref.dart';

/// The QR code in the corner of an exported page: that page's marks, so a
/// printed copy can be photographed back into the app.
///
/// It's small, so it holds only what the page shows: each mark's words, kind,
/// whether it's fixed, and its comment (shortened, or left out, if the code
/// would grow too big; [PageCode.partial] says so). The PDF's attached file
/// has everything in full.
///
/// Text in the code: `RSK1:` and the bytes in base45, which QR codes store in
/// their compact "alphanumeric" mode.
class PageCode {
  final String bookId;
  final String bookName;
  final String script;
  final int page;
  final List<CodedMark> marks;

  /// Something didn't fit: a comment shortened, or marks left out.
  final bool partial;
  const PageCode({
    required this.bookId,
    required this.bookName,
    required this.script,
    required this.page,
    required this.marks,
    this.partial = false,
  });
}

class CodedMark {
  final WordRef ref;
  final WordRef? to;

  /// Its paired words ([Mark.also]).
  final List<WordRef> also;
  final MarkType type;
  final bool fixed;
  final String comment;
  const CodedMark(this.ref, this.type,
      {this.to, this.also = const [], this.fixed = false, this.comment = ''});

  /// Same words and kind (one page scanned twice, or a mark on two pages).
  String get sameAs => '${ref.key}-${to?.key}-${encodeAlso(also)}-${type.code}';
}

const _prefix = 'RSK1:';

/// The kinds in a fixed order: their place is what's stored.
const _types = [
  'mistake', 'tajwid', 'hesitation', 'doubt', 'note', 'mutashabih', //
  'breath_stop', 'breath_start', 'fl_slow', 'fl_pair', 'fl_chunk',
];

const _scripts = ['uthmani', 'indopak', 'oldmadani', 'newmadani', 'indopakprint'];

/// The most a code holds, in characters: a version-10 QR code at level M
/// (311), about 27 mm across when printed with 0.42 mm squares.
const kPageCodeMaxChars = 300;

/// [c] as the text of its QR code, made to fit [maxChars]: long comments
/// shortened first, then (if still too big) the last marks left out.
String encodePageCode(PageCode c, {int maxChars = kPageCodeMaxChars}) {
  for (final cut in const [-1, 60, 30, 12, 0]) {
    var lost = false;
    final marks = [
      for (final m in c.marks)
        if (cut >= 0 && m.comment.length > cut) ...[
          () {
            lost = true;
            final short = cut == 0 ? '' : '${m.comment.substring(0, cut).trimRight()}…';
            return CodedMark(m.ref, m.type,
                to: m.to, also: m.also, fixed: m.fixed, comment: short);
          }()
        ] else
          m,
    ];
    final text = _text(c, marks, c.partial || lost);
    if (text.length <= maxChars) return text;
  }
  // Even without comments too big: as many marks as fit.
  var n = c.marks.length;
  while (n > 0) {
    n--;
    final marks = [
      for (final m in c.marks.take(n))
        CodedMark(m.ref, m.type, to: m.to, also: m.also, fixed: m.fixed),
    ];
    final text = _text(c, marks, true);
    if (text.length <= maxChars) return text;
  }
  return _text(c, const [], true);
}

String _text(PageCode c, List<CodedMark> marks, bool partial) {
  final b = BytesBuilder();
  void u16(int v) => b..addByte(v >> 8 & 0xFF)..addByte(v & 0xFF);
  void str(String s, int max) {
    var bytes = utf8.encode(s);
    if (bytes.length > max) {
      // Cut on a letter's boundary, not inside one.
      var end = max;
      while (end > 0 && (bytes[end] & 0xC0) == 0x80) {
        end--;
      }
      bytes = bytes.sublist(0, end);
    }
    b
      ..addByte(bytes.length)
      ..add(bytes);
  }

  // Format 2 has paired words; a code without any stays 1, for older apps.
  final pairs = marks.take(255).any((m) => m.also.isNotEmpty);
  b
    ..addByte(pairs ? 2 : 1) // format
    ..addByte(partial ? 1 : 0)
    ..addByte(_scripts.indexOf(c.script) & 0xFF);
  u16(c.page);
  str(c.bookId, 40);
  str(c.bookName, 40);
  b.addByte(marks.length.clamp(0, 255));
  for (final m in marks.take(255)) {
    u16(m.ref.globalAyah);
    b.addByte(m.ref.word.clamp(0, 255));
    final t = _types.indexOf(m.type.code);
    final to = m.to != null && m.to!.key != m.ref.key ? m.to : null;
    final also = m.also.take(Mark.maxPair - 1).toList();
    b.addByte((t < 0 ? 0 : t) |
        (also.isNotEmpty ? 0x10 : 0) |
        (m.fixed ? 0x20 : 0) |
        (to != null ? 0x40 : 0) |
        (m.comment.isNotEmpty ? 0x80 : 0));
    if (to != null) {
      u16(to.globalAyah);
      b.addByte(to.word.clamp(0, 255));
    }
    if (also.isNotEmpty) {
      b.addByte(also.length);
      for (final w in also) {
        u16(w.globalAyah);
        b.addByte(w.word.clamp(0, 255));
      }
    }
    if (m.comment.isNotEmpty) str(m.comment, 200);
  }
  return '$_prefix${base45Encode(b.toBytes())}';
}

/// A code's page and marks; null if [text] isn't one of this app's codes.
PageCode? decodePageCode(String text) {
  final t = text.trim();
  if (!t.startsWith(_prefix)) return null;
  try {
    final d = base45Decode(t.substring(_prefix.length));
    var i = 0;
    int u8() => d[i++];
    int u16() => (u8() << 8) | u8();
    String str() {
      final n = u8();
      final s = utf8.decode(d.sublist(i, i + n), allowMalformed: true);
      i += n;
      return s;
    }

    final format = u8();
    if (format != 1 && format != 2) return null;
    final partial = u8() & 1 == 1;
    final si = u8();
    final page = u16();
    final id = str();
    final name = str();
    final n = u8();
    final marks = <CodedMark>[];
    for (var k = 0; k < n; k++) {
      final g = u16();
      final w = u8();
      final f = u8();
      if (g >= totalAyahs) return null;
      WordRef? to;
      if (f & 0x40 != 0) {
        final tg = u16();
        final tw = u8();
        if (tg >= totalAyahs) return null;
        final (s, a) = surahAyahFromGlobal(tg);
        to = WordRef(s, a, tw);
      }
      final also = <WordRef>[];
      if (format == 2 && f & 0x10 != 0) {
        final count = u8();
        for (var j = 0; j < count; j++) {
          final pg = u16();
          final pw = u8();
          if (pg >= totalAyahs) return null;
          final (s, a) = surahAyahFromGlobal(pg);
          also.add(WordRef(s, a, pw));
        }
      }
      final comment = f & 0x80 != 0 ? str() : '';
      final (s, a) = surahAyahFromGlobal(g);
      final ti = f & (format == 2 ? 0x0F : 0x1F);
      marks.add(CodedMark(WordRef(s, a, w),
          MarkType.fromCode(ti < _types.length ? _types[ti] : null),
          to: to, also: also, fixed: f & 0x20 != 0, comment: comment));
    }
    return PageCode(
      bookId: id,
      bookName: name,
      script: si < _scripts.length ? _scripts[si] : 'uthmani',
      page: page,
      marks: marks,
      partial: partial,
    );
  } catch (_) {
    return null;
  }
}

// ── base45 (RFC 9285): the characters a QR code stores most compactly ──

const _b45 = '0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ \$%*+-./:';

String base45Encode(List<int> bytes) {
  final out = StringBuffer();
  for (var i = 0; i + 1 < bytes.length; i += 2) {
    var n = bytes[i] * 256 + bytes[i + 1];
    out
      ..write(_b45[n % 45])
      ..write(_b45[n ~/ 45 % 45])
      ..write(_b45[n ~/ 2025]);
  }
  if (bytes.length.isOdd) {
    final n = bytes.last;
    out
      ..write(_b45[n % 45])
      ..write(_b45[n ~/ 45]);
  }
  return out.toString();
}

Uint8List base45Decode(String s) {
  final out = BytesBuilder();
  int v(int i) {
    final x = _b45.indexOf(s[i]);
    if (x < 0) throw const FormatException('not base45');
    return x;
  }

  var i = 0;
  for (; i + 2 < s.length; i += 3) {
    final n = v(i) + v(i + 1) * 45 + v(i + 2) * 2025;
    if (n > 0xFFFF) throw const FormatException('not base45');
    out
      ..addByte(n >> 8)
      ..addByte(n & 0xFF);
  }
  if (s.length - i == 2) {
    final n = v(i) + v(i + 1) * 45;
    if (n > 0xFF) throw const FormatException('not base45');
    out.addByte(n);
  } else if (s.length - i == 1) {
    throw const FormatException('not base45');
  }
  return out.toBytes();
}

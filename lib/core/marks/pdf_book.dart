import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart' show ZLibDecoder;
import 'package:image/image.dart' as img;
import 'package:pdf/pdf.dart' show PdfColor, PdfPoint, PdfaAttachedFile, PdfaAttachedFiles;
import 'package:pdf/widgets.dart' as pw;
import 'package:zxing2/qrcode.dart';

import 'marks_store.dart';

/// The file name of the marks inside an exported PDF.
const kPdfBookName = 'rasikh-marks.rasikhbook';

/// [bookId]'s book as a book file, with only the marks in [markIds] (null:
/// all) and what goes with them (their fixes, replies, links). Plain ASCII
/// (anything else escaped), so it's the same bytes in any PDF reader.
String bookFileFor(MarksStore store, String bookId, {Set<String>? markIds}) {
  final j = {'type': 'rasikh-books', ...store.exportJson(bookId: bookId)};
  if (markIds != null) {
    for (final b in j['books'] as List) {
      final book = b as Map<String, dynamic>;
      book['marks'] = [
        for (final m in (book['marks'] as List? ?? const []))
          if (markIds.contains((m as Map)['id'])) m
      ];
      for (final k in const ['fixes', 'comments', 'links', 'reps']) {
        book[k] = [
          for (final r in (book[k] as List? ?? const []))
            if (markIds.contains((r as Map)['mark'])) r
        ];
      }
    }
  }
  final s = jsonEncode(j);
  final out = StringBuffer();
  for (final c in s.runes) {
    if (c < 0x80) {
      out.writeCharCode(c);
    } else if (c < 0x10000) {
      out.write('\\u${c.toRadixString(16).padLeft(4, '0')}');
    } else {
      final v = c - 0x10000;
      out
        ..write('\\u${(0xD800 + (v >> 10)).toRadixString(16)}')
        ..write('\\u${(0xDC00 + (v & 0x3FF)).toRadixString(16)}');
    }
  }
  return out.toString();
}

/// [book] (a [bookFileFor]) attached to [doc], as a file inside the PDF.
void attachBookFile(pw.Document doc, String book) {
  PdfaAttachedFiles(doc.document, [
    PdfaAttachedFile(name: kPdfBookName, data: book, subType: '/application#2Fjson'),
  ]);
}

/// The book file inside [pdf], if it has one this app made (null: none —
/// printed, re-saved by another app, or never one of ours).
String? bookFileInPdf(Uint8List pdf) {
  if (pdf.length < 5 || latin1.decode(pdf.sublist(0, 5)) != '%PDF-') return null;
  final s = latin1.decode(pdf);
  bool ours(String t) => t.contains('"rasikh-books"');
  var at = 0;
  while (true) {
    at = s.indexOf('/EmbeddedFile', at);
    if (at < 0) break;
    // The dictionary it's in, and the stream that follows it.
    final open = s.lastIndexOf('<<', at);
    final start = s.indexOf('stream', at);
    if (open < 0 || start < 0) break;
    final dict = s.substring(open, start);
    var from = start + 6;
    if (s.startsWith('\r\n', from)) {
      from += 2;
    } else if (s.startsWith('\n', from) || s.startsWith('\r', from)) {
      from += 1;
    }
    final len = RegExp(r'/Length\s+(\d+)(?!\s+\d+\s+R)').firstMatch(dict);
    final end = len != null ? from + int.parse(len.group(1)!) : s.indexOf('endstream', from);
    if (end > from && end <= pdf.length) {
      var data = pdf.sublist(from, end);
      if (dict.contains('/FlateDecode')) {
        try {
          data = Uint8List.fromList(const ZLibDecoder().decodeBytes(data));
        } catch (_) {
          data = Uint8List(0);
        }
      }
      final t = utf8.decode(data, allowMalformed: true).trim();
      if (ours(t)) return t;
    }
    at = start;
  }
  // Not in an attachment's place, but there as it was written.
  final raw = s.indexOf('{"type":"rasikh-books"');
  if (raw >= 0) {
    final end = s.indexOf('endstream', raw);
    if (end > raw) return s.substring(raw, end).trim();
  }
  return null;
}

// ── the QR code ──

/// The size of one square of a printed code, points (0.42 mm).
const kQrModule = 1.2;

/// The squares of [text]'s QR code: `true` is dark. Quiet edge not included.
List<List<bool>> qrSquares(String text) {
  final m = Encoder.encode(text, ErrorCorrectionLevel.m).matrix!;
  return [
    for (var y = 0; y < m.height; y++) [for (var x = 0; x < m.width; x++) m.get(x, y) == 1]
  ];
}

/// [squares] drawn [module] points each, with a white edge two squares wide.
pw.Widget qrWidget(List<List<bool>> squares, {double module = kQrModule}) {
  final n = squares.length;
  final side = (n + 4) * module;
  return pw.Container(
    width: side,
    height: side,
    color: const PdfColor(1, 1, 1),
    child: pw.CustomPaint(
      size: PdfPoint(side, side),
      painter: (c, size) {
        c.setFillColor(const PdfColor(0, 0, 0));
        for (var y = 0; y < n; y++) {
          for (var x = 0; x < n; x++) {
            if (!squares[y][x]) continue;
            c.drawRect((x + 2) * module, size.y - (y + 3) * module, module, module);
          }
        }
        c.fillPath();
      },
    ),
  );
}

/// The texts of the QR codes found in a photo (encoded image bytes): the
/// whole picture first, then each quarter of it closer up. Slow (pure Dart):
/// run it off the UI thread.
List<String> readQrCodes(Uint8List photo) {
  final image = img.decodeImage(photo);
  if (image == null) return const [];
  return _readQrCodesIn(img.bakeOrientation(image));
}

/// The same for a page drawn from a PDF: its width, height and RGBA bytes.
List<String> readQrCodesRgba((int, int, Uint8List) page) {
  final (w, h, rgba) = page;
  return _readQrCodesIn(
      img.Image.fromBytes(width: w, height: h, bytes: rgba.buffer, numChannels: 4));
}

/// Whether [bytes] are a picture (PNG, JPEG or WebP) rather than a file of
/// marks.
bool isPicture(Uint8List b) =>
    (b.length > 8 && b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47) ||
    (b.length > 3 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF) ||
    (b.length > 12 &&
        latin1.decode(b.sublist(0, 4)) == 'RIFF' &&
        latin1.decode(b.sublist(8, 12)) == 'WEBP');

List<String> _readQrCodesIn(img.Image upright) {
  final found = <String>{};
  String? read(img.Image im) {
    final rgba = im.convert(numChannels: 4).getBytes(order: img.ChannelOrder.abgr);
    final src = RGBLuminanceSource(im.width, im.height, rgba.buffer.asInt32List());
    for (final bin in [HybridBinarizer(src), GlobalHistogramBinarizer(src)]) {
      try {
        return QRCodeReader().decode(BinaryBitmap(bin),
            hints: DecodeHints()..put(DecodeHintType.tryHarder)).text;
      } catch (_) {}
    }
    return null;
  }

  img.Image fit(img.Image im, int max) {
    final big = im.width > im.height ? im.width : im.height;
    return big <= max ? im : img.copyResize(im, width: im.width * max ~/ big, height: im.height * max ~/ big);
  }

  final whole = read(fit(upright, 1600));
  if (whole != null) found.add(whole);
  if (found.isEmpty) {
    final w = upright.width, h = upright.height;
    // The corner the code is printed in first.
    for (final (x, y) in [(w ~/ 2, h ~/ 2), (0, h ~/ 2), (w ~/ 2, 0), (0, 0)]) {
      final part = img.copyCrop(upright, x: x, y: y, width: w - w ~/ 2, height: h - h ~/ 2);
      final t = read(fit(part, 1600));
      if (t != null) {
        found.add(t);
        break;
      }
    }
  }
  return found.toList();
}

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:rasikh/core/marks/marks_model.dart';
import 'package:rasikh/core/marks/marks_persistence.dart';
import 'package:rasikh/core/marks/marks_store.dart';
import 'package:rasikh/core/marks/pdf_book.dart';
import 'package:rasikh/core/marks/print_code.dart';
import 'package:rasikh/core/marks/word_ref.dart';
import 'package:rasikh/screens/marks/book_files.dart';
import 'package:rasikh/screens/marks/scan_pages.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A QR code drawn as a photo would show it: grey paper, the code a little
/// way in, scaled up.
Uint8List photoOf(String text, {int scale = 5}) {
  final q = qrSquares(text);
  final n = q.length;
  final im = img.Image(width: (n + 40) * scale, height: (n + 60) * scale);
  img.fill(im, color: img.ColorRgb8(236, 232, 224));
  final ox = 30 * scale, oy = 45 * scale;
  img.fillRect(im, x1: ox - 2 * scale, y1: oy - 2 * scale,
      x2: ox + (n + 2) * scale, y2: oy + (n + 2) * scale, color: img.ColorRgb8(255, 255, 255));
  for (var y = 0; y < n; y++) {
    for (var x = 0; x < n; x++) {
      if (q[y][x]) {
        img.fillRect(im, x1: ox + x * scale, y1: oy + y * scale,
            x2: ox + (x + 1) * scale - 1, y2: oy + (y + 1) * scale - 1,
            color: img.ColorRgb8(30, 30, 30));
      }
    }
  }
  return img.encodeJpg(im, quality: 80);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('base45 both ways', () {
    for (final b in [<int>[], [0], [255], [1, 2, 3], List.generate(300, (i) => i % 256)]) {
      expect(base45Decode(base45Encode(b)), b);
    }
    expect(base45Encode(utf8.encode('AB')), 'BB8'); // RFC 9285's example
  });

  const page = PageCode(bookId: 'bk123', bookName: 'حفظ · Revision', script: 'oldmadani',
      page: 404, marks: [
        CodedMark(WordRef(2, 255, 3), MarkType.mistake, comment: 'ب is 2 counts'),
        CodedMark(WordRef(2, 255, 5), MarkType.tajwid, fixed: true, to: WordRef(2, 256, 2)),
        CodedMark(WordRef(2, 256, 0), MarkType.hesitation),
      ]);

  test('a page\'s marks, through its code and back', () {
    final t = encodePageCode(page);
    expect(t, startsWith('RSK1:'));
    expect(RegExp(r'^[0-9A-Z $%*+\-./:]+$').hasMatch(t), isTrue, reason: 'QR alphanumeric only');
    final d = decodePageCode(t)!;
    expect((d.bookId, d.bookName, d.script, d.page, d.partial),
        ('bk123', 'حفظ · Revision', 'oldmadani', 404, false));
    expect([for (final m in d.marks) (m.ref.key, m.to?.key, m.type, m.fixed, m.comment)], [
      (WordRef(2, 255, 3).key, null, MarkType.mistake, false, 'ب is 2 counts'),
      (WordRef(2, 255, 5).key, WordRef(2, 256, 2).key, MarkType.tajwid, true, ''),
      (WordRef(2, 256, 0).key, null, MarkType.hesitation, false, ''),
    ]);
    expect(decodePageCode('hello'), isNull);
    expect(decodePageCode('RSK1:%%%'), isNull);
  });

  test('too much for one code: comments shortened, then marks left out, and it says so', () {
    final many = PageCode(bookId: 'b', bookName: 'n', script: 'uthmani', page: 1, marks: [
      for (var w = 1; w <= 12; w++)
        CodedMark(WordRef(2, 10, w), MarkType.mistake, comment: 'مثال طويل جدا للتعليق رقم $w ' * 3),
    ]);
    final t = encodePageCode(many);
    expect(t.length, lessThanOrEqualTo(kPageCodeMaxChars));
    final d = decodePageCode(t)!;
    expect(d.partial, isTrue);
    expect(d.marks, hasLength(12), reason: 'every mark kept; their comments cut');
    final lots = PageCode(bookId: 'b', bookName: 'n', script: 'uthmani', page: 1, marks: [
      for (var w = 1; w <= 120; w++) CodedMark(WordRef(2, 10 + w ~/ 20, w % 20 + 1), MarkType.doubt),
    ]);
    final d2 = decodePageCode(encodePageCode(lots))!;
    expect(d2.partial, isTrue);
    expect(d2.marks.length, inInclusiveRange(20, 119));
  });

  test('a photo of a printed code reads back', () {
    final t = encodePageCode(page);
    expect(readQrCodes(photoOf(t)), [t]);
    final big = encodePageCode(PageCode(bookId: 'b', bookName: 'n', script: 'uthmani', page: 9,
        marks: [for (var w = 1; w <= 30; w++) CodedMark(WordRef(3, 7, w), MarkType.mistake)]));
    expect(readQrCodes(photoOf(big, scale: 4)), [big]);
    expect(readQrCodes(img.encodePng(img.Image(width: 50, height: 50))), isEmpty);
  });

  test('a PDF carries its marks inside; importing it adds them as a book', () async {
    SharedPreferences.setMockInitialValues({});
    final store = MarksStore(persistence: MemoryMarksPersistence(), saveDelay: Duration.zero);
    await store.load();
    final b = store.createBook('Hifẓ — مراجعة');
    store.addMark(b.id, const WordRef(2, 255, 1), MarkType.mistake, comment: 'ق not ك');
    final keep = store.marksOf(b.id).single;
    store.addMark(b.id, const WordRef(3, 1, 1), MarkType.doubt, comment: 'not exported');
    final file = bookFileFor(store, b.id, markIds: {keep.id});
    expect(file.codeUnits.every((c) => c < 0x80), isTrue, reason: 'plain ASCII');
    final doc = pw.Document();
    doc.addPage(pw.Page(pageFormat: PdfPageFormat.a4, build: (_) => pw.Text('x')));
    attachBookFile(doc, file);
    final pdf = await doc.save();
    final back = bookFileInPdf(pdf)!;
    expect(back, file);
    final n = importBookText(store, back);
    expect(n, 1);
    final copy = store.books.last;
    expect(copy.name, 'Hifẓ — مراجعة');
    expect([for (final m in store.marksOf(copy.id)) m.comment], ['ق not ك']);
    // A PDF without one, and something that isn't a PDF.
    final plain = pw.Document()..addPage(pw.Page(build: (_) => pw.Text('y')));
    expect(bookFileInPdf(await plain.save()), isNull);
    expect(bookFileInPdf(Uint8List.fromList(utf8.encode('hello'))), isNull);
  });

  test('scanned pages come in as a book: one per book, a mark read twice kept once', () async {
    SharedPreferences.setMockInitialValues({});
    final store = MarksStore(persistence: MemoryMarksPersistence(), saveDelay: Duration.zero);
    await store.load();
    final p2 = decodePageCode(encodePageCode(PageCode(
        bookId: 'bk123', bookName: page.bookName, script: 'oldmadani', page: 405,
        marks: [page.marks.first, const CodedMark(WordRef(2, 257, 1), MarkType.doubt)])))!;
    final p1 = decodePageCode(encodePageCode(page))!;
    final n = addScannedPages(store, {'bk123': {404: p1, 405: p2}});
    expect(n, 1);
    final b = store.books.single;
    expect(b.name, page.bookName);
    final ms = store.marksOf(b.id).toList()..sort((a, c) => a.ref.compareTo(c.ref));
    expect([for (final m in ms) (m.ref.key, m.type)], [
      (WordRef(2, 255, 3).key, MarkType.mistake),
      (WordRef(2, 255, 5).key, MarkType.tajwid),
      (WordRef(2, 256, 0).key, MarkType.hesitation),
      (WordRef(2, 257, 1).key, MarkType.doubt),
    ]);
    expect([for (final m in ms) store.isFixed(m)], [false, true, false, false]);
    expect(ms.first.comment, 'ب is 2 counts');
  });

  test('into one of one\'s books: only the marks it doesn\'t have, each with its fix', () async {
    SharedPreferences.setMockInitialValues({});
    final store = MarksStore(persistence: MemoryMarksPersistence(), saveDelay: Duration.zero);
    await store.load();
    final mine = store.createBook('Student');
    store.addMark(mine.id, const WordRef(2, 255, 3), MarkType.mistake);
    final books = scannedBooks(store, {'bk123': {404: decodePageCode(encodePageCode(page))!}});
    expect(store.addInto(books.single, mine.id), 2, reason: '2:255:3 was there already');
    expect(store.books, hasLength(1), reason: 'no new book');
    final ms = store.marksOf(mine.id).toList()..sort((a, c) => a.ref.compareTo(c.ref));
    expect([for (final m in ms) m.ref.key], [
      WordRef(2, 255, 3).key, WordRef(2, 255, 5).key, WordRef(2, 256, 0).key]);
    expect(store.isFixed(ms[1]), isTrue);
    expect(store.addInto(books.single, mine.id), 0, reason: 'twice changes nothing');
  });
}

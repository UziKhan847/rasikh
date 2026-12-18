import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/l10n.dart';
import '../../core/marks/marks_store.dart';
import '../../core/marks/pdf_book.dart';
import '../../core/marks/print_code.dart';
import '../../core/responsive.dart';
import '../../core/theme.dart';
import '../../ui/app_icons.dart';
import '../../ui/book_cover.dart';
import '../../ui/kit.dart' show showQToast;
import 'scan_pages.dart' show scannedBooks;

/// A book file: what [MarksStore.exportJson] gives, one book or several.
const kBookFileExt = 'rasikhbook';

String bookFileName(String name) {
  final safe = name.trim().replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '-');
  return '${safe.isEmpty ? 'rasikh' : safe}.$kBookFileExt';
}

/// Books (one, or all) to a file: a place chosen on a computer, the share
/// sheet on a phone. Whether it was kept.
Future<bool> exportBooks(BuildContext context, MarksStore store,
    {String? bookId, required String name}) async {
  final l = context.l10n;
  final bytes = Uint8List.fromList(
      utf8.encode(jsonEncode({'type': 'rasikh-books', ...store.exportJson(bookId: bookId)})));
  final file = bookFileName(name);
  try {
    if (isDesktopPlatform()) {
      final at = await getSaveLocation(suggestedName: file, acceptedTypeGroups: const [
        XTypeGroup(label: 'Rāsikh', extensions: [kBookFileExt]),
      ]);
      if (at == null) return false;
      await File(at.path).writeAsBytes(bytes, flush: true);
      if (context.mounted) showQToast(context, l.rpSavedTo(at.path));
      return true;
    }
    final dir = await getTemporaryDirectory();
    final f = File('${dir.path}${Platform.pathSeparator}$file');
    await f.writeAsBytes(bytes, flush: true);
    final r = await SharePlus.instance
        .share(ShareParams(files: [XFile(f.path, mimeType: 'application/octet-stream')]));
    return r.status == ShareResultStatus.success;
  } catch (e) {
    if (context.mounted) showQToast(context, '$e');
    return false;
  }
}

/// Books from a file, each a new book of one's own (never over one here):
/// a book file, a PDF the app exported (the marks inside it), or printed
/// pages — a PDF of them, or pictures (PNG, JPEG) — read by each page's QR
/// code, as the scan does.
Future<void> importBooks(BuildContext context, MarksStore store) async {
  final l = context.l10n;
  // A phone's file picker doesn't know the ending: any file, checked below.
  final file = await openFile(acceptedTypeGroups: [
    if (isDesktopPlatform())
      const XTypeGroup(
          label: 'Rāsikh', extensions: [kBookFileExt, 'json', 'pdf', 'png', 'jpg', 'jpeg', 'webp']),
  ]);
  if (file == null || !context.mounted) return;
  try {
    if (await file.length() > 256 * 1024 * 1024) throw const FormatException('too big');
    final bytes = await file.readAsBytes();
    // A PDF the app exported: the marks it carries inside.
    final pdf = bytes.length > 4 && String.fromCharCodes(bytes.take(5)) == '%PDF-';
    final picture = !pdf && isPicture(bytes);
    final text = pdf ? bookFileInPdf(bytes) : (picture ? null : utf8.decode(bytes));
    if (text == null) {
      if (!context.mounted) return;
      return await _importPrinted(context, store, bytes, pdf: pdf);
    }
    final books = MarksStore.readBooks(_payload(jsonDecode(text)));
    if (!context.mounted) return;
    final name = (books.first['book'] as Map)['name'] as String? ?? '';
    final into = await askImportTarget(context, store, name);
    if (into == null || !context.mounted) return;
    showQToast(context, importBooksInto(store, books, into, l));
  } catch (_) {
    if (context.mounted) showQToast(context, l.bkBadFile);
  }
}

/// Printed pages, as a PDF (printed, re-saved, scanned) or a picture: each
/// page's QR code read, its marks added as a book.
Future<void> _importPrinted(BuildContext context, MarksStore store, Uint8List bytes,
    {required bool pdf}) async {
  final l = context.l10n;
  showQToast(context, l.bkScanReading);
  final pages = <String, Map<int, PageCode>>{};
  void take(List<String> codes) {
    for (final c in [for (final t in codes) ?decodePageCode(t)]) {
      (pages[c.bookId] ??= {})[c.page] = c;
    }
  }

  if (pdf) {
    // Each page drawn at 200 dpi: a printed code's square is 3 pixels.
    await for (final page in Printing.raster(bytes, dpi: 200)) {
      take(await compute(readQrCodesRgba, (page.width, page.height, page.pixels)));
    }
  } else {
    take(await compute(readQrCodes, bytes));
  }
  if (!context.mounted) return;
  final books = scannedBooks(store, pages);
  if (books.isEmpty) {
    showQToast(context, pdf ? l.bkPdfNoMarks : l.bkScanNone);
    return;
  }
  final into =
      await askImportTarget(context, store, (books.first['book'] as Map)['name'] as String? ?? '');
  if (into == null || !context.mounted) return;
  showQToast(context, importBooksInto(store, books, into, l));
}

// A whole backup has its marks inside.
Object? _payload(Object? j) => j is Map && j['marks'] is Map ? j['marks'] : j;

/// [books] (from [MarksStore.readBooks]) added as [into] says: '' each a new
/// book, else into that book (only the marks it lacks). What to tell.
String importBooksInto(
    MarksStore store, List<Map<String, dynamic>> books, String into, AppLocalizations l) {
  if (into.isEmpty) {
    for (final b in books) {
      store.addCopy(b, activate: false);
    }
    return l.bkImported(books.length);
  }
  var n = 0;
  for (final b in books) {
    n += store.addInto(b, into);
  }
  return l.bkAddedMarks(n);
}

/// Where imported marks go: '' a new book (named [name]), or one of the
/// books one can mark in; null: not now.
Future<String?> askImportTarget(BuildContext context, MarksStore store, String name) {
  final l = context.l10n;
  final mine = [for (final b in store.openBooks) if (b.myRole.canMark) b];
  return showDialog<String>(
    context: context,
    builder: (d) => SimpleDialog(
      title: Text(l.bkImportWhere),
      children: [
        SimpleDialogOption(
          key: const ValueKey('import-new'),
          onPressed: () => Navigator.pop(d, ''),
          child: Row(children: [
            Icon(AppIcons.add, size: 20, color: pal(d).acc),
            const SizedBox(width: 12),
            Expanded(child: Text(l.bkImportNew(name.isEmpty ? l.mkMe : name))),
          ]),
        ),
        if (mine.isNotEmpty) ...[
          const Divider(height: 12),
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 4, 24, 6),
            child: Text(l.bkImportInto, style: uiStyle(d, size: 12.5, color: pal(d).ink3)),
          ),
          for (final b in mine)
            SimpleDialogOption(
              key: ValueKey('import-into-${b.id}'),
              onPressed: () => Navigator.pop(d, b.id),
              child: Row(children: [
                BookCover(book: b, name: b.name, height: 26, on: b.id == store.activeBookId),
                const SizedBox(width: 12),
                Expanded(child: Text(b.name.isEmpty ? l.mkMe : b.name)),
              ]),
            ),
        ],
      ],
    ),
  );
}

/// How many books [text] held, now added ([FormatException]: none).
int importBookText(MarksStore store, String text) {
  final books = MarksStore.readBooks(_payload(jsonDecode(text)));
  if (books.isEmpty) throw const FormatException('no books');
  for (final b in books) {
    store.addCopy(b, activate: false);
  }
  return books.length;
}

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:image_picker/image_picker.dart';

import '../../core/l10n.dart';
import '../../core/marks/marks_model.dart';
import '../../core/marks/marks_store.dart';
import '../../core/marks/pdf_book.dart';
import '../../core/marks/print_code.dart';
import '../../core/responsive.dart';
import '../../core/theme.dart';
import '../../ui/app_icons.dart';
import '../../ui/kit.dart';
import 'book_files.dart';

/// Printed pages photographed back in: each page's QR code (see [PageCode])
/// read, the pages gathered, then added as a book (one per book they came
/// from).
class ScanPagesScreen extends StatefulWidget {
  const ScanPagesScreen({super.key});
  @override
  State<ScanPagesScreen> createState() => _ScanPagesScreenState();
}

class _ScanPagesScreenState extends State<ScanPagesScreen> {
  /// What's been read: by book, then page.
  final _pages = <String, Map<int, PageCode>>{};
  bool _busy = false;

  Future<void> _read(List<XFile> photos) async {
    if (photos.isEmpty) return;
    setState(() => _busy = true);
    var none = 0;
    for (final p in photos) {
      final codes = await compute(readQrCodes, await p.readAsBytes());
      final pages = [for (final t in codes) ?decodePageCode(t)];
      if (pages.isEmpty) none++;
      for (final c in pages) {
        (_pages[c.bookId] ??= {})[c.page] = c;
      }
      if (mounted) setState(() {});
    }
    if (!mounted) return;
    setState(() => _busy = false);
    if (none > 0) showQToast(context, context.l10n.bkScanNone);
  }

  Future<void> _camera() async {
    final p = await ImagePicker().pickImage(source: ImageSource.camera, maxWidth: 4000);
    await _read([?p]);
  }

  Future<void> _photos() async => _read(await ImagePicker().pickMultiImage());

  Future<void> _add(MarksStore store) async {
    final books = scannedBooks(store, _pages);
    if (books.isEmpty) return;
    final into = await askImportTarget(
        context, store, (books.first['book'] as Map)['name'] as String? ?? '');
    if (into == null || !mounted) return;
    final said = importBooksInto(store, books, into, context.l10n);
    _pages.clear();
    setState(() {});
    showQToast(context, said);
  }

  @override
  Widget build(BuildContext context) {
    final store = MarksScope.maybeOf(context);
    final l = context.l10n;
    final p = pal(context);
    final all = [for (final b in _pages.values) ...b.values]..sort((a, b) => a.page - b.page);
    final short = all.any((c) => c.partial);
    final camera = !isDesktopPlatform();
    return QScreen(title: l.bkScan, subtitle: l.bkScanSub, children: [
      Wrap(spacing: 10, runSpacing: 10, children: [
        if (camera)
          QOutlineButton(l.bkScanCamera, icon: AppIcons.add, onTap: _busy ? null : _camera),
        QOutlineButton(l.bkScanPhotos, icon: AppIcons.download, onTap: _busy ? null : _photos),
      ]),
      if (_busy) ...[
        const SizedBox(height: 14),
        Row(children: [
          const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2.5)),
          const SizedBox(width: 12),
          Text(l.bkScanReading, style: uiStyle(context, size: 13.5, color: p.ink3)),
        ]),
      ],
      if (all.isNotEmpty) ...[
        const SizedBox(height: 16),
        QGroup(children: [
          for (final c in all)
            QRow(
              key: ValueKey('scanned-${c.bookId}-${c.page}'),
              leading: Icon(AppIcons.check, color: p.acc),
              title: l.bkScanPage(c.page, c.marks.length),
              subtitle: c.bookName,
            ),
        ]),
        if (short) ...[
          const SizedBox(height: 8),
          Text(l.bkScanShort, style: uiStyle(context, size: 12.5, color: p.ink3)),
        ],
        const SizedBox(height: 14),
        if (store != null)
          QPrimaryButton(l.bkScanAdd, icon: AppIcons.add, onTap: _busy ? null : () => _add(store)),
      ],
    ]);
  }
}

/// [pages] (by book, then page) added to [store] as new books, each named
/// as its own was. How many.
int addScannedPages(MarksStore store, Map<String, Map<int, PageCode>> pages) {
  final books = scannedBooks(store, pages);
  for (final b in books) {
    store.addCopy(b, activate: false);
  }
  return books.length;
}

/// [pages] (by book, then page) as books ([MarksStore.readBooks]' kind), each
/// named as its own was; the same mark read off two pages only once.
List<Map<String, dynamic>> scannedBooks(MarksStore store, Map<String, Map<int, PageCode>> pages) {
  final out = <Map<String, dynamic>>[];
  final t = DateTime.now().millisecondsSinceEpoch;
  for (final e in pages.entries) {
    final codes = e.value.values.toList()..sort((a, b) => a.page - b.page);
    if (codes.isEmpty) continue;
    final id = 'scan-${e.key}';
    final seen = <String>{};
    final marks = <Map<String, dynamic>>[];
    final fixes = <Map<String, dynamic>>[];
    for (final c in codes) {
      for (final m in c.marks) {
        if (!seen.add(m.sameAs)) continue;
        final mid = 'm${marks.length}';
        marks.add(Mark(
          id: mid,
          bookId: id,
          ref: m.ref,
          to: m.to,
          also: [...m.also],
          type: m.type,
          comment: m.comment,
          authorId: store.authorId,
          authorName: store.me.displayName,
          createdAt: t,
          clientUpdated: t,
        ).toJson());
        if (m.fixed) {
          fixes.add(MarkFix(
                  id: 'f$mid', markId: mid, bookId: id, fixedBy: store.authorId, fixedAt: t, clientUpdated: t)
              .toJson());
        }
      }
    }
    out.add({
      'book': MarkBook(id: id, name: codes.first.bookName, createdAt: t, clientUpdated: t).toJson(),
      'marks': marks,
      'fixes': fixes,
    });
  }
  return out;
}

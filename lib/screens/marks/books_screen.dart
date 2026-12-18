import 'package:material_ui/material_ui.dart';

import '../../core/l10n.dart';
import '../../core/marks/marks_model.dart';
import '../../core/marks/marks_store.dart';
import '../../core/sync/sync_engine.dart';
import '../../core/theme.dart';
import '../../ui/app_icons.dart';
import '../../ui/book_cover.dart';
import '../../ui/kit.dart';
import '../../ui/overlay_screen.dart';
import 'book_files.dart';
import 'marking.dart' show askText;
import 'scan_pages.dart';
import 'sync_section.dart';

/// A book under its name: its marks, and whether the account has it.
String bookSub(BuildContext context, MarksStore store, SyncEngine? sync, MarkBook b) {
  final l = context.l10n;
  return [
    l.bkMarksN(store.markCount(b.id)),
    switch (b.myRole) {
      BookRole.listener => l.mkListener,
      BookRole.checker => l.mkChecker,
      BookRole.owner => sync?.account == null
          ? l.bkLocal
          : b.synced && b.serverUpdated != null
              ? l.bkSynced
              : l.bkWaiting,
    },
  ].join(' · ');
}

/// Every book: one's own, those shared with one, those put away. A tap marks
/// in it; the dots are for everything else.
class BooksScreen extends StatefulWidget {
  const BooksScreen({super.key});
  @override
  State<BooksScreen> createState() => _BooksScreenState();
}

class _BooksScreenState extends State<BooksScreen> {
  // Whose each shared book is, once asked.
  final _owners = <String, String>{};
  // How many one's own synced books are shared with; when a book shared
  // with one stops being (null: no end).
  final _sharedWith = <String, int>{};
  final _until = <String, DateTime?>{};
  final _asked = <String>{};

  void _askOwners(MarksStore store, SyncEngine? sync) {
    final me = sync?.account?.id;
    if (me == null) return;
    for (final b in store.books) {
      final mine = b.myRole == BookRole.owner;
      // (One's own: only once it's on the server, where it can be shared.)
      if ((mine && !b.synced) || !_asked.add(b.id)) continue;
      sync!.members(b.id).then((list) {
        if (!mounted) return;
        if (mine) {
          final n = list.where((m) => m.role != BookRole.owner).length;
          setState(() => _sharedWith[b.id] = n);
          return;
        }
        final o = list.where((m) => m.role == BookRole.owner).firstOrNull;
        final self = list.where((m) => m.id == me).firstOrNull;
        setState(() {
          if (o != null) _owners[b.id] = o.displayName.isEmpty ? o.username : o.displayName;
          _until[b.id] = self?.until;
        });
      }).catchError((_) {});
    }
  }

  Future<void> _new(MarksStore store) async {
    final n = await askText(context, title: context.l10n.bkNew, hint: context.l10n.acBookName);
    if (n == null || n.trim().isEmpty) return;
    store.createBook(n);
  }

  @override
  Widget build(BuildContext context) {
    final store = MarksScope.maybeOf(context);
    if (store == null || !store.ready) return const SizedBox.shrink();
    final sync = SyncScope.maybeOf(context);
    final l = context.l10n;
    final p = pal(context);
    _askOwners(store, sync);
    final open = store.openBooks;
    final own = [for (final b in open) if (b.myRole == BookRole.owner) b];
    final shared = [for (final b in open) if (b.myRole != BookRole.owner) b];
    final away = [for (final b in store.books) if (store.isArchived(b.id)) b];

    Widget row(MarkBook b) {
      final on = b.id == store.activeBookId;
      final archived = store.isArchived(b.id);
      final owner = _owners[b.id];
      final n = _sharedWith[b.id] ?? 0;
      final until = _until[b.id];
      return QRow(
        key: ValueKey('book-${b.id}'),
        leading: BookCover(book: b, name: b.name.isEmpty ? l.mkMe : b.name, height: 36, on: on),
        title: b.name.isEmpty ? l.mkMe : b.name,
        subtitle: [
          ?owner,
          bookSub(context, store, sync, b),
          if (n > 0) l.shSharedWith(n),
          if (until != null) l.shSharedUntil(shareDate(context, until)),
        ].join(' · '),
        control: Row(mainAxisSize: MainAxisSize.min, children: [
          if (on) Icon(AppIcons.check, color: p.acc, size: 20),
          IconButton(
            key: ValueKey('book-more-${b.id}'),
            icon: Icon(AppIcons.more, color: p.ink3, size: 20),
            onPressed: () => showOverlayScreen(context, BookScreen(bookId: b.id)),
          ),
        ]),
        onTap: archived
            ? () => showOverlayScreen(context, BookScreen(bookId: b.id))
            : () => store.setActiveBook(b.id),
      );
    }

    return QScreen(title: l.bkTitle, subtitle: l.bkSub, children: [
      if (own.isNotEmpty) ...[
        QSectionLabel(l.bkYours),
        QGroup(children: [for (final b in own) row(b)]),
      ],
      const SizedBox(height: 12),
      Wrap(spacing: 10, runSpacing: 10, children: [
        QOutlineButton(l.bkNew, icon: AppIcons.add, onTap: () => _new(store)),
        QOutlineButton(l.bkImport,
            icon: AppIcons.download, onTap: () => importBooks(context, store)),
        QOutlineButton(l.bkScan,
            key: const ValueKey('scan-pages'),
            icon: AppIcons.pdf,
            onTap: () => showOverlayScreen(context, const ScanPagesScreen())),
        if (sync?.account != null)
          QOutlineButton(l.mkJoinBook,
              icon: AppIcons.link, onTap: () => joinBook(context, sync!)),
      ]),
      if (shared.isNotEmpty) ...[
        QSectionLabel(l.bkShared),
        QGroup(children: [for (final b in shared) row(b)]),
      ],
      if (away.isNotEmpty) ...[
        QSectionLabel(l.bkArchived),
        QGroup(children: [for (final b in away) row(b)]),
      ],
    ]);
  }
}

/// One book: share it, its members, a file of it, put it away, delete it.
class BookScreen extends StatelessWidget {
  final String bookId;
  const BookScreen({super.key, required this.bookId});

  Future<void> _delete(BuildContext context, MarksStore store, MarkBook b) async {
    final l = context.l10n;
    final n = store.markCount(b.id);
    final ok = await confirmAsk(context, b.synced ? l.bkDeleteSharedQ(n, b.name) : l.bkDeleteQ(n, b.name),
        yes: l.bkDelete);
    if (!ok || !context.mounted) return;
    Navigator.pop(context);
    store.deleteBook(b.id);
  }

  @override
  Widget build(BuildContext context) {
    final store = MarksScope.maybeOf(context);
    final sync = SyncScope.maybeOf(context);
    final b = store?.book(bookId);
    if (store == null || b == null) return const SizedBox.shrink();
    final l = context.l10n;
    final p = pal(context);
    final own = b.myRole == BookRole.owner;
    final signedIn = sync?.account != null;
    final archived = store.isArchived(b.id);
    Icon icon(IconData i) => Icon(i, color: p.ink3);
    return QScreen(title: b.name, subtitle: bookSub(context, store, sync, b), children: [
      QGroup(children: [
        if (!archived && b.id != store.activeBookId)
          QRow(
              key: const ValueKey('book-open'),
              leading: icon(AppIcons.pen),
              title: l.bkOpen,
              onTap: () {
                store.setActiveBook(b.id);
                Navigator.pop(context);
              }),
        if (own)
          QRow(
              key: const ValueKey('book-rename'),
              leading: icon(AppIcons.brush),
              title: l.bkRename,
              onTap: () async {
                final n = await askText(context,
                    title: l.bkRename, initial: b.name, hint: l.acBookName);
                if (n != null && n.trim().isNotEmpty) store.renameBook(b.id, n);
              }),
        if (own && signedIn)
          QRow(
              key: const ValueKey('share-student'),
              leading: icon(AppIcons.link),
              title: l.mkShareBtn,
              subtitle: l.mkShareStudentSub,
              chevron: true,
              onTap: () => shareBook(context, sync!, b.id)),
        if (own && !signedIn)
          QRow(leading: icon(AppIcons.link), title: l.mkShareBtn, subtitle: l.bkShareNeeds),
        if (signedIn && b.synced)
          QRow(
              leading: icon(AppIcons.group),
              title: l.mkMembers,
              chevron: true,
              onTap: () => showOverlayScreen(context, MembersScreen(bookId: b.id))),
        QRow(
            key: const ValueKey('book-export'),
            leading: icon(AppIcons.upload),
            title: l.bkExport,
            subtitle: l.bkExportSub,
            onTap: () => exportBooks(context, store, bookId: b.id, name: b.name)),
        QRow(
            key: const ValueKey('book-archive'),
            leading: icon(AppIcons.gridView),
            title: archived ? l.bkUnarchive : l.bkArchive,
            subtitle: archived ? null : l.bkArchiveSub,
            onTap: () => store.setArchived(b.id, !archived)),
        if (own)
          QRow(
              key: const ValueKey('book-delete'),
              leading: Icon(AppIcons.delete, color: p.red),
              title: l.bkDelete,
              onTap: () => _delete(context, store, b)),
      ]),
    ]);
  }
}

/// The book marked in, a tap from another: the marking bar's.
class MarkBookChip extends StatelessWidget {
  final String? bookId;
  final Color ink, line;
  final double maxWidth;
  final void Function(String id) onPick;
  const MarkBookChip(
      {super.key,
      required this.bookId,
      required this.ink,
      required this.line,
      required this.onPick,
      this.maxWidth = 120});

  Future<void> _menu(BuildContext context, MarksStore store) async {
    final p = pal(context);
    final box = context.findRenderObject()! as RenderBox;
    final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;
    final r = box.localToGlobal(Offset.zero, ancestor: overlay) & box.size;
    final picked = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
          r.left, r.bottom, overlay.size.width - r.right, overlay.size.height - r.bottom),
      constraints: const BoxConstraints(minWidth: 180, maxWidth: 280),
      items: [
        for (final b in store.openBooks)
          if (b.myRole.canMark)
            PopupMenuItem(
              value: b.id,
              height: 40,
              child: Row(children: [
                BookCover(book: b, name: b.name, height: 26, on: b.id == bookId),
                const SizedBox(width: 10),
                Expanded(
                    child: Text(b.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: uiStyle(context, size: 13.5))),
                if (b.id == bookId) Icon(AppIcons.check, size: 16, color: p.acc),
              ]),
            ),
        const PopupMenuDivider(height: 8),
        PopupMenuItem(
            value: '',
            height: 40,
            child: Text(context.l10n.bkManage, style: uiStyle(context, size: 13.5))),
      ],
    );
    if (picked == null || !context.mounted) return;
    if (picked.isEmpty) {
      showOverlayScreen(context, const BooksScreen());
    } else if (picked != bookId) {
      onPick(picked);
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = MarksScope.maybeOf(context);
    final b = bookId == null ? null : store?.book(bookId!);
    if (store == null || b == null) return const SizedBox.shrink();
    return Tooltip(
      message: context.l10n.bkNow(b.name),
      child: Builder(
        builder: (anchor) => InkWell(
          key: const ValueKey('mark-book-chip'),
          borderRadius: BorderRadius.circular(14),
          onTap: () => _menu(anchor, store),
          child: Container(
            constraints: BoxConstraints(maxWidth: maxWidth),
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
            decoration: BoxDecoration(
                border: Border.all(color: line), borderRadius: BorderRadius.circular(14)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(AppIcons.mushaf, size: 13, color: ink),
              const SizedBox(width: 5),
              Flexible(
                  child: Text(b.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: uiStyle(context, size: 12, weight: FontWeight.w600, color: ink))),
              Icon(AppIcons.chevronDown, size: 13, color: ink),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Yes or no.
Future<bool> confirmAsk(BuildContext context, String question, {required String yes}) async =>
    await showDialog<bool>(
      context: context,
      builder: (d) => AlertDialog(
        content: Text(question),
        actions: [
          TextButton(onPressed: () => Navigator.pop(d, false), child: Text(d.l10n.cancel)),
          TextButton(
              key: const ValueKey('confirm-yes'),
              onPressed: () => Navigator.pop(d, true),
              child: Text(yes)),
        ],
      ),
    ) ??
    false;

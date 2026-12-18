import 'package:material_ui/material_ui.dart';

import '../core/accounts.dart';
import '../core/l10n.dart';
import '../core/marks/marks_store.dart';
import '../core/profiles.dart';
import '../core/sync/sync_engine.dart';
import '../core/theme.dart';
import '../ui/app_icons.dart';
import '../ui/book_cover.dart';
import '../ui/kit.dart';
import '../ui/overlay_screen.dart';
import 'marks/books_screen.dart' show BooksScreen, confirmAsk;
import 'marks/marking.dart' show askText, MarkingController;
import 'marks/sync_section.dart';

/// [p]'s name: the account's, or the device's own space's.
String profileName(BuildContext context, Profile p) =>
    p.id == ProfileStore.defaultId
        ? context.l10n.acThisDevice
        : (p.name.isEmpty ? p.username : p.name);

/// An account's round badge: its initial on its hue (a person, for none).
class ProfileAvatar extends StatelessWidget {
  final Profile profile;
  final double size;
  const ProfileAvatar({super.key, required this.profile, this.size = 40});

  @override
  Widget build(BuildContext context) {
    final name = profileName(context, profile);
    final none = profile.id == ProfileStore.defaultId;
    final c = none
        ? pal(context).ink3
        : HSLColor.fromAHSL(1, profile.hue.toDouble() % 360, .45, .42).toColor();
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: c.withValues(alpha: .16), shape: BoxShape.circle),
      child: none
          ? Icon(AppIcons.person, size: size * .5, color: c)
          : Text(name.characters.first.toUpperCase(),
              style: uiStyle(context, size: size * .42, weight: FontWeight.w700, color: c)),
    );
  }
}

/// Settings' account row: who's signed in, or that nobody is.
class AccountRow extends StatelessWidget {
  const AccountRow({super.key});

  @override
  Widget build(BuildContext context) {
    final profiles = ProfileScope.maybeOf(context);
    if (profiles == null) return const SizedBox.shrink();
    final p = profiles.active;
    return QGroup(children: [
      if (profiles.offline) ...[
        QRow(
          leading: Icon(AppIcons.person, color: pal(context).ink3),
          title: context.l10n.mkCreateAccount,
          subtitle: context.l10n.acNone,
          chevron: true,
          onTap: () => showAccountSheet(context, signUp: true),
        ),
        QRow(
          leading: Icon(AppIcons.cloud, color: pal(context).ink3),
          title: context.l10n.mkSignIn,
          chevron: true,
          onTap: () => showAccountSheet(context, signUp: false),
        ),
        if (profiles.accounts.isNotEmpty)
          QRow(
            leading: Icon(AppIcons.group, color: pal(context).ink3),
            title: context.l10n.acSwitch,
            chevron: true,
            onTap: () => showAccountScreen(context),
          ),
      ] else
        QRow(
          leading: ProfileAvatar(profile: p, size: 34),
          title: profileName(context, p),
          subtitle: '@${p.username}',
          chevron: true,
          onTap: () => showAccountScreen(context),
        ),
    ]);
  }
}

Future<void> showAccountScreen(BuildContext context) =>
    showOverlayScreen<void>(context, const AccountScreen());

/// To another space on this device, back at its home.
Future<void> switchSpace(BuildContext host, String id) async {
  final accounts = Accounts.of(host);
  if (accounts == null) return;
  final nav = Navigator.of(host, rootNavigator: true);
  await accounts.switchTo(id);
  nav.popUntil((r) => r.isFirst);
  if (nav.mounted) {
    showQToast(nav.context, nav.context.l10n.prfNow(profileName(nav.context, accounts.profiles.active)));
  }
}

/// Signs out, once asked — and asked again if something would be lost.
Future<void> signOutAsk(BuildContext host) async {
  final accounts = Accounts.of(host);
  if (accounts == null) return;
  final l = host.l10n;
  final nav = Navigator.of(host, rootNavigator: true);
  if (!await confirmAsk(host, l.acSignOutQ, yes: l.mkSignOut)) return;
  final left = await accounts.signOut();
  if (left > 0) {
    if (!nav.mounted) return;
    if (!await confirmAsk(nav.context, l.acSignOutLeft(left), yes: l.mkSignOut)) return;
    await accounts.signOut(anyway: true);
  }
  nav.popUntil((r) => r.isFirst);
  if (nav.mounted) showQToast(nav.context, l.acSignedOut);
}

/// Beside the profile button [anchor]: the books (a tap opens one, its marks
/// on the page at once), then the accounts: create one or sign in; once
/// signed in, the others here, and signing out. [marking]: carries on in the
/// book chosen, if it's on.
Future<void> showAccountMenu(BuildContext context, BuildContext anchor,
    {MarkingController? marking}) async {
  final profiles = ProfileScope.maybeOf(context);
  if (profiles == null) return;
  final l = context.l10n;
  final p = pal(context);
  final store = MarksScope.maybeOf(context);
  final books = store != null && store.ready ? store.openBooks : null;
  final expired = !profiles.offline && SyncScope.maybeOf(context)?.account == null;
  final box = anchor.findRenderObject()! as RenderBox;
  final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;
  final rect = box.localToGlobal(Offset.zero, ancestor: overlay) & box.size;
  // A row: what it is at the left (a book's cover, an account's badge, an
  // action's icon); the one in use tinted, with a check.
  PopupMenuItem<String> row(String value, Widget leading, String text,
          {String? sub, bool on = false, double height = 40, Color? color}) =>
      PopupMenuItem<String>(
        value: value,
        height: height,
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Semantics(
          selected: on,
          child: Container(
            constraints: BoxConstraints(minHeight: height),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: on
                ? BoxDecoration(
                    color: p.acc.withValues(alpha: .1), borderRadius: BorderRadius.circular(10))
                : null,
            child: Row(children: [
              SizedBox(width: 30, child: Center(child: leading)),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(text,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: uiStyle(context,
                            size: 13.5, weight: on ? FontWeight.w700 : FontWeight.w500, color: color)),
                    if (sub != null)
                      Text(sub,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: uiStyle(context, size: 11.5, color: p.ink3)),
                  ],
                ),
              ),
              if (on) Icon(AppIcons.check, size: 16, color: p.acc),
            ]),
          ),
        ),
      );
  PopupMenuItem<String> item(String value, IconData icon, String text, {Color? color}) =>
      row(value, Icon(icon, size: 17, color: color ?? p.ink2), text, color: color);
  PopupMenuItem<String> heading(String text) => PopupMenuItem<String>(
        enabled: false,
        height: 30,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        child: Text(text,
            style: uiStyle(context, size: 11.5, weight: FontWeight.w700, color: p.ink3)),
      );
  final picked = await showMenu<String>(
    context: context,
    position: RelativeRect.fromLTRB(rect.left, rect.bottom + 4,
        overlay.size.width - rect.left, overlay.size.height - rect.bottom),
    constraints: const BoxConstraints(minWidth: 230, maxWidth: 290),
    items: [
      if (books != null) ...[
        heading(l.bkTitle),
        for (final b in books)
          if (b.name.isEmpty ? l.mkMe : b.name case final name)
            row('book:${b.id}', BookCover(book: b, name: name, height: 28), name,
                sub: l.bkMarksN(store!.markCount(b.id)),
                on: b.id == store.activeBookId,
                height: 46),
        item('newbook', AppIcons.add, l.bkNew),
        item('books', AppIcons.indexList, l.bkManage),
        const PopupMenuDivider(height: 8),
      ],
      heading(l.acTitle),
      if (profiles.offline) ...[
        item('create', AppIcons.person, l.mkCreateAccount),
        item('signin', AppIcons.cloud, l.mkSignIn),
        if (profiles.accounts.isNotEmpty) const PopupMenuDivider(height: 8),
      ],
      if (profiles.accounts.isNotEmpty)
        for (final x in profiles.profiles)
          row('to:${x.id}', ProfileAvatar(profile: x, size: 28), profileName(context, x),
              on: x.id == profiles.active.id, height: 42),
      if (!profiles.offline) ...[
        const PopupMenuDivider(height: 8),
        if (expired) item('signin', AppIcons.cloud, l.acAgain),
        item('account', AppIcons.settings, l.mkAccountSync),
        item('signin-add', AppIcons.add, l.acAdd),
        item('out', AppIcons.signOut, l.mkSignOut, color: p.red),
      ],
    ],
  );
  if (picked == null || !context.mounted) return;
  Future<void> open(String id) async {
    if (marking != null && marking.active) {
      await marking.switchBook(context, id);
    } else {
      store!.setActiveBook(id);
    }
    final b = store!.book(id);
    if (b != null && context.mounted) showQToast(context, l.bkNow(b.name));
  }

  switch (picked) {
    case 'newbook':
      final n = await askText(context, title: l.bkNew, hint: l.acBookName);
      if (n == null || n.trim().isEmpty || !context.mounted) return;
      await open(store!.createBook(n, activate: false).id);
    case 'books':
      await showOverlayScreen(context, const BooksScreen());
    case _ when picked.startsWith('book:'):
      final id = picked.substring(5);
      if (id != store!.activeBookId) await open(id);
    case 'create':
      await showAccountSheet(context, signUp: true);
    case 'signin' || 'signin-add':
      await showAccountSheet(context, signUp: false);
    case 'account':
      await showAccountScreen(context);
    case 'out':
      await signOutAsk(context);
    default:
      final id = picked.substring(3);
      if (id != profiles.active.id) await switchSpace(context, id);
  }
}

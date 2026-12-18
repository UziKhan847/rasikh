import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:share_plus/share_plus.dart';

import '../../core/accounts.dart';
import '../../core/l10n.dart';
import '../../core/marks/marks_model.dart';
import '../../core/marks/marks_store.dart';
import '../../core/profiles.dart';
import '../../core/settings.dart';
import '../../core/sync/pocketbase_backend.dart';
import '../../core/sync/sync_backend.dart';
import '../../core/sync/sync_engine.dart';
import '../../core/theme.dart';
import '../../ui/app_icons.dart';
import '../../ui/kit.dart';
import '../account_menu.dart';
import 'book_files.dart';
import 'books_screen.dart';
import 'marking.dart';
import '../../ui/overlay_screen.dart';

String syncErrorText(BuildContext context, Object e) {
  if (e is! SyncException) return context.l10n.mkSyncError;
  if (e.message == 'no server') return context.l10n.mkErrNoServer;
  return switch (e.error) {
    SyncError.taken => context.l10n.mkErrTaken,
    SyncError.invalid => context.l10n.mkErrInvalid,
    SyncError.network => context.l10n.mkErrNetwork,
    SyncError.forbidden => context.l10n.mkErrForbidden,
    _ => context.l10n.mkSyncError,
  };
}

/// Hifz: account & sync, and sharing the active book. Shows nothing when the
/// app has no sync engine.
class SyncSection extends StatelessWidget {
  const SyncSection({super.key});

  @override
  Widget build(BuildContext context) {
    final sync = SyncScope.maybeOf(context);
    final store = MarksScope.maybeOf(context);
    if (sync == null || store == null) return const SizedBox.shrink();
    final p = pal(context);
    final acct = sync.account;
    if (acct == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          QSectionLabel(context.l10n.mkAccountSync),
          QCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  context.l10n.mkAccountSyncSub,
                  style: uiStyle(context, size: 13.5, color: p.ink2),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    QPrimaryButton(
                      context.l10n.mkSignIn,
                      icon: AppIcons.cloud,
                      onTap: () => showAccountSheet(context, signUp: false),
                    ),
                    QOutlineButton(
                      context.l10n.mkCreateAccount,
                      icon: AppIcons.person,
                      onTap: () => showAccountSheet(context, signUp: true),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        QSectionLabel(
          context.l10n.mkAccountSync,
          trailing: Text(
            _statusText(context, sync),
            style: uiStyle(context, size: 12.5, color: p.ink3),
          ),
        ),
        QGroup(
          children: [
            QRow(
              title: context.l10n.mkJoinBook,
              leading: Icon(AppIcons.add, color: p.ink3),
              chevron: true,
              onTap: () => joinBook(context, sync),
            ),
            QRow(
              title: context.l10n.mkSignedInAs(acct.username),
              leading: Icon(AppIcons.person, color: p.ink3),
              chevron: true,
              onTap: () => showOverlayScreen(context, const AccountScreen()),
            ),
          ],
        ),
      ],
    );
  }

  static String _statusText(BuildContext context, SyncEngine s) =>
      switch (s.status) {
        SyncStatus.syncing => context.l10n.mkSyncing,
        SyncStatus.offline => context.l10n.mkOffline,
        SyncStatus.error => context.l10n.mkSyncError,
        _ => s.lastSync == null
            ? context.l10n.mkNotSynced
            : context.l10n.mkSyncedAt(TimeOfDay.fromDateTime(s.lastSync!)
                .format(context)),
      };
}

/// In one go: what they may do, the book synced, and their code.
Future<void> shareBook(
    BuildContext context, SyncEngine sync, String bookId) async {
  final s = SettingsScope.maybeOf(context);
  final picked = await showDialog<(BookRole, ShareLength)>(
    context: context,
    builder: (d) => _ShareDialog(initial: ShareLength.ofSetting(s?.shareLength ?? 'forever')),
  );
  if (picked == null || !context.mounted) return;
  final (role, length) = picked;
  var ok = false;
  await _guard(context, () async {
    await sync.enableSync(bookId);
    ok = sync.store.book(bookId)?.synced ?? false;
  });
  if (ok && context.mounted) await _invite(context, sync, bookId, role, length);
}

/// A date as the app shows it (12 Mar 2027).
String shareDate(BuildContext context, DateTime d) =>
    DateFormat.yMMMd(Localizations.localeOf(context).toString()).format(d.toLocal());

/// What a share length is called: "Until I stop it", "1 month", "Until 12 Mar 2027".
String shareLengthLabel(BuildContext context, ShareLength x) {
  final l = context.l10n;
  if (x.until != null) return l.shUntil(shareDate(context, x.until!));
  return switch (x.days) {
    <= 0 => l.shForever,
    7 => l.shWeek,
    30 => l.shMonth,
    90 => l.sh3Months,
    final n => l.shUntil(shareDate(context, DateTime.now().add(Duration(days: n)))),
  };
}

/// The lengths offered, before "Until a date…".
const kShareLengths = [
  ShareLength.forever(),
  ShareLength.days(7),
  ShareLength.days(30),
  ShareLength.days(90),
];

/// A day to share until (the end of it), from tomorrow on.
Future<DateTime?> pickShareEnd(BuildContext context, {DateTime? initial}) async {
  final now = DateTime.now();
  final first = DateTime(now.year, now.month, now.day + 1);
  final d = await showDatePicker(
    context: context,
    firstDate: first,
    lastDate: DateTime(now.year + 10, now.month, now.day),
    initialDate: initial != null && initial.isAfter(first) ? initial : first,
  );
  return d == null ? null : DateTime(d.year, d.month, d.day, 23, 59);
}

/// Sharing a book: to read, or to read and mark; and for how long.
class _ShareDialog extends StatefulWidget {
  final ShareLength initial;
  const _ShareDialog({required this.initial});
  @override
  State<_ShareDialog> createState() => _ShareDialogState();
}

class _ShareDialogState extends State<_ShareDialog> {
  late ShareLength _length = widget.initial;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final p = pal(context);
    final custom = !kShareLengths.contains(_length);
    return SimpleDialog(
      title: Text(l.mkShareStudent),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 4),
          child: Text(l.shLength, style: uiStyle(context, size: 12.5, color: p.ink3)),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Wrap(spacing: 8, runSpacing: 6, children: [
            for (final x in kShareLengths)
              ChoiceChip(
                key: ValueKey('share-length-${x.days}'),
                label: Text(shareLengthLabel(context, x)),
                selected: _length == x,
                onSelected: (_) => setState(() => _length = x),
              ),
            ChoiceChip(
              key: const ValueKey('share-length-date'),
              label: Text(custom ? shareLengthLabel(context, _length) : l.shPickDate),
              selected: custom,
              onSelected: (_) async {
                final d = await pickShareEnd(context, initial: _length.until);
                if (d != null && mounted) setState(() => _length = ShareLength.until(d));
              },
            ),
          ]),
        ),
        const SizedBox(height: 8),
        const Divider(height: 12),
        for (final (r, title, sub) in [
          (BookRole.checker, l.mkRoleChecker, l.mkRoleCheckerSub),
          (BookRole.listener, l.mkRoleListener, l.mkRoleListenerSub),
        ])
          SimpleDialogOption(
            key: ValueKey('share-${r.name}'),
            onPressed: () => Navigator.pop(context, (r, _length)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: uiStyle(context, size: 15, weight: FontWeight.w600)),
              Text(sub, style: uiStyle(context, size: 13, color: p.ink3)),
            ]),
          ),
      ],
    );
  }
}

Future<void> _invite(BuildContext context, SyncEngine sync, String bookId,
    BookRole role, ShareLength length) async {
  try {
    final inv = await sync.invite(bookId, role, length: length);
    if (!context.mounted) return;
    final code = '${inv.code.substring(0, 4)}-${inv.code.substring(4)}';
    await showDialog<void>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text(d.l10n.mkInviteCode),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          SelectableText(code,
              style: displayStyle(d, size: 34)
                  .copyWith(letterSpacing: 3)),
          const SizedBox(height: 10),
          Text(d.l10n.mkInviteCodeSub,
              textAlign: TextAlign.center,
              style: uiStyle(d, size: 13, color: pal(d).ink3)),
          const SizedBox(height: 6),
          Text(d.l10n.shCodeLength(shareLengthLabel(d, inv.length)),
              key: const ValueKey('share-code-length'),
              textAlign: TextAlign.center,
              style: uiStyle(d, size: 13, color: pal(d).ink2)),
        ]),
        actions: [
          TextButton(
              onPressed: () {
                Clipboard.setData(ClipboardData(text: inv.code));
                showQToast(context, context.l10n.mkCopied);
              },
              child: Text(MaterialLocalizations.of(d).copyButtonLabel)),
          TextButton(
              onPressed: () => SharePlus.instance.share(ShareParams(
                  text: d.l10n.mkInviteShareText(code))),
              child: Text(d.l10n.mkShareBtn)),
          TextButton(
              onPressed: () => Navigator.pop(d),
              child: Text(MaterialLocalizations.of(d).okButtonLabel)),
        ],
      ),
    );
  } catch (e) {
    if (context.mounted) showQToast(context, syncErrorText(context, e));
  }
}

/// Joins a book by its code; its marks come at once.
Future<void> joinBook(BuildContext context, SyncEngine sync) async {
  final code = await askText(
    context,
    title: context.l10n.mkJoinBook,
    hint: context.l10n.mkJoinCodeHint,
  );
  if (code == null || code.trim().isEmpty || !context.mounted) return;
  await _guard(context, () => sync.join(code.trim()), codeError: true);
}

Future<void> _guard(BuildContext context, Future<void> Function() f,
    {bool codeError = false}) async {
  try {
    await f();
  } catch (e) {
    if (!context.mounted) return;
    final invalid = e is SyncException && e.error == SyncError.invalid;
    showQToast(
        context,
        codeError && invalid
            ? context.l10n.mkErrCode
            : syncErrorText(context, e));
  }
}

/// Sign in / create account. Asks for the server address too when none is
/// set (or under "advanced" to change it).
Future<void> showAccountSheet(BuildContext context, {required bool signUp}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (sheet) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(sheet).bottom),
      child: _AccountForm(signUp: signUp),
    ),
  );
}

class _AccountForm extends StatefulWidget {
  final bool signUp;
  const _AccountForm({required this.signUp});
  @override
  State<_AccountForm> createState() => _AccountFormState();
}

class _AccountFormState extends State<_AccountForm> {
  late bool _signUp = widget.signUp;
  final _server = TextEditingController();
  final _user = TextEditingController();
  final _pass = TextEditingController();
  final _pass2 = TextEditingController();
  final _name = TextEditingController();
  final _email = TextEditingController();
  bool _busy = false;
  String? _error;
  bool _showServer = false;
  bool _showPass = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_server.text.isEmpty) {
      final s = SettingsScope.of(context);
      _server.text = s.syncServer;
      _showServer = s.syncServer.isEmpty;
      _name.text = MarksScope.maybeOf(context)?.me.displayName ?? '';
    }
  }

  @override
  void dispose() {
    for (final c in [_server, _user, _pass, _pass2, _name, _email]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _submit() async {
    final accounts = Accounts.of(context);
    final s = SettingsScope.of(context);
    if (accounts == null || _busy) return;
    final user = _user.text.trim().toLowerCase();
    if (!RegExp(r'^[a-z0-9_.-]{3,32}$').hasMatch(user)) {
      setState(() => _error = context.l10n.mkUsernameRule);
      return;
    }
    // New passwords: at least 10 (as the server asks); older accounts'
    // 8-character ones still sign in.
    if (_pass.text.length < (_signUp ? 10 : 8)) {
      setState(() => _error = context.l10n.mkPasswordShort);
      return;
    }
    if (_signUp && _pass2.text != _pass.text) {
      setState(() => _error = context.l10n.mkPasswordMismatch);
      return;
    }
    var server = _server.text.trim();
    if (server.isNotEmpty && !server.startsWith('http')) {
      server = 'https://$server';
    }
    while (server.endsWith('/')) {
      server = server.substring(0, server.length - 1);
    }
    if (server.isEmpty) {
      setState(() => _error = context.l10n.mkErrNoServer);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (server != s.syncServer) s.update(() => s.syncServer = server);
      final pending = _signUp
          ? await accounts.signUp(user, _pass.text,
              displayName: _name.text, email: _email.text)
          : await accounts.signIn(user, _pass.text);
      if (!mounted) return;
      final nav = Navigator.of(context, rootNavigator: true);
      var what = OfflineMarks.keep;
      String? name;
      if (accounts.offlineBooks.isNotEmpty) {
        final a = await _askOffline(context, accounts, created: _signUp);
        if (a == null) {
          await accounts.cancel(pending);
          return;
        }
        (what, name) = a;
      }
      await accounts.finish(pending, offline: what, name: name);
      nav.popUntil((r) => r.isFirst);
    } catch (e) {
      if (mounted) setState(() => _error = syncErrorText(context, e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// None on Android (null turns autofill off): a password manager's pop-up
  /// closes at the first letter, and Android then closes the keyboard with it,
  /// as Flutter's view never says it is a text editor (onCheckIsTextEditor).
  List<String>? _hints(String hint) =>
      defaultTargetPlatform == TargetPlatform.android ? null : [hint];

  /// A password, with the eye that shows or hides it (both fields at once).
  Widget _passwordField(TextEditingController c, String label,
      {String? helper}) {
    return TextField(
      controller: c,
      obscureText: !_showPass,
      autocorrect: false,
      enableSuggestions: false,
      keyboardType: TextInputType.visiblePassword,
      autofillHints: _hints(
          _signUp ? AutofillHints.newPassword : AutofillHints.password),
      decoration: InputDecoration(
        labelText: label,
        helperText: helper,
        suffixIcon: Padding(
          padding: const EdgeInsetsDirectional.only(end: 6),
          child: IconButton(
            tooltip: _showPass
                ? context.l10n.mkPasswordHide
                : context.l10n.mkPasswordShow,
            icon: Icon(_showPass ? AppIcons.eyeOff : AppIcons.eye, size: 20),
            onPressed: () => setState(() => _showPass = !_showPass),
          ),
        ),
      ),
      onSubmitted: (_) => _submit(),
    );
  }

  Future<void> _forgot() async {
    final accounts = Accounts.of(context);
    final email = await askText(context,
        title: context.l10n.mkForgotPassword,
        hint: context.l10n.mkEmail);
    if (accounts == null || email == null || email.trim().isEmpty) return;
    try {
      await (await accounts.backendFor(PocketBaseSyncBackend.authKeyFor('@new')))
          .requestPasswordReset(email.trim());
    } catch (_) {
      // Same answer either way: don't reveal which emails have accounts.
    }
    if (mounted) showQToast(context, context.l10n.mkResetSent);
  }

  @override
  Widget build(BuildContext context) {
    final p = pal(context);
    final server = _server.text.trim();
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: AutofillGroup(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_signUp ? context.l10n.mkCreateAccount : context.l10n.mkSignIn,
                  style: displayStyle(context, size: 24)),
              const SizedBox(height: 14),
              if (_showServer) ...[
                TextField(
                  controller: _server,
                  autofillHints: _hints(AutofillHints.url),
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  decoration: InputDecoration(
                      labelText: context.l10n.mkServer,
                      hintText: context.l10n.mkServerHint),
                ),
                const SizedBox(height: 10),
              ],
              TextField(
                controller: _user,
                autocorrect: false,
                autofillHints: _hints(AutofillHints.username),
                decoration: InputDecoration(
                    labelText: context.l10n.mkUsername,
                    helperText: _signUp ? context.l10n.mkUsernameRule : null),
              ),
              const SizedBox(height: 10),
              _passwordField(_pass, context.l10n.mkPassword,
                  helper: _signUp ? context.l10n.mkPasswordShort : null),
              if (_signUp) ...[
                const SizedBox(height: 10),
                _passwordField(_pass2, context.l10n.mkPasswordRepeat),
                const SizedBox(height: 10),
                TextField(
                  controller: _name,
                  autofillHints: _hints(AutofillHints.name),
                  textCapitalization: TextCapitalization.words,
                  decoration:
                      InputDecoration(labelText: context.l10n.mkDisplayName),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _email,
                  keyboardType: TextInputType.emailAddress,
                  autofillHints: _hints(AutofillHints.email),
                  decoration: InputDecoration(
                      labelText: context.l10n.mkRecoveryEmail,
                      helperText: context.l10n.mkRecoveryEmailHint,
                      helperMaxLines: 3),
                ),
              ],
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(_error!,
                    style: uiStyle(context, size: 13.5, color: p.red)),
              ],
              const SizedBox(height: 16),
              QPrimaryButton(
                  _signUp ? context.l10n.mkCreateAccount : context.l10n.mkSignIn,
                  icon: AppIcons.cloud,
                  onTap: _busy ? null : _submit),
              const SizedBox(height: 6),
              Wrap(spacing: 4, children: [
                TextButton(
                    onPressed: () => setState(() => _signUp = !_signUp),
                    child: Text(_signUp
                        ? context.l10n.mkSignIn
                        : context.l10n.mkCreateAccount)),
                if (!_signUp)
                  TextButton(
                      onPressed: _forgot,
                      child: Text(context.l10n.mkForgotPassword)),
                if (!_showServer)
                  TextButton(
                      onPressed: () => setState(() => _showServer = true),
                      child: Text(context.l10n.mkServer)),
              ]),
              if (server.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(context.l10n.mkSyncPrivacy(Uri.tryParse(server)?.host ?? server),
                    style: uiStyle(context, size: 12, color: p.ink3)),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// What to do with the marks made without an account (null: don't sign in).
Future<(OfflineMarks, String?)?> _askOffline(BuildContext context, Accounts accounts,
    {required bool created}) async {
  final books = accounts.offlineBooks;
  final single = books.length == 1;
  final name = TextEditingController(text: single ? books.first.name : '');
  while (true) {
    final pick = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (d) {
        final l = d.l10n;
        Widget choice(String v, String title, [String? sub, Color? color]) => ListTile(
              key: ValueKey('offline-$v'),
              contentPadding: EdgeInsets.zero,
              title: Text(title, style: uiStyle(d, size: 15, weight: FontWeight.w600, color: color)),
              subtitle: sub == null ? null : Text(sub, style: uiStyle(d, size: 13, color: pal(d).ink3)),
              onTap: () => Navigator.pop(d, v),
            );
        return AlertDialog(
          title: Text(created ? l.acMoveTitle : l.acFoundTitle),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!created) Text(l.acFoundSub),
              const SizedBox(height: 8),
              for (final b in books)
                Text('${b.name} · ${l.bkMarksN(accounts.marks.markCount(b.id))}',
                    style: uiStyle(d, size: 13, color: pal(d).ink3)),
              if (single) ...[
                const SizedBox(height: 10),
                TextField(
                    controller: name,
                    maxLength: 120,
                    textCapitalization: TextCapitalization.sentences,
                    decoration: InputDecoration(labelText: l.acBookName)),
              ],
              if (!created) ...[
                choice('add', l.acAddBook),
                choice('backup', l.acBackupReplace),
                choice('replace', l.acReplace, l.acReplaceSub, pal(d).red),
              ],
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(d, created ? 'keep' : null),
                child: Text(created ? l.acNotNow : l.cancel)),
            if (created)
              TextButton(
                  key: const ValueKey('offline-add'),
                  onPressed: () => Navigator.pop(d, 'add'),
                  child: Text(l.acMove)),
          ],
        );
      },
    );
    if (pick == null || !context.mounted) return null;
    switch (pick) {
      case 'keep':
        return (OfflineMarks.keep, null);
      case 'add':
        final n = name.text.trim();
        return (OfflineMarks.add, n.isEmpty ? null : n);
      case 'backup':
        // Not kept after all: ask again.
        if (await exportBooks(context, accounts.marks, name: 'rasikh-backup')) {
          return (OfflineMarks.discard, null);
        }
      case 'replace':
        final l = context.l10n;
        if (await confirmAsk(context, l.acReplaceQ, yes: l.acReplace)) {
          return (OfflineMarks.discard, null);
        }
    }
    if (!context.mounted) return null;
  }
}

/// The account: who's signed in, syncing, the other accounts on this device.
class AccountScreen extends StatelessWidget {
  const AccountScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final sync = SyncScope.maybeOf(context);
    final profiles = ProfileScope.maybeOf(context);
    final p = pal(context);
    final acct = sync?.account;
    final server = SettingsScope.of(context).syncServer;
    final expired = acct == null && profiles != null && !profiles.offline;
    return QScreen(title: l.mkAccountSync, children: [
      if (expired) ...[
        QCard(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(l.acAgainSub, style: uiStyle(context, size: 13.5, color: p.ink2)),
            const SizedBox(height: 12),
            QPrimaryButton(l.acAgain,
                icon: AppIcons.cloud, onTap: () => showAccountSheet(context, signUp: false)),
          ]),
        ),
        const SizedBox(height: 10),
      ] else if (sync == null || acct == null)
        const SyncSection()
      else ...[
        QGroup(children: [
          QRow(
            title: acct.displayName.isEmpty ? acct.username : acct.displayName,
            subtitle: '@${acct.username}'
                '${server.isEmpty ? '' : ' · ${Uri.tryParse(server)?.host ?? server}'}',
            leading: Icon(AppIcons.person, color: p.ink3),
          ),
          QRow(
            title: l.mkSyncNow,
            subtitle: SyncSection._statusText(context, sync),
            leading: Icon(AppIcons.sync, color: p.ink3),
            onTap: sync.syncNow,
          ),
          QRow(
            title: l.bkTitle,
            leading: Icon(AppIcons.mushaf, color: p.ink3),
            chevron: true,
            onTap: () => showOverlayScreen(context, const BooksScreen()),
          ),
          QRow(
            key: const ValueKey('share-default'),
            title: l.shDefault,
            subtitle: l.shDefaultSub,
            leading: Icon(AppIcons.link, color: p.ink3),
            control: Text(
                shareLengthLabel(
                    context, ShareLength.ofSetting(SettingsScope.of(context).shareLength)),
                style: uiStyle(context, size: 13.5, color: p.ink2)),
            onTap: () => _pickShareDefault(context),
          ),
        ]),
        const SizedBox(height: 10),
        Text(l.acSync, style: uiStyle(context, size: 12.5, color: p.ink3)),
        const SizedBox(height: 16),
      ],
      if (profiles != null && profiles.accounts.isNotEmpty) ...[
        QSectionLabel(l.acSwitch),
        QGroup(children: [
          for (final x in profiles.profiles)
            QRadioRow(
              title: profileName(context, x),
              subtitle: x.username.isEmpty ? null : '@${x.username}',
              selected: x.id == profiles.active.id,
              onTap: () {
                if (x.id != profiles.active.id) switchSpace(context, x.id);
              },
            ),
        ]),
        const SizedBox(height: 10),
      ],
      if (profiles != null && !profiles.offline)
        Wrap(spacing: 10, runSpacing: 10, children: [
          QOutlineButton(l.acAdd,
              icon: AppIcons.add, onTap: () => showAccountSheet(context, signUp: false)),
          QOutlineButton(l.mkSignOut, onTap: () => signOutAsk(context)),
          if (acct != null)
            QOutlineButton(l.mkDeleteAccount, icon: AppIcons.delete, onTap: () async {
              final accounts = Accounts.of(context);
              if (accounts == null ||
                  !await confirmAsk(context, l.mkDeleteAccountQ, yes: l.mkDelete) ||
                  !context.mounted) {
                return;
              }
              final nav = Navigator.of(context, rootNavigator: true);
              await _guard(context, () async {
                await accounts.deleteAccount();
                nav.popUntil((r) => r.isFirst);
              });
            }),
        ]),
    ]);
  }
}

class MembersScreen extends StatefulWidget {
  final String bookId;
  const MembersScreen({super.key, required this.bookId});
  @override
  State<MembersScreen> createState() => _MembersScreenState();
}

class _MembersScreenState extends State<MembersScreen> {
  Future<List<BookMember>>? _members;

  /// The owner's choices for [m]: how long from today (or no end, or a
  /// date), or out now.
  Widget _memberMenu(BuildContext context, SyncEngine sync, String bookId, BookMember m) {
    final l = context.l10n;
    Future<void> end(DateTime? until) async {
      await _guard(context, () => sync.setMemberEnd(bookId, m.id, until));
      if (mounted) setState(() => _members = sync.members(bookId));
    }

    return PopupMenuButton<Object>(
      key: ValueKey('member-menu-${m.id}'),
      tooltip: l.shChangeEnd,
      icon: Icon(AppIcons.more, color: pal(context).ink3, size: 20),
      onSelected: (v) async {
        if (v == 'remove') {
          await _guard(context, () => sync.removeMember(bookId, m.id));
          if (mounted) setState(() => _members = sync.members(bookId));
        } else if (v == 'date') {
          final d = await pickShareEnd(context, initial: m.until);
          if (d != null) await end(d);
        } else if (v is ShareLength) {
          await end(v.endFrom(DateTime.now()));
        }
      },
      itemBuilder: (_) => [
        PopupMenuItem<Object>(enabled: false, child: Text(l.shChangeEnd)),
        for (final x in kShareLengths)
          PopupMenuItem<Object>(value: x, child: Text(shareLengthLabel(context, x))),
        PopupMenuItem<Object>(value: 'date', child: Text(l.shPickDate)),
        const PopupMenuDivider(),
        PopupMenuItem<Object>(
            key: ValueKey('member-remove-${m.id}'), value: 'remove', child: Text(l.shEndNow)),
      ],
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _members ??= SyncScope.maybeOf(context)?.members(widget.bookId);
  }

  @override
  Widget build(BuildContext context) {
    final sync = SyncScope.maybeOf(context);
    final store = MarksScope.maybeOf(context);
    final book = store?.book(widget.bookId);
    final p = pal(context);
    if (sync == null || book == null) return const SizedBox.shrink();
    final owner = book.myRole == BookRole.owner;
    return QScreen(title: context.l10n.mkMembers, subtitle: book.name, children: [
      FutureBuilder<List<BookMember>>(
        future: _members,
        builder: (context, snap) {
          if (snap.hasError) {
            return Text(syncErrorText(context, snap.error!),
                style: uiStyle(context, size: 13.5, color: p.ink3));
          }
          final list = snap.data;
          if (list == null) {
            return Center(child: CircularProgressIndicator(color: p.acc));
          }
          return QGroup(children: [
            for (final m in list)
              QRow(
                // Another member's username is the owner's to see.
                title: m.displayName.isNotEmpty
                    ? m.displayName
                    : m.username.isNotEmpty
                    ? m.username
                    : '—',
                subtitle: [
                  if (m.username.isNotEmpty) '@${m.username}',
                  switch (m.role) {
                    BookRole.owner => context.l10n.mkOwner,
                    BookRole.listener => context.l10n.mkListener,
                    BookRole.checker => context.l10n.mkChecker,
                  },
                  if (m.role != BookRole.owner)
                    m.until == null
                        ? context.l10n.shNoEnd
                        : context.l10n.shEnds(shareDate(context, m.until!)),
                ].join(' · '),
                control: owner && m.role != BookRole.owner
                    ? _memberMenu(context, sync, book.id, m)
                    : null,
              ),
          ]);
        },
      ),
      if (!owner) ...[
        const SizedBox(height: 16),
        QOutlineButton(context.l10n.mkLeaveBook, onTap: () async {
          await _guard(context, () => sync.leave(book.id));
          if (context.mounted) Navigator.pop(context);
        }),
      ],
    ]);
  }
}

/// The default length for sharing (a set date makes no sense as a default).
Future<void> _pickShareDefault(BuildContext context) async {
  final s = SettingsScope.of(context);
  final cur = ShareLength.ofSetting(s.shareLength);
  final v = await showDialog<ShareLength>(
    context: context,
    builder: (d) => SimpleDialog(
      title: Text(d.l10n.shDefault),
      children: [
        for (final x in kShareLengths)
          QRadioRow(
            key: ValueKey('share-default-${x.days}'),
            title: shareLengthLabel(d, x),
            selected: x == cur,
            onTap: () => Navigator.pop(d, x),
          ),
      ],
    ),
  );
  if (v == null) return;
  s.update(() => s.shareLength = v.forever ? 'forever' : '${v.days}');
}

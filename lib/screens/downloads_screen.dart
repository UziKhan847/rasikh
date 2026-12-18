import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../core/audio.dart';
import '../core/follow/follow_model.dart';
import '../core/follow/follow_session.dart';
import '../core/mushaf_edition.dart' show mushafEditionName;
import '../core/packs/pack_install.dart';
import '../core/packs/pack_updates.dart';
import '../core/settings.dart';
import '../data/original/mushaf_packs.dart';
import '../data/original/original_atlas.dart';
import '../core/downloads.dart';
import '../core/l10n.dart';
import '../core/responsive.dart';
import '../core/theme.dart';
import '../data/quran.dart';
import '../ui/app_icons.dart';
import '../ui/kit.dart';

/// 📥 Downloads & storage — everything the app keeps on the device, and the
/// space it takes: the muṣḥafs, recitation audio (each reciter, word by
/// word, the word timings), the listening model and Follow's recordings;
/// each removable. Below, the audio sūrah by sūrah, for the two reciters
/// and the word-by-word audio offered for bulk download (see
/// [downloadableReciters] for why Al-Tunaiji isn't one of them). Every
/// per-surah download/refresh call reuses [AyahAudio]/[WbwAudio] exactly as
/// the reader's own download button does.
class DownloadsScreen extends StatefulWidget with DesktopAware {
  const DownloadsScreen({super.key});

  @override
  State<DownloadsScreen> createState() => _DownloadsScreenState();
}

class _DownloadsScreenState extends State<DownloadsScreen> {
  List<SurahMeta>? _meta;
  Map<int, DlState> _alafasy = {};
  Map<int, DlState> _husary = {};
  Map<int, DlState> _wbw = {};
  int _alafasyBytes = 0;
  int _husaryBytes = 0;
  int _wbwBytes = 0;
  int _tunaijiBytes = 0;
  int _timingsBytes = 0;
  int _recordingsBytes = 0;
  int _leftoverBytes = 0;

  /// Muṣḥafs: each downloaded one's bytes, and those linked from a folder.
  Map<String, int> _packs = {};
  List<String> _linked = [];

  /// The listening model's tiers here, and their bytes.
  Map<FollowTier, int> _model = {};
  bool _loading = true;

  // a single per-surah download in flight, keyed 'kind:surah'
  String? _activeKey;
  int _activeDone = 0;
  int _activeTotal = 1;

  // a bulk "download all" run in flight
  bool _bulkActive = false;
  bool _bulkCancelled = false;
  int _bulkIndex = 0;
  int _bulkTotal = 1;

  bool get _busy => _activeKey != null || _bulkActive;

  @override
  void initState() {
    super.initState();
    refreshStaleQuranCache();
    _load();
  }

  Future<void> _load() async {
    final meta = await QuranRepo.meta();
    final alafasy = await reciterDownloadStates('alafasy');
    final husary = await reciterDownloadStates('husary');
    final wbw = await wbwDownloadStates();
    final ab = await AyahAudio.instance.bytesUsed('alafasy');
    final hb = await AyahAudio.instance.bytesUsed('husary');
    final wb = await WbwAudio.instance.bytesUsed();
    final tb = await AyahAudio.instance.bytesUsed('tunaiji');
    final timings = await AyahAudio.instance.timingsBytes();
    final packs = <String, int>{};
    final linked = <String>[];
    for (final script in MushafPacks.scripts) {
      if (MushafPacks.isDownloaded(script)) {
        packs[script] = await dirBytes(Directory(PackInstall.dirOf(script)!));
      } else if (MushafPacks.dirOf(script) != null) {
        linked.add(script);
      }
    }
    var leftovers = 0;
    final root = PackInstall.root;
    if (root != null && Directory(root).existsSync()) {
      for (final d in Directory(root).listSync()) {
        final n = d.uri.pathSegments.where((e) => e.isNotEmpty).last;
        if (d is Directory && (n == '.downloads' || n.startsWith('.unpack-'))) {
          leftovers += await dirBytes(d);
        }
      }
    }
    final model = <FollowTier, int>{};
    var recordings = 0;
    if (kFollowSupported) {
      for (final t in await FollowModel.downloaded()) {
        model[t] = await dirBytes(Directory(await FollowModel.dirOf(t)));
      }
      recordings = await FollowRecordings.size();
    }
    if (!mounted) return;
    setState(() {
      _meta = meta;
      _alafasy = alafasy;
      _husary = husary;
      _wbw = wbw;
      _alafasyBytes = ab;
      _husaryBytes = hb;
      _wbwBytes = wb;
      _tunaijiBytes = tb;
      _timingsBytes = timings;
      _packs = packs;
      _linked = linked;
      _leftoverBytes = leftovers;
      _model = model;
      _recordingsBytes = recordings;
      _loading = false;
    });
  }

  String _nameFor(String kind) => switch (kind) {
        'alafasy' => context.l10n.afasyName,
        'husary' => context.l10n.husaryName,
        'tunaiji' => context.l10n.alTunaiji,
        _ => context.l10n.wordByWordLabel,
      };

  Map<int, DlState> _statesFor(String kind) => switch (kind) {
        'alafasy' => _alafasy,
        'husary' => _husary,
        _ => _wbw,
      };

  int _bytesFor(String kind) => switch (kind) {
        'alafasy' => _alafasyBytes,
        'husary' => _husaryBytes,
        _ => _wbwBytes,
      };

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<bool> _downloadOneSurah(String kind, SurahMeta m) async {
    if (kind == 'wbw') {
      final perAyah = await wbwWordsPerAyah(m.n);
      final total = perAyah.fold(0, (a, b) => a + b);
      if (mounted) setState(() => _activeTotal = total == 0 ? 1 : total);
      return WbwAudio.instance.downloadSurah(
          m.n, perAyah, (d, t) => mounted ? setState(() => _activeDone = d) : null);
    }
    if (mounted) setState(() => _activeTotal = m.ayahs);
    return AyahAudio.instance.downloadSurah(
        m.n, m.ayahs, (d, t) => mounted ? setState(() => _activeDone = d) : null,
        reciter: kind);
  }

  Future<void> _downloadOne(String kind, SurahMeta m) async {
    if (_busy) return;
    final key = '$kind:${m.n}';
    setState(() {
      _activeKey = key;
      _activeDone = 0;
      _activeTotal = 1;
    });
    final ok = await _downloadOneSurah(kind, m);
    if (!mounted) return;
    setState(() => _activeKey = null);
    await _load();
    if (!mounted) return;
    _snack(ok
        ? (kind == 'wbw'
            ? context.l10n.wbwAudioSaved(m.tname)
            : context.l10n.surahAudioSaved(m.tname))
        : context.l10n.downloadFailed);
  }

  Future<void> _downloadAll(String kind) async {
    if (_busy || _meta == null) return;
    final name = _nameFor(kind);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(context.l10n.downloadAllFor(name)),
        content: Text(context.l10n.confirmBulkDownloadBody(name)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(context.l10n.cancel)),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(context.l10n.download)),
        ],
      ),
    );
    if (confirmed != true) return;
    final meta = _meta!;
    setState(() {
      _bulkActive = true;
      _bulkCancelled = false;
      _bulkIndex = 0;
      _bulkTotal = meta.length;
    });
    var anyFailed = false;
    for (var i = 0; i < meta.length; i++) {
      if (_bulkCancelled) break;
      final m = meta[i];
      setState(() {
        _bulkIndex = i + 1;
        _activeDone = 0;
        _activeTotal = 1;
      });
      final ok = await _downloadOneSurah(kind, m);
      if (!ok) anyFailed = true;
      if (!mounted) return;
    }
    setState(() => _bulkActive = false);
    await _load();
    if (!mounted) return;
    _snack(anyFailed
        ? context.l10n.downloadFailed
        : context.l10n.bulkDownloadComplete(name));
  }

  Future<void> _deleteOne(String kind, SurahMeta m) async {
    if (_busy) return;
    final name = _nameFor(kind);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(context.l10n.delete),
        content: Text(context.l10n.confirmDeleteOneBody(name, m.tname)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(context.l10n.cancel)),
          FilledButton(
              style: FilledButton.styleFrom(backgroundColor: AppColors.bad),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(context.l10n.delete)),
        ],
      ),
    );
    if (confirmed != true) return;
    if (kind == 'wbw') {
      await WbwAudio.instance.deleteSurah(m.n);
    } else {
      await AyahAudio.instance.deleteSurah(kind, m.n);
    }
    await _load();
  }

  Future<void> _deleteAllFor(String kind) async {
    if (_busy) return;
    final name = _nameFor(kind);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(context.l10n.deleteAllFor(name)),
        content: Text(context.l10n.confirmDeleteAllBody(name)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(context.l10n.cancel)),
          FilledButton(
              style: FilledButton.styleFrom(backgroundColor: AppColors.bad),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(context.l10n.delete)),
        ],
      ),
    );
    if (confirmed != true) return;
    if (kind == 'wbw') {
      await WbwAudio.instance.deleteAll();
    } else {
      await AyahAudio.instance.deleteAll(kind);
    }
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(context.l10n.setStorage)),
      body: SafeArea(
        top: false,
        child: _loading
            ? Center(child: CircularProgressIndicator(color: pal(context).acc))
            : Center(
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                      maxWidth: contentMaxWidth(context, ContentKind.list)),
                  child: Column(children: [
                    if (_bulkActive) _bulkBanner(context),
                    Expanded(
                      child: ListView.builder(
                        padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
                        itemCount: _meta!.length + 4,
                        itemBuilder: (context, i) => switch (i) {
                          0 => _totalCard(context),
                          1 => _mushafCard(context),
                          2 => _summaryCard(context),
                          3 => _listeningAndHeader(context),
                          _ => _surahRow(context, _meta![i - 4]),
                        },
                      ),
                    ),
                  ]),
                ),
              ),
      ),
    );
  }

  Widget _bulkBanner(BuildContext context) => Container(
        margin: const EdgeInsets.fromLTRB(20, 12, 20, 0),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: pal(context).accSoft,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Row(children: [
          SizedBox(
            width: 20, height: 20,
            child: CircularProgressIndicator(
                strokeWidth: 2.4,
                color: pal(context).acc,
                value: _activeTotal > 0 ? _activeDone / _activeTotal : null),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
                _bulkCancelled
                    ? context.l10n.bulkDownloadCancelling
                    : context.l10n.bulkDownloadProgress(_bulkIndex, _bulkTotal),
                style: uiStyle(context, size: 13, weight: FontWeight.w600)),
          ),
          if (!_bulkCancelled)
            TextButton(
                onPressed: () => setState(() => _bulkCancelled = true),
                child: Text(context.l10n.cancel)),
        ]),
      );

  Widget _summaryCard(BuildContext context) => QCard(
        margin: const EdgeInsets.only(bottom: 14),
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _cardTitle(context, context.l10n.stAudio),
          _categoryRow(context, 'alafasy'),
          const Divider(height: 26),
          _categoryRow(context, 'husary'),
          const Divider(height: 26),
          _categoryRow(context, 'wbw'),
          if (_tunaijiBytes > 0) ...[
            const Divider(height: 26),
            _sizeRow(context, context.l10n.alTunaiji, null, _tunaijiBytes,
                key: 'tunaiji',
                onRemove: () => AyahAudio.instance.deleteAll('tunaiji')),
          ],
          if (_timingsBytes > 0) ...[
            const Divider(height: 26),
            _sizeRow(context, context.l10n.stTimings, context.l10n.stTimingsSub,
                _timingsBytes, key: 'timings', onRemove: () async {
              await AyahAudio.instance.deleteTimings();
              await _load();
            }),
          ],
          const SizedBox(height: 14),
          Text(context.l10n.tunaijiDownloadNote,
              style: uiStyle(context, size: 12, color: pal(context).ink3)
                  .copyWith(height: 1.4)),
          const SizedBox(height: 10),
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(AppIcons.sync, size: 15, color: pal(context).ink3),
            const SizedBox(width: 6),
            Expanded(
                child: Text(context.l10n.complianceNote,
                    style: uiStyle(context, size: 11.5, color: pal(context).ink3))),
          ]),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _busy
                  ? null
                  : () async {
                      await refreshStaleQuranCache();
                      await _load();
                      if (!context.mounted) return;
                      _snack(context.l10n.checkedForUpdates);
                    },
              icon: const Icon(AppIcons.reset, size: 18),
              label: Text(context.l10n.checkForUpdates),
            ),
          ),
        ]),
      );

  Widget _categoryRow(BuildContext context, String kind) {
    final name = _nameFor(kind);
    final bytes = _bytesFor(kind);
    return Row(children: [
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(name, style: uiStyle(context, size: 14.5, weight: FontWeight.w700)),
          Text(formatBytes(bytes),
              style: uiStyle(context, size: 12, color: pal(context).ink3)),
        ]),
      ),
      if (bytes > 0)
        IconButton(
          tooltip: context.l10n.deleteAllFor(name),
          onPressed: _busy ? null : () => _deleteAllFor(kind),
          icon: Icon(AppIcons.delete, color: pal(context).red),
        ),
      OutlinedButton.icon(
        onPressed: _busy ? null : () => _downloadAll(kind),
        icon: const Icon(AppIcons.download, size: 16),
        label: Text(context.l10n.downloadAll),
      ),
    ]);
  }

  Widget _surahRow(BuildContext context, SurahMeta m) => QCard(
        margin: const EdgeInsets.only(bottom: 8),
        radius: 16,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        child: Row(children: [
          Container(
            width: 34, height: 34,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: pal(context).accSoft,
              borderRadius: BorderRadius.circular(11),
            ),
            child: Text('${m.n}',
                style: uiStyle(context,
                    size: 12, weight: FontWeight.w800, color: pal(context).accInk)),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(m.tname,
                  style: uiStyle(context, size: 14, weight: FontWeight.w700)),
              Text(
                  context.l10n.typeAyat(
                      m.type == 'meccan' ? context.l10n.meccan : context.l10n.medinan,
                      m.ayahs),
                  style: uiStyle(context, size: 11.5, color: pal(context).ink3)),
            ]),
          ),
          _statusChip(context, 'alafasy', m),
          _statusChip(context, 'husary', m),
          _statusChip(context, 'wbw', m),
        ]),
      );

  Widget _statusChip(BuildContext context, String kind, SurahMeta m) {
    final key = '$kind:${m.n}';
    final active = _activeKey == key;
    final state = _statesFor(kind)[m.n] ?? DlState.none;
    final label = kind == 'wbw' ? 'W' : (kind == 'alafasy' ? 'A' : 'Ḥ');
    final name = _nameFor(kind);

    if (active) {
      return SizedBox(
        width: 34, height: 34,
        child: Center(
          child: SizedBox(
            width: 20, height: 20,
            child: CircularProgressIndicator(
                strokeWidth: 2.2,
                color: pal(context).acc,
                value: _activeTotal > 0 ? _activeDone / _activeTotal : null),
          ),
        ),
      );
    }

    final (icon, color) = switch (state) {
      DlState.full => (AppIcons.check, AppColors.ok),
      DlState.partial => (AppIcons.partial, pal(context).acc),
      DlState.none => (AppIcons.download, pal(context).ink3),
    };
    final stateLabel = switch (state) {
      DlState.full => context.l10n.downloadedFull,
      DlState.partial => context.l10n.downloadedPartial,
      DlState.none => context.l10n.notDownloaded,
    };

    return Tooltip(
      message: '$name ($label) · $stateLabel',
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: _busy
            ? null
            : () => state == DlState.full
                ? _deleteOne(kind, m)
                : _downloadOne(kind, m),
        child: SizedBox(
          width: 34, height: 34,
          child: Icon(icon, size: 19, color: color),
        ),
      ),
    );
  }

  // ── the rest of what's stored

  int get _total =>
      _alafasyBytes +
      _husaryBytes +
      _wbwBytes +
      _tunaijiBytes +
      _timingsBytes +
      _packs.values.fold<int>(0, (a, b) => a + b) +
      _leftoverBytes +
      _model.values.fold<int>(0, (a, b) => a + b) +
      _recordingsBytes;

  Widget _cardTitle(BuildContext context, String t) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Text(t, style: uiStyle(context, size: 16, weight: FontWeight.w800)),
      );

  Widget _totalCard(BuildContext context) => QCard(
        key: const ValueKey('storage-total'),
        margin: const EdgeInsets.only(bottom: 14),
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(context.l10n.stTotal(formatBytes(_total)),
              style: uiStyle(context, size: 17, weight: FontWeight.w800)),
          const SizedBox(height: 6),
          Text(context.l10n.setStorageSub,
              style: uiStyle(context, size: 13, color: pal(context).ink2, height: 1.45)),
        ]),
      );

  /// A thing kept: its name, a note, its size, and Remove (asked first).
  Widget _sizeRow(BuildContext context, String name, String? note, int bytes,
      {required String key, Future<void> Function()? onRemove, Widget? extra}) {
    final p = pal(context);
    return Row(key: ValueKey('storage-$key'), children: [
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(name, style: uiStyle(context, size: 14.5, weight: FontWeight.w700)),
          Text(note == null ? formatBytes(bytes) : '${formatBytes(bytes)} · $note',
              style: uiStyle(context, size: 12, color: p.ink3)),
        ]),
      ),
      ?extra,
      if (onRemove != null)
        IconButton(
          key: ValueKey('storage-remove-$key'),
          tooltip: '${context.l10n.mkRemove} — $name',
          onPressed: _busy ? null : () => _confirmRemove(name, onRemove),
          icon: Icon(AppIcons.delete, color: p.red),
        ),
    ]);
  }

  Future<void> _confirmRemove(String name, Future<void> Function() remove) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(context.l10n.stRemoveAsk(name)),
        content: Text(context.l10n.stRemoveBody),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(context.l10n.cancel)),
          FilledButton(
              key: const ValueKey('storage-remove-yes'),
              style: FilledButton.styleFrom(backgroundColor: AppColors.bad),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(context.l10n.mkRemove)),
        ],
      ),
    );
    if (ok != true) return;
    await remove();
    await _load();
  }

  /// A muṣḥaf removed: the one open goes back to the Madani font's.
  Future<void> _removePack(String script) async {
    await PackInstall.remove(script);
    OriginalAtlas.reset();
    if (!mounted) return;
    final s = SettingsScope.of(context);
    if (s.mushafScript == script) s.update(() => s.mushafScript = 'uthmani');
  }

  Future<void> _removeLeftovers() async {
    final root = PackInstall.root;
    if (root == null || PackUpdates.instance.updating != null) return;
    for (final d in Directory(root).listSync()) {
      final n = d.uri.pathSegments.where((e) => e.isNotEmpty).last;
      if (d is Directory && (n == '.downloads' || n.startsWith('.unpack-'))) {
        try {
          await d.delete(recursive: true);
        } catch (_) {}
      }
    }
  }

  Widget _mushafCard(BuildContext context) {
    final l = context.l10n;
    final p = pal(context);
    final updates = PackUpdates.instance;
    return ListenableBuilder(
      listenable: updates,
      builder: (context, _) => QCard(
        key: const ValueKey('storage-mushafs'),
        margin: const EdgeInsets.only(bottom: 14),
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          _cardTitle(context, l.stMushafs),
          if (_packs.isEmpty && _linked.isEmpty)
            Text(l.stNoMushafs, style: uiStyle(context, size: 13, color: p.ink3)),
          for (final (i, e) in _packs.entries.indexed) ...[
            if (i > 0) const Divider(height: 26),
            _sizeRow(
              context,
              mushafEditionName(l, e.key),
              [
                for (final t in PackInstall.installedTiers(e.key).keys)
                  t == OriginalTier.high ? l.packHigh : l.packLow
              ].join(', '),
              e.value,
              key: 'pack-${e.key}',
              onRemove: () => _removePack(e.key),
              extra: switch (updates.available[e.key]) {
                null => null,
                final u when updates.updating == u.edition => SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(
                        strokeWidth: 2.4,
                        color: p.acc,
                        value: updates.progress == 0 ? null : updates.progress)),
                final u => TextButton(
                    key: ValueKey('storage-update-${u.edition}'),
                    onPressed: updates.updating == null
                        ? () async {
                            try {
                              await updates.install(u);
                            } catch (_) {
                              _snack(l.followNetError);
                            }
                            await _load();
                          }
                        : null,
                    child: Text(l.packUpdate)),
              },
            ),
          ],
          for (final script in _linked) ...[
            if (_packs.isNotEmpty || script != _linked.first) const Divider(height: 26),
            Row(key: ValueKey('storage-linked-$script'), children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(mushafEditionName(l, script),
                      style: uiStyle(context, size: 14.5, weight: FontWeight.w700)),
                  Text(l.stLinked, style: uiStyle(context, size: 12, color: p.ink3)),
                ]),
              ),
              Icon(Icons.folder_open_rounded, size: 20, color: p.ink3),
            ]),
          ],
          if (_leftoverBytes > 0) ...[
            const Divider(height: 26),
            _sizeRow(context, l.stLeftovers, null, _leftoverBytes,
                key: 'leftovers', onRemove: _removeLeftovers),
          ],
        ]),
      ),
    );
  }

  /// The listening model and Follow's recordings (where Follow works), then
  /// the heading of the sūrah list.
  Widget _listeningAndHeader(BuildContext context) {
    final l = context.l10n;
    final s = SettingsScope.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (kFollowSupported && (_model.isNotEmpty || _recordingsBytes > 0))
        QCard(
          key: const ValueKey('storage-listening'),
          margin: const EdgeInsets.only(bottom: 14),
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            _cardTitle(context, l.stListening),
            for (final (i, e) in _model.entries.indexed) ...[
              if (i > 0) const Divider(height: 26),
              _sizeRow(
                context,
                e.key == FollowTier.high ? l.packHigh : l.packLow,
                l.stListeningSub,
                e.value,
                key: 'model-${e.key.name}',
                // Nothing may be using it: Follow stops first.
                onRemove: () async {
                  if (FollowSession.instance.active) await FollowSession.instance.stop();
                  await FollowModel.remove(e.key);
                  if (s.followTier == e.key.name) s.update(() => s.followTier = null);
                },
              ),
            ],
            if (_recordingsBytes > 0) ...[
              if (_model.isNotEmpty) const Divider(height: 26),
              _sizeRow(context, l.stRecordings, null, _recordingsBytes,
                  key: 'recordings', onRemove: FollowRecordings.deleteAll),
            ],
          ]),
        ),
      Padding(
        padding: const EdgeInsets.fromLTRB(4, 4, 4, 10),
        child: Text(l.stBySurah,
            style: uiStyle(context, size: 13, weight: FontWeight.w700, color: pal(context).ink3)),
      ),
    ]);
  }
}

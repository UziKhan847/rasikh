import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:qiraah_ui/responsive.dart' show isDesktopPlatform;

import '../../core/l10n.dart';
import '../../core/mushaf_edition.dart';
import '../../core/packs/pack_catalog.dart';
import '../../core/packs/pack_install.dart';
import '../../core/packs/pack_updates.dart';
import '../../core/verified_download.dart' show DownloadCancelled;
import '../../core/settings.dart';
import '../../core/theme.dart';
import '../../data/mushaf.dart' show kOldMadani;
import '../../data/original/mushaf_packs.dart';
import '../../data/original/original_atlas.dart' show OriginalAtlas;
import '../../ui/app_icons.dart';
import '../../ui/tool_popover.dart';
import 'pack_sheet.dart';

/// Chooses the muṣḥaf: Generated (New Madani, Indo-Pak) or Original (Old
/// and New Madani, Indo-Pak). A
/// printed one whose files aren't here asks for them first ([ensureMushafPack]).
class MushafEditionPicker extends StatefulWidget {
  final String value;
  final ValueChanged<String> onChanged;
  const MushafEditionPicker({super.key, required this.value, required this.onChanged});

  @override
  State<MushafEditionPicker> createState() => _MushafEditionPickerState();
}

class _MushafEditionPickerState extends State<MushafEditionPicker> {
  String get value => widget.value;
  ValueChanged<String> get onChanged => widget.onChanged;
  final _updates = PackUpdates.instance;
  Completer<void>? _cancel;
  String? _failed;

  @override
  void initState() {
    super.initState();
    _updates.addListener(_changed);
    // Opening the picker looks again (a few minutes apart at most).
    _updates.check(maxAge: const Duration(minutes: 5));
  }

  @override
  void dispose() {
    _updates.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _update(PackUpdate u) async {
    final l = context.l10n;
    final name = mushafEditionName(l, u.edition);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final cancel = _cancel = Completer<void>();
    setState(() => _failed = null);
    try {
      await _updates.install(u, cancel: cancel.future);
      messenger?.showSnackBar(SnackBar(content: Text(l.packUpdated(name))));
    } on DownloadCancelled {
      // Left as it was.
    } catch (e) {
      debugPrint('pack update: $e');
      if (mounted) setState(() => _failed = l.followNetError);
    } finally {
      _cancel = null;
    }
  }

  /// The updates waiting, each a row: what it is, and Update (or how far,
  /// and Cancel).
  Widget _updateRows(BuildContext context) {
    final l = context.l10n;
    final p = pal(context);
    final rows = [
      for (final u in _updates.available.values)
        Padding(
          key: ValueKey('pack-update-${u.edition}'),
          padding: const EdgeInsets.only(top: 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              Icon(AppIcons.download, size: 18, color: u.required ? p.red : p.acc),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${mushafEditionName(l, u.edition)} · '
                  '${u.required ? l.packUpdateNeeded((u.bytes / 1e6).round()) : l.packUpdateRow((u.bytes / 1e6).round())}',
                  style: uiStyle(context, size: 13, color: p.ink2),
                ),
              ),
              if (_updates.updating == u.edition)
                TextButton(onPressed: () => _cancel?.complete(), child: Text(l.cancel))
              else
                TextButton(
                  key: ValueKey('pack-update-go-${u.edition}'),
                  onPressed: _updates.updating == null ? () => _update(u) : null,
                  child: Text(l.packUpdate),
                ),
            ]),
            if (_updates.updating == u.edition)
              LinearProgressIndicator(value: _updates.progress == 0 ? null : _updates.progress),
          ]),
        ),
      if (_failed != null)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(_failed!, style: uiStyle(context, size: 12.5, color: p.red)),
        ),
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: rows);
  }

  Future<void> _pick(BuildContext context, String script) async {
    if (!await ensureMushafPack(context, script)) return;
    if (context.mounted) onChanged(script);
  }

  /// A print, held: Old Madani's āyah circle, and (desktop, with a folder)
  /// where its files are. Nothing to show: nothing opens.
  void _options(BuildContext anchor, String script) {
    final s = SettingsScope.of(anchor);
    final circle = script == kOldMadani;
    final downloaded = MushafPacks.isDownloaded(script);
    final hasDir = isDesktopPlatform() && MushafPacks.dirOf(script) != null && !downloaded;
    if (!circle && !hasDir && !downloaded) return;
    showToolPopover<void>(anchor, anchor: anchor, side: AxisDirection.up, builder: (pop) {
      final l = pop.l10n;
      Widget row(String id, String label) => ListTile(
            dense: true,
            title: Text(label, style: uiStyle(pop, size: 14.5, weight: FontWeight.w700)),
            trailing: s.oldMadaniCircle == id
                ? Icon(AppIcons.check, size: 18, color: pal(pop).acc)
                : null,
            onTap: () {
              Navigator.pop(pop);
              s.update(() => s.oldMadaniCircle = id);
              _pick(anchor, kOldMadani);
            },
          );
      return Column(mainAxisSize: MainAxisSize.min, children: [
        if (circle) ...[
          row('modern', l.edCircleModern),
          row('classic', l.edCircleClassic),
        ],
        // Downloaded: removed (the space back).
        if (downloaded) ...[
          if (circle) const Divider(height: 8),
          ListTile(
            key: const ValueKey('pack-remove'),
            dense: true,
            leading: const Icon(Icons.delete_outline, size: 20),
            title: Text(l.packRemove),
            onTap: () async {
              Navigator.pop(pop);
              await PackInstall.remove(script);
              OriginalAtlas.reset();
              if (value == script) onChanged('uthmani');
            },
          ),
        ],
        // Where its files are: another folder, or none.
        if (hasDir) ...[
          if (circle) const Divider(height: 8),
          ListTile(
            dense: true,
            leading: const Icon(Icons.folder_open_rounded, size: 20),
            title: Text(l.packChangeFolder),
            onTap: () async {
              Navigator.pop(pop);
              if (await choosePackFolder(anchor, script) && anchor.mounted) {
                onChanged(script);
              }
            },
          ),
          ListTile(
            dense: true,
            leading: const Icon(Icons.folder_off_outlined, size: 20),
            title: Text(l.packForgetFolder),
            onTap: () {
              Navigator.pop(pop);
              forgetPackFolder(anchor, script);
              if (value == script) onChanged('uthmani');
            },
          ),
        ],
      ]);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    Widget group(String label, List<MushafEdition> editions) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 8, 4, 6),
              child: Text(label,
                  style: uiStyle(context,
                      size: 12.5, weight: FontWeight.w700, color: pal(context).ink3)),
            ),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final e in editions)
                Builder(builder: (chip) {
                  // A print whose files aren't here, where there's no way yet
                  // to get them (a phone: no folder, no download yet): greyed
                  // out and saying so, not a prompt with nothing to press.
                  final unreachable = MushafPacks.scripts.contains(e.script) &&
                      !isDesktopPlatform() &&
                      !PackCatalog.configured &&
                      e.script != value &&
                      !MushafPacks.available(e.script!);
                  final update = e.script == null ? null : _updates.of(e.script!);
                  final option = ChoiceChip(
                    key: update == null ? null : ValueKey('edition-update-${e.script}'),
                    label: update == null
                        ? Text(e.name(l))
                        : Row(mainAxisSize: MainAxisSize.min, children: [
                            Text(e.name(l)),
                            const SizedBox(width: 6),
                            // An update waiting: a dot.
                            Container(
                              width: 7,
                              height: 7,
                              decoration: BoxDecoration(
                                  color: update.required ? pal(context).red : pal(context).acc,
                                  shape: BoxShape.circle),
                            ),
                          ]),
                    selected: e.script == value,
                    showCheckmark: false,
                    onSelected: mushafEditionOn(e) && !unreachable
                        ? (_) => _pick(chip, e.script!)
                        : null,
                  );
                  if (unreachable) {
                    return Tooltip(
                      key: ValueKey('edition-soon-${e.script}'),
                      message: l.packSoon,
                      triggerMode: TooltipTriggerMode.tap,
                      child: option,
                    );
                  }
                  if (!MushafPacks.scripts.contains(e.script)) return option;
                  // A print, held: its options.
                  return GestureDetector(
                    onLongPress: () => _options(chip, e.script!),
                    onSecondaryTap: () => _options(chip, e.script!),
                    child: option,
                  );
                }),
            ]),
          ],
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        group(l.edGenerated, kGeneratedEditions),
        const SizedBox(height: 4),
        group(l.edOriginal, kOriginalEditions),
        _updateRows(context),
      ],
    );
  }
}

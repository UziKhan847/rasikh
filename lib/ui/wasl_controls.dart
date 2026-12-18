import 'package:material_ui/material_ui.dart';

import '../core/l10n.dart';
import '../core/settings.dart';
import 'kit.dart';

/// The connection arrows' levels (see [AppSettings.waslLevel]), to pick from.
List<(int, String, IconData?)> waslLevels(AppLocalizations l) =>
    [(0, l.hzOff, null), (1, l.waslBetween, null), (2, l.waslAll, null)];

/// The arrows' button: off, between words, all, off; and says which.
void nextWaslLevel(BuildContext context, AppSettings s) {
  s.update(() => s.waslLevel = (s.waslLevel + 1) % 3);
  final l = context.l10n;
  showQToast(context, '${l.waslArrows}: ${waslLevels(l)[s.waslLevel].$2}');
}

class WaslLevelPicker extends StatelessWidget {
  final AppSettings settings;
  const WaslLevelPicker(this.settings, {super.key});

  @override
  Widget build(BuildContext context) => QSegmented<int>(
        key: const ValueKey('wasl-level'),
        expand: false,
        options: waslLevels(context.l10n),
        value: settings.waslLevel,
        onChanged: (v) => settings.update(() => settings.waslLevel = v),
      );
}

/// The vowel to begin with on a ٱ, on or off.
class StartVowelRow extends StatelessWidget {
  final AppSettings settings;
  const StartVowelRow(this.settings, {super.key});

  @override
  Widget build(BuildContext context) => QRow(
        key: const ValueKey('start-vowels'),
        title: context.l10n.waslVowels,
        subtitle: context.l10n.waslVowelsSub,
        control: QSwitch(
          value: settings.waslVowels,
          onChanged: (v) => settings.update(() => settings.waslVowels = v),
        ),
      );
}

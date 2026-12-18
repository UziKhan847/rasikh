import 'package:material_ui/material_ui.dart';
import 'dart:ui' show Tristate;

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:rasikh/core/l10n.dart';
import 'package:rasikh/core/settings.dart';
import 'package:rasikh/screens/settings_screen.dart';
import 'package:rasikh/ui/kit.dart';

/// Settings: its sections, nothing that does nothing, rows one can use with
/// a tap anywhere or a screen reader; and a backup file checked before it's
/// restored.
Future<(AppSettings, ProgressStore)> _boot() async {
  SharedPreferences.setMockInitialValues({});
  final settings = AppSettings();
  final progress = ProgressStore();
  await settings.load();
  await progress.load();
  settings.desktopMode = 'off';
  return (settings, progress);
}

Widget _harness(AppSettings settings, ProgressStore progress, Widget child) =>
    SettingsScope(
      settings: settings,
      child: ProgressScope(
        progress: progress,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: child,
        ),
      ),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('the sections, in order, and no dead rows', (tester) async {
    final (settings, progress) = await _boot();
    await tester.pumpWidget(_harness(settings, progress, const SettingsScreen()));
    await tester.pumpAndSettle();
    final labels = [
      for (final w in tester.widgetList<QSectionLabel>(find.byType(QSectionLabel, skipOffstage: false)))
        w.text,
    ];
    for (final want in [
      'Books',
      'Appearance',
      'Muṣḥaf',
      'Reader',
      'Recitation & listening',
      'Downloads & storage',
      'Your data',
      'About',
    ]) {
      expect(labels, contains(want));
    }
    expect(labels.indexOf('Books'), lessThan(labels.indexOf('Appearance')));
    expect(labels.indexOf('Reader'), lessThan(labels.indexOf('Recitation & listening')));
    expect(find.text('Daily goal', skipOffstage: false), findsNothing);
    expect(find.text('Manage downloads', skipOffstage: false), findsNothing);
  });

  testWidgets('a tap anywhere on a switch row flips it', (tester) async {
    final (settings, progress) = await _boot();
    await tester.pumpWidget(_harness(settings, progress, const SettingsScreen()));
    await tester.pumpAndSettle();
    final row = find.byKey(const ValueKey('book-own-mushaf'));
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    final before = settings.bookMushafOwn;
    await tester.tap(find.text(tester.widget<QRow>(row).title));
    await tester.pumpAndSettle();
    expect(settings.bookMushafOwn, !before);
  });

  testWidgets('a switch row is one item to a screen reader', (tester) async {
    final handle = tester.ensureSemantics();
    final (settings, progress) = await _boot();
    await tester.pumpWidget(_harness(settings, progress, const SettingsScreen()));
    await tester.pumpAndSettle();
    final row = find.byKey(const ValueKey('book-own-mushaf'));
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    final node = tester.getSemantics(find.descendant(of: row, matching: find.byType(Switch)));
    final data = node.getSemanticsData();
    expect(data.label, contains(tester.widget<QRow>(row).title));
    expect(data.flagsCollection.isToggled, isNot(Tristate.none));
    handle.dispose();
  });

  testWidgets('a segmented choice says where it is, and which is chosen', (tester) async {
    final handle = tester.ensureSemantics();
    String v = 'b';
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, set) => QSegmented<String>(
            options: const [('a', 'Ay', null), ('b', 'Bee', null), ('c', 'Cee', null)],
            value: v,
            onChanged: (x) => set(() => v = x),
          ),
        ),
      ),
    ));
    expect(
      tester.getSemantics(find.text('Bee')),
      matchesSemantics(
        label: 'Bee',
        hint: '2 / 3',
        isButton: true,
        isSelected: true,
        hasSelectedState: true,
        isInMutuallyExclusiveGroup: true,
        hasTapAction: true,
        isFocusable: true,
        hasFocusAction: true,
      ),
    );
    await tester.tap(find.text('Cee'));
    await tester.pump();
    expect(v, 'c');
    handle.dispose();
  });

  test('a backup is checked before it is restored', () async {
    SharedPreferences.setMockInitialValues({});
    final s = AppSettings();
    await s.load();
    await s.save();
    final text = await BackupService.build(s, at: DateTime(2026, 12, 10));
    final info = BackupService.inspect(text)!;
    expect(info.at, DateTime(2026, 12, 10));
    expect(BackupService.fileName(DateTime(2026, 1, 2)), 'rasikh-backup-2026-01-02.json');
    expect(BackupService.inspect('{"type":"rasikh-books","books":[]}'), isNull);
    expect(BackupService.inspect('not json'), isNull);
    // An older backup, before they had a type: still one.
    expect(BackupService.inspect('{"settings":"{}"}'), isNotNull);

    final progress = ProgressStore();
    await progress.load();
    expect(await BackupService.restoreText('{"x":1}', s, progress), isFalse);
    expect(await BackupService.restoreText(text, s, progress), isTrue);
  });
}

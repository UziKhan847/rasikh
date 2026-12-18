import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:rasikh/core/l10n.dart';
import 'package:rasikh/core/settings.dart';
import 'package:rasikh/data/quran.dart';
import 'package:rasikh/screens/quran_screen.dart';

import 'shots/shots_test.dart' show loadFonts;
import 'test_support.dart';

/// The Reader: going to an āyah by its number, and a long āyah's buttons
/// held at the screen's foot while its card runs past it.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    mockAudioPlugins();
    await loadFonts();
    final metas = await QuranRepo.meta();
    await QuranRepo.ayahs(metas[1].n, 'uthmani', font: 'DigitalKhattV2');
    await QuranRepo.words(metas[1].n, 'uthmani', font: 'DigitalKhattV2');
  });

  Future<ProgressStore> pumpReader(WidgetTester tester, {Size size = const Size(430, 900)}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    useReducedMotion(tester);
    SharedPreferences.setMockInitialValues({});
    final s = AppSettings();
    final p = ProgressStore();
    await s.load();
    await p.load();
    s.onboarded = true;
    s.playerDock = 'hidden';
    final meta = (await QuranRepo.meta())[1];
    await tester.pumpWidget(
      SettingsScope(
        settings: s,
        child: ProgressScope(
          progress: p,
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            locale: const Locale('en'),
            home: SurahReaderScreen(meta: meta),
          ),
        ),
      ),
    );
    await settle(tester);
    return p;
  }

  testWidgets('go to an āyah: its number, Arabic digits too; one that isn\'t there said so',
      (tester) async {
    final p = await pumpReader(tester);
    Future<void> goTo(String what) async {
      await tester.tap(find.byKey(const ValueKey('goto-ayah')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const ValueKey('goto-ayah-field')), what);
      await tester.tap(find.byKey(const ValueKey('goto-ayah-go')));
      await settle(tester);
    }

    // Al-Baqarah has 286.
    await goTo('300');
    expect(find.text('No such āyah'), findsOneWidget);
    expect(find.byKey(const ValueKey('goto-ayah-field')), findsOneWidget, reason: 'still asking');
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    await goTo('٢٥٥');
    expect(find.byKey(const ValueKey('goto-ayah-field')), findsNothing);
    expect(p.lastRead, (2, 255));

    await goTo('2:40');
    expect(p.lastRead, (2, 40));

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('a long āyah running past the foot: its buttons held there', (tester) async {
    // Narrow and short: 2:282 (the longest āyah) runs well past the foot.
    await pumpReader(tester, size: const Size(360, 640));
    await tester.tap(find.byKey(const ValueKey('goto-ayah')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('goto-ayah-field')), '282');
    await tester.tap(find.byKey(const ValueKey('goto-ayah-go')));
    await settle(tester);
    // A little scroll so the bar looks again.
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -40));
    await settle(tester);
    final bar = find.byKey(const ValueKey('reader-sticky'));
    expect(bar, findsOneWidget);
    expect(find.descendant(of: bar, matching: find.text('2:282')), findsOneWidget);
    expect(find.byKey(const ValueKey('reader-sticky-recite')), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });
}

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump(const Duration(milliseconds: 50));
  }
}

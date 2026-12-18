import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:rasikh/core/bookmarks.dart';
import 'package:rasikh/core/l10n.dart';
import 'package:rasikh/core/settings.dart';
import 'package:rasikh/data/mushaf.dart';
import 'package:rasikh/data/quran.dart';
import 'package:rasikh/screens/mushaf_screen.dart';

import 'test_support.dart';

/// Two pages in view: B asks which to bookmark (the right page on the
/// right); one page: B bookmarks it straight away.
void main() {
  setUpAll(() async {
    mockAudioPlugins();
    await QuranRepo.meta();
    await MushafRepo.ensure('uthmani');
  });

  Future<ProgressStore> spread(WidgetTester tester, {required bool two}) async {
    tester.view.physicalSize = two ? const Size(1400, 800) : const Size(700, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final s = AppSettings();
    final p = ProgressStore();
    await s.load();
    await p.load();
    s
      ..onboarded = true
      ..toolHintSeen = true
      ..desktopMode = 'on';
    await tester.pumpWidget(SettingsScope(
      settings: s,
      child: ProgressScope(
        progress: p,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: const MushafPageScreen(home: true, startPage: 585, script: 'uthmani'),
        ),
      ),
    ));
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await tester.pump(const Duration(milliseconds: 80));
    }
    return p;
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
  }

  testWidgets('two pages: B asks; ← takes the left page, a click the right', (tester) async {
    final p = await spread(tester, two: true);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
    await tester.pumpAndSettle();
    expect(find.text('Bookmark which page?'), findsOneWidget);
    expect(find.text('Page 585'), findsOneWidget);
    expect(find.text('Page 586'), findsOneWidget);
    // The right page on the right.
    expect(tester.getCenter(find.byKey(const ValueKey('bookmark-which-right'))).dx,
        greaterThan(tester.getCenter(find.byKey(const ValueKey('bookmark-which-left'))).dx));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(p.isPageBookmarked('uthmani', 586), isTrue);
    expect(p.isPageBookmarked('uthmani', 585), isFalse);

    // Again: the left one says it's bookmarked; the right one, clicked.
    await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
    await tester.pumpAndSettle();
    expect(find.text('Remove bookmark'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('bookmark-which-right')));
    await tester.pumpAndSettle();
    expect(p.isPageBookmarked('uthmani', 585), isTrue);
    expect(p.isPageBookmarked('uthmani', 586), isTrue);
    await close(tester);
  });

  testWidgets('one page: B bookmarks it, nothing asked', (tester) async {
    final p = await spread(tester, two: false);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
    await tester.pumpAndSettle();
    expect(find.text('Bookmark which page?'), findsNothing);
    expect(p.isPageBookmarked('uthmani', 585), isTrue);
    await close(tester);
  });
}

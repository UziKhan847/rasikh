// The app in each muṣḥaf's colours (Settings → Appearance → Match the
// muṣḥaf), to PNGs for a visual check. Off by default; run with
//   flutter test test/shots/looks_shots_test.dart --dart-define=SHOTS=/some/dir
// The printed sets must be in assets/quran/ (they aren't in git).
@Tags(['shots'])
library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:rasikh/core/edition_theme.dart';
import 'package:rasikh/core/l10n.dart';
import 'package:rasikh/core/settings.dart';
import 'package:rasikh/data/mushaf.dart';
import 'package:rasikh/data/original/mushaf_packs.dart';
import 'package:rasikh/data/quran.dart';
import 'package:rasikh/main.dart';
import 'package:rasikh/screens/mushaf_screen.dart';
import 'package:rasikh/screens/settings_screen.dart';

import '../test_support.dart';
import 'shots_test.dart' show loadFonts;

const _out = String.fromEnvironment('SHOTS');

/// Each muṣḥaf with a look: its folder, the page shown, and whether its
/// tajwīd is on.
const _editions = <(String, String, String, int, bool)>[
  ('indopak', kIndoPakPrint, 'assets/quran/indopak_print', 3, false),
  ('bahraini', kBahrainiPrint, 'assets/quran/bahraini', 3, false),
  ('1405tajwid', kOldMadani, 'assets/quran/old_madani', 3, true),
];

void main() {
  if (_out.isEmpty) {
    test('shots are off (pass --dart-define=SHOTS=dir)', () {});
    return;
  }
  setUpAll(() async {
    mockAudioPlugins();
    await loadFonts();
    await QuranRepo.meta();
    await MushafRepo.ensure('uthmani');
  });
  tearDownAll(() => MushafPacks.debugDir = null);

  for (final (name, script, dir, page, tajwid) in _editions) {
    for (final theme in ['light', 'night']) {
      for (final match in [true, false]) {
        for (final (screen, build, w, h) in <(String, Widget Function(), double, double)>[
          ('home', () => const RootScreen(), 390, 844),
          ('mushaf', () => MushafPageScreen(startPage: page, script: script), 390, 844),
          ('settings', () => const SettingsScreen(), 390, 1500),
        ]) {
          // (Settings and home once without the look: what it was.)
          if (!match && screen == 'settings') continue;
          final shot = '${name}_${theme}_$screen${match ? '' : '_off'}';
          testWidgets(shot, (tester) async {
            if (!File('$dir/pages.json').existsSync()) return markTestSkipped('no $dir');
            MushafPacks.debugDir = dir;
            // (Real reading, outside the test's clock.)
            await tester.runAsync(() => MushafRepo.ensure(script));
            tester.view.physicalSize = Size(w, h);
            tester.view.devicePixelRatio = 1;
            addTearDown(tester.view.reset);
            SharedPreferences.setMockInitialValues({});
            final s = AppSettings();
            final p = ProgressStore();
            await s.load();
            await p.load();
            s
              ..onboarded = true
              ..appTheme = theme
              ..desktopMode = 'off'
              ..mushafScript = script
              ..mushafTajwid = tajwid
              ..matchMushaf = match;
            final key = GlobalKey();
            await tester.pumpWidget(SettingsScope(
              settings: s,
              child: ProgressScope(
                progress: p,
                child: MaterialApp(
                  debugShowCheckedModeBanner: false,
                  theme: appThemeFor(s),
                  localizationsDelegates: AppLocalizations.localizationsDelegates,
                  supportedLocales: AppLocalizations.supportedLocales,
                  locale: const Locale('en'),
                  home: RepaintBoundary(key: key, child: build()),
                ),
              ),
            ));
            // (The page's atlases decode for real: time for them.)
            for (var i = 0; i < 40; i++) {
              await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 150)));
              await tester.pump(const Duration(milliseconds: 100));
            }
            final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
            final bytes = await tester.runAsync(() async {
              final img = await boundary.toImage(pixelRatio: 1);
              final data = await img.toByteData(format: ui.ImageByteFormat.png);
              return data!.buffer.asUint8List();
            });
            File('$_out/$shot.png')
              ..createSync(recursive: true)
              ..writeAsBytesSync(bytes!);
            await tester.pumpWidget(const SizedBox());
            await tester.pump(const Duration(seconds: 1));
            shownMushaf.value = null;
          });
        }
      }
    }
  }
}

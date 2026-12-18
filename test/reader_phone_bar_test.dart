import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:rasikh/core/l10n.dart';
import 'package:rasikh/core/profiles.dart';
import 'package:rasikh/core/settings.dart';
import 'package:rasikh/core/theme.dart';
import 'package:rasikh/data/quran.dart';
import 'package:rasikh/screens/quran_screen.dart';
import 'package:rasikh/screens/reader/reader_host.dart';

import 'shots/shots_test.dart' show loadFonts;
import 'test_support.dart';

/// The Reader on a phone: the colours' and the arrows' toggles up beside the
/// account where there's room, and going to an āyah with the phone on its side.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final shot = GlobalKey();

  setUpAll(() async {
    mockAudioPlugins();
    await loadFonts();
    await QuranRepo.meta();
  });

  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 10; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await t.pump(const Duration(milliseconds: 60));
    }
  }

  /// A picture of it, where SHOTS says to put one.
  Future<void> picture(WidgetTester t, String name) async {
    final dir = Platform.environment['SHOTS'];
    if (dir == null) return;
    final b = shot.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await t.runAsync(() async {
      final img = await b.toImage(pixelRatio: 1.5);
      final data = await img.toByteData(format: ui.ImageByteFormat.png);
      File('$dir/$name.png').writeAsBytesSync(data!.buffer.asUint8List());
    });
  }

  Future<AppSettings> pump(WidgetTester t, Size size,
      {bool immersive = false, double top = 0, bool grid = false}) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    t.view.padding = FakeViewPadding(top: top);
    t.view.viewPadding = FakeViewPadding(top: top);
    addTearDown(t.view.reset);
    useReducedMotion(t);
    SharedPreferences.setMockInitialValues({});
    final s = AppSettings();
    final p = ProgressStore();
    await s.load();
    await p.load();
    s
      ..onboarded = true
      ..desktopMode = 'off'
      ..immersive = immersive
      ..wordByWord = grid;
    final profiles = ProfileStore();
    final meta = (await t.runAsync(QuranRepo.meta))![34];
    await t.pumpWidget(SettingsScope(
      settings: s,
      child: ProgressScope(
        progress: p,
        child: ProfileScope(
          profiles: profiles,
          child: RepaintBoundary(
            key: shot,
            child: Builder(
              builder: (context) => MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: buildTheme(SettingsScope.of(context)),
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                locale: const Locale('en'),
                home: SurahReaderScreen(
                  meta: meta,
                  link: ReaderLink(toPage: (p, [m = ViewMode.none]) {}, toVerses: (_, _) {}),
                ),
              ),
            ),
          ),
        ),
      ),
    ));
    await settle(t);
    return s;
  }

  Future<void> done(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 5));
  }

  const tajwid = ValueKey('tajwid-chip'), wasl = ValueKey('wasl-chip');

  for (final (name, size, immersive, top) in [
    ('immersive', const Size(412, 892), true, 48.0),
    ('landscape', const Size(845, 411), false, 24.0),
    ('landscape-small', const Size(640, 360), false, 24.0),
  ]) {
    testWidgets('$name: the toggles are up beside the account, not in the Aa row', (t) async {
      final s = await pump(t, size, immersive: immersive, top: top);
      final account = t.getRect(find.byKey(const ValueKey('profile-chip')));
      for (final k in [tajwid, wasl]) {
        final r = t.getRect(find.byKey(k));
        expect((r.center.dy - account.center.dy).abs(), lessThan(2));
        expect((r.center.dx - account.center.dx).abs(), lessThan(90));
      }
      final was = s.tajwidColors;
      await t.tap(find.byKey(tajwid));
      await settle(t);
      expect(s.tajwidColors, !was);
      await t.tap(find.byKey(wasl));
      await settle(t);
      expect(s.waslLevel, 1);
      await picture(t, name);
      await t.tap(find.text('Aa'));
      await settle(t);
      expect(find.byKey(const ValueKey('wasl-button')), findsNothing);
      await done(t);
    });
  }

  testWidgets('upright with the status bar: they stay in the Aa row', (t) async {
    await pump(t, const Size(412, 892), top: 48);
    expect(find.byKey(tajwid), findsNothing);
    await t.tap(find.text('Aa'));
    await settle(t);
    expect(find.byKey(const ValueKey('wasl-button')), findsOneWidget);
    await done(t);
  });

  testWidgets('the word grid: no arrows toggle', (t) async {
    await pump(t, const Size(845, 411), top: 24, grid: true);
    expect(find.byKey(tajwid), findsOneWidget);
    expect(find.byKey(wasl), findsNothing);
    await done(t);
  });

  testWidgets('going to an āyah on its side: the field whole above the keyboard', (t) async {
    await pump(t, const Size(845, 411), top: 24);
    await t.tap(find.byKey(const ValueKey('goto-ayah')));
    t.view.viewInsets = const FakeViewPadding(bottom: 190);
    await settle(t);
    await picture(t, 'goto');
    final field = find.byKey(const ValueKey('goto-ayah-field'));
    final go = find.byKey(const ValueKey('goto-ayah-go'));
    expect(t.getSize(field).height, greaterThanOrEqualTo(40));
    expect(t.getRect(go).bottom, lessThan(411 - 190));
    // Said so, and still whole.
    await t.enterText(field, '99');
    await t.tap(go);
    await settle(t);
    await picture(t, 'goto-error');
    expect(find.text('No such āyah'), findsOneWidget);
    expect(t.getRect(find.text('No such āyah')).bottom, lessThan(411 - 190));
    await t.enterText(field, '5');
    await t.tap(go);
    await settle(t);
    expect(field, findsNothing);
    await done(t);
  });
}

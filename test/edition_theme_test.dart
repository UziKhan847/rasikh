import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:rasikh/core/edition_theme.dart';
import 'package:rasikh/core/settings.dart';
import 'package:rasikh/core/theme.dart';
import 'package:rasikh/data/mushaf.dart';
import 'package:rasikh/ui/mark_style.dart';

double _contrast(Color a, Color b) {
  final x = a.computeLuminance(), y = b.computeLuminance();
  return (x > y ? x + .05 : y + .05) / (x > y ? y + .05 : x + .05);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppSettings s;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    s = AppSettings();
    await s.load();
    shownMushaf.value = null;
  });

  test('which muṣḥafs have a look, and when', () {
    expect(s.matchMushaf, isTrue, reason: 'on by default');
    expect(editionLookOf(s, kIndoPakPrint), EditionLook.indoPak);
    expect(editionLookOf(s, kBahrainiPrint), EditionLook.bahraini);
    expect(editionLookOf(s, kOldMadani), isNull, reason: '1405 without its tajwīd: as now');
    s.mushafTajwid = true;
    expect(editionLookOf(s, kOldMadani), EditionLook.tajwid1405);
    for (final other in ['uthmani', 'indopak', kNewMadaniPrint]) {
      expect(editionLookOf(s, other), isNull, reason: other);
    }
    // The Mono theme stays mono; the switch off, nothing.
    s.appTheme = 'mono';
    expect(editionLookOf(s, kBahrainiPrint), isNull);
    s.appTheme = 'light';
    s.matchMushaf = false;
    expect(editionLookOf(s, kIndoPakPrint), isNull);
    expect(editionPalette(s.theme, null), same(paletteOf(AppTheme.light)));
  });

  test('every look\'s accent reads on its surfaces, light and dark', () {
    for (final theme in [AppTheme.light, AppTheme.night, AppTheme.oled]) {
      for (final look in EditionLook.values) {
        final p = editionPalette(theme, look);
        expect(p.isDark, theme != AppTheme.light, reason: 'the theme keeps light or dark');
        for (final surface in [p.bg, p.card]) {
          expect(_contrast(p.acc, surface), greaterThanOrEqualTo(4.5), reason: '$theme $look acc');
          expect(_contrast(p.ink, surface), greaterThanOrEqualTo(4.5), reason: '$theme $look ink');
        }
        expect(_contrast(const Color(0xFFFFFFFF), p.accBg), greaterThanOrEqualTo(4.5),
            reason: '$theme $look: white on its buttons');
      }
    }
  });

  test('the Indo-Pak look is greys only; the others keep the theme\'s surfaces', () {
    bool grey(Color c) => (c.r - c.g).abs() < .01 && (c.g - c.b).abs() < .01;
    for (final theme in [AppTheme.light, AppTheme.night, AppTheme.oled]) {
      final p = editionPalette(theme, EditionLook.indoPak);
      for (final c in [p.bg, p.card, p.acc, p.accBg, p.accSoft, p.hero, p.hl, p.line]) {
        expect(grey(c), isTrue, reason: '$theme $c');
      }
      expect(p.theme, AppTheme.mono, reason: 'tinted tiles go grey too');
      final b = editionPalette(theme, EditionLook.bahraini), base = paletteOf(theme);
      expect((b.bg, b.card, b.ink), (base.bg, base.card, base.ink));
      expect(b.acc, isNot(base.acc));
    }
  });

  test('the muṣḥaf\'s paper: Indo-Pak mono, 1405 black ornaments, Bahrainy gold', () {
    final indo = mushafPaperOf(s, kIndoPakPrint);
    expect(indo.mono, isTrue);
    expect(indo.frame, indo.ink, reason: 'its lanterns black');
    const white = Color(0xFFFFFFFF);
    expect((indo.paper, indo.bg), (white, white), reason: 'pure white, as printed');
    expect(mushafPaperOf(s, 'indopak').paper, white, reason: 'the Indo-Pak text too');
    s.appTheme = 'mono';
    expect(mushafPaperOf(s, kIndoPakPrint).paper, white, reason: 'in the Mono theme too');
    s.appTheme = 'light';
    s.mushafTajwid = true;
    final madani = mushafPaperOf(s, kOldMadani);
    expect(madani.frame, madani.ink, reason: 'the print\'s black ink');
    expect(madani.frameInk, madani.ink);
    expect(mushafPaperOf(s, kOldMadani), same(madani), reason: 'kept: the page memo compares it');
    expect(mushafPaperOf(s, kBahrainiPrint).frame, const Color(0xFFB09060));
    // Off: the ornaments chosen, as before.
    s.matchMushaf = false;
    final chosen = ornamentColours(s.styleFor(kOldMadani).ornament, dark: false).art;
    expect(mushafPaperOf(s, kOldMadani).frame, chosen);
    expect(mushafPaperOf(s, kIndoPakPrint).mono, isFalse);
    // Night: the Indo-Pak's dark mono paper.
    s
      ..matchMushaf = true
      ..appTheme = 'night';
    expect(mushafPaperOf(s, kIndoPakPrint).id, 'night_mono');
  });

  test('the marks keep their colours in every look, on the page too', () {
    s.mushafTajwid = true;
    for (final theme in ['light', 'night', 'oled']) {
      s.appTheme = theme;
      final base = markPaletteFor(paletteOf(s.theme));
      for (final look in EditionLook.values) {
        expect(markPaletteFor(editionPalette(s.theme, look)).solid, base.solid, reason: '$theme $look');
      }
      for (final script in [kIndoPakPrint, kBahrainiPrint, kOldMadani]) {
        final p = markPaletteForPaper(mushafPaperOf(s, script));
        expect(p.mono, isFalse, reason: '$theme $script');
        expect(p.solid, base.solid, reason: '$theme $script');
      }
    }
  });

  test('the app\'s theme: the muṣḥaf read, or the one on screen', () {
    s.mushafScript = kIndoPakPrint;
    PaletteTheme of(ThemeData t) => t.extension<PaletteTheme>()!;
    expect(of(appThemeFor(s)).palette, same(editionPalette(AppTheme.light, EditionLook.indoPak)));
    expect(appThemeFor(s), same(appThemeFor(s)), reason: 'cached: no theme animation');
    // A book's own muṣḥaf on screen: its look while it's open.
    shownMushaf.value = kBahrainiPrint;
    expect(lookScript(s), kBahrainiPrint);
    expect(of(appThemeFor(s)).palette.acc, const Color(0xFF305070));
    shownMushaf.value = null;
    s.mushafScript = 'uthmani';
    expect(of(appThemeFor(s)).palette, same(paletteOf(AppTheme.light)));
  });
}

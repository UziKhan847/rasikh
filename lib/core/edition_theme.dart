import 'package:material_ui/material_ui.dart';
import 'package:qiraah_ui/theme.dart';

import '../data/mushaf.dart';
import 'settings.dart';

/// The app in the colours of the muṣḥaf read (Settings → Appearance → Match
/// the muṣḥaf), where the muṣḥaf has its own:
///
///  * the Indo-Pak print: black and white, as it's printed;
///  * Madani 1405 with its tajwīd colours: its deep blue, its gold, the
///    page's ornaments in its black ink;
///  * the Bahrainy print: its blue, gold and pale green.
///
/// Only the accent family and the muṣḥaf's ornaments change: the surfaces
/// stay the theme's (light or dark is still the theme's), the marks' and
/// the tajwīd's colours keep their meaning, and the page is as printed.
enum EditionLook { indoPak, tajwid1405, bahraini }

/// [script]'s look, or null: none of its own, Match the muṣḥaf off, or the
/// Mono theme (mono already). [theme]: in that theme, not the one chosen.
EditionLook? editionLookOf(AppSettings s, String script, {AppTheme? theme}) {
  if (!s.matchMushaf || (theme ?? s.theme) == AppTheme.mono) return null;
  return switch (script) {
    kIndoPakPrint => EditionLook.indoPak,
    kBahrainiPrint => EditionLook.bahraini,
    kOldMadani when s.mushafTajwid => EditionLook.tajwid1405,
    _ => null,
  };
}

/// The accent family of a look, light and dark.
typedef _Accent = ({
  Color acc, Color accBg, Color accSoft, Color accInk, Color hero, Color hl, Color sel, Color gold,
});

const _accents = <EditionLook, (_Accent, _Accent)>{
  // The print's tafkhīm blue, its madd gold.
  EditionLook.tajwid1405: (
    (
      acc: Color(0xFF006A94),
      accBg: Color(0xFF006A94),
      accSoft: Color(0xFFDDEEF5),
      accInk: Color(0xFF004C6B),
      hero: Color(0xFF0B3A50),
      hl: Color(0xFFD3E8F1),
      sel: Color(0xFFF5EBCB),
      gold: Color(0xFF8C6900),
    ),
    (
      acc: Color(0xFF63B9DF),
      accBg: Color(0xFF00719E),
      accSoft: Color(0xFF0F2B38),
      accInk: Color(0xFFA9DBF0),
      hero: Color(0xFF0B3A50),
      hl: Color(0xFF123B4D),
      sel: Color(0xFF3A3115),
      gold: Color(0xFFD9B23C),
    ),
  ),
  // The Bahrainy print's blue, its gold, its pale green.
  EditionLook.bahraini: (
    (
      acc: Color(0xFF305070),
      accBg: Color(0xFF305070),
      accSoft: Color(0xFFE2EAF1),
      accInk: Color(0xFF223B54),
      hero: Color(0xFF1E3650),
      hl: Color(0xFFDCE9D2),
      sel: Color(0xFFF1E6CE),
      gold: Color(0xFF85652A),
    ),
    (
      acc: Color(0xFF93B5D6),
      accBg: Color(0xFF3A6188),
      accSoft: Color(0xFF172634),
      accInk: Color(0xFFC4D9EE),
      hero: Color(0xFF1E3650),
      hl: Color(0xFF233826),
      sel: Color(0xFF3A3020),
      gold: Color(0xFFCBAA6C),
    ),
  ),
};

/// [c] as a grey of the same lightness.
Color _grey(Color c) {
  final l = (0.299 * c.r + 0.587 * c.g + 0.114 * c.b).clamp(0.0, 1.0);
  return Color.from(alpha: c.a, red: l, green: l, blue: l);
}

final _palettes = <String, Palette>{};

/// The app's palette: the theme's, in [look]'s colours.
Palette editionPalette(AppTheme theme, EditionLook? look) {
  final base = paletteOf(theme);
  if (look == null) return base;
  return _palettes.putIfAbsent('${theme.name}/${look.name}', () {
    if (look == EditionLook.indoPak) {
      // Light: the Mono theme's own; dark: the theme's, every colour grey
      // but the red (a wrong answer stays red).
      if (!base.isDark) return paletteOf(AppTheme.mono);
      final g = _grey;
      return base.copyWith(
        theme: AppTheme.mono,
        bg: g(base.bg), card: g(base.card), ink: g(base.ink), ink2: g(base.ink2),
        ink3: g(base.ink3), mut: g(base.mut), line: g(base.line), line2: g(base.line2),
        line3: g(base.line3), track: g(base.track), segOn: g(base.segOn), side: g(base.side),
        hover: g(base.hover), acc: const Color(0xFFD4D4D4), accBg: const Color(0xFF4A4A4A),
        accSoft: g(base.accSoft), accInk: const Color(0xFFEDEDED), hero: const Color(0xFF1C1C1C),
        dim: g(base.dim), sel: g(base.sel), outer: g(base.outer), ghost: g(base.ghost),
        hl: const Color(0xFF353535), gold: const Color(0xFFA8A8A8), paper: g(base.paper),
        paperInk: g(base.paperInk),
      );
    }
    final (light, dark) = _accents[look]!;
    final a = base.isDark ? dark : light;
    return base.copyWith(
      acc: a.acc, accBg: a.accBg, accSoft: a.accSoft, accInk: a.accInk,
      hero: a.hero, hl: a.hl, sel: a.sel, gold: a.gold,
    );
  });
}

/// The muṣḥaf on screen (a muṣḥaf screen's, while it's open): a book's own
/// muṣḥaf, unlike the one read, gives the app its look while it's open.
final shownMushaf = ValueNotifier<String?>(null);

/// The muṣḥaf whose look the app takes: the one on screen, else the one read.
String lookScript(AppSettings s) => shownMushaf.value ?? s.mushafScript;

/// The app's theme for [script] (by default [lookScript]).
ThemeData appThemeFor(AppSettings s, [String? script]) {
  final look = editionLookOf(s, script ?? lookScript(s));
  return buildTheme(s, palette: editionPalette(s.theme, look), key: look?.name ?? '');
}

/// The muṣḥaf's ornaments (its lanterns, the rail, its labels) in [look]:
/// the 1405's black ink, the Bahrainy's gold; null: as they are (the
/// Indo-Pak's paper is the mono one, see mushafPaperOf).
({Color art, Color text})? editionOrnament(EditionLook? look, {required bool dark, required Color ink}) =>
    switch (look) {
      EditionLook.tajwid1405 => (art: ink, text: ink),
      EditionLook.bahraini => dark
          ? (art: const Color(0xFFB59A62), text: const Color(0xFFD9BE8A))
          : (art: const Color(0xFFB09060), text: const Color(0xFF7A5C24)),
      _ => null,
    };

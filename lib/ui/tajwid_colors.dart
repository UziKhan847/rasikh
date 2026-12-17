import 'package:flutter/painting.dart';

import '../data/wasl.dart' show WaslLook;

/// Tajwīd rule colours, by rule index (see `QuranRepo.tajwid`): the
/// redesign's light set, or its night set on dark backgrounds. Shared by the
/// reader and the muṣḥaf.
List<Color> tajwidColorsForDark(bool dark) => dark ? _tjNight : _tjLight;

/// The connection arrows ([level]: see [WaslLook]) and the starting [vowels]
/// in [accent]; the letters passed over as tajwīd colours a silent letter.
/// Null: neither's on.
WaslLook? waslLook(Color accent,
        {required bool dark, required int level, required bool vowels}) =>
    level == 0 && !vowels
        ? null
        : (arrow: accent, silent: tajwidColorsForDark(dark)[13], level: level, vowels: vowels);

const _tjLight = <Color>[
  Color(0xFF1E8A86), // 0 ghunnah
  Color(0xFF1E8A86), // 1 idgham_g
  Color(0xFF6F8F8C), // 2 idgham_ng
  Color(0xFF3F7FC2), // 3 iqlab
  Color(0xFF2E9A7A), // 4 ikhfa
  Color(0xFF2E9A7A), // 5 ikhfa_shafawi
  Color(0xFF1E8A86), // 6 idgham_shafawi
  Color(0xFF2F6CA6), // 7 qalqalah
  Color(0xFFB4862C), // 8 madd2
  Color(0xFFC9682F), // 9 madd4 (muttasil)
  Color(0xFFC9682F), // 10 madd45 (munfasil)
  Color(0xFFB4483B), // 11 madd6 (lazim)
  Color(0xFFA7ABA3), // 12 shamsiyya
  Color(0xFFA7ABA3), // 13 silent
];

const _tjNight = <Color>[
  Color(0xFF5CC3BE),
  Color(0xFF5CC3BE),
  Color(0xFF8FB3AF),
  Color(0xFF8AB4E8),
  Color(0xFF6FCFAE),
  Color(0xFF6FCFAE),
  Color(0xFF5CC3BE),
  Color(0xFF7DAEDD),
  Color(0xFFD9AE55),
  Color(0xFFE39A62),
  Color(0xFFE39A62),
  Color(0xFFE07A6C),
  Color(0xFF5E6863),
  Color(0xFF5E6863),
];

/// Kept for callers outside the reader: the light set.
const tajwidRuleColors = _tjLight;

/// A printed muṣḥaf's own tajwīd colours (Madani 1405's tajwīd set), by its
/// layers 1..8: madd lāzim, madd wājib, madd jāʼiz, madd of 2, ghunnah /
/// ikhfāʼ, idghām / silent, tafkhīm, qalqalah. As measured on the print; on
/// a dark page, the same hues lighter.
List<Color> printTajwidColours(bool dark) => dark ? _printNight : _printLight;

const _printLight = <Color>[
  Color(0xFFB20062),
  Color(0xFFE6007E),
  Color(0xFFEF7D00),
  Color(0xFFCB9801),
  Color(0xFF00963F),
  Color(0xFFA8A8A6),
  Color(0xFF006A94),
  Color(0xFF009FE3),
];

final _printNight = [for (final c in _printLight) _lighter(c)];

/// [c]'s hue, light enough to read on a dark page.
Color _lighter(Color c) {
  final h = HSLColor.fromColor(c);
  return h.withLightness(h.lightness < .66 ? .66 : h.lightness).toColor();
}

/// The sūrah header's colours in the tajwīd print.
const kPrintHeaderGreen = Color(0xFF00963E);
const kPrintHeaderGold = Color(0xFFC2A035);

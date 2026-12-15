import 'package:flutter_test/flutter_test.dart';

import 'package:rasikh/data/mushaf_atlas.dart';
import 'package:rasikh/data/mushaf.dart';
import 'package:rasikh/data/quran.dart';

import 'test_support.dart';

/// The tajwīd data (tool/fix_tanwin_tajwid.py) and what the generated
/// muṣḥafs take from it (tool/mushaf_atlas/tajwid_letters.py): each letter
/// its own rule, as the Madani 1405 tajwīd print has them.
const _idghamG = 1, _idghamNg = 2, _iqlab = 3, _ikhfa = 4, _silent = 13;

final _letter = RegExp('[ء-غف-يٱ]');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final script in ['uthmani', 'indopak']) {
    test('$script: a nūn or mīm rule never spreads to the next word', () async {
      for (var s = 1; s <= 114; s++) {
        final ayahs = await QuranRepo.ayahs(s, script);
        final tajwid = await QuranRepo.tajwid(s, script);
        for (var v = 0; v < ayahs.length; v++) {
          for (final sp in tajwid[v].spans) {
            if (sp[2] < _idghamG || sp[2] > 6) continue;
            final t = ayahs[v].substring(sp[0], sp[1]);
            expect(t.contains(' '), isFalse, reason: '$s:${v + 1} "$t"');
            expect(_letter.allMatches(t).length, lessThanOrEqualTo(1),
                reason: '$s:${v + 1} "$t"');
          }
        }
      }
    });

    test('$script: the skipped nūn is silent, the letter after it is not',
        () async {
      final nun = RegExp('ن[ْۡ]? ([يولرم])');
      var seen = 0;
      for (var s = 1; s <= 114; s++) {
        final ayahs = await QuranRepo.ayahs(s, script);
        final tajwid = await QuranRepo.tajwid(s, script);
        for (var v = 0; v < ayahs.length; v++) {
          int? at(int i) {
            for (final sp in tajwid[v].spans) {
              if (sp[0] <= i && i < sp[1]) return sp[2];
            }
            return null;
          }

          for (final m in nun.allMatches(ayahs[v])) {
            // (The letter that takes it in has a shaddah, but for the few
            // where the nūn is sounded: يسٓ وَٱلۡقُرۡءَانِ and the like.)
            if (at(m.start) == null) continue;
            seen++;
            expect(at(m.start), _silent, reason: '$s:${v + 1}');
            final next = at(m.end - 1);
            expect(next, isNot(_silent), reason: '$s:${v + 1}');
            expect(next, isNot(_idghamNg), reason: '$s:${v + 1}');
            if ('يو'.contains(m[1]!)) {
              expect(next, _idghamG, reason: '$s:${v + 1}');
            }
          }
        }
      }
      expect(seen, greaterThan(1000));
    });
  }

  group('the generated muṣḥaf', () {
    setUpAll(() async {
      await QuranRepo.meta();
      await loadMushaf('uthmani');
    });

    /// The rule of each coloured glyph of the word [w] of āyah [v] on [page].
    Future<List<int>> glyphs(int page, int s, int v, int w) async {
      final atlas = MushafAtlas.of('uthmani')!;
      final lines = MushafRepo.pageSync('uthmani', page)!;
      var ayah = v - 1;
      for (var i = 1; i < s; i++) {
        ayah += (await QuranRepo.ayahs(i, 'uthmani')).length;
      }
      var tok = MushafRepo.pageTokens('uthmani', page).$1;
      for (final l in lines) {
        for (final x in l.words) {
          if (!x.isMarker && x.ayah == ayah && x.wordIdx == w) {
            return [
              for (var p = atlas.tajwidStart[tok]; p < atlas.tajwidStart[tok + 1]; p++)
                atlas.tajwidPairs[p * 2 + 1]
            ];
          }
          tok++;
        }
      }
      fail('no word $s:$v:$w on page $page');
    }

    Future<Set<int>> rules(int page, int s, int v, int w) async =>
        (await glyphs(page, s, v, w)).toSet();

    test('colours the signs a rule is about, not the word', () async {
      // 25:68 وَمَن يَفۡعَلۡ: the nūn skipped, the yāʾ with ghunnah.
      expect(await rules(366, 25, 68, 17), {_silent});
      expect(await rules(366, 25, 68, 18), {_idghamG});
      // 25:71 وَمَن تَابَ: ikhfāʾ on the nūn, none of it on the tāʾ.
      expect(await rules(366, 25, 71, 0), {_ikhfa});
      expect(await rules(366, 25, 71, 1), {8});
      // 25:70 غَفُورٗا رَّحِيمٗا: the tanwīn skipped, the rāʾ plain.
      expect(await rules(366, 25, 70, 14), {8, _silent});
      expect(await rules(366, 25, 70, 15), {8});
      // 2:10 أَلِيمُۢ بِمَا: iqlāb on the mīm, none of it on the bāʾ.
      expect(await rules(3, 2, 10, 8), {8, _iqlab});
      expect(await rules(3, 2, 10, 9), {8});
      // 2:113 وَهُمۡ: the wāw, not the hāʾ (a form the font doesn't pick itself).
      expect(await glyphs(18, 2, 113, 12), [_idghamG, _idghamG]);
    });
  });
}

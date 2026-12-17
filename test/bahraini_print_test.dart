import 'package:flutter_test/flutter_test.dart';

import 'package:rasikh/data/mushaf.dart';
import 'package:rasikh/data/original/mushaf_manifest_format.dart';
import 'package:rasikh/data/original/mushaf_packs.dart';
import 'package:rasikh/data/original/original_atlas.dart';
import 'package:rasikh/data/quran.dart';

import 'test_support.dart';

/// The Bahrainy muṣḥaf (ʿUthmān Ṭāhā's, after the 1422), drawn from its own
/// atlases: its āyah markers and banners in their own colours.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const dir = 'assets/quran/bahraini';

  tearDown(() {
    MushafPacks.dirs = {};
    OriginalAtlas.reset();
  });

  test('its folder is its own print, both tiers', () {
    expect(MushafPacks.editionAt(dir), kBahrainiPrint);
    expect(MushafPacks.check(dir, kBahrainiPrint).$1!.tiers,
        {OriginalTier.high, OriginalTier.low});
    expect(MushafPacks.check(dir, kNewMadaniPrint), (null, PackProblem.otherEdition));
    expect(isOriginalScript(kBahrainiPrint), isTrue);
    expect(hasPrintMargins(kBahrainiPrint), isFalse);
  });

  group('the print', () {
    late OriginalAtlas high, low;
    setUpAll(() async {
      mockAudioPlugins();
      await QuranRepo.meta();
      await MushafRepo.ensure('uthmani');
      await MushafRepo.ensure(kNewMadaniPrint);
      await MushafRepo.ensure(kBahrainiPrint);
    });
    setUp(() async {
      MushafPacks.dirs = {kBahrainiPrint: dir};
      high = await OriginalAtlas.open(kBahrainiPrint, OriginalTier.high);
      low = await OriginalAtlas.open(kBahrainiPrint, OriginalTier.low);
    });

    test('its scale: 5 and 3.2 px a PDF point', () {
      expect(high.pxPerMm, closeTo(14.173, .001));
      expect(low.pxPerMm, closeTo(9.071, .001));
      expect(high.hasColourShared, isTrue);
    });

    test('every token of the muṣḥaf has its place on its page, in both sets', () {
      for (final atlas in [high, low]) {
        var seen = 0;
        for (var p = 1; p <= 604; p++) {
          final d = atlas.dataOf(p);
          final (first, end) = MushafRepo.pageTokens(kBahrainiPrint, p);
          for (var t = first; t < end; t++) {
            expect(d.tokens[t], isNotNull, reason: '${atlas.tier} p.$p token $t');
            seen++;
          }
        }
        expect(seen, MushafRepo.tokenCount(kBahrainiPrint));
      }
    });

    test('the āyah markers and banner frames in their own colours, the digits in ink', () {
      var markers = 0, frames = 0, digits = 0, hizb = 0, sajdah = 0;
      for (var p = 1; p <= 604; p++) {
        final manifest = high.reader.page(p);
        final d = high.dataOf(p);
        for (final (i, q) in manifest.instances.indexed) {
          final kind = high.reader.shared[q.shared].kind;
          switch (kind) {
            case SharedKind.ayahFrame:
              markers++;
              expect(d.sharedInColour[i], 1);
            case SharedKind.border:
              frames++;
              expect(d.sharedInColour[i], 1);
            case SharedKind.digit:
              digits++;
              expect(d.sharedInColour[i], 0);
            // One shape each, in ink, on its āyah.
            case SharedKind.hizb:
              hizb++;
              expect(d.sharedInColour[i], 0);
              expect(d.sharedToken[i], greaterThanOrEqualTo(0), reason: 'p.$p');
            case SharedKind.sajdah:
              sajdah++;
              expect(d.sharedInColour[i], 0);
              expect(d.sharedToken[i], greaterThanOrEqualTo(0), reason: 'p.$p');
            default:
          }
        }
      }
      expect(markers, 6236);
      expect(frames, 114);
      expect(digits, 12932);
      expect(hizb, 196);
      expect(sajdah, 15);
    });

    test('a word is on one line: 13:37\'s بعد and ما, and all the rest', () {
      for (final atlas in [high, low]) {
        // (The tallest words are a little taller than a line.)
        final most = 13.476 * atlas.pxPerMm * 1.35;
        for (var p = 3; p <= 604; p++) {
          for (final r in atlas.reader.page(p).sprites) {
            if ((r.id >> 16) & 0xF == 0) {
              expect(r.height, lessThan(most), reason: '${atlas.tier} p.$p ${r.id}');
            }
          }
        }
      }
    });

    test('15 lines a page (the opening pages 8), each word on its line', () {
      for (var p = 3; p <= 604; p++) {
        expect(MushafRepo.pageSync(kBahrainiPrint, p)!.length, 15, reason: 'p.$p');
      }
      expect(MushafRepo.pageSync(kBahrainiPrint, 1)!.length, 8);
      for (var p = 1; p <= 604; p++) {
        final d = high.dataOf(p);
        final lines = MushafRepo.pageSync(kBahrainiPrint, p)!;
        for (final (row, line) in lines.indexed) {
          for (final w in line.words) {
            final t = MushafRepo.tokenOf(kBahrainiPrint, w.ayah, w.wordIdx);
            expect(d.tokens[t]!.row, row, reason: 'p.$p line $row');
          }
        }
      }
    });

    test('the 1422\'s words; no sūrah header left alone on a page\'s last line', () {
      expect(MushafRepo.tokensSync(kBahrainiPrint), MushafRepo.tokensSync('uthmani'));
      for (var p = 3; p <= 604; p++) {
        expect(MushafRepo.pageSync(kBahrainiPrint, p)!.last.kind, isNot(0), reason: 'p.$p');
      }
      // The 1422 has some (an-Nisāʼ's on 76): there the pages differ.
      final endsOnHeader = [
        for (var p = 3; p <= 604; p++)
          if (MushafRepo.pageSync(kNewMadaniPrint, p)!.last.kind == 0) p,
      ];
      expect(endsOnHeader, isNotEmpty);
    });
  });
}

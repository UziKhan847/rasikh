import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:rasikh/core/marks/word_ref.dart';
import 'package:rasikh/data/mushaf.dart';
import 'package:rasikh/data/quran.dart';
import 'package:rasikh/screens/mushaf/mushaf_line.dart';

import 'test_support.dart';

/// Reviewing a mark over several words: every one of them is in focus (its
/// strong ground and outline), not only the first.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the keys from first to last, without a ۝ between', () {
    const a = WordRef(2, 255, 3), b = WordRef(2, 256, 2);
    bool f(WordRef w) => MushafLineSpec.inFocus(w.key, a.key, b.key);
    expect(f(a), isTrue);
    expect(f(const WordRef(2, 255, 9)), isTrue);
    expect(f(const WordRef(2, 256, 1)), isTrue);
    expect(f(b), isTrue);
    expect(f(const WordRef(2, 255, 2)), isFalse);
    expect(f(const WordRef(2, 256, 3)), isFalse);
    // 2:256's ۝ is printed after its last word, past the mark.
    expect(f(const WordRef(2, 256, 0)), isFalse);
    // One word: that word alone.
    expect(MushafLineSpec.inFocus(a.key, a.key, -1), isTrue);
    expect(MushafLineSpec.inFocus(const WordRef(2, 255, 4).key, a.key, -1), isFalse);
  });

  test('on a line: each word of the span, and no other', () async {
    mockAudioPlugins();
    await QuranRepo.meta();
    await MushafRepo.ensure('uthmani');
    final line = MushafRepo.pageSync('uthmani', 2)!.firstWhere((l) => l.words.length > 4);
    final words = [for (final w in line.words) if (!w.isMarker) w];
    WordRef ref(MushafWord w) => WordRef.fromGlobal(w.ayah, w.wordIdx);
    final from = ref(words[1]), to = ref(words[3]);
    final spec = MushafLineSpec(
      script: 'uthmani',
      page: 2,
      index: 0,
      line: line,
      fontSize: 22,
      slotH: 40,
      targetW: 380,
      ink: const Color(0xFF000000),
      accent: const Color(0xFF00AA00),
      strongBg: const Color(0x3300AA00),
      verseBg: const Color(0x1100AA00),
      focus: from.key,
      focusTo: to.key,
    );
    expect([for (final w in words) spec.isFocus(w)],
        [for (var i = 0; i < words.length; i++) i >= 1 && i <= 3]);
  });
}

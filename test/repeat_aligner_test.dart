import 'package:flutter_test/flutter_test.dart';

import 'package:rasikh/core/follow/follow_text.dart';
import 'package:rasikh/core/follow/repeat_aligner.dart';
import 'package:rasikh/data/mushaf.dart';
import 'package:rasikh/data/quran.dart';

import 'test_support.dart';

/// Counting how many times a portion is said: the words come in overlapping
/// transcripts of the last few seconds, as the model gives them.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    mockAudioPlugins();
    await QuranRepo.meta();
    await MushafRepo.ensure('uthmani');
  });

  List<String> ayah(int s, int a) {
    final g = MushafRepo.globalAyahOf(s, a);
    return [
      for (var w = 0; w < MushafRepo.wordCount('uthmani', g); w++)
        FollowText.word(MushafRepo.wordText('uthmani', g, w)),
    ];
  }

  /// [said], a word each [pace] s ('' a silence), heard through a window of
  /// [window] s every .4 s; how many times, and the last progress.
  (int, List<int>) hear(RepeatAligner r, List<String> said,
      {double pace = .6, double window = 4}) {
    var t = .3;
    final words = <HeardWord>[];
    for (final w in said) {
      if (w.isNotEmpty) words.add(HeardWord(w, t, t + pace * .6));
      t += pace;
    }
    var n = 0;
    final at = <int>[];
    for (var now = .4; now < t + 2; now += .4) {
      final pause = now > t + .7;
      // (The model's times shake a little.)
      final shake = ((now * 10).round() % 3 - 1) * .02;
      for (final e in r.update([
        for (final w in words)
          if (w.start >= now - window && w.end <= now) HeardWord(w.text, w.start + shake, w.end + shake),
      ], now: now, pause: pause)) {
        switch (e) {
          case RepeatProgress(:final word):
            at.add(word);
          case RepeatSaid():
            n++;
        }
      }
    }
    return (n, at);
  }

  List<String> times(int n, List<String> w) => [for (var i = 0; i < n; i++) ...w];

  test('an āyah five times, with no pause: five; fast, and with a short window', () {
    final w = ayah(112, 1);
    expect(hear(RepeatAligner(w), times(5, w)).$1, 5);
    expect(hear(RepeatAligner(w), times(5, w), pace: .35).$1, 5);
    expect(hear(RepeatAligner(w), times(5, w), window: 3).$1, 5);
    expect(hear(RepeatAligner(w), times(1, w)).$1, 1);
  });

  test('its words come one by one, and from the start each round', () {
    final w = ayah(36, 31);
    final (n, at) = hear(RepeatAligner(w), times(2, w));
    expect(n, 2);
    expect(at.where((i) => i == 0), hasLength(2));
    expect(at.where((i) => i == w.length - 1), hasLength(2));
  });

  test('the longest āyah (2:282), twice', () {
    final w = ayah(2, 282);
    expect(w.length, greaterThan(120));
    expect(hear(RepeatAligner(w), times(2, w)).$1, 2);
  });

  test('part of an āyah, the whole āyah said: once each time', () {
    final w = ayah(36, 31);
    expect(hear(RepeatAligner(w.sublist(3, 6)), times(3, w)).$1, 3);
    expect(hear(RepeatAligner([w[3]]), times(3, w)).$1, 3);
  });

  test('back to the start half-way: one round, not two', () {
    final w = ayah(36, 31);
    expect(hear(RepeatAligner(w), [...w.take(6), ...w]).$1, 1);
    expect(hear(RepeatAligner(w), [...w.take(6), ...w.take(4)]).$1, 0);
  });

  test('a word missed, misheard, split or joined still counts', () {
    final w = ayah(36, 31);
    expect(hear(RepeatAligner(w), [...w]..removeAt(2)).$1, 1);
    expect(hear(RepeatAligner(w), [...w]..[4] = 'مالهم').$1, 1);
    final last = w.last;
    expect(
        hear(RepeatAligner(w),
            [...w.take(w.length - 1), last.substring(0, 2), last.substring(2)]).$1,
        1);
    expect(hear(RepeatAligner(w), [w[0] + w[1], ...w.skip(2)]).$1, 1);
  });

  test('other āyāt recited: never', () {
    final w = ayah(36, 31);
    expect(hear(RepeatAligner(w), [...ayah(67, 1), ...ayah(2, 255), ...ayah(36, 33)]).$1, 0);
    expect(hear(RepeatAligner(ayah(112, 1)), ayah(2, 255)).$1, 0);
  });

  group('a word by itself, pause to pause', () {
    RepeatEvent? last(List<RepeatEvent> e) => e.isEmpty ? null : e.last;
    List<RepeatEvent> say(RepeatAligner r, String heard, double at) => r.endUtterance(
        [if (heard.isNotEmpty) HeardWord(heard, at, at + .4)],
        now: at + .8);

    test('heard whole or roughly counts once; noise and other words don\'t', () {
      final r = RepeatAligner([FollowText.word('خَتَمَ')]);
      expect(r.short, isTrue);
      expect(say(r, 'ختم', 1).whereType<RepeatSaid>(), hasLength(1));
      expect(last(say(r, 'حتن', 3)), isA<RepeatSaid>());
      expect(say(r, '', 5), isEmpty);
      expect(say(r, 'والمستغفرين', 7), isEmpty);
      expect(say(r, 'قال', 9), isEmpty);
    });

    test('counted while still speaking isn\'t counted again at the pause', () {
      final r = RepeatAligner(['اهلكنا']);
      const w = HeardWord('اهلكنا', 1, 1.6);
      var n = 0;
      for (final now in [1.8, 2.2]) {
        n += r.update(const [w], now: now).whereType<RepeatSaid>().length;
      }
      expect(n, 1);
      expect(r.endUtterance(const [w], now: 2.6).whereType<RepeatSaid>(), isEmpty);
    });
  });
}

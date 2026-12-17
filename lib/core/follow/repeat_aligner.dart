import 'dart:math' as math;
import 'dart:typed_data';

import 'follow_text.dart';

/// A word of a transcript, bare ([FollowText.word]), and when it was said
/// (seconds since listening began: its first letter's and its last's).
class HeardWord {
  final String text;
  final double start, end;
  const HeardWord(this.text, this.start, this.end);

  @override
  String toString() => '$text@${start.toStringAsFixed(2)}-${end.toStringAsFixed(2)}';
}

sealed class RepeatEvent {
  const RepeatEvent();
}

/// This round has come to [word] (an index into the portion).
class RepeatProgress extends RepeatEvent {
  final int word;
  const RepeatProgress(this.word);
}

/// The portion was said once, to its end.
class RepeatSaid extends RepeatEvent {
  const RepeatSaid();
}

/// Counts how many times one portion (a word, a mark's words, an āyah) is
/// said. It knows only that portion: words around it are passed over, and
/// it never goes elsewhere.
///
/// Each transcript covers the last few seconds, so the same word comes in
/// many of them: a word is taken once, by when it was said ([_taken]).
/// The words taken are matched to the portion in order, as they come, a
/// word missed or misheard allowed for.
class RepeatAligner {
  /// The portion's words, bare.
  final List<String> words;

  /// Its letters, and how many up to each word's end.
  late final int _letters;
  late final Int32List _upTo;

  final _d = WordDistance();

  /// Up to when (seconds) words have been taken.
  double _taken;
  double get taken => _taken;

  /// The last word of the transcript before, waiting to be said whole.
  HeardWord? _waiting;

  // Matching, by the portion's word last matched + 1 (0: none yet): how
  // well, how many of its letters, how many of its words.
  late Float64List _score, _prevScore;
  late Int32List _len, _prevLen, _n, _prevN;
  String _before = '';
  int _at = -1;

  RepeatAligner(this.words, {double from = 0}) : _taken = from {
    _upTo = Int32List(words.length + 1);
    for (final (i, w) in words.indexed) {
      _upTo[i + 1] = _upTo[i] + w.length;
    }
    _letters = math.max(1, _upTo.last);
    _restart();
  }

  /// A word begins at least this long after the last one's end: one that
  /// doesn't is the same sound again.
  static const _gap = .05;

  /// Short portions must match closer: there's little else to go by.
  double get _threshold => _letters <= 4 ? .74 : (words.length <= 2 ? .66 : .6);

  void _restart() {
    final n = words.length + 1;
    _score = Float64List(n)..fillRange(1, n, -1);
    _prevScore = Float64List(n)..fillRange(1, n, -1);
    _len = Int32List(n);
    _prevLen = Int32List(n);
    _n = Int32List(n);
    _prevN = Int32List(n);
    _before = '';
    _at = -1;
  }

  /// The end of a transcript is still settling: a word this close to it
  /// (seconds) isn't taken yet.
  static const _settling = .5;

  /// One transcript, of the audio up to [now]; [pause]: they've stopped
  /// speaking, its last word is whole.
  List<RepeatEvent> update(List<HeardWord> hyp, {required double now, bool pause = false}) {
    final out = <RepeatEvent>[];
    for (final (i, w) in hyp.indexed) {
      if (w.text.isEmpty || w.start <= _taken + _gap) continue;
      // The last word may still be being said (a long madd): taken once
      // there's a word after it, a pause, or two transcripts give it as a
      // whole word of the portion.
      if (!pause && (i == hyp.length - 1 || w.end > now - _settling)) {
        if (i < hyp.length - 1) {
          _waiting = null;
          return out;
        }
        final was = _waiting;
        _waiting = w;
        final agreed = was != null &&
            was.text == w.text &&
            // (Where it ends moves on with a long madd.)
            (was.start - w.start).abs() < .2 &&
            words.any((x) => _d.similarity(w.text, x) >= .85);
        if (!agreed) return out;
      }
      _waiting = null;
      _taken = w.end;
      _take(w.text, out);
    }
    return out;
  }

  /// A word or two: each time it's said is best heard by itself, pause to
  /// pause ([endUtterance]); said over and over in one transcript, the model
  /// makes little of it.
  bool get short => words.length <= 2;

  /// Whether it's been said since they last paused.
  bool _saidNow = false;

  /// [short]: they've paused, and [hyp] is all they said since the last
  /// pause. If it hasn't been heard whole, something close to it is enough:
  /// the model hears a lone short word roughly (مِن as "مد").
  List<RepeatEvent> endUtterance(List<HeardWord> hyp, {required double now}) {
    final out = update(hyp, now: now, pause: true);
    if (!_saidNow && _roughly([for (final w in hyp) w.text].join())) {
      out
        ..add(RepeatProgress(words.length - 1))
        ..add(const RepeatSaid());
      _restart();
    }
    _saidNow = false;
    _waiting = null;
    _taken = math.max(_taken, now);
    return out;
  }

  /// Letters the model takes for one another in a lone word.
  static const _alike = {
    'خ': 'ح', 'ه': 'ح', 'ع': 'ح', 'غ': 'ح', //
    'ت': 'د', 'ط': 'د', 'ض': 'د', 'ن': 'م', 'ك': 'ق',
    'ص': 'س', 'ث': 'س', 'ز': 'س', 'ذ': 'س', 'ظ': 'س',
  };
  static String _fold(String s) => [for (final c in s.split('')) _alike[c] ?? c].join();

  /// Half of its letters (or ones like them), in order, and little else.
  bool _roughly(String said) {
    final heard = _fold(said), want = _fold(words.join());
    if (heard.isEmpty || want.isEmpty || heard.length > want.length + 2) return false;
    var prev = Int32List(want.length + 1);
    for (var i = 0; i < heard.length; i++) {
      final cur = Int32List(want.length + 1);
      for (var j = 1; j <= want.length; j++) {
        cur[j] = heard[i] == want[j - 1] ? prev[j - 1] + 1 : math.max(prev[j], cur[j - 1]);
      }
      prev = cur;
    }
    return prev.last * 2 >= want.length;
  }

  double _like(String heard, String expected) {
    final full = _d.similarity(heard, expected);
    // Its beginning fell outside the transcript.
    if (heard.length >= 3 && heard.length < expected.length) {
      final end = _d.similarity(heard, expected.substring(expected.length - heard.length)) * .85;
      if (end > full) return end;
    }
    return full;
  }

  void _take(String h, List<RepeatEvent> out) {
    final n = words.length;
    final score = Float64List(n + 1)..fillRange(1, n + 1, -1);
    final len = Int32List(n + 1), count = Int32List(n + 1);
    // Words that aren't the portion's wear a path away, slowly.
    final wear = .25 * h.length;
    for (var j = 1; j <= n; j++) {
      if (_score[j] - wear > 0) {
        score[j] = _score[j] - wear;
        len[j] = _len[j];
        count[j] = _n[j];
      }
    }
    void offer(int j, double s, int l, int c) {
      if (s <= score[j]) return;
      score[j] = s;
      len[j] = l;
      count[j] = c;
    }

    // The best place to come from, up to each word.
    var b = 0, pb = 0, b2 = 0;
    final joined = _before.isEmpty ? null : _before + h;
    var reached = 0;
    for (var j = 1; j <= n; j++) {
      if (_score[j - 1] > _score[b]) b = j - 1;
      if (_prevScore[j - 1] > _prevScore[pb]) pb = j - 1;
      final w = words[j - 1];
      if (w.isEmpty) continue;
      // The end of a long portion said to there: the model often makes less
      // of a last word than of the rest.
      final nearly = j == n && n >= 4 && _score[b] >= .8 * _upTo[n - 1];
      final t = nearly ? .45 : _threshold;
      final one = _like(h, w);
      if (one >= t) offer(j, _score[b] + one * w.length, _len[b] + w.length, _n[b] + 1);
      // Two heard, one written.
      if (joined != null) {
        final two = _d.similarity(joined, w);
        if (two >= t && two > one) {
          offer(j, _prevScore[pb] + two * w.length, _prevLen[pb] + w.length, _prevN[pb] + 1);
        }
      }
      // One heard, two written.
      if (j >= 2) {
        if (_score[j - 2] > _score[b2]) b2 = j - 2;
        final both = words[j - 2] + w;
        final s = _d.similarity(h, both);
        if (s >= _threshold && s > one) {
          offer(j, _score[b2] + s * both.length, _len[b2] + both.length, _n[b2] + 2);
        }
      }
      if (score[j] > (reached == 0 ? 0 : score[reached])) reached = j;
    }
    _prevScore = _score;
    _prevLen = _len;
    _prevN = _n;
    _score = score;
    _len = len;
    _n = count;
    _before = h;

    final whole = n <= 2 ? count[n] >= n : len[n] >= .7 * _letters;
    if (score[n] > 0 && whole && score[n] >= .6 * _letters) {
      out
        ..add(RepeatProgress(n - 1))
        ..add(const RepeatSaid());
      _saidNow = true;
      _restart();
      return;
    }
    // (Not a word of it met by itself further on.)
    if (reached > 0 && reached - 1 > _at && score[reached] >= .6 * _upTo[reached]) {
      _at = reached - 1;
      out.add(RepeatProgress(_at));
    }
  }
}

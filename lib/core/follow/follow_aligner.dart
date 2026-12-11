import 'dart:math' as math;
import 'dart:typed_data';

import 'follow_text.dart';

/// What following has found, from one transcript.
sealed class FollowEvent {
  const FollowEvent();
}

/// The reciter has moved on: [word] (an index into the muṣḥaf's words) is
/// the last one heard for sure.
class FollowProgress extends FollowEvent {
  final int word;
  const FollowProgress(this.word);
}

/// The reciter started somewhere else (another āyah, page or sūrah, or went
/// back): they're at [word].
class FollowJump extends FollowEvent {
  final int word;
  const FollowJump(this.word);
}

/// Several transcripts matched nothing near where they were: now looking
/// through the whole Qurʼān.
class FollowLost extends FollowEvent {
  const FollowLost();
}

/// Strict ([FollowAligner.strict]): they're reciting on, past the āyah
/// they're on, at [word] — not moved there; theirs to say.
class FollowElsewhere extends FollowEvent {
  final int word;
  const FollowElsewhere(this.word);
}

class FollowAlignerSettings {
  /// The transcript's last words matched against the muṣḥaf.
  final int tailWords;

  /// How far ahead of the last word heard tracking looks.
  final int lookahead;
  final double matchThreshold;

  /// A little off each word jumped forward, so the nearest match wins a tie.
  final double jumpPenalty;

  /// Transcripts that must agree before the newest word counts as heard.
  final int confirmHits;

  /// Transcripts matching nothing nearby before looking everywhere.
  final int lostAfter;

  /// When lost, first looked for this far back and on.
  final int nearBack, nearAhead;
  final int discoveryTailWords;
  final double discoveryThreshold;

  /// A pair of words more common than this says nothing about where it is.
  final int maxPairFanout;
  final double surahBonus;

  /// Moving on past the next āyah (a look-alike a few āyāt on, as a
  /// refrain that comes again and again): only once this many transcripts
  /// in a row agree, each where the last was or a little on — a second or
  /// two of reciting there.
  final int skipConfirm;

  const FollowAlignerSettings({
    this.tailWords = 4,
    this.lookahead = 12,
    this.matchThreshold = .62,
    this.jumpPenalty = .015,
    this.confirmHits = 2,
    this.lostAfter = 6,
    this.nearBack = 20,
    this.nearAhead = 80,
    this.discoveryTailWords = 6,
    this.discoveryThreshold = .72,
    this.maxPairFanout = 300,
    this.surahBonus = .05,
    this.skipConfirm = 4,
  });
}

/// Turns transcripts of the last few seconds into "the reciter is at word
/// N". The text is fixed, so this only asks which run of the muṣḥaf's words
/// the end of a transcript matches — near where they were, or, when that
/// fails, anywhere (by pairs of words). It says nothing of mistakes: the
/// model hears what it expects, so it can't judge them.
class FollowAligner {
  final FollowAlignerSettings settings;

  /// The muṣḥaf's words, bare ([FollowText.word]), in reading order.
  final List<String> words;

  /// Each word's sūrah, and (when given) its āyah: moving on past the
  /// next āyah waits for agreement ([FollowAlignerSettings.skipConfirm]).
  final Uint8List surahOf;
  final Int32List? ayahOf;

  /// A skip on (past the next āyah) waiting to be agreed: where, and how
  /// many transcripts so far.
  int? _skipAt;
  int _skipHits = 0;
  final Map<String, List<int>> _pairs = {};
  final _d = WordDistance();

  int _heard = -1;
  bool _placed = false;
  int _pending = -1, _hits = 0, _misses = 0;
  bool _lost = false;
  int? _surah;

  /// Where discovery last pointed, waiting for a second transcript to agree.
  int? _candidate;

  /// The pages in view, best first (word ranges, inclusive): a phrase that
  /// comes in several places is taken where it is in the first of these —
  /// the page in view, then the next, then the one before — and only then
  /// the nearest elsewhere.
  List<(int, int)> _view = const [];

  /// How much less well a place may match and still win for being in view.
  static const _tie = .04;

  FollowAligner(this.words, this.surahOf,
      {this.ayahOf, this.settings = const FollowAlignerSettings()}) {
    for (var i = 1; i < words.length; i++) {
      (_pairs['${words[i - 1]} ${words[i]}'] ??= []).add(i);
    }
  }

  /// Strict: once placed, only the āyah they're on is listened for, word by
  /// word to its end, then the next. Reciting on elsewhere (a slip ahead)
  /// doesn't move it: [FollowElsewhere] says where, once a few transcripts
  /// agree. Going back still moves (nothing is revealed by it).
  bool strict = false;

  /// Strict: where reciting on was last heard, and how many transcripts
  /// in a row have agreed; whether it's been said.
  int? _awayAt;
  int _awayHits = 0;
  bool _awaySaid = false;

  /// The last word of the āyah word [j] is in.
  int _ayahEnd(int j) {
    final ayah = ayahOf!;
    var k = j;
    while (k + 1 < ayah.length && ayah[k + 1] == ayah[j]) {
      k++;
    }
    return k;
  }

  /// Strict, a match at [j] past the āyah they're on: not taken; said once
  /// a few transcripts agree.
  List<FollowEvent> _away(int j) {
    final at = _awayAt;
    _awayHits = at != null && j >= at && j - at <= 12 ? _awayHits + 1 : 1;
    _awayAt = j;
    if (_awayHits < settings.skipConfirm || _awaySaid) return const [];
    _awaySaid = true;
    return [FollowElsewhere(j)];
  }

  /// Words heard one after another since it was last placed (a page
  /// shown, a word tapped, found elsewhere): strict locks only once it's
  /// sure of the place — a wrong first guess while it's still looking
  /// mustn't hold it there.
  int _steady = 0;
  static const _steadyWords = 3;

  /// Strict, locked: how far on one transcript may move it (a word missed
  /// by the model, no more: a phrase that comes again further on in the
  /// āyah isn't jumped to).
  static const _strictReach = 6;

  /// Strict, found again a little on in the same āyah after missing a few
  /// words: on there, this far at most.
  static const _strictCatchUp = 8;

  bool get _locked =>
      strict && _placed && _steady >= _steadyWords && ayahOf != null && _heard + 1 < words.length;

  /// The last word heard for sure (-1: none yet).
  int get heard => _heard;
  bool get lost => _lost;

  /// They're about to recite from [word] (a page shown, a word tapped).
  void setPosition(int word) {
    final w = word.clamp(0, words.length - 1);
    _heard = w - 1;
    _placed = true;
    _surah = surahOf[w];
    _resetTracking();
  }

  /// The pages in view, best first (see [_view]).
  void setView(List<(int, int)> ranges) => _view = ranges;

  /// [j]'s place in the view: 0 the page in view, … ; past the end: elsewhere.
  int _tier(int j) {
    for (var i = 0; i < _view.length; i++) {
      final (a, b) = _view[i];
      if (j >= a && j <= b) return i;
    }
    return _view.length;
  }

  /// Of [scored] (end word, score), the place to believe: the best match —
  /// or, among those within [_tie] of it, the one earliest in the view,
  /// then one going on from where they were, then the nearest.
  (int, double) _choose(List<(int, double)> scored) {
    var top = scored.first;
    for (final e in scored) {
      if (e.$2 > top.$2) top = e;
    }
    final next = _heard + 1;
    (int, int, int) rank(int j) => (_tier(j), j >= next - 1 ? 0 : 1, (j - next).abs());
    var best = top;
    var bestRank = rank(top.$1);
    for (final e in scored) {
      if (e.$2 < top.$2 - _tie) continue;
      final r = rank(e.$1);
      if (r.$1 < bestRank.$1 ||
          (r.$1 == bestRank.$1 &&
              (r.$2 < bestRank.$2 || (r.$2 == bestRank.$2 && r.$3 < bestRank.$3)))) {
        best = e;
        bestRank = r;
      }
    }
    return best;
  }

  /// No idea where they are: the first transcripts are looked up anywhere.
  void clearPosition({int? surah}) {
    _heard = -1;
    _placed = false;
    _surah = surah;
    _resetTracking();
  }

  void _resetTracking() {
    _candidate = null;
    _skipAt = null;
    _skipHits = 0;
    _pending = -1;
    _hits = 0;
    _misses = 0;
    _lost = false;
    _awayAt = null;
    _awayHits = 0;
    _awaySaid = false;
    _steady = 0;
  }

  /// One transcript ([FollowText.words]): what it moves.
  List<FollowEvent> update(List<String> hyp) {
    if (hyp.isEmpty) return const [];
    if (!_placed) return _discover(hyp);
    if (_lost) {
      // Lost, but most likely still close by: there first, then anywhere.
      if (hyp.length >= 2) {
        final near = _near(hyp);
        if (near != null) return near;
      }
      return _discover(hyp);
    }

    final t = math.min(settings.tailWords, hyp.length);
    final tail = hyp.sublist(hyp.length - t);
    // One word alone is too common to place: only "still here" or "next".
    final reach = t == 1 ? 1 : settings.lookahead;
    final from = math.max(0, _heard);
    var to = math.min(words.length - 1, _heard + reach);
    // Strict: no further than the end of the āyah they're on.
    if (_locked) to = math.min(math.min(to, _heard + _strictReach), _ayahEnd(_heard + 1));
    // Heard reciting on in another āyah: only the next word brings them
    // back here (a phrase both share isn't this āyah's).
    if (_locked && _awayAt != null) to = math.min(to, _heard + 1);

    var best = -1;
    var bestScore = -1.0;
    for (var j = from; j <= to; j++) {
      final s = _tailScore(tail, j) - settings.jumpPenalty * math.max(0, j - (_heard + 1));
      if (s > bestScore) {
        bestScore = s;
        best = j;
      }
    }

    if (bestScore < settings.matchThreshold) {
      // One word (a long madd, a held letter) is no sign of being lost.
      if (hyp.length >= 2) _misses++;
      // Strict: looked for sooner (it only says, never moves on).
      if (_locked && _misses >= 3 && hyp.length >= 3) return _strictNear(hyp);
      if (_misses >= settings.lostAfter && hyp.length >= 3) {
        // Nearby first: a few words back to a few lines on.
        final near = _near(hyp);
        if (near != null) return near;
        _lost = true;
        return [const FollowLost(), ..._discover(hyp)];
      }
      return const [];
    }
    _misses = 0;
    _awayAt = null;
    _awayHits = 0;
    _awaySaid = false;
    if (!_agreed(best)) return const [];
    if (best == _pending) {
      _hits++;
    } else {
      _pending = best;
      _hits = 1;
    }
    // The newest word needs agreeing transcripts; the ones before it are
    // heard as soon as two words have gone past them.
    // The very next word, clearly heard: at once (not waiting for a second
    // transcript, or for the word after it).
    final clear = best == _heard + 1 && t >= 2 && bestScore >= settings.matchThreshold + .12;
    final target =
        _hits >= settings.confirmHits || clear ? best : (t >= 2 ? best - 1 : _heard);
    if (target <= _heard) return const [];
    _steady += target - _heard;
    _heard = target;
    _surah = surahOf[target];
    return [FollowProgress(target)];
  }

  /// Whether moving to [j] may go ahead: anywhere up to the end of the next
  /// āyah, or back, at once; further on only once [FollowAlignerSettings
  /// .skipConfirm] transcripts in a row have agreed (each where the last
  /// was, or up to a dozen words on).
  bool _agreed(int j) {
    final ayah = ayahOf;
    if (ayah == null || _heard < 0 || j <= _heard) {
      _skipAt = null;
      return true;
    }
    final here = ayah[math.min(_heard + 1, ayah.length - 1)];
    if (ayah[j] <= here + 1) {
      _skipAt = null;
      return true;
    }
    final at = _skipAt;
    if (at != null && j >= at && j - at <= 12) {
      _skipHits++;
    } else {
      _skipHits = 1;
    }
    _skipAt = j;
    if (_skipHits < settings.skipConfirm) return false;
    _skipAt = null;
    _skipHits = 0;
    return true;
  }

  /// How well [tail] matches the words ending at [end], 0..1.
  double _tailScore(List<String> tail, int end) {
    final t = tail.length;
    var sum = 0.0;
    for (var i = 0; i < t; i++) {
      final r = end - (t - 1) + i;
      if (r < 0) continue;
      sum += i == t - 1 ? _d.partial(tail[i], words[r]) : _d.similarity(tail[i], words[r]);
    }
    return sum / t;
  }

  /// Where the transcript's end matches from [nearBack] words back to
  /// [nearAhead] on: on ahead it's progress, back it's a jump.
  List<FollowEvent>? _near(List<String> hyp) {
    final t = math.min(settings.tailWords, hyp.length);
    final tail = hyp.sublist(hyp.length - t);
    final from = math.max(0, _heard - settings.nearBack);
    final to = math.min(words.length - 1, _heard + settings.nearAhead);
    // A look-alike a few lines back (a phrase that comes again) loses to
    // the same words on the page in view, or on from where they were.
    final (best, bestScore) = _choose([
      for (var j = from; j <= to; j++) (j, _tailScore(tail, j)),
    ]);
    if (bestScore < settings.matchThreshold + .08) return null;
    // Past the next āyah: not on one transcript (a look-alike on).
    if (!_agreed(best)) return const [];
    // Where they were, or on: going on. Further back: a jump (a repeat).
    final on = best >= _heard - 1;
    _heard = on ? math.max(best, _heard) : best;
    _surah = surahOf[_heard];
    _resetTracking();
    return [on ? FollowProgress(_heard) : FollowJump(_heard)];
  }

  /// Strict, nothing matching in the āyah they're on: looked for near.
  /// Back, they go back (a repeat); on, past the āyah, it's said, not taken.
  List<FollowEvent> _strictNear(List<String> hyp) {
    final t = math.min(settings.tailWords, hyp.length);
    final tail = hyp.sublist(hyp.length - t);
    final from = math.max(0, _heard - settings.nearBack);
    final to = math.min(words.length - 1, _heard + settings.nearAhead);
    final (best, score) = _choose([
      for (var j = from; j <= to; j++) (j, _tailScore(tail, j)),
    ]);
    if (score < settings.matchThreshold + .08) {
      return _misses >= settings.lostAfter ? const [FollowLost()] : const [];
    }
    if (best > _ayahEnd(_heard + 1)) return _away(best);
    // Further on in the same āyah (words the model missed): on there, a
    // few words at most.
    // (Not once they've been heard reciting on in the next: words they share
    // with it, a phrase that comes in both, are that one's.)
    if (_awayAt == null && best > _heard && best - _heard <= _strictCatchUp) {
      _heard = best;
      _surah = surahOf[_heard];
      _misses = 0;
      _steady += 1;
      return [FollowProgress(_heard)];
    }
    if (best >= _heard - 1) return const [];
    _heard = best;
    _surah = surahOf[_heard];
    _resetTracking();
    return [FollowJump(_heard)];
  }

  List<FollowEvent> _discover(List<String> hyp) {
    final t = math.min(settings.discoveryTailWords, hyp.length);
    if (t < 3) return const [];
    final tail = hyp.sublist(hyp.length - t);
    final votes = <int, int>{};
    var usable = 0;
    for (var k = 1; k < t; k++) {
      final hits = _pairs['${tail[k - 1]} ${tail[k]}'];
      if (hits == null || hits.length > settings.maxPairFanout) continue;
      usable++;
      for (final i in hits) {
        final end = i + (t - 1 - k);
        if (end < words.length) votes[end] = (votes[end] ?? 0) + 1;
      }
    }
    if (votes.isEmpty) return const [];
    final minVotes = usable >= 2 ? 2 : 1;
    // The most votes first; as many, those in view first (a phrase found
    // all over still has its place on the page in view looked at).
    final candidates = [
      for (final e in votes.entries)
        if (e.value >= minVotes) e,
    ]..sort((a, b) => b.value != a.value
        ? b.value.compareTo(a.value)
        : _tier(a.key).compareTo(_tier(b.key)));
    if (candidates.isEmpty) return const [];

    final (bestEnd, bestScore) = _choose([
      for (final c in candidates.take(12))
        (
          c.key,
          _tailScore(tail, c.key) +
              (_surah != null && surahOf[c.key] == _surah ? settings.surahBonus : 0) +
              // A little for staying near where they were.
              (_placed && (c.key - _heard).abs() < 300 ? .03 : 0),
        ),
    ]);
    if (bestScore < settings.discoveryThreshold) return const [];
    if (_placed && !_agreed(bestEnd)) return const [];
    // Found a little further on: that's just going on.
    final onward = _placed && bestEnd > _heard && bestEnd - _heard <= settings.nearAhead;
    // Anywhere else, only once a second transcript agrees (the same place,
    // or a few words on): one alone too often matches a look-alike.
    if (!onward) {
      final c = _candidate;
      if (c == null || bestEnd < c || bestEnd - c > 12) {
        _candidate = bestEnd;
        return const [];
      }
    }
    _heard = bestEnd;
    _placed = true;
    _surah = surahOf[bestEnd];
    _resetTracking();
    return [onward ? FollowProgress(bestEnd) : FollowJump(bestEnd)];
  }
}

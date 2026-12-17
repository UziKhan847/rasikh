import 'dart:async';

import '../data/mushaf.dart';
import 'follow/follow_session.dart';
import 'memorize.dart';

/// Memorizing by ear, an āyah at a time: the āyah alone is listened for,
/// its words shown as they're said; said to its end it's counted, stays a
/// moment, and is hidden again — until it's been said [target] times; then
/// it's left showing and the next one's turn comes. With no limit (-1), it
/// stays until one moves on.
///
/// Moving by hand (the next or the last āyah) moves it, from 0.
class MemorizeRepeat {
  final MemorizeController memo;
  int target;

  /// The āyah listened for (global).
  int ayah;

  /// How long an āyah shows once said, before it's hidden again.
  static const shown = Duration(milliseconds: 1100);

  final _fs = FollowSession.instance;
  Timer? _hide;
  bool _mine = false;

  static final _of = Expando<MemorizeRepeat>();

  /// [m]'s, while it's on (it goes along between the page and the cards).
  static MemorizeRepeat? of(MemorizeController m) => _of[m];

  /// The āyah it would begin with, to start listening for.
  static ((int, int), (int, int)) portionOf(MemorizeController m) => _whole(_ayahOf(m));

  /// The session is listening, for [m]: [times] each āyah (0: as it's
  /// recited, once through).
  static void apply(MemorizeController m, int times) {
    final r = _of[m];
    if (times == 0) {
      r?.dispose();
      final (g, w) = MushafRepo.tokenAt(m.script, m.atEnd ? m.revealedEnd - 1 : m.nextHiddenWord);
      FollowSession.instance.clearPortion(g, w < 0 ? 0 : w);
    } else if (r == null) {
      _of[m] = MemorizeRepeat._(m, times);
    } else {
      r.retarget(times);
    }
  }

  /// Begins at the āyah being memorized, from its start.
  MemorizeRepeat._(this.memo, this.target) : ayah = _ayahOf(memo) {
    _do(() => memo.startVerse(ayah));
    listen();
    _fs.status.addListener(_status);
    _fs.rounds.addListener(_said);
    _fs.word.addListener(_heard);
    memo.addListener(_moved);
  }

  static int _ayahOf(MemorizeController m) =>
      MushafRepo.tokenAt(m.script, m.atEnd ? m.revealedEnd - 1 : m.nextHiddenWord).$1;

  static ((int, int), (int, int)) _whole(int g) =>
      ((g, 0), (g, MushafRepo.wordCount('uthmani', g) - 1));

  void _status() {
    if (!_fs.active) dispose();
  }

  /// Listens for it (the session running).
  void listen({bool goOn = false}) {
    _fs.roundTarget = target < 0 ? 0 : target;
    final p = _whole(ayah);
    _fs.setPortion(p.$1, p.$2, goOn: goOn);
  }

  void retarget(int n) {
    target = n;
    _fs.roundTarget = n < 0 ? 0 : n;
    if (n > 0 && _fs.rounds.value >= n) _next();
  }

  void _do(void Function() f) {
    _mine = true;
    try {
      f();
    } finally {
      _mine = false;
    }
  }

  void _hideNow() {
    if (_hide == null) return;
    _hide!.cancel();
    _hide = null;
    _do(() => memo.startVerse(ayah));
  }

  void _heard() {
    final p = _fs.place;
    if (_fs.portion == null || p == null || p.$1 != ayah) return;
    // Already saying it again.
    _hideNow();
    _do(() => memo.revealThrough(MushafRepo.tokenOf(memo.script, p.$1, p.$2)));
  }

  void _said() {
    if (_fs.portion == null || _fs.rounds.value == 0) return;
    _do(() => memo.showVerse(ayah));
    _hide?.cancel();
    _hide = null;
    if (target > 0 && _fs.rounds.value >= target) return _next();
    _hide = Timer(shown, () {
      _hide = null;
      _do(() => memo.startVerse(ayah));
    });
  }

  void _next() {
    _hide?.cancel();
    _hide = null;
    _do(() => memo.showVerse(ayah));
    if (memo.atEnd) {
      _fs.stop();
      return;
    }
    ayah++;
    _do(() => memo.startVerse(ayah));
    listen(goOn: true);
  }

  /// Moved, not by what was heard.
  void _moved() {
    if (_mine) return;
    final wasShown = _hide != null;
    _hide?.cancel();
    _hide = null;
    var g = _ayahOf(memo);
    // Said and still showing: on means the next āyah, not past it.
    if (wasShown && g > ayah) g = ayah + 1;
    if (g == ayah) return;
    ayah = g;
    if (memo.atEnd || wasShown) _do(() => memo.startVerse(g));
    listen();
  }

  void dispose() {
    if (identical(_of[memo], this)) _of[memo] = null;
    _hide?.cancel();
    _fs.status.removeListener(_status);
    _fs.rounds.removeListener(_said);
    _fs.word.removeListener(_heard);
    memo.removeListener(_moved);
  }
}

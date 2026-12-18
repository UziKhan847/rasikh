import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../../core/follow/follow_session.dart';
import '../../core/l10n.dart';
import '../../core/marks/marks_model.dart';
import '../../core/marks/marks_store.dart';
import '../../core/marks/review.dart';
import '../../core/marks/word_ref.dart';
import '../../core/settings.dart';
import '../../data/mushaf.dart';
import '../follow/follow_ui.dart';

/// The words to say for mark [m], first and last (each a global āyah and a
/// word in it): its word, all it runs over, or its āyah. Words paired apart:
/// from the first to the last in one āyah, else its own.
((int, int), (int, int)) reviewPortion(Mark m) {
  int last(int g) => MushafRepo.wordCount('uthmani', g) - 1;
  final g = m.ref.globalAyah;
  if (m.ref.isWholeAyah) return ((g, 0), (g, last(g)));
  final a = (g, m.ref.word0);
  var b = a;
  if (m.to case final WordRef t) {
    b = (t.globalAyah, t.isWholeAyah ? last(t.globalAyah) : t.word0);
  }
  if (m.type == MarkType.fluencyPair) {
    b = a.$2 < last(g) ? (g, a.$2 + 1) : (g + 1 < 6236 ? (g + 1, 0) : a);
  }
  if (m.also.isNotEmpty && b.$1 == g && m.also.every((w) => w.globalAyah == g)) {
    final all = [a.$2, b.$2, for (final w in m.also) w.word0]..sort();
    return ((g, all.first), (g, all.last));
  }
  return (a, b);
}

/// Reviewing by ear: each mark's words are listened for, each time they're
/// said is counted, and at the number chosen it's on to the next mark. One
/// for each review ([of]): it goes along between the page and the cards.
class ReviewListen extends ChangeNotifier {
  final ReviewController review;
  ReviewListen._(this.review);

  static final _all = Expando<ReviewListen>();
  static ReviewListen of(ReviewController c) => _all[c] ??= ReviewListen._(c);

  final _fs = FollowSession.instance;
  bool get on => _on;
  bool _on = false;

  /// This round: how many times the mark in focus has been said.
  int get round => _on ? _fs.rounds.value : 0;

  AppSettings? _settings;
  ScaffoldMessengerState? _messenger;
  String _lastSaid = '';
  String? _mark;
  Timer? _moveOn;

  Future<void> toggle(BuildContext context) async {
    if (_on) return stop();
    final m = review.current;
    if (m == null) return;
    _settings = SettingsScope.of(context);
    _messenger = ScaffoldMessenger.maybeOf(context);
    _lastSaid = context.l10n.rpLast;
    _on = true;
    _seen = 0;
    _mark = m.id;
    _fs.roundTarget = _settings!.reviewRepTarget;
    notifyListeners();
    await MushafRepo.ensure('uthmani');
    if (!context.mounted) return _off();
    final p = reviewPortion(m);
    final ok = await startFollow(context, this, p.$1.$1, p.$1.$2, portion: p);
    if (!ok) {
      _off();
      return;
    }
    if (!_on || !review.active) {
      await stop();
      return;
    }
    review.addListener(_moved);
    _settings!.addListener(_retarget);
    _fs.rounds.addListener(_said);
    _fs.status.addListener(_status);
    // Moved on while it was getting ready.
    _moved();
  }

  Future<void> stop() async {
    _off();
    if (_fs.active && identical(_fs.owner, this)) await _fs.stop();
  }

  void _off() {
    if (!_on) return;
    _on = false;
    _moveOn?.cancel();
    review.removeListener(_moved);
    _settings?.removeListener(_retarget);
    _fs.rounds.removeListener(_said);
    _fs.status.removeListener(_status);
    notifyListeners();
  }

  void _status() {
    if (!_fs.active || !identical(_fs.owner, this)) _off();
  }

  void _retarget() {
    _fs.roundTarget = _settings?.reviewRepTarget ?? 0;
    notifyListeners();
  }

  void _moved() {
    if (!review.active) {
      stop();
      return;
    }
    final m = review.current;
    if (m == null || m.id == _mark) return;
    _mark = m.id;
    _moveOn?.cancel();
    final p = reviewPortion(m);
    _fs.setPortion(p.$1, p.$2);
    notifyListeners();
  }

  /// Counted by hand too ([by] -1: one fewer).
  void tap(int by) {
    if (!_on) return;
    _byHand = true;
    _fs.rounds.value = (_fs.rounds.value + by).clamp(0, 1 << 20);
    _byHand = false;
  }

  void reset() {
    if (_on) _fs.rounds.value = 0;
  }

  bool _byHand = false;
  int _seen = 0;

  void _said() {
    final n = _fs.rounds.value, up = n > _seen;
    _seen = n;
    final m = review.current;
    if (m == null || m.id != _mark) return;
    if (up && !_byHand && canCountReps(review.store, m)) {
      review.store.addRep(m);
      if (_settings?.haptics ?? true) HapticFeedback.selectionClick();
    }
    notifyListeners();
    final target = _settings?.reviewRepTarget ?? 0;
    if (!up || target <= 0 || n < target) return;
    // A moment to see the ring full, then on.
    _moveOn?.cancel();
    _moveOn = Timer(const Duration(milliseconds: 450), () {
      if (!_on || review.current?.id != m.id) return;
      if (review.next()) return;
      stop();
      _messenger?.showSnackBar(SnackBar(persist: false, content: Text(_lastSaid)));
    });
  }
}

/// Whether [m]'s repetitions can be counted here (not by a checker).
bool canCountReps(MarksStore store, Mark m) => store.book(m.bookId)?.myRole.canMark ?? true;

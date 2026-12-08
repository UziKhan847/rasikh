import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding, WidgetsBindingObserver;

import '../data/mushaf_search.dart' show bareArabic;
import 'audio.dart';
import 'follow/follow_model.dart';
import 'follow/follow_session.dart';
import 'follow/follow_text.dart';
import 'follow/follow_worker.dart' show FollowHeard;
import 'recite_back.dart';
import 'settings.dart';

/// Searching by voice: say «ابحث», then the words; the search opens and
/// takes what's said after it.
///
/// It listens with following's model, and only while it's switched on
/// ([AppSettings.voiceSearch]), a screen that can search is open, and
/// nothing else wants the microphone or the speaker: not while following
/// (a recitation could set it off, and following has the microphone), not
/// while an āyah is playing (the reciter would be heard), not while the app
/// is away.
class VoiceSearch {
  VoiceSearch._();
  static final VoiceSearch instance = VoiceSearch._();

  /// The word that opens the search.
  static const wake = 'ابحث';

  /// Tests: the engine used, in place of the model's.
  @visibleForTesting
  static Future<FollowEngine> Function(FollowWords words, ({String dir, FollowTier tier}) model)?
      debugEngine;

  /// Tests: the model, in place of the downloaded one.
  @visibleForTesting
  static ({String dir, FollowTier tier})? debugModel;

  /// What's been said after «ابحث», in the muṣḥaf's spelling ('' before
  /// anything, and once it's done): the search shows it as it comes.
  final query = ValueNotifier<String>('');

  /// The microphone is on, waiting for «ابحث».
  final listening = ValueNotifier<bool>(false);

  /// Heard «ابحث», taking the words that follow.
  final armed = ValueNotifier<bool>(false);

  /// Screens that can search, the newest on top: each opens its search,
  /// fed by [query], and says whether it did.
  final List<bool Function()> _hosts = [];
  AppSettings? _settings;
  FollowEngine? _engine;
  bool _micOn = false;
  bool _busy = false;
  bool _away = false;
  bool _watching = false;
  StreamSubscription<FollowHeard>? _heardSub;
  Timer? _settle, _giveUp;
  final _since = Stopwatch();
  VoiceSearchSpelling? _spelling;
  late final _lifecycle = _VoiceLifecycle(this);

  /// After the words, this long without more: done.
  static const settleAfter = Duration(milliseconds: 1500);

  /// «ابحث» and then nothing for this long: given up.
  static const giveUpAfter = Duration(seconds: 10);

  /// The same phrase can come back while what's heard is still in the
  /// model's window: not taken again this soon after.
  static const coolDown = Duration(seconds: 2);

  /// [open] can search (a screen that's come up): while it's there, and
  /// voice search is on, the microphone listens. Removed with [removeHost].
  void addHost(bool Function() open, AppSettings settings) {
    if (!_hosts.contains(open)) _hosts.add(open);
    if (!identical(_settings, settings)) {
      _settings?.removeListener(_update);
      _settings = settings..addListener(_update);
    }
    _update();
  }

  void removeHost(bool Function() open) {
    _hosts.remove(open);
    _update();
  }

  /// Whether the microphone should be on now.
  bool get _wanted {
    final s = _settings;
    if (s == null || !s.voiceSearch || _hosts.isEmpty || !kFollowSupported) return false;
    _watch();
    return !FollowSession.instance.active &&
        !AyahAudio.instance.playing.value &&
        !ReciteBack.instance.playing.value &&
        !_away;
  }

  /// Whether the model should be held: on, a screen that searches, and
  /// following not wanting it.
  bool get _held {
    final s = _settings;
    return s != null && s.voiceSearch && _hosts.isNotEmpty && !FollowSession.instance.active;
  }

  /// Following, playing and the app's comings and goings, watched once
  /// it's first switched on.
  void _watch() {
    if (_watching) return;
    _watching = true;
    FollowSession.instance.status.addListener(_update);
    AyahAudio.instance.playing.addListener(_update);
    ReciteBack.instance.playing.addListener(_update);
    WidgetsBinding.instance.addObserver(_lifecycle);
  }

  void _onLifecycle(AppLifecycleState state) {
    final away = state != AppLifecycleState.resumed && state != AppLifecycleState.inactive;
    if (away == _away) return;
    _away = away;
    _update();
  }

  /// Tests: as if the app went away (or came back).
  @visibleForTesting
  void debugLifecycle(AppLifecycleState state) => _onLifecycle(state);

  /// Brings the engine and the microphone in step with [_wanted]; one
  /// change at a time, then looked at again.
  Future<void> _update() async {
    if (_busy) return;
    _busy = true;
    try {
      while (true) {
        final wanted = _wanted, held = _held;
        if (!held && _engine != null) {
          await _free();
        } else if (wanted && _engine == null) {
          if (!await _make()) break;
        } else if (wanted && !_micOn) {
          if (!await _engine!.start(0)) {
            // Refused the microphone: off until it's switched on again.
            await _free();
            _settings?.update(() => _settings!.voiceSearch = false);
            break;
          }
          _micOn = true;
          listening.value = true;
        } else if (!wanted && _micOn) {
          _micOn = false;
          listening.value = false;
          _disarm();
          await _engine?.stop();
        } else {
          break;
        }
      }
    } catch (e) {
      debugPrint('voice search: $e');
      await _free();
    } finally {
      _busy = false;
    }
  }

  Future<bool> _make() async {
    final s = _settings!;
    final model = debugModel ??
        await FollowModel.locate(
          chosenDir: s.followDir,
          preferred: s.followTier == 'low' ? FollowTier.low : FollowTier.high,
        );
    if (model == null) return false;
    final words = await FollowWords.load();
    _spelling ??= VoiceSearchSpelling(words.text);
    // What's said to it is for searching, never kept.
    FollowSession.instance
      ..micId = s.followMic
      ..keepRecordings = false;
    final e = await (debugEngine ?? SherpaFollowEngine.spawn)(words, model);
    _engine = e;
    _heardSub = e.heard.listen(_onHeard);
    return true;
  }

  Future<void> _free() async {
    _disarm();
    _micOn = false;
    listening.value = false;
    final e = _engine;
    _engine = null;
    await _heardSub?.cancel();
    _heardSub = null;
    await e?.dispose();
  }

  void _onHeard(FollowHeard h) {
    if (!_micOn) return;
    final words = FollowText.words(h.text);
    final after = VoiceSearchSpelling.afterWake(words);
    if (!armed.value) {
      if (after == null) return;
      if (_since.isRunning && _since.elapsed < coolDown) return;
      query.value = '';
      if (!_open()) return;
      armed.value = true;
      _giveUp?.cancel();
      _giveUp = Timer(giveUpAfter, _done);
    }
    // «ابحث» gone from the window (a pause, or a long phrase): all of it.
    final said = after ?? words;
    if (said.isEmpty) return;
    query.value = _spelling?.spell(said) ?? said.join(' ');
    _settle?.cancel();
    _settle = Timer(settleAfter, _done);
  }

  /// The newest screen that can search opens its search.
  bool _open() {
    for (final open in _hosts.reversed) {
      if (open()) return true;
    }
    return false;
  }

  /// Done (the sheet keeps what it was given): a search opened later by
  /// hand starts empty.
  void _done() {
    _disarm();
    query.value = '';
    _since
      ..reset()
      ..start();
  }

  void _disarm() {
    _settle?.cancel();
    _giveUp?.cancel();
    _settle = null;
    _giveUp = null;
    armed.value = false;
  }

  /// Tests: everything let go.
  @visibleForTesting
  Future<void> debugReset() async {
    _hosts.clear();
    await _free();
    _settings?.removeListener(_update);
    _settings = null;
    if (_watching) {
      FollowSession.instance.status.removeListener(_update);
      AyahAudio.instance.playing.removeListener(_update);
      ReciteBack.instance.playing.removeListener(_update);
      WidgetsBinding.instance.removeObserver(_lifecycle);
      _watching = false;
    }
    _away = false;
    _since
      ..stop()
      ..reset();
    query.value = '';
  }
}

class _VoiceLifecycle with WidgetsBindingObserver {
  final VoiceSearch search;
  _VoiceLifecycle(this.search);

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => search._onLifecycle(state);
}

/// What's heard, read for searching. Pure Dart.
class VoiceSearchSpelling {
  /// Each bare word (as the model writes it) → the muṣḥaf's commonest
  /// spelling of it, as the search compares it (its hamzas, its tāʾ
  /// marbūṭah: what the model can't write).
  final Map<String, String> _best = {};
  final Map<String, int> _count = {};

  VoiceSearchSpelling(Iterable<String> mushafWords) {
    final tally = <String, Map<String, int>>{};
    for (final w in mushafWords) {
      final bare = FollowText.word(w);
      if (bare.isEmpty) continue;
      final m = tally.putIfAbsent(bare, () => {});
      final spelt = bareArabic(w);
      m[spelt] = (m[spelt] ?? 0) + 1;
    }
    tally.forEach((bare, m) {
      var best = '', n = 0, all = 0;
      m.forEach((spelt, c) {
        all += c;
        if (c > n) (best, n) = (spelt, c);
      });
      _best[bare] = best;
      _count[bare] = all;
    });
  }

  /// The words after the last «ابحث» in [words] (bare); null if it isn't
  /// there. A word run on to it («ابحثالرحمن») is the first after it.
  static List<String>? afterWake(List<String> words) {
    const w = VoiceSearch.wake;
    for (var i = words.length - 1; i >= 0; i--) {
      final x = words[i];
      if (x == w) return words.sublist(i + 1);
      if (x.startsWith(w) && x.length > w.length + 1) {
        return [x.substring(w.length), ...words.sublist(i + 1)];
      }
    }
    return null;
  }

  /// [heard] in the muṣḥaf's spelling: each word as the muṣḥaf writes it
  /// most often; one it hasn't, the closest it has (if close), else as
  /// heard.
  String spell(List<String> heard) => [for (final h in heard) _word(h)].join(' ');

  final _distance = WordDistance();

  String _word(String h) {
    if (_best[h] case final b?) return b;
    if (h.length < 3) return h;
    String? best;
    var score = 0.0, n = 0;
    _best.forEach((bare, spelt) {
      if ((bare.length - h.length).abs() > 2) return;
      final s = _distance.similarity(h, bare);
      final c = _count[bare]!;
      if (s > score || (s == score && c > n)) (best, score, n) = (spelt, s, c);
    });
    return score >= .7 ? best! : h;
  }
}

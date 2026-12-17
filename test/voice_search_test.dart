import 'dart:async';

import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:rasikh/core/audio.dart';
import 'package:rasikh/core/follow/follow_model.dart';
import 'package:rasikh/core/follow/follow_session.dart';
import 'package:rasikh/core/follow/follow_worker.dart' show FollowHeard;
import 'package:rasikh/core/settings.dart';
import 'package:rasikh/core/voice_search.dart';
import 'package:rasikh/data/mushaf.dart';
import 'package:rasikh/data/quran.dart';

import 'test_support.dart';

class _Engine implements FollowEngine {
  final heard_ = StreamController<FollowHeard>.broadcast();
  bool listening = false, disposed = false, micAllowed = true;

  @override
  Stream<(String, int)> get events => const Stream.empty();
  @override
  Stream<FollowHeard> get heard => heard_.stream;
  @override
  Stream<double> get levels => const Stream.empty();
  @override
  Future<bool> start(int fromWord) async => listening = micAllowed;
  @override
  void setPosition(int word) {}
  @override
  void setView(List<(int, int)> ranges) {}

  @override
  void setStrict(bool on) {}
  final portions = <(int, int)?>[];
  @override
  void setPortion((int, int)? words, {bool goOn = false}) => portions.add(words);

  @override
  Future<void> stop() async => listening = false;
  @override
  Future<void> dispose() async {
    disposed = true;
    listening = false;
  }

  void say(String text) => heard_.add(FollowHeard(text, 10, 1));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('what\'s heard', () {
    test('the words after the last «ابحث»; a word run on to it the first of them', () {
      expect(VoiceSearchSpelling.afterWake(['ابحث', 'الرحمن']), ['الرحمن']);
      expect(VoiceSearchSpelling.afterWake(['قال', 'ابحث']), isEmpty);
      expect(VoiceSearchSpelling.afterWake(['ابحث', 'موسي', 'ابحث', 'نوح']), ['نوح']);
      expect(VoiceSearchSpelling.afterWake(['ابحثالرحمن', 'الرحيم']), ['الرحمن', 'الرحيم']);
      expect(VoiceSearchSpelling.afterWake(['يبحث', 'في']), isNull);
      expect(VoiceSearchSpelling.afterWake(const []), isNull);
    });

    test('in the muṣḥaf\'s spelling: what the model can\'t write put back', () {
      final s = VoiceSearchSpelling(
          ['ٱلصَّلَوٰةَ', 'ٱلصَّلَوٰةَ', 'وَٱلصَّلَوٰةِ', 'ٱلسَّمَآءِ', 'قَالَ', 'إِبۡرَٰهِيمَ']);
      // ة and the hamza, which the model hasn't.
      expect(s.spell(['الصلوه']), 'الصلوة');
      expect(s.spell(['السما']), 'السماء');
      expect(s.spell(['ابرهيم']), 'ابرهيم');
      // Close to a word it has: that word.
      expect(s.spell(['الصلاه']), 'الصلوة');
      // Nothing close: as heard.
      expect(s.spell(['كتاب', 'قال']), 'كتاب قال');
    });
  });

  group('listening', () {
    late AppSettings settings;
    late _Engine engine;
    var engines = 0;
    var opened = 0;
    bool open() {
      opened++;
      return true;
    }

    setUpAll(() async {
      mockAudioPlugins();
      await QuranRepo.meta();
      await MushafRepo.ensure('uthmani');
    });

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      settings = AppSettings();
      await settings.load();
      engines = 0;
      opened = 0;
      VoiceSearch.debugModel = (dir: '/nowhere', tier: FollowTier.low);
      VoiceSearch.debugEngine = (_, _) async {
        engines++;
        return engine = _Engine();
      };
    });

    tearDown(() async {
      await VoiceSearch.instance.debugReset();
      VoiceSearch.debugEngine = null;
      VoiceSearch.debugModel = null;
      FollowSession.instance.status.value = FollowStatus.off;
      AyahAudio.instance.playing.value = false;
    });

    Future<void> settle() async {
      for (var i = 0; i < 20; i++) {
        await Future<void>.delayed(Duration.zero);
      }
    }

    test('off by default: no microphone, even with a screen that searches', () async {
      expect(settings.voiceSearch, isFalse);
      VoiceSearch.instance.addHost(open, settings);
      await settle();
      expect(engines, 0);
      expect(VoiceSearch.instance.listening.value, isFalse);
    });

    test('on: «ابحث» opens the search, the words after it are searched', () async {
      settings.voiceSearch = true;
      VoiceSearch.instance.addHost(open, settings);
      await settle();
      expect(engine.listening, isTrue);
      expect(VoiceSearch.instance.listening.value, isTrue);

      engine.say('قال');
      await settle();
      expect(opened, 0, reason: 'only «ابحث» opens it');

      engine.say('ابحث');
      await settle();
      expect(opened, 1);
      expect(VoiceSearch.instance.armed.value, isTrue);
      engine.say('ابحث الصلوه');
      await settle();
      expect(VoiceSearch.instance.query.value, 'الصلوة');
      expect(opened, 1, reason: 'opened once');
    });

    test('done once the words stop: cleared, and the same words in the window '
        'not taken again at once', () async {
      const beat = Duration(milliseconds: 100);
      settings.voiceSearch = true;
      VoiceSearch.instance.addHost(open, settings);
      await settle();
      engine.say('ابحث الصلوه');
      await settle();
      expect(VoiceSearch.instance.query.value, 'الصلوة');
      await Future<void>.delayed(VoiceSearch.settleAfter + beat);
      expect(VoiceSearch.instance.armed.value, isFalse);
      expect(VoiceSearch.instance.query.value, '');
      engine.say('ابحث الصلوه');
      await settle();
      expect(opened, 1, reason: 'still in the window');
      await Future<void>.delayed(VoiceSearch.coolDown);
      engine.say('ابحث موسي');
      await settle();
      expect(opened, 2);
    });

    test('a screen over the page (nothing opens): the words aren\'t taken', () async {
      settings.voiceSearch = true;
      VoiceSearch.instance.addHost(() => false, settings);
      await settle();
      engine.say('ابحث الصلوه');
      await settle();
      expect(VoiceSearch.instance.armed.value, isFalse);
      expect(VoiceSearch.instance.query.value, '');
    });

    test('not while following: the model let go; back once following stops', () async {
      settings.voiceSearch = true;
      VoiceSearch.instance.addHost(open, settings);
      await settle();
      final first = engine;
      FollowSession.instance.status.value = FollowStatus.starting;
      await settle();
      expect(first.disposed, isTrue);
      expect(VoiceSearch.instance.listening.value, isFalse);
      FollowSession.instance.status.value = FollowStatus.off;
      await settle();
      expect(engines, 2);
      expect(engine.listening, isTrue);
    });

    test('not while an āyah plays, nor while the app is away', () async {
      settings.voiceSearch = true;
      VoiceSearch.instance.addHost(open, settings);
      await settle();
      AyahAudio.instance.playing.value = true;
      await settle();
      expect(engine.listening, isFalse);
      expect(engine.disposed, isFalse, reason: 'the model kept');
      engine.say('ابحث الصلوه');
      await settle();
      expect(opened, 0);
      AyahAudio.instance.playing.value = false;
      await settle();
      expect(engine.listening, isTrue);

      VoiceSearch.instance.debugLifecycle(AppLifecycleState.paused);
      await settle();
      expect(engine.listening, isFalse);
      VoiceSearch.instance.debugLifecycle(AppLifecycleState.resumed);
      await settle();
      expect(engine.listening, isTrue);
      expect(engines, 1);
    });

    test('switched off, or the last screen gone: the model let go', () async {
      settings.voiceSearch = true;
      VoiceSearch.instance.addHost(open, settings);
      await settle();
      settings.update(() => settings.voiceSearch = false);
      await settle();
      expect(engine.disposed, isTrue);
      settings.update(() => settings.voiceSearch = true);
      await settle();
      expect(engine.listening, isTrue);
      VoiceSearch.instance.removeHost(open);
      await settle();
      expect(engine.disposed, isTrue);
    });

    test('the microphone refused: switched off', () async {
      settings.voiceSearch = true;
      VoiceSearch.debugEngine = (_, _) async => engine = (_Engine()..micAllowed = false);
      VoiceSearch.instance.addHost(open, settings);
      await settle();
      expect(settings.voiceSearch, isFalse);
      expect(engine.disposed, isTrue);
    });
  });
}

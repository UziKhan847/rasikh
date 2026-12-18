import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:rasikh/core/audio.dart';
import 'package:rasikh/core/now_playing.dart';

import 'test_support.dart';

/// The system's media controls follow the app's players: shown while
/// something plays or is paused, with pause or play and stop; gone a moment
/// after it all stops; their buttons pause, resume and stop the app's audio.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(mockAudioPlugins);

  late NowPlayingHandler h;
  setUp(() {
    AudioControl.item.value = null;
    AudioControl.paused.value = false;
    AyahAudio.instance.playing.value = false;
    h = NowPlayingHandler((i) => ('${i.surah}:${i.ayah}', i.reciter ?? 'words'))
      ..watch();
  });
  tearDown(() => h.unwatch());

  testWidgets('playing, paused, stopped', (tester) async {
    expect(h.shown, isFalse);

    // An āyah plays (the players say what and that it does).
    AudioControl.item.value = const PlayingItem(2, 255, reciter: 'husary');
    AyahAudio.instance.playing.value = true;
    expect(h.shown, isTrue);
    expect(h.mediaItem.value?.title, '2:255');
    expect(h.mediaItem.value?.artist, 'husary');
    var st = h.playbackState.value;
    expect(st.playing, isTrue);
    expect(st.controls, [MediaControl.pause, MediaControl.stop]);

    // Its pause button: paused, the button now plays.
    // (Not awaited: the stand-in plugin never answers under the fake clock;
    // the state is set before the player is asked.)
    unawaited(h.pause());
    AyahAudio.instance.playing.value = false; // (the plugin is a stand-in)
    expect(AudioControl.paused.value, isTrue);
    st = h.playbackState.value;
    expect(st.playing, isFalse);
    expect(st.controls, [MediaControl.play, MediaControl.stop]);
    expect(st.processingState, AudioProcessingState.ready, reason: 'still up');

    // Play resumes.
    unawaited(h.play());
    AyahAudio.instance.playing.value = true;
    expect(AudioControl.paused.value, isFalse);
    expect(h.playbackState.value.playing, isTrue);

    // One āyah ends and the next begins: no flicker.
    AyahAudio.instance.playing.value = false;
    await tester.pump(const Duration(milliseconds: 500));
    AudioControl.item.value = const PlayingItem(2, 256, reciter: 'husary');
    AyahAudio.instance.playing.value = true;
    await tester.pump(NowPlayingHandler.linger);
    expect(h.shown, isTrue);
    expect(h.mediaItem.value?.title, '2:256');

    // Stop: everything stops, and the controls go a moment later.
    var stopped = false;
    final sub = AudioControl.stopped.listen((_) => stopped = true);
    unawaited(h.stop());
    AyahAudio.instance.playing.value = false;
    await tester.pump();
    expect(stopped, isTrue, reason: 'the screens are told');
    expect(AudioControl.item.value, isNull);
    await tester.pump(NowPlayingHandler.linger);
    expect(h.shown, isFalse);
    expect(h.playbackState.value.processingState, AudioProcessingState.idle);
    expect(h.mediaItem.value, isNull);
    // (Not awaited: a broadcast stream's cancel answers outside the fake clock.)
    unawaited(sub.cancel());
  });
}

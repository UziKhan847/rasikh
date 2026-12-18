import 'dart:async';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart';

import 'audio.dart';
import 'recite_back.dart';

/// What's playing, in the system's media controls: the notification and
/// the lock screen on Android, the tray's media controls and the keyboard's
/// media keys on Linux (MPRIS), Windows' media overlay. Pause or resume,
/// and stop — headphone and Bluetooth buttons included.
///
/// It plays nothing itself: the app's own players ([AyahAudio], [WbwAudio],
/// [ReciteBack]) do, and this mirrors them through [AudioControl]. Its
/// buttons go to [AudioControl] as the app's own do.
abstract final class NowPlaying {
  static NowPlayingHandler? _handler;

  /// Starts it (once, at launch). [describe] names what's playing: a title
  /// and the reciter, in the app's language. Where the platform has no
  /// media controls (or they fail to start), the app goes on without them.
  static Future<void> start(
      (String title, String artist) Function(PlayingItem item) describe,
      {required String channelName}) async {
    if (_handler != null) return;
    try {
      _handler = await AudioService.init(
        builder: () => NowPlayingHandler(describe)..watch(),
        config: AudioServiceConfig(
          androidNotificationChannelId: 'com.uzikhan.rasikh.playback',
          androidNotificationChannelName: channelName,
          androidNotificationIcon: 'drawable/ic_launcher_monochrome',
          // Paused, it stays in the foreground: resuming needs no new start
          // (which Android 12+ refuses from the background).
          androidStopForegroundOnPause: false,
          androidShowNotificationBadge: false,
        ),
      );
    } catch (e) {
      debugPrint('[NowPlaying] media controls unavailable: $e');
    }
  }
}

/// Mirrors the app's players into the system's media session.
class NowPlayingHandler extends BaseAudioHandler {
  NowPlayingHandler(this.describe);

  final (String, String) Function(PlayingItem item) describe;

  /// How long nothing may play before the controls go away: an āyah ending
  /// and the next one starting isn't a stop.
  static const linger = Duration(milliseconds: 1500);

  Timer? _idle;
  bool _shown = false;

  late final Listenable _sources = Listenable.merge([
    AyahAudio.instance.playing,
    WbwAudio.instance.playing,
    ReciteBack.instance.playing,
    AudioControl.paused,
    AudioControl.item,
  ]);

  /// Starts following the players.
  void watch() {
    _sources.addListener(_sync);
    _sync();
  }

  @visibleForTesting
  void unwatch() {
    _sources.removeListener(_sync);
    _idle?.cancel();
  }

  /// Whether the controls are up (tests).
  @visibleForTesting
  bool get shown => _shown;

  void _sync() {
    final item = AudioControl.item.value;
    final playing = AudioControl.isPlaying;
    final paused = AudioControl.paused.value;
    if (item != null && (playing || paused)) {
      _idle?.cancel();
      _idle = null;
      final (title, artist) = describe(item);
      final id = '${item.surah}:${item.ayah}:${item.word}:${item.reciter}';
      if (mediaItem.value?.id != id || mediaItem.value?.title != title) {
        mediaItem.add(MediaItem(id: id, title: title, artist: artist, album: 'Rāsikh'));
      }
      _shown = true;
      playbackState.add(PlaybackState(
        controls: [
          playing ? MediaControl.pause : MediaControl.play,
          MediaControl.stop,
        ],
        systemActions: const {MediaAction.playPause, MediaAction.stop},
        androidCompactActionIndices: const [0, 1],
        processingState: AudioProcessingState.ready,
        playing: playing,
      ));
      return;
    }
    if (!_shown) return;
    // Nothing playing: shown as stopped, and gone after a moment unless
    // something starts again.
    _idle ??= Timer(linger, _hide);
  }

  void _hide() {
    _idle = null;
    if (AudioControl.isPlaying || AudioControl.paused.value) return;
    _shown = false;
    playbackState.add(PlaybackState(
      processingState: AudioProcessingState.idle,
      playing: false,
    ));
    mediaItem.add(null);
  }

  // ── its buttons ──

  @override
  Future<void> play() async {
    if (AudioControl.paused.value) await AudioControl.togglePause();
  }

  @override
  Future<void> pause() async {
    if (!AudioControl.paused.value) await AudioControl.togglePause();
  }

  @override
  Future<void> stop() => AudioControl.stopAll();

  @override
  Future<void> click([MediaButton button = MediaButton.media]) async {
    if (_shown) await AudioControl.togglePause();
  }
}

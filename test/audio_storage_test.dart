import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:rasikh/core/audio.dart';

import 'test_support.dart';

/// Downloaded recitation: Rāsikh's own folder takes in the shared one once,
/// and what's deleted isn't fetched again by the weekly refresh.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  mockAudioPlugins();
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('rasikh_audio'));
  tearDown(() => tmp.deleteSync(recursive: true));

  test('the shared folder is taken in once, and the other app keeps its own',
      () async {
    final shared = Directory('${tmp.path}/shared')..createSync();
    Directory('${shared.path}/alafasy').createSync();
    File('${shared.path}/alafasy/001001.mp3').writeAsStringSync('a');
    File('${shared.path}/fetch_log.json').writeAsStringSync('{}');
    final own = Directory('${tmp.path}/own');

    await adoptSharedAudio(shared, own);
    expect(File('${own.path}/alafasy/001001.mp3').readAsStringSync(), 'a');
    expect(File('${own.path}/.adopted').existsSync(), isTrue);

    // Deleting ours leaves theirs; their log isn't ours.
    File('${own.path}/alafasy/001001.mp3').deleteSync();
    expect(File('${shared.path}/alafasy/001001.mp3').existsSync(), isTrue);
    File('${own.path}/fetch_log.json').writeAsStringSync('{"x":1}');
    expect(File('${shared.path}/fetch_log.json').readAsStringSync(), '{}');

    // Not again: what was deleted here stays deleted.
    await adoptSharedAudio(shared, own);
    expect(File('${own.path}/alafasy/001001.mp3').existsSync(), isFalse);
  });

  test('deleting audio forgets it, so the weekly refresh leaves it', () async {
    debugSetAudioRoot(tmp);
    Directory('${tmp.path}/husary').createSync();
    File('${tmp.path}/husary/002001.mp3').writeAsStringSync('v');
    Directory('${tmp.path}/wbw').createSync();
    File('${tmp.path}/wbw/002_001_001.mp3').writeAsStringSync('w');
    await debugFetchLogRecord('verse:husary:2:1');
    await debugFetchLogRecord('verse:husary:3:1');
    await debugFetchLogRecord('wbw:2:1:1');
    await debugFetchLogRecord('timings:6:2');

    await AyahAudio.instance.deleteSurah('husary', 2);
    expect(await debugFetchLogKeys(),
        unorderedEquals(['verse:husary:3:1', 'wbw:2:1:1', 'timings:6:2']));
    await WbwAudio.instance.deleteAll();
    await AyahAudio.instance.deleteTimings();
    expect(await debugFetchLogKeys(), ['verse:husary:3:1']);
    expect(File('${tmp.path}/husary/002001.mp3').existsSync(), isFalse);
    expect(File('${tmp.path}/wbw/002_001_001.mp3').existsSync(), isFalse);
  });
}

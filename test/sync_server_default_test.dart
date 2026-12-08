import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:rasikh/core/settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('a saved address is kept; a saved empty one gives way', () async {
    SharedPreferences.setMockInitialValues({});
    final a = AppSettings();
    await a.load();
    for (final (saved, want) in [
      ('', kDefaultSyncServer),
      ('https://own.example', 'https://own.example'),
    ]) {
      a.update(() => a.syncServer = saved);
      await Future<void>.delayed(const Duration(seconds: 1));
      final p = await SharedPreferences.getInstance();
      expect(p.getKeys().any((k) => '${p.get(k)}'.contains(jsonEncode(saved))),
          isTrue);
      final b = AppSettings();
      await b.load();
      expect(b.syncServer, want);
    }
  });
}

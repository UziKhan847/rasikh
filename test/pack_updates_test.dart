import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:rasikh/core/l10n.dart';
import 'package:rasikh/core/packs/pack_catalog.dart';
import 'package:rasikh/core/packs/pack_install.dart';
import 'package:rasikh/core/packs/pack_updates.dart';
import 'package:rasikh/data/mushaf.dart';
import 'package:rasikh/data/original/mushaf_packs.dart';
import 'package:rasikh/data/original/original_atlas.dart';
import 'package:rasikh/screens/mushaf/edition_picker.dart';

/// A downloaded print's update: found in the catalog, offered (or asked for,
/// if the one here is below the catalog's floor), and put in with every tier
/// this device has, together — or not at all.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp;
  late SimpleKeyPair key;
  late String publicKey;
  var app = 0;

  setUpAll(() async {
    tmp = Directory.systemTemp.createTempSync('rasikh_pack_updates');
    key = await Ed25519().newKeyPair();
    publicKey = base64.encode((await key.extractPublicKey()).bytes);
  });
  tearDownAll(() => tmp.deleteSync(recursive: true));
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    PackCatalog.debugReset();
    PackCatalog.debugBase = 'https://dl.test';
    PackCatalog.debugKey = publicKey;
    PackUpdates.instance.debugReset();
    PackInstall.root = '${tmp.path}/app${app++}';
    MushafPacks.downloadRoot = PackInstall.root;
  });
  tearDown(() {
    PackCatalog.debugBase = null;
    PackCatalog.debugKey = null;
    PackCatalog.client = http.Client.new;
    PackInstall.client = http.Client.new;
    PackInstall.root = null;
    MushafPacks.downloadRoot = null;
  });

  /// New Madani's [tier] as a pack zip; [mark] goes into its pages.json so
  /// the versions can be told apart.
  Uint8List zipOf(String tier, String mark) {
    final a = Archive();
    void add(String n, List<int> d) => a.add(ArchiveFile.bytes(n, d));
    const src = 'assets/quran/new_madani';
    final pages = jsonDecode(File('$src/pages.json').readAsStringSync()) as Map<String, dynamic>;
    add('pages.json', utf8.encode(jsonEncode({...pages, 'mark': mark})));
    add('$tier/mushaf_manifest.bin', File('$src/$tier/mushaf_manifest.bin').readAsBytesSync());
    add('$tier/shared.webp', File('$src/$tier/shared.webp').readAsBytesSync());
    add('$tier/pages/1.webp', File('$src/$tier/pages/1.webp').readAsBytesSync());
    return Uint8List.fromList(ZipEncoder().encode(a));
  }

  Map<String, dynamic> entry(String tier, int version, Uint8List zip, {int min = 0}) => {
        'edition': kNewMadaniPrint,
        'tier': tier,
        'version': version,
        'file': 'packs/newmadani-$tier-v$version.zip',
        'bytes': zip.length,
        'sha256': sha256.convert(zip).toString(),
        'unpacked': zip.length,
        if (min > 0) 'min': min,
      };

  /// The server: a signed catalog of [entries] and [zips] (path → bytes).
  /// Counts the catalog's fetches in [fetches].
  Future<void> serve(List<Map<String, dynamic>> entries, Map<String, List<int>> zips,
      {String issued = '2026-12-01T00:00:00Z', List<int>? fetches}) async {
    final bytes = utf8.encode(jsonEncode({'format': 1, 'issued': issued, 'packs': entries}));
    final sig = await Ed25519().sign(bytes, keyPair: key);
    final files = {
      'catalog.json': bytes,
      'catalog.json.sig': utf8.encode(base64.encode(sig.bytes)),
      ...zips,
    };
    http.Client c() => MockClient((req) async {
          final path = req.url.path.substring(1);
          if (path == 'catalog.json') fetches?.add(1);
          final body = files[path];
          return body == null ? http.Response('', 404) : http.Response.bytes(body, 200);
        });
    PackCatalog.client = c;
    PackInstall.client = c;
  }

  String marker() =>
      (jsonDecode(File('${PackInstall.dirOf(kNewMadaniPrint)}/pages.json').readAsStringSync()) as Map)['mark']
          as String;

  /// Version 1 of both tiers, downloaded.
  Future<void> haveV1() async {
    final hi = zipOf('high', 'v1'), lo = zipOf('low', 'v1');
    await serve([entry('high', 1, hi), entry('low', 1, lo)],
        {'packs/newmadani-high-v1.zip': hi, 'packs/newmadani-low-v1.zip': lo});
    await PackInstall.installAll(await PackCatalog.packs(refresh: true));
    expect(PackInstall.installedTiers(kNewMadaniPrint), {OriginalTier.high: 1, OriginalTier.low: 1});
  }

  test('a newer version: offered, both tiers together; put in, the new pages and versions', () async {
    await haveV1();
    final hi = zipOf('high', 'v2'), lo = zipOf('low', 'v2');
    await serve([entry('high', 2, hi), entry('low', 2, lo)],
        {'packs/newmadani-high-v2.zip': hi, 'packs/newmadani-low-v2.zip': lo},
        issued: '2026-12-05T00:00:00Z');
    final updates = PackUpdates.instance;
    await updates.check();
    final u = updates.of(kNewMadaniPrint)!;
    expect(u.required, isFalse);
    expect(PackUpdates.tiersOf(u), {OriginalTier.high, OriginalTier.low});
    expect(u.bytes, hi.length + lo.length);
    final before = updates.installed.value;
    await updates.install(u);
    expect(PackInstall.installedTiers(kNewMadaniPrint), {OriginalTier.high: 2, OriginalTier.low: 2});
    expect(marker(), 'v2');
    expect(updates.available, isEmpty);
    expect(updates.installed.value, before + 1, reason: 'the open muṣḥaf reopens');
    expect(MushafPacks.available(kNewMadaniPrint), isTrue);
  });

  test('below the catalog\'s floor: the update is required', () async {
    await haveV1();
    final hi = zipOf('high', 'v2'), lo = zipOf('low', 'v2');
    await serve([entry('high', 2, hi, min: 2), entry('low', 2, lo, min: 2)], {},
        issued: '2026-12-05T00:00:00Z');
    await PackUpdates.instance.check();
    final u = PackUpdates.instance.of(kNewMadaniPrint)!;
    expect(u.required, isTrue);
    expect(await PackUpdates.instance.noted(u), isFalse, reason: 'said every time');
  });

  test('the same version, or one downloaded before versions were kept: no update', () async {
    await haveV1();
    await PackUpdates.instance.check();
    expect(PackUpdates.instance.available, isEmpty);
    File('${PackInstall.dirOf(kNewMadaniPrint)}/installed.json').deleteSync();
    expect(PackInstall.installedTiers(kNewMadaniPrint), {OriginalTier.high: 1, OriginalTier.low: 1});
    PackUpdates.instance.debugReset();
    await PackUpdates.instance.check();
    expect(PackUpdates.instance.available, isEmpty);
  });

  test('a tier that fails to download: nothing here changes', () async {
    await haveV1();
    final hi = zipOf('high', 'v2'), lo = zipOf('low', 'v2');
    // The low zip on the server isn't the one the catalog vouches for.
    await serve([entry('high', 2, hi), entry('low', 2, lo)],
        {'packs/newmadani-high-v2.zip': hi, 'packs/newmadani-low-v2.zip': zipOf('low', 'forged')},
        issued: '2026-12-05T00:00:00Z');
    await PackUpdates.instance.check();
    final u = PackUpdates.instance.of(kNewMadaniPrint)!;
    await expectLater(PackUpdates.instance.install(u), throwsA(anything));
    expect(PackInstall.installedTiers(kNewMadaniPrint), {OriginalTier.high: 1, OriginalTier.low: 1});
    expect(marker(), 'v1');
    expect(PackUpdates.instance.of(kNewMadaniPrint), isNotNull, reason: 'still offered');
    expect(PackUpdates.instance.updating, isNull);
  });

  test('looked for once a day; while one is waiting, at every start', () async {
    await haveV1();
    final fetches = <int>[];
    await serve([entry('high', 1, zipOf('high', 'v1'))], {}, fetches: fetches);
    final updates = PackUpdates.instance;
    await updates.check();
    await updates.check();
    expect(fetches.length, 1, reason: 'the second within the day');
    updates.debugReset(); // a new start, the same day
    await updates.check();
    expect(fetches.length, 1, reason: 'nothing waiting: not again today');

    final hi = zipOf('high', 'v2');
    await serve([entry('high', 2, hi)], {}, issued: '2026-12-05T00:00:00Z', fetches: fetches);
    await updates.check(maxAge: Duration.zero);
    expect(updates.of(kNewMadaniPrint), isNotNull);
    updates.debugReset();
    await updates.check();
    expect(fetches.length, 3, reason: 'one waiting: looked at again at the start');
    expect(updates.of(kNewMadaniPrint), isNotNull);
  });

  testWidgets('the picker: a dot on the edition, and its Update row', (tester) async {
    await tester.runAsync(() async {
      await haveV1();
      final hi = zipOf('high', 'v2'), lo = zipOf('low', 'v2');
      await serve([entry('high', 2, hi), entry('low', 2, lo)], {},
          issued: '2026-12-05T00:00:00Z');
      await PackUpdates.instance.check();
    });
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: const Locale('en'),
      home: Scaffold(body: MushafEditionPicker(value: 'uthmani', onChanged: (_) {})),
    ));
    await tester.pump();
    expect(find.byKey(const ValueKey('edition-update-newmadani')), findsOneWidget);
    expect(find.byKey(const ValueKey('pack-update-go-newmadani')), findsOneWidget);
    expect(find.textContaining('Update available'), findsOneWidget);
  });
}

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:rasikh/core/marks/book_mushaf.dart';
import 'package:rasikh/core/marks/marks_model.dart';
import 'package:rasikh/core/marks/marks_persistence.dart';
import 'package:rasikh/core/marks/marks_store.dart';
import 'package:rasikh/core/settings.dart';
import 'package:rasikh/core/sync/wire.dart';

/// Each book its own muṣḥaf: remembered as it's read, switched to on
/// opening it — a shared book only if that's turned on.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<(MarksStore, AppSettings, BookMushaf)> boot({
    Set<String>? here,
  }) async {
    SharedPreferences.setMockInitialValues({});
    final s = AppSettings();
    await s.load();
    s.mushafScript = 'uthmani';
    final m = MarksStore(
      persistence: MemoryMarksPersistence(),
      saveDelay: Duration.zero,
    );
    await m.load();
    m.ensureActiveBook('Me');
    final c = BookMushaf(m, s, available: (x) => here?.contains(x) ?? true)
      ..start();
    addTearDown(c.dispose);
    return (m, s, c);
  }

  test(
    'the muṣḥaf read in is the book\'s; opening it again goes back to it',
    () async {
      final (m, s, _) = await boot();
      final a = m.activeBookId!;
      expect(m.book(a)!.mushaf, 'uthmani', reason: 'the one open as it starts');
      s.update(() => s.mushafScript = 'oldmadani');
      expect(m.book(a)!.mushaf, 'oldmadani');

      // A new book: nothing read in it yet, so nothing changes; it takes the
      // muṣḥaf open now.
      final b = m.createBook('Hifz 2').id;
      expect(s.mushafScript, 'oldmadani');
      expect(m.book(b)!.mushaf, 'oldmadani');
      s.update(() => s.mushafScript = 'indopakprint');
      expect(m.book(b)!.mushaf, 'indopakprint');
      expect(
        m.book(a)!.mushaf,
        'oldmadani',
        reason: 'the other book keeps its own',
      );

      m.setActiveBook(a);
      expect(s.mushafScript, 'oldmadani');
      m.setActiveBook(b);
      expect(s.mushafScript, 'indopakprint');
      await m.flush();
    },
  );

  test(
    'turned off: switching books leaves the muṣḥaf (and still remembers)',
    () async {
      final (m, s, _) = await boot();
      final a = m.activeBookId!;
      final b = m.createBook('Hifz 2').id;
      s.update(() => s.mushafScript = 'oldmadani');
      s.update(() => s.bookMushafOwn = false);
      m.setActiveBook(a);
      expect(s.mushafScript, 'oldmadani');
      expect(m.book(b)!.mushaf, 'oldmadani');
      await m.flush();
    },
  );

  test('a shared book: its owner\'s muṣḥaf only if turned on; never changed '
      'by a member', () async {
    final (m, s, _) = await boot();
    final mine = m.activeBookId!;
    m.upsertRemoteBook(
      MarkBook(
        id: 'shared1',
        name: 'Zayd',
        createdAt: 1,
        myRole: BookRole.listener,
        ownerAccountId: 'zayd',
        synced: true,
        mushaf: 'oldmadani',
        clientUpdated: 1,
      ),
    );
    m.setActiveBook('shared1');
    expect(
      s.mushafScript,
      'uthmani',
      reason: 'off by default: the listener\'s own',
    );
    s.update(() => s.mushafScript = 'indopakprint');
    expect(
      m.book('shared1')!.mushaf,
      'oldmadani',
      reason: 'the owner\'s to set',
    );
    m.setActiveBook(mine);
    s.update(() => s.bookMushafShared = true);
    m.setActiveBook('shared1');
    expect(s.mushafScript, 'oldmadani');
    await m.flush();
  });

  test('a muṣḥaf not on this device isn\'t switched to', () async {
    final (m, s, _) = await boot(here: {'uthmani'});
    final a = m.activeBookId!;
    s.update(() => s.mushafScript = 'oldmadani');
    m.createBook('Hifz 2');
    s.update(() => s.mushafScript = 'uthmani');
    m.setActiveBook(a);
    expect(s.mushafScript, 'uthmani');
    await m.flush();
  });

  test('on the wire and back; none is null', () {
    final b = MarkBook(
      id: 'b',
      name: 'B',
      createdAt: 1,
      mushaf: 'oldmadani',
      clientUpdated: 1,
    );
    final w = Wire.book(b, 'me');
    expect(w['mushaf'], 'oldmadani');
    expect(Wire.bookFrom(w, 'me').mushaf, 'oldmadani');
    expect(Wire.bookFrom({...w, 'mushaf': ''}, 'me').mushaf, isNull);
    expect(Wire.bookFrom({...w}..remove('mushaf'), 'me').mushaf, isNull);
    expect(MarkBook.fromJson(b.toJson()).mushaf, 'oldmadani');
  });
}

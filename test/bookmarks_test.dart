import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:rasikh/core/bookmarks.dart';
import 'package:rasikh/core/fluency/fluency_store.dart';
import 'package:rasikh/core/l10n.dart';
import 'package:rasikh/core/marks/marks_persistence.dart';
import 'package:rasikh/core/marks/marks_store.dart';
import 'package:rasikh/core/profiles.dart';
import 'package:rasikh/core/sync/lww_map.dart';
import 'package:rasikh/core/sync/sync_backend.dart';
import 'package:rasikh/core/sync/sync_engine.dart';
import 'package:rasikh/core/settings.dart';
import 'package:rasikh/data/mushaf.dart';
import 'package:rasikh/data/quran.dart';
import 'package:rasikh/screens/mushaf/mushaf_index_sheet.dart';
import 'package:rasikh/screens/mushaf/tool_circles.dart' show ToolCircles;
import 'package:rasikh/screens/mushaf_screen.dart';
import 'package:rasikh/screens/reader/reader_host.dart' show ReaderViewSwitch;

import 'test_support.dart';

/// Bookmarks of āyāt, pages and sūrahs, and the two small toggles above the
/// page: the page's bookmark, and switching profile.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    mockAudioPlugins();
    await QuranRepo.meta();
    await loadMushaf('uthmani');
  });

  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 6; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 40)));
      await t.pump(const Duration(milliseconds: 80));
    }
  }

  group('the store', () {
    test('all three kinds persist; a page goes by its first verse', () async {
      SharedPreferences.setMockInitialValues({});
      final p = ProgressStore();
      await p.load();
      p.toggleBookmark(36, 58);
      p.togglePageBookmark('uthmani', 42);
      p.toggleSurahBookmark(18);
      expect(p.isPageBookmarked('uthmani', 42), isTrue);
      expect(p.isPageBookmarked('uthmani', 43), isFalse);
      expect(p.isSurahBookmarked(18), isTrue);
      await Future<void>.delayed(Duration.zero);

      final again = ProgressStore();
      await again.load();
      expect(again.bookmarkItems.map((b) => b.kind),
          [BookmarkKind.surah, BookmarkKind.page, BookmarkKind.verse],
          reason: 'newest first');
      expect(again.bookmarks, [(36, 58)]);
      expect(again.isPageBookmarked('uthmani', 42), isTrue);
      final b = again.bookmarkItems[1];
      expect((b.surah, b.ayah), MushafRepo.firstVerseOfPage('uthmani', 42));
      again.togglePageBookmark('uthmani', 42);
      expect(again.isPageBookmarked('uthmani', 42), isFalse);
    });

    test('each mark book its own: the open book\'s show; kept per book', () async {
      SharedPreferences.setMockInitialValues({});
      var book = 'a';
      final p = ProgressStore()..currentBook = () => book;
      await p.load();
      p.toggleBookmark(2, 255);
      p.toggleSurahBookmark(18);
      book = 'b';
      p.bookChanged();
      expect(p.bookmarkItems, isEmpty, reason: 'book b has none');
      expect(p.isBookmarked(2, 255), isFalse);
      p.toggleBookmark(36, 1);
      book = 'a';
      p.bookChanged();
      expect(p.isBookmarked(2, 255), isTrue);
      expect(p.isSurahBookmarked(18), isTrue);
      expect(p.isBookmarked(36, 1), isFalse);
      await Future<void>.delayed(Duration.zero);

      final again = ProgressStore()..currentBook = () => 'b';
      await again.load();
      expect(again.bookmarks, [(36, 1)]);
      expect(again.bookmarksOfBook('a').length, 2);
    });

    test('the ones from before books: into the book open when there is one', () async {
      // Made with no book (saved as the app before books' bookmarks did).
      SharedPreferences.setMockInitialValues({});
      final before = ProgressStore();
      await before.load();
      before.toggleSurahBookmark(18);
      before.toggleBookmark(2, 255);
      await Future<void>.delayed(Duration.zero);
      String? book;
      final p = ProgressStore()..currentBook = () => book;
      await p.load();
      // No book yet (the marks not loaded, or none made): still shown.
      expect(p.bookmarks, [(2, 255)]);
      book = 'first';
      p.bookChanged();
      expect(p.bookmarksOfBook('first').length, 2);
      expect(p.bookmarksOfBook(''), isEmpty);
      book = 'other';
      p.bookChanged();
      expect(p.bookmarkItems, isEmpty, reason: 'only into the one that was open');
      // To the account's other devices: gone from no book, in the first.
      final state = p.bookmarkState.items;
      expect(state['0:2:255']!.$1, isNull);
      expect(state['first/0:2:255']!.$1, isTrue);
    });

    test('synced: each book\'s to its book; an older device\'s (no book) to the open one', () async {
      SharedPreferences.setMockInitialValues({});
      var book = 'a';
      final phone = ProgressStore()..currentBook = () => book;
      await phone.load();
      phone.toggleBookmark(1, 1);
      final desk = ProgressStore()..currentBook = () => 'b';
      await desk.load();
      desk.mergeBookmarks(phone.bookmarkState);
      expect(desk.bookmarkItems, isEmpty);
      expect(desk.bookmarksOfBook('a').single, const Bookmark(BookmarkKind.verse, 1, 1));
      // One from an app before books' bookmarks: the open book's.
      desk.mergeBookmarks(LwwMap({'0:3:7': (true, DateTime.now().millisecondsSinceEpoch)}));
      expect(desk.bookmarks, [(3, 7)]);
      // Taken off in a book on one device: off on the other.
      phone.toggleBookmark(1, 1);
      desk.mergeBookmarks(phone.bookmarkState);
      expect(desk.bookmarksOfBook('a'), isEmpty);
    });

    test('bookmarks saved before pages could be still load', () async {
      SharedPreferences.setMockInitialValues({});
      final first = ProgressStore();
      await first.load();
      first.toggleBookmark(2, 255);
      await Future<void>.delayed(Duration.zero);
      final prefs = await SharedPreferences.getInstance();
      final key = prefs.getKeys().firstWhere((k) => (prefs.getString(k) ?? '').contains('bookmarks'));
      final old = jsonDecode(prefs.getString(key)!) as Map<String, dynamic>
        ..remove('bookmarks')
        ..['marks'] = [
          [2, 255],
          [1, 5],
        ];
      await prefs.setString(key, jsonEncode(old));
      final again = ProgressStore();
      await again.load();
      expect(again.bookmarks, [(2, 255), (1, 5)]);
    });

    test('a page bookmark is the same place in another muṣḥaf', () {
      const b = Bookmark(BookmarkKind.page, 2, 255);
      expect(pageOfBookmark('uthmani', b),
          MushafRepo.pageForGlobalAyah('uthmani', MushafRepo.globalAyahOf(2, 255)));
      expect(pageOfBookmark('uthmani', const Bookmark(BookmarkKind.surah, 18, 1)),
          MushafRepo.surahPageSync('uthmani', 18));
    });
  });

  Future<(AppSettings, ProgressStore, ProfileStore, MarksStore)> pump(WidgetTester tester,
      {Size size = const Size(420, 900), double top = 0}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = FakeViewPadding(top: top);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final s = AppSettings();
    final p = ProgressStore();
    await s.load();
    await p.load();
    s
      ..onboarded = true
      ..toolHintSeen = true
      ..immersive = top > 0
      ..desktopMode = 'off';
    final disks = <String, MarksPersistence>{};
    final profiles =
        ProfileStore(persistenceFor: (d) => disks.putIfAbsent(d, MemoryMarksPersistence.new));
    await profiles.load(s);
    await profiles.addAccount('zaydid', name: 'Zayd', username: 'zayd');
    final m = MarksStore(persistence: MemoryMarksPersistence(), saveDelay: Duration.zero);
    await m.load();
    final sync = SyncEngine(store: m, backend: const NoServerBackend());
    addTearDown(sync.dispose);
    await tester.pumpWidget(SyncScope(engine: sync, child: ProfileScope(
      profiles: profiles,
      child: MarksScope(
        store: m,
        child: SettingsScope(
          settings: s,
          child: ProgressScope(
            progress: p,
            child: FluencyScope(
              store: FluencyStore(),
              child: MaterialApp(
                localizationsDelegates: AppLocalizations.localizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                locale: const Locale('en'),
                home: const MushafPageScreen(home: true, startPage: 50, script: 'uthmani'),
              ),
            ),
          ),
        ),
      ),
    )));
    await settle(tester);
    return (s, p, profiles, m);
  }

  const chip = ValueKey('profile-chip');

  for (final (name, size, top) in [
    ('immersive', const Size(412, 892), 48.0),
    ('immersive, narrow', const Size(360, 740), 40.0),
    ('landscape', const Size(845, 411), 0.0),
    ('landscape, small', const Size(640, 360), 0.0),
  ]) {
    testWidgets('a generated page, $name: the tajwīd and arrows toggles up top',
        (tester) async {
      final (s, _, _, m) = await pump(tester, size: size, top: top);
      final dir = Platform.environment['SHOTS'];
      const tajwid = ValueKey('tajwid-chip'), wasl = ValueKey('wasl-chip');
      final others = [
        chip,
        tajwid,
        wasl,
        if (top > 0) const ValueKey('page-bookmark-50') else const ValueKey('bookmarks-chip'),
      ].map((k) => tester.getRect(find.byKey(k).first)).toList();
      for (var i = 1; i < others.length; i++) {
        expect(others[i].overlaps(others[i - 1]), isFalse);
      }
      if (top > 0) {
        // Right of the camera, as Madani 1405's; the arrows right of it.
        final colours = tester.getRect(find.byKey(tajwid));
        final arrows = tester.getRect(find.byKey(wasl));
        expect(colours.left, closeTo(size.width / 2 + 22, 1));
        expect(arrows.left, greaterThan(colours.right));
        expect(arrows.right, lessThan(tester.getRect(find.byType(ReaderViewSwitch)).left));
      }
      final was = s.mushafTajwid;
      await tester.tap(find.byKey(tajwid));
      await tester.pump();
      expect(s.mushafTajwid, !was);
      await tester.tap(find.byKey(wasl));
      await settle(tester);
      expect(s.waslLevel, 1);
      if (dir != null) {
        await tester.runAsync(() async {
          final layer = tester.binding.renderViews.first.debugLayer! as OffsetLayer;
          final img = await layer.toImage(Offset.zero & size, pixelRatio: 1.5);
          final data = await img.toByteData(format: ui.ImageByteFormat.png);
          File('$dir/page-$name.png').writeAsBytesSync(data!.buffer.asUint8List());
        });
      }
      await tester.pump(const Duration(seconds: 5));
      await m.flush();
    });
  }

  testWidgets('the line above the page: sūrah, its profile toggle, the bookmark, the page '
      'number in the middle', (tester) async {
    final (_, p, _, m) = await pump(tester);
    final number = tester.getCenter(find.text('50').first);
    expect(number.dx, closeTo(210, 2), reason: 'still the middle');
    final meta = (await tester.runAsync(QuranRepo.meta))!;
    final surah = MushafRepo.firstVerseOfPage('uthmani', 50).$1;
    final name = tester.getRect(find.text(meta[surah - 1].tname).first);
    expect(find.text(meta[surah - 1].tname).first, findsOneWidget);
    expect(name.width, greaterThan(70), reason: 'the name whole, not cut short');
    final profile = tester.getRect(find.byKey(chip));
    final mark = tester.getRect(find.byKey(const ValueKey('page-bookmark-50')).first);
    expect(profile.left, greaterThanOrEqualTo(name.right - 1), reason: 'right of the sūrah');
    expect(mark.right, lessThanOrEqualTo(number.dx), reason: 'left of the number');
    expect(mark.left, greaterThanOrEqualTo(profile.right - 1));
    expect(mark.height, lessThan(30), reason: 'small');

    await tester.tap(find.byKey(const ValueKey('page-bookmark-50')).first);
    await tester.pump();
    expect(p.isPageBookmarked('uthmani', 50), isTrue);
    await tester.pump(const Duration(seconds: 5));
    await m.flush();
  });

  testWidgets('switching books: to where that book was last open; the setting off, it stays',
      (tester) async {
    final (s, p, _, m) = await pump(tester);
    int g(int page) {
      final (su, a) = MushafRepo.firstVerseOfPage('uthmani', page);
      return MushafRepo.globalAyahOf(su, a);
    }

    final a = m.createBook('A');
    await settle(tester);
    expect(p.lastMushafPage, 50, reason: 'a first book: nowhere to go');
    p.setBookPlace(a.id, g(80));
    final b = m.createBook('B');
    await settle(tester);
    expect(p.lastMushafPage, 50, reason: 'B has no page yet');
    p.setBookPlace(b.id, g(120));

    m.setActiveBook(a.id);
    await settle(tester);
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(p.lastMushafPage, 80);
    m.setActiveBook(b.id);
    await settle(tester);
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(p.lastMushafPage, 120);
    expect(p.placeOfBook(b.id), g(120));

    s.update(() => s.bookOpensAtItsPage = false);
    m.setActiveBook(a.id);
    await settle(tester);
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    expect(p.lastMushafPage, 120, reason: 'the page stays');
    await tester.pump(const Duration(seconds: 5));
    await m.flush();
  });

  testWidgets('the keyboard comes up over the page: nothing on it moves or shrinks',
      (tester) async {
    final (_, _, _, m) = await pump(tester);
    final dock = tester.getRect(find.byType(ToolCircles).first);
    final mark = tester.getRect(find.byKey(const ValueKey('page-bookmark-50')).first);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pump();
    expect(tester.getRect(find.byType(ToolCircles).first), dock, reason: 'the dock stays down');
    expect(tester.getRect(find.byKey(const ValueKey('page-bookmark-50')).first), mark);
    tester.view.resetViewInsets();
    await tester.pump(const Duration(seconds: 5));
    await m.flush();
  });

  testWidgets('immersive: the toggles go up into the band; the line stays', (tester) async {
    final (_, _, _, m) = await pump(tester, top: 40);
    final y = tester.getCenter(find.byKey(chip)).dy;
    expect(y, lessThan(40), reason: 'in the band');
    final mark = find.byKey(const ValueKey('page-bookmark-50'));
    expect(mark, findsOneWidget, reason: 'there, not also in the line');
    expect(tester.getCenter(mark).dy, lessThan(40));
    expect(tester.getCenter(find.text('50').first).dy, greaterThan(40), reason: 'the line stays');
    await m.flush();
  });

  testWidgets('side by side: the profile toggle under the view switch, by the dock, '
      'not on a page\'s rail', (tester) async {
    final (s, _, _, m) = await pump(tester, size: const Size(2000, 1170));
    s.update(() => s.desktopMode = 'on');
    await settle(tester);
    final profile = find.byKey(chip);
    expect(profile, findsOneWidget, reason: 'once, not also on a rail');
    final sw = tester.getRect(find.byType(ReaderViewSwitch).first);
    final at = tester.getRect(profile);
    expect(at.top, greaterThanOrEqualTo(sw.bottom), reason: 'under the switch');
    expect(at.top - sw.bottom, lessThan(20), reason: 'just under it');
    expect(at.center.dx, closeTo(sw.center.dx, 2), reason: 'lined up with it');
    // And the bookmarks under it: a tap opens them, in the index.
    final bm = tester.getRect(find.byKey(const ValueKey('bookmarks-chip')));
    expect(bm.top, greaterThanOrEqualTo(at.bottom));
    expect(bm.center.dx, closeTo(at.center.dx, 3));
    await tester.tap(find.byKey(const ValueKey('bookmarks-chip')));
    await tester.pumpAndSettle();
    final tabs = tester.widget<TabBar>(find.byType(TabBar));
    expect(tabs.controller!.index, tabs.tabs.length - 1, reason: 'on the Bookmarks tab');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump(const Duration(seconds: 5));
    await m.flush();
  });

  testWidgets('two clicks: the toggle, then the name', (tester) async {
    final (_, _, profiles, m) = await pump(tester);
    final before = profiles.active.id;
    await tester.tap(find.byKey(chip));
    await tester.pumpAndSettle();
    // No account: create one or sign in; the one here already, below.
    expect(find.text('Create account'), findsOneWidget);
    // The books too, one tap from another.
    expect(find.text('New book'), findsOneWidget);
    expect(find.text('All books…'), findsOneWidget);
    expect(find.text('Sign in'), findsOneWidget);
    await tester.tap(find.text('Zayd'));
    await tester.pumpAndSettle();
    await settle(tester);
    expect(profiles.active.id, isNot(before));
    expect(profiles.active.name, 'Zayd');
    await tester.pump(const Duration(seconds: 5));
    await m.flush();
  });

  testWidgets('the index: a sūrah\'s bookmark, and all three in its tab, each going there',
      (tester) async {
    final (_, p, _, m) = await pump(tester);
    p.toggleBookmark(2, 255);
    p.togglePageBookmark('uthmani', 100);
    await tester.tap(find.byTooltip('Index'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('surah-bookmark-2')));
    await tester.pump();
    expect(p.isSurahBookmarked(2), isTrue);
    final tabs = find.descendant(of: find.byType(MushafIndex), matching: find.byType(TabBar));
    await tester.dragUntilVisible(find.text('Bookmarks'), tabs, const Offset(-200, 0));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Bookmarks'));
    await tester.pumpAndSettle();
    expect(find.text('Al-Baqarah 2:255'), findsOneWidget);
    expect(find.text('Page 100'), findsOneWidget);
    await tester.tap(find.text('Page 100'));
    await tester.pumpAndSettle();
    await settle(tester);
    expect(find.byType(MushafIndex), findsNothing);
    expect(find.byKey(const ValueKey('page-bookmark-100')), findsWidgets);
    await tester.pump(const Duration(seconds: 5));
    await m.flush();
  });

  testWidgets('B bookmarks the page', (tester) async {
    final (_, p, _, m) = await pump(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
    await tester.pump();
    expect(p.isPageBookmarked('uthmani', 50), isTrue);
    await tester.pump(const Duration(seconds: 5));
    await m.flush();
  });
}

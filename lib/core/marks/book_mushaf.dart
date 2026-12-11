import '../settings.dart';
import 'marks_model.dart';
import 'marks_store.dart';

/// Each mark book its own muṣḥaf.
///
/// The muṣḥaf chosen while one of your books is open is remembered as that
/// book's ([MarkBook.mushaf]; synced, so a shared book carries its owner's).
/// Opening another book switches to its muṣḥaf: your own books if
/// [AppSettings.bookMushafOwn] (on by default), books shared with you if
/// [AppSettings.bookMushafShared] (off by default: a listener keeps the
/// muṣḥaf they know). A muṣḥaf whose files aren't on this device
/// ([available]) isn't switched to.
class BookMushaf {
  final MarksStore marks;
  final AppSettings settings;
  final bool Function(String script) available;
  BookMushaf(this.marks, this.settings, {required this.available});

  String? _book;
  String? _script;
  bool _started = false;

  void start() {
    marks.addListener(_check);
    settings.addListener(_check);
    _check();
  }

  void dispose() {
    marks.removeListener(_check);
    settings.removeListener(_check);
  }

  void _check() {
    if (!marks.ready) return;
    final id = marks.activeBookId;
    final b = id == null ? null : marks.book(id);
    final script = settings.mushafScript;
    if (!_started) {
      // As the app opens: the book and muṣḥaf as they were left.
      _started = true;
      _book = id;
      _script = script;
      if (b != null && b.mushaf == null) marks.setBookMushaf(b.id, script);
      return;
    }
    if (id != _book) {
      _book = id;
      _script = script;
      if (b == null) return;
      final want = b.mushaf;
      if (want == null) {
        // Never read in one: the one open now.
        marks.setBookMushaf(b.id, script);
        return;
      }
      final follow = b.myRole == BookRole.owner
          ? settings.bookMushafOwn
          : settings.bookMushafShared;
      if (follow && want != script && available(want)) {
        _script = want;
        settings.update(() => settings.mushafScript = want);
      }
      return;
    }
    if (script != _script) {
      // Another muṣḥaf, the same book: now its own.
      _script = script;
      if (b != null) marks.setBookMushaf(b.id, script);
    }
  }
}

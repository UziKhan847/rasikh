import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'keymap.dart';
import 'package:path_provider/path_provider.dart';
import 'package:qiraah_ui/design_prefs.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/mushaf.dart' show MushafLook;
import '../data/original/mushaf_packs.dart';
import '../ui/ornaments/tuning.dart';
import 'mushaf_style.dart';
import 'fluency/fluency_store.dart' show FluencyStore;
import 'marks/marks_store.dart';
import 'sync/lww_map.dart';
import 'theme.dart' show AppTheme, appThemeFrom;


/// The card reader's Indo-Pak script renders with DigitalKhattIndoPak.otf —
/// the same face the 15-line muṣḥaf uses (see CREDITS.md) — via a 1:1
/// codepoint transcode in `QuranRepo._transcodeIndopak` that aligns the
/// reader's text convention with the font's. PDMS Saleem is not involved and
/// was never shipped for the reader.
const bool kIndopakReaderAvailable = true;

/// The 15-line muṣḥaf's Indo-Pak script uses the same DigitalKhattIndoPak.otf
/// face (see CREDITS.md).
const bool kIndopakMushafAvailable = true;

/// The Nabr (Qurʾānic stress) module, after *Ṣawn al-Lisān ʿan al-Laḥn fī
/// al-Qurʾān*: hidden until the Shaykh has reviewed it and permission is
/// confirmed (tool/nabr/README.md). Reviewers turn on [AppSettings.nabrPreview]
/// (a long press on the āyah at the end of About).
const bool kNabrEnabled = false;

/// The muṣḥaf's look can be customised (Muṣḥaf style: frames, headers,
/// papers, ornaments, tuning). Off for now: every page is the one minimal
/// look (see [AppSettings.mushafLook]) — the styles and their code are kept.
const bool kMushafCustomization = false;


/// The marks server a build ships with (see AppSettings.syncServer).
const String kDefaultSyncServer = String.fromEnvironment('QIRAAH_SYNC_URL');

/// Reader & accessibility settings. The dyslexia-friendly options are real
/// interventions, not decoration:
///  * arabicScale       — larger glyphs reduce crowding
///  * letterTracking    — opt-in spacing between joined glyphs ("uncrowding")
///  * wordSpacing       — extra gaps between words
///  * paperMode         — warm low-contrast background (visual stress relief)
///  * dotEmphasis       — drills tint/badge the i'jam dots so ب/ت/ث differ
///  * focusWindow       — fluency drills show one word at a time
/// The app's settings — and the shared look's prefs ([DesignPrefs]): the
/// family's widgets find them through the [SettingsScope].
class AppSettings extends ChangeNotifier implements DesignPrefs {
  AppSettings() {
    DesignScope.lookup ??= SettingsScope.maybeOf;
  }

  bool dyslexiaMode = false;
  @override
  double arabicScale = 1.0; // 0.8 – 1.8
  @override
  double letterTracking = 0.0; // 0 – 10 logical px between glyphs
  @override
  double wordSpacing = 0.0; // 0 – 24
  @override
  bool paperMode = false;
  bool dotEmphasis = true;
  bool focusWindow = true;
  bool haptics = true;
  /// The app-wide theme: 'light' | 'mono' | 'night' | 'oled'.
  String appTheme = 'light';
  @override
  AppTheme get theme => appThemeFrom(appTheme);

  /// Each script's muṣḥaf look (ornaments, border, margin, running head,
  /// paper and tuning), as its printed muṣḥaf has its own.
  final Map<String, MushafStyle> mushafStyles = {
    'uthmani': MushafStyle.defaultsFor('uthmani'),
    'indopak': MushafStyle.defaultsFor('indopak'),
  };
  MushafStyle styleFor(String script) =>
      mushafStyles[script == 'indopak' ? 'indopak' : 'uthmani']!;

  /// The muṣḥaf script's own look ([styleFor] [mushafScript]): its page
  /// colours in the light theme ('cream' | 'white' | 'madani' | 'mono' |
  /// 'tile1'…'tile3'; the other themes have their own paper) and its
  /// ornaments, below.
  MushafStyle get _style => styleFor(mushafScript);
  String get mushafPaper => _style.paper;
  set mushafPaper(String v) => _style.paper = v;

  /// The muṣḥaf script's ornament colour, apart from its paper (see
  /// MushafStyle.ornament); in every theme but mono.
  String get mushafOrnament => _style.ornament;
  set mushafOrnament(String v) => _style.ornament = v;

  /// The night and OLED themes' muṣḥaf page: 'default' (theirs) or 'mono'
  /// (everything on it white).
  String mushafPaperDark = 'default';

  /// The muṣḥaf script's ornaments, each chosen on its own (see
  /// MushafStyle): sūrah header, āyah marker, page border, margin, and the
  /// tuning panel's overrides.
  String get orHeader => _style.header;
  set orHeader(String v) => _style.header = v;
  String get orMarker => _style.marker;
  set orMarker(String v) => _style.marker = v;
  String get orBorder => _style.border;
  set orBorder(String v) => _style.border = v;
  String get orMargin => _style.margin;
  set orMargin(String v) => _style.margin = v;
  Map<String, double> get orTune => _style.tune;
  set orTune(Map<String, double> v) => _style.tune = v;
  OrnamentTuning get ornamentTuning => _style.tuning;

  /// The slight gradients on hero cards, primary buttons and backgrounds.
  bool gradients = true;

  /// Lite mode, for slow devices: no animations (page fades, entrances,
  /// the tracing pulse), no blurred shadows, no gradients or ornaments, and
  /// the muṣḥaf drawn from its smaller glyph sheets. What the reader needs —
  /// recitation highlights, tajwīd colours, marks — is unchanged.
  @override
  bool lite = false;

  /// Memorize as verse cards: the āyah's font size (they're for large text).
  double memorizeCardFont = 36;

  /// Memorizing as cards: 'scroll' (reader-style, each card appearing below
  /// the last) or 'single' (one card at a time).
  String memorizeCardsView = 'scroll';

  /// Old Madani's āyah circle: 'classic', or 'modern' (the print's).
  String oldMadaniCircle = 'classic';

  /// Follow my recitation: its warning (it keeps your place, but judges
  /// neither mistakes nor tajwīd) has been read; the model tier chosen
  /// ('high' | 'low', null: the device's); a folder holding the model
  /// (desktop); and whether what's heard is shown (for tuning).
  bool followWarned = false;

  /// A phone on its side: the tools at the camera's end (else the other,
  /// away from it — where the hand that holds it may cover the port).
  bool dockByCamera = false;

  /// Switching to another book (of marks) opens the muṣḥaf where that book
  /// was last open; off: the page stays as it is.
  bool bookOpensAtItsPage = true;

  /// Opening one of your books switches to the muṣḥaf it was last read in.
  bool bookMushafOwn = true;

  /// Opening a book shared with you switches to its owner's muṣḥaf. Off by
  /// default: a listener keeps the muṣḥaf they know.
  bool bookMushafShared = false;
  String? followTier;
  String? followDir;
  bool followShowHeard = false;

  /// Following's microphone (an input's id; null: the system's), and
  /// whether what it hears is kept on this device to tune following by.
  String? followMic;
  bool followKeep = false;

  /// Following while words are hidden stays on the āyah being recited
  /// (see FollowSession.strict).
  bool followStrict = true;

  /// How long a book stays shared with someone, unless chosen otherwise when
  /// sharing: 'forever' (until the owner stops it), or so many days.
  String shareLength = 'forever';

  /// Reviewing: once a mark has been repeated this many times today, on to
  /// the next (0: off, one moves on oneself).
  int reviewRepTarget = 0;

  /// Memorizing as one recites: each āyah said this many times before the
  /// next, hidden again after each (0: off, once through; -1: no limit,
  /// until one moves on).
  int memorizeRepeat = 0;

  /// Searching by voice (say «ابحث», then the words): off unless switched
  /// on — it keeps the microphone on while a muṣḥaf or the Reader is open.
  bool voiceSearch = false;

  /// The printed muṣḥafs' folders on this device, by script (the same map
  /// as [MushafPacks.dirs]).
  Map<String, String> get packDirs => MushafPacks.dirs;

  /// The size of the āyah in fluency's verse review.
  double fluencyCardFont = 40;

  /// Review as verse cards: the āyah's font size.
  double reviewCardFont = 30;

  /// Review as verse cards: under the card, the marked word large, with
  /// its comment and replies.
  bool reviewCardWord = true;

  /// Memorize: what a tap does — 'play' (a revealed word plays; revealing is
  /// done from the bar), 'word' or 'verse' (the screen's left half reveals
  /// the next word or āyah, its right half goes back), 'split' (the same,
  /// words in the top half and āyāt in the bottom), or 'pad' (one hand: a
  /// small thumb pad in a bottom corner does all four; taps on the page
  /// play, as with 'play').
  String memorizeTap = 'play';
  bool get memorizeTapReveals =>
      memorizeTap != 'play' && memorizeTap != 'pad';
  bool get memorizePad => memorizeTap == 'pad';

  /// The thumb pad's corner ('right' or 'left') and whether its guide (the
  /// zones' outlines and arrows) shows; hidden, the zones still work.
  String memorizePadSide = 'right';
  bool memorizePadGuide = true;

  /// The index's Pages tab as a list (each page's marks by kind), not a grid.
  bool indexPagesList = false;

  /// Focus mode: the muṣḥaf and memorize, bare — just the page (no bars,
  /// running head or frame; the system bars hidden too), and memorize with
  /// only its essential controls. A tap still brings the muṣḥaf's bars back.
  bool focusMode = false;

  /// Light → dark (night) → OLED → light: the app's brightness, the muṣḥaf
  /// on its plain page for each (call inside [update]).
  void cycleBrightness() {
    appTheme = switch (appTheme) {
      'light' || 'mono' => 'night',
      'night' => 'oled',
      _ => 'light',
    };
    mushafPaperDark = 'default';
  }

  /// Shows the Nabr module before [kNabrEnabled], for its reviewers.
  bool nabrPreview = false;
  bool get nabrShown => kNabrEnabled || nabrPreview;

  /// The muṣḥaf's running head, focus mode applied.
  bool get mushafHeaderShown =>
      mushafHeader && !focusMode && !styleFor(mushafScript).edge;

  /// The muṣḥaf's look for [script]: the ornaments as chosen, Lite mode
  /// applied (plain headers and markers, artwork borders as a line, the
  /// juzʼ as text) and — with [focus] — focus mode's bare page.
  MushafLook mushafLook(String script, {bool focus = true}) {
    if (focus && focusMode) return MushafLook(script: script);
    if (!kMushafCustomization) {
      // The one look: edge to edge, no frame or margins, the script's own
      // sūrah headers and āyah markers (plain ones in Lite mode).
      return MushafLook.resolve(script,
          header: lite ? 'plain' : 'auto',
          marker: lite ? 'font' : 'auto',
          border: 'none',
          margin: 'none',
          head: 'inside',
          edge: true);
    }
    final st = styleFor(script);
    return MushafLook.resolve(
      script,
      header: lite ? 'plain' : st.header,
      marker: lite ? 'font' : st.marker,
      border: lite && !const ['none', 'line', 'double'].contains(st.border)
          ? 'line'
          : st.border,
      margin: lite && st.margin != 'none' ? 'text' : st.margin,
      head: st.head,
      edgeTop: st.edgeTop,
      edgeRuku: st.edgeRuku,
      edgeBottom: st.edgeBottom,
      edge: st.edge,
      tune: st.tuning,
    );
  }

  /// The one-time "this device seems slow — turn on Lite mode?" offer has
  /// been made (see core/jank_watch.dart).
  bool liteSuggested = false;

  /// What to draw, Lite mode applied: read these, not [gradients],
  /// [orHeader], [orMarker].
  @override
  bool get useGradients => gradients && !lite;
  String get headerStyle => lite ? 'plain' : orHeader;
  String get markerStyle => lite ? 'font' : orMarker;

  /// Any ornament at all (the reader's gold markers follow it).
  bool get useOrnate => headerStyle != 'plain' || markerStyle != 'font';

  /// The first-launch welcome has been finished or skipped.
  bool onboarded = false;

  @override
  String language = 'en'; // en | ar | ur | fr | es
  /// 'arabic' (Fatḥah/Ḍammah/Kasrah/Sukūn…) | 'indopak' (Zabar/Paish/Zair/Jazm…)
  /// — the tashkīl mark names shown app-wide (tashkilName() in
  /// glyph_names.dart). Defaults per-language in load(); user-overridable.
  String tashkilTerms = 'arabic';
  String quranScript = 'uthmani'; // 'uthmani' (Madani) | 'indopak' — card reader only
  String mushafScript = 'uthmani'; // 'uthmani' | 'indopak' — 15-line muṣḥaf's own, independent of quranScript
  bool mushafHeader = true; // traditional page header: sūrah · page · juzʼ
  /// Word marks (mistake / tajwīd / …) are drawn on the muṣḥaf and reader,
  /// and whether marks that have since been fixed still show (in green).
  bool showMarks = true;

  /// Keyboard shortcuts changed from their defaults: an action's name → its
  /// encoded key (see [Keymap]).
  Map<String, String> keyBindings = {};
  Keymap get keymap => Keymap(keyBindings);

  /// Breath marks (where to stop and start again) on the page.
  bool showBreath = true;

  /// Desktop mode: how a tap marks. 'tap' steps through the kinds; 'pen' uses
  /// the pen chosen ([markPen], a [MarkType] code).
  String markMethod = 'tap';
  String markPen = 'mistake';
  bool showFixedMarks = true;
  /// Listener name last used for a marking session (pre-fills the next one).
  String lastListener = '';
  /// Address of the self-hosted marks server (PocketBase). Empty = sync not
  /// set up; a build can preset it with --dart-define=QIRAAH_SYNC_URL=….
  String syncServer = kDefaultSyncServer;
  /// Desktop muṣḥaf view: 'spread' (two pages), 'single' (one page at 1.6×,
  /// scrolls) or 'fill' (one page as wide as the window, scrolls).
  String mushafView = 'spread';
  /// Phone muṣḥaf on its side: two facing pages instead of one page across
  /// the full width.
  bool mushafPhoneSpread = false;

  /// The Hifẓ home on its side: 'two' facing pages, 'one' as wide as they
  /// are, or 'wide' across the whole width (see HifzLayout.pages).
  String hifzLandscapePages = 'two';

  /// What a tap on Mark starts: 'recitation', or a fluency tool ('slow',
  /// 'pair', 'chunk') — the last one held Mark to choose.
  String markKind = 'recitation';

  /// What a tap on Review starts: 'mushaf' or 'cards' (the recitation
  /// marks), or 'fluency' (verse by verse) — the last one chosen.
  String reviewAs = 'mushaf';

  /// What Review goes over: 'marks' (memorization), 'fluency', or 'all'.
  String reviewScope = 'marks';

  /// The circles' first-run hint has been seen (a circle used).
  bool toolHintSeen = false;
  bool mushafTajwid = false; // tajwīd colours on the muṣḥaf page

  /// Connection arrows, on the generated muṣḥafs and in the Reader: from the
  /// last letter read to the next one read past a hamzat al-waṣl. 0: off,
  /// 1: between words, 2: within them too (وَٱلشَّمۡسِ).
  int waslLevel = 0;

  /// The vowel to begin with on a hamzat al-waṣl, at an āyah's start or after
  /// a stop.
  bool waslVowels = false;

  /// The app in the colours of the muṣḥaf read, where it has its own (the
  /// Indo-Pak print's black and white, the Bahrainy's blue and gold, the
  /// 1405's with its tajwīd): lib/core/edition_theme.dart.
  bool matchMushaf = true;

  /// The marks' export: lines from the words to their notes, and what its
  /// file's name says (whose, which mark book, the pages, the date).
  bool exportLines = true;
  bool exportNameProfile = true, exportNameBook = true;
  bool exportNamePages = true, exportNameDate = true;

  /// A whole printed page — its border, margins, header and footer — where
  /// the print has them (Indo-Pak); off: the text alone, filling the room.
  bool mushafMargins = false;
  bool immersive = false; // hide system bars app-wide (edge-to-edge reading)
  double quranFontScale = 30 / 26; // reader Arabic size ÷ 26 (default 30px)
  double traceTolerance = 1.0; // 0.6 strict – 1.8 lenient (Tracing Studio guidance radius)
  double wbwGap = 10; // gap between words / segments (4–30)
  int wbwGroup = 1; // words per segment: 1–6
  bool wbwNewline = false; // each segment on its own line
  String wbwAlign = 'right'; // 'right' | 'center' — verse alignment
  bool stripTashkil = false; // hide ḥarakāt for clearer letter shapes
  bool tajwidColors = false; // tajwīd color-coding in the reader
  @override
  String desktopMode = 'auto'; // 'auto'|'on'|'off'
  /// Reader layout: the word grid (true) or flowing āyah cards (false).
  bool wordByWord = false;
  bool readerHeaderCollapsed = false; // retract the reader control panel
  String fontIndopak = 'DigitalKhattIndoPak';
  String reciter = 'tunaiji'; // 'tunaiji' | 'alafasy' | 'husary'
  String readerLayout = 'cards'; // 'cards' | 'mushaf' (continuous flow)

  /// The Reader's view, as last left: 'verses' (the layouts above) or
  /// 'page' (the 15-line muṣḥaf).
  String readerView = 'verses';
  String reciteFlow = 'single'; // 'single' | 'auto' (continue) | 'repeat'
  /// The recitation player: 'pinned' (docked) | 'floating' (draggable card)
  /// | 'hidden' (a round restore button only).
  String playerDock = 'pinned';
  bool get playerBarPinned => playerDock != 'floating';
  set playerBarPinned(bool v) => playerDock = v ? 'pinned' : 'floating';
  bool playerMinimised = false;
  double playbackSpeed = 1.0; // 0.75 | 1 | 1.25
  bool followAlong = true; // auto-scroll to the āyah being recited

  /// Learning: the daily goal in minutes (5/10/15/20), and the local daily
  /// reminder (time of day as minutes after midnight).
  int dailyGoalMinutes = 10;
  bool reminderOn = false;
  int reminderMinutes = 20 * 60;

  /// Desktop: the sidebar is collapsed to nothing.
  @override
  bool sidebarCollapsed = false;

  static const _key = 'noor.settings.v1';

  /// Which dark the dark-mode button comes back to.
  String darkTheme = 'night';

  bool get isDarkTheme => appTheme == 'night' || appTheme == 'oled';

  /// Light to dark or back, the muṣḥaf on its plain page (call inside [update]).
  void toggleDark() {
    final mono = isMonochrome;
    if (isDarkTheme) {
      darkTheme = appTheme;
      appTheme = mono ? 'mono' : 'light';
    } else {
      appTheme = darkTheme;
    }
    mushafPaperDark = mono ? 'mono' : 'default';
  }

  /// Black, white and greys: the light mono theme, or a dark one's mono page.
  bool get isMonochrome => isDarkTheme ? mushafPaperDark == 'mono' : appTheme == 'mono';

  /// (Call inside [update].)
  void setMonochrome(bool on) {
    if (isDarkTheme) {
      mushafPaperDark = on ? 'mono' : 'default';
    } else {
      appTheme = on ? 'mono' : 'light';
    }
  }

  /// Where the pages stand in a wide window: 'left' | 'center' | 'right', or
  /// 'auto' (away from the dock).
  String pagesAlign = 'auto';

  void setTheme(String id) {
    appTheme = id;
    notifyListeners();
    save();
  }

  void enableDyslexiaPreset() {
    dyslexiaMode = true;
    arabicScale = 1.35;
    letterTracking = 0.0; // keep words joined by default; user may add
    wordSpacing = 10;
    paperMode = true;
    dotEmphasis = true;
    focusWindow = true;
    notifyListeners();
    save();
  }

  Timer? _saveDebounce;

  // UI feedback (notifyListeners) is immediate; the disk write is debounced
  // so continuous slider drags (word gap, font scale, comfort sliders) don't
  // fire a SharedPreferences write — jsonEncode + a platform-channel call —
  // on every drag delta.
  void update(VoidCallback fn) {
    fn();
    notifyListeners();
    _saveDebounce?.cancel();
    _saveDebounce = Timer(const Duration(milliseconds: 250), save);
  }

  /// Cancels any pending debounced write and saves immediately — call before
  /// the app is backgrounded/closed so a very recent change isn't lost.
  Future<void> flush() {
    _saveDebounce?.cancel();
    _saveDebounce = null;
    return save();
  }

  @override
  void dispose() {
    _saveDebounce?.cancel();
    super.dispose();
  }

  /// Each script's look. From before they were per script (one shared set
  /// of ornament slots, or earlier still one "ornaments" style): the new
  /// printed looks, once.
  void _loadOrnaments(Map<String, dynamic> m) {
    final saved = m['mushafStyles'];
    for (final script in const ['uthmani', 'indopak']) {
      final one = saved is Map ? saved[script] : null;
      mushafStyles[script] = one is Map
          ? MushafStyle.fromJson(script, one.cast<String, dynamic>())
          : MushafStyle.defaultsFor(script);
    }
    // The Madani default was its printed look (all "auto" on the Madani
    // paper); it's now white, and "auto" the new default.
    final u = mushafStyles['uthmani']!;
    if (u.paper == 'madani' &&
        [u.header, u.marker, u.border, u.margin, u.head]
            .every((v) => v == 'auto')) {
      u.paper = 'white';
    }
  }

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    final raw = p.getString(_key);
    if (raw == null) return;
    final m = jsonDecode(raw) as Map<String, dynamic>;
    dyslexiaMode = m['dys'] ?? false;
    arabicScale = (m['scale'] ?? 1.0).toDouble();
    letterTracking = (m['track'] ?? 0.0).toDouble();
    wordSpacing = (m['word'] ?? 0.0).toDouble();
    paperMode = m['paper'] ?? false;
    dotEmphasis = m['dots'] ?? true;
    focusWindow = m['focus'] ?? true;
    haptics = m['haptics'] ?? true;
    // The redesign's four themes; before it, a light/dark/oled mode across
    // two colour families.
    appTheme = m['theme'] as String? ??
        switch (m['mode']) { 'dark' => 'night', 'oled' => 'oled', _ => 'light' };
    darkTheme = m['darkTheme'] == 'oled' ? 'oled' : 'night';
    mushafPaperDark = m['mushafPaperDark'] as String? ?? 'default';
    _loadOrnaments(m);
    gradients = m['gradients'] ?? true;
    lite = m['lite'] ?? false;
    memorizeCardFont = (m['memorizeCardFont'] as num?)?.toDouble() ?? 36;
    memorizeCardsView = m['memorizeCardsView'] as String? ?? 'scroll';
    oldMadaniCircle = m['madaniCircle'] as String? ?? 'classic';
    followWarned = m['followWarned'] == true;
    dockByCamera = m['dockByCamera'] == true;
    bookOpensAtItsPage = m['bookOpensAtItsPage'] != false;
    bookMushafOwn = m['bookMushafOwn'] != false;
    bookMushafShared = m['bookMushafShared'] == true;
    followTier = m['followTier'] as String?;
    followDir = m['followDir'] as String?;
    followShowHeard = m['followShowHeard'] == true;
    followMic = m['followMic'] as String?;
    followKeep = m['followKeep'] == true;
    followStrict = m['followStrict'] != false;
    reviewRepTarget = ((m['reviewRepTarget'] as num?)?.toInt() ?? 0).clamp(0, 100);
    memorizeRepeat = ((m['memorizeRepeat'] as num?)?.toInt() ?? 0).clamp(-1, 100);
    shareLength = switch (m['shareLength']) {
      final String v when v == 'forever' || (int.tryParse(v) ?? 0) > 0 => v,
      _ => 'forever',
    };
    voiceSearch = m['voiceSearch'] == true;
    MushafPacks.dirs = {
      for (final e in ((m['packDirs'] as Map?) ?? const {}).entries)
        if (e.key is String && e.value is String) e.key as String: e.value as String,
    };
    fluencyCardFont = (m['fluencyCardFont'] as num?)?.toDouble() ?? 40;
    reviewCardFont = (m['reviewCardFont'] as num?)?.toDouble() ?? 30;
    reviewCardWord = m['reviewCardWord'] ?? true;
    // Before the verse option: tap-to-reveal on or off.
    memorizeTap = m['memorizeTap'] as String? ??
        (m['memorizeTapReveals'] == true ? 'word' : 'play');
    memorizePadSide = m['memorizePadSide'] as String? ?? 'right';
    memorizePadGuide = m['memorizePadGuide'] as bool? ?? true;
    indexPagesList = m['indexPagesList'] as bool? ?? false;
    focusMode = m['focusMode'] ?? false;
    nabrPreview = m['nabrPreview'] ?? false;
    liteSuggested = m['liteSuggested'] ?? false;
    // An install from before the welcome existed has already found its way.
    onboarded = m['onboarded'] ?? true;
    language = m['lang'] ?? 'en';
    // Urdu Qaidah teaching conventionally uses Zabar/Zair/Paish/Jazm, not
    // the Arabic mark names — default accordingly, but stay overridable.
    tashkilTerms = m['tashkilTerms'] ?? (language == 'ur' ? 'indopak' : 'arabic');
    wbwGap = (m['wbwGap'] ?? 10.0).toDouble();
    wbwGroup = (m['wbwGroup'] ?? 1) as int;
    wbwNewline = m['wbwNl'] ?? false;
    wbwAlign = m['wbwAlign'] ?? 'right';
    stripTashkil = m['strip'] ?? false;
    tajwidColors = m['tajwid'] ?? false;
    desktopMode = m['desktop'] ?? 'auto';
    // 'wbw' once meant "tappable words", which every layout now has; the
    // word grid is a layout of its own, off unless chosen.
    wordByWord = m['wbwGrid'] ?? false;
    readerHeaderCollapsed = m['hdrCol'] ?? false;
    fontIndopak = m['fontI'] ?? 'DigitalKhattIndoPak';
    // Anyone persisted on a removed/placeholder Indo-Pak face (the bundled
    // IndoPak.ttf or PDMS Saleem, both gone; or UthmanicHafs, the fallback
    // used while the reader's Indo-Pak was gated) gets migrated onto the
    // real face now that it's bundled and the gate is lifted.
    if (fontIndopak == 'IndoPak' ||
        fontIndopak == 'PDMSSaleem' ||
        fontIndopak == 'UthmanicHafs') {
      fontIndopak = 'DigitalKhattIndoPak';
    }
    quranScript = m['script'] ?? 'uthmani';
    if (!kIndopakReaderAvailable && quranScript == 'indopak') quranScript = 'uthmani';
    mushafScript = m['mushafScript'] ?? 'uthmani';
    if (!kIndopakMushafAvailable && mushafScript == 'indopak') mushafScript = 'uthmani';
    mushafHeader = m['mushafHeader'] ?? true;
    showMarks = m['showMarks'] ?? true;
    showBreath = m['showBreath'] ?? true;
    pagesAlign = switch (m['pagesAlign']) {
      'left' => 'left',
      'center' => 'center',
      'right' => 'right',
      _ => 'auto',
    };
    keyBindings = (m['keyBindings'] as Map?)?.cast<String, String>() ?? {};
    markMethod = m['markMethod'] == 'pen' ? 'pen' : 'tap';
    markPen = m['markPen'] as String? ?? 'mistake';
    showFixedMarks = m['showFixedMarks'] ?? true;
    lastListener = m['lastListener'] ?? '';
    // Saved empty by a build without an address: not a choice, so it
    // doesn't hide the one this build ships with.
    final String savedServer = m['syncServer'] ?? '';
    syncServer = savedServer.isEmpty ? kDefaultSyncServer : savedServer;
    mushafView = m['mushafView'] ??
        ((m['mushafFillW'] ?? false) == true ? 'fill' : 'spread');
    immersive = m['immersive'] ?? false;
    mushafPhoneSpread = m['mushafPhoneSpread'] ?? false;
    hifzLandscapePages = m['hifzLandscapePages'] as String? ?? 'two';
    // (The fluency tools were three kinds; now one, a tap stepping through.)
    markKind = m['markKind'] == 'recitation' || m['markKind'] == null ? 'recitation' : 'fluency';
    reviewAs = m['reviewAs'] == 'cards' ? 'cards' : 'mushaf';
    reviewScope = switch (m['reviewScope'] ?? (m['reviewAs'] == 'fluency' ? 'fluency' : null)) {
      'fluency' => 'fluency',
      'all' => 'all',
      _ => 'marks',
    };
    toolHintSeen = m['toolHintSeen'] ?? false;
    mushafTajwid = m['mushafTajwid'] ?? false;
    // (On or off, before there were levels.)
    waslLevel = ((m['waslLevel'] ?? (m['waslArrows'] == true ? 1 : 0)) as int).clamp(0, 2);
    waslVowels = m['waslVowels'] ?? false;
    matchMushaf = m['matchMushaf'] ?? true;
    exportLines = m['exportLines'] ?? true;
    exportNameProfile = m['exportNameProfile'] ?? true;
    exportNameBook = m['exportNameBook'] ?? true;
    exportNamePages = m['exportNamePages'] ?? true;
    exportNameDate = m['exportNameDate'] ?? true;
    mushafMargins = m['mushafMargins'] ?? false;
    reciter = m['reciter'] ?? 'tunaiji';
    readerLayout = m['readerLayout'] ?? 'cards';
    readerView = m['readerView'] as String? ?? 'verses';
    reciteFlow = m['reciteFlow'] ?? 'single';
    quranFontScale = (m['qfont'] ?? 30 / 26).toDouble();
    traceTolerance = (m['traceTol'] ?? 1.0).toDouble();
    playerDock = m['playerDock'] as String? ??
        ((m['playerPinned'] ?? true) ? 'pinned' : 'floating');
    playerMinimised = m['playerMin'] ?? false;
    playbackSpeed = ((m['speed'] ?? 1.0) as num).toDouble();
    followAlong = m['follow'] ?? true;
    dailyGoalMinutes = (m['goalMin'] ?? 10) as int;
    reminderOn = m['remind'] ?? false;
    reminderMinutes = (m['remindAt'] ?? 20 * 60) as int;
    sidebarCollapsed = m['sideMin'] ?? false;
  }

  Future<void> save() async {
    final p = await SharedPreferences.getInstance();
    await p.setString(
      _key,
      jsonEncode({
        'dys': dyslexiaMode,
        'scale': arabicScale,
        'track': letterTracking,
        'word': wordSpacing,
        'paper': paperMode,
        'dots': dotEmphasis,
        'focus': focusWindow,
        'haptics': haptics,
        'theme': appTheme,
        'darkTheme': darkTheme,
        'mushafPaperDark': mushafPaperDark,
        'mushafStyles': {
          for (final e in mushafStyles.entries) e.key: e.value.toJson(),
        },
        'gradients': gradients,
        'lite': lite,
        'memorizeCardFont': memorizeCardFont,
        'memorizeCardsView': memorizeCardsView,
        'madaniCircle': oldMadaniCircle,
        'followWarned': followWarned,
        'dockByCamera': dockByCamera,
        'bookOpensAtItsPage': bookOpensAtItsPage,
        'bookMushafOwn': bookMushafOwn,
        'bookMushafShared': bookMushafShared,
        'followTier': followTier,
        'followDir': followDir,
        'followShowHeard': followShowHeard,
        'followMic': followMic,
        'followKeep': followKeep,
        'followStrict': followStrict,
        'shareLength': shareLength,
        'reviewRepTarget': reviewRepTarget,
        'memorizeRepeat': memorizeRepeat,
        'voiceSearch': voiceSearch,
        'packDirs': packDirs,
        'fluencyCardFont': fluencyCardFont,
        'reviewCardFont': reviewCardFont,
        'reviewCardWord': reviewCardWord,
        'memorizeTap': memorizeTap,
        'memorizePadSide': memorizePadSide,
        'memorizePadGuide': memorizePadGuide,
        'indexPagesList': indexPagesList,
        'focusMode': focusMode,
        'nabrPreview': nabrPreview,
        'liteSuggested': liteSuggested,
        'onboarded': onboarded,
        'lang': language,
        'tashkilTerms': tashkilTerms,
        'wbwGap': wbwGap,
        'wbwGroup': wbwGroup,
        'wbwNl': wbwNewline,
        'wbwAlign': wbwAlign,
        'hdrCol': readerHeaderCollapsed,
        'strip': stripTashkil,
        'tajwid': tajwidColors,
        'desktop': desktopMode,
        'wbwGrid': wordByWord,
        'fontI': fontIndopak,
        'script': quranScript,
        'mushafScript': mushafScript,
        'mushafHeader': mushafHeader,
        'showMarks': showMarks,
        'showBreath': showBreath,
        'pagesAlign': pagesAlign,
        'keyBindings': keyBindings,
        'markMethod': markMethod,
        'markPen': markPen,
        'showFixedMarks': showFixedMarks,
        'lastListener': lastListener,
        'syncServer': syncServer,
        'mushafView': mushafView,
        'immersive': immersive,
        'mushafPhoneSpread': mushafPhoneSpread,
        'hifzLandscapePages': hifzLandscapePages,
        'markKind': markKind,
        'reviewAs': reviewAs,
        'reviewScope': reviewScope,
        'toolHintSeen': toolHintSeen,
        'mushafTajwid': mushafTajwid,
        'waslLevel': waslLevel,
        'waslVowels': waslVowels,
        'matchMushaf': matchMushaf,
        'exportLines': exportLines,
        'exportNameProfile': exportNameProfile,
        'exportNameBook': exportNameBook,
        'exportNamePages': exportNamePages,
        'exportNameDate': exportNameDate,
        'mushafMargins': mushafMargins,
        'qfont': quranFontScale,
        'traceTol': traceTolerance,
        'reciter': reciter,
        'readerLayout': readerLayout,
        'readerView': readerView,
        'reciteFlow': reciteFlow,
        'playerDock': playerDock,
        'playerMin': playerMinimised,
        'speed': playbackSpeed,
        'follow': followAlong,
        'goalMin': dailyGoalMinutes,
        'remind': reminderOn,
        'remindAt': reminderMinutes,
        'sideMin': sidebarCollapsed,
      }),
    );
  }
}

class SettingsScope extends InheritedNotifier<AppSettings> {
  const SettingsScope({super.key, required AppSettings settings, required super.child})
      : super(notifier: settings);
  static AppSettings of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SettingsScope>()!.notifier!;
  static AppSettings? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SettingsScope>()?.notifier;
}

enum BookmarkKind { verse, page, surah }

/// A place kept: an āyah; a page, by its first verse; a sūrah, by its first.
class Bookmark {
  final BookmarkKind kind;
  final int surah, ayah;
  const Bookmark(this.kind, this.surah, this.ayah);

  @override
  bool operator ==(Object other) =>
      other is Bookmark && other.kind == kind && other.surah == surah && other.ayah == ayah;
  @override
  int get hashCode => Object.hash(kind, surah, ayah);
}

/// Stars-per-activity progress, persisted as JSON.
/// One card in the spaced-repetition review queue (Leitner boxes). A wrong
/// answer resets it to box 0 (due now); each correct review promotes it to a
/// longer interval; a correct answer past the last box graduates it out.
/// [distractors] preserves the other options the learner saw, so the review
/// re-asks an equally plausible question rather than an easier one.
///
/// Keyed by [id] — a stable identifier from the underlying data (e.g.
/// `'tashkil.shadda'`, `'letter.ب'`), NOT by [arabic]. Text-data fixes (e.g.
/// correcting Imlāʾī spelling to Uthmani) change what a card *displays*
/// without orphaning its Leitner progress, since the key never changes.
/// Cards saved before this split have no stable id — they load with
/// `id == arabic` (their old map key) and simply age out of the queue
/// naturally rather than being force-migrated onto a new id.
class ReviewItem {
  final String id; // stable queue key
  final String arabic; // display text (glyph/word) — may change across edits
  String prompt;
  String answer;
  List<String> distractors;
  bool optionsArabic;
  int box;
  int due; // epoch-day this becomes due
  int lapses;
  int reps;
  int lastSeen;

  ReviewItem({
    required this.id,
    required this.arabic,
    required this.prompt,
    required this.answer,
    required this.distractors,
    required this.optionsArabic,
    required this.box,
    required this.due,
    required this.lapses,
    required this.reps,
    required this.lastSeen,
  });

  Map<String, dynamic> toJson() => {
        'g': arabic,
        'q': prompt,
        'a': answer,
        'd': distractors,
        'ar': optionsArabic,
        'b': box,
        'due': due,
        'l': lapses,
        'r': reps,
        's': lastSeen,
      };

  static ReviewItem fromJson(String id, Map<String, dynamic> m) => ReviewItem(
        id: id,
        arabic: (m['g'] ?? id) as String,
        prompt: (m['q'] ?? 'You missed this before — what is it?') as String,
        answer: (m['a'] ?? '') as String,
        distractors:
            ((m['d'] as List?)?.map((e) => e.toString()).toList()) ?? const [],
        optionsArabic: (m['ar'] ?? false) as bool,
        box: (m['b'] ?? 0) as int,
        due: (m['due'] ?? 0) as int,
        lapses: (m['l'] ?? 1) as int,
        reps: (m['r'] ?? 0) as int,
        lastSeen: (m['s'] ?? 0) as int,
      );
}

/// A lesson left halfway: built from [seed] (the same questions again), at
/// [step] of [total], with the options picked so far, by step.
class LessonPlace {
  final int seed, step, total;
  final Map<int, int> picks;
  const LessonPlace({required this.seed, required this.step, required this.total, this.picks = const {}});

  factory LessonPlace.fromJson(Map<String, dynamic> j) => LessonPlace(
        seed: j['seed'] as int,
        step: j['step'] as int,
        total: j['total'] as int,
        picks: {
          for (final e in ((j['picks'] ?? const {}) as Map).entries)
            int.parse(e.key as String): e.value as int,
        },
      );

  Map<String, dynamic> toJson() => {
        'seed': seed,
        'step': step,
        'total': total,
        'picks': {for (final e in picks.entries) '${e.key}': e.value},
      };
}

class ProgressStore extends ChangeNotifier {
  final Map<String, int> _stars = {};
  static const _keyBase = 'noor.progress.v1';
  static const _streakKeyBase = 'noor.streak.v1';
  static const _reviewKeyBase = 'noor.review.v1';

  static const _readingKeyBase = 'noor.reading.v1';
  static const _lessonsKeyBase = 'noor.lessons.v1';

  /// The active profile's keys (see core/profiles.dart): the default
  /// profile's are the plain keys, so data from before profiles is its.
  static String profileSuffix = '';
  static String get _key => '$_keyBase$profileSuffix';
  static String get _streakKey => '$_streakKeyBase$profileSuffix';
  static String get _reviewKey => '$_reviewKeyBase$profileSuffix';
  static String get _readingKey => '$_readingKeyBase$profileSuffix';
  static String get _lessonsKey => '$_lessonsKeyBase$profileSuffix';

  // ── lessons left halfway ──

  final Map<String, LessonPlace> _lessons = {};

  /// Where lesson [id] was left (null: not started, or finished).
  LessonPlace? lessonPlace(String id) => _lessons[id];

  /// Notes where lesson [id] is: built from [seed] (so it's the same lesson
  /// again), at [step] of [total], with these answers.
  void saveLessonPlace(String id, LessonPlace place) {
    _lessons[id] = place;
    notifyListeners(); // the lesson's card shows where it was left
    _saveLessons();
  }

  /// Lesson [id] finished (or started over): no place to come back to.
  void clearLessonPlace(String id) {
    if (_lessons.remove(id) != null) {
      notifyListeners();
      _saveLessons();
    }
  }

  Future<void> _saveLessons() async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_lessonsKey,
        jsonEncode({for (final e in _lessons.entries) e.key: e.value.toJson()}));
  }

  void _loadLessons(SharedPreferences p) {
    _lessons.clear();
    final raw = p.getString(_lessonsKey);
    if (raw == null) return;
    try {
      (jsonDecode(raw) as Map<String, dynamic>).forEach((k, v) {
        _lessons[k] = LessonPlace.fromJson((v as Map).cast<String, dynamic>());
      });
    } catch (_) {}
  }

  /// The key the bookmarks and the place are kept under.
  static String readingKeyOf(String suffix) => '$_readingKeyBase$suffix';

  /// Every key a profile with [suffix] keeps its progress under.
  static List<String> keysOf(String suffix) => [
        for (final k in [_keyBase, _streakKeyBase, _reviewKeyBase, _readingKeyBase, _lessonsKeyBase])
          '$k$suffix',
      ];

  /// The last muṣḥaf page of the profile with [suffix], without loading it.
  static int? peekPage(SharedPreferences p, String suffix) {
    final raw = p.getString('$_readingKeyBase$suffix');
    if (raw == null) return null;
    try {
      return ((jsonDecode(raw) as Map)['page'] as num?)?.toInt();
    } catch (_) {
      return null;
    }
  }

  /// Another profile's progress: everything here forgotten, then its keys
  /// loaded (load() alone adds to what's here).
  Future<void> reload() async {
    _stars.clear();
    review.clear();
    streakDays = 0;
    _lastDay = -1;
    _weekStartDay = -1;
    weekMask = 0;
    lastRead = null;
    lastMushafPage = null;
    lastMushafScript = null;
    inVerses = false;
    _bookPlaces.clear();
    _bookmarksOf.clear();
    _bookmarkLog = LwwMap();
    _placeAt = 0;
    secondsToday = 0;
    _secondsDay = -1;
    _lessons.clear();
    await load();
    // (Another profile's: any from before books into its open book.)
    _adoptLoose();
    readingSignal.value++;
    notifyListeners();
  }

  // ── reading: last read, bookmarks, and today's minutes ──

  /// The last āyah opened in the reader (sūrah, āyah), or null.
  (int, int)? lastRead;

  /// The last muṣḥaf page opened (1-based), or null, and the script whose
  /// page numbers it's in (the two scripts paginate differently).
  int? lastMushafPage;
  String? lastMushafScript;

  /// The Reader's verses were open when the app was last left: it opens there
  /// again, at [lastRead].
  bool inVerses = false;

  /// Where each book (of marks) was last open in the muṣḥaf: the first āyah
  /// of its page (0-based, over the whole Qurʼān), so it holds in any script.
  final Map<String, int> _bookPlaces = {};

  /// Where [bookId] was last open, or null.
  int? placeOfBook(String bookId) => _bookPlaces[bookId];

  void setBookPlace(String bookId, int globalAyah) {
    if (_bookPlaces[bookId] == globalAyah) return;
    _bookPlaces[bookId] = globalAyah;
    _saveReading();
  }

  /// Which mark book is open: each keeps its own bookmarks (set at
  /// startup, from the marks; null or '' while there's none: then they're
  /// kept for the first book there is).
  String? Function()? currentBook;

  String get _book => currentBook?.call() ?? '';

  /// Each book's bookmarks (āyāt, pages, sūrahs), newest first; '' the ones
  /// made before there was a book (or before bookmarks were a book's).
  final Map<String, List<Bookmark>> _bookmarksOf = {};

  /// The open book's bookmarks, newest first.
  List<Bookmark> get bookmarkItems => _bookmarksOf.putIfAbsent(_book, () => []);

  /// [book]'s bookmarks (tests, and what isn't the open book's).
  List<Bookmark> bookmarksOfBook(String book) => List.unmodifiable(_bookmarksOf[book] ?? const []);

  // When each bookmark was made or taken off, and the last place read, for
  // the account's other devices (see [bookmarkState], [placeState]).
  LwwMap _bookmarkLog = LwwMap();
  int _placeAt = 0;

  /// Called when a bookmark changes (the sync engine listens).
  void Function()? onStateEdit;

  /// A bookmark's name in the log: its book's id, then it ('kind:sūrah:āyah';
  /// the book's left out for the ones before books, as they always were).
  static String _bookmarkKey(String book, Bookmark b) =>
      '${book.isEmpty ? '' : '$book/'}${b.kind.index}:${b.surah}:${b.ayah}';
  static (String, Bookmark)? _bookmarkOf(String key) {
    final slash = key.indexOf('/');
    final book = slash < 0 ? '' : key.substring(0, slash);
    final p = [for (final x in key.substring(slash + 1).split(':')) int.tryParse(x)];
    if (p.length != 3 || p.contains(null)) return null;
    if (p[0]! < 0 || p[0]! >= BookmarkKind.values.length) return null;
    return (book, Bookmark(BookmarkKind.values[p[0]!], p[1]!, p[2]!));
  }

  static int _nowMs() => DateTime.now().millisecondsSinceEpoch;

  LwwMap get bookmarkState {
    final m = LwwMap({..._bookmarkLog.items});
    // Kept from before the times were.
    _bookmarksOf.forEach((book, list) {
      for (final b in list) {
        m.items.putIfAbsent(_bookmarkKey(book, b), () => (true, 1));
      }
    });
    return m;
  }

  void mergeBookmarks(LwwMap o) {
    final m = bookmarkState;
    final changed = m.merge(o);
    if (changed.isEmpty) return;
    _bookmarkLog = m;
    final touched = <String>{};
    for (final k in changed) {
      final kb = _bookmarkOf(k);
      if (kb == null) continue;
      final (book, b) = kb;
      final list = _bookmarksOf.putIfAbsent(book, () => []);
      touched.add(book);
      if (m.items[k]!.$1 == true) {
        if (!list.contains(b)) list.add(b);
      } else {
        list.remove(b);
      }
    }
    for (final book in touched) {
      final list = _bookmarksOf[book]!;
      final at = {for (final b in list) b: m.items[_bookmarkKey(book, b)]?.$2 ?? 1};
      final order = {for (final (i, b) in list.indexed) b: i};
      list.sort((a, b) {
        final t = at[b]!.compareTo(at[a]!);
        return t != 0 ? t : order[a]!.compareTo(order[b]!);
      });
    }
    // Ones from another device that hasn't books' bookmarks yet: the open
    // book's.
    if (!_adoptLoose()) {
      readingSignal.value++;
      notifyListeners();
      _saveReading();
    }
  }

  /// Another book was opened (or the first made): its bookmarks show; the
  /// ones from before books go into it.
  void bookChanged() {
    if (!_adoptLoose()) {
      readingSignal.value++;
      notifyListeners();
    }
  }

  /// The bookmarks from before books ('') into the open book, if there is
  /// one; whether any moved.
  bool _adoptLoose() {
    final book = _book;
    final loose = _bookmarksOf[''];
    if (book.isEmpty || loose == null || loose.isEmpty) return false;
    final list = _bookmarksOf.putIfAbsent(book, () => []);
    final t = _nowMs();
    for (final b in loose) {
      _bookmarkLog.items[_bookmarkKey('', b)] = (null, t);
      if (!list.contains(b)) {
        list.add(b);
        _bookmarkLog.items[_bookmarkKey(book, b)] = (true, t);
      }
    }
    loose.clear();
    _bookmarksChanged();
    return true;
  }

  LwwMap get placeState => lastMushafPage == null && lastRead == null
      ? LwwMap()
      : LwwMap({
          'last': (
            [lastMushafPage, lastMushafScript, lastRead?.$1, lastRead?.$2],
            _placeAt == 0 ? 1 : _placeAt
          )
        });

  void mergePlace(LwwMap o) {
    final m = placeState;
    if (m.merge(o).isEmpty) return;
    final (v, at) = m.items['last'] ?? (null, 0);
    if (v is! List || v.length != 4) return;
    lastMushafPage = (v[0] as num?)?.toInt() ?? lastMushafPage;
    lastMushafScript = v[1] as String? ?? lastMushafScript;
    if (v[2] is num && v[3] is num) {
      lastRead = ((v[2] as num).toInt(), (v[3] as num).toInt());
    }
    _placeAt = at;
    readingSignal.value++;
    _saveReading();
  }

  /// The bookmarked āyāt, newest first.
  List<(int, int)> get bookmarks => [
        for (final b in bookmarkItems)
          if (b.kind == BookmarkKind.verse) (b.surah, b.ayah)
      ];

  /// Fires when the last āyah read or the bookmarks change — and only
  /// then: what shows them listens to this, not to every star and second.
  final readingSignal = ValueNotifier<int>(0);

  /// Seconds spent reading or learning today, for the daily goal.
  int secondsToday = 0;
  int _secondsDay = -1;

  int get minutesToday => _secondsDay == _today() ? secondsToday ~/ 60 : 0;

  void setLastRead(int surah, int ayah) {
    if (lastRead == (surah, ayah)) return;
    lastRead = (surah, ayah);
    _placeAt = _nowMs();
    readingSignal.value++;
    notifyListeners();
    _saveReading();
  }

  void setLastMushafPage(int page, String script) {
    if (lastMushafPage == page && lastMushafScript == script) return;
    lastMushafPage = page;
    lastMushafScript = script;
    _placeAt = _nowMs();
    // No notifyListeners(): nothing shows this, it's only read when the
    // muṣḥaf reopens — and notifying mid-swipe rebuilt every screen that
    // listens to progress (Today, Learn… hidden under the muṣḥaf).
    _saveReading();
  }

  void setInVerses(bool v) {
    if (inVerses == v) return;
    inVerses = v;
    _saveReading();
  }

  bool isBookmarked(int surah, int ayah) =>
      bookmarkItems.contains(Bookmark(BookmarkKind.verse, surah, ayah));

  void toggleBookmark(int surah, int ayah) =>
      toggleBookmarkItem(Bookmark(BookmarkKind.verse, surah, ayah));

  void toggleBookmarkItem(Bookmark b) {
    final list = bookmarkItems;
    final off = list.remove(b);
    if (!off) list.insert(0, b);
    _bookmarkLog.items[_bookmarkKey(_book, b)] = (off ? null : true, _nowMs());
    _bookmarksChanged();
  }

  void removeBookmarks(Iterable<Bookmark> items) {
    final list = bookmarkItems;
    for (final b in items.toList()) {
      if (list.remove(b)) {
        _bookmarkLog.items[_bookmarkKey(_book, b)] = (null, _nowMs());
      }
    }
    _bookmarksChanged();
  }

  void _bookmarksChanged() {
    readingSignal.value++;
    notifyListeners();
    _saveReading();
    onStateEdit?.call();
  }

  /// Adds [seconds] of reading or learning time to today's total.
  void addTime(int seconds) {
    if (seconds <= 0) return;
    final t = _today();
    if (_secondsDay != t) {
      _secondsDay = t;
      secondsToday = 0;
    }
    final before = minutesToday;
    secondsToday += seconds;
    if (minutesToday != before) notifyListeners();
    _saveReading();
  }

  Future<void> _saveReading() async {
    final p = await SharedPreferences.getInstance();
    await p.setString(
        _readingKey,
        jsonEncode({
          'last': lastRead == null ? null : [lastRead!.$1, lastRead!.$2],
          'page': lastMushafPage,
          'pageScript': lastMushafScript,
          'inVerses': inVerses,
          'bookPlaces': _bookPlaces,
          // (The ones from before books, as they always were; each book's
          // under its id.)
          'bookmarks': [
            for (final b in _bookmarksOf[''] ?? const <Bookmark>[]) [b.kind.index, b.surah, b.ayah]
          ],
          'bookBookmarks': {
            for (final e in _bookmarksOf.entries)
              if (e.key.isNotEmpty && e.value.isNotEmpty)
                e.key: [for (final b in e.value) [b.kind.index, b.surah, b.ayah]],
          },
          'bmLog': _bookmarkLog.toJson(),
          'placeAt': _placeAt,
          'sec': secondsToday,
          'secDay': _secondsDay,
        }));
  }

  void _loadReading(SharedPreferences p) {
    final raw = p.getString(_readingKey);
    if (raw == null) return;
    final m = jsonDecode(raw) as Map<String, dynamic>;
    final last = m['last'] as List?;
    lastRead = last == null ? null : ((last[0] as num).toInt(), (last[1] as num).toInt());
    lastMushafPage = (m['page'] as num?)?.toInt();
    lastMushafScript = m['pageScript'] as String?;
    inVerses = m['inVerses'] as bool? ?? false;
    _bookPlaces
      ..clear()
      ..addAll({
        for (final e in ((m['bookPlaces'] as Map?) ?? const {}).entries)
          if (e.value is num) '${e.key}': (e.value as num).toInt(),
      });
    Bookmark of(List<dynamic> b) => Bookmark(BookmarkKind.values[(b[0] as num).toInt()],
        (b[1] as num).toInt(), (b[2] as num).toInt());
    _bookmarksOf
      ..clear()
      ..['']= [
        for (final b in (m['bookmarks'] as List? ?? const [])) of(b as List),
        // Saved before pages and sūrahs could be: āyāt, as pairs.
        for (final b in (m['marks'] as List? ?? const []))
          Bookmark(BookmarkKind.verse, (b[0] as num).toInt(), (b[1] as num).toInt()),
      ];
    for (final e in ((m['bookBookmarks'] as Map?) ?? const {}).entries) {
      _bookmarksOf['${e.key}'] = [for (final b in e.value as List) of(b as List)];
    }
    _bookmarkLog = LwwMap.fromJson(m['bmLog']);
    _placeAt = (m['placeAt'] as num?)?.toInt() ?? 0;
    secondsToday = (m['sec'] as num?)?.toInt() ?? 0;
    _secondsDay = (m['secDay'] as num?)?.toInt() ?? -1;
  }

  // Days until an item in box i comes due again. A correct answer in the last
  // box graduates the item out of the queue entirely.
  static const _boxDays = [0, 1, 3, 7, 21];

  /// arabic glyph/word → its scheduled review card. Feeds the Reading Coach's
  /// Mistake Review as a real spaced-repetition loop, not a flat queue.
  final Map<String, ReviewItem> review = {};

  int get reviewCount => review.length;
  int get dueCount => review.values.where((r) => r.due <= _today()).length;
  bool get hasReviews => review.isNotEmpty;

  /// Whole-days until the next card comes due (0 if something is already due,
  /// null if the queue is empty).
  int? get nextReviewInDays {
    if (review.isEmpty) return null;
    final t = _today();
    var min = 1 << 30;
    for (final r in review.values) {
      final d = r.due - t;
      if (d < min) min = d;
    }
    return min < 0 ? 0 : min;
  }

  /// A review session: everything due first (hardest/oldest box first). If
  /// nothing is strictly due, the soonest cards, so a tap is never a dead end.
  List<ReviewItem> reviewSession({int max = 12}) {
    final t = _today();
    final due = review.values.where((r) => r.due <= t).toList()
      ..sort((a, b) => a.box != b.box ? a.box - b.box : a.due - b.due);
    final list = due.isNotEmpty
        ? due
        : (review.values.toList()..sort((a, b) => a.due - b.due));
    return list.take(max).toList();
  }

  /// Record a wrong answer: schedule the item for review now, resetting its
  /// Leitner box. [distractors] are the other options that were on screen.
  /// [id] is the stable queue key (from the underlying data, not the Arabic
  /// text itself); [arabic] is what to display when this card resurfaces.
  void recordMiss(String id, String arabic,
      {required String answer,
      String prompt = 'You missed this before — what is it?',
      List<String> distractors = const [],
      bool optionsArabic = false}) {
    final k = id.trim();
    final a = arabic.trim();
    if (k.isEmpty || a.isEmpty || answer.trim().isEmpty) return;
    final t = _today();
    final existing = review[k];
    review[k] = ReviewItem(
      id: k,
      arabic: a,
      prompt: prompt,
      answer: answer,
      distractors: distractors.where((d) => d != answer).toSet().toList(),
      optionsArabic: optionsArabic,
      box: 0,
      due: t,
      lapses: (existing?.lapses ?? 0) + 1,
      reps: existing?.reps ?? 0,
      lastSeen: t,
    );
    while (review.length > 60) {
      // Drop whichever card is furthest from due (the best-learned one).
      final furthest = review.entries
          .reduce((x, y) => x.value.due >= y.value.due ? x : y)
          .key;
      if (furthest == k) break;
      review.remove(furthest);
    }
    _saveReview();
    notifyListeners();
  }

  /// Record a correct answer anywhere: promote the card one Leitner box and
  /// push its next review out; a correct answer past the last box graduates it.
  void reviewCorrect(String id) {
    final k = id.trim();
    final item = review[k];
    if (item == null) return;
    final t = _today();
    final next = item.box + 1;
    if (next >= _boxDays.length) {
      review.remove(k); // graduated — learned
    } else {
      item.box = next;
      item.due = t + _boxDays[next];
      item.reps += 1;
      item.lastSeen = t;
    }
    _saveReview();
    notifyListeners();
  }

  void clearReview(String id) {
    if (review.remove(id.trim()) != null) {
      _saveReview();
      notifyListeners();
    }
  }

  /// Re-notify listeners after an external restore rewrote the stores.
  void announce() => notifyListeners();

  Future<void> _saveReview() async {
    final p = await SharedPreferences.getInstance();
    final m = {for (final e in review.entries) e.key: e.value.toJson()};
    await p.setString(_reviewKey, jsonEncode(m));
  }

  // Daily streak + this-week activity (7-bit mask, Mon..Sun).
  int streakDays = 0;
  int _lastDay = -1; // epoch-day index of last active day
  int _weekStartDay = -1; // epoch-day index of the Monday of the tracked week
  int weekMask = 0; // bit i set => active on weekday i (0=Mon)

  /// Test seam for setting the last-active day without waiting on the real
  /// clock — [_lastDay] is otherwise only ever reached through real activity
  /// or a `load()` round-trip. Mirrors [dayIndexFor]'s own
  /// `@visibleForTesting` exception, for the same reason.
  @visibleForTesting
  set lastActiveDayForTest(int day) => _lastDay = day;

  static int _today() => dayIndexFor(DateTime.now());

  /// The calendar-day index (days since 1970-01-01) that [local] falls on
  /// in ITS OWN calendar date — i.e. anchored to local midnight, not UTC
  /// midnight. Built from [local]'s year/month/day fields via
  /// `DateTime.utc(...)` rather than converting the instant itself to UTC,
  /// so this can't be thrown off by DST (a local midnight-to-midnight span
  /// is occasionally 23h or 25h, not 24h — converting instants and
  /// dividing by a fixed 86400000ms would round some of those wrong).
  ///
  /// Previously this used `DateTime.now().toUtc()`, which anchors "today"
  /// to UTC midnight instead: the day flipped at 10am local in UTC+10 and
  /// at 4pm local in UTC−8, silently breaking the streak for any user far
  /// from Greenwich. Existing installs get one harmless one-time ±1 day
  /// nudge to review-queue due dates from the changeover — a self-healing,
  /// non-destructive side effect of switching anchors, not a real loss.
  @visibleForTesting
  static int dayIndexFor(DateTime local) =>
      DateTime.utc(local.year, local.month, local.day).millisecondsSinceEpoch ~/
          86400000;

  // weekday of an epoch-day: 1970-01-01 (day 0) was a Thursday (=3, 0=Mon).
  static int _weekdayOf(int day) => (day + 3) % 7;

  /// True once today's first activity has been recorded.
  bool get activeToday => _lastDay == _today();

  /// Record that the user did something today (call from lessons/quizzes).
  void recordActivity() {
    final t = _today();
    if (_lastDay == t) return; // already counted today
    if (_lastDay == t - 1) {
      streakDays++;
    } else {
      streakDays = 1;
    }
    _lastDay = t;
    final monday = t - _weekdayOf(t);
    if (_weekStartDay != monday) {
      _weekStartDay = monday;
      weekMask = 0;
    }
    weekMask |= 1 << _weekdayOf(t);
    notifyListeners();
    _saveStreak();
  }

  /// Keep streak/week display honest if the app is opened days later.
  void refreshStreak() {
    final t = _today();
    if (_lastDay >= 0 && t - _lastDay > 1) {
      streakDays = 0;
    }
    final monday = t - _weekdayOf(t);
    if (_weekStartDay != monday) {
      _weekStartDay = monday;
      weekMask = 0;
    }
    notifyListeners();
  }

  int get todayWeekday => _weekdayOf(_today()); // 0=Mon
  bool weekdayActive(int mon0) => (weekMask & (1 << mon0)) != 0;

  int get weekGoal => 5;
  int get weekDoneCount => weekMask.toRadixString(2).replaceAll('0', '').length;

  int starsFor(String id) => _stars[id] ?? 0;
  int get totalStars => _stars.values.fold(0, (a, b) => a + b);
  int get activitiesDone => _stars.values.where((s) => s > 0).length;
  int get lettersLearned =>
      _stars.keys.where((k) => k.startsWith('letter.')).length;

  /// Fraction of ids in [ids] with at least one star.
  double fraction(Iterable<String> ids) {
    if (ids.isEmpty) return 0;
    final done = ids.where((i) => starsFor(i) > 0).length;
    return done / ids.length;
  }

  void report(String id, int stars) {
    if (stars > 0) {
      recordActivity(); // any earned progress counts toward today
    }
    if (stars > starsFor(id)) {
      _stars[id] = stars;
      notifyListeners();
      _save();
    }
  }

  Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    final raw = p.getString(_key);
    if (raw != null) {
      (jsonDecode(raw) as Map<String, dynamic>)
          .forEach((k, v) => _stars[k] = (v as num).toInt());
    }
    review.clear();
    final rraw = p.getString(_reviewKey);
    if (rraw != null) {
      (jsonDecode(rraw) as Map<String, dynamic>).forEach((k, v) {
        review[k] = ReviewItem.fromJson(k, Map<String, dynamic>.from(v as Map));
      });
    }
    final sraw = p.getString(_streakKey);
    if (sraw != null) {
      final m = jsonDecode(sraw) as Map<String, dynamic>;
      streakDays = (m['streak'] ?? 0) as int;
      _lastDay = (m['last'] ?? -1) as int;
      _weekStartDay = (m['wkStart'] ?? -1) as int;
      weekMask = (m['wkMask'] ?? 0) as int;
    }
    refreshStreak();
    _loadReading(p);
    _loadLessons(p);
  }

  Future<void> _save() async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_key, jsonEncode(_stars));
  }

  Future<void> _saveStreak() async {
    final p = await SharedPreferences.getInstance();
    await p.setString(
        _streakKey,
        jsonEncode({
          'streak': streakDays,
          'last': _lastDay,
          'wkStart': _weekStartDay,
          'wkMask': weekMask,
        }));
  }
}

class ProgressScope extends InheritedNotifier<ProgressStore> {
  const ProgressScope({super.key, required ProgressStore progress, required super.child})
      : super(notifier: progress);
  static ProgressStore of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ProgressScope>()!.notifier!;

  static ProgressStore? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ProgressScope>()?.notifier;

  /// The store WITHOUT subscribing: for writes (last page read, bookmarks)
  /// from widgets that shouldn't rebuild on every progress change.
  static ProgressStore read(BuildContext context) =>
      context.getInheritedWidgetOfExactType<ProgressScope>()!.notifier!;
}

/// What a backup holds, shown before it's restored.
class BackupInfo {
  final DateTime? at;
  final int books, marks;
  const BackupInfo(this.at, this.books, this.marks);
}

/// One-file backup of everything the learner has earned (settings, stars,
/// streak, mistake queue, marks, fluency) — the active profile's. The file
/// goes where the learner chooses (a save dialog, or the share sheet), and
/// comes back from a file they pick.
class BackupService {
  /// Where backups were written before they were files one chose; still
  /// read, so an old one can be restored.
  static const _legacy = 'noor_qaidah_backup.json';
  static const kind = 'rasikh-backup';

  static String fileName(DateTime at) =>
      'rasikh-backup-${at.year}-${at.month.toString().padLeft(2, '0')}-${at.day.toString().padLeft(2, '0')}.json';

  /// The backup, as the file's text. [marks] (the word-marks store) is
  /// included when given, and so is [fluency] (the Reader's practice).
  static Future<String> build(AppSettings s,
      {MarksStore? marks, FluencyStore? fluency, DateTime? at}) async {
    final p = await SharedPreferences.getInstance();
    return jsonEncode({
      'type': kind,
      'at': (at ?? DateTime.now()).toIso8601String(),
      if (marks != null && marks.ready) 'marks': marks.exportJson(),
      if (fluency != null && fluency.loaded) 'fluency': fluency.toJson(),
      'settings': p.getString(AppSettings._key),
      'progress': p.getString(ProgressStore._key),
      'streak': p.getString(ProgressStore._streakKey),
      'review': p.getString(ProgressStore._reviewKey),
      'reading': p.getString(ProgressStore._readingKey),
    });
  }

  /// What [text] holds, or null if it isn't a backup this app made.
  static BackupInfo? inspect(String text) {
    try {
      final m = jsonDecode(text);
      if (m is! Map) return null;
      // Older backups have no type: their settings are the sign.
      if (m['type'] != kind && m['settings'] is! String) return null;
      var books = 0, n = 0;
      final mk = m['marks'];
      if (mk is Map && mk['books'] is List) {
        for (final b in mk['books'] as List) {
          if (b is! Map) continue;
          books++;
          if (b['marks'] case final List l) n += l.length;
        }
      }
      return BackupInfo(DateTime.tryParse('${m['at'] ?? ''}'), books, n);
    } catch (_) {
      return null;
    }
  }

  /// The backup an earlier version wrote into the app's own folder, if any.
  static Future<String?> legacyText() async {
    try {
      final dir = await getApplicationDocumentsDirectory();
      final f = File('${dir.path}/$_legacy');
      return await f.exists() ? await f.readAsString() : null;
    } catch (_) {
      return null;
    }
  }

  /// Restores [text]: settings and progress are the backup's; its marks are
  /// MERGED into [marks] (never replacing what's already here: a restore
  /// can't lose marks made since the backup). False if it isn't a backup.
  static Future<bool> restoreText(String text, AppSettings s, ProgressStore prog,
      {MarksStore? marks, FluencyStore? fluency}) async {
    if (inspect(text) == null) return false;
    try {
      final m = jsonDecode(text) as Map<String, dynamic>;
      final p = await SharedPreferences.getInstance();
      final keys = {
        AppSettings._key: 'settings',
        ProgressStore._key: 'progress',
        ProgressStore._streakKey: 'streak',
        ProgressStore._reviewKey: 'review',
        ProgressStore._readingKey: 'reading',
      };
      for (final e in keys.entries) {
        final v = m[e.value];
        if (v is String) await p.setString(e.key, v);
      }
      final mk = m['marks'];
      if (marks != null && marks.ready && mk is Map) {
        marks.importJson(mk.cast<String, dynamic>());
      }
      // The fluency work: the backup's, if it has any.
      final fl = m['fluency'];
      if (fluency != null && fl is Map) {
        await fluency.restore(fl.cast<String, dynamic>());
      }
      await s.load();
      await prog.load();
      s.update(() {});
      prog.announce();
      return true;
    } catch (_) {
      return false;
    }
  }
}

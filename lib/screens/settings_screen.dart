import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart' show ValueListenable, kIsWeb;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'button_guide.dart';
import 'keyboard_sheet.dart';
import 'package:flutter/material.dart';

import '../core/fluency/fluency_store.dart' show FluencyScope;
import '../core/edition_theme.dart';
import '../core/l10n.dart';
import '../core/marks/marks_store.dart';
import '../core/reader_size.dart';
import '../core/reminder.dart';
import '../core/responsive.dart';
import '../core/settings.dart';
import '../core/audio.dart' show AyahAudio, WbwAudio;
import '../core/follow/follow_session.dart' show kFollowSupported, FollowSession;
import 'follow/follow_ui.dart' show setVoiceSearch;
import '../core/theme.dart';
import '../ui/app_icons.dart';
import '../ui/kit.dart';
import 'about_screen.dart';
import 'downloads_screen.dart';
import '../core/mushaf_edition.dart' show mushafEditionName;
import '../data/mushaf.dart'
    show isOriginalScript, canShowTajwid, canShowWasl, hasPrintMargins;
import '../ui/adaptive_sheet.dart';
import 'mushaf/edition_picker.dart';
import 'mushaf/mushaf_style_screen.dart';
import 'mushaf_screen.dart' show mushafPaperName;
import 'onboarding_screen.dart';
import 'account_menu.dart';
import '../core/profiles.dart';
import '../ui/overlay_screen.dart';

/// Settings: books, appearance, the muṣḥaf, the Reader, recitation and
/// listening, downloads and storage, reminders, the app itself, your data,
/// and About. Two columns on a wide window.
class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
    body: DecoratedBox(
      decoration: screenDecoration(context),
      child: const SafeArea(bottom: false, child: SettingsBody()),
    ),
  );
}

/// Settings over the muṣḥaf, as the index comes: you never leave the page. It
/// takes the theme as it changes, since it's where the theme is changed.
Future<void> showSettingsSheet(
  BuildContext context, {
  ValueListenable<bool>? fromLeft,
}) => showAdaptiveSheet<void>(
  context,
  fromLeft: fromLeft,
  useRootNavigator: true,
  liveTheme: true,
  builder: (sheet) => FractionallySizedBox(
    heightFactor: AdaptiveSheet.isSide(sheet) ? 1 : .9,
    child: const SettingsBody(inSheet: true),
  ),
);

/// Settings' sections, on a page or in a sheet.
class SettingsBody extends StatelessWidget {
  final bool inSheet;
  const SettingsBody({super.key, this.inSheet = false});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        final wide = c.maxWidth >= 1080;
        final left = [_Books(), _Theme(), _Mushaf(), _Reading()];
        final right = [
          _Recitation(),
          if (!kIsWeb) _Storage(),
          if (DailyReminder.supported) _Learning(),
          _App(),
          _Data(),
          _About(),
        ];
        return ListView(
          padding: EdgeInsets.fromLTRB(20, inSheet ? 0 : 16, 20, 40),
          children: [
            QColumn(
              kind: ContentKind.form,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  QPageHeader(
                    title: context.l10n.settings,
                    leading: inSheet
                        ? QIconButton(
                            key: const ValueKey('settings-close'),
                            icon: AppIcons.close,
                            tooltip: MaterialLocalizations.of(
                              context,
                            ).closeButtonTooltip,
                            onTap: () => Navigator.of(context).maybePop(),
                          )
                        : canGoBack(context)
                        ? QIconButton(
                            icon: AppIcons.back,
                            tooltip: MaterialLocalizations.of(
                              context,
                            ).backButtonTooltip,
                            onTap: () => Navigator.of(context).maybePop(),
                          )
                        : null,
                  ),
                  // Whose app it is first: the profiles.
                  const _Profiles(),
                  if (wide)
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(child: Column(children: left)),
                        const SizedBox(width: 32),
                        Expanded(child: Column(children: right)),
                      ],
                    )
                  else ...[...left, ...right],
                  const SizedBox(height: 20),
                  Center(
                    child: TextButton(
                      onPressed: () {
                        Navigator.of(context, rootNavigator: true).push(
                          MaterialPageRoute(
                            builder: (_) =>
                                const OnboardingScreen(pushed: true),
                          ),
                        );
                      },
                      child: Text(context.l10n.showWelcomeAgain),
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

class _Section extends StatelessWidget {
  final String label;
  final List<Widget> children;
  const _Section(this.label, this.children);
  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [QSectionLabel(label), ...children],
      );
}

// ───────────────────────────────────────────────────────── theme & style

class _Theme extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final s = SettingsScope.of(context);
    final opts = [
      ('light', context.l10n.themeLight, context.l10n.themeLightSub),
      ('mono', context.l10n.themeMono, context.l10n.themeMonoSub),
      ('night', context.l10n.themeNight, context.l10n.themeNightSub),
      ('oled', context.l10n.themeOled, context.l10n.themeOledSub),
    ];
    return _Section(context.l10n.obLookTitle, [
      LayoutBuilder(builder: (context, c) {
        final cols = (c.maxWidth / 150).floor().clamp(2, 4);
        const gap = 10.0;
        final w = (c.maxWidth - gap * (cols - 1)) / cols;
        return Wrap(spacing: gap, runSpacing: gap, children: [
          for (final (id, label, sub) in opts)
            SizedBox(
              width: w,
              child: _ThemeTile(
                // (In the muṣḥaf's colours, as it would be.)
                palette: editionPalette(appThemeFrom(id),
                    editionLookOf(s, lookScript(s), theme: appThemeFrom(id))),
                label: label,
                sub: sub,
                selected: s.appTheme == id,
                onTap: () => s.setTheme(id),
              ),
            ),
        ]);
      }),
      const SizedBox(height: 10),
      QRow(
        key: const ValueKey('settings-match-mushaf'),
        title: context.l10n.setMatchMushaf,
        subtitle: context.l10n.setMatchMushafSub,
        control: QSwitch(
          value: s.matchMushaf,
          onChanged: (v) => s.update(() => s.matchMushaf = v),
        ),
      ),
      const _Style(),
    ]);
  }
}

class _ThemeTile extends StatelessWidget {
  final Palette palette;
  final String label, sub;
  final bool selected;
  final VoidCallback onTap;
  const _ThemeTile(
      {required this.palette,
      required this.label,
      required this.sub,
      required this.selected,
      required this.onTap});

  @override
  Widget build(BuildContext context) {
    final p = pal(context);
    final t = palette;
    return Semantics(
      selected: selected,
      button: true,
      label: label,
      child: QCard(
        padding: const EdgeInsets.all(10),
        borderColor: selected ? p.acc : p.line2,
        borderWidth: selected ? 2 : 1,
        onTap: onTap,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            height: 72,
            decoration: BoxDecoration(
              color: t.bg,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: t.line),
            ),
            padding: const EdgeInsets.all(10),
            child: Container(
              decoration: BoxDecoration(
                color: t.card,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: t.line2),
              ),
              padding: const EdgeInsets.all(8),
              child: Row(children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Container(height: 5, width: 46, color: t.ink),
                      const SizedBox(height: 5),
                      Container(height: 4, width: 30, color: t.ink3),
                    ],
                  ),
                ),
                Container(
                  width: 14,
                  height: 14,
                  decoration:
                      BoxDecoration(color: t.accBg, shape: BoxShape.circle),
                ),
              ]),
            ),
          ),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(label,
                    style: uiStyle(context, size: 14, weight: FontWeight.w700)),
                Text(sub,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: uiStyle(context, size: 11.5, color: p.ink3)),
              ]),
            ),
            QRadioDot(on: selected, size: 18),
          ]),
        ]),
      ),
    );
  }
}

/// Appearance's rows under the themes.
class _Style extends StatelessWidget {
  const _Style();

  @override
  Widget build(BuildContext context) {
    final s = SettingsScope.of(context);
    // Lite mode overrides the two below: they show off, and can't be
    // changed, while it's on (their own values come back after).
    return QGroup(children: [
        QRow(
          title: context.l10n.liteMode,
          subtitle: context.l10n.liteModeSub,
          control: QSwitch(
              value: s.lite, onChanged: (v) => s.update(() => s.lite = v)),
        ),
        // Ornaments, border, margin and paper: on their own screen, with a
        // live page to judge them by (while customisation is on).
        if (kMushafCustomization)
        QRow(
          title: context.l10n.msTitle,
          subtitle: context.l10n.msTitleSub,
          chevron: true,
          onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
              builder: (_) => const MushafStyleScreen())),
        ),
        QRow(
          title: context.l10n.gradients,
          subtitle:
              s.lite ? context.l10n.liteOffNote : context.l10n.gradientsSub,
          control: QSwitch(
              value: s.useGradients,
              onChanged:
                  s.lite ? null : (v) => s.update(() => s.gradients = v)),
        ),
        if (!isDesktopPlatform())
          QRow(
            title: context.l10n.immersiveHideSystemBars,
            control: QSwitch(
              value: s.immersive,
              onChanged: (v) => s.update(() => s.immersive = v),
            ),
          ),
      ]);
  }
}

// ───────────────────────────────────────────────────────── books

/// How books open: at their page, in their muṣḥaf (one's own, and shared).
class _Books extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final s = SettingsScope.of(context);
    return _Section(context.l10n.setBooks, [
      QGroup(
        children: [
          QRow(
            key: const ValueKey('book-opens-at-its-page'),
            title: context.l10n.bookOwnPage,
            subtitle: context.l10n.bookOwnPageSub,
            control: QSwitch(
              value: s.bookOpensAtItsPage,
              onChanged: (v) => s.update(() => s.bookOpensAtItsPage = v),
            ),
          ),
          QRow(
            key: const ValueKey('book-own-mushaf'),
            title: context.l10n.bookOwnMushaf,
            subtitle: context.l10n.bookOwnMushafSub,
            control: QSwitch(
              value: s.bookMushafOwn,
              onChanged: (v) => s.update(() => s.bookMushafOwn = v),
            ),
          ),
          QRow(
            key: const ValueKey('book-shared-mushaf'),
            title: context.l10n.bookSharedMushaf,
            subtitle: context.l10n.bookSharedMushafSub,
            control: QSwitch(
              value: s.bookMushafShared,
              onChanged: (v) => s.update(() => s.bookMushafShared = v),
            ),
          ),
        ],
      ),
    ]);
  }
}

// ───────────────────────────────────────────────────────── muṣḥaf

/// The muṣḥaf: which, its paper, and what its pages show (the same as its
/// own menu's).
class _Mushaf extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final s = SettingsScope.of(context);
    final l = context.l10n;
    final script = s.mushafScript;
    return _Section(l.navMushaf, [
      QGroup(
        children: [
          QRow(
            key: const ValueKey('settings-edition'),
            title: l.setEdition,
            subtitle: mushafEditionName(l, script),
            chevron: true,
            onTap: () => showAdaptiveSheet<void>(
              context,
              builder: (sheet) => SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                  child: MushafEditionPicker(
                    value: script,
                    onChanged: (v) {
                      Navigator.pop(sheet);
                      s.update(() => s.mushafScript = v);
                    },
                  ),
                ),
              ),
            ),
          ),
          // The light theme's papers (seven, with the tiled frames' colours)
          // are chosen on the style screen, beside a live page.
          if (kMushafCustomization && s.theme == AppTheme.light)
            QRow(
              title: l.mushafPaper,
              subtitle: mushafPaperName(context, mushafPaperOf(s).id),
              chevron: true,
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const MushafStyleScreen(),
                ),
              ),
            ),
          if (s.theme == AppTheme.night || s.theme == AppTheme.oled)
            QRow(
              title: l.mushafPaper,
              subtitle: l.paperDarkSub,
              control: QSegmented<String>(
                expand: false,
                options: [
                  ('default', l.paperDefault, null),
                  ('mono', l.paperMono, null),
                ],
                value: s.mushafPaperDark,
                onChanged: (v) => s.update(() => s.mushafPaperDark = v),
              ),
            ),
          // (A printed word is one image: only Madani 1405's print has its
          // colours apart.)
          QRow(
            key: const ValueKey('settings-page-tajwid'),
            title: l.setTajwidPage,
            subtitle: canShowTajwid(script) ? null : l.edNoColouring,
            control: QSwitch(
              value: canShowTajwid(script) && s.mushafTajwid,
              onChanged: canShowTajwid(script)
                  ? (v) => s.update(() => s.mushafTajwid = v)
                  : null,
            ),
          ),
          // (The Reader's too: on whatever the muṣḥaf.)
          QRow(
            key: const ValueKey('settings-wasl'),
            title: l.waslArrows,
            subtitle: canShowWasl(script) ? l.waslArrowsSub : l.waslNotHere,
            control: QSwitch(
              value: s.waslArrows,
              onChanged: (v) => s.update(() => s.waslArrows = v),
            ),
          ),
          if (hasPrintMargins(script))
            QRow(
              title: l.printMargins,
              control: QSwitch(
                value: s.mushafMargins,
                onChanged: (v) => s.update(() => s.mushafMargins = v),
              ),
            ),
          QRow(
            title: l.mkShowMarks,
            control: QSwitch(
              value: s.showMarks,
              onChanged: (v) => s.update(() => s.showMarks = v),
            ),
          ),
          QRow(
            title: l.mkShowBreath,
            control: QSwitch(
              value: s.showBreath,
              onChanged: (v) => s.update(() => s.showBreath = v),
            ),
          ),
        ],
      ),
    ]);
  }
}

// ───────────────────────────────────────────────────────── profiles

class _Profiles extends StatelessWidget {
  const _Profiles();

  @override
  Widget build(BuildContext context) => ProfileScope.maybeOf(context) == null
      ? const SizedBox.shrink()
      : _Section(context.l10n.acTitle, [const AccountRow()]);
}

// ───────────────────────────────────────────────────────── reading

class _Reading extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final s = SettingsScope.of(context);
    final p = pal(context);
    final layout = s.readerLayout == 'mushaf'
        ? 'flow'
        : (s.wordByWord ? 'grid' : 'cards');
    final maxPx = useDesktop(context)
        ? readerMaxDesktopFor(MediaQuery.sizeOf(context).width)
        : kReaderMaxMobile;
    final px = readerPx(s).clamp(kReaderMinPx, maxPx);
    return _Section(context.l10n.navReader, [
      QGroup(
        children: [
          QRow(
            title: context.l10n.arabicScript,
            control: QSegmented<String>(
              expand: false,
              options: [
                ('uthmani', context.l10n.madani, null),
                ('indopak', context.l10n.indoPak, null),
              ],
              value: s.quranScript,
              onChanged: (v) => s.update(() {
                s.quranScript = v;
                // The original print stays until it's changed below.
                if (!isOriginalScript(s.mushafScript)) s.mushafScript = v;
              }),
            ),
          ),
          QRow(
            title: context.l10n.readerLayout,
            control: QSegmented<String>(
              expand: false,
              options: [
                ('cards', context.l10n.layoutAyahCards, null),
                ('grid', context.l10n.layoutWordGrid, null),
                ('flow', context.l10n.mushafFlow, null),
              ],
              value: layout,
              onChanged: (v) => s.update(() {
                s.readerLayout = v == 'flow' ? 'mushaf' : 'cards';
                s.wordByWord = v == 'grid';
              }),
            ),
          ),
          if (layout == 'grid') ...[
            QRow(
              title: context.l10n.wordsPerCard,
              control: QSegmented<int>(
                expand: false,
                options: [for (var i = 1; i <= 6; i++) (i, '$i', null)],
                value: s.wbwGroup,
                onChanged: (v) => s.update(() => s.wbwGroup = v),
              ),
            ),
            QRow(
              title: context.l10n.verseAlign,
              control: QSegmented<String>(
                expand: false,
                options: [
                  ('right', context.l10n.alignRight, null),
                  ('center', context.l10n.alignCenter, null),
                ],
                value: s.wbwAlign,
                onChanged: (v) => s.update(() => s.wbwAlign = v),
              ),
            ),
            QRow(
              title: context.l10n.eachCardOwnLine,
              control: QSwitch(
                value: s.wbwNewline,
                onChanged: (v) => s.update(() => s.wbwNewline = v),
              ),
            ),
            QRow(
              title: context.l10n.gapBetweenCards,
              control: QStepper(
                minusTooltip: context.l10n.gapSmaller,
                plusTooltip: context.l10n.gapLarger,
                label: '${s.wbwGap.round()}',
                minusChild: Icon(AppIcons.gapDecrease, size: 18, color: p.ink),
                plusChild: Icon(AppIcons.gapIncrease, size: 18, color: p.ink),
                onMinus: s.wbwGap <= 0
                    ? null
                    : () => s.update(
                        () => s.wbwGap = (s.wbwGap - 4).clamp(0, 64),
                      ),
                onPlus: s.wbwGap >= 64
                    ? null
                    : () => s.update(
                        () => s.wbwGap = (s.wbwGap + 4).clamp(0, 64),
                      ),
              ),
            ),
          ],
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        context.l10n.arabicTextSize,
                        style: uiStyle(
                          context,
                          size: 15,
                          weight: FontWeight.w700,
                        ),
                      ),
                    ),
                    QStepper(
                      label: '${px.round()}',
                      minusTooltip: context.l10n.textSmaller,
                      plusTooltip: context.l10n.textLarger,
                      minusChild: Text(
                        'A−',
                        style: uiStyle(
                          context,
                          size: 13,
                          weight: FontWeight.w700,
                        ),
                      ),
                      plusChild: Text(
                        'A+',
                        style: uiStyle(
                          context,
                          size: 15,
                          weight: FontWeight.w700,
                        ),
                      ),
                      onMinus: px <= kReaderMinPx
                          ? null
                          : () => setReaderPx(s, readerStepDown(px)),
                      onPlus: px >= maxPx
                          ? null
                          : () => setReaderPx(s, readerStepUp(px, maxPx)),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: p.bg,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Text(
                    'بِسۡمِ ٱللَّهِ ٱلرَّحۡمَٰنِ ٱلرَّحِيمِ',
                    textDirection: TextDirection.rtl,
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.fade,
                    softWrap: false,
                    style: TextStyle(
                      fontFamily: 'UthmanicHafs',
                      fontSize: px > 72 ? 72 : px,
                      height: 1.8,
                      color: p.ink,
                    ),
                  ),
                ),
              ],
            ),
          ),
          QRow(
            title: context.l10n.setTajwidReader,
            control: QSwitch(
              value: s.tajwidColors,
              onChanged: (v) => s.update(() => s.tajwidColors = v),
            ),
          ),
          QRow(
            title: context.l10n.tashkilTermsLabel,
            control: QSegmented<String>(
              expand: false,
              options: [
                ('arabic', context.l10n.arabicTerms, null),
                ('indopak', context.l10n.indopak, null),
              ],
              value: s.tashkilTerms,
              onChanged: (v) => s.update(() => s.tashkilTerms = v),
            ),
          ),
        ],
      ),
    ]);
  }
}

// ───────────────────────────────────────────────────────── recitation

class _Recitation extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final s = SettingsScope.of(context);
    final l = context.l10n;
    return _Section(l.setRecitation, [
      QGroup(
        children: [
          for (final (id, name) in [
            ('tunaiji', context.l10n.alTunaiji),
            ('alafasy', context.l10n.afasyName),
            ('husary', context.l10n.husaryName),
          ])
            QRadioRow(
              title: name,
              subtitle: id == 'tunaiji' ? null : context.l10n.wordHighlighting,
              selected: s.reciter == id,
              onTap: () => s.update(() => s.reciter = id),
            ),
        ],
      ),
      const SizedBox(height: 10),
      QGroup(
        children: [
          QRow(
            title: context.l10n.afterVerse,
            control: QSegmented<String>(
              expand: false,
              options: [
                ('single', context.l10n.flowStop, null),
                ('auto', context.l10n.flowContinue, null),
                ('repeat', context.l10n.flowRepeat, null),
              ],
              value: s.reciteFlow,
              onChanged: (v) => s.update(() => s.reciteFlow = v),
            ),
          ),
          QRow(
            title: context.l10n.playbackSpeed,
            control: QSegmented<double>(
              expand: false,
              options: const [
                (0.75, '0.75×', null),
                (1.0, '1×', null),
                (1.25, '1.25×', null),
              ],
              value: s.playbackSpeed,
              // At once, if something's playing.
              onChanged: (v) {
                s.update(() => s.playbackSpeed = v);
                AyahAudio.instance.setRate(v);
                WbwAudio.instance.setRate(v);
              },
            ),
          ),
          QRow(
            title: context.l10n.followAlong,
            subtitle: context.l10n.followAlongSub,
            control: QSwitch(
              value: s.followAlong,
              onChanged: (v) => s.update(() => s.followAlong = v),
            ),
          ),
          if (kFollowSupported)
            QRow(
              key: const ValueKey('voice-search'),
              title: context.l10n.voiceSearch,
              subtitle: context.l10n.voiceSearchSub,
              control: QSwitch(
                value: s.voiceSearch,
                onChanged: (v) => setVoiceSearch(context, v),
              ),
            ),
          QRow(
            title: context.l10n.audioPlayer,
            control: QSegmented<String>(
              expand: false,
              options: [
                ('pinned', context.l10n.playerPinned, null),
                ('floating', context.l10n.playerFloating, null),
                ('hidden', context.l10n.playerHidden, null),
              ],
              value: s.playerDock,
              onChanged: (v) => s.update(() => s.playerDock = v),
            ),
          ),
        ],
      ),
      // Following one's recitation: how it follows, and what it keeps.
      if (kFollowSupported) ...[
        const SizedBox(height: 10),
        QGroup(
          children: [
            QRow(
              key: const ValueKey('settings-follow-strict'),
              title: l.followStrict,
              subtitle: l.followStrictSub,
              control: QSwitch(
                value: s.followStrict,
                onChanged: (v) {
                  s.update(() => s.followStrict = v);
                  final fs = FollowSession.instance;
                  if (fs.active) fs.strict = fs.hiding && v;
                },
              ),
            ),
            QRow(
              title: l.followShowHeard,
              control: QSwitch(
                value: s.followShowHeard,
                onChanged: (v) => s.update(() => s.followShowHeard = v),
              ),
            ),
            QRow(
              title: l.followKeep,
              subtitle: l.followKeepSub,
              control: QSwitch(
                value: s.followKeep,
                onChanged: (v) {
                  s.update(() => s.followKeep = v);
                  FollowSession.instance.keepRecordings = v;
                },
              ),
            ),
          ],
        ),
      ],
    ]);
  }
}

// ───────────────────────────────────────────────────────── storage

class _Storage extends StatelessWidget {
  @override
  Widget build(BuildContext context) => _Section(context.l10n.setStorage, [
    QGroup(
      children: [
        QRow(
          key: const ValueKey('settings-storage'),
          title: context.l10n.setStorage,
          subtitle: context.l10n.setStorageSub,
          chevron: true,
          onTap: () => showOverlayScreen(context, const DownloadsScreen()),
        ),
      ],
    ),
  ]);
}

// ───────────────────────────────────────────────────────── learning

class _Learning extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final s = SettingsScope.of(context);
    final t = TimeOfDay(hour: s.reminderMinutes ~/ 60, minute: s.reminderMinutes % 60);
    return _Section(context.l10n.setReminders, [
      QGroup(children: [
        ...[
          QRow(
            title: context.l10n.dailyReminder,
            subtitle: context.l10n.dailyReminderSub,
            control: QSwitch(
              value: s.reminderOn,
              onChanged: (v) => setReminder(context, v),
            ),
          ),
          if (s.reminderOn)
            QRow(
              title: context.l10n.reminderTime,
              control: QOutlineButton(t.format(context), onTap: () async {
                final picked =
                    await showTimePicker(context: context, initialTime: t);
                if (picked == null || !context.mounted) return;
                s.update(() => s.reminderMinutes = picked.hour * 60 + picked.minute);
                await setReminder(context, true);
              }),
            ),
        ],
      ]),
    ]);
  }
}

/// Turns the daily reminder on (asking for permission) or off, and says so
/// when the system refuses.
Future<void> setReminder(BuildContext context, bool on) async {
  final s = SettingsScope.of(context);
  if (!on) {
    s.update(() => s.reminderOn = false);
    await DailyReminder.disable();
    return;
  }
  final title = context.l10n.reminderTitle;
  final body = context.l10n.reminderBody;
  final denied = context.l10n.reminderDenied;
  final ok = await DailyReminder.enable(
      minutesOfDay: s.reminderMinutes, title: title, body: body);
  s.update(() => s.reminderOn = ok);
  if (!ok && context.mounted) showQToast(context, denied);
}

// ───────────────────────────────────────────────────────── app & data

class _App extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final s = SettingsScope.of(context);
    const langs = [
      ('en', 'English'),
      ('ar', 'العربية'),
      ('ur', 'اردو'),
      ('fr', 'Français'),
      ('es', 'Español'),
    ];
    final layouts = [
      ('auto', context.l10n.layoutAuto, AppIcons.devices),
      ('off', context.l10n.layoutMobile, AppIcons.phone),
      ('on', context.l10n.layoutDesktop, AppIcons.desktop),
    ];
    return _Section(context.l10n.appSection, [
      QGroup(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  context.l10n.language,
                  style: uiStyle(context, size: 15, weight: FontWeight.w700),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final (code, label) in langs)
                      ChoiceChip(
                        label: Text(label),
                        selected: s.language == code,
                        showCheckmark: false,
                        onSelected: (_) => s.update(() => s.language = code),
                      ),
                  ],
                ),
              ],
            ),
          ),
          QRow(
            title: context.l10n.layout,
            subtitle: context.l10n.desktopModeShowsSidebarDashboard,
            control: QSegmented<String>(
              expand: false,
              options: [for (final l in layouts) (l.$1, l.$2, l.$3)],
              value: s.desktopMode,
              onChanged: (v) => s.update(() => s.desktopMode = v),
            ),
          ),
          QRow(
            title: context.l10n.gdTitle,
            subtitle: context.l10n.gdSubtitle,
            chevron: true,
            onTap: () => showButtonGuide(context),
          ),
          if (useDesktop(context))
            QRow(
              title: context.l10n.kaTitle,
              subtitle: context.l10n.kaSubtitle,
              chevron: true,
              onTap: () => showKeyboardSheet(context),
            ),
          if (!isDesktopPlatform())
          QRow(
            title: context.l10n.hapticFeedback,
            control: QSwitch(
              value: s.haptics,
              onChanged: (v) => s.update(() => s.haptics = v),
            ),
          ),
        ],
      ),
    ]);
  }
}

class _Data extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final p = pal(context);
    return _Section(context.l10n.yourData, [
      QCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              context.l10n.everythingVeEarnedStarsStreak,
              style: uiStyle(context, size: 13, color: p.ink2, height: 1.45),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                QOutlineButton(
                  context.l10n.backUp,
                  key: const ValueKey('backup'),
                  icon: AppIcons.upload,
                  onTap: () => backUpToFile(context),
                ),
                QOutlineButton(
                  context.l10n.restore,
                  key: const ValueKey('restore'),
                  icon: AppIcons.download,
                  onTap: () => restoreFromFile(context),
                ),
              ],
            ),
          ],
        ),
      ),
    ]);
  }
}

class _About extends StatelessWidget {
  @override
  Widget build(BuildContext context) => _Section(context.l10n.about, [
    QGroup(
      children: [
        QRow(
          title: context.l10n.aboutQiraah,
          subtitle: context.l10n.creditsGratitude,
          chevron: true,
          onTap: () => showOverlayScreen(context, const AboutScreen()),
        ),
        QRow(
          title: context.l10n.openSourceLicences,
          chevron: true,
          onTap: () => showLicensePage(
            context: context,
            applicationName: context.l10n.appName,
          ),
        ),
      ],
    ),
  ]);
}

// ───────────────────────────────────────────────────────── backup

/// The backup to a file: a place chosen on a computer, the share sheet on a
/// phone (Drive, Files, email…).
Future<void> backUpToFile(BuildContext context) async {
  final l = context.l10n;
  final text = await BackupService.build(
    SettingsScope.of(context),
    marks: MarksScope.maybeOf(context),
    fluency: FluencyScope.read(context),
  );
  final name = BackupService.fileName(DateTime.now());
  try {
    if (isDesktopPlatform()) {
      final at = await getSaveLocation(suggestedName: name, acceptedTypeGroups: const [
        XTypeGroup(label: 'Rāsikh', extensions: ['json']),
      ]);
      if (at == null) return;
      await File(at.path).writeAsString(text, flush: true);
      if (context.mounted) showQToast(context, l.backedUpTo(at.path));
      return;
    }
    final dir = await getTemporaryDirectory();
    final f = File('${dir.path}${Platform.pathSeparator}$name');
    await f.writeAsString(text, flush: true);
    final r = await SharePlus.instance.share(
        ShareParams(files: [XFile(f.path, mimeType: 'application/json')]));
    if (r.status == ShareResultStatus.success && context.mounted) {
      showQToast(context, l.backupSaved);
    }
  } catch (_) {
    if (context.mounted) showQToast(context, l.backupFailed);
  }
}

/// A backup back: from a file one picks (or the last one an earlier version
/// kept on this device), shown and confirmed before anything is replaced.
Future<void> restoreFromFile(BuildContext context) async {
  final l = context.l10n;
  String? text;
  final legacy = await BackupService.legacyText();
  if (!context.mounted) return;
  if (legacy != null) {
    final from = await showDialog<String>(
      context: context,
      builder: (d) => SimpleDialog(
        title: Text(l.restore),
        children: [
          SimpleDialogOption(
            key: const ValueKey('restore-file'),
            onPressed: () => Navigator.pop(d, 'file'),
            child: Text(l.restoreFromFile),
          ),
          SimpleDialogOption(
            key: const ValueKey('restore-last-here'),
            onPressed: () => Navigator.pop(d, 'here'),
            child: Text(l.restoreLastHere),
          ),
        ],
      ),
    );
    if (from == null || !context.mounted) return;
    if (from == 'here') text = legacy;
  }
  if (text == null) {
    // A phone's file picker doesn't know the ending: any file, checked below.
    final file = await openFile(acceptedTypeGroups: [
      if (isDesktopPlatform())
        const XTypeGroup(label: 'Rāsikh', extensions: ['json']),
    ]);
    if (file == null) return;
    try {
      if (await file.length() > 256 * 1024 * 1024) throw const FormatException();
      text = await file.readAsString();
    } catch (_) {
      text = '';
    }
  }
  if (!context.mounted) return;
  final info = BackupService.inspect(text);
  if (info == null) {
    showQToast(context, l.restoreNotBackup);
    return;
  }
  final at = info.at;
  final when = at == null
      ? '—'
      : MaterialLocalizations.of(context).formatMediumDate(at.toLocal());
  final ok = await showDialog<bool>(
    context: context,
    builder: (d) => AlertDialog(
      title: Text(l.restoreAsk),
      content: Text(l.restoreAskBody(when, info.books, info.marks)),
      actions: [
        TextButton(onPressed: () => Navigator.pop(d, false), child: Text(l.cancel)),
        FilledButton(
          key: const ValueKey('restore-replace'),
          onPressed: () => Navigator.pop(d, true),
          child: Text(l.restoreReplace),
        ),
      ],
    ),
  );
  if (ok != true || !context.mounted) return;
  final done = await BackupService.restoreText(
    text,
    SettingsScope.of(context),
    ProgressScope.read(context),
    marks: MarksScope.maybeOf(context),
    fluency: FluencyScope.read(context),
  );
  if (context.mounted) {
    showQToast(context, done ? l.backupRestored : l.restoreNotBackup);
  }
}

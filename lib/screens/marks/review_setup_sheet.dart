import 'package:material_ui/material_ui.dart';

import '../../core/fluency/fluency_store.dart';
import '../../core/l10n.dart';
import '../../core/marks/marks_model.dart';
import '../../core/marks/marks_store.dart';
import '../../core/marks/review.dart';
import '../../core/marks/word_ref.dart';
import '../../core/settings.dart';
import '../../core/theme.dart';
import '../../data/divisions.dart';
import '../../data/mushaf.dart';
import '../../data/quran.dart';
import '../../ui/adaptive_sheet.dart';
import '../../ui/app_icons.dart';
import '../../ui/kit.dart';
import '../../ui/mark_style.dart';
import 'marking.dart';

/// Where review shows its marks: on the muṣḥaf page, or as verse cards.
enum ReviewView { mushaf, cards }

/// Asks what to review — which kinds, where (everywhere, or sūrahs, ajzāʼ,
/// pages or verses picked from those with marks; [page]'s to begin with),
/// open or fixed, and in which view — with the count each choice would give. Null if
/// dismissed. [script] must be loaded.
Future<(ReviewQuery, ReviewView)?> showReviewSetup(
  BuildContext context, {
  required MarksStore store,
  required String bookId,
  required String script,
  required int page,
  ReviewView view = ReviewView.mushaf,
}) {
  return showAdaptiveSheet<(ReviewQuery, ReviewView)>(
    context,
    builder: (sheet) => _ReviewSetup(
        store: store, bookId: bookId, script: script, page: page, view: view),
  );
}

class _ReviewSetup extends StatefulWidget {
  final MarksStore store;
  final String bookId;
  final String script;
  final int page;
  final ReviewView view;
  const _ReviewSetup({
    required this.store,
    required this.bookId,
    required this.script,
    required this.page,
    required this.view,
  });

  @override
  State<_ReviewSetup> createState() => _ReviewSetupState();
}

class _ReviewSetupState extends State<_ReviewSetup> {
  late ReviewQuery _q = ReviewQuery(
      script: widget.script, scope: reviewScopeOf(SettingsScope.of(context).reviewScope));
  late ReviewView _view = widget.view;

  int _pageOf(WordRef r) => MushafRepo.pageOfWord(
      widget.script, r.globalAyah, r.word <= 0 ? 0 : r.word - 1);

  /// What places are chosen by: null everywhere, a division, or verses.
  Division? _by;
  bool _byVerse = false;

  /// The places ticked, by what they're chosen by.
  final Map<(Division?, bool), Set<int>> _ticked = {};
  final _find = TextEditingController();
  Map<int, String> _names = const {};

  static const _kinds = <(Division?, bool)>[
    (null, false),
    (Division.surah, false),
    (Division.juz, false),
    (Division.page, false),
    (null, true),
    (Division.manzil, false),
    (Division.hizb, false),
    (Division.rub, false),
  ];

  @override
  void initState() {
    super.initState();
    QuranRepo.meta().then((ms) {
      if (mounted) setState(() => _names = {for (final m in ms) m.n: m.tname});
    });
  }

  @override
  void dispose() {
    _find.dispose();
    super.dispose();
  }

  int _placeOf(WordRef r) => _byVerse
      ? ReviewQuery.verseKey(r.surah, r.ayah)
      : _by == Division.page
          ? _pageOf(r)
          : divisionOf(_by!, r.surah, r.ayah);

  /// The places with marks to review (of the kinds and status chosen), in
  /// order, each with how many.
  Map<int, int> _places() {
    final n = <int, int>{};
    for (final m in buildReviewQueue(widget.store, widget.bookId, _q,
        pageOf: _pageOf, fluency: FluencyScope.maybeOf(context))) {
      n.update(_placeOf(m.ref), (c) => c + 1, ifAbsent: () => 1);
    }
    return {for (final k in n.keys.toList()..sort()) k: n[k]!};
  }

  /// The place in view, ticked to begin with (verses: the page's).
  Set<int> _here() {
    final (s, a) = MushafRepo.firstVerseOfPage(widget.script, widget.page);
    if (_by == Division.page) return {widget.page};
    if (!_byVerse) return {divisionOf(_by!, s, a)};
    final (first, end) = MushafRepo.pageTokens(widget.script, widget.page);
    return {
      for (var t = first; t < end; t++)
        if (MushafRepo.surahAyahOf(MushafRepo.tokenAt(widget.script, t).$1) case (final s, final a))
          ReviewQuery.verseKey(s, a),
    };
  }

  void _chooseBy((Division?, bool) k) => setState(() {
        _by = k.$1;
        _byVerse = k.$2;
        _find.clear();
        if (_by != null || _byVerse) _ticked.putIfAbsent(k, _here);
      });

  String _placeLabel(int n) {
    final l = context.l10n;
    if (_byVerse) return '${_names[n ~/ 1000] ?? ''} ${n ~/ 1000}:${n % 1000}'.trim();
    return switch (_by!) {
      Division.surah => '$n. ${_names[n] ?? l.idxSurah}',
      Division.juz => l.juzN(n),
      Division.manzil => l.idxManzilN(n),
      Division.hizb => l.idxHizbN(n),
      Division.rub => l.idxRubN(n),
      _ => l.pageN(n),
    };
  }

  /// Without its marks over and under letters: "Yā-Sīn" is found by yasin.
  static String _plain(String s) {
    const from = 'āīūḥṣḍṭẓáíúéñç', to = 'aiuhsdtzaiuenc';
    final out = StringBuffer();
    for (final c in s.toLowerCase().split('')) {
      final i = from.indexOf(c);
      final p = i < 0 ? c : to[i];
      if (RegExp(r'[\p{L}\p{N}:]', unicode: true).hasMatch(p)) out.write(p);
    }
    return out.toString();
  }

  /// The places to choose from: chips, or (many) a list with a search.
  Widget _placesPicker(Map<int, int> places, Set<int> ticked) {
    final p = pal(context);
    void tick(int n, bool on) => setState(() => on ? ticked.add(n) : ticked.remove(n));
    final many = places.length > 12;
    final find = _plain(_find.text);
    final shown = [
      for (final n in places.keys)
        if (!many || find.isEmpty || _plain(_placeLabel(n)).contains(find)) n,
    ];
    final all = shown.isNotEmpty && shown.every(ticked.contains);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const SizedBox(height: 10),
      Row(children: [
        if (many)
          Expanded(
            child: TextField(
              key: const ValueKey('place-find'),
              controller: _find,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                isDense: true,
                prefixIcon: const Icon(AppIcons.search, size: 18),
                hintText: context.l10n.rvFindPlace,
              ),
            ),
          )
        else
          const Spacer(),
        TextButton(
          key: const ValueKey('places-all'),
          onPressed: all ? null : () => setState(() => ticked.addAll(shown)),
          child: Text(context.l10n.rvAll),
        ),
        TextButton(
          key: const ValueKey('places-none'),
          onPressed: shown.any(ticked.contains)
              ? () => setState(() => ticked.removeAll(shown))
              : null,
          child: Text(context.l10n.rvNoPlaces),
        ),
      ]),
      if (!many)
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final n in shown)
            FilterChip(
              key: ValueKey('place-$n'),
              label: Text('${_placeLabel(n)} · ${places[n]}'),
              selected: ticked.contains(n),
              onSelected: (on) => tick(n, on),
            ),
        ])
      else
        Container(
          height: 264,
          decoration: BoxDecoration(
            border: Border.all(color: p.line),
            borderRadius: BorderRadius.circular(14),
          ),
          clipBehavior: Clip.antiAlias,
          child: Material(
            type: MaterialType.transparency,
            child: ListView.builder(
              itemCount: shown.length,
              itemBuilder: (context, i) => CheckboxListTile(
                key: ValueKey('place-${shown[i]}'),
                dense: true,
                visualDensity: VisualDensity.compact,
                controlAffinity: ListTileControlAffinity.leading,
                title: Text(_placeLabel(shown[i])),
                secondary: Text('${places[shown[i]]}',
                    style: uiStyle(context, size: 13, weight: FontWeight.w700, color: p.ink3)),
                value: ticked.contains(shown[i]),
                onChanged: (on) => tick(shown[i], on ?? false),
              ),
            ),
          ),
        ),
    ]);
  }

  int _count(ReviewQuery q) => buildReviewQueue(widget.store, widget.bookId, q,
          pageOf: _pageOf, fluency: FluencyScope.maybeOf(context))
      .length;

  @override
  Widget build(BuildContext context) {
    final p = pal(context);
    final mp = markPaletteFor(p,
        mono: SettingsScope.of(context).appTheme == 'mono');
    final by = (_by, _byVerse);
    final everywhere = _by == null && !_byVerse;
    final places = everywhere ? const <int, int>{} : _places();
    final ticked = _ticked[by] ?? <int>{};
    // Ticked, and still with something to review.
    final chosen = {for (final n in ticked) if (places.containsKey(n)) n};
    final query = everywhere
        ? _q
        : _byVerse
            ? _q.copyWith(verses: chosen)
            : _q.copyWith(division: _by, numbers: chosen);
    final total = everywhere
        ? _count(_q)
        : [for (final n in chosen) places[n]!].fold(0, (a, b) => a + b);
    String kindLabel((Division?, bool) k) {
      final l = context.l10n;
      return switch (k) {
        (_, true) => l.rvVerse,
        (null, _) => '${l.rvWholeBook} · ${_count(_q)}',
        (Division.surah, _) => l.idxSurah,
        (Division.juz, _) => l.idxJuz,
        (Division.manzil, _) => l.idxManzil,
        (Division.hizb, _) => l.idxHizb,
        (Division.rub, _) => l.idxRub,
        _ => l.idxPage,
      };
    }

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(context.l10n.rvSetupTitle,
                style: displayStyle(context, size: 24)),
            // What: the memorization marks, the fluency marks, or all.
            QSegmented<ReviewScope>(
              options: [
                (ReviewScope.marks, context.l10n.rvScopeMarks, null),
                (ReviewScope.fluency, context.l10n.rvScopeFluency, null),
                (ReviewScope.all, context.l10n.rvScopeAll, null),
              ],
              value: _q.scope,
              onChanged: (v) => setState(() => _q = _q.copyWith(scope: v)),
            ),
            if (_q.scope != ReviewScope.fluency) QSectionLabel(context.l10n.rvTypes),
            if (_q.scope != ReviewScope.fluency)
            Wrap(spacing: 8, runSpacing: 8, children: [
              FilterChip(
                label: Text(context.l10n.rvAll),
                selected: _q.types.isEmpty,
                onSelected: (_) =>
                    setState(() => _q = _q.copyWith(types: const {})),
              ),
              for (final t in MarkType.marking)
                FilterChip(
                  avatar: MarkSwatch(type: t, pal: mp, size: 14),
                  label: Text('${markTypeLabel(context, t)} · '
                      '${_count(_q.copyWith(types: {t}))}'),
                  selected: _q.types.contains(t),
                  onSelected: (on) => setState(() {
                    final ts = {..._q.types};
                    on ? ts.add(t) : ts.remove(t);
                    _q = _q.copyWith(types: ts);
                  }),
                ),
            ]),
            QSectionLabel(context.l10n.rvScope),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final k in _kinds)
                ChoiceChip(
                  key: ValueKey('where-${k.$2 ? 'verse' : k.$1?.name ?? 'all'}'),
                  label: Text(kindLabel(k)),
                  selected: by == k,
                  onSelected: (_) => _chooseBy(k),
                ),
            ]),
            if (!everywhere)
              if (places.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(context.l10n.rvNone,
                      style: uiStyle(context, size: 13.5, color: p.ink3)),
                )
              else
                _placesPicker(places, ticked),
            QSectionLabel(context.l10n.rvStatus),
            QSegmented<ReviewStatus>(
              options: [
                (ReviewStatus.open, context.l10n.rvOpen, null),
                (ReviewStatus.fixed, context.l10n.rvFixed, null),
                (ReviewStatus.any, context.l10n.rvAny, null),
              ],
              value: _q.status,
              onChanged: (v) => setState(() => _q = _q.copyWith(status: v)),
            ),
            QSectionLabel(context.l10n.rvView),
            QSegmented<ReviewView>(
              options: [
                (ReviewView.mushaf, context.l10n.rvViewMushaf, AppIcons.mushaf),
                (ReviewView.cards, context.l10n.rvViewCards, AppIcons.cards),
              ],
              value: _view,
              onChanged: (v) => setState(() => _view = v),
            ),
            const SizedBox(height: 18),
            QPrimaryButton(
              total == 0
                  ? (places.isEmpty ? context.l10n.rvNone : context.l10n.rvPickPlace)
                  : '${context.l10n.rvStart} · ${context.l10n.rvCountN(total)}',
              onTap: total == 0
                  ? null
                  : () => Navigator.pop(context, (query, _view)),
            ),
          ],
        ),
      ),
    );
  }
}

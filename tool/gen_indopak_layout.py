"""Writes the Indo-Pak print's layout (the 13-line Taj Company muṣḥaf, drawn
from its scan's own atlases), from the set's indopak_elements.json:

  assets/quran/mushaf_p_layout.json     pages and lines, the format of
                                        mushaf_u_layout.json (the Indo-Pak
                                        text's tokens: mushaf_i_text.json)
  assets/quran/indopak_print/pages.json what drawing a page needs beyond the
                                        manifest (OriginalPages in
                                        lib/data/original/original_atlas.dart)

    python3 tool/gen_indopak_layout.py

The set (assets/quran/indopak_print/{high,low}/, gitignored) comes from
docs/indo_pak_refined.zip, the cleaned scan's atlases, by
tool/indopak_print/gen_indopak_print.py, which writes indopak_elements.json
too (kept in the set's folder; it isn't in the pack).

Its pages are whole (MUSF v4 with groups): the text and sūrah banners, and
the border, margins, header and footer, which the app shows or leaves out
(Settings: page margins). File page N is printed page N + 1; the app counts
the files, 1..847.

The ids are Madani words (s | v<<7 | t<<16 | i<<20), the scan builder's
count, which is the app's tokens except in eight āyahs (WORD_MAP, found
here: a fused outline covers two tokens, and after one of the five
"two Indo-Pak words, one Madani word", the builder's numbers run one
behind). New types: 10 rukūʿ (index 0 in the text, 1 in the margin),
11 another count's āyah end (۵, after word i), 12 margin note,
13 page furniture (sūrah 0).

A word the scribe split over two lines (130 times, a waw at a line's end:
`~p2`) is on its first part's line; 113:3:1's second part opens the last
page (`carry`). Stops if a token is missing or lines run out of order.
"""
import itertools
import json
import statistics
from collections import defaultdict

ROOT = 'assets/quran/indopak_print'
LAYOUT = 'assets/quran/mushaf_p_layout.json'
EDITION = 'indopakprint'
LINES = 13
# Page px (the high tier's, the scan's own) per "mm": the app's tiers are
# 16 and 16 × .72 of these.
PX_PER_MM = 16.0
WORD, END, WAQF, S_POINT, S_LINE, HIZB, BORDER, NAME, BASMALA = range(9)
RUKU, ALT_END, NOTE, FURNITURE = 10, 11, 12, 13
IN_LINES = ('text', 'surah')


def unpack(c):
    return c & 0x7F, (c >> 7) & 0x1FF, (c >> 16) & 0xF, (c >> 20) & 0x7FF


def main():
    meta = json.load(open('assets/quran/meta.json'))
    text = json.load(open('assets/quran/mushaf_i_text.json'))
    tokens = [[t for t in a.split('‌') if t] for a in text]
    first_ayah, g = {}, 0
    for m in meta:
        for a in range(1, m['ayahs'] + 1):
            first_ayah[(m['n'], a)] = g
            g += 1
    els = json.load(open(f'{ROOT}/indopak_elements.json'))['pages']

    # ── the word map: the builder's words → the app's tokens ──
    words = defaultdict(set)
    also = {}
    for pg in els:
        for el in pg['elements']:
            s, v, t, i = unpack(el['packed'])
            if t == WORD and el['group'] == 'text':
                words[(s, v)].add(i)
                if el.get('also'):
                    also[(s, v, i)] = el['also']
    word_map = {}
    for (s, v), g in first_ayah.items():
        n = len(tokens[g]) - 1
        have = words.get((s, v), set())
        if have == set(range(1, n + 1)):
            continue
        spans = [[i, i] for i in range(n)]
        if (s, v, min(set(range(1, n + 1)) - have) - 1) in also:
            # One outline over two words (its `also`): the next word's
            # place is empty.
            gap = min(set(range(1, n + 1)) - have)
            spans[gap - 2] = [gap - 2, gap - 1]
        elif have == set(range(1, n)):
            # Two Indo-Pak words, one Madani word: its first number takes
            # both tokens, the rest are one behind.
            spans = [[0, 1]] + [[i, i] for i in range(2, n)] + [[n - 1, n - 1]]
        else:
            raise SystemExit(f'{s}:{v}: words {sorted(have)} for {n} tokens')
        word_map[(s, v)] = spans

    def span(s, v, i):
        m = word_map.get((s, v))
        return m[i - 1] if m else [i - 1, i - 1]

    # ── rows: the text's lines on the page's grid ──
    def clusters(pg):
        ys = sorted((e['bbox'][1] + e['bbox'][3]) / 2 for e in pg['elements']
                    if e['group'] == 'text' and unpack(e['packed'])[2] in (WORD, END))
        groups = [[ys[0]]]
        for y in ys[1:]:
            (groups.append([y]) if y - groups[-1][-1] > 80 else groups[-1].append(y))
        return [statistics.median(x) for x in groups]

    pitch = statistics.median(
        (c[-1] - c[0]) / (LINES - 1) for c in map(clusters, els) if len(c) == LINES)

    layout, geo, rows_out, opening, attach, carry = [], {}, {}, [], {}, {}
    block_w = []
    seen_tokens = []
    for pg in els:
        p = pg['page']
        centres = clusters(pg)
        heads = sorted((e for e in pg['elements']
                        if e['group'] == 'surah' and unpack(e['packed'])[2] in (BORDER, BASMALA)),
                       key=lambda e: e['bbox'][1])
        head_row = {}
        if p not in (1, 2):
            # The grid: each line's slot from where it is, fitted straight;
            # a sūrah's banner and basmala take the free slots, in order
            # (they're set a little apart from the grid).
            k = [round((c - centres[0]) / pitch) for c in centres]
            if len(set(k)) != len(k) or k[-1] >= LINES:
                raise SystemExit(f'p.{p}: lines {centres}')
            n = len(k)
            mk, mc = sum(k) / n, sum(centres) / n
            b = (sum((a - mk) * (c - mc) for a, c in zip(k, centres)) /
                 sum((a - mk) ** 2 for a in k)) if n > 1 else pitch
            a0 = mc - b * mk
            if k[-1] < LINES - 1 and heads and heads[0]['bbox'][1] < centres[0]:
                # Text only below the banner: the free slots are above it.
                shift = LINES - 1 - k[-1]
                a0 -= shift * b
                k = [x + shift for x in k]
            grid = [a0 + b * j for j in range(LINES)]
            free = [j for j in range(LINES) if j not in k]
            # The heads, top to bottom, on free slots in the same order:
            # the closest such choice.
            cy = [(e['bbox'][1] + e['bbox'][3]) / 2 for e in heads]
            best = min((c for c in itertools.combinations(free, len(heads))),
                       key=lambda c: sum(abs(grid[j] - y) for j, y in zip(c, cy)), default=None)
            if heads and (best is None or any(abs(grid[j] - y) > pitch for j, y in zip(best, cy))):
                raise SystemExit(f'p.{p}: no lines for {[e["id"] for e in heads]}')
            for e, j in zip(heads, best or ()):
                head_row[e['packed']] = j
        else:
            # The opening pages (al-Fātiḥah, al-Baqarah's first): their own
            # lines, set together in the middle.
            grid = sorted(centres + [(e['bbox'][1] + e['bbox'][3]) / 2 for e in heads])
            opening.append(p)
        rows_out[str(p)] = [round(c / PX_PER_MM, 3) for c in grid]

        def row_of(box):
            cy = (box[1] + box[3]) / 2
            return min(range(len(grid)), key=lambda r: abs(grid[r] - cy))

        line_els = [e for e in pg['elements'] if e['group'] in IN_LINES]
        main = [e for e in line_els
                if unpack(e['packed'])[2] in (WORD, END) and e.get('part') != '2']
        xs0 = min(e['bbox'][0] for e in main)
        xs1 = max(e['bbox'][2] for e in main)
        if p not in opening:
            # The block reaches the signs past a line's end (a waqf sign
            # after its last word), either side of the words' middle.
            mid = (xs0 + xs1) / 2
            signs = [e['bbox'] for e in line_els if e['group'] == 'text']
            block_w.append(2 * max(max(mid - b[0], b[2] - mid) for b in signs))
        geo[str(p)] = [round((xs0 + xs1) / 2 / PX_PER_MM, 3), round(grid[0] / PX_PER_MM, 3)]

        # Each line's first token; the banner and basmala rows.
        row_items = {}
        for e in sorted(main, key=lambda e: unpack(e['packed'])[:2] + (unpack(e['packed'])[3] if unpack(e['packed'])[2] == WORD else 9999,)):
            s, v, t, i = unpack(e['packed'])
            a = first_ayah[(s, v)]
            w = len(tokens[a]) - 1 if t == END else span(s, v, i)[0]
            r = row_of(e['bbox'])
            if r not in row_items or [a, w] < row_items[r]:
                row_items[r] = [a, w]
            for tw in (range(span(s, v, i)[0], span(s, v, i)[1] + 1) if t == WORD else [w]):
                seen_tokens.append((a, tw))
        for e in line_els:
            s, v, t, i = unpack(e['packed'])
            if t in (BORDER, BASMALA):
                r = head_row.get(e['packed'], row_of(e['bbox']))
                if r in row_items and row_items[r][0] >= 0:
                    raise SystemExit(f'p.{p}: sūrah {s} banner on line {r} with text')
                row_items[r] = [-1, 1 - s] if t == BORDER else [-1, -999]
        layout.append([row_items[r] for r in sorted(row_items)])

        # Each sign's token (attach: a word index, -1 the āyah's end).
        by_verse = defaultdict(list)
        for e in main:
            s, v, t, i = unpack(e['packed'])
            if t == WORD:
                by_verse[(s, v)].append(e)
        for e in line_els:
            s, v, t, i = unpack(e['packed'])
            if t == WAQF:
                attach[e['packed']] = span(s, v, int(e['afterWord']))[1]
            elif t == ALT_END:
                attach[e['packed']] = span(s, v, i)[1]
            elif t == RUKU:
                attach[e['packed']] = -1
            elif t == S_LINE:
                # The word it's drawn over.
                def over(q):
                    a, b = q['bbox'], e['bbox']
                    return min(a[2], b[2]) - max(a[0], b[0]) - abs((a[1] + a[3]) - (b[1] + b[3]))
                q = max(by_verse[(s, v)], key=over)
                attach[e['packed']] = span(s, v, unpack(q['packed'])[3])[0]
        # A word's second part, its first on the page before.
        firsts = {e['packed'] for e in pg['elements'] if e.get('part') == '1'}
        for e in pg['elements']:
            if e.get('part') == '2' and e['packed'] not in firsts:
                carry.setdefault(str(p), []).append(e['packed'])

    # Every token on exactly one page, and lines in order.
    want = [(a, w) for a in range(len(tokens)) for w in list(range(len(tokens[a]) - 1)) + [len(tokens[a]) - 1]]
    count = defaultdict(int)
    for x in seen_tokens:
        count[x] += 1
    missing = [x for x in want if count[x] == 0]
    twice = [x for x in want if count[x] > 1]
    if missing or twice:
        raise SystemExit(f'tokens missing {missing[:8]}, twice {twice[:8]}')
    ayah_first, n = [], 0
    for t in tokens:
        ayah_first.append(n)
        n += len(t)
    starts = [ayah_first[a] + w for pgl in layout for a, w in pgl if a >= 0]
    bad = [i for i in range(1, len(starts)) if starts[i] <= starts[i - 1]]
    if starts[0] != 0 or bad:
        raise SystemExit(f'lines out of order at {bad[:8]}')

    bw = sorted(block_w)[int(len(block_w) * .99)]
    json.dump(layout, open(LAYOUT, 'w'), separators=(',', ':'))
    json.dump({
        'edition': EDITION,
        'lines': LINES,
        'pitch': round(pitch / PX_PER_MM, 4),
        'blockW': round(bw / PX_PER_MM, 3),
        'pages': geo,
        'rows': rows_out,
        'opening': opening,
        'attach': {str(k): v for k, v in attach.items()},
        'words': {str(first_ayah[k]): v for k, v in word_map.items()},
        'carry': carry,
    }, open(f'{ROOT}/pages.json', 'w'), separators=(',', ':'))
    lines = defaultdict(int)
    for pgl in layout:
        lines[len(pgl)] += 1
    print(f'{len(layout)} pages; lines per page {dict(sorted(lines.items()))}; pitch {pitch:.1f} px; '
          f'block {bw:.0f} px; opening {opening}; {len(attach)} signs; word map {sorted(word_map)}; '
          f'carried {carry}')


main()

"""Turns a DigitalKhatt New Madani glyph atlas (the atlas zip, or docs/new_generated_1422.zip holding it:
the whole muṣḥaf drawn from one sheet of DigitalKhatt New Madina glyphs, page
by page, in the printed New Madani's own layout) into the generated Madani
muṣḥaf's atlas, in the app's own format:

    assets/quran/atlas/uthmani.bin            words, glyph places, sheets
    assets/quran/atlas/uthmani_86_0.png       the 2048 sheet (phones)
    assets/quran/atlas/uthmani_172_0.png      the 4096 sheet (larger, zoom)
    assets/quran/mushaf_line_em_uthmani.json  each line's width, em
    assets/quran/mushaf_page_ratio_uthmani.json  each page's shape (3–604)
    assets/quran/mushaf_u_layout.json         line breaks, as the print's

    tool/mushaf_atlas/.venv/bin/python tool/mushaf_atlas/from_dk_atlas.py [docs/new_generated_1422.zip]

(The venv of gen_atlas.py: see its setup. HarfBuzz ties each glyph to its
letters, for tajwīd.)

(It replaces gen_atlas.py for the Madani muṣḥaf; gen_atlas.py still makes
the Indo-Pak one.)

The atlas places every glyph on its page; the app wants every token (word or
āyah marker) as its glyphs from its own left edge and the line's baseline,
its width, and the gap to the next token, and justifies lines itself. So each
page is cut back into the app's tokens:
  - words and āyah markers by their ids (s2v6w1, s2v6E), a marker's circle
    first (the app can draw its own circle style over it);
  - a waqf sign (s3v4qf1) to the word the New Madani pack attaches it to
    (assets/quran/new_madani/pages.json), ۞ (s2v26) to its āyah's first
    word, ۩ and the sajda line (s7v206d1P / LN) to the word holding ۩ —
    where the app's text has them;
  - the sūrah name and basmala rows are left out: the app draws those.
A line the layout narrowed (its own segment, scaled across) or wrote smaller
(its glyphs' own scale) keeps its glyphs at full size and its two factors,
across and down, which the app applies when drawing it.

Tajwīd colours single letters: each word is shaped with the atlas's own font
(HarfBuzz), which gives every glyph its letter; the atlas's glyphs are the
font's (same ids, in reading order), matched to the shaped ones by id or, for
a glyph the layout stretched, by its name without the stretch. The letters'
rules come from the reader's tajwīd spans, mapped as gen_atlas.py maps them.
"""
import io
import json
import os
import re
import struct
import sys
import zipfile
from collections import Counter

import difflib
import tempfile

import numpy as np
import uharfbuzz as hb
from fontTools.ttLib import TTFont
from PIL import Image

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from tajwid_letters import align as line_up, glyph_rules, letter_rules, reader_word_ranges  # noqa: E402

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..'))
OUT = os.path.join(ROOT, 'assets', 'quran', 'atlas')
# 3: justified lines; 4: + u32 token words, narrowed lines; 5: + lines written
# smaller (a factor down as well as across).
VERSION = 5
FULL = 0x8000  # a glyph id's top bit: drawn at full width on a narrowed line


def load(path):
    with open(os.path.join(ROOT, path), encoding='utf-8') as f:
        return json.load(f)


def fnv1a(tokens):
    h = 0x811C9DC5
    data = '\n'.join(tokens).encode('utf-16-le')
    for i in range(0, len(data), 2):
        h ^= data[i] | (data[i + 1] << 8)
        h = (h * 0x01000193) & 0xFFFFFFFF
    return h


def pack(s, v, t, i):
    return s | v << 7 | t << 16 | i << 20


ID = re.compile(r'^s(\d+)(?:v(\d+)(?:w(\d+)|(E)|qf(\d+)|d(\d+)(P|LN))?|(NM|BM))$')


def main():
    src = sys.argv[1] if len(sys.argv) > 1 else os.path.join(ROOT, 'docs', 'new_generated_1422.zip')
    z = zipfile.ZipFile(src)
    inner = [n for n in z.namelist() if re.match(r'mushaf_atlas_compact.*\.zip$', n)]
    if inner:  # the delivery's zip, the atlas's in it
        z = zipfile.ZipFile(io.BytesIO(z.read(inner[0])))
    man = json.loads(z.read('manifest.json'))
    em_mm = man['bodyEmMm']
    pad = man['atlas']['padding']
    sprites = man['sprites']
    by_rect = {tuple(s['rect']): s['i'] for s in sprites}
    assert all(s['i'] == k for k, s in enumerate(sprites))
    font = TTFont(io.BytesIO(z.read('font/DigitalKhatt-NewMadina.otf')))
    upem = font['head'].unitsPerEm
    asc, desc = font['hhea'].ascent, font['hhea'].descent
    space = font['hmtx']['space'][0]
    U = upem / em_mm  # font units per mm
    body_scale = em_mm / man['atlas']['emPx']  # mm per 4096-sheet px

    # ── the app's text: tokens, each āyah's first, surah/āyah → global ──
    text = load('assets/quran/mushaf_u_text.json')
    tok, ayah_first = [], []
    for s in text:
        ayah_first.append(len(tok))
        tok.extend(t for t in s.split('‌') if t)
    ayah_first.append(len(tok))
    meta = load('assets/quran/meta.json')
    g_of, g = {}, 0
    for si, m in enumerate(meta, start=1):
        for a in range(1, m['ayahs'] + 1):
            g_of[(si, a)] = g
            g += 1
    attach = {int(k): v for k, v in load('assets/quran/new_madani/pages.json')['attach'].items()}

    def word_tok(s, v, w0):
        g = g_of[(s, v)]
        t = ayah_first[g] + w0
        assert t < ayah_first[g + 1] and not tok[t].startswith('۝'), (s, v, w0)
        return t

    def marker_tok(s, v):
        t = ayah_first[g_of[(s, v)] + 1] - 1
        assert tok[t].startswith('۝'), (s, v)
        return t

    def holding(s, v, ch):
        # The āyah, or one just after (a sajda line can begin an āyah early).
        g = g_of[(s, v)]
        for t in range(ayah_first[g], ayah_first[min(g + 3, len(ayah_first) - 1)]):
            if ch in tok[t]:
                return t
        return None

    # ── the layout: the print's line breaks (the app's differ by one line) ──
    layout_n = load('assets/quran/mushaf_n_layout.json')
    layout_u = load('assets/quran/mushaf_u_layout.json')
    changed = [p + 1 for p in range(len(layout_u)) if layout_u[p] != layout_n[p]]
    lines = []  # (page, line index, first token, end token)
    starts = [(pi + 1, li, ayah_first[a] + w)
              for pi, p in enumerate(layout_n) for li, (a, w) in enumerate(p) if a >= 0]
    for k, (pg, li, st) in enumerate(starts):
        lines.append((pg, li, st, starts[k + 1][2] if k + 1 < len(starts) else len(tok)))

    # ── every page's glyphs, given to their tokens ──
    glyphs = [[] for _ in tok]  # (sprite, origin x, origin y, ink l, ink r, kind, segment, scale)
    skipped = Counter()
    sizes = {}
    for p in range(1, 605):
        j = json.loads(z.read(f'pages/{p}.json'))
        sizes[p] = (j['width'], j['height'])
        b = z.read(f'pages/{p}.bin')
        nseg, cnt = struct.unpack_from('<II', b, 8)
        segs = [struct.unpack_from('<ffII', b, 16 + k * 16) for k in range(nseg)]
        off = 16 + nseg * 16
        tr = np.frombuffer(b, '<f4', cnt * 4, off).reshape(cnt, 4)
        rc = np.frombuffer(b, '<f4', cnt * 4, off + cnt * 16).reshape(cnt, 4)
        seg = np.zeros(cnt, int)
        for k, (_, _, a, c) in enumerate(segs):
            if k:
                seg[a:a + c] = k
        for e in j['elements']:
            m = ID.match(e['id'].split('_')[0])
            if not m:
                sys.exit(f'page {p}: unknown id {e["id"]}')
            s, v, w, E, qf, d, dk, hdr = m.groups()
            if hdr:
                skipped[hdr] += 1
                continue
            s, v = int(s), int(v)
            if w:
                w0 = int(w) - 1
                # 37:130: the atlas has إِلْ and يَاسِينَ apart; the app's text,
                # «إِلْ يَاسِينَ» as one word.
                if (s, v) == (37, 130) and w0 >= 3:
                    w0 = 2
                t, kind = word_tok(s, v, w0), 'word'
            elif E:
                t, kind = marker_tok(s, v), 'marker'
            elif qf:
                key = pack(s, v, 2, int(qf))
                if key not in attach:
                    sys.exit(f'page {p}: no word for waqf {e["id"]}')
                t, kind = word_tok(s, v, attach[key]), 'waqf'
            elif d:
                t = holding(s, v, '۩')
                if t is None:
                    sys.exit(f'page {p}: no ۩ in {s}:{v}')
                kind = 'sajdaLine' if dk == 'LN' else 'sajda'
            else:  # ۞: the āyah's first word holds it
                t = ayah_first[g_of[(s, v)]]
                assert '۞' in tok[t], (s, v)
                kind = 'rub'
            for a, c in e['r']:
                for i in range(a, a + c):
                    r = tuple(int(round(x)) for x in rc[i])
                    key = (r[0], r[1], r[2] - r[0], r[3] - r[1])
                    si = by_rect.get(key)
                    if si is None:
                        # Part of a sprite (the sajda line, cut to the words
                        # it spans): an entry of its own over the same pixels.
                        parent = next(sp for sp in sprites
                                      if sp['rect'][0] <= key[0] and sp['rect'][1] <= key[1]
                                      and key[0] + key[2] <= sp['rect'][0] + sp['rect'][2]
                                      and key[1] + key[3] <= sp['rect'][1] + sp['rect'][3])
                        po = parent['origin']
                        si = len(sprites)
                        sprites.append({'i': si, 'kind': parent['kind'], 'rect': list(key),
                                        'origin': [po[0] - (key[0] - parent['rect'][0]),
                                                   po[1] - (key[1] - parent['rect'][1])]})
                        by_rect[key] = si
                    sp = sprites[si]
                    scos, _, tx, ty = (float(x) for x in tr[i])
                    ox, oy = sp['origin']
                    w_px = sp['rect'][2]
                    if kind == 'marker' and sp['kind'] == 'ayahFrame':
                        kind_g = 'circle'
                    else:
                        kind_g = kind
                    # On the page (a narrowed line's segment applied); each
                    # line is taken back into its own frame below.
                    o_x, sx_ = segs[int(seg[i])][0], segs[int(seg[i])][1]
                    def page_x(x):
                        return o_x + sx_ * x
                    glyphs[t].append((si, page_x(tx + scos * ox), ty + scos * oy,
                                      page_x(tx + scos * pad), page_x(tx + scos * (w_px - pad)),
                                      kind_g, (o_x, sx_), round(scos / body_scale, 4)))
    missing = [t for t in range(len(tok)) if not glyphs[t]]
    if missing:
        sys.exit(f'{len(missing)} tokens drawn nowhere, e.g. {[tok[t] for t in missing[:5]]}')

    # ── tokens: glyphs from their left edge and the line's baseline ──
    tok_shape = [None] * len(tok)
    tok_adv = [0] * len(tok)
    tok_gap = [0] * len(tok)
    squeeze = []  # (first token, tokens, factor across, factor down)
    widths = {}
    for pg, li, st, end in lines:
        ys = Counter(round(gl[2], 2) for t in range(st, end) for gl in glyphs[t] if gl[5] == 'word')
        base = ys.most_common(1)[0][0]
        # The line's frame: its words' segment (a narrowed line's own; its
        # āyah frames stay full width on the page's, and are taken into it).
        narrowed = {gl[6] for t in range(st, end) for gl in glyphs[t] if gl[6] != (0.0, 1.0)}
        if len(narrowed) > 1:
            sys.exit(f'page {pg} line {li}: words in different segments')
        o_x, sx = narrowed.pop() if narrowed else (0.0, 1.0)
        # The size the line is written at: one for all its glyphs.
        # (A sajda's overline may stand over another line, at that one's size:
        # see below.)
        sizes_l = {gl[7] for t in range(st, end) for gl in glyphs[t] if gl[5] != 'sajdaLine'}
        if max(sizes_l) - min(sizes_l) > 1e-3:
            sys.exit(f'page {pg} line {li}: glyphs at different sizes {sizes_l}')
        sy = max(sizes_l)
        if abs(sy - 1) < 1e-3:
            sy = 1.0
        fx = sx * sy  # across, all told
        for t in range(st, end):
            for k, gl in enumerate(glyphs[t]):
                if gl[5] == 'sajdaLine' and abs(gl[7] / sy - 1) > 1e-3:
                    # Drawn at this line's size: a strip that much longer or
                    # shorter, so it still spans its words.
                    s = sprites[gl[0]]
                    x, y, w, h = s['rect']
                    w2 = round(w * gl[7] / sy)
                    if x + w2 > man['sprites'][0]['rect'][0] + man['sprites'][0]['rect'][2]:
                        sys.exit(f'page {pg}: no room for the sajda line')
                    sprites.append({**s, 'i': len(sprites), 'rect': [x, y, w2, h]})
                    glyphs[t][k] = (len(sprites) - 1, *gl[1:])
        if abs(fx - 1) > 1e-6:
            squeeze.append((st, end - st, fx, sy))

        def local(x):
            return (x - o_x) / fx

        # Each token's ink; a full line (reaching both of the page's edges,
        # as DigitalKhatt justifies it) spans the page exactly: its end
        # tokens reach the edges, whatever their letters' ink does there.
        page_w = sizes[pg][0]
        inks = []
        for t in range(st, end):
            ink = [gl for gl in glyphs[t] if gl[5] != 'sajdaLine']
            inks.append((min(gl[3] for gl in ink), max(gl[4] for gl in ink)))
        # (Not on the opening pages: their rows are a centred shape.)
        full = pg > 2 and inks[0][1] >= page_w * .97 and inks[-1][0] <= page_w * .03
        ext = []
        for k, (l0, r0) in enumerate(inks):
            if full and k == 0:
                r0 = max(r0, page_w)
            if full and k == len(inks) - 1:
                l0 = min(l0, 0.0)
            ext.append((local(l0), local(r0)))
        for k, t in enumerate(range(st, end)):
            left = ext[k][0]
            right = ext[k][1]
            order = sorted(glyphs[t], key=lambda gl: gl[5] != 'circle')  # circle first
            # On a narrowed line, a glyph placed on the page's own segment
            # (its āyah frame, a glyph with a narrowed sprite of its own) is
            # drawn at its own width: flagged in its id's top bit.
            tok_shape[t] = tuple((gl[0] | (FULL if gl[6] != (o_x, sx) else 0),
                                  round((local(gl[1]) - left) * U), round((base - gl[2]) / sy * U))
                                 for gl in order)
            tok_adv[t] = round((right - left) * U)
        for k in range(end - st):
            if k + 1 < end - st:
                # Right to left: the next token is to the left of this one.
                tok_gap[st + k] = round((ext[k][0] - ext[k + 1][1]) * U)
        width = ext[0][1] - ext[-1][0]
        widths.setdefault(pg, {})[li] = round(width * fx / em_mm, 3)

    # ── tajwīd: each glyph's letter, then the letter's rule ──
    with tempfile.NamedTemporaryFile(suffix='.otf') as ff:
        ff.write(z.read('font/DigitalKhatt-NewMadina.otf'))
        ff.flush()
        hb_font = hb.Font(hb.Face(hb.Blob.from_file_path(ff.name)))

    def base(name):
        # The letter's or sign's name, whatever its form: the layout picks
        # other forms than the font by itself (kaf.init.ii, heh.init).
        name = name or ''
        return name if name.startswith('waqf.') else name.split('.')[0]

    def letters_of(t):
        """Each glyph of token t (as written) → its character index, or None."""
        buf = hb.Buffer()
        buf.add_str(tok[t])
        buf.direction, buf.script, buf.language = 'rtl', 'Arab', 'ar'
        buf.cluster_level = hb.BufferClusterLevel.CHARACTERS
        hb.shape(hb_font, buf, {})
        shaped = [(i.codepoint, hb_font.glyph_to_string(i.codepoint), i.cluster)
                  for i in reversed(buf.glyph_infos)]  # reading order
        ours = [(sprites[g & 0x7FFF].get('glyphId'), sprites[g & 0x7FFF].get('glyphName'))
                for g, _, _ in tok_shape[t]]
        out = [None] * len(ours)
        sm = difflib.SequenceMatcher(None, [base(n) for _, n in ours],
                                     [base(n) for _, n, _ in shaped], autojunk=False)
        for a, b, size in sm.get_matching_blocks():
            for k in range(size):
                out[a + k] = shaped[b + k][2]
        # Marks in another order than the font's: the same sign, left over.
        left = [j for j in range(len(shaped)) if shaped[j][2] not in out]
        for k in range(len(out)):
            j = next((j for j in left if base(shaped[j][1]) == base(ours[k][1])), None)
            if out[k] is None and j is not None:
                out[k] = shaped[j][2]
                left.remove(j)
        # A glyph the layout added (a kashīda), or left unmatched: its
        # neighbour's letter.
        for k in range(len(out)):
            if out[k] is None and ours[k][0] is not None:
                out[k] = next((out[j] for j in range(k - 1, -1, -1) if out[j] is not None),
                              next((out[j] for j in range(k + 1, len(out)) if out[j] is not None), None))
        return out

    tj = [[] for _ in tok]
    stats = Counter()
    g = 0
    for si_, m in enumerate(meta, start=1):
        reader = load(f'assets/quran/u/{si_}.json')
        rules = load(f'assets/quran/t/{si_}.json')
        for ai in range(m['ayahs']):
            ayah, spans = reader[ai], rules[ai]
            lr = letter_rules(ayah, spans['s'])
            toks = [t for t in range(ayah_first[g], ayah_first[g + 1])
                    if not tok[t].startswith('\u06dd')]
            wr = reader_word_ranges(ayah)
            if len(wr) == len(toks):
                per_tok = [line_up(ayah[a:b], lr[a:b], tok[t]) for (a, b), t in zip(wr, toks)]
            else:
                # The words are divided otherwise: the whole āyah lined up.
                whole = line_up(ayah, lr, ''.join(tok[t] for t in toks))
                per_tok, at = [], 0
                for t in toks:
                    per_tok.append(whole and whole[at:at + len(tok[t])])
                    at += len(tok[t])
            for t, per in zip(toks, per_tok):
                # (No letter's rule, never a whole word's, when they can't be.)
                stats['letter' if per else 'none'] += 1
                chars = letters_of(t)
                tj[t] = glyph_rules(chars, per) if per else []
            g += 1
    print(f'tajwīd: {stats["letter"]} words letter by letter, '
          f'{stats["none"]} unmapped')

    variants, tok_word = {}, []
    for t in range(len(tok)):
        tok_word.append(variants.setdefault((tok_adv[t], tok_shape[t]), len(variants)))
    words = [None] * len(variants)
    for (adv, shape), w in variants.items():
        words[w] = (adv, shape)
    print(f'{len(tok)} tokens, {len(words)} distinct shapes, {len(squeeze)} narrowed lines, '
          f'{sum(q[3] != 1 for q in squeeze)} of them written smaller '
          f'(least {min(q[3] for q in squeeze):.3f}); '
          f'left to the app: {dict(skipped)}')
    assert max(tok_adv) < 65536 and min(tok_gap) > -32768 and max(tok_gap) < 32768

    # ── sheets ──
    for name in os.listdir(OUT):
        if name.startswith('uthmani_') and name.endswith('.png'):
            os.remove(os.path.join(OUT, name))
    tiers = []
    for em, file, half in ((86, man['atlasHalf']['file'], True), (172, man['atlas']['file'], False)):
        assert em == man['atlasHalf' if half else 'atlas']['emPx']
        img = Image.open(io.BytesIO(z.read(file)))
        img.save(os.path.join(OUT, f'uthmani_{em}_0.png'), optimize=True)
        f = .5 if half else 1
        rows = []
        for s in sprites:
            x, y, w, h = s['rect']
            ox, oy = s['origin']
            rows.append((0, int(x * f), int(y * f), int(w * f), int(h * f),
                         -round(ox * f), round(oy * f)))
        tiers.append((em, img.size, rows))

    # ── the file ──
    out = bytearray()

    def align():
        while len(out) % 4:
            out.append(0)

    out += b'MQA1'
    out += struct.pack('<HHhhH', VERSION, upem, asc, desc, space)
    out += struct.pack('<III', len(tok), fnv1a(tok), len(sprites))
    out += struct.pack('<I', len(words))
    out += struct.pack('<B', len(tiers))
    for em, (w, h), _ in tiers:
        out += struct.pack('<HB', em, 1)
        out += struct.pack('<HH', w, h)
    for _, _, rows in tiers:
        align()
        out += np.array([r[0] for r in rows], '<u1').tobytes()
        align()
        for col in range(1, 5):
            out += np.array([r[col] for r in rows], '<u2').tobytes()
            align()
        for col in (5, 6):
            out += np.array([r[col] for r in rows], '<i2').tobytes()
            align()
    adv = np.array([w[0] for w in words], '<u2')
    starts_w = np.zeros(len(words) + 1, '<u4')
    gids, gx, gy = [], [], []
    for i, (_, shape) in enumerate(words):
        starts_w[i] = len(gids)
        for si, x, y in shape:
            gids.append(si)
            gx.append(x)
            gy.append(y)
    starts_w[-1] = len(gids)
    align()
    out += adv.tobytes()
    align()
    out += starts_w.tobytes()
    out += struct.pack('<I', len(gids))
    out += np.array(gids, '<u2').tobytes()
    align()
    out += np.array(gx, '<i2').tobytes()
    align()
    out += np.array(gy, '<i2').tobytes()
    align()
    out += np.array(tok_word, '<u4').tobytes()  # version 4: 32-bit
    align()
    out += np.array(tok_gap, '<i2').tobytes()
    align()
    tj_start = np.zeros(len(tok) + 1, '<u4')
    pairs = []
    for i, p in enumerate(tj):
        tj_start[i] = len(pairs)
        pairs.extend(p)
    tj_start[-1] = len(pairs)
    out += tj_start.tobytes()
    out += np.array([v for p in pairs for v in p], '<u1').tobytes()
    align()
    # Narrowed lines: first token, token count, factor across, factor down.
    out += struct.pack('<I', len(squeeze))
    out += np.array([q[0] for q in squeeze], '<u4').tobytes()
    out += np.array([q[1] for q in squeeze], '<u4').tobytes()
    out += np.array([q[2] for q in squeeze], '<f4').tobytes()
    out += np.array([q[3] for q in squeeze], '<f4').tobytes()
    with open(os.path.join(OUT, 'uthmani.bin'), 'wb') as f:
        f.write(out)
    print(f'uthmani.bin: {len(out) / 1e6:.2f} MB')

    # ── line widths, page shapes, line breaks ──
    old = load('assets/quran/mushaf_line_em_uthmani.json')
    table = {pg: [widths.get(int(pg), {}).get(i, 0.0) for i in range(len(rows))]
             for pg, rows in old['pages'].items()}
    with open(os.path.join(ROOT, 'assets/quran/mushaf_line_em_uthmani.json'), 'w') as f:
        json.dump({'font': 'DigitalKhatt New Madina (DigitalKhatt layout)',
                   'refPx': old.get('refPx', 44), 'pages': table}, f, separators=(',', ':'))
    ratios = load('assets/quran/mushaf_page_ratio_uthmani.json')
    for p in range(3, 605):  # the opening pages keep their own shape
        w, h = sizes[p]
        ratios['pages'][str(p)] = round(w / h, 4)
    ratios['source'] = 'DigitalKhatt New Madani atlas (pages 3-604)'
    with open(os.path.join(ROOT, 'assets/quran/mushaf_page_ratio_uthmani.json'), 'w') as f:
        json.dump(ratios, f, separators=(',', ':'))
    if changed:
        with open(os.path.join(ROOT, 'assets/quran/mushaf_u_layout.json'), 'w') as f:
            json.dump(layout_n, f, separators=(',', ':'))
        print(f'line breaks now the print\'s on pages {changed}')
    full = sorted(w for p in widths.values() for w in p.values())
    print(f'line widths: median {full[len(full) // 2]:.2f} em, widest {full[-1]:.2f} em')


main()

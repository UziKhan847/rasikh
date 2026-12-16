"""The connection arrows' data (see wasl.py), from the app's texts and atlases:

    assets/quran/wasl/reader_{uthmani,indopak}.json
        per āyah (global order): src, end, dst, src, end, dst … in its text
    assets/quran/wasl/atlas_{uthmani,indopak}.bin
        per join: the word's token, the glyphs the arrow leaves and reaches,
        and the glyphs that aren't read

    tool/mushaf_atlas/.venv/bin/python tool/mushaf_atlas/gen_wasl.py

Run it again after either atlas is made again (the app won't use joins made
for another atlas).
"""
import json
import os
import struct
import sys
from collections import Counter

import numpy as np

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from gen_atlas import SCRIPTS, Shaper, fnv1a, load, text_lines, tokenize  # noqa: E402
from tajwid_letters import STOPS, reader_word_ranges  # noqa: E402
from wasl import NUN, joins  # noqa: E402

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..'))
OUT = os.path.join(ROOT, 'assets', 'quran', 'wasl')
NEXT = 0x80  # a glyph not read: of the word after


def sign(c):
    """A sign of the page (a stop, ۞, ۩, a rukūʿ's end), not of the word."""
    return c in STOPS + '۞۩' or 0x08D3 <= ord(c) <= 0x08E2 and c not in NUN


class Bin:
    """What's needed of an atlas's .bin (see MushafAtlas._parse)."""

    def __init__(self, script):
        b = open(os.path.join(ROOT, 'assets/quran/atlas', f'{script}.bin'), 'rb').read()
        o = 4
        version, self.upem, _, _, _ = struct.unpack_from('<HHhhH', b, o)
        o += 10
        ntok, self.crc, nglyph, nword = struct.unpack_from('<IIII', b, o)
        o += 16
        tiers = []
        ntier = b[o]
        o += 1
        for _ in range(ntier):
            em, n = struct.unpack_from('<HB', b, o)
            o += 3 + 4 * n
            tiers.append(em)

        def take(dtype, n):
            nonlocal o
            o = (o + 3) & ~3
            a = np.frombuffer(b, dtype, n, o)
            o += a.nbytes
            return a
        for t in range(ntier):
            sheet = take('<u1', nglyph)
            cols = [take('<u2', nglyph) for _ in range(4)] + [take('<i2', nglyph) for _ in range(2)]
            if t == 0:
                self.w, self.h = cols[2], cols[3]
        take('<u2', nword)
        self.start = take('<u4', nword + 1)
        (n,) = struct.unpack_from('<I', b, o)
        o += 4
        self.gid = np.frombuffer(b, '<u2', n, o) & 0x7FFF
        o += n * 2
        take('<i2', n)
        take('<i2', n)
        self.word = take('<u4' if version >= 4 else '<u2', ntok)
        self.count = n

    def glyphs(self, t):
        w = self.word[t]
        return self.gid[self.start[w]:self.start[w + 1]]


def uthmani_letters(tok, atlas):
    """token → each of its glyphs' character (from_dk_atlas.py's way)."""
    import from_dk_letters
    return from_dk_letters.reader(tok, atlas)


def indopak_letters(tok, ayah_first):
    """As gen_atlas.py cuts its lines: every token's glyphs' characters."""
    cfg = SCRIPTS['indopak']
    shaper = Shaper(os.path.join(ROOT, 'assets', 'fonts', cfg['font']))
    out = [None] * len(tok)
    for _, _, st, end in text_lines(load(f"assets/quran/{cfg['layout']}"), ayah_first, len(tok)):
        owner, offs, p = [], [], 0
        for k in range(st, end):
            offs.append(p)
            owner += [k] * len(tok[k]) + [-1]
            p += len(tok[k]) + 1
            out[k] = []
        for _, cl, *_ in shaper.shape_line(' '.join(tok[st:end])):
            k = owner[cl]
            if k >= 0:
                out[k].append(cl - offs[k - st])
    return lambda t: out[t]


def atlas_joins(script):
    cfg = SCRIPTS[script]
    tok, first, _ = tokenize(load(f"assets/quran/{cfg['text']}"))
    atlas = Bin(script)
    assert atlas.crc == fnv1a(tok), f'{script}: the atlas is of another text'
    letters = uthmani_letters(tok, atlas) if script == 'uthmani' else indopak_letters(tok, first)
    stats, rows = Counter(), []

    def covering(chars, c):
        """The glyph drawn for character [c]: the largest of its letter's."""
        at = max((x for x in chars if x is not None and x <= c), default=None)
        return at, [g for g, x in enumerate(chars) if x == at and at is not None]

    for a in range(len(first) - 1):
        toks = [t for t in range(first[a], first[a + 1]) if not tok[t].startswith('۝')]
        text, words = '', []
        for t in toks:
            words.append((len(text), len(text) + len(tok[t])))
            text += tok[t] + ' '
        for src, end, dst in joins(text, words, indopak=script == 'indopak'):
            k = next(i for i, (x, y) in enumerate(words) if x <= src < y)
            t = toks[k]
            ends = []
            for tt, kk, c in ((t, k, src), (t + 1, k + 1, dst)):
                chars, gl = letters(tt), atlas.glyphs(tt)
                assert len(chars) == len(gl), (script, tt, tok[tt])
                assert len(gl) < 128
                at, gs = covering(chars, c - words[kk][0])
                if not gs or text[words[kk][0] + at] != text[c]:
                    stats['in a ligature'] += 1
                if not gs:
                    sys.exit(f'{script}: no glyph for {tok[tt]} {c - words[kk][0]}')
                ends.append((max(gs, key=lambda g: int(atlas.w[gl[g]]) * int(atlas.h[gl[g]])), at, chars, kk))
            grey = []
            (sg, _, chars, kk), (dg, dat, dchars, dk) = ends
            for g, c in enumerate(chars):
                if c is not None and words[kk][0] + c >= end and not sign(tok[t][c]):
                    grey.append(g)
            for g, c in enumerate(dchars):
                if c is not None and c < dat and tok[t + 1][c] not in NUN + STOPS + 'ِ':
                    grey.append(g | NEXT)
            if not any(g & NEXT for g in grey):
                stats['alif not found'] += 1
            rows.append((t, sg, dg, grey))
    out = bytearray(b'WSL1')
    out += struct.pack('<III', atlas.crc, atlas.count, len(rows))
    out += np.array([r[0] for r in rows], '<u4').tobytes()
    out += np.cumsum([0] + [len(r[3]) for r in rows]).astype('<u4').tobytes()
    for k in (1, 2):
        out += bytes(r[k] for r in rows)
    out += bytes(g for r in rows for g in r[3])
    with open(os.path.join(OUT, f'atlas_{script}.bin'), 'wb') as f:
        f.write(out)
    print(f'{script}: {len(rows)} joins, {len(out) / 1000:.0f} KB, {dict(stats)}')


def reader_joins(script):
    cfg, out = SCRIPTS[script], []
    for s in range(1, 115):
        for ayah in load(f"assets/quran/{cfg['reader']}/{s}.json"):
            js = joins(ayah, reader_word_ranges(ayah), indopak=script == 'indopak')
            out.append([x for j in js for x in j])
    with open(os.path.join(OUT, f'reader_{script}.json'), 'w') as f:
        json.dump(out, f, separators=(',', ':'))
    print(f'{script}: the Reader, {sum(map(len, out)) // 3} joins')


if __name__ == '__main__':
    os.makedirs(OUT, exist_ok=True)
    for s in SCRIPTS:
        reader_joins(s)
        atlas_joins(s)

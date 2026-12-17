"""Which letter each glyph of the generated Madani muṣḥaf's atlas is drawn
for: its words shaped with the atlas's own font (HarfBuzz), the two glyph
lists matched by name."""
import difflib
import io
import json
import os
import re
import tempfile
import zipfile

import uharfbuzz as hb

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), '..', '..'))


def open_atlas(path=None):
    """The delivery's atlas zip (docs/new_generated_1422.zip holds it)."""
    z = zipfile.ZipFile(path or os.path.join(ROOT, 'docs', 'new_generated_1422.zip'))
    inner = [n for n in z.namelist() if re.match(r'mushaf_atlas_compact.*\.zip$', n)]
    return zipfile.ZipFile(io.BytesIO(z.read(inner[0]))) if inner else z


def base(name):
    # The letter's or sign's name, whatever its form: the layout picks other
    # forms than the font by itself (kaf.init.ii, heh.init).
    name = name or ''
    return name if name.startswith('waqf.') else name.split('.')[0]


class Letters:
    def __init__(self, z, sprites):
        self.sprites = sprites
        with tempfile.NamedTemporaryFile(suffix='.otf') as ff:
            ff.write(z.read('font/DigitalKhatt-NewMadina.otf'))
            ff.flush()
            self.font = hb.Font(hb.Face(hb.Blob.from_file_path(ff.name)))

    def of(self, text, glyphs):
        """Each of [glyphs] (sprites, as written) → its character of [text],
        or None."""
        buf = hb.Buffer()
        buf.add_str(text)
        buf.direction, buf.script, buf.language = 'rtl', 'Arab', 'ar'
        buf.cluster_level = hb.BufferClusterLevel.CHARACTERS
        hb.shape(self.font, buf, {})
        shaped = [(i.codepoint, self.font.glyph_to_string(i.codepoint), i.cluster)
                  for i in reversed(buf.glyph_infos)]  # reading order
        ours = [(self.sprites[g].get('glyphId'), self.sprites[g].get('glyphName')) for g in glyphs]
        out = [None] * len(ours)
        # A letter's middle or final form can't begin a word: one written first
        # (بِٱلۡبَٰطِلِ's second bāʾ) is out of its order, and found below.
        early = bool(ours) and len(ours) > 1 and bool(re.search(r'\.(medi|fina)\b', ours[0][1] or ''))
        sm = difflib.SequenceMatcher(None, [None if early and k == 0 else base(n) for k, (_, n) in enumerate(ours)],
                                     [base(n) for _, n, _ in shaped], autojunk=False)
        for a, b, size in sm.get_matching_blocks():
            for k in range(size):
                out[a + k] = shaped[b + k][2]
        if early:
            took = {b + k for _, b, size in sm.get_matching_blocks() for k in range(size)}
            out[0] = next((shaped[j][2] for j in range(len(shaped))
                           if j not in took and base(shaped[j][1]) == base(ours[0][1])), None)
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


def reader(tok, atlas):
    """token → its glyphs' characters, for the atlas as the app has it."""
    z = open_atlas()
    sprites = json.loads(z.read('manifest.json'))['sprites']
    letters = Letters(z, sprites)
    n = len(sprites)
    # (The generator's own sprites, after the manifest's, are sajda lines.)
    sprites.append({})
    return lambda t: letters.of(tok[t], [min(int(g), n) for g in atlas.glyphs(t)])

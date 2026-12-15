"""Which signs of the muṣḥaf's text a tajwīd rule colours.

The Reader's spans (assets/quran/t/, t_indopak/) are over its own text and
take in a whole letter, as running text needs: the ḍād with the small alif
over it, the hamzah after a madd, the nūn a tanwīn stands on. An atlas draws
each sign by itself, so here a rule keeps to what it's about, as a tajwīd
muṣḥaf prints it:
  - a madd: its letter or small alif, wāw or yāʾ, and the maddah;
  - a tanwīn's rule: the tanwīn, which an idghām skips: as a silent letter;
  - iqlāb: the small mīm, and the nūn it's read for as a silent letter.
The muṣḥaf's text spells some words otherwise (ئ as a yāʾ and a hamzah, أٓ as
hamzah, fatḥah, alif): the two are lined up sign by sign.
"""
import unicodedata

MADD = (8, 9, 10, 11)
NUN = (1, 2, 3, 4)
IDGHAM, IQLAB, SILENT = (1, 2), 3, 13
SMALL = 'ٰۥۦ'  # small alif, wāw, yāʾ
# The Indo-Pak text's: also the standing kasrah and the inverted ḍammah.
SMALL_I = SMALL + 'ٖٗ'
HARAKAT = 'َُِ'
MEEM = 'ۭۢ'
# Waqf signs: never coloured.
STOPS = '\u06d6\u06d7\u06d8\u06d9\u06da\u06db\u06dc\u0615\u0617\u200f'


def is_letter(c):
    return unicodedata.category(c) == 'Lo'


def reader_word_ranges(ayah):
    """QuranRepo.wordRanges: words of the reader's āyah, annotation-only
    tokens merged into their neighbour."""
    raw, p = [], 0
    for t in ayah.split(' '):
        if t:
            raw.append((p, p + len(t)))
        p += len(t) + 1
    ranges, pending = [], None
    for a, b in raw:
        if all(is_annotation(c) for c in ayah[a:b]):
            if ranges:
                ranges[-1] = (ranges[-1][0], b)
            else:
                pending = (a, b)
        elif pending is not None:
            ranges.append((pending[0], b))
            pending = None
        else:
            ranges.append((a, b))
    return ranges


def is_annotation(c):
    o = ord(c)
    return (0x0610 <= o <= 0x061A or 0x064B <= o <= 0x065F or o == 0x0670
            or 0x06D6 <= o <= 0x06ED or 0x08D3 <= o <= 0x08FF
            or 0x200D <= o <= 0x200F)


def glyph_rules(chars, per):
    """[(glyph, rule)]: each glyph's, from the character it's drawn for
    ([chars], None: none) and [per], the rule of each character. A glyph
    drawing several signs (a fatḥah with the small alif over it) takes the
    rule of any of them."""
    starts = sorted({c for c in chars if c is not None})
    end = {c: n for c, n in zip(starts, starts[1:] + [len(per)])}
    out = []
    for g, c in enumerate(chars):
        if c is None or g >= 256:
            continue
        r = next((per[i] for i in range(c, end[c]) if per[i] is not None), None)
        if r is not None:
            out.append((g, r))
    return out


def letter_rules(text, spans, indopak=False):
    """The rule of each character of the Reader's [text], or None."""
    small = SMALL_I if indopak else SMALL
    tanwin = 'ًٌٍ' + ('' if indopak else 'ٖٗٞ')
    out = [None] * len(text)
    for a, b, r in spans:
        b = min(b, len(text))
        keep = range(a, b)
        if r in MADD:
            keep = _madd(text, a, b, small)
        elif r in NUN:
            # The letter that bears a tanwīn: plain.
            own = text[a + 1:b]
            if any(c in tanwin for c in own) or (
                    any(c in HARAKAT for c in own) and any(c in MEEM for c in own)):
                keep = [i for i in range(a, b)
                        if text[i] in tanwin or text[i] in HARAKAT or text[i] in MEEM]
                if r in IDGHAM:
                    r = SILENT
            elif r == IQLAB and any(c in MEEM for c in own):
                out[a] = SILENT
                keep = range(a + 1, b)
        for i in keep:
            if text[i] not in STOPS:
                out[i] = r
    return out


def _madd(text, a, b, small):
    """A madd's own signs in text[a:b]."""
    s = next((i for i in range(a, b) if text[i] in small), None)
    if s is not None:
        # (An alif maqṣūrah, or wāw, that the small alif stands on is it.)
        first = s - 1 if s > a and text[s - 1] in 'ىو' else s
    else:
        first = a
    end = first + 1
    while end < b and not is_letter(text[end]):
        end += 1
    return range(first, end)


# ── the Reader's text ↔ the muṣḥaf's ──

_PARTS = {
    'أ': 'أ', 'إ': 'إ', 'ؤ': 'ؤ', 'ئ': 'ئ', 'آ': 'آ',
    'ى': 'ي', 'ی': 'ي', 'ک': 'ك', 'ہ': 'ه', 'ھ': 'ه',
    'ۡ': 'ْ', '۟': 'ْ', 'ۤ': 'ٓ',
    'ٗ': 'ً', 'ࣰ': 'ً', 'ٞ': 'ٌ', 'ࣱ': 'ٌ',
    'ٖ': 'ٍ', 'ࣲ': 'ٍ', 'ۭ': 'ۢ',
}


def _signs(text, rules=None):
    """[(sign, where it's from)], spelled one way."""
    out = []
    i = 0
    while i < len(text):
        if text[i:i + 2] == 'أٓ':  # أٓ: hamzah, fatḥah, then the madd's alif
            out += [('ٔ', None), ('َ', None), ('ا', i)]
            i += 2
            continue
        out += [(c, i) for c in _PARTS.get(text[i], text[i])]
        i += 1
    return [(c, i) for c, i in out if c not in ' ـ‌‍‏']


def align(reader, rules, token):
    """[rules] (per character of [reader]) for each character of [token];
    None if their letters aren't the same."""
    if reader == token:
        return list(rules)
    a, b = _signs(reader), _signs(token)
    n, m = len(a), len(b)

    def cost(x, y):
        if x == y:
            return 0
        if {x, y} == {'ا', '\u0670'}:
            return 1  # the same madd, written large or small
        if is_letter(x) != is_letter(y):
            return 9
        return 3 if is_letter(x) else 2

    def skip(c):
        return 3 if is_letter(c) else 1

    d = [[0] * (m + 1) for _ in range(n + 1)]
    for i in range(1, n + 1):
        d[i][0] = d[i - 1][0] + skip(a[i - 1][0])
    for j in range(1, m + 1):
        d[0][j] = d[0][j - 1] + skip(b[j - 1][0])
    for i in range(1, n + 1):
        for j in range(1, m + 1):
            d[i][j] = min(d[i - 1][j - 1] + cost(a[i - 1][0], b[j - 1][0]),
                          d[i - 1][j] + skip(a[i - 1][0]), d[i][j - 1] + skip(b[j - 1][0]))
    out = [None] * len(token)
    i, j, off = n, m, 0
    while i or j:
        if i and j and d[i][j] == d[i - 1][j - 1] + cost(a[i - 1][0], b[j - 1][0]):
            i, j = i - 1, j - 1
            if a[i][0] != b[j][0] and is_letter(a[i][0]):
                off += 1
            src, dst = a[i][1], b[j][1]
            if src is not None and rules[src] is not None:
                # (A letter spelled in two signs: its own first.)
                if out[dst] is None or a[i][0] == token[dst]:
                    out[dst] = rules[src]
        elif i and d[i][j] == d[i - 1][j] + skip(a[i - 1][0]):
            i -= 1
            off += is_letter(a[i][0])
        else:
            j -= 1
            off += is_letter(b[j][0])
    return out if off <= 1 else None

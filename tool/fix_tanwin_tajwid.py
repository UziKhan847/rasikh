"""Sets the tajwīd spans of nūn sākinah, tanwīn and mīm sākinah by their rules,
in the Reader's data (assets/quran/t/ for the Uthmani text u/, t_indopak/ for
the Indo-Pak i/).

The source had nūn sākinah right and tanwīn wrong: a fatḥatayn written closed
(iẓhār, or an āyah's end) was marked ikhfāʾ, and the tanwīns that are ikhfāʾ or
idghām, and kasratayn before bāʾ, weren't marked. The rule follows from the
next word's first letter.

It also had each rule in one span, over both words, so a letter that's read in
full had the skipped one's colour. Now each letter has its own, as the Madani
1405 tajwīd print has them:
  - idghām with ghunnah: the nūn silent, the next letter the ghunnah's;
  - idghām without: the nūn silent, the next letter plain;
  - into its own like (nūn in nūn, mīm in mīm): the first plain, the next
    letter the ghunnah's;
  - iqlāb, ikhfāʾ and ikhfāʾ shafawī: the nūn or mīm, the next letter plain.
A tanwīn can't be coloured without its letter in running text, and that letter
is read: there it has the rule's colour, not the silent one (an atlas, which
draws the tanwīn by itself, greys it: tajwid_letters.py).

    python3 tool/fix_tanwin_tajwid.py

Safe to run again. Afterwards make the atlases again (tool/mushaf_atlas/
from_dk_atlas.py and gen_atlas.py), which take their colours from here.
"""
import json
import os
import sys
import unicodedata
from collections import Counter

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), 'mushaf_atlas'))
from tajwid_letters import reader_word_ranges  # noqa: E402

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'assets', 'quran')
IDGHAM_G, IDGHAM_NG, IQLAB, IKHFA = 1, 2, 3, 4
IKHFA_M, IDGHAM_M, SILENT = 5, 6, 13
RULE = {
    **dict.fromkeys('ينموى', IDGHAM_G),
    **dict.fromkeys('لر', IDGHAM_NG),
    'ب': IQLAB,
    **dict.fromkeys('تثجدذزسشصضطظفقك', IKHFA),
}
# The Uthmani text writes an open tanwīn with U+0656, 0657, 065E; in the
# Indo-Pak one 0656 and 0657 are long vowels.
TANWIN = {'u': 'ًٌٍٖٗٞ', 'i': 'ًٌٍ'}
# Before bāʾ it's a ḥarakah and a small mīm.
MEEM = 'ۭۢ'
# A word's one rule ('w', the Uthmani data's), of those on it: the first here.
ORDER = [11, 9, 10, 3, 1, 2, 6, 4, 5, 0, 7, 8, 12, 13]
NO_JOIN = 'ۘۜ'  # a stop that must be made, a sakt


def is_letter(c):
    return unicodedata.category(c) == 'Lo'


def tanwins(text, marks):
    """(letter, tanwīn, end of its word) for each."""
    for i, c in enumerate(text):
        if c not in marks and not (c in 'َُِ' and _meem_after(text, i)):
            continue
        b = i
        while not is_letter(text[b]):
            b -= 1
        if c in 'َُِ' and _sakinah(text, b, i):
            continue
        e = text.find(' ', i)
        yield b, i, len(text) if e < 0 else e


def _meem_after(text, i):
    j = i + 1
    while j < len(text) and not is_letter(text[j]) and text[j] != ' ':
        if text[j] in MEEM:
            return True
        j += 1
    return False


def _sakinah(text, b, i):
    """Not a word's last letter (but for its alif): no tanwīn."""
    rest = [c for c in text[i + 1:(text + ' ').find(' ', i)] if is_letter(c)]
    return bool(rest) and rest not in (['ا'], ['ى'])


def letter_end(text, i):
    """The end of the letter at [i] and its marks (not a small alif's madd)."""
    i += 1
    while i < len(text) and not is_letter(text[i]) and text[i] not in ' ٰ':
        i += 1
    return i


def split(text, a, b, r, marks):
    """A source span over a nūn or mīm sākinah and the next letter: each
    letter's own. One that's split already is left as it is."""
    if r not in (IDGHAM_G, IDGHAM_NG, IQLAB, IKHFA, IKHFA_M, IDGHAM_M):
        return [[a, b, r]]
    space = text.find(' ', a, b)
    n = a + 1 if space < 0 else space
    while n < b and not is_letter(text[n]):
        n += 1
    if n >= b or not is_letter(text[a]):
        return [[a, b, r]]
    first, after = [a, letter_end(text, a)], [n, b]
    if any(c in marks for c in text[a:first[1]]):
        return [[*first, r]]  # a tanwīn: set below
    if r == IDGHAM_M:
        return [[*after, r]]
    if r == IDGHAM_G:
        like = text[a] == text[n]
        return ([] if like else [[*first, SILENT]]) + [[*after, r]]
    return [[*first, SILENT if r == IDGHAM_NG else r]]


def madd(text, a, b, r):
    """A madd's span that stops short of its alif (the Indo-Pak source's, where
    the Uthmani has a small alif on the letter): the alif's."""
    n = letter_end(text, a)
    if r == 8 and n == b and text[a] in 'يو' and 'َ' in text[a:b] and (
            text[b:b + 1] == 'ا'):
        return [[b, letter_end(text, b), r]]  # (يَا: the yāʾ is no madd)
    if r not in (8, 9, 10, 11) or any(c in 'اويىٱآٰۥۦٖٗٓ' for c in text[a:b]):
        return [[a, b, r]]
    if text[b:b + 1] == 'ا':
        return [[b, letter_end(text, b), r]]
    return [] if 'َ' in text[a:b] else [[a, b, r]]


def fix(text, spans, marks, stats):
    out = [p for s in spans for p in split(text, *s, marks)]
    out = [p for s in out for p in madd(text, *s)]
    add = []
    # (The Indo-Pak source has ikhfāʾ on letters with neither a nūn nor a
    # tanwīn: by an iẓhār's alif, or before a waṣl.)
    out = [s for s in out if s[2] != IKHFA or text[s[0]] == 'ن'
           or any(c in marks for c in text[s[0]:s[1]])]
    for b, i, e in tanwins(text, marks):
        # What was said of this tanwīn (a span that begins at its letter).
        for s in [s for s in out if s[2] in (IDGHAM_G, IDGHAM_NG, IQLAB, IKHFA) and s[0] == b]:
            out.remove(s)
            stats['was', s[2]] += 1
        n = e
        while n < len(text) and not is_letter(text[n]):
            n += 1
        if n >= len(text) or any(c in NO_JOIN for c in text[i:n]):
            continue
        rule = RULE.get(text[n])
        if rule is None:
            continue  # iẓhār (or the waṣl, where the nūn is sounded)
        add.append([b, letter_end(text, b), rule])
        if rule == IDGHAM_G:
            add.append([n, letter_end(text, n), rule])
        stats['now', rule] += 1
    # Where two rules meet on a letter, the tanwīn's: what's left of the other
    # stays if it still has a letter of its own.
    for a0, a1, _ in add:
        kept = []
        for s0, s1, r in out:
            if s1 <= a0 or s0 >= a1:
                kept.append([s0, s1, r])
                continue
            for p0, p1 in ((s0, a0), (a1, s1)):
                if any(is_letter(c) or c in 'ٰۥۦ' for c in text[p0:p1]):
                    kept.append([p0, p1, r])
        out = kept
    return sorted(out + add)


def word_rule(spans, p, q):
    on = {r for a, b, r in spans if a < q and b > p}
    return next((r for r in ORDER if r in on), -1)


def main():
    for t, src in (('t', 'u'), ('t_indopak', 'i')):
        stats = Counter()
        for s in range(1, 115):
            with open(os.path.join(ROOT, src, f'{s}.json'), encoding='utf-8') as f:
                ayahs = json.load(f)
            path = os.path.join(ROOT, t, f'{s}.json')
            with open(path, encoding='utf-8') as f:
                data = json.load(f)
            for text, a in zip(ayahs, data):
                a['s'] = fix(text, a['s'], TANWIN[src], stats)
                if 'w' in a:
                    a['w'] = [word_rule(a['s'], p, q) for p, q in reader_word_ranges(text)]
            with open(path, 'w', encoding='utf-8') as f:
                json.dump(data, f, separators=(',', ':'))
        print(t, dict(sorted(stats.items())))


if __name__ == '__main__':
    main()

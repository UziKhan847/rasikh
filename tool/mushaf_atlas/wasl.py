"""Where a word is read straight into a hamzat al-waṣl (ٱ), and from which
letter to which: for the app's connection arrows (وَأَطِيعُواْ ٱللَّهَ: from the ʿayn
to the lām).

A join is (src, end, dst), characters of the āyah: the last letter read, where
its own signs end, and the first letter read after the ٱ. What's between — a
long vowel dropped before the ٱ, its silent alif, the ٱ, a lām read as the sun
letter after it — isn't read. None at an āyah's first word, nor after a stop
that has to be made (ۘ); the Indo-Pak text also writes the alif's own vowel
where it has the reader stop and begin again.
"""
import unicodedata

HAMZA = 'ٕٔ'
VOWELS = 'ًࣰٌࣱٍࣲَُِّٖٗٞ'
SUKUN = 'ْۡ'
SHADDAH = 'ّ'
LAZIM = 'ۘ'
WEAK = 'اىويی'
# The nūn a tanwīn is read with, small under or over the Indo-Pak's alif.
NUN = 'ۨࣙ'


def units(text, a, b):
    """[(start, end)]: the letters of text[a:b], each with its signs. (A
    hamzah on the line, ـٔ, is a letter; a kashīda by itself isn't.)"""
    out = []
    for i in range(a, b):
        c = text[i]
        letter = unicodedata.category(c) == 'Lo'
        if c == 'ـ':
            j = i + 1
            while j < b and unicodedata.category(text[j]) != 'Lo' and text[j] != 'ـ':
                j += 1
            letter = any(h in text[i:j] for h in HAMZA)
        if letter:
            out.append([i, b])
            if len(out) > 1:
                out[-2][1] = i
    return [tuple(u) for u in out]


def _dropped(text, u):
    """A long vowel (or a silent alif) at a word's end, before a ٱ."""
    marks = text[u[0] + 1:u[1]]
    return text[u[0]] in WEAK and not any(c in VOWELS or c in HAMZA for c in marks)


def joins(text, words, indopak=False):
    """The āyah [text]'s joins; [words]: each word's (start, end) in it."""
    out = []
    for (a0, b0), (a, b) in zip(words, words[1:]):
        us = units(text, a, b)
        first = text[us[0][0]]
        signs = text[us[0][0] + 1:us[0][1]]
        if indopak:
            if first != 'ا' or signs and not any(c in NUN for c in signs):
                continue
        elif first != 'ٱ':
            continue
        if LAZIM in text[a0:b0]:
            continue
        before = units(text, a0, b0)
        while len(before) > 1 and _dropped(text, before[-1]):
            before.pop()
        src = before[-1]
        dst = us[1]
        bare = not any(c in VOWELS or c in SUKUN for c in text[dst[0] + 1:dst[1]])
        if text[dst[0]] == 'ل' and bare and SHADDAH in text[us[2][0]:us[2][1]]:
            dst = us[2]
        out.append((src[0], src[1], dst[0]))
    return out

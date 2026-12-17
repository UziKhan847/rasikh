"""Where a word is read straight into a hamzat al-waṣl (ٱ), and from which
letter to which: for the app's connection arrows (وَأَطِيعُواْ ٱللَّهَ: from the ʿayn
to the lām).

A join is (src, end, dst), characters of the āyah: the last letter read, where
its own signs end, and the first letter read after the ٱ. What's between — a
long vowel dropped before the ٱ, its silent alif, the ٱ, a lām read as the sun
letter after it — isn't read. None at an āyah's first word, nor after a stop
that has to be made (ۘ); the Indo-Pak text also writes the alif's own vowel
where it has the reader stop and begin again.

Two more: inner(), the same within a word (وَٱلشَّمۡسِ: from the wāw to the shīn);
and starts(), the vowel a reader begins with on a ٱ, where they may: an āyah's
first word, or after a stop's sign.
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


PREFIXES = ('و', 'ب', 'ف', 'ك', 'ل', 'وب', 'ت', 'افب', 'اب', 'اف', 'وت', 'ال', 'لب')


def inner(text, words, indopak=False):
    """The joins within a word: (src, end, dst), as joins()'s."""
    out = []
    for a, b in words:
        us = units(text, a, b)
        for k in range(1, len(us) - 1):
            x, e = us[k]
            if indopak:
                # A plain alif, after one of the words written onto it.
                before = ''.join(text[p] for p, _ in us[:k])
                if text[x] != 'ا' or text[x + 1:e].strip() \
                        or before not in PREFIXES or before[-1] == 'ت' and text[us[k + 1][0]] != 'ل':
                    continue
            elif text[x] != 'ٱ':
                continue
            dst = us[k + 1]
            signs = text[dst[0] + 1:dst[1]]
            if not any(c in VOWELS or c in SUKUN for c in signs) and text[dst[0]] == 'ل' \
                    and k + 2 < len(us) and SHADDAH in text[us[k + 2][0]:us[k + 2][1]]:
                dst = us[k + 2]
            elif indopak and not any(c in SUKUN + SHADDAH for c in signs):
                continue
            src = us[k - 1]
            out.append((src[0], src[1], dst[0]))
    return out


FATHA, KASRA, DAMMA = range(3)
STOP = 'ۖۗۚۘؕ'  # (not ۙ: no stop there)

# Third letters with a ḍammah that isn't the verb's own: the plural's, on a
# verb that ends in yāʾ (ٱمۡشُواْ, from يَمۡشِي), or a noun's case (ٱبۡنُ).
NOT_DAMMA = ('ٱمش', 'ٱقض', 'ٱبن', 'ٱمض', 'ٱئت', 'ٱسم', 'ٱمرؤ', 'ٱثن')
# A lām of the word's own, not the article's: ٱلۡتَقَى, ٱلۡتَفَّتِ.
OWN_LAM = ('ٱلتق', 'ٱلتف', 'ٱلتم')


def start_vowel(word):
    """The vowel [word] (from its waṣl) is begun with; None: more than a
    vowel changes (ٱئۡتُونِي is begun إِيتُونِي)."""
    us = units(word, 0, len(word))
    letters = 'ٱ' + ''.join(word[a] for a, _ in us[1:])
    if letters[1] == 'ل' and not (letters.startswith(OWN_LAM) and any(c in SUKUN for c in word[us[1][0]:us[1][1]])):
        return FATHA
    if letters[1] in 'ئؤ' or any(c in HAMZA for c in word[us[1][0]:us[1][1]]):
        return None
    third = us[1] if SHADDAH in word[us[1][0]:us[1][1]] else us[2]
    if 'ُ' in word[third[0]:third[1]] and not letters.startswith(NOT_DAMMA):
        return DAMMA
    return KASRA


def start_places(text, words, indopak=False):
    """[(word's index, its alif)] where a reader may begin on a waṣl."""
    out = []
    for k, (a, b) in enumerate(words):
        if k and not any(c in STOP for c in text[slice(*words[k - 1])]):
            continue
        us = units(text, a, b)
        x, e = us[0]
        # (The Indo-Pak text mostly writes the vowel there itself.)
        if text[x] == ('ا' if indopak else 'ٱ') and not (
                indopak and any(unicodedata.category(c) == 'Mn' for c in text[x + 1:e])):
            out.append((k, x))
    return out

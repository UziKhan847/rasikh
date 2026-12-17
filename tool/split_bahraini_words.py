"""Divides 13:37's بعدما again in the Bahrainy muṣḥaf's atlases (p. 254).

The source files have it as one word, w8, as the Madani prints do. But this
print ends a line with بعد and begins the next with ما, so as one word its box
is both lines, whole. Here it's w8 and w9, as the app's text has it, and the
words after it are one up. Only the manifests change: both are cut from the
same picture.

    python3 tool/split_bahraini_words.py [assets/quran/bahraini]

Safe to run again. Then: python3 tool/gen_print_layout.py bahraini
(needs Pillow and numpy.)
"""
import struct
import sys

import numpy as np
from PIL import Image

PAGE, SURAH, VERSE, WORD, WORDS = 254, 13, 37, 8, 19


def split(root, tier):
    path = f'{root}/{tier}/mushaf_manifest.bin'
    d = bytearray(open(path, 'rb').read())
    page_entry, = struct.unpack_from('<H', d, 6)
    page_count, rec_count = struct.unpack_from('<II', d, 8)
    shared_count, shared_entry, _, rec_size = struct.unpack_from('<HHHH', d, 20)
    table = 32 + shared_count * shared_entry
    records = table + page_count * page_entry
    entries = [table + p * page_entry for p in range(page_count)]
    at = next(e for e in entries if struct.unpack_from('<H', d, e + 6)[0] == PAGE)
    first, n = struct.unpack_from('<IH', d, at)
    mine = {}
    for k in range(n):
        o = records + (first + k) * rec_size
        id_, = struct.unpack_from('<I', d, o)
        if (id_ & 127, id_ >> 7 & 511, id_ >> 16 & 15) == (SURAH, VERSE, 0):
            mine[id_ >> 20] = o
    if len(mine) == WORDS + 1:
        print(f'{tier}: already two words')
        return
    assert sorted(mine) == list(range(1, WORDS + 1)), sorted(mine)
    o = mine[WORD]
    id_, left, top, w, h, sx, sy = struct.unpack_from('<IHHHHHH', d, o)
    image = np.array(Image.open(f'{root}/{tier}/pages/{PAGE}.webp').convert('RGBA'))
    ink = image[sy:sy + h, sx:sx + w, 3] > 0

    def part(x0, x1):
        ys, xs = np.nonzero(ink[:, x0:x1])
        a, b = max(x0 + xs.min() - 1, 0), min(x0 + xs.max() + 2, w)
        t, u = max(ys.min() - 1, 0), min(ys.max() + 2, h)
        return left + a, top + t, b - a, u - t, sx + a, sy + t

    # بعد at the left end of the upper line, ما at the right end of the lower.
    baad, ma = part(0, w // 2), part(w // 2, w)
    assert baad[1] + baad[3] < ma[1] + ma[3] and baad[2] < w / 4 and ma[2] < w / 4
    for i in range(WORD + 1, WORDS + 1):
        old, = struct.unpack_from('<I', d, mine[i])
        struct.pack_into('<I', d, mine[i], old + (1 << 20))
    struct.pack_into('<HHHHHH', d, o + 4, *baad)
    new = bytearray(d[o:o + rec_size])
    struct.pack_into('<IHHHHHH', new, 0, id_ + (1 << 20), *ma)
    struct.pack_into('<I', d, 12, rec_count + 1)
    struct.pack_into('<H', d, at + 4, n + 1)
    for e in entries:
        f, = struct.unpack_from('<I', d, e)
        if f > first:
            struct.pack_into('<I', d, e, f + 1)
    d[o + rec_size:o + rec_size] = new
    open(path, 'wb').write(d)
    print(f'{tier}: بعد {baad[:4]}, ما {ma[:4]}')


if __name__ == '__main__':
    root = sys.argv[1] if len(sys.argv) > 1 else 'assets/quran/bahraini'
    for tier in ('high', 'low'):
        split(root, tier)

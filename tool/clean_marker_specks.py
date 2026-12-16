"""Removes what's left of the old āyah rings from the Bahrainy muṣḥaf's atlases.

The print's ring was replaced by one marker shape, and a few pieces of the old
one's tips stayed behind, filed under the word beside it: a small stroke just
under (or over) a marker. They're wiped from the page atlases of both tiers, and
each word's box is made to fit what's left of it.

    python3 tool/clean_marker_specks.py [assets/quran/bahraini]

Safe to run again. Then: python3 tool/gen_print_layout.py bahraini
(needs Pillow and numpy.)
"""
import struct
import sys

import numpy as np
from PIL import Image

KIND_MARKER = 3


def pieces(a):
    """Each joined piece of the mask [a]: its pixels."""
    h, w = a.shape
    seen = ~a
    out = []
    for y, x in zip(*np.nonzero(a)):
        if seen[y, x]:
            continue
        seen[y, x] = True
        todo, piece = [(y, x)], []
        while todo:
            r, c = todo.pop()
            piece.append((r, c))
            for u in range(max(r - 1, 0), min(r + 2, h)):
                for v in range(max(c - 1, 0), min(c + 2, w)):
                    if not seen[u, v]:
                        seen[u, v] = True
                        todo.append((u, v))
        out.append(np.array(piece))
    return out


def clean(root, tier):
    path = f'{root}/{tier}/mushaf_manifest.bin'
    d = bytearray(open(path, 'rb').read())
    page_entry, = struct.unpack_from('<H', d, 6)
    page_count, rec_count = struct.unpack_from('<II', d, 8)
    shared_count, shared_entry, inst_size, rec_size = struct.unpack_from('<HHHH', d, 20)
    shared = [struct.unpack_from('<HHHHB', d, 32 + i * shared_entry) for i in range(shared_count)]
    table = 32 + shared_count * shared_entry
    records = table + page_count * page_entry
    instances = records + rec_count * rec_size
    found = []
    for p in range(page_count):
        first, n, num, _, _, _, _, first_i, n_i, _ = struct.unpack_from(
            '<IHHHHHHIHH', d, table + p * page_entry)
        markers = []
        for k in range(n_i):
            _, s, scale, x, y = struct.unpack_from('<IHHhh', d, instances + (first_i + k) * inst_size)
            if shared[s][4] == KIND_MARKER:
                z = scale / 32768
                markers.append((x / 4, y / 4, shared[s][2] * z, shared[s][3] * z))
        file = f'{root}/{tier}/pages/{num}.webp'
        image = None
        dirty = False
        for k in range(n):
            o = records + (first + k) * rec_size
            id_, left, top, w, h, sx, sy = struct.unpack_from('<IHHHHHH', d, o)
            near = [m for m in markers if left < m[0] + m[2] and left + w > m[0]
                    and top < m[1] + m[3] and top + h > m[1]]
            if not near:
                continue
            if image is None:
                image = np.array(Image.open(file).convert('RGBA'))
            cut = image[sy:sy + h, sx:sx + w]
            for piece in pieces(cut[:, :, 3] > 0):
                y0, x0 = piece.min(0)
                y1, x1 = piece.max(0) + 1
                cx, cy = left + (x0 + x1) / 2, top + (y0 + y1) / 2
                for mx, my, mw, mh in near:
                    # By the marker's tip, above or below, and small.
                    if (abs(cx - mx - mw / 2) < mw * .2 and x1 - x0 < mw * .4
                            and y1 - y0 < mh * .2
                            and (-mh * .05 < cy - my < mh * .07
                                 or mh * .92 < cy - my < mh * 1.05)):
                        cut[piece[:, 0], piece[:, 1]] = 0
                        dirty = True
                        found.append((num, id_ & 127, id_ >> 7 & 511, id_ >> 16 & 15, id_ >> 20))
                        ys, xs = np.nonzero(cut[:, :, 3])
                        a, b = max(xs.min() - 1, 0), min(xs.max() + 2, w)
                        t, u = max(ys.min() - 1, 0), min(ys.max() + 2, h)
                        struct.pack_into('<HHHHHH', d, o + 4, left + a, top + t, b - a, u - t, sx + a, sy + t)
                        break
        if dirty:
            Image.fromarray(image).save(file, lossless=True, quality=100, method=6, exact=False)
    if found:
        open(path, 'wb').write(d)
    print(f'{tier}: {len(found)} specks', found)


if __name__ == '__main__':
    root = sys.argv[1] if len(sys.argv) > 1 else 'assets/quran/bahraini'
    for tier in ('high', 'low'):
        clean(root, tier)

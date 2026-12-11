#!/usr/bin/env python3
"""The Indo-Pak print (13 lines) from its cleaned scan's atlases: the set the
app reads, MUSF v4 (lib/data/original/mushaf_manifest_format.dart).

    python3 tool/indopak_print/gen_indopak_print.py SRC OUT

SRC: the folder with high/ from IndoPak_scan_atlas_high.zip (docs/
indo_pak_refined.zip), that is high/{atlas,pages,sprites.json}. OUT gets

    high/ and low/   mushaf_manifest.bin, shared.webp, pages/N.webp,
                     atlas_info.json
    indopak_elements.json   every element's id, group and box (for
                            tool/gen_indopak_layout.py, not the pack)

Then move OUT's files into assets/quran/indopak_print and run
tool/gen_indopak_layout.py, which writes pages.json from the elements.

  * The page's own sprites (Page_N.json's paths with sprite "own") are its
    records, 1:1, each in its element's group (its layer).
  * The ornaments (the āyah ring and its digits, the page frame and rules,
    the sūrah header's pieces, the opening pages' design, the page
    numbers) are shared: ornaments.webp is shared.webp, and each draw is an
    instance with its turn (a quarter turn for a frame's side).
  * The last page's closing duʿāʾ (and its "tammat bil-khayr" line) stands
    under the last sūrah: it goes with the lines (the surah group), so the
    page has it without its margins too.
  * Low (0.72 of the page's px) is made from high: each element's sprites
    drawn together, scaled down, cut up as high's are (a big sprite with
    little ink, into 128-texel tiles). Its shared atlas is high's, drawn at
    0.72.
"""
import json
import math
import os
import pickle
import shutil
import struct
import sys
from concurrent.futures import ProcessPoolExecutor

import numpy as np
from PIL import Image

TIERS = {'high': 1.0, 'low': 0.72}
GROUPS = ['text', 'surah', 'margin', 'header', 'footer', 'border']
G = {g: i for i, g in enumerate(GROUPS)}
DRAW_ORDER = ['border', 'surah', 'text', 'margin', 'header', 'footer']
# Shared kinds (SharedKind).
K_BORDER, K_FRAME, K_DIGIT, K_PAGEFRAME = 0, 3, 4, 8
# The last page's duʿāʾ: its text block and its line's long stroke.
WITH_LINES = {(847, 'pg848TX'), (847, 'pg848DC')}
ATLAS_W = 2048
ALPHA_LEVELS = 12
TILE = 128


def group_of(page, el):
    if (page, el['id'].split('_')[0]) in WITH_LINES:
        return G['surah']
    return G[el['layer']]


def kind_of(layer, key):
    if layer == 'text':
        if key == 'ring':
            return K_FRAME, 0
        if key.startswith('ringdigit'):
            return K_DIGIT, int(key[len('ringdigit'):])
    if layer in ('header', 'footer') and key[4:9] == 'digit':
        return K_DIGIT, int(key[9:])
    if layer == 'surah':
        return K_BORDER, 0
    if layer == 'border':
        return K_PAGEFRAME, 0
    sys.exit(f'an ornament {key!r} in {layer}')


def camel(k):
    head, *rest = k.split('-')
    return head + ''.join(w.title() for w in rest)


def turned_box(rect, rst):
    """A draw's box on the page: left, top, right, bottom."""
    _, _, w, h = rect
    c, s, tx, ty = rst
    xs = [tx + c * u - s * v for u, v in ((0, 0), (w, 0), (0, h), (w, h))]
    ys = [ty + s * u + c * v for u, v in ((0, 0), (w, 0), (0, h), (w, h))]
    return min(xs), min(ys), max(xs), max(ys)


# ── writing ──


def write_musf(path, shared, shared_wh, pages):
    """pages: [(num, aw, ah, pw, ph, records, instances)] in order."""
    recs = sum(len(p[5]) for p in pages)
    insts = sum(len(p[6]) for p in pages)
    # ids, page size, shared, layers, groups.
    flags = 0b11111
    out = bytearray()
    out += struct.pack('<IBBHIII', 0x4D555346, 4, flags, 24, len(pages), recs, insts)
    out += struct.pack('<HHHHHH', len(shared), 20, 16, 18, *shared_wh)
    for rect, kind, value in shared:
        # (f32: a cut rule's, a frame piece's rect is to a fraction.)
        out += struct.pack('<ffffBBBB', *rect, kind, value, 0, 0)
    fr = fi = 0
    for num, aw, ah, pw, ph, rr, ii in pages:
        out += struct.pack('<IHHHHHHIHH', fr, len(rr), num, aw, ah, pw, ph, fi, len(ii), 0)
        fr += len(rr)
        fi += len(ii)
    for p in pages:
        for r in p[5]:
            out += struct.pack('<IHHHHHHBB', *r)
    for p in pages:
        for i, sh, c, s, x, y, g in p[6]:
            out += struct.pack('<IHhhhhBB', i, sh, round(c * 16384), round(s * 16384),
                               round(x * 4), round(y * 4), g, 0)
    with open(path, 'wb') as f:
        f.write(out)


def shelf_pack(sizes, width=ATLAS_W):
    """Places (w, h) boxes in rows, a texel apart: their (x, y), the atlas'
    size."""
    order = sorted(range(len(sizes)), key=lambda i: -sizes[i][1])
    pos = [None] * len(sizes)
    x = y = row = wmax = 0
    for i in order:
        w, h = sizes[i]
        if x + w > width:
            x, y, row = 0, y + row + 1, 0
        pos[i] = (x, y)
        x += w + 1
        wmax = max(wmax, x - 1)
        row = max(row, h)
    return pos, (max(1, wmax), max(1, y + row))


def save_atlas(path, alpha):
    rgba = np.zeros(alpha.shape + (4,), np.uint8)
    rgba[..., 3] = alpha
    Image.fromarray(rgba, 'RGBA').save(path, 'WEBP', lossless=True, method=6, quality=100)


def quantize(a):
    step = 255 / (ALPHA_LEVELS - 1)
    return (np.round(a / step) * step).clip(0, 255).astype(np.uint8)


# ── one page ──


def own_paths(el):
    return [p for p in el['paths'] if p['sprite'] == 'own']


def low_sprites(alpha, el, k):
    """An element's own sprites at k: [(left, top, array)], in low px."""
    paths = own_paths(el)
    x0 = min(p['rst'][2] for p in paths)
    y0 = min(p['rst'][3] for p in paths)
    x1 = max(p['rst'][2] + p['rect'][2] for p in paths)
    y1 = max(p['rst'][3] + p['rect'][3] for p in paths)
    pad = 3
    w, h = int(x1 - x0) + 2 * pad, int(y1 - y0) + 2 * pad
    canvas = np.zeros((h, w), np.uint8)
    for p in paths:
        sx, sy, sw, sh = p['rect']
        dx, dy = int(p['rst'][2] - x0) + pad, int(p['rst'][3] - y0) + pad
        np.maximum(canvas[dy:dy + sh, dx:dx + sw], alpha[sy:sy + sh, sx:sx + sw],
                   out=canvas[dy:dy + sh, dx:dx + sw])
    # Onto low's pixel grid: its first whole texel inside the canvas (the
    # padding has no ink to lose).
    ox, oy = (x0 - pad) * k, (y0 - pad) * k
    L, T = math.ceil(ox), math.ceil(oy)
    fx, fy = L - ox, T - oy
    W, H = math.floor(w * k - fx), math.floor(h * k - fy)
    img = Image.fromarray(canvas, 'L').resize(
        (W, H), Image.Resampling.LANCZOS,
        box=(fx / k, fy / k, (fx + W) / k, (fy + H) / k))
    a = quantize(np.asarray(img, np.float32))
    ys, xs = np.nonzero(a)
    if len(xs) == 0:
        return []
    ax0, ax1, ay0, ay1 = xs.min(), xs.max() + 1, ys.min(), ys.max() + 1
    a = a[ay0:ay1, ax0:ax1]
    L, T = L + ax0, T + ay0
    hh, ww = a.shape
    if ww * hh <= 65536 or np.count_nonzero(a) / (ww * hh) >= 0.35:
        return [(L, T, a)]
    out = []
    for ty in range(0, hh, TILE):
        for tx in range(0, ww, TILE):
            t = a[ty:ty + TILE, tx:tx + TILE]
            if t.any():
                out.append((L + tx, T + ty, t))
    return out


def build_page(args):
    src, out, n = args
    d = json.load(open(f'{src}/high/pages/Page_{n}.json'))
    page = n
    els = sorted(d['elements'], key=lambda e: DRAW_ORDER.index(e['layer']))
    for e in els:
        e['group'] = group_of(page, e)
    W, H = d['size']
    own_atlas = f'{src}/high/atlas/page_{n}.webp'
    result = {}
    # Every element (for the layout).
    info = []
    for e in d['elements']:
        boxes = [turned_box(p['rect'], p['rst']) for p in e['paths']]
        entry = {'id': e['id'], 'packed': e['packed'], 'type': e['type'], 'group': e['layer'],
                 'bbox': [round(min(b[0] for b in boxes), 1), round(min(b[1] for b in boxes), 1),
                          round(max(b[2] for b in boxes), 1), round(max(b[3] for b in boxes), 1)]
                 if boxes else None}
        for key, v in e['attrs'].items():
            entry[camel(key)] = v
        info.append(entry)
    dropped = 0
    for tier, k in TIERS.items():
        pw, ph = round(W * k), round(H * k)
        instances = []
        for e in els:
            for p in e['paths']:
                if p['sprite'] == 'own':
                    continue
                c, s, tx, ty = p['rst']
                instances.append((e['packed'], (tuple(p['rect']), *kind_of(e['layer'], p['sprite'])),
                                  c * k, s * k, tx * k, ty * k, e['group']))
        records = []
        if tier == 'high':
            shutil.copyfile(own_atlas, f'{out}/high/pages/{n}.webp')
            aw, ah = Image.open(own_atlas).size
            for e in els:
                for p in own_paths(e):
                    x, y, w, h = p['rect']
                    L, T = int(p['rst'][2]), int(p['rst'][3])
                    if L < 0 or T < 0 or L + w > pw or T + h > ph:
                        dropped += 1  # (off the page: page 68's shifted header)
                        continue
                    records.append((e['packed'], L, T, w, h, x, y, 0, e['group']))
        else:
            alpha = np.asarray(Image.open(own_atlas).getchannel('A'))
            parts = []
            for e in els:
                if own_paths(e):
                    for L, T, a in low_sprites(alpha, e, k):
                        if L < 0 or T < 0 or L + a.shape[1] > pw or T + a.shape[0] > ph:
                            continue
                        parts.append((e, L, T, a))
            pos, (aw, ah) = shelf_pack([(a.shape[1], a.shape[0]) for _, _, _, a in parts])
            atlas = np.zeros((ah, aw), np.uint8)
            for (e, L, T, a), (x, y) in zip(parts, pos):
                atlas[y:y + a.shape[0], x:x + a.shape[1]] = a
                records.append((e['packed'], L, T, a.shape[1], a.shape[0], x, y, 0, e['group']))
            save_atlas(f'{out}/low/pages/{n}.webp', atlas)
        result[tier] = (n, aw, ah, pw, ph, records, instances)
    return n, result, info, dropped


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    src, out = sys.argv[1], sys.argv[2]
    sprites = json.load(open(f'{src}/high/sprites.json'))
    if sprites['scale'] != 1.0:
        sys.exit('SRC/high is not the 1.0 tier')
    nums = sorted(int(f[5:-5]) for f in os.listdir(f'{src}/high/pages') if f.startswith('Page_'))
    if nums != list(range(1, len(nums) + 1)):
        sys.exit('pages missing')
    for tier in TIERS:
        os.makedirs(f'{out}/{tier}/pages', exist_ok=True)
        shutil.copyfile(f'{src}/high/atlas/ornaments.webp', f'{out}/{tier}/shared.webp')
    shared_wh = Image.open(f'{src}/high/atlas/ornaments.webp').size

    # (The pages, once made, kept: the manifests can be written again.)
    cache = f'{out}/.pages.pickle'
    if os.path.exists(cache):
        pages, elements, dropped = pickle.load(open(cache, 'rb'))
    else:
        pages, elements, dropped = {}, [], 0
        with ProcessPoolExecutor(max(1, (os.cpu_count() or 2) - 2)) as ex:
            for n, result, info, dr in ex.map(build_page, [(src, out, n) for n in nums], chunksize=4):
                pages[n] = result
                dropped += dr
                elements.append((n, info))
                if n % 50 == 0:
                    print(f'page {n}', flush=True)
        pickle.dump((pages, elements, dropped), open(cache, 'wb'))

    # One shared table for both tiers (the same atlas).
    table, index = [], {}
    for n in nums:
        for tier in TIERS:
            num, aw, ah, pw, ph, rr, ii = pages[n][tier]
            out_ii = []
            for pid, key, c, s, x, y, g in ii:
                if key not in index:
                    index[key] = len(table)
                    table.append(key)
                out_ii.append((pid, index[key], c, s, x, y, g))
            pages[n][tier] = (num, aw, ah, pw, ph, rr, out_ii)
    if len(table) > 65535:
        sys.exit('too many shared sprites')
    for tier, k in TIERS.items():
        ps = [pages[n][tier] for n in nums]
        write_musf(f'{out}/{tier}/mushaf_manifest.bin', table, shared_wh, ps)
        by_group = {g: 0 for g in GROUPS}
        for p in ps:
            for r in p[5]:
                by_group[GROUPS[r[8]]] += 1
        json.dump({
            'edition': 'IndoPak (cleaned scan atlases, 847 file pages)',
            'tier': tier,
            'texelsPerPagePx': k,
            'pageSizePagePx': [2125, 3036],
            'pages': len(ps),
            'printedPage': 'page + 1',
            'manifestVersion': 4,
            'flags': 'ids, page size, shared (turned), layers (all 0 = ink), groups',
            'pageSprites': sum(len(p[5]) for p in ps),
            'sharedSprites': len(table),
            'instances': sum(len(p[6]) for p in ps),
            'groups': GROUPS,
            'spritesByGroup': by_group,
            'shared': 'shared.webp (the source\'s ornaments.webp, at 1.0 in both tiers)',
            'withLines': sorted(f'p.{p} {i}' for p, i in WITH_LINES),
        }, open(f'{out}/{tier}/atlas_info.json', 'w'), indent=1)

    groups_of = {}
    for n, info in sorted(elements):
        bounds = {}
        for e in info:
            b = e['bbox']
            if b is None:
                continue
            g = bounds.get(e['group'])
            bounds[e['group']] = b if g is None else [min(g[0], b[0]), min(g[1], b[1]),
                                                      max(g[2], b[2]), max(g[3], b[3])]
        groups_of[n] = {'page': n, 'printedPage': n + 1, 'size': [2125, 3036],
                        'groupBounds': bounds, 'elements': [e for e in info if e['bbox'] is not None]}
    json.dump({'size': [2125, 3036], 'groups': GROUPS,
               'note': 'page = file page (Page_N.json); printedPage = page + 1; bbox in page px '
                       '[x0, y0, x1, y1]; group = the element\'s layer',
               'pages': [groups_of[n] for n in nums]},
              open(f'{out}/indopak_elements.json', 'w'), ensure_ascii=False, separators=(',', ':'))
    print(f'{len(nums)} pages; {len(table)} shared sprites; {dropped} sprites off the page dropped')


if __name__ == '__main__':
    main()

#!/usr/bin/env python3
"""The Indo-Pak print with its ornaments shared: each repeated shape stored
once, in <tier>/shared.webp, and placed on the pages as instances.

  * the āyah circle (one ring) and each āyah number (one per number, the
    print's own handwriting, from its tidiest circle);
  * the sūrah banner's frame (docs/indo_pak_surah_header.svg);
  * the page's frame, in four strips (so it fits each page's box), and the
    rule between two lines, placed where the page's own are.

What a shared shape doesn't cover stays on the page (a banner's āyāt and
rukūʿ counts, a frame's odd mark). The handwritten text stays as it was.

  python3 tool/indopak_shared/gen_indopak_shared.py \\
      assets/quran/indopak_print build/indopak_print_v2 \\
      --zip docs/indo_pak.zip --header docs/indo_pak_surah_header.svg

Then check build/indopak_print_v2 and move it into place (pages.json and
indopak_elements.json are copied over unchanged).
"""
import argparse
import io
import json
import os
import re
import shutil
import statistics as st
import struct
import sys
from concurrent.futures import ProcessPoolExecutor

import cairosvg
import cv2
import numpy as np
from PIL import Image

sys.path.insert(0, os.path.dirname(__file__))
from svgparts import Pages, quantize, render, subpaths  # noqa: E402

TIERS = {'high': 1.0, 'low': 0.72}
# Shared kinds (lib/data/original/mushaf_manifest_format.dart SharedKind).
K_BORDER, K_FRAME, K_NUMBER, K_PAGEFRAME = 0, 3, 7, 8
TYPE_VERSE_END, TYPE_BANNER, TYPE_NAME, TYPE_PAGE = 1, 6, 7, 13
G_TEXT, G_SURAH, G_BORDER = 0, 1, 5
ATLAS_W = 2048

# ── the manifest (MUSF v3) ──


class Musf:
    def __init__(self, path):
        b = self.b = open(path, 'rb').read()
        self.flags = b[5]
        self.pe, = struct.unpack_from('<H', b, 6)
        self.pc, self.rc, self.ic = struct.unpack_from('<III', b, 8)
        self.sc, self.se, self.isz, self.rs = struct.unpack_from('<HHHH', b, 20)
        self.pt = 32 + self.sc * self.se
        self.rec = self.pt + self.pc * self.pe
        self.pages = {}
        for i in range(self.pc):
            t = self.pt + i * self.pe
            fr, n, num, aw, ah, pw, ph = struct.unpack_from('<IHHHHHH', b, t)
            self.pages[num] = dict(first=fr, n=n, pw=pw, ph=ph)

    def records(self, num):
        p = self.pages[num]
        out = []
        for k in range(p['n']):
            o = self.rec + (p['first'] + k) * self.rs
            i, l, t, w, h, sx, sy = struct.unpack_from('<IHHHHHH', self.b, o)
            out.append(dict(id=i, l=l, t=t, w=w, h=h, sx=sx, sy=sy,
                            layer=self.b[o + 16], group=self.b[o + 17]))
        return out


def write_musf(path, flags, shared, shared_wh, pages):
    """pages: [(num, aw, ah, pw, ph, records, instances)] in order."""
    recs = sum(len(p[5]) for p in pages)
    insts = sum(len(p[6]) for p in pages)
    out = bytearray()
    out += struct.pack('<IBBHIII', 0x4D555346, 3, flags, 24, len(pages), recs, insts)
    out += struct.pack('<HHHHHH', len(shared), 12, 12, 18, *shared_wh)
    for s in shared:
        out += struct.pack('<HHHHBBH', s['x'], s['y'], s['w'], s['h'], s['kind'], s['value'], 0)
    fr = fi = 0
    for num, aw, ah, pw, ph, rr, ii in pages:
        out += struct.pack('<IHHHHHHIHH', fr, len(rr), num, aw, ah, pw, ph, fi, len(ii), 0)
        fr += len(rr)
        fi += len(ii)
    for p in pages:
        for r in p[5]:
            out += struct.pack('<IHHHHHHBB', r['id'], r['l'], r['t'], r['w'], r['h'],
                               r['sx'], r['sy'], r['layer'], r['group'])
    for p in pages:
        for q in p[6]:
            out += struct.pack('<IHHhh', q['id'], q['shared'],
                               min(65535, round(q['scale'] * 32768)),
                               round(q['x'] * 4), round(q['y'] * 4))
    open(path, 'wb').write(out)


def shelf_pack(sizes, width=ATLAS_W):
    """Places (w, h) boxes in rows: their (x, y) and the atlas' height."""
    order = sorted(range(len(sizes)), key=lambda i: -sizes[i][1])
    pos = [None] * len(sizes)
    x = y = row = 0
    for i in order:
        w, h = sizes[i]
        if x + w > width:
            x, y, row = 0, y + row + 1, 0
        pos[i] = (x, y)
        x += w + 1
        row = max(row, h)
    return pos, max(1, y + row)


def save_atlas(path, alpha):
    rgba = np.zeros(alpha.shape + (4,), np.uint8)
    rgba[..., 3] = alpha
    Image.fromarray(rgba, 'RGBA').save(path, 'WEBP', lossless=True, method=6, quality=100)

# ── the shapes ──


def marker_parts(d):
    """An āyah marker's path: (ring sub-paths, number sub-paths, centre, radius);
    None if it doesn't split cleanly."""
    sp = subpaths(d)
    x0 = min(b[0] for _, b in sp); y0 = min(b[1] for _, b in sp)
    x1 = max(b[2] for _, b in sp); y1 = max(b[3] for _, b in sp)
    cx, cy, r = (x0 + x1) / 2, (y0 + y1) / 2, max(x1 - x0, y1 - y0) / 2
    ring, num = [], []
    for p, b in sp:
        bx, by = (b[0] + b[2]) / 2 - cx, (b[1] + b[3]) / 2 - cy
        size = max(b[2] - b[0], b[3] - b[1]) / r
        if size < 1.2 and (bx * bx + by * by) ** .5 < .6 * r:
            num.append((p, b))
        else:
            ring.append((p, b))
    if not num or len(ring) < 3:
        return None
    return [p for p, _ in ring], [p for p, _ in num], (cx, cy), r, \
        (min(b[0] for _, b in num), min(b[1] for _, b in num),
         max(b[2] for _, b in num), max(b[3] for _, b in num))


def analyse(pages_svg, elements):
    """The shapes to share, in the print's page px: the ring, each number,
    the page frame."""
    markers = []  # (page, packed, parts)
    for pg in elements['pages']:
        p = pg['page']
        ids = {e['packed'] for e in pg['elements'] if e['type'] == 'verseEnd'}
        if not ids:
            continue
        els = pages_svg.elements(p)
        for i in ids:
            parts = marker_parts(els[i]['d']) if i in els else None
            if parts:
                markers.append((p, i, parts))
    radii = [m[2][3] for m in markers]
    r_med = st.median(radii)
    tidy = sorted(markers, key=lambda m: abs(m[2][3] - r_med))
    ring = tidy[0][2]
    numbers = {}
    for p, i, parts in tidy:
        n = (i >> 7) & 0x1FF
        numbers.setdefault(n, parts)
    # The frame: a page without banners, its box the commonest.
    cand = []
    for pg in elements['pages']:
        if pg['page'] < 3 or any(e['group'] == 'surah' for e in pg['elements']):
            continue
        b = next(e for e in pg['elements'] if e['kind'] == 'border' and e['group'] == 'border')
        cand.append((pg['page'], b['bbox'], b['packed']))
    mw = st.median(b[2] - b[0] for _, b, _ in cand)
    mh = st.median(b[3] - b[1] for _, b, _ in cand)
    fp, fbox, fid = min(cand, key=lambda c: abs(c[1][2] - c[1][0] - mw) + abs(c[1][3] - c[1][1] - mh))
    frame_d = pages_svg.elements(fp)[fid]['d']
    return dict(ring=ring, numbers=numbers, frame=(fp, fbox, frame_d), r_med=r_med,
                markers={(p, i): parts for p, i, parts in markers})


def rules_of(alpha, x0, x1):
    """The rows of [alpha] where a rule runs between x0 and x1: (centre y,
    thickness) each."""
    inner = alpha[:, x0:x1] > 100
    cover = inner.mean(1)
    rows = cover > .25
    out = []
    y = 0
    h = len(rows)
    while y < h:
        if rows[y]:
            s = y
            while y < h and rows[y]:
                y += 1
            w = cover[s:y]
            c = float((np.arange(s, y) * w).sum() / w.sum())
            out.append((c, y - s))
        y += 1
    return out


def frame_strips(frame_alpha):
    """The frame cut in four, the rules taken out: (top, bottom, left, right)
    as (alpha, x, y) in the frame's own px, plus the inner box and the rule
    thickness."""
    a = frame_alpha.copy()
    h, w = a.shape
    mid = a[h // 2 - 200:h // 2 + 200]
    cols = (mid > 100).mean(0)
    # The side bands: from each edge to the last column with ink in most rows.
    left = 0
    while left < w // 4 and (cols[left] > .02 or left < 8):
        left += 1
    right = w - 1
    while right > w * 3 // 4 and (cols[right] > .02 or right > w - 9):
        right -= 1
    rows = (a[:, left + 20:right - 20] > 100).mean(1)
    top = 0
    while top < h // 8 and (rows[top] > .02 or top < 8):
        top += 1
    bottom = h - 1
    while bottom > h * 7 // 8 and (rows[bottom] > .02 or bottom > h - 9):
        bottom -= 1
    rules = rules_of(a[top:bottom], left + 20, right - 20)
    for c, t in rules:
        y = top + round(c)
        a[max(top, y - t - 2):min(bottom, y + t + 3), left:right + 1] = 0
    thick = st.median(t for _, t in rules) if rules else 3
    strips = (
        (a[:top, :], 0, 0),
        (a[bottom + 1:, :], 0, bottom + 1),
        (a[top:bottom + 1, :left], 0, top),
        (a[top:bottom + 1, right + 1:], right + 1, top),
    )
    return strips, (left, top, right, bottom), thick


def rule_sprite(width, thick, scale):
    """A straight rule [width] long, [thick] thick (page px), at [scale]."""
    w = max(1, round(width * scale))
    t = thick * scale
    h = int(np.ceil(t)) + 2
    a = np.zeros((h, w), np.float32)
    ys = np.arange(h) + .5
    c = h / 2
    cov = np.clip(t / 2 - np.abs(ys - c) + .5, 0, 1)
    a[:] = cov[:, None]
    return quantize((a * 255).astype(np.uint8))


def header_alpha(header_svg, scale):
    src = open(header_svg).read()
    d = re.search(r' d="([^"]+)"', src).group(1)
    m = re.search(r'width="([\d.]+)"\s+height="([\d.]+)"', src)
    w, h = float(m.group(1)), float(m.group(2))
    W, H = int(np.ceil(w * scale)), int(np.ceil(h * scale))
    svg = (f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}">'
           f'<g transform="scale({scale})"><path d="{d}" fill="#000"/></g></svg>')
    png = cairosvg.svg2png(bytestring=svg.encode())
    return quantize(np.array(Image.open(io.BytesIO(png)).convert('RGBA'))[..., 3]), w

# ── one page ──


def assemble(records, atlas, box):
    """[records]' pixels on a canvas the size of [box] (x0, y0, x1, y1)."""
    x0, y0, x1, y1 = box
    c = np.zeros((y1 - y0, x1 - x0), np.uint8)
    for r in records:
        tile = atlas[r['sy']:r['sy'] + r['h'], r['sx']:r['sx'] + r['w']]
        ty, tx = r['t'] - y0, r['l'] - x0
        np.maximum(c[ty:ty + r['h'], tx:tx + r['w']], tile, out=c[ty:ty + r['h'], tx:tx + r['w']])
    return c


def stamp(canvas, sprite, x, y, scale):
    """[sprite] drawn on [canvas] at (x, y), [scale]d (canvas px)."""
    if abs(scale - 1) > 1e-3:
        h, w = sprite.shape
        sprite = cv2.resize(sprite, (max(1, round(w * scale)), max(1, round(h * scale))),
                            interpolation=cv2.INTER_LINEAR)
    h, w = sprite.shape
    x, y = round(x), round(y)
    H, W = canvas.shape
    a0, b0 = max(0, x), max(0, y)
    a1, b1 = min(W, x + w), min(H, y + h)
    if a1 <= a0 or b1 <= b0:
        return
    np.maximum(canvas[b0:b1, a0:a1], sprite[b0 - y:b1 - y, a0 - x:a1 - x], out=canvas[b0:b1, a0:a1])


def fit_banner(orig, ox, oy, header, scale0):
    """Where the shared banner [header] (its alpha) best lies on a banner's
    own ink [orig] (whose top-left is (ox, oy)), near [scale0]: (x, y,
    scale, how well, 0–1). The element's box can't say: a stray mark in it
    makes it taller or wider."""
    o = orig.astype(np.float32)
    best = None
    for k in range(-6, 7):
        s = scale0 * (1 + .003 * k)
        h, w = header.shape
        t = cv2.resize(header, (max(1, round(w * s)), max(1, round(h * s))),
                       interpolation=cv2.INTER_AREA).astype(np.float32)
        if t.shape[0] > o.shape[0] or t.shape[1] > o.shape[1]:
            continue
        r = cv2.matchTemplate(o, t, cv2.TM_CCOEFF_NORMED)
        _, v, _, (x, y) = cv2.minMaxLoc(r)
        if best is None or v > best[3]:
            best = (ox + x, oy + y, s, v)
    if best is None or best[3] >= BANNER_FIT:
        return best
    # A scan set a little askew (105's, half a degree) is still this banner:
    # the shared one goes straight where the tilted match puts it.
    s = best[2]
    t = cv2.resize(header, (max(1, round(header.shape[1] * s)), max(1, round(header.shape[0] * s))),
                   interpolation=cv2.INTER_AREA)
    for a in np.arange(-.6, .61, .05):
        if abs(a) < .025:
            continue
        m = cv2.getRotationMatrix2D((t.shape[1] / 2, t.shape[0] / 2), float(a), 1)
        tr = cv2.warpAffine(t, m, (t.shape[1], t.shape[0])).astype(np.float32)
        if tr.shape[0] > o.shape[0] or tr.shape[1] > o.shape[1]:
            continue
        r = cv2.matchTemplate(o, tr, cv2.TM_CCOEFF_NORMED)
        _, v, _, (x, y) = cv2.minMaxLoc(r)
        if v > best[3]:
            best = (ox + x, oy + y, s, v)
    return best


def name_without_banner(name, under, ts):
    """A sūrah's name without the banner's ornament its outline took in:
    each shape mostly on the banner [under] (a little off it, too) goes,
    and of the rest, what lies on the banner's own lines. None if nothing
    of it is the banner's."""
    ink = (under > 100).astype(np.uint8)
    k = max(3, round(9 * ts)) | 1
    near = cv2.dilate(ink, np.ones((k, k), np.uint8)) > 0
    solid = (name > 60).astype(np.uint8)
    n, lab, stats, _ = cv2.connectedComponentsWithStats(solid, connectivity=8)
    if n <= 1:
        return None
    on = np.zeros(n, np.int64)
    np.add.at(on, lab[near], 1)
    gone = np.zeros(n, bool)
    gone[1:] = on[1:] > .5 * stats[1:, 4]
    tight = cv2.dilate(ink, np.ones((3, 3), np.uint8)) > 0
    if not gone.any() and not (tight & (solid > 0)).any():
        return None
    out = name.copy()
    # Its faint edge with it.
    out[cv2.dilate(gone[lab].astype(np.uint8), np.ones((3, 3), np.uint8)) > 0] = 0
    out[tight] = 0
    return out


def leftover(orig, stamps, ts):
    """What of [orig] the [stamps] don't cover: [(alpha, x, y)] pieces worth
    keeping. A piece lying all along a stamp (the scan's line a little off
    the shared one) goes; one reaching away from it (a label) stays whole."""
    ink = (stamps > 30).astype(np.uint8)
    k = max(3, round(7 * ts)) | 1
    cover = cv2.dilate(ink, np.ones((k, k), np.uint8))
    rest = np.where(cover > 0, 0, orig).astype(np.uint8)
    solid = (rest > 120).astype(np.uint8)
    n, lab, stats, _ = cv2.connectedComponentsWithStats(solid, connectivity=8)
    if n <= 1:
        return []
    far = cv2.distanceTransform((1 - ink).astype(np.uint8), cv2.DIST_L2, 3)
    reach = np.zeros(n, np.float32)
    np.maximum.at(reach, lab.ravel(), far.ravel())
    keep_label = np.zeros(n, bool)
    min_area = 40 * ts * ts
    for c in range(1, n):
        x, y, w, h, area = stats[c]
        keep_label[c] = area >= min_area and min(w, h) >= 3 * ts and reach[c] > 13 * ts
    keep = keep_label[lab].astype(np.uint8)
    if not keep.any():
        return []
    grown = cv2.dilate(keep, np.ones((9, 9), np.uint8))
    # The marks around what's kept (dots, ḥarakāt) go with it.
    grown = np.where((rest > 0) & (cv2.dilate(keep, np.ones((25, 25), np.uint8)) > 0), 1, grown).astype(np.uint8)
    n, lab, stats, _ = cv2.connectedComponentsWithStats(grown, connectivity=8)
    out = []
    for c in range(1, n):
        x, y, w, h, _ = stats[c]
        piece = np.where(lab[y:y + h, x:x + w] == c, rest[y:y + h, x:x + w], 0).astype(np.uint8)
        if piece.max() > 0:
            out.append((piece, x, y))
    return out


def do_page(job):
    (num, tier, ts, src, out, page_els, plan) = job
    m = Musf(f'{src}/{tier}/mushaf_manifest.bin')
    recs = m.records(num)
    pw, ph = m.pages[num]['pw'], m.pages[num]['ph']
    atlas = np.array(Image.open(f'{src}/{tier}/pages/{num}.webp').convert('RGBA'))[..., 3]
    shared = plan['shared']
    instances, extra = [], []
    drop = set()
    by_id = {}
    for k, r in enumerate(recs):
        by_id.setdefault(r['id'], []).append(k)

    # The āyah circles: the ring, and the number in it.
    for e in page_els:
        if e['type'] != 'verseEnd':
            continue
        i = e['packed']
        parts = plan['markers'].get(i)
        n = (i >> 7) & 0x1FF
        if parts is None or n not in plan['numbers'] or i not in by_id:
            continue
        (cx, cy), r = parts
        rg = shared['ring']
        s = r / rg['r']
        instances.append(dict(id=i, shared=rg['index'], scale=s,
                              x=(cx - rg['cx'] * s) * ts, y=(cy - rg['cy'] * s) * ts))
        nb = shared['numbers'][n]
        s = r / nb['r']
        instances.append(dict(id=i, shared=nb['index'], scale=s,
                              x=(cx + nb['ox'] * s) * ts, y=(cy + nb['oy'] * s) * ts))
        drop.update(by_id[i])

    # The banners' frames, and the page's.
    stamps = []  # (shared key, x, y, scale) in tier px
    banners = [e for e in page_els if e['group'] == 'surah' and e['type'] == 'border']
    hd = shared['header']
    fitted = []
    for e in banners:
        if num < 3:
            # The opening pages' banners are drawn otherwise: their own kept.
            continue
        x0, y0, x1, y1 = e['bbox']
        ids = by_id.get(e['packed'], [])
        if not ids:
            continue
        # Laid on the banner's own ink, where it matches best.
        m = round(24 * ts)
        box = (max(0, round(x0 * ts) - m), max(0, round(y0 * ts) - m),
               min(pw, round(x1 * ts) + m), min(ph, round(y1 * ts) + m))
        fit = fit_banner(assemble([recs[k] for k in ids], atlas, box), box[0], box[1],
                         hd['alpha'], (x1 - x0) / hd['w_page'])
        if FIT_LOG:
            print(f'fit {num} banner {fit[3] if fit else 0:.3f}', flush=True)
        if fit is None or fit[3] < BANNER_FIT:
            # Not this banner's shape (at-Tawbah's, without its basmala):
            # its own kept.
            continue
        bx, by, s, _ = fit
        fitted.append((e, bx, by, s))
        instances.append(dict(id=e['packed'], shared=hd['index'], scale=s, x=bx, y=by))
        stamps.append((hd, bx, by, s))
    frame_el = next((e for e in page_els if e['kind'] == 'border' and e['group'] == 'border'), None)
    fr = shared['frame']
    if frame_el is not None and num >= 3:
        first_inst, first_stamp = len(instances), len(stamps)
        x0, y0, x1, y1 = frame_el['bbox']
        sx = (x1 - x0) / fr['w']
        top, bottom, left, right = fr['strips']
        instances.append(dict(id=frame_el['packed'], shared=top['index'], scale=sx, x=x0 * ts, y=y0 * ts))
        stamps.append((top, x0 * ts, y0 * ts, sx))
        by = y1 - bottom['h_page'] * sx
        instances.append(dict(id=frame_el['packed'], shared=bottom['index'], scale=sx, x=x0 * ts, y=by * ts))
        stamps.append((bottom, x0 * ts, by * ts, sx))
        top_h = top['h_page'] * sx
        sy = (by - (y0 + top_h)) / left['h_page']
        instances.append(dict(id=frame_el['packed'], shared=left['index'], scale=sy,
                              x=x0 * ts, y=(y0 + top_h) * ts))
        stamps.append((left, x0 * ts, (y0 + top_h) * ts, sy))
        rx = x1 - right['w_page'] * sy
        instances.append(dict(id=frame_el['packed'], shared=right['index'], scale=sy,
                              x=rx * ts, y=(y0 + top_h) * ts))
        stamps.append((right, rx * ts, (y0 + top_h) * ts, sy))
        # The rules, where the page has its own (not in a banner).
        ids = by_id.get(frame_el['packed'], [])
        box = (round(x0 * ts) - 2, round(y0 * ts) - 2, round(x1 * ts) + 3, round(y1 * ts) + 3)
        box = (max(0, box[0]), max(0, box[1]), min(pw, box[2]), min(ph, box[3]))
        orig = assemble([recs[k] for k in ids], atlas, box)
        il = round((x0 + fr['inner'][0] * sx) * ts) - box[0]
        ir = round((x0 + fr['inner'][2] * sx) * ts) - box[0]
        rule = shared['rule']
        for c, _t in rules_of(orig, il + 20, ir - 20):
            y = c + box[1]
            yp = y / ts
            if yp < y0 + top_h + 10 or yp > by - 10:
                continue
            if any(b['bbox'][1] - 8 <= yp <= b['bbox'][3] + 8 for b in banners):
                continue
            s = (ir - il) / rule['w']
            q = dict(id=frame_el['packed'], shared=rule['index'], scale=s,
                     x=il + box[0], y=y - rule['h'] * s / 2)
            instances.append(q)
            stamps.append((rule, q['x'], q['y'], s))
        # What the frame's stamps leave of the page's frame stays.
        canvas = np.zeros_like(orig)
        for sh, x, y, s in stamps[first_stamp:]:
            stamp(canvas, sh['alpha'], x - box[0], y - box[1], s)
        bad = misfit(orig, canvas, ts)
        if FIT_LOG:
            print(f'fit {num} frame {bad:.1f}', flush=True)
        if bad > MISFIT:
            # Not this page's frame (drawn otherwise): its own kept.
            del instances[first_inst:], stamps[first_stamp:]
        else:
            for piece, x, y in leftover(orig, canvas, ts):
                extra.append(dict(id=frame_el['packed'], group=G_BORDER, alpha=piece,
                                  l=x + box[0], t=y + box[1]))
            drop.update(ids)
    # A banner's own parts its frame doesn't draw (the counts at its sides).
    for e, bx, by, bs in fitted:
        ids = by_id.get(e['packed'], [])
        x0, y0, x1, y1 = e['bbox']
        box = (max(0, round(x0 * ts) - 2), max(0, round(y0 * ts) - 2),
               min(pw, round(x1 * ts) + 3), min(ph, round(y1 * ts) + 3))
        orig = assemble([recs[k] for k in ids], atlas, box)
        canvas = np.zeros_like(orig)
        stamp(canvas, hd['alpha'], bx - box[0], by - box[1], bs)
        for piece, x, y in leftover(orig, canvas, ts):
            extra.append(dict(id=e['packed'], group=G_SURAH, alpha=piece, l=x + box[0], t=y + box[1]))
        drop.update(ids)
        # The print's outline of the sūrah's name takes in its panel's
        # ornament too: that's the shared banner's now (drawn in the
        # ornament's colour, not the ink), so out of the name.
        s = e['packed'] & 0x7F
        for n in page_els:
            if n['group'] != 'surah' or n['type'] != 'name' or n['packed'] & 0x7F != s:
                continue
            nids = by_id.get(n['packed'], [])
            if not nids:
                continue
            rs = [recs[k] for k in nids]
            nbox = (min(r['l'] for r in rs), min(r['t'] for r in rs),
                    max(r['l'] + r['w'] for r in rs), max(r['t'] + r['h'] for r in rs))
            name = assemble(rs, atlas, nbox)
            under = np.zeros_like(name)
            stamp(under, hd['alpha'], bx - nbox[0], by - nbox[1], bs)
            kept = name_without_banner(name, under, ts)
            if kept is None:
                continue
            if kept.any():
                extra.append(dict(id=n['packed'], group=rs[0]['group'], alpha=kept,
                                  l=nbox[0], t=nbox[1]))
            drop.update(nids)

    # The page's atlas again: what's kept, and the leftovers.
    kept = [r for k, r in enumerate(recs) if k not in drop]
    sizes = [(r['w'], r['h']) for r in kept] + [(p['alpha'].shape[1], p['alpha'].shape[0]) for p in extra]
    pos, ah = shelf_pack(sizes)
    new = np.zeros((ah, ATLAS_W), np.uint8)
    out_recs = []
    for k, r in enumerate(kept):
        x, y = pos[k]
        new[y:y + r['h'], x:x + r['w']] = atlas[r['sy']:r['sy'] + r['h'], r['sx']:r['sx'] + r['w']]
        out_recs.append(dict(r, sx=x, sy=y))
    for k, p in enumerate(extra):
        x, y = pos[len(kept) + k]
        h, w = p['alpha'].shape
        new[y:y + h, x:x + w] = p['alpha']
        out_recs.append(dict(id=p['id'], l=p['l'], t=p['t'], w=w, h=h, sx=x, sy=y, layer=0, group=p['group']))
    # In the order drawn: by group as stored before (border, surah, text…).
    rank = {G_BORDER: 0, G_SURAH: 1}
    out_recs.sort(key=lambda r: rank.get(r['group'], 2))
    save_atlas(f'{out}/{tier}/pages/{num}.webp', new)
    for q in instances:
        q.pop('alpha', None)
    return num, ATLAS_W, ah, pw, ph, out_recs, instances


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('src')
    ap.add_argument('out')
    ap.add_argument('--zip', required=True)
    ap.add_argument('--header', required=True)
    ap.add_argument('--pages', help='a-b: only these (for checking)')
    ap.add_argument('--jobs', type=int, default=8)
    args = ap.parse_args()
    elements = json.load(open(f'{args.src}/indopak_elements.json'))
    pages_svg = Pages(args.zip)
    print('reading the shapes…', flush=True)
    an = analyse(pages_svg, elements)
    els_of = {pg['page']: pg['elements'] for pg in elements['pages']}
    nums = sorted(els_of)
    if args.pages:
        a, b = map(int, args.pages.split('-'))
        nums = [n for n in nums if a <= n <= b]

    for tier, ts in TIERS.items():
        os.makedirs(f'{args.out}/{tier}/pages', exist_ok=True)
        sprites = []  # dicts with alpha, kind, value; and what pages need

        def add(alpha, kind, value=0, **kw):
            d = dict(alpha=alpha, kind=kind, value=value, index=len(sprites), **kw)
            sprites.append(d)
            return d

        # The ring: its own sub-paths, drawn on its box.
        ring_d, _, (cx, cy), r, _ = an['ring']
        xs = [b for _, b in subpaths(' '.join(ring_d))]
        box = (min(b[0] for b in xs) - 1, min(b[1] for b in xs) - 1,
               max(b[2] for b in xs) + 1, max(b[3] for b in xs) + 1)
        ring = add(quantize(render([' '.join(ring_d)], box, ts)), K_FRAME,
                   cx=cx - box[0], cy=cy - box[1], r=r)
        numbers = {}
        for n, (_, nd, (ncx, ncy), nr, nbox) in sorted(an['numbers'].items()):
            box = (nbox[0] - 1, nbox[1] - 1, nbox[2] + 1, nbox[3] + 1)
            numbers[n] = add(quantize(render([' '.join(nd)], box, ts)), K_NUMBER,
                             ox=box[0] - ncx, oy=box[1] - ncy, r=nr)
        ha, hw = header_alpha(args.header, ts)
        header = add(ha, K_BORDER, w_page=hw)
        fp, fbox, fd = an['frame']
        falpha = quantize(render([fd], fbox, ts))
        strips, inner, thick = frame_strips(falpha)
        made = []
        for a, x, y in strips:
            made.append(add(a, K_PAGEFRAME, h_page=a.shape[0] / ts, w_page=a.shape[1] / ts))
        fw = (fbox[2] - fbox[0])
        rule_w = (inner[2] - inner[0]) / ts
        rule = add(rule_sprite(rule_w, thick / ts, ts), K_PAGEFRAME)
        rule['w'] = rule['alpha'].shape[1]
        rule['h'] = rule['alpha'].shape[0]
        pos, sh = shelf_pack([(s['alpha'].shape[1], s['alpha'].shape[0]) for s in sprites])
        atlas = np.zeros((sh, ATLAS_W), np.uint8)
        table = []
        for s, (x, y) in zip(sprites, pos):
            h, w = s['alpha'].shape
            atlas[y:y + h, x:x + w] = s['alpha']
            table.append(dict(x=x, y=y, w=w, h=h, kind=s['kind'], value=s['value']))
        save_atlas(f'{args.out}/{tier}/shared.webp', atlas)
        plan_shared = dict(
            ring=ring, numbers=numbers, header=header, rule=rule,
            frame=dict(w=fw, inner=[v / ts for v in inner], strips=made),
        )
        plan = dict(shared=plan_shared,
                    markers={i: (parts[2], parts[3]) for (p, i), parts in an['markers'].items()},
                    numbers=set(an['numbers']))
        print(f'{tier}: shared {len(sprites)} shapes, {ATLAS_W}x{sh}', flush=True)
        jobs = [(n, tier, ts, args.src, args.out, els_of[n], plan) for n in nums]
        with ProcessPoolExecutor(args.jobs) as ex:
            done = list(ex.map(do_page, jobs, chunksize=4))
        m = Musf(f'{args.src}/{tier}/mushaf_manifest.bin')
        if args.pages:
            # Only some pages: the others as they were (their atlases copied).
            have = {d[0] for d in done}
            for n in sorted(m.pages):
                if n in have:
                    continue
                p = m.pages[n]
                shutil.copy(f'{args.src}/{tier}/pages/{n}.webp', f'{args.out}/{tier}/pages/{n}.webp')
                im = Image.open(f'{args.out}/{tier}/pages/{n}.webp')
                done.append((n, im.width, im.height, p['pw'], p['ph'], m.records(n), []))
        done.sort()
        write_musf(f'{args.out}/{tier}/mushaf_manifest.bin', m.flags | 4,
                   table, (ATLAS_W, sh), done)
        info = json.load(open(f'{args.src}/{tier}/atlas_info.json'))
        info['shared'] = 'shared.webp'
        json.dump(info, open(f'{args.out}/{tier}/atlas_info.json', 'w'), indent=1)
    for f in ('pages.json', 'indopak_elements.json'):
        shutil.copy(f'{args.src}/{f}', f'{args.out}/{f}')


# A banner the shared one matches less than this well (see fit_banner): its
# own kept.
BANNER_FIT = .5

# A stamp whose edges are this far (px at full size) from the page's own:
# the page's kept (see misfit).
MISFIT = 6
FIT_LOG = bool(os.environ.get('INDOPAK_FIT_LOG'))


def _edges(a):
    """Where a frame's sides are: in the middle half of each direction, the
    outermost and innermost lines (cover over .3) of each end."""
    out = []
    for prof in ((a[a.shape[0] // 4:3 * a.shape[0] // 4] > 100).mean(0),
                 (a[:, a.shape[1] // 4:3 * a.shape[1] // 4] > 100).mean(1)):
        n = len(prof)
        lo = np.flatnonzero(prof[:n // 2] > .3)
        hi = np.flatnonzero(prof[n // 2:] > .3) + n // 2
        if len(lo) == 0 or len(hi) == 0:
            return None
        out += [lo[0], lo[-1], hi[0], hi[-1]]
    return np.array(out, float)


def misfit(orig, canvas, ts):
    """How far a stamp's edges are from those of the ink it replaces, in px
    at full size (the ornament between them may differ: it's hand drawn)."""
    a, b = _edges(orig), _edges(canvas)
    if a is None or b is None:
        return 1e9
    return float(np.abs(a - b).max() / ts)


if __name__ == '__main__':
    main()

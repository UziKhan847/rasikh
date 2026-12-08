"""The Indo-Pak print's page SVGs: each element one traced path (absolute
M/C/L/Z commands), its id packed as in the manifest; rendering paths to alpha.
"""
import io
import re
import zipfile

import cairosvg
import numpy as np
from PIL import Image

_PATH = re.compile(r'<path [^>]*>')
_ATTR = re.compile(r'([a-z-]+)="([^"]*)"')
_NUM = re.compile(r'-?\d+(?:\.\d+)?')


class Pages:
    """The page SVGs inside IndoPak_ids_svgs.zip (itself inside indo_pak.zip,
    or extracted)."""

    def __init__(self, zip_path):
        z = zipfile.ZipFile(zip_path)
        if 'IndoPak_ids_svgs.zip' in z.namelist():
            z = zipfile.ZipFile(io.BytesIO(z.read('IndoPak_ids_svgs.zip')))
        self.z = z

    def elements(self, page):
        """{packed id: {attrs…, 'd': path data}} of file page [page]."""
        src = self.z.read(f'Page_{page}_words.svg').decode()
        out = {}
        for tag in _PATH.findall(src):
            a = dict(_ATTR.findall(tag))
            if 'data-packed' not in a:
                continue
            out[int(a['data-packed'])] = a
        return out


def subpaths(d):
    """[d] split at each M: each sub-shape's data and its box."""
    parts = ['M' + p for p in d.split('M') if p.strip()]
    out = []
    for p in parts:
        v = [float(x) for x in _NUM.findall(p)]
        xs, ys = v[0::2], v[1::2]
        out.append((p.strip(), (min(xs), min(ys), max(xs), max(ys))))
    return out


def render(ds, box, scale, transform=''):
    """The paths [ds] (page coordinates) inside [box] (x0, y0, x1, y1) at
    [scale]: an alpha array, the box's top-left at (0, 0)."""
    x0, y0, x1, y1 = box
    w = max(1, int(np.ceil((x1 - x0) * scale)))
    h = max(1, int(np.ceil((y1 - y0) * scale)))
    body = ''.join(f'<path d="{d}" fill="#000"/>' for d in ds)
    svg = (f'<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}">'
           f'<g transform="scale({scale}) translate({-x0},{-y0}) {transform}">{body}</g></svg>')
    png = cairosvg.svg2png(bytestring=svg.encode())
    return np.array(Image.open(io.BytesIO(png)).convert('RGBA'))[..., 3]


# The print's 12 alpha levels (its atlases are drawn in them).
LEVELS = np.array([0, 22, 46, 68, 93, 116, 137, 162, 187, 209, 233, 255], np.uint8)


def quantize(a):
    """[a] to the nearest of the print's alpha levels."""
    idx = np.abs(a[..., None].astype(np.int16) - LEVELS[None, None, :]).argmin(-1)
    return LEVELS[idx]

"""Makes the launcher icons' sources in assets/apk_icons/ from the calligraphy
in assets/brand/rasikh_icon.svg; then `dart run flutter_launcher_icons`
writes every platform's icons from them (flutter_launcher_icons.yaml).

    python3 tool/make_app_icons.py [variant] [out_dir]

  adaptive_icon_background.png   the green, lit from the middle (radial)
  adaptive_icon_foreground.png   the calligraphy (green: pale green, lighter
                                 at the top; the others: gold, with a shadow)
  adaptive_icon_monochrome.png   the calligraphy in white (Android's themed
                                 icons tint it)
  app_launcher_icon.png          all of it on the rounded square, for the
                                 platforms without adaptive icons (iOS,
                                 macOS, Windows, the web, old Androids)
  app_icon_linux.png             green only: all of it on a disc, for Linux
                                 (its window and the AppImage)

green (the default): a deep green lit a little above its middle, a faint
rim, the letters pale green.

The colours are named below; nothing is read back from earlier PNGs, so
running it again gives the same icons.
"""
import io
import math
import os
import re
import sys

import cairosvg
from PIL import Image, ImageChops, ImageDraw, ImageFilter

SVG = 'assets/brand/rasikh_icon.svg'

# Each look: the green's middle and edge, how far the vignette darkens the
# corners, and the gold's top and bottom.
VARIANTS = {
    'soft': dict(centre=(0x1B, 0x8A, 0x63), edge=(0x06, 0x3B, 0x2C), vignette=0.18,
                 gold_top=(0xF8, 0xE2, 0xAE), gold_bottom=(0xE4, 0xB8, 0x6E)),
    'rich': dict(centre=(0x1E, 0x9C, 0x70), edge=(0x04, 0x2E, 0x22), vignette=0.28,
                 gold_top=(0xF6, 0xD7, 0x92), gold_bottom=(0xD3, 0x9E, 0x4E)),
    'deep': dict(centre=(0x15, 0x7A, 0x55), edge=(0x02, 0x20, 0x18), vignette=0.38,
                 gold_top=(0xF3, 0xCC, 0x7C), gold_bottom=(0xC4, 0x8B, 0x3C)),
}
# The round design: the disc's green (stops of its radial, from a little
# above the middle), its rim, the letters' green from top to bottom.
GREEN = dict(
    disc=[(0, '#11532f'), (0.6, '#083820'), (1, '#021a0d')], centre_y=0.45, radius=0.55,
    rim=('#3c9a66', 0.5), ink=[(0, '#fbfff5'), (0.5, '#e6f7d6'), (1, '#bfe8a8')])
DEFAULT = 'green'

S = 4            # supersampling
N = 512 * S      # working size
REACH = 0.373    # the calligraphy's farthest ink from the middle, of the size
RADIUS = 0.2     # the launcher square's corner, of the size (as before)


def mix(a, b, t):
    return tuple(round(a[i] + (b[i] - a[i]) * t) for i in range(3))


def calligraphy():
    """The SVG's ink as an alpha mask, N×N, centred, reaching REACH."""
    png = cairosvg.svg2png(url=SVG, output_width=N, output_height=N)
    a = Image.open(io.BytesIO(png)).convert('RGBA').getchannel('A')
    a = a.crop(a.getbbox())
    small = a.resize((200, 200 * a.height // a.width))
    px, h = small.load(), small.height
    r = max(math.hypot(x - 100, y - h / 2) * a.width / 200
            for x in range(200) for y in range(h) if px[x, y] > 128)
    k = REACH * N / r
    a = a.resize((round(a.width * k), round(a.height * k)), Image.LANCZOS)
    m = Image.new('L', (N, N), 0)
    m.paste(a, ((N - a.width) // 2, (N - a.height) // 2))
    return m


def background(v, size=512):
    """The green: lighter in the middle (a little above it, where the light
    falls), darker to the edge, the corners darker still."""
    g = Image.new('RGB', (size, size))
    px = g.load()
    cx, cy = size / 2, size * 0.44
    far = math.hypot(size / 2, size * 0.56)
    for y in range(size):
        for x in range(size):
            t = min(1.0, math.hypot(x - cx, y - cy) / far)
            c = mix(v['centre'], v['edge'], t ** 1.15)
            d = 1 - v['vignette'] * max(0.0, t - 0.55) / 0.45
            px[x, y] = tuple(round(ch * d) for ch in c)
    return g


def letters(v, mask):
    """The calligraphy in gold, lighter at the top, with its soft shadow."""
    top, bottom = mask.getbbox()[1], mask.getbbox()[3]
    ramp = Image.new('RGB', (1, N))
    for y in range(N):
        t = min(1.0, max(0.0, (y - top) / max(1, bottom - top)))
        ramp.putpixel((0, y), mix(v['gold_top'], v['gold_bottom'], t))
    gold = ramp.resize((N, N)).convert('RGBA')
    gold.putalpha(mask)
    sh = Image.new('L', (N, N), 0)
    sh.paste(mask, (3 * S, 4 * S))
    sh = sh.filter(ImageFilter.GaussianBlur(5 * S)).point(lambda a: a * 50 // 100)
    shadow = Image.new('RGBA', (N, N), (0, 0, 0, 0))
    shadow.putalpha(sh)
    return Image.alpha_composite(shadow, gold).resize((512, 512), Image.LANCZOS)


def rounded(size=512):
    m = Image.new('L', (size * S, size * S), 0)
    ImageDraw.Draw(m).rounded_rectangle(
        (0, 0, size * S - 1, size * S - 1), radius=round(RADIUS * size * S), fill=255)
    return m.resize((size, size), Image.LANCZOS)


def stops(st):
    return ''.join(f'<stop offset="{o}" stop-color="{c}"/>' for o, c in st)


def svg_png(svg, size=512):
    return Image.open(io.BytesIO(cairosvg.svg2png(
        bytestring=svg.encode(), output_width=size, output_height=size))).convert('RGBA')


def make_green(out):
    """The round design. The launcher icon is it as drawn (the calligraphy's
    own size in the disc); Android's adaptive layers the same, the disc's
    light fitted to the part a launcher shows (72 of 108 dp)."""
    g = GREEN
    src = open(SVG).read()
    paths = re.findall(r'<path\b[^>]*?\sd="([^"]+)"', src)
    box = re.search(r'viewBox="([^"]+)"', src).group(1)
    w = float(box.split()[2])
    c = w / 2
    ink = ''.join(f'<path fill="url(#ink)" d="{d}"/>' for d in paths)
    top, bottom = w * 20 / 135.467, w * 117 / 135.467
    u = w / 135.467
    defs = f'''<defs>
<radialGradient id="bg" cx="50%" cy="{g['centre_y'] * 100}%" r="{g['radius'] * 100}%">{stops(g['disc'])}</radialGradient>
<linearGradient id="ink" x1="0" y1="{top}" x2="0" y2="{bottom}" gradientUnits="userSpaceOnUse">{stops(g['ink'])}</linearGradient>
</defs>'''
    rim = f'fill="none" stroke="{g["rim"][0]}" stroke-opacity="{g["rim"][1]}" stroke-width="{1.2 * u}"'
    # Linux: the disc. The rest: the rounded square, its rim inside the edge.
    disc = (f'<circle cx="{c}" cy="{c}" r="{66.5 * u}" fill="url(#bg)"/>'
            f'<circle cx="{c}" cy="{c}" r="{65.9 * u}" {rim}/>')
    r, e = RADIUS * w, 1.2 * u
    square = (f'<rect width="{w}" height="{w}" rx="{r}" fill="url(#bg)"/>'
              f'<rect x="{e}" y="{e}" width="{w - 2 * e}" height="{w - 2 * e}" rx="{r - e}" {rim}/>')
    for name, shape in (('app_icon_linux', disc), ('app_launcher_icon', square)):
        svg = f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="{box}">{defs}{shape}{ink}</svg>'
        svg_png(svg).save(f'{out}/{name}.png')
    # The adaptive background: the disc's light over the shown part.
    shown = 512 * 72 / 108
    bg = f'''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 512 512"><defs>
<radialGradient id="bg" gradientUnits="userSpaceOnUse" cx="256" cy="{256 + (g['centre_y'] - .5) * shown}"
 r="{g['radius'] * shown}">{stops(g['disc'])}</radialGradient></defs>
<rect width="512" height="512" fill="url(#bg)"/></svg>'''
    svg_png(bg).convert('RGB').save(f'{out}/adaptive_icon_background.png')
    # The letters, as large as before, in the green ramp over their height.
    mask = calligraphy()
    y0, y1 = mask.getbbox()[1], mask.getbbox()[3]
    ramp = Image.new('RGB', (1, N))
    pts = [(o, tuple(int(h[i:i + 2], 16) for i in (1, 3, 5))) for o, h in g['ink']]
    for y in range(N):
        t = min(1.0, max(0.0, (y - y0) / max(1, y1 - y0)))
        k = next(i for i in range(1, len(pts)) if t <= pts[i][0])
        (o0, a), (o1, b) = pts[k - 1], pts[k]
        ramp.putpixel((0, y), mix(a, b, (t - o0) / (o1 - o0)))
    fg = ramp.resize((N, N)).convert('RGBA')
    fg.putalpha(mask)
    fg.resize((512, 512), Image.LANCZOS).save(f'{out}/adaptive_icon_foreground.png')
    return mask


def make(variant=DEFAULT, out='assets/apk_icons'):
    os.makedirs(out, exist_ok=True)
    if variant == 'green':
        mask = make_green(out)
        mono = Image.new('RGBA', (N, N), (255, 255, 255, 255))
        mono.putalpha(mask)
        mono.resize((512, 512), Image.LANCZOS).save(f'{out}/adaptive_icon_monochrome.png')
        return out
    v = VARIANTS[variant]
    os.makedirs(out, exist_ok=True)
    mask = calligraphy()
    fg = letters(v, mask)
    bg = background(v)
    fg.save(f'{out}/adaptive_icon_foreground.png')
    bg.save(f'{out}/adaptive_icon_background.png')
    mono = Image.new('RGBA', (N, N), (255, 255, 255, 255))
    mono.putalpha(mask)
    mono.resize((512, 512), Image.LANCZOS).save(f'{out}/adaptive_icon_monochrome.png')
    icon = Image.alpha_composite(bg.convert('RGBA'), fg)
    icon.putalpha(ImageChops.multiply(icon.getchannel('A'), rounded()))
    icon.save(f'{out}/app_launcher_icon.png')
    return out


if __name__ == '__main__':
    make(*(sys.argv[1:3] if len(sys.argv) > 1 else []))

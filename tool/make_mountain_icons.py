#!/usr/bin/env python3
"""Draws the XPRS mountains (the three open triangles of the triad) as the
Android launcher and notification icons.

The shape is the triad's mountain group, laid in the same 120-unit box as
icons/xprs-star.svg so it takes the star's place size for size. Small icons
get a thicker stroke and slightly smaller peaks, so the three stay apart.

    python3 tool/make_mountain_icons.py            # writes android/app/src/main/res
    python3 tool/make_mountain_icons.py --preview out.png
"""
import argparse
import os

from PIL import Image, ImageDraw

BONE = (0xE8, 0xE3, 0xD6, 255)
DARK = (0x23, 0x2A, 0x2E, 255)
WHITE = (255, 255, 255, 255)

# The triad's mountains (icons/splash/xprs-triad.svg) span a 112-unit square
# from (12,148); here they span 14..106 of the 120-unit box, like the star.
_TRIAD = [
    [(44, 198), (68, 148), (92, 198)],
    [(12, 260), (36, 210), (60, 260)],
    [(76, 260), (100, 210), (124, 260)],
]


def peaks(span=92.0, shrink=1.0):
    """The three peaks in 120-unit coordinates. [shrink] scales each peak
    around its own centre, which widens the gaps between them."""
    k = span / 112.0
    lo = (120.0 - span) / 2
    out = []
    for peak in _TRIAD:
        pts = [(lo + (x - 12) * k, lo + (y - 148) * k) for x, y in peak]
        cx = sum(p[0] for p in pts) / 3
        cy = sum(p[1] for p in pts) / 3
        out.append([(cx + (x - cx) * shrink, cy + (y - cy) * shrink) for x, y in pts])
    return out


def draw(size, *, color, stroke, scale=1.0, span=92.0, shrink=1.0, lift=0.0, bg=None, radius=0.0):
    """One icon of [size] px. [scale] is how much of the box the 120-unit
    square fills; [stroke] is in units of that square; [lift] moves the
    peaks up by that many units."""
    ss = 8  # supersampling
    big = size * ss
    im = Image.new('RGBA', (big, big), (0, 0, 0, 0))
    d = ImageDraw.Draw(im)
    if bg is not None:
        d.rounded_rectangle([0, 0, big - 1, big - 1], radius=radius * big, fill=bg)
    unit = big * scale / 120.0
    off = big * (1 - scale) / 2
    w = stroke * unit
    for peak in peaks(span, shrink):
        pts = [(off + x * unit, off + (y - lift) * unit) for x, y in peak]
        d.line(pts, fill=color, width=max(1, round(w)), joint='curve')
        for x, y in pts:  # round caps and joins
            d.ellipse([x - w / 2, y - w / 2, x + w / 2, y + w / 2], fill=color)
    return im.resize((size, size), Image.LANCZOS)


DENSITIES = {'mdpi': 1, 'hdpi': 1.5, 'xhdpi': 2, 'xxhdpi': 3, 'xxxhdpi': 4}


def launcher(px):
    # Legacy square icon, 48dp: dark rounded square, bone peaks.
    return draw(px, color=BONE, stroke=8.5, scale=0.96, shrink=0.88, bg=DARK, radius=0.2)


def foreground(px, color=BONE):
    # Adaptive layer, 108dp, which launchers cut to a circle (66dp seen).
    # The peaks are a triangle, wide at the foot: centred on the circle
    # through their corners (12 units below the box centre) and kept well
    # inside it, or the feet run into a round mask's edge.
    return draw(px, color=color, stroke=7.5, scale=0.5, shrink=0.88, lift=11)


def notification(px):
    # Status bar, 24dp, white on transparent; thicker, peaks kept apart.
    return draw(px, color=WHITE, stroke=12, scale=1.0, shrink=0.8)


def write(res):
    for name, k in DENSITIES.items():
        launcher(round(48 * k)).save(f'{res}/mipmap-{name}/ic_launcher.png')
        foreground(round(108 * k)).save(f'{res}/mipmap-{name}/ic_launcher_foreground.png')
        foreground(round(108 * k), WHITE).save(f'{res}/mipmap-{name}/ic_launcher_monochrome.png')
        notification(round(24 * k)).save(f'{res}/drawable-{name}/ic_stat_xprs.png')


def write_pack(icons):
    """The same set in icons/android, plus the store and themed layers."""
    write(f'{icons}/android')
    for name in DENSITIES:
        os.remove(f'{icons}/android/mipmap-{name}/ic_launcher_monochrome.png')
    foreground(432, WHITE).save(f'{icons}/android/ic_launcher_monochrome_432.png')
    draw(512, color=BONE, stroke=8.5, scale=0.96, shrink=0.88, bg=DARK, radius=0.0).convert('RGB').save(
        f'{icons}/android/play-store-512.png')
    lines = '\n'.join(
        '  <path d="M%s"></path>' % ' L'.join('%.1f %.1f' % p for p in peak) for peak in peaks(shrink=0.88))
    open(f'{icons}/xprs-mountains.svg', 'w').write(
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 120 120" width="120" height="120" fill="none" '
        'stroke="#2a2620" stroke-width="8.5" stroke-linecap="round" stroke-linejoin="round">\n%s\n</svg>\n' % lines)


def preview(path):
    """Old star icons above, new mountains below, on their real backgrounds."""
    res = os.path.join(os.path.dirname(__file__), '..', 'android/app/src/main/res')
    cell = 200
    sheet = Image.new('RGBA', (cell * 6, cell * 2), (0x9A, 0x9A, 0x9A, 255))

    def put(im, col, row, bg=None):
        im = im.convert('RGBA')
        if bg is not None:
            base = Image.new('RGBA', im.size, bg)
            base.alpha_composite(im)
            im = base
        if im.size[0] < 100:  # small icons at true pixels, then 4x
            im = im.resize((im.size[0] * 4, im.size[1] * 4), Image.NEAREST)
        im.thumbnail((cell - 16, cell - 16))
        sheet.alpha_composite(im, (col * cell + (cell - im.size[0]) // 2, row * cell + (cell - im.size[1]) // 2))

    def circle(fg):
        im = Image.new('RGBA', fg.size, DARK)
        im.alpha_composite(fg)
        mask = Image.new('L', fg.size, 0)
        s = fg.size[0]
        ImageDraw.Draw(mask).ellipse([s * 0.17, s * 0.17, s * 0.83, s * 0.83], fill=255)
        out = Image.new('RGBA', fg.size, (0, 0, 0, 0))
        out.paste(im, (0, 0), mask)
        return out.crop((int(s * 0.17), int(s * 0.17), int(s * 0.83), int(s * 0.83)))

    old = [
        Image.open(f'{res}/mipmap-xxxhdpi/ic_launcher.png'),
        circle(Image.open(f'{res}/mipmap-xxxhdpi/ic_launcher_foreground.png').convert('RGBA')),
        Image.open(f'{res}/drawable-xxhdpi/ic_stat_xprs.png'),
        Image.open(f'{res}/drawable-mdpi/ic_stat_xprs.png'),
    ]
    new = [launcher(192), circle(foreground(432)), notification(72), notification(24)]
    for row, ims in enumerate([old, new]):
        put(ims[0], 0, row)
        put(ims[1], 1, row)
        put(ims[2], 2, row, (0x30, 0x30, 0x30, 255))
        put(ims[3], 3, row, (0x30, 0x30, 0x30, 255))
    put(foreground(432, WHITE), 4, 1, (0x4A, 0x55, 0x60, 255))
    put(circle(foreground(432)).resize((60, 60), Image.LANCZOS), 5, 1)
    sheet.save(path)


if __name__ == '__main__':
    ap = argparse.ArgumentParser()
    ap.add_argument('--preview')
    a = ap.parse_args()
    if a.preview:
        preview(a.preview)
    else:
        root = os.path.join(os.path.dirname(__file__), '..')
        write(os.path.join(root, 'android/app/src/main/res'))
        write_pack(os.path.join(root, 'icons'))

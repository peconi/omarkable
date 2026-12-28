#!/usr/bin/env python3
"""Build omarkable's brand wallpapers (branding/dist/bg-*.png): the backgrounds of the omarkable
e-ink theme, which `omarkable-theme background next` cycles through.

Usage: python3 branding/tools/wallpapers.py   (needs rsvg-convert on PATH or in $RSVG, and Pillow)

Every design comes in four files: paper and color, landscape (2160 x 1620, the session's
landscape output) and portrait (1620 x 2160):

    bg-<design>-paper.png  bg-<design>-color.png  bg-<design>-paper-portrait.png  bg-<design>-color-portrait.png

Paper files are grayscale only (the build fails on any color in them); color files use the brand
green #678549 and tints of it, with enough color for the panel bridge to draw them in color (some
pixels with channels more than 24 apart). Designs that show the wordmark are built for both
branding styles: the main lettering in branding/dist/, Omarchy's lettering in branding/dist/style2/
(omarkable-theme takes the file of the session's style). The top 100 px stay free of detail that
matters: the bar sits there.

All shapes come from branding/tools/build.py (the mark on its 80-unit grid, the wordmarks with the
pen underline), so a change there carries over; two runs give byte-identical files.
"""
import importlib.util
import os
import subprocess
import sys

from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("omk_brand_build", os.path.join(HERE, "build.py"))
assert spec is not None and spec.loader is not None
B = importlib.util.module_from_spec(spec)
spec.loader.exec_module(B)

DIST, DIST2 = B.DIST, B.DIST2
RSVG = B.RSVG
LAND, PORT = B.LAND, B.PORT
INK, ACCENT, WHITE = "#000000", B.ACCENT, "#ffffff"
num = B.num
BAR = 100   # the bar's strip at the top: nothing that matters is drawn there

# The designs, in the theme's cycling order (rootfs/themes/omarkable.toml names them).
DESIGNS = ["mark", "wordmark", "dotgrid", "tiles", "field"]


def mark_paths(tx, ty, px, frame=INK, accent=None, face=None, flap=None):
    """The mark at (tx, ty), px wide, in any colors: frame and bridges, the dog-ear (flap), the
    prompt eye (accent) and the rest of the face."""
    fr, fl = B.mark_frame()
    face = face or frame
    accent = accent or face
    pts = "L".join(f"{x} {y}" for x, y in B.FACE_PROMPT)
    out = [f'<g transform="translate({num(tx)} {num(ty)}) scale({num(px / 1200)})">',
           f'<path fill="{frame}" fill-rule="evenodd" d="{fr}"/>']
    if flap:
        out.append(f'<path fill="{flap}" d="{fl}"/>')
    out += [f'<path fill="{frame}" d="{B.mark_inner()}"/>',
            f'<circle fill="{face}" cx="{B.FACE_EYE[0]}" cy="{B.FACE_EYE[1]}" r="{B.FACE_EYE[2]}"/>',
            f'<path fill="none" stroke="{accent}" stroke-width="{B.C}" stroke-linecap="round" stroke-linejoin="round" d="M{pts}"/>',
            f'<path fill="none" stroke="{face}" stroke-width="{B.C}" stroke-linecap="round" d="{B.FACE_SMILE}"/>',
            "</g>"]
    return "\n".join(out)


def wordmark_at(style, cx, top, width, accent):
    """The style's wordmark (letters and pen stroke), its letters centred on cx, ink from `top`,
    about `width` px wide; style 2 snapped to whole pixels per letter cell."""
    st = B.STYLES[style]
    body, (bx0, by0, bx1, by1, ccx) = st["body"](accent, 2)
    if st["grid"]:
        gu, gx0, gx1, gy0 = st["grid"]()
        c = max(1, round(width * gu / (bx1 - bx0)))
        s = c / gu
        left = round(cx - (gx1 - gx0) * s / 2)
        tx, ty = left - gx0 * s, round(top) - by0 * s
    else:
        s = width / (bx1 - bx0)
        tx, ty = cx - ccx * s, top - by0 * s
    return f'<g transform="translate({num(tx)} {num(ty)}) scale({num(s)})">\n{body}\n</g>', (by1 - by0) * s


def doc(w, h, body, defs=""):
    return (f'<svg xmlns="http://www.w3.org/2000/svg" version="1.1" width="{w}" height="{h}" viewBox="0 0 {w} {h}">\n'
            + (f"<defs>{defs}</defs>\n" if defs else "") + body + "\n</svg>\n")


def snap15(v):
    return int(v // 15 * 15)


def design(name, variant, size, style):
    """The SVG of one design."""
    w, h = size
    color = variant == "color"
    land = w > h
    acc = ACCENT if color else INK
    rect = f'<rect width="{w}" height="{h}" fill="{WHITE}"/>'
    if name == "mark":
        # The mark alone, large, a little above the centre.
        px = snap15(min(w, h) * (0.56 if land else 0.5))
        x, y = round((w - px) / 2), round((h - px) / 2 - 20)
        return doc(w, h, rect + "\n" + mark_paths(x, y, px, accent=acc, flap=ACCENT if color else None))
    if name == "wordmark":
        # The wordmark with its pen underline across most of the screen; the mark small above it.
        ww = round(w * (0.70 if land else 0.82))
        body, wh = wordmark_at(style, w / 2, 0, ww, color)
        mpx = 180 if land else 165
        gap = 90
        total = mpx + gap + wh
        y0 = round((h - total) / 2)
        word, _ = wordmark_at(style, w / 2, y0 + mpx + gap, ww, color)
        return doc(w, h, rect + "\n" + mark_paths(round((w - mpx) / 2), y0, mpx, accent=acc,
                                                  flap=ACCENT if color else None) + "\n" + word)
    if name == "dotgrid":
        # A dot-grid page, like a notebook template, with the mark in the lower right corner.
        step = 54
        dot = "#9c9c9c" if not color else "#9fb38a"
        cells = []
        x0 = (w % step) // 2 + step // 2
        y0 = BAR + (h - BAR) % step // 2 + step // 2
        for yy in range(y0, h - step // 2 + 1, step):
            for xx in range(x0, w - step // 2 + 1, step):
                cells.append(f"M{xx - 3} {yy}a3 3 0 1 0 6 0a3 3 0 1 0 -6 0")
        mpx = 240
        mx = x0 + ((w - x0 - step) // step) * step - mpx - step
        my = y0 + ((h - y0 - step) // step) * step - mpx - step
        # a white card behind the mark so no dot runs into it
        card = f'<rect x="{mx - 27}" y="{my - 27}" width="{mpx + 54}" height="{mpx + 54}" fill="{WHITE}"/>'
        return doc(w, h, rect + f'\n<path fill="{dot}" d="{"".join(cells)}"/>\n' + card + "\n"
                   + mark_paths(mx, my, mpx, accent=acc, flap=ACCENT if color else None))
    if name == "tiles":
        # A quiet pattern of small marks in staggered rows; in color a few in the brand green.
        px, step = 90, 270
        soft = "#d2d2d2" if not color else "#c9d8ba"
        o = [rect]
        row = 0
        for yy in range(BAR + 40, h, step // 2):
            off = (step // 2) if row % 2 else 0
            for i, xx in enumerate(range(-step + off + 60, w, step)):
                strong = color and (row * 7 + i * 3) % 11 == 0
                o.append(mark_paths(xx, yy, px, frame=ACCENT if strong else soft, flap=None))
            row += 1
        return doc(w, h, "\n".join(o))
    if name == "field":
        # A full field: the brand green (paper: a soft gray) from light to deep, the mark knocked out
        # in white, large.
        top, bot = ("#8aa56c", "#55703c") if color else ("#efefef", "#a9a9a9")
        grad = (f'<linearGradient id="g" x1="0" y1="0" x2="0.35" y2="1"><stop offset="0" stop-color="{top}"/>'
                f'<stop offset="1" stop-color="{bot}"/></linearGradient>')
        px = snap15(min(w, h) * (0.5 if land else 0.46))
        x, y = round((w - px) / 2), round((h - px) / 2)
        markc = WHITE if color else INK
        return doc(w, h, f'<rect width="{w}" height="{h}" fill="url(#g)"/>\n'
                   + mark_paths(x, y, px, frame=markc, flap=("#2f4220" if color else None)), grad)
    raise ValueError(name)


def render(svg, out, size, paper):
    tmp = out + ".svg"
    with open(tmp, "w") as f:
        f.write(svg)
    try:
        subprocess.run([RSVG, "-w", str(size[0]), "-h", str(size[1]), "-b", "white", tmp, "-o", out + ".tmp.png"],
                       check=True)
    finally:
        os.remove(tmp)
    im = Image.open(out + ".tmp.png").convert("RGB")
    os.remove(out + ".tmp.png")
    if paper:
        if any(r != g or g != b for _, (r, g, b) in im.getcolors(1 << 24)):
            sys.exit(f"wallpapers.py: color in a paper file: {out}")
        im = im.convert("L")
    else:
        n = sum(c for c, (r, g, b) in im.getcolors(1 << 24) if max(r, g, b) - min(r, g, b) > 24)
        if n < 1000:
            sys.exit(f"wallpapers.py: {out} holds too little color for the panel bridge ({n} pixels)")
    im.save(out, "PNG", optimize=True)


def main():
    made = []
    for name in DESIGNS:
        styles = [("main", DIST), ("omarchy", DIST2)] if name == "wordmark" else [("omarchy", DIST)]
        for style, outdir in styles:
            for variant in ("paper", "color"):
                for size, suffix in ((LAND, ""), (PORT, "-portrait")):
                    out = os.path.join(outdir, f"bg-{name}-{variant}{suffix}.png")
                    render(design(name, variant, size, style), out, size, variant == "paper")
                    made.append(os.path.relpath(out, B.BRANDING))
    print("built: %d files (%d KB)" % (len(made), sum(os.path.getsize(os.path.join(B.BRANDING, m)) for m in made) // 1024))


if __name__ == "__main__":
    sys.exit(main())

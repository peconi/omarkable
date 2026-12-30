#!/usr/bin/env python3
"""branding/tools/make-sleep-screen.py: the sleep screen, the omarkable mark centered with "Sleeping"
hand-lettered under it (the owner, 2026-12-29: "go to sleep - with Omarkable logo + "Sleeping" written with
"stylus" style letters below the logo so user knows just by glancing at turned off sleeping tablet screen ...
that the system is asleep").

Writes branding/dist/sleep-2160x1620.svg and .png (landscape) and sleep.svg and .png (portrait, 1620x2160).
A network wake keeps this page and adds two small icons in its corner (branding/tools/make-sleep-icons.py).
omarkable-grid shows them while the tablet sleeps (styles.json roles sleep_landscape and sleep_portrait, the
same files in every style, since every style has the same mark). Black on white, drawn once: the e-ink panel
keeps the picture with no power while the tablet sleeps.

The word is lettered in Caveat (SIL OFL 1.1, the website's hand-written notes: web tools/make-fork-me.py and
make-hero-note.py), turned into SVG paths for just these glyphs, so no font file ships. The mark is
branding/dist/mark.svg as it is.

  python3 -m venv /tmp/ft && /tmp/ft/bin/pip install fonttools
  curl -fsSL -o /tmp/Caveat.ttf 'https://github.com/google/fonts/raw/main/ofl/caveat/Caveat%5Bwght%5D.ttf'
  /tmp/ft/bin/python3 branding/tools/make-sleep-screen.py /tmp/Caveat.ttf     (rsvg-convert and Pillow too)

The font file is checked against the website's pinned SHA-256. The output is committed; device/tests/
test-display.py SleepScreen checks the files by checksum and by where the ink lies.
"""
import hashlib
import os
import re
import subprocess
import sys

CAVEAT_SHA256 = "0bdb6b660482d31531b3945849fba5916b3ef8695da7024a9e6b9ee3c4157988"
WEIGHT = 600                     # between the hero note (700) and the regular cut: reads as a pen line
WORD = "Sleeping"
SCREENS = (("sleep", "Sleeping", "omarkable is sleeping"),)
EM = 230.0                       # px per em on the 2160x1620 panel
MARK = 520.0                     # the mark's side in px (the lock screen's is 540)
GAP = 90.0                       # between the mark's bottom and the top of the word's ink (S, l)
TILT = -3.0                      # degrees: a hand writes slightly uphill
INK, PAPER = "#000000", "#ffffff"
RSVG = os.environ.get("RSVG", "rsvg-convert")
HERE = os.path.dirname(os.path.abspath(__file__))
DIST = os.path.join(HERE, "..", "dist")


def fmt(v):
    s = f"{v:.2f}".rstrip("0").rstrip(".")
    return "0" if s in ("0", "-0") else s


def mark_body():
    """The mark's drawing (its elements inside <svg>, title dropped) and its viewBox side."""
    with open(os.path.join(DIST, "mark.svg"), encoding="utf-8") as f:
        src = f.read()
    side = float(re.search(r'viewBox="0 0 ([0-9.]+) ', src).group(1))
    body = src.split(">", 1)[1].rsplit("</svg>", 1)[0]
    body = re.sub(r"\s*<title>.*?</title>", "", body)
    return body.strip(), side


def lettering(font_path, word=WORD):
    from fontTools.misc.transform import Transform
    from fontTools.pens.boundsPen import BoundsPen
    from fontTools.pens.svgPathPen import SVGPathPen
    from fontTools.pens.transformPen import TransformPen
    from fontTools.ttLib import TTFont
    from fontTools.varLib.instancer import instantiateVariableFont

    data = open(font_path, "rb").read()
    got = hashlib.sha256(data).hexdigest()
    if got != CAVEAT_SHA256:
        sys.exit(f"make-sleep-screen: {font_path} is not the pinned Caveat[wght].ttf (sha256 {got})")
    font = instantiateVariableFont(TTFont(font_path), {"wght": WEIGHT})
    gs, cmap, hmtx = font.getGlyphSet(), font.getBestCmap(), font["hmtx"]
    s = EM / font["head"].unitsPerEm
    pen, bounds, x = SVGPathPen(gs, ntos=fmt), BoundsPen(gs), 0.0
    for ch in word:
        t = Transform().translate(x, 0).scale(s, -s)   # baseline at y 0, y down
        gs[cmap[ord(ch)]].draw(TransformPen(pen, t))
        gs[cmap[ord(ch)]].draw(TransformPen(bounds, t))
        x += hmtx[cmap[ord(ch)]][0] * s
    return pen.getCommands(), bounds.bounds


def screen(w, h, mark, word, title="omarkable is sleeping"):
    body, side = mark
    d, (x0, y0, x1, y1) = word
    # The mark and the word as one group, centered on the page: the word's highest ink (the S and the l)
    # sits GAP under the mark, its descenders (p, g) count in the group's height.
    top = (h - (MARK + GAP + (y1 - y0))) / 2
    mx, my = (w - MARK) / 2, top
    base = my + MARK + GAP - y0
    wx = w / 2 - (x0 + x1) / 2
    return (
        f'<svg xmlns="http://www.w3.org/2000/svg" version="1.1" width="{w}" height="{h}" viewBox="0 0 {w} {h}">\n'
        f'  <title>{title}</title>\n'
        f'  <rect width="{w}" height="{h}" fill="{PAPER}"/>\n'
        f'  <g transform="translate({fmt(mx)} {fmt(my)}) scale({fmt(MARK / side)})">\n    {body}\n  </g>\n'
        f'  <g transform="rotate({fmt(TILT)} {fmt(w / 2)} {fmt(base)}) translate({fmt(wx)} {fmt(base)})">\n'
        f'    <path fill="{INK}" d="{d}"/>\n  </g>\n'
        "</svg>\n")


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    from PIL import Image
    mark = mark_body()
    for stem, text, title in SCREENS:
      word = lettering(sys.argv[1], text)
      for name, w, h in ((stem + "-2160x1620", 2160, 1620), (stem, 1620, 2160)):
        svg = os.path.join(DIST, name + ".svg")
        with open(svg, "w", encoding="utf-8") as f:
            f.write(screen(w, h, mark, word, title))
        out = os.path.join(DIST, name + ".png")
        subprocess.run([RSVG, "--width", str(w), "--height", str(h), svg, "-o", out], check=True)
        im = Image.open(out).convert("RGBA")
        flat = Image.new("RGBA", im.size, PAPER)
        flat.alpha_composite(im)
        flat.convert("L").save(out, optimize=True)   # gray only: the panel shows no color here
        print("wrote", os.path.relpath(svg), os.path.relpath(out))


if __name__ == "__main__":
    main()

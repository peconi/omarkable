#!/usr/bin/env python3
"""Build omarkable's icon font: rootfs/fonts/omarkable.ttf, one glyph, omarkable's mark.

  tools/make-icon-font.py [OUT]      (default: rootfs/fonts/omarkable.ttf beside this repo's tools/)

Needs fonttools (pip install fonttools); exit 3 when it is missing. The output is byte-reproducible
(fixed timestamps), and device/tests/test-omarchy-profile.sh checks the committed font against it.

Why a font: Omarchy's menu draws its own logo as a glyph of its own private-use icon font
(upstream's default/fonts/omarchy/omarchy.ttf, family "omarchy", U+E900, the row field
"iconFont":"omarchy"). omarkable's update row draws omarkable's mark the same way: family
"omarkable", one glyph at U+100000 (the first codepoint of Supplementary Private Use Area-B, which no
font on the tablet uses, so a missing font shows an empty box rather than someone else's mark).

The mark is branding/dist/mark.svg (a page with a folded corner and a winking face) simplified to
read at the menu's icon size (about 4 mm): the inner frame lines and the bottom notch are left out,
and the border, eye, wink and smile are drawn heavier. Size and baseline follow Omarchy's logo glyph
exactly: em 1024, the mark filling the 0..1024 box, advance 1024, ascent 1024, descent 0, the same
OS/2 metrics, so in the menu the two marks sit on the same line at the same size.
"""
import math
import os
import sys

try:
    from fontTools.fontBuilder import FontBuilder
    from fontTools.pens.ttGlyphPen import TTGlyphPen
except ImportError:
    sys.stderr.write("make-icon-font: needs fonttools (pip install fonttools)\n")
    sys.exit(3)

UPEM = 1024
CODEPOINT = 0x100000
SRC = 1200.0          # branding/dist/mark.svg's viewBox side
STAMP = 0x80000000 + 0x40000000  # fixed head.created/modified, so the file is reproducible


def pt(x, y):
    """mark.svg coordinates (y down, 0..1200) to font units (y up, 0..1024)."""
    return (round(x * UPEM / SRC), round((SRC - y) * UPEM / SRC))


def area(poly):
    return sum(x0 * y1 - x1 * y0 for (x0, y0), (x1, y1) in zip(poly, poly[1:] + poly[:1])) / 2.0


def oriented(poly, filled):
    """TrueType fills clockwise contours (negative area with y up); holes run the other way."""
    poly = [pt(x, y) for x, y in poly]
    a = area(poly)
    if (filled and a > 0) or (not filled and a < 0):
        poly = poly[::-1]
    return poly


def polygon(pen, poly, filled=True):
    p = oriented(poly, filled)
    pen.moveTo(p[0])
    for q in p[1:]:
        pen.lineTo(q)
    pen.closePath()


def circle(pen, cx, cy, r):
    """Eight quadratic arcs, clockwise in font units (y up)."""
    on = [pt(cx + r * math.cos(-k * math.pi / 4), cy + r * math.sin(-k * math.pi / 4)) for k in range(8)]
    ro = r / math.cos(math.pi / 8)
    off = [pt(cx + ro * math.cos(-(k + 0.5) * math.pi / 4), cy + ro * math.sin(-(k + 0.5) * math.pi / 4)) for k in range(8)]
    # Angles run toward negative y in SVG (up on the page), i.e. counterclockwise on screen in SVG and
    # clockwise once y is flipped: check, and reverse if needed.
    if area(on) > 0:
        on, off = on[::-1], [off[(-k - 2) % 8] for k in range(8)]
    pen.moveTo(on[0])
    for k in range(8):
        pen.qCurveTo(off[k], on[(k + 1) % 8])
    pen.closePath()


def stroke(pen, points, width):
    """A polyline with round caps and joins: one quad per segment plus a disc at every vertex
    (overlapping contours of one direction fill as their union under TrueType's nonzero rule)."""
    h = width / 2.0
    for (x0, y0), (x1, y1) in zip(points, points[1:]):
        dx, dy = x1 - x0, y1 - y0
        n = math.hypot(dx, dy)
        nx, ny = -dy / n * h, dx / n * h
        polygon(pen, [(x0 + nx, y0 + ny), (x1 + nx, y1 + ny), (x1 - nx, y1 - ny), (x0 - nx, y0 - ny)])
    for x, y in points:
        circle(pen, x, y, h)


def curve_stroke(pen, p0, c, p1, width, steps=16):
    """A quadratic curve stroked with round caps: its offset outline as one polygon, plus end discs."""
    h = width / 2.0
    left, right = [], []
    for i in range(steps + 1):
        t = i / float(steps)
        x = (1 - t) ** 2 * p0[0] + 2 * (1 - t) * t * c[0] + t * t * p1[0]
        y = (1 - t) ** 2 * p0[1] + 2 * (1 - t) * t * c[1] + t * t * p1[1]
        dx = 2 * (1 - t) * (c[0] - p0[0]) + 2 * t * (p1[0] - c[0])
        dy = 2 * (1 - t) * (c[1] - p0[1]) + 2 * t * (p1[1] - c[1])
        n = math.hypot(dx, dy)
        left.append((x - dy / n * h, y + dx / n * h))
        right.append((x + dy / n * h, y - dx / n * h))
    polygon(pen, left + right[::-1])
    circle(pen, p0[0], p0[1], h)
    circle(pen, p1[0], p1[1], h)


def mark():
    pen = TTGlyphPen(None)
    # The page with its folded corner (mark.svg's first path, without the bottom notch); the border is
    # 115 of 1200 instead of 80 so it stays a solid line at the menu's size.
    polygon(pen, [(0, 0), (880, 0), (1200, 320), (1200, 1200), (0, 1200)])
    b = 115
    polygon(pen, [(b, b), (880 - b * 0.3, b), (880 - b * 0.3, 320 + b * 0.3), (1200 - b, 320 + b * 0.3),
                  (1200 - b, 1200 - b), (b, 1200 - b)], filled=False)
    # The face: the open eye, the wink and the smile, where mark.svg has them, drawn heavier.
    circle(pen, 440, 490, 100)
    stroke(pen, [(680, 405), (800, 490), (680, 575)], 100)
    curve_stroke(pen, (430, 730), (600, 880), (770, 730), 100)
    return pen.glyph()


def build(out):
    fb = FontBuilder(UPEM, isTTF=True)
    fb.font.recalcTimestamp = False
    fb.setupGlyphOrder([".notdef", "omarkable"])
    fb.setupCharacterMap({CODEPOINT: "omarkable"})
    fb.setupGlyf({".notdef": TTGlyphPen(None).glyph(), "omarkable": mark()})
    fb.setupHorizontalMetrics({".notdef": (UPEM, 0), "omarkable": (UPEM, 0)})
    # Omarchy's logo font's vertical metrics, value for value (omarchy.ttf: hhea 1024/0/0,
    # OS/2 typo 1024/0/92, win 1116/0), so Qt gives both icon fonts the same line box and baseline.
    fb.setupHorizontalHeader(ascent=1024, descent=0, lineGap=0)
    fb.setupNameTable({"familyName": "omarkable", "styleName": "Regular", "uniqueFontIdentifier": "omarkable icon font 1.0",
                       "fullName": "omarkable", "psName": "omarkable", "version": "Version 1.000",
                       "copyright": "omarkable contributors; the omarkable mark, see the repository's LICENSE and NOTICE"})
    fb.setupOS2(version=4, sTypoAscender=1024, sTypoDescender=0, sTypoLineGap=92, usWinAscent=1116, usWinDescent=0,
                fsSelection=0xC0, achVendID="OMK ", usWeightClass=400)
    fb.setupPost()
    fb.setupHead(unitsPerEm=UPEM, created=STAMP, modified=STAMP)
    fb.font["head"].created = fb.font["head"].modified = STAMP
    os.makedirs(os.path.dirname(os.path.abspath(out)), exist_ok=True)
    fb.save(out)


if __name__ == "__main__":
    here = os.path.dirname(os.path.abspath(__file__))
    target = sys.argv[1] if len(sys.argv) > 1 else os.path.join(here, "..", "rootfs", "fonts", "omarkable.ttf")
    build(target)
    print(os.path.normpath(target))

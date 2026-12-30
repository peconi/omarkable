#!/usr/bin/env python3
"""Build the omarkable marks, wordmarks and screens (SVG and PNG) in branding/dist/.

Usage: python3 branding/tools/build.py        (needs rsvg-convert on PATH or in $RSVG, and Pillow)

Everything is drawn from numbers in this file, so the artwork can be re-made or tweaked, and
two runs give byte-identical output. There are two styles that share the mark; the session's
settings code finds every file through branding/dist/styles.json:

- The mark is the official Omarchy logo grid (15 x 15 cells of 80 units, viewBox 1200; see
  branding/upstream/omarchy-logo.svg) turned into a sheet of paper: the top-right corner is
  folded over (a solid dog-ear, 4 x 4 cells), the inner frame opens towards the fold, and a
  winking terminal face (dot eye, ">" prompt eye, smile) lives in the inner square. All frame
  edges sit on the 80-unit grid, so at 30 px every cell is exactly 2 px.
- Style "main" (branding/dist/): "omarkable" in monoline geometric lettering drawn as stroked
  paths with round caps, every letter in ONE weight, with a hand-drawn pen stroke under the
  whole word: a filled swoosh, blunt where the pen lands on the left, thinning to a point on
  the right and rising slightly (the spirit of the pen stroke under "never" on an earlier product page's
  get page). No font is needed at runtime.
- Style "omarchy" (branding/dist/style2/, the same file names): round-3 concept r3-c3's block
  capitals (Omarchy's own wordmark lettering, read from branding/concepts/round3/
  r3-c3-wordmark.svg) with the same pen stroke under the whole word. Their 51 x 50 unit cells
  become square 50-unit cells, and every raster puts them on whole pixels (1 cell = 1 px in
  the 32 px bar, 2 px at @2x, a whole number of pixels on the screens), so the letters are
  crisp. The build fails if a letter edge lands between pixels.
- Screens for both styles: landscape 2160 x 1620 (the session runs rotated, with the Type
  Folio) wallpaper, boot splash (with an empty band, BOOT_TEXT, where the panel bridge draws
  its status line) and lock screen, plus the portrait 1620 x 2160 lock screen.
"""
import json, math, os, re, subprocess, sys

from PIL import Image

HERE = os.path.dirname(os.path.abspath(__file__))
BRANDING = os.path.dirname(HERE)
DIST = os.path.join(BRANDING, "dist")
DIST2 = os.path.join(DIST, "style2")
R3C3 = os.path.join(BRANDING, "concepts", "round3", "r3-c3-wordmark.svg")
RSVG = os.environ.get("RSVG", "rsvg-convert")

INK = "#000000"
ACCENT = "#678549"  # a mid green from the official Omarchy OMA logo palette, dark enough for e-ink
ON_DARK = "#ffffff"  # the ink of the white variants (mark-white.svg, wordmark-white.svg) for dark pages

# ---------------------------------------------------------------- mark (Omarchy grid, 1200 units)
C = 80  # one grid cell


def rect(c0, r0, c1, r1):
    """Cells c0..c1 x r0..r1 inclusive, as a closed subpath."""
    x0, y0, x1, y1 = c0 * C, r0 * C, (c1 + 1) * C, (r1 + 1) * C
    return f"M{x0} {y0}H{x1}V{y1}H{x0}Z"


def mark_frame():
    """The sheet as one evenodd path (outer edge, inner edge), plus the dog-ear triangle.

    The inner edge steps around the dog-ear along grid lines (x = 880, y = 320), so the
    folded-over corner is solid black and part of the frame; the separate triangle is only
    painted on top in the accent variant.
    """
    f = 4 * C            # fold size: 320 units, 4 cells
    k = 1200 - f         # the fold starts at x = 880 on the top edge
    outer = f"M0 0H{k}L1200 {f}V1200H{9 * C}V{14 * C}H{8 * C}V1200H0Z"  # bottom gap at column 8
    inner = f"M{C} {C}H{k}V{f}H{14 * C}V{14 * C}H{C}Z"
    flap = f"M{k} 0L1200 {f}H{k}Z"
    return outer + inner, flap


def fmt(v):
    s = f"{v:.2f}".rstrip("0").rstrip(".")
    return "0" if s == "-0" else s


def num(v):
    """Like fmt, with 6 decimals: transforms of the screens, where 2 decimals would move pixels."""
    s = f"{v:.6f}".rstrip("0").rstrip(".")
    return "0" if s == "-0" else s


def mark_inner():
    """Bridges and the inner frame (union of cell rectangles, nonzero fill)."""
    parts = [
        rect(7, 1, 7, 1),    # top bridge (as in the Omarchy logo)
        rect(1, 7, 1, 7),    # left bridge
        rect(7, 13, 7, 13),  # bottom bridge
        rect(2, 2, 7, 2),    # inner top, left part
        rect(2, 2, 2, 12),   # inner left
        rect(2, 12, 12, 12), # inner bottom
        rect(12, 5, 12, 12), # inner right, starting below the fold with one free cell
    ]
    return "".join(parts)


# Face: stroke = one cell; positions checked at 30 px (1 cell = 2 px).
FACE_EYE = (440, 480, 80)                               # dot eye: cx, cy, r
FACE_PROMPT = [(690, 410), (790, 480), (690, 550)]      # ">" eye
FACE_SMILE = "M440 720Q600 860 760 720"                 # smile


def mark_svg(accent=False, pad=0, size=None):
    frame, flap = mark_frame()
    v0, vs = -pad, 1200 + 2 * pad
    size = size or 120
    col = ACCENT if accent else INK
    pts = "L".join(f"{x} {y}" for x, y in FACE_PROMPT)
    flap_el = f'  <path fill="{ACCENT}" d="{flap}"/>\n' if accent else ""
    return f"""<svg xmlns="http://www.w3.org/2000/svg" version="1.1" width="{size}" height="{size}" viewBox="{v0} {v0} {vs} {vs}">
  <title>omarkable mark</title>
  <path fill="{INK}" fill-rule="evenodd" d="{frame}"/>
{flap_el}  <path fill="{INK}" d="{mark_inner()}"/>
  <circle fill="{INK}" cx="{FACE_EYE[0]}" cy="{FACE_EYE[1]}" r="{FACE_EYE[2]}"/>
  <path fill="none" stroke="{col}" stroke-width="{C}" stroke-linecap="round" stroke-linejoin="round" d="M{pts}"/>
  <path fill="none" stroke="{INK}" stroke-width="{C}" stroke-linecap="round" d="{FACE_SMILE}"/>
</svg>
"""


def mark_group(tx, ty, px, accent, indent=2):
    """The mark as a <g> placed at (tx, ty), px wide; used by the screens."""
    frame, flap = mark_frame()
    s = " " * indent
    col = ACCENT if accent else INK
    pts = "L".join(f"{x} {y}" for x, y in FACE_PROMPT)
    flap_el = f'{s}  <path fill="{ACCENT}" d="{flap}"/>\n' if accent else ""
    return (f'{s}<g transform="translate({num(tx)} {num(ty)}) scale({num(px / 1200)})">\n'
            f'{s}  <path fill="{INK}" fill-rule="evenodd" d="{frame}"/>\n'
            f'{flap_el}{s}  <path fill="{INK}" d="{mark_inner()}"/>\n'
            f'{s}  <circle fill="{INK}" cx="{FACE_EYE[0]}" cy="{FACE_EYE[1]}" r="{FACE_EYE[2]}"/>\n'
            f'{s}  <path fill="none" stroke="{col}" stroke-width="{C}" stroke-linecap="round" '
            f'stroke-linejoin="round" d="M{pts}"/>\n'
            f'{s}  <path fill="none" stroke="{INK}" stroke-width="{C}" stroke-linecap="round" d="{FACE_SMILE}"/>\n'
            f'{s}</g>')


# ---------------------------------------------------------------- pen stroke (the underline)
# A filled swoosh along a quadratic centre line, in SVG coordinates (y down). It lands blunt on
# the left (a round cap, PEN_START of the full width), swells to full width at PEN_PEAK of its
# length, then thins to a point at the right end. The centre line rises by `rise` and levels off
# towards the right (the control point sits at the end's height), like a quick pen flick.
PEN_START, PEN_PEAK, PEN_TAPER, PEN_CTRL = 0.62, 0.28, 1.15, 0.36
PEN_SAMPLES = 32


def pen_width(t, T):
    if t <= PEN_PEAK:
        s = t / PEN_PEAK
        return T * (PEN_START + (1 - PEN_START) * (1 - (1 - s) ** 2))
    s = (t - PEN_PEAK) / (1 - PEN_PEAK)
    return T * (1 - s ** PEN_TAPER)


def _quad(p0, p1, p2, t):
    u = 1 - t
    return (u * u * p0[0] + 2 * u * t * p1[0] + t * t * p2[0],
            u * u * p0[1] + 2 * u * t * p1[1] + t * t * p2[1])


def _quad_d(p0, p1, p2, t):
    u = 1 - t
    return (2 * u * (p1[0] - p0[0]) + 2 * t * (p2[0] - p1[0]),
            2 * u * (p1[1] - p0[1]) + 2 * t * (p2[1] - p1[1]))


def _edges(p0, p1, p2, T, n):
    up, lo = [], []
    for i in range(n + 1):
        t = i / n
        x, y = _quad(p0, p1, p2, t)
        dx, dy = _quad_d(p0, p1, p2, t)
        ln = math.hypot(dx, dy)
        nx, ny = dy / ln, -dx / ln       # unit normal pointing up (y down)
        h = pen_width(t, T) / 2
        up.append((x + nx * h, y + ny * h))
        lo.append((x - nx * h, y - ny * h))
    return up, lo


def _smooth(pts):
    """Catmull-Rom spline through pts as cubic Bezier segments (the path is already at pts[0])."""
    out = []
    for i in range(len(pts) - 1):
        a = pts[i - 1] if i > 0 else pts[i]
        b, c = pts[i], pts[i + 1]
        d = pts[i + 2] if i + 2 < len(pts) else c
        c1 = (b[0] + (c[0] - a[0]) / 6, b[1] + (c[1] - a[1]) / 6)
        c2 = (c[0] - (d[0] - b[0]) / 6, c[1] - (d[1] - b[1]) / 6)
        out.append(f"C{fmt(c1[0])} {fmt(c1[1])} {fmt(c2[0])} {fmt(c2[1])} {fmt(c[0])} {fmt(c[1])}")
    return "".join(out)


def pen_stroke(x0, x1, bottom, gap, rise, T):
    """The underline from x0 to x1, placed so its top edge stays `gap` below the letters.

    bottom(x) gives the lowest ink of the letters at x (SVG y), or None where there is none.
    Returns (path d, (bx0, by0, bx1, by1) bounding box of the ink).
    """
    r0 = pen_width(0, T) / 2
    p0 = (x0 + r0, 0.0)
    p2 = (x1, -rise)
    p1 = (p0[0] + PEN_CTRL * (x1 - p0[0]), -rise)
    # Drop the stroke until its upper edge clears every letter by `gap` (checked densely).
    up, _ = _edges(p0, p1, p2, T, 400)
    dy = max(bottom(x) + gap - y for x, y in up if bottom(x) is not None)
    p0, p1, p2 = [(x, y + dy) for x, y in (p0, p1, p2)]
    up, lo = _edges(p0, p1, p2, T, PEN_SAMPLES)
    d = (f"M{fmt(up[0][0])} {fmt(up[0][1])}" + _smooth(up) + _smooth(lo[::-1])
         + f"A{fmt(r0)} {fmt(r0)} 0 0 1 {fmt(up[0][0])} {fmt(up[0][1])}Z")
    fine_up, fine_lo = _edges(p0, p1, p2, T, 400)
    pts = fine_up + fine_lo
    # the round cap reaches r0 behind the start point, against the start tangent
    tx, ty = _quad_d(p0, p1, p2, 0)
    ln = math.hypot(tx, ty)
    pts.append((p0[0] - tx / ln * r0, p0[1] - ty / ln * r0))
    pts.append((p0[0], p0[1] + r0))
    xs, ys = [p[0] for p in pts], [p[1] for p in pts]
    return d, (min(xs), min(ys), max(xs), max(ys))


# ---------------------------------------------------------------- wordmark (monoline, y-up maths)
X = 50.0     # x-height (ink)
A = 72.0     # ascender (ink)
OV = 1.5     # overshoot of round shapes
W = 11.0     # the one stroke weight of every letter
SB = {"S": 5.0, "O": 3.2, "D": 1.8}  # sidebearings by side shape: straight, round, diagonal/open
# Pen underline under the main wordmark: full width, gap to the letters, rise, overhang right.
MAIN_PEN = dict(T=12.5, gap=10.0, rise=15.0, over=0.05)


class Pen:
    """Collects centre-line path data in y-up coordinates; converts to SVG (y-down) on output."""

    def __init__(self):
        self.d = []

    def M(self, x, y):
        self.d.append(("M", x, y))

    def L(self, x, y):
        self.d.append(("L", x, y))

    def Arc(self, r, large, sweep_ccw, x, y):
        # sweep_ccw in y-up maths becomes sweep-flag 0 in SVG (y-down flips orientation)
        self.d.append(("A", r, large, 0 if sweep_ccw else 1, x, y))

    def circle(self, cx, cy, r):
        self.M(cx + r, cy)
        self.Arc(r, 1, True, cx - r, cy)
        self.Arc(r, 1, True, cx + r, cy)
        self.d.append(("Z",))

    def svg(self, ox, base):
        out = []
        for c in self.d:
            if c[0] in "ML":
                out.append(f"{c[0]}{fmt(ox + c[1])} {fmt(base - c[2])}")
            elif c[0] == "A":
                _, r, large, sweep, x, y = c
                out.append(f"A{fmt(r)} {fmt(r)} 0 {large} {sweep} {fmt(ox + x)} {fmt(base - y)}")
            else:
                out.append("Z")
        return "".join(out)


def bowl_r(w):
    return (X + 2 * OV - w) / 2


def g_o(w):
    p, r = Pen(), bowl_r(w)
    p.circle(w / 2 + r, X / 2, r)
    return p, 2 * r + w, "O", "O"


def g_a(w):
    p, r = Pen(), bowl_r(w)
    cx = w / 2 + r
    p.circle(cx, X / 2, r)
    p.M(cx + r, X - w / 2)
    p.L(cx + r, w / 2)
    return p, 2 * r + w, "O", "S"


def g_b(w):
    p, r = Pen(), bowl_r(w)
    x0 = w / 2
    p.M(x0, A - w / 2)
    p.L(x0, w / 2)
    p.circle(x0 + r, X / 2, r)
    return p, 2 * r + w, "S", "O"


def g_m(w, ra):
    p = Pen()
    x0 = w / 2
    top = X - w / 2 + OV * 0.6
    yc = top - ra
    p.M(x0, X - w / 2)  # left stem reaches the x-height, the arch springs from it
    p.L(x0, w / 2)
    for i in range(2):
        xs = x0 + 2 * ra * i
        p.M(xs, yc)
        p.Arc(ra, 0, False, xs + 2 * ra, yc)
        p.L(xs + 2 * ra, w / 2)
    return p, 4 * ra + w, "S", "S"


def g_r(w, rr, tail):
    p = Pen()
    x0 = w / 2
    top = X - w / 2 + OV * 0.6
    yc = top - rr
    p.M(x0, X - w / 2)
    p.L(x0, w / 2)
    p.M(x0, yc)
    p.Arc(rr, 0, False, x0 + rr, top)
    p.L(x0 + rr + tail, top)
    return p, rr + tail + w, "S", "D"


def g_k(w, arm, leg, jy, split):
    p = Pen()
    x0 = w / 2
    p.M(x0, A - w / 2)
    p.L(x0, w / 2)
    ax, ay = x0 + arm, X - w / 2
    p.M(ax, ay)
    p.L(x0, jy)
    sx, sy = x0 + (ax - x0) * split, jy + (ay - jy) * split
    p.M(sx, sy)
    p.L(x0 + leg, w / 2)
    return p, max(arm, leg) + w, "S", "D"


def g_l(w):
    p = Pen()
    p.M(w / 2, A - w / 2)
    p.L(w / 2, w / 2)
    return p, w, "S", "S"


def g_e(w, end_deg):
    p, r = Pen(), bowl_r(w)
    cx, cy = w / 2 + r, X / 2
    p.M(cx - r, cy)
    p.L(cx + r, cy)
    ex, ey = cx + r * math.cos(math.radians(end_deg)), cy + r * math.sin(math.radians(end_deg))
    p.Arc(r, 1, True, ex, ey)  # from the bar's right end, up and around counter-clockwise
    return p, 2 * r + w, "O", "O"


LETTERS = [
    ("o", lambda: g_o(W)),
    ("m", lambda: g_m(W, 15.0)),
    ("a", lambda: g_a(W)),
    ("r", lambda: g_r(W, 13.5, 5.0)),
    ("k", lambda: g_k(W, 27.0, 28.5, 17.0, 0.42)),
    ("a", lambda: g_a(W)),
    ("b", lambda: g_b(W)),
    ("l", lambda: g_l(W)),
    ("e", lambda: g_e(W, -38.0)),
]


def wordmark_geometry():
    """Main wordmark: (letters d, underline d, ink box (x0, y0, x1, y1, letters' centre x)).

    SVG units, baseline at y = A.

    Letter ink spans x 0..width and y 0 (ascender top) .. A + OV (round overshoot).
    """
    x, ds, prev_r = 0.0, [], None
    for ch, fn in LETTERS:
        pen, width, ls, rs = fn()
        if prev_r is not None:
            x += SB[prev_r] + SB[ls]
        ds.append(pen.svg(x, A))
        x += width
        prev_r = rs
    width = x
    p = MAIN_PEN
    under, ub = pen_stroke(0.0, width * (1 + p["over"]),
                           lambda px: A + OV if 0 <= px <= width else None, p["gap"], p["rise"], p["T"])
    box = (min(0.0, ub[0]), 0.0, max(width, ub[2]), max(A + OV, ub[3]), width / 2)
    return "".join(ds), under, box


def main_body(accent, indent, pen=True):
    letters, under, box = wordmark_geometry()
    s = " " * indent
    col = ACCENT if accent else INK
    body = (f'{s}<path fill="none" stroke="{INK}" stroke-width="{fmt(W)}" stroke-linecap="round" '
            f'stroke-linejoin="round" d="{letters}"/>')
    if pen:
        body += f'\n{s}<path fill="{col}" d="{under}"/>'
    return body, box


# ---------------------------------------------------------------- style 2: Omarchy lettering
# r3-c3's capitals are drawn on Omarchy's wordmark grid of 51 x 50 unit cells. Here every cell
# is S2_U x S2_U (square), so a raster with a whole number of pixels per cell, placed on a whole
# pixel, has every letter edge on a pixel boundary. The pen gap is 2 cells: 2 clear pixel rows
# between letters and pen stroke in the 32 px bar, as in the main wordmark.
S2_U = 50.0
S2_PEN = dict(T=150.0, gap=100.0, rise=170.0, over=0.05)


def _cell(v, size, what):
    c = v / size
    if abs(c - round(c)) > 1e-9:
        sys.exit(f"build.py: {what} {v} in {R3C3} is not on the {size}-unit grid")
    return int(round(c))


def s2_outlines():
    """r3-c3's nine letter outlines as M/H/V/Z commands in whole cells (column, row)."""
    with open(R3C3) as f:
        src = f.read()
    g = re.search(r'<g fill-rule="evenodd">(.*?)</g>', src, re.S)
    ds = re.findall(r'<path d="([^"]+)"/>', g.group(1)) if g else []
    if len(ds) != 9:
        sys.exit(f"build.py: expected 9 letter paths in {R3C3}, found {len(ds)}")
    out = []
    for d in ds:
        cmds = []
        for cmd, nums in re.findall(r"([MHVZ])([^MHVZ]*)", d):
            v = [float(n) for n in nums.replace(",", " ").split()]
            if cmd == "M":
                cmds.append(("M", _cell(v[0], 51, "x"), _cell(v[1], 50, "y")))
            elif cmd == "H":
                cmds.append(("H", _cell(v[0], 51, "x")))
            elif cmd == "V":
                cmds.append(("V", _cell(v[0], 50, "y")))
            else:
                cmds.append(("Z",))
        out.append(cmds)
    return out


def s2_geometry():
    """(letters d, underline d, ink box (x0, y0, x1, y1, letters' centre x), grid).

    grid = (units per cell, letters' left, right, top), all in SVG units.
    """
    u = S2_U
    d, hseg = [], []  # hseg: (x0, x1, y) of every horizontal edge, for the pen's clearance
    for cmds in s2_outlines():
        x = y = sx = sy = 0
        for c in cmds:
            if c[0] == "M":
                x, y = sx, sy = c[1], c[2]
                d.append(f"M{fmt(x * u)} {fmt(y * u)}")
            elif c[0] == "H":
                hseg.append((min(x, c[1]) * u, max(x, c[1]) * u, y * u))
                x = c[1]
                d.append(f"H{fmt(x * u)}")
            elif c[0] == "V":
                y = c[1]
                d.append(f"V{fmt(y * u)}")
            else:
                if y == sy and x != sx:
                    hseg.append((min(x, sx) * u, max(x, sx) * u, y * u))
                x, y = sx, sy
                d.append("Z")
    x0 = min(s[0] for s in hseg)
    x1 = max(s[1] for s in hseg)
    top = min(s[2] for s in hseg)  # the M's raised centre, row 0

    def bottom(px):
        ys = [y for a, b, y in hseg if a <= px <= b]
        return max(ys) if ys else None

    p = S2_PEN
    under, ub = pen_stroke(x0, x0 + (x1 - x0) * (1 + p["over"]), bottom, p["gap"], p["rise"], p["T"])
    low = max(s[2] for s in hseg)
    box = (min(x0, ub[0]), top, max(x1, ub[2]), max(low, ub[3]), (x0 + x1) / 2)
    return "".join(d), under, box, (u, x0, x1, top)


def s2_body(accent, indent, pen=True):
    letters, under, box, _ = s2_geometry()
    s = " " * indent
    col = ACCENT if accent else INK
    body = f'{s}<path fill="{INK}" fill-rule="evenodd" d="{letters}"/>'
    if pen:
        body += f'\n{s}<path fill="{col}" d="{under}"/>'
    return body, box


def s2_grid():
    return s2_geometry()[3]


# ---------------------------------------------------------------- wordmark documents
def wordmark_doc(body_fn, accent=False, margin=2.0, bar_px=None, grid=None, pen=True):
    """A standalone wordmark SVG.

    bar_px=None: the ink box plus `margin` units, at its natural size.
    bar_px=h: a canvas h px tall with the ink filling h - 2 px (1 px clear at top and bottom,
    as the mark), the letters centred left to right (the pen tip overhangs to the right), and
    the width rounded up to whole pixels (at least 4 px clear left and right), so the PNG is
    not resampled.
    bar_px=h with grid=(units per cell, letters' left, right, top): one letter cell per pixel
    at 32 px (2 at 64 px) instead, the letter grid placed on whole pixels and the ink centred
    top to bottom to the nearest pixel.
    """
    body, (bx0, by0, bx1, by1, cx) = body_fn(accent, 2, pen=pen)
    iw, ih = bx1 - bx0, by1 - by0
    if bar_px and grid:
        k = bar_px // 32
        gu, gx0, gx1, gy0 = grid
        if by0 != gy0:
            sys.exit("build.py: the snapped bar expects the ink to start on the letter grid's top")
        u = gu / k                                # units per pixel
        cols = round((gx1 - gx0) / gu)
        ink1 = ih / gu                            # ink height in 1x pixels
        half = max(cx - bx0, bx1 - cx) / gu
        w1 = math.ceil(2 * half + 8)
        left1 = (w1 - cols) // 2
        top1 = math.floor((32 - ink1) / 2 + 0.5)
        if top1 < 1 or top1 + ink1 > 31 or (bx1 - gx0) / gu + left1 > w1 - 4 or left1 + (bx0 - gx0) / gu < 4:
            sys.exit("build.py: the snapped bar wordmark does not fit its canvas")
        wpx, hpx = w1 * k, bar_px
        vx, vy, vw, vh = gx0 - left1 * k * u, gy0 - top1 * k * u, wpx * u, hpx * u
    elif bar_px:
        k = bar_px / 32              # 1 at 1x, 2 at @2x
        u = ih / 30 / k              # units per pixel: 30 px of ink at 1x, 1 px clear top and bottom
        half = max(cx - bx0, bx1 - cx)
        wpx = int(k * math.ceil(2 * half / (u * k) + 8))  # whole pixels, the @2x exactly twice the 1x
        hpx = bar_px
        vw, vh = wpx * u, hpx * u
        vx, vy = cx - vw / 2, by0 - (vh - ih) / 2
    else:
        vx, vy, vw, vh = bx0 - margin, by0 - margin, iw + 2 * margin, ih + 2 * margin
        wpx, hpx = vw, vh
    return f"""<svg xmlns="http://www.w3.org/2000/svg" version="1.1" width="{fmt(wpx)}" height="{fmt(hpx)}" viewBox="{fmt(vx)} {fmt(vy)} {fmt(vw)} {fmt(vh)}">
  <title>omarkable</title>
{body}
</svg>
""", (wpx, hpx)


# ---------------------------------------------------------------- lock screen (1620 x 2160 portrait)
def lockscreen_svg(accent=False):
    """The main style's portrait lock screen, as merged (kept byte for byte)."""
    W_, H_ = 1620, 2160
    mark_px = 560
    word_w = 1080  # ink width of the wordmark including the pen stroke
    body, (bx0, by0, bx1, by1, cx) = main_body(accent, 4)
    s = word_w / (bx1 - bx0)
    word_h = (by1 - by0) * s
    gap = 140
    total = mark_px + gap + word_h
    y0 = (H_ - total) / 2 - 60  # a little above centre, where the eye expects it
    frame, flap = mark_frame()
    ms = mark_px / 1200
    col = ACCENT if accent else INK
    pts = "L".join(f"{x} {y}" for x, y in FACE_PROMPT)
    flap_el = f'    <path fill="{ACCENT}" d="{flap}"/>\n' if accent else ""
    return f"""<svg xmlns="http://www.w3.org/2000/svg" version="1.1" width="{W_}" height="{H_}" viewBox="0 0 {W_} {H_}">
  <rect width="{W_}" height="{H_}" fill="#ffffff"/>
  <g transform="translate({fmt((W_ - mark_px) / 2)} {fmt(y0)}) scale({fmt(ms)})">
    <path fill="{INK}" fill-rule="evenodd" d="{frame}"/>
{flap_el}    <path fill="{INK}" d="{mark_inner()}"/>
    <circle fill="{INK}" cx="{FACE_EYE[0]}" cy="{FACE_EYE[1]}" r="{FACE_EYE[2]}"/>
    <path fill="none" stroke="{col}" stroke-width="{C}" stroke-linecap="round" stroke-linejoin="round" d="M{pts}"/>
    <path fill="none" stroke="{INK}" stroke-width="{C}" stroke-linecap="round" d="{FACE_SMILE}"/>
  </g>
  <g transform="translate({fmt(W_ / 2 - cx * s)} {fmt(y0 + mark_px + gap - by0 * s)}) scale({fmt(s)})">
{body}
  </g>
</svg>
"""


# ---------------------------------------------------------------- screens (wallpaper, boot, lock)
LAND = (2160, 1620)   # the session's landscape output (the panel is 1620 x 2160, rotated)
PORT = (1620, 2160)
# The boot splash leaves this band (x, y, width, height in the landscape PNG) pure white for the
# panel bridge, which draws one centred status line ("starting...") in it while the session
# starts. The same for both styles; the lockup's ink ends BOOT_TEXT_GAP px above it.
BOOT_TEXT = (480, 1270, 1200, 80)
BOOT_TEXT_GAP = 96
# Lockup per screen: mark px (a multiple of 15, so the 80-unit grid lands on whole pixels), the
# gap under it, the wordmark's ink width (style 2: the nearest whole px per letter cell) and an
# optical lift above the centre.
SCREENS = {
    "wallpaper": dict(size=LAND, mark=300, gap=75, word=600, lift=30),
    "boot": dict(size=LAND, mark=600, gap=120, word=900, bottom=BOOT_TEXT[1] - BOOT_TEXT_GAP),
    "lock-land": dict(size=LAND, mark=540, gap=135, word=1080, lift=40),
    "lock-port": dict(size=PORT, mark=570, gap=140, word=1080, lift=60),  # style 2 only
}


def screen_svg(style, size, mark, gap, word, lift=0.0, bottom=None, accent=False, letters_only=False):
    """A white screen with the mark centred above the wordmark (letters centred under the mark).

    letters_only: just the style-2 letters at their place, no background, mark or pen (for the
    crispness check). Returns (svg, (letters' left, top, px per letter cell or None)).
    """
    W_, H_ = size
    st = STYLES[style]
    if mark % 15:
        sys.exit(f"build.py: mark size {mark} px is not a multiple of 15")
    body, (bx0, by0, bx1, by1, cx) = st["body"](accent, 4, pen=not letters_only)
    grid = st["grid"]() if st["grid"] else None
    if grid:
        gu, gx0, gx1, gy0 = grid
        c = max(1, round(word * gu / (bx1 - bx0)))  # whole px per letter cell
        s = c / gu
    else:
        c, s = None, word / (bx1 - bx0)
    word_h = (by1 - by0) * s
    if bottom is None:
        y0 = round((H_ - (mark + gap + word_h)) / 2 - lift)
    else:
        y0 = math.floor(bottom - word_h) - gap - mark
    wy = y0 + mark + gap  # top of the wordmark's ink
    if grid:
        left = round(W_ / 2 - (gx1 - gx0) * s / 2)
        tx, ty = left - gx0 * s, wy - by0 * s
    else:
        left = None
        tx, ty = W_ / 2 - cx * s, wy - by0 * s
    out = [f'<svg xmlns="http://www.w3.org/2000/svg" version="1.1" width="{W_}" height="{H_}" viewBox="0 0 {W_} {H_}">']
    if not letters_only:
        out.append(f'  <rect width="{W_}" height="{H_}" fill="#ffffff"/>')
        out.append(mark_group(round((W_ - mark) / 2), y0, mark, accent))
    out.append(f'  <g transform="translate({num(tx)} {num(ty)}) scale({num(s)})">\n{body}\n  </g>')
    return "\n".join(out) + "\n</svg>\n", (left, wy, c)


# ---------------------------------------------------------------- output
STYLES = {
    "main": dict(name="Paper Wink", out=DIST, prefix="", body=main_body, grid=None, margin=2.0),
    "omarchy": dict(name="Omarchy lettering", out=DIST2, prefix="style2/", body=s2_body, grid=s2_grid,
                    margin=S2_U),
}
# styles.json keys -> file names (the same in every style's folder)
FILES = [
    ("mark", "mark.svg"), ("mark_accent", "mark-accent.svg"),
    ("mark_bar", "mark-bar.png"), ("mark_bar_2x", "mark-bar@2x.png"),
    ("mark_bar_accent", "mark-bar-accent.png"), ("mark_bar_accent_2x", "mark-bar-accent@2x.png"),
    ("wordmark", "wordmark.svg"), ("wordmark_accent", "wordmark-accent.svg"),
    ("wordmark_bar", "wordmark-bar.png"), ("wordmark_bar_2x", "wordmark-bar@2x.png"),
    ("wordmark_bar_accent", "wordmark-bar-accent.png"), ("wordmark_bar_accent_2x", "wordmark-bar-accent@2x.png"),
    ("lockscreen_portrait", "lockscreen.png"), ("lockscreen_portrait_svg", "lockscreen.svg"),
    ("lockscreen_portrait_accent", "lockscreen-accent.png"),
    ("lockscreen_portrait_accent_svg", "lockscreen-accent.svg"),
    ("lockscreen_landscape", "lockscreen-2160x1620.png"), ("lockscreen_landscape_svg", "lockscreen-2160x1620.svg"),
    ("lockscreen_landscape_accent", "lockscreen-accent-2160x1620.png"),
    ("lockscreen_landscape_accent_svg", "lockscreen-accent-2160x1620.svg"),
    ("wallpaper", "wallpaper-2160x1620.png"), ("wallpaper_svg", "wallpaper-2160x1620.svg"),
    ("wallpaper_accent", "wallpaper-accent-2160x1620.png"), ("wallpaper_accent_svg", "wallpaper-accent-2160x1620.svg"),
    ("boot", "boot-2160x1620.png"), ("boot_svg", "boot-2160x1620.svg"),
]
# The sleep screen (branding/tools/make-sleep-screen.py, run on its own: it needs fontTools and the pinned
# Caveat font): one set at the top of dist/ for every style, since every style has the same mark.
SHARED = [
    ("sleep_landscape", "sleep-2160x1620.png"), ("sleep_landscape_svg", "sleep-2160x1620.svg"),
    ("sleep_portrait", "sleep.png"), ("sleep_portrait_svg", "sleep.svg"),
    # The dark wake's corner icons (branding/tools/make-sleep-icons.py).
    ("sleep_icon_wol", "sleep-icon-wol.png"), ("sleep_icon_wol_svg", "sleep-icon-wol.svg"),
    ("sleep_icon_ssh", "sleep-icon-ssh.png"), ("sleep_icon_ssh_svg", "sleep-icon-ssh.svg"),
]


def write(path, text):
    with open(path, "w") as f:
        f.write(text)
    return path


def white(svg):
    """The same document with its ink white: for dark pages (the README's GitHub dark theme).

    Only the ink colour changes, so the size, viewBox and every shape stay those of the black file;
    the sheet's inside stays transparent, so the white frame reads as paper on a dark page.
    """
    out = svg.replace(f'"{INK}"', f'"{ON_DARK}"')
    if INK in out or out.count(ON_DARK) != svg.count(INK) or re.sub(r'"#[0-9a-f]{6}"', "", out) != re.sub(r'"#[0-9a-f]{6}"', "", svg):
        fail("the white variant changed more than the ink colour")
    return out


def png(svg_path, out, **kw):
    args = [RSVG]
    for k, v in kw.items():
        args += [f"--{k}", str(v)]
    subprocess.run(args + [svg_path, "-o", out], check=True)


def bar_pngs(body_fn, outdir, stem, tmp, accent_too=True, grid=None):
    for scale, suffix in ((1, ""), (2, "@2x")):
        for accent in ((False, True) if accent_too else (False,)):
            svg, (wpx, hpx) = wordmark_doc(body_fn, accent=accent, bar_px=32 * scale, grid=grid)
            p = write(os.path.join(tmp, "bar.svg"), svg)
            name = f"{stem}{'-accent' if accent else ''}{suffix}.png"
            png(p, os.path.join(outdir, name), width=wpx, height=hpx)


def fail(msg):
    sys.exit(f"build.py: check failed: {msg}")


def check_binary_alpha(path, what):
    """Every pixel fully covered or fully clear: no letter edge between pixels."""
    a = Image.open(path).convert("RGBA").getchannel("A")
    soft = sum(n for v, n in enumerate(a.histogram()) if 0 < v < 255)
    if soft:
        fail(f"{what}: {soft} partly covered pixels, the letter grid is not on whole pixels")


def check_screen(path, accent, boot):
    im = Image.open(path).convert("RGB")
    if not accent and any(r != g or g != b for (r, g, b) in (px for _, px in im.getcolors(1 << 24))):
        fail(f"{path}: colour in a black and white screen")
    if boot:
        x, y, w, h = BOOT_TEXT
        band = im.crop((x - 8, y - 8, x + w + 8, y + h + 8))
        if band.getextrema() != ((255, 255), (255, 255), (255, 255)):
            fail(f"{path}: the bridge's text band is not pure white")


def build_style(key, tmp):
    st = STYLES[key]
    out, body, grid = st["out"], st["body"], (st["grid"]() if st["grid"] else None)
    os.makedirs(out, exist_ok=True)
    write(os.path.join(out, "mark.svg"), mark_svg())
    write(os.path.join(out, "mark-accent.svg"), mark_svg(accent=True))
    write(os.path.join(out, "wordmark.svg"), wordmark_doc(body, margin=st["margin"])[0])
    write(os.path.join(out, "wordmark-accent.svg"), wordmark_doc(body, accent=True, margin=st["margin"])[0])
    # White variants for dark pages (the README's <picture> source for GitHub's dark theme); not in styles.json.
    write(os.path.join(out, "mark-white.svg"), white(mark_svg()))
    write(os.path.join(out, "wordmark-white.svg"), white(wordmark_doc(body, margin=st["margin"])[0]))

    # Bar exports. Mark: 30 px of artwork (1 grid cell = 2 px) plus 1 px padding = 32 px square.
    for scale, suffix in ((1, ""), (2, "@2x")):
        p = os.path.join(tmp, "mark-bar.svg")
        write(p, mark_svg(pad=40, size=32 * scale))
        png(p, os.path.join(out, f"mark-bar{suffix}.png"), width=32 * scale, height=32 * scale)
        write(p, mark_svg(pad=40, size=32 * scale, accent=True))
        png(p, os.path.join(out, f"mark-bar-accent{suffix}.png"), width=32 * scale, height=32 * scale)
    # Wordmark. Main: 30 px of ink (letters and pen stroke) in a 32 px tall canvas. Style 2: one
    # letter cell per pixel (2 at @2x), the grid on whole pixels.
    bar_pngs(body, out, "wordmark-bar", tmp, grid=grid)
    if grid:
        for scale in (1, 2):
            svg, (wpx, hpx) = wordmark_doc(body, bar_px=32 * scale, grid=grid, pen=False)
            p = write(os.path.join(tmp, "letters.svg"), svg)
            png(p, os.path.join(tmp, "letters.png"), width=wpx, height=hpx)
            check_binary_alpha(os.path.join(tmp, "letters.png"), f"{key} bar letters at {32 * scale} px")

    # wallpaper-accent: the e-ink themes' color variants recolor its accent parts (rootfs/bin/omarkable-theme).
    shots = [("wallpaper-2160x1620", "wallpaper", False), ("wallpaper-accent-2160x1620", "wallpaper", True),
             ("boot-2160x1620", "boot", False),
             ("lockscreen-2160x1620", "lock-land", False), ("lockscreen-accent-2160x1620", "lock-land", True)]
    if key == "main":
        for name, accent in (("lockscreen", False), ("lockscreen-accent", True)):
            write(os.path.join(out, f"{name}.svg"), lockscreen_svg(accent=accent))
            png(os.path.join(out, f"{name}.svg"), os.path.join(out, f"{name}.png"), width=1620, height=2160)
    else:
        shots += [("lockscreen", "lock-port", False), ("lockscreen-accent", "lock-port", True)]
    for name, screen, accent in shots:
        lay = SCREENS[screen]
        svg = write(os.path.join(out, f"{name}.svg"), screen_svg(key, accent=accent, **lay)[0])
        png(svg, os.path.join(out, f"{name}.png"), width=lay["size"][0], height=lay["size"][1])
        check_screen(os.path.join(out, f"{name}.png"), accent, screen == "boot")
        if grid and not accent:
            p = write(os.path.join(tmp, "letters.svg"), screen_svg(key, letters_only=True, **lay)[0])
            png(p, os.path.join(tmp, "letters.png"), width=lay["size"][0], height=lay["size"][1])
            check_binary_alpha(os.path.join(tmp, "letters.png"), f"{key} {name} letters")

    files = {}
    for role, fname in FILES:
        if not os.path.isfile(os.path.join(out, fname)):
            fail(f"{st['prefix']}{fname} was not built")
        files[role] = st["prefix"] + fname
    for role, fname in SHARED:
        if not os.path.isfile(os.path.join(DIST, fname)):
            fail(f"{fname} is missing (branding/tools/make-sleep-screen.py or make-sleep-icons.py makes it)")
        files[role] = fname
    return {"id": key, "name": st["name"], "files": files}


def main():
    tmp = os.path.join(DIST, ".tmp")
    os.makedirs(tmp, exist_ok=True)
    styles = [build_style(key, tmp) for key in STYLES]
    x, y, w, h = BOOT_TEXT
    manifest = {
        "version": 1,
        "default": "omarchy",  # Omarchy's own lettering
        "boot_text_area": {"x": x, "y": y, "width": w, "height": h},
        "styles": styles,
    }
    write(os.path.join(DIST, "styles.json"), json.dumps(manifest, indent=2) + "\n")
    for f in os.listdir(tmp):
        os.remove(os.path.join(tmp, f))
    os.rmdir(tmp)
    print("built:", ", ".join(sorted(f for f in os.listdir(DIST) if f != "style2")))
    print("style2:", ", ".join(sorted(os.listdir(DIST2))))


if __name__ == "__main__":
    sys.exit(main())

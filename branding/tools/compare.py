#!/usr/bin/env python3
"""Build the concept comparison sheet: the final (top row) and every concept's mark and wordmark, large and at bar size.

Usage: python3 branding/tools/compare.py [--zoom N] [--out PATH] [--only r3-c5,r2-c1]
Needs rsvg-convert (librsvg) and Pillow. Black on white, labels on the left; the 32 px
renders are pasted 1:1 (or enlarged N times with nearest-neighbour when --zoom is given).
"""
import argparse, glob, os, re, subprocess, sys, tempfile
from PIL import Image, ImageDraw, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
CONCEPTS = os.path.join(os.path.dirname(HERE), "concepts")
RSVG = os.environ.get("RSVG", "rsvg-convert")


def font(size):
    for p in ("/System/Library/Fonts/Supplemental/Arial.ttf", "/System/Library/Fonts/Helvetica.ttc",
              "/usr/share/fonts/TTF/DejaVuSans.ttf", "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"):
        if os.path.exists(p):
            return ImageFont.truetype(p, size)
    return ImageFont.load_default()


def render(svg, height, tmp):
    out = os.path.join(tmp, f"{os.path.basename(svg)}-{height}.png")
    subprocess.run([RSVG, "-h", str(height), "-b", "white", svg, "-o", out], check=True)
    return Image.open(out).convert("RGB")


def concepts(only):
    rows = []
    dist = os.path.join(os.path.dirname(HERE), "dist")
    if os.path.exists(os.path.join(dist, "mark.svg")) and (not only or "final" in only):
        rows.append(("final", os.path.join(dist, "mark.svg"), os.path.join(dist, "wordmark.svg")))
    for rnd, prefix, pat in (("round1-svg", "r1", "c{}-mark.svg"), ("round2", "r2", "c{}-mark.svg"),
                             ("round3", "r3", "r3-c{}-mark.svg")):
        for mark in sorted(glob.glob(os.path.join(CONCEPTS, rnd, "*mark.svg"))):
            m = re.search(r"c(\d+)-mark\.svg$", mark)
            if not m or "accent" in mark:
                continue
            word = mark.replace("-mark.svg", "-wordmark.svg")
            label = f"{prefix}-c{m.group(1)}"
            if os.path.exists(word) and (not only or label in only):
                rows.append((label, mark, word))
    return rows


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default=os.path.join(CONCEPTS, "compare.png"))
    ap.add_argument("--zoom", type=int, default=1)
    ap.add_argument("--only", default="")
    ap.add_argument("--big", type=int, default=96)
    a = ap.parse_args()
    only = set(x for x in a.only.split(",") if x)
    rows = concepts(only)
    if not rows:
        sys.exit("no concepts found")
    f_lab, f_head = font(22), font(15)
    pad, big, small = 18, a.big, 32
    with tempfile.TemporaryDirectory() as tmp:
        cells = []
        for label, mark, word in rows:
            ims = [render(mark, big, tmp), render(word, big, tmp), render(mark, small, tmp), render(word, small, tmp)]
            if a.zoom > 1:
                ims[2:] = [i.resize((i.width * a.zoom, i.height * a.zoom), Image.NEAREST) for i in ims[2:]]
            cells.append((label, ims))
        z = f" (x{a.zoom})" if a.zoom > 1 else ""
        heads = ["mark", "wordmark", "mark 32 px" + z, "wordmark 32 px" + z]
        colw = [max(max(c[1][k].width for c in cells), int(f_head.getlength(heads[k])) + 4) for k in range(4)]
        labw = 90
        W = labw + sum(colw) + pad * 5
        rowh = [max(i.height for i in c[1]) + pad for c in cells]
        H = 40 + sum(rowh) + pad
        sheet = Image.new("RGB", (W, H), "white")
        d = ImageDraw.Draw(sheet)
        x = labw + pad
        for k, h in enumerate(heads):
            d.text((x, 12), h, fill="black", font=f_head)
            x += colw[k] + pad
        y = 40
        for (label, ims), rh in zip(cells, rowh):
            d.line([(0, y - pad // 2), (W, y - pad // 2)], fill=(200, 200, 200), width=1)
            d.text((10, y + 4), label, fill="black", font=f_lab)
            x = labw + pad
            for k, im in enumerate(ims):
                sheet.paste(im, (x, y + (rh - pad - im.height) // 2))
                x += colw[k] + pad
            y += rh
        sheet.save(a.out, optimize=True)
        print(a.out, sheet.size)


if __name__ == "__main__":
    main()

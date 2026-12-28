#!/usr/bin/env python3
"""Wordmark v2 comparison sheet: the main wordmark (one weight + pen underline, as built into
branding/dist/) against the r3-c3 lettering + pen underline alternate (branding/concepts/wordmark-v2/).

Usage: python3 branding/tools/compare_v2.py [--out PATH]     (run build.py first)
Needs rsvg-convert and Pillow. For each: large, the 32 px bar PNG at 1:1 and enlarged 4x
(nearest neighbour), side by side with the mark as in the bar (1:1 and 4x), and a mock top bar
at 40 px (1x assets) and 80 px (@2x assets).
"""
import argparse, os, subprocess, tempfile
from PIL import Image, ImageDraw, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
BRANDING = os.path.dirname(HERE)
DIST = os.path.join(BRANDING, "dist")
ALT = os.path.join(BRANDING, "concepts", "wordmark-v2")
RSVG = os.environ.get("RSVG", "rsvg-convert")


def font(size):
    for p in ("/System/Library/Fonts/Supplemental/Arial.ttf", "/usr/share/fonts/TTF/DejaVuSans.ttf",
              "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"):
        if os.path.exists(p):
            return ImageFont.truetype(p, size)
    return ImageFont.load_default()


def flat(path):
    im = Image.open(path).convert("RGBA")
    return Image.alpha_composite(Image.new("RGBA", im.size, "white"), im).convert("RGB")


def big(svg, h, tmp):
    out = os.path.join(tmp, os.path.basename(svg) + ".png")
    subprocess.run([RSVG, "-h", str(h), "-b", "white", svg, "-o", out], check=True)
    return Image.open(out).convert("RGB")


def side_by_side(mark, word, gap):
    im = Image.new("RGB", (mark.width + gap + word.width, max(mark.height, word.height)), "white")
    im.paste(mark, (0, (im.height - mark.height) // 2))
    im.paste(word, (mark.width + gap, (im.height - word.height) // 2))
    return im


def zoom(im, k):
    return im.resize((im.width * k, im.height * k), Image.NEAREST)


def mock_bar(mark, word, scale, width):
    bh = 40 * scale
    bar = Image.new("RGB", (width, bh), "white")
    d = ImageDraw.Draw(bar)
    d.rectangle([0, 0, width - 1, bh - 1], outline=(180, 180, 180))
    bar.paste(mark, (4 * scale, (bh - mark.height) // 2))
    f = font(16 * scale)
    x = 4 * scale + mark.width + 10 * scale
    for i in range(1, 6):
        d.text((x, bh // 2), str(i), fill="black", font=f, anchor="lm")
        x += 22 * scale
    bar.paste(word, ((width - word.width) // 2, (bh - word.height) // 2))
    d.text((width - 8 * scale, bh // 2), "12:34", fill="black", font=f, anchor="rm")
    return bar


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default=os.path.join(BRANDING, "concepts", "wordmark-v2-compare.png"))
    a = ap.parse_args()
    m1, m2 = flat(os.path.join(DIST, "mark-bar.png")), flat(os.path.join(DIST, "mark-bar@2x.png"))
    variants = [
        ("A  main: current lettering in one weight, pen underline (branding/dist/)",
         os.path.join(DIST, "wordmark.svg"), os.path.join(DIST, "wordmark-bar.png"),
         os.path.join(DIST, "wordmark-bar@2x.png")),
        ("B  alternate: r3-c3 lettering, pen underline (branding/concepts/wordmark-v2/)",
         os.path.join(ALT, "r3c3-pen.svg"), os.path.join(ALT, "r3c3-pen-bar.png"),
         os.path.join(ALT, "r3c3-pen-bar@2x.png")),
    ]
    W, pad = 1560, 24
    f_head, f_lab = font(26), font(17)
    blocks = []
    with tempfile.TemporaryDirectory() as tmp:
        for title, svg, b1, b2 in variants:
            w1, w2 = flat(b1), flat(b2)
            items = [
                ("large", big(svg, 170, tmp)),
                ("bar PNG 32 px, 1:1 and enlarged 4x", None),
                ("", side_by_side(w1, zoom(w1, 4), 40)),
                ("next to the mark as in the bar, 1:1 and enlarged 4x", None),
                ("", side_by_side(side_by_side(m1, w1, 12), zoom(side_by_side(m1, w1, 12), 4), 40)),
                ("mock top bar, 40 px (1x assets)", None),
                ("", mock_bar(m1, w1, 1, 760)),
                ("mock top bar, 80 px (@2x assets)", None),
                ("", mock_bar(m2, w2, 2, W - 2 * pad)),
            ]
            blocks.append((title, items))
        H = pad
        for title, items in blocks:
            H += 40 + sum((im.height + 14) if im else 26 for _, im in items) + pad
        sheet = Image.new("RGB", (W, H), "white")
        d = ImageDraw.Draw(sheet)
        y = pad
        for n, (title, items) in enumerate(blocks):
            if n:
                d.line([(0, y - pad // 2), (W, y - pad // 2)], fill=(170, 170, 170), width=2)
            d.text((pad, y), title, fill="black", font=f_head)
            y += 40
            for lab, im in items:
                if im is None:
                    d.text((pad, y + 4), lab, fill=(90, 90, 90), font=f_lab)
                    y += 26
                else:
                    sheet.paste(im, (pad, y))
                    y += im.height + 14
            y += pad
        sheet.save(a.out, optimize=True)
        print(a.out, sheet.size)


if __name__ == "__main__":
    main()

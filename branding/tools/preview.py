#!/usr/bin/env python3
"""Preview sheet of the built assets: large mark and wordmark, the bar PNGs at 1:1 and zoomed,
and a mock 40 px top bar (mark, workspaces 1-5, centred wordmark). Writes branding/dist-preview.png
unless --out is given. Needs Pillow."""
import argparse, os
from PIL import Image, ImageDraw, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
DIST = os.path.join(os.path.dirname(HERE), "dist")


def font(size):
    for p in ("/System/Library/Fonts/Supplemental/Arial.ttf", "/usr/share/fonts/TTF/DejaVuSans.ttf",
              "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"):
        if os.path.exists(p):
            return ImageFont.truetype(p, size)
    return ImageFont.load_default()


def load(name):
    im = Image.open(os.path.join(DIST, name)).convert("RGBA")
    bg = Image.new("RGBA", im.size, "white")
    return Image.alpha_composite(bg, im).convert("RGB")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default=os.path.join(os.path.dirname(HERE), "concepts", "final-preview.png"))
    ap.add_argument("--accent", action="store_true")
    a = ap.parse_args()
    sfx = "-accent" if a.accent else ""
    m1, m2 = load(f"mark-bar{sfx}.png"), load(f"mark-bar{sfx}@2x.png")
    w1, w2 = load(f"wordmark-bar{sfx}.png"), load(f"wordmark-bar{sfx}@2x.png")
    lock = load(f"lockscreen{sfx}.png").resize((405, 540), Image.LANCZOS)
    W = 1500
    sheet = Image.new("RGB", (W, 900), "white")
    d = ImageDraw.Draw(sheet)
    f = font(16)
    # mock bar at 1x (40 px) and at 2x (80 px)
    y = 20
    for scale, m, w in ((1, m1, w1), (2, m2, w2)):
        bh, bw = 40 * scale, 760 * scale // 1 if scale == 1 else 1460
        bw = 740 if scale == 1 else 1460
        d.text((20, y), f"mock top bar {40 * scale} px ({scale}x)", fill="black", font=f)
        y += 22
        bar = Image.new("RGB", (bw, bh), "white")
        bd = ImageDraw.Draw(bar)
        bd.rectangle([0, 0, bw - 1, bh - 1], outline=(180, 180, 180))
        bar.paste(m, (4 * scale, (bh - m.height) // 2))
        wf = font(16 * scale)
        x = 4 * scale + m.width + 10 * scale
        for i in range(1, 6):
            bd.text((x, bh // 2), str(i), fill="black", font=wf, anchor="lm")
            x += 22 * scale
        bar.paste(w, ((bw - w.width) // 2, (bh - w.height) // 2))
        bd.text((bw - 8 * scale, bh // 2), "12:34", fill="black", font=wf, anchor="rm")
        sheet.paste(bar, (20, y))
        y += bh + 20
    # zoomed 1x renders
    d.text((20, y), "1x bar PNGs enlarged 4x (nearest neighbour)", fill="black", font=f)
    y += 22
    zm = m1.resize((m1.width * 4, m1.height * 4), Image.NEAREST)
    zw = w1.resize((w1.width * 4, w1.height * 4), Image.NEAREST)
    sheet.paste(zm, (20, y))
    sheet.paste(zw, (40 + zm.width, y))
    y += zm.height + 20
    sheet.paste(lock, (W - lock.width - 20, 900 - lock.height - 20))
    d.rectangle([W - lock.width - 21, 900 - lock.height - 21, W - 20, 880], outline=(180, 180, 180))
    sheet = sheet.crop((0, 0, W, max(y, 900)))
    sheet.save(a.out, optimize=True)
    print(a.out, sheet.size)


if __name__ == "__main__":
    main()

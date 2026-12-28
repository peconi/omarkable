#!/usr/bin/env python3
"""Both styles side by side: top bar, wallpaper, boot splash, lock screens (downscaled).

Usage: python3 branding/tools/styles_compare.py [--out PATH]     (run build.py first)
Needs Pillow. Reads branding/dist/styles.json, so it shows exactly what the settings code would
use. Per style: a mock 40 px top bar built from the 1x bar PNGs (shown 1:1 and enlarged 3x,
nearest neighbour), then the landscape wallpaper, boot splash (the bridge's empty text band
outlined in grey, on this sheet only) and lock screen at a quarter size, and the portrait lock
screen at the same height.
"""
import argparse, json, os
from PIL import Image, ImageDraw, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
BRANDING = os.path.dirname(HERE)
DIST = os.path.join(BRANDING, "dist")
THUMB_H = 405  # a quarter of the 1620 px landscape height


def font(size):
    for p in ("/System/Library/Fonts/Supplemental/Arial.ttf", "/usr/share/fonts/TTF/DejaVuSans.ttf",
              "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"):
        if os.path.exists(p):
            return ImageFont.truetype(p, size)
    return ImageFont.load_default()


def flat(path):
    im = Image.open(path).convert("RGBA")
    return Image.alpha_composite(Image.new("RGBA", im.size, "white"), im).convert("RGB")


def mock_bar(mark, word, width=560):
    bar = Image.new("RGB", (width, 40), "white")
    d = ImageDraw.Draw(bar)
    bar.paste(mark, (4, 4))
    f = font(15)
    x = 4 + mark.width + 10
    for i in range(1, 6):
        d.text((x, 20), str(i), fill="black", font=f, anchor="lm")
        x += 20
    bar.paste(word, ((width - word.width) // 2, 4))
    d.text((width - 8, 20), "12:34", fill="black", font=f, anchor="rm")
    return bar


def thumb(path, box=None):
    im = Image.open(path).convert("RGB")
    k = THUMB_H / im.height
    im = im.resize((round(im.width * k), THUMB_H), Image.LANCZOS)
    d = ImageDraw.Draw(im)
    if box:
        x, y, w, h = (round(v * k) for v in box)
        for i in range(x, x + w, 8):  # dashed outline of the bridge's text band
            d.line([(i, y), (min(i + 4, x + w), y)], fill=(150, 150, 150))
            d.line([(i, y + h), (min(i + 4, x + w), y + h)], fill=(150, 150, 150))
        d.line([(x, y), (x, y + h)], fill=(150, 150, 150))
        d.line([(x + w, y), (x + w, y + h)], fill=(150, 150, 150))
    d.rectangle([0, 0, im.width - 1, im.height - 1], outline=(170, 170, 170))
    return im


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default=os.path.join(BRANDING, "concepts", "styles-compare.png"))
    a = ap.parse_args()
    with open(os.path.join(DIST, "styles.json")) as f:
        man = json.load(f)
    tb = man["boot_text_area"]
    box = (tb["x"], tb["y"], tb["width"], tb["height"])
    pad, gap = 30, 24
    f_head, f_lab = font(30), font(18)
    blocks = []
    for st in man["styles"]:
        fl = {k: os.path.join(DIST, v) for k, v in st["files"].items()}
        bar = mock_bar(flat(fl["mark_bar"]), flat(fl["wordmark_bar"]))
        shots = [("wallpaper", thumb(fl["wallpaper"])),
                 ("boot (grey dashes: bridge text band)", thumb(fl["boot"], box)),
                 ("lock, landscape", thumb(fl["lockscreen_landscape"])),
                 ("lock, portrait", thumb(fl["lockscreen_portrait"]))]
        blocks.append((f'{st["id"]}: {st["name"]}', bar, shots))
    W = pad * 2 + max(sum(im.width for _, im in blocks[0][2]) + gap * (len(blocks[0][2]) - 1),
                      blocks[0][1].width * 4 + gap)
    block_h = 44 + 26 + 40 * 3 + 20 + 26 + THUMB_H + pad
    sheet = Image.new("RGB", (W, pad + block_h * len(blocks)), "white")
    d = ImageDraw.Draw(sheet)
    y = pad
    for n, (title, bar, shots) in enumerate(blocks):
        if n:
            d.line([(0, y - pad // 2), (W, y - pad // 2)], fill=(170, 170, 170), width=2)
        d.text((pad, y), title, fill="black", font=f_head)
        y += 44
        d.text((pad, y), "top bar, 40 px: 1:1 and enlarged 3x", fill=(90, 90, 90), font=f_lab)
        y += 26
        sheet.paste(bar, (pad, y + 40))
        sheet.paste(bar.resize((bar.width * 3, bar.height * 3), Image.NEAREST), (pad + bar.width + gap, y))
        d.rectangle([pad - 1, y + 39, pad + bar.width, y + 80], outline=(190, 190, 190))
        y += 40 * 3 + 20
        x = pad
        for lab, im in shots:
            d.text((x, y), lab, fill=(90, 90, 90), font=f_lab)
            sheet.paste(im, (x, y + 26))
            x += im.width + gap
        y += 26 + THUMB_H + pad
    sheet.save(a.out, optimize=True)
    print(a.out, sheet.size)


if __name__ == "__main__":
    main()

#!/usr/bin/env python3
"""branding/tools/make-sleep-icons.py: the two small icons in the top right corner of the Sleeping screen
during a dark wake, the network woke the tablet (the owner, 2026-12-29: "Let it say sleeping but two icons
on top right. One little WOL square icon for wake on lan. And to the left of it a user / network computer
icon to indicate active ssh connection if any. That way it shows sleeping but we omarkablians know what they
stand for.").

Writes branding/dist/sleep-icon-wol.svg and .png (a square with the power symbol in it: awake by Wake on
LAN) and sleep-icon-ssh.svg and .png (a person on a computer screen: an SSH session is open). 44 x 44 px,
drawn at 22 logical px on the panel's scale-2 output, about the size of a status bar glyph. No text.
Black on white only: the PNG is thresholded to pure black and white, so the fast update of the corner has
no gray to dither. omarkable-grid shows them over the sleep page (styles.json roles sleep_icon_wol and
sleep_icon_ssh, the same files in every style).

  python3 branding/tools/make-sleep-icons.py        (needs rsvg-convert; no Pillow)

The output is committed; device/tests/test-display.py SleepScreen checks the files by checksum and shape.
"""
import os
import struct
import subprocess
import sys
import tempfile
import zlib

SIZE = 44
INK, PAPER = "#000000", "#ffffff"
RSVG = os.environ.get("RSVG", "rsvg-convert")
HERE = os.path.dirname(os.path.abspath(__file__))
DIST = os.path.join(HERE, "..", "dist")

# Strokes of 4 px on whole pixels; a white 1 px frame round each icon, so the two never touch.
ICONS = {
    # Wake on LAN: a square, the power symbol inside it.
    "wol": ("omarkable is awake: Wake on LAN",
            '  <rect x="3" y="3" width="38" height="38" rx="5" fill="none" stroke="#000000" stroke-width="4"/>\n'
            '  <path d="M15.64 16.4 A10 10 0 1 0 28.36 16.4" fill="none" stroke="#000000" stroke-width="4"'
            ' stroke-linecap="round"/>\n'
            '  <path d="M22 11 V22" fill="none" stroke="#000000" stroke-width="4" stroke-linecap="round"/>\n'),
    # SSH: a computer screen on its stand with a person (head and shoulders) on it.
    "ssh": ("omarkable is awake: an SSH session is open",
            '  <rect x="3" y="4" width="38" height="27" rx="3" fill="none" stroke="#000000" stroke-width="4"/>\n'
            '  <rect x="19" y="33" width="6" height="5" fill="#000000"/>\n'
            '  <rect x="11" y="37" width="22" height="4" rx="1" fill="#000000"/>\n'
            '  <circle cx="22" cy="13.5" r="4" fill="#000000"/>\n'
            '  <path d="M13 29 A9 9.5 0 0 1 31 29 Z" fill="#000000"/>\n'),
}


def svg(title, body):
    return (f'<svg xmlns="http://www.w3.org/2000/svg" version="1.1" width="{SIZE}" height="{SIZE}"'
            f' viewBox="0 0 {SIZE} {SIZE}">\n  <title>{title}</title>\n'
            f'  <rect width="{SIZE}" height="{SIZE}" fill="{PAPER}"/>\n{body}</svg>\n')


def read_rgba(path):
    """(width, height, bytes per pixel, rows) of rsvg-convert's 8-bit RGB or RGBA, non-interlaced PNG."""
    with open(path, "rb") as f:
        data = f.read()
    pos, idat, w, h, bpp = 8, b"", 0, 0, 4
    while pos < len(data):
        n, kind = struct.unpack(">I4s", data[pos:pos + 8])
        body = data[pos + 8:pos + 8 + n]
        if kind == b"IHDR":
            w, h, depth, ctype, _c, _f, inter = struct.unpack(">IIBBBBB", body)
            if depth != 8 or ctype not in (2, 6) or inter:
                sys.exit(f"make-sleep-icons: {path}: not 8-bit RGB or RGBA ({depth}, {ctype}, {inter})")
            bpp = 4 if ctype == 6 else 3
        elif kind == b"IDAT":
            idat += body
        pos += 12 + n
    raw, rows, stride = zlib.decompress(idat), [], w * bpp
    prev = bytearray(stride)
    for y in range(h):
        ft, line = raw[y * (stride + 1)], bytearray(raw[y * (stride + 1) + 1:(y + 1) * (stride + 1)])
        for x in range(stride):
            a = line[x - bpp] if x >= bpp else 0
            b, c = prev[x], (prev[x - bpp] if x >= bpp else 0)
            if ft == 1:
                line[x] = (line[x] + a) & 255
            elif ft == 2:
                line[x] = (line[x] + b) & 255
            elif ft == 3:
                line[x] = (line[x] + (a + b) // 2) & 255
            elif ft == 4:
                p = a + b - c
                pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
                line[x] = (line[x] + (a if pa <= pb and pa <= pc else b if pb <= pc else c)) & 255
        rows.append(line)
        prev = line
    return w, h, bpp, rows


def write_gray(path, w, rows):
    """An 8-bit grayscale PNG (filter 0 on every row: the same bytes on every run)."""
    def chunk(kind, body):
        return struct.pack(">I", len(body)) + kind + body + struct.pack(">I", zlib.crc32(kind + body) & 0xffffffff)
    raw = b"".join(b"\0" + bytes(r) for r in rows)
    with open(path, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, len(rows), 8, 0, 0, 0, 0))
                + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b""))


def main():
    with tempfile.TemporaryDirectory() as tmp:
        for name, (title, body) in ICONS.items():
            doc = os.path.join(DIST, f"sleep-icon-{name}.svg")
            with open(doc, "w", encoding="utf-8") as f:
                f.write(svg(title, body))
            rgba = os.path.join(tmp, name + ".png")
            subprocess.run([RSVG, "--width", str(SIZE), "--height", str(SIZE), doc, "-o", rgba], check=True)
            w, h, bpp, rows = read_rgba(rgba)
            gray = []
            for r in rows:
                out = bytearray(w)
                for x in range(w):
                    cr, cg, cb, ca = (tuple(r[bpp * x:bpp * x + bpp]) + (255,))[:4]
                    lum = (299 * cr + 587 * cg + 114 * cb) // 1000
                    v = (lum * ca + 255 * (255 - ca)) // 255      # over white paper
                    out[x] = 0 if v < 128 else 255               # black or white, nothing between
                gray.append(out)
            write_gray(os.path.join(DIST, f"sleep-icon-{name}.png"), w, gray)
            print("wrote", f"sleep-icon-{name}.svg", f"sleep-icon-{name}.png")


if __name__ == "__main__":
    main()

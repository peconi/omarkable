#!/usr/bin/env python3
"""apps/fastfetch/tools/make-config.py: writes apps/fastfetch/config/config.jsonc.

The About layout follows Omarchy's own fastfetch config (etc/fastfetch/config.jsonc upstream: boxes
titled Hardware, Software and Age / Uptime, rows hung on a tree of box-drawing keys, Nerd Font icons,
Omarchy's icon wherever the row is the same), widened for text labels. Colored like Omarchy's: each box
and its keys in one terminal color (Hardware green, Software blue, Age / Uptime magenta), the titles
bold, the values in ink, the brand mark with its green dog-ear and wink (logo color 2), and a row of the
terminal's colors at the end. Only the terminal palette's names are used, never a fixed color:
omarkable-theme writes each theme's palette for both variants (color: muted tones the color panel shows;
paper: near-black tones, so with color off it is clean black ink), and a theme change recolors it.
Colors go through fastfetch (keyColor, outputColor, {#1} in a format), never as escape sequences, so
fastfetch drops them when its output is piped. Run it after changing the rows; the output is committed.
"""
import json
import os

INNER = 62   # columns between the box corners
KEYW = 18    # key column: tree, icon, label, padding

C = chr


def heading(title, color):
    """The box's top line in its color, the title bold ({#1}, back to normal weight with {#22})."""
    left = (INNER - len(title)) // 2
    return {"type": "custom", "outputColor": color,
            "format": "\u250c" + "\u2500" * left + "{#1}" + title + "{#22}" + "\u2500" * (INNER - len(title) - left) + "\u2510"}


def bottom(color):
    return {"type": "custom", "outputColor": color, "format": "\u2514" + "\u2500" * INNER + "\u2518"}

TOP, MID, END = "", "\u2502 \u251c", "\u2514 \u2514"
SI = "/usr/local/bin/omarkable-sysinfo"


def key(tree, icon, label):
    return f"{tree}{C(icon)} {label}" if tree else f"{C(icon)} {label}"


def cmd(tree, icon, label, field, **extra):
    return {"type": "command", "key": key(tree, icon, label), "text": f"{SI} {field}", "useOutput": "stdout", **extra}


def custom(text):
    return {"type": "custom", "format": text}


def centered(text):
    """A line centered in the boxes' width (INNER + the two corners)."""
    return custom(" " * ((INNER + 2 - len(text)) // 2) + text)


# The credits (the owner, 2026-12-27): "Project by" the author, then the "Please also check out ..."
# line below, the same wording as the site's credits and the README. Addresses as plain text a reader can type: e-ink cannot
# click, and the same config prints through pipes, so no terminal hyperlinks. Each line fits the boxes'
# width (INNER + 2).
CREDIT = "Project by Petar Smilajkov (Peconi) \u00b7 x.com/peconi"
PROMO = "Please also check out 1PodcastApp.com & CloudPropeller.com"
assert max(len(CREDIT), len(PROMO)) <= INNER, "a credit line is wider than the boxes"


def colored(color, rows):
    """The rows of one box with their keys (tree, icon, label) in the box's color."""
    return [dict(r, keyColor=color) for r in rows]


HW, SW, AGE = "green", "blue", "magenta"
modules = [
    "break",
    heading("Hardware", HW),
    *colored(HW, [
    cmd(TOP, 0xF04F6, "Tablet", "tablet"),
    cmd(MID, 0xF4BC, "SoC", "soc"),
    cmd(MID, 0xE266, "GPU", "gpu"),
    cmd(MID, 0xF1104, "Display", "display"),
    cmd(MID, 0xF00DF, "Front light", "light"),
    {"type": "memory", "key": key(MID, 0xEFC5, "RAM")},
    {"type": "disk", "key": key(MID, 0xF02CA, "Root"), "folders": "/",
     "format": "{size-used} / {size-total} ({size-percentage}), {filesystem}"},
    cmd(MID, 0xF0479, "Storage", "emmc"),
    cmd(MID, 0xF0079, "Battery", "battery"),
    cmd(MID, 0xF03EA, "Pen", "pen"),
    cmd(MID, 0xF030C, "Keyboard", "keyboard"),
    cmd(END, 0xF05A9, "Wi-Fi", "wifi"),
    ]),
    bottom(HW),
    "break",
    heading("Software", SW),
    *colored(SW, [
    # The omarkable version (omarkable 1.0.N on the base system, N the build number) in bold (SGR 1),
    # so it reads first on a screenshot, with color off too; Build is its details line (v1.0.N-SHA7,
    # -dirty for a build of a modified tree).
    cmd(TOP, 0xF303, "OS", "os", outputColor="1"),
    cmd(MID, 0xF0718, "Build", "build"),
    cmd(MID, 0xF0328, "Mode", "mode"),
    {"type": "title", "key": key(MID, 0xF07C0, "Host"), "format": "{host-name}"},
    cmd(MID, 0xF013, "Kernel", "kernel"),
    {"type": "wm", "key": key(MID, 0xF488, "WM")},
    cmd(MID, 0xF0E0C, "Theme", "theme"),
    {"type": "packages", "key": key(MID, 0xF03D6, "Packages")},
    {"type": "shell", "key": key(MID, 0xF1183, "Shell")},
    {"type": "terminal", "key": key(MID, 0xF018D, "Terminal")},
    {"type": "terminalfont", "key": key(END, 0xF031, "Font")},
    ]),
    bottom(SW),
    "break",
    heading("Age / Uptime", AGE),
    *colored(AGE, [
    cmd(TOP, 0xF199F, "Installed", "installed"),
    {"type": "uptime", "key": key(TOP, 0xF1AD0, "Uptime")},
    ]),
    bottom(AGE),
    "break",
    centered(CREDIT),
    centered(PROMO),
    "break",
    # The terminal's colors 1 to 6 (red, green, yellow, blue, magenta, cyan) as blocks, centered in the
    # boxes' width: the theme's palette at a glance (near-black blocks on paper). Last, with no break
    # after it: the window's own bottom padding follows.
    {"type": "colors", "symbol": "block", "block": {"width": 4, "range": [1, 6]}, "paddingLeft": (INNER + 2 - 24) // 2},
]

config = {
    "$schema": "https://github.com/fastfetch-cli/fastfetch/raw/dev/doc/json_schema.json",
    "logo": {
        "type": "file",
        "source": "/usr/local/lib/omarkable/fastfetch/logo.txt",
        # Ink, not the distribution's color (fastfetch would take Arch's blue or Omarchy's green), and
        # the dog-ear and wink ($2 in the text logo) in the terminal's green, as the brand's accent mark.
        "color": {"1": "default", "2": "green"},
        "padding": {"top": 2, "left": 2, "right": 4},
    },
    "display": {
        "separator": " ",
        "key": {"width": KEYW},
        "color": {"keys": "default", "title": "default", "output": "default", "separator": "default"},
        "disableLinewrap": True,
    },
    "modules": modules,
}

HEADER = """// omarkable About (apps/fastfetch): Omarchy's About layout in the theme's terminal colors, with the
// tablet's own hardware read at run time by omarkable-sysinfo. Generated by apps/fastfetch/tools/make-config.py.
// The logo here is the text one (the mark in half blocks); in a terminal that shows sixel images
// (foot) the fastfetch wrapper in /usr/local/bin swaps in the image of the mark.
// Installed as /etc/xdg/fastfetch/config.jsonc (ahead of Omarchy's /etc/fastfetch); your own
// ~/.config/fastfetch/config.jsonc wins over both.
"""

out = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "config", "config.jsonc")
with open(out, "w", encoding="utf-8") as f:
    f.write(HEADER + json.dumps(config, ensure_ascii=False, indent=2) + "\n")
print(os.path.normpath(out))

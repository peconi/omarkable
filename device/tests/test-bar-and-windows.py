#!/usr/bin/env python3
"""test-bar-and-windows.py: room on the bar and the small things around it (the operator's notes of
2026-12-26). Host only: python3, node for the JavaScript cases (they skip without it), upstream's
submodule for the cases that check upstream's files at the pin (they skip without it).

  python3 device/tests/test-bar-and-windows.py

- One battery item: in full mode the pen is a section of upstream's battery panel (omarchy.power),
  under its power profile row, made there by bar/TouchBar.qml from plugins/omarkable.pen
  (PenWatch.qml reads, PenSection.qml draws); upstream's Panel.qml is not changed. Light mode, which
  has no such panel, keeps the pen's own item beside the battery status item (shell-fallbacks.json).
- The gear is a quick menu (plugins/omarkable.settings): Themes with the current theme on a second
  line (Theme.js, run in node), Wallpaper with its place in the cycle and two arrows (Walls.js, run in
  node), Wake on LAN, then Power... and System Settings side by side, half width each.
- The app grid lists every tile by name, digits first (omarkable-grid list_apps with a fake Gio).
- Small windows (the speed tests, Omarchy's floating TUIs, the portal's file choosers) float, centered (sway's for_window rules,
  matched with Python's re, as sway's PCRE2 matches these patterns).
"""
import ast
import json
import os
import re
import shutil
import subprocess
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
CFG = os.path.join(REPO, "rootfs", "config", "omarchy")
PLUGINS = os.path.join(CFG, "plugins")
PEN = os.path.join(PLUGINS, "omarkable.pen")
GEAR = os.path.join(PLUGINS, "omarkable.settings")
BAR = os.path.join(CFG, "bar")


def read(*parts):
    with open(os.path.join(*parts), encoding="utf-8") as f:
        return f.read()


def upstream_file(rel):
    """upstream Omarchy's file at the pin: this checkout's submodule, else the main checkout's."""
    rel = os.path.join("upstream", "omarchy", rel)
    cands = [os.path.join(REPO, rel)]
    try:
        common = subprocess.run(["git", "-C", REPO, "rev-parse", "--path-format=absolute", "--git-common-dir"],
                                capture_output=True, text=True, timeout=10).stdout.strip()
        if common:
            cands.append(os.path.join(os.path.dirname(common), rel))
    except (OSError, subprocess.SubprocessError):
        pass
    return next((c for c in cands if os.path.isfile(c)), None)


def entries(cfg):
    return [e for side in cfg["bar"]["layout"].values() for e in side]


def block_end(src, i):
    """The index just past the `}` that closes the `{` at or after i (QML without braces in strings)."""
    i = src.index("{", i)
    depth = 0
    for j in range(i, len(src)):
        if src[j] == "{":
            depth += 1
        elif src[j] == "}":
            depth -= 1
            if depth == 0:
                return j + 1
    raise ValueError("unbalanced")


def children(src, start):
    """The top-level child blocks (their source) of the QML block whose `{` is at or after start."""
    i = src.index("{", start) + 1
    end = block_end(src, start) - 1
    out = []
    while True:
        m = re.compile(r"[A-Z][A-Za-z.]*\s*\{").search(src, i, end)
        if not m:
            return out
        j = block_end(src, m.start())
        out.append(src[m.start():j])
        i = j


class OneBatteryItem(unittest.TestCase):
    def test_full_mode_bar_has_no_pen_item(self):
        cfg = json.loads(read(CFG, "shell.json"))
        ids = [e["id"] for e in entries(cfg)]
        self.assertIn("omarchy.power", ids)
        self.assertNotIn("omarkable.pen", ids)
        touch = next(e for e in entries(cfg) if e["id"] == "omarkable-touch")
        self.assertEqual(touch["penInterval"], 300)      # the pen's poll as the pen item had it

    def test_light_mode_keeps_the_pen_item_beside_the_battery_status_item(self):
        fb = json.loads(read(CFG, "shell-fallbacks.json"))["omarchy.power"]
        self.assertEqual(fb["needs"], "upower")
        self.assertEqual(fb["fallback"]["id"], "omarkable-battery")
        self.assertEqual(fb["fallback"]["also"], [{"id": "omarkable.pen", "fontSize": 20, "interval": 300}])

    def test_touchbar_puts_the_pen_section_into_upstreams_battery_panel(self):
        q = read(BAR, "TouchBar.qml")
        walk = q.split('if (item.moduleName === "omarchy.power") {', 1)[1].split("}", 1)[0]
        self.assertIn("penPanel(item)", walk)
        self.assertIn('Qt.resolvedUrl("../plugins/omarkable.pen/")', q)
        self.assertIn('penComponent("PenWatch.qml")', q)
        self.assertIn('penComponent("PenSection.qml")', q)
        # in the first frame of the first open: when upstream's loader builds the content
        self.assertIn("kp.loadedContentChanged.connect(", q)
        self.assertIn("root.penSection.createObject(col, { bar: panelItem.bar, watch: root.penWatch })", q)
        self.assertIn("kids[i].omkPenSection", q)       # once per content
        self.assertIn("root.penWatch.fast = Qt.binding(function() { return !!panelItem.opened })", q)
        for f in ("PenWatch.qml", "PenSection.qml", "PenState.js", "Panel.qml"):
            self.assertTrue(os.path.isfile(os.path.join(PEN, f)), f)

    def test_pen_section_is_upstreams_parts_in_full_ink(self):
        q = read(PEN, "PenSection.qml")
        self.assertTrue(q.split("\nColumn {", 1)[1])
        self.assertIn("readonly property bool omkPenSection: true", q)
        self.assertIn("visible: !!watch && watch.shown", q)
        self.assertLess(q.index("PanelSeparator"), q.index("PanelSectionHeader"))
        for s in ("root.watch.statusText", "root.watch.charge", "Commons.I18n.formatNumber"):
            self.assertIn(s, q)
        self.assertNotIn("Qt.darker", q)                # no gray text on e-ink
        self.assertNotRegex(q, r"opacity:\s*0\.")

    def test_upstreams_battery_panel_ends_with_the_profile_row(self):
        """TouchBar.qml appends the section to the content Column (a positioner with spacing,
        populate and move): it lands under the power profile row only while that row is the last
        child of upstream's `column`."""
        path = upstream_file(os.path.join("shell", "plugins", "panels", "power", "Panel.qml"))
        if not path:
            self.skipTest("upstream submodule not checked out")
        src = read(path)
        content = src.index("content: PanelKeyCatcher {")
        kids = children(src, content)
        cols = [k for k in kids if k.startswith("Column") and "id: column" in k.split("\n", 2)[1]]
        self.assertEqual(len(cols), 1, "upstream's content Column")
        col_kids = children(cols[0], 0)
        self.assertGreaterEqual(len(col_kids), 3)
        self.assertIn('Commons.I18n.t("power.powerProfile")', col_kids[-1])
        self.assertIn("id: profileRow", col_kids[-1])
        # loaded lazily, kept after the first open: the section is made once per content
        kp = read(upstream_file(os.path.join("shell", "Ui", "KeyboardPanel.qml")))
        self.assertIn("readonly property Item loadedContent: contentLoader.item", kp)
        self.assertIn("active: !!root.content && (root.open || root.contentRequested)", kp)

    def test_pen_logic_is_one_file_for_both_places(self):
        w = read(PEN, "PenWatch.qml")
        p = read(PEN, "Panel.qml")
        self.assertIn("PenWatch {", p)
        self.assertNotIn("FileView", p)                 # the reads live in PenWatch.qml only
        self.assertIn("elants-marker-battery", w)
        self.assertIn("nfc-marker-battery", w)
        self.assertIn("interval: root.fast ? 10000", w)


class GearMenu(unittest.TestCase):
    def node(self, expr):
        node = shutil.which("node")
        if not node:
            self.skipTest("node missing")
        js = "const W = require(%s); console.log(JSON.stringify(%s))" % (json.dumps(os.path.join(GEAR, "Walls.js")), expr)
        p = subprocess.run([node, "-e", js], capture_output=True, text=True, timeout=60)
        self.assertEqual(p.returncode, 0, p.stderr)
        return json.loads(p.stdout)

    LIST = ("  /h/.config/omarchy/backgrounds/omarkable/My sea.png\\tready\\tyours\\n"
            "  1-wordmark\\tready\\tThe wordmark\\tCC0\\n"
            "  2-wave\\tnot made yet\\tGreat Wave\\tPublic domain\\n"
            "* 3-mark\\tready\\tThe mark\\tCC0\\n"
            "  4-wink\\tready\\tPaper wink\\tCC0\\n")

    def test_wallpaper_row_counts_the_ready_ones(self):
        w = self.node('W.parse("%s")' % self.LIST)
        self.assertEqual([i["name"] for i in w["items"]], ["My sea", "The wordmark", "The mark", "Paper wink"])
        self.assertEqual(w["index"], 2)
        self.assertEqual(self.node('W.label(W.parse("%s"))' % self.LIST), "3/4 The mark")
        self.assertEqual(self.node('W.step(W.parse("%s"), 1)' % self.LIST), 3)
        self.assertEqual(self.node('W.step(W.parse("%s"), -1)' % self.LIST), 1)
        self.assertEqual(self.node('W.step({items: [1, 2, 3], index: 2}, 1)'), 0)     # wraps like next
        self.assertEqual(self.node('W.step({items: [1, 2, 3], index: 0}, -1)'), 2)    # and prev
        self.assertEqual(self.node('W.step({items: [1, 2], index: -1}, -1)'), 0)      # outside: the first
        self.assertEqual(self.node('W.label(W.parse(""))'), "None ready yet")
        self.assertEqual(self.node('W.label({items: [{name: "a"}], index: -1})'), "Not in cycle")

    def test_list_format_is_omarkable_themes(self):
        t = read(REPO, "rootfs", "bin", "omarkable-theme")
        body = t.split("def background_cmd(", 1)[1].split("\ndef ", 1)[0]
        self.assertIn('print("%s %s\\tready\\tyours" % ("*" if p == cur else " ", p))', body)
        self.assertIn('print("%s %s\\t%s\\t%s\\t%s" % ("*" if bg["stem"] == cur else " ", bg["stem"], st,', body)
        self.assertIn('st = "ready" if bg_ready(d, bg, v) else "not made yet"', body)
        self.assertIn('if sub in ("next", "prev"):', body)

    def theme(self, expr):
        node = shutil.which("node")
        if not node:
            self.skipTest("node missing")
        js = "const T = require(%s); console.log(JSON.stringify(%s))" % (json.dumps(os.path.join(GEAR, "Theme.js")), expr)
        p = subprocess.run([node, "-e", js], capture_output=True, text=True, timeout=60)
        self.assertEqual(p.returncode, 0, p.stderr)
        return json.loads(p.stdout)

    def test_themes_names_the_current_theme(self):
        # The operator (2026-12-27): the big Themes button should read "Themes" plus the current theme.
        # omarkable's own name for its themes (current.json, written by omarkable-theme set), upstream's
        # omarchy-theme-current spelling for any other theme (title case, dashes to spaces).
        cur = '{"folder": "tokyo-night-ink", "name": "Tokyo Night", "ours": true}'
        self.assertEqual(self.theme('T.label("tokyo-night-ink\\n", %s)' % json.dumps(cur)), "Current: Tokyo Night")
        self.assertEqual(self.theme('T.label("rose-pine-dawn-ink", %s)' % json.dumps(
            '{"folder": "rose-pine-dawn-ink", "name": "Rose Pine Dawn"}')), "Current: Rose Pine Dawn")
        # a theme picked through upstream's own picker after omarkable's: current.json is stale
        self.assertEqual(self.theme('T.label("catppuccin-latte", %s)' % json.dumps(cur)), "Current: Catppuccin Latte")
        self.assertEqual(self.theme('T.label("osaka-jade", "")'), "Current: Osaka Jade")
        self.assertEqual(self.theme('T.label("", "not json")'), "")         # unknown: no second line
        q = read(GEAR, "Panel.qml")
        self.assertIn('import "Theme.js" as Theme', q)
        self.assertIn('"/.local/state/omarchy/current/theme.name"', q)     # upstream's record of the theme
        self.assertIn('"/.local/state/omarkable/theme/current.json"', q)
        self.assertEqual(q.count("watchChanges: true"), 3)                 # a theme change shows at once
        self.assertIn("text: root.themeLine", q)
        self.assertIn('text: "Themes"', q)
        self.assertNotIn('"Themes..."', q)

    def test_power_and_settings_side_by_side(self):
        # "Power and System Settings should be half width side by side, power on the left, and system
        # settings on the right" (the operator, 2026-12-27).
        q = read(GEAR, "Panel.qml")
        row = q.split("id: powerRow", 1)[1].split("component MenuButton", 1)[0]
        self.assertLess(row.index('text: "Power..."'), row.index('text: "System Settings"'))
        self.assertEqual(row.count("width: (powerRow.width - powerRow.spacing) / 2"), 2)
        self.assertIn("Row {", q.split("id: powerRow", 1)[0][-200:])

    def test_rows_in_order_and_what_they_run(self):
        q = read(GEAR, "Panel.qml")
        order = ['text: "Themes"', 'text: "Wallpaper"', 'text: "Wake on LAN"', "PanelSeparator",
                 'text: "Power..."', 'text: "System Settings"']
        card = q.index("content: PanelKeyCatcher {")
        pos = [q.index(s, card) for s in order]
        self.assertEqual(pos, sorted(pos))
        self.assertIn('root.openMenu("appearance.theme")', q)
        self.assertIn('root.openMenu("system")', q)
        self.assertIn('toggle("omarchy.menu", payload)', q)       # as the Omarchy logo opens the menu
        self.assertIn('Quickshell.execDetached(["omarkable-bar", "menu", route])', q)
        self.assertIn('["omarkable-theme", "background", "list"]', q)
        self.assertIn('["omarkable-theme", "background", dir > 0 ? "next" : "prev"]', q)
        self.assertIn('Quickshell.execDetached(["omarkable-display", "wake-net", v])', q)
        self.assertEqual(q.count("omarkable-grid"), 1)
        self.assertIn('Quickshell.execDetached(["omarkable-grid", "settings"])', q)
        self.assertIn("now - root.lastToggle < 600", q)
        self.assertNotIn("Qt.darker", q)

    def test_the_commands_exist(self):
        menu = read(CFG, "extensions", "omarchy-menu.jsonc")
        self.assertIn('"appearance.theme": {', menu)                 # Style > Theme, omarkable's themes
        self.assertIn('"appearance.theme.omk-omarkable"', menu)
        bar = read(REPO, "rootfs", "bin", "omarkable-bar")
        self.assertIn('exec omarchy-menu toggle "$route"', bar)
        self.assertIn('if [ "$route" = system ]; then exec omarkable-menu-system; fi', bar)
        disp = read(REPO, "rootfs", "bin", "omarkable-display")
        self.assertIn("omarkable-display wake-net on|off", disp)
        self.assertIn('"wake_net": c["OMK_WAKE_NET"]', disp)            # the state file's key the switch reads
        grid = read(REPO, "rootfs", "lib", "omarkable_grid.py")
        self.assertIn('FULL_MARK = "/usr/lib/omarkable/full/boot-ok"', grid)
        self.assertIn('path: "/usr/lib/omarkable/full/boot-ok"', read(GEAR, "Panel.qml"))
        self.assertIn("Needs full mode", grid)
        self.assertIn('"Needs full mode"', read(GEAR, "Panel.qml"))

    def test_gear_in_the_bar_and_a_valid_manifest(self):
        cfg = json.loads(read(CFG, "shell.json"))
        right = [e["id"] for e in cfg["bar"]["layout"]["right"]]
        self.assertEqual(right[-1], "omarkable.settings")
        m = json.loads(read(GEAR, "manifest.json"))
        self.assertEqual((m["id"], m["kinds"], m["entryPoints"]["barWidget"]), ("omarkable.settings", ["bar-widget"], "Panel.qml"))


class AppOrder(unittest.TestCase):
    """The operator saw Terminal, Omawrite and the other pinned apps ahead of 1Password."""

    def list_apps(self, desktop):
        src = read(REPO, "rootfs", "lib", "omarkable_grid.py")
        tree = ast.parse(src)
        want = {"App", "app_key", "list_apps", "hidden_ids", "find_koreader"}
        consts = {"PINNED", "GLYPH_BY_WORD", "HIDDEN_PREFIX", "KEEP", "HIDE_IDS", "SHOW_IDS"}
        body = [n for n in tree.body if (isinstance(n, (ast.FunctionDef, ast.ClassDef)) and n.name in want)
                or (isinstance(n, ast.Assign) and any(isinstance(t, ast.Name) and t.id in consts for t in n.targets))]

        class Info:
            def __init__(self, i, name):
                self.i, self.name = i, name

            def get_id(self):
                return self.i

            def should_show(self):
                return True

            def get_display_name(self):
                return self.name

            get_name = get_display_name

            def get_string(self, _k):
                return ""

            def get_executable(self):
                return ""

        class Gio:
            DesktopAppInfo = Info

            class AppInfo:
                @staticmethod
                def get_all():
                    return [Info(i, n) for i, n in desktop]

        class Glyphs(dict):
            def __missing__(self, k):
                return "g"

        ns = {"Gio": Gio, "GL": Glyphs(), "os": os, "re": re, "shlex": __import__("shlex"),
              "OMARCHY_HIDES": "/nonexistent/launcher.hides"}
        exec(compile(ast.Module(body=body, type_ignores=[]), "omarkable-grid", "exec"), ns)
        return [a.name for a in ns["list_apps"]()]

    def test_every_tile_by_name_digits_first(self):
        names = self.list_apps([("omarkable-terminal.desktop", "Terminal"), ("omawrite.desktop", "Omawrite"),
                                ("brave-browser.desktop", "Brave"), ("1password.desktop", "1Password"),
                                ("btop.desktop", "btop"), ("org.pwmt.zathura.desktop", "Zathura"),
                                ("org.gnome.Papers.desktop", "Papers"), ("aerc.desktop", "Mail")])
        self.assertEqual(names, ["1Password", "Brave", "btop", "Mail", "Omawrite", "Papers", "Settings",
                                 "Terminal", "Zathura"])

    def test_case_does_not_split_the_order(self):
        names = self.list_apps([("a.desktop", "alpha"), ("b.desktop", "Beta"), ("c.desktop", "gamma"),
                                ("d.desktop", "Delta"), ("e.desktop", "2048")])
        # Terminal is always a tile (foot as the fallback when no desktop entry names it)
        self.assertEqual(names, ["2048", "alpha", "Beta", "Delta", "gamma", "Settings", "Terminal"])


class SmallWindowsFloat(unittest.TestCase):
    def rules(self):
        out = []
        for ln in read(REPO, "rootfs", "config", "sway", "config").splitlines():
            m = re.match(r'^for_window \[app_id="([^"]+)"\] (.*)$', ln)
            if m:
                out.append((m.group(1), [c.strip() for c in m.group(2).split(",")]))
        return out

    def commands(self, app_id):
        return [c for pat, cmds in self.rules() if re.search(pat, app_id) for c in cmds]

    def app_id_in(self, path, pattern):
        m = re.search(pattern, read(REPO, *path.split("/")))
        self.assertTrue(m, path)
        return m.group(1)

    def test_speed_tests_float_centered(self):
        app = self.app_id_in("rootfs/bin/omarkable-speedtest", r"exec foot -a (\S+)")
        self.assertEqual(app, "org.omarchy.speedtest")
        c = self.commands(app)
        self.assertIn("floating enable", c)
        self.assertIn("move position center", c)
        self.assertFalse([x for x in c if x.startswith("resize")], c)   # foot -W sizes it to its text
        menu = read(CFG, "extensions", "omarchy-menu.jsonc")
        self.assertIn('"action":"omarkable-speedtest network"', menu)
        self.assertIn('"action":"omarkable-speedtest disk"', menu)

    def test_omarchys_floating_windows_float_centered(self):
        """Upstream's floating-window tag (default/hypr/apps/system.lua) at the pin, less the apps
        the tablet runs tiled."""
        path = upstream_file(os.path.join("default", "hypr", "apps", "system.lua"))
        if not path:
            self.skipTest("upstream submodule not checked out")
        lua = read(path)
        m = re.search(r'o\.window\(\s*"\(([^)]*)\)",\s*\{\s*tag = "\+floating-window"', lua)
        self.assertTrue(m, "upstream's floating-window class list")
        self.assertIn('o.window({ tag = "floating-window" }, { size = { 875, 600 } })', lua)
        tiled = {"org.codeberg.dnkl.foot", "org.omarchy.btop", "org.gnome.NautilusPreviewer", "org.gnome.Papers"}
        for app in m.group(1).split("|"):
            c = self.commands(app)
            if app in tiled:
                self.assertNotIn("floating enable", c, app)
                continue
            self.assertIn("floating enable", c, app)
            self.assertIn("move position center", c, app)
        for app in ("Omarchy", "About", "TUI.float", "org.omarchy.bash"):
            self.assertIn("resize set 875 600", self.commands(app), app)

    def test_file_choosers_float_in_front(self):
        """The portal's dialogs (xdg-desktop-portal-gtk's file chooser, Folio's chooser) float, centered,
        at upstream's floating-window size, as default/hypr/apps/system.lua tags them. Tiled, the
        chooser omaview asked for sat behind omaview's floating window (the owner, 2026-12-29)."""
        path = upstream_file(os.path.join("default", "hypr", "apps", "system.lua"))
        if path:
            lua = read(path)
            for app in ("xdg-desktop-portal-gtk", "folio-chooser"):
                self.assertIn('o.window("%s", { tag = "+floating-window" })' % app, lua)
        for app in ("xdg-desktop-portal-gtk", "folio-chooser"):
            c = self.commands(app)
            self.assertIn("floating enable", c, app)
            self.assertIn("move position center", c, app)
            self.assertIn("resize set 875 600", c, app)
        for app in ("xdg-desktop-portal-gtk-x", "org.gnome.Nautilus"):
            self.assertNotIn("floating enable", self.commands(app), app)

    def test_update_about_and_notices_float(self):
        self.assertEqual(self.app_id_in("rootfs/bin/omarkable-update", r"exec foot -a (\S+)"), "org.omarchy.terminal")
        self.assertEqual(self.app_id_in("apps/fastfetch/bin/omarkable-about", r'APP_ID=(\S+)'), "omarkable-fastfetch")
        for app in ("org.omarchy.terminal", "omarkable-fastfetch", "omarkable-float", "org.omarchy.about"):
            self.assertIn("floating enable", self.commands(app), app)

    def test_apps_stay_tiled(self):
        for app in ("foot", "org.codeberg.dnkl.foot", "omarkable-keybindings", "btop", "org.omarchy.btop",
                    "koreader", "com.github.xournalpp.xournalpp", "brave-browser", "omawrite"):
            self.assertNotIn("floating enable", self.commands(app), app)


if __name__ == "__main__":
    unittest.main(verbosity=1)

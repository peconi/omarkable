#!/usr/bin/python3
"""test-display.py: off-device checks of omarkable-display's pure logic (rootfs/bin/omarkable-display).

  python3 device/tests/test-display.py      -> "OK"
  python3 device/tests/test-display.py --group NAME   -> one group of classes, as tools/test-all.sh
                                                         runs it (--groups lists them, --check-groups
                                                         checks that every class is in one)

- color zones per level: off and all as the bridge's words, the bar's strip from the workspace's
  usable area, the wallpaper level's free pieces around tiled and floating windows, the fallback to
  the whole workspace when there are more pieces than the bridge takes (16), scale 2 to buffer pixels;
- orientation rules: the Type Folio's landscape wins while attached (when that rule is on), a lock
  keeps the locked orientation, otherwise the sensor's, and lying flat keeps the current one;
- each orientation's output size, bridge rotation and calibration matrix agree with the derived
  matrices of rootfs/libexec/omarkable-session-conf;
- refresh levels keep docs/hardware.md 8.5's numbers;
- the lock screen is found in sway's tree (it is drawn in color at every color level);
- color apps (color-apps auto): a drawing, image or PDF app's window on screen is a color zone at
  every level, also off, matched by its app_id or the app_id's last dotted part;
- color as three ticks (status bar, wallpaper, apps): new installs tick Apps only (OMK_COLOR=off in
  the light template and in full mode's new state), an older build's level keeps what it showed (no
  OMK_COLOR line = the bar and the wallpaper), OMK_COLOR stays their summary; the user's color-apps
  additions and removals over omarkable's list; the bridge's sets (zones, wallpaper, covers): a
  terminal over the wallpaper is a cover, a floating color app cuts its covers, a hidden tab is never
  color, too many windows leave the wallpaper gray; the root helper takes the new keys;
- a Transparent bar's strip is drawn like the wallpaper (every combination of bar background, Status
  bar tick and Wallpaper tick), the Status bar tick follows the Wallpaper's in the daemon, Settings
  and the bar's Color card while the bar is transparent.
"""
import importlib.machinery
import importlib.util
import io
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
SRC = os.path.join(REPO, "rootfs", "bin", "omarkable-display")
sys.dont_write_bytecode = True  # no __pycache__ next to the script in rootfs/bin
loader = importlib.machinery.SourceFileLoader("omkdisplay", SRC)
spec = importlib.util.spec_from_loader("omkdisplay", loader)
assert spec is not None
D = importlib.util.module_from_spec(spec)
loader.exec_module(D)

OUT = D.rect(0, 0, 1080, 810)          # logical, scale 2
WS = D.rect(0, 52, 1080, 758)          # the bar takes 52 logical px at the top


def win(app_id, x, y, w, h, **kw):
    n = {"type": "con", "app_id": app_id, "rect": D.rect(x, y, w, h), "visible": True}
    n.update(kw)
    return n


class ColorApps(unittest.TestCase):
    NAMES = D.app_list({"OMK_COLOR_APP_LIST": D.COLOR_APP_LIST})

    def test_defaults_for_older_session_files(self):
        # OMK_COLOR's default is what a session.conf of an older build without the line showed (the
        # ruling of 2026-12-26, Bar + wallpaper); new installs write OMK_COLOR=off (ColorTicks).
        self.assertEqual(D.DEFAULTS["OMK_COLOR"], "wallpaper")
        self.assertEqual(D.DEFAULTS["OMK_COLOR_ON"], "wallpaper")
        self.assertEqual(D.DEFAULTS["OMK_COLOR_APPS"], "auto")
        for name in ("xournalpp", "rnote", "zathura"):
            self.assertIn(name, self.NAMES)
        self.assertNotIn("koreader", self.NAMES)  # KOReader stays mono

    def test_color_fallbacks_follow_the_default(self):
        # Settings and the theme read session.conf themselves: with no OMK_COLOR line they must show
        # the same level the daemon applies (they still said "bar" after the default moved).
        root = os.path.join(HERE, "..", "..", "rootfs", "bin")
        grid = open(os.path.join(root, "..", "lib", "omarkable_grid.py"), encoding="utf-8").read()
        theme = open(os.path.join(root, "omarkable-theme"), encoding="utf-8").read()
        want = D.DEFAULTS["OMK_COLOR"]
        self.assertEqual(re.findall(r'c\.get\("OMK_COLOR", "(\w+)"\)', grid), [want])
        self.assertEqual(re.findall(r'read_conf\(\)\.get\("OMK_COLOR", "(\w+)"\)', theme), [want])

    def test_fastfetch_window_is_a_color_app(self):
        # About this tablet (omarkable-about: foot --app-id omarkable-fastfetch) is in color by itself,
        # even at level off; a plain terminal (foot) and the other floating helpers stay mono.
        self.assertIn("omarkable-fastfetch", self.NAMES)
        self.assertTrue(D.color_app("omarkable-fastfetch", self.NAMES))
        self.assertFalse(D.color_app("omarkable-float", self.NAMES))
        tree = {"nodes": [{"type": "output", "nodes": [
            {"type": "workspace", "name": "1", "nodes": [win("foot", 0, 52, 1080, 758)],
             "floating_nodes": [win("omarkable-fastfetch", 120, 80, 840, 700, type="floating_con")]}]}]}
        rects = D.color_app_windows(tree, "1", self.NAMES)
        self.assertEqual(rects, [D.rect(120, 80, 840, 700)])
        self.assertEqual(D.zones_for("off", OUT, WS, [], 2, rects), "240,160,1680,1400")

    def test_match_by_app_id(self):
        self.assertTrue(D.color_app("com.github.xournalpp.xournalpp", self.NAMES))
        self.assertTrue(D.color_app("org.pwmt.zathura", self.NAMES))
        self.assertTrue(D.color_app("Rnote", self.NAMES))
        self.assertFalse(D.color_app("foot", self.NAMES))
        self.assertFalse(D.color_app("rocks.koreader.KOReader", self.NAMES))
        self.assertFalse(D.color_app(None, self.NAMES))
        self.assertEqual(D.app_list({"OMK_COLOR_APP_LIST": " Foo, ,bar.baz "}), {"foo", "bar.baz"})

    def test_app_window_is_a_zone_at_off_and_bar(self):
        app = [D.rect(540, 52, 540, 758)]
        self.assertEqual(D.zones_for("off", OUT, WS, [], 2, app), "1080,104,1080,1516")
        self.assertEqual(D.zones_for("bar", OUT, WS, [], 2, app), "0,0,2160,104 1080,104,1080,1516")
        self.assertEqual(D.zones_for("all", OUT, WS, [], 2, app), "all")
        self.assertEqual(D.zones_for("off", OUT, WS, [], 2, []), "none")

    def test_windows_on_screen_only(self):
        tree = {"nodes": [{"type": "output", "nodes": [
            {"type": "workspace", "name": "1", "nodes": [win("foot", 0, 52, 540, 758),
                                                         win("com.github.xournalpp.xournalpp", 540, 52, 540, 758)],
             "floating_nodes": [win("org.pwmt.zathura", 100, 100, 300, 200)]},
            {"type": "workspace", "name": "2", "nodes": [win("com.github.flxzt.rnote", 0, 52, 1080, 758,
                                                             visible=False)]}]}]}
        rects = D.color_app_windows(tree, "1", self.NAMES)
        self.assertEqual(rects, [D.rect(540, 52, 540, 758), D.rect(100, 100, 300, 200)])
        self.assertEqual(D.color_app_windows(tree, "2", self.NAMES), [])  # rnote not on screen


def conf_from(text):
    path = os.path.join(os.environ.get("TMPDIR", "/tmp"), "omk-test-display-%d.conf" % os.getpid())
    with open(path, "w") as f:
        f.write(text)
    try:
        return D.read_conf(path)
    finally:
        os.unlink(path)


class ColorTicks(unittest.TestCase):
    HIS = {"bar": True, "wallpaper": True, "apps": "auto"}

    def test_new_installs_tick_apps_only(self):
        # The operator's ruling of 2026-12-27: new installs color the apps only.
        light = open(os.path.join(REPO, "device", "install-light.sh"), encoding="utf-8").read()
        full = open(os.path.join(REPO, "full", "install-full.sh"), encoding="utf-8").read()
        self.assertRegex(light, r"(?m)^OMK_COLOR=off\b")
        self.assertIn("OMK_COLOR=off", full)
        self.assertEqual(D.color_parts(conf_from("OMK_COLOR=off\n")), {"bar": False, "wallpaper": False, "apps": "auto"})

    def test_older_settings_keep_what_they_showed(self):
        # His tablet: no color line at all (the old default), color apps auto -> bar + wallpaper + apps.
        self.assertEqual(D.color_parts(conf_from("#OMK_COLOR_APPS=auto\n")), self.HIS)
        self.assertEqual(D.color_parts(conf_from("OMK_COLOR=bar\n")), {"bar": True, "wallpaper": False, "apps": "auto"})
        self.assertEqual(D.color_parts(conf_from("OMK_COLOR=all\nOMK_COLOR_APPS=off\n")),
                         {"bar": True, "wallpaper": True, "apps": "all"})
        self.assertEqual(D.color_parts(conf_from("OMK_COLOR=off\nOMK_COLOR_APPS=off\n")),
                         {"bar": False, "wallpaper": False, "apps": "off"})
        # once a tick is saved the ticks rule, whatever the old level says
        self.assertEqual(D.color_parts(conf_from("OMK_COLOR=all\nOMK_COLOR_BAR=off\nOMK_COLOR_WALLPAPER=on\n")),
                         {"bar": False, "wallpaper": True, "apps": "auto"})

    def test_summary_for_older_readers(self):
        self.assertEqual(D.legacy_level({"bar": False, "wallpaper": False, "apps": "auto"}), "off")  # paper theme
        self.assertEqual(D.legacy_level({"bar": True, "wallpaper": False, "apps": "off"}), "bar")
        self.assertEqual(D.legacy_level({"bar": False, "wallpaper": True, "apps": "auto"}), "wallpaper")
        self.assertEqual(D.legacy_level({"bar": False, "wallpaper": False, "apps": "all"}), "all")
        self.assertEqual(D.color_kv(self.HIS), {"OMK_COLOR_BAR": "on", "OMK_COLOR_WALLPAPER": "on",
                                                "OMK_COLOR_APPS": "auto", "OMK_COLOR": "wallpaper"})

    def test_toggle_memory(self):
        for parts in (self.HIS, {"bar": False, "wallpaper": True, "apps": "off"}, {"bar": True, "wallpaper": False, "apps": "all"}):
            self.assertEqual(D.decode_parts(D.encode_parts(parts)), parts)
        self.assertEqual(D.encode_parts({"bar": False, "wallpaper": False, "apps": "off"}), "none")
        # an older build's memory (OMK_COLOR_ON) when the new one is empty; Apps only without either
        self.assertEqual(D.decode_parts("", {"OMK_COLOR_ON": "bar", "OMK_COLOR_APPS": "auto"}),
                         {"bar": True, "wallpaper": False, "apps": "auto"})
        self.assertEqual(D.decode_parts(""), {"bar": False, "wallpaper": False, "apps": "auto"})

    def test_commands_without_the_daemon(self):
        his = conf_from("#OMK_COLOR_APPS=auto\n")
        kv = D.color_save_offline(["color", "bar", "off"], his)
        self.assertEqual(kv, {"OMK_COLOR_BAR": "off", "OMK_COLOR_WALLPAPER": "on", "OMK_COLOR_APPS": "auto",
                              "OMK_COLOR": "wallpaper"})
        off = conf_from("OMK_COLOR=off\nOMK_COLOR_APPS=off\n")
        self.assertEqual(D.color_save_offline(["color", "apps", "on"], off)["OMK_COLOR_APPS"], "auto")
        self.assertEqual(D.color_save_offline(["color", "wallpaper"], off)["OMK_COLOR_BAR"], "on")  # the old level
        self.assertEqual(D.color_save_offline(["color-apps", "all"], off)["OMK_COLOR"], "all")
        self.assertIsNone(D.color_save_offline(["color", "bar", "maybe"], off))
        self.assertIsNone(D.color_save_offline(["color-apps", "add", "../etc"], off))

    def test_user_overrides_over_our_list(self):
        c = {"OMK_COLOR_APP_LIST": "a,b,c", "OMK_COLOR_APPS_ADD": "x", "OMK_COLOR_APPS_REMOVE": "b"}
        self.assertEqual(D.app_list(c), {"a", "c", "x"})
        c["OMK_COLOR_APP_LIST"] = "a,b,c,d"   # a later build adds d: it comes, b stays removed
        self.assertEqual(D.app_list(c), {"a", "c", "d", "x"})
        self.assertEqual(D.apps_change(c, "add", "B"), ("x", ""))
        self.assertEqual(D.apps_change(c, "remove", "x"), ("", "b"))
        self.assertEqual(D.apps_change(c, "remove", "a"), ("x", "a,b"))
        self.assertEqual(D.apps_change(c, "add", "foot"), ("foot,x", "b"))
        self.assertEqual(D.apps_change(c, "reset"), ("", ""))
        self.assertIsNone(D.apps_change(c, "add", "bad id"))

    def test_shipped_list(self):
        names = D.app_list({"OMK_COLOR_APP_LIST": D.COLOR_APP_LIST})
        for a in ("omarkable-fastfetch", "omaview", "brave-browser", "xournalpp"):
            self.assertIn(a, names)
        for a in ("foot", "koreader"):
            self.assertNotIn(a, names)

    def test_known_apps(self):
        conf = {"OMK_COLOR_APP_LIST": D.COLOR_APP_LIST, "OMK_COLOR_APPS_REMOVE": "rnote"}
        rows = {a["id"]: a for a in D.known_apps(conf, desktop=[("org.gnome.loupe", "Loupe"), ("foot", "Foot")])}
        self.assertTrue(rows["org.gnome.loupe"]["on"] and rows["org.gnome.loupe"]["ours"])
        self.assertFalse(rows["foot"]["on"] or rows["foot"]["ours"])
        self.assertFalse(rows["rnote"]["on"])
        self.assertTrue(rows["rnote"]["ours"])
        self.assertEqual(rows["omarkable-fastfetch"]["name"], "About this tablet")

    def test_desktop_apps(self):
        d = os.path.join(os.environ.get("TMPDIR", "/tmp"), "omk-test-apps-%d" % os.getpid())
        os.makedirs(d, exist_ok=True)
        try:
            for fn, body in (("org.gnome.Loupe.desktop", "[Desktop Entry]\nName=Loupe\n"),
                             ("brave-browser.desktop", "[Desktop Entry]\nName=Brave\nStartupWMClass=brave-browser\n"),
                             ("btop.desktop", "[Desktop Entry]\nName=btop\nTerminal=true\n"),
                             ("hidden.desktop", "[Desktop Entry]\nName=H\nNoDisplay=true\n")):
                with open(os.path.join(d, fn), "w") as f:
                    f.write(body)
            self.assertEqual(sorted(D.desktop_apps([d])), [("brave-browser", "Brave"), ("org.gnome.loupe", "Loupe")])
        finally:
            for fn in os.listdir(d):
                os.unlink(os.path.join(d, fn))
            os.rmdir(d)

    def tree(self, *wins, floating=()):
        return {"nodes": [{"type": "output", "nodes": [
            {"type": "workspace", "name": "9", "nodes": list(wins), "floating_nodes": list(floating)}]}]}

    def test_terminal_over_the_wallpaper_is_a_cover(self):
        names = D.app_list({"OMK_COLOR_APP_LIST": D.COLOR_APP_LIST})
        wins = D.screen_windows(self.tree(floating=[win("foot", 200, 200, 400, 300, type="floating_con")]), "9", names)
        sets = D.bridge_sets(self.HIS, OUT, WS, wins, 2)
        self.assertEqual(sets, {"zones": "0,0,2160,104", "wallpaper": "0,104,2160,1516", "covers": "400,400,800,600"})

    def test_apps_only(self):
        names = D.app_list({"OMK_COLOR_APP_LIST": D.COLOR_APP_LIST})
        t = self.tree(win("com.github.xournalpp.xournalpp", 0, 52, 540, 758), win("foot", 540, 52, 540, 758))
        sets = D.bridge_sets({"bar": False, "wallpaper": False, "apps": "auto"}, OUT, WS, D.screen_windows(t, "9", names), 2)
        self.assertEqual(sets, {"zones": "0,104,1080,1516", "wallpaper": "none", "covers": "1080,104,1080,1516"})
        sets = D.bridge_sets({"bar": False, "wallpaper": False, "apps": "all"}, OUT, WS, D.screen_windows(t, "9", names, True), 2)
        self.assertEqual(sets["covers"], "none")
        self.assertEqual(len(sets["zones"].split()), 2)

    def test_floating_color_app_cuts_the_terminal_under_it(self):
        names = D.app_list({"OMK_COLOR_APP_LIST": D.COLOR_APP_LIST})
        t = self.tree(win("foot", 0, 52, 1080, 758), floating=[win("omaview", 290, 255, 500, 400, type="floating_con")])
        sets = D.bridge_sets(self.HIS, OUT, WS, D.screen_windows(t, "9", names), 1)
        self.assertEqual(sets["zones"], "0,0,1080,52 290,255,500,400")
        self.assertEqual(len(sets["covers"].split()), 4)   # the terminal around the photo viewer

    def test_hidden_tab_is_never_color(self):
        names = D.app_list({"OMK_COLOR_APP_LIST": D.COLOR_APP_LIST})
        t = self.tree(win("omaview", 0, 52, 1080, 758, visible=False), win("foot", 0, 52, 1080, 758))
        wins = D.screen_windows(t, "9", names)
        self.assertEqual([w["color"] for w in wins], [False, False])

    def test_too_many_windows_leave_the_wallpaper_gray(self):
        wins = [{"rect": D.rect(10 * i, 60, 8, 8), "color": False, "floating": True} for i in range(40)]
        sets = D.bridge_sets(self.HIS, OUT, WS, wins, 1)
        self.assertEqual(sets["wallpaper"], "none")
        self.assertEqual(len(sets["covers"].split()), 32)

    @staticmethod
    def in_color(sets, x, y):
        """Is buffer pixel (x, y) in the zones or the wallpaper set (the bridge treats both alike)?"""
        for k in ("zones", "wallpaper"):
            for w in sets[k].split() if sets[k] != "none" else []:
                rx, ry, rw, rh = (int(v) for v in w.split(","))
                if rx <= x < rx + rw and ry <= y < ry + rh:
                    return True
        return False

    def test_transparent_bar_strip_is_drawn_like_the_wallpaper(self):
        # The owner (2026-12-28): over a dark wallpaper the strip behind a Transparent bar looked
        # different from the rest; the bar's strip followed the Status bar tick, the wallpaper the
        # Wallpaper tick. While the bar is transparent the strip follows the Wallpaper tick; the
        # Status bar tick applies to a Solid bar only.
        for bar in ("transparent", "solid"):
            for bar_tick in (False, True):
                for wall_tick in (False, True):
                    parts = {"bar": bar_tick, "wallpaper": wall_tick, "apps": "auto"}
                    sets = D.bridge_sets(parts, OUT, WS, [], 2, bar=bar)
                    case = (bar, bar_tick, wall_tick)
                    if bar == "transparent":
                        self.assertEqual(sets, {"zones": "none", "covers": "none",
                                                "wallpaper": "0,0,2160,1620" if wall_tick else "none"}, case)
                        self.assertEqual(self.in_color(sets, 10, 10), self.in_color(sets, 10, 500), case)
                    else:
                        self.assertEqual(sets, {"zones": "0,0,2160,104" if bar_tick else "none", "covers": "none",
                                                "wallpaper": "0,104,2160,1516" if wall_tick else "none"}, case)
                        self.assertEqual(self.in_color(sets, 10, 10), bar_tick, case)
                    self.assertEqual(self.in_color(sets, 10, 500), wall_tick, case)
        # too many windows: the wallpaper and the strip behind a transparent bar stay gray together
        wins = [{"rect": D.rect(10 * i, 60, 8, 8), "color": False, "floating": True} for i in range(40)]
        sets = D.bridge_sets(self.HIS, OUT, WS, wins, 1, bar="transparent")
        self.assertEqual((sets["zones"], sets["wallpaper"]), ("none", "none"))
        # a color app's window stays a zone behind a transparent bar too
        names = D.app_list({"OMK_COLOR_APP_LIST": D.COLOR_APP_LIST})
        t = self.tree(win("omaview", 0, 52, 1080, 758))
        sets = D.bridge_sets(self.HIS, OUT, WS, D.screen_windows(t, "9", names), 1, bar="transparent")
        self.assertEqual(sets, {"zones": "0,52,1080,758", "wallpaper": "0,0,1080,810", "covers": "none"})

    def test_status_bar_tick_follows_the_wallpaper_while_transparent(self):
        for bar_tick in (False, True):
            for wall_tick in (False, True):
                parts = {"bar": bar_tick, "wallpaper": wall_tick, "apps": "off"}
                self.assertEqual(D.zone_ticks(parts, "transparent"), dict(parts, bar=wall_tick))
                self.assertEqual(D.zone_ticks(parts, "solid"), parts)
                self.assertEqual(parts["bar"], bar_tick)                      # the saved tick is untouched
        self.assertEqual(D.zone_ticks({"bar": True, "wallpaper": False, "apps": "off"}, None)["bar"], False)
        with open(SRC) as f:
            src = f.read()
        # the lock screen, the old bridge's level and the menu's overlay use the same ticks
        self.assertGreaterEqual(src.count("zone_ticks(self.parts(), self.bar_background())"), 2)
        self.assertIn("bar=self.bar_background()", src)
        # a change of the bar's background sends the color sets again (the strip changes set)
        block = src[src.index('if cmd == "bar":'):src.index('if cmd == "autosleep":')]
        self.assertIn("apply_zones(force=True)", block)
        self.assertIn("check_overlay", block)
        # Settings and the bar's Color card show the Status bar tick as the Wallpaper's while transparent
        note = "Follows Wallpaper while the bar is transparent"
        self.assertIn(note, grid_source())
        with open(os.path.join(REPO, "rootfs", "config", "omarchy", "plugins", "omarkable.color", "Panel.qml")) as f:
            card = f.read()
        self.assertIn(note, card)
        self.assertIn('root.st.bar !== "solid"', card)

    def test_root_helper_takes_the_new_keys(self):
        src = open(os.path.join(REPO, "rootfs", "bin", "omarkable-settings-root"), encoding="utf-8").read()
        for key in ("OMK_COLOR_BAR", "OMK_COLOR_WALLPAPER", "OMK_COLOR_APPS_ADD", "OMK_COLOR_APPS_REMOVE", "OMK_COLOR_LAST"):
            self.assertIn('"%s"' % key, src)
        self.assertIn('"OMK_COLOR_APPS": ["auto", "all", "off"]', src)


class Zones(unittest.TestCase):
    def test_off_and_all(self):
        self.assertEqual(D.zones_for("off", OUT, WS, [], 2), "none")
        self.assertEqual(D.zones_for("all", OUT, WS, [], 2), "all")

    def test_bar(self):
        self.assertEqual(D.zones_for("bar", OUT, WS, [], 2), "0,0,2160,104")

    def test_bar_without_a_bar(self):
        self.assertEqual(D.zones_for("bar", OUT, OUT, [], 2), "none")

    def test_lock_shown(self):
        # The lock screen (app_id omarkable-lock) takes the whole screen into color at any level.
        tree = {"nodes": [{"nodes": [{"nodes": [{"app_id": "foot", "visible": True},
                                                {"app_id": "omarkable-lock", "visible": True}]}]}]}
        self.assertTrue(D.lock_shown(tree))
        tree["nodes"][0]["nodes"][0]["nodes"][1]["visible"] = False
        self.assertFalse(D.lock_shown(tree))
        self.assertFalse(D.lock_shown({"nodes": [{"floating_nodes": [{"app_id": "omk-colors"}]}]}))
        self.assertTrue(D.lock_shown({"nodes": [{"floating_nodes": [{"app_id": "omarkable-lock"}]}]}))
        self.assertFalse(D.lock_shown(None))

    def test_wallpaper_empty_workspace(self):
        self.assertEqual(D.zones_for("wallpaper", OUT, WS, [], 2), "0,0,2160,104 0,104,2160,1516")

    def test_wallpaper_tiled_window_covers_all(self):
        self.assertEqual(D.zones_for("wallpaper", OUT, WS, [D.rect(0, 52, 1080, 758)], 2), "0,0,2160,104")

    def test_wallpaper_floating_window(self):
        z = D.zones_for("wallpaper", OUT, WS, [D.rect(100, 252, 500, 400)], 2).split()
        # bar, above, below, left, right of the window (the same five the panel showed)
        self.assertEqual(z, ["0,0,2160,104", "0,104,2160,400", "0,1304,2160,316", "0,504,200,800", "1200,504,960,800"])

    def test_wallpaper_many_windows_fall_back(self):
        wins = [D.rect(10 + 60 * i, 60 + 40 * (i % 7), 30, 30) for i in range(16)]
        z = D.zones_for("wallpaper", OUT, WS, wins, 2).split()
        self.assertEqual(z, ["0,0,2160,104", "0,104,2160,1516"])

    def test_subtract_disjoint_and_inside(self):
        r = D.rect(0, 0, 10, 10)
        self.assertEqual(D.subtract(r, D.rect(20, 20, 5, 5)), [r])
        self.assertEqual(D.subtract(r, D.rect(0, 0, 10, 10)), [])
        parts = D.subtract(r, D.rect(2, 2, 4, 4))
        self.assertEqual(sum(p["width"] * p["height"] for p in parts), 100 - 16)


class Orientation(unittest.TestCase):
    C = dict(D.DEFAULTS)

    def test_keyboard_wins(self):
        c = dict(self.C, OMK_KEYBOARD_LANDSCAPE="on")
        self.assertEqual(D.wanted_orientation(c, True, "portrait", "landscape"), "landscape")

    def test_keyboard_rule_off(self):
        c = dict(self.C, OMK_KEYBOARD_LANDSCAPE="off")
        self.assertEqual(D.wanted_orientation(c, True, "portrait", "landscape"), "portrait")

    def test_lock(self):
        c = dict(self.C, OMK_ROTATION="locked", OMK_ROTATION_LOCKED="landscape-flipped")
        self.assertEqual(D.wanted_orientation(c, False, "portrait", "landscape"), "landscape-flipped")

    def test_sensor_and_flat(self):
        self.assertEqual(D.wanted_orientation(self.C, False, "portrait-flipped", "landscape"), "portrait-flipped")
        self.assertEqual(D.wanted_orientation(self.C, False, None, "portrait"), "portrait")
        self.assertEqual(D.wanted_orientation(self.C, False, "flat", "portrait"), "portrait")

    def test_matrices_match_session_conf(self):
        with open(os.path.join(REPO, "rootfs", "libexec", "omarkable-session-conf")) as f:
            conf = f.read()
        derived = dict(re.findall(r"^\s*(\d+)\) derived=\"([^\"]+)\"", conf, re.M))
        for name, (mode, rot, matrix) in D.ORIENT.items():
            self.assertEqual(derived[str(rot)], matrix, name)
            w, h = (int(v) for v in mode.split("x"))
            self.assertEqual(w > h, rot in (90, 270), name)


class Levels(unittest.TestCase):
    def test_numbers(self):
        self.assertEqual(D.LEVELS, {"calm": (3000, 20000, 800), "balanced": (1500, 8000, 400), "crisp": (700, 3000, 200)})
        self.assertEqual(D.next_in(D.LEVEL_ORDER, "crisp"), "calm")

    def test_cli_help(self):
        p = subprocess.run([sys.executable, SRC, "--help"], capture_output=True, text=True)
        self.assertEqual(p.returncode, 0)
        self.assertIn("omarkable-display level", p.stdout)


class InterfaceSize(unittest.TestCase):
    """Settings > Display & power > Interface size (sway's output scale) and Menu text (Omarchy
    Shell's font base). The menus read as too big at the old font base 24 (5.2 mm capitals, 23 mm
    rows): the shipped default keeps scale 2 and lowers the base to 13 (2.8 mm, 12 mm rows)."""
    ROOT = os.path.join(REPO, "rootfs")

    def test_steps_and_defaults(self):
        self.assertEqual(D.SIZES, {"compact": "1.5", "medium": "1.75", "large": "2"})
        self.assertEqual(D.MENU_TEXT, {"small": 11, "medium": 13, "large": 16})
        self.assertEqual(D.DEFAULTS["OMK_SCALE"], "1.75")  # Medium (the operator, 2026-12-25)
        self.assertEqual(D.DEFAULTS["OMK_MENU_TEXT"], "medium")
        for name, scale in D.SIZES.items():
            self.assertEqual(D.size_name(scale), name)
        self.assertEqual(D.size_name("2.0"), "large")
        self.assertEqual(D.size_name("1.25"), "")
        self.assertEqual(D.size_name(None), "")
        self.assertEqual(D.next_in(D.SIZE_ORDER, "large"), "compact")

    def test_menu_overlay_scales_the_shells_logical_column(self):
        # The shell writes logical pixels; Qt's Screen.devicePixelRatio stayed 2 at scale 1.5 on the
        # tablet, so the old buffer-pixel zone came out 400,8,2080,2144 (off the panel).
        seats = [{"name": "seat0", "focus": 0}]
        self.assertEqual(D.menu_overlay("bar", seats, "20,4,1040,802", 2), "40,8,2080,1604")
        self.assertEqual(D.menu_overlay("bar", seats, "200,4,1040,1072", 1.5), "300,6,1560,1608")
        self.assertEqual(D.menu_overlay("wallpaper", seats, "258,4,563,802", 1.75), "452,7,985,1404")
        self.assertEqual(D.menu_overlay("bar", [{"focus": 13}], "20,4,1040,802", 2), "none")

    def test_shell_module_writes_logical_pixels(self):
        with open(os.path.join(self.ROOT, "config", "omarchy", "bar", "ShellOverlay.qml")) as f:
            code = "\n".join(ln for ln in f.read().splitlines() if not ln.lstrip().startswith("//"))
        self.assertNotIn("devicePixelRatio", code)
        self.assertNotIn("dpr", code)

    def test_root_helper_takes_exactly_these_values(self):
        with open(os.path.join(self.ROOT, "bin", "omarkable-settings-root")) as f:
            src = f.read()
        self.assertIn('"OMK_SCALE": %s' % str(sorted(D.SIZES.values())).replace("'", '"'), src)
        self.assertIn('"OMK_MENU_TEXT": ["small", "medium", "large"]', src)

    def test_shell_toml_is_medium_and_pins_the_bar(self):
        with open(os.path.join(self.ROOT, "config", "omarchy", "shell.toml")) as f:
            toml = f.read()
        self.assertEqual(re.findall(r"^base-size = (\d+)$", toml, re.M), [str(D.MENU_TEXT["medium"])])
        bar = toml.split("[bar]", 1)[1]
        self.assertRegex(bar, r"(?m)^scale-with-font = false$")
        # upstream's bar tokens doubled: the bar omarkable drew at base-size 24 with scale-with-font
        for key, val in (("size-horizontal", 44), ("icon-slot", 54), ("icon-canvas", 32), ("icon-font", 26),
                         ("icon-size", 24), ("status-slot", 42)):
            self.assertRegex(bar, r"(?m)^%s = %d$" % (key, val))

    def run_profile(self, conf, env_text=None):
        import shutil
        import tempfile
        d = tempfile.mkdtemp(prefix="omk-prof-")
        try:
            home, sc = os.path.join(d, "home"), os.path.join(d, "session.conf")
            os.makedirs(home)
            with open(sc, "w") as f:
                f.write(conf)
            env = {"HOME": home, "PATH": "/usr/bin:/bin", "OMK_STATE_CONF": sc, "TMPDIR": d,
                   "OMK_SHELL_PROFILE_SRC": os.path.join(self.ROOT, "config", "omarchy"),
                   "OMARCHY_PATH": os.path.join(d, "op"), "OMK_SKEL": os.path.join(d, "skel")}
            if env_text:
                env["OMK_MENU_TEXT"] = env_text
            p = subprocess.run(["bash", os.path.join(self.ROOT, "bin", "omarkable-shell-profile"), "--quiet"],
                               capture_output=True, text=True, env=env, timeout=60)
            self.assertEqual(p.returncode, 0, p.stderr)
            with open(os.path.join(home, ".config", "omarchy", "shell.toml")) as f:
                toml = f.read()
            left = [n for n in os.listdir(d) if n.startswith("omk-shell.")]
            self.assertEqual(left, [])  # temp files gone
            return re.findall(r"^base-size = (\d+)$", toml, re.M)
        finally:
            shutil.rmtree(d, ignore_errors=True)

    def test_profile_writes_the_menu_text_base(self):
        for name, base in D.MENU_TEXT.items():
            self.assertEqual(self.run_profile("OMK_MENU_TEXT=%s\nOMK_POWER_PROFILE=saver\n" % name), [str(base)], name)
        self.assertEqual(self.run_profile("#OMK_MENU_TEXT=large\n"), ["13"])
        # the daemon passes the new choice in the environment (the saved file may lag behind)
        self.assertEqual(self.run_profile("OMK_MENU_TEXT=small\n", env_text="large"), ["16"])

    def test_session_start_restores_the_scale(self):
        import tempfile
        with tempfile.NamedTemporaryFile("w", suffix=".conf", delete=False) as f:
            f.write("OMK_SCALE=1.75\n")
        try:
            p = subprocess.run(["bash", os.path.join(self.ROOT, "libexec", "omarkable-session-conf"), "--headless"],
                               capture_output=True, text=True, env={"PATH": "/usr/bin:/bin", "OMK_STATE_CONF": f.name},
                               timeout=30)
        finally:
            os.unlink(f.name)
        self.assertIn("output HEADLESS-1 mode 2160x1620 scale 1.75", p.stdout)

    def test_settings_rows(self):
        with open(os.path.join(self.ROOT, "lib", "omarkable_grid.py")) as f:
            src = f.read()
        self.assertIn('dseg("size", "size", [("compact", "Compact"), ("medium", "Medium"),', src)
        self.assertIn('dseg("menu_text", "menu-text", [("small", "Small"), ("medium", "Medium"),', src)
        self.assertIn("background-size: cover", src)  # the sleep screen fills a fractional-scale output


class MediumByDefault(unittest.TestCase):
    """Interface size Medium (output scale 1.75) for a new install and the first start: every place
    that falls back to a scale when state/session.conf has none says 1.75."""

    def read(self, *rel):
        with open(os.path.join(REPO, *rel)) as f:
            return f.read()

    def test_session_start_without_a_saved_size(self):
        import tempfile
        with tempfile.NamedTemporaryFile("w", suffix=".conf", delete=False) as f:
            f.write("OMK_ROTATE=90\n")
        try:
            p = subprocess.run(["bash", os.path.join(REPO, "rootfs", "libexec", "omarkable-session-conf"), "--headless"],
                               capture_output=True, text=True, env={"PATH": "/usr/bin:/bin", "OMK_STATE_CONF": f.name},
                               timeout=30)
        finally:
            os.unlink(f.name)
        self.assertIn("output HEADLESS-1 mode 2160x1620 scale 1.75", p.stdout)

    def test_every_fallback_is_medium(self):
        self.assertRegex(self.read("full", "overlay", "usr", "lib", "omarkable", "full", "session"), r"(?m)^OMK_SCALE=1\.75$")
        self.assertRegex(self.read("device", "bin", "omarkable"), r"(?m)^OMK_SCALE=1\.75$")
        self.assertRegex(self.read("rootfs", "config", "sway", "config"), r"(?m)^output \* scale 1\.75$")
        grid = self.read("rootfs", "lib", "omarkable_grid.py")
        self.assertIn('c.get("OMK_SCALE", "1.75")', grid)
        self.assertNotIn('c.get("OMK_SCALE", "2")', grid)


class CalmByDefault(unittest.TestCase):
    """The owner, 2026-12-28: "Default refresh on system should be Calm, rather than balanced". A
    session.conf without a refresh level (every new install) gets Calm everywhere a default is read;
    a level the user chose (a value written in session.conf) stays."""

    def read(self, *rel):
        with open(os.path.join(REPO, *rel)) as f:
            return f.read()

    def test_new_install_reads_calm(self):
        self.assertEqual(D.DEFAULTS["OMK_REFRESH_LEVEL"], "calm")
        self.assertEqual(conf_from("")["OMK_REFRESH_LEVEL"], "calm")
        self.assertEqual(conf_from("OMK_COLOR=off\n")["OMK_REFRESH_LEVEL"], "calm")  # what the installers write

    def test_a_chosen_level_stays(self):
        for lv in ("balanced", "crisp", "calm"):
            self.assertEqual(conf_from("OMK_REFRESH_LEVEL=%s\n" % lv)["OMK_REFRESH_LEVEL"], lv)

    def test_the_bridge_gets_calm_timings_by_default(self):
        # The daemon's own apply_level() on a session.conf without a level sends the calm timings,
        # and a chosen balanced still sends balanced's.
        for text, want in (("", ["idle-ms 3000", "max-age-ms 20000", "full-after 800"]),
                           ("OMK_REFRESH_LEVEL=balanced\n", ["idle-ms 1500", "max-age-ms 8000", "full-after 400"]),
                           ("OMK_REFRESH_LEVEL=bogus\n", ["idle-ms 3000", "max-age-ms 20000", "full-after 800"])):
            dm = D.Daemon.__new__(D.Daemon)
            dm.conf = conf_from(text)
            sent = []
            dm.ctl = lambda *lines: sent.extend(lines) or True
            dm.apply_level()
            self.assertEqual(sent, want, text)

    def test_every_fallback_is_calm(self):
        panel = self.read("rootfs", "config", "omarchy", "plugins", "omarkable.refresh", "Panel.qml")
        self.assertIn('st.level || "calm"', panel)
        self.assertNotIn('st.level || "balanced"', panel)
        display = self.read("rootfs", "bin", "omarkable-display")
        self.assertIn('LEVELS.get(lv, LEVELS[DEFAULTS["OMK_REFRESH_LEVEL"]])', display)
        guide = self.read("docs", "guide", "display-and-power.md")
        self.assertIn("| Calm (default) |", guide)
        self.assertNotIn("| Balanced (default) | A finished line", guide)

    def test_settings_without_the_daemon_state_shows_calm(self):
        # Settings reads the display daemon's state file; while it is missing (the daemon not up
        # yet), display_state() falls back to session.conf, where no level means Calm.
        import ast
        import json
        import tempfile
        import types
        tree = ast.parse(self.read("rootfs", "lib", "omarkable_grid.py"))
        grid = [n for n in tree.body if isinstance(n, ast.ClassDef) and n.name == "Grid"][0]
        fn = [n for n in grid.body if isinstance(n, ast.FunctionDef) and n.name == "display_state"][0]
        with tempfile.TemporaryDirectory() as run:
            ns = {"os": os, "json": json, "RUN": run}
            exec(compile(ast.Module(body=[fn], type_ignores=[]), "omarkable-grid", "exec"), ns)
            for conf, want in (({}, "calm"), ({"OMK_REFRESH_LEVEL": "balanced"}, "balanced"),
                               ({"OMK_REFRESH_LEVEL": "crisp"}, "crisp")):
                me = types.SimpleNamespace(conf=conf)
                self.assertEqual(ns["display_state"](me)["level"], want, conf)


class FolioRotatesByDefault(unittest.TestCase):
    """The owner, 2026-12-29: "Folio Keyboard default setting should be set to Rotates too". A
    session.conf without OMK_KEYBOARD_LANDSCAPE (every new install, and every user who never chose
    in Settings: only a choice writes the key) reads off, so an attached Type Folio no longer holds
    landscape; a value written there (the user's own choice, on or off) stays."""

    def test_new_install_and_unchosen_read_rotates(self):
        self.assertEqual(D.DEFAULTS["OMK_KEYBOARD_LANDSCAPE"], "off")
        self.assertEqual(conf_from("")["OMK_KEYBOARD_LANDSCAPE"], "off")
        self.assertEqual(conf_from("OMK_COLOR=off\nOMK_SCALE=1.75\n")["OMK_KEYBOARD_LANDSCAPE"], "off")

    def test_the_folio_attached_rotates_with_the_sensor(self):
        for conf in (conf_from(""), {}):  # read from a file, and a dict that lacks the key
            self.assertEqual(D.wanted_orientation(conf, True, "portrait", "landscape"), "portrait")

    def test_a_chosen_value_stays(self):
        on = conf_from("OMK_KEYBOARD_LANDSCAPE=on\n")
        self.assertEqual(on["OMK_KEYBOARD_LANDSCAPE"], "on")
        self.assertEqual(D.wanted_orientation(on, True, "portrait", "landscape"), "landscape")
        self.assertEqual(conf_from("OMK_KEYBOARD_LANDSCAPE=off\n")["OMK_KEYBOARD_LANDSCAPE"], "off")

    def test_another_setting_never_writes_the_default(self):
        # The apply path saves only what changed: a Refresh change writes no Folio line.
        dm = D.Daemon.__new__(D.Daemon)
        dm.conf = conf_from("")
        calls = []
        real = D.subprocess.Popen
        D.subprocess.Popen = lambda argv, **kw: calls.append(argv) or type("P", (), {"poll": lambda s: 0})()
        try:
            dm.save(OMK_REFRESH_LEVEL="crisp")
        finally:
            D.subprocess.Popen = real
        self.assertEqual(len(calls), 1)
        self.assertNotIn("OMK_KEYBOARD_LANDSCAPE", calls[0])

    def test_settings_without_the_daemon_state_shows_rotates(self):
        import ast
        import types
        with open(os.path.join(REPO, "rootfs", "lib", "omarkable_grid.py")) as f:
            tree = ast.parse(f.read())
        grid = [n for n in tree.body if isinstance(n, ast.ClassDef) and n.name == "Grid"][0]
        fn = [n for n in grid.body if isinstance(n, ast.FunctionDef) and n.name == "display_state"][0]
        with tempfile.TemporaryDirectory() as run:
            ns = {"os": os, "json": json, "RUN": run}
            exec(compile(ast.Module(body=[fn], type_ignores=[]), "omarkable-grid", "exec"), ns)
            for conf, want in (({}, "off"), ({"OMK_KEYBOARD_LANDSCAPE": "on"}, "on")):
                me = types.SimpleNamespace(conf=conf)
                self.assertEqual(ns["display_state"](me)["keyboard_landscape"], want, conf)

    def test_docs_say_rotates_is_the_default(self):
        with open(os.path.join(REPO, "docs", "guide", "display-and-power.md")) as f:
            guide = f.read()
        self.assertIn("**Folio keyboard: Rotates too** (default)", guide)
        with open(os.path.join(REPO, "docs", "rootfs.md")) as f:
            self.assertIn("| `OMK_KEYBOARD_LANDSCAPE` | `off` |", f.read())


class HelpTexts(unittest.TestCase):
    """Usage texts the command reference (docs/commands.md) shows: whole, and in order."""

    def test_lock_help_prints_its_whole_header(self):
        path = os.path.join(REPO, "rootfs", "bin", "omarkable-lock")
        with open(path) as f:
            lines = f.read().split("\n")
        header = []
        for ln in lines[1:]:
            if not ln.startswith("#"):
                break
            header.append(ln[2:] if ln.startswith("# ") else ln[1:])
        out = subprocess.run(["bash", path, "--help"], capture_output=True, text=True, timeout=10)
        self.assertEqual(out.returncode, 0)
        self.assertEqual(out.stdout.rstrip("\n").split("\n"), header)

    def test_grid_help_keeps_each_entry_together(self):
        with open(os.path.join(REPO, "rootfs", "bin", "omarkable-grid")) as f:  # the command's usage
            src = f.read()
        i = src.index("  omarkable-grid sleep ")
        nxt = src[i:].split("\n")[1]
        self.assertIn("(omarkable-display shows it before the tablet suspends)", nxt)


class FakeSway:
    """Records the commands omarkable-display's daemon sends; answers the queries it makes."""

    def __init__(self):
        self.cmds = []

    def ask(self, t, payload=b""):
        if t == 3:
            return [{"name": "HEADLESS-1", "active": True, "scale": 2.0, "rect": {"x": 0, "y": 0, "width": 1080, "height": 810},
                     "current_mode": {"width": 2160, "height": 1620}}]
        return {} if t == 4 else []

    def cmd(self, text):
        self.cmds.append(text)
        return True


class KeepTheUsersSize(unittest.TestCase):
    """The user's Interface size and Menu text always win ("whenever you do something you seem to
    reset the interface size to Large", the operator, 2026-12-25). The paths that brought Large back:
    the display daemon kept the values it read at its start, and a sway reload (every dev-loop sync
    that touches sway or the branding runs one) ends in `omarkable-display reapply`, which set the
    output to the daemon's old scale over a newer one saved by anything else; two settings saved at
    once (each through its own omarkable-settings-root) could each write the file from the copy it
    read, so one choice was lost; and a sync left the old daemon running with the old code."""

    def setUp(self):
        import tempfile
        self.d = tempfile.mkdtemp(prefix="omk-keep-")
        self.conf = os.path.join(self.d, "session.conf")
        self.saved = (D.STATE_CONF, D.STATEF, D.CTL, D.PANEL_STATUS, D.ROOT_HELPER, D.LOG)
        D.STATE_CONF = self.conf
        D.STATEF = os.path.join(self.d, "display.json")
        D.CTL = os.path.join(self.d, "no-bridge.ctl")
        D.PANEL_STATUS = os.path.join(self.d, "no-panel.status")
        D.ROOT_HELPER = ["true"]
        D.LOG = os.path.join(self.d, "display.log")

    def tearDown(self):
        import shutil
        D.STATE_CONF, D.STATEF, D.CTL, D.PANEL_STATUS, D.ROOT_HELPER, D.LOG = self.saved
        shutil.rmtree(self.d, ignore_errors=True)

    def write(self, text):
        with open(self.conf, "w") as f:
            f.write(text)

    def daemon(self):
        """A display daemon without its sockets, started while session.conf said what it says now."""
        dm = D.Daemon.__new__(D.Daemon)
        dm.conf = D.read_conf()
        dm.sway = FakeSway()
        dm.timers = {}
        dm.sensor = dm.fake = None
        dm.keyboard = False
        dm.orient = "landscape"
        dm.zones = dm.overlay = None
        dm.last_sleep = {}
        return dm

    def reapply(self, dm):
        """What sway's exec_always runs after a reload, timers included."""
        self.assertTrue(dm.command("reapply") is None)
        # Each pending timer runs once: periodic ones (the menu overlay's check at color level bar,
        # the default for new installs) re-arm themselves and would never drain.
        ran = set()
        while True:
            names = [n for n in sorted(dm.timers) if n not in ran]
            if not names:
                break
            ran.add(names[0])
            dm.timers.pop(names[0])[1]()
        return [c for c in dm.sway.cmds if c.startswith("output ")]

    def test_reapply_uses_the_size_saved_since_the_daemon_started(self):
        self.write("OMK_SCALE=2\n")
        dm = self.daemon()
        self.write("OMK_SCALE=1.75\nOMK_MENU_TEXT=large\n")  # saved by Settings, the wizard or a tool
        self.assertEqual(self.reapply(dm), ["output HEADLESS-1 mode 2160x1620 scale 1.75"])
        self.assertEqual(dm.state()["size"], "medium")
        self.assertEqual(dm.state()["menu_text"], "large")

    def test_reapply_without_a_saved_size_is_medium(self):
        self.write("OMK_ROTATION=auto\n")
        self.assertEqual(self.reapply(self.daemon()), ["output HEADLESS-1 mode 2160x1620 scale 1.75"])

    def test_the_daemons_own_new_choice_wins_over_a_file_that_lags(self):
        # The daemon saves in the background: while its helper runs, the file can still say 2.
        D.ROOT_HELPER = ["sh", "-c", "sleep 20", "slow-helper"]
        self.write("OMK_SCALE=2\n")
        dm = self.daemon()
        self.assertTrue(dm.command("size compact") is None)
        self.assertEqual(self.reapply(dm)[-1], "output HEADLESS-1 mode 2160x1620 scale 1.5")
        helper = dm.pending["OMK_SCALE"][2]
        helper.kill()
        helper.wait()
        self.write("OMK_SCALE=1.5\n")  # the helper has written it: nothing pending any more
        self.assertEqual(self.reapply(dm)[-1], "output HEADLESS-1 mode 2160x1620 scale 1.5")
        self.write("OMK_SCALE=1.75\n")  # and a later change by someone else wins again
        self.assertEqual(self.reapply(dm)[-1], "output HEADLESS-1 mode 2160x1620 scale 1.75")

    def test_a_newer_save_by_someone_else_wins_over_the_daemons_own(self):
        # What the tablet showed: `omarkable-display size large`, then Medium written by another
        # writer a few seconds later; the reapply after a sway reload must use Medium.
        self.write("OMK_SCALE=1.75\n")
        dm = self.daemon()
        self.assertTrue(dm.command("size large") is None)
        dm.pending["OMK_SCALE"][2].wait()   # the helper is done (here it writes nothing)
        self.write("OMK_SCALE=1.75\nOMK_MENU_TEXT=large\n")
        self.assertEqual(self.reapply(dm)[-1], "output HEADLESS-1 mode 2160x1620 scale 1.75")
        self.assertEqual(dm.state()["size"], "medium")

    def helper(self, *args, wait=True):
        """omarkable-settings-root's `set` in a process of its own (its main() wants root, so the
        script is loaded and cmd_set called, with state in the test's folder)."""
        env = {"PATH": "/usr/bin:/bin", "OMK_STATE_DIR": self.d}
        code = ("import importlib.machinery as m, importlib.util as u, sys; sys.dont_write_bytecode = True; "
                "l = m.SourceFileLoader('sr', sys.argv[1]); s = u.module_from_spec(u.spec_from_loader('sr', l)); "
                "l.exec_module(s); a = sys.argv[3:]; s.cmd_set(list(zip(a[0::2], a[1::2])))")
        cmd = [sys.executable, "-c", code, os.path.join(REPO, "rootfs", "bin", "omarkable-settings-root")] + list(args)
        if wait:
            return subprocess.run(cmd, capture_output=True, text=True, env=env, timeout=30)
        return subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env)

    def test_settings_root_writes_under_a_lock(self):
        import fcntl
        import time
        self.write("OMK_MENU_TEXT=large\n")
        with open(os.path.join(self.d, ".session.conf.lock"), "a") as lk:
            fcntl.flock(lk, fcntl.LOCK_EX)
            p = self.helper("set", "OMK_SCALE", "1.75", wait=False)
            time.sleep(1.5)
            with open(self.conf) as f:
                self.assertEqual(f.read(), "OMK_MENU_TEXT=large\n")  # waits for the other writer
            self.assertIsNone(p.poll())
        self.assertEqual(p.wait(20), 0)
        with open(self.conf) as f:
            self.assertEqual(f.read(), "OMK_MENU_TEXT=large\nOMK_SCALE=1.75\n")

    def test_two_settings_saved_at_once_both_stay(self):
        self.write("OMK_SCALE=1.75\n")
        for _ in range(6):
            ps = [self.helper("set", "OMK_MENU_TEXT", "small", wait=False),
                  self.helper("set", "OMK_POWER_PROFILE", "saver", wait=False),
                  self.helper("set", "OMK_REFRESH_LEVEL", "calm", wait=False)]
            for p in ps:
                self.assertEqual(p.wait(30), 0)
            conf = D.read_conf(self.conf)
            self.assertEqual((conf["OMK_SCALE"], conf["OMK_MENU_TEXT"], conf["OMK_POWER_PROFILE"], conf["OMK_REFRESH_LEVEL"]),
                             ("1.75", "small", "saver", "calm"))
            self.write("OMK_SCALE=1.75\n")

    def test_firstrun_writes_under_the_same_lock(self):
        with open(os.path.join(REPO, "rootfs", "bin", "omarkable-firstrun-root")) as f:
            src = f.read()
        body = src.split("def merge_conf(", 1)[1].split("\ndef ", 1)[0]
        self.assertIn("conf_lock()", body)
        self.assertIn('".session.conf.lock"', src)

    def test_a_sync_restarts_the_display_daemon_it_changed(self):
        with open(os.path.join(REPO, "device", "omk-apply.sh")) as f:
            src = f.read()
        self.assertRegex(src, r"grep -q '\^share/bin/omarkable-display\$' \"\$CHANGED\"")
        self.assertIn("pkill -u $U -f 'omarkable-display daemon'", src)


class ReapChildren(unittest.TestCase):
    """smoke12 S3: `omarkable-display wake-net on` left a `[sudo] <defunct>` child of the daemon: a save's root
    helper (sudo -n omarkable-settings-root set, run in the background) was kept for the pending-save check
    and polled only at the next reload of the settings, so it stayed a zombie. The daemon reaps each
    background child once it ends: SIGCHLD wakes its loop (a wakeup fd in the select), and each turn polls
    them (poll waits on that pid only, so no exit status a subprocess.run waits for is taken)."""

    setUp = KeepTheUsersSize.setUp
    tearDown = KeepTheUsersSize.tearDown
    daemon = KeepTheUsersSize.daemon

    def ended(self, p):
        """Until p has ended, without reaping it (waitid WNOWAIT), so the daemon's reap is what counts."""
        if hasattr(os, "waitid") and hasattr(os, "WNOWAIT"):
            os.waitid(os.P_PID, p.pid, os.WEXITED | os.WNOWAIT)
        else:
            __import__("time").sleep(0.5)

    def test_a_saves_root_helper_is_reaped_once_it_ends(self):
        dm = self.daemon()
        dm.save(OMK_WAKE_NET="on")
        p = dm.pending["OMK_WAKE_NET"][2]
        self.ended(p)
        dm.reap()
        self.assertEqual(p.returncode, 0)
        with self.assertRaises(ChildProcessError):
            os.waitpid(p.pid, os.WNOHANG)

    def test_a_background_child_is_reaped_and_forgotten(self):
        dm = self.daemon()
        p = dm.track(subprocess.Popen(["true"], stdin=subprocess.DEVNULL))
        self.ended(p)
        dm.reap()
        self.assertEqual(p.returncode, 0)
        self.assertNotIn(p, dm.children)

    def test_sigchld_wakes_the_loop(self):
        import select
        import signal
        dm = self.daemon()
        fd = dm.watch_children()
        try:
            self.assertIsNotNone(fd)
            p = dm.track(subprocess.Popen(["true"], stdin=subprocess.DEVNULL))
            r, _, _ = select.select([fd], [], [], 5)
            self.assertIn(fd, r)
            dm.reap()
            self.assertIsNotNone(p.poll())
        finally:
            signal.set_wakeup_fd(-1)
            signal.signal(signal.SIGCHLD, signal.SIG_DFL)
            if fd is not None:
                os.close(fd)

    def test_the_loop_selects_on_the_wakeup_and_reaps_each_turn(self):
        import inspect
        src = inspect.getsource(D.Daemon.run)
        self.assertIn("self.watch_children()", src)
        self.assertIn("self.child_wake", src)
        self.assertIn("self.reap()", src)

    def test_the_daemons_background_starts_are_tracked(self):
        with open(D.Daemon.run.__code__.co_filename) as f:
            whole = f.read()
        src = whole[whole.index("\nclass Daemon:"):]
        m = re.search(r"\n(class |def )", src[1:])
        src = src[:m.start() + 1] if m else src
        untracked = [ln.strip() for ln in src.splitlines()
                     if "subprocess.Popen(" in ln and "self.track(" not in ln and "= subprocess.Popen(" not in ln]
        self.assertEqual(untracked, [])
        self.assertEqual(popen_assignments_unhandled(whole), [])

    def test_the_reap_guard_sees_a_popen_assigned_to_a_variable(self):
        # review rel12s (quick, medium): the line check above skips "= subprocess.Popen(" lines
        src = ("class Daemon:\n"
               "    def a(self):\n        p = subprocess.Popen(['x'])\n        return p\n"
               "    def b(self):\n        p = subprocess.Popen(['x'])\n        self.track(p)\n"
               "    def c(self):\n        p = subprocess.Popen(['x'])\n        self.lock_proc = p\n"
               "    def d(self):\n        p = subprocess.Popen(['x'])\n        p.communicate()\n"
               "    def e(self):\n        self.sensor_proc = subprocess.Popen(['x'])\n"
               "    def f(self):\n        self.other = subprocess.Popen(['x'])\n")
        self.assertEqual(popen_assignments_unhandled(src), ["a: p", "f: self.other"])

    def test_a_pipe_that_cannot_be_made_leaves_the_daemon_running(self):
        # review rel12s (deep, low): os.pipe() failing (EMFILE) raised out of watch_children
        import errno
        import signal
        dm = self.daemon()
        orig = D.os.pipe

        def full():
            raise OSError(errno.EMFILE, "Too many open files")
        D.os.pipe = full
        try:
            self.assertIsNone(dm.watch_children())
        finally:
            D.os.pipe = orig
            signal.set_wakeup_fd(-1)
            signal.signal(signal.SIGCHLD, signal.SIG_DFL)


POPEN_MANAGED = ("sensor_proc", "idle_proc", "lock_idle_proc", "lock_proc", "suspend_proc")


def popen_assignments_unhandled(source):
    """Each `NAME = subprocess.Popen(...)` in class Daemon whose child nothing reaps: NAME is neither passed to
    self.track, waited (NAME.wait / NAME.communicate), nor kept as one of the managed long-lived children
    (POPEN_MANAGED, each with its own wait); `self.X = subprocess.Popen(...)` only for X in POPEN_MANAGED.
    Returns "function: target" strings."""
    import ast

    def is_popen(v):
        return (isinstance(v, ast.Call) and isinstance(v.func, ast.Attribute) and v.func.attr == "Popen"
                and isinstance(v.func.value, ast.Name) and v.func.value.id == "subprocess")

    def pairs(node):
        for tgt in node.targets:
            if isinstance(tgt, ast.Tuple) and isinstance(node.value, ast.Tuple):
                yield from zip(tgt.elts, node.value.elts)
            else:
                yield tgt, node.value

    def managed(t):
        return (isinstance(t, ast.Attribute) and isinstance(t.value, ast.Name) and t.value.id == "self"
                and t.attr in POPEN_MANAGED)

    def handled(fn, name):
        for n in ast.walk(fn):
            if (isinstance(n, ast.Call) and isinstance(n.func, ast.Attribute) and n.func.attr == "track"
                    and any(isinstance(a, ast.Name) and a.id == name for a in n.args)):
                return True
            if (isinstance(n, ast.Attribute) and n.attr in ("wait", "communicate")
                    and isinstance(n.value, ast.Name) and n.value.id == name):
                return True
            if isinstance(n, ast.Assign) and any(managed(t) and isinstance(v, ast.Name) and v.id == name
                                                 for t, v in pairs(n)):
                return True
        return False

    tree = ast.parse(source)
    cls = next(n for n in tree.body if isinstance(n, ast.ClassDef) and n.name == "Daemon")
    bad = []
    for fn in [n for n in ast.walk(cls) if isinstance(n, ast.FunctionDef)]:
        for n in ast.walk(fn):
            if not isinstance(n, ast.Assign):
                continue
            for t, v in pairs(n):
                if not is_popen(v) or managed(t):
                    continue
                if isinstance(t, ast.Name) and handled(fn, t.id):
                    continue
                bad.append("%s: %s" % (fn.name, ast.unparse(t) if hasattr(ast, "unparse") else
                                       getattr(t, "id", "self." + getattr(t, "attr", "?"))))
    return bad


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


class TouchBar(unittest.TestCase):
    """A finger or pen drag on the bar never moves or removes a widget, and a tap on the menu button
    opens the menu. Upstream's drag-to-edit areas took every finger tap that moved 1 mm as a drag
    (the menu button only flashed) and a swipe down from a widget removed it from shell.json."""
    BAR = os.path.join(REPO, "rootfs", "config", "omarchy", "bar")

    def shell_json(self):
        import json
        with open(os.path.join(REPO, "rootfs", "config", "omarchy", "shell.json")) as f:
            return json.load(f)

    def ids(self):
        lay = self.shell_json()["bar"]["layout"]
        return {k: [e["id"] for e in v] for k, v in lay.items()}

    def test_touch_module_in_the_layout_and_disables_edit_areas(self):
        ids = self.ids()
        self.assertIn("omarkable-touch", ids["centerBegin"])
        with open(os.path.join(self.BAR, "TouchBar.qml")) as f:
            qml = f.read()
        self.assertIn('("dragThreshold" in o) && ("suppressClick" in o)', qml)
        self.assertIn("item.enabled = false", qml)

    def test_upstream_bar_still_has_those_areas(self):
        bar = upstream_file(os.path.join("shell", "plugins", "bar", "Bar.qml"))
        if not bar:
            self.skipTest("upstream submodule not checked out")
        with open(bar) as f:
            src = f.read()
        mp = src.split("id: modulePointer", 1)[1][:3000]
        for name in ("dragThreshold", "suppressClick", "canReorder"):
            self.assertIn("property", mp.split(name, 1)[0][-40:], name)  # declared in modulePointer
        cg = src.split("component CenterGestureArea: MouseArea", 1)[1][:800]
        self.assertIn("property bool suppressClick", cg)
        self.assertIn("readonly property real dragThreshold", cg)

    def test_menu_button_is_omarkables_and_clicks_on_release(self):
        ids = self.ids()
        self.assertEqual(ids["left"][0], "omarkable-menu")
        self.assertNotIn("omarchy.menu", sum(ids.values(), []))
        with open(os.path.join(self.BAR, "OmarkableMenu.qml")) as f:
            qml = f.read()
        self.assertIn('"omarkable-brand", "file", "mark_bar_2x"', qml)
        self.assertIn('toggle("omarchy.menu", payload)', qml)
        self.assertIn("onClicked:", qml)
        self.assertNotIn("onPressed", qml)
        self.assertIn("xdg-terminal-exec", qml)

    def run_profile(self, shell_json, *args):
        import json
        import shutil
        import tempfile
        d = tempfile.mkdtemp(prefix="omk-prof-")
        try:
            c = os.path.join(d, "home", ".config", "omarchy")
            os.makedirs(c)
            with open(os.path.join(c, "shell.json"), "w") as f:
                json.dump(shell_json, f)
            env = {"HOME": os.path.join(d, "home"), "PATH": "/usr/bin:/bin", "TMPDIR": d,
                   "OMK_STATE_CONF": os.path.join(d, "none"),
                   "OMK_SHELL_PROFILE_SRC": os.path.join(REPO, "rootfs", "config", "omarchy"),
                   "OMARCHY_PATH": os.path.join(d, "op"), "OMK_SKEL": os.path.join(d, "skel"),
                   "OMK_BAR_SERVICES": BarPanels.ALL}  # full mode with every panel's service
            p = subprocess.run(["bash", os.path.join(REPO, "rootfs", "bin", "omarkable-shell-profile"), "--quiet", *args],
                               capture_output=True, text=True, env=env, timeout=60)
            self.assertEqual(p.returncode, 0, p.stderr)
            with open(os.path.join(c, "shell.json")) as f:
                got = json.load(f)
            backups = [n for n in os.listdir(c) if n.startswith("shell.json.omk-reset-")]
            return got, backups
        finally:
            shutil.rmtree(d, ignore_errors=True)

    def test_emptied_bar_comes_back_at_session_start(self):
        emptied = self.shell_json()
        for k in ("left", "center", "centerEnd"):
            emptied["bar"]["layout"][k] = []
        got, backups = self.run_profile(emptied)
        self.assertEqual(got, self.shell_json())
        self.assertEqual(len(backups), 1)

    def test_an_edited_bar_stays_unless_reset(self):
        edited = self.shell_json()
        edited["bar"]["layout"]["center"] = []  # left still has widgets: the user's own layout
        got, backups = self.run_profile(edited)
        self.assertEqual(got, edited)
        self.assertEqual(backups, [])
        got, backups = self.run_profile(edited, "--reset-bar")
        self.assertEqual(got, self.shell_json())
        self.assertEqual(len(backups), 1)

    def test_settings_has_reset_bar(self):
        with open(os.path.join(REPO, "rootfs", "lib", "omarkable_grid.py")) as f:
            src = f.read()
        self.assertIn('self.button("Reset bar", lambda *_: self.reset_bar(), "seg")', src)
        self.assertIn('["omarkable-shell-profile", "--quiet", "--reset-bar"]', src)

    def test_battery_panels_profile_row_marks_the_current_profile(self):
        # Upstream's battery panel marks the active power profile with Button.active, a fill only; the
        # e-ink themes have no fills, so the row showed no current profile (tablet, 2026-12-25).
        # TouchBar binds `selected` (the themes' border) to `active` on that panel's buttons.
        with open(os.path.join(self.BAR, "TouchBar.qml")) as f:
            qml = f.read()
        self.assertIn('item.moduleName === "omarchy.power"', qml)
        self.assertIn("b.selected = Qt.binding(function() { return b.active })", qml)
        self.assertIn('("loadedContent" in d) && d.loadedContent', qml)
        self.assertIn('("active" in o) && ("selected" in o) && ("bordered" in o) && ("iconText" in o)', qml)
        self.assertIn("root.bar.activePopout", qml)   # looked for while a panel is open, not only every 3 s

    def test_no_bare_for_loop_as_a_handler(self):
        # `onTriggered: for (...) ...` is not QML (the simulator's shell log: Unexpected token `for'), and
        # the whole module then fails to load: TouchBar's edit areas would stay on
        cfg = os.path.join(REPO, "rootfs", "config", "omarchy")
        for d, _dirs, files in os.walk(cfg):
            for f in files:
                if f.endswith(".qml"):
                    with open(os.path.join(d, f)) as fh:
                        self.assertNotRegex(fh.read(), r"\bon[A-Z]\w*:\s*for\s*\(", f)

    def test_upstream_battery_panel_still_marks_profiles_with_active_only(self):
        panel = upstream_file(os.path.join("shell", "plugins", "panels", "power", "Panel.qml"))
        button = upstream_file(os.path.join("shell", "Ui", "Button.qml"))
        if not panel or not button:
            self.skipTest("upstream submodule not checked out")
        with open(panel) as f:
            src = f.read()
        row = src.split("id: profileRow", 1)[1].split("component InfoPair", 1)[0]
        self.assertIn("active: root.activeProfile === modelData", row)
        self.assertNotIn("selected:", row)
        self.assertEqual(len(re.findall(r"(?m)^\s*active:", src)), 1)   # the profile row is the panel's only use of it
        self.assertIn("KeyboardPanel {", src)
        with open(button) as f:
            b = f.read()
        for p in ("property bool selected: false", "property bool active: false", "property bool bordered",
                  "property string iconText"):
            self.assertIn(p, b)
        self.assertIn(": active               ? Style.selectedFillFor", b)   # active: the fill only
        ku = upstream_file(os.path.join("shell", "Ui", "KeyboardPanel.qml"))
        with open(ku) as f:
            self.assertIn("readonly property Item loadedContent", f.read())

    # Gray labels: upstream's InfoLabel (the battery panel's "Battery size", "Charge limit", "Screen
    # on"; the network panel's "Ping", "IP address") is a Text at opacity 0.6, a dither of dots on the
    # e-ink panel that the operator could hardly read (2026-12-26: "a bit darker, or since this is
    # eink maybe same as others"). TouchBar gives those labels full ink, upstream's files untouched.
    def qml_functions(self, names):
        with open(os.path.join(self.BAR, "TouchBar.qml")) as f:
            qml = f.read()
        out = []
        for name in names:
            m = re.search(r"(?m)^  function %s\(" % name, qml)
            self.assertIsNotNone(m, "TouchBar.qml has no function %s" % name)
            i = qml.index("{", m.start())
            depth = 0
            for j in range(i, len(qml)):
                depth += {"{": 1, "}": -1}.get(qml[j], 0)
                if depth == 0:
                    break
            out.append(qml[m.start():j + 1])
        return "\n".join(out)

    def test_upstream_panels_dimmed_labels_get_full_ink(self):
        import json
        import shutil
        node = shutil.which("node")
        if not node:
            self.skipTest("node not installed")
        harness = """
var root = {};
%s
function text(t, op) { return {text: t, textFormat: 0, elide: 0, wrapMode: 0, font: {}, opacity: op, children: []}; }
var label = text("Battery size", 0.6), value = text("21.6 Wh", 1), off = text("off", 0.45);
var line = {color: "#000", opacity: 0.6, children: []};                // a Rectangle, not a label
var deep = text("Screen on", 0.6);
var nest = deep;
for (var k = 0; k < 20; k++) nest = {children: [nest]};
var content = {children: [{children: [label, value]}, off, line, nest]};
var panel = {data: [{}, {loadedContent: null}, {loadedContent: content}]};
inkPanel(panel);
inkPanel(null);
inkPanel({data: null});
process.stdout.write(JSON.stringify([label.opacity, value.opacity, off.opacity, line.opacity, deep.opacity]));
""" % self.qml_functions(["isDimLabel", "inkLabels", "inkPanel"])
        p = subprocess.run([node, "-e", harness], capture_output=True, text=True, timeout=60)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(json.loads(p.stdout), [1, 1, 0.45, 0.6, 1])
        with open(os.path.join(self.BAR, "TouchBar.qml")) as f:
            qml = f.read()
        # the battery and the network panel are found by the walk and looked at again while one is open
        self.assertIn('var INK_PANELS = ["omarchy.power", "omarchy.network"]', qml)
        self.assertIn("root.inkPanels.length > 0", qml)
        self.assertIn("root.inkPanel(root.inkPanels[i])", qml)

    def test_upstream_dimmed_labels_are_still_opacity_texts(self):
        # The walk above finds upstream's labels by a Text at exactly 0.6; the panels omarkable uses that
        # dim labels are the battery and the network panel (calendar, weather and Bluetooth dim only
        # hairlines and switched-off states).
        for panel in ("power", "network"):
            path = upstream_file(os.path.join("shell", "plugins", "panels", panel, "Panel.qml"))
            if not path:
                self.skipTest("upstream submodule not checked out")
            with open(path) as f:
                src = f.read()
            self.assertIn("component InfoLabel: Text {\n    textFormat: Text.PlainText\n    color: root.bar.foreground\n"
                          "    opacity: 0.6\n", src, panel)
        for panel in ("clock", "weather", "bluetooth"):
            path = upstream_file(os.path.join("shell", "plugins", "panels", panel, "Panel.qml"))
            with open(path) as f:
                src = f.read()
            self.assertNotIn("component InfoLabel", src, panel)
            for m in re.finditer(r"(?m)^\s*opacity:\s*0\.\d+\s*$", src):
                block = src[:m.start()].rsplit("{", 1)[0].rsplit("\n", 1)[-1]
                self.assertIn("Rectangle", block, "%s: %s" % (panel, m.group(0).strip()))

    def test_omarkables_plugins_draw_secondary_text_in_full_ink(self):
        plugins = os.path.join(REPO, "rootfs", "config", "omarchy", "plugins")
        for d in sorted(os.listdir(plugins)):
            with open(os.path.join(plugins, d, "Panel.qml")) as f:
                src = f.read()
            # no fixed gray (a constant opacity under 1) on any item; a dimmed glyph for an off state stays
            self.assertEqual(re.findall(r"(?m)^\s*opacity:\s*0?\.\d+\s*$", src), [], d)
            self.assertNotRegex(src, r"opacity:[^\n]*\?\s*1(\.0)?\s*:\s*0\.6\b", d)



class GridScrolling(unittest.TestCase):
    """Settings and every scrolled page of the grid scroll with a finger and the pen (GTK 3 pans
    only with kinetic scrolling, which is off, and never for a pen: the Graphics acceleration row
    was out of reach). The scroll controls are one narrow column directly under the page's close
    button: Up, the scroll bar, Down ("You are taking 1/5 of the screen with buttons and scroll
    bar", the operator, 2026-12-25); a swipe anywhere on the page scrolls it."""
    PPMM = 229 / 25.4

    def setUp(self):
        with open(os.path.join(REPO, "rootfs", "lib", "omarkable_grid.py")) as f:
            self.src = f.read()
        self.body = self.src.split("    def scrolled(self, sw):", 1)[1].split("\n    def ", 1)[0]

    def grid_function(self, name):
        import ast
        tree = ast.parse(self.src)
        consts = [n for n in tree.body if isinstance(n, ast.Assign) and all(
            isinstance(t, ast.Name) and t.id.isupper() for t in n.targets) and isinstance(n.value, (ast.Constant, ast.BinOp))]
        fn = next(n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name == name)
        ns = {}
        exec(compile(ast.Module(body=consts + [fn], type_ignores=[]), "omarkable-grid", "exec"), ns)
        return ns[name], ns

    def test_every_scrolled_page_gets_the_scroller(self):
        # The app grid and Settings (the Wi-Fi networks are in Settings' Network tab, not a page of
        # their own any more).
        self.assertEqual(self.src.count("Gtk.ScrolledWindow()"), 2)
        self.assertEqual(self.src.count("self.page.pack_start(self.scrolled(sw), True, True, 0)"), 2)

    def test_drag_gesture_for_touch_and_pen(self):
        self.assertIn("Gtk.GestureDrag.new(sw)", self.body)
        self.assertIn("set_touch_only(False)", self.body)          # the pen and a mouse too
        self.assertIn("Gtk.PropagationPhase.CAPTURE", self.body)
        self.assertIn("Gtk.EventSequenceState.CLAIMED", self.body)  # a drag never clicks the button under it
        self.assertIn("self.DRAG_STEP", self.body)                  # whole steps, no glide
        self.assertNotIn("set_kinetic_scrolling(True)", self.src)

    def test_column_is_narrow_and_under_the_close_button(self):
        col, ns = self.grid_function("scroll_column")
        x_center = ns["HEAD_EDGE"] + ns["HEAD_BTN"] / 2  # from the screen edge, logical px
        for scale in (1.5, 1.75, 2):
            w, margin = col(scale)
            self.assertTrue(6.0 <= w * scale / self.PPMM <= 7.0, (scale, w))           # 6 to 7 mm on the panel
            self.assertLessEqual(abs(margin + w / 2 - x_center), 1, (scale, w, margin))  # centered under the X
            # all of it (outer margin, column, gap to the page) under 15 mm, about a sixteenth of the width
            self.assertLess((margin + w + ns["COL_GAP"]) * scale / self.PPMM, 15, scale)
        self.assertEqual(col("bogus"), col(1.75))

    def test_column_layout(self):
        self.assertIn("Gtk.Scrollbar(orientation=Gtk.Orientation.VERTICAL, adjustment=adj)", self.body)
        self.assertIn("Gtk.PolicyType.EXTERNAL", self.body)        # no second scrollbar inside the page
        self.assertIn("Gtk.Orientation.HORIZONTAL", self.body)     # the column beside the page, not over it
        self.assertNotIn("Gtk.Overlay", self.body)
        self.assertNotIn("set_margin_end(max(", self.body)          # the page's 96 px side margin is gone
        up = self.body.index('GL["up"]')
        bar = self.body.index("col.pack_start(bar")
        down = self.body.index('GL["down"]')
        self.assertLess(up, down)
        self.assertLess(self.body.index("col.pack_start(up"), bar)
        self.assertLess(bar, self.body.index("col.pack_start(down"))
        self.assertNotIn(".pagebtn", self.src)
        self.assertNotRegex(self.src, r"min-width: 64px; min-height: 120px")
        self.assertIn('"left"', self.body)                          # under the X on the left for left hands

    def test_settings_rows_wrap_on_a_narrow_screen(self):
        # Portrait at Medium is 925 logical px wide: the Tools row alone needs 907 in one line.
        row = self.src.split("    def row(self, box, title, widgets, note=None", 1)[1].split("\n    def ", 1)[0]
        self.assertIn("room = self.page_width()", row)
        self.assertIn("used + nat > room", row)  # a new line once the next button does not fit
        self.assertIn("self.flow.set_min_children_per_line(3)", self.src)

    def test_page_keys(self):
        self.assertIn("Gdk.KEY_Page_Up, Gdk.KEY_Page_Down", self.src)
        self.assertIn("set_focus_vadjustment(adj)", self.src)

    def test_grid_tells_the_gestures_it_is_up(self):
        self.assertIn('GRID_SHOWN = os.path.join(RUN, "omarkable-grid.shown")', self.src)
        self.assertIn("def shown(self, up):", self.src)


class BarClock(unittest.TestCase):
    """The bar's clock keeps the workspace numbers' size (24 logical px, 3.9 mm capitals at Large)
    whatever Menu text says: upstream's clock label follows [font] base-size, and the base went down
    to 13 for the menus, which left the clock 2.2 mm tall."""
    BAR = os.path.join(REPO, "rootfs", "config", "omarchy", "bar")

    def test_touch_module_sizes_the_clock(self):
        with open(os.path.join(self.BAR, "TouchBar.qml")) as f:
            qml = f.read()
        self.assertIn('item.moduleName === "omarchy.clock"', qml)
        self.assertIn('("labelWidth" in o) && ("fontSize" in o) && ("pressFeedbackButtons" in o)', qml)
        self.assertRegex(qml, r"settings\.clockFontSize : 24\b")

    # The clock's room: TouchBar's fit() run in node on upstream's geometry, in logical px as measured
    # in screenshots of the tablet and the simulator at Medium (2026-12-25): the bar's 8 px margins,
    # the left section (menu, Apps, keyboard, workspaces 1 to 5) ending at 360, the tablet's status
    # items 587 wide from the bar's right margin, the simulator's 271, the clock's box 93, the
    # weather's icon slot 54. Upstream centers the clock and weather whatever is beside them: on the
    # panel (landscape, Medium) the LocalSend glyph sat between the clock and the weather glyph.
    FIT_HARNESS = r"""
const src = require("fs").readFileSync(0, "utf8");
const input = JSON.parse(src);
const Qt = { createQmlObject: () => ({ x: 0 }), binding: (f) => ({ binding: f }) };
%(functions)s
function make(root, g) {
  const W = g.width;
  const list = (region, x, w) => ({ region, keys: ["k"], listRows: [1], x, width: w, visible: true,
    mapToItem: function (b, px, py) { return { x: this.x + px, y: py } } });
  const base = { width: W };
  const left = list("left", 8, g.leftEnd - 8);
  const right = g.right > 0 ? list("right", W - 8 - g.right, g.right) : null;
  const begin = list("centerBegin", 0, 0);
  const end = list("centerEnd", 0, g.weather);
  const box = { crossSize: 44, extent: g.clock, width: g.clock, x: Math.round((W - g.clock) / 2), visible: true };
  const s = { besideRight: false, active: true, pool: {}, parent: base, width: W, children: [begin, end, box], transform: [] };
  root.sections = s; root.leftList = left; root.rightList = right;
  return { s, left, right, end, box };
}
const out = [];
for (const run of input) {
  const root = JSON.parse(JSON.stringify(%(state)s));
  globalThis.root = root;
  let items = null, shown = { end: true, box: true };
  for (const g of run) {
    items = make(root, g);
    // a list hidden by fit() keeps no slots (width 0) until fit() shows it again
    if (!shown.end) { items.end.visible = false; items.end.width = 0 }
    if (!shown.box) { items.box.visible = false; items.box.width = 0; items.box.x = Math.round(g.width / 2) }
    for (let n = 0; n < 3; n++) fit();      // the walk repeats it: the same answer every time
    const ev = (v) => (v && v.binding) ? v.binding() : v;
    shown = { end: !!ev(items.end.visible), box: !!ev(items.box.visible) };
  }
  const dx = root.shift ? root.shift.x : 0;
  const g = run[run.length - 1], W = g.width;
  const left0 = Math.round((W - g.clock) / 2);
  out.push({ dx, shifted: !!root.shift, weather: shown.end, clock: shown.box,
    clockLeft: left0 + dx, clockRight: left0 + dx + g.clock,
    groupRight: left0 + dx + g.clock + (shown.end ? g.weather : 0),
    leftEnd: g.leftEnd, rightX: g.right > 0 ? W - 8 - g.right : W });
}
process.stdout.write(JSON.stringify(out));
"""

    def run_fit(self, runs, harness=None):
        import json
        import shutil
        node = shutil.which("node")
        if not node:
            self.skipTest("node not installed")
        with open(os.path.join(self.BAR, "TouchBar.qml")) as f:
            qml = f.read()
        funcs = []
        for name in ("regionOf", "isSections", "weatherSlot", "fit"):
            m = re.search(r"(?m)^  function %s\(" % name, qml)
            if m is None:
                self.fail("TouchBar.qml has no function %s" % name)
            start = m.start()
            i = j = qml.index("{", start)
            depth = 0
            for j in range(i, len(qml)):
                depth += {"{": 1, "}": -1}.get(qml[j], 0)
                if depth == 0:
                    break
            funcs.append(qml[start:j + 1])
        state = {}
        for kind, name, val in re.findall(r"(?m)^  property (var|real|bool|int) (\w+): (null|false|true|-?\d+)\s", qml):
            state[name] = json.loads(val)
        harness = (harness or self.FIT_HARNESS) % {"functions": "\n".join(funcs), "state": json.dumps(state)}
        p = subprocess.run([node, "-e", harness], input=json.dumps(runs), capture_output=True, text=True, timeout=60)
        self.assertEqual(p.returncode, 0, p.stderr)
        return json.loads(p.stdout)

    TABLET = {"leftEnd": 360, "right": 587, "clock": 93, "weather": 54}
    SIM = {"leftEnd": 360, "right": 271, "clock": 93, "weather": 54}

    def geom(self, kind, width, **kw):
        g = dict(self.TABLET if kind == "tablet" else self.SIM, width=width)
        g.update(kw)
        return g

    def test_clock_group_keeps_clear_of_the_status_items(self):
        land, portrait, large_land, large_portrait = 1234, 925, 1080, 810
        r = self.run_fit([
            [self.geom("tablet", land)],                 # 0 landscape, Medium, the tablet's items
            [self.geom("sim", land)],                    # 1 room to spare: upstream's place, untouched
            [self.geom("tablet", land, right=587 + 150)],  # 2 wider status items (storage warning, Bluetooth on)
            [self.geom("tablet", portrait)],             # 3 portrait: no room for the clock either
            [self.geom("tablet", portrait), self.geom("tablet", land)],     # 4 and back
            [self.geom("tablet", land), self.geom("tablet", land, right=587 - 54)],  # 5 LocalSend gone
            [self.geom("sim", large_portrait)],          # 6 portrait, Large: the workspaces reach past the middle
            [self.geom("sim", land, leftEnd=600)],       # 7 the same, wider
            [self.geom("tablet", large_land)],           # 8 landscape, Large: no room for the weather
            [self.geom("tablet", large_portrait)],       # 9 portrait, Large
        ])
        for i, c in enumerate(r):
            if c["clock"]:   # nothing drawn over a neighbor
                self.assertGreaterEqual(c["clockLeft"], c["leftEnd"], (i, c))
                self.assertLessEqual(c["groupRight"], c["rightX"], (i, c))
        t = r[0]   # moved left until the weather's slot ends where the status items' first slot begins:
        self.assertTrue(t["clock"] and t["weather"], t)    # the glyphs then have the bar's icon spacing
        self.assertEqual(t["groupRight"], t["rightX"], t)
        self.assertLess(t["dx"], 0, t)
        self.assertEqual((r[1]["dx"], r[1]["shifted"], r[1]["weather"]), (0, False, True), r[1])
        p = r[2]   # the weather out, the clock against the status items as the group was in 0
        self.assertTrue(p["clock"], p)
        self.assertFalse(p["weather"], p)
        self.assertEqual(p["clockRight"], p["rightX"], p)
        self.assertEqual((r[3]["clock"], r[3]["weather"]), (False, False), r[3])
        self.assertEqual(r[4]["groupRight"], r[4]["rightX"], r[4])   # both back, in the same place as 0
        self.assertTrue(r[4]["clock"] and r[4]["weather"], r[4])
        self.assertEqual(r[4]["dx"], t["dx"], r[4])
        self.assertTrue(r[5]["clock"] and r[5]["weather"], r[5])
        self.assertEqual(r[5]["groupRight"], r[5]["rightX"], r[5])
        self.assertGreater(r[5]["dx"], t["dx"], r[5])
        for c in (r[6], r[7]):   # the group centered in the room between the sections
            self.assertTrue(c["clock"] and c["weather"] and c["dx"] > 0, c)
            self.assertLessEqual(abs((c["clockLeft"] - c["leftEnd"]) - (c["rightX"] - c["groupRight"])), 1, c)
        p8 = r[8]   # Large landscape on the tablet: room for the clock only
        self.assertTrue(p8["clock"] and not p8["weather"] and p8["clockRight"] == p8["rightX"], p8)
        self.assertEqual((r[9]["clock"], r[9]["weather"]), (False, False), r[9])

    # The workspaces' room: fit() again in node, now with a stand-in for the SwayWorkspaces module (its
    # compact switch and implicitWidth: the numbers it shows, 38 px each at fontSize 24). One run is a
    # sequence of bar layouts in a row, the left section's width following the module's.
    WS_HARNESS = r"""
const src = require("fs").readFileSync(0, "utf8");
const input = JSON.parse(src);
const Qt = { createQmlObject: () => ({ x: 0 }), binding: (f) => ({ binding: f }), callLater: () => {} };
%(functions)s
const out = [];
for (const run of input) {
  const root = JSON.parse(JSON.stringify(%(state)s));
  globalThis.root = root;
  const ws = { compact: false, hideEmpty: "auto", count: 5, implicitWidth: 0 };
  root.workspaces = ws;
  const steps = [];
  for (const g of run) {
    for (let n = 0; n < 4; n++) {      // the walk repeats it; each change asks for another fit()
      const shown = ws.compact ? g.used : 5;
      ws.implicitWidth = shown * 38;
      const leftEnd = g.leftBase + ws.implicitWidth;
      const W = g.width;
      const list = (region, x, w) => ({ region, keys: ["k"], listRows: [1], x, width: w, visible: true,
        mapToItem: function (b, px, py) { return { x: this.x + px, y: py } } });
      const base = { width: W };
      root.leftList = list("left", 8, leftEnd - 8);
      root.rightList = list("right", W - 8 - g.right, g.right);
      const begin = list("centerBegin", 0, 0), end = list("centerEnd", 0, 54);
      const box = { crossSize: 44, extent: 93, width: 93, x: Math.round((W - 93) / 2), visible: !root.clockOut };
      if (root.clockOut) box.width = 0;
      root.sections = { besideRight: false, active: true, pool: {}, parent: base, width: W, children: [begin, end, box], transform: [] };
      fit();
    }
    const leftEnd = g.leftBase + (ws.compact ? g.used : 5) * 38;
    steps.push({ compact: ws.compact, leftEnd, rightX: g.width - 8 - g.right, clock: !root.clockOut });
  }
  out.push(steps);
}
process.stdout.write(JSON.stringify(out));
"""

    def test_workspaces_leave_empty_numbers_out_where_the_sections_meet(self):
        # the tablet's left section: menu, Apps and keyboard end at 170, then 5 numbers of 38 (360)
        land, portrait = 1234, 925
        t = lambda w, used=1, right=587: {"width": w, "leftBase": 170, "right": right, "used": used}
        r = self.run_fit([
            [t(land)],                       # 0 landscape, Medium: every number, as before
            [t(portrait)],                   # 1 portrait, Medium: 360 > 925 - 8 - 587 = 330, the empty ones out
            [t(portrait), t(land)],          # 2 and back to landscape: every number again
            [t(portrait, used=3)],           # 3 three workspaces in use: 284 still fits beside 330
            [t(portrait, used=4)],           # 4 four in use: 322 fits (the empty 5 was the one that touched)
            [t(land, right=587 + 400)],      # 5 landscape with very wide status items: out there too
        ], harness=self.WS_HARNESS)
        self.assertEqual(r[0][-1]["compact"], False, r[0])
        p = r[1][-1]
        self.assertTrue(p["compact"], p)
        self.assertLessEqual(p["leftEnd"], p["rightX"], p)   # nothing drawn over the status items
        self.assertTrue(p["clock"], p)                       # and the freed room brings the clock back
        self.assertEqual([x["compact"] for x in r[2]], [True, False], r[2])
        for c in (r[3][-1], r[4][-1], r[5][-1]):
            self.assertTrue(c["compact"], c)
            self.assertLessEqual(c["leftEnd"], c["rightX"], c)

    def test_empty_numbers_step_out_before_the_clock(self):
        # the tablet's right section as measured on 2026-12-26 at Medium (Bluetooth shown, the pen in
        # the battery panel): 539 logical px; 593 with one more icon. In portrait (925) the full row
        # (360) leaves 18 px beside it, too little for the clock (93): the empty numbers step out
        # and the clock stays, also with one more icon while one workspace is in use.
        land, portrait = 1234, 925
        t = lambda w, used=1, right=539: {"width": w, "leftBase": 170, "right": right, "used": used}
        r = self.run_fit([
            [t(portrait)],                   # 0 portrait, Medium: compact, the clock in
            [t(portrait, right=593)],        # 1 one more icon: still in with one workspace in use
            [t(portrait, used=3)],           # 2 three in use: 284 + 93 = 377 beside 378
            [t(portrait), t(land)],          # 3 back to landscape: every number again, the clock in
            [t(land, right=593)],            # 4 landscape with one more icon: every number
        ], harness=self.WS_HARNESS)
        for c in (r[0][-1], r[1][-1], r[2][-1]):
            self.assertTrue(c["compact"], c)
            self.assertTrue(c["clock"], c)
            self.assertLessEqual(c["leftEnd"], c["rightX"], c)
        self.assertEqual([(x["compact"], x["clock"]) for x in r[3]], [(True, True), (False, True)], r[3])
        self.assertEqual((r[4][-1]["compact"], r[4][-1]["clock"]), (False, True), r[4])

    def test_weather_left_of_the_clock(self):
        # shell.json puts the weather in centerBegin since 2026-12-26 (the operator: the right section
        # has the icons, the left the room): fit() hides its slot (upstream's ModuleSlot in a
        # GridLayout) rather than the whole list, and keeps the clock centered while it fits. The
        # tablet at Medium as measured: the right section 539 px (593 with one more icon).
        harness = self.FIT_HARNESS.replace(
            'const begin = list("centerBegin", 0, 0);\n  const end = list("centerEnd", 0, g.weather);',
            'const wslot = { widgetKey: "omarchy.weather", moduleName: "omarchy.weather", width: g.weather, visible: true };\n'
            '  const begin = list("centerBegin", 0, g.weather); begin.children = [wslot]; wslot.parent = begin;\n'
            '  const end = list("centerEnd", 0, 0); end.visible = false; end.listRows = []; end.wslot = wslot;')
        harness = harness.replace(
            "if (!shown.end) { items.end.visible = false; items.end.width = 0 }",
            "if (!shown.end) { items.end.wslot.visible = false; items.end.wslot.width = 0; items.s.children[0].width = 0 }")
        harness = harness.replace("shown = { end: !!ev(items.end.visible),", "shown = { end: !!items.end.wslot.visible,")
        self.assertEqual(harness.count("wslot"), 8, "the harness changed: update this test")
        t = lambda w, left=360, right=539: {"width": w, "leftEnd": left, "right": right, "clock": 93, "weather": 54}
        r = self.run_fit([
            [t(1234)],                    # 0 landscape, Medium
            [t(1234, right=593)],         # 1 one more icon
            [t(925)],                     # 2 portrait, Medium, every workspace number
            [t(925, left=208)],           # 3 portrait, the empty numbers out (fit() asks for it)
            [t(925), t(1234)],            # 4 back to landscape: both back
        ], harness=harness)
        land = r[0]
        self.assertEqual(land["dx"], 0, land)                    # the clock exactly centered
        self.assertTrue(land["weather"] and land["clock"], land)
        self.assertGreaterEqual(land["clockLeft"] - 54, land["leftEnd"], land)
        one = r[1]
        self.assertTrue(one["weather"] and one["clock"], one)
        self.assertLessEqual(one["clockRight"], one["rightX"], one)
        self.assertGreaterEqual(one["clockLeft"] - 54, one["leftEnd"], one)
        self.assertFalse(r[2]["clock"] or r[2]["weather"], r[2])
        p3 = r[3]
        self.assertTrue(p3["clock"] and p3["weather"], p3)
        self.assertLessEqual(p3["clockRight"], p3["rightX"], p3)
        self.assertGreaterEqual(p3["clockLeft"] - 54, p3["leftEnd"], p3)
        self.assertTrue(r[4]["clock"] and r[4]["weather"] and r[4]["dx"] == 0, r[4])

    def test_workspaces_module_hides_only_empty_numbers(self):
        with open(os.path.join(self.BAR, "SwayWorkspaces.qml")) as f:
            qml = f.read()
        self.assertIn("property bool compact: false", qml)
        self.assertIn('settings.hideEmpty ? String(settings.hideEmpty) : "auto"', qml)
        self.assertIn('hideEmpty === "always" || (hideEmpty === "auto" && compact)', qml)
        self.assertIn("visible: !root.emptyOut || cell.ws !== null", qml)   # a workspace in use stays
        with open(os.path.join(self.BAR, "TouchBar.qml")) as f:
            tb = f.read()
        self.assertIn('("compact" in o) && ("hideEmpty" in o) && ("count" in o)', tb)
        self.assertIn("if (isWorkspaces(item) && root.workspaces !== item) root.workspaces = item", tb)

    def test_weather_takes_the_icon_slot(self):
        # upstream's weather button has the status slot (42 at omarkable's tokens), the other icons
        # 54: the clock's gap to the weather glyph and the weather's to the next glyph differed
        with open(os.path.join(self.BAR, "TouchBar.qml")) as f:
            qml = f.read()
        self.assertIn('item.moduleName === "omarchy.weather") slotTo(item, Style.bar.iconSlot)', qml)
        self.assertIn("import qs.Commons", qml)
        self.assertIn('("slotSize" in item) && ("labelText" in item)', qml)

    def test_upstream_center_sections_still_found_by_their_properties(self):
        bar = upstream_file("shell/plugins/bar/Bar.qml")
        weather = upstream_file("shell/plugins/panels/weather/BarWidget.qml")
        icon = upstream_file("shell/Ui/BarIconButton.qml")
        if not bar or not weather or not icon:
            self.skipTest("upstream submodule not checked out")
        with open(bar) as f:
            src = f.read()
        cs = src.split("component CenterSections: Item {", 1)[1].split("\n  component ", 1)[0]
        for p in ("property bool active", "property bool besideRight", "property var pool"):
            self.assertIn(p, cs)
        self.assertNotIn("property string region", cs)
        self.assertIn("x: root.vertical ? 0 : (sections.besideRight ? beginList.width : Math.round((sections.width - width) / 2))", cs)
        self.assertIn("anchors.fill: parent", src.split("component CenterModules: Item {", 1)[1].split("\n  component ", 1)[0])
        box = src.split("component CenterBox: Item {", 1)[1].split("\n  component ", 1)[0]
        self.assertIn("property real crossSize", box)
        self.assertIn("readonly property real extent", box)
        self.assertNotRegex(box, r"(?m)^    visible:")       # fit() may hide it and show it again
        ml = src.split("component ModuleList: GridLayout {", 1)[1].split("\n  component ", 1)[0]
        for p in ("property var keys", "property string region", "readonly property var listRows",
                  "visible: listRows.length > 0"):
            self.assertIn(p, ml)
        with open(weather) as f:
            self.assertIn("slotSize: Style.bar.statusSlot", f.read())
        with open(icon) as f:
            b = f.read()
        self.assertIn("property real slotSize: Style.bar.iconSlot", b)
        self.assertIn('property string labelText: ""', b)

    def test_upstream_clock_is_a_widget_button_on_the_font_base(self):
        clock = upstream_file("shell/plugins/panels/clock/BarWidget.qml")
        button = upstream_file("shell/Ui/WidgetButton.qml")
        if not clock or not button:
            self.skipTest("upstream submodule not checked out")
        with open(clock) as f:
            c = f.read()
        with open(button) as f:
            b = f.read()
        self.assertIn('moduleName: "omarchy.clock"', c)
        self.assertIn("WidgetButton {", c)
        self.assertNotIn("fontSize:", c.split("WidgetButton {", 1)[1].split("Column {", 1)[0])  # nothing else sets it
        self.assertIn("property real fontSize: Style.font.body", b)
        for name in ("labelWidth", "pressFeedbackButtons"):
            self.assertIn(name, b)


class MacStyleWording(unittest.TestCase):
    """The Type Folio has no Cmd key: in Mac style Left Alt acts as Cmd (Super). The operator
    (2026-12-27): "When shortcuts are set to Mac, description should say Left alt = Cmd key". Every
    place that describes Mac style says it that way: the first-run screens and their tour, Settings >
    General's Shortcuts row, `omarkable-keyboard describe` and the Super+K sheet's header line."""
    SAY = "Left Alt = Cmd key"

    def src(self, name):
        path = os.path.join(REPO, "rootfs", "bin", name)
        if name == "omarkable-grid":  # the command is the per-tap client; Settings is its UI module
            path = os.path.join(REPO, "rootfs", "lib", "omarkable_grid.py")
        with open(path, encoding="utf-8") as f:
            return f.read()

    def test_every_description_says_left_alt_is_cmd(self):
        fr = self.src("omarkable-firstrun-ui")
        self.assertIn('("mac", "Mac style", "Left Alt = Cmd key: Cmd+W, Cmd+C, Cmd+V, Cmd+Space."),', fr)
        self.assertIn('In Mac style Super is Cmd: Left Alt = Cmd key.', fr)
        self.assertIn('sup = "Left Alt = Cmd key" if self.ans["cmd"] == "mac"', fr)
        self.assertIn('kb_text = "Mac: Left Alt = Cmd key (Cmd+W, Cmd+C, Cmd+V, Cmd+Space)"', self.src("omarkable-grid"))
        self.assertIn('echo "Mac: Left Alt = Cmd key (Cmd+W, Cmd+C, Cmd+V, Cmd+Space)"', self.src("omarkable-keyboard"))
        self.assertIn('return "Cmd", "Left Alt = Cmd key (Mac style)."', self.src("omarkable-keybindings"))
        for name in ("omarkable-firstrun-ui", "omarkable-grid", "omarkable-keyboard", "omarkable-keybindings"):
            code = "\n".join(ln for ln in self.src(name).splitlines() if not ln.lstrip().startswith("#"))
            self.assertNotIn("next to the space bar", code, name)   # the Folio's key there is Left Alt
            self.assertNotIn("The Cmd key (", code, name)

    def test_docs_say_it_too(self):
        for doc in ("guide/keyboard.md", "guide/getting-started.md", "guide/install-step-by-step.md",
                    "guide/troubleshooting.md", "firstrun.md"):
            with open(os.path.join(REPO, "docs", doc), encoding="utf-8") as f:
                self.assertIn(self.SAY, f.read(), doc)


class BarPanels(unittest.TestCase):
    """Every bar item opens a dropdown panel the way Omarchy's bar does, never the whole Settings window:
    upstream's own panels (battery and power profiles, Wi-Fi, Bluetooth, audio) where full mode runs the
    services they read (UPower, NetworkManager, BlueZ, PipeWire), and omarkable plugins built from upstream's
    panel parts for the tablet's own items (front light, refresh level, color, pen, LocalSend). Light
    mode, which runs no system services of its own, gets the old status items for battery and Wi-Fi
    (rootfs/config/omarchy/shell-fallbacks.json). The gear still opens Settings."""
    CFG = os.path.join(REPO, "rootfs", "config", "omarchy")
    PLUGINS = os.path.join(CFG, "plugins")
    # radio: Radio Atlas linked (apps/radio); radio-in-use: its window open or a station playing
    ALL = "upower,networkmanager,bluez,pipewire,radio,radio-in-use"

    def shell_json(self):
        import json
        with open(os.path.join(self.CFG, "shell.json")) as f:
            return json.load(f)

    def fallbacks(self):
        import json
        with open(os.path.join(self.CFG, "shell-fallbacks.json")) as f:
            return {k: v for k, v in json.load(f).items() if not k.startswith("//")}

    def entries(self, cfg):
        return [e for sec in cfg["bar"]["layout"].values() for e in sec]

    def run_profile(self, services, conf=None, home_setup=None, args=(), env_extra=None):
        """omarkable-shell-profile in a fake home; returns (shell.json, home, plugins dir listing)."""
        import json
        import shutil
        import tempfile
        d = tempfile.mkdtemp(prefix="omk-panels-")
        self.addCleanup(shutil.rmtree, d, True)
        home = os.path.join(d, "home")
        os.makedirs(os.path.join(home, ".config", "omarchy"))
        if home_setup:
            home_setup(home)
        cf = os.path.join(d, "session.conf")
        with open(cf, "w") as f:
            f.write(conf or "")
        env = {"HOME": home, "PATH": "/usr/bin:/bin", "TMPDIR": d, "OMK_STATE_CONF": cf,
               "OMK_SHELL_PROFILE_SRC": self.CFG, "OMARCHY_PATH": os.path.join(d, "op"),
               "OMK_SKEL": os.path.join(d, "skel"), "OMK_BAR_SERVICES": services}
        env.update(env_extra or {})
        p = subprocess.run(["bash", os.path.join(REPO, "rootfs", "bin", "omarkable-shell-profile"), "--quiet"] + list(args),
                           capture_output=True, text=True, env=env, timeout=60)
        self.assertEqual(p.returncode, 0, p.stderr)
        sj = os.path.join(home, ".config", "omarchy", "shell.json")
        with open(sj, "rb") as f:
            raw = f.read()
        return json.loads(raw), raw, home

    # --- the layout
    def test_upstream_panels_and_omarkable_plugins_in_the_bar(self):
        ids = [e["id"] for e in self.entries(self.shell_json())]
        for i in ("omarchy.power", "omarchy.network", "omarchy.bluetooth", "omarchy.clock", "omarchy.weather",
                  "omarkable.frontlight", "omarkable.refresh", "omarkable.color", "omarkable.localsend",
                  "omarkable.settings"):
            self.assertIn(i, ids)
        for gone in ("omarkable-battery", "omarkable-wifi", "omarkable-light", "omarkable-pen", "omarkable-localsend",
                     "omarkable-display"):
            self.assertNotIn(gone, ids)  # the status items that opened Settings
        # the pen is a section of upstream's battery panel (bar/TouchBar.qml), the gear a quick menu
        # whose last row opens Settings (plugins/omarkable.settings; device/tests/test-bar-and-windows.py)
        self.assertNotIn("omarkable.pen", ids)
        self.assertNotIn("omarkable-settings", ids)
        # nothing in the layout but the storage warning opens Settings directly
        opens = [e["id"] for e in self.entries(self.shell_json()) if "omarkable-grid settings" in e.get("onClick", "")]
        self.assertEqual(sorted(opens), ["omarkable-storage"])
        # one plugins[] record: Radio Atlas's panel, loaded while its globe is off the bar
        self.assertEqual(self.shell_json()["plugins"], [{"id": "akshar.radio-atlas"}])
        # upstream's audio panel right after its Bluetooth panel, as upstream orders them: no speaker on
        # the Paper Pro, so the sound goes to Bluetooth headphones (apps/audio)
        self.assertEqual(ids.index("omarchy.audio"), ids.index("omarchy.bluetooth") + 1)

    def test_refresh_sits_right_next_to_the_gear(self):
        # The owner (2026-12-27): "the refresh icon should sit right next to gear cog to the left of
        # it, as it may be used by people more often than others". The bar the session writes, in
        # full mode, light mode (the status-item fallbacks), with Radio Atlas in use, under saver and
        # with the solid background: the refresh item directly left of the gear, the gear last.
        cases = [(self.ALL, None), ("", None), ("upower,iwd,bluez", None),
                 (self.ALL, "OMK_POWER_PROFILE=saver\n"), ("", "OMK_BAR_BACKGROUND=solid\n")]
        for services, conf in cases:
            cfg = self.run_profile(services, conf)[0]
            right = [e["id"] for e in cfg["bar"]["layout"]["right"]]
            self.assertEqual(right[-2:], ["omarkable.refresh", "omarkable.settings"], (services, conf, right))
            self.assertEqual(right.count("omarkable.refresh"), 1)

    def test_fallbacks_name_upstream_panels_in_the_layout(self):
        ids = [e["id"] for e in self.entries(self.shell_json())]
        with open(os.path.join(REPO, "rootfs", "bin", "omarkable-status")) as f:
            status = f.read()
        fb = self.fallbacks()
        self.assertEqual(sorted(fb), ["akshar.radio-atlas", "omarchy.audio", "omarchy.bluetooth", "omarchy.network", "omarchy.power"])
        for k, v in fb.items():
            self.assertIn(k, ids)
            # a fallback may name a service and a fallback of its own; the chain ends in a status item
            while v:
                self.assertIn(v["needs"], self.ALL.split(",") + ["iwd"])
                if "fallback" not in v:
                    break
                e = v["fallback"]
                v = e if "needs" in e else None
                if v is None:
                    m = re.fullmatch(r"omarkable-status (\w+)", e["exec"])
                    self.assertTrue(m, e)
                    self.assertIn("  %s)" % m.group(1), status)

    def test_every_widget_id_is_upstreams_or_ours(self):
        """A misspelled id would just be missing from the bar: each entry without a type is an
        upstream widget at the pin (its manifest) or one of omarkable's plugins."""
        import json
        root = upstream_file("shell/plugins/README.md")
        if not root:
            self.skipTest("upstream submodule not checked out")
        known = set()
        for d, _dirs, files in os.walk(os.path.dirname(root)):
            for f in files:
                if f.endswith("manifest.json"):
                    with open(os.path.join(d, f)) as fh:
                        known.add(json.load(fh).get("id"))
        ours = set(os.listdir(self.PLUGINS))
        # third-party plugins omarkable installs pinned (apps/radio: Radio Atlas), by the id in their installer
        with open(os.path.join(REPO, "apps", "radio", "install.sh")) as fh:
            third = set(re.findall(r"^RA_ID=(\S+)$", fh.read(), re.M))
        self.assertEqual(third, {"akshar.radio-atlas"})
        for e in self.entries(self.shell_json()):
            if "type" not in e:
                self.assertIn(e["id"], known | ours | third, e)
        for k, v in self.fallbacks().items():
            self.assertIn(k, known | third)
            while isinstance(v.get("fallback"), dict):
                v = v["fallback"]
                for x in [v] + v.get("also", []):
                    if "type" not in x:
                        self.assertIn(x["id"], known | ours, x)

    def test_full_mode_installs_the_shipped_file_unchanged(self):
        with open(os.path.join(self.CFG, "shell.json"), "rb") as f:
            shipped = f.read()
        _cfg, raw, _home = self.run_profile(self.ALL)
        self.assertEqual(raw, shipped)

    def test_radio_globe_lives_in_the_tray_drawer(self):
        # The owner (2026-12-27), after the globe followed use for a while: its globe lives in the
        # bar's overflow group by default, always reachable there, so the room goes to the important
        # icons. That group is upstream's tray drawer (the chevron): bar widgets in shell.json's "tray"
        # section sit in it after the app icons (Omarchy Shell's Tray.qml, BarModel.js sections), so
        # the globe goes there by configuration, in use or not; the plugins[] record keeps its panel
        # loaded, and both go without the plugin or PipeWire (light mode).
        rec = {"id": "akshar.radio-atlas"}
        for services in ("upower,networkmanager,bluez,pipewire,radio", self.ALL):
            cfg, _raw, _home = self.run_profile(services)
            lay = cfg["bar"]["layout"]
            self.assertEqual([e["id"] for e in lay.get("tray", [])], ["akshar.radio-atlas"], services)
            for name, side in lay.items():
                if name != "tray":
                    self.assertNotIn("akshar.radio-atlas", [e["id"] for e in side], (services, name))
            self.assertIn(rec, cfg["plugins"])
        self.assertEqual(self.fallbacks()["akshar.radio-atlas"]["needs"], "radio")
        for services in ("upower,networkmanager,bluez,pipewire", ""):
            cfg, _raw, _home = self.run_profile(services)
            self.assertNotIn(rec, cfg.get("plugins", []), services)
            self.assertNotIn("akshar.radio-atlas", [e["id"] for e in self.entries(cfg)], services)

    def test_front_light_icon_only(self):
        # The owner (2026-12-27): the front light item shows its icon only, no percent beside it (a tap
        # shows the level in its panel). Since 2026-12-29 the percent is the panel's own "Show % in
        # status bar" (session.conf OMK_BAR_LIGHT_PCT, off by default), read from omarkable-display's
        # state file, never shell.json (a choice there would make the file the user's edit).
        cfg = self.run_profile(self.ALL)[0]
        fl = [e for e in self.entries(cfg) if e["id"] == "omarkable.frontlight"][0]
        self.assertFalse(fl.get("showPercentage", False))
        with open(os.path.join(self.PLUGINS, "omarkable.frontlight", "Panel.qml")) as f:
            q = f.read()
        self.assertIn('labelText: root.present && !vertical ? Light.label(root.level, root.showPct, Commons.I18n.formatNumber) : ""', q)
        self.assertNotIn('setting("showPercentage"', q)
        self.assertEqual(D.DEFAULTS["OMK_BAR_LIGHT_PCT"], "off")

    def test_bar_only_run_rewrites_just_shell_json(self):
        # omarkable-radio and omarkable-display run `--bar` on a change: shell.json alone, fast, the
        # rest of the profile (plugin links, themes, skel) untouched.
        cfg, _raw, home = self.run_profile(self.ALL, args=["--bar"])
        self.assertIn("omarkable.settings", [e["id"] for e in self.entries(cfg)])
        self.assertFalse(os.path.exists(os.path.join(home, ".config", "omarchy", "plugins", "omarkable.settings")))
        self.assertFalse(os.path.exists(os.path.join(home, ".config", "omarchy", "shell.toml")))

    def test_status_bar_transparent_or_solid(self):
        # The operator (2026-12-27): "a global setting for the System Bar, transparent or not ...
        # currently background photos seep through it". Upstream's own bar setting drives it: shell.json's
        # bar.background, "none" (upstream's default and omarkable's) or "opaque" (the theme's background
        # color behind the bar; what `omarchy bar background opaque` writes).
        self.assertEqual(self.shell_json()["bar"]["background"], "none")
        cfg, _raw, _home = self.run_profile(self.ALL, conf="OMK_BAR_BACKGROUND=solid\n")
        self.assertEqual(cfg["bar"]["background"], "opaque")
        self.assertEqual([e["id"] for e in self.entries(cfg)], [e["id"] for e in self.entries(self.shell_json())])
        cfg, _raw, _home = self.run_profile(self.ALL, conf="OMK_BAR_BACKGROUND=transparent\n")
        self.assertEqual(cfg["bar"]["background"], "none")
        cfg, _raw, _home = self.run_profile("", conf="OMK_BAR_BACKGROUND=solid\nOMK_POWER_PROFILE=saver\n")
        self.assertEqual(cfg["bar"]["background"], "opaque")              # light mode and saver too
        # the daemon passes the new choice in the environment (the saved file may lag behind)
        cfg, _raw, _home = self.run_profile(self.ALL, conf="OMK_BAR_BACKGROUND=solid\n",
                                            env_extra={"OMK_BAR_BACKGROUND": "transparent"})
        self.assertEqual(cfg["bar"]["background"], "none")
        # Settings > Display & power > Status bar, omarkable-display's command, the root helper's values
        self.assertEqual(D.DEFAULTS["OMK_BAR_BACKGROUND"], "transparent")
        self.assertEqual(D.SAVE_KEYS["bar"], "OMK_BAR_BACKGROUND")
        src = grid_source()
        self.assertIn('self.row(box, "Status bar", dseg("bar", "bar", [("transparent", "Transparent"), ("solid", "Solid")]))', src)
        with open(os.path.join(REPO, "rootfs", "bin", "omarkable-settings-root")) as f:
            self.assertIn('"OMK_BAR_BACKGROUND": ["transparent", "solid"]', f.read())
        with open(os.path.join(REPO, "rootfs", "bin", "omarkable-display")) as f:
            disp = f.read()
        self.assertIn('"bar": c.get("OMK_BAR_BACKGROUND") if c.get("OMK_BAR_BACKGROUND") in BAR_BACKGROUND else "transparent"', disp)
        self.assertIn('["omarkable-shell-profile", "--quiet", "--bar"]', disp)

    def test_light_mode_gets_the_status_items_for_battery_and_wifi(self):
        cfg, _raw, _home = self.run_profile("")
        right = [e["id"] for e in cfg["bar"]["layout"]["right"]]
        self.assertNotIn("omarchy.power", right)
        self.assertNotIn("omarchy.network", right)
        self.assertNotIn("omarchy.bluetooth", right)
        self.assertNotIn("omarchy.audio", right)
        self.assertLess(right.index("omarkable-wifi"), right.index("omarkable.frontlight"))  # same places
        self.assertLess(right.index("omarkable.frontlight"), right.index("omarkable-battery"))
        self.assertLess(right.index("omarkable-battery"), right.index("omarkable.pen"))
        for e in cfg["bar"]["layout"]["right"]:
            self.assertFalse([k for k in e if k.startswith("omk")], e)
        # the omarkable plugins work in both modes (sysfs and omarkable-display)
        for i in ("omarkable.frontlight", "omarkable.refresh", "omarkable.color", "omarkable.pen"):
            self.assertIn(i, right)

    def test_each_service_decides_its_own_panel(self):
        cfg, _raw, _home = self.run_profile("upower")
        right = [e["id"] for e in cfg["bar"]["layout"]["right"]]
        self.assertIn("omarchy.power", right)
        self.assertIn("omarkable-wifi", right)
        self.assertNotIn("omarchy.bluetooth", right)

    def test_iwd_alone_gets_omarkables_wifi_panel(self):
        # full mode's default (NetworkManager off, OMK_BARPANELS_NM=0): the Wi-Fi item is omarkable's
        # iwd panel in the place of upstream's, not the status item that opened Settings
        cfg, _raw, _home = self.run_profile("upower,iwd,bluez")
        right = cfg["bar"]["layout"]["right"]
        ids = [e["id"] for e in right]
        self.assertIn("omarkable.wifi", ids)
        for gone in ("omarchy.network", "omarkable-wifi"):
            self.assertNotIn(gone, ids)
        self.assertLess(ids.index("omarchy.bluetooth"), ids.index("omarkable.wifi"))
        self.assertLess(ids.index("omarkable.wifi"), ids.index("omarkable.frontlight"))
        wifi = right[ids.index("omarkable.wifi")]
        self.assertEqual(wifi, {"id": "omarkable.wifi", "interval": 60})   # no needs or fallback left in it
        cfg, _raw, _home = self.run_profile("upower,iwd", conf="OMK_POWER_PROFILE=saver\n")
        e = {x["id"]: x for x in self.entries(cfg)}
        self.assertEqual(e["omarkable.wifi"]["interval"], 300)

    def test_networkmanager_keeps_upstreams_wifi_panel(self):
        for services in (self.ALL, self.ALL + ",iwd"):
            ids = [e["id"] for e in self.entries(self.run_profile(services)[0])]
            self.assertIn("omarchy.network", ids)
            self.assertNotIn("omarkable.wifi", ids)

    def test_saver_slows_the_plugins_too(self):
        cfg, _raw, _home = self.run_profile(self.ALL, conf="OMK_POWER_PROFILE=saver\n")
        e = {x["id"]: x for x in self.entries(cfg)}
        self.assertEqual(e["omarkable.frontlight"]["interval"], 300)
        self.assertEqual(e["omarkable-touch"]["penInterval"], 1500)   # the pen inside the battery panel
        self.assertEqual(e["omarkable-storage"]["interval"], 1500)
        cfg, _raw, _home = self.run_profile("", conf="OMK_POWER_PROFILE=saver\n")
        self.assertEqual({x["id"]: x for x in self.entries(cfg)}["omarkable.pen"]["interval"], 1500)

    # --- the plugins
    def test_plugin_choices_mark_the_current_one_with_the_themes_selected_border(self):
        # The e-ink themes give controls no fill (selected-fill-alpha 0) and mark a selection with a
        # 3 px border; upstream's Button draws `active` only as a fill and `selected` with that border,
        # so a level button marked only `active` showed no current choice on the tablet (2026-12-25).
        with open(os.path.join(REPO, "rootfs", "bin", "omarkable-theme")) as f:
            theme = f.read()
        self.assertIn('("selected", 3)', theme)
        self.assertIn("-fill-alpha = 0", theme)
        for d in ("omarkable.frontlight", "omarkable.refresh"):
            with open(os.path.join(self.PLUGINS, d, "Panel.qml")) as f:
                q = f.read()
            n = q.count("active: root.level === modelData.value")
            self.assertGreater(n, 0, d)
            self.assertEqual(q.count("selected: root.level === modelData.value"), n, d)
        # The color panel's three ticks are upstream's switches, which show their state themselves.
        with open(os.path.join(self.PLUGINS, "omarkable.color", "Panel.qml")) as f:
            q = f.read()
        self.assertIn("checked: root.partOn(modelData.value)", q)
        self.assertNotIn("root.level", q)

    def test_color_item_wears_the_bars_foreground(self):
        # The owner, 2026-12-27: "its cute that color selector in system status bar is green palette
        # icon, but on tablet it just looks gray. So let's actually just make it black like the rest so
        # it looks uniform": the palette takes the bar's foreground of the moment like every other icon
        # (black, or white over a dark strip behind a Transparent bar), no color and no dimming of its own.
        with open(os.path.join(self.PLUGINS, "omarkable.color", "Panel.qml")) as f:
            q = f.read()
        i = q.index("BarIconButton {")
        btn = q[i:q.index("\n  }\n", i)]
        self.assertIn("foreground: root.bar ? root.bar.barForeground : Commons.Color.foreground", btn)
        self.assertNotIn("accent", btn)
        self.assertNotIn("dimmed", btn)
        self.assertNotIn("colorOn", btn)

    def test_plugins_are_valid_upstream_manifests(self):
        import json
        dirs = sorted(os.listdir(self.PLUGINS))
        self.assertEqual(dirs, ["omarkable.color", "omarkable.frontlight", "omarkable.localsend", "omarkable.pen",
                                "omarkable.refresh", "omarkable.settings", "omarkable.wifi"])
        for d in dirs:
            with open(os.path.join(self.PLUGINS, d, "manifest.json")) as f:
                m = json.load(f)
            self.assertEqual(m["schemaVersion"], 1)
            self.assertEqual(m["id"], d)
            self.assertFalse(m["id"].startswith("omarchy."))  # upstream rejects third-party omarchy.* ids
            for k in ("name", "version"):
                self.assertTrue(m[k])
            self.assertEqual(m["kinds"], ["bar-widget"])
            entry = m["entryPoints"]["barWidget"]
            self.assertNotIn("/", entry)
            self.assertTrue(os.path.isfile(os.path.join(self.PLUGINS, d, entry)), entry)
            with open(os.path.join(self.PLUGINS, d, entry)) as f:
                qml = f.read()
            self.assertIn("Panel {", qml)
            self.assertIn('moduleName: "%s"' % d, qml)
            self.assertIn("KeyboardPanel {", qml)       # upstream's dropdown card
            self.assertIn("BarIconButton {", qml)       # upstream's bar icon contract
            self.assertIn("onCloseRequested: root.close()", qml)
            self.assertIn("import qs.Ui", qml)
            if d == "omarkable.wifi":
                # the bar item opens the panel; only its "Network settings" button goes to Settings > Network
                self.assertEqual(qml.count("omarkable-grid"), 1)
                i = qml.index('["omarkable-grid", "wifi"]')
                self.assertIn('text: "Network settings"', qml[i - 700:i])
            elif d == "omarkable.settings":
                # the gear's quick menu: only its last row, System Settings, opens the Settings window
                self.assertEqual(qml.count("omarkable-grid"), 1)
                self.assertIn('Quickshell.execDetached(["omarkable-grid", "settings"])', qml)
            else:
                self.assertNotIn("omarkable-grid", qml)     # never the Settings window
            self.assertIn("root.lastToggle", qml)       # a bouncing finger does not close it again

    def test_plugins_run_existing_commands(self):
        def qml(d):
            with open(os.path.join(self.PLUGINS, d, "Panel.qml")) as f:
                return f.read()
        with open(os.path.join(REPO, "rootfs", "bin", "omarkable-status")) as f:
            status = f.read()
        self.assertIn('"omarkable-status", "light-set"', qml("omarkable.frontlight"))
        self.assertIn("light-set)", status)
        self.assertIn("/sys/class/backlight/rm_frontlight", qml("omarkable.frontlight"))
        self.assertIn('"omarkable-display", "level"', qml("omarkable.refresh"))
        for lv in D.LEVEL_ORDER:
            self.assertIn('"%s"' % lv, qml("omarkable.refresh"))
        c = qml("omarkable.color")
        self.assertIn('"omarkable-display", "color"', c)
        for part in D.COLOR_PARTS:
            self.assertIn('value: "%s"' % part, c)
        self.assertIn('"omarkable-display", "color", part', c)
        self.assertIn("Status bar", c)
        self.assertIn("omarkable-display.json", c)
        with open(os.path.join(self.PLUGINS, "omarkable.pen", "PenWatch.qml")) as f:
            self.assertIn("elants-marker-battery", f.read())   # read for the pen item and the battery panel
        ls = qml("omarkable.localsend")
        with open(os.path.join(REPO, "apps", "localsend", "bin", "omarkable-localsend")) as f:
            lsrc = f.read()
        for sub in ("status", "open", "start", "stop", "accept", "decline"):
            self.assertIn('"%s"' % sub, ls)
            self.assertRegex(lsrc, r"(?m)^\s+%s[)|]" % sub)  # a case label of the command
        # Wi-Fi: the root helper's rows through the sudo rule setup-chroot.sh installs, the password
        # on its stdin only (never in the arguments, which ps shows to everyone)
        w = qml("omarkable.wifi")
        with open(os.path.join(REPO, "rootfs", "bin", "omarkable-settings-root")) as f:
            helper = f.read()
        with open(os.path.join(REPO, "rootfs", "setup-chroot.sh")) as f:
            self.assertIn("NOPASSWD: /usr/local/bin/omarkable-settings-root", f.read())
        self.assertIn('["sudo", "-n", "/usr/local/bin/omarkable-settings-root", "wifi"]', w)
        for sub in ('["status"]', '["list", "--no-scan"]', '["list"]', '["known"]', '["connect", ssid]',
                    '["connect", n.ssid]', '["forget", ssid]', '["disconnect"]', '[on ? "on" : "off"]'):
            self.assertIn(sub, w)
        for sub in ('sub == "status"', 'sub == "list" and args[1:] in ([], ["--no-scan"])', 'sub == "known"',
                    'sub == "forget" and len(args) == 2', 'sub == "connect" and len(args) == 2',
                    'sub == "disconnect"', 'sub in ("on", "off")'):
            self.assertIn(sub, helper)
        self.assertIn("write(root.pendingSecret", w)
        self.assertNotIn("passwordText]", w)          # never an argument
        self.assertIn('["omarkable-status", "wifi"]', w)
        # the bar's glyph from the helper while the panel is open (an iw read during a scan came back
        # empty: Wi-Fi off in the bar under a panel that said connected), the status item otherwise
        self.assertIn("if (root.opened) { root.barGlyph = root.heroGlyph; return }", w)
        self.assertIn("onStreamFinished: { if (!root.opened) root.barGlyph = String(text", w)
        self.assertIn("root.closePassword()\n      root.refreshBar()", w)   # the status item again once it closes
        self.assertIn("  wifi)", status)
        self.assertIn('["omarkable-osk", "show"]', w)  # the on-screen keyboard while the folio is off
        self.assertIn("rM_Keyboard", w)

    def test_profile_links_the_plugins_into_the_users_plugin_folder(self):
        def setup(home):
            pd = os.path.join(home, ".config", "omarchy", "plugins")
            os.makedirs(os.path.join(pd, "someone.else"))
            os.symlink(os.path.join(self.PLUGINS, "omarkable.gone"), os.path.join(pd, "omarkable.gone"))
        _cfg, _raw, home = self.run_profile(self.ALL, home_setup=setup)
        pd = os.path.join(home, ".config", "omarchy", "plugins")
        names = sorted(os.listdir(pd))
        self.assertEqual(names, ["omarkable.color", "omarkable.frontlight", "omarkable.localsend", "omarkable.pen",
                                 "omarkable.refresh", "omarkable.settings", "omarkable.wifi", "someone.else"])
        for n in names[:-1]:
            self.assertEqual(os.readlink(os.path.join(pd, n)), os.path.join(self.PLUGINS, n))
            self.assertTrue(os.path.isfile(os.path.join(pd, n, "manifest.json")))

    def test_upstream_scans_plugin_links(self):
        reg = upstream_file("shell/services/PluginRegistry.qml")
        if not reg:
            self.skipTest("upstream submodule not checked out")
        with open(reg) as f:
            src = f.read()
        # a symlinked folder matches "$dir"/*/ and [[ -f ]] follows it
        self.assertIn('for sub in \\"$dir\\"/*/; do', src)
        self.assertIn('[[ -f ${sub}manifest.json ]] || continue', src)
        self.assertIn('String(tk).indexOf("omarchy.") === 0', src)

    def test_upstream_panels_read_the_services_we_provide(self):
        files = {k: upstream_file(v) for k, v in {
            "power": "shell/plugins/panels/power/Panel.qml", "network": "shell/plugins/panels/network/Panel.qml",
            "bt": "shell/plugins/panels/bluetooth/Panel.qml", "list": "bin/omarchy-powerprofiles-list",
            "set": "bin/omarchy-powerprofiles-set", "kp": "shell/Ui/KeyboardPanel.qml",
            "bar": "shell/plugins/bar/Bar.qml"}.items()}
        if not all(files.values()):
            self.skipTest("upstream submodule not checked out")
        src = {}
        for k, p in files.items():
            with open(p) as f:
                src[k] = f.read()
        self.assertIn("import Quickshell.Services.UPower", src["power"])
        self.assertIn('["omarchy-powerprofiles-set", root.discharging ? "battery" : "ac", profile]', src["power"])
        self.assertIn('["omarchy-powerprofiles-list", "--active-state"]', src["power"])
        self.assertIn("powerprofilesctl list", src["list"])
        self.assertIn('powerprofilesctl set "$profile"', src["set"])
        self.assertIn("Networking.backend === NetworkBackendType.NetworkManager", src["network"])
        self.assertIn("visible: adapter !== null", src["bt"])
        # the open card's rectangle, which ShellOverlay.qml reports for the color zone
        self.assertIn("bar.notePopoutCard({ screen: screen.name, x: cardTarget.x, y: cardTarget.y,", src["kp"])
        self.assertIn("WlrLayershell.keyboardFocus", src["kp"])
        self.assertIn("property var activePopout: null", src["bar"])
        self.assertIn("readonly property rect cardTarget:", src["kp"])
        # A custom module's `bar` is the plugin API: it says whether a panel is open, not where.
        api = upstream_file("shell/Ui/PluginBarApi.qml")
        panel = upstream_file("shell/Ui/Panel.qml")
        with open(api) as f:
            a = f.read()
        with open(panel) as f:
            pn = f.read()
        self.assertIn("property var activePopout: null", a)
        self.assertNotIn("popoutCard:", a)
        self.assertIn('if ("bar" in target) target.bar = firstParty', src["bar"])
        self.assertIn("readonly property bool opened: panelController.open", pn)

    # --- the color zone over an open panel
    def test_overlay_covers_an_open_panel(self):
        seats = [{"name": "seat0", "focus": 0}]
        self.assertEqual(D.menu_overlay("bar", seats, "20,4,1040,802", 2, "700,52,380,500"), "1400,104,760,1000")
        # the panel's own rectangle counts even when sway's seat says nothing about it
        self.assertEqual(D.menu_overlay("bar", [{"focus": 13}], "20,4,1040,802", 1.75, "600,50,400,400"), "1050,88,700,700")
        self.assertEqual(D.menu_overlay("bar", seats, "20,4,1040,802", 2, "none"), "40,8,2080,1604")
        self.assertEqual(D.menu_overlay("bar", seats, "20,4,1040,802", 2, "junk"), "40,8,2080,1604")
        self.assertEqual(D.menu_overlay("off", seats, "20,4,1040,802", 2, "700,52,380,500"), "none")
        self.assertEqual(D.menu_overlay("all", seats, "20,4,1040,802", 2, "700,52,380,500"), "none")

    def test_shell_module_reports_the_open_panel(self):
        with open(os.path.join(self.CFG, "bar", "ShellOverlay.qml")) as f:
            qml = f.read()
        self.assertIn("omarkable-panel.zone", qml)
        self.assertIn("root.bar.activePopout", qml)
        self.assertIn('("cardTarget" in d) && d.open === true', qml)
        self.assertIn("item.opened === true && item.data", qml)
        self.assertNotIn("bar.popoutCard", qml.split("import QtQuick", 1)[1])  # not on the plugin API
        with open(SRC) as f:
            src = f.read()
        self.assertIn('PANEL_ZONE = os.path.join(RUN, "omarkable-panel.zone")', src)

    # --- power profiles
    def test_a_profile_change_keeps_the_bar_running(self):
        """The battery panel's profile buttons must not close the panel: the profile used to restart
        the bar to pick up its timers; the shell watches shell.json, so the profile rewrites it instead."""
        with open(SRC) as f:
            src = f.read()
        body = src.split("def apply_profile(self, name):", 1)[1].split("\n    def ", 1)[0]
        self.assertNotIn("omarkable-bar restart", body)
        self.assertIn("omarkable-shell-profile", body)

    def ppd(self, *args, conf="OMK_POWER_PROFILE=balanced\n", fake_display=True):
        import shutil
        import tempfile
        d = tempfile.mkdtemp(prefix="omk-ppd-")
        self.addCleanup(shutil.rmtree, d, True)
        cf = os.path.join(d, "session.conf")
        with open(cf, "w") as f:
            f.write(conf)
        b = os.path.join(d, "bin")
        os.makedirs(b)
        if fake_display:
            with open(os.path.join(b, "omarkable-display"), "w") as f:
                f.write('#!/bin/sh\necho "$@" >> "%s/calls"\n' % d)
            os.chmod(os.path.join(b, "omarkable-display"), 0o755)
        if not shutil.which("tac", path="/usr/bin:/bin"):  # macOS has tail -r instead
            with open(os.path.join(b, "tac"), "w") as f:
                f.write("#!/bin/sh\nexec tail -r \"$@\"\n")
            os.chmod(os.path.join(b, "tac"), 0o755)
        # the shim through bash: its #!/usr/bin/bash is the tablet's path (macOS has /bin/bash)
        with open(os.path.join(b, "powerprofilesctl"), "w") as f:
            f.write('#!/bin/sh\nexec bash "%s" "$@"\n' % os.path.join(REPO, "rootfs", "shims", "powerprofilesctl"))
        os.chmod(os.path.join(b, "powerprofilesctl"), 0o755)
        env = {"PATH": "%s:/usr/bin:/bin" % b, "OMK_STATE_CONF": cf, "HOME": d, "LC_ALL": "C"}
        p = subprocess.run(list(args), capture_output=True, text=True, env=env, timeout=30)
        calls = ""
        if os.path.exists(os.path.join(d, "calls")):
            with open(os.path.join(d, "calls")) as f:
                calls = f.read()
        return p, calls

    def test_powerprofilesctl_lists_omarkables_profiles_for_upstream(self):
        lst = upstream_file("bin/omarchy-powerprofiles-list")
        if not lst:
            self.skipTest("upstream submodule not checked out")
        probe = subprocess.run(["awk", r"/^\s*a:$/"], input=" a:\n", capture_output=True, text=True)
        if probe.stdout.strip() != "a:":
            # The host's awk (macOS's) has no \s; the tablet's is gawk. Read the same script with
            # [[:space:]], which gawk treats the same, so the shim's format is what is checked.
            import tempfile
            with open(lst) as f:
                body = f.read().replace(r"\s", "[[:space:]]")
            fd, lst = tempfile.mkstemp(prefix="omk-ppl-")
            self.addCleanup(os.unlink, lst)
            with os.fdopen(fd, "w") as f:
                f.write(body)
        p, _ = self.ppd("bash", lst, "--active-state", conf="OMK_POWER_PROFILE=saver\n")
        self.assertEqual(p.stdout, "power-saver\t1\nbalanced\t0\nperformance\t0\n", p.stderr)
        p, _ = self.ppd("bash", lst, "--active-state", conf="")
        self.assertEqual(p.stdout, "power-saver\t0\nbalanced\t1\nperformance\t0\n")
        p, _ = self.ppd("powerprofilesctl", "get", conf="OMK_POWER_PROFILE='performance'\n")
        self.assertEqual(p.stdout, "performance\n")

    def test_powerprofilesctl_set_drives_omarkable_display(self):
        for ppd_name, ours in (("power-saver", "saver"), ("balanced", "balanced"), ("performance", "performance")):
            p, calls = self.ppd("powerprofilesctl", "set", ppd_name)
            self.assertEqual(p.returncode, 0, p.stderr)
            self.assertEqual(calls, "profile %s\n" % ours)
        p, calls = self.ppd("powerprofilesctl", "set", "turbo")
        self.assertNotEqual(p.returncode, 0)
        self.assertEqual(calls, "")

    # --- the bar's sizes
    def test_touch_module_sizes_the_battery_percentage(self):
        with open(os.path.join(self.CFG, "bar", "TouchBar.qml")) as f:
            qml = f.read()
        self.assertIn('item.moduleName === "omarchy.power"', qml)
        self.assertRegex(qml, r"settings\.statusFontSize : 20\b")



class StayAwake(unittest.TestCase):
    def setUp(self):
        import tempfile
        self.d = tempfile.mkdtemp()
        self.saved = (D.STAY_AWAKE, D.WAKE_LOCKS)
        D.STAY_AWAKE = os.path.join(self.d, "stay-awake")
        D.WAKE_LOCKS = os.path.join(self.d, "wake_lock")

    def tearDown(self):
        import shutil
        D.STAY_AWAKE, D.WAKE_LOCKS = self.saved
        shutil.rmtree(self.d, ignore_errors=True)

    def test_no_hold_by_default(self):
        self.assertEqual(D.stay_awake_hold(1000), "")

    def test_agent_wake_lock_holds(self):
        with open(D.WAKE_LOCKS, "w") as f:
            f.write("omarkable-panel omk-agent-p2\n")
        self.assertIn("omk-agent-p2", D.stay_awake_hold(1000))

    def test_other_wake_locks_do_not_hold(self):
        with open(D.WAKE_LOCKS, "w") as f:
            f.write("omarkable-panel\n")
        self.assertEqual(D.stay_awake_hold(1000), "")

    def test_stay_awake_file_holds_until_expiry(self):
        with open(D.STAY_AWAKE, "w") as f:
            f.write("2000\n")
        self.assertTrue(D.stay_awake_hold(1000))
        self.assertEqual(D.stay_awake_hold(3000), "")


# ---------------------------------------------------------------- Settings tabs
def grid_source():
    """omarkable-grid's source: the command (its usage and per-tap client) and its UI module."""
    with open(os.path.join(REPO, "rootfs", "bin", "omarkable-grid")) as f, \
            open(os.path.join(REPO, "rootfs", "lib", "omarkable_grid.py")) as g:
        return f.read() + "\n" + g.read()


def grid_method(src, name):
    """The source of one method of omarkable-grid's Grid class (to the next def at class level)."""
    grid = src.split("\nclass Grid:", 1)[1].split("\ndef ", 1)[0]
    return grid.split("    def %s(self" % name, 1)[1].split("\n    def ", 1)[0]


def grid_ns(*names):
    """omarkable-grid's module-level constants (literals only) and the named functions, run without
    GTK (the host has none): its pure layout and routing rules."""
    import ast
    tree = ast.parse(grid_source())
    literal = (ast.Constant, ast.BinOp, ast.List, ast.Tuple, ast.UnaryOp)
    body = [n for n in tree.body if isinstance(n, ast.Assign) and isinstance(n.value, literal) and all(
        isinstance(t, ast.Name) and t.id.isupper() for t in n.targets)]
    body += [n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name in names]
    ns = {}
    exec(compile(ast.Module(body=body, type_ignores=[]), "omarkable-grid", "exec"), ns)
    for n in names:
        assert n in ns, "omarkable-grid has no function %s" % n
    return ns


class UpdateTab(unittest.TestCase):
    """Settings > Update (the operator, 2026-12-27: "In Settings -> Updates should be it's own tab after
    USB, call it Update. And it should have Omarkable section, showing what you now show on General, and
    Omarchy section, showing current status and options / buttons to check/run the main system software
    piece too"). The omarkable section is the block General had (version, channel, last check, Check for
    updates, Update now opening the update menu, Roll back when there is a version to go back to, the
    daily check); the Omarchy section reads upstream's own commands and log and runs upstream's own update."""

    def setUp(self):
        self.src = grid_source()

    def test_general_no_longer_has_the_update_block(self):
        general = grid_method(self.src, "build_general")
        self.assertNotIn("updates_rows", general)
        self.assertNotIn("omarkable-update", general)
        self.assertNotIn("def updates_rows(self", self.src)

    def test_omarkable_section(self):
        up = grid_method(self.src, "build_update")
        self.assertIn('self.section(box, "omarkable")', up)
        self.assertIn('self.section(box, "Omarchy")', up)
        self.assertLess(up.index('"omarkable"'), up.index('"Omarchy"'))
        rows = grid_method(self.src, "omk_update_rows")
        for need in ('"  Check for updates"', '"Update now"', '["omarkable-update", "tui"]',
                     '["omarkable-update", "tui", "rollback"]', 'st.get("rollback")', '"Daily check"',
                     "omk_update_status()", "omk_update_text(st)"):
            self.assertIn(need, rows)
        # The check runs the one sudo rule without the PIN (31-omarkable-update), off the GTK thread.
        check = grid_method(self.src, "omk_check")
        self.assertIn('["sudo", "-n", "/usr/local/bin/omarkable-update", "check"]', check)
        self.assertIn("run_bg(", check)
        # The daily check through the root helper's fixed verb, never a free command line.
        self.assertIn('root("update-auto", v', grid_method(self.src, "omk_auto"))

    def test_omarkable_text(self):
        f = grid_ns("omk_update_text", "omk_version_short")["omk_update_text"]
        ver, seen = f({"installed": "v1.0.9-abcdef0", "channel": "main", "last_check": "2026-12-27T18:01:02Z",
                       "last_result": "current"})
        self.assertEqual(ver, "omarkable 1.0.9, channel main")
        self.assertEqual(seen, "up to date (checked 2026-12-27 18:01 UTC)")
        _, seen = f({"installed": "v1.0.9-abcdef0", "last_check": "2026-12-27T18:01:02Z",
                     "last_result": "available", "available": "v1.0.12-1234567"})
        self.assertEqual(seen, "omarkable 1.0.12 is available (checked 2026-12-27 18:01 UTC)")
        ver, seen = f({})
        self.assertEqual((ver, seen), ("version unknown, channel main", "never checked"))
        # The short display: the build number only; the hash and -dirty stay in the Details row.
        short = grid_ns("omk_version_short")["omk_version_short"]
        self.assertEqual(short("v1.0.870-f1c823b"), "1.0.870")
        self.assertEqual(short("v1.0.613-0abcdef-dirty"), "1.0.613")
        self.assertEqual(short("weird"), "weird")
        self.assertEqual(short(""), "")
        rows = grid_method(self.src, "omk_update_rows")
        self.assertIn('"Details"', rows)
        self.assertIn('"Roll back to " + omk_version_short(st["rollback"])', rows)

    def test_omarchy_section_runs_upstreams_update(self):
        rows = grid_method(self.src, "omarchy_rows")
        for need in ("omarchy_status()", '"Last update"', '"Last check"', '"  Check"', '"Update Omarchy"',
                     "self.tool(OMARCHY_UPDATE_CMD)", "OMARCHY_NOTE"):
            self.assertIn(need, rows)
        ns = grid_ns()
        # upstream's own Update > Omarchy action (omarchy-menu.jsonc "update.omarchy"; test-update.sh
        # compares it with the pinned submodule), in upstream's light floating terminal
        self.assertEqual(ns["OMARCHY_UPDATE_CMD"], ["omarchy-launch-floating-terminal-with-presentation", "omarchy-update"])
        self.assertIn("take a while on the tablet", ns["OMARCHY_NOTE"])
        check = grid_method(self.src, "omarchy_check_now")
        self.assertIn("threading.Thread(", check)  # the network check never blocks the screen

    def test_omarchy_status_reads_upstreams_commands(self):
        f = grid_ns("omarchy_status", "last_system_update")["omarchy_status"]
        seen = []

        class P:
            def __init__(self, rc, out):
                self.returncode, self.stdout = rc, out

        def run(argv, **_kw):
            seen.append(argv[0])
            return {"omarchy-version": P(0, "4.6.3-1\n"), "omarchy-version-channel": P(0, "stable\n")}[argv[0]]
        st = f(run=run, pacman_log="/nonexistent")
        self.assertEqual(seen, ["omarchy-version", "omarchy-version-channel"])
        self.assertEqual((st["version"], st["channel"], st["last_update"]), ("4.6.3-1", "stable", ""))

    def test_last_system_update_from_pacmans_log(self):
        f = grid_ns("last_system_update")["last_system_update"]
        with tempfile.TemporaryDirectory() as d:
            log = os.path.join(d, "pacman.log")
            with open(log, "w") as fh:
                fh.write("[2026-12-20T10:00:00+0000] [PACMAN] starting full system upgrade\n"
                         "[2026-12-26T05:23:56+0000] [PACMAN] starting full system upgrade\n"
                         "[2026-12-26T05:24:10+0000] [ALPM] upgraded zathura (0.5.8-1 -> 0.5.9-1)\n"
                         "[2026-12-27T09:00:00+0000] [PACMAN] Running 'pacman -S --needed foot'\n")
            old_tz = os.environ.get("TZ")
            os.environ["TZ"] = "UTC"
            time.tzset()
            try:
                self.assertEqual(f(log), "2026-12-26 05:23")
            finally:
                if old_tz is None:
                    os.environ.pop("TZ", None)
                else:
                    os.environ["TZ"] = old_tz
                time.tzset()
            with open(log, "w") as fh:
                fh.write("[2026-12-27T09:00:00+0000] [PACMAN] Running 'pacman -S foot'\n")
            self.assertEqual(f(log), "")
        self.assertEqual(f(os.path.join("/nonexistent", "pacman.log")), "")

    def test_omarchy_check_uses_upstreams_check(self):
        ns = grid_ns("omarchy_check", "omarchy_check_text")
        check, text = ns["omarchy_check"], ns["omarchy_check_text"]

        class P:
            def __init__(self, rc, out=""):
                self.returncode, self.stdout = rc, out

        def runner(avail, pending):
            calls = []

            def run(argv, **kw):
                calls.append((argv, kw.get("env") or {}))
                return avail if argv[0] == "omarchy-update-available" else pending
            return run, calls
        run, calls = runner(P(0, "omarchy 4.6.3-1 -> 4.6.4-1\n"), P(0, "a 1 -> 2\nb 1 -> 2\nomarchy 4.6.3-1 -> 4.6.4-1\n"))
        c = check(run=run, which=lambda n: "/usr/bin/" + n, env={"PATH": "/usr/bin"})
        self.assertEqual([a[0][0] for a in calls], ["omarchy-update-available", "checkupdates"])
        self.assertEqual(calls[0][1].get("OMARCHY_PATH"), "/usr/share/omarchy")  # upstream's check needs it
        self.assertEqual((c["result"], c["omarchy"], c["pending"]), ("available", "omarchy 4.6.3-1 -> 4.6.4-1", 3))
        self.assertIn("omarchy 4.6.3-1 -> 4.6.4-1 is available", text(c))
        self.assertIn("3 packages to update", text(c))
        run, calls = runner(P(1, "Omarchy is up to date\n"), P(2))
        c = check(run=run, which=lambda n: "/usr/bin/" + n, env={})
        self.assertEqual((c["result"], c["pending"]), ("current", 0))
        self.assertIn("Omarchy is up to date", text(c))
        self.assertIn("no package updates", text(c))
        run, calls = runner(P(2), P(1))
        c = check(run=run, which=lambda n: None, env={})
        self.assertEqual([a[0][0] for a in calls], ["omarchy-update-available"])  # no checkupdates: no count
        self.assertEqual((c["result"], c["pending"]), ("failed", None))
        self.assertIn("the check failed", text(c))
        self.assertEqual(text({}), "never checked")

    def test_settings_update_opens_the_tab(self):
        ns = grid_ns("cli_page", "page_route")
        page, route = ns["cli_page"], ns["page_route"]
        self.assertEqual(page(["settings", "update"]), "update")
        self.assertEqual(page(["update"]), "update")
        self.assertEqual(page(["settings", "network"]), "wifi")
        self.assertEqual(page(["settings", "display"]), "power")
        self.assertEqual(page(["settings"]), "settings")
        self.assertEqual(page([]), "apps")
        self.assertIsNone(page(["settings", "bogus"]))
        self.assertIsNone(page(["bogus"]))
        self.assertEqual(route("update", "settings", "update"), ("close", None))
        self.assertEqual(route("update", "settings", "general"), ("show", "update"))
        self.assertEqual(route("update", None, "general"), ("show", "update"))
        show = grid_method(self.src, "show")
        self.assertIn("dict(PAGE_TABS)", show)
        self.assertIn("dict(PAGE_TABS)", grid_method(self.src, "command"))
        self.assertIn('MODE = "apps" if DAEMON else cli_page(sys.argv[1:])', self.src)


class SettingsTabs(unittest.TestCase):
    """Settings' tabs: Display & power, Network, USB, General (the operator, 2026-12-25: "In
    settings we had general. Display. And we should have tab for network / WiFi maybe. And under
    WiFi setting for wake on lan on / off for users"). Network holds Wi-Fi (On, Off, the networks and
    joining one, as the separate Wi-Fi page did) and Wake on LAN. USB has its own tab with a plain
    explanation (the operator, 2026-12-26: "the Drive mode and selecting drive size, needs a bit more
    explanation, I have no idea what that is or does, and I wonder if it should go into its own
    tab?")."""

    def setUp(self):
        self.src = grid_source()

    def test_tabs_in_order(self):
        # Bluetooth (2026-12-26: "a tab in settings probably") and USB (2026-12-26: "should it go into
        # its own tab?") are tabs of their own, between Network and General.
        # General first (the operator, 2026-12-27: "the tabs at the top should be: General, Display &
        # power, Network, Bluetooth, USB"), and Settings opens on it; the battery item still opens
        # Display & power and the Wi-Fi item Network (PageTabs).
        ns = grid_ns()
        # Update last, after USB (the operator, 2026-12-27: "In Settings -> Updates should be it's own tab
        # after USB, call it Update").
        self.assertEqual(ns["SETTINGS_TABS"], [("general", "General"), ("display", "Display & power"),
                                               ("network", "Network"), ("bluetooth", "Bluetooth"), ("usb", "USB"),
                                               ("update", "Update")])
        body = grid_method(self.src, "build_settings")
        self.assertIn('tab = getattr(self, "settings_tab", "general")', body)
        self.assertIn('tab = self.settings_tab = "general"', body)
        self.assertNotIn('"settings_tab", "display")', self.src)
        self.assertIn("for key, label in SETTINGS_TABS:", body)
        self.assertIn('"network": self.build_network', body)
        self.assertIn('"bluetooth": self.build_bluetooth', body)
        self.assertIn('"usb": self.build_usb', body)
        self.assertIn('"general": self.build_general', body)
        self.assertIn('"update": self.build_update', body)

    def test_usb_has_its_own_tab_with_an_explanation(self):
        usb = grid_method(self.src, "build_usb")
        self.assertIn("self.usb_rows(box)", usb)
        self.assertIn("USB_NOTE", usb)
        for other in ("build_general", "build_network", "build_display"):
            self.assertNotIn("usb_rows", grid_method(self.src, other))
        # The explanation says what Drive does, what the size is and that the network link comes back
        # by itself after 120 s unless Keep is tapped (docs/guide/usb.md), in plain words.
        note = grid_ns()["USB_NOTE"]
        for words in ("Drive", "USB drive", "copy files", "size", "120 seconds", "Keep"):
            self.assertIn(words, note)
        self.assertLess(len(note.split(". ")), 5)  # a few sentences, not a manual
        rows = grid_method(self.src, "usb_rows")
        self.assertIn('self.row(box, "Mode"', rows)    # the tab is USB, its first row the mode
        self.assertNotIn('self.row(box, "USB"', rows)
    def test_bluetooth_tab(self):
        bt = grid_method(self.src, "build_bluetooth")
        self.assertIn('self.row(box, "Bluetooth"', bt)
        self.assertIn("self.bt_power(v)", bt)                 # On and Off
        self.assertIn('self.row(box, "Devices"', bt)
        self.assertIn("self.bt_scan(", bt)
        self.assertLess(bt.index('"Bluetooth"'), bt.index('"Devices"'))
        # everything goes through omarkable-bt --json (light mode: the reMarkable's bluetoothd; full
        # mode: this root's own BlueZ), and pairing streams its events (the passkey to type)
        self.assertIn('BT_CLI = ["omarkable-bt", "--json"]', self.src)
        for verb in ('"status"', '"scan"', '"pair"', '"connect"', '"disconnect"', '"forget"', '"on"', '"off"'):
            self.assertIn(verb, self.src)
        self.assertIn("def bt_pair(", self.src)
        self.assertIn("bufsize=1", grid_method(self.src, "bt_pair"))   # line by line, not at the end
        self.assertIn("passkey", grid_method(self.src, "bt_event"))
        # forget asks for a second tap, like the power buttons
        self.assertIn("Tap again", grid_method(self.src, "bt_forget"))

    def test_bluetooth_rows(self):
        rows = grid_ns("bt_rows")["bt_rows"]
        devs = [{"address": "aa:bb:cc:dd:ee:02", "name": "Mouse", "kind": "mouse", "paired": False, "connected": False, "rssi": -60},
                {"address": "aa:bb:cc:dd:ee:01", "name": "Keys", "kind": "keyboard", "paired": True, "connected": True},
                {"address": "aa:bb:cc:dd:ee:03", "name": "", "kind": "other", "paired": False, "connected": False, "rssi": -40},
                {"address": "aa:bb:cc:dd:ee:04", "name": "Old", "kind": "keyboard", "paired": True, "connected": False}]
        r = rows(devs)
        # paired first (connected before not), then the nearby ones; unnamed devices are not listed
        self.assertEqual([x["address"][-2:] for x in r], ["01", "04", "02"])
        self.assertEqual([x["actions"] for x in r], [["disconnect", "forget"], ["connect", "forget"], ["pair"]])
        self.assertIn("connected", r[0]["text"])
        self.assertEqual(rows([]), [])

    def test_bluetooth_call_opens_the_bluetooth_tab(self):
        route = grid_ns("page_route")["page_route"]
        self.assertEqual(route("bluetooth", None, "display"), ("show", "bluetooth"))
        self.assertEqual(route("bluetooth", "settings", "bluetooth"), ("close", None))
        self.assertEqual(grid_ns("cli_page")["cli_page"](["bluetooth"]), "bluetooth")
        self.assertIn('if msg not in ("apps", "settings") + tuple(dict(PAGE_TABS)):', grid_method(self.src, "command"))
        self.assertIn(("bluetooth", "bluetooth"), grid_ns()["PAGE_TABS"])

    def test_wifi_moved_to_network(self):
        network = grid_method(self.src, "build_network")
        general = grid_method(self.src, "build_general")
        self.assertIn('self.row(box, "Wi-Fi"', network)
        self.assertIn("self.wifi_power(v)", network)         # On and Off
        self.assertIn("self.wifi_status()", network)
        self.assertIn("self.wifi_scan(", network)             # the network list, in the tab itself
        self.assertIn('self.row(box, "Networks"', network)
        for gone in ("Wi-Fi", "wifi", "wake-net"):
            self.assertNotIn(gone, general)
        self.assertNotIn("usb_rows", general)                # USB has its own tab
        self.assertNotIn("usb_rows", network)
        # Wake on LAN sits under Wi-Fi, above the list (which can be long)
        self.assertLess(network.index('"Wi-Fi"'), network.index('"Wake on LAN"'))
        self.assertLess(network.index('"Wake on LAN"'), network.index('"Networks"'))
        # the old page is gone; its connect flow lives on in the tab
        self.assertNotIn("def build_wifi(", self.src)
        for kept in ('root("wifi", "list"', 'root("wifi", "connect", n["ssid"], stdin=psk + "\\n"',
                     "pw.set_visibility(False)", '["omarkable-osk", "toggle"]', '"Connect"', '"Show"', '"Cancel"'):
            self.assertIn(kept, self.src)

    def test_wifi_call_opens_the_network_tab(self):
        route = grid_ns("page_route")["page_route"]
        self.assertEqual(route("wifi", None, "display"), ("show", "network"))       # hidden: open on Network
        self.assertEqual(route("wifi", "settings", "general"), ("show", "network"))  # another tab: switch
        self.assertEqual(route("wifi", "settings", "network"), ("close", None))     # a second tap closes
        self.assertEqual(route("wifi", "apps", "network"), ("show", "network"))
        self.assertEqual(route("settings", "settings", "network"), ("close", None))
        self.assertEqual(route("settings", None, "network"), ("show", None))        # the last tab again
        self.assertEqual(route("settings", "apps", "display"), ("show", None))
        self.assertEqual(route("apps", "apps", "display"), ("close", None))
        self.assertEqual(route("apps", "settings", "display"), ("show", None))
        self.assertIn("page_route(msg, self.mode if self.visible else None", grid_method(self.src, "command"))
        show = grid_method(self.src, "show")
        self.assertIn('if mode == "wifi":', show)
        self.assertIn('self.settings_tab, mode = "network", "settings"', show)

    def test_battery_item_opens_display_and_power(self):
        # Light mode's battery status item opened Settings on whatever tab was used last (the
        # operator, 2026-12-26): it opens the power page, Settings' Display & power tab.
        with open(os.path.join(REPO, "rootfs", "config", "omarchy", "shell-fallbacks.json")) as f:
            fb = json.load(f)["omarchy.power"]["fallback"]
        self.assertEqual(fb["id"], "omarkable-battery")
        self.assertEqual(fb["onClick"], "omarkable-grid power")
        ns = grid_ns("page_route")
        route = ns["page_route"]
        self.assertEqual(route("power", None, "network"), ("show", "display"))      # hidden: Display & power
        self.assertEqual(route("power", "settings", "general"), ("show", "display"))  # another tab: switch
        self.assertEqual(route("power", "settings", "display"), ("close", None))     # a second tap closes
        self.assertEqual(route("power", "apps", "display"), ("show", "display"))
        self.assertEqual(route("wifi", "settings", "display"), ("show", "network"))
        page = grid_ns("cli_page")["cli_page"]
        self.assertEqual((page(["power"]), page(["wifi"])), ("power", "wifi"))
        self.assertIn('if msg not in ("apps", "settings") + tuple(dict(PAGE_TABS)):', grid_method(self.src, "command"))
        show = grid_method(self.src, "show")
        self.assertIn('elif mode == "power":', show)
        self.assertIn('self.settings_tab, mode = "display", "settings"', show)
        # Escape leaves the password prompt for the list, otherwise closes
        self.assertIn("self.wifi_cancel()", grid_method(self.src, "on_key"))

    def test_wake_on_lan_row(self):
        row = grid_ns("wake_lan_row")["wake_lan_row"]
        self.assertEqual(row(True, {}, {}), (True, "off", ""))                            # off by default
        self.assertEqual(row(True, {}, {"OMK_WAKE_NET": "on"}), (True, "on", ""))
        self.assertEqual(row(True, {"wake_net": "off"}, {"OMK_WAKE_NET": "on"}), (True, "off", ""))  # the daemon's word
        self.assertEqual(row(True, {"wake_net": "bogus"}, {}), (True, "off", ""))
        self.assertEqual(row(False, {"wake_net": "on"}, {"OMK_WAKE_NET": "on"}), (False, "off", "Needs full mode"))
        sens, cur, note = row(True, {"wake_net": "off", "wake_net_now": "held (stay-awake until 18:00)"}, {})
        self.assertEqual((sens, cur), (True, "off"))
        self.assertIn("On for now", note)
        self.assertEqual(grid_ns()["WAKE_LAN_NOTE"], "Wake the sleeping tablet from another computer over Wi-Fi. "
                                                     "Uses a little more battery while asleep.")
        network = grid_method(self.src, "build_network")
        self.assertIn("b.set_sensitive(sens)", network)  # light mode: shown, disabled
        self.assertIn("WAKE_LAN_NOTE", network)

    def test_tabs_keep_clear_of_the_page(self):
        # The scrolled page began flush under the tab buttons, so a scrolled row ran into them. The
        # page's viewport now starts TAB_GAP below the header (level with the scroll column's Up
        # button), and the first row stays where it was (14 px under the header).
        gap = grid_ns()["TAB_GAP"]
        self.assertGreaterEqual(gap, 6)
        body = grid_method(self.src, "build_settings")
        self.assertIn("sw.set_margin_top(TAB_GAP)", body)
        self.assertIn("box.set_margin_top(14 - TAB_GAP)", body)
        self.assertIn("col.set_margin_top(%d)" % gap, grid_method(self.src, "scrolled"))

    def test_header_fits_portrait_at_large(self):
        # Portrait at Large is 810 logical px wide. JetBrains Mono advances 0.6 em; each button got
        # 3 to 5 px more than this estimate on the panel (p7 screenshots), so 6 px are added per button.
        css = re.search(r'CSS = b"""(.*?)"""', self.src, re.S).group(1)

        def px(sel, prop):
            return int(re.search(re.escape(sel) + r" \{[^}]*?" + prop, css).group(1))
        seg_font, seg_pad = px(".seg", r"font-size: (\d+)px"), px(".seg", r"padding: 0 (\d+)px")
        seg_gap = px(".seg", r"margin-right: (\d+)px")
        tab_pad = px(".tab", r"padding: 0 (\d+)px")  # the tabs: a narrower padding than other buttons (six tabs)
        self.assertIn('ctx.add_class("tab")', grid_method(self.src, "build_settings"))
        title = 0.6 * px(".title", r"font-size: (\d+)px") * len("Settings")
        tabs = sum(0.6 * seg_font * len(lab) + 2 * tab_pad + 4 + 6 + seg_gap for _, lab in grid_ns()["SETTINGS_TABS"])
        close = px(".headbtn", r"min-width: (\d+)px") + 4
        # header margins 28 and 12, spacing 16 between its three children, the title's 8 and the tabs' 24 padding
        need = 28 + (title + 16) + 16 + (24 + tabs + 24) + 16 + close + 12
        # Six tabs (Bluetooth, USB and Update joined) fit beside the title in landscape at Large (1080 logical
        # px); in portrait (810 at Large) they get a line of their own under the title, which must hold them.
        self.assertLess(need, 1080, need)
        self.assertGreater(need, 810, "the tabs fit portrait at Large again: tighten this test")
        self.assertLess(36 + tabs + 12, 810, tabs)
        # and a header that does not fit anyway (a bigger font) puts the tabs on a line of their own
        body = grid_method(self.src, "build_settings")
        self.assertIn("h.get_preferred_width()[1] > self.page_width()", body)

    def test_network_list_kept_between_rebuilds(self):
        # A tap on a row rebuilds the tab; the list (a scan takes about 4 s) is kept for WIFI_KEEP s.
        self.assertGreaterEqual(grid_ns()["WIFI_KEEP"], 10)
        scan = grid_method(self.src, "wifi_scan")
        self.assertIn("WIFI_KEEP", scan)
        self.assertIn("self.wifi_scanning", scan)  # one scan at a time


# ---------------------------------------------------------------- Wake from the network
WAKENET = os.path.join(REPO, "rootfs", "bin", "omarkable-wakenet")
SETTINGS_ROOT = os.path.join(REPO, "rootfs", "bin", "omarkable-settings-root")
WAKE_TOOL = os.path.join(REPO, "tools", "wake-tablet.sh")


def fake_mac():
    """A MAC address built at run time: no address literal in the repository (the leak scan treats
    every MAC as private)."""
    return ":".join("%02x" % b for b in (0x02, 0x6f, 0x6d, 0x6b, 0x10, 0x2a))


def mac_bytes(mac):
    return bytes(int(x, 16) for x in mac.split(":"))


class UsbDriveSize(unittest.TestCase):
    """Settings > USB with a drive (the owner, 2026-12-28: "Drive size does not show back up when I am
    back on Network ... how can I re-select large size?"): Change size shows the sizes again with the
    drive's own marked, a larger size grows it keeping its files, a smaller one only when they fit
    (else the page says how much they use), Remove drive needs a second tap naming the files, and
    Open folder opens ~/Drive in Omarchy's file manager in every mode."""

    @classmethod
    def setUpClass(cls):
        cls.src = grid_source()
        cls.ns = grid_ns("usb_size_label", "usb_files_text", "usb_up_to", "usb_size_choices",
                         "usb_resize_plan", "usb_remove_text", "usb_open_argv")

    def status(self, cur=64, files=1, hidden=0, used=1, room=18432, sizes=None, mode="network"):
        if sizes is None:
            sizes = [(1024, True, True), (4096, True, True), (8192, True, True), (16384, True, True)]
        return {"mode": mode, "room_mb": room,
                "drive": {"exists": True, "size_mb": cur, "files": files, "hidden": hidden, "used_mb": used,
                          "path": "/home/omk/Drive", "where": "data", "fs": "exfat"},
                "sizes": [{"mb": mb, "fits": True, "resize": rs, "files_fit": ff} for mb, rs, ff in sizes]}

    def test_the_drives_own_size_is_marked_and_larger_sizes_offered(self):
        ch = self.ns["usb_size_choices"](self.status())
        self.assertEqual(ch[0], (64, True, False))          # the owner's 64 MB drive, marked, not a choice
        self.assertEqual([c for c in ch if c[2]], [(1024, False, True), (4096, False, True), (8192, False, True), (16384, False, True)])
        no_room = self.status(sizes=[(1024, True, True), (4096, True, True), (8192, False, True), (16384, False, True)])
        self.assertEqual([mb for mb, _on, tap in self.ns["usb_size_choices"](no_room) if tap], [1024, 4096])

    def test_grow_says_what_happens(self):
        ok, text = self.ns["usb_resize_plan"](self.status(), 8192)
        self.assertTrue(ok)
        for words in ("64 MB", "8 GB", "1 file", "copied", "checked", "old drive is deleted"):
            self.assertIn(words, text)

    def test_shrink_only_when_the_files_fit(self):
        u = self.status(cur=8192, files=12, hidden=2, used=3000,
                        sizes=[(1024, False, False), (4096, True, True), (8192, False, True), (16384, True, True)])
        ch = dict((mb, tap) for mb, _on, tap in self.ns["usb_size_choices"](u))
        self.assertTrue(ch[1024])                            # tappable, to say why not
        ok, text = self.ns["usb_resize_plan"](u, 1024)
        self.assertFalse(ok)
        self.assertIn("3000 MB", text)
        self.assertIn("remove or move", text)
        ok, text = self.ns["usb_resize_plan"](u, 4096)
        self.assertTrue(ok)
        self.assertIn("frees 4 GB", text)
        self.assertIn("12 files", text)

    def test_remove_names_the_files(self):
        t = self.ns["usb_remove_text"](self.status(files=3, hidden=2))
        self.assertIn("3 files", t)
        self.assertIn("cannot be recovered", t)
        self.assertIn("hidden", t)

    def test_labels(self):
        self.assertEqual(self.ns["usb_size_label"](8192), "8 GB")
        self.assertEqual(self.ns["usb_size_label"](64), "64 MB")
        self.assertEqual(self.ns["usb_up_to"](18432), "18 GB")
        self.assertEqual(self.ns["usb_files_text"](1), "1 file")

    def test_open_folder_uses_omarchys_file_manager(self):
        f = self.ns["usb_open_argv"]
        self.assertEqual(f("/home/omk/Drive", lambda n: n == "folio"), ["uwsm-app", "--", "folio", "/home/omk/Drive"])
        self.assertEqual(f("/home/omk/Drive", lambda n: n == "yazi"), ["xdg-terminal-exec", "yazi", "/home/omk/Drive"])
        self.assertEqual(f("/home/omk/Drive", lambda n: False), ["xdg-open", "/home/omk/Drive"])

    def test_the_rows_call_the_helper(self):
        rows = grid_method(self.src, "usb_drive_rows")
        for words in ('"Change size"', '"Remove drive"', '"Open folder"', "usb_size_choices(u)", "usb_resize_plan(u,"):
            self.assertIn(words, rows)
        # Open folder in every mode: made before the Drive and reMarkable files branch returns.
        self.assertLess(rows.index('"Open folder"'), rows.index('if mode != "network"'))
        self.assertIn('"drive-resize", str(mb), "--yes"', grid_method(self.src, "usb_resize"))
        self.assertIn('"drive-remove", "--yes"', grid_method(self.src, "usb_remove"))
        self.assertIn("usb_drive_rows(box, u, mode, note)", grid_method(self.src, "usb_rows"))


class WakeNetDaemon(unittest.TestCase):
    """omarkable-display arms Wake-on-WLAN right before each suspend and disarms it after the wake
    ("Can't wake via WiFi?", the operator, 2026-12-25): off by default for users (it costs sleep
    power), on with Settings > Network > Wake on LAN, and on by itself while an agent's
    stay-awake hold is set, so a dev tablet that sleeps anyway (the power key) answers the network."""

    def setUp(self):
        import tempfile
        self.d = tempfile.mkdtemp(prefix="omk-wakenet-")
        self.log = os.path.join(self.d, "root-helper.log")
        self.saved = (D.STATE_CONF, D.STATEF, D.CTL, D.PANEL_STATUS, D.ROOT_HELPER, D.LOG, D.STAY_AWAKE,
                      D.WAKE_LOCKS, D.sleep_supported, os.environ.get("PATH"))
        D.STATE_CONF = os.path.join(self.d, "session.conf")
        D.STATEF = os.path.join(self.d, "display.json")
        D.CTL = os.path.join(self.d, "no-bridge.ctl")
        D.PANEL_STATUS = os.path.join(self.d, "no-panel.status")
        D.LOG = os.path.join(self.d, "display.log")
        D.STAY_AWAKE = os.path.join(self.d, "stay-awake")
        D.WAKE_LOCKS = os.path.join(self.d, "wake_lock")
        D.sleep_supported = lambda: True
        # The root helper: logs its arguments; `wakenet arm` fails when the file arm-fails exists.
        helper = os.path.join(self.d, "settings-root")
        with open(helper, "w") as f:
            f.write("#!/bin/sh\necho \"$*\" >> %s\n"
                    "if [ \"$1 $2\" = \"wakenet arm\" ] && [ -e %s/arm-fails ]; then echo 'no Wi-Fi' >&2; exit 3; fi\n"
                    "case \"$1\" in suspend) echo '{\"slept_s\": 1}';; wakenet) echo '{\"ok\": true}';; esac\n"
                    % (self.log, self.d))
        os.chmod(helper, 0o755)
        D.ROOT_HELPER = [helper]
        # do_sleep draws the sleep screen and starts the lock screen: harmless fakes.
        bindir = os.path.join(self.d, "bin")
        os.makedirs(bindir)
        for name in ("omarkable-grid", "omarkable-lock"):
            with open(os.path.join(bindir, name), "w") as f:
                f.write("#!/bin/sh\nexit 0\n")
            os.chmod(os.path.join(bindir, name), 0o755)
        os.environ["PATH"] = bindir + os.pathsep + os.environ.get("PATH", "")

    def tearDown(self):
        import shutil
        (D.STATE_CONF, D.STATEF, D.CTL, D.PANEL_STATUS, D.ROOT_HELPER, D.LOG, D.STAY_AWAKE, D.WAKE_LOCKS,
         D.sleep_supported, path) = self.saved
        os.environ["PATH"] = path or ""
        shutil.rmtree(self.d, ignore_errors=True)

    def daemon(self, conf=""):
        with open(D.STATE_CONF, "w") as f:
            f.write(conf)
        dm = D.Daemon.__new__(D.Daemon)
        dm.conf = D.read_conf()
        dm.sway = FakeSway()
        dm.timers = {}
        dm.sensor = dm.fake = None
        dm.keyboard = False
        dm.orient = "landscape"
        dm.zones = dm.overlay = None
        dm.last_sleep = {}
        dm.sleeping = False
        dm.woke_at = -100.0
        dm.idle_proc = None
        return dm

    def calls(self):
        # The sleep's panel-hold off and restore (Power R3) are device/tests/test-power-quickwins.py's.
        try:
            with open(self.log) as f:
                return [ln.strip() for ln in f if ln.strip() and not ln.startswith("panel-hold ")]
        except OSError:
            return []

    def test_off_by_default(self):
        self.assertEqual(D.DEFAULTS["OMK_WAKE_NET"], "off")
        self.assertEqual(D.wake_net_reason(D.read_conf(os.path.join(self.d, "none.conf")), ""), "")

    def test_reasons(self):
        self.assertEqual(D.wake_net_reason({"OMK_WAKE_NET": "on"}, ""), "setting")
        self.assertEqual(D.wake_net_reason({"OMK_WAKE_NET": "off"}, "stay-awake until 18:00"),
                         "held (stay-awake until 18:00)")
        self.assertEqual(D.wake_net_reason({"OMK_WAKE_NET": "on"}, "wake lock omk-agent-x"), "setting")
        self.assertEqual(D.wake_net_reason({"OMK_WAKE_NET": "garbage"}, ""), "")

    def test_the_setting_is_saved_through_the_root_helper(self):
        dm = self.daemon()
        self.assertIsNone(dm.command("wake-net on"))
        for _ in range(50):  # the save runs in the background
            if self.calls():
                break
            import time
            time.sleep(0.1)
        self.assertEqual(self.calls(), ["set OMK_WAKE_NET on"])
        self.assertEqual(dm.state()["wake_net"], "on")
        self.assertEqual(dm.command("wake-net maybe"), "wake-net: on or off")
        self.assertEqual(D.SAVE_KEYS["wake-net"], "OMK_WAKE_NET")

    def test_state_says_when_a_hold_turns_it_on(self):
        dm = self.daemon("OMK_WAKE_NET=off\n")
        self.assertEqual(dm.state()["wake_net"], "off")
        self.assertEqual(dm.state()["wake_net_now"], "")
        with open(D.STAY_AWAKE, "w") as f:
            f.write("%d\n" % (__import__("time").time() + 3600))
        self.assertTrue(dm.state()["wake_net_now"].startswith("held (stay-awake until"))

    def test_off_sleeps_without_arming(self):
        dm = self.daemon("OMK_WAKE_NET=off\n")
        self.assertIsNone(dm.command("power-key"))
        self.assertEqual(self.calls(), ["suspend --abortable --owner"])
        self.assertEqual(dm.last_sleep["wake_net"], "off")

    def test_on_arms_right_before_the_suspend_and_disarms_after(self):
        dm = self.daemon("OMK_WAKE_NET=on\n")
        self.assertIsNone(dm.command("power-key"))
        self.assertEqual(self.calls(), ["wakenet arm", "suspend --abortable --owner", "wakenet disarm"])
        self.assertEqual(dm.last_sleep["wake_net"], "armed (setting)")
        with open(D.LOG) as f:
            log = f.read()
        self.assertIn("wake-net armed (setting)", log)
        self.assertIn("wake-net disarmed", log)

    def test_a_held_tablet_put_to_sleep_by_the_power_key_is_armed(self):
        dm = self.daemon("OMK_WAKE_NET=off\n")
        with open(D.STAY_AWAKE, "w") as f:
            f.write("%d\n" % (__import__("time").time() + 3600))
        self.assertTrue(dm.command("sleep").startswith("held: "))  # idle sleep stays held
        self.assertEqual(self.calls(), [])
        self.assertIsNone(dm.command("power-key"))
        self.assertEqual(self.calls(), ["wakenet arm", "suspend --abortable --owner", "wakenet disarm"])
        self.assertTrue(dm.last_sleep["wake_net"].startswith("armed (held (stay-awake until"))

    def test_an_arm_failure_still_sleeps(self):
        open(os.path.join(self.d, "arm-fails"), "w").close()
        dm = self.daemon("OMK_WAKE_NET=on\n")
        self.assertIsNone(dm.command("power-key"))
        self.assertEqual(self.calls()[:2], ["wakenet arm", "suspend --abortable --owner"])
        self.assertIn("wakenet disarm", self.calls())  # undo whatever part of arm did happen
        self.assertTrue(dm.last_sleep["wake_net"].startswith("arm failed"))
        self.assertIn("no Wi-Fi", dm.last_sleep["wake_net"])


class WakeNetHelper(unittest.TestCase):
    """rootfs/bin/omarkable-wakenet (root, through omarkable-settings-root) against a fake sysfs and a
    fake iw: arm enables the magic packet on the Wi-Fi phy and the SDIO host's power/wakeup, disarm
    puts back exactly what it changed and names the interrupt that woke the tablet."""

    HOST = "30b50000.mmc"

    def setUp(self):
        import tempfile
        self.d = tempfile.mkdtemp(prefix="omk-wakenet-helper-")
        self.sys = os.path.join(self.d, "sys")
        self.proc = os.path.join(self.d, "proc")
        host = os.path.join(self.sys, "devices", "platform", "soc", self.HOST)
        func = os.path.join(host, "mmc_host", "mmc1", "mmc1:0001", "mmc1:0001:1")
        os.makedirs(os.path.join(host, "power"))
        os.makedirs(func)
        self.wakeup = os.path.join(host, "power", "wakeup")
        self.put(self.wakeup, "disabled\n")
        net = os.path.join(self.sys, "class", "net", "wlan0")
        os.makedirs(os.path.join(net, "phy80211"))
        self.put(os.path.join(net, "phy80211", "name"), "mwiphy0\n")
        self.put(os.path.join(net, "address"), fake_mac() + "\n")
        os.symlink(os.path.relpath(func, net), os.path.join(net, "device"))
        os.makedirs(os.path.join(self.sys, "class", "net", "lo"))
        os.makedirs(os.path.join(self.sys, "power"))
        self.put(os.path.join(self.sys, "power", "pm_wakeup_irq"), "60\n")
        os.makedirs(self.proc)
        self.put(os.path.join(self.proc, "interrupts"),
                 "           CPU0       CPU1\n 21:          3          0     GICv3  51 Level     30370000.snvs:snvs-rtc-lp\n"
                 " 60:       1234          0     GICv3  55 Level     %s\n" % self.HOST)
        # fake iw: WoWLAN state in a file, every call logged
        self.iwstate = os.path.join(self.d, "iw.state")
        self.iwlog = os.path.join(self.d, "iw.log")
        self.iw = os.path.join(self.d, "iw")
        self.put(self.iw, "\n".join([
            "#!%s" % sys.executable,
            "import os, sys",
            "a = sys.argv[1:]",
            "open(%r, 'a').write(' '.join(a) + '\\n')" % self.iwlog,
            "st = %r" % self.iwstate,
            "cur = open(st).read().split() if os.path.exists(st) else []",
            "if os.path.exists(st + '.refuse') and 'enable' in a: sys.exit('command failed: Operation not supported (-95)')",
            "if a[:1] == ['phy'] and a[2:4] == ['wowlan', 'show']:",
            "    print('WoWLAN is enabled:' if cur else 'WoWLAN is disabled.')",
            "    for t in cur: print(' * wake up on ' + t.replace('-', ' '))",
            "elif a[:1] == ['phy'] and a[2:4] == ['wowlan', 'enable']: open(st, 'w').write(' '.join(a[4:]))",
            "elif a[:1] == ['phy'] and a[2:4] == ['wowlan', 'disable']: open(st, 'w').write('')",
            "elif a[:1] == ['dev'] and a[2:3] == ['link']: print('Connected to (hidden) (on wlan0)')",
            "else: sys.exit('fake iw: unknown ' + ' '.join(a))",
            ""]))
        os.chmod(self.iw, 0o755)
        self.state = os.path.join(self.d, "run", "wakenet.json")

    def tearDown(self):
        import shutil
        shutil.rmtree(self.d, ignore_errors=True)

    def put(self, path, text):
        with open(path, "w") as f:
            f.write(text)

    def get(self, path):
        with open(path) as f:
            return f.read().strip()

    def run_helper(self, *args):
        env = dict(os.environ, OMK_SYSFS=self.sys, OMK_PROC=self.proc, OMK_IW=self.iw,
                   OMK_WAKENET_STATE=self.state, OMK_STATE_DIR=os.path.join(self.d, "state"))
        return subprocess.run([sys.executable, WAKENET] + list(args), capture_output=True, text=True, env=env,
                              timeout=30)

    def json_out(self, p):
        import json
        self.assertEqual(p.returncode, 0, p.stderr)
        return json.loads(p.stdout)

    def test_arm_enables_the_magic_packet_and_the_hosts_wakeup(self):
        j = self.json_out(self.run_helper("arm"))
        self.assertEqual((j["armed"], j["iface"], j["phy"], j["host"]), (True, "wlan0", "mwiphy0", self.HOST))
        self.assertEqual(j["triggers"], ["magic packet"])
        self.assertTrue(j["connected"])
        self.assertIn("phy mwiphy0 wowlan enable magic-packet", self.get(self.iwlog))
        self.assertEqual(self.get(self.wakeup), "enabled")
        self.assertTrue(os.path.exists(self.state))

    def test_disarm_puts_back_what_arm_changed(self):
        self.json_out(self.run_helper("arm"))
        j = self.json_out(self.run_helper("disarm"))
        self.assertFalse(j["armed"])
        self.assertEqual(self.get(self.iwstate), "")
        self.assertEqual(self.get(self.wakeup), "disabled")
        self.assertFalse(os.path.exists(self.state))
        self.assertEqual((j["wakeup_irq"], j["woke_by"], j["woke_by_wifi"]), ("60", self.HOST, True))

    def test_the_rtc_wake_is_not_called_wifi(self):
        self.put(os.path.join(self.sys, "power", "pm_wakeup_irq"), "21\n")
        self.json_out(self.run_helper("arm"))
        j = self.json_out(self.run_helper("disarm"))
        self.assertFalse(j["woke_by_wifi"])
        self.assertEqual(j["woke_by"], "30370000.snvs:snvs-rtc-lp")

    def test_a_configuration_someone_else_made_stays(self):
        self.put(self.iwstate, "disconnect")
        self.put(self.wakeup, "enabled\n")
        j = self.json_out(self.run_helper("arm"))
        self.assertTrue(j["kept_existing"])
        self.json_out(self.run_helper("disarm"))
        self.assertEqual(self.get(self.iwstate), "disconnect")  # not ours to replace or disable
        self.assertNotIn("enable", self.get(self.iwlog).replace("disable", ""))
        self.assertEqual(self.get(self.wakeup), "enabled")

    def test_a_second_arm_keeps_the_first_ones_before_values(self):
        self.json_out(self.run_helper("arm"))
        self.json_out(self.run_helper("arm"))  # a disarm was missed (the daemon was killed mid-sleep)
        self.json_out(self.run_helper("disarm"))
        self.assertEqual(self.get(self.iwstate), "")
        self.assertEqual(self.get(self.wakeup), "disabled")

    def test_disarm_without_arm_changes_nothing(self):
        self.put(self.iwstate, "magic-packet")
        j = self.json_out(self.run_helper("disarm"))
        self.assertFalse(j["armed"])
        self.assertEqual(self.get(self.iwstate), "magic-packet")
        self.assertNotIn("disable", open(self.iwlog).read() if os.path.exists(self.iwlog) else "")

    def test_no_wifi_interface(self):
        import shutil
        shutil.rmtree(os.path.join(self.sys, "class", "net", "wlan0"))
        p = self.run_helper("arm")
        self.assertEqual(p.returncode, 3)
        self.assertIn("no Wi-Fi", p.stderr)

    def test_iw_refusing_fails_loud_and_disarm_still_cleans_up(self):
        self.put(self.iwstate + ".refuse", "")
        p = self.run_helper("arm")
        self.assertEqual(p.returncode, 1)
        self.assertIn("Operation not supported", p.stderr)
        self.json_out(self.run_helper("disarm"))
        self.assertEqual(self.get(self.wakeup), "disabled")

    def test_status_never_prints_the_mac(self):
        p = self.run_helper("status")
        j = self.json_out(p)
        self.assertEqual((j["iface"], j["phy"], j["host_wakeup"], j["armed"]), ("wlan0", "mwiphy0", "disabled", False))
        self.assertNotIn(fake_mac(), p.stdout + p.stderr)
        self.assertNotIn(fake_mac(), self.run_helper("arm").stdout)

    def test_unknown_command(self):
        self.assertEqual(self.run_helper("rm").returncode, 2)

    def test_settings_root_takes_the_setting_and_runs_the_helper_beside_it(self):
        with open(SETTINGS_ROOT) as f:
            src = f.read()
        self.assertIn('"OMK_WAKE_NET": ["off", "on"]', src)
        self.assertIn('a[0] == "wakenet"', src)
        loader = importlib.machinery.SourceFileLoader("omksettingsroot", SETTINGS_ROOT)
        sspec = importlib.util.spec_from_loader("omksettingsroot", loader)
        assert sspec is not None
        s = importlib.util.module_from_spec(sspec)
        loader.exec_module(s)
        seen = []
        real = s.os.execv
        s.os.execv = lambda path, argv: seen.append((path, argv))
        try:
            s.cmd_wakenet("arm")
            with self.assertRaises(SystemExit):
                s.cmd_wakenet("rm -rf /")
        finally:
            s.os.execv = real
        self.assertEqual(seen[0][0], os.path.join(os.path.dirname(os.path.realpath(SETTINGS_ROOT)), "omarkable-wakenet"))
        self.assertEqual(seen[0][1][1:], ["arm"])
        self.assertTrue(os.access(WAKENET, os.X_OK))

    def test_settings_row_in_network(self):
        # Settings > Network > Wake on LAN (the operator, 2026-12-25: "under WiFi setting for wake on lan
        # on / off for users"); the row left General with Wi-Fi.
        src = grid_source()
        network = grid_method(src, "build_network")
        self.assertIn('"Wake on LAN"', network)
        self.assertIn('self.display_set("wake-net", v)', network)
        self.assertIn("wake_lan_row(full_mode(), self.display_state(), self.conf)", network)
        self.assertNotIn("wake-net", grid_method(src, "build_general"))
        self.assertNotIn("Wake from the network", src)


class WakeTabletTool(unittest.TestCase):
    """tools/wake-tablet.sh: a magic packet (UDP, port 9) and a TCP nudge at the tablet's SSH port,
    from this computer or over `ssh HOST` (the Mac mini on the tablet's network), with the tablet's
    Wi-Fi MAC read from an untracked config outside the repository."""

    def setUp(self):
        import socket
        import tempfile
        self.d = tempfile.mkdtemp(prefix="omk-waketool-")
        self.udp = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        self.udp.bind(("127.0.0.1", 0))
        self.udp.settimeout(10)
        self.tcp = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.tcp.bind(("127.0.0.1", 0))
        self.tcp.listen(4)
        self.tcp.settimeout(10)
        self.conf = os.path.join(self.d, "wake.conf")
        with open(self.conf, "w") as f:
            f.write("# test\nMAC=%s\nIP=127.0.0.1\nBROADCAST=127.0.0.1\nPORT=%d\nSSH_PORT=%d\nNAME=none\n"
                    % (fake_mac(), self.udp.getsockname()[1], self.tcp.getsockname()[1]))
        # fake ssh: logs its arguments, runs the remote python3 locally with the same stdin
        self.sshlog = os.path.join(self.d, "ssh.log")
        bindir = os.path.join(self.d, "bin")
        os.makedirs(bindir)
        with open(os.path.join(bindir, "ssh"), "w") as f:
            f.write("#!/bin/bash\necho \"$*\" >> %s\n"
                    "while [ $# -gt 0 ] && [ \"$1\" != python3 ]; do\n"
                    "  case \"$1\" in tablet-setup) printf '%%s\\n' \"$FAKE_ADDR\" '3: wlan0    inet 127.0.0.1/24 brd 127.0.0.255 scope global wlan0'; exit 0;; esac\n"
                    "  shift\ndone\nshift 2\nexec %s - \"$@\"\n" % (self.sshlog, sys.executable))
        os.chmod(os.path.join(bindir, "ssh"), 0o755)
        self.env = dict(os.environ, OMK_WAKE_CONF=self.conf, PATH=bindir + os.pathsep + os.environ["PATH"],
                        FAKE_ADDR=fake_mac())

    def tearDown(self):
        import shutil
        self.udp.close()
        self.tcp.close()
        shutil.rmtree(self.d, ignore_errors=True)

    def run_tool(self, *args, env=None):
        return subprocess.run(["bash", WAKE_TOOL] + list(args), capture_output=True, text=True,
                              env=env or self.env, timeout=60)

    def magic(self):
        data, _ = self.udp.recvfrom(2048)
        return data

    def test_local_magic_packet(self):
        p = self.run_tool("--local", "--magic-only")
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(self.magic(), b"\xff" * 6 + mac_bytes(fake_mac()) * 16)
        self.assertNotIn(fake_mac(), p.stdout + p.stderr)

    def test_via_a_host_over_ssh(self):
        p = self.run_tool("--via", "macmini", "--magic-only")
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(self.magic(), b"\xff" * 6 + mac_bytes(fake_mac()) * 16)
        with open(self.sshlog) as f:
            self.assertRegex(f.read(), r"^(-\S+ \S+ )*macmini python3 - ")

    def test_tcp_nudge_and_wait(self):
        p = self.run_tool("--local", "--tcp-only", "--wait", "5")
        self.assertEqual(p.returncode, 0, p.stderr)
        c, _ = self.tcp.accept()
        c.close()
        self.assertIn("answers", p.stdout)

    def test_wait_times_out_when_nothing_answers(self):
        port = self.tcp.getsockname()[1]
        self.tcp.close()
        with open(self.conf, "a") as f:
            f.write("SSH_PORT=%d\n" % port)
        p = self.run_tool("--local", "--wait", "2")
        self.assertEqual(p.returncode, 1)
        self.assertIn("no answer", p.stdout)

    def moved(self, name="none", arp=False):
        """The tablet moved: IP= names an address nobody answers at (TEST-NET-1), while this host's neighbor
        table (a fake `arp -an` in macOS's form, octets without their leading zero) or NAME has the new one."""
        with open(self.conf, "a") as f:
            f.write("IP=192.0.2.1\nNAME=%s\n" % name)
        if arp:
            short = ":".join("%x" % b for b in mac_bytes(fake_mac()))
            with open(os.path.join(self.d, "bin", "arp"), "w") as f:
                f.write("#!/bin/sh\necho '? (192.0.2.7) at (incomplete) on en0 ifscope [ethernet]'\n"
                        "echo '? (127.0.0.1) at %s on en0 ifscope [ethernet]'\n" % short)
            os.chmod(os.path.join(self.d, "bin", "arp"), 0o755)

    def test_wait_finds_a_moved_tablet_in_the_neighbor_table(self):
        """2026-12-30: the router moved the tablet from .39 to .40 before its sleep; the magic packets woke it 7
        times, but --wait polled IP= only, so every check said offline while it sat awake at the new address."""
        self.moved(arp=True)
        p = self.run_tool("--local", "--wait", "10")
        self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
        self.assertIn("answers on port %d at 127.0.0.1 (this host's neighbor table)" % self.tcp.getsockname()[1],
                      p.stdout)
        self.assertIn("IP= in wake.conf is 192.0.2.1", p.stdout)
        self.assertNotIn(fake_mac(), p.stdout + p.stderr)

    def test_wait_finds_a_moved_tablet_by_its_name(self):
        self.moved(name="localhost")
        p = self.run_tool("--local", "--wait", "10")
        self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
        self.assertIn("at 127.0.0.1 (localhost)", p.stdout)

    def test_a_plain_ssh_is_documented_as_no_wake(self):
        with open(WAKE_TOOL) as f:
            src = f.read()
        self.assertIn("A plain ssh never wakes a sleeping tablet", src)

    def test_without_a_config_it_says_how_to_make_one(self):
        env = dict(self.env, OMK_WAKE_CONF=os.path.join(self.d, "missing.conf"))
        p = self.run_tool("--local", env=env)
        self.assertEqual(p.returncode, 2)
        self.assertIn("--setup", p.stderr)

    def test_a_bad_mac_is_refused(self):
        with open(self.conf, "w") as f:
            f.write("MAC=not-a-mac\n")
        p = self.run_tool("--local")
        self.assertEqual(p.returncode, 2)

    def test_setup_writes_a_private_config_and_prints_no_address(self):
        new = os.path.join(self.d, "sub", "wake.conf")
        env = dict(self.env, OMK_WAKE_CONF=new)
        p = self.run_tool("--setup", "tablet-setup", "--via", "macmini", env=env)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertNotIn(fake_mac(), p.stdout + p.stderr)
        self.assertEqual(os.stat(new).st_mode & 0o777, 0o600)
        with open(new) as f:
            conf = f.read()
        self.assertIn("MAC=%s\n" % fake_mac(), conf)
        self.assertIn("IP=127.0.0.1\n", conf)
        self.assertIn("VIA=macmini\n", conf)

    def test_default_config_is_outside_the_repository(self):
        with open(WAKE_TOOL) as f:
            src = f.read()
        self.assertIn('OMK_WAKE_CONF:-$HOME/.config/omarkable/wake.conf', src)


class SimFoundBugs(unittest.TestCase):
    """Bugs the session simulator found (2026-12-25)."""

    def test_shortcuts_row_shows_pc_when_unset(self):
        src = open(os.path.join(REPO, "rootfs", "lib", "omarkable_grid.py"), encoding="utf-8").read()
        self.assertIn('self.seg("OMK_CMD_STYLE", [("mac", "Mac"), ("pc", "PC")], kb, default="pc")', src)

    def test_setup_survives_a_missing_session_conf(self):
        import subprocess
        src = open(os.path.join(REPO, "rootfs", "setup-chroot.sh"), encoding="utf-8").read()
        line = [l for l in src.splitlines() if l.startswith("tz=$(")][0]
        line = line.replace("/var/lib/omarkable/state/session.conf", "/nonexistent/omk-session.conf")
        r = subprocess.run(["bash", "-c", "set -euo pipefail; " + line + "; echo ok"], capture_output=True, text=True)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(r.stdout.strip(), "ok")


class AutoSleepChoices(unittest.TestCase):
    """The operator's choices (2026-12-25): 5, 15, 30, 45, 60 minutes and Never; 30 by default."""

    def test_choices_and_default(self):
        self.assertEqual(D.AUTOSLEEP, ["5", "15", "30", "45", "60", "off"])
        self.assertEqual(D.DEFAULTS["OMK_AUTOSLEEP"], "30")

    def test_legacy_ten_minutes_maps_to_fifteen(self):
        import tempfile
        with tempfile.NamedTemporaryFile("w", delete=False) as f:
            f.write("OMK_AUTOSLEEP=10\n")
        try:
            self.assertEqual(D.read_conf(f.name)["OMK_AUTOSLEEP"], "15")
        finally:
            os.unlink(f.name)

    def test_unknown_value_falls_back_to_the_default(self):
        import tempfile
        with tempfile.NamedTemporaryFile("w", delete=False) as f:
            f.write("OMK_AUTOSLEEP=7\n")
        try:
            self.assertEqual(D.read_conf(f.name)["OMK_AUTOSLEEP"], "30")
        finally:
            os.unlink(f.name)

    def test_settings_row_offers_never(self):
        src = open(os.path.join(REPO, "rootfs", "lib", "omarkable_grid.py"), encoding="utf-8").read()
        self.assertIn('("off", "Never")', src)
        self.assertIn('("45", "45 min")', src)

class SuspendWritesOnce(unittest.TestCase):
    """omarkable-settings-root suspend writes "mem" to /sys/power/state with exactly one write(2) per
    attempt. With a buffered file the G2194's first refusal (EAGAIN, 'vpdd timer running') was flushed
    again by close(), that second write suspended the tablet, and the helper still saw a failure and
    suspended once more after the wake: a power-key wake went straight back to sleep (QA 2026-12-26,
    dmesg: entry, refusal, entry within 0.2 ms; tries=2 and 4 on the panel)."""

    def run_suspend(self, results, irq=None):
        import contextlib
        import io
        import json
        loader = importlib.machinery.SourceFileLoader(
            "omk_settings_root_suspend", os.path.join(REPO, "rootfs", "bin", "omarkable-settings-root"))
        m = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
        loader.exec_module(m)
        if irq is not None:
            m.wakeup_irq = lambda: irq
        attempts = []
        real_open, real_write, real_close = os.open, os.write, os.close

        def fake_open(path, flags, *a):
            if path == "/sys/power/state":
                return 9999
            return real_open(path, flags, *a)

        def fake_write(fd, data):
            if fd != 9999:
                return real_write(fd, data)
            attempts.append(data)
            if results.pop(0) == "eagain":
                raise BlockingIOError(11, "Resource temporarily unavailable")
            return len(data)

        def fake_close(fd):
            if fd != 9999:
                real_close(fd)

        m.read = lambda path, default="": {"/sys/power/wake_lock": "omarkable-panel",
                                           "/sys/power/state": "freeze mem"}.get(path, default)
        m.write = lambda path, value: True          # the RTC alarm
        m.epd_pmic_wait = lambda *a, **k: 0.0
        out = io.StringIO()
        from unittest import mock
        with mock.patch.dict(os.environ, {"OMK_SUSPEND_ANY": "1"}), \
                mock.patch.object(m.subprocess, "run"), mock.patch.object(m.time, "sleep"), \
                mock.patch.object(m.os, "open", fake_open), mock.patch.object(m.os, "write", fake_write), \
                mock.patch.object(m.os, "close", fake_close), contextlib.redirect_stdout(out):
            try:
                m.cmd_suspend(["--wake-after", "60"])
            except SystemExit as e:
                self.fail("suspend gave up (exit %s) after %d write(2) calls" % (e.code, len(attempts)))
        return attempts, json.loads(out.getvalue().strip().splitlines()[-1])

    def test_one_suspend_one_write(self):
        attempts, res = self.run_suspend(["ok"])
        self.assertEqual(attempts, [b"mem"])
        self.assertEqual(res["tries"], 1)

    def test_a_refusal_is_one_attempt_and_the_retry_the_only_other(self):
        attempts, res = self.run_suspend(["eagain", "ok"])
        self.assertEqual(attempts, [b"mem", b"mem"])
        self.assertEqual(res["tries"], 2)

    def test_the_answer_says_when_the_test_alarm_woke_it(self):
        # nightbugs 2026-12-30: the end of an agent's `--wake-after` test sleep (IRQ 21, "rtc alarm") counted as
        # the owner's wake and lit the front light on his night stand for 27 s. The answer names it (rtc_wake),
        # so the display daemon keeps the light off; the power key during that sleep is still his wake.
        _a, res = self.run_suspend(["ok"], irq=" 21:  1  0  0  0  gicv3  51 level  30370000.snvs:snvs-rtc-lp")
        self.assertIs(res.get("rtc_wake"), True)
        _a, res = self.run_suspend(["ok"], irq=" 20:  1  0  0  0  gicv3  36 level  30370000.snvs:snvs-powerkey")
        self.assertIs(res.get("rtc_wake"), False)


class SuspendFollowsThePanelTimer(unittest.TestCase):
    """The e-paper power IC (G2194) refuses a suspend while its 30 s power-down timer runs
    (vpdd_timeout_ms > 0). On the tablet the timer re-armed itself once right as it ran out, about
    35 s after the sleep request (2026-12-29: every sleep refused at the helper's 45 s limit, refused
    again after its blind 3 s + 10 s retry wait, then suspended on try 3 about 62 s after the request;
    the first sleep after a boot used up all 4 tries and failed). The helper now follows the timer:
    it writes "mem" only when the timer reads 0, polls finely in the timer's last second so a short
    window before a re-arm is seen, waits the whole timer again after a refusal, and gives up only
    after a time budget. Simulated here on a virtual clock."""

    class Pmic:
        """vpdd_timeout_ms on a virtual clock: runs out at off_at, then re-arms to 30 s `rearms`
        times, `gap` seconds after running out. kernel_side: the re-arm also happens while a suspend
        is under way (the G2194's suspend callback runs about 0.45 s after the write), else the
        suspend's freeze of user space stops it (the write wins once it lands in the window)."""

        def __init__(self, left_s, rearms=0, gap=0.1, kernel_side=True, slack=0.0):
            self.off_at, self.rearms, self.gap, self.kernel_side = left_s, rearms, gap, kernel_side
            self.slack = slack   # the kernel timer still pending this long after it reads 0
            self.seen_rearms = 0

        def left_ms(self, t):
            while self.rearms and t >= self.off_at + self.gap:
                self.off_at += self.gap + 30.0
                self.rearms -= 1
                self.seen_rearms += 1
            return max(0, int(round((self.off_at - t) * 1000))) if t < self.off_at else 0

        def pending(self, t):
            """The driver's timer_pending(): the timer wheel fires a 30 s timer up to one wheel step
            (2.048 s at HZ 250) after its expiry, while vpdd_timeout_ms already reads 0. Its callback
            relaxes the PMIC's wakeup source (1-0048), so that reads active exactly while pending."""
            return self.left_ms(t) > 0 or self.off_at <= t < self.off_at + self.slack

        def refuses(self, t):
            return self.pending(t + 0.45 if self.kernel_side else t)

    def run_helper(self, pmic, pmic_file=True, ws_file=True):
        import contextlib
        import io
        import json
        loader = importlib.machinery.SourceFileLoader(
            "omk_settings_root_follow", os.path.join(REPO, "rootfs", "bin", "omarkable-settings-root"))
        m = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
        loader.exec_module(m)
        clk = [0.0]
        writes = []          # (virtual time, timer ms at that moment, refused)
        real_open, real_write, real_close = os.open, os.write, os.close
        vpdd = "/sys/bus/i2c/devices/1-0048/vpdd_timeout_ms"
        ws = "/sys/class/wakeup/wakeup7/active_time_ms"

        def fake_open(path, flags, *a):
            return 9999 if path == "/sys/power/state" else real_open(path, flags, *a)

        def fake_write(fd, data):
            if fd != 9999:
                return real_write(fd, data)
            left = pmic.left_ms(clk[0])   # before refuses(), which looks 0.45 s ahead
            refused = pmic.refuses(clk[0])
            writes.append((round(clk[0], 2), left, refused))
            if refused:
                clk[0] += 0.5
                raise BlockingIOError(11, "Resource temporarily unavailable")
            clk[0] += 20.0   # asleep
            return len(data)

        def fake_close(fd):
            if fd != 9999:
                real_close(fd)

        def fake_sleep(s):
            clk[0] += max(0.0, s)

        def fake_read(path, default=""):
            if path == vpdd:
                return str(pmic.left_ms(clk[0]))
            if path == ws:
                return "1234" if pmic.pending(clk[0]) else "0"
            return {"/sys/power/wake_lock": "omarkable-panel", "/sys/power/state": "freeze mem"}.get(path, default)

        m.read = fake_read
        m.write = lambda path, value: True          # the RTC alarm
        m.pmic_timer = lambda: vpdd if pmic_file else None
        m.pmic_wakeup_source = lambda timer: ws if ws_file and timer else None
        out = io.StringIO()
        from unittest import mock
        code = None
        with mock.patch.dict(os.environ, {"OMK_SUSPEND_ANY": "1"}), \
                mock.patch("glob.glob", lambda pat, **k: [vpdd] if pmic_file and pat.endswith("vpdd_timeout_ms") else []), \
                mock.patch.object(m.subprocess, "run"), mock.patch.object(m.time, "sleep", fake_sleep), \
                mock.patch.object(m.time, "monotonic", lambda: clk[0]), \
                mock.patch.object(m.time, "time", lambda: 1.8e9 + clk[0]), \
                mock.patch.object(m.os, "open", fake_open), mock.patch.object(m.os, "write", fake_write), \
                mock.patch.object(m.os, "close", fake_close), contextlib.redirect_stdout(out), \
                contextlib.redirect_stderr(io.StringIO()):
            try:
                m.cmd_suspend(["--wake-after", "20"])
            except SystemExit as e:
                code = e.code
        lines = out.getvalue().strip().splitlines()
        return code, writes, (json.loads(lines[-1]) if lines else None)

    def assert_suspended(self, code, writes):
        self.assertIsNone(code, "the helper gave up; writes (time, timer ms, refused): %s" % writes)
        self.assertTrue(writes and not writes[-1][2], writes)

    def test_never_writes_while_the_timer_runs(self):
        """Old helper: waited 45 s (the re-armed timer still ran), wrote, was refused, retried after a
        blind 3 s + 10 s, refused again: two writes the panel's timer was bound to refuse."""
        pmic = self.Pmic(31.0, rearms=1)
        code, writes, res = self.run_helper(pmic)
        self.assert_suspended(code, writes)
        self.assertEqual([w for w in writes if w[1] > 0], [], writes)

    def test_suspends_right_after_the_panel_powers_down(self):
        """The suspend that works lands within a second of the timer's final run-out, not up to 13 s
        later (the old blind retry wait)."""
        pmic = self.Pmic(31.0, rearms=1)
        code, writes, res = self.run_helper(pmic)
        self.assert_suspended(code, writes)
        self.assertLessEqual(writes[-1][0] - pmic.off_at, 1.0, writes)

    def test_first_sleep_after_boot_two_rearms_still_suspends(self):
        """The first sleep after a boot: the timer re-armed twice. Old helper: 4 tries within ~85 s,
        all refused, 'suspend failed 4 times'."""
        pmic = self.Pmic(31.0, rearms=2)
        code, writes, res = self.run_helper(pmic)
        self.assert_suspended(code, writes)
        self.assertLessEqual(writes[-1][0] - pmic.off_at, 1.0, writes)
        self.assertEqual(res["pmic_rearms"], len(res["pmic_rearm_at"]))
        self.assertGreaterEqual(res["pmic_rearms"], 1)

    def test_waits_for_the_kernel_timer_to_fire_not_only_for_the_0(self):
        """Tablet, 2026-12-29 (v1.0.924, 5 sleeps after a boot): every sleep was refused once right at
        the timer's 0 ("vpdd timer running") and went in 1.4 s later on try 2. HZ 250: the 30 s timer
        fires up to 2.048 s after it reads 0, and the driver refuses while it is still pending (a
        device trace read 0 for 0.44 s with the PMIC's wakeup source still active). The helper waits
        for the wakeup source too, so the one write lands."""
        pmic = self.Pmic(31.0, slack=1.6)
        code, writes, res = self.run_helper(pmic)
        self.assert_suspended(code, writes)
        self.assertEqual([w for w in writes if w[2]], [], writes)
        self.assertEqual(res["tries"], 1, res)
        self.assertLessEqual(writes[-1][0] - (pmic.off_at + pmic.slack), 0.5, writes)

    def test_a_wakeup_source_that_stays_active_does_not_block_the_suspend(self):
        """The wakeup source can be active without the timer (enable_nowait's 250 ms pre-enable): the
        wait for it is bounded, the suspend still goes ahead."""
        pmic = self.Pmic(31.0, slack=60.0)
        code, writes, res = self.run_helper(pmic)
        self.assertTrue(writes, writes)
        self.assertLessEqual(writes[0][0] - pmic.off_at, 3.0, writes)

    def test_without_a_wakeup_source_file_writes_at_the_0(self):
        pmic = self.Pmic(31.0)
        code, writes, res = self.run_helper(pmic, ws_file=False)
        self.assert_suspended(code, writes)
        self.assertLessEqual(writes[-1][0] - pmic.off_at, 0.2, writes)

    def test_a_short_window_before_the_rearm_is_caught(self):
        """When the write lands in the moment the timer reads 0 before re-arming (the suspend freezes
        whatever would re-arm it), the tablet sleeps about 31 s in, on the first try. The old poll
        slept up to 0.2 s past the run-out and never saw the 0."""
        pmic = self.Pmic(31.0, rearms=1, gap=0.15, kernel_side=False)
        code, writes, res = self.run_helper(pmic)
        self.assert_suspended(code, writes)
        self.assertEqual(len(writes), 1, writes)
        self.assertLess(writes[0][0], 32.0, writes)
        self.assertEqual(res["tries"], 1)

    def test_a_timer_that_never_stops_gives_up_within_the_budget(self):
        pmic = self.Pmic(31.0, rearms=1000)
        t0 = time.monotonic()
        code, writes, res = self.run_helper(pmic)
        self.assertLess(time.monotonic() - t0, 10, "the simulated wait must not take real time")
        self.assertEqual(code, 1)
        self.assertLessEqual(len(writes), 6, writes)
        self.assertEqual([w for w in writes if w[1] > 0], [], writes)

    def test_no_power_ic_file_suspends_at_once(self):
        code, writes, res = self.run_helper(self.Pmic(0.0), pmic_file=False)
        self.assert_suspended(code, writes)
        self.assertEqual(len(writes), 1)
        self.assertLess(writes[0][0], 1.0)

    # the diff review of 2026-12-29 (findings 15-17)
    def test_rearm_times_are_one_timeline_from_the_suspends_start(self):
        """pmic_rearm_at counts from the suspend's start, so two re-arms about 32 s apart read as
        such; before, each wait counted from its own start (0.0 and 0.0)."""
        pmic = self.Pmic(31.0, rearms=2)
        code, writes, res = self.run_helper(pmic)
        self.assert_suspended(code, writes)
        at = res["pmic_rearm_at"]
        self.assertTrue(at, res)
        self.assertGreater(at[0], 30.0, at)
        self.assertEqual(at, sorted(at), at)

    def test_the_wait_never_sleeps_past_its_limit(self):
        from unittest import mock
        loader = importlib.machinery.SourceFileLoader(
            "omk_settings_root_limit", os.path.join(REPO, "rootfs", "bin", "omarkable-settings-root"))
        m = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
        loader.exec_module(m)
        clk = [0.0]
        m.pmic_timer = lambda: "/sys/bus/i2c/devices/1-0048/vpdd_timeout_ms"
        m.read = lambda path, default="": "30000"

        def fake_sleep(s):
            clk[0] += max(0.0, s)
        with mock.patch.object(m.time, "sleep", fake_sleep), mock.patch.object(m.time, "monotonic", lambda: clk[0]):
            self.assertIsNone(m.epd_pmic_wait(0.1))
        self.assertLessEqual(clk[0], 0.16, "slept %.2f s for a 0.1 s limit" % clk[0])

    def test_no_rearm_counted_when_the_timer_never_read_0(self):
        """A wait that ended on an unreadable timer (not on 0), then a refused write: the running
        timer in the next wait is no re-arm (before: was_off = tries > 0 counted one)."""
        base = self.Pmic

        class Garbled(base):
            def __init__(self):
                base.__init__(self, 31.0)
                self.reads = self.writes = 0

            def left_ms(self, t):
                self.reads += 1
                return "busy" if self.reads == 1 else base.left_ms(self, t)

            def refuses(self, t):
                self.writes += 1
                return self.writes == 1 or base.refuses(self, t)
        code, writes, res = self.run_helper(Garbled())
        self.assert_suspended(code, writes)
        self.assertEqual(res["pmic_rearms"], 0, res)
        self.assertEqual(res["pmic_rearm_at"], [], res)


PEN = os.path.join(REPO, "rootfs", "config", "omarchy", "plugins", "omarkable.pen")


class PenNeverVanishes(unittest.TestCase):
    """The bar's pen item vanished when the Marker left its holder: the holder's supply then says
    no pen and the digitizer's (elants-marker-battery) says present 0 until the pen comes near the
    screen. omarkable.pen now shows the digitizer's value while it reports the pen, else the
    holder's, else the last value it saw (kept in ~/.local/state/omarkable/pen.json), marked as
    last known in its dropdown. PenState.js holds the choice; this runs it in node."""

    def run_js(self, expr):
        import shutil
        node = shutil.which("node")
        if not node:
            self.skipTest("node missing")
        js = ("const S = require(%s); console.log(JSON.stringify(%s))"
              % (json.dumps(os.path.join(PEN, "PenState.js")), expr))
        p = subprocess.run([node, "-e", js], capture_output=True, text=True, timeout=60)
        self.assertEqual(p.returncode, 0, p.stderr)
        return json.loads(p.stdout)

    AWAY = '{present: false, capacity: 0, status: "Unknown"}'
    NOHOLDER = '{present: false, capacity: 0, status: "Unknown"}'

    def test_live_holder_last_none(self):
        c = self.run_js('S.choose({present: true, capacity: 80, status: "Discharging"}, %s, null)' % self.NOHOLDER)
        self.assertEqual((c["source"], c["charge"], c["shown"]), ("pen", 80, True))
        c = self.run_js('S.choose(%s, {present: true, capacity: 64, status: "Charging"}, {charge: 50, from: "pen"})' % self.AWAY)
        self.assertEqual((c["source"], c["charge"], c["shown"]), ("holder", 64, True))
        # out of the holder and away from the screen: the last value, never nothing
        c = self.run_js('S.choose(%s, %s, {charge: 100, from: "holder"})' % (self.AWAY, self.NOHOLDER))
        self.assertEqual((c["source"], c["charge"], c["shown"]), ("last", 100, True))
        # the digitizer keeps its old capacity with present 0: still the last value, not a live one
        c = self.run_js('S.choose({present: false, capacity: 100, status: "Unknown"}, %s, {charge: 90, from: "pen"})' % self.NOHOLDER)
        self.assertEqual((c["source"], c["charge"]), ("last", 90))
        # no pen seen ever: hidden, as before
        c = self.run_js('S.choose(%s, %s, null)' % (self.AWAY, self.NOHOLDER))
        self.assertEqual((c["source"], c["shown"]), ("none", False))

    def test_remember_only_what_changed(self):
        rec = self.run_js('S.remember({source: "pen", charge: 80}, {charge: 70, from: "pen"}, 1000)')
        self.assertEqual((rec["charge"], rec["from"], rec["at"]), (80, "pen", 1))
        self.assertIsNone(self.run_js('S.remember({source: "pen", charge: 80}, {charge: 80, from: "pen", at: 1}, 5000)'))
        self.assertIsNone(self.run_js('S.remember({source: "last", charge: 80}, {charge: 80, from: "pen"}, 5000)'))
        self.assertIsNone(self.run_js('S.remember({source: "none", charge: -1}, null, 5000)'))
        self.assertEqual(self.run_js('S.parseLast("{\\"charge\\": 77, \\"from\\": \\"holder\\", \\"at\\": 9}\\n")')["charge"], 77)
        for bad in ('""', '"junk"', '"{\\"charge\\": \\"x\\"}"', '"{\\"charge\\": 101}"'):
            self.assertIsNone(self.run_js("S.parseLast(%s)" % bad), bad)

    def test_dropdown_says_last_known(self):
        note = self.run_js('S.status({source: "last", charge: 100}, {charge: 100, from: "holder"}, false, "")')
        self.assertEqual(note, "Last seen 100%, out of holder")
        self.assertEqual(self.run_js('S.status({source: "pen", charge: 80}, null, false, "")'), "Connected")
        self.assertEqual(self.run_js('S.status({source: "holder", charge: 64}, null, true, "Charging")'), "Charging in its holder")
        self.assertEqual(self.run_js('S.status({source: "holder", charge: 100}, null, true, "Full")'), "Charged in its holder")

    def test_panel_uses_it_and_keeps_the_value(self):
        # PenWatch.qml reads and remembers; the light-mode bar item and full mode's battery panel
        # section (bar/TouchBar.qml) both show what it says
        with open(os.path.join(PEN, "PenWatch.qml")) as f:
            q = f.read()
        self.assertIn('import "PenState.js" as PenState', q)
        self.assertIn("PenState.choose(root.pen, root.holder, root.last", q)
        self.assertIn("readonly property bool shown: root.choice.shown", q)
        self.assertIn('"/.local/state/omarkable/pen.json"', q)
        self.assertIn("lastFile.setText(", q)
        self.assertIn("PenState.status(", q)

    # penstock (omarkable-marker) keeps the NFC chip off whenever no charge is due, so a docked Marker's
    # holder supply (nfc-marker-battery) reads present 0, capacity 0, Unknown: the panel called the docked
    # pen "Last seen 100%, out of holder" (tablet session 2026-12-30 19:20). The holder's own record
    # (/run/omarkable/marker.json, written by the root helper from the Hall switch SW_PEN_INSERTED) says
    # docked; PenState reads it.
    @staticmethod
    def marker_json(**kw):
        # as marker_state_save writes it (json.dump, sort_keys)
        st = {"charging": False, "docked": True, "next": None, "pct": None, "since": None, "target": None,
              "wall": False, "why": "Docked, but not expecting to charge (the Marker at 100 %): the charger off"}
        st.update(kw)
        return json.dumps(json.dumps(st, sort_keys=True))

    def test_docked_with_the_chip_off_is_in_its_holder(self):
        dock = self.run_js("S.parseDock(%s)" % self.marker_json())
        self.assertEqual(dock, {"docked": True, "charging": False, "pct": -1})
        last = '{charge: 100, from: "holder", at: 1767139347}'
        c = self.run_js("S.choose(%s, %s, %s, S.parseDock(%s))" % (self.AWAY, self.NOHOLDER, last, self.marker_json()))
        self.assertEqual((c["source"], c["charge"], c["shown"]), ("dock", 100, True))
        note = self.run_js("S.status(S.choose(%s, %s, %s, S.parseDock(%s)), %s, false, \"Unknown\", S.parseDock(%s))"
                           % (self.AWAY, self.NOHOLDER, last, self.marker_json(), last, self.marker_json()))
        self.assertEqual(note, "In its holder, not charging")
        # the daemon's own newer reading wins over pen.json's
        c = self.run_js("S.choose(%s, %s, %s, S.parseDock(%s))" % (self.AWAY, self.NOHOLDER, last, self.marker_json(pct=70)))
        self.assertEqual((c["source"], c["charge"]), ("dock", 70))
        # charging by the rule (the chip on, its supply not read yet): charging in its holder
        d = self.marker_json(charging=True, pct=40)
        self.assertEqual(self.run_js("S.status(S.choose(%s, %s, null, S.parseDock(%s)), null, false, \"\", S.parseDock(%s))"
                                     % (self.AWAY, self.NOHOLDER, d, d)), "Charging in its holder")
        # the live holder supply still wins while the chip is on
        c = self.run_js('S.choose(%s, {present: true, capacity: 64, status: "Charging"}, %s, S.parseDock(%s))'
                        % (self.AWAY, last, self.marker_json(charging=True)))
        self.assertEqual((c["source"], c["charge"]), ("holder", 64))

    def test_undocked_or_unknown_dock_is_as_before(self):
        last = '{charge: 100, from: "holder", at: 1}'
        out = self.marker_json(docked=False)
        c = self.run_js("S.choose(%s, %s, %s, S.parseDock(%s))" % (self.AWAY, self.NOHOLDER, last, out))
        self.assertEqual((c["source"], c["charge"]), ("last", 100))
        self.assertEqual(self.run_js("S.status(S.choose(%s, %s, %s, S.parseDock(%s)), %s, false, \"\", S.parseDock(%s))"
                                     % (self.AWAY, self.NOHOLDER, last, out, last, out)), "Last seen 100%, out of holder")
        # no marker.json (light mode, the daemon not running): exactly the old choice
        for bad in ('""', '"junk"', json.dumps(json.dumps({"charging": False})), json.dumps("[1]")):
            self.assertIsNone(self.run_js("S.parseDock(%s)" % bad), bad)
        c = self.run_js("S.choose(%s, %s, %s, null)" % (self.AWAY, self.NOHOLDER, last))
        self.assertEqual(c["source"], "last")
        # docked by the switch but no charge ever known: hidden, as with no pen
        c = self.run_js("S.choose(%s, %s, null, S.parseDock(%s))" % (self.AWAY, self.NOHOLDER, self.marker_json()))
        self.assertEqual((c["source"], c["shown"]), ("none", False))
        self.assertEqual(self.run_js("S.parseDock(%s)" % self.marker_json(pct=101))["pct"], -1)

    def test_holder_line_in_light_modes_dropdown(self):
        no = '{present: false, capacity: 0, status: "Unknown"}'
        line = lambda h, d: self.run_js("S.holderLine(%s, %s)" % (h, d))
        self.assertEqual(line(no, "S.parseDock(%s)" % self.marker_json()), "In the holder, not charging")
        self.assertEqual(line(no, "S.parseDock(%s)" % self.marker_json(charging=True)), "Charging")
        self.assertEqual(line('{present: true, capacity: 100, status: "Full"}', "null"), "Charged")
        self.assertEqual(line('{present: true, capacity: 50, status: "Charging"}', "null"), "Charging")
        self.assertEqual(line(no, "S.parseDock(%s)" % self.marker_json(docked=False)), "Not in the holder")
        self.assertEqual(line(no, "null"), "Not in the holder")

    def test_watch_reads_the_holders_record(self):
        with open(os.path.join(PEN, "PenWatch.qml")) as f:
            q = f.read()
        self.assertIn("PenState.choose(root.pen, root.holder, root.last, root.dock)", q)
        self.assertIn("/marker.json", q)
        self.assertIn("root.dock = PenState.parseDock(", q)
        self.assertIn("PenState.status(root.choice, root.last, root.inHolder, root.holder.status, root.dock)", q)
        with open(os.path.join(PEN, "Panel.qml")) as f:
            self.assertIn("watch.holderText", f.read())


class TouchOnLockAndFirstRun(unittest.TestCase):
    """The owner (2026-12-27): after a session restart the tablet came up on the PIN lock with palm
    rejection On, touch off, and the PIN could not be tapped with a finger. The lock screen and the
    first-run screens always take touch, whatever palm rejection says; the user's choice comes back
    after the unlock (or when the screens close), silently. And On says plainly that touch is off."""

    def test_touch_held_while_the_lock_or_the_first_run_is_up(self):
        import tempfile
        d = tempfile.mkdtemp(prefix="omk-touch-")
        self.assertFalse(D.touch_held(d))
        for name in ("omarkable-locked", "omarkable-firstrun.touch"):
            p = os.path.join(d, name)
            with open(p, "w") as f:
                f.write("%d\n" % os.getpid())
            self.assertTrue(D.touch_held(d), name)
            with open(p, "w") as f:
                f.write("999999999\n")                  # a process that is gone holds nothing
            self.assertFalse(D.touch_held(d), name)
            os.unlink(p)
        os.rmdir(d)

    def test_palm_on_never_turns_touch_off_under_the_lock(self):
        src = open(os.path.join(REPO, "rootfs", "bin", "omarkable-display"), encoding="utf-8").read()
        body = src.split("    def apply_palm_sway(self, mode):", 1)[1].split("\n    def ", 1)[0]
        self.assertIn('off = mode == "on" and not touch_held()', body)
        self.assertIn('if arg == "restore":', src)            # the saved choice again, silently
        lock = open(os.path.join(REPO, "rootfs", "bin", "omarkable-lock"), encoding="utf-8").read()
        self.assertLess(lock.index('echo "$$" > "$guard"'), lock.index("swaymsg -q input type:touch events enabled"))
        self.assertLess(lock.index("swaymsg -q input type:touch events enabled"), lock.index('-a omarkable-lock'))
        unl = lock.split("unlocked() {", 1)[1].split("\n}", 1)[0]
        self.assertLess(unl.index('rm -f "$guard"'), unl.index("omarkable-display palm restore"))
        fr = open(os.path.join(REPO, "rootfs", "bin", "omarkable-firstrun"), encoding="utf-8").read()
        run_ui = fr.split("run_ui() {", 1)[1].split("\n}", 1)[0]
        self.assertLess(run_ui.index("omarkable-firstrun.touch"), run_ui.index("foot -c"))
        self.assertIn("swaymsg -q input type:touch events enabled", run_ui)
        self.assertIn("omarkable-display palm restore", run_ui)

    def test_on_says_touch_is_off(self):
        g = grid_ns("palm_row")
        self.assertEqual(g["palm_row"]({"palm": "on"}, {})[1],
                         "Touch off (palm rejection On): tap the reMarkable key to switch")
        self.assertIn("The reMarkable key, tapped alone, switches it.", g["palm_row"]({"palm": "auto"}, {})[1])


class SettingsPalmRefresh(unittest.TestCase):
    """Settings' Palm rejection row follows a change made outside it (the reMarkable key, the command
    line): `omarkable-grid palm auto|on` reaches the resident grid, which redraws only an open General
    tab showing another choice; a change Settings made itself draws once, when it is done."""

    def test_only_an_open_general_tab_showing_another_choice_redraws(self):
        f = grid_ns("palm_refresh")["palm_refresh"]
        self.assertTrue(f(True, "settings", "general", "auto", "on"))
        self.assertTrue(f(True, "settings", "general", "on", "auto"))
        self.assertFalse(f(False, "settings", "general", "auto", "on"))   # the grid is hidden
        self.assertFalse(f(True, "apps", "general", "auto", "on"))        # the app grid is up
        self.assertFalse(f(True, "settings", "display", "auto", "on"))    # another tab
        self.assertFalse(f(True, "settings", "general", "on", "on"))      # Settings' own change
        self.assertFalse(f(True, "settings", "general", None, "on"))      # General never drawn

    def test_the_command_line_takes_only_palm_words(self):
        cli = grid_ns("cli_page")["cli_page"]
        self.assertEqual(cli(["palm", "on"]), "palm on")
        self.assertEqual(cli(["palm", "auto"]), "palm auto")
        self.assertIsNone(cli(["palm", "off"]))
        self.assertIsNone(cli(["palm"]))

    def test_the_grid_wiring(self):
        src = grid_source()
        cmd = grid_method(src, "command")
        self.assertIn('msg.startswith("palm ")', cmd)
        self.assertIn("palm_refresh(self.visible, self.mode", cmd)
        self.assertIn("self.shown_palm = pcur", grid_method(src, "build_general"))
        self.assertIn("self.shown_palm = value", grid_method(src, "display_set"))
        # without a resident grid the call opens nothing (never the toggle that starts a grid)
        top = src.split("\nimport json", 1)[0]
        self.assertLess(top.index('if MODE.startswith("palm "):'), top.index("    toggle()"))


class SettingsUsbRefresh(unittest.TestCase):
    """Settings > USB follows a change made outside it (a terminal's omarkable-usbmode, the automatic
    return after 120 s; docs/usb.md 6.2): omarkable-usbmode runs `omarkable-grid usbmode` when it is
    done, and the resident grid redraws only an open USB tab, never while a tap there still runs the
    helper (that tap's own redraw follows when it is done)."""

    def test_only_an_open_usb_tab_redraws(self):
        f = grid_ns("usb_refresh")["usb_refresh"]
        self.assertTrue(f(True, "settings", "usb", 0))
        self.assertFalse(f(False, "settings", "usb", 0))      # the grid is hidden
        self.assertFalse(f(True, "apps", "usb", 0))           # the app grid is up
        self.assertFalse(f(True, "settings", "general", 0))   # another tab
        self.assertFalse(f(True, "settings", "usb", 1))       # a tap on the page still runs the helper

    def test_the_command_line_takes_usbmode_alone(self):
        cli = grid_ns("cli_page")["cli_page"]
        self.assertEqual(cli(["usbmode"]), "usbmode")
        self.assertIsNone(cli(["usbmode", "drive"]))

    def test_a_tap_is_busy_until_its_own_done(self):
        calls = []
        ns = {"run_bg": lambda argv, done=None, **kw: calls.append((argv, done, kw))}
        exec("def usb_run(self" + grid_method(grid_source(), "usb_run"), ns)

        class Fake:
            pass
        g, seen = Fake(), []
        ns["usb_run"](g, ["sudo", "-n", "x"], lambda rc, o, e: seen.append((rc, g.usb_busy)), timeout=900)
        self.assertEqual((g.usb_busy, calls[0][0], calls[0][2]), (1, ["sudo", "-n", "x"], {"timeout": 900}))
        calls[0][1](0, "", "")
        self.assertEqual((seen, g.usb_busy), ([(0, 0)], 0))

    def test_the_grid_wiring(self):
        src = grid_source()
        cmd = grid_method(src, "command")
        self.assertIn('msg == "usbmode"', cmd)
        self.assertIn("usb_refresh(self.visible, self.mode", cmd)
        for m in ("usb_set", "usb_keep", "usb_resize", "usb_remove"):  # every tap that runs the helper
            body = grid_method(src, m)
            self.assertIn("self.usb_run(", body, m)
            self.assertNotIn("run_bg(", body, m)
        # without a resident grid the call opens nothing (never the toggle that starts a grid)
        top = src.split("\nimport json", 1)[0]
        self.assertLess(top.index('MODE == "usbmode"'), top.index("    toggle()"))


class PalmRejection(unittest.TestCase):
    """The Type Folio's reMarkable key, tapped alone, switches palm rejection between Auto and On with
    a notification (the operator, 2026-12-26: "maybe that toggle should be good for turning on/off palm
    rejection, with a popup / notification that says Palm rejection: Auto, Palm rejection: On").
    Auto: libinput mutes touch while the pen is near; On: touch off (sway's events disabled, finger
    gestures rest), pen and keys only. No Off: libinput 1.33 pairs the pen with the first touch screen
    whatever the udev device groups say (an Off made by splitting the groups was tried on the tablet
    and still rejected the palm), and has no setting for it. Kept as OMK_PALM; Settings shows it."""

    def setUp(self):
        import tempfile
        self.d = tempfile.mkdtemp(prefix="omk-palm-")
        self.log = os.path.join(self.d, "calls.log")
        self.saved = (D.STATE_CONF, D.STATEF, D.CTL, D.PANEL_STATUS, D.ROOT_HELPER, D.LOG, os.environ.get("PATH"))
        D.STATE_CONF = os.path.join(self.d, "session.conf")
        D.STATEF = os.path.join(self.d, "display.json")
        D.CTL = os.path.join(self.d, "no-bridge.ctl")
        D.PANEL_STATUS = os.path.join(self.d, "no-panel.status")
        D.LOG = os.path.join(self.d, "display.log")
        helper = os.path.join(self.d, "settings-root")
        with open(helper, "w") as f:
            f.write("#!/bin/sh\necho \"root $*\" >> %s\n" % self.log)
        os.chmod(helper, 0o755)
        D.ROOT_HELPER = [helper]
        bindir = os.path.join(self.d, "bin")
        os.makedirs(bindir)
        with open(os.path.join(bindir, "omarchy-notification-send"), "w") as f:
            f.write("#!/bin/sh\necho \"notify $*\" >> %s\necho 7\n" % self.log)
        os.chmod(os.path.join(bindir, "omarchy-notification-send"), 0o755)
        with open(os.path.join(bindir, "omarkable-grid"), "w") as f:  # records what an open Settings page is told
            f.write("#!/bin/sh\necho \"grid $* (state: $(cat %s 2>/dev/null))\" >> %s\n" % (D.STATEF, self.log))
        os.chmod(os.path.join(bindir, "omarkable-grid"), 0o755)
        os.environ["PATH"] = bindir + os.pathsep + os.environ.get("PATH", "")

    def tearDown(self):
        import shutil
        (D.STATE_CONF, D.STATEF, D.CTL, D.PANEL_STATUS, D.ROOT_HELPER, D.LOG, path) = self.saved
        os.environ["PATH"] = path or ""
        shutil.rmtree(self.d, ignore_errors=True)

    def daemon(self, conf=""):
        with open(D.STATE_CONF, "w") as f:
            f.write(conf)
        dm = D.Daemon.__new__(D.Daemon)
        dm.conf = D.read_conf()
        dm.sway = FakeSway()
        dm.timers = {}
        dm.sensor = dm.fake = None
        dm.keyboard = True
        dm.orient = "landscape"
        dm.zones = dm.overlay = None
        dm.last_sleep = {}
        return dm

    def calls(self, want=1):
        import time
        for _ in range(60):  # the helpers run in the background
            try:
                with open(self.log) as f:
                    got = [ln.strip() for ln in f if ln.strip()]
            except OSError:
                got = []
            if len(got) >= want:
                return got
            time.sleep(0.05)
        return got

    def test_auto_by_default(self):
        self.assertEqual(D.DEFAULTS["OMK_PALM"], "auto")
        self.assertEqual(D.SAVE_KEYS["palm"], "OMK_PALM")
        self.assertEqual(self.daemon().state()["palm"], "auto")

    def test_a_press_switches_auto_and_on(self):
        dm = self.daemon()
        seen = []
        for want in ("on", "auto", "on"):
            self.assertIsNone(dm.command("palm next"))
            seen.append(dm.state()["palm"])
            self.assertEqual(dm.conf["OMK_PALM"], want)
        self.assertEqual(seen, ["on", "auto", "on"])
        self.assertEqual(self.daemon("OMK_PALM=off\n").state()["palm"], "auto")  # an unknown word reads as Auto

    def test_each_choice_is_saved_applied_and_announced(self):
        dm = self.daemon("OMK_PALM=auto\n")
        self.assertIsNone(dm.command("palm on"))
        got = self.calls(3)  # root set, the notice and the grid told
        self.assertIn("root set OMK_PALM on", got)
        self.assertEqual([c for c in got if c.startswith("root ") and "set" not in c], [])  # nothing else as root
        notes = [c for c in got if c.startswith("notify ")]
        self.assertEqual(len(notes), 1, got)
        self.assertIn("Palm rejection: On", notes[0])
        self.assertIn("input type:touch events disabled", dm.sway.cmds)

    def test_auto_turns_the_touch_screen_on_again(self):
        dm = self.daemon("OMK_PALM=on\n")
        self.assertIsNone(dm.command("palm auto"))
        self.assertEqual(dm.sway.cmds[-1], "input type:touch events enabled")
        got = self.calls(3)
        self.assertIn("root set OMK_PALM auto", got)
        self.assertTrue(any("Palm rejection: Auto" in c for c in got), got)

    def test_a_super_chord_is_not_a_lone_tap(self):
        """sway runs the lone reMarkable key's --release binding after a Super + finger or Super + pen
        window move too (a pointer button between the press and the release does not cancel it: sway
        1.12 keyboard.c, held_binding), so omarkable-gestures marks the chord and `palm next` leaves
        palm rejection alone; a lone tap, and an explicit choice, still switch it."""
        import time
        self.addCleanup(setattr, D, "CHORD", D.CHORD)
        D.CHORD = os.path.join(self.d, "omarkable-super.chord")
        dm = self.daemon("OMK_PALM=auto\n")

        def mark(text):
            with open(D.CHORD, "w") as f:
                f.write(text + "\n")
        mark("held")
        self.assertIsNone(dm.command("palm next"))
        self.assertEqual(dm.conf["OMK_PALM"], "auto", "Super is still held for a window move")
        mark("released %.3f" % time.monotonic())
        self.assertIsNone(dm.command("palm next"))
        self.assertEqual(dm.conf["OMK_PALM"], "auto", "the release that ended the move")
        self.assertEqual(self.calls(0), [], "nothing saved, nothing announced")
        mark("released %.3f" % (time.monotonic() - 5))
        self.assertIsNone(dm.command("palm next"))
        self.assertEqual(dm.conf["OMK_PALM"], "on", "a later lone tap switches again")
        os.unlink(D.CHORD)
        self.assertIsNone(dm.command("palm next"))
        self.assertEqual(dm.conf["OMK_PALM"], "auto")
        mark("held")
        self.assertIsNone(dm.command("palm on"))
        self.assertEqual(dm.conf["OMK_PALM"], "on", "Settings' explicit choice is never a chord")

    def test_key_and_cli_changes_reach_an_open_settings_page(self):
        """The owner's pass (2026-12-28): with Settings open, the reMarkable key tapped alone (or
        `omarkable-display palm` on the command line) switched palm rejection but the Settings row kept
        the old choice. The daemon writes its state, then tells the resident grid the new choice."""
        dm = self.daemon("OMK_PALM=auto\n")
        self.assertIsNone(dm.command("palm next"))
        grid = [c for c in self.calls(3) if c.startswith("grid ")]
        self.assertEqual(len(grid), 1, grid)
        self.assertTrue(grid[0].startswith("grid palm on (state: "), grid)
        self.assertIn('"palm": "on"', grid[0])  # the state file already says so when the grid reads it
        self.assertIsNone(dm.command("palm auto"))
        grid = [c for c in self.calls(6) if c.startswith("grid ")]
        self.assertEqual([c.split(" (")[0] for c in grid], ["grid palm on", "grid palm auto"], grid)
        self.assertIsNone(dm.command("palm restore"))  # the lock or the first run closing: silent
        import time
        time.sleep(0.3)
        self.assertEqual(len([c for c in self.calls(0) if c.startswith("grid ")]), 2)

    def test_pen_proximity_never_announces_or_redraws(self):
        """The operator's rule (2026-12-26): the notification appears only when the user presses the
        reMarkable key or picks a choice in Settings, never by itself. In Auto, libinput pauses touch
        while the pen is near on its own, silently; the pen coming and going (the bridge's pen flag,
        the motion sensor deciding around it), the daemon's start and a sway reload send no
        notification, save nothing and leave the palm setting alone."""
        import time
        saved_run = D.RUN
        D.RUN = self.d
        try:
            dm = self.daemon("OMK_PALM=auto\n")
            dm.apply_level = lambda: None
            flag = os.path.join(self.d, "omarkable-pen.active")
            for _ in range(3):  # the pen comes near and goes, three times, while the sensor reports
                open(flag, "w").close()
                dm.decide("sensor landscape")
                os.unlink(flag)
                dm.decide("sensor landscape")
            dm.apply_palm("auto")       # the daemon's start
            dm.command("reapply")       # a sway reload
            time.sleep(0.5)             # a background notice would have arrived by now
        finally:
            D.RUN = saved_run
        got = self.calls(0)
        self.assertEqual([c for c in got if c.startswith("notify ")], [], got)
        self.assertEqual([c for c in got if c.startswith("grid ")], [], got)  # no Settings redraw either
        self.assertEqual([c for c in got if "OMK_PALM" in c], [], got)
        self.assertEqual(dm.state()["palm"], "auto")
        self.assertEqual([c for c in dm.sway.cmds if "touch events disabled" in c], [])
        g = open(os.path.join(REPO, "rootfs", "bin", "omarkable-gestures"), encoding="utf-8").read()
        for word in ("omarchy-notification-send", "notify-send", "palm next"):
            self.assertNotIn(word, g)  # the pen and finger reader never announces or switches it

    def test_refused_words(self):
        dm = self.daemon()
        self.assertEqual(dm.command("palm maybe"), "palm: auto, on or next")
        self.assertEqual(dm.command("palm off"), "palm: auto, on or next")
        self.assertEqual(dm.conf.get("OMK_PALM", "auto"), "auto")

    def test_reapply_after_a_sway_reload_keeps_touch_off(self):
        dm = self.daemon("OMK_PALM=on\n")
        dm.apply_level = lambda: None
        dm.command("reapply")
        self.assertIn("input type:touch events disabled", dm.sway.cmds)

    def test_the_reMarkable_key_alone_is_the_binding(self):
        with open(os.path.join(REPO, "rootfs", "config", "sway", "config"), encoding="utf-8") as f:
            cfg = f.read()
        # KEY_RIGHTMETA (126, the reMarkable key) is xkb keycode 134; --release fires only for a tap
        # with no other key between press and release, so Super chords never cycle it.
        self.assertRegex(cfg, r"(?m)^bindcode --release 134 exec omarkable-display palm next$")
        # The owner (2026-12-27): Right Alt + the reMarkable key is a full refresh, beside Super+Ctrl+R
        # and the bar's refresh item. Right Alt is Alt (Mod1) in both shortcut styles (Mac style swaps
        # only the left Alt); sway hands the key event over before the key's own modifier counts, so the
        # chord matches Mod1+134 on the press, and the lone tap's --release binding (no modifiers) does
        # not fire while Alt is held.
        self.assertRegex(cfg, r"(?m)^bindcode Mod1\+134 exec omarkable-refresh$")
        kb = open(os.path.join(REPO, "rootfs", "bin", "omarkable-keybindings"), encoding="utf-8").read()
        self.assertIn('("reMarkable key", "Palm rejection: Auto or On", "--release 134")', kb)
        # on the sheet's refresh row (rM: the reMarkable key), which must stay one page at Medium
        self.assertIn('("S+Ctrl+R", "Full refresh; also RAlt+rM key", "$mod+Ctrl+r")', kb)

    def test_the_root_helper_takes_the_two_words(self):
        src = open(SETTINGS_ROOT, encoding="utf-8").read()
        self.assertIn('"OMK_PALM": ["auto", "on"]', src)

    def test_settings_shows_the_same_choice(self):
        row = grid_ns("palm_row")["palm_row"]
        self.assertEqual(row({"palm": "on"}, {"OMK_PALM": "auto"})[0], "on")        # the daemon's word
        self.assertEqual(row({}, {"OMK_PALM": "on"})[0], "on")                      # else the saved one
        self.assertEqual(row({}, {})[0], "auto")
        self.assertEqual(row({"palm": "bogus"}, {})[0], "auto")
        general = grid_method(grid_source(), "build_general")
        self.assertIn('self.row(box, "Palm rejection"', general)
        self.assertIn('self.display_set("palm", v)', general)

    def test_finger_gestures_rest_while_touch_is_off(self):
        g = open(os.path.join(REPO, "rootfs", "bin", "omarkable-gestures"), encoding="utf-8").read()
        self.assertIn("def display_palm():", g)
        self.assertIn('self.fingers_off = display_palm() == "on"', g)
        # a sync that changes the helper restarts its daemon (sway's exec, not exec_always, outlives a reload)
        apply = open(os.path.join(REPO, "device", "omk-apply.sh"), encoding="utf-8").read()
        self.assertIn("pkill -u $U -f 'bin/omarkable-gestures$'", apply)
        self.assertIn("grep -q '^share/bin/omarkable-gestures$' \"$CHANGED\"", apply)


class LockScreenOnTop(unittest.TestCase):
    """Nothing covers the PIN lock screen. sway draws layer-shell overlays (Omarchy Shell's menus, the
    bar's panels, the apps grid, notifications) above any fullscreen window, and a System menu opened by
    a command while locked showed on top of the PIN screen. While omarkable-lock is up, the omarchy-shell
    shim refuses calls that open something, the lock closes what is open (when it locks, when its window
    comes back, whenever a layer surface takes the keyboard), and Do Not Disturb holds notifications."""

    SHIM = os.path.join(REPO, "rootfs", "shims", "omarchy-shell")
    LOCK = os.path.join(REPO, "rootfs", "bin", "omarkable-lock")

    def setUp(self):
        import tempfile
        self.tmp = tempfile.mkdtemp(prefix="omk-lock-test.")
        self.run_dir = os.path.join(self.tmp, "run")
        self.bin = os.path.join(self.tmp, "fakebin")
        self.home = os.path.join(self.tmp, "home")
        for d in (self.run_dir, self.bin, self.home):
            os.makedirs(d)
        self.log = os.path.join(self.tmp, "calls.log")

    def tearDown(self):
        import shutil
        shutil.rmtree(self.tmp)

    def fake(self, name, body, where=None):
        p = os.path.join(where or self.bin, name)
        with open(p, "w") as f:
            f.write(body)
        os.chmod(p, 0o755)
        return p

    def calls(self):
        try:
            with open(self.log) as f:
                return f.read().splitlines()
        except OSError:
            return []

    # --- the shim
    def shim(self, *args, marker_pid=None):
        real = self.fake("real-omarchy-shell", '#!/bin/sh\necho "real $*" >> "%s"\n' % self.log)
        marker = os.path.join(self.run_dir, "omarkable-locked")
        if marker_pid is None:
            if os.path.exists(marker):
                os.remove(marker)
        else:
            with open(marker, "w") as f:
                f.write("%s\n" % marker_pid)
        env = {"PATH": "/usr/bin:/bin", "XDG_RUNTIME_DIR": self.run_dir, "OMK_REAL_OMARCHY_SHELL": real}
        return subprocess.run(["bash", self.SHIM] + list(args), env=env, capture_output=True, text=True, timeout=30)

    def test_shim_refuses_what_opens_while_locked(self):
        live = os.getpid()
        opening = (["shell", "toggle", "omarchy.menu", '{"menu":"system"}'], ["shell", "summon", "omarchy.power", "{}"],
                   ["shell", "togglePanelAt", "right", "3"], ["omarchy.power", "open"],
                   ["shell", "call", "omarchy.menu", "open", "{}"], ["omarchy.launcher", "show"])
        for args in opening:
            if os.path.exists(self.log):
                os.remove(self.log)
            r = self.shim(*args, marker_pid=live)
            self.assertEqual(r.returncode, 1, args)
            self.assertIn("locked", r.stderr)
            self.assertEqual(self.calls(), [], args)
            r = self.shim("-q", *args, marker_pid=live)
            self.assertEqual((r.returncode, r.stderr, self.calls()), (0, "", []), args)

    def test_shim_passes_everything_else_and_every_call_when_unlocked(self):
        live = os.getpid()
        for args in (["shell", "hideAll"], ["-q", "notifications", "setDnd", "on"], ["notifications", "isDnd"],
                     ["omarchy.menu", "refresh"], ["shell", "hide", "omarchy.menu"]):
            os.path.exists(self.log) and os.remove(self.log)
            r = self.shim(*args, marker_pid=live)
            self.assertEqual(r.returncode, 0, args)
            self.assertEqual(self.calls(), ["real " + " ".join(args)])
        dead = subprocess.Popen(["true"])
        dead.wait()
        for pid in (None, dead.pid, "garbage"):
            os.path.exists(self.log) and os.remove(self.log)
            r = self.shim("shell", "toggle", "omarchy.menu", "{}", marker_pid=pid)
            self.assertEqual(r.returncode, 0, pid)
            self.assertEqual(self.calls(), ["real shell toggle omarchy.menu {}"], pid)

    def test_upstream_reaches_the_shell_through_path(self):
        menu = upstream_file("bin/omarchy-menu")
        if not menu:
            self.skipTest("no upstream submodule")
        with open(menu) as f:
            self.assertIn("exec omarchy-shell shell toggle omarchy.menu", f.read())
        with open(os.path.join(REPO, "rootfs", "setup-chroot.sh")) as f:
            self.assertIn('for f in "$S"/shims/*; do [ -f "$f" ] && ln -sfn "$f" "/usr/local/bin/$(basename "$f")"', f.read())
        self.assertTrue(os.access(self.SHIM, os.X_OK))

    # --- the lock's first frame before Omarchy Shell's start (the session's start)
    def bar_start(self, guard_pid=None, mark_after=None, wait=None):
        """omarkable-bar run once (Omarchy Shell) with a fake tablet profile and quickshell: seconds from
        its start to quickshell's. guard_pid: the lock's guard file names it; mark_after: the lock's
        first-frame mark appears after that many seconds."""
        import time
        op = os.path.join(self.tmp, "omarchy")
        os.makedirs(os.path.join(op, "shell"), exist_ok=True)
        open(os.path.join(op, "shell", "shell.qml"), "w").close()
        stamp = os.path.join(self.tmp, "qs.started")
        self.fake("quickshell", '#!/bin/sh\n/usr/bin/python3 -c "import time; print(time.time())" > "%s"\n' % stamp)
        self.fake("omarkable-shell-profile", "#!/bin/sh\nexit 0\n")
        guard = os.path.join(self.run_dir, "omarkable-locked")
        mark = os.path.join(self.run_dir, "omarkable-lock-drawn")
        for f in (guard, mark, stamp):
            if os.path.exists(f):
                os.remove(f)
        if guard_pid is not None:
            with open(guard, "w") as f:
                f.write("%s\n" % guard_pid)
        env = {"PATH": self.bin + ":/usr/bin:/bin", "HOME": self.home, "XDG_RUNTIME_DIR": self.run_dir,
               "OMARCHY_PATH": op, "OMK_SHELL": "omarchy"}
        if wait is not None:
            env["OMK_BAR_LOCK_WAIT"] = str(wait)
        t0 = time.time()
        p = subprocess.Popen(["bash", os.path.join(REPO, "rootfs", "bin", "omarkable-bar")], env=env,
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        if mark_after is not None:
            time.sleep(mark_after)
            open(mark, "w").close()
        p.wait(timeout=60)
        with open(stamp) as f:
            return float(f.read()) - t0

    def test_bar_starts_the_shell_after_the_lock_frame(self):
        live = subprocess.Popen(["sleep", "60"])
        try:
            fast = self.bar_start()                                             # no lock: at once
            self.assertGreaterEqual(self.bar_start(guard_pid=live.pid, mark_after=2.0), 1.9)   # until the frame
            capped = self.bar_start(guard_pid=live.pid, wait=1)                 # no frame: OMK_BAR_LOCK_WAIT
            self.assertGreaterEqual(capped, 0.9)
            self.assertLess(capped, fast + 1.8)
        finally:
            live.kill()
            live.wait()
        dead = subprocess.Popen(["true"])
        dead.wait()
        self.assertLess(self.bar_start(guard_pid=dead.pid), fast + 0.8)        # a dead lock's guard: at once
        self.assertLess(fast, 1.5)

    def test_lock_clears_the_frame_mark_and_the_ui_leaves_it(self):
        mark = os.path.join(self.run_dir, "omarkable-lock-drawn")
        open(mark, "w").close()
        foot = ('#!/bin/sh\nif [ -e "%s" ]; then echo "foot mark" >> "%s"; else echo "foot nomark" >> "%s"; fi\n'
                'echo ok > "$OMK_UI_RESULT_FILE"\n' % (mark, self.log, self.log))
        self.run_lock(foot=foot)
        self.assertIn("foot nomark", self.calls())
        with open(os.path.join(REPO, "rootfs", "bin", "omarkable-firstrun-ui")) as f:
            ui = f.read()
        render = ui[ui.index("    def render(self"):ui.index("    def logo_escape(")]
        self.assertIn('"omarkable-lock-drawn"', render)
        self.assertIn('if self.mode == "lock" and not getattr(self, "lock_drawn", False):', render)

    # --- the lock
    def fake_status(self, lbin, kind="pin", shell_up=True, status=None):
        """The lock's status fakes: the UI (records a status call), the root helper (kind=...), sudo -n,
        and pgrep for Omarchy Shell's process (running, or not yet at the session's start)."""
        L = self.log
        self.fake("omarkable-firstrun-ui", '#!/bin/sh\necho "ui $*" >> "%s"\n[ "$1" = status ] && echo pin\n' % L, where=lbin)
        self.fake("omarkable-firstrun-root", '#!/bin/sh\n[ "$1" = status ] && printf "kind=%s\\nwait=0\\n"\n'
                  % kind, where=lbin)
        if status is not None:   # the helper's whole answer, as given
            self.fake("omarkable-firstrun-root", '#!/bin/sh\n[ "$1" = status ] && printf "%%b" "%s"\n' % status, where=lbin)
        self.fake("sudo", '#!/bin/sh\necho "sudo $*" >> "%s"\n[ "$1" = -n ] && shift\n'
                          'while case $1 in *=*) true ;; *) false ;; esac; do export "$1"; shift; done\nexec "$@"\n' % L)
        self.fake("pgrep", '#!/bin/sh\necho "pgrep $*" >> "%s"\nexit %d\n' % (L, 0 if shell_up else 1))

    def run_lock(self, dnd="off", stale_mark=False, focus_after=None, tree=None, kind="pin", shell_up=True,
                 foot=None, background=False, uptime=None, status=None, focus=0, storage=None, firstrun=True,
                 args=()):
        lbin = os.path.join(self.tmp, "lockbin")
        os.makedirs(lbin, exist_ok=True)
        import shutil
        shutil.copy(self.LOCK, os.path.join(lbin, "omarkable-lock"))
        os.chmod(os.path.join(lbin, "omarkable-lock"), 0o755)
        self.fake_status(lbin, kind, shell_up, status)
        state = os.path.join(self.tmp, "state")
        os.makedirs(state, exist_ok=True)
        if firstrun:
            open(os.path.join(state, "firstrun.done"), "w").close()
        elif os.path.exists(os.path.join(state, "firstrun.done")):
            os.remove(os.path.join(state, "firstrun.done"))
        L = self.log
        self.fake("flock", "#!/bin/sh\nexit 0\n")
        self.fake("pkill", '#!/bin/sh\necho "pkill $*" >> "%s"\nexit 1\n' % L)
        # get_seats: focus 0 (a layer surface holds the keyboard), or with focus_after the first answer
        # only (what hideAll closes), then the lock window's id
        seats = '[ { "name": "seat0", "focus": %s, "devices": [] } ]'
        if focus_after is None:
            ans = "echo '%s'" % (seats % focus)
        else:
            n = os.path.join(self.tmp, "seats.n")
            ans = ('if [ -e "%s" ]; then echo \'%s\'; else : > "%s"; echo \'%s\'; fi'
                   % (n, seats % focus_after, n, seats % 0))
        # get_tree: nothing by default; with tree, that JSON (the lock's window and what else is up)
        tree_ans = "cat '%s'" % self.write_tree(tree) if tree is not None else ":"
        self.fake("swaymsg", '#!/bin/sh\necho "swaymsg $*" >> "%s"\n'
                             'case "$*" in *get_version*) [ -e "%s" ] && exit 1 ;; esac\n'
                             'case "$*" in *get_seats*) %s ;; *get_tree*) %s ;; esac\n'
                  % (L, os.path.join(self.tmp, "sway-gone"), ans, tree_ans))
        self.fake("wtype", '#!/bin/sh\necho "wtype $*" >> "%s"\n' % L)
        # like upstream's: -q drops the reply (so isDnd answers only without it)
        self.fake("omarchy-shell", '#!/bin/sh\necho "omarchy-shell $*" >> "%s"\n'
                                   '[ "$*" = "notifications isDnd" ] && echo %s\nexit 0\n' % (L, dnd))
        guard = os.path.join(self.run_dir, "omarkable-locked")
        # foot: the lock window. It records what was in place when it opened, waits for the watcher's
        # first rounds (two of them, so a round's Escape is in), then enters the PIN (the result file).
        self.fake("foot", '#!/bin/sh\n'
                          'echo "foot guard=$(cat "%s" 2>/dev/null) $*" >> "%s"\n'
                          'i=0; while [ $i -lt 50 ]; do\n'
                          '  [ "$(grep -c "shell hideAll" "%s")" -ge 3 ] && grep -q "isDnd" "%s" && [ "$(grep -c get_seats "%s")" -ge 3 ] && break\n'
                          '  sleep 0.1; i=$((i + 1)); done\n'
                          'echo ok > "$OMK_UI_RESULT_FILE"\n' % (guard, L, L, L, L))
        if foot is not None:
            self.fake("foot", foot)
        mark = os.path.join(self.home, ".local", "state", "omarkable", "lock-dnd")
        if stale_mark:
            os.makedirs(os.path.dirname(mark), exist_ok=True)
            open(mark, "w").close()
        env = {"PATH": self.bin + ":/usr/bin:/bin", "HOME": self.home, "XDG_RUNTIME_DIR": self.run_dir,
               "OMK_STATE_DIR": state, "OMK_SHARE": self.tmp, "OMK_LOCK_WATCH_SECS": "0.2",
               "OMK_STORAGE_STATE_FILE": os.path.join(self.tmp, "storage.state")}
        if storage is not None:   # omarkable-storage's state file (/run/omarkable/storage.state), as given
            with open(env["OMK_STORAGE_STATE_FILE"], "w") as f:
                f.write(storage)
        elif os.path.exists(env["OMK_STORAGE_STATE_FILE"]):
            os.remove(env["OMK_STORAGE_STATE_FILE"])
        if uptime is not None:   # the clock the lock stamps its status with (/proc/uptime on the tablet)
            env["OMK_UPTIME"] = os.path.join(self.tmp, "uptime")
            with open(env["OMK_UPTIME"], "w") as f:
                f.write(uptime)
        if background:
            return subprocess.Popen(["sh", os.path.join(lbin, "omarkable-lock")] + list(args), env=env,
                                    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True), guard, mark
        r = subprocess.run(["sh", os.path.join(lbin, "omarkable-lock")] + list(args), env=env, capture_output=True,
                           text=True, timeout=60)
        return r, guard, mark

    def write_tree(self, tree):
        path = os.path.join(self.tmp, "tree.json")
        with open(path, "w") as f:
            json.dump(tree, f)
        return path

    @staticmethod
    def lock_tree(lock_mode, other_mode):
        """sway's tree with the lock window (fullscreen_mode lock_mode) and DOOM (other_mode) on workspace 1."""
        return {"type": "root", "fullscreen_mode": 0, "nodes": [{"type": "output", "name": "HEADLESS-1", "nodes": [
            {"type": "workspace", "name": "1", "fullscreen_mode": 1, "nodes": [
                {"type": "con", "app_id": "omarkable-lock", "name": "omarkable locked", "fullscreen_mode": lock_mode,
                 "focused": lock_mode != 0, "nodes": []},
                {"type": "con", "app_id": "org.omarkable.doom", "fullscreen_mode": other_mode,
                 "focused": lock_mode == 0, "nodes": []}]}]}]}

    REASSERT = 'swaymsg -q [app_id="^omarkable-lock$"] fullscreen enable global, focus'

    def test_lock_takes_the_screen_back_from_a_fullscreen_app(self):
        # On the tablet (2026-12-28) DOOM started while the PIN lock was up went fullscreen on its
        # workspace: sway dropped the lock window's global fullscreen and gave DOOM the screen and the
        # keyboard. The watcher puts the lock back on top, fullscreen on every output, focused.
        r, guard, mark = self.run_lock(tree=self.lock_tree(0, 1))
        self.assertEqual(r.returncode, 0, r.stderr)
        calls = self.calls()
        self.assertIn(self.REASSERT, calls)
        self.assertGreaterEqual(calls.count(self.REASSERT), 2, calls)   # every round the tree says so

    def test_lock_leaves_sway_alone_while_it_holds_the_screen(self):
        # the lock window already holds global fullscreen (mode 2): no command at all, no redraw
        r, guard, mark = self.run_lock(tree=self.lock_tree(2, 0))
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertTrue(any("get_tree" in c for c in self.calls()))
        self.assertNotIn(self.REASSERT, self.calls())

    # --- the lock screen's start and stop (tablet, 2026-12-29)
    def test_lock_asks_the_root_helper_for_the_pin_kind_not_the_ui(self):
        # The UI's Python only for the window: the status straight from the root helper (sudo -n).
        r, guard, mark = self.run_lock()
        self.assertEqual(r.returncode, 0, r.stderr)
        calls = self.calls()
        self.assertTrue(any(c.startswith("sudo -n ") and c.endswith("omarkable-firstrun-root status") for c in calls),
                        calls)
        self.assertNotIn("ui status", calls)
        self.assertTrue(any(c.startswith("foot ") for c in calls), calls)

    # --- the reMarkable passcode pad (reMarkable OS 3.30 with a passcode: omarkable-storage's state asks)
    ASKS = ("OMK_STORAGE_STATE=fallback\nOMK_STORAGE_REASON=\"the reMarkable asks for its passcode\"\n"
            "OMK_STORAGE_ASK=passcode\nOMK_STORAGE_PASSCODE_LEFT=3\n")
    OPEN = "OMK_STORAGE_STATE=data\nOMK_STORAGE_REASON=\"the home is on the data partition\"\n"

    def windows(self):
        """What each lock window was opened for: the UI mode at the end of foot's command line."""
        return [c.rsplit(" ", 1)[1] for c in self.calls() if c.startswith("foot ")]

    def test_passcode_pad_is_the_first_screen_then_the_pin_lock(self):
        # the pad comes first, under the lock's own guard (nothing opens over it) and its sway mode; any
        # answer (skip, or an unlock whose session restart did not come) goes on to the PIN lock as before
        r, guard, mark = self.run_lock(storage=self.ASKS)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.windows(), ["passcode", "lock"], self.calls())
        calls = self.calls()
        pad = next(c for c in calls if c.startswith("foot ") and c.endswith(" passcode"))
        self.assertRegex(pad, r"^foot guard=\d+ .*-a omarkable-lock -T omarkable locked ")
        self.assertLess(calls.index("swaymsg -q mode omarkable-locked"), calls.index(pad))
        self.assertTrue(os.path.exists(os.path.join(self.run_dir, "omarkable-passcode.done")))

    def test_no_pad_when_the_data_partition_never_asks(self):
        # reMarkable OS 3.29.1.0 (homekey never asks), the home already open, light mode (no state file)
        for storage in (self.OPEN, None):
            if os.path.exists(self.log):
                os.remove(self.log)
            r, guard, mark = self.run_lock(storage=storage)
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertEqual(self.windows(), ["lock"], (storage, self.calls()))

    def test_pad_once_per_start_a_wake_after_it_asks_no_more(self):
        open(os.path.join(self.run_dir, "omarkable-passcode.done"), "w").close()
        r, guard, mark = self.run_lock(storage=self.ASKS)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.windows(), ["lock"], self.calls())

    def test_pad_without_a_pin_or_before_the_first_run(self):
        # no PIN set: the pad alone, then the desktop; --passcode (omarkable-firstrun before the wizard):
        # the pad alone, never the PIN lock; both leave sway's locked mode
        r, guard, mark = self.run_lock(storage=self.ASKS, kind="none")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.windows(), ["passcode"], self.calls())
        self.assertIn("swaymsg -q mode default", self.calls())
        self.assertFalse(os.path.exists(guard))
        os.remove(self.log)
        os.remove(os.path.join(self.run_dir, "omarkable-passcode.done"))
        r, guard, mark = self.run_lock(storage=self.ASKS, firstrun=False, args=("--passcode",))
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.windows(), ["passcode"], self.calls())
        self.assertIn("swaymsg -q mode default", self.calls())
        os.remove(self.log)
        r, guard, mark = self.run_lock(storage=self.OPEN, firstrun=False, args=("--passcode",))
        self.assertEqual((r.returncode, self.windows()), (0, []), self.calls())
        with open(os.path.join(REPO, "rootfs", "bin", "omarkable-firstrun")) as f:
            fr = f.read()
        self.assertIn('"$bin/omarkable-lock" --passcode', fr[fr.index("  --startup)"):fr.index("  --if-needed)")])

    def test_passcode_flag_after_the_first_run_still_asks_the_pin(self):
        # --passcode means the pad alone only before the first run (no PIN yet); after it, never a way past
        # the PIN (Cerebras deep review, low)
        r, guard, mark = self.run_lock(storage=self.ASKS, args=("--passcode",))
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.windows(), ["passcode", "lock"], self.calls())

    def test_pad_closed_without_an_answer_comes_back(self):
        # the pad's window dies without an answer (a crash): it is shown again, never the desktop
        n = os.path.join(self.tmp, "foot.n")
        foot = ('#!/bin/sh\necho "foot $*" >> "%s"\n'
                'case "$*" in *passcode) [ -e "%s" ] || { : > "%s"; exit 1; } ;; esac\n'
                'echo ok > "$OMK_UI_RESULT_FILE"\n' % (self.log, n, n))
        r, guard, mark = self.run_lock(storage=self.ASKS, foot=foot)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.windows(), ["passcode", "passcode", "lock"], self.calls())

    # --- the on-screen keyboard over the PIN lock (battery study, 2026-12-30: wvkbd, which the owner had
    # shown, stayed drawn over the lock screen and covered the PIN pad's lower rows)
    def run_lock_osk(self, before, kind="pin", show_during=False, storage=None):
        """A lock with the keyboard `before` (shown or hidden); its window records the keyboard's state,
        with show_during something shows it while the lock is up. Returns (state seen by the window, the
        state after unlock, omarkable-osk calls, the mark left behind)."""
        st = os.path.join(self.run_dir, "omarkable-osk.state")
        with open(st, "w") as f:
            f.write(before + "\n")
        self.fake("omarkable-osk", '#!/bin/sh\necho "osk $*" >> "%s"\n'
                                   'case $1 in show) echo shown > "%s" ;; hide) echo hidden > "%s" ;; esac\n'
                                   % (self.log, st, st))
        during = ('echo shown > "%s"\ni=0; while [ $i -lt 40 ] && [ "$(cat "%s")" = shown ]; do sleep 0.1; i=$((i + 1)); done\n'
                  'echo "footosk2 $(cat "%s")" >> "%s"\n' % (st, st, st, self.log)) if show_during else ""
        foot = ('#!/bin/sh\necho "footosk $(cat "%s")" >> "%s"\n%ssleep 0.5\necho ok > "$OMK_UI_RESULT_FILE"\n'
                % (st, self.log, during))
        r, guard, mark = self.run_lock(kind=kind, foot=foot, storage=storage)
        self.assertEqual(r.returncode, 0, r.stderr)
        time.sleep(0.3)   # the keyboard's restore runs detached
        calls = self.calls()
        seen = [c.split(" ", 1)[1] for c in calls if c.startswith("footosk ")]
        with open(st) as f:
            after = f.read().strip()
        oskmark = os.path.join(self.home, ".local", "state", "omarkable", "lock-osk")
        return seen, after, [c for c in calls if c.startswith("osk ")], os.path.exists(oskmark), calls

    def test_pin_lock_puts_the_keyboard_away_and_back(self):
        seen, after, osk, marked, _calls = self.run_lock_osk("shown")
        self.assertEqual(seen, ["hidden"])           # the PIN pad is clear when the window opens
        self.assertEqual(osk, ["osk hide", "osk show"])
        self.assertEqual(after, "shown")             # the owner's keyboard again after the right PIN
        self.assertFalse(marked)

    def test_pin_lock_leaves_a_hidden_keyboard_hidden(self):
        seen, after, osk, marked, _calls = self.run_lock_osk("hidden")
        self.assertEqual((seen, after, osk, marked), (["hidden"], "hidden", [], False))

    def test_passphrase_lock_keeps_the_keyboard(self):
        # a passphrase is typed: without the Type Folio the on-screen keyboard is how
        seen, after, osk, marked, _calls = self.run_lock_osk("shown", kind="passphrase")
        self.assertEqual((seen, after, osk, marked), (["shown"], "shown", [], False))

    def test_passcode_pad_puts_the_keyboard_away_even_before_a_passphrase_lock(self):
        # digits only, on the pad or the Folio: no on-screen keyboard over the pad, whatever the PIN's kind;
        # the passphrase lock after it gets the owner's keyboard back, the PIN lock after the right PIN
        seen, after, osk, marked, _calls = self.run_lock_osk("shown", kind="passphrase", storage=self.ASKS)
        self.assertEqual(seen, ["hidden", "shown"], _calls)
        self.assertEqual((after, marked), ("shown", False))
        if os.path.exists(self.log):
            os.remove(self.log)
        os.remove(os.path.join(self.run_dir, "omarkable-passcode.done"))
        seen, after, osk, marked, _calls = self.run_lock_osk("shown", storage=self.ASKS)
        self.assertEqual(seen, ["hidden", "hidden"], _calls)
        self.assertEqual((after, marked), ("shown", False))

    def test_a_stale_pad_mark_does_not_take_a_passphrase_lock_keyboard(self):
        # a pad that crashed left its mark; the lock started again after the partition opened (no ask now)
        # keeps the passphrase's keyboard (Cerebras deep review, low)
        open(os.path.join(self.run_dir, "omarkable-passcode.up"), "w").close()
        seen, after, osk, marked, _calls = self.run_lock_osk("shown", kind="passphrase", storage=self.OPEN)
        self.assertEqual((seen, after, osk, marked), (["shown"], "shown", [], False), _calls)
        self.assertFalse(os.path.exists(os.path.join(self.run_dir, "omarkable-passcode.up")))

    def test_keyboard_shown_during_a_pin_lock_goes_away_and_stays_away(self):
        # something shows it while the PIN is asked (a tap through, a script): the watcher hides it, and
        # the unlock does not bring back a keyboard the owner did not have
        seen, after, osk, marked, calls = self.run_lock_osk("hidden", show_during=True)
        self.assertIn("footosk2 hidden", calls)
        self.assertEqual((after, marked), ("hidden", False))
        self.assertNotIn("osk show", osk)

    def footenv_lock(self, kind):
        # foot: records the status the lock handed to its window; the first window closes without the PIN
        # (the loop shows it again), the second takes the PIN
        n = os.path.join(self.tmp, "foot.n")
        foot = ('#!/bin/sh\nn=$(cat "%s" 2>/dev/null || echo 0); n=$((n + 1)); echo $n > "%s"\n'
                'echo "footenv $n [$OMK_LOCK_STATUS]" >> "%s"\n'
                '[ $n -ge 2 ] && echo ok > "$OMK_UI_RESULT_FILE"\nexit 0\n' % (n, n, self.log))
        r, guard, mark = self.run_lock(kind=kind, foot=foot, uptime="123.45 67.89\n")
        self.assertEqual(r.returncode, 0, r.stderr)
        return [c for c in self.calls() if c.startswith("footenv ")]

    def test_lock_hands_its_status_to_the_first_window_only(self):
        # The UI's own second status call (sudo and the root helper's Python again) cost the lock screen
        # about a second at every start (tablet 2026-12-29): the first window gets the lock's answer, stamped
        # with the uptime after it came, and asks again itself only after its first frame. A window shown
        # again asks the helper itself (a failed try since may have changed the wait).
        self.assertEqual(self.footenv_lock("pin"), ["footenv 1 [kind=pin wait=0 at=123.45]", "footenv 2 []"])
        self.assertEqual(sum(1 for c in self.calls() if c.endswith("omarkable-firstrun-root status")), 1, self.calls())

    def test_lock_forks_no_sed_or_dirname_before_its_window(self):
        # While the session's programs start, each fork took about 0.1 s of the lock screen (tablet
        # 2026-12-29): the lock finds its folders and reads the helper's answer with the shell alone.
        for tool in ("sed", "dirname"):
            self.fake(tool, '#!/bin/sh\necho "%s $*" >> "%s"\nexec /usr/bin/%s "$@"\n' % (tool, self.log, tool))
        self.assertEqual(self.footenv_lock("pin")[0], "footenv 1 [kind=pin wait=0 at=123.45]")
        calls = self.calls()
        first_foot = next(i for i, c in enumerate(calls) if c.startswith("footenv "))
        self.assertEqual([c for c in calls[:first_foot] if c.split()[0] in ("sed", "dirname")], [], calls)

    def test_lock_reads_the_first_kind_and_wait_lines(self):
        # the helper's answer in any order: the first kind= and the first wait= line count, as with sed before
        n = os.path.join(self.tmp, "foot.n")
        foot = ('#!/bin/sh\nn=$(cat "%s" 2>/dev/null || echo 0); n=$((n + 1)); echo $n > "%s"\n'
                'echo "footenv $n [$OMK_LOCK_STATUS]" >> "%s"\necho ok > "$OMK_UI_RESULT_FILE"\nexit 0\n' % (n, n, self.log))
        for text, want in (("done=1\\nwait=30\\nkind=passphrase\\nfailures=5\\nkind=pin\\nwait=7\\n",
                            "footenv 1 [kind=passphrase wait=30 at=123.45]"),
                           ("kind=pin\\nwait=\\nwait=9\\n", "footenv 1 []"),
                           ("kind=pin\\nwait=12x\\n", "footenv 1 []"),
                           ("xkind=none\\nkind=pin\\n wait=3\\nwait=4", "footenv 1 [kind=pin wait=4 at=123.45]")):
            for f in (self.log, n):
                os.path.exists(f) and os.remove(f)
            r, guard, mark = self.run_lock(foot=foot, uptime="123.45 67.89\n", status=text)
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertEqual([c for c in self.calls() if c.startswith("footenv ")], [want], text)

    def test_root_helper_loads_little_for_status(self):
        # The lock's status call at the session's start: hmac, re, secrets, string and subprocess took 0.15 s
        # of the helper's 0.27 s (idle) and the call 1.5 to 2.1 s there (tablet 2026-12-29). Here as a non-root
        # user the helper stops at its root check, after its module-level imports.
        helper = os.path.join(REPO, "rootfs", "bin", "omarkable-firstrun-root")
        r = subprocess.run(["python3", "-I", "-X", "importtime", helper, "status"], capture_output=True, text=True,
                           timeout=60, env={"PATH": "/usr/bin:/bin"})
        if os.geteuid() == 0:
            self.skipTest("root: the helper would run")
        self.assertIn("must run as root", r.stderr)
        loaded = {l.split("|")[-1].strip() for l in r.stderr.splitlines() if l.startswith("import time:")}
        self.assertEqual(loaded & {"hmac", "re", "secrets", "string", "subprocess"}, set())

    def test_lock_hands_no_status_but_a_pin_or_passphrase(self):
        # a reset (the UI asks for a new PIN) or no answer: the UI asks the helper itself, as before
        self.assertEqual(self.footenv_lock("passphrase")[0], "footenv 1 [kind=passphrase wait=0 at=123.45]")
        for kind in ("reset", "error"):
            os.remove(self.log)
            os.remove(os.path.join(self.tmp, "foot.n"))
            self.assertEqual(self.footenv_lock(kind)[0], "footenv 1 []", kind)

    def test_lock_without_a_pin_shows_nothing(self):
        r, guard, mark = self.run_lock(kind="none")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertFalse(any(c.startswith("foot ") for c in self.calls()), self.calls())
        self.assertFalse(os.path.exists(guard))

    def test_lock_without_omarchy_shell_skips_its_hideall(self):
        # No quickshell yet (the session's start): nothing of the shell to close, no qs ipc fallback. The
        # watcher's Do Not Disturb question waits for the shell too: without it upstream's omarchy-shell
        # falls back to `qs ipc` (about 0.6 s per call while the session starts), every round, beside the
        # lock's first frame.
        foot = ('#!/bin/sh\necho "foot $*" >> "%s"\ni=0; while [ $i -lt 50 ]; do\n'
                '  [ "$(grep -c get_seats "%s")" -ge 3 ] && break; sleep 0.1; i=$((i + 1)); done\n'
                'echo ok > "$OMK_UI_RESULT_FILE"\n' % (self.log, self.log))
        r, guard, mark = self.run_lock(shell_up=False, foot=foot)
        self.assertEqual(r.returncode, 0, r.stderr)
        calls = self.calls()
        self.assertNotIn("omarchy-shell -q shell hideAll", calls)
        self.assertTrue(any(c.startswith("pkill -x ") and "fuzzel" in c and "wmenu" in c for c in calls), calls)
        self.assertGreaterEqual(sum(c.startswith("swaymsg -t get_seats") for c in calls), 3, calls)
        self.assertFalse(any("isDnd" in c or "setDnd" in c for c in calls), calls)

    def test_lock_runs_its_ui_through_the_compile_cache_runner(self):
        # share/lib/omarkable_pyrun.py beside share/bin, executable: the window runs the UI through it (the
        # UI's bytecode from the install, device/tests/test-firstrun-screens.py checks the runner itself);
        # no runner, or one that is not executable: the UI itself, as before. The rest unchanged: the PIN.
        lib = os.path.join(self.tmp, "lib")
        os.makedirs(lib, exist_ok=True)
        pyrun = os.path.join(lib, "omarkable_pyrun.py")
        ui = os.path.join(os.path.realpath(self.tmp), "lockbin", "omarkable-firstrun-ui")   # readlink -f's
        real = os.path.join(os.path.realpath(self.tmp), "lib", "omarkable_pyrun.py")
        for mode, want in ((0o755, real + " " + ui + " lock"), (0o644, ui + " lock"), (None, ui + " lock")):
            if mode is None:
                os.unlink(pyrun)
            else:
                with open(pyrun, "w") as f:
                    f.write("#!/bin/sh\nexit 1\n")
                os.chmod(pyrun, mode)
            open(self.log, "w").close()
            r, guard, _ = self.run_lock()
            self.assertEqual(r.returncode, 0, r.stderr)
            foot = [ln for ln in self.calls() if ln.startswith("foot ")]
            self.assertEqual(len(foot), 1, (mode, foot))
            self.assertTrue(foot[0].endswith(" -- " + want), (mode, foot[0]))
            self.assertFalse(os.path.exists(guard))

    def test_lock_forks_little_between_its_answer_and_its_window(self):
        # While the session's programs start each fork took about 0.1 s of the lock screen (tablet
        # 2026-12-29). From the helper's answer to the first window the lock ran `id -u` twice more, closed
        # what was open twice (pgrep and two pkill each time) and removed two files that were not there.
        for tool, real in (("id", shutil.which("id")), ("rm", shutil.which("rm"))):
            self.fake(tool, '#!/bin/sh\necho "%s $*" >> "%s"\nexec %s "$@"\n' % (tool, self.log, real))
        foot = '#!/bin/sh\necho "foot $*" >> "%s"\necho ok > "$OMK_UI_RESULT_FILE"\n' % self.log
        r, guard, mark = self.run_lock(foot=foot, shell_up=False, focus=7)   # the watcher closes nothing
        self.assertEqual(r.returncode, 0, r.stderr)
        calls = self.calls()
        first = next(i for i, c in enumerate(calls) if c.startswith("foot "))
        after = next(i for i, c in enumerate(calls) if c.startswith("sudo "))
        before = [c.split()[0] for c in calls[after:first]]
        self.assertEqual(before.count("id"), 0, calls)       # once, before the helper's answer
        self.assertNotIn("rm", before, calls)                 # nothing there to remove
        self.assertEqual(before.count("pkill"), 1, calls)     # what is open closed once, right before it
        self.assertLessEqual(before.count("pgrep"), 2, calls)  # that once, and the watcher's is-the-shell-up
        self.assertNotIn("omarchy-shell", before, calls)       # no shell yet: no qs ipc fallback either
        self.assertEqual([c.split()[0] for c in calls[:after]], ["id"], calls)
        # still closed after the locked mode and before the window (the watcher's own swaymsg calls may land
        # between the two in the log: no exact neighbour)
        mode_i = next(i for i, c in enumerate(calls) if c.startswith("swaymsg -q mode omarkable-locked"))
        pkill_i = next(i for i, c in enumerate(calls) if c.startswith("pkill "))
        self.assertLess(mode_i, pkill_i, calls)
        self.assertLess(pkill_i, first, calls)

    # the lock window: ends on TERM, and cannot open once sway is gone
    def blocking_foot(self):
        return ('#!/bin/sh\n[ -e "%s" ] && exit 1\ntrap "exit 0" TERM\nwhile :; do sleep 0.1; done\n'
                % os.path.join(self.tmp, "sway-gone"))

    def term_lock(self, sway_gone, sway_goes_after=None):
        import signal, time
        p, guard, mark = self.run_lock(foot=self.blocking_foot(), background=True)
        try:
            for _ in range(100):
                if any(c.startswith("swaymsg -q mode omarkable-locked") for c in self.calls()):
                    break
                time.sleep(0.05)
            time.sleep(0.3)
            if sway_gone:
                open(os.path.join(self.tmp, "sway-gone"), "w").close()
            os.killpg(p.pid, signal.SIGTERM)   # the whole session gets the TERM, as logind sends it
            t0 = time.monotonic()
            if sway_goes_after is not None:
                time.sleep(sway_goes_after)
                open(os.path.join(self.tmp, "sway-gone"), "w").close()
            try:
                rc = p.wait(timeout=4)
            except subprocess.TimeoutExpired:
                rc = None
            return rc, time.monotonic() - t0, guard
        finally:
            try:
                os.killpg(p.pid, signal.SIGKILL)
            except OSError:
                pass
            p.wait()

    def test_lock_ends_on_term_once_sway_is_gone(self):
        # A restart from the lock screen: the lock ignored the TERM and logind waited until it was
        # killed (2.5 s). With sway gone there is nothing to guard: it ends at once, guard left (no PIN).
        rc, took, guard = self.term_lock(sway_gone=True)
        self.assertEqual(rc, 0)
        self.assertLess(took, 2.0)
        self.assertTrue(os.path.exists(guard))

    def test_lock_ends_soon_when_sway_goes_just_after_the_term(self):
        # sway still answered when the TERM came (the session's stop TERMs everything at once): the
        # lock ends once its window has closed and sway is gone, not at logind's KILL.
        rc, took, guard = self.term_lock(sway_gone=False, sway_goes_after=0.3)
        self.assertEqual(rc, 0)
        self.assertLess(took, 3.0)
        self.assertTrue(os.path.exists(guard))

    def test_lock_stays_on_term_while_sway_answers(self):
        rc, took, guard = self.term_lock(sway_gone=False)
        self.assertIsNone(rc)

    def test_lock_closes_overlays_and_marks_itself_while_up(self):
        r, guard, mark = self.run_lock()
        self.assertEqual(r.returncode, 0, r.stderr)
        calls = self.calls()
        foot = [c for c in calls if c.startswith("foot ")]
        self.assertEqual(len(foot), 1, calls)
        self.assertRegex(foot[0], r"^foot guard=[0-9]+ ")             # the shim's marker names the lock
        before = calls[:calls.index(foot[0])]
        self.assertIn("omarchy-shell -q shell hideAll", before)       # what was open is closed first
        self.assertIn("pkill -x fuzzel|wmenu", before)                # one pkill for both menus
        self.assertIn("swaymsg -q mode omarkable-locked", before)
        # the watcher: a layer surface holding the keyboard (seat focus 0) is closed while locked
        self.assertGreaterEqual(sum(c == "omarchy-shell -q shell hideAll" for c in calls), 3, calls)
        self.assertTrue(any("get_seats" in c for c in calls))
        # notifications: Do Not Disturb while locked, back off after the PIN
        on = calls.index("omarchy-shell -q notifications setDnd on")
        off = calls.index("omarchy-shell -q notifications setDnd off")
        self.assertLess(on, off)
        self.assertGreater(off, calls.index(foot[0]))
        self.assertFalse(os.path.exists(guard))                        # unlocked: the shim lets calls through
        self.assertFalse(os.path.exists(mark))
        self.assertEqual(calls[-1] if calls[-1].startswith("swaymsg -q mode") else
                         [c for c in calls if c.startswith("swaymsg -q mode")][-1], "swaymsg -q mode default")

    def test_lock_cancels_an_authentication_dialog_over_it(self):
        # Omarchy Shell's polkit dialog (a keepLoaded shell service, no IPC, hideAll leaves it) took the
        # keyboard over the PIN screen on the tablet (2026-12-28): a PIN typed to unlock went into it.
        # Still holding the keyboard after hideAll: Escape, the dialog's own Cancel.
        r, guard, mark = self.run_lock()
        self.assertEqual(r.returncode, 0, r.stderr)
        calls = self.calls()
        self.assertIn("wtype -k Escape", calls)
        first = calls.index("wtype -k Escape")
        self.assertTrue(any("shell hideAll" in c for c in calls[:first]), calls)
        self.assertIn("get_seats", calls[first - 1])          # asked again right before the Escape

    def test_lock_sends_no_escape_when_hideall_closed_it(self):
        # what hideAll closed (a menu) gives the keyboard back to the lock window: no Escape into the PIN
        r, guard, mark = self.run_lock(focus_after=13)
        self.assertEqual(r.returncode, 0, r.stderr)
        calls = self.calls()
        self.assertTrue(sum("get_seats" in c for c in calls) >= 2, calls)
        self.assertNotIn("wtype -k Escape", calls)

    def test_lock_leaves_a_users_do_not_disturb_alone(self):
        r, guard, mark = self.run_lock(dnd="on")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertFalse([c for c in self.calls() if "setDnd" in c])
        self.assertFalse(os.path.exists(mark))

    def start_lock(self, foot_body, cwd):
        """omarkable-lock in the background with fakes; foot_body is the fake foot's script (sh)."""
        lbin = os.path.join(self.tmp, "lockbin")
        os.makedirs(lbin, exist_ok=True)
        import shutil
        shutil.copy(self.LOCK, os.path.join(lbin, "omarkable-lock"))
        os.chmod(os.path.join(lbin, "omarkable-lock"), 0o755)
        self.fake_status(lbin)
        state = os.path.join(self.tmp, "state")
        os.makedirs(state, exist_ok=True)
        open(os.path.join(state, "firstrun.done"), "w").close()
        L = self.log
        self.fake("flock", "#!/bin/sh\nexit 0\n")
        self.fake("pkill", '#!/bin/sh\necho "pkill $*" >> "%s"\nexit 1\n' % L)
        self.fake("swaymsg", '#!/bin/sh\necho "swaymsg $*" >> "%s"\n' % L)
        self.fake("omarchy-shell", '#!/bin/sh\necho "omarchy-shell $*" >> "%s"\n'
                                   '[ "$*" = "notifications isDnd" ] && echo off\nexit 0\n' % L)
        self.fake("foot", foot_body)
        env = {"PATH": self.bin + ":/usr/bin:/bin", "HOME": self.home, "XDG_RUNTIME_DIR": self.run_dir,
               "OMK_STATE_DIR": state, "OMK_SHARE": self.tmp, "OMK_LOCK_WATCH_SECS": "0.2"}
        return subprocess.Popen(["sh", os.path.join(lbin, "omarkable-lock")], env=env, cwd=cwd,
                                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    def foot_script(self, first):
        """A fake lock window: records its folder; the first window ends without the PIN after FIRST
        seconds (its own end, a TERM or a kill of the lock around it); the next one enters the PIN."""
        n = os.path.join(self.tmp, "foot.count")
        return ('#!/bin/sh\nn=$(cat "%s" 2>/dev/null || echo 0); n=$((n + 1)); echo $n > "%s"\n'
                'echo "foot $n cwd=$(pwd)" >> "%s"\n'
                'if [ $n = 1 ]; then sleep %s; exit 0; fi\n'
                'echo ok > "$OMK_UI_RESULT_FILE"\n' % (n, n, self.log, first))

    def wait_for(self, pred, secs=20):
        import time
        end = time.monotonic() + secs
        while time.monotonic() < end:
            if pred():
                return True
            time.sleep(0.1)
        return False

    def test_lock_runs_from_the_home_whoever_starts_it(self):
        # an agent's relock from /root (a folder the session user cannot enter) left foot unable to
        # start the screen: the lock loops with nothing on the screen
        elsewhere = os.path.join(self.tmp, "elsewhere")
        os.makedirs(elsewhere)
        p = self.start_lock(self.foot_script(0), cwd=elsewhere)
        self.assertEqual(p.wait(timeout=60), 0)
        foot = [c for c in self.calls() if c.startswith("foot ")]
        self.assertTrue(foot, self.calls())
        self.assertTrue(all(c.endswith("cwd=" + os.path.realpath(self.home)) or c.endswith("cwd=" + self.home)
                            for c in foot), foot)

    def test_term_does_not_unlock(self):
        import signal
        p = self.start_lock(self.foot_script(2), cwd=self.home)
        self.assertTrue(self.wait_for(lambda: any(c.startswith("foot 1") for c in self.calls())))
        p.send_signal(signal.SIGTERM)
        self.assertEqual(p.wait(timeout=60), 0)
        calls = self.calls()
        self.assertTrue(any(c.startswith("foot 2") for c in calls), calls)       # shown again, still locked
        self.assertFalse(os.path.exists(os.path.join(self.run_dir, "omarkable-locked")))  # the PIN unlocked
        self.assertIn("omarchy-shell -q notifications setDnd off", calls)

    def test_a_killed_lock_locks_again(self):
        import signal
        guard = os.path.join(self.run_dir, "omarkable-locked")
        p = self.start_lock(self.foot_script(3), cwd=self.home)
        self.assertTrue(self.wait_for(lambda: any(c.startswith("foot 1") for c in self.calls())))
        p.send_signal(signal.SIGKILL)
        p.wait(timeout=10)
        self.assertTrue(os.path.exists(guard))                                     # fails closed
        self.assertTrue(self.wait_for(lambda: any(c.startswith("foot 2") for c in self.calls())), self.calls())
        self.assertTrue(self.wait_for(lambda: not os.path.exists(guard)), self.calls())   # the PIN, then unlocked
        self.assertTrue(self.wait_for(lambda: "omarchy-shell -q notifications setDnd off" in self.calls()))

    def test_display_daemon_locks_again_when_the_lock_died(self):
        marker = os.path.join(self.run_dir, "omarkable-locked")
        self.assertFalse(D.lock_died(self.run_dir))                     # no lock
        with open(marker, "w") as f:
            f.write("%d\n" % os.getpid())
        self.assertFalse(D.lock_died(self.run_dir))                     # a live lock
        dead = subprocess.Popen(["true"])
        dead.wait()
        with open(marker, "w") as f:
            f.write("%d\n" % dead.pid)
        self.assertTrue(D.lock_died(self.run_dir))                      # died without the PIN
        with open(marker, "w") as f:
            f.write("garbage")
        self.assertFalse(D.lock_died(self.run_dir))
        with open(SRC) as f:
            src = f.read()
        self.assertIn('(ev.get("container") or {}).get("app_id") == "omarkable-lock"', src)
        self.assertIn("lock_died() and", src)
        self.assertIn('subprocess.Popen(["omarkable-lock"], cwd=os.path.expanduser("~")', src)

    def test_lock_after_a_crash_restores_do_not_disturb(self):
        # a lock that ended without its unlock left Do Not Disturb on and its mark: the next unlock restores it
        r, guard, mark = self.run_lock(dnd="on", stale_mark=True)
        self.assertEqual(r.returncode, 0, r.stderr)
        calls = self.calls()
        self.assertNotIn("omarchy-shell -q notifications setDnd on", calls)
        self.assertIn("omarchy-shell -q notifications setDnd off", calls)
        self.assertFalse(os.path.exists(mark))


def input_dev(ident, typ, libinput=True, name=None):
    """One entry of sway's get_inputs: libinput devices carry a libinput section, virtual ones do not."""
    d = {"identifier": ident, "name": name or ident.split(":")[-1], "type": typ}
    if libinput:
        d["libinput"] = {"send_events": "enabled"}
    return d


IN_PEN = input_dev("11997:4:Elan_marker_input", "tablet_tool")
IN_TOUCH = input_dev("11997:5:Elan_touch", "touch")
IN_FOLIO = input_dev("11997:1:rM_Keyboard", "keyboard")
IN_FOLIO_POINTER = input_dev("11997:1:rM_Keyboard", "pointer")
IN_VIRTUAL = input_dev("0:0:wlr_virtual_pointer_v1", "pointer", libinput=False)
IN_VKBD = input_dev("0:0:virtual_keyboard", "keyboard", libinput=False)
IN_BT_MOUSE = input_dev("1133:45108:MX_Anywhere_3_Mouse", "pointer")
IN_BT_KEYS = input_dev("1133:45108:MX_Anywhere_3_Keyboard", "keyboard")
IN_USB_TOUCHPAD = input_dev("1739:52992:Synaptics_TM3276-022", "touchpad")
IN_UINPUT_MOUSE = input_dev("4660:22136:omarkable_test_mouse", "pointer")
IN_TABLET_ONLY = [IN_PEN, IN_TOUCH, IN_FOLIO, IN_VIRTUAL, IN_VKBD]
# sway 1.12's get_inputs on the tablet itself (full mode, 2026-12-28): no mouse among them
IN_TABLET_REAL = [input_dev("0:0:wlr_virtual_pointer_v1", "pointer", libinput=False),
                  input_dev("0:0:wlr_virtual_keyboard_v1", "keyboard", libinput=False),
                  input_dev("11997:1:rM_Keyboard", "keyboard"), input_dev("0:0:Elan_touch_input", "touch"),
                  input_dev("0:0:Elan_marker_input", "tablet_tool"),
                  input_dev("0:0:30370000.snvs:snvs-powerkey", "keyboard"),
                  input_dev("1:1:Hall_effect_sensors", "switch")]


class InputsSway(FakeSway):
    """A FakeSway whose get_inputs (type 100) answers with what the test plugged in."""

    def __init__(self, inputs):
        super().__init__()
        self.inputs = list(inputs)

    def ask(self, t, payload=b""):
        return list(self.inputs) if t == 100 else super().ask(t, payload)


class OneEvent:
    def __init__(self, t, ev):
        self.ev = (t, ev)

    def recv(self):
        return self.ev


class MouseCursor(unittest.TestCase):
    """The cursor shows exactly while a real mouse or touchpad is connected (Bluetooth or USB), never
    for the pen or the touch screen, and goes away at once when the mouse goes ("I paired a bluetooth
    mouse earlier, but I saw no cursor ... once unpaired, cursor disappears rather than staying
    wherever it was last seen", the owner, 2026-12-27). sway has one cursor per seat and shows it
    for any pointer activity, the pen's included, so without a mouse it is hidden 1 ms after any
    activity, and with one it stays (hidden only while typing and by a touch)."""

    def daemon(self, inputs):
        dm = D.Daemon.__new__(D.Daemon)
        dm.sway = InputsSway(inputs)
        dm.timers = {}
        dm.mice = None
        dm.keyboard = False
        return dm

    def test_real_mice_and_touchpads_count(self):
        self.assertEqual(D.real_pointers(IN_TABLET_ONLY + [IN_BT_MOUSE, IN_BT_KEYS]), [IN_BT_MOUSE["identifier"]])
        self.assertEqual(D.real_pointers(IN_TABLET_ONLY + [IN_USB_TOUCHPAD]), [IN_USB_TOUCHPAD["identifier"]])
        self.assertEqual(D.real_pointers([IN_UINPUT_MOUSE]), [IN_UINPUT_MOUSE["identifier"]])
        # two of the same model count once each identifier, listed in sway's order
        self.assertEqual(D.real_pointers([IN_USB_TOUCHPAD, IN_BT_MOUSE, IN_BT_MOUSE]),
                         [IN_USB_TOUCHPAD["identifier"], IN_BT_MOUSE["identifier"]])

    def test_pen_touch_keyboards_and_virtual_pointers_never_count(self):
        self.assertEqual(D.real_pointers(IN_TABLET_ONLY), [])
        # omarkable-gestures' long-press right-click pointer (no libinput section), a pointer half of the
        # Type Folio, the pen, the touch screen
        self.assertEqual(D.real_pointers([IN_VIRTUAL, IN_FOLIO_POINTER, IN_PEN, IN_TOUCH]), [])

    def test_the_tablets_own_digitizers_and_virtual_pointers_never_count_whatever_sway_calls_them(self):
        # The pen hover case (docs/pen.md, "The mouse cursor"): only a real mouse or touchpad may show the
        # cursor. The inputs sway 1.12 lists on the tablet (full mode, 2026-12-28) count as no mouse ...
        self.assertEqual(D.real_pointers(IN_TABLET_REAL), [])
        # ... and the tablet's own pen and touch screen never count, even if sway ever listed them as a
        # pointer or touchpad (a libinput fallback, a relative tool mode, a new identifier's vendor part)
        for ident in ("0:0:Elan_marker_input", "0:0:Elan_touch_input", "11997:4:Elan_marker_input",
                      "11997:5:Elan_touch"):
            for typ in ("pointer", "touchpad", "tablet_tool", "tablet_pad", "touch"):
                self.assertEqual(D.real_pointers([input_dev(ident, typ)]), [], (ident, typ))
        # a wlr virtual pointer (omarkable-gestures' right-click, a test harness's) never counts, even if
        # sway ever gave it a libinput section
        self.assertEqual(D.real_pointers([input_dev("0:0:wlr_virtual_pointer_v1", "pointer")]), [])
        # a real mouse next to them still counts
        self.assertEqual(D.real_pointers(IN_TABLET_REAL + [IN_BT_MOUSE]), [IN_BT_MOUSE["identifier"]])

    def test_the_tablet_alone_keeps_the_bridge_off_and_the_cursor_hidden(self):
        dm = self.daemon(IN_TABLET_REAL)
        cmds, words = [], []
        dm.sway.cmd = lambda c: cmds.append(c)
        dm.ctl = lambda w: words.append(w)
        dm.update_cursor("start", force=True)
        self.assertEqual(cmds, ["seat * hide_cursor 1", "seat * xcursor_theme omk-none 32"])
        self.assertEqual(words, ["cursor off"])
        # the pen and the touch screen coming and going (sway input events) change nothing
        for ev in ({"change": "added", "input": IN_PEN}, {"change": "removed", "input": IN_PEN},
                   {"change": "added", "input": input_dev("0:0:Elan_marker_input", "pointer")}):
            dm.sway = InputsSway(IN_TABLET_REAL + [ev["input"]])
            dm.sway.cmd = lambda c: cmds.append(c)
            dm.update_cursor("event")
        self.assertEqual(cmds, ["seat * hide_cursor 1", "seat * xcursor_theme omk-none 32"])
        self.assertEqual(words, ["cursor off"])

    def test_the_invisible_theme_has_every_cursor_fully_transparent_at_full_size(self):
        # The pen hover case (docs/pen.md): sway unhides its cursor on every pen motion and no sway 1.12
        # option stops it, so while no mouse is connected the cursor's image itself is invisible. Every
        # image is as large as its nominal size: a 1 x 1 image crashed sway on the tablet (wlroots'
        # wlr_swapchain_create asserts width > 0 after scaling it by 1.75 / 2).
        import struct
        with tempfile.TemporaryDirectory() as t:
            theme = os.path.join(t, "icons", "omk-none")
            self.assertTrue(D.write_hidden_theme(theme))
            with open(os.path.join(theme, "index.theme")) as f:
                idx = f.read()
            self.assertIn("Name=omk-none", idx)
            self.assertNotIn("Inherits", idx)  # a missing name must never fall back to a visible cursor
            names = set(os.listdir(os.path.join(theme, "cursors")))
            for n in ("default", "left_ptr", "text", "xterm", "pointer", "hand2", "crosshair", "grab", "wait",
                      "not-allowed", "ew-resize", "nwse-resize", "zoom-in", "all-scroll", "context-menu"):
                self.assertIn(n, names)
            for n in names:
                with open(os.path.join(theme, "cursors", n), "rb") as f:
                    data = f.read()
                magic, hsize, _, ntoc = struct.unpack_from("<4sIII", data, 0)
                self.assertEqual((magic, hsize), (b"Xcur", 16), n)
                self.assertGreaterEqual(ntoc, 3)
                for k in range(ntoc):
                    typ, nominal, pos = struct.unpack_from("<III", data, 16 + 12 * k)
                    self.assertEqual(typ, 0xFFFD0002)
                    size, typ2, sub, ver, w, h, xh, yh, delay = struct.unpack_from("<9I", data, pos)
                    self.assertEqual((size, typ2, sub, ver), (36, 0xFFFD0002, nominal, 1))
                    self.assertEqual((w, h), (nominal, nominal))
                    self.assertGreaterEqual(w, 24)
                    self.assertLessEqual((xh, yh), (w - 1, h - 1))
                    px = data[pos + 36:pos + 36 + w * h * 4]
                    self.assertEqual(len(px), w * h * 4)
                    self.assertEqual(px.count(0), len(px), n)  # fully transparent
            # a rerun changes nothing; a damaged file is written again
            f0 = os.path.join(theme, "cursors", "default")
            real = os.path.realpath(f0)
            m0 = os.stat(real).st_mtime_ns
            time.sleep(0.01)
            self.assertTrue(D.write_hidden_theme(theme))
            self.assertEqual(os.stat(real).st_mtime_ns, m0)
            with open(real, "wb") as f:
                f.write(b"junk")
            self.assertTrue(D.write_hidden_theme(theme))
            with open(real, "rb") as f:
                self.assertEqual(f.read(4), b"Xcur")
        # nowhere to write it: no theme, so the daemon keeps Adwaita (cursor_commands(hidden=False))
        self.assertFalse(D.write_hidden_theme("/proc/omk-none-cannot-exist/icons/omk-none"))

    def test_empty_or_odd_answers_mean_no_mouse(self):
        for odd in (None, [], {}, "x", [None, 3, "pointer", {"type": "pointer"}],
                    [{"type": "pointer", "libinput": {}, "identifier": ""}],
                    [{"type": "pointer", "libinput": "yes", "identifier": "1:2:m"}]):
            self.assertEqual(D.real_pointers(odd), [], odd)

    def test_commands(self):
        self.assertEqual(D.cursor_commands([]), ["seat * hide_cursor 1", "seat * xcursor_theme omk-none 32"])
        self.assertEqual(D.cursor_commands(["1:2:m"]), ["seat * xcursor_theme Adwaita 32", "seat * hide_cursor 0"])
        # without the invisible theme (it could not be written) the image stays Adwaita: never a theme sway
        # cannot find, which wlroots would replace with its own built-in, visible cursor
        self.assertEqual(D.cursor_commands([], hidden=False), ["seat * hide_cursor 1", "seat * xcursor_theme Adwaita 32"])
        self.assertEqual(D.cursor_commands(["1:2:m"], hidden=False), ["seat * xcursor_theme Adwaita 32", "seat * hide_cursor 0"])

    def test_start_without_a_mouse_hides_and_with_one_shows(self):
        dm = self.daemon(IN_TABLET_ONLY)
        dm.update_cursor("start", force=True)
        self.assertEqual(dm.sway.cmds, ["seat * hide_cursor 1", "seat * xcursor_theme omk-none 32"])
        dm = self.daemon(IN_TABLET_ONLY + [IN_BT_MOUSE])
        dm.update_cursor("start", force=True)
        self.assertEqual(dm.sway.cmds, ["seat * xcursor_theme Adwaita 32", "seat * hide_cursor 0"])

    def test_pairing_shows_and_unpairing_hides_at_once(self):
        dm = self.daemon(IN_TABLET_ONLY)
        dm.update_cursor("start", force=True)
        dm.sway.cmds.clear()
        dm.sway.inputs.append(IN_BT_MOUSE)
        dm.events = OneEvent(0x80000015, {"change": "added", "input": IN_BT_MOUSE})
        dm.on_event()
        self.assertEqual(dm.sway.cmds, ["seat * xcursor_theme Adwaita 32", "seat * hide_cursor 0"])
        self.assertEqual(dm.timers, {})  # at once, not on a timer
        dm.sway.cmds.clear()
        dm.sway.inputs.remove(IN_BT_MOUSE)
        dm.events = OneEvent(0x80000015, {"change": "removed", "input": IN_BT_MOUSE})
        dm.on_event()
        self.assertEqual(dm.sway.cmds, ["seat * hide_cursor 1", "seat * xcursor_theme omk-none 32"])
        self.assertEqual(dm.timers, {})

    def test_second_mouse_leaving_keeps_the_cursor(self):
        dm = self.daemon(IN_TABLET_ONLY + [IN_BT_MOUSE, IN_USB_TOUCHPAD])
        dm.update_cursor("start", force=True)
        dm.sway.cmds.clear()
        dm.sway.inputs.remove(IN_USB_TOUCHPAD)
        dm.events = OneEvent(0x80000015, {"change": "removed", "input": IN_USB_TOUCHPAD})
        dm.on_event()
        self.assertEqual(dm.sway.cmds, [])  # still a mouse: nothing changes

    def test_pen_touch_and_virtual_pointer_events_change_nothing(self):
        dm = self.daemon(IN_TABLET_ONLY)
        dm.update_cursor("start", force=True)
        dm.sway.cmds.clear()
        for d in (IN_PEN, IN_TOUCH, IN_VIRTUAL):
            for change in ("added", "removed"):
                dm.events = OneEvent(0x80000015, {"change": change, "input": d})
                dm.on_event()
        self.assertEqual(dm.sway.cmds, [])

    def test_reload_asserts_the_state_again(self):
        # `swaymsg reload` brings back the config's hide_cursor; the config's exec_always runs reapply.
        dm = self.daemon(IN_TABLET_ONLY + [IN_BT_MOUSE])
        dm.update_cursor("start", force=True)
        dm.sway.cmds.clear()
        dm.conf = {"OMK_PALM": "auto"}
        dm.reload_conf = lambda: None
        dm.apply_palm_sway = lambda v: None
        dm.apply_level = lambda: None
        self.assertIsNone(dm.command("reapply"))
        self.assertIn("seat * hide_cursor 0", dm.sway.cmds)

    def test_the_bridge_overlays_the_cursor_only_with_a_mouse(self):
        # The bridge asks sway's screencopy for the cursor only while told so (sway draws it only into
        # frames that ask): "cursor on" when the first mouse comes, "cursor off" when the last goes,
        # after sway hid it, so the bridge's next whole frame finds its last rectangle clean.
        dm = self.daemon(IN_TABLET_ONLY)
        seq = []
        dm.sway.cmd = lambda c: seq.append(("sway", c))
        dm.ctl = lambda *lines: seq.extend(("ctl", l) for l in lines) or True
        dm.update_cursor("start", force=True)
        self.assertEqual(seq, [("sway", "seat * hide_cursor 1"), ("sway", "seat * xcursor_theme omk-none 32"), ("ctl", "cursor off")])
        seq.clear()
        dm.sway.inputs.append(IN_BT_MOUSE)
        dm.events = OneEvent(0x80000015, {"change": "added", "input": IN_BT_MOUSE})
        dm.on_event()
        self.assertEqual(seq, [("ctl", "cursor on"), ("sway", "seat * xcursor_theme Adwaita 32"), ("sway", "seat * hide_cursor 0")])
        seq.clear()
        dm.sway.inputs.append(IN_USB_TOUCHPAD)
        dm.events = OneEvent(0x80000015, {"change": "added", "input": IN_USB_TOUCHPAD})
        dm.on_event()
        self.assertEqual(seq, [])  # a second mouse: the bridge already overlays it
        dm.sway.inputs.remove(IN_USB_TOUCHPAD)
        dm.sway.inputs.remove(IN_BT_MOUSE)
        dm.events = OneEvent(0x80000015, {"change": "removed", "input": IN_BT_MOUSE})
        dm.on_event()
        self.assertEqual(seq, [("sway", "seat * hide_cursor 1"), ("sway", "seat * xcursor_theme omk-none 32"), ("ctl", "cursor off")])
        seq.clear()
        for d in (IN_PEN, IN_TOUCH, IN_VIRTUAL):  # the pen and touch never turn it on
            dm.events = OneEvent(0x80000015, {"change": "added", "input": d})
            dm.on_event()
        self.assertEqual(seq, [])

    def test_a_restarted_bridge_is_told_again(self):
        # A new bridge starts without the cursor; when its FIFO comes back with a mouse still connected,
        # the settle step says "cursor on" again (with the refresh level, as before).
        dm = self.daemon(IN_TABLET_ONLY + [IN_BT_MOUSE])
        dm.update_cursor("start", force=True)
        lines = []
        dm.ctl = lambda *l: lines.extend(l) or True
        dm.conf = {"OMK_REFRESH_LEVEL": "balanced"}
        dm.orient = "portrait"
        dm.fake = None
        dm.sensor = None
        dm.bridge_settle()
        self.assertIn("cursor on", lines)
        self.assertTrue(any(l.startswith("idle-ms ") for l in lines))
        self.assertIn("first", dm.timers)
        dm.sway.inputs.remove(IN_BT_MOUSE)
        dm.update_cursor("x removed")
        lines.clear()
        dm.bridge_settle()
        self.assertIn("cursor off", lines)

    def test_sway_config_starts_hidden_with_a_readable_size(self):
        with open(os.path.join(REPO, "rootfs", "config", "sway", "config")) as f:
            cfg = f.read()
        self.assertRegex(cfg, r"(?m)^seat \* hide_cursor 1$")
        self.assertNotRegex(cfg, r"(?m)^seat \* hide_cursor [02-9]")
        self.assertRegex(cfg, r"(?m)^seat \* hide_cursor when-typing enable$")
        m = re.search(r"(?m)^seat \* xcursor_theme (\S+) (\d+)$", cfg)
        self.assertIsNotNone(m)
        self.assertGreaterEqual(int(m.group(2)), 32)  # about 6 mm on the 229 ppi panel at Medium (scale 1.75)


def load_cursor_check():
    path = os.path.join(HERE, "omk-cursor-check.py")
    ld = importlib.machinery.SourceFileLoader("omkcursorcheck", path)
    sp = importlib.util.spec_from_loader("omkcursorcheck", ld)
    mod = importlib.util.module_from_spec(sp)
    ld.exec_module(mod)
    return mod


class CursorCheckMethod(unittest.TestCase):
    """device/tests/omk-cursor-check.py, the tablet check of the pen hover case. A client that asks sway
    for the cursor (grim -c, overlay_cursor 1) makes sway draw it into the frames every other client
    gets at the same time, the bridge's included: the check's own grim -c during the pen step put the
    cursor on the panel, which docs/pen.md first recorded as the pen showing it (2026-12-27). So the
    pen step never asks for the cursor while the pen is near, reads only the bridge's own image of the
    panel, and writes the pen into the real digitizer node, as the pen itself would."""

    PANEL = (8, 8, bytes(8 * 8 * 3))

    def run_step(self, dumps=None, bridge="off"):
        C = load_cursor_check()
        log, results = [], []
        panel = list(dumps or [])

        class Sess:
            def grim(self, box, cursor=False):
                log.append(("grim", cursor))
                return bytes(30)

            def run(self, cmd):
                log.append(("run", cmd))
                return "[]"

        test = self

        class IO:
            def open(self):
                log.append(("open",))

            def emit(self, evs):
                log.append(("emit", tuple(evs)))

            def close(self):
                log.append(("close",))

            def dump(self):
                log.append(("dump",))
                return panel.pop(0) if panel else test.PANEL

            def bridge(self):
                return bridge

        C.pen_hover_step(Sess(), lambda ok, what: results.append((ok, what)), self.PANEL, io=IO(), seconds=0.2)
        return C, log, results

    def test_the_pen_step_never_asks_sway_for_the_cursor_while_the_pen_is_near(self):
        _, log, results = self.run_step()
        first = next(i for i, e in enumerate(log) if e[0] == "emit")
        last = max(i for i, e in enumerate(log) if e[0] == "close")
        self.assertNotIn(("grim", True), log[first:last + 1])
        self.assertIn(("dump",), log[first:last])
        # the pen comes into proximity (BTN_TOOL_PEN 1) and leaves (0), never touching (BTN_TOUCH)
        evs = [ev for e in log if e[0] == "emit" for ev in e[1]]
        self.assertIn((1, 0x140, 1), evs)
        self.assertEqual(evs[-2:], [(1, 0x140, 0), (0, 0, 0)])
        self.assertFalse([ev for ev in evs if ev[:2] == (1, 0x14A)])
        self.assertTrue(results and all(ok for ok, _ in results), results)

    def test_the_pen_step_fails_when_the_panel_changes_or_the_bridge_asks_for_the_cursor(self):
        changed = (8, 8, bytes([255]) * 3 + bytes(8 * 8 * 3 - 3))
        at = (3 * 8 + 3) * 3  # row 3, column 3: inside the middle half of an 8 x 8 panel
        mid = (8, 8, bytes(at) + bytes([255]) * 3 + bytes(8 * 8 * 3 - at - 3))
        _, _, results = self.run_step(dumps=[mid])
        self.assertFalse(all(ok for ok, _ in results), results)
        _, _, results = self.run_step(bridge="on")
        self.assertFalse(all(ok for ok, _ in results), results)
        _, _, results = self.run_step(dumps=[changed])  # outside the middle half: the bar's clock may tick
        self.assertTrue(all(ok for ok, _ in results), results)

    def test_the_pen_goes_into_the_real_digitizer_node(self):
        C = load_cursor_check()
        devices = ("I: Bus=0000 Vendor=0000 Product=0000 Version=0000\nN: Name=\"Elan touch input\"\n"
                   "H: Handlers=event3 \n\n"
                   "I: Bus=0006 Vendor=1234 Product=5679 Version=0001\nN: Name=\"omarkable test pen\"\n"
                   "H: Handlers=event9 \n\n"
                   "I: Bus=0000 Vendor=0000 Product=0000 Version=0000\nN: Name=\"Elan marker input\"\n"
                   "H: Handlers=mouse0 event2 \n")
        self.assertEqual(C.digitizer_node(devices), "/dev/input/event2")
        self.assertIsNone(C.digitizer_node(devices.replace("Elan marker input", "something else")))
        # the pen aims at the screen's middle through the digitizer's own range, whatever the rotation
        self.assertEqual(C.middle_of((0, 11180), (0, 15340)), (5590, 7670))


class SettingsLibraryRowTests(unittest.TestCase):
    """Settings > USB > reMarkable library (the owner, 2026-12-28: after a reinstall, reMarkable files
    said "no reMarkable mirror at ... (open the reMarkable app once)" although the pairing was back, and
    nothing synced by itself): plain words and a Sync now button that opens the light sync window
    (omarkable-rmsync's TUI, syncing first), and the quiet sync's toggle, Daily or Off."""

    @classmethod
    def setUpClass(cls):
        cls.src = grid_source()
        cls.ns = grid_ns("rmsync_library_text", "rmsync_auto_text")

    def test_the_library_row_says_what_to_do(self):
        f = self.ns["rmsync_library_text"]
        self.assertEqual(f({"paired": True, "mirror_ready": False}),
                         "Your reMarkable library is not on this tablet yet. Sync it first.")
        self.assertIn("one-time code", f({"paired": False, "mirror_ready": False}))
        here = f({"paired": True, "mirror_ready": True, "documents": 98, "last_sync": 1766900000, "errors": 0})
        self.assertIn("98 documents", here)
        self.assertIn("last synced", here)
        self.assertIn("2 did not download", f({"paired": True, "mirror_ready": True, "documents": 3,
                                                "last_sync": 1766900000, "errors": 2}))

    def test_the_toggle_says_daily_read_only_and_off(self):
        f = self.ns["rmsync_auto_text"]
        self.assertIn("once a day", f("daily").lower())
        self.assertIn("20 percent", f("daily"))
        self.assertIn("nothing changes on your reMarkable", f("daily"))
        self.assertIn("Sync now", f("off"))

    def test_rows_live_in_usb_with_sync_now_and_daily_off(self):
        self.assertIn("self.rmsync_rows(box)", grid_method(self.src, "build_usb"))
        rows = grid_method(self.src, "rmsync_rows")
        for want in ('self.status_later("rmsync")', '"reMarkable library"', '"Sync now"',
                     '"Sync reMarkable library"', '(("daily", "Daily"), ("off", "Off"))'):
            self.assertIn(want, rows)
        # the status call runs after the page is drawn (Grid.status_later, STATUS_CALLS)
        self.assertIn('"rmsync": (["omarkable-rmsync", "status", "--json"]', self.src)
        self.assertEqual(self.ns["RMSYNC_SYNC_ARGV"], ["omarkable-rmsync", "open", "--sync"])
        self.assertIn("spawn(RMSYNC_SYNC_ARGV)", grid_method(self.src, "rmsync_sync_now"))
        self.assertIn('["omarkable-rmsync", "auto", "on" if v == "daily" else "off"]', grid_method(self.src, "rmsync_auto"))


class BarDoubleTap(unittest.TestCase):
    """Transparent means 100% see-through. The owner (2026-12-28) saw the strip behind a Transparent bar
    over a dark wallpaper look partly opaque: upstream's bar steps its background clear, glassy, opaque
    on a double tap on empty bar space (Bar.qml cycleBackground: `omarchy-bar background cycle`), and
    glassy is the theme's background at up to 35%, a tint on sway, while Settings still said Transparent.
    The omarchy-bar shim turns that double tap (and every background change) into omarkable's own
    setting, Transparent or Solid, and a stray glassy in shell.json goes back to the saved choice."""

    SHIM = os.path.join(REPO, "rootfs", "shims", "omarchy-bar")

    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="omk-bardt-")
        self.addCleanup(__import__("shutil").rmtree, self.tmp, True)
        self.run_dir = os.path.join(self.tmp, "run")
        os.makedirs(self.run_dir)
        self.log = os.path.join(self.tmp, "calls.log")
        self.conf = os.path.join(self.tmp, "session.conf")
        self.real = self.fake("real-omarchy-bar", '#!/bin/sh\necho "real $*" >> "%s"\nexit ${REAL_RC:-0}\n' % self.log)
        self.disp = self.fake("omarkable-display", '#!/bin/sh\necho "display $*" >> "%s"\nexit ${DISP_RC:-0}\n' % self.log)

    def fake(self, name, body):
        p = os.path.join(self.tmp, name)
        with open(p, "w") as f:
            f.write(body)
        os.chmod(p, 0o755)
        return p

    def calls(self):
        try:
            with open(self.log) as f:
                return f.read().splitlines()
        except OSError:
            return []

    def shim(self, *args, state=None, conf=None, env_extra=None):
        for p in (self.log, os.path.join(self.run_dir, "omarkable-display.json")):
            if os.path.exists(p):
                os.remove(p)
        if state is not None:  # the display daemon's state file, one line of JSON as it writes it
            with open(os.path.join(self.run_dir, "omarkable-display.json"), "w") as f:
                json.dump({"refresh": "fast", "zones": "0,0,2160,104", "bar": state, "palm": "auto"}, f)
        with open(self.conf, "w") as f:
            f.write(conf or "")
        env = {"PATH": "/usr/bin:/bin", "XDG_RUNTIME_DIR": self.run_dir, "OMK_STATE_CONF": self.conf,
               "OMK_REAL_OMARCHY_BAR": self.real, "OMK_DISPLAY_BIN": self.disp}
        env.update(env_extra or {})
        return subprocess.run(["bash", self.SHIM] + list(args), env=env, capture_output=True, text=True, timeout=30)

    def test_double_tap_toggles_transparent_and_solid_never_glassy(self):
        r = self.shim("background", "cycle", state="transparent")
        self.assertEqual((r.returncode, self.calls()), (0, ["display bar solid"]), r.stderr)
        self.assertEqual(r.stdout, "Bar background set to opaque\n")   # upstream's answer, for its callers
        r = self.shim("background", "cycle", state="solid")
        self.assertEqual((r.returncode, self.calls()), (0, ["display bar transparent"]), r.stderr)
        self.assertEqual(r.stdout, "Bar background set to none\n")
        # without a daemon: the saved choice, else omarkable's default (transparent)
        self.shim("background", "cycle", conf="OMK_BAR_BACKGROUND=solid\n")
        self.assertEqual(self.calls(), ["display bar transparent"])
        self.shim("background", "cycle", conf='OMK_BAR_BACKGROUND="transparent"\n')
        self.assertEqual(self.calls(), ["display bar solid"])
        self.shim("background", "cycle")
        self.assertEqual(self.calls(), ["display bar solid"])
        # the daemon's state counts over a file it is still saving
        self.shim("background", "cycle", state="solid", conf="OMK_BAR_BACKGROUND=transparent\n")
        self.assertEqual(self.calls(), ["display bar transparent"])

    def test_every_background_change_goes_through_the_setting(self):
        for args, want in ((("background", "glassy"), "transparent"), (("background", "none"), "transparent"),
                           (("background", "opaque"), "solid"), (("transparent", "true"), "transparent"),
                           (("transparent", "false"), "solid")):
            r = self.shim(*args, state="solid" if want == "transparent" else "transparent")
            self.assertEqual((r.returncode, self.calls()), (0, ["display bar %s" % want]), args)
        self.shim("transparent", "toggle", state="transparent")
        self.assertEqual(self.calls(), ["display bar solid"])
        self.shim("transparent", "toggle", state="solid")
        self.assertEqual(self.calls(), ["display bar transparent"])
        # a setting that cannot be saved fails the call; upstream is not asked instead
        r = self.shim("background", "cycle", state="transparent", env_extra={"DISP_RC": "3"})
        self.assertEqual((r.returncode, self.calls(), r.stdout), (3, ["display bar solid"], ""))

    def test_everything_else_is_upstreams(self):
        for args in (["background"], ["sync-glass"], ["position", "top"], ["put", "omarchy.clock", "--section", "left"],
                     ["set", "omarchy.clock", "format", "HH:mm"], ["get", "omarchy.clock", "format"], ["reset"],
                     ["background", "cycle", "extra"], ["background", "sparkly"], ["transparent", "maybe"], []):
            r = self.shim(*args, state="transparent")
            self.assertEqual((r.returncode, self.calls()), (0, ["real %s" % " ".join(args)]), args)
        r = self.shim("position", "sideways", env_extra={"REAL_RC": "1"})
        self.assertEqual((r.returncode, self.calls()), (1, ["real position sideways"]))

    def test_installed_ahead_of_upstreams_and_reached_by_the_bar(self):
        self.assertTrue(os.access(self.SHIM, os.X_OK))
        with open(os.path.join(REPO, "rootfs", "setup-chroot.sh")) as f:
            self.assertIn('for f in "$S"/shims/*; do [ -f "$f" ] && ln -sfn "$f" "/usr/local/bin/$(basename "$f")"; done',
                          f.read())
        with open(self.SHIM) as f:
            self.assertIn("real=${OMK_REAL_OMARCHY_BAR:-/usr/bin/omarchy-bar}", f.read())
        # upstream's bar runs it by name (PATH, /usr/local/bin first), so the shim is what a double tap reaches
        bar = upstream_file(os.path.join("shell", "plugins", "bar", "Bar.qml"))
        if bar is None:
            self.skipTest("upstream/omarchy submodule not checked out")
        with open(bar, encoding="utf-8") as f:
            q = f.read()
        self.assertIn('Util.execDetached("omarchy-bar background cycle")', q)
        self.assertRegex(q, r"onDoubleClicked: function\(mouse\) \{[^}]*\}[^}]*root\.cycleBackground\(\)")

    def run_profile(self, home, conf):
        with open(self.conf, "w") as f:
            f.write(conf)
        env = {"HOME": home, "PATH": "/usr/bin:/bin", "TMPDIR": self.tmp, "OMK_STATE_CONF": self.conf,
               "OMK_SHELL_PROFILE_SRC": os.path.join(REPO, "rootfs", "config", "omarchy"),
               "OMARCHY_PATH": os.path.join(self.tmp, "op"), "OMK_SKEL": os.path.join(self.tmp, "skel"),
               "OMK_BAR_SERVICES": BarPanels.ALL}
        p = subprocess.run(["bash", os.path.join(REPO, "rootfs", "bin", "omarkable-shell-profile"), "--quiet", "--bar"],
                           capture_output=True, text=True, env=env, timeout=60)
        self.assertEqual(p.returncode, 0, p.stderr)
        with open(os.path.join(home, ".config", "omarchy", "shell.json")) as f:
            return json.load(f)

    def glassy(self, home, other=None):
        sj = os.path.join(home, ".config", "omarchy", "shell.json")
        with open(sj) as f:
            d = json.load(f)
        d["bar"]["background"] = "glassy"     # what upstream's cycle writes (jq -S: its own key order)
        if other:
            d["bar"].update(other)
        with open(sj, "w") as f:
            json.dump(d, f, sort_keys=True, indent=2)

    def test_a_stray_glassy_goes_back_to_the_saved_choice(self):
        for saved, want in (("transparent", "none"), ("solid", "opaque")):
            home = os.path.join(self.tmp, "home-" + saved)
            os.makedirs(os.path.join(home, ".config", "omarchy"))
            self.assertEqual(self.run_profile(home, "OMK_BAR_BACKGROUND=%s\n" % saved)["bar"]["background"], want)
            self.glassy(home)
            self.assertEqual(self.run_profile(home, "OMK_BAR_BACKGROUND=%s\n" % saved)["bar"]["background"], want)
            # still managed: the next Settings change lands (a file kept as the user's edit would not change)
            other = "solid" if saved == "transparent" else "transparent"
            self.assertEqual(self.run_profile(home, "OMK_BAR_BACKGROUND=%s\n" % other)["bar"]["background"],
                             "opaque" if other == "solid" else "none")
        # a real edit beside it is kept as the user's, with the glassy gone all the same
        home = os.path.join(self.tmp, "home-edit")
        os.makedirs(os.path.join(home, ".config", "omarchy"))
        self.run_profile(home, "")
        self.glassy(home, {"position": "bottom"})
        cfg = self.run_profile(home, "OMK_BAR_BACKGROUND=solid\n")
        self.assertEqual((cfg["bar"]["background"], cfg["bar"]["position"]), ("opaque", "bottom"))


CHORD = os.path.join(REPO, "rootfs", "bin", "omarkable-remarkable-chord")


class RemarkableChord(unittest.TestCase):
    """The owner (2026-12-28): Ctrl + Alt + the reMarkable key, twice within 5 s, goes to the reMarkable
    OS from inside omarkable, the mirror of the reMarkable-side launcher, through Go to reMarkable's own
    path (omarkable-power remarkable) and its checks; the front light dims once when armed, twice when
    the switch starts, four times when refused; never from the lock screen."""

    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="omk-chord-")
        t = self.tmp
        self.run_dir = os.path.join(t, "run")
        self.bl = os.path.join(t, "backlight")
        self.bin = os.path.join(t, "bin")
        for d in (self.run_dir, self.bl, self.bin):
            os.makedirs(d)
        self.calls = os.path.join(t, "power.calls")
        self.notes = os.path.join(t, "notify.calls")
        self.trace = os.path.join(t, "light.trace")
        self.log = os.path.join(t, "chord.log")
        with open(os.path.join(self.bl, "brightness"), "w") as f:
            f.write("1200\n")
        with open(os.path.join(self.bl, "max_brightness"), "w") as f:
            f.write("2047\n")
        # The fake power helper: omarkable-power's words, the check refused while t/refuse exists.
        self.power = os.path.join(self.bin, "fake-power")
        self.script(self.power, f"""#!/bin/sh
echo "$*" >> {self.calls}
case $1 in
  mode) echo full ;;
  remarkable-check)
    if [ -f {t}/refuse ]; then
      echo "Next start: reMarkable 3.29.1.0 on root_a. omarkable stays on root_b."
      echo "refused: a stock OS update is staged (swu_status=1); starting stock now would install it over omarkable" >&2
      exit 3
    fi
    echo "Next start: reMarkable 3.29.1.0 on root_a. omarkable stays on root_b." ;;
  remarkable)
    if [ -f {t}/fail ]; then echo "refused: /dev/mmcblk0p2 is in use" >&2; exit 3; fi ;;
esac
exit 0
""")
        self.script(os.path.join(self.bin, "notify-send"), f'#!/bin/sh\necho "$*" >> {self.notes}\n')
        self.nap = os.path.join(self.bin, "fake-nap")   # records the front light at every step of a dim
        self.script(self.nap, f'#!/bin/sh\ncat {self.bl}/brightness >> {self.trace}\n')

    def tearDown(self):
        subprocess.run(["rm", "-rf", self.tmp])

    def script(self, path, text):
        with open(path, "w") as f:
            f.write(text)
        os.chmod(path, 0o755)

    def press(self, now_cs, *args, **env):
        e = dict(os.environ, PATH=self.bin + os.pathsep + os.environ["PATH"], XDG_RUNTIME_DIR=self.run_dir,
                 OMK_CHORD_NOW_CS=str(now_cs), OMK_CHORD_POWER=self.power, OMK_CHORD_BACKLIGHT=self.bl,
                 OMK_CHORD_LOG=self.log, OMK_CHORD_NAP=self.nap)
        e.pop("OMK_CHORD_DRY_RUN", None)
        e.update(env)
        open(self.trace, "a").close()
        os.remove(self.trace)
        r = subprocess.run(["bash", CHORD] + (list(args) or ["press"]), env=e, capture_output=True, text=True,
                           timeout=30)
        return r

    def read(self, path):
        try:
            with open(path) as f:
                return f.read()
        except FileNotFoundError:
            return ""

    def dims(self):
        steps = self.read(self.trace).split()
        return sum(1 for v in steps if v != "1200")   # each dim: one step away from the level, one back

    def power_words(self):
        return [l.split()[0] for l in self.read(self.calls).splitlines() if l.strip()]

    def test_help(self):
        r = self.press(0, "--help")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("twice within 5 seconds", r.stdout + r.stderr)

    def test_one_press_only_arms_with_one_dim(self):
        r = self.press(1000)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.dims(), 1)
        self.assertNotIn("remarkable", self.power_words())
        self.assertNotIn("remarkable-check", self.power_words())
        self.assertEqual(self.read(self.notes), "")                     # no notification for the first press
        self.assertEqual(self.read(os.path.join(self.bl, "brightness")).strip(), "1200")   # level put back
        self.assertIn("armed", self.press(1001, "status").stdout)

    def test_a_second_press_after_5_s_arms_again(self):
        self.press(1000)
        self.press(1000 + 501)                                        # 5.01 s later
        self.assertEqual(self.dims(), 1)
        self.assertNotIn("remarkable", self.power_words())
        self.assertEqual(self.read(self.notes), "")

    def test_two_presses_within_5_s_go_to_remarkable_through_go_to_remarkable(self):
        self.press(1000)
        r = self.press(1000 + 450)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.power_words(), ["remarkable-check", "remarkable"])   # Go to reMarkable's path
        self.assertEqual(self.dims(), 2)
        self.assertIn("Switching to the reMarkable OS", self.read(self.notes))
        self.assertEqual(self.read(os.path.join(self.bl, "brightness")).strip(), "1200")
        # a press while the switch runs does nothing
        self.press(1000 + 600)
        self.assertEqual(self.dims(), 0)
        self.assertEqual(self.power_words(), ["remarkable-check", "remarkable"])

    def test_refused_is_four_dims_and_says_why(self):
        open(os.path.join(self.tmp, "refuse"), "w").close()
        self.press(1000)
        r = self.press(1200)
        self.assertNotEqual(r.returncode, 0)
        self.assertEqual(self.dims(), 4)
        self.assertEqual(self.power_words(), ["remarkable-check"])    # never the switch itself
        notes = self.read(self.notes)
        self.assertIn("a stock OS update is staged", notes)
        self.assertNotIn("Switching to the reMarkable OS", notes)
        self.assertNotIn("armed", self.press(1300, "status").stdout)  # nothing left armed

    def test_refused_by_the_switch_itself_is_four_dims_too(self):
        open(os.path.join(self.tmp, "fail"), "w").close()
        self.press(1000)
        self.press(1100)
        self.assertEqual(self.power_words(), ["remarkable-check", "remarkable"])
        self.assertEqual(self.dims(), 2 + 4)
        self.assertIn("is in use", self.read(self.notes))

    def test_dry_run_logs_the_switch_and_never_runs_it(self):
        for how in ("env", "file"):
            with self.subTest(how=how):
                for p in (self.calls, self.notes):
                    if os.path.exists(p):
                        os.remove(p)
                env = {"OMK_CHORD_DRY_RUN": "1"} if how == "env" else {}
                marker = os.path.join(self.run_dir, "omarkable-remarkable-chord.dry-run")
                if how == "file":
                    open(marker, "w").close()
                self.press(1000, **env)
                self.press(1300, **env)
                self.assertEqual(self.power_words(), ["remarkable-check"])
                self.assertEqual(self.dims(), 2)
                self.assertIn("dry run: would run", self.read(self.log))
                self.assertIn("Switching to the reMarkable OS", self.read(self.notes))
                if how == "file":
                    os.remove(marker)

    def test_never_from_the_lock_screen(self):
        with open(os.path.join(self.run_dir, "omarkable-locked"), "w") as f:
            f.write(f"{os.getpid()}\n")                               # a live lock process
        self.press(1000)
        r = self.press(1100)
        self.assertNotEqual(r.returncode, 0)
        self.assertEqual(self.power_words(), [])
        self.assertEqual(self.dims(), 4)
        self.assertIn("locked", self.read(self.log))
        os.remove(os.path.join(self.run_dir, "omarkable-locked"))
        self.press(1200)                                              # unlocked: the first press only arms
        self.assertEqual(self.power_words(), [])
        self.assertEqual(self.dims(), 1)

    def bindings(self):
        with open(os.path.join(REPO, "rootfs", "config", "sway", "config"), encoding="utf-8") as f:
            return f.read()

    def test_the_chord_is_bound_in_every_shortcut_style(self):
        cfg = self.bindings()
        kbd = os.path.join(REPO, "rootfs", "bin", "omarkable-keyboard")
        for style, mod in (("pc", "meta"), ("pc", "alt"), ("pc", "capslock"), ("mac", "meta")):
            with self.subTest(style=style, mod=mod):
                conf = os.path.join(self.tmp, "session.conf")
                with open(conf, "w") as f:
                    f.write(f"OMK_CMD_STYLE={style}\nOMK_MOD_KEY={mod}\n")
                opts = subprocess.run(["bash", kbd, "options"], env=dict(os.environ, OMK_STATE_CONF=conf),
                                      capture_output=True, text=True).stdout
                left_alt = "Mod4" if "altwin:swap_lalt_lwin" in opts else "Mod1"   # Left Alt is Super then
                for alt in (left_alt, "Mod1"):                                      # Right Alt is always Alt
                    # the reMarkable key is keycode 134 in every style; --no-repeat: a held chord counts once
                    self.assertRegex(cfg, rf"(?m)^bindcode --no-repeat Ctrl\+{alt}\+134 exec omarkable-remarkable-chord press$")

    def test_the_chord_collides_with_nothing_and_leaves_the_palm_key_alone(self):
        cfg = self.bindings()
        lines = [l.split()[1:] for l in cfg.splitlines() if l.startswith(("bindsym", "bindcode"))]
        combos = [next(w for w in l if not w.startswith("--")) for l in lines]
        for c in ("Ctrl+Mod1+134", "Ctrl+Mod4+134"):
            self.assertEqual(combos.count(c), 1, c)
        self.assertRegex(cfg, r"(?m)^bindcode --release 134 exec omarkable-display palm next$")   # a chord never toggles it
        self.assertRegex(cfg, r"(?m)^bindsym Ctrl\+Alt\+Delete \[all\] kill$")
        with open(os.path.join(REPO, "rootfs", "config", "firstrun", "sway.conf"), encoding="utf-8") as f:
            self.assertNotIn("omarkable-remarkable-chord", f.read())                      # not in the locked mode
        kb = open(os.path.join(REPO, "rootfs", "bin", "omarkable-keybindings"), encoding="utf-8").read()
        self.assertIn('("S+Esc", "Power menu; Ctrl+Alt+rM x2: rM", "$mod+Escape")', kb)    # on the Super+K sheet


class BarPercent(unittest.TestCase):
    """Show % in status bar (the owner, 2026-12-29): a toggle at the bottom of the front light and
    battery panels, saved in session.conf (OMK_BAR_BATTERY_PCT on, OMK_BAR_LIGHT_PCT off by default)
    through omarkable-display, whose state file the bar's items read, so the bar changes at once and
    the user's choice survives restarts, syncs and updates (nothing but the root helper writes it)."""

    setUp = KeepTheUsersSize.setUp
    tearDown = KeepTheUsersSize.tearDown
    write = KeepTheUsersSize.write
    daemon = KeepTheUsersSize.daemon
    helper = KeepTheUsersSize.helper

    def test_defaults_battery_on_light_off(self):
        self.write("")
        st = self.daemon().state()
        self.assertEqual((st["bar_battery_pct"], st["bar_light_pct"]), ("on", "off"))
        self.write("OMK_BAR_BATTERY_PCT=maybe\n")                  # not a choice: the default
        self.assertEqual(self.daemon().state()["bar_battery_pct"], "on")

    def test_the_users_choice_is_read_back(self):
        self.write("OMK_BAR_BATTERY_PCT=off\nOMK_BAR_LIGHT_PCT=on\n")
        dm = self.daemon()
        st = dm.state()
        self.assertEqual((st["bar_battery_pct"], st["bar_light_pct"]), ("off", "on"))
        self.assertIsNone(dm.command("status"))                   # a reload keeps the file's values
        self.assertEqual(dm.state()["bar_light_pct"], "on")

    def test_commands_save_and_write_the_state_file(self):
        self.write("OMK_SCALE=1.75\n")
        dm = self.daemon()
        self.assertIsNone(dm.command("bar-light-pct on"))
        self.assertEqual(dm.conf["OMK_BAR_LIGHT_PCT"], "on")
        with open(D.STATEF) as f:
            self.assertEqual(json.load(f)["bar_light_pct"], "on")
        self.assertIsNone(dm.command("bar-battery-pct toggle"))
        self.assertEqual(dm.conf["OMK_BAR_BATTERY_PCT"], "off")
        with open(D.STATEF) as f:
            self.assertEqual(json.load(f)["bar_battery_pct"], "off")
        self.assertIn("on, off or toggle", dm.command("bar-battery-pct maybe"))
        # without a daemon the command saves the plain choice for the next session
        self.assertEqual(D.SAVE_KEYS["bar-battery-pct"], "OMK_BAR_BATTERY_PCT")
        self.assertEqual(D.SAVE_KEYS["bar-light-pct"], "OMK_BAR_LIGHT_PCT")

    def test_root_helper_saves_only_on_or_off(self):
        self.write("OMK_SCALE=1.75\n")
        self.assertEqual(self.helper("set", "OMK_BAR_LIGHT_PCT", "on").returncode, 0)
        self.assertEqual(self.helper("set", "OMK_BAR_BATTERY_PCT", "off").returncode, 0)
        self.assertNotEqual(self.helper("set", "OMK_BAR_BATTERY_PCT", "50").returncode, 0)
        conf = D.read_conf(self.conf)
        self.assertEqual((conf["OMK_SCALE"], conf["OMK_BAR_LIGHT_PCT"], conf["OMK_BAR_BATTERY_PCT"]), ("1.75", "on", "off"))

    def test_no_apply_step_writes_them(self):
        # the dev loop and the user's update run these; only the root helper may write the choice
        for rel in ("rootfs/setup-chroot.sh", "device/omk-sync.sh", "rootfs/bin/omarkable-shell-profile"):
            path = os.path.join(REPO, rel)
            self.assertTrue(os.path.isfile(path), rel)        # a moved apply step must move this check too
            with open(path, encoding="utf-8") as f:
                src = f.read()
            self.assertNotIn("OMK_BAR_BATTERY_PCT", src, rel)
            self.assertNotIn("OMK_BAR_LIGHT_PCT", src, rel)


def _png_gray(path):
    """(width, height, rows of 0..255) of an 8-bit grayscale, non-interlaced PNG (the sleep screen)."""
    import struct
    import zlib
    with open(path, "rb") as f:
        data = f.read()
    assert data[:8] == b"\x89PNG\r\n\x1a\n", path
    pos, idat, w, h = 8, b"", 0, 0
    while pos < len(data):
        n, kind = struct.unpack(">I4s", data[pos:pos + 8])
        body = data[pos + 8:pos + 8 + n]
        if kind == b"IHDR":
            w, h, depth, ctype, _c, _f, inter = struct.unpack(">IIBBBBB", body)
            assert (depth, ctype, inter) == (8, 0, 0), (path, depth, ctype, inter)
        elif kind == b"IDAT":
            idat += body
        pos += 12 + n
    raw, rows, prev = zlib.decompress(idat), [], bytearray(w)
    for y in range(h):
        ft, line = raw[y * (w + 1)], bytearray(raw[y * (w + 1) + 1:(y + 1) * (w + 1)])
        for x in range(w):
            a = line[x - 1] if x else 0
            b, c = prev[x], (prev[x - 1] if x else 0)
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
    return w, h, rows


class SleepLocksAndDimsTheLight(unittest.TestCase):
    """The power key locks and sleeps at once (the owner, 2026-12-29: "show lock - go to sleep - with Omarkable
    logo + "Sleeping" ... if user clicks power button, remember the currently set brightness level, and then
    turn off back light. When user wakes the tablet from sleep, restore back the original brightness set
    before going to sleep so lock screen can be seen"; "in LOCK screen, it should go to actually sleep after
    30 seconds"). Order: the lock, the sleep screen, the light off, the suspend; on the wake the light back
    before the sleep screen goes, then 30 s without input at the lock sleeps again."""

    def setUp(self):
        import tempfile
        self.d = tempfile.mkdtemp(prefix="omk-sleeplock-")
        self.log = os.path.join(self.d, "calls.log")
        self.fl = os.path.join(self.d, "rm_frontlight")
        os.makedirs(self.fl)
        self.light(1234)
        self.saved = (D.STATE_CONF, D.STATEF, D.CTL, D.PANEL_STATUS, D.ROOT_HELPER, D.LOG, D.STAY_AWAKE,
                      D.WAKE_LOCKS, D.sleep_supported, D.RUN, getattr(D, "FRONTLIGHT", None),
                      getattr(D, "LOCK_DRAW_WAIT_S", None), os.environ.get("PATH"))
        D.STATE_CONF = os.path.join(self.d, "session.conf")
        D.STATEF = os.path.join(self.d, "display.json")
        D.CTL = os.path.join(self.d, "no-bridge.ctl")
        D.PANEL_STATUS = os.path.join(self.d, "no-panel.status")
        D.LOG = os.path.join(self.d, "display.log")
        D.STAY_AWAKE = os.path.join(self.d, "stay-awake")
        D.WAKE_LOCKS = os.path.join(self.d, "wake_lock")
        D.sleep_supported = lambda: True
        D.RUN = self.d
        D.FRONTLIGHT = self.fl
        D.LOCK_DRAW_WAIT_S = 2.0
        bindir = os.path.join(self.d, "bin")
        os.makedirs(bindir)
        L, B = self.log, os.path.join(self.fl, "brightness")
        fakes = {
            # suspend: what the light was at that moment; exits 4 when the file refuse exists
            "settings-root": "case \"$1\" in suspend) echo \"suspend light=$(cat %s)\" >> %s;"
                             " [ -e %s/refuse ] && { echo 'wake lock held, not suspending: x' >&2; exit 4; };"
                             " [ -e %s/rtc ] && { echo '{\"slept_s\": 1, \"rtc_wake\": true}'; exit 0; };"
                             " echo '{\"slept_s\": 1}';; esac\n" % (B, L, self.d, self.d),
            "omarkable-grid": "echo \"grid $1 light=$(cat %s)\" >> %s\n" % (B, L),
            # the lock: up (its guard names a live process, this test) and drawn, unless no-pin exists
            "omarkable-lock": "echo lock >> %s\n[ -e %s/no-pin ] && exit 0\n[ -e %s/omarkable-locked ] && exit 0\n"
                              "echo %d > %s/omarkable-locked\n: > %s/omarkable-lock-drawn\n"
                              % (L, self.d, self.d, os.getpid(), self.d, self.d),
            "swayidle": "echo \"swayidle $*\" >> %s\nexec sleep 30\n" % L,
        }
        for name, body in fakes.items():
            path = os.path.join(bindir, name)
            with open(path, "w") as f:
                f.write("#!/bin/sh\n" + body)
            os.chmod(path, 0o755)
        D.ROOT_HELPER = [os.path.join(bindir, "settings-root")]
        os.environ["PATH"] = bindir + os.pathsep + os.environ.get("PATH", "")

    def tearDown(self):
        import shutil
        for dm in getattr(self, "dms", []):
            stop = getattr(dm, "stop_idle", None) or getattr(dm, "lock_idle_stop", None)
            if stop:
                stop()
        (D.STATE_CONF, D.STATEF, D.CTL, D.PANEL_STATUS, D.ROOT_HELPER, D.LOG, D.STAY_AWAKE, D.WAKE_LOCKS,
         D.sleep_supported, D.RUN, fl, wait, path) = self.saved
        if fl is not None:
            D.FRONTLIGHT = fl
        if wait is not None:
            D.LOCK_DRAW_WAIT_S = wait
        os.environ["PATH"] = path or ""
        shutil.rmtree(self.d, ignore_errors=True)

    def light(self, v=None):
        p = os.path.join(self.fl, "brightness")
        if v is not None:
            with open(p, "w") as f:
                f.write("%d\n" % v)
        with open(p) as f:
            return int(f.read().strip())

    def daemon(self, conf=""):
        with open(D.STATE_CONF, "w") as f:
            f.write(conf)
        dm = D.Daemon.__new__(D.Daemon)
        dm.conf = D.read_conf()
        dm.sway = FakeSway()
        dm.timers = {}
        dm.sensor = dm.fake = None
        dm.keyboard = False
        dm.orient = "landscape"
        dm.zones = dm.overlay = None
        dm.last_sleep = {}
        dm.sleeping = False
        dm.woke_at = -100.0
        dm.idle_proc = None
        self.dms = getattr(self, "dms", []) + [dm]
        return dm

    def calls(self, wait_for=None):
        import time
        for _ in range(30):
            try:
                with open(self.log) as f:
                    got = [ln.strip() for ln in f if ln.strip()]
            except OSError:
                got = []
            if wait_for is None or any(c.startswith(wait_for) for c in got):
                return got
            time.sleep(0.1)
        return got

    def test_power_key_locks_then_sleeps_with_the_light_off_and_back(self):
        dm = self.daemon()
        self.assertIsNone(dm.command("power-key"))
        calls = self.calls(wait_for="swayidle")
        self.assertEqual(calls[:4], ["lock", "grid sleep light=1234", "suspend light=0", "grid wake light=1234"],
                         calls)
        self.assertEqual(self.light(), 1234)
        self.assertEqual(dm.last_sleep["light"], 1234)
        self.assertEqual(dm.last_sleep["lock"], "drawn")
        self.assertIn("swayidle -w timeout 30 omarkable-display lock-idle", calls)
        self.assertEqual(D.LOCK_IDLE_SLEEP_S, 30)
        __import__("time").sleep(0.5)
        self.assertEqual(self.calls().count("lock"), 1)   # the lock that is up is not started again (review)

    def test_a_slow_lock_still_counts_as_locked(self):
        # A lock still starting after LOCK_DRAW_WAIT_S (its sudo status call is slow) is "slow", not
        # "failed": the sleep goes on and the lock screen after the wake sleeps again when left alone.
        bindir = os.path.join(self.d, "bin")
        with open(os.path.join(bindir, "omarkable-lock"), "w") as f:
            f.write("#!/bin/sh\necho lock >> %s\nexec sleep 3\n" % self.log)
        D.LOCK_DRAW_WAIT_S = 0.5
        dm = self.daemon()
        self.assertEqual(dm.lock_first(), "slow")

    def test_the_brand_tool_finds_the_sleep_screen(self):
        dist = os.path.join(REPO, "branding", "dist")
        env = dict(os.environ, OMK_BRANDING_DIR=dist, OMK_STATE_CONF=os.path.join(self.d, "none.conf"),
                   OMK_BRAND_PLAIN="1")
        for role, name in (("sleep_landscape", "sleep-2160x1620.png"), ("sleep_portrait", "sleep.png")):
            p = subprocess.run([sys.executable, os.path.join(REPO, "rootfs", "bin", "omarkable-brand"), "file", role],
                               env=env, capture_output=True, text=True, timeout=30)
            self.assertEqual(p.stdout.strip(), os.path.join(dist, name), (role, p.stderr))

    def test_a_light_that_was_off_comes_on_at_a_wake_the_owner_made(self):
        # The owner, 2026-12-30, at night: "light didn't come back on". With no level of his known (a fresh
        # boot starts with the light off), a wake he made still lights the lock screen: half the range, or
        # the level saved at the last shutdown.
        self.light(0)
        with open(os.path.join(self.fl, "max_brightness"), "w") as f:
            f.write("2047\n")
        dm = self.daemon()
        self.assertIsNone(dm.command("power-key"))
        self.assertIn("suspend light=0", self.calls())
        self.assertEqual(self.light(), 1023)
        with open(os.path.join(self.d, "frontlight"), "w") as f:
            f.write("2047\n")
        self.light(0)
        dm2 = self.daemon()
        self.assertIsNone(dm2.command("power-key"))
        self.assertEqual(self.light(), 2047)

    def test_a_refused_suspend_with_the_light_off_keeps_it_off(self):
        self.light(0)
        open(os.path.join(self.d, "refuse"), "w").close()
        dm = self.daemon()
        self.assertIn("wake lock held", dm.command("power-key") or "")
        self.assertEqual(self.light(), 0)

    def test_the_light_the_sleep_turned_off_comes_back_after_a_daemon_restart(self):
        # Seen 2026-12-29 23:34-00:13: a sleep turned the light off (was 2047), the daemon was restarted
        # during it, and every later sleep found "front light already off" and gave 0 back at each wake.
        dm = self.daemon()
        self.assertIsNone(dm.command("power-key"))
        self.assertEqual(self.light(), 1234)
        self.light(0)                     # what the stopped daemon left
        dm2 = self.daemon()               # the next daemon
        self.assertIsNone(dm2.command("power-key"))
        self.assertEqual(self.light(), 1234)

    def test_the_users_own_level_wins_and_the_bar_sets_it(self):
        with open(os.path.join(self.fl, "max_brightness"), "w") as f:
            f.write("2047\n")
        env = dict(os.environ, OMK_FRONTLIGHT_DEV=self.fl, XDG_RUNTIME_DIR=self.d)
        p = subprocess.run(["bash", os.path.join(REPO, "rootfs", "bin", "omarkable-status"), "light-set", "25"],
                           env=env, capture_output=True, text=True, timeout=30)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(self.light(), 511)
        self.assertEqual(D.light_user(), 511)
        self.light(0)                     # off by the sleep of a daemon that was stopped
        dm = self.daemon()
        self.assertIsNone(dm.command("power-key"))
        self.assertEqual(self.light(), 511)

    def test_a_refused_suspend_stays_locked_and_gives_the_light_back(self):
        open(os.path.join(self.d, "refuse"), "w").close()
        dm = self.daemon()
        err = dm.command("power-key")
        self.assertIn("wake lock held", err or "")
        calls = self.calls()
        self.assertEqual(calls[:3], ["lock", "grid sleep light=1234", "suspend light=0"])
        self.assertEqual(self.light(), 1234)
        self.assertTrue(D.lock_up())          # locked: the power key was pressed
        self.assertFalse(any(c.startswith("swayidle") for c in calls))

    def test_no_pin_sleeps_without_the_lock_idle(self):
        open(os.path.join(self.d, "no-pin"), "w").close()
        dm = self.daemon()
        self.assertIsNone(dm.command("power-key"))
        calls = self.calls()
        self.assertIn("suspend light=0", calls)
        self.assertEqual(dm.last_sleep["lock"], "none")
        self.assertFalse(any("lock-idle" in c for c in calls if c.startswith("swayidle")))

    def test_a_wake_without_a_lock_starts_the_auto_sleep_timer_again(self):
        # nightbugs 2026-12-30: the idle timer restarts at every wake. Without a PIN no lock screen replaces
        # the auto-sleep swayidle, and sway's timer kept the idle time counted before the sleep (its clock
        # stops while suspended): a fresh one now, counting from the wake.
        open(os.path.join(self.d, "no-pin"), "w").close()
        dm = self.daemon("OMK_AUTOSLEEP=30\n")
        self.assertIsNone(dm.command("power-key"))
        calls = self.calls(wait_for="swayidle")
        self.assertIn("swayidle -w timeout 1800 omarkable-display sleep", calls)
        self.assertLess(calls.index("grid wake light=1234"),
                        calls.index("swayidle -w timeout 1800 omarkable-display sleep"))
        self.assertEqual(dm.idle_mode, "auto")

    def test_the_log_says_the_auto_sleep_timer_is_armed_not_fired(self):
        # night1 2026-12-30 read "auto-sleep after 30 min (swayidle)", written 1 s after an unlock when the
        # unlock started the timer again, as an auto-sleep that fired 1 s after the unlock. It was the arm;
        # a fired auto-sleep logs "auto-sleep held:" or "sleep: lock ...". The line now says so.
        dm = self.daemon("OMK_AUTOSLEEP=30\n")
        dm.restart_idle()
        with open(D.LOG) as f:
            text = f.read()
        self.assertIn("auto-sleep armed: sleeps after 30 min without input", text)
        self.assertNotIn("auto-sleep after 30 min", text)
        self.assertIn("swayidle -w timeout 1800 omarkable-display sleep", self.calls(wait_for="swayidle"))

    def test_off_stays_off_at_a_wake_the_owner_made(self):
        # nightbugs 2026-12-30: the owner's level Off (0, set from the bar, the keys or the lock's sun) came
        # back as the shutdown level or half the range at the next power-key wake. Off stays off.
        with open(os.path.join(self.fl, "max_brightness"), "w") as f:
            f.write("2047\n")
        with open(os.path.join(self.d, "frontlight"), "w") as f:
            f.write("2047\n")
        D.light_user_save(0)
        self.light(0)
        dm = self.daemon()
        self.assertIsNone(dm.command("power-key"))
        self.assertIn("suspend light=0", self.calls())
        self.assertEqual(self.light(), 0)
        self.assertEqual(D.light_user(), 0)
        # and the lock's sun or the bar setting a level again: that level at the next wake
        D.light_user_save(409)
        self.light(409)
        dm2 = self.daemon()
        dm2.woke_at = -100.0
        self.assertIsNone(dm2.command("power-key"))
        self.assertEqual(self.light(), 409)

    def test_off_saved_at_the_last_shutdown_stays_off_after_a_start(self):
        # Every start begins with the light off and no level of his in RUN; the level the last shutdown saved
        # (state/frontlight, the user's level: full/overlay/.../frontlight) decides, Off included.
        with open(os.path.join(self.fl, "max_brightness"), "w") as f:
            f.write("2047\n")
        with open(os.path.join(self.d, "frontlight"), "w") as f:
            f.write("0\n")
        self.light(0)
        dm = self.daemon()
        self.assertIsNone(dm.command("power-key"))
        self.assertEqual(self.light(), 0)

    def test_shutdown_saves_the_users_level_not_the_sleeps_zero(self):
        # The level saved at power off is what the first wake after the next start gets (light_default): the
        # user's own level (RUN's omarkable-light-user), never the 0 a sleep or a dark wake left on the light.
        script = os.path.join(REPO, "full", "overlay", "usr", "lib", "omarkable", "full", "frontlight")
        with open(os.path.join(self.fl, "max_brightness"), "w") as f:
            f.write("2047\n")
        state = os.path.join(self.d, "state")
        for user, lit, want in (("2047", 0, "2047"), ("0", 1234, "0"), (None, 777, "777")):
            u = os.path.join(self.d, "light-user")
            if user is None:
                if os.path.exists(u):
                    os.unlink(u)
            else:
                with open(u, "w") as f:
                    f.write(user + "\n")
            self.light(lit)
            env = dict(os.environ, OMK_FRONTLIGHT_DEV=self.fl, OMK_STATE_DIR=state, OMK_LIGHT_USER=u)
            p = subprocess.run(["sh", script, "save"], env=env, capture_output=True, text=True, timeout=30)
            self.assertEqual(p.returncode, 0, p.stderr)
            with open(os.path.join(state, "frontlight")) as f:
                self.assertEqual(f.read().strip(), want, (user, lit))
            self.assertEqual(self.light(), 0)

    def test_a_test_alarm_wake_keeps_the_light_off(self):
        # nightbugs 2026-12-30 (night1's 27 s at 2047): an agent's `sleep SECS` ends by the RTC alarm; that is
        # not the owner's wake, so the light stays off and his level stays saved for his next wake.
        # benchsleeppage 2026-12-31: that wake is dark too, the Sleeping page stays and no lock is drawn
        # (TestAlarmWakeStaysDark); the power key during it is his wake, with his level.
        open(os.path.join(self.d, "rtc"), "w").close()
        dm = self.daemon()
        seen = []

        def dark_wait(**kw):
            seen.append((self.light(), D.light_user(), self.calls(), kw))
            return "owner"
        dm.dark_wait = dark_wait
        self.assertIsNone(dm.command("sleep 5"))
        self.assertEqual(len(seen), 1, seen)
        light, user, calls, kw = seen[0]
        self.assertEqual((light, user), (0, 1234))
        self.assertEqual(calls, ["lock", "grid sleep light=1234", "suspend light=0"], calls)
        self.assertEqual(kw, {"net": False, "answer": True})
        self.assertTrue(dm.last_sleep.get("rtc_wake"))
        self.assertEqual(self.light(), 1234)
        self.assertIn("grid wake light=1234", self.calls())
        # the power key during such a test sleep is his wake: his level
        os.unlink(os.path.join(self.d, "rtc"))
        dm2 = self.daemon()
        self.assertIsNone(dm2.command("sleep 5"))
        self.assertEqual(self.light(), 1234)

    def test_auto_sleep_goes_the_same_way(self):
        dm = self.daemon()
        self.assertIsNone(dm.command("sleep"))
        self.assertEqual(self.calls(wait_for="swayidle")[:4],
                         ["lock", "grid sleep light=1234", "suspend light=0", "grid wake light=1234"])

    def test_lock_idle_sleeps_again_only_at_the_lock_and_never_while_held(self):
        dm = self.daemon()
        self.assertIsNone(dm.command("lock-idle"))         # unlocked: nothing
        self.assertEqual(self.calls(), [])
        with open(os.path.join(self.d, "omarkable-locked"), "w") as f:
            f.write("%d\n" % os.getpid())
        with open(D.STAY_AWAKE, "w") as f:
            f.write("%d\n" % (__import__("time").time() + 3600))
        self.assertTrue(dm.command("lock-idle").startswith("held: "))
        self.assertEqual(self.calls(), [])
        os.unlink(D.STAY_AWAKE)
        self.assertIsNone(dm.command("lock-idle"))
        calls = self.calls()
        self.assertNotIn("lock", calls)                    # the lock was already up
        self.assertIn("suspend light=0", calls)

    def test_the_client_waits_for_the_wake(self):
        # The power key's 8 s ran out mid-sleep and sway's `|| omarkable-lock` fallback fired.
        for cmd in ("power-key", "lock-idle", "sleep"):
            self.assertGreaterEqual(D.client_timeout([cmd]), 600, cmd)
        self.assertEqual(D.client_timeout(["status"]), 8)

    def test_the_client_waits_out_a_test_sleep_longer_than_its_floor(self):
        # `sleep 900` answers only after the RTC wake 900 s later, plus the panel wait before the suspend and
        # the resume: a flat 900 s client wait ran out first. The client waits SECS plus a margin, never less
        # than the plain sleep's floor.
        floor = D.client_timeout(["sleep"])
        self.assertGreaterEqual(floor, 600)
        self.assertEqual(D.client_timeout(["sleep", "10"]), floor)
        for secs in (900, 3600, 86400):
            t = D.client_timeout(["sleep", str(secs)])
            self.assertGreaterEqual(t, secs + 120, secs)
            self.assertLessEqual(t, secs + 900, secs)
        self.assertEqual(D.client_timeout(["sleep", "soon"]), floor)   # not a number: the plain sleep
        # The client really asks with that wait.
        from unittest import mock
        seen = []

        def ask(line, timeout=8):
            seen.append((line, timeout))
            return {"ok": True, "state": {}}
        with mock.patch.object(D, "ask_daemon", ask), mock.patch("sys.stdout", io.StringIO()):
            self.assertEqual(D.client(["sleep", "3600"]), 0)
        self.assertEqual(seen, [("sleep 3600", D.client_timeout(["sleep", "3600"]))])


class WakeNetSaysOneLine(unittest.TestCase):
    """Fresh install test 2026-12-29: `omarkable-display wake-net on` answered with the daemon's whole status
    JSON. Wake on LAN's two commands confirm in one plain line; --json prints the status as before."""

    def run_client(self, argv):
        from unittest import mock
        out, self.asked = io.StringIO(), []

        def ask(line, timeout=8):
            self.asked.append(line)
            return {"ok": True, "state": {"wake_net": "on"}}
        with mock.patch.object(D, "ask_daemon", ask), mock.patch("sys.stdout", out):
            rc = D.client(argv)
        return rc, out.getvalue()

    def test_one_line(self):
        for argv, line in (
                (["wake-net", "on"], "Wake on LAN is on. A magic packet sent over Wi-Fi wakes the sleeping tablet.\n"),
                (["wake-net", "off"], "Wake on LAN is off.\n"),
                (["wake-net-filter", "magic"], "Wake on LAN now wakes the tablet only when it receives a magic packet over Wi-Fi.\n")):
            rc, out = self.run_client(argv)
            self.assertEqual((rc, out), (0, line), argv)
            self.assertEqual(self.asked, [" ".join(argv)])
        rc, out = self.run_client(["wake-net-filter", "any"])
        self.assertEqual(out.count("\n"), 1)
        self.assertIn("any network connection", out)

    def test_json_on_request(self):
        rc, out = self.run_client(["wake-net", "on", "--json"])
        self.assertEqual((rc, json.loads(out)), (0, {"wake_net": "on"}))
        self.assertEqual(self.asked, ["wake-net on"])
        rc, out = self.run_client(["status"])   # other commands answer as before
        self.assertEqual(json.loads(out), {"wake_net": "on"})


class ThePowerKeyAlwaysWakes(unittest.TestCase):
    """The owner, 2026-12-30 00:15: "i am trying to wake the tablet now with a button and no luck. It keeps
    sleeping." A press during the 30-60 s the suspend helper waits for the panel's power IC was lost (the
    daemon answered nothing), the lock screen's 30 s swayidle came on top of the auto-sleep one (three ran),
    and an unreaped lock stayed as a second omarkable-lock process."""

    setUp = SleepLocksAndDimsTheLight.setUp
    tearDown = SleepLocksAndDimsTheLight.tearDown
    light = SleepLocksAndDimsTheLight.light
    daemon = SleepLocksAndDimsTheLight.daemon
    calls = SleepLocksAndDimsTheLight.calls

    def slow_helper(self):
        """A suspend that waits 6 s for the panel and stops at the line "abort" on stdin (exit 5)."""
        path = os.path.join(self.d, "bin", "settings-root")
        with open(path, "w") as f:
            f.write("#!/bin/bash\n[ \"$1\" = suspend ] || exit 0\necho \"suspend $2 light=$(cat %s/brightness)\" >> %s\n"
                    "for i in 1 2 3 4 5 6; do\n  if read -r -t 1 line; then\n"   # bash 3.2: whole seconds
                    "    [ \"$line\" = abort ] && { echo aborted >> %s; echo 'not suspending' >&2; exit 5; }\n"
                    "  fi\ndone\necho slept >> %s\necho '{\"slept_s\": 1}'\n"
                    % (self.fl, self.log, self.log, self.log))
        os.chmod(path, 0o755)

    def quick_sleep_screen(self):
        """The sleep screen's waits made short (the fixture's grid never writes its drawn mark, so the daemon
        would wait SLEEP_DRAW_WAIT_S + SCREENCOPY_SETTLE_S + FULL_REFRESH_WAIT_S, 7.5 s, before the suspend)."""
        saved = (D.SLEEP_DRAW_WAIT_S, D.SCREENCOPY_SETTLE_S, D.FULL_REFRESH_WAIT_S)
        D.SLEEP_DRAW_WAIT_S, D.SCREENCOPY_SETTLE_S, D.FULL_REFRESH_WAIT_S = 0.3, 0.0, 0.0

        def back():
            D.SLEEP_DRAW_WAIT_S, D.SCREENCOPY_SETTLE_S, D.FULL_REFRESH_WAIT_S = saved
        self.addCleanup(back)

    def wait_calls(self, what, secs=20):
        """True once a fake's call starting with WHAT is logged, False after SECS (a deadline, not a count of
        polls: time.sleep(0.1) takes about 0.18 s on a loaded Mac and 0.1 s on Linux, so the old 30 polls
        were 5.4 s on the Mac and 3.0 s on the FireFly, where this test then pressed before the helper ran)."""
        import time
        end = time.monotonic() + secs
        while time.monotonic() < end:
            if any(c.startswith(what) for c in self.calls()):
                return True
            time.sleep(0.05)
        return False

    def serve(self, dm):
        import socket
        sock = os.path.join(self.d, "display.sock")
        dm.srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        dm.srv.bind(sock)
        dm.srv.listen(8)
        return sock

    def send(self, sock, line):
        import socket
        c = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        c.settimeout(10)
        c.connect(sock)
        c.sendall((line + "\n").encode())
        try:
            return c.recv(65536).decode()
        except OSError:
            return ""
        finally:
            c.close()

    def test_the_power_key_during_the_wait_before_the_suspend_wakes_it(self):
        import threading
        import time
        self.slow_helper()
        self.quick_sleep_screen()
        dm = self.daemon()
        sock = self.serve(dm)
        res = {}
        t = threading.Thread(target=lambda: res.setdefault("err", dm.command("power-key")), daemon=True)
        t.start()
        # the press comes while the helper waits (it logs its "suspend" line before its 6 s wait)
        self.assertTrue(self.wait_calls("suspend"), "the helper never started: %s" % self.calls())
        t0 = time.monotonic()
        got = {}
        k = threading.Thread(target=lambda: got.setdefault("reply", self.send(sock, "power-key")), daemon=True)
        k.start()
        t.join(4)
        self.assertFalse(t.is_alive(), "the press during the wait did not wake it: %s" % self.calls())
        self.assertLess(time.monotonic() - t0, 4)
        calls = self.calls()
        self.assertIn("suspend --abortable light=0", calls)
        self.assertIn("aborted", calls)
        self.assertNotIn("slept", calls)
        self.assertIsNone(res["err"])               # a wake, not an error
        self.assertEqual(self.light(), 1234)        # the light at his level
        self.assertTrue(D.lock_up())                # the lock screen up
        self.assertIn("swayidle -w timeout 30 omarkable-display lock-idle", self.calls(wait_for="swayidle"))
        k.join(5)
        self.assertIn('"ok": true', got.get("reply", ""))

    def test_the_power_key_during_the_sleep_screen_still_stops_the_suspend(self):
        """A press before the helper even starts (the daemon is still drawing the sleep screen, and answers
        no client then) waits for it, and the helper's wait then stops at once: never a suspend after it."""
        import socket
        import threading
        self.slow_helper()
        self.quick_sleep_screen()
        grid = os.path.join(self.d, "bin", "omarkable-grid")
        with open(grid, "w") as f:   # the sleep page is drawn only once the test's press is in
            f.write("#!/bin/sh\necho \"grid $1 light=$(cat %s/brightness)\" >> %s\n"
                    "[ \"$1\" = sleep ] || exit 0\nwhile [ ! -e %s/go ]; do sleep 0.1; done\n"
                    % (self.fl, self.log, self.d))
        os.chmod(grid, 0o755)
        dm = self.daemon()
        sock = self.serve(dm)
        res = {}
        t = threading.Thread(target=lambda: res.setdefault("err", dm.command("power-key")), daemon=True)
        t.start()
        self.assertTrue(self.wait_calls("grid sleep"), "no sleep screen: %s" % self.calls())
        c = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        c.settimeout(15)
        try:
            c.connect(sock)                           # the daemon is in the grid: the press waits for it
            c.sendall(b"power-key\n")
            self.assertNotIn("suspend --abortable light=0", self.calls())
            open(os.path.join(self.d, "go"), "w").close()
            t.join(15)
            self.assertFalse(t.is_alive(), "the press before the helper did not stop it: %s" % self.calls())
            calls = self.calls()
            self.assertIn("suspend --abortable light=0", calls)
            self.assertIn("aborted", calls)
            self.assertNotIn("slept", calls)
            self.assertIsNone(res["err"])
            self.assertEqual(self.light(), 1234)
            self.assertIn('"ok": true', c.recv(65536).decode())
        finally:
            c.close()

    def test_the_helper_stops_its_wait_at_abort_and_only_with_abortable(self):
        import time
        loader = importlib.machinery.SourceFileLoader(
            "omk_settings_root_abort", os.path.join(REPO, "rootfs", "bin", "omarkable-settings-root"))
        m = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
        loader.exec_module(m)
        r, w = os.pipe()
        try:
            m._ABORT["fd"] = r
            t0 = time.monotonic()
            m.abort_wait(0.2)                          # nothing written: the whole wait
            self.assertGreaterEqual(time.monotonic() - t0, 0.15)
            os.write(w, b"hello\n")
            m.abort_wait(0.2)                          # other text: no abort
            os.write(w, b"abort\n")
            t0 = time.monotonic()
            with self.assertRaises(m.SuspendAborted):
                m.abort_wait(5)
            self.assertLess(time.monotonic() - t0, 1)
            os.close(w)
            w = None
            m._ABORT["buf"] = b""
            m.abort_wait(0.1)                          # the pipe's end: plain sleeps from now on
            self.assertIsNone(m._ABORT["fd"])
        finally:
            os.close(r)
            if w is not None:
                os.close(w)
        src = open(os.path.join(REPO, "rootfs", "bin", "omarkable-settings-root")).read()
        self.assertIn('die("the owner woke it before the suspend (power key or folio): not suspending", 5)', src)

    def test_exactly_one_swayidle_the_lock_one_replaces_the_auto_one(self):
        def idles(n):
            for _ in range(50):
                got = [c for c in self.calls() if c.startswith("swayidle")]
                if len(got) >= n:
                    return got
                __import__("time").sleep(0.1)
            return got

        dm = self.daemon("OMK_AUTOSLEEP=30\n")
        dm.restart_idle()
        auto = dm.idle_proc
        self.assertIsNotNone(auto)
        idles(1)
        dm.lock_idle_start()
        idles(2)
        self.assertIsNotNone(auto.poll(), "the auto-sleep swayidle still runs beside the lock screen's")
        live = [p for p in (dm.idle_proc, getattr(dm, "lock_idle_proc", None)) if p and p.poll() is None]
        self.assertEqual(len(live), 1)
        lock = live[0]
        dm.lock_idle_stop()                          # unlocked: the auto one back, the lock one gone
        self.assertIsNotNone(lock.poll())
        self.assertIsNotNone(dm.idle_proc)
        self.assertIsNone(dm.idle_proc.poll())
        self.assertEqual(idles(3),
                         ["swayidle -w timeout 1800 omarkable-display sleep",
                          "swayidle -w timeout 30 omarkable-display lock-idle",
                          "swayidle -w timeout 1800 omarkable-display sleep"])

    def test_a_new_daemon_stops_the_swayidles_an_earlier_one_left(self):
        ps = ("1276 swayidle -w timeout 1800 omarkable-display sleep\n"
              "12838 swayidle -w timeout 1800 omarkable-display sleep\n"
              "  99 swayidle -w timeout 30 omarkable-display lock-idle\n"
              "5 /bin/sh /tmp/x/bin/swayidle -w timeout 1800 omarkable-display sleep\n"
              "7 swayidle -w timeout 300 swaylock\n")
        self.assertEqual(D.stray_idles(ps, keep={12838}), [1276, 99])
        stray = subprocess.Popen(["sleep", "30"])
        try:
            dm = self.daemon()
            dm.stop_stray_idles(ps="%d swayidle -w timeout 1800 omarkable-display sleep\n" % stray.pid)
            self.assertEqual(stray.wait(5), -15)
        finally:
            if stray.poll() is None:
                stray.kill()
                stray.wait()

    def test_at_most_one_lock_process_and_it_is_reaped(self):
        import time
        with open(os.path.join(self.d, "bin", "omarkable-lock"), "w") as f:
            f.write("#!/bin/sh\necho lock >> %s\nsleep 1\n" % self.log)
        dm = self.daemon()
        p = dm.spawn_lock()
        self.assertIsNotNone(p)
        self.assertIsNone(dm.spawn_lock())           # still starting: not a second one
        for _ in range(40):
            if p.returncode is not None:
                break
            time.sleep(0.1)
        self.assertIsNotNone(p.returncode, "the ended lock was not reaped")
        self.assertEqual(self.calls().count("lock"), 1)



class PowerOffClearsThePanel(unittest.TestCase):
    """Every way of powering off ends with a blank panel (the owner, 2026-12-29: "I need you to work on long
    press / power off to clear screen fully"). A long press of the power key stays logind's power off
    (HandlePowerKeyLongPress=poweroff, which works even when the desktop hangs) and the bridge clears the panel
    on its way out (--clear-at-shutdown, bridge/tests/test-goodbye.c). The key's sway binding acts on the
    release, so the long press never starts a lock and a sleep first and a held key repeats nothing, and the
    power key does nothing while the system goes down."""

    setUp = SleepLocksAndDimsTheLight.setUp
    tearDown = SleepLocksAndDimsTheLight.tearDown
    light = SleepLocksAndDimsTheLight.light
    daemon = SleepLocksAndDimsTheLight.daemon
    calls = SleepLocksAndDimsTheLight.calls

    def systemctl(self, state):
        path = os.path.join(self.d, "bin", "systemctl")
        with open(path, "w") as f:
            f.write("#!/bin/sh\n[ \"$1\" = is-system-running ] && echo %s\nexit 1\n" % state)
        os.chmod(path, 0o755)

    def test_the_power_key_acts_on_its_release(self):
        for rel in ("rootfs/config/sway/config", "rootfs/config/firstrun/sway.conf"):
            with open(os.path.join(REPO, rel)) as f:
                lines = [ln.strip() for ln in f if "XF86PowerOff" in ln and ln.strip().startswith("bindsym")]
            self.assertTrue(lines, rel)
            for ln in lines:
                self.assertIn("--release", ln.split("XF86PowerOff")[0], "%s: %s" % (rel, ln))

    def test_the_power_key_does_nothing_while_the_system_goes_down(self):
        self.systemctl("stopping")
        dm = self.daemon()
        self.assertIsNone(dm.command("power-key"))
        __import__("time").sleep(0.3)
        self.assertEqual(self.calls(), [])   # no lock, no sleep screen, no suspend
        self.assertEqual(self.light(), 1234)
        self.assertFalse(dm.sleeping)

    def test_the_power_key_still_sleeps_while_the_system_runs(self):
        self.systemctl("running")
        dm = self.daemon()
        self.assertIsNone(dm.command("power-key"))
        self.assertEqual(self.calls(wait_for="swayidle")[:3], ["lock", "grid sleep light=1234", "suspend light=0"])

    def test_the_client_answers_0_while_the_system_goes_down(self):
        # No daemon may be left (shutdown stops it first): exit 0 all the same, so sway's
        # `|| omarkable-lock` starts no lock on the way down.
        import subprocess
        self.systemctl("stopping")
        env = dict(os.environ, XDG_RUNTIME_DIR=self.d)
        p = subprocess.run([sys.executable, os.path.join(REPO, "rootfs", "bin", "omarkable-display"), "power-key"],
                           env=env, capture_output=True, text=True, timeout=30)
        self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
        self.systemctl("running")
        p = subprocess.run([sys.executable, os.path.join(REPO, "rootfs", "bin", "omarkable-display"), "power-key"],
                           env=env, capture_output=True, text=True, timeout=30)
        self.assertNotEqual(p.returncode, 0, "without a daemon the running system's power key falls back to the lock")

    def test_the_system_state_is_read_from_systemd(self):
        class P:
            def __init__(self, out):
                self.stdout = out
        self.assertTrue(D.system_stopping(run=lambda *a, **k: P("stopping\n")))
        for out in ("running\n", "degraded\n", "starting\n", "", None):
            self.assertFalse(D.system_stopping(run=lambda *a, **k: P(out)), out)

        def boom(*a, **k):
            raise OSError("no systemctl")
        self.assertFalse(D.system_stopping(run=boom))

class SleepGapHooks(unittest.TestCase):
    """The sleep gap bench's hooks in the display daemon (lane sleepgap2, SLEEPGAP.md): root-owned files in
    /run/omarkable, read only when they exist. dev-wakenet-sleep off: that sleep does not arm Wake on LAN (the
    setting stays On); dev-kblight-sleep 0, or the switch kblight-sleep-off: the folio's key light 0 for the
    sleep and back at the wake. Without them each sleep is today's."""
    setUp_base = SleepLocksAndDimsTheLight.setUp
    tearDown_base = SleepLocksAndDimsTheLight.tearDown
    light = SleepLocksAndDimsTheLight.light
    daemon = SleepLocksAndDimsTheLight.daemon
    calls = SleepLocksAndDimsTheLight.calls

    def setUp(self):
        self.setUp_base()
        self.kept = (D.KBLIGHT, D.DEV_HOOK_DIR, D.DEV_HOOK_UIDS)
        self.kb = os.path.join(self.d, "rm_keyboard_backlight")
        os.makedirs(self.kb)
        self.kblight(2)   # his level 2 of 255
        D.KBLIGHT, D.DEV_HOOK_DIR, D.DEV_HOOK_UIDS = self.kb, os.path.join(self.d, "hooks"), (0, os.getuid())
        os.makedirs(D.DEV_HOOK_DIR)
        fl, kb = os.path.join(self.fl, "brightness"), os.path.join(self.kb, "brightness")
        with open(D.ROOT_HELPER[0], "w") as f:
            f.write("#!/bin/sh\ncase \"$1\" in suspend) echo \"suspend light=$(cat %s) kb=$(cat %s)\" >> %s;"
                    " echo '{\"slept_s\": 1}';; wakenet) echo \"wakenet $2\" >> %s; echo '{}';; esac\n"
                    % (fl, kb, self.log, self.log))

    def tearDown(self):
        D.KBLIGHT, D.DEV_HOOK_DIR, D.DEV_HOOK_UIDS = self.kept
        os.chmod(os.path.join(self.kb, "brightness"), 0o644)
        self.tearDown_base()

    def kblight(self, v=None):
        p = os.path.join(self.kb, "brightness")
        if v is not None:
            with open(p, "w") as f:
                f.write("%d\n" % v)
        with open(p) as f:
            return int(f.read().strip())

    def hook(self, name, word):
        with open(os.path.join(D.DEV_HOOK_DIR, name), "w") as f:
            f.write(word + "\n")

    def sleep(self, conf):
        dm = self.daemon(conf)
        self.assertIsNone(dm.command("power-key"))
        return dm, [c for c in self.calls(wait_for="swayidle") if not c.startswith(("lock", "swayidle"))]

    def displaylog(self):
        with open(D.LOG) as f:
            return f.read()

    def test_no_hook_no_switch_is_todays_sleep(self):
        os.chmod(os.path.join(self.kb, "brightness"), 0o444)   # any write would fail and be logged
        dm, calls = self.sleep("OMK_WAKE_NET=on\n")
        self.assertEqual(calls, ["grid sleep light=1234", "wakenet arm", "suspend light=0 kb=2", "wakenet disarm",
                                 "grid wake light=1234"])
        self.assertEqual(self.kblight(), 2)
        self.assertEqual(dm.last_sleep["wake_net"], "armed (setting)")
        self.assertFalse(os.path.exists(os.path.join(self.d, D.KBLIGHT_SAVED)))
        self.assertNotIn("key light", self.displaylog())

    def test_kblight_hook_0_turns_the_key_light_off_for_the_sleep_and_back(self):
        self.hook("dev-kblight-sleep", "0")
        dm, calls = self.sleep("OMK_WAKE_NET=on\n")
        self.assertEqual(calls, ["grid sleep light=1234", "wakenet arm", "suspend light=0 kb=0", "wakenet disarm",
                                 "grid wake light=1234"])
        self.assertEqual(self.kblight(), 2)
        self.assertFalse(os.path.exists(os.path.join(self.d, D.KBLIGHT_SAVED)))
        self.assertIn("key light off (was 2, bench file dev-kblight-sleep)", self.displaylog())

    def test_kblight_sleep_off_switch_does_it_for_every_sleep(self):
        key = D.feature_key("kblight-sleep-off")
        self.assertEqual(key, "OMK_FEAT_KBLIGHT_SLEEP_OFF")
        self.assertNotIn(key, D.DEFAULT_ON)   # off until measured
        self.assertFalse(D.feature_on({}, key))
        self.assertTrue(any(ln.startswith("kblight-sleep-off") for ln in D.feature_lines({})))
        for _ in range(2):
            dm, calls = self.sleep("OMK_FEAT_KBLIGHT_SLEEP_OFF=on\n")
            self.assertIn("suspend light=0 kb=0", calls)
            self.assertEqual(self.kblight(), 2)
            os.unlink(self.log)
            dm.woke_at = -100.0
        self.assertIn("key light off (was 2, switch kblight-sleep-off)", self.displaylog())

    def test_the_key_light_kept_by_a_stopped_daemon_is_the_one_given_back(self):
        """A daemon stopped during the sleep leaves the saved level: the next sleep start keeps it, never the 0."""
        conf = {"OMK_FEAT_KBLIGHT_SLEEP_OFF": "on"}
        self.assertTrue(D.kblight_sleep_off(conf).startswith("key light off (was 2"))
        self.assertEqual(self.kblight(), 0)
        self.assertTrue(D.kblight_sleep_off(conf).startswith("key light off (was 2"))
        self.assertEqual(D.kblight_wake(), 2)
        self.assertEqual(self.kblight(), 2)
        self.assertIsNone(D.kblight_wake())   # nothing kept: nothing written
        self.assertIsNone(D.kblight_sleep_off({}))

    @unittest.skipIf(os.getuid() == 0, "root writes a read-only file anyway")
    def test_a_key_light_that_cannot_be_switched_off_is_not_logged_as_off(self):
        """Review (low): a failed write of the 0 says so; the level stays kept and the wake writes nothing."""
        os.chmod(os.path.join(self.kb, "brightness"), 0o444)
        got = D.kblight_sleep_off({"OMK_FEAT_KBLIGHT_SLEEP_OFF": "on"})
        self.assertEqual(got, "key light: could not switch it off (was 2, switch kblight-sleep-off)")
        self.assertEqual(self.kblight(), 2)
        self.assertEqual(D.kblight_wake(), 2)
        self.assertFalse(os.path.exists(os.path.join(D.RUN, D.KBLIGHT_SAVED)))

    def test_wakenet_hook_off_skips_the_arm_for_that_sleep_only(self):
        self.hook("dev-wakenet-sleep", "off")
        dm, calls = self.sleep("OMK_WAKE_NET=on\n")
        self.assertEqual(calls, ["grid sleep light=1234", "suspend light=0 kb=2", "grid wake light=1234"])
        self.assertEqual(dm.last_sleep["wake_net"], "off")
        self.assertEqual(dm.conf["OMK_WAKE_NET"], "on")   # the setting stays On
        self.assertIn("wake-net not armed for this sleep (setting): bench file dev-wakenet-sleep says off",
                      self.displaylog())
        os.unlink(os.path.join(D.DEV_HOOK_DIR, "dev-wakenet-sleep"))
        os.unlink(self.log)
        dm.woke_at = -100.0
        self.assertIsNone(dm.command("power-key"))
        self.assertIn("wakenet arm", self.calls(wait_for="wakenet disarm"))

    def test_hooks_must_be_root_owned_files_with_a_known_word(self):
        self.hook("dev-kblight-sleep", "1")
        self.hook("dev-wakenet-sleep", "on")
        self.assertIsNone(D.dev_hook("dev-kblight-sleep", ("product", "0")))
        self.assertIsNone(D.dev_hook("dev-wakenet-sleep", ("product", "off")))
        os.makedirs(os.path.join(D.DEV_HOOK_DIR, "dev-x-sleep"))
        self.assertIsNone(D.dev_hook("dev-x-sleep", ("product", "0")))
        self.hook("dev-kblight-sleep", "0")
        self.assertEqual(D.dev_hook("dev-kblight-sleep", ("product", "0")), "0")
        if os.getuid() != 0:
            D.DEV_HOOK_UIDS = (0,)   # the test user's file is not root's
            self.assertIsNone(D.dev_hook("dev-kblight-sleep", ("product", "0")))
            self.assertIsNone(D.kblight_sleep_off({}))


class SleepScreen(unittest.TestCase):
    """The sleep screen is the omarkable mark with "Sleeping" hand-lettered under it (Caveat glyphs as paths,
    branding/tools/make-sleep-screen.py), not the lock screen's artwork; power off leaves a blank page with
    the light off; the artwork never takes the keyboard (the lock's watcher sent it Escape, which closed it)."""
    PNGS = {"sleep-2160x1620.png": ("7c19283ea9fc6e5e4bcb82bdeec6692b2c0df21c1dfd6970913c22efc70c9cb4", 2160, 1620),
            "sleep.png": ("21367b03975b12788b970c7225ac230026c8ddaabdb84c9ab6d68bb31aaede7c", 1620, 2160)}

    def setUp(self):
        with open(os.path.join(REPO, "rootfs", "lib", "omarkable_grid.py")) as f:
            self.src = f.read()

    grid_function = GridScrolling.grid_function

    def test_sleep_shows_the_sleep_screen_and_goodbye_a_blank_page(self):
        role, _ = self.grid_function("artwork_role")
        self.assertEqual(role("sleep", False), "sleep_landscape")
        self.assertEqual(role("sleep", True), "sleep_portrait")
        self.assertIsNone(role("goodbye", False))
        body = self.src.split("    def artwork(self):", 1)[1].split("\n    def ", 1)[0]
        self.assertNotIn("lockscreen_", body)

    def test_the_artwork_never_takes_the_keyboard(self):
        keys, _ = self.grid_function("takes_keyboard")
        self.assertFalse(keys("sleep"))
        self.assertFalse(keys("goodbye"))
        self.assertTrue(keys("settings"))
        self.assertTrue(keys("apps"))
        on_key = self.src.split("    def on_key(self, _w, ev):", 1)[1].split("\n    def ", 1)[0]
        self.assertLess(on_key.index("takes_keyboard"), on_key.index("KEY_Escape"))
        self.assertIn("KeyboardMode.NONE", self.src)

    def test_apps_search_keeps_the_keyboard_and_marks_its_focus(self):
        # The Folio types into the Apps search at once (EXCLUSIVE, takes_keyboard), while
        # omarkable-gestures holds the on-screen keyboard back until that line is tapped: the grid marks
        # the time before the line takes the focus, and its rectangle once laid out (the owner,
        # 2026-12-29: the keyboard opened with the Apps grid).
        import tempfile
        mark, ns = self.grid_function("write_field_mark")
        ns["os"] = os
        with tempfile.TemporaryDirectory() as d:
            p = os.path.join(d, "omarkable-grid.field")
            self.assertTrue(mark(p, 12345.6))
            self.assertEqual(open(p).read(), "12345\n")
            self.assertTrue(mark(p, 12345, (900, 40.5, 300, 44)))
            self.assertEqual(open(p).read(), "12345 900,40,300,44\n")
            self.assertEqual(sorted(os.listdir(d)), ["omarkable-grid.field"])
            self.assertFalse(mark(os.path.join(d, "missing", "f"), 1))
        self.assertIn('FIELD_MARK = os.path.join(RUN, "omarkable-grid.field")', self.src)
        body = self.src.split("    def focus_search(self):", 1)[1].split("\n    def ", 1)[0]
        self.assertLess(body.index("write_field_mark(FIELD_MARK"), body.index("grab_focus_without_selecting"))
        self.assertEqual(self.src.count("self.focus_search()"), 2)   # the kept and the built apps page
        self.assertEqual(self.src.count("grab_focus_without_selecting"), 1)
        keys, _ = self.grid_function("takes_keyboard")
        self.assertTrue(keys("apps"))
        self.assertIn("KeyboardMode.EXCLUSIVE if want", self.src)

    def test_search_line_rectangle_from_either_pygobject_shape(self):
        # review (Cerebras, 2026-12-29): translate_coordinates is (x, y) through PyGObject's Gtk 3
        # override and (ok, x, y) without it; neither may raise inside a GTK signal handler
        rect, _ = self.grid_function("widget_rect")

        class A:
            width, height = 300, 44

        class W:
            def __init__(self, r):
                self.r = r

            def translate_coordinates(self, top, x, y):
                return self.r

            def get_allocation(self):
                return A()
        self.assertEqual(rect(W((900, 40)), None), (900, 40, 300, 44))
        self.assertEqual(rect(W((True, 900, 40)), None), (900, 40, 300, 44))
        self.assertIsNone(rect(W((False, 0, 0)), None))
        self.assertIsNone(rect(W(None), None))
        body = self.src.split("    def mark_search(self, *_):", 1)[1].split("\n    def ", 1)[0]
        self.assertIn("widget_rect(entry, self.win)", body)
        self.assertNotIn("translate_coordinates", body)

    def test_goodbye_turns_the_light_off_and_cleans_the_page(self):
        import tempfile
        body = self.src.split("    def goodbye(self):", 1)[1].split("\n    def ", 1)[0]
        self.assertIn("light_off()", body)
        self.assertIn('"omarkable-refresh"', body)
        off, ns = self.grid_function("light_off")
        self.assertLess(ns["GOODBYE_REFRESH_MS"], ns["GOODBYE_EXIT_MS"])
        d = tempfile.mkdtemp()
        with open(os.path.join(d, "brightness"), "w") as f:
            f.write("900\n")
        ns["os"] = os
        self.assertTrue(off(d))
        with open(os.path.join(d, "brightness")) as f:
            self.assertEqual(f.read().strip(), "0")

    def test_every_style_has_the_sleep_screen(self):
        dist = os.path.join(REPO, "branding", "dist")
        with open(os.path.join(dist, "styles.json")) as f:
            styles = json.load(f)["styles"]
        self.assertGreaterEqual(len(styles), 2)
        for st in styles:
            self.assertEqual(st["files"].get("sleep_landscape"), "sleep-2160x1620.png", st["id"])
            self.assertEqual(st["files"].get("sleep_portrait"), "sleep.png", st["id"])
            for role in ("sleep_landscape", "sleep_portrait", "sleep_landscape_svg", "sleep_portrait_svg"):
                self.assertTrue(os.path.isfile(os.path.join(dist, st["files"][role])), (st["id"], role))

    # The dark wake's corner icons (branding/tools/make-sleep-icons.py): 44 px squares, 22 logical px at scale 2.
    ICONS = {"sleep-icon-wol.png": "9a1d022fa6ce100bcce41830375ad19a8a10d89f4d4d8aaa33c9e3d295998e5f", "sleep-icon-ssh.png": "c7f2ab757a222ecd88bcc2c43119a339a3dc4ef463761c90b35b2598e89643aa"}

    def test_every_style_has_the_corner_icons_and_no_on_lan_page(self):
        dist = os.path.join(REPO, "branding", "dist")
        with open(os.path.join(dist, "styles.json")) as f:
            styles = json.load(f)["styles"]
        for st in styles:
            self.assertEqual(st["files"].get("sleep_icon_wol"), "sleep-icon-wol.png", st["id"])
            self.assertEqual(st["files"].get("sleep_icon_ssh"), "sleep-icon-ssh.png", st["id"])
            self.assertEqual([r for r in st["files"] if "onlan" in r], [], st["id"])
        self.assertEqual([f for f in os.listdir(dist) if f.startswith("onlan")], [])

    def test_the_corner_icons_are_small_black_on_white(self):
        import hashlib
        dist = os.path.join(REPO, "branding", "dist")
        inks = {}
        for name, sha in self.ICONS.items():
            path = os.path.join(dist, name)
            with open(path, "rb") as f:
                self.assertEqual(hashlib.sha256(f.read()).hexdigest(), sha, name)
            w, h, rows = _png_gray(path)
            self.assertEqual((w, h), (44, 44), name)
            # pure black and white (crisp on the panel), a white frame so the two never touch
            self.assertEqual(set(v for r in rows for v in r), {0, 255}, name)
            self.assertTrue(all(v == 255 for v in rows[0] + rows[-1]), name)
            self.assertTrue(all(r[0] == 255 and r[-1] == 255 for r in rows), name)
            inks[name] = [(x, y) for y, r in enumerate(rows) for x, v in enumerate(r) if v == 0]
            self.assertTrue(0.15 < len(inks[name]) / (w * h) < 0.6, (name, len(inks[name])))
        self.assertNotEqual(inks["sleep-icon-wol.png"], inks["sleep-icon-ssh.png"])
        # the Wake on LAN icon is a square: ink along all four sides
        wol = set(inks["sleep-icon-wol.png"])
        for x, y in ((22, 2), (22, 41), (2, 22), (41, 22)):
            self.assertIn((x, y), wol, (x, y))

    def test_the_pictures_by_checksum_and_where_the_ink_lies(self):
        import hashlib
        dist = os.path.join(REPO, "branding", "dist")
        for name, (sha, w, h) in self.PNGS.items():
            path = os.path.join(dist, name)
            with open(path, "rb") as f:
                self.assertEqual(hashlib.sha256(f.read()).hexdigest(), sha, name)
            gw, gh, rows = _png_gray(path)
            self.assertEqual((gw, gh), (w, h), name)
            ink_rows = [y for y, r in enumerate(rows) if min(r) < 128]
            cols = [x for x in range(w) if any(rows[y][x] < 128 for y in ink_rows[::4])]
            # white paper all round, the drawing centered both ways
            self.assertTrue(all(v == 255 for v in rows[0]) and all(v == 255 for v in rows[-1]), name)
            self.assertLess(abs((cols[0] + cols[-1]) / 2 - w / 2), 12, name)
            self.assertLess(abs((ink_rows[0] + ink_rows[-1]) / 2 - h / 2), 12, name)
            # two bands, the mark then the word, with white between them
            gaps = [(a, b) for a, b in zip(ink_rows, ink_rows[1:]) if b - a > 40]
            self.assertEqual(len(gaps), 1, (name, gaps))
            mark_h, word_h = gaps[0][0] - ink_rows[0], ink_rows[-1] - gaps[0][1]
            self.assertTrue(480 <= mark_h <= 560, (name, mark_h))       # the mark, 520 px
            self.assertTrue(150 <= word_h <= 320, (name, word_h))       # "Sleeping", ascenders to descenders
            ink = sum(1 for y in ink_rows for v in rows[y] if v < 128) / float(w * h)
            self.assertTrue(0.02 < ink < 0.12, (name, ink))


class FrontLightOffAtStart(unittest.TestCase):
    """Every start begins with the front light off (the owner, 2026-12-29: "Whenever system starts up from
    power off - always start with no backlight"); the shutdown keeps the last level and turns it off."""
    SCRIPT = os.path.join(REPO, "full", "overlay", "usr", "lib", "omarkable", "full", "frontlight")

    def run_script(self, what, level, saved=None):
        import tempfile
        d = tempfile.mkdtemp()
        dev, state = os.path.join(d, "dev"), os.path.join(d, "state")
        os.makedirs(dev)
        os.makedirs(state)
        for n, v in (("brightness", level), ("max_brightness", 2047)):
            with open(os.path.join(dev, n), "w") as f:
                f.write("%d\n" % v)
        if saved is not None:
            with open(os.path.join(state, "frontlight"), "w") as f:
                f.write("%d\n" % saved)
        env = dict(os.environ, OMK_FRONTLIGHT_DEV=dev, OMK_STATE_DIR=state)
        p = subprocess.run(["sh", self.SCRIPT, what], env=env, capture_output=True, text=True, timeout=30)
        with open(os.path.join(dev, "brightness")) as f:
            now = int(f.read().strip())
        try:
            with open(os.path.join(state, "frontlight")) as f:
                kept = int(f.read().strip())
        except OSError:
            kept = None
        return p, now, kept

    def test_the_start_turns_it_off_whatever_was_saved(self):
        for saved in (1500, None):
            p, now, _ = self.run_script("restore", 20, saved)
            self.assertEqual(p.returncode, 0, p.stderr)
            self.assertEqual(now, 0, (saved, p.stdout))

    def test_the_shutdown_keeps_the_level_and_turns_it_off(self):
        p, now, kept = self.run_script("save", 700)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(kept, 700)
        self.assertEqual(now, 0)


class WakeNetMmcHost(WakeNetHelper):
    """The Paper Pro's kernel names the Wi-Fi card's interrupt after the MMC host (`200: ... mmc1`), not the
    platform device, so disarm said woke_by_wifi false for every network wake (2026-12-29 journal)."""

    def test_a_wake_by_the_wifi_cards_mmc_host_is_wifi(self):
        self.put(os.path.join(self.proc, "interrupts"),
                 "           CPU0       CPU1\n 21:          3          0     GICv3  51 Level     30370000.snvs:snvs-rtc-lp\n"
                 "200:       1234          0     GICv3  55 Level     mmc1\n")
        self.put(os.path.join(self.sys, "power", "pm_wakeup_irq"), "200\n")
        self.json_out(self.run_helper("arm"))
        j = self.json_out(self.run_helper("disarm"))
        self.assertEqual((j["woke_by"], j["woke_by_wifi"]), ("mmc1", True))


class WakeNetFilter(WakeNetHelper):
    """Wake on LAN's sub-choice (the owner, 2026-12-29: "Magic packet. Any general WOL packet", with
    Any network traffic as the other choice): reMarkable's Wi-Fi driver let ANY TCP frame wake a
    sleeping tablet (a messenger's server closing its connection woke it every 1 to 3 minutes).
    omarkable-kernel patch 0009 keeps that filter out unless /sys/module/iw61x_mlan/parameters/
    omk_wake_any_tcp is 1; omarkable-wakenet writes the switch before each sleep from
    OMK_WAKE_NET_FILTER (session.conf: magic, the default, or any) and never writes the setting.
    The kernel's side is a list of filter names (omk_wake_filters), so drop-in files in
    /etc/omarkable/wake.d can add filters a later kernel knows (the owner's design, 2026-12-29)."""

    def setUp(self):
        super().setUp()
        self.param = os.path.join(self.sys, "module", "iw61x_mlan", "parameters", "omk_wake_filters")
        os.makedirs(os.path.dirname(self.param))
        self.put(self.param, "magic,tcp-any\n")  # as an earlier "any" left it
        self.conf = os.path.join(self.d, "state", "session.conf")
        os.makedirs(os.path.dirname(self.conf))
        self.waked = os.path.join(self.d, "wake.d")
        os.makedirs(self.waked)

    def run_helper(self, *args):
        os.environ["OMK_WAKE_D"] = self.waked
        try:
            return super().run_helper(*args)
        finally:
            del os.environ["OMK_WAKE_D"]

    def test_magic_packet_only_by_default(self):
        j = self.json_out(self.run_helper("arm"))
        self.assertEqual(self.get(self.param), "magic")
        self.assertEqual((j["wake_filter"], j["wake_filters"]), ("magic", "magic"))
        self.assertEqual(j["triggers"], ["magic packet"])
        self.assertFalse(os.path.exists(self.conf))  # the default is never written into the settings

    def test_any_network_traffic_turns_the_drivers_tcp_filter_on(self):
        self.put(self.conf, "OMK_WAKE_NET=on\nOMK_WAKE_NET_FILTER=any\n")
        self.put(self.param, "magic\n")
        j = self.json_out(self.run_helper("arm"))
        self.assertEqual(self.get(self.param), "magic,tcp-any")
        self.assertEqual((j["wake_filter"], j["wake_filters"]), ("any", "magic,tcp-any"))
        self.assertEqual(self.get(self.conf), "OMK_WAKE_NET=on\nOMK_WAKE_NET_FILTER=any")  # untouched

    def test_each_sleep_follows_the_setting_of_that_moment(self):
        self.put(self.conf, "OMK_WAKE_NET_FILTER=any\n")
        self.json_out(self.run_helper("arm"))
        self.json_out(self.run_helper("disarm"))
        self.assertEqual(self.get(self.param), "magic,tcp-any")
        self.put(self.conf, "OMK_WAKE_NET_FILTER=magic\n")
        self.json_out(self.run_helper("arm"))
        self.assertEqual(self.get(self.param), "magic")

    def test_an_unknown_value_means_magic_packet(self):
        self.put(self.conf, "OMK_WAKE_NET_FILTER=tcp\n")
        j = self.json_out(self.run_helper("arm"))
        self.assertEqual((self.get(self.param), j["wake_filter"]), ("magic", "magic"))

    def test_a_kernel_without_the_switch_still_arms_and_says_so(self):
        os.unlink(self.param)  # omk6 and older: reMarkable's filter is always there
        j = self.json_out(self.run_helper("arm"))
        self.assertEqual((j["armed"], j["wake_filter"], j["wake_filters"]), (True, "magic", None))
        self.assertFalse(os.path.exists(self.param))

    def test_status_reports_the_choice_and_the_kernels_switch(self):
        self.put(self.conf, "OMK_WAKE_NET_FILTER=any\n")
        j = self.json_out(self.run_helper("status"))
        self.assertEqual((j["wake_filter"], j["wake_filters"]), ("any", "magic,tcp-any"))
        self.assertEqual(self.get(self.param), "magic,tcp-any")  # status changes nothing

    def test_drop_in_files_add_filters_once(self):
        self.put(os.path.join(self.waked, "10-ssh.conf"), "# SSH wakes it\ntcp-port:22\n\ntcp-any  # also\n")
        self.put(os.path.join(self.waked, "20-bad.conf"), "magic; rm -rf /\nTCP ANY\n")
        self.put(os.path.join(self.waked, "30-open.conf"), "tcp-port:80\n")
        os.chmod(os.path.join(self.waked, "30-open.conf"), 0o666)  # writable by others: ignored
        self.put(os.path.join(self.waked, "notes.txt"), "tcp-port:443\n")
        self.json_out(self.run_helper("arm"))
        self.assertEqual(self.get(self.param), "magic,tcp-port:22,tcp-any")


class WakeNetFilterSetting(unittest.TestCase):
    """The setting's way in: omarkable-display wake-net-filter magic|any (saved through the root
    helper, default magic), the root helper's allowed values, and Settings > Network's sub-choice
    under Wake on LAN with one short line per choice."""

    def test_the_daemon_keeps_magic_by_default_and_a_users_choice(self):
        self.assertEqual(D.DEFAULTS["OMK_WAKE_NET_FILTER"], "magic")
        self.assertEqual(D.SAVE_KEYS["wake-net-filter"], "OMK_WAKE_NET_FILTER")
        t = WakeNetDaemon("test_off_by_default")
        t.setUp()
        try:
            dm = t.daemon()
            self.assertEqual(dm.state()["wake_net_filter"], "magic")
            self.assertIsNone(dm.command("wake-net-filter any"))
            for _ in range(50):  # the save runs in the background
                if t.calls():
                    break
                time.sleep(0.1)
            self.assertEqual(t.calls(), ["set OMK_WAKE_NET_FILTER any"])
            self.assertEqual(dm.state()["wake_net_filter"], "any")
            self.assertEqual(dm.command("wake-net-filter tcp"), "wake-net-filter: magic or any")
            self.assertEqual(t.daemon("OMK_WAKE_NET_FILTER=any\n").state()["wake_net_filter"], "any")
            self.assertEqual(t.daemon("OMK_WAKE_NET_FILTER=tcp\n").state()["wake_net_filter"], "magic")
        finally:
            t.tearDown()

    def test_the_root_helper_takes_magic_or_any(self):
        loader = importlib.machinery.SourceFileLoader("omksettingsroot2", SETTINGS_ROOT)
        sspec = importlib.util.spec_from_loader("omksettingsroot2", loader)
        assert sspec is not None
        s = importlib.util.module_from_spec(sspec)
        loader.exec_module(s)
        self.assertEqual(s.allowed()["OMK_WAKE_NET_FILTER"], ["magic", "any"])

    def test_the_settings_sub_choice(self):
        ns = grid_ns("wake_filter_row")
        row = ns["wake_filter_row"]
        self.assertEqual(row(True, {}, {}, True), (True, "magic", ""))                     # magic by default
        self.assertEqual(row(True, {}, {"OMK_WAKE_NET_FILTER": "any"}, True), (True, "any", ""))
        self.assertEqual(row(True, {"wake_net_filter": "magic"}, {"OMK_WAKE_NET_FILTER": "any"}, True),
                         (True, "magic", ""))                                                # the daemon's word
        self.assertEqual(row(True, {"wake_net_filter": "bogus"}, {}, True), (True, "magic", ""))
        self.assertEqual(row(False, {}, {}, True), (False, "magic", "Needs full mode"))
        sens, cur, note = row(True, {}, {}, False)       # a kernel without patch 0009
        self.assertEqual((sens, cur), (True, "magic"))
        self.assertIn("kernel", note)
        choices = grid_ns()["WAKE_FILTER_CHOICES"]
        self.assertEqual([(v, lab) for v, lab, _line in choices],
                         [("magic", "Magic packet (recommended)"), ("any", "Any network traffic")])
        for _v, _lab, line in choices:                   # one short line each
            self.assertLessEqual(len(line), 90)
            self.assertNotIn("\n", line)
        src = grid_source()
        network = grid_method(src, "build_network")
        self.assertIn('self.display_set("wake-net-filter", v)', network)
        self.assertIn("wake_filter_row(full_mode(), self.display_state(), self.conf, wake_filter_switch())", network)
        self.assertLess(network.index('"Wake on LAN"'), network.index("WAKE_FILTER_CHOICES"))


class WakeGuard(unittest.TestCase):
    """Asleep, nothing but Wake on LAN and the owner's hand wakes the tablet (the owner, 2026-12-29:
    "nothing can wake it other than WOL ... No app. No incoming connection. Nothing. Like when
    remarkable sleeps. Dead."). omarkable-settings-root suspend keeps the power key, the folio's Hall
    sensor and the Wi-Fi card's SDIO host (omarkable-wakenet's) as wake sources, keeps the RTC only
    for an agent's --wake-after, limits reMarkable's hardware monitor (rm_hwmon) to the folio, turns
    every other enabled source off (accelerometer, USB-C port, Bluetooth host wake, ...) and puts
    each back after the wake."""

    def setUp(self):
        self.d = tempfile.mkdtemp(prefix="omk-wakeguard-")
        self.sys = os.path.join(self.d, "sys")
        loader = importlib.machinery.SourceFileLoader("omksettingsroot3", SETTINGS_ROOT)
        sspec = importlib.util.spec_from_loader("omksettingsroot3", loader)
        assert sspec is not None
        self.s = importlib.util.module_from_spec(sspec)
        loader.exec_module(self.s)
        self.devs = {}
        soc = os.path.join(self.sys, "devices", "platform", "soc@0")
        spec = [("pwrkey", "snvs/30370000.snvs:snvs-powerkey", "snvs_pwrkey", "enabled"),
                ("hall", "../gpio-hall-sensors", "gpio-keys", "enabled"),
                ("mmc", "bus/30b50000.mmc", "sdhci-esdhc-imx", "enabled"),
                ("rtc", "snvs/30370000.snvs:snvs-rtc-lp", "snvs_rtc", "enabled"),
                ("alarm", "snvs/30370000.snvs:snvs-rtc-lp/rtc/rtc0/alarmtimer.0.auto", "alarmtimer", "enabled"),
                ("accel", "bus/i2c-4/4-0019", "st_lis2dw12_i2c", "enabled"),
                ("usbc", "bus/i2c-4/4-0021", "fusb303b", "enabled"),
                ("bt", "bus/serial1/serial1-0", "btnxpuart", "enabled"),
                ("hwmon", "bus/serial0/serial0-0", "rm_hwmon", "enabled"),
                ("psy", "bus/i2c-1/1-0036/power_supply/max1726x_battery", "", "enabled"),
                ("touch", "bus/spi1/spi1.1", "elants_spi", "disabled")]
        for i, (key, rel, drv, val) in enumerate(spec):
            dev = os.path.normpath(os.path.join(soc, rel))
            os.makedirs(os.path.join(dev, "power"), exist_ok=True)
            self.put(os.path.join(dev, "power", "wakeup"), val + "\n")
            if drv:
                ddir = os.path.join(self.sys, "bus", "x", "drivers", drv)
                os.makedirs(ddir, exist_ok=True)
                os.symlink(ddir, os.path.join(dev, "driver"))
            w = os.path.join(self.sys, "class", "wakeup", "wakeup%d" % i)
            os.makedirs(w)
            os.symlink(dev, os.path.join(w, "device"))
            self.devs[key] = dev
        os.makedirs(os.path.join(self.devs["mmc"], "mmc_host", "mmc1"))
        self.put(os.path.join(self.devs["hwmon"], "allowed_wakeup"), "0x07ff\n")
        w = os.path.join(self.sys, "class", "wakeup", "wakeup99")  # a hwmon wake reason: the same device
        os.makedirs(w)
        os.symlink(self.devs["hwmon"], os.path.join(w, "device"))

    def tearDown(self):
        import shutil
        shutil.rmtree(self.d, ignore_errors=True)

    def put(self, path, text):
        with open(path, "w") as f:
            f.write(text)

    def wake(self, key):
        with open(os.path.join(self.devs[key], "power", "wakeup")) as f:
            return f.read().strip()

    def snapshot(self):
        out = {k: self.wake(k) for k in self.devs}
        with open(os.path.join(self.devs["hwmon"], "allowed_wakeup")) as f:
            out["hwmon_allowed"] = f.read().strip()
        return out

    def test_only_wake_on_lan_and_the_owners_hand_stay(self):
        before = self.snapshot()
        changes = self.s.wake_guard(self.sys, rtc=False)
        now = self.snapshot()
        for k in ("pwrkey", "hall", "mmc", "hwmon", "psy"):
            self.assertEqual(now[k], "enabled", k)
        for k in ("rtc", "alarm", "accel", "usbc", "bt", "touch"):
            self.assertEqual(now[k], "disabled", k)
        # rm_hwmon: the folio (bit 7), a charger plugged in (bit 6, RM_HWMON_WS_CHARGER_CONNECTED: a connect
        # only, so unplugging wakes nothing) and the low power alarm (bit 10, so a battery running empty is
        # woken to power off cleanly); keys, pen, taps, motion, accessories stay off
        self.assertEqual(now["hwmon_allowed"], "0x04c0")
        self.s.wake_restore(changes)
        self.assertEqual(self.snapshot(), before)

    def test_without_the_charger_wake_the_monitor_keeps_the_folio_only(self):
        changes = self.s.wake_guard(self.sys, rtc=False, charger=False)
        self.assertEqual(self.snapshot()["hwmon_allowed"], "0x0480")   # the folio and the low power alarm
        self.s.wake_restore(changes)
        self.assertEqual(self.snapshot()["hwmon_allowed"], "0x07ff")

    def wake_count_dirs(self, counts):
        for i, (name, n) in enumerate(counts.items()):
            w = os.path.join(self.sys, "class", "wakeup", "wakeup%d" % (200 + i))
            os.makedirs(w, exist_ok=True)
            self.put(os.path.join(w, "name"), name + "\n")
            self.put(os.path.join(w, "event_count"), "%d\n" % n)

    def test_a_charger_wake_is_told_by_the_wake_counts(self):
        # rm_hwmon reports the reason of its wake as an event of the wakeup source named after it; the power
        # key, the folio's sensor or the folio bit rising too means the owner's hand, not the charger
        base = {"RM_HWMON_WS_CHARGER_CONNECTED": 3, "RM_HWMON_WS_FOLIO_OPENED": 0,
                "30370000.snvs:snvs-powerkey": 5, "gpio-hall-sensors": 1, "mmc1": 0}
        self.wake_count_dirs(base)
        before = self.s.wake_counts(self.sys)
        self.assertEqual(before["RM_HWMON_WS_CHARGER_CONNECTED"], 3)
        self.assertFalse(self.s.woke_by_charger(before, dict(before)))
        for rose, want in (((("RM_HWMON_WS_CHARGER_CONNECTED"),), True),
                           (("RM_HWMON_WS_CHARGER_CONNECTED", "30370000.snvs:snvs-powerkey"), False),
                           (("RM_HWMON_WS_CHARGER_CONNECTED", "gpio-hall-sensors"), False),
                           (("RM_HWMON_WS_CHARGER_CONNECTED", "RM_HWMON_WS_FOLIO_OPENED"), False),
                           (("30370000.snvs:snvs-powerkey",), False), (("mmc1",), False)):
            after = dict(before)
            for name in rose:
                after[name] += 1
            self.assertEqual(self.s.woke_by_charger(before, after), want, rose)
        self.assertFalse(self.s.woke_by_charger({}, {"RM_HWMON_WS_CHARGER_CONNECTED": 1}))  # unknown before

    def test_the_hwmon_bits_are_the_vendor_drivers(self):
        # rm_hwmon.h: RM_HWMON_WS_KEYBOARD_PRESS = 0, ..., CHARGER_CONNECTED = 6, FOLIO_OPENED = 7, ...,
        # LOW_POWER_DETECTED = 10; bit n of allowed_wakeup is reason n
        names = ["KEYBOARD_PRESS", "DOCKED_PEN", "UNDOCKED_PEN", "DOUBLE_TAP", "SINGLE_TAP", "MOTION",
                 "CHARGER_CONNECTED", "FOLIO_OPENED", "ACCESSORY_ATTACHED", "ACCESSORY_DETACHED", "LOW_POWER_DETECTED"]

        def bits(v):
            n = int(v, 16)
            self.assertEqual(n >> len(names), 0, v)
            return [x for i, x in enumerate(names) if n & (1 << i)]
        self.assertEqual(bits(self.s.HWMON_SLEEP_WAKE), ["CHARGER_CONNECTED", "FOLIO_OPENED", "LOW_POWER_DETECTED"])
        self.assertEqual(bits(self.s.HWMON_NO_CHARGER), ["FOLIO_OPENED", "LOW_POWER_DETECTED"])

    def test_a_low_power_wake_is_told_by_the_wake_counts(self):
        # the low power alarm rising wins over everything else that rose in the same wake: the battery is empty
        base = {"RM_HWMON_WS_LOW_POWER_DETECTED": 0, "RM_HWMON_WS_CHARGER_CONNECTED": 3,
                "30370000.snvs:snvs-powerkey": 5, "mmc1": 0}
        self.wake_count_dirs(base)
        before = self.s.wake_counts(self.sys)
        self.assertFalse(self.s.woke_by_low_power(before, dict(before)))
        for rose, low, charger in (((("RM_HWMON_WS_LOW_POWER_DETECTED"),), True, False),
                                   (("RM_HWMON_WS_LOW_POWER_DETECTED", "RM_HWMON_WS_CHARGER_CONNECTED"), True, False),
                                   (("RM_HWMON_WS_LOW_POWER_DETECTED", "mmc1"), True, False),
                                   (("RM_HWMON_WS_CHARGER_CONNECTED",), False, True), (("mmc1",), False, False)):
            after = dict(before)
            for name in rose:
                after[name] += 1
            self.assertEqual(self.s.woke_by_low_power(before, after), low, rose)
            self.assertEqual(self.s.woke_by_charger(before, after), charger, rose)

    def test_the_suspend_reports_a_low_power_wake(self):
        body = open(SETTINGS_ROOT, encoding="utf-8").read().split("def suspend_guarded(", 1)[1].split("\ndef ", 1)[0]
        self.assertIn('"low_power_wake": woke_by_low_power(', body)

    def test_the_suspend_reports_a_charger_wake(self):
        src = open(SETTINGS_ROOT, encoding="utf-8").read()
        body = src.split("def suspend_guarded(", 1)[1].split("\ndef ", 1)[0]
        self.assertLess(body.index("wake_counts(SYSFS)"), body.index("write_once(\"/sys/power/state\""))
        self.assertIn('"charger_wake": woke_by_charger(', body)
        cmd = src.split("def cmd_suspend(", 1)[1].split("\ndef ", 1)[0]
        self.assertIn('"--no-charger-wake"', cmd)
        self.assertIn("charger=charger", cmd)

    def test_an_agents_rtc_alarm_stays_a_wake_source(self):
        changes = self.s.wake_guard(self.sys, rtc=True)
        self.assertEqual((self.wake("rtc"), self.wake("alarm"), self.wake("accel")), ("enabled", "enabled", "disabled"))
        self.s.wake_restore(changes)
        self.assertEqual(self.wake("accel"), "enabled")

    def test_the_suspend_guards_and_always_restores(self):
        body = open(SETTINGS_ROOT, encoding="utf-8").read().split("def cmd_suspend(", 1)[1].split("\ndef ", 1)[0]
        self.assertIn("wake_guard(SYSFS, rtc=bool(wake_after), charger=charger)", body)
        self.assertIn("finally:", body)
        self.assertIn("wake_restore(", body.split("finally:", 1)[1])


class PenChargerAsleep(unittest.TestCase):
    """Asleep, the Marker's wireless charger is off unless the tablet is on a charger (sleeppower lane,
    2026-12-30: the tablet drew about 0.55 W asleep, 1.6 days of standby). reMarkable's CTN730 driver
    (ctn730_rm) keeps the NFC charger powered through a suspend: its suspend handler only masks the
    charging events and its interrupt, so the chip goes on detecting and charging the Marker in its holder
    while the rest of the tablet sleeps. Its `nfc` rfkill switch powers the chip off (NFC_PWR_EN):
    omarkable-settings-root suspend blocks it unless the Marker charges (MarkerStockRule: the same rule as
    awake, so the wake puts nothing back)."""

    def setUp(self):
        self.d = tempfile.mkdtemp(prefix="omk-pencharger-")
        self.sys = os.path.join(self.d, "sys")
        loader = importlib.machinery.SourceFileLoader("omksettingsroot4", SETTINGS_ROOT)
        sspec = importlib.util.spec_from_loader("omksettingsroot4", loader)
        assert sspec is not None
        self.s = importlib.util.module_from_spec(sspec)
        loader.exec_module(self.s)
        self.s.MARKER_RUN = os.path.join(self.d, "run")
        # the rfkill switches as on the tablet: Bluetooth (hci0), Wi-Fi (phy0) and the Marker charger (ctn730)
        for i, (name, typ, soft) in enumerate((("hci0", "bluetooth", "1"), ("phy0", "wlan", "0"),
                                               ("ctn730", "nfc", "0"))):
            self.mk(os.path.join("class", "rfkill", "rfkill%d" % i), name=name, type=typ, soft=soft)
        # the power supplies as the drivers name them (max77963-charger.c, max1726x, ctn730_rm, elants_spi):
        # the charger's input is type USB (online with a USB or a wall charger in); the pen's are Wireless
        for name, typ, online in (("max1726x_battery", "Battery", None), ("max77963-charger", "USB", "0"),
                                  ("max77963-bat", "Battery", None), ("max77963-sys", "Unknown", None),
                                  ("nfc-marker-battery", "Wireless", "1"),
                                  ("elants-marker-battery", "Wireless", "1")):
            vals = {"type": typ}
            if online is not None:
                vals["online"] = online
            self.mk(os.path.join("class", "power_supply", name), **vals)

    def tearDown(self):
        import shutil
        shutil.rmtree(self.d, ignore_errors=True)

    def mk(self, rel, **vals):
        p = os.path.join(self.sys, rel)
        os.makedirs(p, exist_ok=True)
        for k, v in vals.items():
            with open(os.path.join(p, k), "w") as f:
                f.write(v + "\n")

    def soft(self, i):
        with open(os.path.join(self.sys, "class", "rfkill", "rfkill%d" % i, "soft")) as f:
            return f.read().strip()

    def test_the_marker_charger_is_off_while_asleep_and_after(self):
        changes = self.s.pen_charger_guard(self.sys)
        self.assertEqual(self.soft(2), "1")                       # the charger powered off for the sleep
        self.assertEqual((self.soft(0), self.soft(1)), ("1", "0"))  # Bluetooth and Wi-Fi as they were
        self.s.wake_restore(changes)
        self.assertEqual(self.soft(2), "1")                       # and after: off unless the Marker charges

    def test_a_charger_found_off_stays_off(self):
        self.mk(os.path.join("class", "rfkill", "rfkill2"), soft="1")
        changes = self.s.pen_charger_guard(self.sys)
        self.assertEqual(changes, [])
        self.s.wake_restore(changes)
        self.assertEqual(self.soft(2), "1")

    def test_on_a_charger_the_pen_still_charges(self):
        # a Marker the chip reads at 50 %: on wall power it charges (to 95 %), whatever the settings
        from unittest import mock
        self.mk(os.path.join("class", "power_supply", "nfc-marker-battery"), present="1", capacity="50",
                capacity_level="Normal", status="Charging")
        self.mk(os.path.join("class", "power_supply", "max77963-charger"), online="1")
        with mock.patch.object(self.s.time, "sleep", lambda sec: None):
            self.assertEqual(self.s.pen_charger_guard(self.sys, conf={"OMK_PEN_ASLEEP_BELOW": "off"}), [])
            self.assertEqual(self.soft(2), "0")
            self.mk(os.path.join("class", "power_supply", "max77963-charger"), online="0")
            self.mk(os.path.join("class", "power_supply", "mains"), type="Mains", online="1")  # any mains supply too
            self.assertEqual(self.s.pen_charger_guard(self.sys, conf={"OMK_PEN_ASLEEP_BELOW": "off"}), [])
            self.assertEqual(self.soft(2), "0")
            # no Marker for the chip to find: off again (stock's NFC enable timeout)
            self.mk(os.path.join("class", "power_supply", "nfc-marker-battery"), present="0")
            os.remove(os.path.join(self.s.MARKER_RUN, "marker.json"))
            self.s.pen_charger_guard(self.sys)
            self.assertEqual(self.soft(2), "1")

    def test_the_pens_own_supplies_are_not_a_charger(self):
        # the pen's supplies (type Wireless) read online 1 while the Marker sits in its holder: not wall power
        self.assertFalse(self.s.on_external_power(self.sys))

    def test_the_suspend_turns_it_off_and_always_back_on(self):
        with open(SETTINGS_ROOT, encoding="utf-8") as f:
            body = f.read().split("def cmd_suspend(", 1)[1].split("\ndef ", 1)[0]
        self.assertIn("pen_charger_guard(SYSFS, guard)", body)
        # inside the try, recording into the wake guard's list as it goes, so the finally puts back every
        # switch it turned off and the wake guard's sources too, even if it stops half way
        self.assertLess(body.index("try:"), body.index("pen_charger_guard(SYSFS, guard)"))
        self.assertLess(body.index("pen_charger_guard(SYSFS, guard)"), body.index("finally:"))
        self.assertIn("wake_restore(guard)", body.split("finally:", 1)[1])

    def test_the_guard_records_into_the_list_it_is_given(self):
        changes = [("x", "y")]
        self.assertIs(self.s.pen_charger_guard(self.sys, changes), changes)
        self.assertEqual(changes, [("x", "y")])      # nothing of the charger to put back at the wake
        self.assertEqual(self.soft(2), "1")


class DarkWake(SleepLocksAndDimsTheLight):
    """A wake by the network is dark (the owner, 2026-12-29: "Screen should not even show it is being woken
    ... No light no nothing"; "if no ssh in 30 seconds after WOL it goes back to sleep"; 23:15: "Let it say
    sleeping but two icons on top right. One little WOL square icon for wake on lan. And to the left of it a
    user / network computer icon to indicate active ssh connection if any"): the light stays off, no lock,
    the page keeps saying Sleeping with the Wake on LAN square in its top right corner, the user icon left of
    it while an SSH session is open, and without SSH or a hold the corner is cleared and it suspends again.
    Icon changes are partial updates of the corner (a clean pass, never a full refresh). The power key during
    it wakes normally. The Sleeping screen itself reaches the panel as one full refresh after the grid drew
    it over the output."""

    def setUp(self):
        super().setUp()
        import socket
        import tempfile
        self.dsaved = (D.DARK_WAKE_S, D.SLEEP_DRAW_WAIT_S, D.SCREENCOPY_SETTLE_S, D.FULL_REFRESH_WAIT_S, D.PROC)
        D.DARK_WAKE_S, D.SLEEP_DRAW_WAIT_S, D.SCREENCOPY_SETTLE_S, D.FULL_REFRESH_WAIT_S = 0.4, 0.3, 0.0, 0.0
        D.PROC = tempfile.mkdtemp(prefix="omk-proc-", dir=self.d)
        # the root helper: disarm answers woke_by_wifi true while the file net-wakes holds a count above 0
        L, B, n = self.log, os.path.join(self.fl, "brightness"), os.path.join(self.d, "net-wakes")
        with open(D.ROOT_HELPER[0], "w") as f:
            f.write("#!/bin/sh\ncase \"$1 $2\" in\n"
                    " suspend*) echo \"suspend light=$(cat %s)\" >> %s; echo '{\"slept_s\": 1}';;\n"
                    " 'wakenet arm') echo '{\"armed\": true}';;\n"
                    " 'wakenet disarm') c=$(cat %s 2>/dev/null || echo 0);"
                    " if [ \"$c\" -gt 0 ]; then echo $((c - 1)) > %s; echo '{\"woke_by\": \"mmc1\", \"woke_by_wifi\": true}';"
                    " else echo '{\"woke_by\": \"gpio-keys\", \"woke_by_wifi\": false}'; fi;;\nesac\n" % (B, L, n, n))
        # the grid draws its page and says so (omarkable-sleep-drawn), like the real one at full size
        with open(os.path.join(self.d, "bin", "omarkable-grid"), "w") as f:
            f.write("#!/bin/sh\necho \"grid $* light=$(cat %s)\" >> %s\n"
                    "case \"$1\" in sleep) : > %s/%s;; esac\n" % (B, L, self.d, D.SLEEP_DRAWN))
        self.srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.srv.bind(os.path.join(self.d, "display.sock"))
        self.srv.listen(4)

    def tearDown(self):
        self.srv.close()
        D.DARK_WAKE_S, D.SLEEP_DRAW_WAIT_S, D.SCREENCOPY_SETTLE_S, D.FULL_REFRESH_WAIT_S, D.PROC = self.dsaved
        super().tearDown()

    def net_wakes(self, n):
        with open(os.path.join(self.d, "net-wakes"), "w") as f:
            f.write("%d\n" % n)

    def dark_daemon(self):
        dm = self.daemon("OMK_WAKE_NET=on\n")
        dm.srv = self.srv
        dm.sent = []
        mark = os.path.join(self.d, D.SLEEP_DRAWN)
        dm.ctl = lambda *lines: dm.sent.extend("%s%s" % (ln, " (page drawn)" if os.path.exists(mark) else "")
                                               for ln in lines) or True
        return dm

    def test_a_save_during_the_dark_wake_is_reaped_without_another_client(self):
        """smoke13 S3b: the dark wake's loop served clients but never reaped, so a save's sudo child (wake-net
        on at the Sleeping screen) stayed a zombie until the next client command."""
        import socket
        import threading
        import time
        D.DARK_WAKE_S = 8.0                          # the class's tearDown puts it back
        self.net_wakes(1)
        dm = self.dark_daemon()
        res = {}
        t = threading.Thread(target=lambda: res.setdefault("err", dm.command("power-key")), daemon=True)
        t.start()
        end = time.monotonic() + 15
        while not (dm.__dict__.get("dark") and any(c.startswith("grid sleep wol") for c in self.calls())):
            self.assertLess(time.monotonic(), end, "no dark wake: %s" % self.calls())
            time.sleep(0.05)
        dm.save(OMK_REAP_TEST="1")                   # the root helper's set ends at once
        p = dm.pending_saves()["OMK_REAP_TEST"][2]
        end = time.monotonic() + 4
        while p.returncode is None and time.monotonic() < end:
            time.sleep(0.05)                         # never polled here: only the daemon's reap sets it
        alive = p.returncode is None
        c = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        c.settimeout(15)
        try:
            c.connect(os.path.join(self.d, "display.sock"))
            c.sendall(b"power-key\n")               # his wake ends the dark wake
            t.join(15)
        finally:
            c.close()
        self.assertFalse(alive, "the save's child was not reaped during the dark wake")
        self.assertNotIn(p, dm.children)
        self.assertFalse(t.is_alive())

    def test_every_wait_inside_a_sleep_reaps_each_turn(self):
        import inspect
        for f in (D.Daemon.run_suspend, D.Daemon.charge_wait, D.Daemon.dark_wait):
            src = inspect.getsource(f)
            self.assertIn("self.child_fds()", src, f.__name__)
            self.assertIn("self.child_turn(r)", src, f.__name__)

    def test_a_network_wake_stays_dark_shows_the_wol_icon_and_sleeps_again(self):
        self.net_wakes(1)
        dm = self.dark_daemon()
        self.assertIsNone(dm.command("power-key"))
        calls = [c for c in self.calls(wait_for="swayidle") if not c.startswith("swayidle")]
        self.assertEqual(calls, ["lock", "grid sleep light=1234", "suspend light=0", "grid sleep wol light=0",
                                 "grid sleep light=0", "suspend light=0", "grid wake light=1234"], calls)
        self.assertEqual(dm.last_sleep["dark_wakes"], 1)
        self.assertFalse(dm.dark)

    def ssh_login(self, pid, args=b"sshd-session: omk@pts/0"):
        os.makedirs(os.path.join(D.PROC, pid))
        with open(os.path.join(D.PROC, pid, "cmdline"), "wb") as f:
            f.write(args + b"\0")

    def test_the_corner_icons_follow_wake_on_lan_and_ssh(self):
        # WOL only: the square; an SSH session: the user icon too; it ends: the square only; asleep: none.
        import shutil
        import threading
        self.net_wakes(1)
        D.DARK_WAKE_S = 2.0
        dm = self.dark_daemon()
        t = threading.Thread(target=dm.command, args=("power-key",), daemon=True)
        t.start()
        self.calls(wait_for="grid sleep wol light")
        self.ssh_login("21")
        self.ssh_login("20", b"sshd-session: omk [priv]")        # the privileged half is not a session
        self.calls(wait_for="grid sleep wol ssh")
        shutil.rmtree(os.path.join(D.PROC, "21"))
        t.join(20)
        self.assertFalse(t.is_alive())
        grid = [c.rsplit(" light=", 1)[0] for c in self.calls() if c.startswith("grid")]
        self.assertEqual(grid, ["grid sleep", "grid sleep wol", "grid sleep wol ssh", "grid sleep wol",
                                "grid sleep", "grid wake"], grid)
        # the first Sleeping screen is the one full refresh; every icon change is a clean pass of the corner
        sent = [x.split(" (")[0] for x in dm.sent]
        self.assertEqual(sent[:2], ["full", "hold 900"], sent)
        self.assertNotIn("full", sent[2:], sent)
        self.assertEqual(sent[2:], ["release", "clean", "clean", "clean", "clean", "hold 900", "release"], sent)

    def test_the_icons_a_dark_wake_shows(self):
        self.assertEqual(D.dark_icons(0), ("wol",))
        self.assertEqual(D.dark_icons(1), ("wol", "ssh"))
        self.assertEqual(D.dark_icons(3), ("wol", "ssh"))

    def test_no_on_lan_page_is_left(self):
        for name in ("omarkable-display", "omarkable-grid"):
            with open(os.path.join(REPO, "rootfs", "bin", name)) as f:
                src = f.read()
            self.assertNotIn("onlan", src, name)
            self.assertNotIn("On LAN", src, name)

    def test_the_sleeping_screen_is_one_full_refresh_after_it_is_drawn(self):
        dm = self.dark_daemon()
        self.assertIsNone(dm.command("power-key"))
        self.assertEqual(dm.sent[:2], ["full (page drawn)", "hold 900 (page drawn)"], dm.sent)
        self.assertNotIn("clean", " ".join(dm.sent[:2]))

    def test_the_power_key_during_a_dark_wake_wakes_normally(self):
        import socket
        import threading
        self.net_wakes(100)
        D.DARK_WAKE_S = 20
        dm = self.dark_daemon()
        t = threading.Thread(target=dm.command, args=("power-key",), daemon=True)
        t.start()
        self.calls(wait_for="grid sleep wol")
        c = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        c.connect(os.path.join(self.d, "display.sock"))
        c.sendall(b"power-key\n")
        c.settimeout(10)
        self.assertIn(b'"ok": true', c.recv(65536))
        c.close()
        t.join(10)
        self.assertFalse(t.is_alive())
        calls = self.calls()
        self.assertEqual(calls.count("suspend light=0"), 1, calls)
        self.assertIn("grid wake light=1234", calls)
        self.assertEqual(self.light(), 1234)

    def test_omarkable_sleep_ends_a_dark_wake_and_ssh_keeps_it(self):
        dm = self.dark_daemon()
        dm.dark = True
        self.assertIsNone(dm.command("sleep-now"))
        self.assertTrue(dm.dark_sleep)
        for pid, args in (("10", b"sshd: /usr/bin/sshd -D [listener] 0 of 10-100 startups"),
                          ("11", b"sshd-session: root [priv]"), ("12", b"sshd-session: root@notty"),
                          ("13", b"sshd: omk@pts/0")):
            os.makedirs(os.path.join(D.PROC, pid))
            with open(os.path.join(D.PROC, pid, "cmdline"), "wb") as f:
                f.write(args + b"\0")
        self.assertEqual(D.ssh_sessions(), 2)

    def test_a_test_sleep_during_a_dark_wake_sleeps_with_the_alarm_and_answers_after_its_wake(self):
        # chargeproof, 2026-12-31: `omarkable-display sleep 900` sent during a dark wake printed the status at
        # once and no RTC test sleep followed. Now it ends the dark wake; the next suspend has the alarm and is
        # the agent's own, like a test sleep started awake (--owner: no app's lock stops it); the answer comes
        # after that sleep's wake (a bench reads the journal then); the RTC's wake leaves the light off and the
        # page Sleeping (benchsleeppage: a dark wake, answered at once; the power key after it is his wake).
        import socket
        import threading
        self.net_wakes(1)
        D.DARK_WAKE_S = 20
        dm = self.dark_daemon()
        argv, run = [], dm.run_suspend

        def suspend(a):
            argv.append(list(a[len(D.ROOT_HELPER):]))
            p = run(a)
            if "--wake-after" in a:   # the helper's answer when the RTC alarm ended the sleep
                p = subprocess.CompletedProcess(a, p.returncode, '{"slept_s": 1, "rtc_wake": true}\n', p.stderr)
            return p
        dm.run_suspend = suspend
        t = threading.Thread(target=dm.do_sleep, daemon=True)   # an idle sleep: not the owner's
        t.start()
        try:
            self.calls(wait_for="grid sleep wol")
            c = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            c.connect(os.path.join(self.d, "display.sock"))
            c.sendall(b"sleep 900\n")
            c.settimeout(10)
            reply = c.recv(65536)
            at_reply = [x for x in self.calls() if x.startswith("suspend")]
            drawn = [x for x in self.calls() if x.startswith("grid wake")]
            lit = self.light()
            c.close()
            self.assertIn(b'"ok": true', reply)
            self.assertEqual(len(at_reply), 2, "answered before the test sleep: %s" % at_reply)
            self.assertEqual((drawn, lit), ([], 0))
        finally:
            dm.dark_owner = True
            t.join(10)
        self.assertFalse(t.is_alive())
        self.assertEqual(argv, [["suspend", "--abortable"],
                                ["suspend", "--abortable", "--owner", "--wake-after", "900"]], argv)
        self.assertTrue(dm.last_sleep.get("rtc_wake"), dm.last_sleep)
        self.assertEqual(self.light(), 1234)
        self.assertFalse(dm.dark)
        self.assertIsNone(getattr(dm, "dark_alarm", None))

    def test_a_test_sleep_while_a_sleep_is_on_its_way_says_so(self):
        dm = self.dark_daemon()
        dm.sleeping, dm.dark = True, False
        err = dm.command("sleep 60")
        self.assertIn("a sleep is already on its way", err or "", err)

    def test_only_the_test_sleeps_client_waits_for_the_wake(self):
        # The dark wake's test sleep keeps its own client for the wake; the next client is answered at once.
        import socket
        dm = self.dark_daemon()
        dm.dark = True
        self.assertIsNone(dm.command("sleep 60"))   # not through a client: nothing to keep
        a, b = socket.socketpair()
        b.sendall(b"status\n")
        b.settimeout(5)
        dm.on_client(a)
        self.assertIn(b'"ok": true', b.recv(65536))
        b.close()
        self.assertEqual(getattr(dm, "wake_clients", []), [])
        self.assertEqual(dm.dark_alarm, 60)

    def test_the_owners_wake_before_the_test_sleep_tells_its_client(self):
        import socket
        import threading
        self.net_wakes(1)
        D.DARK_WAKE_S = 20
        dm = self.dark_daemon()
        started = threading.Event()

        def dark_wait():   # the test sleep's request, then the power key before the wait ends
            dm.dark = True
            started.set()
            dm.on_client(self.srv.accept()[0])
            return "owner"
        dm.dark_wait = dark_wait
        t = threading.Thread(target=dm.do_sleep, daemon=True)
        t.start()
        self.assertTrue(started.wait(10))
        c = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        c.connect(os.path.join(self.d, "display.sock"))
        c.sendall(b"sleep 900\n")
        c.settimeout(10)
        reply = json.loads(c.recv(65536).decode())
        c.close()
        t.join(10)
        self.assertFalse(t.is_alive())
        self.assertFalse(reply["ok"], reply)
        self.assertIn("the owner woke it before its test sleep of 900 s", reply.get("error", ""))
        self.assertEqual([x for x in self.calls() if x.startswith("suspend")], ["suspend light=0"])
        self.assertEqual(self.light(), 1234)

    def test_a_daemon_stopped_before_the_test_sleep_says_so_and_sleep_0_is_named(self):
        # Review lows: a stop (a deploy) is not the owner's wake; `sleep 0` is a test sleep without an alarm.
        import socket
        import threading
        for secs in (7, 0):
            self.net_wakes(1)
            dm = self.dark_daemon()
            started, out = threading.Event(), []

            def dark_wait(dm=dm, started=started, out=out):
                dm.dark = True
                started.set()
                dm.on_client(self.srv.accept()[0])
                out.append(dm.asked_to_sleep())
                raise SystemExit(0)
            dm.dark_wait = dark_wait

            def run(dm=dm):
                try:
                    dm.do_sleep()
                except SystemExit:
                    pass
            t = threading.Thread(target=run, daemon=True)
            t.start()
            self.assertTrue(started.wait(10))
            c = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            c.connect(os.path.join(self.d, "display.sock"))
            c.sendall(b"sleep %d\n" % secs)
            c.settimeout(10)
            reply = json.loads(c.recv(65536).decode())
            c.close()
            t.join(10)
            self.assertFalse(t.is_alive())
            self.assertFalse(reply["ok"], reply)
            self.assertEqual(reply.get("error"), "the display daemon stopped during the sleep", secs)
            self.assertEqual(out, ["asked to sleep (a test sleep of %d s)" % secs])

    def test_only_the_wifi_cards_interrupt_is_a_network_wake(self):
        self.assertTrue(D.network_wake({"woke_by_wifi": True}))
        for other in ({"woke_by_wifi": False}, {}, None, {"woke_by_wifi": "yes"}):
            self.assertFalse(D.network_wake(other))

    def test_grace_is_thirty_seconds(self):
        self.assertEqual(self.dsaved[0], 30)


class TheOwnersSleepWinsOverAnAppsWakeLock(unittest.TestCase):
    """2026-12-29 23:52 and 23:55: "wake lock held, not suspending: koreader" refused two sleeps. The lock was
    an agent lane's hold named after the lane (not KOReader: v2026.07.1 takes no kernel wake lock and enables
    SDL's screensaver, so it sets no idle inhibitor either), but any app's lock did the same: the helper refused
    the power key, the folio and `omarkable sleep` while ANY foreign lock was listed. Now the owner's request
    always sleeps, and idle sleep waits for an app's lock only until it is APP_LOCK_CAP_S old."""

    def setUp(self):
        SleepLocksAndDimsTheLight.setUp(self)
        self.wk = os.path.join(self.d, "class-wakeup")
        os.makedirs(self.wk)
        self.saved_wk = D.WAKEUP_CLASS if hasattr(D, "WAKEUP_CLASS") else None
        D.WAKEUP_CLASS = self.wk
        # the helper logs its arguments and refuses (exit 4) a foreign lock unless told otherwise
        path = D.ROOT_HELPER[0]
        with open(path, "w") as f:
            f.write("#!/bin/bash\n[ \"$1\" = suspend ] || exit 0\nshift\necho \"suspend $*\" >> %s\n"
                    "echo '{\"slept_s\": 1}'\n" % self.log)
        os.chmod(path, 0o755)

    def tearDown(self):
        if self.saved_wk is not None:
            D.WAKEUP_CLASS = self.saved_wk
        SleepLocksAndDimsTheLight.tearDown(self)

    light = SleepLocksAndDimsTheLight.light
    daemon = SleepLocksAndDimsTheLight.daemon
    calls = SleepLocksAndDimsTheLight.calls

    def app_lock(self, name="koreader", age_ms=None):
        with open(D.WAKE_LOCKS, "w") as f:
            f.write("omarkable-panel %s\n" % name)
        if age_ms is not None:
            w = os.path.join(self.wk, "wakeup7")
            os.makedirs(w, exist_ok=True)
            for k, v in (("name", name), ("active_time_ms", str(age_ms))):
                with open(os.path.join(w, k), "w") as f:
                    f.write(v + "\n")

    def suspends(self):
        return [c for c in self.calls() if c.startswith("suspend")]

    def test_the_power_key_sleeps_whatever_app_holds_a_wake_lock(self):
        self.app_lock(age_ms=5000)
        dm = self.daemon()
        self.assertIsNone(dm.command("power-key"))
        self.assertEqual(self.suspends(), ["suspend --abortable --owner"])

    def test_omarkable_sleep_sleeps_whatever_app_holds_a_wake_lock(self):
        self.app_lock(age_ms=5000)
        dm = self.daemon()
        self.assertIsNone(dm.command("sleep-now"))
        self.assertEqual(self.suspends(), ["suspend --abortable --owner"])

    def test_closing_the_folio_sleeps_whatever_app_holds_a_wake_lock(self):
        self.app_lock(age_ms=5000)
        dm = self.daemon()
        self.assertIsNone(dm.command("folio"))
        self.assertEqual(self.suspends(), ["suspend --abortable --owner"])

    def test_closing_the_folio_keeps_an_agents_deliberate_hold(self):
        with open(D.STAY_AWAKE, "w") as f:
            f.write("%d\n" % (time.time() + 3600))
        dm = self.daemon()
        self.assertTrue(dm.command("folio").startswith("held: "))
        self.assertEqual(self.suspends(), [])

    def test_closing_the_folio_while_the_system_goes_down_does_nothing(self):
        dm = self.daemon()
        saved = D.system_stopping
        D.system_stopping = lambda: True
        try:
            self.assertIsNone(dm.command("folio"))
        finally:
            D.system_stopping = saved
        self.assertEqual(self.calls(), [])

    def test_the_folio_switch_runs_the_folio_sleep(self):
        with open(os.path.join(REPO, "rootfs", "config", "sway", "config")) as f:
            conf = f.read()
        self.assertRegex(conf, r"(?m)^bindswitch --locked lid:on exec omarkable-display folio$")
        self.assertIn("folio", D.LONG_COMMANDS)

    def test_idle_sleep_waits_for_a_young_app_lock_only_until_the_cap(self):
        self.assertEqual(D.APP_LOCK_CAP_S, 600)
        self.app_lock(age_ms=120000)                 # taken two minutes ago (a download)
        dm = self.daemon()
        self.assertTrue(dm.command("sleep").startswith("held: "))
        self.assertEqual(self.suspends(), [])
        self.assertIn("swayidle -w timeout 481 omarkable-display sleep timeout 1 true resume "
                      "omarkable-display idle-resume", self.calls(wait_for="swayidle"))
        self.assertEqual(dm.idle_mode, "wait")
        self.app_lock(age_ms=600000)                 # still held ten minutes on: sleep anyway
        self.assertIsNone(dm.command("sleep"))
        self.assertEqual(self.suspends(), ["suspend --abortable --allow-lock koreader"])

    def test_a_lock_whose_age_the_kernel_hides_still_ends_at_the_cap(self):
        self.app_lock()                              # no class/wakeup entry: the daemon's own clock
        dm = self.daemon()
        self.assertTrue(dm.command("sleep").startswith("held: "))
        dm.app_lock_seen["koreader"] -= 601
        self.assertIsNone(dm.command("sleep"))
        self.assertEqual(self.suspends(), ["suspend --abortable --allow-lock koreader"])

    def test_the_lock_screens_30_s_sleep_is_capped_the_same_way(self):
        with open(os.path.join(self.d, "omarkable-locked"), "w") as f:
            f.write("%d\n" % os.getpid())
        self.app_lock(age_ms=599000)
        dm = self.daemon()
        self.assertTrue(dm.command("lock-idle").startswith("held: "))
        self.assertIn("swayidle -w timeout 2 omarkable-display lock-idle timeout 1 true resume "
                      "omarkable-display idle-resume", self.calls(wait_for="swayidle"))
        self.app_lock(age_ms=601000)
        self.assertIsNone(dm.command("lock-idle"))
        self.assertEqual(self.suspends(), ["suspend --abortable --allow-lock koreader"])

    def test_input_after_the_wait_puts_the_normal_idle_timer_back(self):
        self.app_lock(age_ms=1000)
        dm = self.daemon()
        dm.command("sleep")
        self.assertIsNone(dm.command("idle-resume"))
        self.assertEqual(dm.idle_mode, "auto")
        self.assertIn("swayidle -w timeout 1800 omarkable-display sleep",
                      self.calls(wait_for="swayidle -w timeout 1800"))

    def test_agents_and_the_sessions_own_locks_are_not_app_locks(self):
        with open(D.WAKE_LOCKS, "w") as f:
            f.write("omarkable omarkable-panel omk-agent-x\n")
        self.assertEqual(D.app_wake_locks(), {})

    def test_a_waiting_swayidle_an_earlier_daemon_left_is_found(self):
        ps = ("41 swayidle -w timeout 481 omarkable-display sleep timeout 1 true resume omarkable-display idle-resume\n"
              "42 swayidle -w timeout 1800 omarkable-display sleep\n")
        self.assertEqual(D.stray_idles(ps), [41, 42])


class TheHelperLetsTheOwnerSleep(unittest.TestCase):
    """omarkable-settings-root suspend: refuses an app's wake lock by default (exit 4), never with --owner,
    and not for a lock named by --allow-lock (the daemon's idle sleep after the cap)."""

    def run_suspend(self, args, locks="omarkable-panel koreader"):
        import contextlib
        import io
        from unittest import mock
        loader = importlib.machinery.SourceFileLoader(
            "omk_settings_root_owner", os.path.join(REPO, "rootfs", "bin", "omarkable-settings-root"))
        m = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
        loader.exec_module(m)
        writes = []
        m.read = lambda path, default="": {"/sys/power/wake_lock": locks,
                                           "/sys/power/state": "freeze mem"}.get(path, default)
        m.write = lambda path, value: True
        m.write_once = lambda path, value: writes.append(value) or True
        m.epd_pmic_wait = lambda *a, **k: 0.0
        err = io.StringIO()
        with mock.patch.dict(os.environ, {"OMK_SUSPEND_ANY": "1"}), mock.patch.object(m.subprocess, "run"), \
                mock.patch.object(m.time, "sleep"), contextlib.redirect_stdout(io.StringIO()), \
                contextlib.redirect_stderr(err):
            try:
                m.cmd_suspend(list(args))
                code = 0
            except SystemExit as e:
                code = e.code
        return code, writes, err.getvalue()

    def test_an_apps_lock_refuses_a_plain_suspend(self):
        code, writes, err = self.run_suspend([])
        self.assertEqual((code, writes), (4, []))
        self.assertIn("koreader", err)

    def test_the_owner_sleeps_whatever_lock_is_held(self):
        for locks in ("omarkable-panel koreader", "omarkable-panel omk-agent-x koreader"):
            code, writes, err = self.run_suspend(["--owner"], locks)
            self.assertEqual((code, writes), (0, ["mem"]), err)

    def test_an_allowed_lock_does_not_refuse_but_another_does(self):
        self.assertEqual(self.run_suspend(["--allow-lock", "koreader"])[:2], (0, ["mem"]))
        self.assertEqual(self.run_suspend(["--allow-lock", "other"])[:2], (4, []))
        self.assertEqual(self.run_suspend(["--allow-lock", "koreader"], "koreader newer")[:2], (4, []))
        self.assertEqual(self.run_suspend(["--allow-lock", "--wake-after", "30"])[0], 2)   # never a flag as a name


class ChargeWake(DarkWake):
    """A charger plugged into a sleeping tablet wakes it in the dark for a few seconds (the owner, 2026-12-30:
    "should it wake if it has to to start one charge. Then sleep again?"): asleep nothing sets the charger's
    input limit, which stays at the 50 mA safe value until the USB-C controller's driver reads the charger's
    advertisement (1.5 or 3 A). The wake draws nothing (the Sleeping page stays, the bridge stays held, no
    release, no corner icons), the light stays off, no lock; it waits until the charger's input limit leaves
    50 mA (at least CHARGE_WAKE_MIN_S, at most CHARGE_WAKE_S) and suspends again. The power key during it is
    the owner's wake. More than CHARGE_WAKES_MAX charger wakes in one sleep: the rest of the sleep without the
    charger wake, so a charger that keeps waking it cannot keep it awake."""

    def setUp(self):
        super().setUp()
        self.csaved = (D.CHARGE_WAKE_S, D.CHARGE_WAKE_MIN_S, D.POWER_SUPPLY)
        D.CHARGE_WAKE_S, D.CHARGE_WAKE_MIN_S = 0.6, 0.1
        D.POWER_SUPPLY = os.path.join(self.d, "power_supply")
        os.makedirs(os.path.join(D.POWER_SUPPLY, "max77963-charger"))
        os.makedirs(os.path.join(D.POWER_SUPPLY, "max1726x_battery"))
        # the same chip's battery side has a current_max too: its fast-charge current, never the input limit
        os.makedirs(os.path.join(D.POWER_SUPPLY, "max77963-bat"))
        with open(os.path.join(D.POWER_SUPPLY, "max77963-bat", "current_max"), "w") as f:
            f.write("2500000\n")
        self.limit(50000)
        L, B, n = self.log, os.path.join(self.fl, "brightness"), os.path.join(self.d, "charger-wakes")
        with open(D.ROOT_HELPER[0], "w") as f:
            f.write("#!/bin/sh\ncase \"$1 $2\" in\n"
                    " suspend*) o=''; case \" $* \" in *' --no-charger-wake '*) o=' no-charger';; esac;"
                    " echo \"suspend light=$(cat %s)$o\" >> %s; c=$(cat %s 2>/dev/null || echo 0);"
                    " if [ -z \"$o\" ] && [ \"$c\" -gt 0 ]; then echo $((c - 1)) > %s;"
                    " echo '{\"slept_s\": 1, \"charger_wake\": true}';"
                    " else echo '{\"slept_s\": 1, \"charger_wake\": false}'; fi;;\n"
                    " 'wakenet arm') echo '{\"armed\": true}';;\n"
                    " 'wakenet disarm') echo '{\"woke_by\": \"rm_hwmon\", \"woke_by_wifi\": false}';;\nesac\n"
                    % (B, L, n, n))

    def tearDown(self):
        D.CHARGE_WAKE_S, D.CHARGE_WAKE_MIN_S, D.POWER_SUPPLY = self.csaved
        super().tearDown()

    def limit(self, ua):
        # max77963's charger reports CHGIN_ILIM as current_max (uA; the tablet has no input_current_limit:
        # 2026-12-30 POWER_SUPPLY_CURRENT_MAX=3075000 on a 3 A charger; 50 mA reads back as 50000)
        with open(os.path.join(D.POWER_SUPPLY, "max77963-charger", "current_max"), "w") as f:
            f.write("%d\n" % ua)

    def charger_wakes(self, n):
        with open(os.path.join(self.d, "charger-wakes"), "w") as f:
            f.write("%d\n" % n)

    def charge_daemon(self, conf="OMK_WAKE_NET=off\n"):
        dm = self.daemon(conf)
        dm.srv = self.srv
        dm.sent = []
        dm.ctl = lambda *lines: dm.sent.extend(lines) or True
        return dm

    def displaylog(self):
        try:
            with open(D.LOG) as f:
                return f.read()
        except OSError:
            return ""

    def test_a_charger_wake_draws_nothing_and_sleeps_again(self):
        self.charger_wakes(1)
        self.limit(1500000)
        dm = self.charge_daemon()
        self.assertIsNone(dm.command("power-key"))
        calls = [c for c in self.calls(wait_for="swayidle") if not c.startswith("swayidle")]
        self.assertEqual(calls, ["lock", "grid sleep light=1234", "suspend light=0", "suspend light=0",
                                 "grid wake light=1234"], calls)
        self.assertEqual(dm.sent, ["full", "hold 900", "release"], dm.sent)   # held through the charger wake
        self.assertEqual(dm.last_sleep["charge_wakes"], 1)
        self.assertIn("charge wake 1: input limit 1500 mA", self.displaylog())
        self.assertFalse(dm.dark)

    def test_a_charger_wake_needs_no_wake_on_lan(self):
        self.charger_wakes(1)
        self.limit(3000000)
        dm = self.charge_daemon("OMK_WAKE_NET=on\n")
        self.assertIsNone(dm.command("power-key"))
        self.assertEqual(self.calls().count("suspend light=0"), 2, self.calls())

    def test_the_wait_ends_at_its_cap_when_the_limit_stays_at_50_mA(self):
        import time
        self.charger_wakes(1)
        dm = self.charge_daemon()
        t0 = time.monotonic()
        self.assertIsNone(dm.command("power-key"))
        self.assertGreaterEqual(time.monotonic() - t0, D.CHARGE_WAKE_S)
        self.assertEqual(self.calls().count("suspend light=0"), 2, self.calls())
        self.assertIn("charge wake 1: input limit still 50 mA after", self.displaylog())

    def test_the_power_key_during_a_charger_wake_wakes_normally(self):
        import socket
        import threading
        import time
        self.charger_wakes(100)
        D.CHARGE_WAKE_S = 20
        dm = self.charge_daemon()
        t = threading.Thread(target=dm.command, args=("power-key",), daemon=True)
        t.start()
        for _ in range(100):   # the charger wake has begun
            if "charge wake 1: a charger was plugged in" in self.displaylog():
                break
            time.sleep(0.1)
        c = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        c.connect(os.path.join(self.d, "display.sock"))
        c.sendall(b"power-key\n")
        c.settimeout(10)
        self.assertIn(b'"ok": true', c.recv(65536))
        c.close()
        t.join(10)
        self.assertFalse(t.is_alive())
        calls = self.calls()
        self.assertEqual(calls.count("suspend light=0"), 1, calls)
        self.assertIn("grid wake light=1234", calls)
        self.assertEqual(self.light(), 1234)

    def test_a_charger_that_keeps_waking_it_loses_the_charger_wake(self):
        self.charger_wakes(100)
        self.limit(1500000)
        dm = self.charge_daemon()
        self.assertIsNone(dm.command("power-key"))
        sus = [c for c in self.calls() if c.startswith("suspend")]
        self.assertEqual(sus, ["suspend light=0"] * 3 + ["suspend light=0 no-charger"], sus)
        self.assertEqual(dm.last_sleep["charge_wakes"], 3)

    def test_omarkable_sleep_during_a_charger_wake_says_so(self):
        dm = self.charge_daemon()
        dm.srv = None          # no socket: the wait still runs (and a missing one is no crash)
        dm.dark_owner = False
        orig = D.charge_wait_done
        D.charge_wait_done = lambda *a, **k: False
        try:
            dm.dark_sleep = True
            import threading
            def ask():
                import time
                time.sleep(0.3)
                dm.dark_sleep = True
            threading.Thread(target=ask, daemon=True).start()
            why = dm.charge_wait()
        finally:
            D.charge_wait_done = orig
        self.assertEqual(why, "asked to sleep (omarkable sleep)")
        self.assertFalse(dm.dark)

    def test_the_charger_wake_decision(self):
        self.assertEqual(self.csaved[:2], (5.0, 2.0))
        self.assertEqual((D.CHARGE_SAFE_UA, D.CHARGE_WAKES_MAX), (50000, 3))
        done = D.charge_wait_done
        for limit, t, want in ((50000, 0.5, False), (1500000, 0.5, False), (1500000, 2.0, True),
                               (3000000, 2.5, True), (500000, 2.0, True), (50000, 4.9, False), (50000, 5.0, True),
                               (None, 3.0, False), (None, 5.0, True)):
            self.assertEqual(done(limit, t, min_s=2.0, cap_s=5.0), want, (limit, t))
        self.assertTrue(D.charger_wake('note\n{"slept_s": 1, "charger_wake": true}\n'))
        for out in ('{"slept_s": 1, "charger_wake": false}', '{"slept_s": 1}', "", "x", None,
                    '{"charger_wake": "yes"}', "[1]"):
            self.assertFalse(D.charger_wake(out), out)

    def test_the_charger_input_limit_is_read_from_the_charger(self):
        self.limit(1500000)
        self.assertEqual(D.charger_input_limit(), 1500000)
        self.limit(50000)
        self.assertEqual(D.charger_input_limit(), 50000)
        os.unlink(os.path.join(D.POWER_SUPPLY, "max77963-charger", "current_max"))
        self.assertIsNone(D.charger_input_limit())


class LowBatteryWake(DarkWake):
    """A battery running empty while asleep wakes the tablet (rm_hwmon's low power alarm stays allowed) so
    UPower's critical action powers it off cleanly: that wake, and any wake with the battery at UPower's
    critical level, is the normal wake (the light back, the lock), never a dark or a charger wake, and the
    tablet does not sleep again at the lock screen."""

    def setUp(self):
        super().setUp()
        self.bsaved = (D.POWER_SUPPLY, D.UPOWER_CONF)
        D.POWER_SUPPLY = os.path.join(self.d, "power_supply")
        os.makedirs(os.path.join(D.POWER_SUPPLY, "max1726x_battery"))
        self.battery(50, "Discharging")
        D.UPOWER_CONF = os.path.join(self.d, "UPower.conf")
        with open(D.UPOWER_CONF, "w") as f:
            f.write("[UPower]\nUsePercentageForPolicy=true\nPercentageAction=3\n")
        # the suspend helper says low_power_wake while the file low-power-wakes holds a count above 0
        L, B, lp = self.log, os.path.join(self.fl, "brightness"), os.path.join(self.d, "low-power-wakes")
        with open(D.ROOT_HELPER[0]) as f:
            body = f.read()
        old = " suspend*) echo \"suspend light=$(cat %s)\" >> %s; echo '{\"slept_s\": 1}';;" % (B, L)
        self.assertIn(old, body)
        body = body.replace(old, " suspend*) echo \"suspend light=$(cat %s)\" >> %s; c=$(cat %s 2>/dev/null || echo 0);"
                            " if [ \"$c\" -gt 0 ]; then echo $((c - 1)) > %s;"
                            " echo '{\"slept_s\": 1, \"low_power_wake\": true, \"charger_wake\": false}';"
                            " else echo '{\"slept_s\": 1, \"low_power_wake\": false}'; fi;;" % (B, L, lp, lp))
        with open(D.ROOT_HELPER[0], "w") as f:
            f.write(body)

    def tearDown(self):
        D.POWER_SUPPLY, D.UPOWER_CONF = self.bsaved
        super().tearDown()

    def battery(self, capacity, status):
        for name, v in (("capacity", str(capacity)), ("status", status)):
            with open(os.path.join(D.POWER_SUPPLY, "max1726x_battery", name), "w") as f:
                f.write(v + "\n")

    def low_power_wakes(self, n):
        with open(os.path.join(self.d, "low-power-wakes"), "w") as f:
            f.write("%d\n" % n)

    def lock_idle_spawned(self, dm):
        return getattr(dm, "idle_mode", None) == "lock"

    def test_the_low_power_alarm_wakes_normally_and_stays_awake(self):
        self.low_power_wakes(1)
        dm = self.dark_daemon()
        self.assertIsNone(dm.command("power-key"))
        calls = [c for c in self.calls() if not c.startswith("swayidle")]
        self.assertEqual(calls, ["lock", "grid sleep light=1234", "suspend light=0", "grid wake light=1234"], calls)
        self.assertEqual(self.light(), 1234)
        self.assertTrue(dm.last_sleep.get("low_battery"))
        self.assertFalse(self.lock_idle_spawned(dm))   # no sleep again at the lock screen: UPower powers off

    def test_a_low_power_wake_through_the_network_flag_is_not_dark(self):
        # the Wi-Fi card's interrupt may be pending too: the empty battery wins, no dark wake, no re-suspend
        self.low_power_wakes(1)
        self.net_wakes(1)
        dm = self.dark_daemon()
        self.assertIsNone(dm.command("power-key"))
        calls = [c for c in self.calls() if not c.startswith("swayidle")]
        self.assertEqual(calls.count("suspend light=0"), 1, calls)
        self.assertNotIn("grid sleep wol light=0", calls)
        self.assertIn("grid wake light=1234", calls)

    def test_a_network_wake_at_the_critical_level_is_not_dark(self):
        self.net_wakes(1)
        self.battery(3, "Discharging")
        dm = self.dark_daemon()
        self.assertIsNone(dm.command("power-key"))
        calls = [c for c in self.calls() if not c.startswith("swayidle")]
        self.assertEqual(calls.count("suspend light=0"), 1, calls)
        self.assertNotIn("grid sleep wol light=0", calls)
        self.assertIn("grid wake light=1234", calls)
        self.assertFalse(self.lock_idle_spawned(dm))

    def test_a_network_wake_above_the_critical_level_or_charging_stays_dark(self):
        for cap, status in ((4, "Discharging"), (1, "Charging"), (1, "Full")):
            self.battery(cap, status)
            self.assertFalse(D.battery_critical(), (cap, status))
        self.battery(3, "Discharging")
        self.assertTrue(D.battery_critical())
        self.net_wakes(1)
        self.battery(50, "Discharging")
        dm = self.dark_daemon()
        self.assertIsNone(dm.command("power-key"))
        self.assertIn("grid sleep wol light=0", self.calls())

    def test_the_lock_screen_does_not_sleep_again_at_the_critical_level(self):
        dm = self.dark_daemon()
        with open(os.path.join(self.d, "omarkable-locked"), "w") as f:
            f.write("%d\n" % os.getpid())
        self.battery(2, "Discharging")
        self.assertIn("battery", dm.command("lock-idle") or "")
        self.assertNotIn("suspend light=0", self.calls())

    def test_upowers_default_level_is_two_percent_and_no_battery_is_not_critical(self):
        os.unlink(D.UPOWER_CONF)
        self.battery(2, "Discharging")
        self.assertTrue(D.battery_critical())
        self.battery(3, "Discharging")
        self.assertFalse(D.battery_critical())
        import shutil
        shutil.rmtree(os.path.join(D.POWER_SUPPLY, "max1726x_battery"))
        self.assertFalse(D.battery_critical())

    def test_the_low_battery_decision(self):
        self.assertTrue(D.low_battery_wake('x\n{"slept_s": 1, "low_power_wake": true}\n'))
        for out in ('{"slept_s": 1, "low_power_wake": false}', '{"slept_s": 1}', "", "x", None, "[1]",
                    '{"low_power_wake": "yes"}'):
            self.assertFalse(D.low_battery_wake(out), out)


class TestAlarmWakeStaysDark(DarkWake):
    """Every wake that is not the owner's keeps the Sleeping page (the owner's standing rule, 2026-12-31: the page
    says Sleeping with its small top right icons while the tablet is asleep or dark-awake, never the lock screen).
    An agent's test alarm (`omarkable-display sleep SECS`: the RTC, the battery bench's timed wakes) was the one
    wake that is not the owner's and still drew the lock screen (grid wake, the light at 0): it is a dark wake
    now, like the network's and the charger's. Nothing is drawn (the bridge stays held; no Wake on LAN square,
    the network did not wake it; the user icon while an SSH session is open), the light stays off, no lock is
    drawn, and the test sleep's client is answered at once. An agent's hold or SSH keeps it awake, a new test
    sleep sleeps again with its alarm (answered at that wake), else it sleeps again after the quiet time without
    an alarm. The power key, the folio or `wake` during it is the owner's normal wake: his light and the lock."""

    def alarm_daemon(self):
        dm = self.dark_daemon()
        dm.argv, run = [], dm.run_suspend

        def suspend(a):
            dm.argv.append(list(a[len(D.ROOT_HELPER):]))
            p = run(a)
            if "--wake-after" in a:   # the helper's answer when the RTC alarm ended the sleep
                p = subprocess.CompletedProcess(a, p.returncode, '{"slept_s": 1, "rtc_wake": true}\n', p.stderr)
            return p
        dm.run_suspend = suspend
        return dm

    def ask(self, line):
        import socket
        c = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        c.connect(os.path.join(self.d, "display.sock"))
        c.sendall(line + b"\n")
        c.settimeout(10)
        try:
            return json.loads(c.recv(65536).decode())
        finally:
            c.close()

    def test_the_test_alarm_keeps_the_sleeping_page_and_answers_at_once(self):
        import threading
        D.DARK_WAKE_S = 20
        dm = self.alarm_daemon()
        t = threading.Thread(target=lambda: dm.on_client(self.srv.accept()[0]), daemon=True)
        t.start()
        try:
            reply = self.ask(b"sleep 5")
            at_reply = self.calls()
            self.assertTrue(reply["ok"], reply)
            self.assertEqual(at_reply, ["lock", "grid sleep light=1234", "suspend light=0"], at_reply)
            self.assertEqual(reply["state"]["last_sleep"].get("page"), "sleeping", reply["state"]["last_sleep"])
            self.assertTrue(reply["state"]["last_sleep"].get("rtc_wake"))
            self.assertEqual(self.light(), 0)
            self.assertTrue(dm.dark)
            # the bench's next timed sleep during that wake: asleep again with its alarm, answered at its wake,
            # and the page still says Sleeping
            reply = self.ask(b"sleep 7")
            self.assertTrue(reply["ok"], reply)
            self.assertEqual(self.calls(), ["lock", "grid sleep light=1234", "suspend light=0", "suspend light=0"])
            self.assertEqual(self.light(), 0)
            self.assertTrue(dm.dark)
            # the owner's power key: his wake, his light and the lock
            self.assertTrue(self.ask(b"power-key")["ok"])
        finally:
            dm.dark_owner = True
            t.join(10)
        self.assertFalse(t.is_alive())
        calls = [c for c in self.calls() if not c.startswith("swayidle")]
        self.assertEqual(calls, ["lock", "grid sleep light=1234", "suspend light=0", "suspend light=0",
                                 "grid wake light=1234"], calls)
        self.assertEqual(self.light(), 1234)
        self.assertEqual(dm.argv, [["suspend", "--abortable", "--owner", "--wake-after", "5"],
                                   ["suspend", "--abortable", "--owner", "--wake-after", "7"]], dm.argv)
        # nothing reached the panel between the Sleeping screen and the owner's wake
        self.assertEqual([x.split(" (")[0] for x in dm.sent], ["full", "hold 900", "release"], dm.sent)
        self.assertEqual(dm.last_sleep.get("alarm_wakes"), 2, dm.last_sleep)
        self.assertEqual(dm.last_sleep.get("page"), "lock", dm.last_sleep)   # review: his wake drew the lock

    def test_left_quiet_after_the_test_alarm_it_sleeps_again_without_drawing(self):
        D.DARK_WAKE_S = 0.4
        dm = self.alarm_daemon()
        self.assertIsNone(dm.command("sleep 5"))
        # the second suspend's plain answer is the owner's wake (the power key): his light and the lock
        calls = [c for c in self.calls(wait_for="swayidle") if not c.startswith("swayidle")]
        self.assertEqual(calls, ["lock", "grid sleep light=1234", "suspend light=0", "suspend light=0",
                                 "grid wake light=1234"], calls)
        self.assertEqual(dm.argv, [["suspend", "--abortable", "--owner", "--wake-after", "5"],
                                   ["suspend", "--abortable", "--owner"]], dm.argv)
        self.assertEqual([x.split(" (")[0] for x in dm.sent], ["full", "hold 900", "release"], dm.sent)

    def test_ssh_during_the_test_alarms_wake_shows_the_user_icon_only(self):
        import shutil
        import threading
        D.DARK_WAKE_S = 2.0
        dm = self.alarm_daemon()
        t = threading.Thread(target=dm.command, args=("sleep 5",), daemon=True)
        t.start()
        self.calls(wait_for="suspend")
        self.ssh_login("21")
        self.calls(wait_for="grid sleep ssh")
        shutil.rmtree(os.path.join(D.PROC, "21"))
        t.join(20)
        self.assertFalse(t.is_alive())
        grid = [c.rsplit(" light=", 1)[0] for c in self.calls() if c.startswith("grid")]
        self.assertEqual(grid, ["grid sleep", "grid sleep ssh", "grid sleep", "grid wake"], grid)
        sent = [x.split(" (")[0] for x in dm.sent]
        self.assertEqual(sent, ["full", "hold 900", "release", "clean", "clean", "hold 900", "release"], sent)

    def test_a_test_sleep_that_raises_leaves_no_kept_client(self):
        # review (quick, low): an exception out of the sleep must not leave the client kept for a wake that
        # never comes (a later answer_wake_clients would write to a closed socket)
        import socket
        dm = self.alarm_daemon()

        def boom(*a, **kw):
            raise RuntimeError("boom")
        dm.do_sleep = boom
        a, b = socket.socketpair()
        b.sendall(b"sleep 5\n")
        with self.assertRaises(RuntimeError):
            dm.on_client(a)
        b.close()
        self.assertIsNone(getattr(dm, "kept", None))
        self.assertEqual(getattr(dm, "wake_clients", []), [])
        self.assertIsNone(getattr(dm, "client", None))

    def test_only_the_owners_wake_or_a_failed_sleep_draws_the_lock(self):
        # The wake reasons of do_sleep: the network, the charger and the test alarm keep the page; the owner's
        # wake (anything else) draws the lock. An alarm answer without a test alarm asked is not the agent's.
        self.assertTrue(D.rtc_wake('{"rtc_wake": true}'))
        self.assertEqual(D.dark_icons(0, net=False), ())
        self.assertEqual(D.dark_icons(2, net=False), ("ssh",))
        self.assertEqual(D.dark_icons(0), ("wol",))


class DaemonRestartDuringASleep(DarkWake):
    """A display daemon restarted during a sleep or a dark wake (a deploy over SSH during a Wake on LAN wake,
    2026-12-30): the old one stopped with the Sleeping page up over an awake tablet, and the new one knew
    nothing of it, so `omarkable-display wake` left the page saying Sleeping (only `omarkable-grid wake`
    cleared it) and nothing put the tablet back to sleep. The daemon marks a sleep in progress
    (SLEEP_MARK in the runtime folder, "sleep" or "dark"); a new daemon that finds the mark at its start
    continues it as a dark wake: the Sleeping page with its corner icons, the light off, asleep again after
    the quiet time, and `wake` or the power key end it with the normal wake. A daemon stopped mid-sleep
    keeps the light off (the user's level is kept for the next wake)."""

    def mark(self):
        return os.path.join(self.d, D.SLEEP_MARK)

    def test_a_new_daemon_continues_an_interrupted_sleep_as_a_dark_wake(self):
        with open(self.mark(), "w") as f:
            f.write("dark\n")
        self.light(0)
        D.light_user_save(1234)
        dm = self.dark_daemon()
        dm.reconcile_sleep()
        calls = [c for c in self.calls() if not c.startswith("swayidle") and c != "lock"]
        self.assertEqual(calls, ["grid sleep wol light=0", "grid sleep light=0", "suspend light=0",
                                 "grid wake light=1234"], calls)
        self.assertFalse(os.path.exists(self.mark()))
        self.assertFalse(dm.sleeping)

    def test_wake_ends_the_continued_dark_wake_with_the_normal_wake(self):
        import threading
        with open(self.mark(), "w") as f:
            f.write("sleep\n")
        self.light(0)
        D.light_user_save(1234)
        D.DARK_WAKE_S = 20
        dm = self.dark_daemon()
        orig = dm.dark_wait

        def dark_wait():
            threading.Timer(0.3, lambda: dm.command("wake")).start()
            return orig()
        dm.dark_wait = dark_wait
        dm.reconcile_sleep()
        calls = [c for c in self.calls() if not c.startswith("swayidle") and c != "lock"]
        self.assertEqual(calls, ["grid sleep wol light=0", "grid wake light=1234"], calls)
        self.assertEqual(self.light(), 1234)
        self.assertFalse(os.path.exists(self.mark()))

    def test_no_mark_no_change(self):
        dm = self.dark_daemon()
        dm.reconcile_sleep()
        self.assertEqual(self.calls(), [])

    def test_a_daemon_stopped_during_its_suspend_stops_the_helper(self):
        """smoke13: after a helpers restart (pkill's TERM, run()'s sys.exit) the old daemon's `suspend
        --abortable` helper went on waiting as an orphan of init beside the new daemon's own dark wake, free to
        suspend the tablet whenever its wait ended. A daemon that leaves run_suspend while the helper still runs
        writes it "abort" (its own stop before the suspend, exit 5) and waits a little for it."""
        import signal
        import sys
        import time
        log = os.path.join(self.d, "helper.log")
        helper = os.path.join(self.d, "suspend-helper")
        with open(helper, "w") as f:   # as omarkable-settings-root's abort_wait: the pipe's end alone is no abort
            f.write("#!/bin/sh\necho $$ > '%s.pid'\nwhile read -r l; do [ \"$l\" = abort ] && { echo aborted >> '%s';"
                    " exit 5; }; done\necho eof >> '%s'\nsleep 30\n" % (log, log, log))
        os.chmod(helper, 0o755)
        dm = self.dark_daemon()
        old = signal.signal(signal.SIGALRM, lambda *_: sys.exit(0))   # run()'s TERM handler
        pid = None
        try:
            signal.setitimer(signal.ITIMER_REAL, 0.6)
            with self.assertRaises(SystemExit):
                dm.run_suspend([helper])
            signal.setitimer(signal.ITIMER_REAL, 0)
            with open(log + ".pid") as f:
                pid = int(f.read())
            end = time.monotonic() + 2
            while time.monotonic() < end and not os.path.exists(log):
                time.sleep(0.05)
            alive = True
            try:
                alive = os.waitpid(pid, os.WNOHANG) == (0, 0)
            except ChildProcessError:
                alive = False                        # already reaped (by the daemon's wait)
        finally:
            signal.setitimer(signal.ITIMER_REAL, 0)
            signal.signal(signal.SIGALRM, old)
            if pid:
                try:
                    os.kill(pid, signal.SIGKILL)
                except OSError:
                    pass
        told = open(log).read() if os.path.exists(log) else "(nothing: it still waited on its pipe)"
        self.assertEqual(told, "aborted\n")
        self.assertFalse(alive, "the helper still ran after its daemon stopped")
        self.assertIsNone(dm.suspend_proc)
        with open(D.LOG) as f:
            self.assertIn("stop: the suspend helper (pid %d) was told to stop before its suspend" % pid, f.read())

    def test_a_helper_that_ended_before_its_abort_is_not_logged_as_told(self):
        """A helper that ends between the daemon's poll and its "abort" makes the write fail (a broken pipe).
        The log said "was told to stop" anyway (Cerebras deep review of rel13fix, L1); now it names the failure."""
        from unittest import mock

        class Pipe:
            def write(self, s):
                raise BrokenPipeError(32, "Broken pipe")

            def flush(self):
                pass

        class Proc:
            pid = 4242
            stdin = Pipe()

            def communicate(self, timeout=None):
                return "", ""
        dm = self.dark_daemon()
        with mock.patch.object(D, "log") as log:
            dm.stop_suspend(Proc())
        lines = [c.args[0] for c in log.call_args_list]
        self.assertEqual([x for x in lines if "was told to stop" in x], [], lines)
        self.assertEqual(len([x for x in lines if "(pid 4242) could not be told to stop" in x]), 1, lines)

    def test_the_start_reconciles(self):
        body = open(SRC, encoding="utf-8").read().split("    def run(self):", 1)[1].split("\n    def ", 1)[0]
        self.assertIn("self.reconcile_sleep", body)


    def test_a_sleep_is_marked_while_it_lasts(self):
        self.net_wakes(1)
        dm = self.dark_daemon()
        seen = []
        orig = dm.dark_wait

        def dark_wait():
            with open(self.mark()) as f:
                seen.append(f.read().strip())
            return orig()
        dm.dark_wait = dark_wait
        self.assertIsNone(dm.command("power-key"))
        self.assertEqual(seen, ["dark"])
        self.assertFalse(os.path.exists(self.mark()))

    def test_a_daemon_stopped_during_a_dark_wake_keeps_the_light_off_and_the_mark(self):
        self.net_wakes(1)
        dm = self.dark_daemon()

        def stopped():
            raise SystemExit(0)
        dm.dark_wait = stopped
        with self.assertRaises(SystemExit):
            dm.command("power-key")
        self.assertEqual(self.light(), 0)
        self.assertTrue(os.path.exists(self.mark()))
        self.assertEqual(D.light_user(), 1234)


class DaemonStartPutsTheUsbGadgetBack(unittest.TestCase):
    """csfix: a suspend helper killed while the USB gadget was off the bus (SIGKILL after the stop timeout)
    left it off until the next sleep, and a cable replug does not bring it back (after soft_connect the UDC
    has no driver). The daemon's start asks the root helper to put back what a dead helper left
    (`usb-leftover`; a helper that still runs keeps its own)."""

    def test_the_start_asks_the_root_helper(self):
        body = open(SRC, encoding="utf-8").read().split("    def run(self):", 1)[1].split("\n    def ", 1)[0]
        self.assertIn("self.usb_sleep_leftover()", body)

    def test_the_root_helpers_usb_leftover(self):
        from unittest import mock
        done = subprocess.CompletedProcess([], 0, '{"usb_leftover": "back"}\n', "")
        with mock.patch.object(D.subprocess, "run", return_value=done) as run, mock.patch.object(D, "log") as log:
            D.Daemon.usb_sleep_leftover(None)
        self.assertEqual(run.call_args[0][0], D.ROOT_HELPER + ["usb-leftover"])
        self.assertIn("back", log.call_args[0][0])

    def test_a_failing_helper_costs_nothing(self):
        from unittest import mock
        with mock.patch.object(D.subprocess, "run", side_effect=OSError("no sudo")), mock.patch.object(D, "log"):
            D.Daemon.usb_sleep_leftover(None)


class PenSmartAsleep(unittest.TestCase):
    """The Marker's charger while the tablet sleeps (pensmart lane, then penstock: the same rule as awake,
    MarkerStockRule): at the sleep the charger (CTN730, rfkill `nfc`) stays on only for a charge (a docked
    Marker below Settings' "Charge the Marker when it is below", the tablet above "Only if the tablet is
    above", or wall power), which stops at 80 % (95 % on wall power) or after 30 min. The chip wakes nothing
    asleep, so while it charges the RTC wakes the tablet for the rule's check; the pen holder's Hall switch
    wakes it on a dock or an undock. Those wakes are dark and the helper suspends again in the same `suspend`;
    the owner's wakes end the sleep as before. The wake puts nothing of the charger back."""

    def setUp(self):
        import shutil
        self.d = tempfile.mkdtemp(prefix="omk-pensmart-")
        self.addCleanup(shutil.rmtree, self.d, True)
        self.sys = os.path.join(self.d, "sys")
        loader = importlib.machinery.SourceFileLoader("omksettingsroot_pensmart", SETTINGS_ROOT)
        self.s = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
        loader.exec_module(self.s)
        self.s.SYSFS = self.sys
        self.s.CONF = os.path.join(self.d, "session.conf")
        self.s.MARKER_RUN = os.path.join(self.d, "run")
        for i, (name, typ, soft) in enumerate((("hci0", "bluetooth", "1"), ("phy0", "wlan", "0"),
                                               ("ctn730", "nfc", "0"))):
            self.mk(os.path.join("class", "rfkill", "rfkill%d" % i), name=name, type=typ, soft=soft)
        self.mk(os.path.join("class", "power_supply", "max1726x_battery"), type="Battery", capacity="80")
        self.mk(os.path.join("class", "power_supply", "max77963-charger"), type="USB", online="0")
        self.pen(True, 40, "Charging")
        self.hall = {"lid": 0, "pen": 1}
        self.s.hall_switches = lambda *a, **k: dict(self.hall)

    def mk(self, rel, **vals):
        p = os.path.join(self.sys, rel)
        os.makedirs(p, exist_ok=True)
        for k, v in vals.items():
            with open(os.path.join(p, k), "w") as f:
                f.write(v + "\n")

    def pen(self, present, pct, status, level="Normal"):
        # ctn730_rm's supply: capacity 0 and capacity_level Unknown until the Marker sent its level
        self.mk(os.path.join("class", "power_supply", "nfc-marker-battery"), type="Wireless", online="1",
                present="1" if present else "0", capacity=str(pct if present else 0), status=status,
                capacity_level=level if present else "Unknown")

    def tablet(self, pct):
        self.mk(os.path.join("class", "power_supply", "max1726x_battery"), capacity=str(pct))

    def conf(self, below=None, above=None):
        with open(self.s.CONF, "w") as f:
            f.write("".join("%s=%s\n" % kv for kv in (("OMK_PEN_ASLEEP_BELOW", below), ("OMK_PEN_ASLEEP_TABLET", above))
                            if kv[1] is not None))

    def nfc(self):
        with open(os.path.join(self.sys, "class", "rfkill", "rfkill2", "soft")) as f:
            return f.read().strip()

    # -- at the sleep --
    def test_at_the_sleep_a_low_marker_keeps_charging(self):
        changes = self.s.pen_charger_guard(self.sys, conf={})
        self.assertEqual((changes, self.nfc()), ([], "0"))
        self.assertTrue(self.s._PEN["on"])

    def test_at_the_sleep_the_charger_goes_off_otherwise(self):
        for setup in (lambda: self.pen(True, 60, "Charging"), lambda: self.tablet(20),
                      lambda: self.conf(below="off"), lambda: setattr(self, "hall", {"lid": 0, "pen": 0})):
            self.setUp()
            setup()
            changes = self.s.pen_charger_guard(self.sys)
            self.assertEqual(self.nfc(), "1")
            self.s.wake_restore(changes)
            self.assertEqual(self.nfc(), "1")          # the rule's state is the awake state too: nothing put back
        self.setUp()
        self.conf(below="off")
        self.mk(os.path.join("class", "power_supply", "max77963-charger"), online="1")   # on a charger
        self.assertEqual(self.s.pen_charger_guard(self.sys), [])
        self.assertEqual(self.nfc(), "0")

    # -- what a wake means --
    def test_what_a_wake_means_for_the_marker(self):
        W = self.s.pen_wake
        base = {"30370000.snvs:snvs-powerkey": 3, "gpio-hall-sensors": 2, "RM_HWMON_WS_CHARGER_CONNECTED": 0,
                "RM_HWMON_WS_LOW_POWER_DETECTED": 0, "RM_HWMON_WS_FOLIO_OPENED": 0}

        def rose(*names):
            a = dict(base)
            for n in names:
                a[n] += 1
            return a
        docked, out = {"lid": 0, "pen": 1}, {"lid": 0, "pen": 0}
        self.assertEqual(W(base, rose("gpio-hall-sensors"), out, docked, False), "dock")
        self.assertEqual(W(base, rose("gpio-hall-sensors"), docked, out, False), "undock")
        self.assertEqual(W(base, rose(), docked, out, False), "undock")          # the count missed, the switch did not
        # the folio (its switch changed too), the power key, a charger, the low power alarm: not the Marker's
        self.assertIsNone(W(base, rose("gpio-hall-sensors"), out, {"lid": 1, "pen": 1}, False))
        self.assertIsNone(W(base, rose("gpio-hall-sensors"), docked, docked, True))
        for n in ("30370000.snvs:snvs-powerkey", "RM_HWMON_WS_CHARGER_CONNECTED", "RM_HWMON_WS_LOW_POWER_DETECTED",
                  "RM_HWMON_WS_FOLIO_OPENED"):
            self.assertIsNone(W(base, rose(n), out, docked, True), n)
        self.assertEqual(W(base, rose(), docked, docked, True), "check")         # the check's own alarm
        self.assertIsNone(W(base, rose(), docked, docked, False))                 # anything else (the network)
        self.assertIsNone(W(base, rose(), None, None, False))
        # docked and undocked again within the sleep: the switch reads as before, the pen holder's interrupt
        # woke it (the reMarkable OS's own test: pm_wakeup_irq "Pen holder Sensor (NFC)"): re-decided, dark
        irq = " 57:          1  gpio-mxc   4 edge      pen holder sensor (nfc)\n"
        self.assertEqual(W(base, rose("gpio-hall-sensors"), docked, docked, False, irq), "dock")
        self.assertIsNone(W(base, rose("gpio-hall-sensors"), out, {"lid": 1, "pen": 0}, False, irq))
        self.assertIsNone(W(base, rose("gpio-hall-sensors"), docked, docked, False,
                            " 56:  1  gpio-mxc   1 edge      folio sensor\n"))

    # -- the sleep: dark wakes and suspending again --
    def run_sleep(self, steps, conf=None, irq=""):
        """cmd_suspend with the tablet's files in a fixture; STEPS: one function per suspend that plays what
        happens while asleep (and returns the seconds slept). Returns (answer, rfkill writes, rtc writes, suspends)."""
        import contextlib
        import io
        from unittest import mock
        s = self.s
        names = ["30370000.snvs:snvs-powerkey", "gpio-hall-sensors", "RM_HWMON_WS_CHARGER_CONNECTED",
                 "RM_HWMON_WS_LOW_POWER_DETECTED", "RM_HWMON_WS_FOLIO_OPENED"]
        for i, n in enumerate(names):
            self.mk(os.path.join("class", "wakeup", "wakeup%d" % i), name=n, event_count="1")
        # the RTC, a wake source the guard turns off unless a check is due
        rtc = os.path.join(self.sys, "devices", "snvs-rtc-lp")
        self.mk(os.path.join("devices", "snvs-rtc-lp", "power"), wakeup="enabled")
        os.makedirs(os.path.join(self.sys, "drivers", "snvs_rtc"))
        os.symlink(os.path.join(self.sys, "drivers", "snvs_rtc"), os.path.join(rtc, "driver"))
        self.mk(os.path.join("class", "wakeup", "wakeup9"), name="snvs-rtc-lp", event_count="0")
        os.symlink(rtc, os.path.join(self.sys, "class", "wakeup", "wakeup9", "device"))
        clk = [1.8e9]
        log, suspends = [], []
        real_read, real_write = s.read, s.write

        def bump(name):
            i = names.index(name)
            f = os.path.join(self.sys, "class", "wakeup", "wakeup%d" % i, "event_count")
            with open(f) as fh:
                n = int(fh.read()) + 1
            with open(f, "w") as fh:
                fh.write("%d\n" % n)

        def fake_read(path, default=""):
            if path.startswith("/sys/power/"):
                return {"/sys/power/state": "freeze mem", "/sys/power/wake_lock": "omarkable-panel"}.get(path, default)
            return real_read(path, default)

        def fake_write(path, value):
            if path.startswith("/sys/class/rtc/"):
                log.append(("alarm", value))
                return True
            if path.endswith("/soft") or path.endswith("/power/wakeup") and "snvs-rtc" in path:
                log.append((os.path.basename(os.path.dirname(path)) if path.endswith("/soft") else "rtc", value))
            return real_write(path, value)

        def fake_suspend(path, value):
            suspends.append(log[-1] if log else None)
            clk[0] += steps.pop(0)(bump)
            return True

        def fake_sleep(sec):
            clk[0] += sec
            if self.on_sleep:
                self.on_sleep()
        if conf:
            self.conf(**conf)
        s.read, s.write, s.write_once = fake_read, fake_write, fake_suspend
        s.marker_now = lambda: clk[0]
        s.epd_pmic_wait = lambda *a, **k: 0.0
        s.wakeup_irq = lambda: irq
        out = io.StringIO()
        with mock.patch.dict(os.environ, {"OMK_SUSPEND_ANY": "1"}), mock.patch.object(s.subprocess, "run"), \
                mock.patch.object(s.time, "sleep", fake_sleep), mock.patch.object(s.time, "time", lambda: clk[0]), \
                mock.patch.object(s.time, "monotonic", lambda: clk[0]), contextlib.redirect_stdout(out):
            s.cmd_suspend([])
        self.assertEqual(steps, [], "suspends left unplayed")
        return json.loads(out.getvalue().strip().splitlines()[-1]), log, suspends

    on_sleep = None

    def test_a_charge_asleep_ends_on_a_dark_check_when_the_marker_is_full(self):
        S = self.s

        def full_after_a_while(bump):
            self.pen(True, 100, "Full")     # the chip charged it to full while the tablet slept
            return S.PEN_CHECK_S             # the check's RTC alarm
        res, log, suspends = self.run_sleep([full_after_a_while, lambda bump: bump("30370000.snvs:snvs-powerkey") or 600])
        self.assertEqual(len(suspends), 2)                                   # asleep again after the check
        self.assertEqual([w["kind"] for w in res["pen_wakes"]], ["check"])
        self.assertFalse(res["pen_wakes"][0]["on"])
        self.assertIn("full", res["pen_wakes"][0]["why"])
        self.assertTrue(res["pen"]["on"])                                    # on at the sleep (40 % < 50 %)
        # the first sleep: the RTC a wake source and its alarm at PEN_CHECK_S; the second: neither
        first = log[:log.index(("alarm", "+%d" % S.PEN_CHECK_S)) + 1]
        self.assertIn(("rtc", "enabled"), first)
        later = log[len(first):]
        self.assertIn(("rfkill2", "1"), later)                               # the charger off after the check
        self.assertIn(("rtc", "disabled"), later)
        self.assertIn(("alarm", "0"), later)
        self.assertNotIn(("alarm", "+%d" % S.PEN_CHECK_S), later)
        self.assertEqual(self.nfc(), "1")                                    # off after the wake too: the rule's

    def test_a_dock_reads_the_marker_and_an_undock_turns_it_off(self):
        self.hall = {"lid": 0, "pen": 0}
        self.pen(False, 0, "Unknown")

        def appears_when_powered():
            if self.nfc() == "0":
                self.pen(True, 30, "Charging")

        def dock(bump):
            self.hall["pen"] = 1
            bump("gpio-hall-sensors")
            self.on_sleep = appears_when_powered
            return 3000

        def undock(bump):
            self.hall["pen"] = 0
            self.pen(False, 0, "Unknown")
            self.on_sleep = None
            bump("gpio-hall-sensors")
            return 900
        res, log, suspends = self.run_sleep([dock, undock, lambda bump: bump("30370000.snvs:snvs-powerkey") or 60])
        self.assertEqual(len(suspends), 3)
        self.assertFalse(res["pen"]["on"])                                   # no Marker at the sleep: off
        self.assertEqual([(w["kind"], w["on"], w["pen"]) for w in res["pen_wakes"]],
                         [("dock", True, 30), ("undock", False, None)])
        self.assertEqual(self.nfc(), "1")

    def test_a_dock_with_nothing_to_decide_never_powers_the_charger(self):
        self.hall = {"lid": 0, "pen": 0}
        self.pen(False, 0, "Unknown")

        def dock(bump):
            self.hall["pen"] = 1
            bump("gpio-hall-sensors")
            return 100
        res, log, suspends = self.run_sleep([dock, lambda bump: bump("30370000.snvs:snvs-powerkey") or 60],
                                            conf={"below": "off"})
        self.assertEqual(len(suspends), 2)
        self.assertEqual([(w["kind"], w["on"]) for w in res["pen_wakes"]], [("dock", False)])
        self.assertEqual([v for k, v in log if k == "rfkill2"], ["1"])        # off at the sleep, never powered

    def test_a_dock_the_charger_cannot_see_turns_it_off_again(self):
        # the holder's switch says docked, the CTN730 finds no Marker (a magnet): off again, as marker-manager's
        # NFC enable timeout does, never on all night
        self.hall = {"lid": 0, "pen": 0}
        self.pen(False, 0, "Unknown")

        def magnet(bump):
            self.hall["pen"] = 1
            bump("gpio-hall-sensors")
            return 100
        res, log, suspends = self.run_sleep([magnet, lambda bump: bump("30370000.snvs:snvs-powerkey") or 60])
        self.assertEqual([(w["kind"], w["on"]) for w in res["pen_wakes"]], [("dock", False)])
        self.assertEqual([v for k, v in log if k == "rfkill2"], ["1", "0", "1"])   # off, powered to look, off

    def test_another_wake_at_the_checks_time_is_not_the_check(self):
        # the Wi-Fi's interrupt (an agent's magic packet) woke it just as the check was due: not the check's
        # RTC, so the sleep ends and the daemon sees the network wake (review, 2026-12-30)
        S = self.s
        res, log, suspends = self.run_sleep([lambda bump: S.PEN_CHECK_S], irq=" 200:  1  gic  v3 level  mmc1\n")
        self.assertEqual((len(suspends), res["pen_wakes"]), (1, []))
        self.setUp()
        S = self.s
        res, log, suspends = self.run_sleep([lambda bump: S.PEN_CHECK_S - 60,
                                             lambda bump: bump("30370000.snvs:snvs-powerkey") or 1],
                                            irq=" 21:  1  gpc  19 level  rtc alarm\n")
        self.assertEqual([w["kind"] for w in res["pen_wakes"]], ["check"])   # its RTC, even a minute early
        # the kernel names no wake IRQ (None from a refactored reader, or ""): the clock decides
        for unknown in (None, ""):
            self.setUp()
            S = self.s
            res, log, suspends = self.run_sleep([lambda bump: S.PEN_CHECK_S,
                                                 lambda bump: bump("30370000.snvs:snvs-powerkey") or 1], irq=unknown)
            self.assertEqual([w["kind"] for w in res["pen_wakes"]], ["check"], repr(unknown))

    def test_the_tablet_falling_to_its_setting_ends_the_charge(self):
        S = self.s

        def drained(bump):
            self.tablet(25)
            self.pen(True, 60, "Charging")
            return S.PEN_CHECK_S
        res, log, suspends = self.run_sleep([drained, lambda bump: bump("RM_HWMON_WS_FOLIO_OPENED") or 60])
        self.assertEqual([(w["kind"], w["on"]) for w in res["pen_wakes"]], [("check", False)])

    # -- the stock rule asleep too (penstock lane) --
    def test_a_charge_asleep_stops_at_80_percent_as_stock(self):
        S = self.s

        def at_80(bump):
            self.pen(True, 80, "Charging")
            return S.PEN_CHECK_S
        res, log, suspends = self.run_sleep([at_80, lambda bump: bump("30370000.snvs:snvs-powerkey") or 60])
        self.assertEqual([(w["kind"], w["on"]) for w in res["pen_wakes"]], [("check", False)])
        self.assertIn("Charged enough", res["pen_wakes"][0]["why"])

    def test_a_charge_asleep_stops_after_30_minutes(self):
        S = self.s
        res, log, suspends = self.run_sleep([lambda bump: S.PEN_CHECK_S] * 6 +
                                            [lambda bump: bump("30370000.snvs:snvs-powerkey") or 60])
        self.assertEqual([w["on"] for w in res["pen_wakes"]], [True] * 5 + [False])
        self.assertIn("maximum charging time of 30 min", res["pen_wakes"][-1]["why"])

    def test_on_wall_power_asleep_it_charges_to_95_only(self):
        self.mk(os.path.join("class", "power_supply", "max77963-charger"), online="1")
        self.pen(True, 96, "Charging")
        self.s.pen_charger_guard(self.sys, conf={"OMK_PEN_ASLEEP_BELOW": "off"})
        self.assertEqual((self.nfc(), self.s._PEN["on"]), ("1", False))
        self.setUp()
        self.mk(os.path.join("class", "power_supply", "max77963-charger"), online="1")
        self.pen(True, 90, "Charging")
        self.s.pen_charger_guard(self.sys, conf={"OMK_PEN_ASLEEP_BELOW": "off"})
        self.assertEqual((self.nfc(), self.s._PEN["on"]), ("0", True))

    def test_the_sleep_continues_the_awake_charge_and_its_30_minutes(self):
        # the daemon started a charge 1700 s ago (CLOCK_BOOTTIME, which counts the sleep): the sleep's first
        # check is at the cap, 100 s on, and ends it
        S = self.s
        os.makedirs(S.MARKER_RUN)
        with open(os.path.join(S.MARKER_RUN, "marker.json"), "w") as f:
            json.dump({"docked": True, "wall": False, "charging": True, "since": 1.8e9 - 1700, "target": 80,
                       "next": 1.8e9 + 100}, f)
        res, log, suspends = self.run_sleep([lambda bump: 100, lambda bump: bump("30370000.snvs:snvs-powerkey") or 60])
        self.assertIn(("alarm", "+100"), log)
        self.assertEqual([(w["kind"], w["on"]) for w in res["pen_wakes"]], [("check", False)])
        self.assertIn("maximum charging time", res["pen_wakes"][0]["why"])

    def test_the_sleep_holds_the_rule_for_its_whole_length(self):
        S = self.s
        held = []

        def asleep(bump):
            lk = S.marker_lock(0)          # the awake daemon's try, thawed for a dark wake
            held.append(lk is None)
            S.marker_unlock(lk)
            return S.PEN_CHECK_S
        res, log, suspends = self.run_sleep([asleep, lambda bump: (held.append(S.marker_lock(0) is None),
                                                                   bump("30370000.snvs:snvs-powerkey"))[1] or 60])
        self.assertEqual(held, [True, True])
        self.assertTrue(res["pen_lock"])
        lk = S.marker_lock(0)
        self.assertIsNotNone(lk)          # free again after the sleep
        S.marker_unlock(lk)

    def test_the_owners_wakes_end_the_sleep_as_before(self):
        for name, hall in (("30370000.snvs:snvs-powerkey", {"lid": 0, "pen": 0}),   # the key, even with an undock
                           ("gpio-hall-sensors", {"lid": 1, "pen": 1}),             # the folio
                           ("RM_HWMON_WS_CHARGER_CONNECTED", {"lid": 0, "pen": 1})):
            self.setUp()

            def wake(bump, name=name, hall=hall):
                self.hall = dict(hall)
                bump(name)
                return 500
            res, log, suspends = self.run_sleep([wake])
            self.assertEqual((len(suspends), res["pen_wakes"]), (1, []), name)


class MarkerStockRule(unittest.TestCase):
    """The Marker's charger awake and asleep: ONE rule, reMarkable's marker-manager (penstock lane, 2026-12-30;
    the stock root runs `marker-manager 60 80 300 0 1800 0 3`). The NFC chip (CTN730, rfkill nfc) is on only
    to look for a docked Marker and to charge it: a dock looks; a Marker below the setting (60 % by default)
    charges to 80 %, to 95 % on wall power whatever the settings, 30 min at most, checked every 300 s; an
    undock, the tablet at its setting, wall power leaving above 80 % stop it; nothing starts a charge but a
    dock or wall power. omarkable-marker.service (`omarkable-settings-root marker`) applies it awake from
    the Hall switch's events and the power supplies' uevents; the sleep applies the same marker_update."""

    def setUp(self):
        import shutil
        from unittest import mock
        self.d = tempfile.mkdtemp(prefix="omk-penstock-")
        self.addCleanup(shutil.rmtree, self.d, True)
        self.sys = os.path.join(self.d, "sys")
        loader = importlib.machinery.SourceFileLoader("omksettingsroot_penstock", SETTINGS_ROOT)
        self.s = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
        loader.exec_module(self.s)
        self.s.SYSFS = self.sys
        self.s.CONF = os.path.join(self.d, "session.conf")
        self.s.MARKER_RUN = os.path.join(self.d, "run")
        self.mk(os.path.join("class", "rfkill", "rfkill0"), name="phy0", type="wlan", soft="0")
        self.mk(os.path.join("class", "rfkill", "rfkill1"), name="ctn730", type="nfc", soft="0")
        self.mk(os.path.join("class", "power_supply", "max1726x_battery"), type="Battery", capacity="80")
        self.mk(os.path.join("class", "power_supply", "max77963-charger"), type="USB", online="0")
        self.hall = {"lid": 0, "pen": 0}
        self.marker = 40            # the Marker's charge, as the chip reports it while it is on and sees it
        self.visible = True         # False: a magnet in the holder, no Marker for the chip to find
        self.chip()
        self.s.hall_switches = lambda *a, **k: dict(self.hall)
        self.clk = [1000.0]
        self.s.marker_now = lambda: self.clk[0]
        real = self.s.pen_reading
        self.s.pen_reading = lambda sysfs: (self.chip(), real(sysfs))[1]
        p = mock.patch.object(self.s.time, "sleep", lambda sec: None)
        p.start()
        self.addCleanup(p.stop)

    def mk(self, rel, **vals):
        p = os.path.join(self.sys, rel)
        os.makedirs(p, exist_ok=True)
        for k, v in vals.items():
            with open(os.path.join(p, k), "w") as f:
                f.write(v + "\n")

    def nfc(self):
        with open(os.path.join(self.sys, "class", "rfkill", "rfkill1", "soft")) as f:
            return f.read().strip()

    def chip(self):
        """ctn730_rm's supply: the Marker only while the chip is on and the Marker in its holder."""
        seen = self.nfc() == "0" and self.hall["pen"] and self.visible
        self.mk(os.path.join("class", "power_supply", "nfc-marker-battery"), type="Wireless", online="1",
                present="1" if seen else "0", capacity=str(self.marker if seen else 0),
                status=("Full" if self.marker >= 100 else "Charging") if seen else "Unknown",
                capacity_level="Normal" if seen else "Unknown")

    def state(self):
        with open(os.path.join(self.d, "run", "marker.json")) as f:
            return json.load(f)

    # -- the rule itself --
    def test_the_decision_table(self):
        R, now = self.s.marker_rule, 5000.0

        def r(**k):
            base = {"docked": True, "wall": False, "tablet": 80, "present": True, "pct": None, "full": False}
            base.update(k)
            return base
        # a dock looks (the chip powered), unless Off or the tablet at its setting on battery
        self.assertEqual(R({}, "dock", r(), now, 60, 25)[0], "look")
        self.assertEqual(R({}, "dock", r(), now, None, 25)[0], "off")
        self.assertEqual(R({}, "dock", r(tablet=25), now, 60, 25)[0], "off")      # AT 25 is not above 25
        self.assertEqual(R({}, "dock", r(tablet=None), now, 60, 25)[0], "off")
        self.assertEqual(R({}, "dock", r(wall=True, tablet=5), now, None, 90)[0], "look")   # wall power: always
        # what the look found
        a, st, why = R({"docked": True}, "seen", r(pct=59), now, 60, 25)
        self.assertEqual((a, st["charging"], st["target"], st["since"], st["next"]), ("on", True, 80, now, now + 300))
        self.assertIn("Starting charging", why)
        a, st, why = R({"docked": True}, "seen", r(pct=60), now, 60, 25)
        self.assertEqual((a, st["charging"]), ("off", False))
        self.assertIn("Docked, but not expecting to charge", why)
        self.assertEqual(R({}, "seen", r(present=False), now, 60, 25)[0], "off")    # a magnet: NFC off again
        self.assertEqual(R({}, "seen", r(pct=None), now, 60, 25)[0], "on")          # its level unknown
        self.assertEqual(R({}, "seen", r(pct=30, full=True), now, 60, 25)[0], "off")
        a, st, why = R({}, "seen", r(pct=90, wall=True), now, 60, 25)
        self.assertEqual((a, st["target"]), ("on", 95))
        self.assertEqual(R({}, "seen", r(pct=95, wall=True), now, 60, 25)[0], "off")
        # the check while it charges: 80 %, 30 min, the tablet, the Marker gone
        ch = {"docked": True, "wall": False, "charging": True, "since": now, "target": 80, "next": now + 300}
        a, st, why = R(ch, "check", r(pct=79), now + 300, 60, 25)
        self.assertEqual((a, st["since"], st["next"]), ("on", now, now + 600))
        a, st, why = R(ch, "check", r(pct=80), now + 300, 60, 25)
        self.assertEqual(a, "off")
        self.assertIn("Charged enough", why)
        a, st, why = R(ch, "check", r(pct=50), now + 1800, 60, 25)
        self.assertEqual(a, "off")
        self.assertIn("maximum charging time of 30 min", why)
        a, st, why = R(ch, "check", r(pct=50), now + 1700, 60, 25)
        self.assertEqual((a, st["next"]), ("on", now + 1800))                      # the last check at the cap
        self.assertEqual(R(ch, "check", r(pct=50, tablet=25), now + 300, 60, 25)[0], "off")
        self.assertEqual(R(ch, "check", r(pct=50, present=False), now + 300, 60, 25)[0], "off")
        a, st, why = R(ch, "undock", r(docked=False, present=False), now + 10, 60, 25)
        self.assertEqual((a, why, st["docked"]), ("off", "Stopping charging, due to undocking", False))
        # nothing but a dock or wall power starts a charge (stock's longTimeout 0)
        self.assertEqual(R({"docked": True}, "check", r(pct=10, present=False), now, 60, 25)[0], "off")
        # wall power in: look; out: on to 80 % at most, Off stops it; on wall power the tablet's setting does not
        self.assertEqual(R({"docked": True, "wall": False}, "usb-in", r(wall=True), now, 60, 25)[0], "look")
        self.assertEqual(R({"docked": False}, "usb-in", r(wall=True, docked=None), now, 60, 25)[0], "off")
        c95 = dict(ch, target=95, wall=True)
        self.assertIn("Charged enough", R(c95, "usb-out", r(pct=85), now + 60, 60, 25)[2])
        a, st, why = R(c95, "usb-out", r(pct=70), now + 60, 60, 25)
        self.assertEqual((a, st["target"]), ("on", 80))
        self.assertEqual(R(c95, "usb-out", r(pct=70), now + 60, None, 25)[0], "off")
        self.assertEqual(R(c95, "check", r(pct=94, wall=True, tablet=5), now + 60, 60, 90)[0], "on")

    def test_the_settings_defaults_and_an_older_builds_value(self):
        P = self.s.pen_settings
        self.assertEqual(P({}), (60, 25))                                          # the reMarkable OS's 60 %
        self.assertEqual(P({"OMK_PEN_ASLEEP_BELOW": "100"}), (75, 25))             # the asleep-only build's 100 %
        self.assertEqual(P({"OMK_PEN_ASLEEP_BELOW": "off", "OMK_PEN_ASLEEP_TABLET": "90"}), (None, 90))
        self.assertEqual(P({"OMK_PEN_ASLEEP_BELOW": "33", "OMK_PEN_ASLEEP_TABLET": "x"}), (60, 25))
        ok = self.s.allowed()
        self.assertEqual(ok["OMK_PEN_ASLEEP_BELOW"], ["off", "25", "50", "60", "75"])
        self.assertEqual(ok["OMK_PEN_ASLEEP_TABLET"], ["10", "25", "50", "75", "90"])

    # -- awake: the daemon with a fake evdev node and a fake uevent socket --
    def daemon(self, rounds=3):
        import io
        if not hasattr(self, "hall_r"):
            self.hall_r, self.hall_w = os.pipe()
            self.uev_r, self.uev_w = os.pipe()
            for fd in (self.hall_r, self.hall_w, self.uev_r, self.uev_w):
                self.addCleanup(os.close, fd)
            os.set_blocking(self.hall_r, False)
            os.set_blocking(self.uev_r, False)
        out = io.StringIO()
        self.s.marker_daemon(self.sys, self.hall_r, self.uev_r, rounds=rounds, out=out)
        return out.getvalue()

    def hall_event(self, code, value):
        import struct
        if code == 0x0f:
            self.hall["pen"] = value
        else:
            self.hall["lid"] = value
        os.write(self.hall_w, struct.pack("llHHi", 0, 0, 5, code, value) + struct.pack("llHHi", 0, 0, 0, 0, 0))

    def uevent(self, name, subsystem="power_supply"):
        os.write(self.uev_w, ("change@/devices/x/%s\0ACTION=change\0SUBSYSTEM=%s\0POWER_SUPPLY_NAME=%s\0"
                              % (name, subsystem, name)).encode())

    def test_awake_a_dock_charges_to_80_and_turns_the_chip_off(self):
        out = self.daemon()                                      # the start: not docked, the chip off
        self.assertEqual(self.nfc(), "1")
        self.assertIn("not docked", out)
        self.hall_event(0x0f, 1)                                 # docked, the Marker at 40 %
        out = self.daemon()
        self.assertEqual(self.nfc(), "0")
        self.assertIn("marker: dock: Starting charging: the Marker at 40 %, below 60 %, to 80 %", out)
        self.assertEqual((self.state()["charging"], self.state()["target"]), (True, 80))
        self.marker, self.clk[0] = 79, self.clk[0] + 300         # the 300 s check: on
        self.daemon()
        self.assertEqual(self.nfc(), "0")
        self.marker, self.clk[0] = 80, self.clk[0] + 300         # 80 %: Charged enough, the chip off
        out = self.daemon()
        self.assertEqual(self.nfc(), "1")
        self.assertIn("Charged enough", out)
        self.marker, self.clk[0] = 50, self.clk[0] + 3000        # no new charge without a dock or wall power
        self.uevent("max1726x_battery")
        self.daemon()
        self.assertEqual(self.nfc(), "1")

    def test_awake_wall_power_charges_to_95_and_unplugging_stops_above_80(self):
        self.hall["pen"] = 1
        self.marker = 90
        out = self.daemon()                                      # the start, docked at 90 %: looked, off
        self.assertEqual(self.nfc(), "1")
        self.assertIn("Docked, but not expecting to charge", out)
        self.mk(os.path.join("class", "power_supply", "max77963-charger"), online="1")
        self.uevent("max77963-charger")
        out = self.daemon()
        self.assertEqual((self.nfc(), self.state()["target"]), ("0", 95))
        self.assertIn("marker: usb-in: USB is connected, charge unconditionally to 95 %", out)
        self.marker = 85
        self.mk(os.path.join("class", "power_supply", "max77963-charger"), online="0")
        self.uevent("max77963-charger")
        out = self.daemon()
        self.assertEqual(self.nfc(), "1")
        self.assertIn("marker: usb-out: Charged enough", out)

    def test_awake_the_30_min_cap_the_tablet_and_an_undock_stop_it(self):
        self.hall["pen"] = 1
        self.marker = 30
        self.daemon()
        self.assertEqual(self.nfc(), "0")
        for _ in range(5):                                       # five checks, still charging at 25 min
            self.clk[0] += 300
            self.daemon()
            self.assertEqual(self.nfc(), "0")
        self.clk[0] += 300
        out = self.daemon()
        self.assertEqual(self.nfc(), "1")
        self.assertIn("Reached maximum charging time of 30 min", out)
        # a new dock: a new charge; the tablet falls to its setting: off
        self.hall_event(0x0f, 0)
        self.daemon()
        self.hall_event(0x0f, 1)
        self.daemon()
        self.assertEqual(self.nfc(), "0")
        self.mk(os.path.join("class", "power_supply", "max1726x_battery"), capacity="25")
        self.uevent("max1726x_battery")
        out = self.daemon()
        self.assertEqual(self.nfc(), "1")
        self.assertIn("the tablet at 25 %, not above 25 %", out)
        # an undock while it charges
        self.mk(os.path.join("class", "power_supply", "max1726x_battery"), capacity="80")
        self.hall_event(0x0f, 0)
        self.daemon()
        self.hall_event(0x0f, 1)
        self.daemon()
        self.assertEqual(self.nfc(), "0")
        self.hall_event(0x0f, 0)
        out = self.daemon()
        self.assertEqual(self.nfc(), "1")
        self.assertIn("marker: undock: Stopping charging, due to undocking", out)

    def test_awake_a_magnet_and_the_settings(self):
        self.visible = False                                     # the switch closes, the chip finds nothing
        self.hall["pen"] = 1
        out = self.daemon()
        self.assertEqual(self.nfc(), "1")
        self.assertIn("no Marker found in the holder, disabling NFC again", out)
        self.visible = True
        with open(self.s.CONF, "w") as f:
            f.write("OMK_PEN_ASLEEP_BELOW=off\n")
        self.hall_event(0x0f, 0)
        self.daemon()
        self.hall_event(0x0f, 1)
        writes = []
        real = self.s.write
        self.s.write = lambda path, v: (writes.append((path, v)), real(path, v))[1]
        self.daemon()
        self.assertEqual((self.nfc(), [v for p, v in writes if p.endswith("/soft")]), ("1", []))  # never powered

    def test_the_daemon_wakes_only_for_the_pen_holder_and_power_supplies(self):
        import struct
        E = self.s.marker_events
        r, w = os.pipe()
        self.addCleanup(os.close, r)
        self.addCleanup(os.close, w)
        os.set_blocking(r, False)
        os.write(w, struct.pack("llHHi", 0, 0, 5, 0x00, 1))     # the folio's switch
        self.assertFalse(E(r, "hall"))
        os.write(w, struct.pack("llHHi", 0, 0, 5, 0x0f, 1))     # the pen holder's
        self.assertTrue(E(r, "hall"))
        os.write(w, b"change@/devices/x\0ACTION=change\0SUBSYSTEM=input\0")
        self.assertFalse(E(r, "uevent"))
        os.write(w, b"change@/devices/x\0ACTION=change\0SUBSYSTEM=power_supply\0")
        self.assertTrue(E(r, "uevent"))

    def test_the_hall_device_is_found_by_its_name(self):
        # review (deep, "high", a false positive): hall_device builds /dev/input/eventN with os.path.basename
        self.mk(os.path.join("class", "input", "input2"), name="gpio-keys")
        self.mk(os.path.join("class", "input", "input2", "event1"))
        self.mk(os.path.join("class", "input", "input5"), name="Hall effect sensors")
        self.mk(os.path.join("class", "input", "input5", "event4"))
        self.assertEqual(self.s.hall_device(self.sys, "/dev/input"), "/dev/input/event4")
        self.assertIsNone(self.s.hall_device(os.path.join(self.d, "nothing")))

    def test_a_vanished_event_node_is_dropped_not_spun_on(self):
        # review (low): an input device that goes away reads EOF or an error on every select; the daemon
        # stops watching it instead of spinning
        r, w = os.pipe()
        self.addCleanup(os.close, r)
        os.set_blocking(r, False)
        os.close(w)                                          # EOF from now on
        self.assertIsNone(self.s.marker_events(r, "hall"))
        calls = []
        real = self.s.marker_events
        self.s.marker_events = lambda fd, kind: (calls.append(kind), real(fd, kind))[1]
        self.s.marker_daemon(self.sys, r, None, rounds=5, out=io.StringIO())
        self.assertEqual(calls, ["hall"])                    # read once, then no longer watched

    def test_the_daemon_waits_while_a_sleep_holds_the_rule(self):
        self.hall["pen"] = 1
        lk = self.s.marker_lock(0)
        self.assertIsNotNone(lk)
        try:
            self.daemon()
            self.assertEqual(self.nfc(), "0")                    # untouched: the sleep decides meanwhile
            self.assertFalse(os.path.exists(os.path.join(self.d, "run", "marker.json")))
        finally:
            self.s.marker_unlock(lk)
        self.daemon()
        self.assertEqual(self.state()["charging"], True)         # then it looks and decides


# The classes above borrow their fixtures; their parents' tests run once, under the parents.
for _cls, _base in ((WakeNetMmcHost, WakeNetHelper), (DarkWake, SleepLocksAndDimsTheLight),
                    (ChargeWake, DarkWake), (ChargeWake, SleepLocksAndDimsTheLight),
                    (LowBatteryWake, DarkWake), (LowBatteryWake, SleepLocksAndDimsTheLight),
                    (DaemonRestartDuringASleep, DarkWake), (DaemonRestartDuringASleep, SleepLocksAndDimsTheLight),
                    (TestAlarmWakeStaysDark, DarkWake), (TestAlarmWakeStaysDark, SleepLocksAndDimsTheLight)):
    for _name in [n for n in vars(_base) if n.startswith("test_")]:
        if _name not in vars(_cls):
            setattr(_cls, _name, None)
del _cls, _base  # an alias left here is one more TestCase for unittest to run whole

# tools/test-all.sh runs this file as one suite per group (`--group NAME`), each well under the 360 s
# a test-all chunk may take on the Mac (the whole file took 330 to 360 s there). Every TestCase class
# is in exactly one group: a new class goes into the group of its subject (or "rest"), or every
# group's run fails and names it. Seconds per group measured on the Mac, 2026-12-30.
class DeveloperSwitches(unittest.TestCase):
    """The display switches in the developer switch registry (FEATURES): draw-once and flash-on-view on unless
    session.conf says off, color-ink-final off unless it says on (defaultson, owner 2026-12-31), sent to the bridge
    as `feature NAME on|off` at its start and when one changes, and flash-on-view's view lines only while that
    switch is on."""

    def daemon(self, text=""):
        dm = D.Daemon.__new__(D.Daemon)
        dm.conf = conf_from(text)
        dm.sent, dm.saved = [], {}
        dm.ctl = lambda *lines: dm.sent.extend(lines) or True
        dm.reload_conf = lambda: None
        dm.write_state = lambda: None
        dm.apply_ink = lambda *a, **k: None
        dm.later = lambda *a: None
        dm.nicer = type("N", (), {"window": lambda self, ev: None})()

        def save(**kv):
            dm.saved.update(kv)
            dm.conf.update(kv)
        dm.save = save
        return dm

    def test_in_the_registry(self):
        for n in ("draw-once", "flash-on-view", "color-ink-final"):
            key = "OMK_FEAT_" + n.upper().replace("-", "_")
            self.assertEqual(D.FEATURES[n][0], key)
            self.assertIn(n, D.BRIDGE_FEATURES)
            for spelling in (n, key, key[len("OMK_FEAT_"):]):
                self.assertEqual(D.feature_key(spelling), key, spelling)
        self.assertNotIn("direct-ink", D.BRIDGE_FEATURES)  # it has its own bridge command

    def test_defaults_sent_to_every_new_bridge(self):
        # the bridge reads no session.conf and starts with its switches off: the daemon's lines at every
        # bridge start carry the default, so an updated tablet (no lines) gets the same bridge as a new install
        self.assertEqual(D.bridge_feature_lines(conf_from("")),
                         ["feature draw-once on", "feature flash-on-view on", "feature color-ink-final off"])
        self.assertEqual(D.bridge_feature_lines(conf_from("OMK_FEAT_FLASH_ON_VIEW=off\nOMK_FEAT_DRAW_ONCE=off\n")),
                         ["feature draw-once off", "feature flash-on-view off", "feature color-ink-final off"])
        dm = self.daemon("OMK_FEAT_COLOR_INK_FINAL=on\n")
        dm.apply_level = lambda: None
        dm.send_cursor = lambda: None
        dm.bridge_settle()
        self.assertIn("feature color-ink-final on", dm.sent)
        self.assertIn("feature draw-once on", dm.sent)
        dm = self.daemon("OMK_FEAT_DRAW_ONCE=off\n")
        dm.apply_level = lambda: None
        dm.send_cursor = lambda: None
        dm.bridge_settle()
        self.assertIn("feature draw-once off", dm.sent)
        self.assertIn("feature flash-on-view on", dm.sent)

    def test_on_and_off_save_and_reach_the_bridge(self):
        dm = self.daemon()
        self.assertIsNone(dm.command("feature on draw-once"))
        self.assertEqual(dm.saved, {"OMK_FEAT_DRAW_ONCE": "on"})
        self.assertIn("feature draw-once on", dm.sent)
        self.assertIsNone(dm.command("feature off DRAW_ONCE"))
        self.assertEqual(dm.saved, {"OMK_FEAT_DRAW_ONCE": "off"})
        self.assertEqual(dm.sent[-3], "feature draw-once off")
        dm.sent.clear()
        self.assertIsNone(dm.command("feature on direct-ink"))
        self.assertEqual([l for l in dm.sent if l.startswith("feature")], [])  # not a bridge feature line
        for bad in ("feature on BOGUS", "feature maybe DRAW_ONCE", "feature on"):
            dm.sent.clear()
            self.assertIsNotNone(dm.command(bad), bad)
            self.assertEqual(dm.sent, [], bad)

    def test_view_lines_only_with_flash_on_view(self):
        events = [(0x80000000, {"change": "focus"}, "view workspace focus"),
                  (0x80000003, {"change": "new", "container": {"app_id": "foot"}}, "view window new"),
                  (0x80000003, {"change": "close", "container": {"app_id": "foot"}}, "view window close"),
                  (0x80000003, {"change": "fullscreen_mode", "container": {}}, "view window fullscreen_mode"),
                  (0x80000003, {"change": "title", "container": {}}, None),
                  (0x80000003, {"change": "focus", "container": {}}, None),
                  (0x80000000, {"change": "rename"}, None)]
        for on in ("off", "on"):
            for t, ev, want in events:
                dm = self.daemon("OMK_FEAT_FLASH_ON_VIEW=%s\nOMK_COLOR_BAR=off\nOMK_COLOR_WALLPAPER=off\n"
                                 "OMK_COLOR_APPS=off\n" % on)
                dm.events = type("E", (), {"recv": lambda self, t=t, ev=ev: (t, ev)})()
                dm.on_event()
                views = [l for l in dm.sent if l.startswith("view")]
                self.assertEqual(views, [want] if on == "on" and want else [], (on, ev))

    def test_documented_as_developer_switches_not_in_settings(self):
        # defaultson (owner 2026-12-31): the switches are developer and kill switches, documented in the
        # developer docs only; the guide names no switch and Settings has no row for them
        with open(os.path.join(REPO, "docs", "development.md")) as f:
            dev = f.read()
        self.assertIn("## Developer switches", dev)
        for n in D.FEATURES:
            self.assertIn(D.FEATURES[n][0], dev)
        for name in ("display-and-power.md", "pen-and-touch.md", "updates.md"):
            with open(os.path.join(REPO, "docs", "guide", name)) as f:
                guide = f.read()
            for bad in ("Developer switches", "developer-switches"):
                self.assertNotIn(bad, guide, name)
        # the owner (16:35): a tinkerer's project, so the user guide has the command line too: every switch
        # with one plain line, slumber and color-ink-final as optional experiments, default off
        with open(os.path.join(REPO, "docs", "guide", "display-and-power.md")) as f:
            guide = f.read()
        sec = guide.split("## Change it from the command line\n", 1)
        self.assertEqual(len(sec), 2, "the guide's command line section")
        sec = sec[1].split("\n## ", 1)[0]
        for cmd in ("omarkable-display feature list", "omarkable-display feature off", "omarkable-display feature on"):
            self.assertIn(cmd, sec)
        on_part, off_part = sec.split("off by default", 1)
        for n in D.FEATURES:
            self.assertEqual(len(re.findall(r"(?m)^\| `%s` \| " % re.escape(n), sec)), 1, n)
            self.assertIn("| `%s` |" % n, off_part if n in NewInstallSwitches.OFF else on_part, n)
        with open(os.path.join(REPO, "rootfs", "lib", "omarkable_grid.py")) as f:
            grid = f.read()
        for bad in ("OMK_FEAT_", "FEATURE_GROUPS", "Smoother screen", "New keyboard", "feature_row"):
            self.assertNotIn(bad, grid)  # not shown in Settings

    def test_the_list_shows_each_default_and_a_change(self):
        # the owner (16:35): users may change a switch from the command line, so `feature list` says for each
        # one what it is now, its default, and whether it was changed (a line equal to the default is no change)
        conf = conf_from("OMK_FEAT_DRAW_ONCE=off\nOMK_FEAT_SLUMBER=on\nOMK_FEAT_OSK_DARK=on\n")
        rows = {l.split()[0]: l for l in D.feature_lines(conf)}
        self.assertEqual(set(rows), set(D.FEATURES))
        self.assertEqual(rows["draw-once"].split()[:3], ["draw-once", "off", "OMK_FEAT_DRAW_ONCE"])
        self.assertIn("(default on, changed)", rows["draw-once"])
        self.assertIn("(default off, changed)", rows["slumber"])
        self.assertIn("(default on)", rows["osk-dark"])
        self.assertNotIn("changed", rows["osk-dark"])
        self.assertIn("(default off)", rows["color-ink-final"])
        self.assertIn("(default on)", rows["flash-on-view"])
        for n, (key, desc) in D.FEATURES.items():
            self.assertTrue(rows[n].endswith(desc), n)

    def test_no_groups(self):
        # the Settings rows' groups went with the rows: `feature on|off NAME` takes one switch
        self.assertFalse(hasattr(D, "FEATURE_GROUPS"))
        dm = self.daemon()
        for bad in ("feature on smoother-screen", "feature off new-keyboard"):
            self.assertIsNotNone(dm.command(bad), bad)
            self.assertEqual(dm.saved, {}, bad)

class BtSleepClosedSwitch(unittest.TestCase):
    """bt-sleep-closed (lane btclosed, off until measured): omarkable-kernel omk9's btnxpuart parameter
    omk_sleep_closed (kernel patch 0012) puts a closed Bluetooth core (blocked or off) to sleep. The switch goes
    through the root helper: the parameter now when the module has it, a modprobe.d line for every load of the
    module, the saved choice; a kernel without the parameter (omk8) changes nothing and says so."""

    def helper(self, d, what, param="N", loaded=True, modinfo="omk_sleep_closed:Put a closed controller to sleep"):
        """Run omarkable-settings-root's cmd_bt_sleep_closed(WHAT) against files in D (a fake module folder,
        modprobe.d and state) with a fake modinfo; returns (rc, stdout, stderr, paths)."""
        mod = os.path.join(d, "sys", "module", "btnxpuart", "parameters")
        if loaded:
            os.makedirs(mod, exist_ok=True)
        pfile = os.path.join(mod, "omk_sleep_closed")
        if param is not None and loaded and not os.path.exists(pfile):
            with open(pfile, "w") as f:
                f.write(param + "\n")
        bindir = os.path.join(d, "bin")
        os.makedirs(bindir, exist_ok=True)
        with open(os.path.join(d, "modinfo.out"), "w") as f:
            f.write(modinfo + "\n" if modinfo else "")
        with open(os.path.join(bindir, "modinfo"), "w") as f:
            f.write("#!/bin/sh\n[ \"$1 $2 $3\" = \"-F parm btnxpuart\" ] || exit 1\ncat '%s'\n"
                    % os.path.join(d, "modinfo.out"))
        os.chmod(os.path.join(bindir, "modinfo"), 0o755)
        state = os.path.join(d, "state")
        os.makedirs(state, exist_ok=True)
        paths = {"param": pfile, "modprobe": os.path.join(d, "modprobe.d", "omarkable-bt-sleep-closed.conf"),
                 "conf": os.path.join(state, "session.conf")}
        os.makedirs(os.path.dirname(paths["modprobe"]), exist_ok=True)
        env = {"PATH": bindir + ":/usr/bin:/bin", "OMK_STATE_DIR": state, "OMK_BT_PARAM": pfile,
               "OMK_BT_MODPROBE": paths["modprobe"]}
        code = ("import importlib.machinery as m, importlib.util as u, sys; sys.dont_write_bytecode = True; "
                "l = m.SourceFileLoader('sr', sys.argv[1]); s = u.module_from_spec(u.spec_from_loader('sr', l)); "
                "l.exec_module(s); s.cmd_bt_sleep_closed(sys.argv[2])")
        src = os.path.join(REPO, "rootfs", "bin", "omarkable-settings-root")
        r = subprocess.run([sys.executable, "-c", code, src, what], capture_output=True, text=True, env=env,
                           timeout=30)
        return r.returncode, r.stdout, r.stderr, paths

    @staticmethod
    def text(path):
        try:
            with open(path) as f:
                return f.read()
        except FileNotFoundError:
            return None

    def test_in_the_registry_and_off_by_default(self):
        key = D.feature_key("bt-sleep-closed")
        self.assertEqual(key, "OMK_FEAT_BT_SLEEP_CLOSED")
        self.assertEqual(D.BT_SLEEP_CLOSED_KEY, key)
        self.assertFalse(D.feature_on({}, key))
        self.assertIn("bt-sleep-closed", NewInstallSwitches.OFF)

    def test_on_writes_the_parameter_the_boot_line_and_the_choice(self):
        with tempfile.TemporaryDirectory() as d:
            rc, out, err, p = self.helper(d, "on")
            self.assertEqual(rc, 0, err)
            self.assertEqual(self.text(p["param"]).strip(), "Y")
            self.assertEqual(self.text(p["modprobe"]), "options btnxpuart omk_sleep_closed=1\n")
            self.assertEqual(os.stat(p["modprobe"]).st_mode & 0o777, 0o644)
            self.assertEqual(self.text(p["conf"]), "OMK_FEAT_BT_SLEEP_CLOSED=on\n")
            self.assertIn("bt-sleep-closed on", out)
            self.assertIn("omk_sleep_closed Y now", out)
            rc, out, err, p = self.helper(d, "off")
            self.assertEqual(rc, 0, err)
            self.assertEqual(self.text(p["param"]).strip(), "N")
            self.assertIsNone(self.text(p["modprobe"]))
            self.assertEqual(self.text(p["conf"]), "OMK_FEAT_BT_SLEEP_CLOSED=off\n")
            self.assertIn("bt-sleep-closed off", out)
            self.assertIn("omk_sleep_closed N now", out)

    def test_a_kernel_without_the_parameter_changes_nothing(self):
        # omk8: the module is loaded without omk_sleep_closed and its file does not name it
        for what in ("on", "off"):
            with tempfile.TemporaryDirectory() as d:
                rc, out, err, p = self.helper(d, what, param=None, modinfo="ps_timeout:power save timeout")
                self.assertEqual(rc, 0, err)
                self.assertIn("not in this kernel", out)
                self.assertIn("nothing changed", out)
                self.assertFalse(os.path.exists(p["param"]))
                self.assertIsNone(self.text(p["modprobe"]))
                self.assertIsNone(self.text(p["conf"]), what)
        # a boot line left from an omk9 boot goes with off (the old kernel would log an unknown parameter)
        with tempfile.TemporaryDirectory() as d:
            os.makedirs(os.path.join(d, "modprobe.d"))
            with open(os.path.join(d, "modprobe.d", "omarkable-bt-sleep-closed.conf"), "w") as f:
                f.write("options btnxpuart omk_sleep_closed=1\n")
            rc, out, err, p = self.helper(d, "off", param=None, modinfo="")
            self.assertEqual(rc, 0, err)
            self.assertIsNone(self.text(p["modprobe"]))
            self.assertIn("boot line removed", out)
            self.assertIsNone(self.text(p["conf"]))

    def test_module_not_loaded_but_its_file_has_it(self):
        # the module on disk names the parameter (modinfo) but is not loaded now: the boot line and the choice
        with tempfile.TemporaryDirectory() as d:
            rc, out, err, p = self.helper(d, "on", loaded=False)
            self.assertEqual(rc, 0, err)
            self.assertEqual(self.text(p["modprobe"]), "options btnxpuart omk_sleep_closed=1\n")
            self.assertEqual(self.text(p["conf"]), "OMK_FEAT_BT_SLEEP_CLOSED=on\n")
            self.assertIn("next load", out)

    def test_the_client_asks_the_root_helper_not_the_daemon(self):
        with tempfile.TemporaryDirectory() as d:
            log = os.path.join(d, "calls")
            fake = os.path.join(d, "helper")
            with open(fake, "w") as f:
                f.write("#!/bin/sh\necho \"$@\" >> %s\necho \"bt-sleep-closed $2: fake\"\n" % log)
            os.chmod(fake, 0o755)
            saved = (D.ROOT_HELPER, D.ask_daemon)
            asked = []
            D.ROOT_HELPER = [fake]
            D.ask_daemon = lambda *a, **k: asked.append(a) or {"ok": True}
            try:
                buf = io.StringIO()
                old, old_argv = sys.stdout, sys.argv
                sys.stdout = buf
                try:
                    sys.argv = ["omarkable-display", "feature", "on", "bt-sleep-closed"]
                    rc = D.main()
                    sys.argv = ["omarkable-display", "feature", "off", "OMK_FEAT_BT_SLEEP_CLOSED"]
                    rc2 = D.main()
                finally:
                    sys.stdout, sys.argv = old, old_argv
            finally:
                D.ROOT_HELPER, D.ask_daemon = saved
            self.assertEqual((rc, rc2), (0, 0))
            self.assertEqual(asked, [])
            self.assertEqual(self.text(log), "bt-sleep-closed on\nbt-sleep-closed off\n")
            self.assertIn("bt-sleep-closed on: fake", buf.getvalue())
        # the daemon's own feature command (a client of an older build) takes the same path
        dm = D.Daemon.__new__(D.Daemon)
        dm.conf, dm.saved = {}, {}
        dm.save = lambda **kv: dm.saved.update(kv)
        dm.reload_conf = lambda: None
        dm.write_state = lambda: None
        dm.apply_ink = lambda *a, **k: None
        dm.ctl = lambda *lines: True
        calls = []
        saved = D.bt_sleep_closed_switch
        D.bt_sleep_closed_switch = lambda arg, quiet=False: calls.append(arg) or (0, "bt-sleep-closed %s" % arg)
        try:
            self.assertIsNone(dm.command("feature on bt-sleep-closed"))
        finally:
            D.bt_sleep_closed_switch = saved
        self.assertEqual((calls, dm.saved), (["on"], {}))

    def test_the_list_says_what_the_kernel_has(self):
        with tempfile.TemporaryDirectory() as d:
            par = os.path.join(d, "module", "btnxpuart", "parameters")
            os.makedirs(par)
            pf = os.path.join(par, "omk_sleep_closed")
            old = D.BT_PARAM
            D.BT_PARAM = pf
            try:
                rows = lambda conf: {l.split()[0]: l for l in D.feature_lines(conf)}["bt-sleep-closed"]
                self.assertIn("[not in this kernel]", rows({}))
                with open(pf, "w") as f:
                    f.write("Y\n")
                row = rows(conf_from("OMK_FEAT_BT_SLEEP_CLOSED=on\n"))
                self.assertEqual(row.split()[:2], ["bt-sleep-closed", "on"])
                self.assertIn("[kernel: omk_sleep_closed=Y]", row)
                self.assertTrue(row.endswith(D.FEATURES["bt-sleep-closed"][1]))
                shutil.rmtree(os.path.join(d, "module"))
                self.assertIn("[btnxpuart not loaded]", rows({}))
            finally:
                D.BT_PARAM = old

    def test_documented(self):
        with open(os.path.join(REPO, "docs", "development.md"), encoding="utf-8") as f:
            dev = f.read()
        self.assertIn("omk_sleep_closed", dev)
        self.assertIn("/etc/modprobe.d/omarkable-bt-sleep-closed.conf", dev)
        with open(os.path.join(REPO, "docs", "guide", "display-and-power.md"), encoding="utf-8") as f:
            self.assertIn("| `bt-sleep-closed` |", f.read())


class NewInstallSwitches(unittest.TestCase):
    """The owner's ruling of 2026-12-31: new installs start with the developer switches that were each
    measured alone on his tablet turned on (draw-once: reading 2.53 W -> 1.29 W; flash-on-view; direct-ink:
    ink 75 ms -> 0.4 ms; the keyboard's osk-dark, osk-compact, osk-layout, osk-shortcuts, osk-longpress and
    osk-overlay); slumber and color-ink-final stay off. Since defaultson (the owner, 2026-12-31: "no one other
    than us has installed this") the nine are on while session.conf has no line for them, so an updated tablet
    gets them with the update, and a new install's session.conf needs no line: the installers write none, and
    the default is decided in one place. Only an explicit off line keeps one off."""
    ON = ("draw-once", "flash-on-view", "direct-ink", "osk-dark", "osk-compact", "osk-layout", "osk-shortcuts",
          "osk-longpress", "osk-overlay")
    # launch-boost, kblight-sleep-off, bt-sleep-closed: off until measured on battery
    OFF = ("slumber", "color-ink-final", "launch-boost", "kblight-sleep-off", "bt-sleep-closed")

    def light_template(self):
        with open(os.path.join(REPO, "device", "install-light.sh"), encoding="utf-8") as f:
            text = f.read()
        m = re.search(r"if \[ ! -f \"\$OMK_STATE/session.conf\" \]; then\n\s*cat > \"\$OMK_STATE/session.conf\" "
                      r"<<'EOF'\n(.*?)\nEOF\n", text, re.S)
        self.assertIsNotNone(m, "install-light.sh: the new session.conf template")
        return m.group(1) + "\n"

    def full_template(self):
        with open(os.path.join(REPO, "full", "install-full.sh"), encoding="utf-8") as f:
            text = f.read()
        fn = re.search(r"(?ms)^new_session_conf\(\) \{.*?^\}\n", text)
        self.assertIsNotNone(fn, "install-full.sh: new_session_conf()")
        # written only when the state has no session.conf (none copied from light mode)
        self.assertRegex(text, r'if \[ ! -f "\$sc" \]; then\n\s*new_session_conf > "\$sc" \|\| return 1\n\s*fi')
        r = subprocess.run(["bash", "-c", fn.group(0) + "new_session_conf"], capture_output=True, text=True)
        self.assertEqual(r.returncode, 0, r.stderr)
        return r.stdout

    def check(self, text, where):
        self.assertEqual(set(self.ON) | set(self.OFF), set(D.FEATURES), "every switch decided for new installs")
        self.assertNotRegex(text, r"(?m)^\s*OMK_FEAT_", "%s: no switch line, the built-in default decides" % where)
        conf = conf_from(text)
        for n in self.ON:
            self.assertTrue(D.feature_on(conf, D.FEATURES[n][0]), "%s: %s on" % (where, n))
        for n in self.OFF:
            self.assertFalse(D.feature_on(conf, D.FEATURES[n][0]), "%s: %s off" % (where, n))
        self.assertEqual(D.bridge_feature_lines(conf),
                         ["feature draw-once on", "feature flash-on-view on", "feature color-ink-final off"])
        self.assertEqual(conf["OMK_COLOR"], "off")  # the earlier new-install default kept
        # the keyboard reads the same file: the dark, compact, long-press keyboard with the patches built
        d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, d, True)
        with open(os.path.join(d, "session.conf"), "w") as f:
            f.write(text)
        with open(os.path.join(d, "patches"), "w") as f:
            f.write("0001-longpress\n0002-overlay-signals\n")
        env = dict(os.environ, OMK_STATE_CONF=os.path.join(d, "session.conf"),
                   OMK_WVKBD_PATCHES=os.path.join(d, "patches"), XDG_RUNTIME_DIR=d)
        r = subprocess.run(["bash", os.path.join(REPO, "rootfs", "bin", "omarkable-osk"), "args"],
                           capture_output=True, text=True, env=env)
        args = r.stdout.split("\n")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(args[args.index("--bg") + 1], "000000", "%s: osk-dark" % where)
        self.assertEqual(args[args.index("--longpress") + 1], "300", "%s: osk-longpress" % where)
        self.assertEqual(args[args.index("-H") + 1], "320", "%s: osk-compact at Medium" % where)

    def test_light_mode_installer(self):
        self.check(self.light_template(), "install-light.sh")

    def test_full_mode_installer(self):
        self.check(self.full_template(), "install-full.sh")

    def test_updated_tablets_get_them_too(self):
        # an install from before: no switch line, so the nine are on and slumber and color-ink-final off;
        # the switch list and the status say the same
        self.check("OMK_COLOR=off\n", "an updated tablet's session.conf")
        conf = conf_from("OMK_COLOR=off\n")
        lines = {l.split()[0]: l.split()[1] for l in D.feature_lines(conf)}
        self.assertEqual(lines, dict([(n, "on") for n in self.ON] + [(n, "off") for n in self.OFF]))
        dm = D.Daemon.__new__(D.Daemon)
        dm.conf, dm.zones, dm.orient, dm.fake, dm.sensor = conf, {}, "landscape", None, "landscape"
        dm.keyboard, dm.last_sleep = False, None
        try:
            st = dm.state()
        except AttributeError as e:  # a field this test does not set up
            self.fail("Daemon.state: %s" % e)
        self.assertEqual(st["features"], dict([(D.FEATURES[n][0], "on") for n in self.ON] +
                                              [(D.FEATURES[n][0], "off") for n in self.OFF]))
        self.assertNotIn("feature_groups", st)

    def test_an_explicit_off_stays_off(self):
        # a switch turned off on purpose (omarkable-display feature off NAME writes the line) stays off; an
        # explicit on of slumber or color-ink-final turns that one on; anything but off keeps a default-on one on
        conf = conf_from("OMK_FEAT_DRAW_ONCE=off\nOMK_FEAT_OSK_DARK=off\nOMK_FEAT_DIRECT_INK=off\n"
                         "OMK_FEAT_SLUMBER=on\nOMK_FEAT_COLOR_INK_FINAL=on\nOMK_FEAT_OSK_LAYOUT=on\n")
        for key in ("OMK_FEAT_DRAW_ONCE", "OMK_FEAT_OSK_DARK", "OMK_FEAT_DIRECT_INK"):
            self.assertFalse(D.feature_on(conf, key), key)
        for key in ("OMK_FEAT_FLASH_ON_VIEW", "OMK_FEAT_OSK_LAYOUT", "OMK_FEAT_OSK_COMPACT", "OMK_FEAT_SLUMBER",
                    "OMK_FEAT_COLOR_INK_FINAL"):
            self.assertTrue(D.feature_on(conf, key), key)
        self.assertEqual(D.bridge_feature_lines(conf),
                         ["feature draw-once off", "feature flash-on-view on", "feature color-ink-final on"])
        # the keyboard: all six off explicitly = the white keyboard of before (no dark colors, no long press)
        d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, d, True)
        with open(os.path.join(d, "session.conf"), "w") as f:
            f.write("".join("OMK_FEAT_%s=off\n" % n.upper().replace("-", "_") for n in self.ON if n.startswith("osk")))
        with open(os.path.join(d, "patches"), "w") as f:
            f.write("0001-longpress\n0002-overlay-signals\n")
        env = dict(os.environ, OMK_STATE_CONF=os.path.join(d, "session.conf"),
                   OMK_WVKBD_PATCHES=os.path.join(d, "patches"), XDG_RUNTIME_DIR=d)
        r = subprocess.run(["bash", os.path.join(REPO, "rootfs", "bin", "omarkable-osk"), "args"],
                           capture_output=True, text=True, env=env)
        self.assertEqual(r.returncode, 0, r.stderr)
        args = r.stdout.split("\n")
        self.assertNotIn("--longpress", args)
        self.assertNotEqual(args[args.index("--bg") + 1] if "--bg" in args else None, "000000")
        # slumber's own guard reads the same file: absent = off
        with open(os.path.join(REPO, "rootfs", "bin", "omarkable-slumber")) as f:
            self.assertRegex(f.read(), r'SWITCH = "OMK_FEAT_SLUMBER"')

    def test_documented(self):
        with open(os.path.join(REPO, "docs", "guide", "display-and-power.md"), encoding="utf-8") as f:
            guide = f.read()
        with open(os.path.join(REPO, "docs", "development.md"), encoding="utf-8") as f:
            dev = f.read()
        for n in self.ON:
            self.assertTrue("`%s`" % n in dev, "docs/development.md names %s" % n)
        self.assertTrue("| `color-ink-final`, `slumber`, `launch-boost`, `kblight-sleep-off`, `bt-sleep-closed` | off |"
                        in dev, "docs/development.md: the five that stay off")
        self.assertTrue("no line = on" in dev, "docs/development.md: a missing line is on for the nine")
        # the guide: how omarkable works, nothing to turn on
        self.assertIn("Nothing to turn on", guide)


class DirectInkSwitch(unittest.TestCase):
    """Direct ink behind its own developer switch (OMK_FEAT_DIRECT_INK, on by default since defaultson): the switch registry
    (`omarkable-display feature list|on|off`, any OMK_FEAT_<NAME> on|off through the root helper) and the
    ink zone the daemon sends the bridge: Xournal++'s page area while it has the focus, nothing otherwise."""
    OUT = {"x": 0, "y": 0, "width": 1234, "height": 925}

    def tree(self, app_id="com.github.xournalpp.xournalpp", focused=True, rect=(0, 30, 1234, 895), **kw):
        x, y, w, h = rect
        leaf = {"type": "con", "app_id": app_id, "focused": focused, "visible": True,
                "rect": {"x": x, "y": y, "width": w, "height": h}, "nodes": [], "floating_nodes": []}
        leaf.update(kw)
        other = {"type": "con", "app_id": "foot", "focused": not focused, "visible": True,
                 "rect": {"x": 0, "y": 30, "width": 10, "height": 10}, "nodes": [], "floating_nodes": []}
        ws = {"type": "workspace", "name": "1", "nodes": [leaf, other], "floating_nodes": []}
        return {"type": "root", "nodes": [{"type": "output", "nodes": [ws], "floating_nodes": []}], "floating_nodes": []}

    def test_on_by_default(self):
        conf = conf_from("OMK_SCALE=1.75\n")
        self.assertTrue(D.feature_on(conf, "OMK_FEAT_DIRECT_INK"))
        self.assertEqual(D.feature_lines(conf)[0].split()[:3], ["direct-ink", "on", "OMK_FEAT_DIRECT_INK"])
        self.assertEqual(D.feature_lines(conf_from("OMK_FEAT_DIRECT_INK=off\n"))[0].split()[:2], ["direct-ink", "off"])

    def test_names(self):
        for n in ("direct-ink", "DIRECT_INK", "OMK_FEAT_DIRECT_INK", "direct_ink"):
            self.assertEqual(D.feature_key(n), "OMK_FEAT_DIRECT_INK", n)
        for n in ("", "ink", "OMK_SCALE", "OMK_FEAT_NOPE"):
            self.assertIsNone(D.feature_key(n), n)

    # night1 (2026-12-30) on the panel, Xournal++ focused at Medium (1.75): the window from output y 77 to the
    # bottom, the page from x 100 to 2096 and from y 194, the tool column x 0-69, the scroll bar from x 2133.
    NIGHT1 = (0, 44, 1234, 881)

    def zone(self, **kw):
        return tuple(int(v) for v in D.ink_zone(self.tree(rect=self.NIGHT1), self.OUT, 1.75, **kw).split(","))

    def settings(self, d, **props):
        with open(os.path.join(REPO, "apps", "pen", "config", "xournalpp", "settings.xml")) as f:
            text = f.read()
        for k, v in props.items():
            text, n = re.subn(r'(<property name="%s" value=")[^"]*' % k, r"\g<1>%s" % v, text)
            self.assertEqual(n, 1, k)
        with open(os.path.join(d, "settings.xml"), "w") as f:
            f.write(text)
        shutil.copy(os.path.join(REPO, "apps", "pen", "config", "xournalpp", "toolbar.ini"), d)

    def test_zone_starts_at_the_page_with_the_sidebar_hidden(self):
        # night1's bug: the zone began at x 360 (INK_COLUMN 56 + INK_SIDEBAR 150 logical while the sidebar was
        # hidden), so strokes from x 150 or 300 got no direct ink
        x, y, w, h = self.zone()
        self.assertTrue(70 <= x <= 100, "the zone begins after the tool column, at or before the page: %d" % x)
        self.assertTrue(177 <= y <= 194, "below the menu bar and toolbar, at or above the page's top: %d" % y)
        self.assertTrue(x + w <= 2133, "the scroll bar is not in the zone: %d" % (x + w))

    def test_zone_follows_xournals_own_layout(self):
        with tempfile.TemporaryDirectory() as d:
            self.settings(d)  # omarkable's shipped settings: sidebar hidden, right hand
            lay = D.xournal_layout(d)
            self.assertEqual((lay["sidebar"], lay["column"], lay["bg"]), (0, "left", 0xdcdad5))
            self.assertEqual(self.zone(layout=lay)[0], round(D.INK_COLUMN * 1.75))
            self.settings(d, showSidebar="true", sidebarWidth="200")
            lay = D.xournal_layout(d)
            x, y, w, h = self.zone(layout=lay)
            self.assertEqual(x, round((D.INK_COLUMN + 200 + D.INK_SIDEBAR_HANDLE) * 1.75), "sidebar shown")
            self.settings(d, showSidebar="true", sidebarOnRight="true", selectedToolbar="omarkable left hand")
            x2, _, w2, _ = self.zone(layout=D.xournal_layout(d))
            self.assertEqual(x2, 0, "left hand: the tool column and the sidebar on the right")
            self.assertEqual(x2 + w2, round((1234 - D.INK_COLUMN - 150 - D.INK_SIDEBAR_HANDLE - D.INK_EDGE) * 1.75))
            self.settings(d, menubarVisible="false")
            self.assertEqual(self.zone(layout=D.xournal_layout(d))[1], round((44 + D.INK_TOOLBAR) * 1.75), "no menu bar")
            self.settings(d, backgroundColor=str(0xFF102030))
            self.assertEqual(D.xournal_layout(d)["bg"], 0x102030)
            for text in ("#102030", "ff102030", "0xFF102030"):  # review: hex as well (a hand edit, another version)
                self.settings(d, backgroundColor=text)
                self.assertEqual(D.xournal_layout(d)["bg"], 0x102030, text)
            self.settings(d, backgroundColor="nonsense")
            self.assertEqual(D.xournal_layout(d)["bg"], D.XOPP_BG)
        with tempfile.TemporaryDirectory() as d:
            self.assertIsNone(D.xournal_layout(d), "no settings.xml yet: omarkable's shipped layout")
        # left-handed by OMK_HANDEDNESS when toolbar.ini does not say: the tool column on the right
        self.assertEqual(self.zone(hand="left")[0], 0)

    def test_no_zone_elsewhere(self):
        self.assertEqual(D.ink_zone(self.tree(focused=False), self.OUT, 2), "none")          # foot has the focus
        self.assertEqual(D.ink_zone(self.tree(app_id="rnote"), self.OUT, 2), "none")         # only Xournal++
        self.assertEqual(D.ink_zone(self.tree(rect=(0, 30, 300, 150)), self.OUT, 2), "none")  # too small
        self.assertEqual(D.ink_zone(self.tree(visible=False), self.OUT, 2), "none")
        self.assertEqual(D.ink_zone({}, self.OUT, 2), "none")

    def daemon(self, conf, tree, xopp_dir=None):
        dm = D.Daemon.__new__(D.Daemon)
        dm.conf = conf
        dm.timers = {}
        dm.xopp_dir = xopp_dir or self.empty_dir
        sent = []
        dm.ctl = lambda *lines: sent.extend(lines) or True

        class Sway:
            def ask(self, t, payload=b""):
                return tree if t == 4 else [{"active": True, "rect": DirectInkSwitch.OUT, "scale": 2}]
        dm.sway = Sway()
        return dm, sent

    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.empty_dir = self._tmp.name

    def tearDown(self):
        self._tmp.cleanup()

    def test_daemon_sends_the_switch_and_the_zone(self):
        dm, sent = self.daemon(conf_from("OMK_FEAT_DIRECT_INK=on\n"), self.tree())
        dm.apply_ink()
        self.assertEqual(sent[0], "ink-page dcdad5", "the page check: Xournal++'s background around its pages")
        self.assertEqual(sent[2], "ink on")
        self.assertTrue(sent[1].startswith("ink-zone ") and sent[1] != "ink-zone none", sent)
        dm.apply_ink()
        self.assertEqual(len(sent), 3, "unchanged: nothing sent again")
        dm.sway.ask = lambda t, payload=b"": self.tree(focused=False) if t == 4 else [{"rect": self.OUT, "scale": 2}]
        dm.apply_ink()
        self.assertEqual(sent[3:], ["ink-zone none", "ink on"])

    def test_daemon_follows_a_sidebar_toggle(self):
        with tempfile.TemporaryDirectory() as d:
            self.settings(d)
            dm, sent = self.daemon(conf_from("OMK_FEAT_DIRECT_INK=on\n"), self.tree(rect=self.NIGHT1), xopp_dir=d)
            dm.apply_ink()
            first = sent[1]
            self.assertIn("ink-layout", dm.timers, "a zone: Xournal++'s layout is watched")
            dm.ink_layout_check()
            self.assertEqual(len(sent), 3, "no change: nothing sent")
            self.settings(d, showSidebar="true")  # Xournal++ saves settings.xml when its sidebar button is used
            os.utime(os.path.join(d, "settings.xml"), ns=(1, 1))
            dm.ink_layout_check()
            self.assertEqual(len(sent), 6, sent)
            self.assertNotEqual(sent[4], first, "the zone follows the shown sidebar")
            self.assertEqual(int(sent[4].split()[1].split(",")[0]),
                             round((D.INK_COLUMN + 150 + D.INK_SIDEBAR_HANDLE) * 2))

    def test_daemon_off_sends_off(self):
        # only an explicit off line turns direct ink off (defaultson); no line is on
        dm, sent = self.daemon(conf_from("OMK_SCALE=1.75\nOMK_FEAT_DIRECT_INK=off\n"), self.tree())
        dm.apply_ink(force=True)
        self.assertEqual(sent, ["ink-zone none", "ink off"])
        dm, sent = self.daemon(conf_from("OMK_SCALE=1.75\n"), self.tree())
        dm.apply_ink(force=True)
        self.assertEqual(sent[-1], "ink on")

    def test_root_helper_takes_feature_switches_on_off_only(self):
        with tempfile.TemporaryDirectory() as d:
            env = {"PATH": "/usr/bin:/bin", "OMK_STATE_DIR": d}
            code = ("import importlib.machinery as m, importlib.util as u, sys; sys.dont_write_bytecode = True; "
                    "l = m.SourceFileLoader('sr', sys.argv[1]); s = u.module_from_spec(u.spec_from_loader('sr', l)); "
                    "l.exec_module(s); a = sys.argv[2:]; s.cmd_set(list(zip(a[0::2], a[1::2])))")
            src = os.path.join(REPO, "rootfs", "bin", "omarkable-settings-root")

            def run(*kv):
                return subprocess.run([sys.executable, "-c", code, src] + list(kv), capture_output=True, text=True,
                                      env=env, timeout=30)
            self.assertEqual(run("OMK_FEAT_DIRECT_INK", "on").returncode, 0)
            with open(os.path.join(d, "session.conf")) as f:
                self.assertEqual(f.read(), "OMK_FEAT_DIRECT_INK=on\n")
            self.assertNotEqual(run("OMK_FEAT_DIRECT_INK", "yes").returncode, 0)
            self.assertNotEqual(run("OMK_FEAT_direct", "on").returncode, 0)
            self.assertNotEqual(run("OMK_FEATX", "on").returncode, 0)

    def test_status_lists_the_switches(self):
        with open(SRC, encoding="utf-8") as f:
            self.assertIn('"features": {key:', f.read())


GROUPS = {
    # about 110 s: the sleep path with its light, lock and wake-reason fixtures
    "sleep": ["SleepLocksAndDimsTheLight", "DarkWake", "ChargeWake", "LowBatteryWake",
              "DaemonRestartDuringASleep", "TestAlarmWakeStaysDark", "DaemonStartPutsTheUsbGadgetBack"],
    # about 75 s: wake locks, the power key, power off, the sleep screen, auto-sleep and suspend
    "power": ["TheOwnersSleepWinsOverAnAppsWakeLock", "TheHelperLetsTheOwnerSleep", "ThePowerKeyAlwaysWakes",
              "PowerOffClearsThePanel", "SleepScreen", "PenChargerAsleep", "PenSmartAsleep", "MarkerStockRule",
              "SuspendFollowsThePanelTimer",
              "SuspendWritesOnce", "AutoSleepChoices", "StayAwake", "FrontLightOffAtStart", "WakeGuard",
              "SleepGapHooks"],
    # about 65 s: the lock screen on top, touch, the pen, palm rejection, the chord, the mouse cursor
    "lock": ["LockScreenOnTop", "TouchOnLockAndFirstRun", "PenNeverVanishes", "PalmRejection",
             "SettingsPalmRefresh", "RemarkableChord", "MouseCursor", "CursorCheckMethod"],
    # about 45 s: Wake on LAN (daemon, root helper, filter, the Mac's wake-tablet.sh)
    "net": ["WakeNetDaemon", "WakeNetHelper", "WakeNetMmcHost", "WakeNetFilter", "WakeNetFilterSetting", "WakeNetSaysOneLine",
            "WakeTabletTool"],
    # about 20 s: the status bar, its panels, clock, percent, double tap and touch
    "bar": ["BarPanels", "BarDoubleTap", "BarPercent", "BarClock", "TouchBar", "GridScrolling",
            "MacStyleWording"],
    # about 10 s: color, zones, orientation, sizes, defaults and Settings' pages
    "rest": ["ColorApps", "ColorTicks", "Zones", "Orientation", "Levels", "InterfaceSize", "KeepTheUsersSize", "ReapChildren",
             "MediumByDefault", "CalmByDefault", "FolioRotatesByDefault", "HelpTexts", "SettingsTabs",
             "UpdateTab", "UsbDriveSize", "SettingsUsbRefresh", "SettingsLibraryRowTests", "SimFoundBugs",
             "ClassGroups", "DirectInkSwitch", "DeveloperSwitches", "NewInstallSwitches",
             "BtSleepClosedSwitch"],
}


def testcase_classes():
    """The names of the TestCase classes defined in this file (the loop's _cls and _base aliases skipped)."""
    me = globals()["__name__"]
    return sorted(n for n, c in globals().items() if isinstance(c, type) and issubclass(c, unittest.TestCase)
                  and c.__module__ == me and c.__name__ == n)


def group_problems(groups, classes):
    """Why groups do not split classes exactly: a class in no group or in two, a name no class has."""
    problems, seen = [], {}
    for g, names in groups.items():
        for n in names:
            if n in seen:
                problems.append("%s is in two groups: %s and %s" % (n, seen[n], g))
            else:
                seen[n] = g
            if n not in classes:
                problems.append("group %s names %s, not a TestCase class of this file" % (g, n))
    problems += ["%s is in no group: add it to one in GROUPS" % n for n in classes if n not in seen]
    return problems


def main(argv):
    """No argument: every class. --group NAME [unittest options]: that group's classes, after the
    coverage check. --groups: the group names. --check-groups: only the coverage check."""
    if len(argv) < 2 or argv[1] not in ("--group", "--groups", "--check-groups"):
        unittest.main(verbosity=1)
    if argv[1] == "--groups":
        print("\n".join(GROUPS))
        return 0
    problems = group_problems(GROUPS, testcase_classes())
    for p in problems:
        print("test-display: " + p, file=sys.stderr)
    if argv[1] == "--check-groups":
        if not problems:
            print("test-display: %d classes in %d groups: OK" % (len(testcase_classes()), len(GROUPS)))
        return 1 if problems else 0
    if len(argv) < 3 or argv[2] not in GROUPS:
        print("test-display: --group takes one of: " + " ".join(GROUPS), file=sys.stderr)
        return 2
    if problems:
        return 1
    print("test-display: group %s: %s" % (argv[2], " ".join(GROUPS[argv[2]])), file=sys.stderr)
    unittest.main(argv=[argv[0]] + GROUPS[argv[2]] + argv[3:], verbosity=1)


class ClassGroups(unittest.TestCase):
    """tools/test-all.sh runs this file by GROUPS: every TestCase class is in exactly one group."""

    def test_every_class_is_in_exactly_one_group(self):
        self.assertEqual(group_problems(GROUPS, testcase_classes()), [])

    def test_a_class_in_no_group_is_named(self):
        groups = {g: [n for n in names if n != "Zones"] for g, names in GROUPS.items()}
        self.assertEqual(group_problems(groups, testcase_classes()),
                         ["Zones is in no group: add it to one in GROUPS"])

    def test_a_class_in_two_groups_and_an_unknown_name_are_named(self):
        groups = dict(GROUPS, extra=["Zones", "NoSuchClass"])
        self.assertEqual(sorted(group_problems(groups, testcase_classes())),
                         ["Zones is in two groups: %s and extra" % next(g for g, n in GROUPS.items() if "Zones" in n),
                          "group extra names NoSuchClass, not a TestCase class of this file"])

    def test_the_classes_are_found_and_the_loops_aliases_are_not(self):
        found = testcase_classes()
        for name in ("Zones", "DarkWake", "WakeNetMmcHost", "ClassGroups"):
            self.assertIn(name, found)
        for name in ("_cls", "_base", "FakeSway", "InputsSway", "OneEvent"):
            self.assertNotIn(name, found)

    def test_the_whole_file_runs_each_class_once(self):
        # The loop above once left _cls and _base behind, and a whole-file run ran those two classes
        # (about 90 s) a second time under the aliases' names.
        me = sys.modules[__name__]
        per_class = sum(unittest.defaultTestLoader.loadTestsFromTestCase(getattr(me, n)).countTestCases()
                        for n in testcase_classes())
        self.assertEqual(unittest.defaultTestLoader.loadTestsFromModule(me).countTestCases(), per_class)


if __name__ == "__main__":
    sys.exit(main(sys.argv))

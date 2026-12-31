"""omarkable-grid's Sleeping page covers the whole output before the panel gets them (the owner,
2026-12-29: "sometimes when it goes to sleep screen it doesn't fully clear the full / previous screen height
so portion of forgot pin button stays"). The resident grid used to map itself as Settings first (built for
the area under the bar, exclusive zone 0) and only then switch to the artwork; now it goes straight to the
full-screen artwork (exclusive zone -1) and writes omarkable-sleep-drawn only once the page it drew fills
the output, in either orientation, which omarkable-display waits for before the full refresh.

During a dark wake (the network woke it) the same page gets two small icons in its top right corner (the
owner, 2026-12-29 23:15: "Let it say sleeping but two icons on top right. One little WOL square icon for wake
on lan. And to the left of it a user / network computer icon to indicate active ssh connection if any"):
`omarkable-grid sleep wol [ssh]` changes only those icons on the page already shown, never rebuilding it,
so the panel gets a small update of the corner, not a new page.

Real GTK 3 offscreen with the grid's own command(), artwork() and sleep_drawn(); gtk-layer-shell stubbed and
recording. Needs PyGObject with GTK 3 (this python's, else Homebrew's); without it prints SKIP and passes.
OMK_GRID=FILE tests another copy (the red run on the old file).
"""
import os
import subprocess
import sys
import tempfile
import types
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
GRID = os.environ.get("OMK_GRID", os.path.join(REPO, "rootfs", "lib", "omarkable_grid.py"))
CLIENT = os.path.join(REPO, "rootfs", "bin", "omarkable-grid")  # the command: its usage and cli_page


def client_cli_page():
    """cli_page of the omarkable-grid command (the per-tap client), run without its command line."""
    import ast
    tree = ast.parse(open(CLIENT, encoding="utf-8").read())
    fn = [n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name == "cli_page"]
    ns = {}
    exec(compile(ast.Module(body=fn, type_ignores=[]), CLIENT, "exec"), ns)
    return ns["cli_page"]


def has_gtk3(py):
    try:
        return subprocess.run([py, "-c", "import gi; gi.require_version('Gtk', '3.0'); from gi.repository import Gtk"],
                              capture_output=True, timeout=60).returncode == 0
    except (OSError, subprocess.TimeoutExpired):
        return False


if not os.environ.get("OMK_SLEEP_PAGE_CHILD"):
    for py in (sys.executable, "/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"):
        if os.path.exists(py) and has_gtk3(py):
            os.environ["OMK_SLEEP_PAGE_CHILD"] = "1"
            os.execv(py, [py] + sys.argv)
    print("SKIP test-sleep-page: no PyGObject with GTK 3 on this host")
    sys.exit(0)

RUN = tempfile.mkdtemp(prefix="omk-sleep-page-")
os.environ["XDG_RUNTIME_DIR"] = RUN

import gi  # noqa: E402

gi.require_version("Gtk", "3.0")
from gi.repository import Gtk  # noqa: E402

ZONES = []


def load_grid():
    ls = types.ModuleType("GtkLayerShell")
    ls.KeyboardMode = types.SimpleNamespace(NONE=0, EXCLUSIVE=1, ON_DEMAND=2)
    ls.set_exclusive_zone = lambda win, z: ZONES.append(z)
    ls.set_keyboard_mode = lambda win, m: None
    req = gi.require_version
    gi.require_version = lambda ns, v: None if ns == "GtkLayerShell" else req(ns, v)
    sys.modules["gi.repository.GtkLayerShell"] = ls
    import gi.repository as repo
    repo.GtkLayerShell = ls
    import importlib.machinery
    import importlib.util
    sys.dont_write_bytecode = True
    loader = importlib.machinery.SourceFileLoader("omkgrid", GRID)
    spec = importlib.util.spec_from_loader("omkgrid", loader)
    m = importlib.util.module_from_spec(spec)
    argv, sys.argv = sys.argv, ["omarkable-grid", "apps"]
    try:
        loader.exec_module(m)
    finally:
        sys.argv = argv
        gi.require_version = req
    return m


M = load_grid()
MARK = os.path.join(RUN, "omarkable-sleep-drawn")


class Alloc:
    def __init__(self, w, h):
        self.w, self.h = w, h

    def get_allocated_width(self):
        return self.w

    def get_allocated_height(self):
        return self.h


class SleepPage(unittest.TestCase):
    def grid(self):
        g = M.Grid.__new__(M.Grid)
        g.win = Gtk.OffscreenWindow()
        g.resident, g.visible, g.page, g.zone, g.keys = True, False, None, None, None
        g.show = lambda *a: self.fail("the sleep page was built as Settings first: %r" % (a,))
        return g

    def setUp(self):
        del ZONES[:]
        if os.path.exists(MARK):
            os.unlink(MARK)

    def test_sleep_maps_the_full_screen_artwork_straight_away(self):
        for msg in ("sleep", "sleep wol"):
            del ZONES[:]
            g = self.grid()
            self.assertTrue(g.command(msg))
            self.assertEqual(g.mode, "sleep")
            self.assertEqual(ZONES, [-1], "the window must never be mapped under the bar (zone 0)")
            self.assertTrue(g.visible)
            self.assertIs(g.win.get_child(), g.page)

    def test_the_drawn_mark_waits_for_a_page_that_fills_the_output(self):
        g = self.grid()
        g.command("sleep")
        for size in ((1234, 925), (925, 1234)):          # Medium landscape and portrait, logical px
            M.output_size = lambda size=size: size
            g.sleep_drawn(Alloc(size[0], size[1] - 40), None)     # the old Settings page: under the bar
            self.assertFalse(os.path.exists(MARK), size)
            g.sleep_drawn(Alloc(*size), None)
            self.assertTrue(os.path.exists(MARK), size)
            os.unlink(MARK)

    def shown_icons(self, g):
        return tuple(n for n in ("ssh", "wol") if g.sleep_icon[n].get_opacity() == 1.0)

    def test_the_corner_icons_change_on_the_same_page(self):
        # WOL only: the square; SSH: both; SSH ends: the square; back to sleep: none. The page stays.
        g = self.grid()
        g.command("sleep")
        page = g.page
        self.assertEqual(self.shown_icons(g), ())
        g.artwork = lambda: self.fail("an icon change rebuilt the whole page")
        for msg, want in (("sleep wol", ("wol",)), ("sleep wol ssh", ("ssh", "wol")), ("sleep wol", ("wol",)),
                          ("sleep", ())):
            self.assertTrue(g.command(msg))
            self.assertIs(g.page, page, msg)
            self.assertIs(g.win.get_child(), page, msg)
            self.assertEqual(self.shown_icons(g), want, msg)

    def test_an_icon_whose_picture_was_not_found_is_looked_up_again(self):
        # (review, low) no omarkable-brand here: the lookup fails, and the next showing tries again
        g = self.grid()
        g.command("sleep wol")
        self.assertFalse(g.sleep_icon["wol"].omk_css)

    def test_a_new_page_can_start_with_its_icons(self):
        g = self.grid()
        g.command("sleep wol ssh")
        self.assertEqual(self.shown_icons(g), ("ssh", "wol"))

    def test_the_icons_sit_in_the_top_right_corner_ssh_left_of_wol(self):
        g = self.grid()
        g.win.set_size_request(1234, 925)
        g.command("sleep wol ssh")
        g.win.show_all()
        while Gtk.events_pending():
            Gtk.main_iteration_do(False)
        wol, ssh = g.sleep_icon["wol"], g.sleep_icon["ssh"]
        (wx, wy), (sx, sy) = wol.translate_coordinates(g.page, 0, 0), ssh.translate_coordinates(g.page, 0, 0)
        wa, sa = wol.get_allocation(), ssh.get_allocation()
        for a in (wa, sa):          # about a status bar glyph: 22 logical px
            self.assertTrue(16 <= a.width <= 28 and a.width == a.height, (a.width, a.height))
        self.assertTrue(1234 - 48 <= wx + wa.width <= 1234 - 8, wx)     # the right edge, a small margin
        self.assertTrue(8 <= wy <= 48, wy)                              # the top edge
        self.assertEqual(sy, wy)
        self.assertLess(sx + sa.width, wx)                              # the user icon left of the square
        self.assertLess(wx - (sx + sa.width), 24)

    def test_sleep_takes_its_icons_and_no_on_lan_page_is_left(self):
        self.assertEqual(client_cli_page()(["sleep"]), "sleep")
        self.assertEqual(client_cli_page()(["sleep", "wol"]), "sleep wol")
        self.assertEqual(client_cli_page()(["sleep", "ssh", "wol"]), "sleep wol ssh")
        self.assertEqual(client_cli_page()(["sleep", "wol", "bogus"]), "sleep wol")
        self.assertIsNone(client_cli_page()(["onlan"]))
        self.assertIsNone(M.artwork_role("onlan", False))
        self.assertFalse(M.takes_keyboard("sleep"))


if __name__ == "__main__":
    unittest.main()

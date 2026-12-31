#!/usr/bin/env python3
"""omarkable-grid's app grid: a vertical drag that starts ON an app tile scrolls the grid, and a tap on a
tile still launches it (the owner, 2026-12-29: \"I should be able to scroll up and down anywhere, even if
I initiate scroll on top of an app icon\").

Real GTK 3 offscreen with the grid's own build_apps() and scrolled(); presses, motions and releases go in
through Gtk.main_do_event on the tile's own input window, so the capture-phase drag gesture and the
button's gesture compete exactly as they do on the tablet. GTK 3's button claims a press the moment it
goes down, which ended the page's drag gesture: a drag from a tile never moved the list.

Needs PyGObject with GTK 3: this python's, else Homebrew's (/opt/homebrew/bin/python3); without either it
prints SKIP and passes. OMK_GRID=FILE tests another copy (the red run on the old file).
"""
import os
import subprocess
import sys
import types
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
GRID = os.environ.get("OMK_GRID", os.path.join(REPO, "rootfs", "lib", "omarkable_grid.py"))


def has_gtk3(py):
    try:
        return subprocess.run([py, "-c", "import gi; gi.require_version('Gtk', '3.0'); from gi.repository import Gtk"],
                              capture_output=True, timeout=60).returncode == 0
    except (OSError, subprocess.TimeoutExpired):
        return False


if not os.environ.get("OMK_GRID_DRAG_CHILD"):
    for py in (sys.executable, "/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"):
        if os.path.exists(py) and has_gtk3(py):
            os.environ["OMK_GRID_DRAG_CHILD"] = "1"
            os.execv(py, [py] + sys.argv)
    print("SKIP test-grid-drag: no PyGObject with GTK 3 on this host")
    sys.exit(0)

import gi  # noqa: E402

gi.require_version("Gtk", "3.0")
gi.require_version("Gdk", "3.0")
from gi.repository import Gdk, GLib, Gtk  # noqa: E402


def load_grid():
    """The grid script as a module, with gtk-layer-shell stubbed (macOS has none; nothing here uses it)."""
    ls = types.ModuleType("GtkLayerShell")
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


def spin(n=50):
    ctx = GLib.MainContext.default()
    for _ in range(n):
        while ctx.pending():
            ctx.iteration(False)


class GridDrag(unittest.TestCase):
    def setUp(self):
        self.launched = []
        g = object.__new__(M.Grid)
        g.conf = {}
        g.mode = "apps"
        g.page = Gtk.Box(orientation=Gtk.Orientation.VERTICAL)
        g.quit = lambda: None
        g.out_scale = lambda: 1.75
        g.launch = lambda a: self.launched.append(a.name)
        apps = [types.SimpleNamespace(glyph="A", name="App %02d" % i, words="app %02d" % i) for i in range(40)]
        M.list_apps = lambda: apps
        g.build_apps(focus=False)
        self.g = g
        self.win = Gtk.OffscreenWindow()
        self.win.set_default_size(1234, 700)
        self.win.add(g.page)
        self.win.show_all()
        spin()
        sw = [w for w in self.walk(g.page) if isinstance(w, Gtk.ScrolledWindow)][0]
        self.adj = sw.get_vadjustment()
        self.assertGreater(self.adj.get_upper() - self.adj.get_page_size(), 300, "the grid must need scrolling")
        self.dev = Gdk.Display.get_default().get_default_seat().get_pointer()
        self.t = 1000

    def tearDown(self):
        self.win.destroy()
        spin()

    @staticmethod
    def walk(w):
        stack = [w]
        while stack:
            x = stack.pop()
            yield x
            if isinstance(x, Gtk.Container):
                stack.extend(x.get_children())

    def tile(self, i):
        return self.g.flow.get_children()[i].get_child()

    def input_window(self, button):
        """The button's own input-only GdkWindow (GTK 3 delivers its presses there), found by geometry."""
        bx, by = button.translate_coordinates(self.win, 0, 0)
        a = button.get_allocation()
        hits = []

        def rec(w, ox, oy):
            for c in w.get_children():
                x, y = c.get_position()
                cx, cy = ox + x, oy + y
                if c.is_input_only() and (cx, cy, c.get_width(), c.get_height()) == (bx, by, a.width, a.height):
                    hits.append(c)
                rec(c, cx, cy)
        rec(self.win.get_window(), 0, 0)
        self.assertEqual(len(hits), 1, "the tile's input window")
        return hits[0]

    def send(self, etype, gw, x, y, state=0):
        self.t += 16
        ev = Gdk.Event.new(etype)
        ev.window = gw
        ev.time = self.t
        ev.x, ev.y = float(x), float(y)
        ev.x_root, ev.y_root = float(x), float(y)
        ev.state = Gdk.ModifierType(state)
        if etype in (Gdk.EventType.BUTTON_PRESS, Gdk.EventType.BUTTON_RELEASE):
            ev.button = 1
        ev.set_device(self.dev)
        ev.set_source_device(self.dev)
        Gtk.main_do_event(ev)
        spin(5)

    def drag(self, i, dys):
        b = self.tile(i)
        gw = self.input_window(b)
        x, y = b.get_allocated_width() / 2, b.get_allocated_height() / 2
        self.send(Gdk.EventType.BUTTON_PRESS, gw, x, y)
        for dy in dys:
            self.send(Gdk.EventType.MOTION_NOTIFY, gw, x, y + dy, Gdk.ModifierType.BUTTON1_MASK)
        self.send(Gdk.EventType.BUTTON_RELEASE, gw, x, y + (dys[-1] if dys else 0), Gdk.ModifierType.BUTTON1_MASK)
        spin()

    def test_drag_that_starts_on_a_tile_scrolls(self):
        self.assertEqual(self.adj.get_value(), 0)
        self.drag(0, [-8, -20, -60, -120, -200])
        self.assertGreater(self.adj.get_value(), 100, "a drag up from a tile moves the list")
        self.assertEqual(self.launched, [], "a drag launches nothing")

    def test_drag_back_down_from_a_tile(self):
        self.adj.set_value(300)
        spin()
        self.drag(12, [10, 40, 100, 160])
        self.assertLess(self.adj.get_value(), 300, "a drag down from a tile scrolls back up")
        self.assertEqual(self.launched, [])

    def test_tap_on_a_tile_launches_it(self):
        self.drag(3, [])
        self.assertEqual(self.launched, ["App 03"])
        self.assertEqual(self.adj.get_value(), 0)

    def test_small_wobble_is_still_a_tap(self):
        self.drag(7, [3, -4, 6])
        self.assertEqual(self.launched, ["App 07"], "under DRAG_START a press stays a tap")
        self.assertEqual(self.adj.get_value(), 0)

    def test_keyboard_activation_still_launches(self):
        self.tile(5).clicked()
        spin()
        self.assertEqual(self.launched, ["App 05"])


if __name__ == "__main__":
    unittest.main(verbosity=2)

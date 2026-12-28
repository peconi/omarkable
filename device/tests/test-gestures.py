#!/usr/bin/python3
"""test-gestures.py: off-device checks of omarkable-gestures' pure logic (rootfs/bin/omarkable-gestures).

  python3 device/tests/test-gestures.py      -> "OK"

- finger and pen edge swipes from each side of the output (top: the Omarchy menu, bottom: the app
  grid, left and right: the workspace before and after, by number), at every rotation of the bridge;
- what is not an edge swipe: a swipe that starts inside the screen, a slow drag, a sideways drift,
  a second finger;
- the two-finger tap (the Window menu) and what is not one (a two-finger scroll, a slow pair);
- long press (right-click) for a finger and for the pen, cancelled by movement, never twice;
- the pen does nothing in the pen apps (Xournal++, KOReader), a finger long press does nothing in
  apps with their own long press, and no gesture acts while the screen is locked or the first-run
  wizard runs;
- the on-screen keyboard shows for a text field only while the Type Folio is detached, and hides
  only what it showed;
- the sway config starts the helper once and the Omarchy menu extension has the Window menu the
  two-finger tap opens;
- the evdev readers: multi-touch protocol B slots and the pen's tip, turned into output positions
  with the bridge's rotation (raw bytes through a pipe);
- auto-rotation waits while the bridge's pen flag ($XDG_RUNTIME_DIR/omarkable-pen.active) is there
  (omarkable-display's decide, the three lines it has for this).
"""
import importlib.machinery
import importlib.util
import json
import os
import re
import sys
import tempfile
import types
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
SRC = os.path.join(REPO, "rootfs", "bin", "omarkable-gestures")
sys.dont_write_bytecode = True  # no __pycache__ next to the script in rootfs/bin
loader = importlib.machinery.SourceFileLoader("omkgestures", SRC)
spec = importlib.util.spec_from_loader("omkgestures", loader)
assert spec is not None
G = importlib.util.module_from_spec(spec)
loader.exec_module(G)

LAND = (239.6, 179.7)   # output size in mm, landscape (bridge rotate 90 or 270)


def swipe(r, pts, t0=0.0, dt=0.02, slot=0, pen=False):
    """Feeds a one-contact path of output-normalized points; returns the actions."""
    out = []
    t = t0
    x, y = pts[0]
    out += r.pen_down(t, x, y) if pen else r.down(t, slot, x, y)
    for x, y in pts[1:]:
        t += dt
        out += r.pen_move(t, x, y) if pen else r.move(t, slot, x, y)
        out += r.tick(t)
    t += dt
    out += r.pen_up(t) if pen else r.up(t, slot)
    return out


def line(a, b, n=12):
    return [(a[0] + (b[0] - a[0]) * i / n, a[1] + (b[1] - a[1]) * i / n) for i in range(n + 1)]


class EdgeSwipes(unittest.TestCase):
    def setUp(self):
        self.r = G.Recognizer(LAND)

    def test_each_edge(self):
        cases = {
            "top": line((0.5, 0.005), (0.5, 0.25)),
            "bottom": line((0.5, 0.995), (0.5, 0.75)),
            "left": line((0.005, 0.5), (0.25, 0.5)),
            "right": line((0.995, 0.5), (0.75, 0.5)),
        }
        for edge, pts in cases.items():
            for pen in (False, True):
                with self.subTest(edge=edge, pen=pen):
                    self.assertEqual(swipe(self.r, pts, pen=pen), [("edge", edge, "pen" if pen else "touch")])

    def test_not_from_the_edge(self):
        self.assertEqual(swipe(self.r, line((0.5, 0.2), (0.5, 0.6))), [])

    def test_down_from_anywhere_on_the_bar(self):
        # The bar is 9.8 mm deep at scale 2 (44 logical px): a swipe down that starts on it, below
        # the 6 mm edge, is the menu gesture too (it removed the widget under the finger before).
        h = LAND[1]
        for pen in (False, True):
            self.assertEqual(swipe(self.r, line((0.1, 8.5 / h), (0.1, 0.3)), pen=pen),
                             [("edge", "top", "pen" if pen else "touch")])
        self.assertEqual(swipe(self.r, line((0.5, 12.0 / h), (0.5, 0.4))), [])  # below the bar
        self.assertAlmostEqual(G.bar_mm(2), 44 * 2 / G.PPMM + 0.5)
        compact = G.Recognizer(LAND, G.bar_mm(1.5))
        self.assertEqual(swipe(compact, line((0.5, 9.0 / h), (0.5, 0.4))), [])  # the bar is 7.3 mm at 1.5
        self.assertEqual(swipe(compact, line((0.5, 7.0 / h), (0.5, 0.4))), [("edge", "top", "touch")])

    def test_too_short(self):
        self.assertEqual(swipe(self.r, line((0.5, 0.005), (0.5, 0.05))), [])  # 8 mm

    def test_too_slow(self):
        self.assertEqual(swipe(self.r, line((0.5, 0.005), (0.5, 0.25)), dt=0.2), [])  # 2.6 s

    def test_sideways_drift(self):
        self.assertEqual(swipe(self.r, line((0.3, 0.005), (0.8, 0.2))), [])

    def test_second_finger_cancels(self):
        r = self.r
        out = r.down(0.0, 0, 0.5, 0.005)
        out += r.down(0.05, 1, 0.7, 0.5)
        for i, (x, y) in enumerate(line((0.5, 0.005), (0.5, 0.25))[1:]):
            out += r.move(0.06 + i * 0.02, 0, x, y)
        out += r.up(0.4, 0) + r.up(0.41, 1)
        self.assertEqual(out, [])


class ScrollStrip(unittest.TestCase):
    """A vertical drag along the right edge scrolls the window under it (one step per 8 mm), for
    finger and pen; the horizontal right-edge swipe still steps the workspace."""
    def setUp(self):
        self.r = G.Recognizer(LAND)

    def test_drag_up_and_down(self):
        h = LAND[1]
        for pen in (False, True):
            out = swipe(self.r, line((0.995, 0.6), (0.995, 0.6 - 48.0 / h)), pen=pen)  # 48 mm up
            self.assertTrue(out and all(a[0] == "scroll" for a in out), out)
            self.assertEqual(sum(a[1] for a in out), 6)
            self.assertEqual({a[4] for a in out}, {"pen" if pen else "touch"})
            out = swipe(self.r, line((0.995, 0.3), (0.995, 0.3 + 20.0 / h)), pen=pen)  # 20 mm down
            self.assertEqual(sum(a[1] for a in out), -2)

    def test_workspace_swipe_is_not_a_scroll(self):
        self.assertEqual(swipe(self.r, line((0.995, 0.5), (0.75, 0.5))), [("edge", "right", "touch")])

    def test_only_at_the_right_edge(self):
        self.assertEqual(swipe(self.r, line((0.9, 0.6), (0.9, 0.3))), [])

    def test_not_over_the_app_grid_or_settings(self):
        # The grid and Settings scroll by themselves and have their scroll column under the close
        # button at the right edge: a drag there must not also send wheel steps (it scrolled twice
        # as far), and a sideways swipe there must not switch the workspace under the overlay.
        for a in (("scroll", 1, 0.99, 0.5, "touch"), ("scroll", -2, 0.99, 0.5, "pen"), ("edge", "right", "touch"),
                  ("edge", "left", "pen")):
            self.assertTrue(G.grid_blocks(a, True), a)
            self.assertFalse(G.grid_blocks(a, False), a)
        for a in (("edge", "top", "touch"), ("edge", "bottom", "pen"), ("twotap", 0.5, 0.5), ("longpress", 0.5, 0.5, "touch")):
            self.assertFalse(G.grid_blocks(a, True), a)
        with open(SRC) as f:
            src = f.read()
        run = src.split("    def run(self, action):", 1)[1].split("\n    def ", 1)[0]
        self.assertLess(run.index("grid_blocks(action, grid_up())"), run.index('if action[0] == "scroll"'))
        self.assertIn('GRID_SHOWN = os.path.join(RUN, "omarkable-grid.shown")', src)

    def test_grid_up_needs_a_running_grid(self):
        with tempfile.TemporaryDirectory() as d:
            f = os.path.join(d, "omarkable-grid.shown")
            self.assertFalse(G.grid_up(f))                  # no file: the grid is hidden
            with open(f, "w") as fh:
                fh.write("%d\n" % os.getpid())
            self.assertTrue(G.grid_up(f))
            with open(f, "w") as fh:
                fh.write("999999999\n")                     # left by a grid that was killed
            self.assertFalse(G.grid_up(f))


class TwoFingerTap(unittest.TestCase):
    def setUp(self):
        self.r = G.Recognizer(LAND)

    def test_tap(self):
        r = self.r
        out = r.down(0.0, 0, 0.40, 0.50) + r.down(0.08, 1, 0.55, 0.52)
        out += r.move(0.12, 0, 0.401, 0.501)
        out += r.up(0.20, 1) + r.up(0.22, 0)
        self.assertEqual(out, [("twotap", 0.40, 0.50)])

    def test_scroll_is_not_a_tap(self):
        r = self.r
        out = r.down(0.0, 0, 0.40, 0.50) + r.down(0.05, 1, 0.55, 0.50)
        out += r.move(0.10, 0, 0.40, 0.60) + r.move(0.10, 1, 0.55, 0.60)
        out += r.up(0.20, 0) + r.up(0.21, 1)
        self.assertEqual(out, [])

    def test_slow_pair_is_not_a_tap(self):
        r = self.r
        out = r.down(0.0, 0, 0.40, 0.50) + r.down(0.5, 1, 0.55, 0.50)
        out += r.up(0.7, 0) + r.up(0.71, 1)
        self.assertEqual(out, [])


class LongPress(unittest.TestCase):
    def setUp(self):
        self.r = G.Recognizer(LAND)

    def test_finger(self):
        # The right-click comes with the lift: while a touch is down, sway gives a pointer button no
        # target (seen on the tablet: the probe under the finger got no button press).
        r = self.r
        out = r.down(0.0, 0, 0.30, 0.40)
        out += r.tick(0.3)
        self.assertEqual(out, [])
        out += r.move(0.4, 0, 0.301, 0.401) + r.tick(0.65)
        self.assertEqual(out, [])
        self.assertEqual(r.next_deadline(0.7), None, "held: nothing more to wait for")
        out += r.tick(1.5) + r.up(1.6, 0)
        self.assertEqual(out, [("longpress", 0.30, 0.40, "touch")])
        self.assertEqual(r.next_deadline(1.7), None)

    def test_short_press_is_a_tap(self):
        r = self.r
        out = r.down(0.0, 0, 0.30, 0.40) + r.tick(0.3) + r.up(0.35, 0)
        self.assertEqual(out, [])

    def test_movement_cancels(self):
        r = self.r
        out = r.down(0.0, 0, 0.30, 0.40) + r.move(0.2, 0, 0.33, 0.40) + r.tick(0.9) + r.up(1.0, 0)
        self.assertEqual(out, [])

    def test_not_in_an_edge_zone(self):
        r = self.r
        out = r.down(0.0, 0, 0.5, 0.005) + r.tick(1.0) + r.up(1.1, 0)
        self.assertEqual(out, [])

    def test_pen(self):
        r = self.r
        out = r.pen_down(0.0, 0.6, 0.6) + r.tick(0.5)
        self.assertEqual(out, [])
        self.assertAlmostEqual(r.next_deadline(0.5), G.PEN_HOLD_S - 0.5, places=3)
        out += r.tick(G.PEN_HOLD_S + 0.01)
        self.assertEqual(out, [])
        out += r.pen_up(1.5)
        self.assertEqual(out, [("longpress", 0.6, 0.6, "pen")])

    def test_pen_stroke_is_not_a_long_press(self):
        out = swipe(self.r, line((0.3, 0.3), (0.6, 0.6), 60), dt=0.02, pen=True)
        self.assertEqual(out, [])


class Rotation(unittest.TestCase):
    def test_device_to_output(self):
        # The digitizers report in the portrait panel's orientation (x across the short side). With
        # the bridge at rotate 90 (Type Folio landscape), the output's top edge is the panel's right
        # edge (device x near its maximum), its left edge is the panel's top (device y near 0).
        self.assertEqual(G.to_output(90, 1.0, 0.5), (0.5, 0.0))
        self.assertEqual(G.to_output(90, 0.5, 0.0), (0.0, 0.5))
        self.assertEqual(G.to_output(0, 0.25, 0.75), (0.25, 0.75))
        self.assertEqual(G.to_output(180, 0.25, 0.75), (0.75, 0.25))
        self.assertEqual(G.to_output(270, 0.0, 0.5), (0.5, 0.0))

    def test_matrices_match_the_session(self):
        # The same matrices as omarkable-session-conf's derived calibration matrices.
        with open(os.path.join(REPO, "rootfs", "libexec", "omarkable-session-conf")) as f:
            conf = f.read()
        for rot, m in G.MATRIX.items():
            want = " ".join("%g" % v for v in m)
            self.assertRegex(conf, r"\b%d\) derived=\"%s\"" % (rot, re.escape(want)))

    def test_mm(self):
        self.assertEqual(G.output_mm(90), LAND)
        self.assertEqual(G.output_mm(0), (LAND[1], LAND[0]))


class Policy(unittest.TestCase):
    def test_pen_apps(self):
        for app in ("com.github.xournalpp.xournalpp", "xournalpp", "rocks.koreader.KOReader", "koreader"):
            self.assertFalse(G.allowed(("longpress", 0.5, 0.5, "pen"), app, "default", False), app)
            self.assertFalse(G.allowed(("edge", "left", "pen"), app, "default", False), app)
            self.assertTrue(G.allowed(("edge", "left", "touch"), app, "default", False), app)
        self.assertTrue(G.allowed(("longpress", 0.5, 0.5, "pen"), "foot", "default", False))

    def test_own_long_press(self):
        for app in ("brave-browser", "chromium", "com.github.xournalpp.xournalpp", "rocks.koreader.KOReader"):
            self.assertFalse(G.allowed(("longpress", 0.5, 0.5, "touch"), app, "default", False), app)
        self.assertTrue(G.allowed(("longpress", 0.5, 0.5, "touch"), "org.gnome.Nautilus", "default", False))

    def test_locked(self):
        for a in (("edge", "top", "touch"), ("twotap", 0.5, 0.5), ("longpress", 0.5, 0.5, "touch")):
            self.assertFalse(G.allowed(a, "foot", "default", True))
            self.assertFalse(G.allowed(a, "foot", "omarkable-locked", False))

    def test_commands(self):
        self.assertEqual(G.command(("edge", "top", "touch")), ["omarkable-bar", "menu", "root"])
        self.assertEqual(G.command(("edge", "bottom", "pen")), ["omarkable-grid", "apps"])
        # Side edges step by workspace number (sway drops an empty workspace once it loses focus, so
        # prev_on_output from 2 found no 1 on the tablet), within the bar's 1 to 5.
        self.assertEqual(G.command(("edge", "left", "touch"), 2), ["swaymsg", "workspace", "number", "1"])
        self.assertEqual(G.command(("edge", "left", "touch"), 1), ["swaymsg", "workspace", "number", "1"])
        self.assertEqual(G.command(("edge", "right", "touch"), 1), ["swaymsg", "workspace", "number", "2"])
        self.assertEqual(G.command(("edge", "right", "pen"), 5), ["swaymsg", "workspace", "number", "5"])
        self.assertEqual(G.command(("edge", "right", "touch"), 7), ["swaymsg", "workspace", "number", "7"])
        self.assertEqual(G.command(("twotap", 0.5, 0.5)), ["omarkable-bar", "menu", "window"])
        self.assertIsNone(G.command(("longpress", 0.5, 0.5, "touch")))  # the virtual pointer clicks

    def test_lock_in_tree(self):
        tree = {"nodes": [{"nodes": [{"app_id": "foot", "focused": True}]},
                          {"floating_nodes": [{"app_id": "omarkable-lock", "visible": True}]}]}
        self.assertTrue(G.lock_shown(tree))
        self.assertEqual(G.focused_app(tree), "foot")
        self.assertFalse(G.lock_shown({"nodes": [{"app_id": "foot"}]}))


class Keyboard(unittest.TestCase):
    def test_decision(self):
        o = G.Osk()
        self.assertEqual(o.text_field(True, keyboard=False), "show")
        self.assertEqual(o.text_field(True, keyboard=False), None)   # already shown
        self.assertEqual(o.text_field(False, keyboard=False), "hide")
        self.assertEqual(o.text_field(True, keyboard=True), None)    # the folio is attached
        self.assertEqual(o.text_field(False, keyboard=True), None)   # nothing to hide: not ours
        self.assertEqual(o.text_field(True, keyboard=False), "show")
        self.assertEqual(o.keyboard_attached(), "hide")              # folio attached: ours goes
        self.assertEqual(o.text_field(False, keyboard=True), None)

    def test_never_over_the_lock_screen(self):
        # Seen on the tablet (2026-12-27): with the Type Folio folded away, the PIN lock (a terminal,
        # so a text field) got the on-screen keyboard, which covered 7, 8, 9, 0, Delete and Forgot PIN?
        # The PIN lock has its own number pad: no keyboard while it is up, and one we showed goes.
        o = G.Osk()
        self.assertEqual(o.text_field(True, keyboard=False, locked=True), None)
        self.assertEqual(o.text_field(False, keyboard=False, locked=True), None)  # nothing of ours to hide
        self.assertEqual(o.text_field(True, keyboard=False), "show")              # a text field, unlocked
        self.assertEqual(o.text_field(True, keyboard=False, locked=True), "hide")  # the lock comes up
        self.assertEqual(o.text_field(True, keyboard=False, locked=True), None)
        self.assertEqual(o.text_field(True, keyboard=False), "show")              # unlocked again
        # the daemon asks sway whether the lock is up before it decides
        with open(os.path.join(REPO, "rootfs", "bin", "omarkable-gestures"), encoding="utf-8") as f:
            src = f.read()
        body = src.split("    def text_field(self, active):", 1)[1].split("\n    def ", 1)[0]
        self.assertIn("locked=self.pin_lock_up()", body)
        up = src.split("    def pin_lock_up(self):", 1)[1].split("\n    def ", 1)[0]
        self.assertIn("if not lock_shown(tree):", up)
        # a passphrase lock has no number pad: the keyboard stays its way to type
        self.assertIn('["omarkable-firstrun-ui", "status"]', up)
        self.assertIn('return p.stdout.strip() == "pin"', up)

    def test_off(self):
        o = G.Osk(auto=False)
        self.assertEqual(o.text_field(True, keyboard=False), None)


class Config(unittest.TestCase):
    def test_sway_starts_it(self):
        with open(os.path.join(REPO, "rootfs", "config", "sway", "config")) as f:
            conf = f.read()
        self.assertEqual(len(re.findall(r"^exec omarkable-gestures\b", conf, re.M)), 1)

    def test_window_menu(self):
        with open(os.path.join(REPO, "rootfs", "config", "omarchy", "extensions", "omarchy-menu.jsonc")) as f:
            raw = f.read()
        text = "\n".join(re.sub(r"^\s*//.*$", "", l) for l in raw.splitlines())
        menu = json.loads(re.sub(r",(\s*})", r"\1", text))
        self.assertIn("window", menu)
        actions = {k: v.get("action", "") for k, v in menu.items() if k.startswith("window.")}
        for want in ("swaymsg kill", "swaymsg fullscreen toggle", "swaymsg floating toggle", "omarkable-osk toggle"):
            self.assertIn(want, actions.values(), want)
        for n in range(1, 6):
            self.assertIn("swaymsg move container to workspace number %d, workspace number %d" % (n, n),
                          actions.values())


class EvdevParsing(unittest.TestCase):
    """Raw input_event records (as the digitizer nodes deliver them) through the daemon's readers."""

    def reader(self):
        d = G.Daemon.__new__(G.Daemon)
        d.rotate = 90
        d.rec = G.Recognizer(G.output_mm(90))
        d.slot, d.slots = 0, {}
        d.pen_state = [0, 0, 0, False]
        d.trange, d.prange = [2064, 2832], [11180, 15340]
        d.check_rotation = lambda: None
        r, w = os.pipe()
        os.set_blocking(r, False)
        self.addCleanup(os.close, r)
        self.addCleanup(os.close, w)
        return d, r, w

    @staticmethod
    def put(w, events):
        os.write(w, b"".join(G.EVENT.pack(0, 0, t, c, v) for t, c, v in events))

    def test_touch_bottom_edge_at_rotate_90(self):
        d, r, w = self.reader()
        d.touch = r
        # Output bottom edge, middle: device x near 0 (output y = 1 - x), device y half way.
        ev = [(3, G.ABS_MT_SLOT, 0), (3, G.ABS_MT_ID, 7), (3, G.ABS_MT_X, 4), (3, G.ABS_MT_Y, 1416), (0, 0, 0)]
        for x in range(100, 900, 100):
            ev += [(3, G.ABS_MT_X, x), (0, 0, 0)]
        ev += [(3, G.ABS_MT_ID, -1), (0, 0, 0)]
        self.put(w, ev)
        self.assertEqual(d.touch_events(), [("edge", "bottom", "touch")])

    def test_starts_from_the_device_state(self):
        # The kernel drops a value equal to the slot's last one: a reader started late must begin
        # from the device's state (EVIOCGMTSLOTS), or a finger at the last finger's x reads as 0.
        d, r, w = self.reader()
        d.touch = r
        d.slots = {0: [-1, 4, 0, False, -1]}   # the last finger in slot 0 left at x = 4
        ev = [(3, G.ABS_MT_SLOT, 0), (3, G.ABS_MT_ID, 9), (3, G.ABS_MT_Y, 1416), (0, 0, 0)]  # x = 4: no event
        for x in range(100, 900, 100):
            ev += [(3, G.ABS_MT_X, x), (0, 0, 0)]
        ev += [(3, G.ABS_MT_ID, -1), (0, 0, 0)]
        self.put(w, ev)
        self.assertEqual(d.touch_events(), [("edge", "bottom", "touch")])

    def test_two_slots(self):
        d, r, w = self.reader()
        d.touch = r
        self.put(w, [(3, G.ABS_MT_SLOT, 0), (3, G.ABS_MT_ID, 1), (3, G.ABS_MT_X, 1000), (3, G.ABS_MT_Y, 1000), (0, 0, 0),
                     (3, G.ABS_MT_SLOT, 1), (3, G.ABS_MT_ID, 2), (3, G.ABS_MT_X, 1200), (3, G.ABS_MT_Y, 1300), (0, 0, 0),
                     (3, G.ABS_MT_ID, -1), (0, 0, 0), (3, G.ABS_MT_SLOT, 0), (3, G.ABS_MT_ID, -1), (0, 0, 0)])
        acts = d.touch_events()
        self.assertEqual(len(acts), 1)
        self.assertEqual(acts[0][0], "twotap")
        self.assertAlmostEqual(acts[0][1], 1000 / 2832, places=4)    # output x = device y
        self.assertAlmostEqual(acts[0][2], 1 - 1000 / 2064, places=4)  # output y = 1 - device x

    def test_pen_left_edge(self):
        d, r, w = self.reader()
        d.pen = r
        # Output left edge: device y near 0; swipe right = device y grows. Output y 0.5 = device x half.
        ev = [(1, 0x140, 1), (3, G.ABS_X, 5590), (3, G.ABS_Y, 20), (0, 0, 0), (1, G.BTN_TOUCH, 1), (0, 0, 0)]
        for y in range(500, 5000, 500):
            ev += [(3, G.ABS_Y, y), (0, 0, 0)]
        ev += [(1, G.BTN_TOUCH, 0), (0, 0, 0), (1, 0x140, 0), (0, 0, 0)]
        self.put(w, ev)
        self.assertEqual(d.pen_events(), [("edge", "left", "pen")])


class RotationHold(unittest.TestCase):
    def test_pen_holds_rotation(self):
        src = os.path.join(REPO, "rootfs", "bin", "omarkable-display")
        ld = importlib.machinery.SourceFileLoader("omkdisplay", src)
        D = importlib.util.module_from_spec(importlib.util.spec_from_loader("omkdisplay", ld))
        ld.exec_module(D)
        with tempfile.TemporaryDirectory() as run:
            saved, D.RUN = D.RUN, run
            os.environ["OMK_DISPLAY_LOG"] = os.path.join(run, "display.log")
            D.LOG = os.environ["OMK_DISPLAY_LOG"]
            try:
                calls = []
                fake = types.SimpleNamespace(conf=dict(D.DEFAULTS), keyboard=False, fake=None, sensor="portrait",
                                             orient="landscape", write_state=lambda: None,
                                             later=lambda name, delay, fn: calls.append(("later", name)),
                                             apply_orientation=lambda o: calls.append(("turn", o)))
                flag = os.path.join(run, "omarkable-pen.active")
                with open(flag, "w") as f:
                    f.write("1\n")
                D.Daemon.decide(fake, "sensor")
                self.assertEqual(calls, [("later", "decide")], "the pen is writing: no turn yet")
                os.unlink(flag)
                del calls[:]
                D.Daemon.decide(fake, "sensor")
                self.assertEqual(calls, [("turn", "portrait")], "pen gone: the turn happens")
            finally:
                D.RUN = saved


if __name__ == "__main__":
    unittest.main(verbosity=1)

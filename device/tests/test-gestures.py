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
- Super + finger drag: the touch screen taken (EVIOCGRAB) only while a Super key is held and no
  finger is down, the first finger driving the virtual pointer's left button (sway's floating move and
  tiling drag, as for Super + pen) and no gesture; without Super, with the pen near, with palm
  rejection On or a finger already down, nothing changes; the chord marker for `palm next`;
- a palm that lifts while Super has the touch screen is released for libinput afterwards (class
  PalmLift: a fake kernel and libevdev's slot rule), never a slot that is down again;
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

    def test_folio_own_long_press_only_with_its_touch_menu(self):
        """Files (Folio) opens its own menu on a finger hold only with omacom/folio#660 (omarkable's
        temporary rebuild, or upstream's build once it carries the fix); omarkable-folio-patch's
        state says so (touch_menu=yes). Without it the daemon's right-click is the only hold menu."""
        lp = ("longpress", 0.5, 0.5, "touch")
        old = G.FOLIO_PATCH_STATE
        with tempfile.TemporaryDirectory() as d:
            st = os.path.join(d, "state")
            G.FOLIO_PATCH_STATE = st
            try:
                self.assertTrue(G.allowed(lp, "folio", "default", False))   # no state file
                with open(st, "w") as f:
                    f.write("state=dropped\ninstalled=0.8.8-1\ntouch_menu=no\n")
                self.assertTrue(G.allowed(lp, "folio", "default", False))
                with open(st, "w") as f:
                    f.write("state=active\ninstalled=0.8.7-1.1\ntouch_menu=yes\n")
                for app in ("folio", "org.omarchy.folio"):
                    self.assertFalse(G.allowed(lp, app, "default", False), app)
                self.assertTrue(G.allowed(("longpress", 0.5, 0.5, "pen"), "folio", "default", False))
                self.assertTrue(G.allowed(lp, "org.gnome.Nautilus", "default", False))
                self.assertTrue(G.allowed(lp, "foot", "default", False))
            finally:
                G.FOLIO_PATCH_STATE = old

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


class FakePointer:
    """Records what the daemon sends through its wlr virtual pointer."""

    def __init__(self, calls):
        self.calls = calls

    def motion(self, x, y, w, h):
        self.calls.append(("motion", round(x), round(y), w, h))

    def button(self, button, pressed):
        self.calls.append(("button", button, pressed))

    def click(self, *a, **k):
        self.calls.append(("click",))

    def scroll(self, *a, **k):
        self.calls.append(("scroll",))


class FakeDevices:
    """Fake evdev streams for the keyboard, touch screen and pen, through a daemon built without
    devices (pipes for the nodes, a recording virtual pointer, a recorded grab)."""

    W, H = 1000, 750
    KEY_LEFTALT, KEY_CAPSLOCK, KEY_LEFTMETA, KEY_RIGHTMETA = 56, 58, 125, 126
    BTN_LEFT = 0x110

    def setUp(self):
        import shutil
        self.tmp = tempfile.mkdtemp(prefix="omk-supermove-")
        self.addCleanup(shutil.rmtree, self.tmp, True)
        for name, val in (("STATE_CONF", "session.conf"), ("DISPLAY_STATE", "display.json"),
                          ("CHORD", "omarkable-super.chord"), ("LOG", "gestures.log")):
            self.addCleanup(setattr, G, name, getattr(G, name))
            setattr(G, name, os.path.join(self.tmp, val))

    def daemon(self, conf="", palm="auto"):
        with open(G.STATE_CONF, "w") as f:
            f.write(conf)
        with open(G.DISPLAY_STATE, "w") as f:
            json.dump({"palm": palm}, f)
        d = G.Daemon.__new__(G.Daemon)
        d.rotate = 90
        d.rec = G.Recognizer(G.output_mm(90))
        d.slot, d.slots = 0, {}
        d.pen_state = [0, 0, 0, False]
        d.trange, d.prange = [2064, 2832], [11180, 15340]
        d.check_rotation = lambda: None
        d.dry = False
        self.calls = []
        d.grab_touch = lambda on: self.calls.append(("grab", on)) or True
        d.pointer = FakePointer(self.calls)
        d.output_size = lambda: (self.W, self.H)
        self.fds = {}
        for name in ("touch", "pen", "kbd"):
            r, w = os.pipe()
            os.set_blocking(r, False)
            self.addCleanup(os.close, r)
            self.addCleanup(os.close, w)
            self.fds[name] = (r, w)
        d.touch, d.pen = self.fds["touch"][0], self.fds["pen"][0]
        d.kbd = {self.fds["kbd"][0]: set()}
        return d

    def put(self, name, events):
        os.write(self.fds[name][1], b"".join(G.EVENT.pack(0, 0, t, c, v) for t, c, v in events))

    def key(self, d, code, val):
        self.put("kbd", [(1, code, val), (0, 0, 0)])
        d.keyboard_events(self.fds["kbd"][0])

    def finger(self, d, pts, slot=0, tid=5, down=True, lift=True):
        """A contact through the touch reader: device (x, y) points; returns the gesture actions."""
        ev = [(3, G.ABS_MT_SLOT, slot)]
        if down:
            ev += [(3, G.ABS_MT_ID, tid), (3, G.ABS_MT_X, pts[0][0]), (3, G.ABS_MT_Y, pts[0][1]), (0, 0, 0)]
            pts = pts[1:]
        for x, y in pts:
            ev += [(3, G.ABS_MT_X, x), (3, G.ABS_MT_Y, y), (0, 0, 0)]
        if lift:
            ev += [(3, G.ABS_MT_ID, -1), (0, 0, 0)]
        self.put("touch", ev)
        return d.touch_events()

    def pointer_calls(self):
        return [c for c in self.calls if c[0] != "grab"]

    def chord(self):
        try:
            with open(G.CHORD) as f:
                return f.read().split()[0]
        except (OSError, IndexError):
            return None

    # A drag from the output's bottom edge upward (device x grows = output y shrinks), mid-width.
    EDGE_DRAG = [(4, 1416)] + [(x, 1416) for x in range(100, 900, 100)]


class SuperMove(FakeDevices, unittest.TestCase):
    """Super + finger drag moves a window like Super + pen (the owner, 2026-12-28: "is there a reason
    why I can't hold super key and move a window with my finger, but can hold super and move it with a
    pen?"). sway 1.12 checks the floating modifier for the pen's tip (seatop_default.c,
    handle_tablet_tool_tip) but hands a touch straight to any app that takes touch (handle_touch_down,
    no modifier check), so the daemon takes the touch screen (EVIOCGRAB) while Super is held and drives
    its virtual pointer's left button with the finger: sway's own floating_modifier move and tiling
    drag run, and the app gets no touch. Fake evdev streams for the keyboard, touch screen and pen."""

    def test_super_keys_follow_the_keyboard_settings(self):
        # omarkable-keyboard's mapping: pc + meta needs no option, mac and pc + alt swap Left Alt
        # and Left Win (the reMarkable key stays Super_R), pc + capslock adds caps:super.
        self.assertEqual(G.super_keys({}), {self.KEY_LEFTMETA, self.KEY_RIGHTMETA})
        self.assertEqual(G.super_keys({"OMK_CMD_STYLE": "mac"}), {self.KEY_LEFTALT, self.KEY_RIGHTMETA})
        self.assertEqual(G.super_keys({"OMK_CMD_STYLE": "pc", "OMK_MOD_KEY": "alt"}), {self.KEY_LEFTALT, self.KEY_RIGHTMETA})
        self.assertEqual(G.super_keys({"OMK_MOD_KEY": "capslock"}), {self.KEY_LEFTMETA, self.KEY_RIGHTMETA, self.KEY_CAPSLOCK})
        self.assertEqual(G.super_keys({"OMK_CMD_STYLE": "mac", "OMK_MOD_KEY": "capslock"}), {self.KEY_LEFTALT, self.KEY_RIGHTMETA})

    def test_without_super_a_finger_stays_exactly_as_today(self):
        d = self.daemon()
        self.assertEqual(self.finger(d, self.EDGE_DRAG), [("edge", "bottom", "touch")])
        self.assertEqual(self.calls, [], "no grab, no pointer")
        self.assertIsNone(self.chord())

    def test_super_finger_drag_drives_the_pointer_and_the_app_gets_no_touch(self):
        d = self.daemon()
        self.key(d, self.KEY_RIGHTMETA, 1)
        self.assertEqual(self.calls, [("grab", True)], "Super held: the touch screen is taken before any finger")
        acts = self.finger(d, [(1032, 1416), (1032, 1700), (1032, 2000)])
        self.assertEqual(acts, [], "the finger is the pointer's, not a gesture's")
        W, H = self.W, self.H
        self.assertEqual(self.pointer_calls(), [
            ("motion", 500, 375, W, H), ("button", self.BTN_LEFT, 1),
            ("motion", 600, 375, W, H), ("motion", 706, 375, W, H),
            ("button", self.BTN_LEFT, 0)])
        self.assertEqual(self.chord(), "held")
        self.key(d, self.KEY_RIGHTMETA, 0)
        self.assertEqual(self.calls[-1], ("grab", False), "Super up and no finger: the touch screen is given back")
        self.assertEqual(self.chord(), "released")
        # Back to today's behavior once Super is up.
        del self.calls[:]
        self.assertEqual(self.finger(d, self.EDGE_DRAG), [("edge", "bottom", "touch")])
        self.assertEqual(self.calls, [])

    def test_the_same_edge_drag_with_super_is_a_move_not_a_gesture(self):
        d = self.daemon()
        self.key(d, self.KEY_RIGHTMETA, 1)
        self.assertEqual(self.finger(d, self.EDGE_DRAG), [])
        self.assertEqual([c[:2] for c in self.pointer_calls() if c[0] == "button"],
                         [("button", self.BTN_LEFT), ("button", self.BTN_LEFT)])

    def test_super_alone_marks_no_chord_and_repeats_change_nothing(self):
        d = self.daemon()
        self.key(d, self.KEY_RIGHTMETA, 1)
        self.key(d, self.KEY_RIGHTMETA, 2)   # auto-repeat
        self.key(d, self.KEY_RIGHTMETA, 0)
        self.assertEqual(self.calls, [("grab", True), ("grab", False)])
        self.assertIsNone(self.chord(), "a lone Super tap stays the palm rejection switch")

    def test_mac_style_left_alt_is_super(self):
        d = self.daemon("OMK_CMD_STYLE=mac\n")
        self.key(d, self.KEY_LEFTMETA, 1)    # Alt in mac style
        self.assertEqual(self.calls, [])
        self.key(d, self.KEY_LEFTMETA, 0)
        self.key(d, self.KEY_LEFTALT, 1)
        self.assertEqual(self.calls, [("grab", True)])

    def test_pen_near_is_a_palm(self):
        d = self.daemon()
        self.key(d, self.KEY_RIGHTMETA, 1)
        self.put("pen", [(1, 0x140, 1), (0, 0, 0)])   # BTN_TOOL_PEN: the pen hovers
        d.pen_events()
        self.assertEqual(self.finger(d, [(1032, 1416), (1032, 1700)]), [])
        self.assertEqual(self.pointer_calls(), [], "a touch while the pen is near stays rejected")
        self.put("pen", [(1, 0x140, 0), (0, 0, 0)])
        d.pen_events()
        self.finger(d, [(1032, 1416), (1032, 1700)])
        self.assertEqual(len([c for c in self.pointer_calls() if c[0] == "button"]), 2)

    def test_palm_rejection_on_takes_nothing(self):
        d = self.daemon(palm="on")
        self.key(d, self.KEY_RIGHTMETA, 1)
        self.assertEqual(self.finger(d, [(1032, 1416), (1032, 1700)]), [])
        self.assertEqual(self.calls, [], "touch is off: no grab, no pointer")

    def test_a_finger_already_down_keeps_its_touch(self):
        d = self.daemon()
        self.finger(d, [(1032, 1416)], tid=3, lift=False)
        self.key(d, self.KEY_RIGHTMETA, 1)
        self.assertEqual(self.calls, [], "never grab under a finger the apps already have")
        self.finger(d, [(1032, 1500)], tid=3, down=False)
        self.assertEqual(self.calls, [("grab", True)], "taken once the screen is free")

    def test_second_finger_and_super_released_mid_drag(self):
        d = self.daemon()
        self.key(d, self.KEY_RIGHTMETA, 1)
        self.finger(d, [(1032, 1416), (1032, 1700)], lift=False)
        self.finger(d, [(500, 500), (600, 600)], slot=1, tid=6)       # a second finger: ignored
        self.key(d, self.KEY_RIGHTMETA, 0)
        self.assertNotIn(("grab", False), self.calls, "the drag goes on until the finger lifts")
        self.assertEqual(self.finger(d, [(1032, 2000)], slot=0, down=False), [])
        W, H = self.W, self.H
        self.assertEqual(self.pointer_calls(), [
            ("motion", 500, 375, W, H), ("button", self.BTN_LEFT, 1), ("motion", 600, 375, W, H),
            ("motion", 706, 375, W, H), ("button", self.BTN_LEFT, 0)])
        self.assertEqual(self.calls[-1], ("grab", False))
        self.assertEqual(self.chord(), "released")

    def test_super_pen_tip_is_a_chord_too(self):
        # sway runs the lone reMarkable key's --release binding (palm next) after Super + pen too: a
        # pointer or tool button between the press and the release does not cancel it.
        d = self.daemon()
        self.key(d, self.KEY_RIGHTMETA, 1)
        self.put("pen", [(1, 0x140, 1), (3, G.ABS_X, 5590), (3, G.ABS_Y, 7000), (0, 0, 0), (1, G.BTN_TOUCH, 1), (0, 0, 0)])
        d.pen_events()
        self.assertEqual(self.chord(), "held")
        self.assertEqual(self.pointer_calls(), [], "the pen goes through sway as it does today")

    def test_pointer_wire_format(self):
        sent = []
        p = G.Pointer.__new__(G.Pointer)
        p.wl = types.SimpleNamespace(send=lambda obj, op, payload=b"": sent.append((obj, op, payload)))
        p.obj = 9
        p.motion(500, 375, 1000, 750)
        p.button(self.BTN_LEFT, 1)
        p.button(self.BTN_LEFT, 0)
        self.assertEqual([(o, op) for o, op, _ in sent], [(9, 1), (9, 4), (9, 2), (9, 4), (9, 2), (9, 4)])
        self.assertEqual(G.struct.unpack("<IIIII", sent[0][2])[1:], (500, 375, 1000, 750))
        self.assertEqual(G.struct.unpack("<III", sent[2][2])[1:], (self.BTN_LEFT, 1))
        self.assertEqual(G.struct.unpack("<III", sent[4][2])[1:], (self.BTN_LEFT, 0))

    def test_sway_moves_windows_with_super(self):
        with open(os.path.join(REPO, "rootfs/config/sway/config")) as f:
            cfg = f.read()
        self.assertRegex(cfg, r"(?m)^floating_modifier \$mod normal$")
        self.assertNotRegex(cfg, r"(?m)^tiling_drag disable")


class PalmContacts(FakeDevices, unittest.TestCase):
    """The Paper Pro digitizer reports a resting hand as ABS_MT_TOOL_TYPE MT_TOOL_PALM (2), and the
    kernel keeps each slot's last tool type until a new value arrives. libinput drops such contacts
    for the apps; the daemon reads the node itself, so it must drop them too: a palm never swipes,
    scrolls, taps or long-presses and never becomes the Super + finger pointer, and a contact that
    turns palm ends its gesture (a live Super move lets go of the button)."""

    TOOL_TYPE, FINGER, PALM = 0x37, 0, 2

    def touch(self, d, pts, slot=0, tid=5, tool=None, lift=True):
        """A new contact whose first frame carries a tool type (as the digitizer sends one)."""
        ev = [(3, G.ABS_MT_SLOT, slot)]
        if tool is not None:
            ev.append((3, self.TOOL_TYPE, tool))
        ev += [(3, G.ABS_MT_ID, tid), (3, G.ABS_MT_X, pts[0][0]), (3, G.ABS_MT_Y, pts[0][1]), (0, 0, 0)]
        for x, y in pts[1:]:
            ev += [(3, G.ABS_MT_X, x), (3, G.ABS_MT_Y, y), (0, 0, 0)]
        if lift:
            ev += [(3, G.ABS_MT_ID, -1), (0, 0, 0)]
        self.put("touch", ev)
        return d.touch_events()

    def turn_palm(self, d, slot=0, at=None):
        ev = [(3, G.ABS_MT_SLOT, slot), (3, self.TOOL_TYPE, self.PALM)]
        if at:
            ev += [(3, G.ABS_MT_X, at[0]), (3, G.ABS_MT_Y, at[1])]
        self.put("touch", ev + [(0, 0, 0)])
        return d.touch_events()

    def buttons(self):
        return [c[2] for c in self.pointer_calls() if c[0] == "button"]

    def test_a_palm_does_not_swipe_and_a_finger_still_does(self):
        d = self.daemon()
        self.assertEqual(self.touch(d, self.EDGE_DRAG, tool=self.PALM), [], "a palm-typed edge drag is no swipe")
        self.assertEqual(self.touch(d, self.EDGE_DRAG, tool=self.FINGER), [("edge", "bottom", "touch")],
                         "a finger in the same slot (the digitizer says finger) still swipes")
        self.assertEqual(self.calls, [])

    def test_the_tool_type_stays_with_the_slot(self):
        # The kernel sends a tool type only when it changes: a contact with no tool type event in a
        # slot that last said palm is a palm still.
        d = self.daemon()
        self.touch(d, [(1032, 1416)], tool=self.PALM)
        self.assertEqual(self.touch(d, self.EDGE_DRAG, tid=6), [], "the slot still says palm")
        self.assertEqual(self.touch(d, self.EDGE_DRAG, slot=1, tid=7), [("edge", "bottom", "touch")],
                         "another slot never said palm")

    def test_a_resting_palm_is_no_second_finger(self):
        d = self.daemon()
        self.touch(d, [(500, 2600)], slot=1, tid=4, tool=self.PALM, lift=False)  # the hand rests
        self.assertEqual(self.touch(d, self.EDGE_DRAG, tool=self.FINGER), [("edge", "bottom", "touch")])
        self.put("touch", [(3, G.ABS_MT_SLOT, 1), (3, G.ABS_MT_ID, -1), (0, 0, 0)])
        self.assertEqual(d.touch_events(), [], "the palm's lift is nothing either")

    def test_two_palms_are_no_two_finger_tap(self):
        d = self.daemon()
        self.put("touch", [(3, G.ABS_MT_SLOT, 0), (3, self.TOOL_TYPE, self.PALM), (3, G.ABS_MT_ID, 1),
                           (3, G.ABS_MT_X, 1000), (3, G.ABS_MT_Y, 1000), (0, 0, 0),
                           (3, G.ABS_MT_SLOT, 1), (3, self.TOOL_TYPE, self.PALM), (3, G.ABS_MT_ID, 2),
                           (3, G.ABS_MT_X, 1200), (3, G.ABS_MT_Y, 1300), (0, 0, 0),
                           (3, G.ABS_MT_ID, -1), (0, 0, 0), (3, G.ABS_MT_SLOT, 0), (3, G.ABS_MT_ID, -1), (0, 0, 0)])
        self.assertEqual(d.touch_events(), [])

    def test_a_finger_that_turns_palm_mid_swipe_cancels_it(self):
        d = self.daemon()
        self.touch(d, self.EDGE_DRAG[:4], tool=self.FINGER, lift=False)
        self.turn_palm(d, at=(500, 1416))
        self.put("touch", [(3, G.ABS_MT_X, 700), (0, 0, 0), (3, G.ABS_MT_X, 900), (0, 0, 0),
                           (3, G.ABS_MT_ID, -1), (0, 0, 0)])
        self.assertEqual(d.touch_events(), [], "the swipe ended when the contact turned palm")
        self.assertEqual(self.touch(d, self.EDGE_DRAG, tool=self.FINGER), [("edge", "bottom", "touch")],
                         "the next finger swipes again")

    def test_a_palm_long_press_and_scroll_do_nothing(self):
        d = self.daemon()
        self.touch(d, [(1000, 1400)], tool=self.PALM, lift=False)
        d.rec.tick(1e9)
        self.put("touch", [(3, G.ABS_MT_ID, -1), (0, 0, 0)])
        self.assertEqual(d.touch_events(), [], "no right-click for a resting palm")
        # Right-edge strip (output right edge = device y near the maximum), dragged up = device x up.
        strip = [(1000, 2830)] + [(1000 + 120 * i, 2828) for i in range(1, 6)]
        self.assertEqual(self.touch(d, strip, tool=self.PALM), [], "no scroll steps for a palm")
        self.assertTrue(any(a[0] == "scroll" for a in self.touch(d, strip, tool=self.FINGER)),
                        "the same drag with a finger scrolls")

    def test_a_palm_does_not_start_a_super_move_and_a_finger_still_does(self):
        d = self.daemon()
        self.key(d, self.KEY_RIGHTMETA, 1)
        self.assertEqual(self.touch(d, [(1032, 1416), (1032, 1700), (1032, 2000)], tool=self.PALM), [])
        self.assertEqual(self.pointer_calls(), [], "a palm never becomes the Super + finger pointer")
        self.assertIsNone(self.chord(), "and marks no chord")
        self.touch(d, [(1032, 1416), (1032, 1700)], tool=self.FINGER)
        self.assertEqual(self.buttons(), [1, 0], "a finger still moves the window")
        self.key(d, self.KEY_RIGHTMETA, 0)
        self.assertEqual(self.calls[-1], ("grab", False))

    def test_a_palm_first_then_a_finger_the_finger_is_the_pointer(self):
        d = self.daemon()
        self.key(d, self.KEY_RIGHTMETA, 1)
        self.touch(d, [(500, 2600)], slot=0, tid=4, tool=self.PALM, lift=False)
        self.touch(d, [(1032, 1416), (1032, 1700)], slot=1, tid=5, tool=self.FINGER)
        W, H = self.W, self.H
        self.assertEqual(self.pointer_calls(), [
            ("motion", 500, 375, W, H), ("button", self.BTN_LEFT, 1), ("motion", 600, 375, W, H),
            ("button", self.BTN_LEFT, 0)])

    def test_a_finger_that_turns_palm_mid_drag_cancels_the_move(self):
        d = self.daemon()
        self.key(d, self.KEY_RIGHTMETA, 1)
        self.touch(d, [(1032, 1416), (1032, 1700)], tool=self.FINGER, lift=False)
        self.assertEqual(self.buttons(), [1])
        self.turn_palm(d, at=(1032, 1800))
        self.assertEqual(self.buttons(), [1, 0], "the button comes up as soon as the contact turns palm")
        n = len(self.pointer_calls())
        self.put("touch", [(3, G.ABS_MT_X, 1032), (3, G.ABS_MT_Y, 2200), (0, 0, 0)])
        d.touch_events()
        self.assertEqual(len(self.pointer_calls()), n, "the palm drives the pointer no further")
        self.key(d, self.KEY_RIGHTMETA, 0)
        self.assertEqual(self.calls[-1], ("grab", False), "given back at Super up: a palm does not hold the screen")
        n = len(self.calls)
        self.put("touch", [(3, G.ABS_MT_ID, -1), (0, 0, 0)])
        self.assertEqual(d.touch_events(), [])
        self.assertEqual(self.buttons(), [1, 0], "no second button up at the lift")
        self.assertEqual(len(self.calls), n, "the palm's lift changes nothing")

    # A hand already resting on the glass when Super goes down (the owner's real case; the first
    # tablet run of the palm change showed the drag going to the app): only fingers keep the helper
    # from taking the screen, a palm never does, and it stays ignored while the screen is taken.
    def test_a_resting_palm_does_not_keep_super_from_taking_the_screen(self):
        d = self.daemon()
        self.touch(d, [(500, 2600)], slot=1, tid=4, tool=self.PALM, lift=False)  # the hand rests
        self.assertEqual(self.calls, [])
        self.key(d, self.KEY_RIGHTMETA, 1)
        self.assertEqual(self.calls, [("grab", True)], "a resting palm does not block the grab")
        acts = self.touch(d, [(1032, 1416), (1032, 1700), (1032, 2000)], slot=0, tid=5, tool=self.FINGER)
        self.assertEqual(acts, [], "the finger is the pointer's, not a gesture's")
        W, H = self.W, self.H
        self.assertEqual(self.pointer_calls(), [
            ("motion", 500, 375, W, H), ("button", self.BTN_LEFT, 1),
            ("motion", 600, 375, W, H), ("motion", 706, 375, W, H),
            ("button", self.BTN_LEFT, 0)])
        self.assertEqual(self.chord(), "held")
        n = len(self.calls)
        self.put("touch", [(3, G.ABS_MT_SLOT, 1), (3, G.ABS_MT_X, 700), (3, G.ABS_MT_Y, 2500), (0, 0, 0)])
        self.assertEqual(d.touch_events(), [])
        self.assertEqual(len(self.calls), n, "the palm drives nothing while the screen is taken")
        self.key(d, self.KEY_RIGHTMETA, 0)
        self.assertEqual(self.calls[-1], ("grab", False), "Super up, no finger: given back, the palm still resting")
        self.assertEqual(self.chord(), "released")
        n = len(self.calls)
        self.put("touch", [(3, G.ABS_MT_SLOT, 1), (3, G.ABS_MT_ID, -1), (0, 0, 0)])
        self.assertEqual(d.touch_events(), [])
        self.assertEqual(len(self.calls), n, "the palm's lift changes nothing")

    def test_a_resting_finger_still_blocks_the_grab_with_a_palm_down_too(self):
        d = self.daemon()
        self.touch(d, [(500, 2600)], slot=1, tid=4, tool=self.PALM, lift=False)
        self.touch(d, [(1032, 1416)], slot=0, tid=3, tool=self.FINGER, lift=False)
        self.key(d, self.KEY_RIGHTMETA, 1)
        self.assertEqual(self.calls, [], "never grab under a finger the apps already have")
        self.put("touch", [(3, G.ABS_MT_SLOT, 0), (3, G.ABS_MT_ID, -1), (0, 0, 0)])
        d.touch_events()
        self.assertEqual(self.calls, [("grab", True)], "taken once the finger lifts, the palm still resting")

    def test_a_palm_that_lifts_during_the_move_changes_nothing(self):
        d = self.daemon()
        self.touch(d, [(500, 2600)], slot=1, tid=4, tool=self.PALM, lift=False)
        self.key(d, self.KEY_RIGHTMETA, 1)
        self.touch(d, [(1032, 1416), (1032, 1700)], slot=0, tid=5, tool=self.FINGER, lift=False)
        self.put("touch", [(3, G.ABS_MT_SLOT, 1), (3, G.ABS_MT_ID, -1), (0, 0, 0)])
        self.assertEqual(d.touch_events(), [])
        self.assertEqual(self.buttons(), [1], "the move goes on")
        self.put("touch", [(3, G.ABS_MT_SLOT, 0), (3, G.ABS_MT_X, 1032), (3, G.ABS_MT_Y, 2000), (0, 0, 0),
                           (3, G.ABS_MT_ID, -1), (0, 0, 0)])
        self.assertEqual(d.touch_events(), [])
        W, H = self.W, self.H
        self.assertEqual(self.pointer_calls(), [
            ("motion", 500, 375, W, H), ("button", self.BTN_LEFT, 1),
            ("motion", 600, 375, W, H), ("motion", 706, 375, W, H),
            ("button", self.BTN_LEFT, 0)])
        self.assertEqual([c for c in self.calls if c[0] == "grab"], [("grab", True)], "Super still held: kept")
        self.key(d, self.KEY_RIGHTMETA, 0)
        self.assertEqual(self.calls[-1], ("grab", False))

    def test_the_daemon_starts_from_the_slots_tool_types(self):
        with open(SRC) as f:
            src = f.read()
        init = src.split("    def __init__(self, dry_run=False", 1)[1].split("\n    def ", 1)[0]
        self.assertRegex(init, r"mt_slots\(self\.touch, ABS_MT_TOOL_TYPE\)")


class FakeTouchKernel:
    """The kernel side of the touch node for PalmLift: an event whose value equals the slot's last one
    is dropped (input_handle_abs_event), and an empty frame with it; events written into the node pass
    exactly like the digitizer's (evdev write -> input_inject_event); every frame goes to the daemon's
    read pipe and, unless the daemon holds EVIOCGRAB, to a libinput reader that keeps libevdev's slot
    state (sanitize_event discards a tracking id going -1 -> -1 or N -> M)."""

    SLOT, ID = 0x2F, 0x39

    def __init__(self, daemon_w):
        self.w = daemon_w
        self.slot = self.sent_slot = 0
        self.vals = {}          # (slot, MT code) -> value
        self.frame = []
        self.grabbed = False
        self.li_slot, self.li = 0, {}   # libinput's tracking id per slot
        self.invalid = 0
        self.written = []       # (grabbed at the time, frame) of every frame the daemon wrote

    def ids(self, n=10):
        return [self.vals.get((i, self.ID), -1) for i in range(n)]

    def feed(self, events, own=False):
        frame = []
        for t, c, v in events:
            frame.append((t, c, v))
            if t == 0 and c == 0:
                if own:
                    self.written.append((self.grabbed, frame))
                frame = []
            if t == 3 and c == self.SLOT:
                self.slot = v
            elif t == 3 and self.SLOT < c <= 0x3F:
                if self.vals.get((self.slot, c), -1 if c == self.ID else 0) == v:
                    continue
                self.vals[(self.slot, c)] = v
                if self.slot != self.sent_slot:
                    self.frame.append((3, self.SLOT, self.slot))
                    self.sent_slot = self.slot
                self.frame.append((t, c, v))
            elif t == 0 and c == 0:
                if self.frame:
                    self.deliver(self.frame + [(0, 0, 0)])
                self.frame = []
            else:
                self.frame.append((t, c, v))

    def deliver(self, evs):
        os.write(self.w, b"".join(G.EVENT.pack(0, 0, t, c, v) for t, c, v in evs))
        if self.grabbed:
            return
        for t, c, v in evs:
            if t == 3 and c == self.SLOT:
                self.li_slot = v
            elif t == 3 and c == self.ID:
                if (v < 0) == (self.li.get(self.li_slot, -1) < 0):
                    self.invalid += 1
                else:
                    self.li[self.li_slot] = v

    def libinput_ids(self, n=10):
        return [self.li.get(i, -1) for i in range(n)]


class PalmLift(FakeDevices, unittest.TestCase):
    """A palm that libinput saw going down before Super took the screen and that lifts while the
    screen is taken: the lift reaches only the daemon, so libinput would keep a contact in that slot
    and later lose taps. At the release the daemon ends it for libinput: the kernel drops a tracking
    id equal to the slot's last value, so it sets the slot back to the old contact while the grab
    still holds (only the daemon sees that) and writes the release frame right after, never for a
    slot that is down again, and it ignores both frames when they come back on its own read side."""

    TOOL_TYPE, FINGER, PALM = 0x37, 0, 2
    before_grab_change = None   # run in the fake grab, under the old state

    def daemon(self, conf="", palm="auto"):
        d = super().daemon(conf, palm)
        self.kernel = FakeTouchKernel(self.fds["touch"][1])
        r, w = os.pipe()
        os.set_blocking(r, False)
        self.addCleanup(os.close, r)
        self.addCleanup(os.close, w)
        self.out = r
        d.touch_out = w

        def grab(on):
            self.pump()
            if self.before_grab_change:
                self.before_grab_change(on)
            self.kernel.grabbed = on
            self.calls.append(("grab", on))
            return True
        d.grab_touch = grab
        d.slot_ids = lambda: (self.pump(), self.kernel.ids())[1]
        self.rec_calls = []
        for name in ("down", "up", "move"):
            real = getattr(d.rec, name)
            setattr(d.rec, name, lambda *a, _n=name, _f=real: self.rec_calls.append(_n) or _f(*a))
        return d

    def pump(self):
        try:
            data = os.read(self.out, 1 << 16)
        except BlockingIOError:
            return
        self.kernel.feed([e[2:] for e in G.EVENT.iter_unpack(data)], own=True)

    def put(self, name, events):
        if name != "touch":
            return super().put(name, events)
        self.pump()
        self.kernel.feed(events)

    def touch(self, d, pts, slot=0, tid=5, tool=None, lift=True):
        return PalmContacts.touch(self, d, pts, slot, tid, tool, lift)

    def lift(self, d, slot):
        self.put("touch", [(3, G.ABS_MT_SLOT, slot), (3, G.ABS_MT_ID, -1), (0, 0, 0)])
        return d.touch_events()

    def super_move(self, d, during=None, before_up=None):
        """Super down, a finger drag in slot 0 (with `during` run mid-drag), the finger up, Super up
        (`before_up` runs right before it)."""
        self.key(d, self.KEY_RIGHTMETA, 1)
        self.assertEqual(self.calls, [("grab", True)])
        self.touch(d, [(1032, 1416), (1032, 1700)], slot=0, tid=5, tool=self.FINGER, lift=False)
        if during:
            during()
        self.put("touch", [(3, G.ABS_MT_SLOT, 0), (3, G.ABS_MT_X, 1032), (3, G.ABS_MT_Y, 2000), (0, 0, 0),
                           (3, G.ABS_MT_ID, -1), (0, 0, 0)])
        self.assertEqual(d.touch_events(), [])
        if before_up:
            before_up()
        self.key(d, self.KEY_RIGHTMETA, 0)
        self.assertEqual(self.calls[-1], ("grab", False))
        self.pump()

    def test_a_palm_that_lifts_during_the_move_is_released_for_libinput(self):
        d = self.daemon()
        self.touch(d, [(500, 2600)], slot=1, tid=4, tool=self.PALM, lift=False)
        self.assertEqual(self.kernel.libinput_ids()[1], 4, "libinput saw the palm go down")
        self.super_move(d, during=lambda: self.lift(d, 1))
        self.assertEqual(self.kernel.written, [
            (True, [(3, G.ABS_MT_SLOT, 1), (3, G.ABS_MT_ID, 4), (0, 0, 0)]),
            (False, [(3, G.ABS_MT_SLOT, 1), (3, G.ABS_MT_ID, -1), (0, 0, 0)])],
            "the slot set back to the palm under the grab, then exactly one release frame after it")
        self.assertEqual(self.kernel.libinput_ids(), self.kernel.ids(), "libinput holds no stale contact")
        self.assertEqual(self.kernel.libinput_ids()[1], -1)
        self.assertEqual(self.kernel.invalid, 0, "libinput never sees a tracking id it must discard")
        n = len(self.calls)
        self.assertEqual(d.touch_events(), [], "the daemon reads its own two frames back")
        self.assertEqual(len(self.calls), n, "and they drive nothing")
        self.assertEqual(d.slots[1][0], -1)
        self.assertNotIn(1, d.palms)
        self.touch(d, [(1032, 1416)], slot=0, tid=8, tool=self.FINGER)
        self.assertEqual(self.kernel.libinput_ids(), [-1] * 10, "a later tap begins and ends for libinput")

    def test_own_frames_are_no_contact_even_when_the_slot_reads_finger(self):
        d = self.daemon()
        self.touch(d, [(500, 2600)], slot=1, tid=4, tool=self.PALM, lift=False)

        def during():
            self.lift(d, 1)
            self.touch(d, [(800, 2400)], slot=1, tid=7, tool=self.FINGER)  # a second finger, ignored
        self.super_move(d, during=during)
        self.assertEqual(len(self.kernel.written), 2)
        self.assertEqual(self.kernel.libinput_ids(), self.kernel.ids())
        del self.rec_calls[:]
        n = len(self.calls)
        self.assertEqual(d.touch_events(), [])
        self.assertEqual(self.rec_calls, [], "no gesture contact from the daemon's own frames")
        self.assertEqual(len(self.calls), n)
        self.assertEqual(d.slots[1][0], -1)

    def test_no_write_while_the_palm_still_rests(self):
        d = self.daemon()
        self.touch(d, [(500, 2600)], slot=1, tid=4, tool=self.PALM, lift=False)
        self.super_move(d)
        self.assertEqual(self.kernel.written, [])
        self.assertEqual(self.kernel.libinput_ids()[1], 4)
        self.lift(d, 1)
        self.assertEqual(self.kernel.libinput_ids(), [-1] * 10, "its lift after the release reaches libinput")
        self.assertEqual(self.kernel.invalid, 0)

    def test_no_write_without_a_palm(self):
        d = self.daemon()
        self.super_move(d)
        self.assertEqual(self.kernel.written, [])
        self.assertEqual(self.kernel.libinput_ids(), [-1] * 10)

    def test_no_write_for_a_slot_that_is_down_again(self):
        """The kernel's slot state is read right before writing: a new contact in the palm's slot
        that the daemon has not read yet is left alone; libinput takes its lift for the palm's."""
        d = self.daemon()
        self.touch(d, [(500, 2600)], slot=1, tid=4, tool=self.PALM, lift=False)

        def again():
            self.kernel.feed([(3, G.ABS_MT_SLOT, 1), (3, self.TOOL_TYPE, self.PALM), (3, G.ABS_MT_ID, 9),
                              (3, G.ABS_MT_X, 520), (0, 0, 0)])  # down again, not read yet
        self.super_move(d, during=lambda: self.lift(d, 1), before_up=again)
        self.assertEqual(self.kernel.written, [])
        self.assertEqual(d.touch_events(), [])
        self.lift(d, 1)
        self.assertEqual(self.kernel.libinput_ids(), [-1] * 10)
        self.assertEqual(self.kernel.invalid, 0)

    def test_no_release_for_a_slot_that_changed_after_it_was_set_back(self):
        """The slot is read again right before the release frame: one the digitizer ended under the
        grab after the daemon set it back gets none (the kernel would drop it anyway)."""
        d = self.daemon()
        self.touch(d, [(500, 2600)], slot=1, tid=4, tool=self.PALM, lift=False)

        def drop(on):
            if not on:
                self.kernel.feed([(3, G.ABS_MT_SLOT, 1), (3, G.ABS_MT_ID, -1), (0, 0, 0)])
        self.before_grab_change = drop
        self.super_move(d, during=lambda: self.lift(d, 1))
        self.assertEqual(self.kernel.written, [(True, [(3, G.ABS_MT_SLOT, 1), (3, G.ABS_MT_ID, 4), (0, 0, 0)])])
        n = len(self.calls)
        self.assertEqual(d.touch_events(), [])
        self.assertEqual(len(self.calls), n)
        self.assertEqual(d.slots[1][0], -1)

    def test_a_palm_that_lands_during_the_move_is_left_alone(self):
        """libinput never saw its start, so nothing is written; its lift after the release reaches
        libinput as -1 -> -1, which libevdev discards, and both agree the slot is empty."""
        d = self.daemon()
        self.super_move(d, during=lambda: self.touch(d, [(500, 2600)], slot=1, tid=4, tool=self.PALM, lift=False))
        self.assertEqual(self.kernel.written, [])
        self.assertEqual(self.kernel.libinput_ids()[1], -1)
        self.lift(d, 1)
        self.assertEqual(self.kernel.invalid, 1, "the lift of a contact libinput never saw is discarded")
        self.assertEqual(self.kernel.libinput_ids(), self.kernel.ids())

    def test_the_touch_node_opens_for_writing(self):
        with open(SRC) as f:
            src = f.read()
        init = src.split("    def __init__(self, dry_run=False", 1)[1].split("\n    def ", 1)[0]
        self.assertRegex(init, r"open_device\(TOUCH_NAME, \(ABS_MT_X, ABS_MT_Y\), write=True\)")


if __name__ == "__main__":
    unittest.main(verbosity=1)

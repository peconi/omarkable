#!/usr/bin/python3
"""test-settings-fast.py: Settings draws first, its slow status calls fill in afterwards.

  python3 device/tests/test-settings-fast.py      -> "OK"
  OMK_GRID=FILE python3 device/tests/test-settings-fast.py   (another build's grid module, e.g. a red run)

On battery the memory bus idles at its Low point, where every Python start costs about a second; Settings
used to run its status helpers (omarkable-brand styles and style on General, omarkable-gpu status on
Display & power, omarkable-usbmode status and omarkable-rmsync status on USB) inside the page build, so
the page reached the panel only after all of them (gridslow lane, 2026-12-30). Now the page is built at
once with the last answers (or a "Reading..." row the first time), the calls run after the first draw
(run_bg) and a new answer redraws the page once.

Real GTK 3 off screen (no Wayland): the grid module loaded with gtk-layer-shell stubbed, its window an
OffscreenWindow, each status helper faked on PATH to answer after SLOW seconds. Needs PyGObject with
GTK 3 (Homebrew: gtk+3 pygobject3); without it, it says SKIP and passes.

- each tab's build returns in well under SLOW (it waits for none of the calls);
- the first build shows the placeholder, the answers fill the rows in (Style, Graphics acceleration,
  USB Mode, reMarkable library) without another tap;
- a later visit draws the last answers at once, asks again in the background, and redraws only
  when the answer changed;
- `omarkable-grid usbmode` (the USB mode changed elsewhere) returns at once and the page shows the
  new mode once the helper answers.
"""
import os
import stat
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
GRID = os.environ.get("OMK_GRID", os.path.join(REPO, "rootfs", "lib", "omarkable_grid.py"))
SLOW = 1.5  # s each faked helper takes (a Python start at the Low bus is about that)


def has_gtk(py):
    try:
        return subprocess.run([py, "-c", "import gi; gi.require_version('Gtk', '3.0'); from gi.repository import Gtk"],
                              capture_output=True, timeout=60).returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


if os.environ.get("OMK_FAST_TEST_CHILD") != "1":
    for py in (sys.executable, "/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"):
        if py and os.path.exists(py) and has_gtk(py):
            env = dict(os.environ, OMK_FAST_TEST_CHILD="1")
            r = subprocess.run([py, os.path.abspath(__file__)], env=env, stderr=subprocess.PIPE, text=True)
            for ln in r.stderr.splitlines():  # the hidden scroll column's allocation warnings: not shown
                if ln.strip() and not any(w in ln for w in ("gtk_widget_size_allocate", "Negative content width",
                                                            "gtk_main_quit: assertion")):
                    sys.stderr.write(ln + "\n")
            sys.exit(r.returncode)
    print("test-settings-fast: SKIP (no Python with PyGObject and GTK 3 here: brew install gtk+3 pygobject3)")
    sys.exit(0)

import json  # noqa: E402
import shutil  # noqa: E402
import time  # noqa: E402
import types  # noqa: E402

TMP = tempfile.mkdtemp(prefix="omk-setfast-")
RUN = os.path.join(TMP, "run")
FAKE = os.path.join(TMP, "bin")
os.makedirs(RUN)
os.makedirs(FAKE)
os.environ["XDG_RUNTIME_DIR"] = RUN
os.environ["PATH"] = FAKE + os.pathsep + os.environ["PATH"]
CALLS = os.path.join(TMP, "calls")
USB = os.path.join(TMP, "usb.json")


def put(path, text):
    with open(path, "w") as f:
        f.write(text)


def fake(name, body):
    p = os.path.join(FAKE, name)
    put(p, "#!/bin/sh\necho \"%s $*\" >> \"%s\"\nsleep %s\n%s" % (name, CALLS, SLOW, body))
    os.chmod(p, os.stat(p).st_mode | stat.S_IXUSR)


fake("omarkable-brand", 'case "$1" in styles) printf "omarchy\\tOmarchy lettering\\nplain\\tPlain\\n";; style) echo plain;; esac\n')
fake("omarkable-gpu", 'echo \'{"state": "off", "kernel": "omarkable", "gpu_kernel": "available"}\'\n')
fake("omarkable-usbmode", 'cat "%s"\n' % USB)
fake("omarkable-rmsync", 'echo \'{"auto": "daily", "library": {"present": true}}\'\n')
for quick in ("omarkable-display", "swaymsg", "sudo"):
    p = os.path.join(FAKE, quick)
    put(p, "#!/bin/sh\nexit 0\n")
    os.chmod(p, 0o755)
put(USB, json.dumps({"available": True, "mode": "network", "drive": {"exists": False}, "sizes": [],
                     "room_mb": 800}) + "\n")
put(os.path.join(RUN, "omarkable-display.json"), json.dumps({
    "daemon": True, "level": "calm", "color": "off", "color_bar": "off", "color_wallpaper": "off",
    "color_apps": "auto", "color_apps_list": [], "rotation": "auto", "keyboard_landscape": "off",
    "profile": "balanced", "autosleep": "30", "size": "medium", "menu_text": "medium",
    "orientation": "landscape", "sleep_supported": True, "wake_net": "off", "wake_net_now": "",
    "scale": 1.75, "palm": "auto", "bar": "transparent"}))
CONF = os.path.join(RUN, "session.conf")
put(CONF, "OMK_HANDEDNESS=right\n")

import gi  # noqa: E402
gi.require_version("Gtk", "3.0")
gi.require_version("Gdk", "3.0")
from gi.repository import Gdk, GLib, Gtk  # noqa: E402

ls = types.ModuleType("GtkLayerShell")
for fn in ("init_for_window", "set_namespace", "set_layer", "set_anchor", "set_keyboard_mode",
           "set_keyboard_interactivity", "set_margin", "set_monitor", "set_exclusive_zone"):
    setattr(ls, fn, lambda *a, **k: None)
ls.Layer = types.SimpleNamespace(OVERLAY=3, TOP=2)
ls.Edge = types.SimpleNamespace(TOP=0, BOTTOM=1, LEFT=2, RIGHT=3)
ls.KeyboardMode = types.SimpleNamespace(EXCLUSIVE=1, ON_DEMAND=2, NONE=0)
_req = gi.require_version
gi.require_version = lambda ns, v: None if ns == "GtkLayerShell" else _req(ns, v)
sys.modules["gi.repository.GtkLayerShell"] = ls
import gi.repository  # noqa: E402
gi.repository.GtkLayerShell = ls
Gtk.Window = Gtk.OffscreenWindow

import importlib.machinery  # noqa: E402
import importlib.util  # noqa: E402
sys.argv = ["omarkable-grid", "settings"]  # an older build's grid ran its command line at import
sys.dont_write_bytecode = True
loader = importlib.machinery.SourceFileLoader("omkgrid", GRID)
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("omkgrid", loader))
loader.exec_module(m)
m.full_mode = lambda: True
m.STATE_CONF = CONF
m.Grid.page_width = lambda self: 1234
m.Grid.out_scale = lambda self: 1.75
m.THEME_JSON = os.path.join(RUN, "none.json")
prov = Gtk.CssProvider()
prov.load_from_data(m.CSS)
Gtk.StyleContext.add_provider_for_screen(Gdk.Screen.get_default(), prov, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION + 1)


def spin(sec):
    ctx = GLib.MainContext.default()
    end = time.time() + sec
    while time.time() < end:
        while ctx.pending():
            ctx.iteration(False)
        time.sleep(0.02)


def walk(w, cls):
    out = [w] if isinstance(w, cls) else []
    if isinstance(w, Gtk.Container):
        for c in w.get_children():
            out += walk(c, cls)
    return out


def labels(g):
    return [b.get_label() for b in walk(g.page, Gtk.Button)] + [lab.get_text() for lab in walk(g.page, Gtk.Label)]


def calls():
    return open(CALLS).read().splitlines() if os.path.exists(CALLS) else []


fails = []


def check(name, ok, detail=""):
    print(("ok   " if ok else "FAIL ") + name + ("" if ok else "  (" + detail + ")"))
    if not ok:
        fails.append(name)


g = m.Grid("apps")
g.resident = True
g.win.set_size_request(1234, 881)
g.visible = True
spin(0.5)
builds = {"n": 0}
real_show = g.show


def counted_show(mode):
    builds["n"] += 1
    return real_show(mode)


g.show = counted_show


def open_tab(tab):
    g.settings_tab = tab
    t = time.time()
    g.show("settings")
    return time.time() - t


# 1. General: the Style row
dt = open_tab("general")
check("General is built in %.2f s, without waiting for omarkable-brand (%.1f s per call)" % (dt, SLOW), dt < SLOW / 3)
first = labels(g)
check("General's first draw: the Style row says Reading...", "Reading..." in first, repr(first[:6]))
spin(2 * SLOW + 1.5)
tx = labels(g)
check("the styles fill in after the draw (Omarchy lettering, Plain; Plain chosen)",
      "Omarchy lettering" in tx and "Plain" in tx and "Reading..." not in tx, repr(tx[:8]))
on = [b.get_label() for b in walk(g.page, Gtk.Button) if b.get_style_context().has_class("on")]
check("the style in use (omarkable-brand style: plain) is the chosen one", "Plain" in on, repr(on))

# 2. Display & power: Graphics acceleration
dt = open_tab("display")
check("Display & power is built in %.2f s, without waiting for omarkable-gpu status" % dt, dt < SLOW / 3)
check("Display & power's first draw: Graphics acceleration says Reading...", "Reading..." in labels(g))
spin(SLOW + 1.5)
tx = labels(g)
check("Graphics acceleration fills in (Off chosen, On offered)", "On" in tx and "Reading..." not in tx, repr(tx[-12:]))

# 3. USB: the mode and the reMarkable library
dt = open_tab("usb")
check("USB is built in %.2f s, without waiting for omarkable-usbmode and omarkable-rmsync" % dt, dt < SLOW / 3)
check("USB's first draw: Reading... rows", "Reading..." in labels(g))
spin(SLOW + 1.5)
tx = labels(g)
check("USB fills in: Network, Drive, reMarkable files and Sync now",
      all(w in tx for w in ("Network", "Drive", "reMarkable files", "Sync now")) and "Reading..." not in tx, repr(tx))

# 4. a later visit: the last answers at once, asked again, no redraw for the same answer
n0, c0 = builds["n"], len(calls())
dt = open_tab("usb")
tx = labels(g)
check("a later visit draws the last answers at once (%.2f s, no Reading...)" % dt,
      dt < SLOW / 3 and "Drive" in tx and "Reading..." not in tx, repr(tx))
spin(SLOW + 1.5)
check("... asks both helpers again in the background", len(calls()) - c0 == 2, repr(calls()[c0:]))
check("... and redraws nothing when their answers are the same", builds["n"] - n0 == 1, "%d builds" % (builds["n"] - n0))

# 5. omarkable-grid usbmode: the mode changed elsewhere
put(USB, json.dumps({"available": True, "mode": "drive", "active_mb": 64, "drive": {"exists": False}, "sizes": [],
                     "room_mb": 800}) + "\n")
t = time.time()
took = g.command("usbmode")
dt = time.time() - t
check("`omarkable-grid usbmode` is taken at once (%.2f s)" % dt, took and dt < SLOW / 3)
spin(SLOW + 1.5)
tx = labels(g)
check("... and the page shows the new mode once the helper answers",
      any("PAPERPRO is a 64 MB USB drive" in x for x in tx), repr(tx))

# 6. a status call whose answer never comes back (a run_bg job lost to a sleep and wake, 2026-12-31: Style
# said Reading... for good): the row gives up with an error text, and the next visit asks again and fills in
real_run_bg = m.run_bg
lost = []


def losing_run_bg(argv, done=None, stdin=None, timeout=60):
    if argv[:2] == ["omarkable-brand", "styles"] and not lost:
        lost.append(argv)  # the job is lost: done never runs
        return
    return real_run_bg(argv, done=done, stdin=stdin, timeout=timeout)


m.run_bg = losing_run_bg
m.STATUS_GRACE = 1
saved = {k: m.STATUS_CALLS[k] for k in ("styles", "style")}
for k in saved:
    a = list(m.STATUS_CALLS[k])
    a[3] = SLOW + 1  # a timeout the helper answers within, given up STATUS_GRACE (1 s) after it
    m.STATUS_CALLS[k] = tuple(a)
g.status_seen.pop("styles", None)
g.status_seen.pop("style", None)
open_tab("display")
spin(0.3)
open_tab("general")
check("a lost styles call: General says Reading... first", "Reading..." in labels(g), repr(labels(g)[:6]))
spin(2 * SLOW + 4)
tx = labels(g)
check("... and never for good: the Style row gives up with an error text", "Reading..." not in tx and
      any("Could not read the styles" in x for x in tx), repr(tx[:6]))
open_tab("display")
spin(0.3)
open_tab("general")
spin(2 * SLOW + 1.5)
tx = labels(g)
check("... and the next visit asks again and fills in", "Omarchy lettering" in tx and "Reading..." not in tx,
      repr(tx[6:14]))

# 7. a callback that raises (a parser bug, an unexpected answer) never leaves the row Reading...
m.run_bg = real_run_bg
boom = []


def raising(out):
    if not boom:
        boom.append(1)
        raise RuntimeError("unexpected answer")
    return out.strip()


a = list(m.STATUS_CALLS["style"])
a[1] = raising
m.STATUS_CALLS["style"] = tuple(a)
g.status_seen.pop("style", None)
g.status_seen.pop("styles", None)
open_tab("display")
spin(0.3)
open_tab("general")
spin(2 * SLOW + 3)
check("a style answer whose parser raised: no Reading... left on General", "Reading..." not in labels(g),
      repr(labels(g)[:6]))
open_tab("display")
spin(0.3)
open_tab("general")
spin(2 * SLOW + 1.5)
check("... and the next visit fills the Style row in", "Omarchy lettering" in labels(g), repr(labels(g)[:6]))
for k, v in saved.items():
    m.STATUS_CALLS[k] = v

# 8. a page the window never draws (the window stopped drawing and taking taps: the owner's frozen
# Settings): the grid maps its window again, once, and says so in its log
m.PAGE_DRAW_MS = 1000
g.win.show_all()
spin(0.5)
r0 = getattr(g, "remaps", 0)
open_tab("display")
spin(2)
check("a page that is drawn: the window is not mapped again", getattr(g, "remaps", 0) == r0)
gw = g.win.get_window()
gw.freeze_updates()
open_tab("general")
spin(2.5)
gw.thaw_updates()
check("a page that is never drawn: the window is mapped again", getattr(g, "remaps", 0) == r0 + 1,
      "remaps %r" % getattr(g, "remaps", None))
spin(SLOW * 2 + 1)

# 9. no switch rows (defaultson, owner 2026-12-31): the smoother screen, direct ink and the new keyboard are how
# omarkable works on every tablet, an updated one too, so Settings shows nothing for them; `omarkable-display
# feature on|off NAME` stays a terminal-only developer switch.
for tab in ("display", "general"):
    open_tab(tab)
    spin(0.5)
    found = [x for x in labels(g) if x in ("Smoother screen", "New keyboard")]
    check("%s has no Smoother screen or New keyboard row" % tab, found == [], repr(found))
spin(SLOW * 2 + 1)

g.show = real_show
shutil.rmtree(TMP, ignore_errors=True)
if fails:
    print("FAILED: %d check(s)" % len(fails))
    sys.exit(1)
print("OK")

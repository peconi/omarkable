#!/usr/bin/python3
"""test-settings-scroll.py: Settings keeps its scroll position when a setting changes (the owner,
2026-12-29: "if I am say on Display & power and scroll down to Graphics acceleration, but then
change any setting, the view scrolls back up. It should not.").

  python3 device/tests/test-settings-scroll.py      -> "OK"

Real GTK 3 off screen (no Wayland): omarkable-grid loaded as a module with gtk-layer-shell stubbed,
its window an OffscreenWindow of the output's logical size (1234 x 925 at Medium), the helper
programs it runs faked on PATH (skill peconi-device-linux-ports, the GTK layer-shell host render).
Needs PyGObject with GTK 3 (Homebrew: gtk+3 pygobject3); without it, it says SKIP and passes.

- Display & power scrolled to the bottom, a tap on a row's button (it applies through
  omarkable-display, then the page is built again): the rebuilt page shows the same scroll position;
- the same after a second change on the rebuilt page (the kept position is kept again);
- another tab, or Settings opened again, starts at the top.
"""
import os
import shutil
import stat
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
GRID = os.path.join(REPO, "rootfs", "lib", "omarkable_grid.py")


def has_gtk(py):
    try:
        return subprocess.run([py, "-c", "import gi; gi.require_version('Gtk', '3.0'); from gi.repository import Gtk"],
                              capture_output=True, timeout=60).returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


if os.environ.get("OMK_SCROLL_TEST_CHILD") != "1":
    for py in (sys.executable, "/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"):
        if py and os.path.exists(py) and has_gtk(py):
            env = dict(os.environ, OMK_SCROLL_TEST_CHILD="1")
            r = subprocess.run([py, os.path.abspath(__file__)], env=env, stderr=subprocess.PIPE, text=True)
            # GTK's allocation warnings come from the hidden scroll column under OffscreenWindow
            # (main's grid prints them too): not shown, everything else is.
            for ln in r.stderr.splitlines():
                if ln.strip() and not any(w in ln for w in ("gtk_widget_size_allocate", "Negative content width",
                                                            "gtk_main_quit: assertion")):
                    sys.stderr.write(ln + "\n")
            sys.exit(r.returncode)
    print("test-settings-scroll: SKIP (no Python with PyGObject and GTK 3 here: brew install gtk+3 pygobject3)")
    sys.exit(0)

import json  # noqa: E402
import time  # noqa: E402
import types  # noqa: E402

TMP = tempfile.mkdtemp(prefix="omk-scroll-")
RUN = os.path.join(TMP, "run")
FAKE = os.path.join(TMP, "bin")
os.makedirs(RUN)
os.makedirs(FAKE)
os.environ["XDG_RUNTIME_DIR"] = RUN
os.environ["PATH"] = FAKE + os.pathsep + os.environ["PATH"]
CALLS = os.path.join(TMP, "calls")


def fake(name, body):
    p = os.path.join(FAKE, name)
    with open(p, "w") as f:
        f.write("#!/bin/sh\n" + body)
    os.chmod(p, os.stat(p).st_mode | stat.S_IXUSR)


fake("sudo", "exit 0\n")
fake("omarkable-display", 'echo "$*" >> "%s"\nexit 0\n' % CALLS)
fake("omarkable-brand", 'case "$1" in styles) printf "omarchy\\tOmarchy lettering\\n";; style) echo omarchy;; esac\n')
fake("omarkable-usbmode", """echo '{"available": true, "mode": "network", "drive": {"exists": false}, "sizes": [], "free_mb": 800, "reserve_mb": 0}'\n""")
fake("omarkable-gpu", """echo '{"state": "off"}'\n""")
with open(os.path.join(RUN, "omarkable-display.json"), "w") as f:
    json.dump({"daemon": True, "level": "calm", "color": "off", "color_bar": "off", "color_wallpaper": "off",
               "color_apps": "auto", "color_apps_list": [], "rotation": "auto", "keyboard_landscape": "off",
               "profile": "balanced", "autosleep": "30", "size": "medium", "menu_text": "medium",
               "orientation": "landscape", "sleep_supported": True, "wake_net": "off", "wake_net_now": "",
               "scale": 1.75, "palm": "auto", "bar": "transparent"}, f)
CONF = os.path.join(RUN, "session.conf")
with open(CONF, "w") as f:
    f.write("OMK_HANDEDNESS=right\n")

import gi  # noqa: E402
gi.require_version("Gtk", "3.0")
gi.require_version("Gdk", "3.0")
from gi.repository import Gdk, GLib, Gtk  # noqa: E402

ls = types.ModuleType("GtkLayerShell")
for fn in ("init_for_window", "set_namespace", "set_layer", "set_anchor", "set_exclusive_zone", "set_keyboard_mode",
           "set_keyboard_interactivity", "set_margin", "set_monitor"):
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
sys.argv = ["omarkable-grid", "settings"]
sys.dont_write_bytecode = True
loader = importlib.machinery.SourceFileLoader("omkgrid", GRID)
spec = importlib.util.spec_from_loader("omkgrid", loader)
m = importlib.util.module_from_spec(spec)
loader.exec_module(m)
W, H = 1234, 925
m.full_mode = lambda: True
m.STATE_CONF = CONF
m.Grid.page_width = lambda self: W
m.Grid.out_scale = lambda self: 1.75
m.THEME_JSON = os.path.join(RUN, "none.json")
prov = Gtk.CssProvider()
prov.load_from_data(m.CSS)
Gtk.StyleContext.add_provider_for_screen(Gdk.Screen.get_default(), prov, Gtk.STYLE_PROVIDER_PRIORITY_APPLICATION + 1)
m.theme_css()


def spin(sec):
    ctx = GLib.MainContext.default()
    end = time.time() + sec
    while time.time() < end:
        while ctx.pending():
            ctx.iteration(False)
        time.sleep(0.02)


def buttons(w):
    out = []
    if isinstance(w, Gtk.Button):
        out.append(w)
    if isinstance(w, Gtk.Container):
        for c in w.get_children():
            out += buttons(c)
    return out


def button(g, label):
    found = [b for b in buttons(g.page) if b.get_label() == label]
    assert found, "no button %r on the page" % label
    return found[-1]


fails = []


def check(name, ok, detail=""):
    print(("ok   " if ok else "FAIL ") + name + ("" if ok else "  (" + detail + ")"))
    if not ok:
        fails.append(name)


g = m.Grid("settings")
g.win.set_size_request(W, H)
g.settings_switch("display")
spin(2.0)
adj = g.page_adjustment()
bottom = adj.get_upper() - adj.get_page_size()
check("the Display & power page is taller than the screen (it scrolls)", bottom > 100, "upper %s page %s" % (adj.get_upper(), adj.get_page_size()))
g.scroll_to(adj, bottom)
spin(0.3)
before = adj.get_value()
page = g.page
button(g, "Never").clicked()        # Auto-sleep, near the bottom
spin(1.5)
calls = open(CALLS).read().split("\n") if os.path.exists(CALLS) else []
check("the tap applied through omarkable-display", "autosleep off" in calls, repr(calls))
check("the page was built again (the change shows)", g.page is not page)
after = g.page_adjustment().get_value()
check("the rebuilt page keeps the scroll position (%.0f)" % before, abs(after - before) <= 1, "after %.0f" % after)
mid = round(bottom / 2)
g.scroll_to(g.page_adjustment(), mid)
spin(0.3)
mid = g.page_adjustment().get_value()
button(g, "Rotates too").clicked()  # Folio keyboard, mid-page
spin(1.5)
after2 = g.page_adjustment().get_value()
check("a second change keeps the new position (%.0f)" % mid, abs(after2 - mid) <= 1, "after %.0f" % after2)
g.settings_switch("general")
spin(1.0)
check("another tab starts at the top", g.page_adjustment().get_value() == 0, "%.0f" % g.page_adjustment().get_value())
g.settings_switch("display")
spin(1.0)
check("back on Display & power: the top again (a new visit, not a change)", g.page_adjustment().get_value() == 0,
      "%.0f" % g.page_adjustment().get_value())
g.scroll_to(g.page_adjustment(), bottom)
spin(0.2)
g.resident = True  # the session's grid stays running between visits (omarkable-grid --daemon)
g.quit()
g.show("settings")
spin(1.0)
check("Settings opened again starts at the top", g.page_adjustment().get_value() == 0, "%.0f" % g.page_adjustment().get_value())

shutil.rmtree(TMP, ignore_errors=True)
if fails:
    print("test-settings-scroll: %d FAILED" % len(fails))
    sys.exit(1)
print("test-settings-scroll: OK")

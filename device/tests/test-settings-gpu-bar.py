#!/usr/bin/python3
"""test-settings-gpu-bar.py: Settings' Graphics acceleration confirm card and Settings beside the
status bar (the owner, 2026-12-29: "When I clicked to enable it in settings I got an outdated /
confusing prompt, and it even said 'Here is the plan; nothing is written yet.'" and "I'd like for
'Settings' app not to cover the top system nav bar").

  python3 device/tests/test-settings-gpu-bar.py      -> "OK"   (OMK_RENDER_DIR=DIR keeps the PNGs)

Real GTK 3 off screen (no Wayland): omarkable-grid loaded as a module with gtk-layer-shell stubbed,
its window an OffscreenWindow of the output's logical size (1234 x 925 at Medium), the helper
programs it runs faked on PATH (skill peconi-device-linux-ports, the GTK layer-shell host render).
Needs PyGObject with GTK 3 (Homebrew: gtk+3 pygobject3); without it, it says SKIP and passes.

- the layer surface's exclusive zone: 0 in Settings (sway keeps it out of the bar's exclusive zone,
  so the bar stays on screen and usable), -1 (the whole output) for the app grid, sleep and goodbye;
- a tap on On opens a confirm card: the measured numbers, the default (Keep software rendering)
  focused, no terminal, no plan id, typed phrase or plan text; Turn on and restart runs the root
  helper's `gpu switch on`; a refused check shows its reason and only OK; Keep closes the card;
- a release without the GPU kernel: On grayed out with the reason;
- Settings rendered at the output's size minus the bar (Small, Medium, Large, portrait): the header
  and tabs fit, PNGs for a look.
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


if os.environ.get("OMK_GPUBAR_TEST_CHILD") != "1":
    for py in (sys.executable, "/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"):
        if py and os.path.exists(py) and has_gtk(py):
            env = dict(os.environ, OMK_GPUBAR_TEST_CHILD="1")
            r = subprocess.run([py, os.path.abspath(__file__)], env=env, stderr=subprocess.PIPE, text=True)
            # GTK's allocation warnings come from the hidden scroll column under OffscreenWindow
            # (main's grid prints them too): not shown, everything else is.
            for ln in r.stderr.splitlines():
                if ln.strip() and not any(w in ln for w in ("gtk_widget_size_allocate", "Negative content width",
                                                            "gtk_main_quit: assertion")):
                    sys.stderr.write(ln + "\n")
            sys.exit(r.returncode)
    print("test-settings-gpu-bar: SKIP (no Python with PyGObject and GTK 3 here: brew install gtk+3 pygobject3)")
    sys.exit(0)

import json  # noqa: E402
import time  # noqa: E402
import types  # noqa: E402

TMP = tempfile.mkdtemp(prefix="omk-gpubar-")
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


SUDO_LOG = os.path.join(TMP, "sudo")
ANSWER = os.path.join(TMP, "answer")
STATUS = os.path.join(TMP, "gpu-status")
# sudo -n omarkable-settings-root ...: recorded; gpu check/switch answer with the JSON in ANSWER
fake("sudo", 'echo "$*" >> "%s"\ncase "$*" in *" gpu "*) cat "%s" ;; esac\nexit 0\n' % (SUDO_LOG, ANSWER))
fake("foot", 'echo "foot $*" >> "%s"\n' % CALLS)
fake("omarkable-display", 'echo "$*" >> "%s"\nexit 0\n' % CALLS)
fake("omarkable-brand", 'case "$1" in styles) printf "omarchy\\tOmarchy lettering\\n";; style) echo omarchy;; esac\n')
fake("omarkable-usbmode", """echo '{"available": true, "mode": "network", "drive": {"exists": false}, "sizes": [], "free_mb": 800, "reserve_mb": 0}'\n""")
fake("omarkable-gpu", 'cat "%s"\n' % STATUS)
fake("swaymsg", "exit 0\n")


def put(path, text):
    with open(path, "w") as f:
        f.write(text)


put(STATUS, '{"state": "off", "kernel": "omarkable", "gpu_kernel": "available", "gpu_kernel_reason": ""}\n')
put(ANSWER, '{"ok": true}\n')
with open(os.path.join(RUN, "omarkable-display.json"), "w") as f:
    json.dump({"daemon": True, "level": "calm", "color": "off", "color_bar": "off", "color_wallpaper": "off",
               "color_apps": "auto", "color_apps_list": [], "rotation": "auto", "keyboard_landscape": "off",
               "profile": "balanced", "autosleep": "30", "size": "medium", "menu_text": "medium",
               "orientation": "landscape", "sleep_supported": True, "wake_net": "off", "wake_net_now": "",
               "scale": 1.75, "palm": "auto", "bar": "transparent"}, f)
CONF = os.path.join(RUN, "session.conf")
put(CONF, "OMK_HANDEDNESS=right\n")

import gi  # noqa: E402
gi.require_version("Gtk", "3.0")
gi.require_version("Gdk", "3.0")
from gi.repository import Gdk, GLib, Gtk  # noqa: E402

ZONES = []
ls = types.ModuleType("GtkLayerShell")
for fn in ("init_for_window", "set_namespace", "set_layer", "set_anchor", "set_keyboard_mode",
           "set_keyboard_interactivity", "set_margin", "set_monitor"):
    setattr(ls, fn, lambda *a, **k: None)
ls.set_exclusive_zone = lambda win, z: ZONES.append(z)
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
SIZE = {"w": 1234, "scale": 1.75}
BAR = 44  # the status bar's exclusive zone at Medium, read on the tablet (workspace rect y 44)
m.full_mode = lambda: True
m.STATE_CONF = CONF
m.Grid.page_width = lambda self: SIZE["w"]
m.Grid.out_scale = lambda self: SIZE["scale"]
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


def walk(w, cls):
    out = [w] if isinstance(w, cls) else []
    if isinstance(w, Gtk.Container):
        for c in w.get_children():
            out += walk(c, cls)
    return out


def texts(g):
    return [lab.get_text() for lab in walk(g.page, Gtk.Label)]


def button(g, label):
    found = [b for b in walk(g.page, Gtk.Button) if b.get_label() == label]
    return found[-1] if found else None


def sudo_calls():
    return open(SUDO_LOG).read().splitlines() if os.path.exists(SUDO_LOG) else []


fails = []


def check(name, ok, detail=""):
    print(("ok   " if ok else "FAIL ") + name + ("" if ok else "  (" + detail + ")"))
    if not ok:
        fails.append(name)


W, H = 1234, 925
g = m.Grid("settings")
g.win.set_size_request(W, H - BAR)
spin(1.0)
# 1. the exclusive zone per mode
check("Settings: exclusive zone 0 (kept out of the bar's zone, the bar stays on screen)", ZONES and ZONES[-1] == 0, repr(ZONES))
g.resident = True
g.show("apps")
spin(0.5)
check("the app grid: exclusive zone -1 (the whole output, as before)", ZONES[-1] == -1, repr(ZONES))
g.show("power")  # the battery item's page: Settings' Display & power tab
spin(0.5)
check("Settings opened from the bar's battery item: 0 again", ZONES[-1] == 0, repr(ZONES))
g.artwork()
spin(0.3)
check("the full-screen artwork (sleep, goodbye): -1", ZONES[-1] == -1, repr(ZONES))

# 2. the confirm card
g.show("settings")
g.settings_switch("display")
spin(1.5)
on = button(g, "On")
check("Display & power has the Graphics acceleration On button", on is not None and on.get_sensitive())
note = [t for t in texts(g) if t.startswith("Off (the default)")]
check("the row's note says what On does, the trade-off and the way back",
      bool(note) and "same kernel with the GPU driver" in note[0] and "slower" in note[0] and "Off goes back" in note[0],
      repr(note))
on.clicked()
spin(1.5)
tx = texts(g)
joined = "\n".join(tx)
check("a tap on On asks the root helper to check (gpu check on), nothing switched",
      any(c.endswith("omarkable-settings-root gpu check on") for c in sudo_calls())
      and not any(" gpu switch " in c for c in sudo_calls()), repr(sudo_calls()))
check("the card: Turn on the GPU?", "Turn on the GPU?" in tx, repr(tx[-8:]))
check("the card names the measured numbers (79 ms, 31 ms, 44 % CPU, 12 % power) and the default",
      all(k in joined for k in ("about 79 ms", "instead of 31 ms", "44 % more CPU", "12 % more power",
                                "software rendering by default", "goes back to the reMarkable OS by itself")))
check("the card cites the measurement (docs/hardware.md, section 2.3)", "docs/hardware.md, section 2.3" in joined)
keep, go = button(g, "Keep software rendering"), button(g, "Turn on and restart")
check("buttons: Keep software rendering and Turn on and restart", keep is not None and go is not None)
spin(0.4)
check("Keep software rendering is focused (the default)", keep is not None and g.win.get_focus() is keep,
      repr(g.win.get_focus()))
check("no terminal opened", "foot" not in (open(CALLS).read() if os.path.exists(CALLS) else ""))
check("no plan id, typed phrase or plan text on the screen",
      not any(k in joined for k in ("PLAN_ID", "KERNEL root_b", "plan id", "Here is the plan", "nothing is written yet",
                                    "--execute", "fitImage")), joined[-300:])
win_w = g.win.get_allocated_width()
check("the card fits the page width (%d px)" % W, win_w <= W, "window %d" % win_w)
outdir = os.environ.get("OMK_RENDER_DIR")
if outdir:
    os.makedirs(outdir, exist_ok=True)
    g.win.get_pixbuf().savev(os.path.join(outdir, "gpu-card-medium.png"), "png", [], [])
go.clicked() if go is not None else None
spin(1.0)
check("Turn on and restart: the root helper's gpu switch on (its own dry run, plan and fallback)",
      any(c.endswith("omarkable-settings-root gpu switch on") for c in sudo_calls()), repr(sudo_calls()))
check("then the card says the tablet restarts by itself", "Switching the kernel" in "\n".join(texts(g)))

# 3. a refused check: the reason and only OK; Keep closes the card without a switch
g.quit()
open(SUDO_LOG, "w").close()
put(ANSWER, '{"ok": false, "reason": "A reMarkable update is waiting to install; let it finish first."}\n')
g.show("settings")
g.win.show_all()
g.shown(True)  # what command() does when Settings opens
g.settings_switch("display")
spin(1.0)
button(g, "On").clicked()
spin(1.5)
tx = texts(g)
check("a refused check: 'Not possible right now' with the reason, only OK",
      any(t.startswith("Not possible right now: A reMarkable update") for t in tx) and button(g, "OK") is not None
      and button(g, "Turn on and restart") is None, repr(tx[-5:]))
button(g, "OK").clicked()
spin(0.5)
check("OK closes the card, nothing switched", "Turn on the GPU?" not in texts(g)
      and not any(" gpu switch " in c for c in sudo_calls()), repr(sudo_calls()))
put(ANSWER, '{"ok": true}\n')
button(g, "On").clicked()
spin(1.0)
button(g, "Keep software rendering").clicked()
spin(0.5)
check("Keep software rendering closes the card, nothing switched", "Turn on the GPU?" not in texts(g)
      and not any(" gpu switch " in c for c in sudo_calls()))

# 4. a release without the GPU kernel: On grayed out with the reason
put(STATUS, '{"state": "off", "kernel": "omarkable", "gpu_kernel": "missing", '
            '"gpu_kernel_reason": "This omarkable release (kernel v6.12.49-omk2) has no GPU kernel."}\n')
g.show("settings")
spin(1.0)
on = button(g, "On")
check("no GPU kernel in the release: On grayed out, the reason in the note",
      on is not None and not on.get_sensitive() and any("has no GPU kernel" in t for t in texts(g)))
put(STATUS, '{"state": "off", "kernel": "omarkable", "gpu_kernel": "available", "gpu_kernel_reason": ""}\n')

# 5. Settings at the output's size minus the bar: every Interface size, landscape and portrait
for name, w, h, sc in (("small", 1440, 1080, 1.5), ("medium", 1234, 925, 1.75), ("large", 1080, 810, 2.0),
                       ("medium-portrait", 925, 1234, 1.75), ("large-portrait", 810, 1080, 2.0)):
    g.quit()
    SIZE.update(w=w, scale=sc)
    g.win.set_size_request(w, h - BAR)
    g.win.resize(w, h - BAR)
    g.show("settings")
    g.win.show_all()
    g.shown(True)
    g.settings_switch("display")
    spin(1.0)
    aw, ah = g.win.get_allocated_width(), g.win.get_allocated_height()
    ty = 10 ** 6  # the bottom of the Display & power tab button, in the window
    for b in walk(g.page, Gtk.Button):
        xy = b.translate_coordinates(g.win, 0, 0) if b.get_label() == "Display & power" and b.get_mapped() else None
        if xy:
            ty = min(ty, xy[1] + b.get_allocated_height())
    check("%s: Settings fits %dx%d under the bar, its tabs on screen (bottom %d)" % (name, w, h - BAR, ty),
          aw <= w and ah <= h - BAR + 1 and ty < (h - BAR) / 2, "window %dx%d" % (aw, ah))
    if outdir:
        g.win.get_pixbuf().savev(os.path.join(outdir, "settings-%s.png" % name), "png", [], [])

shutil.rmtree(TMP, ignore_errors=True)
if fails:
    print("test-settings-gpu-bar: %d FAILED" % len(fails))
    sys.exit(1)
print("test-settings-gpu-bar: OK")

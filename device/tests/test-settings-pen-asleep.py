#!/usr/bin/python3
"""test-settings-pen-asleep.py: Settings > Display & power, the Marker's charging, awake and asleep
(the owner, 2026-12-30 15:00: "TWO SETTINGS (simple segmented rows like the front light steps)"; penstock lane:
the reMarkable OS's rule, so "Charge the Marker when it is below" Off / 25 / 50 / 60 / 75 %, default 60, and
"Only if the tablet is above" 10 / 25 / 50 / 75 / 90 %, default 25).

  python3 device/tests/test-settings-pen-asleep.py      -> "OK"   (OMK_RENDER_DIR=DIR keeps the PNGs)

Real GTK 3 off screen (no Wayland), the harness of test-settings-gpu-bar.py: omarkable-grid loaded as a
module with gtk-layer-shell stubbed, its window an OffscreenWindow of the output's logical size, the helper
programs faked on PATH. Needs PyGObject with GTK 3 (Homebrew: gtk+3 pygobject3); without it, SKIP.

- full mode: both rows on the Display & power tab under Auto-sleep, each a row of five steps, the defaults
  (60 %, the reMarkable OS's own, and 25 %) selected when nothing is saved, a saved choice selected when
  there is one, an older build's 100 % shown as 75 %; the note says the stock rule (80 %, 30 min, 95 %);
- a tap saves through the root helper (`set OMK_PEN_ASLEEP_BELOW 75`), which accepts exactly these values;
- Off greys out the tablet row (it means nothing then);
- light mode (the reMarkable OS owns the sleep): neither row;
- the rows' names wrap inside the label column and the steps fit beside them at Medium, and in portrait
  at Large; PNGs for a look.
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


if os.environ.get("OMK_PENASLEEP_TEST_CHILD") != "1":
    for py in (sys.executable, "/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"):
        if py and os.path.exists(py) and has_gtk(py):
            env = dict(os.environ, OMK_PENASLEEP_TEST_CHILD="1")
            r = subprocess.run([py, os.path.abspath(__file__)], env=env, stderr=subprocess.PIPE, text=True)
            # GTK's allocation warnings come from the hidden scroll column under OffscreenWindow
            # (main's grid prints them too): not shown, everything else is.
            for ln in r.stderr.splitlines():
                if ln.strip() and not any(w in ln for w in ("gtk_widget_size_allocate", "Negative content width",
                                                            "gtk_main_quit: assertion")):
                    sys.stderr.write(ln + "\n")
            sys.exit(r.returncode)
    print("test-settings-pen-asleep: SKIP (no Python with PyGObject and GTK 3 here: brew install gtk+3 pygobject3)")
    sys.exit(0)

import json  # noqa: E402
import time  # noqa: E402
import types  # noqa: E402

TMP = tempfile.mkdtemp(prefix="omk-penasleep-")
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


def labels_row(g, title):
    labs = [lab for lab in walk(g.page, Gtk.Label) if lab.get_text() == title]
    return labs[-1] if labs else None


def row_buttons(lab):
    """The step buttons beside a row's label, in order."""
    r = lab.get_parent()
    return [b for b in walk(r, Gtk.Button)]


def selected(btns):
    return [b.get_label() for b in btns if b.get_style_context().has_class("on")]


def scroll_to(g, w):
    sw = [x for x in walk(g.page, Gtk.ScrolledWindow)][-1]
    _x, y = w.translate_coordinates(sw.get_child(), 0, 0)
    adj = sw.get_vadjustment()
    adj.set_value(max(0, min(y - 40, adj.get_upper() - adj.get_page_size())))
    spin(0.3)


def shot(g, name):
    d = os.environ.get("OMK_RENDER_DIR") or TMP
    p = os.path.join(d, name)
    pb = g.win.get_pixbuf()
    if pb is not None:
        pb.savev(p, "png", [], [])
    return p


BELOW = "Charge the Marker when it is below"
ABOVE = "Only if the tablet is above"
g = m.Grid("settings")
g.win.set_size_request(W, H - BAR)
g.resident = True
g.show("power")
spin(0.8)
lb, la = labels_row(g, BELOW), labels_row(g, ABOVE)
check("full mode: both rows on Display & power", lb is not None and la is not None, repr(texts(g))[:300])
if lb is not None and la is not None:
    auto = labels_row(g, "Auto-sleep")
    _x, ya = auto.translate_coordinates(g.page, 0, 0)
    _x, yb = lb.translate_coordinates(g.page, 0, 0)
    check("the rows sit under Auto-sleep", yb > ya, "%s %s" % (ya, yb))
    bb, ba = row_buttons(lb), row_buttons(la)
    check("five steps each, in order", [b.get_label() for b in bb] == ["Off", "25 %", "50 %", "60 %", "75 %"]
          and [b.get_label() for b in ba] == ["10 %", "25 %", "50 %", "75 %", "90 %"],
          repr(([b.get_label() for b in bb], [b.get_label() for b in ba])))
    check("nothing saved: 60 % and 25 % selected", selected(bb) == ["60 %"] and selected(ba) == ["25 %"],
          repr((selected(bb), selected(ba))))
    check("the tablet row is live while the Marker row is not Off", all(b.get_sensitive() for b in ba))
    # the names wrap inside the 230 px label column, the steps fit beside them on one line
    check("the long name wraps inside its column", lb.get_allocated_width() <= 242 and lb.get_line_wrap(),
          "width %d" % lb.get_allocated_width())
    x0, y0 = bb[0].translate_coordinates(g.page, 0, 0)
    x4, y4 = bb[-1].translate_coordinates(g.page, 0, 0)
    check("the five steps on one line at Medium", y0 == y4 and x4 + bb[-1].get_allocated_width() <= W,
          "%s %s %s" % (y0, y4, x4))
    scroll_to(g, lb)
    p = shot(g, "pen-asleep-medium.png")
    # a tap saves through the root helper
    before = len(sudo_calls())
    check("the note says the stock rule", any("80 %" in t and "30 min" in t and "95 %" in t for t in texts(g)),
          repr([t for t in texts(g) if "%" in t])[:300])
    bb[4].clicked()
    spin(1.0)
    calls = sudo_calls()[before:]
    check("a tap on 75 % saves it", any("omarkable-settings-root set OMK_PEN_ASLEEP_BELOW 75" in c for c in calls),
          repr(calls))
    lb = labels_row(g, BELOW)
    check("75 % selected after the save", lb is not None and selected(row_buttons(lb)) == ["75 %"],
          repr(selected(row_buttons(lb)) if lb else None))
    # an older build's 100 %: shown as the nearest step, 75 %
    g.conf["OMK_PEN_ASLEEP_BELOW"] = "100"
    g.show("settings")
    spin(0.5)
    lb = labels_row(g, BELOW)
    check("an older build's 100 % shows as 75 %", lb is not None and selected(row_buttons(lb)) == ["75 %"],
          repr(selected(row_buttons(lb)) if lb else None))
    # Off greys out the tablet row
    g.conf["OMK_PEN_ASLEEP_BELOW"] = "off"
    g.conf["OMK_PEN_ASLEEP_TABLET"] = "90"
    g.show("settings")
    spin(0.5)
    lb, la = labels_row(g, BELOW), labels_row(g, ABOVE)
    check("a saved Off and 90 % shown", selected(row_buttons(lb)) == ["Off"] and selected(row_buttons(la)) == ["90 %"],
          repr((selected(row_buttons(lb)), selected(row_buttons(la)))))
    check("Off greys out the tablet row", not any(b.get_sensitive() for b in row_buttons(la)))
    scroll_to(g, lb)
    shot(g, "pen-asleep-off.png")
    # portrait at Large: 810 logical px wide
    g.conf.pop("OMK_PEN_ASLEEP_BELOW", None)
    g.conf.pop("OMK_PEN_ASLEEP_TABLET", None)
    SIZE.update(w=810, scale=2.0)
    g.win.set_size_request(810, 1080 - 50)
    g.show("settings")
    spin(0.6)
    lb = labels_row(g, BELOW)
    bb = row_buttons(lb) if lb else []
    right = max((b.translate_coordinates(g.page, 0, 0)[0] + b.get_allocated_width() for b in bb), default=0)
    check("portrait at Large: the steps stay on the page", lb is not None and right <= 810, "right %d" % right)
    scroll_to(g, lb)
    shot(g, "pen-asleep-portrait-large.png")
    SIZE.update(w=1234, scale=1.75)
# Battery care (chargepolicy, the owner 2026-12-30 22:50-23:05): Charging Full (default) / Limit; Limit to 80 % (default)
# / 90 %, live only under Limit; Overnight Off (default) / On, live only under Full; under the Marker's rows.
CHG, LIM, NIGHT = "Charging", "Limit to", "Overnight"
for k in ("OMK_CHARGE", "OMK_CHARGE_LIMIT", "OMK_CHARGE_OVERNIGHT"):
    g.conf.pop(k, None)
g.show("settings")
spin(0.6)
lc, ll, ln = labels_row(g, CHG), labels_row(g, LIM), labels_row(g, NIGHT)
check("battery care: three rows on Display & power", None not in (lc, ll, ln), repr(texts(g))[:300])
if None not in (lc, ll, ln):
    _x, yabove = labels_row(g, ABOVE).translate_coordinates(g.page, 0, 0)
    _x, yc = lc.translate_coordinates(g.page, 0, 0)
    _x, yl = ll.translate_coordinates(g.page, 0, 0)
    _x, yn = ln.translate_coordinates(g.page, 0, 0)
    check("under the Marker's rows, in order", yabove < yc < yl < yn, repr((yabove, yc, yl, yn)))
    bc, bl, bn = row_buttons(lc), row_buttons(ll), row_buttons(ln)
    check("the steps", [b.get_label() for b in bc] == ["Full", "Limit"] and [b.get_label() for b in bl] == ["80 %", "90 %"]
          and [b.get_label() for b in bn] == ["Off", "On"], repr([[b.get_label() for b in x] for x in (bc, bl, bn)]))
    check("nothing saved: Full, 80 %, Off", (selected(bc), selected(bl), selected(bn)) == (["Full"], ["80 %"], ["Off"]),
          repr((selected(bc), selected(bl), selected(bn))))
    check("Full: the limit greyed out, Overnight live", not any(b.get_sensitive() for b in bl)
          and all(b.get_sensitive() for b in bn))
    check("the note names the night", any("07:00" in t and "80 %" in t for t in texts(g)),
          repr([t for t in texts(g) if "07" in t])[:300])
    scroll_to(g, lc)
    shot(g, "charging-full.png")
    before = len(sudo_calls())
    bn[1].clicked()
    spin(1.0)
    check("a tap on On saves Overnight", any("omarkable-settings-root set OMK_CHARGE_OVERNIGHT on" in c
                                             for c in sudo_calls()[before:]), repr(sudo_calls()[before:]))
    before = len(sudo_calls())
    row_buttons(labels_row(g, CHG))[1].clicked()
    spin(1.0)
    check("a tap on Limit saves it", any("omarkable-settings-root set OMK_CHARGE limit" in c
                                         for c in sudo_calls()[before:]), repr(sudo_calls()[before:]))
    lc, ll, ln = labels_row(g, CHG), labels_row(g, LIM), labels_row(g, NIGHT)
    check("Limit: its steps live, Overnight greyed out", selected(row_buttons(lc)) == ["Limit"]
          and all(b.get_sensitive() for b in row_buttons(ll)) and not any(b.get_sensitive() for b in row_buttons(ln)))
    before = len(sudo_calls())
    row_buttons(ll)[1].clicked()
    spin(1.0)
    check("a tap on 90 % saves it", any("omarkable-settings-root set OMK_CHARGE_LIMIT 90" in c
                                        for c in sudo_calls()[before:]), repr(sudo_calls()[before:]))
    scroll_to(g, labels_row(g, CHG))
    shot(g, "charging-limit-90.png")
    SIZE.update(w=810, scale=2.0)
    g.win.set_size_request(810, 1080 - 50)
    g.show("settings")
    spin(0.6)
    bb = [b for lab in (CHG, LIM, NIGHT) for b in row_buttons(labels_row(g, lab))]
    right = max((b.translate_coordinates(g.page, 0, 0)[0] + b.get_allocated_width() for b in bb), default=0)
    check("battery care in portrait at Large stays on the page", right <= 810, "right %d" % right)
    scroll_to(g, labels_row(g, CHG))
    shot(g, "charging-portrait-large.png")
    SIZE.update(w=1234, scale=1.75)
    g.win.set_size_request(W, H - BAR)
# the root helper accepts exactly these values
import importlib.machinery as _im  # noqa: E402
_l = _im.SourceFileLoader("omkroot_pen", os.path.join(REPO, "rootfs", "bin", "omarkable-settings-root"))
_r = importlib.util.module_from_spec(importlib.util.spec_from_loader(_l.name, _l))
_l.exec_module(_r)
ok = _r.allowed()
check("the root helper saves exactly these steps",
      ok.get("OMK_PEN_ASLEEP_BELOW") == [v for v, _ in m.PEN_ASLEEP_BELOW]
      and ok.get("OMK_PEN_ASLEEP_TABLET") == [v for v, _ in m.PEN_ASLEEP_TABLET], repr(ok.get("OMK_PEN_ASLEEP_BELOW")))
check("the same defaults in Settings and the root helper",
      (_r.PEN_BELOW_DEFAULT, _r.PEN_TABLET_DEFAULT) == (m.PEN_ASLEEP_DEFAULTS["OMK_PEN_ASLEEP_BELOW"],
                                                       m.PEN_ASLEEP_DEFAULTS["OMK_PEN_ASLEEP_TABLET"]))
check("the root helper saves exactly the battery care steps",
      ok.get("OMK_CHARGE") == [v for v, _ in getattr(m, "CHARGING", [])]
      and ok.get("OMK_CHARGE_LIMIT") == [v for v, _ in getattr(m, "CHARGE_LIMITS", [])]
      and ok.get("OMK_CHARGE_OVERNIGHT") == [v for v, _ in getattr(m, "OVERNIGHT", [])], repr(ok.get("OMK_CHARGE")))
# light mode: the reMarkable OS owns the sleep, no rows
m.full_mode = lambda: False
g.show("settings")
spin(0.5)
check("light mode: neither row", labels_row(g, BELOW) is None and labels_row(g, ABOVE) is None)
check("light mode: no battery care rows (the reMarkable OS owns the charger there)",
      labels_row(g, "Charging") is None and labels_row(g, "Overnight") is None)
g.win.destroy()
print("PNGs in " + (os.environ.get("OMK_RENDER_DIR") or TMP))
if fails:
    print("test-settings-pen-asleep: FAILED: " + ", ".join(fails))
    sys.exit(1)
print("test-settings-pen-asleep: OK")

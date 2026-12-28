#!/usr/bin/python3
"""color-typing.py: what typing in a terminal costs on the panel, per key (runs ON the tablet, as root,
full mode, beside the running session).

Opens its own foot window (app id omk-color-probe) floating in the middle of workspace 9, so the
wallpaper shows around it, types KEYS letters into the real Type Folio node (a kernel input event, as
with a person typing; wtype when the folio is detached), one every GAP seconds, and for each key reads:

  first    ms from the key to the first LCDIF frame (the engine starts driving the panel)
  frames   LCDIF frames in the GAP seconds after the key (the fast update plus any cleanup pass)
  fast, gray, color
           the bridge's update counters (omarkable-panel.status) gained over the same time: a color
           count above 0 means the key's change was redrawn with the slower color waveform

Prints one line per key and a summary, closes its own window and goes back to the workspace that was
focused. Never touches another window.

  python3 color-typing.py [--keys 8] [--gap 5] [--label NAME] [--tiled] [--extra N]
  python3 color-typing.py --close 3 [--label NAME]     (a window closing over the wallpaper)
"""
import argparse
import glob
import json
import os
import statistics
import struct
import subprocess
import time

RUN = "/run/user/1000"
APP = "omk-color-probe"
EV_SYN, EV_KEY = 0, 1
KEY_X = 45


def sway(*args):
    sock = (glob.glob(os.path.join(RUN, "sway-ipc.*.sock")) or [""])[0]
    p = subprocess.run(["swaymsg", "-s", sock] + list(args), capture_output=True, text=True, timeout=10)
    return p.stdout


def find(name):
    for n in sorted(os.listdir("/sys/class/input")):
        if n.startswith("event"):
            try:
                with open("/sys/class/input/%s/device/name" % n) as f:
                    if f.read().strip() == name:
                        return "/dev/input/" + n
            except OSError:
                pass
    return None


def status():
    st = {}
    try:
        with open(os.path.join(RUN, "omarkable-panel.status")) as f:
            for line in f:
                k, _, v = line.strip().partition("=")
                st[k] = v
    except OSError:
        pass
    return st


def fresh_status():
    fd = os.open(os.path.join(RUN, "omarkable-panel.ctl"), os.O_WRONLY | os.O_NONBLOCK)
    os.write(fd, b"status\n")
    os.close(fd)
    time.sleep(0.2)
    return status()


def lcdif():
    with open("/proc/interrupts") as f:
        for line in f:
            if "lcdif" in line:
                return sum(int(v) for v in line.split(":", 1)[1].split()[:4] if v.isdigit())
    return -1


def quiet(ms=400, limit=15):
    """Wait until the panel has sent no frame for ms milliseconds."""
    end = time.monotonic() + limit
    last, since = lcdif(), time.monotonic()
    while time.monotonic() < end:
        time.sleep(0.02)
        n = lcdif()
        if n != last:
            last, since = n, time.monotonic()
        elif time.monotonic() - since >= ms / 1000:
            return


def key(node):
    if node:
        fd = os.open(node, os.O_WRONLY)
        t = time.time()
        ev = [(EV_KEY, KEY_X, 1), (EV_SYN, 0, 0), (EV_KEY, KEY_X, 0), (EV_SYN, 0, 0)]
        os.write(fd, b"".join(struct.pack("llHHi", int(t), int((t % 1) * 1e6), a, b, c) for a, b, c in ev))
        os.close(fd)
    else:
        subprocess.Popen(["runuser", "-u", "omk", "--", "env", "XDG_RUNTIME_DIR=" + RUN, "WAYLAND_DISPLAY=wayland-1",
                          "wtype", "x"])


def close_test(a):
    ws = json.loads(sway("-t", "get_workspaces") or "[]")
    back = next((w["name"] for w in ws if w.get("focused")), "1")
    sway("workspace 9")
    rows = []
    for i in range(a.close):
        sway("exec foot --app-id %s" % APP)
        for _ in range(50):
            time.sleep(0.2)
            if APP in sway("-t", "get_tree"):
                break
        sway("[app_id=%s] floating enable, resize set 640 400, move position center" % APP)
        time.sleep(4)
        quiet(600)
        s0, f0 = fresh_status(), lcdif()
        sway("[app_id=%s] kill" % APP)
        time.sleep(6)
        quiet(600)
        f1, s1 = lcdif(), fresh_status()
        d = {k: int(s1.get("updates_" + k, 0)) - int(s0.get("updates_" + k, 0)) for k in ("fast", "gray", "color")}
        rows.append((f1 - f0, d))
        print("%s close %d: frames %d, fast %d, gray %d, color %d" % (a.label, i + 1, f1 - f0, d["fast"], d["gray"],
                                                                      d["color"]))
    print("%s close summary: frames p50 %d, color updates p50 %d" % (
        a.label, statistics.median([r[0] for r in rows]), statistics.median([r[1]["color"] for r in rows])))
    sway("workspace %s" % back)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--keys", type=int, default=8)
    ap.add_argument("--gap", type=float, default=5.0)
    ap.add_argument("--label", default="run")
    ap.add_argument("--tiled", action="store_true", help="leave the window tiled (it then covers the workspace)")
    ap.add_argument("--extra", type=int, default=0, help="open this many small floating terminals around it first")
    ap.add_argument("--close", type=int, default=0,
                    help="instead of typing: open and close the floating window this many times, and count what the"
                         " uncovered wallpaper cost (color passes, LCDIF frames in the 6 s after the close)")
    a = ap.parse_args()
    if a.close:
        return close_test(a)
    ws = json.loads(sway("-t", "get_workspaces") or "[]")
    back = next((w["name"] for w in ws if w.get("focused")), "1")
    disp = {}
    try:
        with open(os.path.join(RUN, "omarkable-display.json")) as f:
            disp = json.load(f)
    except (OSError, ValueError):
        pass
    sway("workspace 9")
    for i in range(a.extra):
        # small floating terminals around the screen's edge: the wallpaper between them breaks into
        # many pieces (the session used to send the whole workspace past 16)
        sway("exec foot --app-id %s-x%d" % (APP, i))
        time.sleep(1.5)
        sway("[app_id=%s-x%d] floating enable, resize set 220 140, move position %d %d" % (
            APP, i, 20 + (i % 4) * 300, 60 + (i // 4) * 640))
    sway("exec foot --app-id %s" % APP)
    for _ in range(50):
        time.sleep(0.2)
        if APP in sway("-t", "get_tree"):
            break
    if not a.tiled:
        sway("[app_id=%s] floating enable, resize set 640 400, move position center" % APP)
    time.sleep(3)
    node = find("rM_Keyboard")
    quiet(800)
    rows = []
    for i in range(a.keys):
        quiet(400)
        s0, f0 = fresh_status(), lcdif()
        quiet(300)
        f0 = lcdif()
        t0 = time.monotonic()
        key(node)
        first = None
        while time.monotonic() - t0 < a.gap:
            n = lcdif()
            if first is None and n != f0:
                first = (time.monotonic() - t0) * 1000
            time.sleep(0.002 if first is None else 0.05)
        f1 = lcdif()
        s1 = fresh_status()
        d = {k: int(s1.get("updates_" + k, 0)) - int(s0.get("updates_" + k, 0)) for k in ("fast", "gray", "color", "pen")}
        rows.append((first, f1 - f0, d))
        print("%s key %d: first %s ms, frames %d, fast %d, gray %d, color %d" % (
            a.label, i + 1, "%.0f" % first if first is not None else "-", f1 - f0, d["fast"], d["gray"], d["color"]))
    st = fresh_status()
    firsts = [r[0] for r in rows if r[0] is not None]
    print("%s summary: input %s, color %s apps %s, zones %s; first p50 %.0f ms (min %.0f, max %.0f), frames p50 %d,"
          " color passes %d of %d keys" % (
              a.label, "folio" if node else "wtype", disp.get("color"), disp.get("color_apps"),
              ";".join(st.get("zone%d" % z, "") for z in range(int(st.get("zones", 0) or 0))),
              statistics.median(firsts) if firsts else -1, min(firsts) if firsts else -1, max(firsts) if firsts else -1,
              statistics.median([r[1] for r in rows]) if rows else -1, sum(1 for r in rows if r[2]["color"] > 0), len(rows)))
    sway("[app_id=%s] kill" % APP)
    if a.extra:
        sway("[app_id=^%s-x] kill" % APP)
    time.sleep(0.5)
    sway("workspace %s" % back)


if __name__ == "__main__":
    main()

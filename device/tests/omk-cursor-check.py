#!/usr/bin/python3
"""omk-cursor-check.py: the mouse cursor on the tablet, checked with virtual devices (docs/pen.md,
"The mouse cursor"). Runs on the tablet as root in a running full-mode session; changes nothing
that outlives it (its uinput devices go away at the end, the cursor is left hidden).

  omk-cursor-check.py [--user omk]

What the panel shows is read from the bridge's own image of it (`dump` on its control FIFO,
omarkable-panel.ppm), compared in the panel's middle half, where the cursor is parked (the bar and
its clock sit at an edge). sway's view is grim -c (the cursor drawn in, as the bridge asks while a
mouse is connected).
1. No mouse: the bridge says cursor=off, grim -c shows no cursor at the spot.
2. A virtual USB mouse (omk-uinput-mouse.py) is plugged in and moved: omarkable-display logs
   "cursor shown", the bridge says cursor=on, grim -c and the panel show the cursor, a small
   rectangle (at most 160 x 160 panel pixels).
3. The mouse is unplugged: "cursor hidden" is logged, the bridge says cursor=off, and within 1.5 s
   grim -c and the panel's rectangle where the cursor was equal the images taken before (nothing left).
4. The pen hovers over the middle (proximity events written into the real digitizer node, "Elan
   marker input", as the pen itself sends them), then a virtual touch screen taps it: the panel never
   changes in the middle, the bridge stays at cursor=off. While the pen is near, nothing asks sway for
   the cursor: a client that does (grim -c, overlay_cursor 1) makes sway draw it into the frames every
   client gets at the same time, the bridge's included, and that client's cursor, not the pen's, is
   what an earlier version of this check saw on the panel (docs/pen.md, "The mouse cursor").
Prints one PASS or FAIL line per step and exits non-zero on any FAIL.
"""
import argparse
import fcntl
import importlib.machinery
import importlib.util
import json
import os
import struct
import subprocess
import sys
import threading
import time

HERE = os.path.dirname(os.path.abspath(__file__))
_l = importlib.machinery.SourceFileLoader("omkmouse", os.path.join(HERE, "omk-uinput-mouse.py"))
_spec = importlib.util.spec_from_loader("omkmouse", _l)
assert _spec is not None
M = importlib.util.module_from_spec(_spec)
_l.exec_module(M)

UI_SET_ABSBIT = 0x40045567
UI_DEV_SETUP = 0x405C5503   # struct uinput_setup: input_id, name[80], ff_effects_max
UI_ABS_SETUP = 0x401C5504   # struct uinput_abs_setup: code, input_absinfo (with the resolution libinput needs)
UI_SET_PROPBIT = 0x4004556E
EV_ABS = 3
ABS_X, ABS_Y, ABS_PRESSURE = 0, 1, 0x18
BTN_TOOL_PEN, BTN_TOUCH, BTN_STYLUS = 0x140, 0x14A, 0x14B
INPUT_PROP_DIRECT = 1
LOG = "/var/lib/omarkable/state/logs/user/display.log"  # omarkable-display's log


class Session:
    def __init__(self, user):
        self.user = user
        self.env = ("XDG_RUNTIME_DIR=/run/user/1000 SWAYSOCK=$(ls /run/user/1000/sway-ipc.*.sock | head -n 1) "
                    "WAYLAND_DISPLAY=$(cd /run/user/1000 && ls wayland-? | head -n 1)")

    def run(self, cmd):
        return subprocess.run(["su", self.user, "-c", "%s %s" % (self.env, cmd)], capture_output=True, text=True,
                              timeout=60).stdout

    def sway(self, *args):
        return self.run("swaymsg " + " ".join("'%s'" % a for a in args))

    def grim(self, box, cursor=False):
        """The region (x, y, w, h in logical pixels) as raw RGB rows: overlay_cursor 0 by default, the way
        the bridge reads frames; cursor=True asks sway to draw the cursor in (grim -c)."""
        flag = "-c " if cursor else ""
        out = subprocess.run(["su", self.user, "-c", "%s grim %s-t ppm -g '%d,%d %dx%d' -" % ((self.env, flag) + box)],
                             capture_output=True, timeout=60).stdout
        parts = out.split(b"\n", 3)  # P6, "W H", 255, data
        return parts[3] if len(parts) == 4 else b""


def differ(a, b):
    if len(a) != len(b) or not a:
        return -1
    return sum(1 for i in range(0, len(a), 3) if a[i:i + 3] != b[i:i + 3])


EV_SYN = 0
EVIOCGABS = 0x80184540      # _IOR('E', 0x40 + axis, struct input_absinfo)
PEN_NAME = "Elan marker input"
INPUT_EVENT = struct.Struct("llHHi")  # struct input_event on aarch64: timeval, type, code, value


def digitizer_node(devices=None, name=PEN_NAME):
    """The event node of the input device called name, from /proc/bus/input/devices (or its text)."""
    if devices is None:
        with open("/proc/bus/input/devices") as f:
            devices = f.read()
    for block in devices.split("\n\n"):
        if 'N: Name="%s"' % name not in block:
            continue
        for ln in block.splitlines():
            if ln.startswith("H: Handlers="):
                for w in ln.split("=", 1)[1].split():
                    if w.startswith("event"):
                        return "/dev/input/" + w
    return None


def middle_of(rx, ry):
    """The digitizer's middle: the screen's middle in every rotation (the axes only swap or mirror)."""
    return (rx[0] + rx[1]) // 2, (ry[0] + ry[1]) // 2


class TabletIO:
    """The real pen: events written into its evdev node go through the input core, libinput and sway
    exactly as the pen's own (docs/pen.md, the synthetic pen); the panel from the bridge's image."""

    def __init__(self):
        self.fd = -1

    def open(self):
        node = digitizer_node()
        if not node:
            raise SystemExit("no %s device" % PEN_NAME)
        self.fd = os.open(node, os.O_RDWR)
        rng = []
        for axis in (ABS_X, ABS_Y):
            buf = bytearray(24)
            fcntl.ioctl(self.fd, EVIOCGABS + axis, buf)
            _, lo, hi = struct.unpack("3i", bytes(buf[:12]))
            rng.append((lo, hi))
        return middle_of(rng[0], rng[1])

    def emit(self, evs):
        os.write(self.fd, b"".join(INPUT_EVENT.pack(0, 0, t, c, v) for t, c, v in evs))

    def close(self):
        if self.fd >= 0:
            os.close(self.fd)
            self.fd = -1

    def dump(self):
        return panel_dump()

    def bridge(self):
        return bridge_cursor()


def pen_hover_step(s, report, poff, io=None, seconds=3.0):
    """The pen hovers over the panel's middle for seconds, never touching; only the bridge's own image of
    the panel is read meanwhile (never grim -c: see the module's step 4). PASS when no panel image
    changed in the middle and the bridge stayed at cursor=off, and again once the pen has left."""
    io = io or TabletIO()
    mid = io.open() or (5590, 7670)
    stop = threading.Event()

    def hover():
        cx, cy = mid
        io.emit([(M.EV_KEY, BTN_TOOL_PEN, 1), (EV_ABS, ABS_X, cx), (EV_ABS, ABS_Y, cy), (EV_SYN, 0, 0)])
        i = 0
        while not stop.is_set():
            io.emit([(EV_ABS, ABS_X, cx + (i % 40) * 8), (EV_ABS, ABS_Y, cy + (i % 40) * 8), (EV_SYN, 0, 0)])
            i += 1
            time.sleep(1 / 200)
        io.emit([(M.EV_KEY, BTN_TOOL_PEN, 0), (EV_SYN, 0, 0)])

    th = threading.Thread(target=hover)
    dumps, bridge = [], []
    try:
        th.start()
        t_end = time.monotonic() + seconds
        while time.monotonic() < t_end or not dumps:
            dumps.append(middle_diff(poff, io.dump()))
            bridge.append(io.bridge())
    finally:
        stop.set()
        th.join()
        io.close()
    seen = [d for d in dumps if d[0] > 0]
    report(not seen and set(bridge) == {"off"},
           "pen hovering (real digitizer node): %d of %d panel images changed in the middle %s, bridge cursor=%s"
           % (len(seen), len(dumps), seen[:3], ",".join(sorted(set(bridge)))))
    time.sleep(1.5 if seconds >= 1 else 0)
    left = middle_diff(poff, io.dump())
    report(left[0] == 0, "pen gone: the panel's middle as before (%d pixels differ)" % left[0])


def log_tail(n0):
    try:
        with open(LOG, errors="replace") as f:
            return [ln.strip() for ln in f.readlines()[n0:] if "cursor " in ln]
    except OSError:
        return []


def log_len():
    try:
        with open(LOG, errors="replace") as f:
            return len(f.readlines())
    except OSError:
        return 0


RUN = "/run/user/1000"
ABS_MT_SLOT, ABS_MT_POSITION_X, ABS_MT_POSITION_Y, ABS_MT_TRACKING_ID = 0x2F, 0x35, 0x36, 0x39


def panel_dump():
    """The bridge's image of the panel: (width, height, RGB bytes), or None."""
    ppm = os.path.join(RUN, "omarkable-panel.ppm")
    try:
        t0 = os.stat(ppm).st_mtime_ns
    except OSError:
        t0 = 0
    with open(os.path.join(RUN, "omarkable-panel.ctl"), "w") as f:
        f.write("dump\n")
    for _ in range(50):
        time.sleep(0.1)
        try:
            if os.stat(ppm).st_mtime_ns != t0:
                time.sleep(0.2)
                break
        except OSError:
            pass
    with open(ppm, "rb") as f:
        data = f.read()
    parts = data.split(b"\n", 3)
    if len(parts) != 4:
        return None
    pw, ph = (int(v) for v in parts[1].split())
    return pw, ph, parts[3]


def middle_diff(a, b, box=None):
    """Pixels that differ between two dumps inside box (x0, y0, x1, y1; default the panel's middle half)
    and their bounding box."""
    pw, ph = a[0], a[1]
    x0, y0, x1, y1 = box or (pw // 4, ph // 4, 3 * pw // 4, 3 * ph // 4)
    n, bb = 0, None
    for y in range(y0, y1):
        ra = a[2][(y * pw + x0) * 3:(y * pw + x1) * 3]
        rb = b[2][(y * pw + x0) * 3:(y * pw + x1) * 3]
        if ra == rb:
            continue
        for x in range(x1 - x0):
            if ra[x * 3:x * 3 + 3] != rb[x * 3:x * 3 + 3]:
                n += 1
                X = x0 + x
                bb = (X, y, X + 1, y + 1) if bb is None else (min(bb[0], X), min(bb[1], y), max(bb[2], X + 1),
                                                              max(bb[3], y + 1))
    return n, bb


def bridge_cursor():
    try:
        with open(os.path.join(RUN, "omarkable-panel.status")) as f:
            for ln in f:
                if ln.startswith("cursor="):
                    return ln.strip().split("=", 1)[1]
    except OSError:
        pass
    return "?"


def touch_device():
    fd = os.open("/dev/uinput", os.O_WRONLY | os.O_NONBLOCK)
    fcntl.ioctl(fd, M.UI_SET_EVBIT, M.EV_KEY)
    fcntl.ioctl(fd, M.UI_SET_EVBIT, EV_ABS)
    fcntl.ioctl(fd, M.UI_SET_KEYBIT, BTN_TOUCH)
    for a in (ABS_X, ABS_Y, ABS_MT_SLOT, ABS_MT_POSITION_X, ABS_MT_POSITION_Y, ABS_MT_TRACKING_ID):
        fcntl.ioctl(fd, UI_SET_ABSBIT, a)
    fcntl.ioctl(fd, UI_SET_PROPBIT, INPUT_PROP_DIRECT)
    for code, mx, res in ((ABS_X, 1619, 10), (ABS_Y, 2159, 10), (ABS_MT_SLOT, 9, 0), (ABS_MT_POSITION_X, 1619, 10),
                          (ABS_MT_POSITION_Y, 2159, 10), (ABS_MT_TRACKING_ID, 65535, 0)):
        fcntl.ioctl(fd, UI_ABS_SETUP, struct.pack("H2x6i", code, 0, 0, mx, 0, 0, res))
    fcntl.ioctl(fd, UI_DEV_SETUP, struct.pack("HHHH80sI", 0x06, 0x1234, 0x567A, 1, b"omarkable test touch", 0))
    fcntl.ioctl(fd, M.UI_DEV_CREATE)
    return fd


def main(argv):
    ap = argparse.ArgumentParser()
    ap.add_argument("--user", default="omk")
    a = ap.parse_args(argv)
    s = Session(a.user)
    fails = 0

    def report(ok, what):
        nonlocal fails
        fails += 0 if ok else 1
        print("%s %s" % ("PASS" if ok else "FAIL", what), flush=True)

    out = json.loads(s.run("swaymsg -r -t get_outputs") or "[]")[0]
    w, h = out["rect"]["width"], out["rect"]["height"]
    cx, cy = w // 2, h // 2
    box = (cx - 8, cy - 8, 64, 64)  # logical pixels around the cursor's hotspot
    print("output %dx%d logical, scale %s, spot %s" % (w, h, out.get("scale"), box), flush=True)
    s.sway("seat", "seat0", "cursor", "set", str(w - 1), str(h - 1))
    time.sleep(0.5)
    base = s.grim(box, cursor=True)
    s.sway("seat", "seat0", "cursor", "set", str(cx), str(cy))
    time.sleep(0.5)
    d = differ(base, s.grim(box, cursor=True))
    pbase = panel_dump()
    report(d == 0 and bridge_cursor() == "off",
           "no mouse: grim -c shows no cursor at the spot (%d pixels differ), bridge cursor=%s" % (d, bridge_cursor()))

    n0 = log_len()
    mouse = subprocess.Popen([sys.executable, os.path.join(HERE, "omk-uinput-mouse.py"), "--hold", "5",
                              "--move", "1,0", "--move", "-1,0"], stdout=subprocess.PIPE, text=True)
    assert mouse.stdout is not None
    lines = []
    lines.append(mouse.stdout.readline().strip())       # created
    lines.append(mouse.stdout.readline().strip())       # moved 1,0
    lines.append(mouse.stdout.readline().strip())       # moved -1,0
    s.sway("seat", "seat0", "cursor", "set", str(cx), str(cy))
    time.sleep(1.0)
    dc = differ(base, s.grim(box, cursor=True))
    pon = panel_dump()
    n_on, bb = middle_diff(pbase, pon)
    small = bb is not None and bb[2] - bb[0] <= 160 and bb[3] - bb[1] <= 160
    report(bridge_cursor() == "on", "mouse plugged in: bridge cursor=%s" % bridge_cursor())
    report(dc > 100, "mouse plugged in: grim -c shows the cursor (%d pixels differ)" % dc)
    report(n_on > 100 and small, "mouse plugged in: the panel shows the cursor (%d pixels in %s)" % (n_on, bb))
    report(any("cursor shown" in ln for ln in log_tail(n0)), "display.log: %s" % (log_tail(n0) or ["nothing"])[-1])
    lines.append(mouse.stdout.readline().strip())       # removed
    t_removed = time.monotonic()
    mouse.wait(timeout=30)
    time.sleep(1.0)
    d = differ(base, s.grim(box, cursor=True))
    poff = panel_dump()
    gone = time.monotonic() - t_removed
    left = middle_diff(pbase, poff, bb)[0] if bb else -1
    report(d == 0, "mouse unplugged: grim -c shows no cursor %.1f s later (%d pixels differ)" % (gone, d))
    report(left == 0, "mouse unplugged: nothing left on the panel where the cursor was (%d pixels differ in %s)"
           % (left, bb))
    report(bridge_cursor() == "off", "mouse unplugged: bridge cursor=%s" % bridge_cursor())
    report(any("cursor hidden" in ln for ln in log_tail(n0)), "display.log: %s" % (log_tail(n0) or ["nothing"])[-1])
    print("mouse: %s" % ", ".join(lines), flush=True)

    # The pen hovers over the spot: sway moves the cursor with it; the bridge never asks for it.
    pen_hover_step(s, report, poff)

    # A virtual touch screen taps the spot (the real one may be off for palm rejection).
    fd = touch_device()
    try:
        time.sleep(1.5)
        tx, ty = int(cx / w * 1619), int(cy / h * 2159)
        dumps = []
        for i in range(4):
            M.emit(fd, EV_ABS, ABS_MT_SLOT, 0)
            M.emit(fd, EV_ABS, ABS_MT_TRACKING_ID, 100 + i)
            M.emit(fd, EV_ABS, ABS_MT_POSITION_X, tx)
            M.emit(fd, EV_ABS, ABS_MT_POSITION_Y, ty)
            M.emit(fd, M.EV_KEY, BTN_TOUCH, 1)
            M.emit(fd, EV_ABS, ABS_X, tx)
            M.emit(fd, EV_ABS, ABS_Y, ty)
            M.emit(fd, M.EV_SYN, 0, 0)
            time.sleep(0.05)
            M.emit(fd, EV_ABS, ABS_MT_TRACKING_ID, -1)
            M.emit(fd, M.EV_KEY, BTN_TOUCH, 0)
            M.emit(fd, M.EV_SYN, 0, 0)
            time.sleep(0.4)
            dumps.append(middle_diff(poff, panel_dump(), bb)[0] if bb else -1)
        inputs = json.loads(s.run("swaymsg -r -t get_inputs") or "[]")
        is_touch = any(i.get("type") == "touch" and "test_touch" in i.get("identifier", "") for i in inputs)
        report(all(d == 0 for d in dumps) and bridge_cursor() == "off",
               "touch taps: the panel where the cursor was stays clean %s, bridge cursor=%s (a sway touch device: %s)"
               % (dumps, bridge_cursor(), is_touch))
    finally:
        fcntl.ioctl(fd, M.UI_DEV_DESTROY)
        os.close(fd)
    print("ALL PASS" if not fails else "%d FAILED" % fails)
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

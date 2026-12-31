#!/usr/bin/python3
"""pen-panel.py: on-tablet checks of the pen fast path, the gestures and palm rejection, with no
person at the tablet. Runs as root in full mode (or in the light-mode chroot, root on the stock side).

Synthetic pen and finger input goes into the REAL digitizer nodes (writing input_event records into
/dev/input/eventN makes the kernel inject them as if the device had sent them), so it takes the path a
real pen takes: the bridge's own pen reader, libinput in sway, the app. Output pixels are turned into
raw digitizer coordinates with the bridge's rotation (its status file), like device/tests/omk-touchtap.py.

  pen-panel.py write [--mode on|off|0..5] [--strokes N] [--rate HZ] [--box X,Y,W,H] [--ink on|off]
                     [--dump DIR]
        write handwriting-like strokes (lines and waves, the pen hovering between them) and report,
        as one JSON line: the bridge's ink latency for the stroke group (evdev event to the swap that
        held the ink: points, p50, p90, max, not swapped), the bridge's update counters during the
        writing and after the lift (pen, fast, gray, color, full), and LCDIF frames (the display
        controller's interrupts: what the panel really drove) during the writing and in the 3 s after.
        --mode on: the pen fast path (pen waveform, mode 0), off: the bridge without it (as before
        0.3.0), a number: the pen path with that engine mode.
        --ink on: direct ink (the bridge side of OMK_FEAT_DIRECT_INK) with the box as its ink zone,
        off: without it; the JSON then splits the latency: ink_last (evdev event to the provisional
        swap: swaps, p50, p90, max ms) beside pen_last (evdev event to the swap of the app's frame), and
        the reconcile's counts (ink_confirmed, ink_expired, ink_gate). Without --ink the switch stays as
        it is. --dump DIR: the panel image (the bridge's `dump`) mid-stroke and 3 s after the lift, as
        DIR/mid.ppm and DIR/after.ppm (no leftovers: after.ppm against a dump of the app's frame).
  pen-panel.py hold SECS [--x X --y Y]      the pen tip down and still for SECS (rotation hold test)
  pen-panel.py hover SECS                   the pen near the panel, tip up, for SECS
  pen-panel.py edge top|bottom|left|right [--pen]   an edge swipe (finger, or the pen)
  pen-panel.py twotap X Y                   a two-finger tap around output pixel X,Y
  pen-panel.py press X Y [SECS]             a finger held still (long press, default 0.9 s)
  pen-panel.py tap X Y                      a finger tap
  pen-panel.py palm X Y                     a finger tap while the pen hovers 2 cm away (palm rejection)
  options: --run DIR (default /run/user/1000: the bridge's status file and control FIFO)
"""
import fcntl
import json
import math
import os
import struct
import sys
import threading
import time

EV_SYN, EV_KEY, EV_ABS = 0, 1, 3
BTN_TOUCH, BTN_TOOL_PEN = 0x14A, 0x140
ABS_X, ABS_Y, ABS_PRESSURE, ABS_DISTANCE = 0, 1, 0x18, 0x19
ABS_MT_SLOT, ABS_MT_X, ABS_MT_Y, ABS_MT_ID = 0x2F, 0x35, 0x36, 0x39
RUN = "/run/user/1000"


def find(name):
    for n in sorted(os.listdir("/sys/class/input")):
        if n.startswith("event"):
            try:
                with open("/sys/class/input/%s/device/name" % n) as f:
                    if f.read().strip() == name:
                        return "/dev/input/" + n
            except OSError:
                pass
    sys.exit("no input device named %r" % name)


def absmax(fd, code):
    buf = bytearray(24)
    fcntl.ioctl(fd, 0x80184540 + code, buf)
    return struct.unpack("6i", buf)[2]


def emit(fd, events):
    t = time.time()
    os.write(fd, b"".join(struct.pack("llHHi", int(t), int((t % 1) * 1e6), ty, co, va) for ty, co, va in events))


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


def ctl(*lines):
    fd = os.open(os.path.join(RUN, "omarkable-panel.ctl"), os.O_WRONLY | os.O_NONBLOCK)
    os.write(fd, ("\n".join(lines) + "\n").encode())
    os.close(fd)


def fresh_status(wait=0.3):
    ctl("status")
    time.sleep(wait)
    return status()


def lcdif():
    with open("/proc/interrupts") as f:
        for line in f:
            if "lcdif" in line:
                return sum(int(v) for v in line.split(":", 1)[1].split()[:4] if v.isdigit())
    return -1


def geometry():
    st = status()
    rot = int(st.get("rotate", "90"))
    w, h = (int(v) for v in st.get("source", "2160x1620").split("x"))
    return rot, w, h


def to_unit(x, y, w, h, rot):
    """Output pixel -> (u, v) in 0..1 along the panel's portrait width and height."""
    if rot == 90:
        return 1 - (y + 0.5) / h, (x + 0.5) / w
    if rot == 270:
        return (y + 0.5) / h, 1 - (x + 0.5) / w
    if rot == 180:
        return 1 - (x + 0.5) / w, 1 - (y + 0.5) / h
    return (x + 0.5) / w, (y + 0.5) / h


class Pen:
    def __init__(self):
        self.fd = os.open(find("Elan marker input"), os.O_RDWR)
        self.mx, self.my = absmax(self.fd, ABS_X), absmax(self.fd, ABS_Y)
        self.rot, self.w, self.h = geometry()

    def raw(self, x, y):
        u, v = to_unit(x, y, self.w, self.h, self.rot)
        return round(u * self.mx), round(v * self.my)

    def near(self, x, y):
        rx, ry = self.raw(x, y)
        emit(self.fd, [(EV_KEY, BTN_TOOL_PEN, 1), (EV_ABS, ABS_X, rx), (EV_ABS, ABS_Y, ry), (EV_ABS, ABS_DISTANCE, 40),
                       (EV_ABS, ABS_PRESSURE, 0), (EV_SYN, 0, 0)])

    def down(self, x, y):
        rx, ry = self.raw(x, y)
        emit(self.fd, [(EV_ABS, ABS_X, rx), (EV_ABS, ABS_Y, ry), (EV_ABS, ABS_DISTANCE, 0), (EV_ABS, ABS_PRESSURE, 1800),
                       (EV_KEY, BTN_TOUCH, 1), (EV_SYN, 0, 0)])

    def move(self, x, y, pressure=1800):
        rx, ry = self.raw(x, y)
        emit(self.fd, [(EV_ABS, ABS_X, rx), (EV_ABS, ABS_Y, ry), (EV_ABS, ABS_PRESSURE, pressure), (EV_SYN, 0, 0)])

    def up(self):
        emit(self.fd, [(EV_ABS, ABS_PRESSURE, 0), (EV_KEY, BTN_TOUCH, 0), (EV_ABS, ABS_DISTANCE, 40), (EV_SYN, 0, 0)])

    def away(self):
        emit(self.fd, [(EV_KEY, BTN_TOOL_PEN, 0), (EV_SYN, 0, 0)])

    def stroke(self, pts, rate):
        dt = 1.0 / rate
        self.near(*pts[0])
        time.sleep(0.03)
        self.down(*pts[0])
        t = time.monotonic()
        for x, y in pts[1:]:
            t += dt
            time.sleep(max(0.0, t - time.monotonic()))
            self.move(x, y)
        time.sleep(dt)
        self.up()


class Finger:
    def __init__(self):
        self.fd = os.open(find("Elan touch input"), os.O_RDWR)
        self.mx, self.my = absmax(self.fd, ABS_MT_X), absmax(self.fd, ABS_MT_Y)
        self.rot, self.w, self.h = geometry()
        self.tid = 5000

    def raw(self, x, y):
        u, v = to_unit(x, y, self.w, self.h, self.rot)
        return round(u * self.mx), round(v * self.my)

    def set(self, slot, x, y, down=None):
        ev = [(EV_ABS, ABS_MT_SLOT, slot)]
        if down is True:
            self.tid += 1
            ev.append((EV_ABS, ABS_MT_ID, self.tid))
        if down is False:
            ev.append((EV_ABS, ABS_MT_ID, -1))
        else:
            rx, ry = self.raw(x, y)
            ev += [(EV_ABS, ABS_MT_X, rx), (EV_ABS, ABS_MT_Y, ry)]
        return ev

    def frame(self, ev, touching):
        emit(self.fd, ev + [(EV_KEY, BTN_TOUCH, 1 if touching else 0), (EV_SYN, 0, 0)])

    def path(self, pts, dt=0.02):
        self.frame(self.set(0, *pts[0], down=True), True)
        for x, y in pts[1:]:
            time.sleep(dt)
            self.frame(self.set(0, x, y), True)
        time.sleep(dt)
        self.frame(self.set(0, 0, 0, down=False), False)


def handwriting(box, n):
    """Lines and waves inside box (x, y, w, h), one stroke per line of 'text'."""
    x0, y0, w, h = box
    strokes = []
    rows = max(1, n)
    for i in range(rows):
        y = y0 + h * (i + 0.5) / rows
        pts = []
        steps = 180
        for k in range(steps + 1):
            f = k / steps
            pts.append((x0 + w * f, y + (h / rows) * 0.25 * math.sin(f * math.pi * 10) * (1 if i % 2 else 0.4)))
        strokes.append(pts)
    return strokes


def counters(st):
    return {k: int(st.get("updates_" + k, 0) or 0) for k in ("pen", "fast", "gray", "color", "full")}


def panel_dump(dest):
    """The bridge's panel image (its `dump` command) copied to dest."""
    src = os.path.join(RUN, "omarkable-panel.ppm")
    try:
        before = os.stat(src).st_mtime
    except OSError:
        before = 0
    ctl("dump")
    for _ in range(40):
        time.sleep(0.05)
        try:
            if os.stat(src).st_mtime != before:
                break
        except OSError:
            pass
    time.sleep(0.1)
    with open(src, "rb") as a, open(dest, "wb") as b:
        b.write(a.read())


def write(args):
    mode, n, rate, box, ink, dump = "on", 4, 240, None, None, None
    while args:
        o = args.pop(0)
        if o == "--mode":
            mode = args.pop(0)
        elif o == "--strokes":
            n = int(args.pop(0))
        elif o == "--rate":
            rate = int(args.pop(0))
        elif o == "--box":
            box = tuple(int(v) for v in args.pop(0).split(","))
        elif o == "--ink":
            ink = args.pop(0)
        elif o == "--dump":
            dump = args.pop(0)
    rot, w, h = geometry()
    box = box or (int(w * 0.30), int(h * 0.35), int(w * 0.40), int(h * 0.35))
    if mode == "off":
        ctl("pen off")
    else:
        ctl("pen on", "pen-mode %d" % (0 if mode == "on" else int(mode)), "pen-stats on")
    if ink == "on":
        ctl("ink-zone %d,%d,%d,%d" % box, "ink on")
    elif ink == "off":
        ctl("ink off", "ink-zone none")
    time.sleep(1.5)
    pen = Pen()
    st0 = fresh_status()
    f0 = lcdif()
    t0 = time.monotonic()
    points = 0
    strokes = list(handwriting(box, n))
    if dump and strokes:
        os.makedirs(dump, exist_ok=True)
        # mid-stroke: halfway through the first stroke's reports
        threading.Timer(len(strokes[0]) / 2.0 / rate, lambda: panel_dump(os.path.join(dump, "mid.ppm"))).start()
    for s in strokes:
        pen.stroke(s, rate)
        points += len(s)
        time.sleep(0.2)  # hovering between words
    pen.away()
    t1 = time.monotonic()
    st1 = fresh_status(0.05)
    f1 = lcdif()
    time.sleep(3.0)
    st2 = fresh_status()
    f2 = lcdif()
    if dump:
        panel_dump(os.path.join(dump, "after.ppm"))
    c0, c1, c2 = counters(st0), counters(st1), counters(st2)
    out = {"mode": mode, "pen_mode": st2.get("pen_mode"), "rotate": rot, "strokes": n, "points": points,
           "rate": rate, "seconds": round(t1 - t0, 2), "pen_last": st2.get("pen_last", ""),
           "writing": {k: c1[k] - c0[k] for k in c0}, "after_lift": {k: c2[k] - c1[k] for k in c0},
           "lcdif_writing": f1 - f0, "lcdif_after": f2 - f1, "pen_state": st2.get("pen"),
           "ink": st2.get("ink", "absent"), "ink_last": st2.get("ink_last", ""), "ink_gate": st2.get("ink_gate"),
           "ink_swaps": int(st2.get("updates_ink", 0) or 0) - int(st0.get("updates_ink", 0) or 0),
           "ink_confirmed": st2.get("ink_confirmed"), "ink_expired": st2.get("ink_expired")}
    print(json.dumps(out), flush=True)


def hold(args):
    secs = float(args.pop(0)) if args else 5.0
    rot, w, h = geometry()
    x, y = w * 0.5, h * 0.5
    while args:
        o = args.pop(0)
        if o == "--x":
            x = float(args.pop(0))
        elif o == "--y":
            y = float(args.pop(0))
    pen = Pen()
    pen.near(x, y)
    time.sleep(0.03)
    pen.down(x, y)
    end = time.monotonic() + secs
    while time.monotonic() < end:  # keep reporting, like a resting pen
        time.sleep(0.05)
        pen.move(x, y)
    pen.up()
    time.sleep(0.03)
    pen.away()
    print(json.dumps({"held": secs, "flag_after": os.path.exists(os.path.join(RUN, "omarkable-pen.active"))}))


def hover(args):
    secs = float(args.pop(0)) if args else 3.0
    rot, w, h = geometry()
    pen = Pen()
    end = time.monotonic() + secs
    while time.monotonic() < end:
        pen.near(w * 0.8, h * 0.5)
        time.sleep(0.05)
    pen.away()


def edge(args):
    side = args.pop(0)
    use_pen = "--pen" in args
    rot, w, h = geometry()
    a, b = {"top": ((0.5, 0.002), (0.5, 0.30)), "bottom": ((0.5, 0.998), (0.5, 0.70)),
            "left": ((0.002, 0.5), (0.30, 0.5)), "right": ((0.998, 0.5), (0.70, 0.5))}[side]
    pts = [((a[0] + (b[0] - a[0]) * i / 14) * w, (a[1] + (b[1] - a[1]) * i / 14) * h) for i in range(15)]
    if use_pen:
        Pen().stroke(pts, 60)
        time.sleep(0.03)
        Pen().away()
    else:
        Finger().path(pts)
    print("edge %s %s" % (side, "pen" if use_pen else "finger"))


def twotap(args):
    x, y = float(args[0]), float(args[1])
    f = Finger()
    f.frame(f.set(0, x, y, down=True), True)
    time.sleep(0.06)
    f.frame(f.set(1, x + 150, y + 20, down=True), True)
    time.sleep(0.1)
    f.frame(f.set(1, 0, 0, down=False), True)
    time.sleep(0.02)
    f.frame(f.set(0, 0, 0, down=False), False)
    print("two-finger tap at %g,%g" % (x, y))


def press(args):
    x, y = float(args[0]), float(args[1])
    secs = float(args[2]) if len(args) > 2 else 0.9
    f = Finger()
    f.frame(f.set(0, x, y, down=True), True)
    end = time.monotonic() + secs
    while time.monotonic() < end:
        time.sleep(0.05)
        f.frame(f.set(0, x, y), True)
    f.frame(f.set(0, 0, 0, down=False), False)
    print("press %g,%g for %gs" % (x, y, secs))


def tap(args):
    press([args[0], args[1], "0.06"])


def palm(args):
    x, y = float(args[0]), float(args[1])
    t = threading.Thread(target=hover, args=([1.5],))
    t.start()
    time.sleep(0.4)
    tap([str(x), str(y)])
    t.join()


def main():
    global RUN
    a = sys.argv[1:]
    if "--run" in a:
        i = a.index("--run")
        RUN = a[i + 1]
        del a[i:i + 2]
    if not a or a[0] in ("-h", "--help"):
        print(__doc__)
        return 0
    cmd = a.pop(0)
    fn = {"write": write, "hold": hold, "hover": hover, "edge": edge, "twotap": twotap, "press": press,
          "tap": tap, "palm": palm}.get(cmd)
    if not fn:
        sys.exit(__doc__)
    fn(a)
    return 0


if __name__ == "__main__":
    sys.exit(main())

#!/usr/bin/env python3
"""omk-sim-input.py: the session simulator's tablet input (docs/simulator.md, "Input").

Two halves in one file, standard library only:

  serve [--ctl FIFO]        (in the simulator's VM, as root, a systemd service) creates uinput devices named
                            and shaped like the reMarkable Paper Pro's, keeps them open, and reads control lines
                            from FIFO: "folio attach|detach", "lid open|close", "pen-holder in|out", "quit"
  list                      the simulated devices and their /dev/input nodes

  and the injector, which writes input_event records into those devices' nodes exactly as the tablet's own
  tests do (device/tests/omk-touchtap.py: evdev write -> input_inject_event, then libinput, the calibration
  matrix and map_to_output). Coordinates are output pixels (2160x1620 landscape); the output size and the
  bridge's rotation come from the bridge's status file unless --output/--rotate are given:

  tap X Y [X Y ...]         finger taps                 pen-tap X Y [X Y ...]   pen taps
  swipe X1 Y1 X2 Y2         finger drag (--ms 500)      long-press X Y          finger held (--secs 1.0)
  two-finger X Y            two fingers down and up together (the Window menu gesture)
  stroke X,Y X,Y ...        pen stroke through the points at 240 reports/s, pressure ramped in and out
                            (--pressure 0..4096, default 2200; --eraser for the eraser end; --ms per segment)
  key CHORD ...             e.g. super+Return, ctrl+alt+t, Escape, super+shift+3 (super = the reMarkable key,
                            KEY_RIGHTMETA, which is Super in the default PC style; cmd = Left Alt)
  type TEXT                 types plain ASCII text on the Type Folio
  power                     a short press of the power key
  folio attach|detach, lid open|close, pen-holder in|out   (through the serve half's FIFO)

The real devices (docs/pen.md, docs/hardware.md): "Elan touch input" (MT 0..2064 x 0..2832, 10 slots, direct),
"Elan marker input" (X 0..11180, Y 0..15340, pressure 0..4096, distance, tilt, pen and eraser tools, no input
properties), "rM_Keyboard" (vendor 0x2edd, the Type Folio; present only while attached),
"30370000.snvs:snvs-powerkey" (KEY_POWER), "Hall effect sensors" (SW_LID, SW_PEN_INSERTED). Both digitizers
are SPI devices; their vendor and product ids were not recorded on the tablet, so they are 0 here.
SPDX-License-Identifier: MIT
"""
import fcntl
import os
import select
import struct
import sys
import time

EV_SYN, EV_KEY, EV_ABS, EV_SW = 0, 1, 3, 5
SYN_REPORT = 0
BTN_TOOL_PEN, BTN_TOOL_RUBBER, BTN_TOUCH, BTN_STYLUS, BTN_STYLUS2 = 0x140, 0x141, 0x14A, 0x14B, 0x14C
ABS_X, ABS_Y, ABS_PRESSURE, ABS_DISTANCE, ABS_TILT_X, ABS_TILT_Y = 0, 1, 0x18, 0x19, 0x1A, 0x1B
ABS_MT_SLOT, ABS_MT_POSITION_X, ABS_MT_POSITION_Y, ABS_MT_TRACKING_ID = 0x2F, 0x35, 0x36, 0x39
SW_LID, SW_PEN_INSERTED = 0x00, 0x0F
KEY_POWER = 116
INPUT_PROP_DIRECT = 1
BUS_HOST, BUS_SPI = 0x19, 0x1C

TOUCH = "Elan touch input"
PEN = "Elan marker input"
KEYBOARD = "rM_Keyboard"
POWER = "30370000.snvs:snvs-powerkey"
HALL = "Hall effect sensors"
TOUCH_MAX = (2064, 2832)
PEN_MAX = (11180, 15340)
STATUS = "/run/user/1000/omarkable-panel.status"
CTL = "/var/lib/omk-sim/out/input.ctl"

# Linux key codes of the Type Folio (letters, digits, punctuation, modifiers, arrows; no F keys).
KEYS = {
    "esc": 1, "escape": 1, "1": 2, "2": 3, "3": 4, "4": 5, "5": 6, "6": 7, "7": 8, "8": 9, "9": 10, "0": 11,
    "minus": 12, "equal": 13, "backspace": 14, "tab": 15, "q": 16, "w": 17, "e": 18, "r": 19, "t": 20,
    "y": 21, "u": 22, "i": 23, "o": 24, "p": 25, "bracketleft": 26, "bracketright": 27, "return": 28,
    "enter": 28, "ctrl": 29, "a": 30, "s": 31, "d": 32, "f": 33, "g": 34, "h": 35, "j": 36, "k": 37,
    "l": 38, "semicolon": 39, "apostrophe": 40, "grave": 41, "shift": 42, "backslash": 43, "z": 44,
    "x": 45, "c": 46, "v": 47, "b": 48, "n": 49, "m": 50, "comma": 51, "period": 52, "slash": 53,
    "rightshift": 54, "alt": 56, "cmd": 56, "space": 57, "capslock": 58, "altgr": 100, "rightalt": 100,
    "up": 103, "left": 105, "right": 106, "end": 107, "down": 108, "super": 126, "meta": 126,
}
KEYBOARD_KEYS = sorted(set(KEYS.values()))
# ASCII -> (key, shift) for "type".
SHIFTED = dict(zip('!@#$%^&*()_+{}|:"~<>?', "1234567890-=[]\\;'`,./"))
PUNCT = {"-": "minus", "=": "equal", "[": "bracketleft", "]": "bracketright", "\\": "backslash", ";": "semicolon",
         "'": "apostrophe", "`": "grave", ",": "comma", ".": "period", "/": "slash", " ": "space", "\n": "return",
         "\t": "tab"}


def _ioc(d, t, nr, size):
    return (d << 30) | (size << 16) | (ord(t) << 8) | nr


UI_SET_EVBIT, UI_SET_KEYBIT, UI_SET_ABSBIT = _ioc(1, "U", 100, 4), _ioc(1, "U", 101, 4), _ioc(1, "U", 103, 4)
UI_SET_SWBIT, UI_SET_PROPBIT = _ioc(1, "U", 109, 4), _ioc(1, "U", 110, 4)
UI_DEV_SETUP, UI_ABS_SETUP = _ioc(1, "U", 3, 92), _ioc(1, "U", 4, 28)
UI_DEV_CREATE, UI_DEV_DESTROY = _ioc(0, "U", 1, 0), _ioc(0, "U", 2, 0)


# ---- the serve half: uinput devices ----
class Device:
    def __init__(self, name, bus, vendor, product, keys=(), absinfo=None, props=(), switches=()):
        self.name = name
        self.fd = os.open("/dev/uinput", os.O_WRONLY | os.O_NONBLOCK)
        evbits = {EV_SYN}
        if keys:
            evbits.add(EV_KEY)
        if absinfo:
            evbits.add(EV_ABS)
        if switches:
            evbits.add(EV_SW)
        for ev in sorted(evbits):
            fcntl.ioctl(self.fd, UI_SET_EVBIT, ev)
        for k in keys:
            fcntl.ioctl(self.fd, UI_SET_KEYBIT, k)
        for s in switches:
            fcntl.ioctl(self.fd, UI_SET_SWBIT, s)
        for p in props:
            fcntl.ioctl(self.fd, UI_SET_PROPBIT, p)
        for code, (lo, hi, res) in (absinfo or {}).items():
            fcntl.ioctl(self.fd, UI_SET_ABSBIT, code)
            fcntl.ioctl(self.fd, UI_ABS_SETUP, struct.pack("HHiiiiii", code, 0, 0, lo, hi, 0, 0, res))
        fcntl.ioctl(self.fd, UI_DEV_SETUP, struct.pack("HHHH80si", bus, vendor, product, 1, name.encode()[:79], 0))
        fcntl.ioctl(self.fd, UI_DEV_CREATE)

    def send(self, events):
        os.write(self.fd, b"".join(struct.pack("llHHi", 0, 0, t, c, v) for t, c, v in events))

    def close(self):
        try:
            fcntl.ioctl(self.fd, UI_DEV_DESTROY)
        finally:
            os.close(self.fd)


def make_touch():
    return Device(TOUCH, BUS_SPI, 0, 0, keys=(BTN_TOUCH,), props=(INPUT_PROP_DIRECT,), absinfo={
        ABS_X: (0, TOUCH_MAX[0], 0), ABS_Y: (0, TOUCH_MAX[1], 0), ABS_MT_SLOT: (0, 9, 0),
        ABS_MT_TRACKING_ID: (0, 65535, 0), ABS_MT_POSITION_X: (0, TOUCH_MAX[0], 0),
        ABS_MT_POSITION_Y: (0, TOUCH_MAX[1], 0)})


def make_pen():
    return Device(PEN, BUS_SPI, 0, 0, keys=(BTN_TOOL_PEN, BTN_TOOL_RUBBER, BTN_TOUCH, BTN_STYLUS, BTN_STYLUS2),
                  absinfo={ABS_X: (0, PEN_MAX[0], 2832), ABS_Y: (0, PEN_MAX[1], 2064), ABS_PRESSURE: (0, 4096, 0),
                           ABS_DISTANCE: (0, 65535, 0), ABS_TILT_X: (-9000, 9000, 0), ABS_TILT_Y: (-9000, 9000, 0)})


def make_keyboard():
    return Device(KEYBOARD, BUS_HOST, 0x2EDD, 0x0001, keys=KEYBOARD_KEYS)


def make_power():
    return Device(POWER, BUS_HOST, 0, 0, keys=(KEY_POWER,))


def make_hall():
    return Device(HALL, BUS_HOST, 0, 0, switches=(SW_LID, SW_PEN_INSERTED))


def serve(ctl):
    devs = {"touch": make_touch(), "pen": make_pen(), "power": make_power(), "hall": make_hall(),
            "keyboard": make_keyboard()}
    print("omk-sim-input: created %s" % ", ".join(d.name for d in devs.values()), flush=True)
    try:
        os.unlink(ctl)
    except FileNotFoundError:
        pass
    os.makedirs(os.path.dirname(ctl), exist_ok=True)
    os.mkfifo(ctl, 0o660)
    fd = os.open(ctl, os.O_RDWR | os.O_NONBLOCK)
    buf = b""
    while True:
        select.select([fd], [], [], 60)
        try:
            chunk = os.read(fd, 4096)
        except BlockingIOError:
            continue
        buf += chunk
        while b"\n" in buf:
            line, buf = buf.split(b"\n", 1)
            cmd = line.decode(errors="replace").split()
            if not cmd:
                continue
            print("omk-sim-input: %s" % " ".join(cmd), flush=True)
            if cmd == ["quit"]:
                for d in devs.values():
                    d.close()
                return 0
            if cmd[0] == "folio" and len(cmd) == 2:
                if cmd[1] == "detach" and devs.get("keyboard"):
                    devs.pop("keyboard").close()
                elif cmd[1] == "attach" and not devs.get("keyboard"):
                    devs["keyboard"] = make_keyboard()
            elif cmd[0] in ("lid", "pen-holder") and len(cmd) == 2:
                code = SW_LID if cmd[0] == "lid" else SW_PEN_INSERTED
                on = cmd[1] in ("close", "closed", "in")
                devs["hall"].send([(EV_SW, code, 1 if on else 0), (EV_SYN, SYN_REPORT, 0)])


# ---- the injector half: writes into the device nodes ----
def find(name, required=True):
    for n in sorted(os.listdir("/sys/class/input")):
        if n.startswith("event"):
            try:
                with open("/sys/class/input/%s/device/name" % n) as f:
                    if f.read().strip() == name:
                        return "/dev/input/" + n
            except OSError:
                pass
    if required:
        sys.exit("omk-sim-input: no input device named %r (is the simulator up?)" % name)
    return None


def emit(fd, events):
    t = time.time()
    os.write(fd, b"".join(struct.pack("llHHi", int(t), int((t % 1) * 1e6), ty, co, va) for ty, co, va in events))


def geometry(args):
    w, h, rot = 2160, 1620, 90
    try:
        with open(STATUS) as f:
            for line in f:
                k, _, v = line.strip().partition("=")
                if k == "rotate":
                    rot = int(v)
                elif k == "source" and "x" in v:
                    w, h = (int(p) for p in v.split("x"))
    except OSError:
        pass
    if args.get("output"):
        w, h = (int(p) for p in args["output"].split("x"))
    if args.get("rotate") is not None:
        rot = int(args["rotate"])
    return w, h, rot


def to_raw(x, y, geo, mx, my):
    """Output pixel -> raw digitizer value (device/tests/omk-touchtap.py's to_unit, the bridge's rotation)."""
    w, h, rot = geo
    if rot == 90:
        u, v = 1 - (y + 0.5) / h, (x + 0.5) / w
    elif rot == 270:
        u, v = (y + 0.5) / h, 1 - (x + 0.5) / w
    elif rot == 180:
        u, v = 1 - (x + 0.5) / w, 1 - (y + 0.5) / h
    else:
        u, v = (x + 0.5) / w, (y + 0.5) / h
    return round(min(max(u, 0), 1) * mx), round(min(max(v, 0), 1) * my)


class Touch:
    def __init__(self, geo):
        self.fd = os.open(find(TOUCH), os.O_RDWR)
        self.geo = geo
        self.tid = int(time.time() * 10) % 60000

    def down(self, slot, x, y):
        rx, ry = to_raw(x, y, self.geo, *TOUCH_MAX)
        self.tid += 1
        return [(EV_ABS, ABS_MT_SLOT, slot), (EV_ABS, ABS_MT_TRACKING_ID, self.tid), (EV_ABS, ABS_MT_POSITION_X, rx),
                (EV_ABS, ABS_MT_POSITION_Y, ry)]

    def move(self, slot, x, y):
        rx, ry = to_raw(x, y, self.geo, *TOUCH_MAX)
        return [(EV_ABS, ABS_MT_SLOT, slot), (EV_ABS, ABS_MT_POSITION_X, rx), (EV_ABS, ABS_MT_POSITION_Y, ry)]

    def up(self, slot):
        return [(EV_ABS, ABS_MT_SLOT, slot), (EV_ABS, ABS_MT_TRACKING_ID, -1)]

    def frame(self, events, touch=None):
        if touch is not None:
            events = events + [(EV_KEY, BTN_TOUCH, touch)]
        emit(self.fd, events + [(EV_SYN, SYN_REPORT, 0)])


def cmd_tap(points, geo, hold=0.08):
    t = Touch(geo)
    for x, y in points:
        t.frame(t.down(0, x, y), touch=1)
        time.sleep(hold)
        t.frame(t.up(0), touch=0)
        time.sleep(0.25)
        print("tap %g,%g" % (x, y), flush=True)


def cmd_swipe(x1, y1, x2, y2, geo, ms=500, hold_first=0.0):
    t = Touch(geo)
    steps = max(4, int(ms / 16))
    t.frame(t.down(0, x1, y1), touch=1)
    time.sleep(hold_first)
    for i in range(1, steps + 1):
        time.sleep(ms / 1000.0 / steps)
        t.frame(t.move(0, x1 + (x2 - x1) * i / steps, y1 + (y2 - y1) * i / steps))
    time.sleep(0.03)
    t.frame(t.up(0), touch=0)
    print("swipe %g,%g -> %g,%g" % (x1, y1, x2, y2), flush=True)


def cmd_two_finger(x, y, geo):
    t = Touch(geo)
    t.frame(t.down(0, x - 60, y) + t.down(1, x + 60, y), touch=1)
    time.sleep(0.12)
    t.frame(t.up(0) + t.up(1), touch=0)
    print("two-finger tap at %g,%g" % (x, y), flush=True)


def cmd_long_press(x, y, geo, secs=1.0):
    t = Touch(geo)
    t.frame(t.down(0, x, y), touch=1)
    time.sleep(secs)
    t.frame(t.up(0), touch=0)
    print("long press %g,%g for %.1f s" % (x, y, secs), flush=True)


def cmd_stroke(points, geo, pressure=2200, eraser=False, ms=None, hz=240):
    fd = os.open(find(PEN), os.O_RDWR)
    tool = BTN_TOOL_RUBBER if eraser else BTN_TOOL_PEN
    raw = [to_raw(x, y, geo, *PEN_MAX) for x, y in points]
    emit(fd, [(EV_KEY, tool, 1), (EV_ABS, ABS_X, raw[0][0]), (EV_ABS, ABS_Y, raw[0][1]), (EV_ABS, ABS_DISTANCE, 12),
              (EV_ABS, ABS_PRESSURE, 0), (EV_SYN, SYN_REPORT, 0)])
    time.sleep(0.04)
    emit(fd, [(EV_ABS, ABS_DISTANCE, 0), (EV_ABS, ABS_PRESSURE, pressure // 3), (EV_KEY, BTN_TOUCH, 1),
              (EV_SYN, SYN_REPORT, 0)])
    # Resample the polyline at the report rate; a segment takes ms (default: 1 px of output per report).
    path = []
    for (x1, y1), (x2, y2) in zip(points, points[1:]):
        dist = max(abs(x2 - x1), abs(y2 - y1))
        n = max(2, int((ms / 1000.0 * hz) if ms else dist / 4))
        path += [(x1 + (x2 - x1) * i / n, y1 + (y2 - y1) * i / n) for i in range(1, n + 1)]
    total = len(path)
    for i, (x, y) in enumerate(path):
        ramp = min(1.0, (i + 1) / 12.0, (total - i) / 12.0)
        rx, ry = to_raw(x, y, geo, *PEN_MAX)
        emit(fd, [(EV_ABS, ABS_X, rx), (EV_ABS, ABS_Y, ry), (EV_ABS, ABS_PRESSURE, max(1, int(pressure * ramp))),
                  (EV_SYN, SYN_REPORT, 0)])
        time.sleep(1.0 / hz)
    emit(fd, [(EV_ABS, ABS_PRESSURE, 0), (EV_KEY, BTN_TOUCH, 0), (EV_ABS, ABS_DISTANCE, 12), (EV_SYN, SYN_REPORT, 0)])
    time.sleep(0.04)
    emit(fd, [(EV_KEY, tool, 0), (EV_SYN, SYN_REPORT, 0)])
    os.close(fd)
    print("%s stroke through %d points, %d reports" % ("eraser" if eraser else "pen", len(points), total), flush=True)


def cmd_pen_tap(points, geo):
    for x, y in points:
        cmd_stroke([(x, y), (x, y)], geo, ms=80)
        time.sleep(0.2)


def parse_chord(chord):
    parts = [p.lower() for p in chord.replace("-", "+").split("+") if p]
    codes = []
    for p in parts:
        if p not in KEYS:
            sys.exit("omk-sim-input: unknown key %r (known: %s)" % (p, " ".join(sorted(KEYS))))
        codes.append(KEYS[p])
    return codes


def press(fd, codes):
    for c in codes:
        emit(fd, [(EV_KEY, c, 1), (EV_SYN, SYN_REPORT, 0)])
        time.sleep(0.02)
    time.sleep(0.04)
    for c in reversed(codes):
        emit(fd, [(EV_KEY, c, 0), (EV_SYN, SYN_REPORT, 0)])
        time.sleep(0.02)


def cmd_key(chords):
    fd = os.open(find(KEYBOARD), os.O_RDWR)
    for chord in chords:
        press(fd, parse_chord(chord))
        print("key %s" % chord, flush=True)
        time.sleep(0.12)
    os.close(fd)


def cmd_type(text):
    fd = os.open(find(KEYBOARD), os.O_RDWR)
    for ch in text:
        if ch.isalpha() and ch.isascii():
            codes = [KEYS["shift"], KEYS[ch.lower()]] if ch.isupper() else [KEYS[ch]]
        elif ch.isdigit():
            codes = [KEYS[ch]]
        elif ch in SHIFTED:
            base = SHIFTED[ch]
            codes = [KEYS["shift"], KEYS[PUNCT.get(base, base)]]
        elif ch in PUNCT:
            codes = [KEYS[PUNCT[ch]]]
        else:
            sys.exit("omk-sim-input: cannot type %r" % ch)
        press(fd, codes)
        time.sleep(0.03)
    os.close(fd)
    print("typed %d characters" % len(text), flush=True)


def cmd_power():
    fd = os.open(find(POWER), os.O_RDWR)
    emit(fd, [(EV_KEY, KEY_POWER, 1), (EV_SYN, SYN_REPORT, 0)])
    time.sleep(0.12)
    emit(fd, [(EV_KEY, KEY_POWER, 0), (EV_SYN, SYN_REPORT, 0)])
    os.close(fd)
    print("power key", flush=True)


def cmd_ctl(line, ctl):
    if not os.path.exists(ctl):
        alt = "/var/lib/omarkable/sim/input.ctl"  # the same FIFO seen from inside the simulated root
        ctl = alt if os.path.exists(alt) else ctl
    with open(ctl, "w") as f:
        f.write(line + "\n")
    print(line, flush=True)


def cmd_list():
    for name in (TOUCH, PEN, KEYBOARD, POWER, HALL):
        print("%-30s %s" % (name, find(name, required=False) or "absent"))


def main(argv):
    opts = {"output": None, "rotate": None}
    rest, i = [], 0
    flags = {"--pressure": 2200, "--ms": None, "--secs": 1.0, "--ctl": CTL}
    eraser = False
    while i < len(argv):
        a = argv[i]
        if a in ("--output", "--rotate"):
            opts[a[2:]] = argv[i + 1]
            i += 2
        elif a in flags:
            flags[a] = argv[i + 1]
            i += 2
        elif a == "--eraser":
            eraser = True
            i += 1
        else:
            rest.append(a)
            i += 1
    if not rest or rest[0] in ("-h", "--help"):
        print(__doc__)
        return 0 if rest else 2
    cmd, args = rest[0], rest[1:]
    if cmd == "serve":
        return serve(flags["--ctl"])
    if cmd == "list":
        return cmd_list()
    geo = geometry(opts)
    nums = lambda a: [float(v) for v in a]
    pairs = lambda a: [(nums(a)[k], nums(a)[k + 1]) for k in range(0, len(a) - 1, 2)]
    if cmd == "tap" and args and len(args) % 2 == 0:
        cmd_tap(pairs(args), geo)
    elif cmd == "pen-tap" and args and len(args) % 2 == 0:
        cmd_pen_tap(pairs(args), geo)
    elif cmd == "swipe" and len(args) == 4:
        cmd_swipe(*nums(args), geo=geo, ms=float(flags["--ms"] or 500))
    elif cmd == "long-press" and len(args) == 2:
        cmd_long_press(*nums(args), geo=geo, secs=float(flags["--secs"]))
    elif cmd == "two-finger" and len(args) == 2:
        cmd_two_finger(*nums(args), geo=geo)
    elif cmd == "stroke" and len(args) >= 2:
        pts = [tuple(float(c) for c in a.split(",")) for a in args]
        cmd_stroke(pts, geo, pressure=int(flags["--pressure"]), eraser=eraser,
                   ms=float(flags["--ms"]) if flags["--ms"] else None)
    elif cmd == "key" and args:
        cmd_key(args)
    elif cmd == "type" and args:
        cmd_type(" ".join(args))
    elif cmd == "power" and not args:
        cmd_power()
    elif cmd in ("folio", "lid", "pen-holder") and len(args) == 1:
        cmd_ctl("%s %s" % (cmd, args[0]), flags["--ctl"])
    else:
        print(__doc__, file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

#!/usr/bin/python3
"""omk-touchtap.py: synthetic finger and pen taps on the Paper Pro's REAL digitizer nodes.

Writing input_event records into /dev/input/eventN makes the kernel inject them as if the device
had sent them (evdev write -> input_inject_event), so they go through exactly the path a real touch
takes: libinput with the device's own ranges, sway's calibration_matrix and map_to_output, then the
client. Run as root (inside the chroot: omk-chroot run /usr/bin/python3 .../omk-touchtap.py ...).

  omk-touchtap.py touch X Y [X Y ...]     tap with a finger at output pixel X,Y (landscape output)
  omk-touchtap.py pen X Y [X Y ...]       tap with the pen tip at output pixel X,Y
  omk-touchtap.py rawtouch RX RY          tap at raw digitizer coordinates
  omk-touchtap.py swipe X1 Y1 X2 Y2       drag a finger from X1,Y1 to X2,Y2 (12 steps, about 0.5 s)
  omk-touchtap.py penswipe X1 Y1 X2 Y2    the same with the pen tip down
  options: --output WxH (default 2160x1620), --rotate N (default 90), --hold SECS (default 0.08)

Output pixel -> raw coordinate uses the bridge's own geometry (bridge/src/main.c render():
rotate 90 shows output (u, v) at panel pixel (x = W-1-v, y = u)) and the fact that both digitizers
report in the panel's portrait orientation without mirroring (touch 0..2064 x 0..2832, pen
0..11180 x 0..15340, as KOReader's reMarkable Paper Pro input code also assumes).
"""
import fcntl
import os
import struct
import sys
import time

EV_SYN, EV_KEY, EV_ABS = 0, 1, 3
SYN_REPORT = 0
BTN_TOUCH, BTN_TOOL_PEN = 0x14A, 0x140
ABS_X, ABS_Y, ABS_PRESSURE, ABS_DISTANCE = 0, 1, 0x18, 0x19
ABS_MT_SLOT, ABS_MT_POSITION_X, ABS_MT_POSITION_Y, ABS_MT_TRACKING_ID = 0x2F, 0x35, 0x36, 0x39
ABS_MT_TOOL_TYPE, MT_TOOL_FINGER = 0x37, 0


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
    sec, usec = int(t), int((t % 1) * 1e6)
    os.write(fd, b"".join(struct.pack("llHHi", sec, usec, ty, co, va) for ty, co, va in events))


def finger_down(tid, rx, ry):
    """The frame a finger lands with, in slot 0. It names the tool (MT_TOOL_FINGER) before the tracking id: the
    kernel keeps each slot's last ABS_MT_TOOL_TYPE, the Paper Pro reports a resting hand as MT_TOOL_PALM, and
    libinput drops a new touch whose slot still reads palm (src/evdev-fallback.c, ABS_MT_TRACKING_ID: PALM_WAS_PALM,
    nothing sent). Without it, every written tap after the owner's palm last used slot 0 reaches no client, while
    a real finger works (the digitizer sends its own tool type with each new contact)."""
    return [(EV_ABS, ABS_MT_SLOT, 0), (EV_ABS, ABS_MT_TOOL_TYPE, MT_TOOL_FINGER), (EV_ABS, ABS_MT_TRACKING_ID, tid),
            (EV_ABS, ABS_MT_POSITION_X, rx), (EV_ABS, ABS_MT_POSITION_Y, ry), (EV_KEY, BTN_TOUCH, 1), (EV_SYN, SYN_REPORT, 0)]


def to_unit(x, y, w, h, rot):
    """Output pixel -> (u, v) in 0..1 along the panel's portrait width and height."""
    if rot == 90:
        return 1 - (y + 0.5) / h, (x + 0.5) / w
    if rot == 270:
        return (y + 0.5) / h, 1 - (x + 0.5) / w
    if rot == 180:
        return 1 - (x + 0.5) / w, 1 - (y + 0.5) / h
    return (x + 0.5) / w, (y + 0.5) / h


def swipe(pen, xy, w, h, rot, steps=12):
    dev = find("Elan marker input" if pen else "Elan touch input")
    fd = os.open(dev, os.O_RDWR)
    if pen:
        mx, my = absmax(fd, ABS_X), absmax(fd, ABS_Y)
    else:
        mx, my = absmax(fd, ABS_MT_POSITION_X), absmax(fd, ABS_MT_POSITION_Y)
    x1, y1, x2, y2 = xy
    pts = []
    for i in range(steps + 1):
        u, v = to_unit(x1 + (x2 - x1) * i / steps, y1 + (y2 - y1) * i / steps, w, h, rot)
        pts.append((round(u * mx), round(v * my)))
    print("%s swipe %g,%g -> %g,%g on %s" % ("pen" if pen else "touch", x1, y1, x2, y2, dev), flush=True)
    if pen:
        emit(fd, [(EV_KEY, BTN_TOOL_PEN, 1), (EV_ABS, ABS_X, pts[0][0]), (EV_ABS, ABS_Y, pts[0][1]),
                  (EV_ABS, ABS_DISTANCE, 10), (EV_ABS, ABS_PRESSURE, 0), (EV_SYN, SYN_REPORT, 0)])
        time.sleep(0.03)
        emit(fd, [(EV_ABS, ABS_DISTANCE, 0), (EV_ABS, ABS_PRESSURE, 1800), (EV_KEY, BTN_TOUCH, 1), (EV_SYN, SYN_REPORT, 0)])
        for rx, ry in pts[1:]:
            time.sleep(0.04)
            emit(fd, [(EV_ABS, ABS_X, rx), (EV_ABS, ABS_Y, ry), (EV_SYN, SYN_REPORT, 0)])
        time.sleep(0.05)
        emit(fd, [(EV_ABS, ABS_PRESSURE, 0), (EV_KEY, BTN_TOUCH, 0), (EV_ABS, ABS_DISTANCE, 10), (EV_SYN, SYN_REPORT, 0)])
        time.sleep(0.03)
        emit(fd, [(EV_KEY, BTN_TOOL_PEN, 0), (EV_SYN, SYN_REPORT, 0)])
    else:
        emit(fd, finger_down(4100, pts[0][0], pts[0][1]))
        for rx, ry in pts[1:]:
            time.sleep(0.04)
            emit(fd, [(EV_ABS, ABS_MT_SLOT, 0), (EV_ABS, ABS_MT_POSITION_X, rx), (EV_ABS, ABS_MT_POSITION_Y, ry),
                      (EV_SYN, SYN_REPORT, 0)])
        time.sleep(0.05)
        emit(fd, [(EV_ABS, ABS_MT_SLOT, 0), (EV_ABS, ABS_MT_TRACKING_ID, -1), (EV_KEY, BTN_TOUCH, 0), (EV_SYN, SYN_REPORT, 0)])
    os.close(fd)


def main():
    a = sys.argv[1:]
    w, h, rot, hold = 2160, 1620, 90, 0.08
    rest = []
    while a:
        o = a.pop(0)
        if o == "--output":
            w, h = (int(v) for v in a.pop(0).split("x"))
        elif o == "--rotate":
            rot = int(a.pop(0))
        elif o == "--hold":
            hold = float(a.pop(0))
        else:
            rest.append(o)
    if rest and rest[0] in ("swipe", "penswipe") and len(rest) == 5:
        return swipe(rest[0] == "penswipe", [float(v) for v in rest[1:]], w, h, rot)
    if len(rest) < 3 or len(rest) % 2 != 1 or rest[0] not in ("touch", "pen", "rawtouch"):
        sys.exit(__doc__)
    kind, pts = rest[0], [(float(rest[i]), float(rest[i + 1])) for i in range(1, len(rest), 2)]
    dev = find("Elan marker input" if kind == "pen" else "Elan touch input")
    fd = os.open(dev, os.O_RDWR)
    if kind == "pen":
        mx, my = absmax(fd, ABS_X), absmax(fd, ABS_Y)
    else:
        mx, my = absmax(fd, ABS_MT_POSITION_X), absmax(fd, ABS_MT_POSITION_Y)
    for i, (x, y) in enumerate(pts):
        if kind == "rawtouch":
            rx, ry = int(x), int(y)
        else:
            u, v = to_unit(x, y, w, h, rot)
            rx, ry = round(u * mx), round(v * my)
        print("%s tap at output %g,%g -> raw %d,%d on %s" % (kind, x, y, rx, ry, dev), flush=True)
        if kind == "pen":
            emit(fd, [(EV_KEY, BTN_TOOL_PEN, 1), (EV_ABS, ABS_X, rx), (EV_ABS, ABS_Y, ry), (EV_ABS, ABS_DISTANCE, 10),
                      (EV_ABS, ABS_PRESSURE, 0), (EV_SYN, SYN_REPORT, 0)])
            time.sleep(0.03)
            emit(fd, [(EV_ABS, ABS_DISTANCE, 0), (EV_ABS, ABS_PRESSURE, 1800), (EV_KEY, BTN_TOUCH, 1), (EV_SYN, SYN_REPORT, 0)])
            time.sleep(hold)
            emit(fd, [(EV_ABS, ABS_PRESSURE, 0), (EV_KEY, BTN_TOUCH, 0), (EV_ABS, ABS_DISTANCE, 10), (EV_SYN, SYN_REPORT, 0)])
            time.sleep(0.03)
            emit(fd, [(EV_KEY, BTN_TOOL_PEN, 0), (EV_SYN, SYN_REPORT, 0)])
        else:
            emit(fd, finger_down(4000 + i, rx, ry))
            time.sleep(hold)
            emit(fd, [(EV_ABS, ABS_MT_SLOT, 0), (EV_ABS, ABS_MT_TRACKING_ID, -1), (EV_KEY, BTN_TOUCH, 0), (EV_SYN, SYN_REPORT, 0)])
        time.sleep(0.4)
    os.close(fd)


if __name__ == "__main__":
    main()

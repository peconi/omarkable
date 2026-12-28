#!/usr/bin/env python3
# penclone.py: a uinput copy of the reMarkable Paper Pro pen ("Elan marker input") that draws
# scripted strokes, for off-screen pen tests in a private sway. Runs inside the chroot as root.
# SPDX-License-Identifier: MIT
#
#   penclone.py serve --fifo F --log L [--name N] [--hz 240]
#       creates the device, prints "device /dev/input/eventN", then reads commands from F:
#         line X0 Y0 X1 Y1 [STEPS] [PRESSURE]   pen stroke, coordinates normalized to the
#                                               landscape output (0..1, origin top left)
#         erase X0 Y0 X1 Y1 [STEPS]             the same with the eraser end (BTN_TOOL_RUBBER)
#         wave X0 Y0 X1 AMP CYCLES [STEPS]      handwriting-like zigzag along a line
#         tap X Y                               short tap
#         holddrag X0 Y0 X1 Y1 [HOLD]           long-press (HOLD s, default 1), then drag (text selection)
#         sleep SECONDS
#         mark NAME                             write "mark <us> NAME" to the log when reached
#         hover 1|0                             stay in hover proximity between strokes (1), or
#                                               leave proximity after each stroke (0, default)
#         quit
#       and logs every frame to L:  ev <CLOCK_MONOTONIC us> <tool> <down> <ox> <oy> <px> <py> <pressure>
#       (ox, oy: output-normalized; px, py: panel pixels, portrait 1620x2160)
#
# Digitizer facts (read from the tablet with absinfo.py, 2026-12-24): X 0..11180 along the panel's
# short side, Y 0..15340 along the long side, both increasing in the panel framebuffer's x and y
# (KOReader frontend/device/remarkable/device.lua scales them without mirroring), pressure 0..4096,
# distance 0..65535, tilt -9000..9000, keys BTN_TOOL_PEN, BTN_TOOL_RUBBER, BTN_TOUCH, BTN_STYLUS,
# BTN_STYLUS2, no input properties, bus SPI. The session turns the landscape output onto the panel
# with --rotate 90, so output (ox, oy) is panel (1 - oy, ox) in normalized coordinates.
import argparse, fcntl, math, os, struct, sys, time
from typing import Optional, TextIO

EV_SYN, EV_KEY, EV_ABS = 0, 1, 3
SYN_REPORT = 0
ABS_X, ABS_Y, ABS_PRESSURE, ABS_DISTANCE, ABS_TILT_X, ABS_TILT_Y = 0, 1, 0x18, 0x19, 0x1a, 0x1b
BTN_TOOL_PEN, BTN_TOOL_RUBBER, BTN_TOUCH, BTN_STYLUS, BTN_STYLUS2 = 0x140, 0x141, 0x14a, 0x14b, 0x14c
BUS_SPI = 0x1c
XMAX, YMAX, PMAX = 11180, 15340, 4096
PANEL_W, PANEL_H = 1620, 2160

def _IOW(t, nr, size): return (1 << 30) | (size << 16) | (ord(t) << 8) | nr
def _IO(t, nr): return (ord(t) << 8) | nr
def _IOR(t, nr, size): return (2 << 30) | (size << 16) | (ord(t) << 8) | nr
UI_SET_EVBIT = _IOW('U', 100, 4)
UI_SET_KEYBIT = _IOW('U', 101, 4)
UI_SET_ABSBIT = _IOW('U', 103, 4)
UI_DEV_SETUP = _IOW('U', 3, 92)       # struct uinput_setup: input_id (8) + name[80] + ff_effects_max (4)
UI_ABS_SETUP = _IOW('U', 4, 28)       # struct uinput_abs_setup: code (2) + pad (2) + input_absinfo (24)
UI_DEV_CREATE = _IO('U', 1)
UI_DEV_DESTROY = _IO('U', 2)
UI_GET_SYSNAME = lambda n: _IOR('U', 44, n)

def mono_us():
    return time.clock_gettime_ns(time.CLOCK_MONOTONIC) // 1000

class Pen:
    def __init__(self, name):
        self.fd = os.open('/dev/uinput', os.O_WRONLY | os.O_NONBLOCK)
        for ev in (EV_SYN, EV_KEY, EV_ABS):
            fcntl.ioctl(self.fd, UI_SET_EVBIT, ev)
        for k in (BTN_TOOL_PEN, BTN_TOOL_RUBBER, BTN_TOUCH, BTN_STYLUS, BTN_STYLUS2):
            fcntl.ioctl(self.fd, UI_SET_KEYBIT, k)
        absinfo = {ABS_X: (0, XMAX, 2832), ABS_Y: (0, YMAX, 2064), ABS_PRESSURE: (0, PMAX, 0),
                   ABS_DISTANCE: (0, 65535, 0), ABS_TILT_X: (-9000, 9000, 0), ABS_TILT_Y: (-9000, 9000, 0)}
        for code, (lo, hi, res) in absinfo.items():
            fcntl.ioctl(self.fd, UI_SET_ABSBIT, code)
            fcntl.ioctl(self.fd, UI_ABS_SETUP, struct.pack('HHiiiiii', code, 0, 0, lo, hi, 0, 0, res))
        setup = struct.pack('HHHH80si', BUS_SPI, 0, 0, 0, name.encode()[:79], 0)
        fcntl.ioctl(self.fd, UI_DEV_SETUP, setup)
        fcntl.ioctl(self.fd, UI_DEV_CREATE)
        sysname = fcntl.ioctl(self.fd, UI_GET_SYSNAME(64), bytes(64)).split(b'\0')[0].decode()
        self.node = None
        base = '/sys/devices/virtual/input/' + sysname
        for _ in range(50):
            try:
                ev = [e for e in os.listdir(base) if e.startswith('event')]
            except FileNotFoundError:
                ev = []
            if ev:
                self.node = '/dev/input/' + ev[0]
                break
            time.sleep(0.05)
        self.tool = None
        self.log: Optional[TextIO] = None
        self.keep_prox = False      # stay in hover proximity between strokes, like a hand writing
        self.in_prox = None         # tool currently in proximity

    def emit(self, events):
        buf = b''.join(struct.pack('llHHi', 0, 0, t, c, v) for t, c, v in events)
        buf += struct.pack('llHHi', 0, 0, EV_SYN, SYN_REPORT, 0)
        os.write(self.fd, buf)
        return mono_us()

    def frame(self, tool, down, ox, oy, pressure):
        nx, ny = 1.0 - oy, ox                     # output (landscape) -> panel (portrait), rotate 90
        nx, ny = min(max(nx, 0.0), 1.0), min(max(ny, 0.0), 1.0)
        x, y = round(nx * XMAX), round(ny * YMAX)
        evs = [(EV_ABS, ABS_X, x), (EV_ABS, ABS_Y, y), (EV_ABS, ABS_PRESSURE, pressure if down else 0),
               (EV_ABS, ABS_DISTANCE, 0 if down else 400)]
        t = self.emit(evs)
        if self.log:
            self.log.write('ev %d %s %d %.5f %.5f %d %d %d\n' % (t, tool, down, ox, oy, round(nx * PANEL_W),
                                                               round(ny * PANEL_H), pressure if down else 0))
        return t

    def tool_key(self, tool):
        return BTN_TOOL_RUBBER if tool == 'eraser' else BTN_TOOL_PEN

    def prox_out(self):
        if self.in_prox:
            self.emit([(EV_KEY, self.tool_key(self.in_prox), 0)])
            self.in_prox = None

    def stroke(self, points, tool='pen', hz=240.0, pressure=2400):
        period = 1.0 / hz
        key = self.tool_key(tool)
        ox, oy = points[0]
        # Into proximity (hover), touch down, move, lift, out of proximity: what the real pen sends.
        # With keep_prox the pen hovers to the next stroke instead of leaving proximity.
        if self.in_prox and self.in_prox != tool:
            self.prox_out()
            time.sleep(0.03)
        if self.in_prox:
            self.emit([(EV_ABS, ABS_X, round((1 - oy) * XMAX)), (EV_ABS, ABS_Y, round(ox * YMAX)), (EV_ABS, ABS_DISTANCE, 400)])
        else:
            self.emit([(EV_KEY, key, 1), (EV_ABS, ABS_X, round((1 - oy) * XMAX)), (EV_ABS, ABS_Y, round(ox * YMAX)),
                       (EV_ABS, ABS_DISTANCE, 400)])
            self.in_prox = tool
        time.sleep(0.03)
        self.emit([(EV_KEY, BTN_TOUCH, 1), (EV_ABS, ABS_PRESSURE, pressure), (EV_ABS, ABS_DISTANCE, 0)])
        nxt = time.monotonic()
        for i, (ox, oy) in enumerate(points):
            p = pressure if tool == 'eraser' else int(pressure * (0.55 + 0.45 * math.sin(math.pi * i / max(1, len(points) - 1))))
            self.frame(tool, 1, ox, oy, max(p, 200))
            nxt += period
            d = nxt - time.monotonic()
            if d > 0:
                time.sleep(d)
            else:
                nxt = time.monotonic()            # behind (busy CPU): never send a catch-up burst
        self.emit([(EV_KEY, BTN_TOUCH, 0), (EV_ABS, ABS_PRESSURE, 0), (EV_ABS, ABS_DISTANCE, 400)])
        time.sleep(0.03)
        if not self.keep_prox:
            self.prox_out()

    def close(self):
        try:
            fcntl.ioctl(self.fd, UI_DEV_DESTROY)
        finally:
            os.close(self.fd)

def lerp(a, b, n):
    return [(a[0] + (b[0] - a[0]) * i / (n - 1), a[1] + (b[1] - a[1]) * i / (n - 1)) for i in range(n)]

def run(pen, line, hz):
    f = line.split()
    if not f:
        return True
    c = f[0]
    a = [float(v) for v in f[1:]] if c != 'mark' else []
    if c == 'line':
        n = int(a[4]) if len(a) > 4 else 60
        pen.stroke(lerp((a[0], a[1]), (a[2], a[3]), n), 'pen', hz, int(a[5]) if len(a) > 5 else 2400)
    elif c == 'erase':
        n = int(a[4]) if len(a) > 4 else 60
        pen.stroke(lerp((a[0], a[1]), (a[2], a[3]), n), 'eraser', hz)
    elif c == 'wave':
        x0, y0, x1, amp, cycles = a[:5]
        n = int(a[5]) if len(a) > 5 else 240
        pts = [(x0 + (x1 - x0) * i / (n - 1), y0 + amp * math.sin(2 * math.pi * cycles * i / (n - 1))) for i in range(n)]
        pen.stroke(pts, 'pen', hz)
    elif c == 'tap':
        pen.stroke([(a[0], a[1])] * 4, 'pen', hz)
    elif c == 'holddrag':                         # long-press at X0 Y0 for HOLD s, then drag to X1 Y1
        hold = int((a[4] if len(a) > 4 else 1.0) * hz)
        pen.stroke([(a[0], a[1])] * hold + lerp((a[0], a[1]), (a[2], a[3]), 90), 'pen', hz)
    elif c == 'sleep':
        time.sleep(a[0])
    elif c == 'hover':                            # hover on: stay in proximity between strokes
        pen.keep_prox = bool(a and a[0])
        if not pen.keep_prox:
            pen.prox_out()
    elif c == 'mark':                             # log a marker line (lets a caller wait for the strokes)
        if pen.log:
            pen.log.write('mark %d %s\n' % (mono_us(), f[1] if len(f) > 1 else '-'))
    elif c == 'quit':
        return False
    else:
        print('penclone: unknown command %r' % line, file=sys.stderr)
    if pen.log:
        pen.log.flush()
    return True

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('mode', choices=['serve'])
    ap.add_argument('--fifo', required=True)
    ap.add_argument('--log', required=True)
    ap.add_argument('--name', default='omarkable-test Elan marker input')
    ap.add_argument('--hz', type=float, default=240.0)
    o = ap.parse_args()
    pen = Pen(o.name)
    pen.log = open(o.log, 'a', buffering=1)
    print('device %s' % pen.node, flush=True)
    if not os.path.exists(o.fifo):
        os.mkfifo(o.fifo, 0o600)
    try:
        going = True
        while going:
            with open(o.fifo) as f:
                for line in f:
                    if not run(pen, line, o.hz):
                        going = False
                        break
    finally:
        pen.close()

if __name__ == '__main__':
    main()

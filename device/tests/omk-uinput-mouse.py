#!/usr/bin/python3
"""omk-uinput-mouse.py: a virtual USB mouse through /dev/uinput, for testing the mouse cursor on the
tablet without a real mouse (docs/pen.md, "The mouse cursor"). Runs as root inside the Arch root.

  omk-uinput-mouse.py [--hold SECONDS] [--move DX,DY ...] [--name NAME]

Creates a relative mouse (REL_X, REL_Y, REL_WHEEL, BTN_LEFT, BTN_RIGHT, BTN_MIDDLE, bus USB), waits
until the kernel and libinput have it, moves it by each --move step (one step per 50 ms), keeps it
for --hold seconds (default 5), then destroys it, as if it had been unplugged. Prints one line per
step to stdout ("created", "moved DX,DY", "removed") so a driver can follow it.
"""
import argparse
import fcntl
import os
import struct
import sys
import time

UI_SET_EVBIT = 0x40045564
UI_SET_KEYBIT = 0x40045565
UI_SET_RELBIT = 0x40045566
UI_DEV_CREATE = 0x5501
UI_DEV_DESTROY = 0x5502
EV_SYN, EV_KEY, EV_REL = 0, 1, 2
REL_X, REL_Y, REL_WHEEL = 0, 1, 8
BTN_LEFT, BTN_RIGHT, BTN_MIDDLE = 0x110, 0x111, 0x112
BUS_USB = 0x03


def emit(fd, typ, code, val):
    t = time.time()
    os.write(fd, struct.pack("llHHi", int(t), int((t % 1) * 1e6), typ, code, val))


def main(argv):
    ap = argparse.ArgumentParser()
    ap.add_argument("--hold", type=float, default=5.0)
    ap.add_argument("--move", action="append", default=[])
    ap.add_argument("--name", default="omarkable test mouse")
    a = ap.parse_args(argv)
    fd = os.open("/dev/uinput", os.O_WRONLY | os.O_NONBLOCK)
    fcntl.ioctl(fd, UI_SET_EVBIT, EV_KEY)
    fcntl.ioctl(fd, UI_SET_EVBIT, EV_REL)
    for b in (BTN_LEFT, BTN_RIGHT, BTN_MIDDLE):
        fcntl.ioctl(fd, UI_SET_KEYBIT, b)
    for r in (REL_X, REL_Y, REL_WHEEL):
        fcntl.ioctl(fd, UI_SET_RELBIT, r)
    # struct uinput_user_dev: name[80], input_id (bustype, vendor, product, version), ff_effects_max,
    # absmax/absmin/absfuzz/absflat[64] each.
    dev = struct.pack("80sHHHHi", a.name.encode()[:79], BUS_USB, 0x1234, 0x5678, 1, 0) + b"\0" * (4 * 64 * 4)
    os.write(fd, dev)
    fcntl.ioctl(fd, UI_DEV_CREATE)
    print("created", flush=True)
    try:
        time.sleep(1.5)  # udev, libinput and sway add the device
        for m in a.move:
            dx, dy = (int(v) for v in m.split(","))
            emit(fd, EV_REL, REL_X, dx)
            emit(fd, EV_REL, REL_Y, dy)
            emit(fd, EV_SYN, 0, 0)
            print("moved %d,%d" % (dx, dy), flush=True)
            time.sleep(0.05)
        time.sleep(a.hold)
    finally:
        fcntl.ioctl(fd, UI_DEV_DESTROY)
        os.close(fd)
        print("removed", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

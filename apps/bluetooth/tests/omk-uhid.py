#!/usr/bin/python3
"""omk-uhid.py: create HID devices through /dev/uhid exactly as bluetoothd does for a paired
Bluetooth keyboard or mouse (UHID_CREATE2, bus BUS_BLUETOOTH), hold them, never send a report.

  omk-uhid.py [--name PREFIX] [--seconds N]

Creates "<PREFIX> keyboard" (boot keyboard descriptor) and "<PREFIX> mouse" (boot mouse
descriptor), prints "ready" once both exist, removes them after N seconds (default 20) or on
SIGTERM/SIGINT or when stdin closes. No input report is ever written, so no key or motion reaches
any program that opens the nodes. Needs root and the uhid module (omarkable-bt-hw up loads it).
"""
import os
import select
import signal
import struct
import sys
import time

UHID_DESTROY = 1
UHID_CREATE2 = 11
BUS_BLUETOOTH = 0x05
VENDOR = 0x1234
PRODUCT_KBD, PRODUCT_MOUSE = 0xB7E1, 0xB7E2

# HID 1.11 appendix B boot descriptors.
KBD = bytes([
    0x05, 0x01, 0x09, 0x06, 0xA1, 0x01, 0x05, 0x07, 0x19, 0xE0, 0x29, 0xE7, 0x15, 0x00, 0x25, 0x01,
    0x75, 0x01, 0x95, 0x08, 0x81, 0x02, 0x95, 0x01, 0x75, 0x08, 0x81, 0x01, 0x95, 0x05, 0x75, 0x01,
    0x05, 0x08, 0x19, 0x01, 0x29, 0x05, 0x91, 0x02, 0x95, 0x01, 0x75, 0x03, 0x91, 0x01, 0x95, 0x06,
    0x75, 0x08, 0x15, 0x00, 0x25, 0x65, 0x05, 0x07, 0x19, 0x00, 0x29, 0x65, 0x81, 0x00, 0xC0])
MOUSE = bytes([
    0x05, 0x01, 0x09, 0x02, 0xA1, 0x01, 0x09, 0x01, 0xA1, 0x00, 0x05, 0x09, 0x19, 0x01, 0x29, 0x03,
    0x15, 0x00, 0x25, 0x01, 0x95, 0x03, 0x75, 0x01, 0x81, 0x02, 0x95, 0x01, 0x75, 0x05, 0x81, 0x01,
    0x05, 0x01, 0x09, 0x30, 0x09, 0x31, 0x15, 0x81, 0x25, 0x7F, 0x75, 0x08, 0x95, 0x02, 0x81, 0x06,
    0xC0, 0xC0])


def create2(name, uniq, product, rd):
    # struct uhid_create2_req: name[128] phys[64] uniq[64] rd_size u16, bus u16, vendor, product,
    # version, country u32, rd_data[4096]; the event is u32 type + the request, packed.
    req = struct.pack("<128s64s64sHHIIII4096s", name.encode(), b"omk-uhid-test", uniq.encode(),
                      len(rd), BUS_BLUETOOTH, VENDOR, product, 1, 0, rd)
    return struct.pack("<I", UHID_CREATE2) + req


def main():
    prefix, seconds = "omk-bt-uhid-test", 20.0
    a = sys.argv[1:]
    while a:
        if a[0] == "--name" and len(a) > 1:
            prefix, a = a[1], a[2:]
        elif a[0] == "--seconds" and len(a) > 1:
            seconds, a = float(a[1]), a[2:]
        else:
            print(__doc__.strip(), file=sys.stderr)
            return 2
    fds = []
    stop = {"now": False}
    signal.signal(signal.SIGTERM, lambda *_: stop.update(now=True))
    signal.signal(signal.SIGINT, lambda *_: stop.update(now=True))
    try:
        for kind, product, rd in (("keyboard", PRODUCT_KBD, KBD), ("mouse", PRODUCT_MOUSE, MOUSE)):
            fd = os.open("/dev/uhid", os.O_RDWR | os.O_CLOEXEC)
            fds.append(fd)
            os.write(fd, create2("%s %s" % (prefix, kind), "omk-uhid-test-%d" % len(fds), product, rd))
        print("ready", flush=True)
        end = time.monotonic() + seconds
        watch = [sys.stdin] if not sys.stdin.isatty() else []
        while not stop["now"] and time.monotonic() < end:
            # Drain kernel events (START, OPEN, OUTPUT for LEDs) so the queue never fills.
            r, _, _ = select.select(fds + watch, [], [], 0.5)
            for x in r:
                if x is sys.stdin:
                    if not sys.stdin.readline():
                        stop["now"] = True
                else:
                    os.read(x, 4380)
    finally:
        for fd in fds:
            try:
                os.write(fd, struct.pack("<I", UHID_DESTROY))
            except OSError:
                pass
            os.close(fd)
        print("destroyed", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())

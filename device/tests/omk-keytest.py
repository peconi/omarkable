#!/usr/bin/env python3
"""omk-keytest: type key chords into a compositor through a virtual uinput keyboard.

Runs as root inside the chroot (or anywhere with /dev/uinput). The compositor sees a new
keyboard and applies the same xkb settings as for the Type Folio (sway `input type:keyboard`),
so this checks the modifier mapping end to end without anyone at the keyboard. Every compositor
on the tablet sees the device: a test aimed at a headless test sway first sets
`input <vendor>:<product>:<name> events disabled` in every other sway (device/tests/omk-keymap-test.sh).

  omk-keytest.py [--name N] [--product P] CHORD [CHORD...]
      e.g. RIGHTMETA+ENTER  CAPSLOCK+ENTER  LEFTALT+ENTER  (one chord per 1.5 s)
  omk-keytest.py [--name N] [--product P] --serve FIFO
      keep the device until "quit"; each line read from FIFO is chords separated by spaces,
      "type WORD" (lowercase letters, digits, '-' and '.'), or "sleep SECONDS"; "ok" lines
      are written to FIFO.done after each line
Key names are Linux KEY_* names without the prefix (see linux/input-event-codes.h).
The default device is vendor 0x1234, product 0x5678, name omarkable-keytest.
"""
import fcntl, os, struct, sys, time

KEYS = {
    "ESC": 1, "1": 2, "2": 3, "3": 4, "4": 5, "5": 6, "6": 7, "7": 8, "8": 9, "9": 10, "0": 11,
    "MINUS": 12, "EQUAL": 13, "BACKSPACE": 14, "TAB": 15,
    "Q": 16, "W": 17, "E": 18, "R": 19, "T": 20, "Y": 21, "U": 22, "I": 23, "O": 24, "P": 25,
    "ENTER": 28, "LEFTCTRL": 29,
    "A": 30, "S": 31, "D": 32, "F": 33, "G": 34, "H": 35, "J": 36, "K": 37, "L": 38,
    "LEFTSHIFT": 42, "Z": 44, "X": 45, "C": 46, "V": 47, "B": 48, "N": 49, "M": 50, "DOT": 52,
    "RIGHTSHIFT": 54, "LEFTALT": 56, "SPACE": 57, "CAPSLOCK": 58, "RIGHTALT": 100,
    "HOME": 102, "UP": 103, "LEFT": 105, "RIGHT": 106, "END": 107, "DOWN": 108, "INSERT": 110,
    "DELETE": 111, "LEFTMETA": 125, "RIGHTMETA": 126,
}
TYPE = {c: c.upper() for c in "abcdefghijklmnopqrstuvwxyz0123456789"}
TYPE.update({"-": "MINUS", ".": "DOT"})
EV_SYN, EV_KEY = 0, 1
UI_SET_EVBIT, UI_SET_KEYBIT = 0x40045564, 0x40045565
UI_DEV_SETUP, UI_DEV_CREATE, UI_DEV_DESTROY = 0x405C5503, 0x5501, 0x5502


def emit(fd, etype, code, value):
    os.write(fd, struct.pack("llHHi", 0, 0, etype, code, value))


def chord(fd, text):
    codes = [KEYS[k.upper()] for k in text.split("+")]
    for c in codes:
        emit(fd, EV_KEY, c, 1); emit(fd, EV_SYN, 0, 0); time.sleep(0.05)
    for c in reversed(codes):
        emit(fd, EV_KEY, c, 0); emit(fd, EV_SYN, 0, 0); time.sleep(0.05)


def serve(fd, fifo):
    while True:
        with open(fifo) as f:
            lines = f.read().splitlines()
        for line in lines:
            words = line.split()
            if not words:
                continue
            if words[0] == "quit":
                return
            if words[0] == "sleep":
                time.sleep(float(words[1]))
            elif words[0] == "type":
                for ch in " ".join(words[1:]):
                    chord(fd, TYPE[ch])
                    time.sleep(0.03)
            else:
                for w in words:
                    chord(fd, w)
                    time.sleep(0.3)
            print("sent", line, flush=True)
            with open(fifo + ".done", "a") as d:
                d.write("ok %s\n" % line)


def main(argv):
    name, product, fifo = "omarkable-keytest", 0x5678, None
    while argv and argv[0].startswith("--"):
        opt = argv.pop(0)
        if opt == "--name":
            name = argv.pop(0)
        elif opt == "--product":
            product = int(argv.pop(0), 0)
        elif opt == "--serve":
            fifo = argv.pop(0)
        else:
            sys.exit("omk-keytest: unknown option %s" % opt)
    fd = os.open("/dev/uinput", os.O_WRONLY | os.O_NONBLOCK)
    fcntl.ioctl(fd, UI_SET_EVBIT, EV_KEY)
    for code in range(1, 128):
        fcntl.ioctl(fd, UI_SET_KEYBIT, code)
    setup = struct.pack("HHHH80sI", 0x06, 0x1234, product, 1, name.encode()[:79], 0)
    fcntl.ioctl(fd, UI_DEV_SETUP, setup)
    fcntl.ioctl(fd, UI_DEV_CREATE)
    print("created %d:%d:%s" % (0x1234, product, name), flush=True)
    time.sleep(2.0)  # let udev and the compositor pick the device up
    try:
        if fifo:
            serve(fd, fifo)
        else:
            for c in argv:
                chord(fd, c)
                print("sent", c, flush=True)
                time.sleep(1.5)
    finally:
        time.sleep(0.5)
        fcntl.ioctl(fd, UI_DEV_DESTROY)
        os.close(fd)


if __name__ == "__main__":
    if len(sys.argv) < 2:
        print(__doc__.strip()); sys.exit(2)
    main(sys.argv[1:])

#!/usr/bin/python3
"""omk-ui-tap.py: tap a button of the first-run screens with the pen (or a finger), by its action.

The screens write their hit boxes (cell rows and columns) to OMK_UI_DEBUG when that is set; this
reads that file, picks the box whose action matches, converts its centre to output pixels with the
window's cell size, and taps it through omk-touchtap.py on the real digitizer node.

  omk-ui-tap.py DEBUG_JSON ACTION [ARG] [--touch] [--wait-step STEP] [--dry-run]
      ACTION and ARG as in the screen's actions: start, digit 4, choose 0, nopin, next, finish,
      letter o, back, tour ...
  omk-ui-tap.py DEBUG_JSON --show        print the step and every hit box
Run as root on the tablet; the output is 2160x1620 (scale 2) and the window full screen, so cell
(r, c) covers pixels (c*cw .. (c+1)*cw, r*ch .. (r+1)*ch) with cw, ch from the JSON's "cell".
"""
import json
import os
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.realpath(__file__))


def load(path, want_step=None, timeout=15):
    t_end = time.time() + timeout
    d = {}
    while True:
        try:
            with open(path) as f:
                d = json.load(f)
            if want_step is None or d.get("step") == want_step:
                return d
        except (OSError, ValueError):
            pass
        if time.time() > t_end:
            sys.exit("omk-ui-tap: step %s not reached (last: %s)" % (want_step, d.get("step")))
        time.sleep(0.2)


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    flags = [a for a in sys.argv[1:] if a.startswith("--")]
    want = None
    if "--wait-step" in sys.argv:
        want = sys.argv[sys.argv.index("--wait-step") + 1]
        args.remove(want)
    path = args[0]
    d = load(path, want)
    if "--show" in flags:
        print("step=%s kind=%s rows=%s cols=%s cell=%s msg=%r" % (d["step"], d["kind"], d["rows"], d["cols"], d["cell"], d["msg"]))
        for h in d["hits"]:
            print(h)
        return 0
    action = args[1:]
    hit = None
    for h in reversed(d["hits"]):  # later boxes win, as in the screen
        if [str(x) for x in h[4:]] == action:
            hit = h
            break
    if not hit:
        sys.exit("omk-ui-tap: no box for %s on step %s" % (action, d["step"]))
    cw, ch = d["cell"]
    r0, c0, r1, c1 = hit[:4]
    x = int((c0 + c1) / 2 * cw)
    y = int((r0 + r1) / 2 * ch)
    tool = "touch" if "--touch" in flags else "pen"
    print("tap %s at %d,%d (%s on step %s)" % (tool, x, y, " ".join(action), d["step"]))
    if "--dry-run" not in flags:
        subprocess.run([sys.executable, os.path.join(HERE, "omk-touchtap.py"), tool, str(x), str(y)], check=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())

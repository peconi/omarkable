#!/usr/bin/env python3
"""swap_trace.py: split the panel bridge's swap-to-first-frame time from an ftrace capture.

The capture (tools/bench/pen/swap-trace.sh, on the tablet) holds, on one clock:
  - the bridge's markers (`trace on`, bridge/src/main.c): `omk swap X Y W H mode=M flags=F` per engine
    swap and `omk input pen-near|pen-down|finger-down|key kick=K` per input that may draw (K = 1 when
    the bridge wrote the G2194's enable_nowait, 0 when it had no reason, -1 on an error);
  - the LCDIF interrupt (irq_handler_entry filtered on its irq): one per panel frame;
  - the G2194 driver's "pgood took N us" debug line (dynamic debug on, printk:console event).
For every swap it prints the time to the first LCDIF frame, the power-good wait inside it when the
rails came up for it, the time since the last frame before it (a pause: the rails were down) and the
input that preceded it, then a summary per group: after a pause (no frame in the 1 s before) and busy.

  python3 tools/bench/pen/swap_trace.py TRACE [--json]
docs/pen.md, "Swap to the first panel frame". Host test: tools/bench/pen/tests/test_swap_trace.py.
"""
import json
import re
import sys

LINE = re.compile(r"\s(\d+\.\d+):\s+([\w:]+):\s?(.*)$")
SWAP = re.compile(r"omk swap (-?\d+) (-?\d+) (\d+) (\d+) mode=(-?\d+) flags=(-?\d+)")
INPUT = re.compile(r"omk input (\S+) kick=(-?\d+)")
PGOOD = re.compile(r"pgood took (\d+) ?us")
PAUSE_S = 1.0     # no panel frame for this long before a swap: "after a pause"
WINDOW_S = 0.5    # a swap's first frame is looked for this long, its input this long before it


def parse(lines):
    """Events as (time s, kind, data): kind swap, input, frame or pgood."""
    ev = []
    for line in lines:
        m = LINE.search(line)
        if not m:
            continue
        t, name, rest = float(m.group(1)), m.group(2), m.group(3)
        if name.endswith("irq_handler_entry"):
            ev.append((t, "frame", None))
            continue
        s = SWAP.search(rest)
        if s:
            ev.append((t, "swap", {"rect": [int(v) for v in s.groups()[:4]], "mode": int(s.group(5)),
                                   "flags": int(s.group(6))}))
            continue
        i = INPUT.search(rest)
        if i:
            ev.append((t, "input", {"what": i.group(1), "kick": int(i.group(2))}))
            continue
        p = PGOOD.search(rest)
        if p:
            ev.append((t, "pgood", {"us": int(p.group(1))}))
    ev.sort(key=lambda e: e[0])
    return ev


def split(ev):
    """One row per swap (see the module text)."""
    frames = [t for t, k, _ in ev if k == "frame"]
    rows = []
    fi = 0
    for idx, (t, k, d) in enumerate(ev):
        if k != "swap":
            continue
        while fi < len(frames) and frames[fi] < t:
            fi += 1
        first = frames[fi] if fi < len(frames) and frames[fi] - t <= WINDOW_S else None
        prev = frames[fi - 1] if fi > 0 else None
        pg = next((e for e in ev if e[1] == "pgood" and t <= e[0] <= (first if first is not None else t + WINDOW_S)), None)
        inp = None
        for j in range(idx - 1, -1, -1):
            tj, kj, dj = ev[j]
            if t - tj > WINDOW_S:
                break
            if kj == "input":
                inp = (tj, dj)
                break
        rows.append({
            "t": t,
            "rect": d["rect"], "mode": d["mode"],
            "to_first_frame_ms": None if first is None else round((first - t) * 1000, 2),
            "pgood_us": pg[2]["us"] if pg else None,
            "pgood_line_ms": round((pg[0] - t) * 1000, 2) if pg else None,
            "idle_before_s": None if prev is None else round(t - prev, 3),
            "after_pause": prev is None or t - prev >= PAUSE_S,
            "input": None if inp is None else inp[1]["what"],
            "input_to_swap_ms": None if inp is None else round((t - inp[0]) * 1000, 2),
            "kicked": None if inp is None else inp[1]["kick"] == 1,
        })
    return rows


def stats(values):
    v = sorted(x for x in values if x is not None)
    if not v:
        return None
    pick = lambda q: v[min(len(v) - 1, int(round(q * (len(v) - 1))))]
    return {"n": len(v), "p50": pick(0.5), "p90": pick(0.9), "max": v[-1]}


def summary(rows):
    out = {}
    for name, sel in (("after_pause", [r for r in rows if r["after_pause"]]),
                      ("busy", [r for r in rows if not r["after_pause"]])):
        out[name] = {
            "swaps": len(sel),
            "to_first_frame_ms": stats(r["to_first_frame_ms"] for r in sel),
            "pgood_us": stats(r["pgood_us"] for r in sel),
            "kicked": sum(1 for r in sel if r["kicked"]),
        }
    out["no_frame"] = sum(1 for r in rows if r["to_first_frame_ms"] is None)
    return out


def main(argv):
    if len(argv) < 2 or argv[1] in ("-h", "--help"):
        print(__doc__.strip())
        return 0 if len(argv) >= 2 else 2
    with open(argv[1], encoding="utf-8", errors="replace") as f:
        rows = split(parse(f))
    s = summary(rows)
    if "--json" in argv:
        print(json.dumps({"swaps": rows, "summary": s}, indent=1))
        return 0
    print("%-12s %-22s %5s %9s %9s %9s %8s %s" % ("t", "rect", "mode", "first_ms", "pgood_us", "idle_s", "input", "kick"))
    for r in rows:
        print("%-12.6f %-22s %5d %9s %9s %9s %8s %s" % (
            r["t"], ",".join(map(str, r["rect"])), r["mode"], r["to_first_frame_ms"], r["pgood_us"],
            r["idle_before_s"], r["input"] or "-", "-" if r["kicked"] is None else int(r["kicked"])))
    for name in ("after_pause", "busy"):
        g = s[name]
        print("%s: %d swaps, swap to first frame %s ms, power-good wait %s us, %d with an early power-up" % (
            name, g["swaps"], g["to_first_frame_ms"], g["pgood_us"], g["kicked"]))
    print("swaps with no frame within %d ms: %d" % (WINDOW_S * 1000, s["no_frame"]))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))

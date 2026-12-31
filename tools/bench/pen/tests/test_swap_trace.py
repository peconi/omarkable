#!/usr/bin/env python3
"""Host test of tools/bench/pen/swap_trace.py on a synthetic ftrace capture (no tablet).
    python3 tools/bench/pen/tests/test_swap_trace.py      -> "N passed, 0 failed"
"""
import importlib.util
import os
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(HERE, "..", "swap_trace.py")
spec = importlib.util.spec_from_file_location("swap_trace", SRC)
st = importlib.util.module_from_spec(spec)
spec.loader.exec_module(st)

passed = failed = 0


def check(cond, msg):
    global passed, failed
    if cond:
        passed += 1
    else:
        failed += 1
        print("FAIL: " + msg)


def mk(t, ev, rest, task="omarkable-panel-512"):
    return "%16s [000] d..1. %.6f: %s: %s" % (task, t, ev, rest)


TRACE = [
    "# tracer: nop",
    # a lone dot after a long pause: pen near (kicked), swap, pgood 41 ms later, first frame at +95 ms
    mk(100.000000, "tracing_mark_write", "omk input pen-near kick=1"),
    mk(100.012000, "tracing_mark_write", "omk input pen-down kick=0"),
    mk(100.055000, "tracing_mark_write", "omk swap 800 600 16 16 mode=0 flags=0"),
    mk(100.096000, "console", "[  812.345678] g2194-regulator 1-0048: pgood took 38250 us", task="kworker/0:1-33"),
    mk(100.150000, "irq_handler_entry", "irq=58 name=32e00000.lcdif", task="<idle>-0"),
    mk(100.161765, "irq_handler_entry", "irq=58 name=32e00000.lcdif", task="<idle>-0"),
    # busy: a swap 50 ms after the last frame, first frame 30 ms later, no pgood
    mk(100.211000, "tracing_mark_write", "omk swap 810 610 16 16 mode=0 flags=0"),
    mk(100.241000, "irq_handler_entry", "irq=58 name=32e00000.lcdif", task="<idle>-0"),
    # a swap no frame followed (the window is 500 ms)
    mk(103.000000, "tracing_mark_write", "omk swap 0 0 100 100 mode=1 flags=0"),
    "garbage line that matches nothing",
]


def test_rows():
    rows = st.split(st.parse(TRACE))
    check(len(rows) == 3, "3 swaps, got %d" % len(rows))
    a, b, c = rows
    check(a["to_first_frame_ms"] == 95.0, "lone dot: 95 ms to the first frame, got %s" % a["to_first_frame_ms"])
    check(a["pgood_us"] == 38250 and a["pgood_line_ms"] == 41.0, "lone dot: pgood 38250 us at +41 ms (%s, %s)" % (a["pgood_us"], a["pgood_line_ms"]))
    check(a["after_pause"] and a["idle_before_s"] is None, "lone dot is after a pause")
    check(a["input"] == "pen-down" and a["input_to_swap_ms"] == 43.0, "nearest input pen-down 43 ms before (%s %s)" % (a["input"], a["input_to_swap_ms"]))
    check(a["rect"] == [800, 600, 16, 16] and a["mode"] == 0, "rect and mode parsed")
    check(b["to_first_frame_ms"] == 30.0 and not b["after_pause"] and b["pgood_us"] is None, "busy swap: 30 ms, no pgood (%s)" % b)
    check(b["idle_before_s"] == 0.049, "busy swap: 49 ms since the last frame (%s)" % b["idle_before_s"])
    check(c["to_first_frame_ms"] is None, "a swap with no frame within 500 ms has none")


def test_summary_and_cli():
    s = st.summary(st.split(st.parse(TRACE)))
    check(s["after_pause"]["swaps"] == 2 and s["busy"]["swaps"] == 1, "groups %s" % s)
    check(s["after_pause"]["to_first_frame_ms"]["p50"] == 95.0, "after a pause p50 95 ms")
    check(s["after_pause"]["kicked"] == 0, "the nearest input (pen-down) did not kick: 0 counted")
    check(s["no_frame"] == 1, "one swap without a frame")
    path = os.path.join(os.environ.get("TMPDIR", "/tmp"), "omk-swap-trace-test.%d.txt" % os.getpid())
    with open(path, "w", encoding="utf-8") as f:
        f.write("\n".join(TRACE) + "\n")
    try:
        r = subprocess.run([sys.executable, SRC, path], capture_output=True, text=True)
        check(r.returncode == 0 and "after_pause: 2 swaps" in r.stdout and "busy: 1 swaps" in r.stdout, "CLI table: %s %s" % (r.stdout[-300:], r.stderr))
        r = subprocess.run([sys.executable, SRC, path, "--json"], capture_output=True, text=True)
        check(r.returncode == 0 and '"pgood_us": 38250' in r.stdout, "CLI json")
    finally:
        os.unlink(path)


def test_script_shape():
    sh = open(os.path.join(HERE, "..", "swap-trace.sh"), encoding="utf-8").read()
    r = subprocess.run(["bash", "-n", os.path.join(HERE, "..", "swap-trace.sh")], capture_output=True, text=True)
    check(r.returncode == 0, "swap-trace.sh parses: %s" % r.stderr)
    check("trap cleanup EXIT" in sh and "trace off" in sh and "-p' >" in sh, "the script puts everything back on exit")
    check('"irq == $irq"' in sh and "pgood" in sh and "printk/console" in sh, "LCDIF irq filter, pgood via printk:console")


test_rows()
test_summary_and_cli()
test_script_shape()
print("%d passed, %d failed" % (passed, failed))
sys.exit(1 if failed else 0)

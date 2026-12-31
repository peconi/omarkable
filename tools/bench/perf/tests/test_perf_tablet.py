#!/usr/bin/env python3
"""Host test of tools/bench/perf/perf-tablet.py's launch conditions (no tablet): the memory bus
reading, the forced-High bus switch and its restore, and the launch options.
    python3 tools/bench/perf/tests/test_perf_tablet.py      -> "N passed, 0 failed"
"""
import importlib.machinery
import importlib.util
import os
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.join(HERE, "..", "perf-tablet.py")
loader = importlib.machinery.SourceFileLoader("perf_tablet", SRC)
spec = importlib.util.spec_from_loader("perf_tablet", loader)
pt = importlib.util.module_from_spec(spec)
loader.exec_module(pt)

passed = failed = 0


def check(cond, msg):
    global passed, failed
    if cond:
        passed += 1
    else:
        failed += 1
        print("FAIL: " + msg)


def raises(fn, exc=SystemExit):
    try:
        fn()
    except exc:
        return True
    return False


# busfreq's time_in_mode: the 2026-12-25 record's one-line form and a per-line form
check(pt.bus_modes("High 41294 Audio 0 Low 0") == {"High": 41294, "Audio": 0, "Low": 0}, "one-line time_in_mode")
check(pt.bus_modes("High: 5\nAudio: 0\nLow: 7\n") == {"High": 5, "Audio": 0, "Low": 7}, "per-line time_in_mode")
check(pt.bus_modes("") == {} and pt.bus_modes(None) == {}, "no busfreq file: no modes")
check(pt.bus_modes("High x Low 3") == {}, "an unreadable value: no modes, never half a reading")
check(pt.bus_delta({"High": 10, "Low": 5}, {"High": 12, "Low": 85}) == {"High": 2, "Low": 80}, "delta per mode")
check(pt.bus_delta({}, {"High": 3}) == {}, "delta needs both readings")
check(pt.low_share({"High": 20, "Audio": 0, "Low": 80}) == 0.8, "Low share of the window")
check(pt.low_share({}) is None and pt.low_share({"High": 0, "Low": 0}) is None, "no time: no share")

# launch options: --bus high (the bus held High for the runs) or as-found (the default)
check(pt.launch_opts([]) == (3, False, "as-found"), "defaults")
check(pt.launch_opts(["--runs", "2", "--warmup", "--bus", "high"]) == (2, True, "high"), "all options")
check(raises(lambda: pt.launch_opts(["--bus", "low"])), "an unknown bus mode is refused")
check(raises(lambda: pt.launch_opts(["--frobnicate"])), "an unknown option is refused")

# the forced-High bus: enable 0 while the runs go, the value found put back afterwards, also on an error
with tempfile.TemporaryDirectory() as d:
    pt.BUSFREQ = d
    en = os.path.join(d, "enable")
    with open(en, "w") as f:
        f.write("1\n")
    with pt.bus_forced("as-found") as forced:
        check(forced is False and open(en).read().strip() == "1", "as-found leaves the bus alone")
    with pt.bus_forced("high") as forced:
        check(forced is True and open(en).read().strip() == "0", "high: enable 0 while the runs go")
    check(open(en).read().strip() == "1", "high: the value found is back afterwards")
    try:
        with pt.bus_forced("high"):
            raise RuntimeError("a run failed")
    except RuntimeError:
        pass
    check(open(en).read().strip() == "1", "the value found is back after a failed run too")
    with open(en, "w") as f:
        f.write("0\n")
    with pt.bus_forced("high"):
        pass
    check(open(en).read().strip() == "0", "a bus found held High stays held High")
    os.unlink(en)
    check(raises(lambda: pt.bus_forced("high").__enter__()), "high without busfreq's switch is refused")

# night1 (2026-12-30): `launch ... --bus high` left busfreq at "disabled". The kernel's enable file reads
# "Bus frequency scaling is enabled" and its store takes only "1" or "0" (anything else is ignored), so the
# value found must go back as the word the store takes, on every exit path.
with tempfile.TemporaryDirectory() as d:
    pt.BUSFREQ = d
    en = os.path.join(d, "enable")
    for shown, word in (("Bus frequency scaling is enabled\n", "1"), ("Bus frequency scaling is disabled\n", "0")):
        with open(en, "w") as f:
            f.write(shown)
        with pt.bus_forced("high"):
            check(open(en).read().strip() == "0", "high: 0 while the runs go")
        check(open(en).read().strip() == word, "the kernel's %r goes back as %s (the word its store takes)" %
              (shown.strip(), word))
    with open(en, "w") as f:
        f.write("Bus frequency scaling is enabled\n")
    code = ("import importlib.machinery as m, importlib.util as u, os, signal, sys, time; "
            "l = m.SourceFileLoader('pt', sys.argv[1]); pt = u.module_from_spec(u.spec_from_loader('pt', l)); "
            "l.exec_module(pt); pt.BUSFREQ = sys.argv[2]; sig = getattr(signal, sys.argv[3])\n"
            "with pt.bus_forced('high'):\n    os.kill(os.getpid(), sig); time.sleep(5)\n")
    import subprocess
    for sig in ("SIGTERM", "SIGHUP"):
        with open(en, "w") as f:
            f.write("1\n")
        r = subprocess.run([sys.executable, "-c", code, SRC, d, sig], capture_output=True, timeout=30)
        check(r.returncode != 0 and open(en).read().strip() == "1",
              "%s during the runs: the bus switch is back at 1 (rc %d)" % (sig, r.returncode))
    with open(en, "w") as f:
        f.write("something else\n")
    check(raises(lambda: pt.bus_forced("high").__enter__()), "an unknown state is refused, nothing written")
    check(open(en).read().strip() == "something else", "... and the file is untouched")

# the conditions record of every launch: present keys even on a machine without the tablet's files
c = pt.conditions("as-found")
for k in ("usb_udc", "charger_online", "cpu_max_khz", "power_profile", "busfreq_enable", "bus_input_boosts",
          "bus_forced_high"):
    check(k in c, "conditions has " + k)

print("%d passed, %d failed" % (passed, failed))
sys.exit(1 if failed else 0)

#!/usr/bin/env python3
"""Host test of the ink and typing path's priorities (docs/pen.md, Priorities): sway at nice -5 and the
focused window's app at -2 (omarkable-display's Nicer, with a fake setpriority), the session's
RLIMIT_NICE that allows it (full mode's limits.d), the panel bridge at -5 (it raises itself as root),
background work at nice 19 with idle IO (session-init's books and dictionaries, the library sync's
unit), and the settle window's `batch` sent by our own apps (the grid and Settings, the bar's panels).
    python3 device/tests/test-priority.py      -> "N passed, 0 failed"
"""
import importlib.machinery
import importlib.util
import os
import re
import sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
passed = failed = 0


def check(cond, msg):
    global passed, failed
    if cond:
        passed += 1
    else:
        failed += 1
        print("FAIL: " + msg)


def read(rel):
    with open(os.path.join(ROOT, rel), encoding="utf-8") as f:
        return f.read()


def load_display():
    src = os.path.join(ROOT, "rootfs/bin/omarkable-display")
    loader = importlib.machinery.SourceFileLoader("omkdisplay_prio", src)
    spec = importlib.util.spec_from_loader("omkdisplay_prio", loader)
    m = importlib.util.module_from_spec(spec)
    loader.exec_module(m)
    return m


def test_nicer():
    m = load_display()
    check(hasattr(m, "Nicer") and hasattr(m, "sway_pid"), "omarkable-display has Nicer and sway_pid")
    if not hasattr(m, "Nicer"):
        return
    check(m.sway_pid("/run/user/1000/sway-ipc.1000.4242.sock") == 4242, "sway's pid from SWAYSOCK")
    check(m.sway_pid("/tmp/other.sock") is None, "no pid from another socket")
    calls = []
    n = m.Nicer(setprio=lambda pid, v: calls.append((pid, v)))
    n.start(4242)
    check(calls == [(4242, -5)], "sway at nice -5: %s" % calls)
    calls.clear()
    n.window({"change": "new", "container": {"pid": 900}})
    check(calls == [(900, 0)], "a new window's app (inherited -5 from sway) back to 0: %s" % calls)
    calls.clear()
    n.window({"change": "focus", "container": {"pid": 900}})
    check(calls == [(900, -2)], "the focused app at -2: %s" % calls)
    calls.clear()
    n.window({"change": "focus", "container": {"pid": 901}})
    check(calls == [(900, 0), (901, -2)], "focus moves: the old app to 0, the new at -2: %s" % calls)
    calls.clear()
    n.window({"change": "focus", "container": {"pid": 901}})
    check(calls == [(901, -2)], "the same app focused again stays at -2: %s" % calls)
    calls.clear()
    n.window({"change": "close", "container": {"pid": 901}})
    n.window({"change": "focus", "container": {"pid": 902}})
    check(calls == [(902, -2)], "a closed app is not touched again: %s" % calls)
    calls.clear()
    n.window({"change": "focus", "container": {}})  # a layer surface or an Xwayland window with no pid
    check(calls == [(902, 0)], "focus on something without a pid: the last app back to 0: %s" % calls)
    calls.clear()
    n.window({"change": "focus", "container": {"pid": 903}})
    check(calls == [(903, -2)], "the next app focused: only it changes (902 is already at 0): %s" % calls)

    def refuse(pid, v):
        if v < 0:
            raise PermissionError(1, "no RLIMIT_NICE")
        calls.append((pid, v))
    calls.clear()
    n = m.Nicer(setprio=refuse)
    n.start(4242)
    n.window({"change": "focus", "container": {"pid": 900}})
    n.window({"change": "new", "container": {"pid": 903}})
    check(not n.on and calls == [], "no RLIMIT_NICE (light mode): turned off, nothing changed: %s" % calls)
    calls.clear()
    n = m.Nicer(setprio=lambda pid, v: calls.append((pid, v)))
    n.start(None)
    n.window({"change": "focus", "container": {"pid": 1}})
    check(calls == [], "no sway pid, pid 1: never touched: %s" % calls)


def test_session_rlimit():
    path = "full/overlay/etc/security/limits.d/omarkable-session.conf"
    ok = os.path.exists(os.path.join(ROOT, path))
    check(ok, "%s exists" % path)
    if ok:
        lines = [l.split() for l in read(path).splitlines() if l.strip() and not l.startswith("#")]
        check(["omk", "-", "nice", "-5"] in lines, "the session user may go to nice -5: %s" % lines)
    sess = read("full/overlay/usr/lib/omarkable/full/session")
    check(re.search(r"^OMK_USER=omk$", sess, re.M) is not None, "the session user is omk (the limits.d line names it)")
    check("runuser" in sess, "the desktop's session opens through runuser (pam_limits applies limits.d)")


def test_bridge():
    main = read("bridge/src/main.c")
    check(re.search(r"OMK_MODE_PEN, 1000, 640, 0, 3, 1, -5, 1\}", main) is not None, "the bridge's default nice is -5")
    check("setpriority(PRIO_PROCESS, 0, opt.nice)" in main, "the bridge raises itself")
    check('"batch"' in main and "omk_settle_batch" in main, "the bridge takes `batch`")


def test_background():
    init = read("rootfs/bin/omarkable-session-init")
    for what in ("BOOKS_SH", "DICTS_SH"):
        m = re.search(r'nice -n (\d+) ionice -c 3 bash "\$%s"' % what, init)
        check(m is not None and m.group(1) == "19", "%s at nice 19 with idle IO" % what)
    unit = read("apps/rmsync/omarkable-rmsync.service")
    check("Nice=19" in unit and "IOSchedulingClass=idle" in unit, "the library sync's unit at nice 19, idle IO")
    sess = read("full/overlay/usr/lib/omarkable/full/session")
    check("nice -n 19 ionice -c 3" in sess, "the boot cache warm-up at nice 19, idle IO")


def test_batch_senders():
    grid = read("rootfs/lib/omarkable_grid.py")
    show = grid[grid.find("    def show(self, mode):"):]
    show = show[:show.find("\n    def ", 10)]
    check("panel_batch(600)" in show and 'panel_batch("end")' in show, "the grid and Settings send batch around show()")
    pb = grid.find("def panel_batch")
    check(pb >= 0 and "os.O_NONBLOCK" in grid[pb:pb + 900], "panel_batch never blocks")
    qml = read("rootfs/config/omarchy/bar/ShellOverlay.qml")
    check('["omarkable-refresh", "batch", "400"]' in qml, "the bar's panels send batch when they open")
    ref = read("rootfs/bin/omarkable-refresh")
    check("batch)" in ref and 'cmd="batch $arg"' in ref, "omarkable-refresh batch [MS|end]")


test_nicer()
test_session_rlimit()
test_bridge()
test_background()
test_batch_senders()
print("%d passed, %d failed" % (passed, failed))
sys.exit(1 if failed else 0)

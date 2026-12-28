#!/usr/bin/env python3
"""test-speedtest.py: rootfs/bin/omarkable-speedtest against fake Omarchy helpers, in a pseudo-terminal.

Checks that the light speed test window (the Omarchy menu's Trigger > Speed Test rows) shows the
helpers' last values, runs again on R, closes on any other key, and that started outside a terminal it
opens its own foot window (app_id org.omarchy.speedtest, a large font). Host only: python3 and bash 4+
(on macOS the Homebrew bash; the script runs inside the tablet's Arch root). Exit 0 when every check passed.
  python3 device/tests/test-speedtest.py
"""
import os
import re
import pty
import select
import shutil
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.realpath(__file__))
SCRIPT = os.path.join(HERE, "..", "..", "rootfs", "bin", "omarkable-speedtest")
failed = 0


def ok(m):
    print("ok   " + m)


def bad(m):
    global failed
    failed = 1
    print("FAIL " + m)


def find_bash():
    for b in ("/opt/homebrew/bin/bash", "/usr/local/bin/bash", "/usr/bin/bash", "/bin/bash"):
        if os.access(b, os.X_OK):
            v = subprocess.run([b, "-c", "echo ${BASH_VERSINFO[0]}"], capture_output=True, text=True).stdout.strip()
            if v.isdigit() and int(v) >= 4:
                return b
    return None


BASH = find_bash() or ""
if not BASH:
    print("test-speedtest: SKIP, no bash 4 or newer")
    sys.exit(0 if os.environ.get("OMK_ALLOW_SKIP") == "1" else 3)

T = tempfile.mkdtemp(prefix="omk-speedtest-test.")
fake = os.path.join(T, "bin")
os.makedirs(fake)


def put(name, body):
    p = os.path.join(fake, name)
    with open(p, "w") as f:
        f.write("#!/bin/sh\n" + body)
    os.chmod(p, 0o755)


put("omarchy-network-speedtest", 'if [ "$1" = down ]; then printf "12.3\\nnot a number\\n45.67\\n"; '
    'else printf "8.91\\n"; fi\necho "$1" >> "%s/calls"\n' % T)
# Omarchy 4.6.3's helper measures reading first, then writing; older ones wrote first.
put("omarchy-disk-speedtest", 'if [ -f "%s/read-first" ]; then printf "disk Test Disk\\nread 300\\nread 310.6\\nwrite 100\\nwrite 120.4\\n"; '
    'else printf "disk Test Disk\\nwrite 100\\nwrite 120.4\\nread 300\\nread 310.6\\n"; fi\n' % T)
put("foot", 'printf "%%s\\n" "$@" > "%s/foot-args"\n' % T)


def run_pty(mode, keys):
    """Run the script in a pty; send each key once the prompt shows; return (output, exit status)."""
    env = dict(os.environ, PATH=fake + ":" + os.environ.get("PATH", ""), XDG_RUNTIME_DIR=T, TERM="xterm")
    pid, fd = pty.fork()
    if pid == 0:
        os.execve(BASH, [BASH, SCRIPT, mode], env)
    out, sent, deadline = b"", 0, time.time() + 20
    while time.time() < deadline:
        r, _, _ = select.select([fd], [], [], 0.2)
        if r:
            try:
                chunk = os.read(fd, 4096)
            except OSError:
                break
            if not chunk:
                break
            out += chunk
        if sent < len(keys) and out.count(b"any key or a tap: close") > sent:
            os.write(fd, keys[sent].encode())
            sent += 1
    _, status = os.waitpid(pid, 0)
    return out.decode("utf-8", "replace"), os.waitstatus_to_exitcode(status)


out, rc = run_pty("network", ["q"])
if rc == 0 and "Download" in out and "45.7" in out and "Upload" in out and "8.9" in out:
    ok("network: last download and upload values shown (45.7, 8.9 Mbps); a key closes it")
else:
    bad("network: rc=%s output=%r" % (rc, out[-400:]))
if "\x1b[?1000h" in out and "\x1b[?1000l" in out:
    ok("network: taps reach it as mouse reports, turned off on exit")
else:
    bad("network: no mouse reporting around the prompt")
open(os.path.join(T, "calls"), "w").close()
out, rc = run_pty("network", ["r", "x"])
calls = open(os.path.join(T, "calls")).read().split()
if rc == 0 and calls == ["down", "up", "down", "up"]:
    ok("network: R runs the test again (down, up twice)")
else:
    bad("network again: rc=%s calls=%s" % (rc, calls))
out, rc = run_pty("disk", ["q"])
if rc == 0 and "Write" in out and "120" in out and "Read" in out and "311" in out:
    ok("disk: last write and read values shown (120, 311 MB/s)")
else:
    bad("disk: rc=%s output=%r" % (rc, out[-400:]))


def screen(out, rows=24, cols=80):
    """The terminal's last picture of OUT: carriage returns, newlines, erase line, home and clear."""
    grid = [[" "] * cols for _ in range(rows)]
    r = c = 0
    i = 0
    while i < len(out):
        ch = out[i]
        if ch == "\x1b":
            m = re.match(r"\x1b\[([0-9;?]*)([A-Za-z])", out[i:])
            if m:
                arg, op = m.group(1), m.group(2)
                if op == "K":
                    grid[r][c:] = [" "] * (cols - c)
                elif op == "H":
                    r = c = 0
                elif op == "J" and arg == "2":
                    grid = [[" "] * cols for _ in range(rows)]
                i += len(m.group(0))
                continue
            i += 1
            continue
        if ch == "\r":
            c = 0
        elif ch == "\n":
            r, c = min(r + 1, rows - 1), 0
        elif ch >= " " and c < cols:
            grid[r][c] = ch
            c += 1
        i += 1
    return ["".join(x).rstrip() for x in grid]


# What stays on the screen: one row per phase, whichever order the helper measures in, each with its last
# value (on the panel Omarchy 4.6.3's read-first order left "Write 0" above the write row and lost the read).
for order in ("write-first", "read-first"):
    flag = os.path.join(T, "read-first")
    if order == "read-first":
        open(flag, "w").close()
    elif os.path.exists(flag):
        os.remove(flag)
    out, rc = run_pty("disk", ["q"])
    rows = [ln.split() for ln in screen(out) if ln.strip()]
    want = [["Read", "311", "MB/s"], ["Write", "120", "MB/s"]]
    got = [x for x in rows if x and x[0] in ("Read", "Write")]
    if rc == 0 and sorted(got) == sorted(want) and len(got) == 2:
        ok("disk, %s: the screen keeps both rows (Read 311, Write 120 MB/s) and nothing else" % order)
    else:
        bad("disk, %s: rows on the screen %s" % (order, got))
if os.path.exists(os.path.join(T, "read-first")):
    os.remove(os.path.join(T, "read-first"))
env = dict(os.environ, PATH=fake + ":" + os.environ.get("PATH", ""))
p = subprocess.run([BASH, SCRIPT, "network"], stdin=subprocess.DEVNULL, capture_output=True, env=env)
args = open(os.path.join(T, "foot-args")).read().split("\n") if os.path.exists(os.path.join(T, "foot-args")) else []
if p.returncode == 0 and "org.omarchy.speedtest" in args and any("size=16" in a for a in args) and args[-2:-1] == ["network"]:
    ok("outside a terminal: opens foot (app_id org.omarchy.speedtest, 16 pt) running itself")
else:
    bad("outside a terminal: rc=%s foot args=%s" % (p.returncode, args))
p = subprocess.run([BASH, SCRIPT, "bogus"], capture_output=True)
if p.returncode == 2:
    ok("unknown mode: usage, exit 2")
else:
    bad("unknown mode: rc=%s" % p.returncode)
shutil.rmtree(T, ignore_errors=True)
print("OK" if not failed else "SOME CHECKS FAILED")
sys.exit(failed)

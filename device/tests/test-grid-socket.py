#!/usr/bin/python3
"""test-grid-socket.py: no message on the resident grid's control socket stops it from answering.

  python3 device/tests/test-grid-socket.py      -> "OK"
  OMK_GRID=FILE python3 device/tests/test-grid-socket.py   (another build's grid module, e.g. a red run)

The resident grid (`omarkable-grid --daemon`) takes one page name per connection on
$XDG_RUNTIME_DIR/omarkable-grid.sock. An empty message raised IndexError in Grid.command, the exception
left the GLib watch of serve(), and the grid then answered nothing until it restarted (gridfast review,
2026-12-30). Each malformed input below is sent by a fake client, and a normal request must still be
answered right after it: an empty line, a client that closes without a word, a line sent in two parts,
a partial line that never ends, a client that connects and never sends, an oversize line (one whose
first 64 bytes would have read as a page name, and a megabyte without a newline), invalid UTF-8, a
command that raises, and more silent clients than the grid reads at once. Each gets "no" or is closed,
with an `omarkable-grid: socket:` line on stderr; no silent client holds up another client's answer.

The real serve() and Grid.command of the grid module (loaded as test-settings-fast.py does, GTK 3 with
gtk-layer-shell stubbed, no window), on a GLib main loop, with a fake grid whose page commands answer
ok. Needs PyGObject with GTK 3 (Homebrew: gtk+3 pygobject3); without it, it says SKIP and passes.
"""
import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
GRID = os.environ.get("OMK_GRID", os.path.join(REPO, "rootfs", "lib", "omarkable_grid.py"))


def has_gtk(py):
    try:
        return subprocess.run([py, "-c", "import gi; gi.require_version('Gtk', '3.0'); from gi.repository import Gtk"],
                              capture_output=True, timeout=60).returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


if os.environ.get("OMK_SOCK_TEST_CHILD") != "1":
    for py in (sys.executable, "/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"):
        if py and os.path.exists(py) and has_gtk(py):
            env = dict(os.environ, OMK_SOCK_TEST_CHILD="1")
            sys.exit(subprocess.run([py, os.path.abspath(__file__)], env=env).returncode)
    print("test-grid-socket: SKIP (no Python with PyGObject and GTK 3 here: brew install gtk+3 pygobject3)")
    sys.exit(0)

import io  # noqa: E402
import socket  # noqa: E402
import threading  # noqa: E402
import time  # noqa: E402
import types  # noqa: E402

TMP = tempfile.mkdtemp(prefix="omk-gridsock-")
os.environ["XDG_RUNTIME_DIR"] = TMP

import gi  # noqa: E402
gi.require_version("Gtk", "3.0")
gi.require_version("Gdk", "3.0")
from gi.repository import GLib  # noqa: E402

ls = types.ModuleType("GtkLayerShell")
for fn in ("init_for_window", "set_namespace", "set_layer", "set_anchor", "set_keyboard_mode",
           "set_keyboard_interactivity", "set_margin", "set_monitor", "set_exclusive_zone"):
    setattr(ls, fn, lambda *a, **k: None)
ls.Layer = types.SimpleNamespace(OVERLAY=3, TOP=2)
ls.Edge = types.SimpleNamespace(TOP=0, BOTTOM=1, LEFT=2, RIGHT=3)
ls.KeyboardMode = types.SimpleNamespace(EXCLUSIVE=1, ON_DEMAND=2, NONE=0)
_req = gi.require_version
gi.require_version = lambda ns, v: None if ns == "GtkLayerShell" else _req(ns, v)
sys.modules["gi.repository.GtkLayerShell"] = ls
import gi.repository  # noqa: E402
gi.repository.GtkLayerShell = ls

import importlib.machinery  # noqa: E402
import importlib.util  # noqa: E402
sys.argv = ["omarkable-grid", "--daemon"]
sys.dont_write_bytecode = True
loader = importlib.machinery.SourceFileLoader("omkgrid", GRID)
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("omkgrid", loader))
loader.exec_module(m)
SOCK = m.SOCK = os.path.join(TMP, "omarkable-grid.sock")

fails = []


def check(cond, what):
    print(("ok   " if cond else "FAIL ") + what)
    if not cond:
        fails.append(what)


# Grid.command itself: an empty or blank message is no page, never an exception.
for blank in ("", "   "):
    try:
        r = m.Grid.command(types.SimpleNamespace(), blank)
        check(r is False, "Grid.command(%r) answers no (got %r)" % (blank, r))
    except Exception as e:  # noqa: BLE001
        check(False, "Grid.command(%r) answers no (raised %s)" % (blank, type(e).__name__))


class FakeGrid:
    """The page commands answer ok as a shown page would; "boom" raises; the rest is Grid.command's."""

    def __init__(self):
        self.got = []

    def command(self, msg):
        self.got.append(msg)
        if msg in ("ping", "apps", "settings"):
            return True
        if msg == "boom":
            raise RuntimeError("a command that fails")
        return m.Grid.command(self, msg)


grid = FakeGrid()
log = io.StringIO()
real_err = sys.stderr
sys.stderr = log
m.serve(grid)
loop = GLib.MainLoop()


def connect():
    c = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    c.settimeout(5)
    c.connect(SOCK)
    return c


def ask(parts, pause=0.3, shut=False, wait=5.0):
    """Send PARTS (bytes, or a list sent PAUSE apart), then read the answer: (bytes or "timeout"/"error", s)."""
    t0 = time.monotonic()
    try:
        c = connect()
        c.settimeout(wait)
        for i, p in enumerate(parts if isinstance(parts, list) else [parts]):
            if i:
                time.sleep(pause)
            try:
                c.sendall(p)
            except OSError:
                break
        if shut:
            c.shutdown(socket.SHUT_WR)
        try:
            ans = c.recv(64)
        except socket.timeout:
            ans = "timeout"
        except OSError:
            ans = b""  # reset: the grid closed on a line it did not read to the end
        c.close()
    except OSError:
        ans = "error"
    return ans, time.monotonic() - t0


def logged():
    return sum(1 for ln in log.getvalue().splitlines() if ln.startswith("omarkable-grid: socket:"))


def still_answers(after):
    ans, dt = ask(b"ping\n", wait=3.0)
    check(ans == b"ok\n" and dt < 1.0, "after %s: a ping is answered ok at once (got %r in %.2f s)" % (after, ans, dt))


def scenario():
    try:
        still_answers("start")

        for name, raw, shut in (("an empty line", b"\n", False), ("a blank line", b"   \n", False),
                                ("a connect and close", b"", True)):
            n = logged()
            ans, _ = ask(raw, shut=shut)
            check(ans in (b"no\n", b""), "%s gets no or a close (got %r)" % (name, ans))
            check(logged() > n, "%s is logged" % name)
            still_answers(name)

        ans, _ = ask([b"pi", b"ng\n"])
        check(ans == b"ok\n", "a line sent in two parts is read whole and answered ok (got %r)" % (ans,))
        ans, _ = ask(b"settings", shut=True)
        check(ans == b"ok\n", "a last line without its newline (the client closed its side) is taken (got %r)" % (ans,))

        n = logged()
        ans, dt = ask(b"sett", wait=6.0)
        check(ans in (b"no\n", b"") and dt < 3.5, "a partial line that never ends gets no or a close in time (got %r in %.2f s)" % (ans, dt))
        check(logged() > n, "the partial line is logged")
        still_answers("a partial line")

        n = logged()
        silent = connect()
        ans, dt = ask(b"ping\n", wait=3.0)
        check(ans == b"ok\n" and dt < 0.5, "a client that never sends holds up no other answer (got %r in %.2f s)" % (ans, dt))
        silent.settimeout(6)
        t0 = time.monotonic()
        try:
            got = silent.recv(64)
        except OSError:
            got = "timeout"
        dt = time.monotonic() - t0
        silent.close()
        check(got in (b"no\n", b"") and dt < 3.5, "the silent client is closed after its read timeout (got %r in %.2f s)" % (got, dt))
        check(logged() > n, "the silent client is logged")

        n = logged()
        before = len(grid.got)
        ans, _ = ask(b"settings" + b" " * 70 + b"x\n")
        check(ans in (b"no\n", b""), "an oversize line is refused, not read as its first 64 bytes (got %r)" % (ans,))
        check(not any(g.startswith("settings") for g in grid.got[before:]), "the oversize line reaches no command")
        check(logged() > n, "the oversize line is logged")
        still_answers("an oversize line")
        ans, _ = ask(b"a" * (1 << 20))
        check(ans in (b"no\n", b"", "error"), "a megabyte without a newline is refused (got %r)" % (ans,))
        still_answers("a megabyte without a newline")

        for name, raw in (("invalid UTF-8", b"\xff\xfeping\n"), ("a control character", b"ping\x00\n")):
            n = logged()
            before = len(grid.got)
            ans, _ = ask(raw)
            check(ans in (b"no\n", b""), "%s gets no (got %r)" % (name, ans))
            check(len(grid.got) == before, "%s reaches no command" % name)
            check(logged() > n, "%s is logged" % name)
            still_answers(name)

        n = logged()
        ans, _ = ask(b"boom\n")
        check(ans == b"no\n", "a command that raises answers no (got %r)" % (ans,))
        check(logged() > n, "the failed command is logged")
        still_answers("a command that raised")

        many = [connect() for _ in range(20)]
        ans, dt = ask(b"ping\n", wait=3.0)
        check(ans == b"ok\n" and dt < 0.5, "20 silent clients hold up no answer (got %r in %.2f s)" % (ans, dt))
        for c in many:
            c.close()
        still_answers("20 silent clients")
    finally:
        GLib.idle_add(loop.quit)


GLib.timeout_add_seconds(120, loop.quit)  # a wedged red run still ends
threading.Thread(target=scenario, daemon=True).start()
loop.run()
sys.stderr = real_err
if fails:
    print("test-grid-socket: %d check(s) failed" % len(fails))
    sys.exit(1)
print("OK")

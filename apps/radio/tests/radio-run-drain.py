#!/usr/bin/env python3
"""apps/radio/tests/radio-run-drain.py RADIO-RUN: does Radio Atlas's radio-run hand over all of a
helper's output when the reader is slow?

Radio Atlas runs every helper through radio-run, which forwards the helper's output to the shell
and stops 0.1 s after the helper exits. On the tablet the shell reads slowly while it draws the
globe, and the helper's pipe still held two chunks of the 255 KiB station list when `radio-fetch
world` exited, so radio-run stopped after 192 KiB with exit code 0 and the panel said "Station data
was not valid" (apps/radio/patches/0001-*.patch).

This runs RADIO-RUN the way RadioProcess.qml does (`python3 radio-run SECONDS COMMAND...`, not
independent), with a helper that writes about 250 KB of JSON at once and exits, and reads its
output 4 KiB every 20 ms. The helper's pipe is a socket pair with 1 MiB buffers, so the helper exits
with most of its output still unread on every system (Linux pipes behind a page-cache splice hold
that much too; a plain 64 KiB pipe on macOS would not), and prctl, which radio-run calls through
ctypes, is a stub on macOS. Prints one word: complete (exit 0, every byte, valid JSON), truncated
(exit 0, fewer bytes: the bug) or error (anything else, with details).
"""
import ctypes
import json
import os
import runpy
import socket
import subprocess
import sys
import time

ITEMS, ITEM_BYTES = 250, 1000
EXPECTED = 2 + ITEMS * (ITEM_BYTES + 2) + (ITEMS - 1)
PRODUCER = ("import sys; sys.stdout.buffer.write(b'[' + b','.join([b'\"' + b'x' * %d + b'\"'] * %d)"
            " + b']'); sys.stdout.flush()" % (ITEM_BYTES, ITEMS))


def host(radio_run):
    """Run radio-run in this process with roomy helper pipes and a prctl stub."""
    def roomy_pipe():
        reader, writer = socket.socketpair()
        reader.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 1 << 20)
        writer.setsockopt(socket.SOL_SOCKET, socket.SO_SNDBUF, 1 << 20)
        return reader.detach(), writer.detach()

    class Libc:
        @staticmethod
        def prctl(*_args):
            return 0

    real_cdll = ctypes.CDLL

    def cdll(name=None, *args, **kwargs):
        try:
            library = real_cdll(name, *args, **kwargs)
            getattr(library, "prctl")
            return library
        except (AttributeError, OSError):
            return Libc()

    os.pipe = roomy_pipe
    ctypes.CDLL = cdll
    sys.argv = [radio_run, "60", sys.executable, "-c", PRODUCER]
    runpy.run_path(radio_run, run_name="__main__")


def main():
    if len(sys.argv) == 3 and sys.argv[1] == "--host":
        host(sys.argv[2])
        return 0
    if len(sys.argv) != 2 or not os.path.isfile(sys.argv[1]):
        print("usage: radio-run-drain.py RADIO-RUN", file=sys.stderr)
        return 2
    run = subprocess.Popen([sys.executable, os.path.abspath(__file__), "--host", sys.argv[1]],
                           stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                           stderr=subprocess.DEVNULL)
    assert run.stdout is not None
    data = b""
    deadline = time.monotonic() + 90
    while time.monotonic() < deadline:
        chunk = os.read(run.stdout.fileno(), 4096)
        if not chunk:
            break
        data += chunk
        time.sleep(0.02)
    try:
        rc = run.wait(timeout=10)
    except subprocess.TimeoutExpired:
        run.kill()
        rc = "hung"
    run.stdout.close()
    if rc == 0 and len(data) == EXPECTED:
        try:
            json.loads(data)
            print("complete")
            return 0
        except ValueError:
            pass
    if rc == 0 and len(data) < EXPECTED:
        print("truncated")
        return 0
    print("error rc=%s bytes=%d of %d" % (rc, len(data), EXPECTED))
    return 0


if __name__ == "__main__":
    sys.exit(main())

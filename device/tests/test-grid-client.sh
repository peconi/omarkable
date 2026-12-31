#!/usr/bin/env bash
# test-grid-client.sh: off-device check of omarkable-grid's resident-grid client path, with a fake
# resident grid (a socket server in Python) instead of GTK. Runs on the host (macOS or Linux).
#   - a call with a resident grid sends its page name and exits 0 without loading GTK, and how long the
#     call takes (Python start plus one socket round trip)
#   - each page name arrives as sent (apps, settings, wifi, goodbye)
#   - a "no" answer is not taken as success; goodbye without a resident grid exits 1, so
#     omarkable-power falls back to `swaymsg exit`
#   - an unknown page is refused with exit 2
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
GRID=$HERE/../../rootfs/bin/omarkable-grid
T=$(mktemp -d "${TMPDIR:-/tmp}/omk-grid-test.XXXXXX")
fail=0
ok() { echo "ok   $*"; }
bad() { echo "FAIL $*"; fail=1; }
cleanup() { [ -n "${FAKE:-}" ] && kill "$FAKE" 2>/dev/null; rm -rf "$T"; }
trap cleanup EXIT

fake() { # answer: ok or no; logs each message to $T/got
  python3 - "$T/omarkable-grid.sock" "$1" "$T/got" <<'PY' &
import os, socket, sys
path, answer, log = sys.argv[1:]
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.bind(path); s.listen(4)
while True:
    c, _ = s.accept()
    msg = c.recv(64).decode().strip()
    open(log, "a").write(msg + "\n")
    c.sendall((answer + "\n").encode()); c.close()
PY
  FAKE=$!
  for _ in $(seq 1 40); do [ -S "$T/omarkable-grid.sock" ] && return 0; sleep 0.05; done
  return 1
}

fake ok || { echo "fake grid did not start"; exit 1; }
for page in apps settings wifi goodbye; do
  t0=$(python3 -c 'import time; print(time.time())')
  XDG_RUNTIME_DIR=$T python3 "$GRID" "$page"; rc=$?
  t1=$(python3 -c 'import time; print(time.time())')
  ms=$(python3 -c "print(int(($t1 - $t0) * 1000))")
  last=$(tail -n 1 "$T/got")
  [ "$rc" = 0 ] && [ "$last" = "$page" ] && ok "$page: sent to the resident grid, exit 0, ${ms} ms" || bad "$page: rc=$rc got '$last'"
done
python3 - "$GRID" <<'PY' && ok "the client path imports no GTK" || bad "the client path imports GTK"
import sys
src = open(sys.argv[1]).read()
head = src.split("import json  # noqa: E402")[0]
sys.exit(1 if "gi.require_version" in head or "from gi" in head else 0)
PY
# Python compiles a script whole at every start (no cached bytecode for __main__): the per-tap client
# is a small file of its own, and the UI (GTK, Settings) is a module it imports only when no resident
# grid takes the call (157 KB compiled per tap cost 0.25 s on an A55 core, more at the Low memory bus).
size=$(wc -c < "$GRID" | tr -d ' ')
[ "$size" -lt 16384 ] && ok "the per-tap client is small: $size bytes (compiled at every call)" || bad "the per-tap client is $size bytes (compiled at every call; keep it under 16 KB)"
XDG_RUNTIME_DIR=$T python3 -X importtime "$GRID" apps 2> "$T/imports"; rc=$?
heavy=$(awk -F'|' 'NF == 3 { gsub(/^ +| +$/, "", $3); print $3 }' "$T/imports" | grep -E '^(omarkable_grid|gi|json|subprocess|threading|re)$' | tr '\n' ' ')
[ "$rc" = 0 ] && [ -z "$heavy" ] && ok "a call the resident grid takes imports no UI module, GTK, json, subprocess or threading" || bad "a taken call imported: rc=$rc '$heavy'"
python3 - "$GRID" "$HERE/../../rootfs/lib/omarkable_grid.py" <<'PY' && ok "the client and the UI module agree on the runtime paths; the module has main(mode, daemon)" || bad "the client and the UI module disagree"
import re, sys
cl, mod = (open(p, encoding="utf-8").read() for p in sys.argv[1:])
for name in ("RUN", "PIDF", "SOCK"):
    a = re.findall(r"^%s = .*$" % name, cl, re.M)
    b = re.findall(r"^%s = .*$" % name, mod, re.M)
    assert a and a == b, (name, a, b)
assert re.search(r"^def main\(mode, daemon\):", mod, re.M), "no main(mode, daemon)"
assert "import omarkable_grid" in cl
PY
kill "$FAKE"; wait "$FAKE" 2>/dev/null; FAKE=""; rm -f "$T/omarkable-grid.sock"

fake no || exit 1
XDG_RUNTIME_DIR=$T python3 "$GRID" goodbye; rc=$?
[ "$rc" = 1 ] && ok "goodbye refused by the grid: exit 1 (caller ends the session itself)" || bad "goodbye with a 'no' answer: rc=$rc"
kill "$FAKE"; wait "$FAKE" 2>/dev/null; FAKE=""; rm -f "$T/omarkable-grid.sock"

XDG_RUNTIME_DIR=$T python3 "$GRID" goodbye; rc=$?
[ "$rc" = 1 ] && ok "goodbye without a resident grid: exit 1" || bad "goodbye without a grid: rc=$rc"
XDG_RUNTIME_DIR=$T python3 "$GRID" bogus >/dev/null 2>&1; rc=$?
[ "$rc" = 2 ] && ok "unknown page: exit 2" || bad "unknown page: rc=$rc"

[ "$fail" = 0 ] && echo "all checks passed" || echo "SOME CHECKS FAILED"
exit "$fail"

#!/bin/sh
# latency-run.sh NAME [BRIDGE_BIN [BRIDGE_ARGS...]]: one off-screen ink latency run (stock side,
# root, after `offscreen.sh up`). Starts the bridge with the stub engine, a fresh Xournal++, draws
# the same handwriting-like strokes with the synthetic pen, and keeps pen.log, stub.log,
# bridge.log and a screenshot in $PT/runs/NAME. Analyse with latency.py.
# SPDX-License-Identifier: MIT
set -eu
H=${OMK_HOME:-/home/root/omarkable}
PT=$H/pen-test
HT=$PT/upper/var/tmp/omk-pen-test
HERE=$(cd "$(dirname "$0")" && pwd)
O="$HERE/offscreen.sh"
NAME=$1; shift
BIN=${1:-/var/tmp/omk-pen-test/omarkable-panel}; [ $# -gt 0 ] && shift
OUT=$PT/runs/$NAME
mkdir -p "$OUT"
: > "$PT/pen.log"; : > "$HT/stub.log"
kill_test_xpp() { # only the Xournal++ inside the test root (a real session may run its own)
  for _p in /proc/[0-9]*; do
    [ "$(readlink "$_p/root" 2>/dev/null || true)" = "$PT/root" ] || continue
    [ "$(cat "$_p/comm" 2>/dev/null || true)" = xournalpp ] && kill -TERM "${_p#/proc/}" 2>/dev/null || true
  done
}
kill_test_xpp
sleep 2
# Xournal++ saves an emergency copy on SIGTERM and asks about it at the next start (a modal dialog
# that would swallow the strokes): drop it in the test root.
sh "$O" root /usr/bin/sh -c 'rm -f /home/omk/.config/xournalpp/emergencysave.xopp; rm -rf /home/omk/.config/xournalpp/errorlogs'
OMK_BRIDGE_BIN=$BIN sh "$O" bridge "$@"
sh "$O" app xournalpp
sleep "${OMK_APP_WAIT:-35}"
sh "$O" pen "hover 1" "tap 0.85 0.15" "sleep 1.5" \
  "line 0.30 0.30 0.60 0.30 120" "sleep 0.25" \
  "wave 0.30 0.42 0.70 0.02 8 480" "sleep 0.25" \
  "line 0.30 0.55 0.70 0.68 200" "sleep 0.20" \
  "wave 0.30 0.78 0.42 0.025 3 140" "sleep 0.15" "wave 0.44 0.78 0.56 0.025 3 140" "sleep 0.15" \
  "wave 0.58 0.78 0.70 0.025 3 140" "sleep 0.15" "line 0.30 0.86 0.70 0.86 160" "hover 0" "mark strokes-done"
# The pen command returns at once (penclone draws in the background): wait for its marker.
i=0
while ! grep -q '^mark .* strokes-done' "$PT/pen.log"; do i=$((i + 1)); [ $i -lt 120 ] || break; sleep 0.5; done
sleep 6
sh "$O" shot "run-$NAME" >/dev/null
sh "$O" bridge-stop
cp "$PT/pen.log" "$OUT/pen.log"; cp "$HT/stub.log" "$OUT/stub.log"; cp "$PT/bridge.log" "$OUT/bridge.log"
cp "$HT/shots/run-$NAME.png" "$OUT/shot.png"
uptime > "$OUT/uptime"
echo "run $NAME done: $(wc -l < "$OUT/pen.log") pen frames, $(wc -l < "$OUT/stub.log") swaps, $(cat "$OUT/uptime")"

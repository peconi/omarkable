#!/bin/sh
# cpu-per-point.sh N HZ: CPU cost per pen point in the test root's Xournal++ and sway (stock side,
# after `offscreen.sh up` with Xournal++ open). Sends one N-point stroke at HZ, waits until
# Xournal++ is idle again, and prints CPU milliseconds per point and how long the backlog took.
# Load-independent, unlike wall-clock latency on a shared tablet. SPDX-License-Identifier: MIT
set -eu
N=${1:-1200}; HZ=${2:-240}
H=${OMK_HOME:-/home/root/omarkable}; PT=$H/pen-test
HERE=$(cd "$(dirname "$0")" && pwd)
pid_of() { for _p in /proc/[0-9]*; do [ "$(readlink "$_p/root" 2>/dev/null)" = "$PT/root" ] && [ "$(cat "$_p/comm" 2>/dev/null)" = "$1" ] && { echo "${_p#/proc/}"; return; }; done; }
cpu() { awk '{print $14 + $15}' "/proc/$1/stat"; }   # utime + stime, clock ticks (1/100 s)
X=$(pid_of xournalpp); S=$(pid_of sway)
[ -n "$X" ] && [ -n "$S" ] || { echo "need the test root's sway and Xournal++ running" >&2; exit 1; }
wait_idle() { # until Xournal++ used at most 30 ms of CPU per second three times in a row
  prev=$(cpu "$X"); idle=0
  while [ $idle -lt 3 ]; do
    sleep 1; cur=$(cpu "$X")
    if [ $((cur - prev)) -le 3 ]; then idle=$((idle + 1)); else idle=0; fi
    prev=$cur
  done
}
wait_idle
x0=$(cpu "$X"); s0=$(cpu "$S")
secs=$(awk -v n="$N" -v h="$HZ" 'BEGIN { printf "%.2f", n / h }')
sh "$HERE/offscreen.sh" pen "hover 0" "wave 0.25 0.60 0.75 0.02 $((N / 60 + 1)) $N" "mark cpu-done-$x0"
# penclone draws in the background: wait for its marker, then for Xournal++ to finish its backlog.
while ! grep -q "^mark .* cpu-done-$x0\$" "$PT/pen.log"; do sleep 0.2; done
t_end=$(date +%s)
# The pen command returns once penclone took the line; wait for Xournal++ to finish its backlog.
wait_idle
x1=$(cpu "$X"); s1=$(cpu "$S"); t1=$(date +%s)
awk -v n="$N" -v hz="$HZ" -v xs="$((x1 - x0))" -v ss="$((s1 - s0))" -v el="$((t1 - t_end - 3))" -v w="$secs" 'BEGIN {
  if (el < 0) el = 0
  printf "%d points at %d Hz (%.1f s of writing): Xournal++ %.1f ms CPU per point, sway %.1f ms per point; " \
         "Xournal++ busy about %d s after the pen stopped\n", n, hz, w, xs * 10 / n, ss * 10 / n, el }'

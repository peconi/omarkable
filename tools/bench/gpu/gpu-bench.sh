#!/usr/bin/env bash
# gpu-bench.sh: the renderer comparison behind docs/hardware.md's GPU rows (pixman against gles2).
# Runs on the tablet, as root, in full mode, against the live session (whatever renderer sway was
# started with; omarkable-gpu status says which). It opens a foot window on workspace 9, then:
#   1. latency: omk-sc-latency (built from omk-sc-latency.c) with wtype typing one key, and with
#      workspace switches that redraw the whole output;
#   2. CPU: 100 keys typed 0.2 s apart without the probe; sway's, the bridge's and the whole
#      system's CPU time from /proc, the bridge's own per-update times from its --verbose log
#      (the session needs OMK_PANEL_ARGS="--verbose" for those);
#   3. GPU state: etnaviv's runtime PM status and the etnaviv BOs mapped by sway.
# Then it closes the window and goes back to the workspace it found. Output: key=value lines.
#   bash gpu-bench.sh [LABEL]       (omk-sc-latency next to this script or on PATH)
# MIT License, part of omarkable (https://github.com/peconi/omarkable).
set -u
LABEL=${1:-$(omarkable-gpu renderer 2>/dev/null || echo run)}
HERE=$(cd "$(dirname "$0")" && pwd)
PROBE=$HERE/omk-sc-latency; [ -x "$PROBE" ] || PROBE=omk-sc-latency
U=omk; RUN=/run/user/1000
SWAY=$(pgrep -u "$U" -x sway | head -n 1)
PANEL=$(pgrep -f 'omarkable-panel --vendor' | head -n 1)
[ -n "$SWAY" ] && [ -n "$PANEL" ] || { echo "gpu-bench: no running session (sway $SWAY, bridge $PANEL)" >&2; exit 3; }
SOCK=$(ls "$RUN"/sway-ipc.*."$SWAY".sock 2>/dev/null | head -n 1)
asuser() { setpriv --reuid="$U" --regid="$U" --init-groups env -i PATH=/usr/local/bin:/usr/bin HOME=/home/$U \
  XDG_RUNTIME_DIR=$RUN WAYLAND_DISPLAY=wayland-1 SWAYSOCK="$SOCK" "$@"; }
ticks() { awk '{ print $14 + $15 }' "/proc/$1/stat"; }      # utime + stime, clock ticks
sysbusy() { awk '/^cpu / { print $2+$3+$4+$6+$7+$8, $5 }' /proc/stat; }
HZ=$(getconf CLK_TCK)
renderer=$(tr '\0' '\n' < "/proc/$SWAY/environ" | sed -n 's/^WLR_RENDERER=//p')
echo "label=$LABEL renderer=$renderer kernel=$(sed -n 's/^kernel=//p' /usr/lib/omarkable/full/kernel.env) sway=$SWAY bridge=$PANEL"

ws0=$(asuser swaymsg -t get_workspaces -r | python3 -c 'import json,sys; print([w["name"] for w in json.load(sys.stdin) if w["focused"]][0])')
asuser swaymsg 'workspace 9' >/dev/null
asuser swaymsg 'exec foot -a omk-bench' >/dev/null
sleep 4
asuser swaymsg '[app_id="omk-bench"] focus' >/dev/null

echo "--- latency: one key (wtype)"
asuser "$PROBE" --count 30 --settle-ms 1200 -- wtype a | grep -E '^output|^summary'
echo "--- latency: whole output (workspace 8 <-> 9)"
asuser "$PROBE" --count 20 --settle-ms 1500 -- swaymsg 'workspace 8' ::: swaymsg 'workspace 9' | grep -E '^summary'
asuser swaymsg 'workspace 9' >/dev/null; sleep 2

echo "--- CPU: 100 keys, 0.2 s apart"
mark=$(wc -l < /var/log/omarkable/panel.log)
s0=$(ticks "$SWAY"); b0=$(ticks "$PANEL"); read -r sb0 si0 < <(sysbusy); t0=$(date +%s.%N)
for _ in $(seq 1 100); do asuser wtype x; sleep 0.2; done
sleep 2
s1=$(ticks "$SWAY"); b1=$(ticks "$PANEL"); read -r sb1 si1 < <(sysbusy); t1=$(date +%s.%N)
awk -v t0="$t0" -v t1="$t1" -v s="$((s1 - s0))" -v b="$((b1 - b0))" -v hz="$HZ" -v sb="$((sb1 - sb0))" -v si="$((si1 - si0))" 'BEGIN {
  printf "elapsed_s=%.1f\n", t1 - t0
  printf "sway_cpu_s=%.2f bridge_cpu_s=%.2f\n", s / hz, b / hz
  printf "sway_ms_per_key=%.1f bridge_ms_per_key=%.1f\n", s * 1000 / hz / 100, b * 1000 / hz / 100
  printf "system_busy_pct=%.1f\n", sb * 100 / (sb + si) }'
tail -n +"$((mark + 1))" /var/log/omarkable/panel.log | sed -n 's/.*handled in \([0-9]*\)us.*/\1/p' | sort -n \
  | awk '{ a[NR] = $1 }
    END {
      if (NR) { p = int(NR * 0.9); if (p < 1) p = 1
        printf "bridge_frames=%d bridge_frame_ms_median=%.1f p90=%.1f max=%.1f\n", NR, a[int((NR + 1) / 2)] / 1000, a[p] / 1000, a[NR] / 1000 }
      else print "bridge_frames=0 (start the session with OMK_PANEL_ARGS=--verbose for per-update times)"
    }'

echo "--- GPU"
f=/sys/devices/platform/38000000.gpu/power
[ -r "$f/runtime_status" ] && echo "gpu_runtime_status=$(cat "$f/runtime_status") active_ms=$(cat "$f/runtime_active_time") suspended_ms=$(cat "$f/runtime_suspended_time")"
n=0; for fd in /proc/"$SWAY"/fd/*; do [ "$(readlink "$fd")" = /dev/dri/renderD128 ] && n=$((n + 1)); done
echo "sway_open_renderD128=$n sway_rss_kb=$(awk '/VmRSS/ { print $2 }' /proc/"$SWAY"/status)"
echo "bridge_rss_kb=$(awk '/VmRSS/ { print $2 }' /proc/"$PANEL"/status)"

asuser swaymsg '[app_id="omk-bench"] kill' >/dev/null
sleep 1
asuser swaymsg "workspace $ws0" >/dev/null
echo "done"

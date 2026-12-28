#!/usr/bin/env bash
# gpu-power.sh: power and CPU of the live session for docs/hardware.md's GPU rows, idle and while
# typing. Runs on the tablet, as root, in full mode, on the charger with a full battery (the USB
# input is then the system's draw; docs/hardware.md section 8). Uses power-sample.sh from
# tools/hw-probe (next to this script or given as POWER_SAMPLE).
#   bash gpu-power.sh [SECONDS]      default 120 s per window
# Window 1: idle (nothing typed). Window 2: one key every 0.25 s into a foot window on workspace 9.
# MIT License, part of omarkable (https://github.com/peconi/omarkable).
set -u
N=${1:-120}
HERE=$(cd "$(dirname "$0")" && pwd)
PS=${POWER_SAMPLE:-$HERE/power-sample.sh}
U=omk; RUN=/run/user/1000
SWAY=$(pgrep -u "$U" -x sway | head -n 1)
[ -n "$SWAY" ] || { echo "gpu-power: no sway" >&2; exit 3; }
SOCK=$(ls "$RUN"/sway-ipc.*."$SWAY".sock 2>/dev/null | head -n 1)
asuser() { setpriv --reuid="$U" --regid="$U" --init-groups env -i PATH=/usr/local/bin:/usr/bin HOME=/home/$U \
  XDG_RUNTIME_DIR=$RUN WAYLAND_DISPLAY=wayland-1 SWAYSOCK="$SOCK" "$@"; }
r=$(tr '\0' '\n' < "/proc/$SWAY/environ" | sed -n 's/^WLR_RENDERER=//p')
echo "renderer=$r kernel=$(sed -n 's/^kernel=//p' /usr/lib/omarkable/full/kernel.env)"
sh "$PS" "$N" "idle-$r" | grep -E '^label|^current_avg|^pack_voltage|usb_input|cpu_busy'
ws0=$(asuser swaymsg -t get_workspaces -r | python3 -c 'import json,sys; print([w["name"] for w in json.load(sys.stdin) if w["focused"]][0])')
asuser swaymsg 'workspace 9; exec foot -a omk-bench' >/dev/null
sleep 4
asuser swaymsg '[app_id="omk-bench"] focus' >/dev/null
( end=$(( $(date +%s) + N + 2 )); while [ "$(date +%s)" -lt "$end" ]; do asuser wtype k; sleep 0.25; done ) &
typer=$!
sh "$PS" "$N" "typing-$r" | grep -E '^label|^current_avg|^pack_voltage|usb_input|cpu_busy'
wait "$typer" 2>/dev/null
asuser swaymsg '[app_id="omk-bench"] kill' >/dev/null
sleep 1
asuser swaymsg "workspace $ws0" >/dev/null
echo "done"

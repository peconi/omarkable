#!/usr/bin/env bash
# latency.sh LABEL: key-to-screencopy latency for keys injected into the real Type Folio node, with
# the bus forced High and with the bus left to scale (12 keys 8 s apart, so it is back at its idle
# set point before each key). USB data role off meanwhile (else USB holds the bus High).
# MIT License, part of omarkable (https://github.com/peconi/omarkable).
set -u
D=$(cd "$(dirname "$0")" && pwd); LABEL=${1:-run}; L=$D/latency-$LABEL.log
BF=/sys/devices/platform/busfreq; R=/sys/class/usb_role/ci_hdrc.0-role-switch/role
exec >>"$L" 2>&1
restore() { echo 1 > $BF/enable; echo device > $R; echo "restored: role=$(cat $R)"; date; }
trap restore EXIT
tim() { echo "time_in_mode: $(tr '\n' ' ' < $BF/time_in_mode)"; [ -r $BF/holders ] && echo "holders: $(tr '\n' ' ' < $BF/holders)"; }
KBD=; for e in /sys/class/input/event*; do [ "$(cat $e/device/name)" = rM_Keyboard ] && KBD=/dev/input/${e##*/}; done
[ -n "$KBD" ] || { echo "no rM_Keyboard"; exit 3; }
B3=; for r in /sys/class/regulator/regulator.*; do [ "$(cat $r/name)" = BUCK3 ] && B3=$r/microvolts; done
cat > $D/key.sh <<EOK
#!/bin/sh
# record the DRAM rail (950000 = High, 800000 = Low) at the moment of the key, then one KEY_A
cat $B3 >> $D/key-rail.txt
printf '\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\001\0\036\0\001\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0' > $KBD
printf '\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\001\0\036\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0' > $KBD
EOK
chmod +x $D/key.sh
U=omk; RUN=/run/user/1000
SWAY=$(pgrep -u "$U" -x sway | head -n 1); SOCK=$(ls "$RUN"/sway-ipc.*."$SWAY".sock 2>/dev/null | head -n 1)
asuser() { setpriv --reuid="$U" --regid="$U" --init-groups env -i PATH=/usr/local/bin:/usr/bin HOME=/home/$U XDG_RUNTIME_DIR=$RUN WAYLAND_DISPLAY=wayland-1 SWAYSOCK="$SOCK" "$@"; }
asroot() { env -i PATH=/usr/local/bin:/usr/bin:/usr/sbin XDG_RUNTIME_DIR=$RUN WAYLAND_DISPLAY=wayland-1 "$@"; }
echo "=== latency $LABEL start $(date) kernel $(uname -r) kbd $KBD input_boost=$(cat /sys/module/busfreq_imx8mq/parameters/input_boost 2>/dev/null)"
ws0=$(asuser swaymsg -t get_workspaces -r | python3 -c 'import json,sys; print([w["name"] for w in json.load(sys.stdin) if w["focused"]][0])')
asuser swaymsg 'workspace 9' >/dev/null; asuser swaymsg 'exec foot -a omk-bench' >/dev/null; sleep 4
asuser swaymsg '[app_id="omk-bench"] focus' >/dev/null
echo none > $R; echo "role -> $(cat $R)"; sleep 8
for phase in high scaling; do
  if [ $phase = high ]; then echo 0 > $BF/enable; else echo 1 > $BF/enable; fi
  sleep 10; : > $D/key-rail.txt
  echo "--- phase $phase"; tim
  asroot $D/omk-sc-latency --count 12 --settle-ms 8000 -- $D/key.sh | grep -E '^summary|^update|^[0-9]'
  echo "rail at each key: $(sort $D/key-rail.txt | uniq -c | tr '\n' ' ')"
  tim
done
asuser swaymsg '[app_id="omk-bench"] kill' >/dev/null; sleep 1; asuser swaymsg "workspace $ws0" >/dev/null
echo "=== latency $LABEL end $(date)"

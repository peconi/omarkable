#!/bin/bash
# prof.sh LABEL [usb-on|usb-off|usb-free]: idle power at the charger input per power profile (30 s
# to settle, power-sample.sh 120 s each), with the bus state before and after each window.
#   usb-on    the USB data link up (with stock ci_hdrc_imx.busfreq_high=Y the USB glue holds the bus High)
#   usb-off   the USB data role switched off: the bus scales as on battery (reach the tablet over Wi-Fi)
#   usb-free  the link up with ci_hdrc_imx.busfreq_high=N (omarkable kernel v6.12.49-omk2 and later)
# MIT License, part of omarkable (https://github.com/peconi/omarkable).
D=$(cd "$(dirname "$0")" && pwd); LABEL=$1; MODE=${2:-usb-on}
L=$D/prof-$LABEL-$MODE.log
BF=/sys/devices/platform/busfreq; R=/sys/class/usb_role/ci_hdrc.0-role-switch/role
exec >>"$L" 2>&1
odisp() { setpriv --reuid=omk --regid=omk --init-groups env -i PATH=/usr/local/bin:/usr/bin HOME=/home/omk XDG_RUNTIME_DIR=/run/user/1000 omarkable-display "$@"; }
P=/sys/module/ci_hdrc_imx/parameters/busfreq_high
restore() {
  odisp profile balanced >/dev/null
  if [ "$MODE" = usb-free ]; then echo Y > $P; echo none > $R; sleep 3; fi
  echo device > $R; echo "restored role=$(cat $R) busfreq_high=$(cat $P 2>/dev/null) profile=balanced"; date
}
trap restore EXIT
tim() { echo "time_in_mode: $(tr '\n' ' ' < $BF/time_in_mode)"; [ -r $BF/holders ] && echo "holders: $(tr '\n' ' ' < $BF/holders)"; }
echo "=== prof $LABEL $MODE start $(date) kernel $(uname -r) busfreq_high=$(cat $P 2>/dev/null) input_boost=$(cat /sys/module/busfreq_imx8mq/parameters/input_boost 2>/dev/null)"
[ "$MODE" = usb-off ] && { echo none > $R; echo "role -> none"; }
[ "$MODE" = usb-free ] && { echo N > $P; echo none > $R; sleep 3; echo device > $R; sleep 10; echo "busfreq_high=$(cat $P), role cycled"; }
for p in balanced saver performance; do
  odisp profile $p; sleep 30
  echo "--- profile $p"; tim
  sh $D/power-sample.sh 120 "$LABEL-$MODE-$p"
  tim
done
echo "=== end $(date)"

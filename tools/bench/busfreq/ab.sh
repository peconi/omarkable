#!/bin/bash
# ab.sh LABEL: the bus alone, within one session: USB data role off, balanced profile, the bus
# forced High (busfreq enable=0) and scaling (enable=1) in turn, 120 s each, twice.
# MIT License, part of omarkable (https://github.com/peconi/omarkable).
D=$(cd "$(dirname "$0")" && pwd); L=$D/ab-$1.log; BF=/sys/devices/platform/busfreq; R=/sys/class/usb_role/ci_hdrc.0-role-switch/role
exec >>"$L" 2>&1
trap 'echo 1 > $BF/enable; echo device > $R; echo "restored role=$(cat $R)"; date' EXIT
tim() { echo "time_in_mode: $(tr '\n' ' ' < $BF/time_in_mode)"; }
echo "=== ab $1 $(date) kernel $(uname -r) marker=$(cat /sys/class/power_supply/nfc-marker-battery/status) $(cat /sys/class/power_supply/nfc-marker-battery/capacity)%"
echo none > $R; sleep 10
for s in high low high low; do
  if [ $s = high ]; then echo 0 > $BF/enable; else echo 1 > $BF/enable; fi
  sleep 20; echo "--- profile $s"; tim
  sh $D/power-sample.sh 120 "ab-$1-$s"
  tim
done
echo "=== ab end $(date) marker=$(cat /sys/class/power_supply/nfc-marker-battery/status)"

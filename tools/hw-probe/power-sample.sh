#!/bin/sh
# shellcheck disable=SC2046  # set -- $(cpu) splits on purpose
# omarkable power-sample: read-only battery drain sampler for the reMarkable Paper Pro.
#
#   sh power-sample.sh [SECONDS] [LABEL]      default 60 s, one reading per second
#
# Reads the MAX17261 fuel gauge (max1726x_battery) once a second and prints the
# average pack current, pack voltage and power, the CPU load and the display
# frame count over the window, then estimates hours to empty from the gauge's
# learned full capacity. Read-only: it only reads /proc and /sys.
#
# Units (driver drivers/power/supply/max1726x_battery.c in reMarkable's kernel):
#   current_now  uA, pack current, negative while discharging
#   voltage_now  uV, whole 2S pack (the driver multiplies the cell voltage by 2)
#   power_now    uW, pack power
#   charge_full  uAh, 1S-equivalent (the driver multiplies the pack value by 2),
#                so pack capacity = charge_full / 2
# Charger (drivers/power/supply/max77963-charger.c): max77963-charger voltage_now and
# current_now are the USB input (CHGIN) in uV and uA. On a cable the battery current
# no longer shows what the system draws, so the script also prints the input power;
# with a full battery (gauge current near 0) the system draw is the input power less
# the charger's conversion loss.
# The gauge's current register updates about every 1.4 s and its average register
# over a configurable window, so use windows of 60 s or more and compare several.
#
# MIT License, part of omarkable (https://github.com/peconi/omarkable).

N=${1:-60}
LABEL=${2:-sample}
B=/sys/class/power_supply/max1726x_battery
r() { [ -r "$1" ] && tr -d '\000' < "$1" 2>/dev/null; }
[ -r "$B/current_now" ] || { echo "power-sample: $B not found" >&2; exit 2; }

cpu() { awk '/^cpu /{print $2+$3+$4+$6+$7+$8, $5}' /proc/stat; }
lcdif() { awk '/lcdif/{s+=$2+$3+$4+$5} END{print s+0}' /proc/interrupts; }
irqs() { awk 'NR>1{for(i=2;i<=5;i++) s+=$i} END{print s+0}' /proc/interrupts; }

set -- $(cpu); b0=$1; i0=$2
l0=$(lcdif); q0=$(irqs)
f0=$(cat /sys/devices/system/cpu/cpufreq/policy0/stats/time_in_state 2>/dev/null | tr '\n' ' ')
st=$(r $B/status)
C=/sys/class/power_supply/max77963-charger
sumci=0; sumcv=0
sumi=0; sumv=0; sump=0; n=0; mini=999999999; maxi=-999999999
t=0
while [ "$t" -lt "$N" ]; do
  i=$(r $B/current_now); v=$(r $B/voltage_now); p=$(r $B/power_now)
  [ -n "$i" ] && { sumi=$((sumi + i)); [ "$i" -lt "$mini" ] && mini=$i; [ "$i" -gt "$maxi" ] && maxi=$i; }
  ci=$(r $C/current_now); cv=$(r $C/voltage_now)
  sumci=$((sumci + ${ci:-0})); sumcv=$((sumcv + ${cv:-0}))
  sumv=$((sumv + ${v:-0})); sump=$((sump + ${p:-0})); n=$((n + 1))
  sleep 1; t=$((t + 1))
done
set -- $(cpu); b1=$1; i1=$2
l1=$(lcdif); q1=$(irqs)
f1=$(cat /sys/devices/system/cpu/cpufreq/policy0/stats/time_in_state 2>/dev/null | tr '\n' ' ')

ia=$((sumi / n)); va=$((sumv / n)); pa=$((sump / n))
busy=$(( (b1 - b0) * 1000 / ((b1 - b0) + (i1 - i0) + 1) ))
full=$(r $B/charge_full); now=$(r $B/charge_now)
echo "label=$LABEL window=${N}s samples=$n status=$st capacity=$(r $B/capacity)%"
echo "current_avg_mA=$(awk "BEGIN{printf \"%.1f\", $ia/1000}") min_mA=$(awk "BEGIN{printf \"%.1f\", $mini/1000}") max_mA=$(awk "BEGIN{printf \"%.1f\", $maxi/1000}")"
echo "pack_voltage_V=$(awk "BEGIN{printf \"%.3f\", $va/1000000}") power_avg_mW=$(awk "BEGIN{printf \"%.0f\", $pa/1000}") (gauge power register) I*V_mW=$(awk "BEGIN{printf \"%.0f\", ($ia/1000)*($va/1000000)}")"
cia=$((sumci / n)); cva=$((sumcv / n))
echo "usb_input_mA=$(awk "BEGIN{printf \"%.1f\", $cia/1000}") usb_input_V=$(awk "BEGIN{printf \"%.2f\", $cva/1000000}") usb_input_mW=$(awk "BEGIN{printf \"%.0f\", ($cia/1000)*($cva/1000000)}") charger_online=$(r $C/online) charger_status=$(r $C/status)"
echo "gauge_current_avg_mA=$(awk "BEGIN{printf \"%.1f\", $(r $B/current_avg)/1000}") gauge_time_to_empty_h=$(awk "BEGIN{printf \"%.1f\", $(r $B/time_to_empty_avg)/3600}")"
echo "cpu_busy_pct=$(awk "BEGIN{printf \"%.1f\", $busy/10}") display_frames=$((l1 - l0)) interrupts_per_s=$(( (q1 - q0) / N ))"
echo "cpufreq_time_in_state_before=[$f0] after=[$f1]"
echo "backlight=$(r /sys/class/backlight/rm_frontlight/brightness) wake_locks=[$(r /sys/power/wake_lock)] xochitl=$(pidof xochitl >/dev/null 2>&1 && echo running || echo stopped) panel_bridge=$(pidof omarkable-panel >/dev/null 2>&1 && echo running || echo stopped)"
if [ "$ia" -lt 0 ] && [ -n "$full" ]; then
  awk "BEGIN{ia=-($ia)/1000; full=$full/2000; now=$now/2000;
    printf \"pack_full_mAh=%.0f pack_now_mAh=%.0f hours_full_to_empty=%.1f hours_from_now=%.1f\n\", full, now, full/ia, now/ia }"
else
  echo "not discharging (status $st, current $ia uA): unplug the cable for a drain figure"
fi

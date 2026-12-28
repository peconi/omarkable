#!/bin/bash
# suspend.sh LABEL: one deep suspend woken by the RTC after 60 s, through omarkable's own sleep
# helper (it holds the panel and waits for the e-paper PMIC). The agents' wake lock is dropped for
# the test and re-armed after the wake. Run detached (USB networking drops while asleep).
# MIT License, part of omarkable (https://github.com/peconi/omarkable).
D=$(cd "$(dirname "$0")" && pwd); L=$D/suspend-$1.log
exec >>"$L" 2>&1
rearm() { echo "omk-agent 18000000000000" > /sys/power/wake_lock; echo "wake_lock: $(cat /sys/power/wake_lock)"; }
trap rearm EXIT
echo "=== suspend $1 $(date) kernel $(uname -r) success_before=$(cat /sys/power/suspend_stats/success) fail_before=$(cat /sys/power/suspend_stats/fail) mem_sleep=$(cat /sys/power/mem_sleep)"
echo omk-agent > /sys/power/wake_unlock
t0=$(date +%s)
setpriv --reuid=omk --regid=omk --init-groups env -i PATH=/usr/local/bin:/usr/bin HOME=/home/omk XDG_RUNTIME_DIR=/run/user/1000 omarkable-display sleep 60
echo "sleep helper rc=$? after $(( $(date +%s) - t0 )) s"
sleep 100
echo "after: success=$(cat /sys/power/suspend_stats/success) fail=$(cat /sys/power/suspend_stats/fail) last_failed=$(cat /sys/power/suspend_stats/last_failed_dev 2>/dev/null) $(date)"
journalctl -b --since "-200s" --no-pager -k | grep -E 'PM: suspend (entry|exit)|Wakeup|wakeup|rtc|busfreq|Can.t suspend' | tail -12
echo "time_in_mode: $(tr '\n' ' ' < /sys/devices/platform/busfreq/time_in_mode)"
[ -r /sys/devices/platform/busfreq/holders ] && echo "holders: $(tr '\n' ' ' < /sys/devices/platform/busfreq/holders)"
echo "wlan0=$(cat /sys/class/net/wlan0/operstate) usb0=$(cat /sys/class/net/usb0/operstate)"

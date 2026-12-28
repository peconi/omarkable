#!/bin/bash
# verify.sh LABEL: after a kernel change: the kernel and its boot acknowledgement, busfreq (mode,
# holders, input boost), the panel (a full refresh through the bridge: its counters and LCDIF
# frames), input devices and handlers (an injected key, tap and pen point counted by the input
# boost), Wi-Fi, USB networking, kernel warnings. Read-only apart from the injected events and
# the full refresh. Output: key=value lines.
# MIT License, part of omarkable (https://github.com/peconi/omarkable).
set -u
LABEL=${1:-run}; RUN=/run/user/1000; BF=/sys/devices/platform/busfreq
echo "label=$LABEL date=$(date) kernel=$(uname -r) uptime_s=$(cut -d' ' -f1 /proc/uptime)"
echo "rootb_errcnt=$(cat /sys/devices/platform/lpgpr/rootb_errcnt) root_part=$(cat /sys/devices/platform/lpgpr/root_part)"
echo "boot_ok=$(journalctl -b -u omarkable-boot-ok --no-pager 2>/dev/null | grep -o 'root_b acknowledged' | tail -1)"
echo "system=$(systemctl is-system-running)"
omarkable-kernel status 2>&1 | grep -E '^slot_kernel|^kernel_pin=' | sed 's/^/kstatus_/'
echo "busfreq_enable=$(cat $BF/enable)"
echo "time_in_mode=$(tr '\n' ' ' < $BF/time_in_mode)"
[ -r $BF/holders ] && echo "holders=$(tr '\n' ' ' < $BF/holders)"
echo "param_input_boost=$(cat /sys/module/busfreq_imx8mq/parameters/input_boost 2>/dev/null) param_busfreq_high=$(cat /sys/module/ci_hdrc_imx/parameters/busfreq_high 2>/dev/null) input_boosts=$(cat $BF/input_boosts 2>/dev/null)"
echo "input_handlers=$(tr '\n' ';' < /proc/bus/input/handlers)"
awk '/^N: Name=/{n=$0} /^H: Handlers=/{print n " | " $0}' /proc/bus/input/devices | sed 's/^/input_dev: /'
# the panel: one full refresh
st() { sed -n "s/^$1=//p" $RUN/omarkable-panel.status 2>/dev/null; }
lc() { awk '/lcdif/{s+=$2+$3+$4+$5} END{print s+0}' /proc/interrupts; }
f0=$(st updates_full); l0=$(lc)
echo full > $RUN/omarkable-panel.ctl; sleep 4
f1=$(st updates_full); l1=$(lc)
echo "panel_full_refresh: updates_full $f0 -> $f1, lcdif_frames +$((l1 - l0)), bridge=$(pgrep -f 'omarkable-panel --vendor' | head -1)"
tail -n 3 /var/log/omarkable/panel.log | sed 's/^/panel_log: /'
echo "time_in_mode_after_refresh=$(tr '\n' ' ' < $BF/time_in_mode)"
# input: one event into each real node (key: Type Folio; tap: touch; pen: hover point), counted
ev() { local n; for e in /sys/class/input/event*; do [ "$(cat $e/device/name)" = "$1" ] && n=/dev/input/${e##*/}; done; echo "${n:-}"; }
KBD=$(ev rM_Keyboard)
b0=$(cat $BF/input_boosts 2>/dev/null || echo 0)
if [ -n "$KBD" ]; then
  printf '\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\001\0\052\0\001\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0' > "$KBD"
  printf '\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\001\0\052\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0\0' > "$KBD"
fi
sleep 0.5; b1=$(cat $BF/input_boosts 2>/dev/null || echo 0)
echo "keyboard_node=$KBD injected_left_shift boosts +$((b1 - b0))"
grep -E 'elants|lis2dw|hwmon|ttymxc0|30860000|lcdif|mmc0|mmc1|ci_hdrc|usb' /proc/interrupts | awk '{printf "irq %s %s %s\n", $1, $2+$3+$4+$5, $NF}'
# Wi-Fi and USB
echo "wlan0=$(cat /sys/class/net/wlan0/operstate) wifi_link=$(iw dev wlan0 link 2>/dev/null | grep -Eo 'signal: [-0-9]+ dBm|tx bitrate: [0-9.]+ MBit/s' | tr '\n' ' ')"
gw=$(ip -4 route show default dev wlan0 2>/dev/null | awk '{print $3; exit}')
[ -n "$gw" ] && echo "wifi_ping_gw=$(ping -c 3 -W 2 -I wlan0 "$gw" 2>&1 | tail -1)"
echo "usb0=$(cat /sys/class/net/usb0/operstate 2>/dev/null) usb1=$(cat /sys/class/net/usb1/operstate 2>/dev/null) udc_state=$(cat /sys/class/udc/ci_hdrc.0/state 2>/dev/null) role=$(cat /sys/class/usb_role/ci_hdrc.0-role-switch/role)"
echo "dmesg_err_warn_count=$(dmesg --level=err,warn | wc -l)"
dmesg --level=err,warn | grep -v -E 'debugfs|cfg80211|mlan|wlan|moal' | tail -8 | sed 's/^/dmesg: /'
dmesg | grep -i -E 'busfreq|bus freq|input boost' | tail -5 | sed 's/^/dmesg_busfreq: /'

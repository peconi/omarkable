#!/bin/sh
# omarkable bridge test harness, runs ON the tablet (stock OS shell).
# Takes the panel from xochitl, runs omarkable-panel for at most SECS seconds, and ALWAYS
# starts xochitl again afterwards: on normal exit, crash, timeout, or SIGTERM/INT/HUP of this
# script. If this script itself is SIGKILLed, a detached fail-safe starts xochitl after
# SECS+60 seconds. Holds a kernel wake lock meanwhile (with xochitl down the tablet would
# autosleep, and its resume path starts a second display engine on top of ours).
#
# xochitl.service has StartLimitBurst=4 in StartLimitIntervalSec=600 and OnFailure=emergency:
# a fifth start within ten minutes fails and rm-emergency.sh REBOOTS the tablet (seen on Codex
# 6.0.112). So every start is preceded by `systemctl reset-failed xochitl` (which zeroes the
# start rate counter), and this script also refuses to run when it already started xochitl
# three times in the last ten minutes (/tmp/omk-xochitl-starts, cleared by a reboot just like
# systemd's counter).
#
# Start it detached so an SSH drop cannot interrupt the restore:
#   setsid sh panel-test.sh SECS -- [omarkable-panel args] </dev/null >LOG 2>&1 &
# Environment: OMK_PANEL_BIN (default ../dist/aarch64/omarkable-panel next to this script),
#   OMK_PANEL_WRAP (optional command prefix, e.g. the chroot runner).
set -u
SECS=${1:?usage: panel-test.sh SECS -- [omarkable-panel args]}
shift
[ "${1:-}" = "--" ] && shift
HERE=$(cd "$(dirname "$0")" && pwd)
BIN=${OMK_PANEL_BIN:-$HERE/../dist/aarch64/omarkable-panel}
RUN=/tmp/omk-panel-test.$$
STARTS=/tmp/omk-xochitl-starts

now=$(date +%s)
recent=0
[ -f "$STARTS" ] && recent=$(awk -v n="$now" '$1 > n - 600' "$STARTS" | wc -l)
if [ "$recent" -ge 3 ]; then
    echo "panel-test: xochitl was started $recent times in the last 10 minutes; refusing (a fifth start reboots the tablet). Try again later."
    exit 3
fi
if ! systemctl is-active -q xochitl; then
    echo "panel-test: xochitl is not active before the test; refusing"
    exit 3
fi

start_xochitl() {
    systemctl reset-failed xochitl 2>/dev/null
    systemctl start xochitl
    date +%s >> "$STARTS"
}

# shellcheck disable=SC2046 # pidof may print several pids on purpose
restore() {
    trap - EXIT INT TERM HUP
    if pidof omarkable-panel >/dev/null 2>&1; then
        kill -TERM $(pidof omarkable-panel) 2>/dev/null
        sleep 3
        pidof omarkable-panel >/dev/null 2>&1 && kill -KILL $(pidof omarkable-panel) 2>/dev/null
        sleep 1
    fi
    start_xochitl
    echo omarkable-test > /sys/power/wake_unlock 2>/dev/null
    rm -f "$RUN"
    echo "panel-test: xochitl $(systemctl is-active xochitl)"
}
trap restore EXIT
trap 'exit 130' INT TERM HUP

: > "$RUN"
# shellcheck disable=SC2046
( sleep $((SECS + 60))
  if [ -e "$RUN" ]; then
      pidof omarkable-panel >/dev/null 2>&1 && kill -KILL $(pidof omarkable-panel)
      sleep 1
      systemctl reset-failed xochitl 2>/dev/null
      systemctl start xochitl
      date +%s >> "$STARTS"
      echo omarkable-test > /sys/power/wake_unlock 2>/dev/null
      rm -f "$RUN"
  fi ) </dev/null >/dev/null 2>&1 &

echo omarkable-test > /sys/power/wake_lock 2>/dev/null
echo "panel-test: stopping xochitl"
systemctl stop xochitl
i=0
while pidof xochitl >/dev/null 2>&1 && [ $i -lt 20 ]; do sleep 0.5; i=$((i + 1)); done
if pidof xochitl >/dev/null 2>&1; then
    echo "panel-test: xochitl did not stop"
    exit 1
fi
# xochitl's engine lock (a QLockFile) can linger; the engine would refuse to start.
rm -f /tmp/epframebuffer.lock
sleep 1
echo "panel-test: running ${OMK_PANEL_WRAP:-} $BIN $* (max ${SECS}s)"
start=$(date +%s)
timeout -s TERM "$SECS" ${OMK_PANEL_WRAP:-} "$BIN" "$@"
rc=$?
echo "panel-test: omarkable-panel exit $rc after $(( $(date +%s) - start ))s"
exit $rc

#!/bin/sh
# omarkable bridge mirror test, runs ON the tablet (stock OS shell).
# Starts a headless sway (pixman renderer, one 2160x1620 output, no input devices) in the
# omarkable chroot, then mirrors it onto the panel with omarkable-panel for SECS seconds while
# a terminal types bursts of 30 words (one every 150 ms, then a 3 s pause) and the bar clock
# updates every minute (damage like a real session). Halfway through it writes "full" into the bridge's control fifo as the
# session user inside the chroot (the key-binding path). xochitl is stopped and ALWAYS
# restarted by panel-test.sh; sway is stopped at the end; chroot mounts are left as found.
#   setsid sh mirror-test.sh SECS [omarkable-panel args] </dev/null >LOG 2>&1 &
set -u
SECS=${1:-60}
[ $# -gt 0 ] && shift
HERE=$(cd "$(dirname "$0")" && pwd)
OMK=/home/root/omarkable
R=$OMK/root
RUNDIR=$R/run/user/1000
SWAYLOG=$HERE/../mirror-sway.log

[ -x "$R/usr/bin/sway" ] || { echo "mirror-test: no sway in $R"; exit 1; }
for p in /proc/[0-9]*; do
    if [ "$(readlink "$p/root" 2>/dev/null)" = "$R" ] && [ "$(cat "$p/comm" 2>/dev/null)" = sway ]; then
        echo "mirror-test: a sway already runs in the chroot (pid ${p#/proc/}); not starting another"
        exit 1
    fi
done
was_mounted=0
[ -n "$("$OMK/bin/omk-chroot" status 2>/dev/null)" ] && was_mounted=1
"$OMK/bin/omk-chroot" mount || { echo "mirror-test: chroot mount failed"; exit 1; }

cat > "$RUNDIR/omk-bridge-test.sway" <<'EOF'
output HEADLESS-1 mode 2160x1620 scale 2
default_border pixel 2
client.focused #000000 #000000 #ffffff #000000 #000000
bar {
    position top
    status_command while date +'omarkable mirror test %H:%M'; do sleep 20; done
    colors {
        background #ffffff
        statusline #000000
        focused_workspace #000000 #000000 #ffffff
    }
}
exec foot -o colors-dark.background=ffffff -o colors-dark.foreground=000000 sh -c 'echo "omarkable panel bridge: headless sway mirrored onto the Paper Pro"; echo; for b in 1 2 3 4 5 6 7 8; do for i in $(seq 1 30); do printf "word%s " "$b.$i"; sleep 0.15; done; sleep 3; done; sleep 9999'
EOF
chown 1000:1000 "$RUNDIR/omk-bridge-test.sway"
rm -f "$RUNDIR"/wayland-* "$RUNDIR"/sway-ipc.* 2>/dev/null

# Numeric ids: the test must not depend on the session user existing yet.
chroot "$R" /usr/bin/setpriv --reuid=1000 --regid=1000 --clear-groups -- \
    /usr/bin/env -i HOME=/run/user/1000 SHELL=/bin/sh LANG=C.UTF-8 \
    PATH=/usr/local/bin:/usr/bin XDG_RUNTIME_DIR=/run/user/1000 XDG_SESSION_TYPE=wayland \
    WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_HEADLESS_OUTPUTS=1 WLR_LIBINPUT_NO_DEVICES=1 \
    /usr/bin/sway -c /run/user/1000/omk-bridge-test.sway > "$SWAYLOG" 2>&1 &
SWAY_PID=$!
cleanup() {
    kill -TERM "$SWAY_PID" 2>/dev/null
    sleep 2
    kill -KILL "$SWAY_PID" 2>/dev/null
    rm -f "$RUNDIR/omk-bridge-test.sway"
    echo "mirror-test: sway stopped"
    # Leave the chroot as found; omk-chroot refuses to unmount while anything uses it.
    [ "$was_mounted" = 0 ] && "$OMK/bin/omk-chroot" umount >/dev/null 2>&1
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP

SOCK=""
i=0
while [ $i -lt 60 ] && [ -z "$SOCK" ]; do
    for s in "$RUNDIR"/wayland-[0-9]; do [ -S "$s" ] && SOCK=$s; done
    kill -0 "$SWAY_PID" 2>/dev/null || break
    sleep 0.5
    i=$((i + 1))
done
if [ -z "$SOCK" ]; then
    echo "mirror-test: sway did not come up; its log:"
    tail -n 30 "$SWAYLOG"
    exit 1
fi
echo "mirror-test: sway pid $SWAY_PID socket $SOCK"
sleep 2

# Halfway: a full refresh through the control fifo, written by the session user inside the
# chroot, exactly as a sway key binding would.
( sleep $((SECS / 2 + 5))
  chroot "$R" /usr/bin/setpriv --reuid=1000 --regid=1000 --clear-groups -- \
      /bin/sh -c 'echo full > /run/user/1000/omarkable-panel.ctl' \
      && echo "mirror-test: wrote full to the control fifo as uid 1000" ) &
f0=$(grep lcdif /proc/interrupts | awk '{print $2+$3+$4+$5}')
XDG_RUNTIME_DIR=$RUNDIR WAYLAND_DISPLAY=$SOCK sh "$HERE/panel-test.sh" "$SECS" -- --verbose "$@"
rc=$?
f1=$(grep lcdif /proc/interrupts | awk '{print $2+$3+$4+$5}')
echo "mirror-test: panel-test exit $rc, lcdif frames during the run: $((f1 - f0))"
echo "mirror-test: sway alive at the end: $(kill -0 "$SWAY_PID" 2>/dev/null && echo yes || echo no)"
exit $rc

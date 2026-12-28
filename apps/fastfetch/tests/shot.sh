#!/bin/sh
# apps/fastfetch/tests/shot.sh: screenshot of a command in foot, off-screen, next to whatever runs.
# Runs on the tablet's stock side as root. Starts its own headless sway (pixman) inside the chroot
# as the session user, with its own XDG_RUNTIME_DIR (so its Wayland and IPC sockets can never be the
# live session's), the session's look, wallpaper and top bar, runs CMD in that session (default:
# omarkable-about, which opens its floating foot window), waits, takes a grim screenshot and stops
# everything it started.
# It never touches xochitl, the panel bridge or a running session.
#
#   sh shot.sh OUT.png [SECONDS] [-- CMD...]     default CMD: omarkable-about
#   OMK_SHOT_BAR=0   no top bar      OMK_SHOT_SCALE=2   output scale     OMK_SHOT_MODE=2160x1620
# OUT.png is a stock-side path. Exit 0 when the screenshot was written.
set -eu

OUT=${1:?usage: shot.sh OUT.png [SECONDS] [-- CMD...]}
shift
SECS=8
if [ $# -gt 0 ] && [ "$1" != -- ]; then SECS=$1; shift; fi
[ $# -gt 0 ] && [ "$1" = -- ] && shift
[ $# -gt 0 ] || set -- omarkable-about

H=${OMK_HOME:-/home/root/omarkable}
R=$H/root
U=omk
[ "$(id -u)" = 0 ] || { echo "shot.sh: run as root" >&2; exit 1; }
[ -x "$R/usr/bin/sway" ] || { echo "shot.sh: no chroot at $R" >&2; exit 1; }
CH=$H/bin/omk-chroot
[ -x "$CH" ] || CH=$H/payload/device/omk-chroot.sh
"$CH" mount

T=/tmp/omk-fastfetch-shot.$$
RT=$R$T
SWAY_PID=
CMD_PID=
cleanup() {
  [ -n "$CMD_PID" ] && kill "$CMD_PID" 2>/dev/null
  [ -n "$SWAY_PID" ] && kill "$SWAY_PID" 2>/dev/null && sleep 1
  [ -n "$SWAY_PID" ] && kill -9 "$SWAY_PID" 2>/dev/null
  # Only this run's own directory (holds its sockets, config and screenshot).
  case $RT in "$R"/tmp/omk-fastfetch-shot.*) rm -rf "$RT" ;; esac
}
trap cleanup EXIT INT TERM
mkdir -p "$RT"
chown 1000:1000 "$RT"
chmod 0700 "$RT"

MODE=${OMK_SHOT_MODE:-2160x1620}
SCALE=${OMK_SHOT_SCALE:-2}
S=/usr/local/share/omarkable
WALL=$(chroot "$R" /usr/bin/env -i PATH=/usr/local/bin:/usr/bin omarkable-brand file wallpaper 2>/dev/null || true)
{
  # The session's look (font, borders, colors): the part of its sway config before the input section.
  sed -n '/^### Look/,/^### Input/p' "$R$S/config/sway/config" | sed '$d'
  echo "output HEADLESS-1 mode $MODE scale $SCALE"
  if [ -n "$WALL" ]; then echo "output * bg $WALL fill #ffffff"; else echo "output * bg #ffffff solid_color"; fi
  echo 'for_window [app_id="omarkable-float"] floating enable'
  echo 'for_window [app_id="omarkable-fastfetch"] floating enable'
  echo 'seat * hide_cursor 100'
  [ "${OMK_SHOT_BAR:-1}" = 1 ] && echo "exec omarkable-bar"
} > "$RT/sway.conf"
# The command, quoted for the shell inside the foot window.
q=
for a in "$@"; do q="$q '$(printf '%s' "$a" | sed "s/'/'\\\\''/g")'"; done
printf '#!/bin/sh\nexec%s\n' "$q" > "$RT/cmd.sh"
chmod 0755 "$RT/cmd.sh"
chown -R 1000:1000 "$RT"

lang=$(sed -n 's/^LANG=//p' "$R/etc/locale.conf" 2>/dev/null | tr -d '"' | head -n 1)
ENV="HOME=/home/$U USER=$U LOGNAME=$U SHELL=/usr/bin/bash LANG=${lang:-C.UTF-8} PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin XDG_RUNTIME_DIR=$T XDG_SESSION_TYPE=wayland XDG_CURRENT_DESKTOP=sway TERMINAL=foot NO_AT_BRIDGE=1 GTK_A11Y=none"
# chroot, unshare, sh, setpriv and env all exec, so $! is sway itself. Host name as in the session.
# shellcheck disable=SC2086,SC2016
chroot "$R" /usr/bin/unshare --uts /usr/bin/sh -c 'echo omarkable > /proc/sys/kernel/hostname; exec "$@"' sh \
  /usr/bin/setpriv --reuid=$U --regid=$U --init-groups -- /usr/bin/env -i -C /home/$U $ENV \
  WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_HEADLESS_OUTPUTS=1 WLR_LIBINPUT_NO_DEVICES=1 \
  /usr/bin/sway -c "$T/sway.conf" > "$RT/sway.log" 2>&1 &
SWAY_PID=$!
i=0
WL=
while [ $i -lt 60 ]; do
  for s in "$RT"/wayland-[0-9]; do [ -S "$s" ] && WL=$(basename "$s"); done
  [ -n "$WL" ] && break
  kill -0 "$SWAY_PID" 2>/dev/null || { cat "$RT/sway.log" >&2; exit 1; }
  sleep 0.5; i=$((i + 1))
done
[ -n "$WL" ] || { echo "shot.sh: sway did not start" >&2; tail -n 20 "$RT/sway.log" >&2; exit 1; }
IPC=$(ls "$RT"/sway-ipc.*.sock 2>/dev/null | head -n 1)
as_user() {
  # shellcheck disable=SC2086
  chroot "$R" /usr/bin/unshare --uts /usr/bin/sh -c 'echo omarkable > /proc/sys/kernel/hostname; exec "$@"' sh \
    /usr/bin/setpriv --reuid=$U --regid=$U --init-groups -- /usr/bin/env -i -C /home/$U $ENV \
    WAYLAND_DISPLAY="$WL" SWAYSOCK="${IPC#"$R"}" "$@"
}
sleep 2
as_user sh -c "exec $T/cmd.sh" > "$RT/cmd.log" 2>&1 &
CMD_PID=$!
sleep "$SECS"
as_user grim "$T/shot.png"
cp "$RT/shot.png" "$OUT"
echo "shot.sh: $OUT ($(wc -c < "$OUT") bytes; sway $WL, scale $SCALE)"
[ -s "$RT/cmd.log" ] && { echo "--- command output:"; tail -n 20 "$RT/cmd.log"; }
exit 0

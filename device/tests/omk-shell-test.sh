#!/bin/sh
# omk-shell-test.sh: an off-screen copy of the omarkable session (sway headless + pixman, the real sway
# config, Omarchy Shell or waybar, the resident grid) beside whatever else runs on the tablet, for
# screenshots and memory numbers without the panel. Runs on the stock side as root.
#
#   omk-shell-test.sh start [--lock]   start it (without --lock the first-run/lock exec is left out)
#   omk-shell-test.sh exec CMD...      run CMD as the session user inside it (Wayland + sway IPC set)
#   omk-shell-test.sh shot FILE        grim screenshot to FILE (stock-side path)
#   omk-shell-test.sh rss              resident memory of its processes and the total
#   omk-shell-test.sh stop             end every process of the test session
#
# Isolation: its own XDG_RUNTIME_DIR inside the root (/run/user/1000/omk-shelltest), so its Wayland
# socket, sway IPC socket, D-Bus session bus (dbus-run-session), bar supervisor lock, Quickshell
# instance and grid socket are all its own; wayland-1.lock is held there so its socket is wayland-2.
# LIBSEAT_BACKEND=noop and no input devices: it never reads the tablet's keyboard, pen or touch.
# Its processes are found by root directory plus that XDG_RUNTIME_DIR in their environment, never by
# name, so the live session and other parts' tests are never touched.
set -eu
H=/home/root/omarkable
R=$H/root
T=/run/user/1000/omk-shelltest
ENVF=/tmp/omk-shelltest.env
LANG_=$(sed -n 's/^LANG=//p' "$R/etc/locale.conf" 2>/dev/null | tr -d '"')
LANG_=${LANG_:-C.UTF-8}

test_pids() {
  for p in /proc/[0-9]*; do
    [ "$(readlink "$p/root" 2>/dev/null || true)" = "$R" ] || continue
    tr '\0' '\n' < "$p/environ" 2>/dev/null | grep -qx "XDG_RUNTIME_DIR=$T" && echo "${p#/proc/}"
  done
  return 0
}

as_user() {
  sock=$(sed -n 's/^WL=//p' "$ENVF")
  ipc=$(ls "$R$T"/sway-ipc.*.sock 2>/dev/null | head -n 1)
  chroot "$R" /usr/bin/setpriv --reuid=omk --regid=omk --init-groups -- /usr/bin/env -i HOME=/home/omk USER=omk \
    LANG="$LANG_" PATH=/usr/local/bin:/usr/bin XDG_RUNTIME_DIR="$T" WAYLAND_DISPLAY="$sock" SWAYSOCK="${ipc#"$R"}" \
    OMARCHY_PATH=/usr/share/omarchy "$@"
}

case "${1:-}" in
  start)
    [ -z "$(test_pids)" ] || { echo "omk-shell-test: already running" >&2; exit 1; }
    "$H/bin/omk-chroot" mount
    mkdir -p "$R$T"; chown 1000:1000 "$R$T"; chmod 0700 "$R$T"
    rm -f "$R$T"/wayland-* "$R$T"/sway-ipc.*
    conf=$R/tmp/omk-shelltest-sway.conf
    if [ "${2:-}" = --lock ]; then
      cp "$R/usr/local/share/omarkable/config/sway/config" "$conf"
    else
      grep -v '^exec omarkable-firstrun' "$R/usr/local/share/omarkable/config/sway/config" > "$conf"
    fi
    chmod 0644 "$conf"
    # shellcheck disable=SC2016
    chroot "$R" /usr/bin/setpriv --reuid=omk --regid=omk --init-groups -- /usr/bin/env -i -C /home/omk \
      HOME=/home/omk USER=omk LOGNAME=omk SHELL=/usr/bin/bash LANG="$LANG_" NO_AT_BRIDGE=1 GTK_A11Y=none \
      PATH=/usr/local/sbin:/usr/local/bin:/usr/bin XDG_RUNTIME_DIR="$T" XDG_SESSION_TYPE=wayland \
      XDG_CURRENT_DESKTOP=sway TERMINAL=foot OMARCHY_PATH=/usr/share/omarchy \
      WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_HEADLESS_OUTPUTS=1 WLR_LIBINPUT_NO_DEVICES=1 LIBSEAT_BACKEND=noop \
      /usr/bin/flock "$T/wayland-1.lock" /usr/bin/dbus-run-session -- /usr/bin/sway -c /tmp/omk-shelltest-sway.conf \
      > "$H/state/logs/shelltest-sway.log" 2>&1 &
    i=0
    while [ ! -S "$R$T/wayland-2" ] && [ "$i" -lt 40 ]; do sleep 0.25; i=$((i + 1)); done
    [ -S "$R$T/wayland-2" ] || { echo "omk-shell-test: sway did not start" >&2; tail -n 20 "$H/state/logs/shelltest-sway.log" >&2; exit 1; }
    echo "WL=wayland-2" > "$ENVF"
    echo "omk-shell-test: sway up on $T/wayland-2"
    ;;
  exec) shift; as_user "$@" ;;
  shot)
    as_user grim /tmp/omk-shelltest-shot.png
    mv -f "$R/tmp/omk-shelltest-shot.png" "$2"
    echo "$2"
    ;;
  rss)
    tot=0
    for p in $(test_pids); do
      kb=$(awk '/^VmRSS:/ { print $2 }' "/proc/$p/status" 2>/dev/null || echo 0)
      [ -n "$kb" ] || kb=0
      tot=$((tot + kb))
      printf '%8s kB  %s\n' "$kb" "$(tr '\0' ' ' < "/proc/$p/cmdline" | cut -c1-90)"
    done
    echo "total RSS: $((tot / 1024)) MiB"
    ;;
  stop)
    for p in $(test_pids); do kill -TERM "$p" 2>/dev/null || true; done
    sleep 2
    for p in $(test_pids); do kill -KILL "$p" 2>/dev/null || true; done
    rm -f "$ENVF"
    echo "omk-shell-test: stopped"
    ;;
  *) sed -n '2,16p' "$0" >&2; exit 2 ;;
esac

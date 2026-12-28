#!/bin/sh
# offscreen.sh: off-screen pen tests on the tablet, isolated from the real session.
# Runs on the STOCK reMarkable OS as root (busybox sh). Never stops xochitl, never starts a panel
# session, never touches the panel or the main root's /run.
# SPDX-License-Identifier: MIT
#
#   offscreen.sh up                 synthetic pen + private sway in a private overlay root
#   offscreen.sh app CMD...         start CMD as the session user in that sway (background)
#   offscreen.sh do CMD...          run CMD as the session user in that sway (foreground)
#   offscreen.sh root CMD...        run CMD as root inside the test root
#   offscreen.sh pen 'line ...'     send penclone.py commands (one per argument)
#   offscreen.sh shot NAME          grim screenshot, printed path is on the stock side
#   offscreen.sh bridge [ARGS...]   omarkable-panel against the private sway with the stub engine
#   offscreen.sh bridge-stop        stop it (OMK_BRIDGE_BIN picks another bridge binary)
#   offscreen.sh down               stop everything (the overlay goes away with its namespace)
#
# How it is isolated:
# - The test root is an overlay of the main chroot (read-only below, changes in $PT/upper) mounted
#   only inside a private mount namespace (ns-root.sh): own /run, own seatd socket, own udev
#   database listing only the test pen, so libinput never opens a real input device; its sway also
#   runs without the host's network namespace (no udev hotplug) and with keyboards, pointers and
#   touch disabled, so other tests' synthetic devices cannot reach it.
# - The test pen is a uinput device (penclone.py). A runtime udev rule on the stock side
#   (/run/udev/rules.d, tmpfs, removed by `down`) marks it LIBINPUT_IGNORE_DEVICE, so a real
#   session's sway never uses it; only the private root's own database omits that mark.
# - Stop it with `down` whenever no test is running.
set -eu
H=${OMK_HOME:-/home/root/omarkable}
R=$H/root
PT=$H/pen-test
P=$PT/root
T=/var/tmp/omk-pen-test                 # inside the test root
HT=$PT/upper$T                          # its files, seen from the stock side
HERE=$(cd "$(dirname "$0")" && pwd)
RULE=/run/udev/rules.d/99-omarkable-pen-test.rules
U=omk
LD="$R/usr/lib/ld-linux-aarch64.so.1 --library-path $R/usr/lib"   # the chroot's util-linux and python, run from the stock side

die() { echo "offscreen: $*" >&2; exit 1; }
[ "$(id -u)" = 0 ] || die "run as root on the stock OS"
running() { [ -f "$PT/sway.pid" ] && kill -0 "$(cat "$PT/sway.pid")" 2>/dev/null; }
in_ns() { # CMD...: in the test root's mount namespace (stock paths), as root
  running || die "test root is not up (offscreen.sh up)"
  $LD "$R/usr/bin/nsenter" -t "$(cat "$PT/sway.pid")" -m -- "$@"
}
in_root() { in_ns /usr/sbin/chroot "$P" "$@"; }
as_user() {
  _ipc=$(in_ns /bin/sh -c "ls $P/run/user/1000/sway-ipc.*.sock 2>/dev/null | head -n 1")
  in_root /usr/bin/setpriv --reuid=$U --regid=$U --init-groups -- \
    /usr/bin/env -i -C /home/$U HOME=/home/$U USER=$U LANG=C.UTF-8 PATH=/usr/local/bin:/usr/bin \
    XDG_RUNTIME_DIR=/run/user/1000 WAYLAND_DISPLAY=wayland-1 SWAYSOCK="${_ipc#"$P"}" \
    XDG_SESSION_TYPE=wayland XDG_CURRENT_DESKTOP=sway NO_AT_BRIDGE=1 GTK_A11Y=none OMK_PEN_TEST=1 \
    ${OMK_TEST_ENV:-} "$@"
}

up() {
  [ -x "$R/usr/bin/sway" ] || die "no chroot at $R"
  running && die "already up"
  grep -q " $P " /proc/mounts && die "$P is mounted in the stock namespace; refusing"
  mkdir -p "$HT/shots" "$PT/work" "$P" "$PT/udev-data"
  chown 1000:1000 "$HT/shots"
  cp "$HERE/penclone.py" "$HERE/mkpdf.py" "$HT/"
  rm -rf "$HT/stub-engine" && cp -R "$HERE/stub-engine" "$HT/stub-engine"
  # The bridge under test: the payload's build unless one is already in the test dir.
  [ -x "$HT/omarkable-panel" ] || cp "$H/payload/bridge/dist/aarch64/omarkable-panel" "$HT/omarkable-panel" 2>/dev/null || true
  # The session's sway config without its autostart snippets, session.conf and every exec but the
  # bar (no on-screen keyboard, no first-run wizard, no session init in a test).
  sed -e '/^include \/etc\/omarkable\/autostart.d/d' -e '/^[[:space:]]*exec/{/omarkable-bar/!d;}' \
      -e "s#^include /etc/omarkable/session.conf#include $T/session.conf#" \
      "$R/usr/local/share/omarkable/config/sway/config" > "$HT/sway.conf"
  cat > "$HT/session.conf" <<EOF
output HEADLESS-1 mode 2160x1620 scale ${OMK_SCALE:-2}
input type:keyboard events disabled
input type:pointer events disabled
input type:touch events disabled
input type:touchpad events disabled
input type:tablet_tool {
    map_to_output HEADLESS-1
    calibration_matrix ${OMK_PEN_MATRIX:-0 1 0 -1 0 1}
}
EOF
  if [ -n "${OMK_TEST_SWAY_EXTRA:-}" ]; then printf '%s\n' "$OMK_TEST_SWAY_EXTRA" >> "$HT/session.conf"; fi
  # 1. Synthetic pen, hidden from every real session by a runtime udev rule.
  mkdir -p /run/udev/rules.d
  echo 'SUBSYSTEM=="input", ATTRS{name}=="omarkable-test *", ENV{LIBINPUT_IGNORE_DEVICE}="1"' > "$RULE"
  udevadm control --reload
  rm -f "$PT/pen.fifo" "$PT/pen.out" "$PT"/udev-data/*
  PYTHONHOME=$R/usr $LD "$R/usr/bin/python3" "$HERE/penclone.py" serve --fifo "$PT/pen.fifo" \
    --log "$PT/pen.log" > "$PT/pen.out" 2>&1 &
  echo $! > "$PT/penclone.pid"
  i=0
  while ! grep -q '^device /dev/input/event' "$PT/pen.out" 2>/dev/null; do
    i=$((i + 1)); [ $i -lt 50 ] || die "penclone did not start: $(cat "$PT/pen.out")"; sleep 0.1
  done
  NODE=$(sed -n 's/^device //p' "$PT/pen.out")
  udevadm settle -t 5 || true
  MIN=$(( ${NODE#/dev/input/event} + 64 ))
  grep -q '^E:LIBINPUT_IGNORE_DEVICE=1' "/run/udev/data/c13:$MIN" || die "udev rule did not apply to $NODE"
  # 2. The test root's udev database: the test pen only, without the ignore mark.
  grep -v '^E:LIBINPUT_IGNORE_DEVICE=' "/run/udev/data/c13:$MIN" > "$PT/udev-data/c13:$MIN"
  echo "$NODE" > "$PT/pen.node"
  # 3. Private namespace with the overlay root, its seatd and sway.
  # -n: no network namespace of the host, so no udev hotplug broadcasts either: another test's
  # synthetic keyboard appearing later can never type into this sway.
  $LD "$R/usr/bin/unshare" -m -n --propagation private /bin/sh "$HERE/ns-root.sh" > "$PT/sway.log" 2>&1 &
  echo $! > "$PT/sway.pid"
  sleep 1
  i=0
  while ! in_ns /bin/sh -c "test -S $P/run/user/1000/wayland-1" 2>/dev/null; do
    i=$((i + 1)); [ $i -lt 100 ] || die "sway did not start: $(tail -n 20 "$PT/sway.log")"; sleep 0.3
  done
  readlink "/proc/$(cat "$PT/sway.pid")/ns/mnt" > "$PT/sway.ns"
  [ "$(cat "$PT/sway.ns")" != "$(readlink /proc/self/ns/mnt)" ] || die "test root shares the stock namespace"
  sleep 1
  echo "up: pen $NODE, private sway pid $(cat "$PT/sway.pid")"
}

down() {
  _ns=$(cat "$PT/sway.ns" 2>/dev/null || true)
  for f in bridge penclone sway; do
    if [ -f "$PT/$f.pid" ]; then kill -TERM "$(cat "$PT/$f.pid")" 2>/dev/null || true; fi
    rm -f "$PT/$f.pid"
  done
  sleep 1
  # Whatever is left in the private namespace or inside the test root (seatd, clients, the stub
  # bridge in its own pid namespace). Matched by namespace and root, never by name: the real
  # session runs processes with the same names.
  for sig in TERM KILL; do
    for _p in /proc/[0-9]*; do
      _r=$(readlink "$_p/root" 2>/dev/null || true)
      _m=$(readlink "$_p/ns/mnt" 2>/dev/null || true)
      if [ "$_r" = "$P" ] || { [ -n "$_ns" ] && [ "$_m" = "$_ns" ]; }; then kill -$sig "${_p#/proc/}" 2>/dev/null || true; fi
    done
    sleep 1
  done
  rm -f "$RULE" "$PT/sway.ns" "$PT/pen.fifo"
  udevadm control --reload 2>/dev/null || true
  echo down
}

case "${1:-}" in
  up) up ;;
  down) down ;;
  app) shift; as_user "$@" >> "$PT/apps.log" 2>&1 & echo "started $1" ;;
  do) shift; as_user "$@" ;;
  root) shift; in_root "$@" ;;
  pen) shift; [ -p "$PT/pen.fifo" ] || die "test pen not running"; for c in "$@"; do printf '%s\n' "$c"; done > "$PT/pen.fifo" ;;
  shot) as_user /usr/bin/grim "$T/shots/$2.png" && echo "$HT/shots/$2.png" ;;
  bridge)
    shift
    # Stub engine (tests/stub-engine, built into $T/stub) in its own pid namespace, so the bridge's
    # xochitl check sees only itself, with the wake lock files masked. The test root has no
    # /usr/lib/plugins/scenegraph, so the bridge cannot fall back to the real engine.
    if [ -e "$R/usr/lib/plugins/scenegraph/libqsgepaper.so" ] || [ -e "$PT/upper/usr/lib/plugins/scenegraph/libqsgepaper.so" ]; then
      die "refusing: an engine exists inside the root"
    fi
    [ -f "$HT/stub/libqsgepaper.so" ] || in_root /usr/bin/sh $T/stub-engine/build.sh $T/stub >/dev/null ||
      die "cannot build the stub engine (a C compiler in the chroot?)"
    in_root /usr/bin/unshare -m -p -f --kill-child --mount-proc --propagation private /usr/bin/sh -c \
      "mount --bind /dev/null /sys/power/wake_lock; mount --bind /dev/null /sys/power/wake_unlock; \
       exec env XDG_RUNTIME_DIR=/run/user/1000 WAYLAND_DISPLAY=/run/user/1000/wayland-1 OMK_STUB_LOG=$T/stub.log \
       ${OMK_BRIDGE_BIN:-$T/omarkable-panel} --vendor $T/stub --verbose $*" > "$PT/bridge.log" 2>&1 &
    sleep 2
    for _p in /proc/[0-9]*; do   # the bridge itself (pid namespace child), for `offscreen.sh bridge-stop`
      [ "$(readlink "$_p/root" 2>/dev/null || true)" = "$P" ] || continue
      case $( (tr '\0' ' ' < "$_p/cmdline") 2>/dev/null) in *"--vendor $T/stub"*) echo "${_p#/proc/}" > "$PT/bridge.pid" ;; esac
    done
    echo "bridge started: pid $(cat "$PT/bridge.pid" 2>/dev/null || echo unknown)" ;;
  bridge-stop) if [ -f "$PT/bridge.pid" ]; then kill -TERM "$(cat "$PT/bridge.pid")" 2>/dev/null || true; rm -f "$PT/bridge.pid"; fi; sleep 2 ;;
  *) sed -n '2,24p' "$0"; exit 2 ;;
esac

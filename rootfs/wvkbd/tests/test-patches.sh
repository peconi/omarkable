#!/usr/bin/env bash
# test-patches.sh: omarkable's TEMPORARY wvkbd patches (rootfs/wvkbd/patches/0.21.1), on an arm64
# or x86 Arch root with gcc, make, pkgconf, patch, wayland(-protocols), libxkbcommon, pango, cairo;
# the overlay check also needs sway and python3.
#   test-patches.sh TARBALL      -> "OK (N checks)"
# 1. both patches apply to exactly the pinned 0.21.1 and build without warnings; the stamp lists them
# 2. the long press (lp-test.c: taps, 50 taps, a hold, an alternate, Shift and Caps Lock, off = as before)
# 3. the overlay signals in a headless sway: the workspace loses the keyboard's height while it reserves
#    it, and gets it back on SIGRTMIN+2 (and loses it again on SIGRTMIN+1)
# 4. the patches drop themselves: with no folder for the pinned version wvkbd builds unchanged
set -u
tarball=$1 here=$(cd "$(dirname "$0")/.." && pwd) n=0 fail=0
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
ok() { n=$((n + 1)); echo "ok: $*"; }
bad() { n=$((n + 1)); fail=1; echo "FAIL: $*"; }
log=$work/build.log
if WVKBD_KEEP_TREE=$work/tree bash "$here/build-wvkbd.sh" "$tarball" "$work/out" > "$log" 2>&1; then ok "patched build"; else bad "patched build: $(tail -5 "$log")"; fi
[ "$(cat "$work/out/wvkbd-patches" 2>/dev/null | tr '\n' ' ')" = "0001-longpress 0002-overlay-signals " ] && ok "stamp lists both patches" || bad "stamp: $(cat "$work/out/wvkbd-patches")"
grep -qi "warning" "$log" && bad "compiler warnings: $(grep -i warning "$log" | head -3)" || ok "no compiler warnings"
"$work/out/wvkbd-omarkable" -h 2>&1 | grep -q -- "--longpress MS" && ok "--longpress in the usage" || bad "--longpress missing"
t=$work/tree b=$t/build-omarkable PK="wayland-client xkbcommon pangocairo"
export XDG_RUNTIME_DIR=$work/rt; mkdir -p -m 700 "$XDG_RUNTIME_DIR"   # wvkbd's keymap file lives there
if cc -std=gnu99 -Wall -DWITH_WAYLAND_SHM '-DLAYOUT="layout.omarkable.h"' '-DKEYMAP="keymap.omarkable.h"' \
     -I "$t" -I "$b" $(pkg-config --cflags $PK) -o "$work/lp-test" "$here/tests/lp-test.c" \
     "$b/keyboard.o" "$b/drw.o" "$b/shm_open.o" "$b/os-compatibility.o" "$b"/proto/*.o \
     $(pkg-config --libs $PK) -lm -lrt \
     -Wl,--wrap=wl_proxy_marshal_flags,--wrap=wl_proxy_get_version,--wrap=wl_proxy_add_listener,--wrap=wl_proxy_destroy \
     > "$work/cc.log" 2>&1; then
  r=$("$work/lp-test" 2> "$work/lp.err"); rc=$?
  case $r in OK*) ok "long press: $r" ;; *) bad "long press (exit $rc): $r $(tail -2 "$work/lp.err")" ;; esac
else bad "lp-test build: $(head -8 "$work/cc.log")"; fi
if command -v sway >/dev/null 2>&1 && command -v python3 >/dev/null 2>&1; then
  WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1 setsid sway -c /dev/null > "$work/sway.log" 2>&1 &
  sp=$!
  for _ in $(seq 100); do ls "$XDG_RUNTIME_DIR"/wayland-? > /dev/null 2>&1 && break; sleep 0.1; done
  WAYLAND_DISPLAY=$(basename "$(ls "$XDG_RUNTIME_DIR"/wayland-? | head -1)"); SWAYSOCK=$(ls "$XDG_RUNTIME_DIR"/sway-ipc.*.sock | head -1)
  export WAYLAND_DISPLAY SWAYSOCK
  wsh() { swaymsg -t get_workspaces -r | python3 -c 'import json,sys; print(json.load(sys.stdin)[0]["rect"]["height"])'; }
  full=$(wsh)
  "$work/out/wvkbd-omarkable" -H 300 -L 300 > "$work/kb.log" 2>&1 &
  kp=$!; sleep 1.5
  reserved=$(wsh); kill -s RTMIN+2 "$kp"; sleep 0.7; over=$(wsh); kill -s RTMIN+1 "$kp"; sleep 0.7; again=$(wsh)
  kill "$kp"; wait "$kp" 2> /dev/null
  # as omarkable-osk drives it: started hidden, the signal before the show (SIGUSR2), and after a hide
  "$work/out/wvkbd-omarkable" -H 300 -L 300 --hidden > "$work/kb2.log" 2>&1 &
  kp=$!; sleep 1.5
  kill -s RTMIN+2 "$kp"; sleep 0.3; kill -s USR2 "$kp"; sleep 0.7; hover=$(wsh)
  kill -s USR1 "$kp"; sleep 0.5; kill -s RTMIN+1 "$kp"; sleep 0.3; kill -s USR2 "$kp"; sleep 0.7; hres=$(wsh)
  kill -s USR1 "$kp"; sleep 0.5; kill -s RTMIN+2 "$kp"; sleep 0.3; kill -s USR2 "$kp"; sleep 0.7; hover2=$(wsh)
  kill "$kp" "$sp" 2> /dev/null; wait 2> /dev/null
  [ "$reserved" = $((full - 300)) ] && ok "reserve: workspace $full -> $reserved" || bad "reserve: $full -> $reserved"
  [ "$over" = "$full" ] && ok "SIGRTMIN+2 overlay: workspace $over" || bad "overlay: $over (full $full)"
  [ "$again" = "$reserved" ] && ok "SIGRTMIN+1 reserve again: $again" || bad "reserve again: $again"
  [ "$hover" = "$full" ] && [ "$hover2" = "$full" ] && ok "hidden, SIGRTMIN+2 then shown: over ($hover, $hover2 after a hide)" ||
    bad "hidden then shown over: $hover / $hover2 (full $full)"
  [ "$hres" = $((full - 300)) ] && ok "hidden, SIGRTMIN+1 then shown: reserved ($hres)" || bad "hidden then shown reserved: $hres"
else echo "skip: no sway or python3 for the overlay check"; fi
cp -a "$here" "$work/w2" && mv "$work/w2/patches/0.21.1" "$work/w2/patches/0.21.0"
if bash "$work/w2/build-wvkbd.sh" "$tarball" "$work/out2" > "$work/b2.log" 2>&1 && [ ! -s "$work/out2/wvkbd-patches" ] &&
   ! "$work/out2/wvkbd-omarkable" -h 2>&1 | grep -q -- --longpress; then ok "another version: unpatched build, empty stamp"
else bad "another version: $(cat "$work/out2/wvkbd-patches" 2>/dev/null) $(tail -3 "$work/b2.log")"; fi
[ "$fail" = 0 ] && echo "OK ($n checks)" || { echo "FAILED"; exit 1; }

#!/usr/bin/bash
# omk-keymap-test.sh [SHARE]: the keyboard model end to end in a headless test sway.
#
# Runs as root inside the chroot, beside a running session or without one. SHARE is a copy of
# rootfs/ (default /usr/local/share/omarkable, the installed one); its bin/omarkable-keyboard,
# config/sway/config and config/foot/foot.ini are the ones tested. Needs sway, foot, wev, wtype,
# wl-clipboard, jq, python3 and omk-keytest.py beside this script.
#
# What it does:
#   - starts a test sway as the session user on its own XDG_RUNTIME_DIR (/run/user/1000/omk-kbtest,
#     socket wayland-2: wayland-1 is held with flock), WLR_BACKENDS=headless,libinput and
#     LIBSEAT_BACKEND=noop (no seat switch, the live session keeps its devices), the real sway
#     config with the exec lines and autostart left out, every input device disabled except the
#     test keyboard, and launcher commands replaced by stubs that log their call;
#   - before the test keyboard exists, sets `input 4660:22137:omk-kbtest events disabled` in every
#     other sway on the tablet (found through /proc; the live session included) and refuses to type
#     unless each of them then reports the device with send_events disabled;
#   - types through a uinput keyboard (omk-keytest.py --serve) and checks, for Mac style and
#     PC style: the keysyms wev receives, the bindings sway fires (IPC binding events), windows
#     closed by Super+W / Super+Q, Ctrl+W not closing, and in foot: Super+V pasting the clipboard,
#     Super+C copying a selection (wl-paste), Super+X sending Ctrl+X, Ctrl+C still interrupting.
# Prints PASS/FAIL lines and exits 1 on any FAIL. Logs stay in /run/user/1000/omk-kbtest.
set -u
SHARE=${1:-/usr/local/share/omarkable}
HERE=$(cd "$(dirname "$0")" && pwd)
KEYTEST=$HERE/omk-keytest.py
U=1000
T=/run/user/$U/omk-kbtest
NAME=omk-kbtest
PRODUCT=0x5679
ID="4660:22137:$NAME"
WL=wayland-2
npass=0 nfail=0
pids=()

ok() { echo "PASS $*"; npass=$((npass + 1)); }
bad() { echo "FAIL $*"; nfail=$((nfail + 1)); }
die() { echo "omk-keymap-test: $*" >&2; exit 2; }

[ "$(id -u)" = 0 ] || die "run as root inside the chroot"
for c in sway swaymsg foot wev wtype wl-copy wl-paste jq python3 setpriv flock; do
  command -v "$c" >/dev/null || die "missing $c"
done
[ -f "$KEYTEST" ] || die "missing $KEYTEST"
[ -x "$SHARE/bin/omarkable-keyboard" ] || die "missing $SHARE/bin/omarkable-keyboard"

cleanup() {
  [ -p "$T/keys" ] && timeout 3 sh -c "echo quit > '$T/keys'" 2>/dev/null
  for p in "${pids[@]}"; do kill "$p" 2>/dev/null; done
  sleep 0.5
  for p in "${pids[@]}"; do kill -9 "$p" 2>/dev/null; done
  # whatever else the test started (wl-copy forks a server): every process on the test runtime dir
  for d in /proc/[0-9]*; do
    tr '\0' '\n' 2>/dev/null < "$d/environ" | grep -qx "XDG_RUNTIME_DIR=$T" && kill "${d#/proc/}" 2>/dev/null
  done
  return 0
}
trap cleanup EXIT INT TERM

rm -rf "$T"
install -d -m 0700 -o "$U" -g "$U" "$T" "$T/bin"
for s in omarkable-grid omarkable-launch omarkable-menu-system omarkable-localsend omarkable-keybindings \
         omarkable-screenshot omarkable-refresh omarkable-osk omarkable-status omarkable-bar omarkable-session-init; do
  printf '#!/bin/sh\necho "%s $*" >> %s/stub.log\n' "$s" "$T" > "$T/bin/$s"
  chmod 0755 "$T/bin/$s"
done
install -m 0755 "$SHARE/bin/omarkable-keyboard" "$T/bin/omarkable-keyboard"
install -m 0644 "$SHARE/config/foot/foot.ini" "$T/foot.ini"
: > "$T/stub.log"
chown -R "$U:$U" "$T"

# The session user, plus the group that owns the input nodes (the stock side's input group, gid 19
# on the Paper Pro, which has no name in the root) so noop libseat can open them. Arrays, not
# functions, for background commands: `$!` must be the program itself (setpriv and env exec it).
AS=(setpriv --reuid="$U" --regid="$U" --groups="$U,$(stat -c %g /dev/input/event0)" env -i HOME=/home/omk
    USER=omk LANG=C.UTF-8 PATH="$T/bin:/usr/local/bin:/usr/bin" XDG_RUNTIME_DIR="$T" OMK_STATE_CONF="$T/state.conf")
as_user() { "${AS[@]}" "$@"; }
style() { # STYLE MOD: write the test state file
  printf 'OMK_CMD_STYLE=%s\nOMK_MOD_KEY=%s\n' "$1" "$2" > "$T/state.conf"
  chown "$U:$U" "$T/state.conf"
}

style mac meta
as_user omarkable-keyboard sway-config > "$T/session.conf"
sed -e "s#^include /etc/omarkable/session.conf#include $T/session.conf#" \
    -e '/^exec /d' -e '/^include \/etc\/omarkable\/autostart.d/d' \
    "$SHARE/config/sway/config" > "$T/sway.conf"
cat >> "$T/sway.conf" <<EOF
# test only: no device but the test keyboard
input * events disabled
input "$ID" events enabled
output HEADLESS-1 mode 1280x800 scale 1
EOF
chown "$U:$U" "$T/session.conf" "$T/sway.conf"

"${AS[@]}" flock -n "$T/wayland-1.lock" sleep 900 &
pids+=($!)
sleep 0.3
"${AS[@]}" WLR_BACKENDS=headless,libinput WLR_RENDERER=pixman WLR_HEADLESS_OUTPUTS=1 \
  WLR_LIBINPUT_NO_DEVICES=1 LIBSEAT_BACKEND=noop sway -c "$T/sway.conf" > "$T/sway.log" 2>&1 &
swaypid=$!
pids+=("$swaypid")
SW=$T/sway-ipc.$U.$swaypid.sock
for _ in $(seq 1 40); do [ -S "$SW" ] && [ -S "$T/$WL" ] && break; sleep 0.25; done
[ -S "$SW" ] && [ -S "$T/$WL" ] || { tail -n 20 "$T/sway.log"; die "the test sway did not start"; }
echo "test sway pid $swaypid, $T/$WL"

TW=("${AS[@]}" WAYLAND_DISPLAY="$WL" SWAYSOCK="$SW")
tw() { "${TW[@]}" "$@"; }
"${TW[@]}" swaymsg -t subscribe -m '["binding"]' > "$T/bindings.log" 2>&1 &
pids+=($!)

# Every other sway on the tablet: disable the test keyboard there before it exists.
others=()
for d in /proc/[0-9]*; do
  p=${d#/proc/}
  [ "$(cat "$d/comm" 2>/dev/null)" = sway ] || continue
  [ "$p" = "$swaypid" ] && continue
  xdg=$(tr '\0' '\n' < "$d/environ" | sed -n 's/^XDG_RUNTIME_DIR=//p')
  uid=$(sed -n 's/^Uid:[[:space:]]*\([0-9]*\).*/\1/p' "$d/status")
  sock=$d/root$xdg/sway-ipc.$uid.$p.sock
  if swaymsg -q -s "$sock" input "$ID" events disabled; then
    others+=("$sock")
    echo "sway $p: test keyboard disabled ($xdg)"
  else
    die "cannot reach sway $p at $sock; not typing anything"
  fi
done

mkfifo -m 0600 "$T/keys"
: > "$T/keys.done"
python3 "$KEYTEST" --name "$NAME" --product "$PRODUCT" --serve "$T/keys" > "$T/keytest.log" 2>&1 &
pids+=($!)
sleep 3
for sock in "${others[@]}"; do
  st=$(swaymsg -s "$sock" -t get_inputs -r | jq -r --arg id "$ID" '.[] | select(.identifier == $id) | .libinput.send_events')
  case "$st" in
    disabled|"") ;;  # "" = that sway has no libinput backend or never saw the device
    *) die "the test keyboard is '$st' in $sock; not typing anything" ;;
  esac
done
n=$(tw swaymsg -t get_inputs -r | jq --arg id "$ID" '[.[] | select(.identifier == $id)] | length')
[ "$n" = 1 ] || die "the test sway does not see $ID"

keys() { # send one line to the keyboard and wait until it was typed
  local before
  before=$(wc -l < "$T/keys.done")
  echo "$*" > "$T/keys"
  for _ in $(seq 1 100); do [ "$(wc -l < "$T/keys.done")" -gt "$before" ] && return 0; sleep 0.1; done
  die "the keyboard did not type: $*"
}
count() { tw swaymsg -t get_tree -r | jq --arg a "$1" '[.. | objects | select(.app_id? == $a)] | length'; }
focused() { tw swaymsg -t get_tree -r | jq -r '.. | objects | select(.focused? == true) | .app_id // .name' | head -n 1; }
wait_count() { # APP N: wait up to 6 s for N windows of APP
  for _ in $(seq 1 30); do [ "$(count "$1")" = "$2" ] && return 0; sleep 0.2; done
  return 1
}
term() { # APP CMD...: a foot window with the tested foot.ini, focused
  local app=$1; shift
  "${TW[@]}" foot -c "$T/foot.ini" -a "$app" "$@" >> "$T/foot.log" 2>&1 &
  pids+=($!)
  wait_count "$app" 1 && for _ in $(seq 1 20); do [ "$(focused)" = "$app" ] && break; sleep 0.2; done
  sleep 1.0
}
syms() { # CHORDS...: keysyms wev saw pressed for these single keys
  : > "$T/wev.log"; chown "$U:$U" "$T/wev.log"
  "${TW[@]}" stdbuf -oL wev > "$T/wev.log" 2>&1 &
  local wp=$!
  for _ in $(seq 1 30); do [ "$(focused)" = wev ] && break; sleep 0.2; done
  sleep 0.5
  keys "$@"
  sleep 0.8
  kill "$wp" 2>/dev/null; wait "$wp" 2>/dev/null
  awk '/state: 1 \(pressed\)/ {p = 1; next} p && /sym:/ {print $2; p = 0}' "$T/wev.log" | tr '\n' ' '
}
expect_syms() { # LABEL EXPECTED CHORDS...
  local label=$1 want=$2; shift 2
  local got
  got=$(syms "$@")
  got=${got% }
  [ "$got" = "$want" ] && ok "$label keysyms: $* -> $got" || bad "$label keysyms: $* -> '$got', want '$want'"
}

run_style() { # STYLE MOD SUPERKEY OTHERKEY
  local st=$1 mod=$2 sup=$3 other=$4 tok
  style "$st" "$mod"
  tw omarkable-keyboard apply || bad "$st: omarkable-keyboard apply failed"
  echo "== $st/$mod: $(as_user omarkable-keyboard describe); xkb_options $(as_user omarkable-keyboard options)"
  sleep 0.5

  # Close with Super+W and Super+Q; Ctrl+W and the other key + W go to the app.
  term kbt-a sleep 600
  keys LEFTCTRL+W
  sleep 1.5
  [ "$(count kbt-a)" = 1 ] && ok "$st: Ctrl+W did not close the window" || bad "$st: Ctrl+W closed the window"
  keys "$other+W"
  sleep 1.5
  [ "$(count kbt-a)" = 1 ] && ok "$st: $other+W did not close the window" || bad "$st: $other+W closed the window"
  keys "$sup+W"
  wait_count kbt-a 0 && ok "$st: $sup+W closed the window" || bad "$st: $sup+W left the window open"
  term kbt-b sleep 600
  keys "$sup+Q"
  wait_count kbt-b 0 && ok "$st: $sup+Q closed the window" || bad "$st: $sup+Q left the window open"

  # Super+Return opens a terminal ($term = foot), Super+Space the app grid (stub).
  local n0
  n0=$(count foot)
  keys "$sup+ENTER"
  wait_count foot $((n0 + 1)) && ok "$st: $sup+Return opened a terminal" || bad "$st: $sup+Return opened no terminal"
  sleep 1
  keys "$sup+W"
  wait_count foot "$n0" || bad "$st: could not close the terminal again"
  : > "$T/stub.log"
  keys "$sup+SPACE"
  sleep 1
  grep -q '^omarkable-grid apps' "$T/stub.log" && ok "$st: $sup+Space started omarkable-grid apps" ||
    bad "$st: $sup+Space did not start the grid"

  # Universal clipboard in foot: paste, cut (Ctrl+X reaches the app), Ctrl+C interrupts.
  tok=omk-paste-$RANDOM
  tw wl-copy "$tok"
  rm -f "$T/cat.txt"
  term kbt-cat sh -c "cat > $T/cat.txt"
  keys "$sup+V"
  sleep 1
  keys ENTER "$sup+X" ENTER
  sleep 1
  grep -qx "$tok" "$T/cat.txt" && ok "$st: $sup+V pasted the clipboard into foot ($tok)" ||
    bad "$st: $sup+V: cat got '$(head -n 1 "$T/cat.txt" 2>/dev/null)', want '$tok'"
  [ "$(sed -n 2p "$T/cat.txt" | tr -d '\n' | od -An -tx1 | tr -d ' ')" = 18 ] && ok "$st: $sup+X sent Ctrl+X to the app" ||
    bad "$st: $sup+X: line 2 is '$(sed -n 2p "$T/cat.txt" | od -An -c)'"
  keys LEFTCTRL+C
  wait_count kbt-cat 0 && ok "$st: Ctrl+C interrupted cat (foot closed)" || bad "$st: Ctrl+C did not interrupt cat"

  # Copy: select text with foot's search (Ctrl+Shift+R, type, Return keeps the selection), Super+C.
  tok=omkcopy$RANDOM
  tw wl-copy --clear
  term kbt-copy sh -c "echo $tok; exec sleep 600"
  keys LEFTCTRL+LEFTSHIFT+R
  keys "type $tok"
  keys ENTER
  sleep 0.5
  keys "$sup+C"
  sleep 1
  got=$(tw timeout 3 wl-paste -n 2>/dev/null)
  [ "$got" = "$tok" ] && ok "$st: $sup+C copied the foot selection (wl-paste: $got)" ||
    bad "$st: $sup+C: wl-paste gave '$got', want '$tok'"
  keys "$sup+W"
  wait_count kbt-copy 0 || bad "$st: could not close the copy window"
}

# Mac style: the Cmd key (Left Alt) is Super, Right Alt stays Alt, Ctrl stays Ctrl.
style mac meta
tw omarkable-keyboard apply
expect_syms mac "Super_L Alt_R Control_L Super_R" LEFTALT RIGHTALT LEFTCTRL RIGHTMETA
run_style mac meta LEFTALT RIGHTALT

# PC style, Super = the reMarkable key: Left Alt stays Alt.
style pc meta
tw omarkable-keyboard apply
expect_syms pc/meta "Alt_L Alt_R Control_L Super_R" LEFTALT RIGHTALT LEFTCTRL RIGHTMETA
run_style pc meta RIGHTMETA LEFTALT

# PC style with Caps Lock or Left Alt as Super: keysyms only.
style pc capslock
tw omarkable-keyboard apply
expect_syms pc/capslock "Super_L Alt_L Super_R" CAPSLOCK LEFTALT RIGHTMETA
style pc alt
tw omarkable-keyboard apply
expect_syms pc/alt "Super_L Alt_R Super_R" LEFTALT RIGHTALT RIGHTMETA

echo "bindings fired (sway IPC):"
jq -r 'select(.change == "run") | "  " + .binding.symbol + " " + (.binding.event_state_mask | join("+")) + " -> " + .binding.command' \
  "$T/bindings.log" 2>/dev/null | sort | uniq -c
echo "omk-keymap-test: $npass passed, $nfail failed (logs in $T)"
[ "$nfail" = 0 ]

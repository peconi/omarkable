#!/usr/bin/bash
# omk-bt-hotplug-test.sh: do Bluetooth HID devices reach sway live? Runs as root inside the chroot.
#
# bluetoothd hands a paired keyboard or mouse to the kernel through /dev/uhid (BlueZ's default
# UserspaceHID=true; the stock kernel has no HIDP). This test takes the same path without a radio:
#   - starts a headless test sway as the session user (its own XDG_RUNTIME_DIR, so its socket
#     never meets the live session's), WLR_BACKENDS=headless,libinput, LIBSEAT_BACKEND=noop, every input device events-disabled);
#   - disables the test devices in every other sway first (the live session, if one runs);
#   - creates a uhid keyboard and mouse on bus 0005 (omk-uhid.py: never sends a report, so no key
#     or motion reaches anything) AFTER sway started, and checks sway lists both with the right
#     type (hotplug through the stock udev's netlink events and the bound /run/udev database);
#   - removes them and checks sway drops them.
# Needs /dev/uhid (omarkable-bt-hw up loads uhid; or modprobe uhid on the stock side).
# Prints PASS/FAIL lines, exits 1 on any FAIL. Logs stay in /run/user/1000/omk-bttest.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
U=1000
T=/run/user/$U/omk-bttest
NAME=omk-bt-uhid-test
# sway identifiers: decimal vendor:product (0x1234, 0xB7E1/0xB7E2 in omk-uhid.py), spaces as _.
KBD_ID="4660:47073:${NAME}_keyboard"
MOUSE_ID="4660:47074:${NAME}_mouse"
npass=0 nfail=0
pids=()

ok() { echo "PASS $*"; npass=$((npass + 1)); }
bad() { echo "FAIL $*"; nfail=$((nfail + 1)); }
die() { echo "omk-bt-hotplug-test: $*" >&2; exit 2; }

[ "$(id -u)" = 0 ] || die "run as root inside the chroot"
for c in sway swaymsg jq python3 setpriv; do command -v "$c" >/dev/null || die "missing $c"; done
[ -c /dev/uhid ] || die "no /dev/uhid"
grep -q '^uhid ' /proc/modules || die "uhid is not loaded (omarkable-bt-hw up, or modprobe uhid on the stock side)"

cleanup() {
  for p in "${pids[@]}"; do kill "$p" 2>/dev/null; done
  sleep 0.5
  for p in "${pids[@]}"; do kill -9 "$p" 2>/dev/null; done
  return 0
}
trap cleanup EXIT INT TERM

rm -rf "$T"
install -d -m 0700 -o "$U" -g "$U" "$T"
AS=(setpriv --reuid="$U" --regid="$U" --groups="$U,$(stat -c %g /dev/input/event0)" env -i HOME=/home/omk
    USER=omk LANG=C.UTF-8 PATH=/usr/local/bin:/usr/bin XDG_RUNTIME_DIR="$T")
cat > "$T/sway.conf" <<EOF
# omk-bt-hotplug-test: no device sends events into this sway
input * events disabled
output HEADLESS-1 mode 1280x800 scale 1
EOF
chown "$U:$U" "$T/sway.conf"
"${AS[@]}" WLR_BACKENDS=headless,libinput WLR_RENDERER=pixman WLR_HEADLESS_OUTPUTS=1 \
  WLR_LIBINPUT_NO_DEVICES=1 LIBSEAT_BACKEND=noop sway -c "$T/sway.conf" > "$T/sway.log" 2>&1 &
swaypid=$!
pids+=("$swaypid")
SW=$T/sway-ipc.$U.$swaypid.sock
for _ in $(seq 1 60); do [ -S "$SW" ] && break; sleep 0.25; done
[ -S "$SW" ] || { tail -n 20 "$T/sway.log"; die "the test sway did not start"; }
echo "test sway pid $swaypid"
inputs() { "${AS[@]}" swaymsg -s "$SW" -t get_inputs -r; }
has() { inputs | jq -e --arg id "$1" --arg t "$2" 'any(.[]; .identifier == $id and .type == $t)' >/dev/null; }

# Every other sway: the test devices are disabled there before they exist.
for d in /proc/[0-9]*; do
  p=${d#/proc/}
  [ "$(cat "$d/comm" 2>/dev/null)" = sway ] || continue
  [ "$p" = "$swaypid" ] && continue
  xdg=$(tr '\0' '\n' < "$d/environ" | sed -n 's/^XDG_RUNTIME_DIR=//p')
  uid=$(sed -n 's/^Uid:[[:space:]]*\([0-9]*\).*/\1/p' "$d/status")
  sock=$d/root$xdg/sway-ipc.$uid.$p.sock
  swaymsg -q -s "$sock" input "$KBD_ID" events disabled && swaymsg -q -s "$sock" input "$MOUSE_ID" events disabled \
    || die "cannot reach sway $p at $sock; not creating devices"
  echo "sway $p: test devices disabled"
done

has "$KBD_ID" keyboard && die "a stale $KBD_ID exists already"
mkfifo -m 0600 "$T/hold"
python3 "$HERE/omk-uhid.py" --name "$NAME" --seconds 60 < "$T/hold" > "$T/uhid.log" 2>&1 &
uhidpid=$!
pids+=("$uhidpid")
exec 9> "$T/hold"   # keeps omk-uhid.py's stdin open; closing it removes the devices
t0=$(date +%s.%N)
for _ in $(seq 1 50); do has "$KBD_ID" keyboard && has "$MOUSE_ID" pointer && break; sleep 0.1; done
t1=$(date +%s.%N)
if has "$KBD_ID" keyboard; then ok "sway added the uhid keyboard live ($KBD_ID)"; else bad "sway did not add $KBD_ID"; fi
if has "$MOUSE_ID" pointer; then ok "sway added the uhid mouse live ($MOUSE_ID)"; else bad "sway did not add $MOUSE_ID"; fi
echo "hotplug latency: $(awk -v a="$t0" -v b="$t1" 'BEGIN {printf "%.1f s", b - a}') (both devices)"
for n in /sys/class/input/input*; do
  [ "$(cat "$n/name" 2>/dev/null)" = "$NAME keyboard" ] || continue
  ev=
  for e in "$n"/event*; do ev=$(basename "$e"); done
  echo "kernel: $(basename "$n") $ev bus $(cat "$n/id/bustype") uniq $(cat "$n/uniq")"
  data=/run/udev/data/c13:$(cut -d: -f2 "$n/$ev/dev")
  grep -q 'E:ID_INPUT_KEYBOARD=1' "$data" 2>/dev/null && ok "udev tagged it ID_INPUT_KEYBOARD ($data)" || bad "no udev keyboard tag in $data"
done
exec 9>&-
for _ in $(seq 1 50); do has "$KBD_ID" keyboard || has "$MOUSE_ID" pointer || break; sleep 0.1; done
if has "$KBD_ID" keyboard || has "$MOUSE_ID" pointer; then bad "sway still lists the removed devices"; else ok "sway dropped both after removal"; fi
echo "== $npass passed, $nfail failed"
[ "$nfail" = 0 ]

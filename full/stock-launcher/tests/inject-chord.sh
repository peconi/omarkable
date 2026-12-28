#!/bin/sh
# inject-chord.sh: on the tablet, on the reMarkable side, as root: press the omarkable chord (Ctrl +
# Alt + the reMarkable key) on the Type Folio's event node, COUNT times, GAP seconds apart. The kernel
# passes events written to an event node through the input core as if the keyboard had sent them, so
# the launcher (and the reMarkable software) see real key presses. For device tests with nobody at
# the tablet; it needs the Type Folio attached.
# Usage: sh inject-chord.sh [GAP seconds, default 1] [COUNT, default 2]
set -eu
gap=${1:-1}; count=${2:-2}
dev=${OMK_INJECT_DEVICE:-}   # tests only: a plain file to append the events to
[ -n "$dev" ] || for n in /sys/class/input/event*/device/name; do
  [ "$(cat "$n" 2>/dev/null)" = rM_Keyboard ] || continue
  e=${n%/device/name}; dev=/dev/input/${e##*/}; break
done
[ -n "$dev" ] || { echo "no rM_Keyboard input device (attach the Type Folio)" >&2; exit 3; }
# One input_event as printf octal escapes (text, no NUL in a shell variable): 16 bytes of time (the
# kernel stamps written events itself), type and code (2 bytes each), value (4), little-endian.
fmt_le() { _n=$1; _i=0; _f=; while [ "$_i" -lt "$2" ]; do _f="$_f$(printf '\\%03o' $((_n & 255)))"; _n=$((_n >> 8)); _i=$((_i + 1)); done; printf '%s' "$_f"; }
zero16=$(fmt_le 0 16)
fmt_ev() { printf '%s%s%s%s' "$zero16" "$(fmt_le "$1" 2)" "$(fmt_le "$2" 2)" "$(fmt_le "$3" 4)"; }
syn=$(fmt_ev 0 0 0)
key() {   # code value: the key event and its SYN_REPORT in one write (evdev takes whole events only)
  # shellcheck disable=SC2059  # the format is the event itself
  printf "$(fmt_ev 1 "$1" "$2")$syn" >> "$dev"
}
nap() { sleep "$1" 2>/dev/null || sleep 1; }
i=0
while [ "$i" -lt "$count" ]; do
  [ "$i" -gt 0 ] && nap "$gap"
  key 29 1; key 56 1; key 126 1
  nap 0.3
  key 126 0; key 56 0; key 29 0
  echo "chord $((i + 1)) of $count written to $dev"
  i=$((i + 1))
done

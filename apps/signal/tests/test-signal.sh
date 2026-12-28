#!/usr/bin/env bash
# apps/signal/tests/test-signal.sh: omarkable-signal's window choice and the installer's pins, no
# tablet needed (bash 3.2 or later, Mac or Linux).
#   1. not linked: the full-screen, white-on-black link window at the bar's text size, running the
#      link screen; linked: the normal window running gurk; --linked says which
#   2. the link screen runs gurk and keeps a failed run's message on screen until a key
#   3. the installer pins one version with two SHA-256 sums, and the tile opens the helper
# Exit 0 when every check passed.
set -u
HERE=$(cd "$(dirname "$0")/.." && pwd)
SIG=${OMK_SIGNAL_BIN:-$HERE/bin/omarkable-signal}
T=$(mktemp -d "${TMPDIR:-/tmp}/omk-signal-test.XXXXXX")
trap 'rm -rf "$T"' EXIT
pass=0 fail=0
ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; [ $# -gt 1 ] && printf '     %s\n' "$2"; }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got [$2], want [$3]"; fi; }
has() { if printf '%s\n' "$2" | grep -qx -- "$3"; then ok "$1"; else bad "$1" "no line [$3] in: $(printf '%s' "$2" | tr '\n' ' ')"; fi; }
hasnt() { if printf '%s\n' "$2" | grep -qx -- "$3"; then bad "$1" "line [$3] present"; else ok "$1"; fi; }

export XDG_DATA_HOME=$T/data
# 1. not linked
bash "$SIG" --linked; eq "not linked: --linked exits 1" "$?" 1
c=$(bash "$SIG" --command)
has "link window: own app id" "$c" org.omarkable.signal
has "link window: full screen" "$c" --fullscreen
has "link window: 15 pt = 20 px, the bar's status text" "$c" "main.font=JetBrainsMono Nerd Font:size=15"
has "link window: white on black (gurk draws its QR code for dark terminals)" "$c" colors-dark.background=000000
has "link window: dark theme first" "$c" main.initial-color-theme=dark
has "link window: runs the link screen" "$c" --link-screen
# 1b. linked (gurk's message store exists)
mkdir -p "$T/data/gurk"; echo x > "$T/data/gurk/gurk.sqlite"
bash "$SIG" --linked; eq "linked: --linked exits 0" "$?" 0
c=$(bash "$SIG" --command)
has "linked window: own app id" "$c" org.omarkable.signal
has "linked window: title Signal" "$c" Signal
hasnt "linked window: not full screen" "$c" --fullscreen
hasnt "linked window: normal colors" "$c" main.initial-color-theme=dark
eq "linked window: runs gurk last" "$(printf '%s\n' "$c" | tail -n 1)" gurk
rm -rf "$T/data/gurk"

# 2. the link screen: a fake gurk that fails, then a key
printf '#!/bin/sh\necho QRCODE\nexit 3\n' > "$T/gurk"; chmod +x "$T/gurk"
out=$(echo k | OMK_GURK=$T/gurk bash "$SIG" --link-screen 2>&1); rc=$?
eq "link screen: gurk's exit status" "$rc" 3
case $out in *"Linked devices"*QRCODE*"Signal stopped (exit 3)"*) ok "link screen: steps, then gurk, then the stop message";; *) bad "link screen output" "$out";; esac

# 2b. a cancelled link (Ctrl+C: exit 130) leaves no QR code behind and closes without a prompt
mkdir -p "$T/tmp/.tmpkeep"; echo other > "$T/tmp/.tmpkeep/other.txt"
printf '#!/bin/sh\nmkdir -p "$TMPDIR/.tmpABC123"; echo png > "$TMPDIR/.tmpABC123/qrcode.png"; exit 130\n' > "$T/gurk"
out=$(TMPDIR=$T/tmp OMK_GURK=$T/gurk bash "$SIG" --link-screen < /dev/null 2>&1); rc=$?
eq "cancelled link: exit 130" "$rc" 130
[ ! -e "$T/tmp/.tmpABC123" ] && ok "cancelled link: gurk's QR code folder removed" || bad "cancelled link: QR code left in $T/tmp/.tmpABC123"
[ -f "$T/tmp/.tmpkeep/other.txt" ] && ok "cancelled link: other temporary folders kept" || bad "cancelled link: removed another folder"
case $out in *"Signal stopped"*) bad "cancelled link: no prompt" "$out";; *) ok "cancelled link: no prompt";; esac

# 3. installer pins and the tile
I=$HERE/install.sh
ver=$(sed -n 's/^GURK_VER=//p' "$I")
case $ver in [0-9]*.[0-9]*.[0-9]*) ok "gurk version pinned ($ver)";; *) bad "gurk version" "$ver";; esac
for k in GURK_TAR_SHA256 GURK_BIN_SHA256; do
  v=$(sed -n "s/^$k=//p" "$I")
  if printf '%s' "$v" | grep -qE '^[0-9a-f]{64}$'; then ok "$k is a SHA-256"; else bad "$k" "$v"; fi
done
grep -q 'aarch64-unknown-linux-gnu' "$I" && ok "the aarch64 glibc build" || bad "asset is not the aarch64 glibc build"
D=$HERE/org.omarkable.signal.desktop
grep -qx 'Exec=omarkable-signal' "$D" && ok "tile opens omarkable-signal" || bad "tile Exec"
grep -qx 'Name=Signal' "$D" && ok "tile is named Signal" || bad "tile Name"
grep -qx 'X-omarkable-app=signal' "$D" && ok "tile is marked as omarkable's" || bad "tile marker"

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" = 0 ]

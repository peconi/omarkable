#!/usr/bin/env bash
# test-devstate-all.sh: tools/dev/devstate.sh in everything mode (tools/dev/devstate_all.py) and its PIN
# borrow/return, against a fake full-mode tablet: a folder on this computer reached through
# tests/host/fakes/devstate-tablet/ssh, its owners kept in the folder's .devstate-owners (root's files
# 0:0, the session user's 1000:1000) since a test is not root. Checks: save takes the whole home (a
# 1Password-like folder, Signal, Brave, shell history, ~/.ssh) and the system side (Wi-Fi, Bluetooth,
# Tailscale, every omarkable setting with the PIN hash, the shadow line, printers, root's keys) and
# leaves the caches out; the manifest holds path, type, mode, owner, size and sha256 and is verified,
# a damaged object fails verify; a second save sends only what changed and links the rest; restore onto
# a wiped tablet puts every byte, mode and owner back (bluetoothd stopped and started around it) and
# verifies; another device is refused without --force; --dry-run writes nothing; --only dev keeps the
# narrow parts; a store in a git repository is refused; pin borrow saves his PIN state and sets the test
# PIN the product's way, a second borrow is refused, return puts every PIN file back byte for byte and
# clears the agents' lockout, a return with nothing borrowed is refused, --check changes nothing; no
# secret in any output. Runs under every bash it finds. Exit 0 when every case passed.
set -u
HERE=$(cd "$(dirname "$0")" && pwd -P)
REPO=$(cd "$HERE/../.." && pwd -P)
TOOL=$REPO/tools/dev/devstate.sh
W=$(mktemp -d "${TMPDIR:-/tmp}/omk-devstate-all.XXXXXX")
W=$(cd "$W" && pwd -P)
trap 'rm -rf "$W"' EXIT
PASS=0 FAIL=0
ok() { PASS=$((PASS + 1)); }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL [%s] %s\n' "$CASE" "$*"; }
has() { if grep -qF -- "$2" "$1" 2>/dev/null; then ok; else bad "$1 lacks: $2"; fi; }
lacks() { if grep -qF -- "$2" "$1" 2>/dev/null; then bad "$1 has: $2"; else ok; fi; }
is() { if [ "$2" = "$3" ]; then ok; else bad "$1: got '$2', want '$3'"; fi; }
mode_of() { ls -ld "$1" 2>/dev/null | cut -c1-10; }
sum_of() { shasum -a 256 "$1" 2>/dev/null | cut -d' ' -f1; }
ino_of() { ls -i "$1" 2>/dev/null | awk '{ print $1 }'; }
# run_to SECS CMD...: CMD in its own process group, the whole group killed after SECS (exit 124), so a
# hang fails its case instead of blocking the suite
run_to() { python3 -c 'import os, signal, subprocess, sys
p = subprocess.Popen(sys.argv[2:], start_new_session=True)
try:
    sys.exit(p.wait(timeout=float(sys.argv[1])))
except subprocess.TimeoutExpired:
    os.killpg(p.pid, signal.SIGKILL)
    sys.exit(124)' "$@"; }

# secrets built at run time: no secret-looking literal in this file
PP=pw$(seq 3 9 | tr -d '\n')
LK=$(seq 10 25 | tr -d '\n')
OP=vault$(seq 40 52 | tr -d '\n')
TS=node$(seq 60 71 | tr -d '\n')
HH='$6$'salt$(seq 80 90 | tr -d '\n')
mac() { printf '%s:%s:%s:%s:%s:%s' "$1" "$1" "$1" "$1" "$1" "$2"; }
A1=$(mac AA 01) D1=$(mac 1C 66)

# own ROOT REL UID GID: the fake tablet's owner of a path
own() { echo "$2 $3 $4" >>"$1/.devstate-owners"; }
# A fake full-mode tablet: ROOT SERIAL
mk_tablet() {
  local r=$1
  rm -rf "$r"; mkdir -p "$r/usr/lib/omarkable/full" "$r/usr/local/share/omarkable" "$r/var/lib/omarkable/state/logs" \
    "$r/home/omk" "$r/etc/sudoers.d" "$r/proc/device-tree" "$r/run/user/1000"
  printf '#!/bin/sh\n' >"$r/usr/lib/omarkable/full/boot-ok"; chmod 755 "$r/usr/lib/omarkable/full/boot-ok"
  : >"$r/usr/local/share/omarkable/setup-chroot.sh"
  printf '%s\0' "$2" >"$r/proc/device-tree/serial-number"
  printf 'root:*:20000::::::\nomk:!:20000:0:99999:7:::\n' >"$r/etc/shadow"; chmod 600 "$r/etc/shadow"
  printf '[General]\nName=omarkable\n' >"$r/var/lib/omarkable/state/session.conf"
  : >"$r/.devstate-owners"
}
# The owner's state on it
fill_tablet() {
  local r=$1 h=$1/home/omk
  mkdir -p "$h/.config/1Password/settings" "$h/.local/share/gurk" "$h/.config/BraveSoftware/Brave-Browser/Default/Cache" \
    "$h/.config/BraveSoftware/Brave-Browser/Default/Code Cache/js" "$h/.config/BraveSoftware/Brave-Browser/ShaderCache" \
    "$h/.cache/thumbnails" "$h/.config/koreader/cache" "$h/.ssh" "$h/Documents/book.sdr" "$h/Drive" "$h/.config/omarkable/rmsync" \
    "$r/var/lib/iwd" "$r/var/lib/bluetooth/$A1/$D1" "$r/var/lib/tailscale" "$r/root/.ssh" "$r/etc/cups/ppd"
  printf 'sqlite %s\n' "$OP" >"$h/.config/1Password/1password.sqlite"; chmod 600 "$h/.config/1Password/1password.sqlite"
  printf '{"autolock":5}\n' >"$h/.config/1Password/settings/settings.json"; chmod 700 "$h/.config/1Password" "$h/.config/1Password/settings"
  printf 'signal db\n' >"$h/.local/share/gurk/gurk.sqlite"
  printf '{"profile":1}\n' >"$h/.config/BraveSoftware/Brave-Browser/Default/Preferences"
  printf 'cached page\n' >"$h/.config/BraveSoftware/Brave-Browser/Default/Cache/data_0"
  printf 'compiled\n' >"$h/.config/BraveSoftware/Brave-Browser/Default/Code Cache/js/index"
  printf 'shader\n' >"$h/.config/BraveSoftware/Brave-Browser/ShaderCache/data_1"
  printf 'thumb\n' >"$h/.cache/thumbnails/a.png"
  printf 'page cache\n' >"$h/.config/koreader/cache/big.bin"
  printf 'return {}\n' >"$h/.config/koreader/settings.reader.lua"
  printf 'ls -la\n' >"$h/.bash_history"; chmod 600 "$h/.bash_history"
  printf 'ssh-ed25519 AAAA owner\n' >"$h/.ssh/authorized_keys"; chmod 700 "$h/.ssh"; chmod 600 "$h/.ssh/authorized_keys"
  printf 'a book\n' >"$h/Documents/book.epub"
  printf 'page 12\n' >"$h/Documents/book.sdr/metadata.epub.lua"
  printf 'on the drive\n' >"$h/Drive/notes.txt"
  printf 'mac junk\n' >"$h/Drive/._notes.txt"
  printf 'devicetoken: x\n' >"$h/.config/omarkable/rmsync/rmapi.conf"
  ln -s Documents/book.epub "$h/current-book"
  mkfifo "$h/.fifo" 2>/dev/null || :
  printf '[Security]\nPassphrase=%s\n' "$PP" >"$r/var/lib/iwd/Home.psk"; chmod 600 "$r/var/lib/iwd/Home.psk"
  printf '[General]\nName=Mouse\n[LinkKey]\nKey=%s\n' "$LK" >"$r/var/lib/bluetooth/$A1/$D1/info"; chmod 600 "$r/var/lib/bluetooth/$A1/$D1/info"
  printf '{"node":"%s"}\n' "$TS" >"$r/var/lib/tailscale/tailscaled.state"; chmod 600 "$r/var/lib/tailscale/tailscaled.state"
  printf 'pin %s\n' "$HH" >"$r/var/lib/omarkable/state/pin.hash"; chmod 600 "$r/var/lib/omarkable/state/pin.hash"
  printf 'omk ALL=(ALL) ALL\n' >"$r/etc/sudoers.d/20-omarkable-firstrun"; chmod 440 "$r/etc/sudoers.d/20-omarkable-firstrun"
  printf 'root:*:20000::::::\nomk:%s:20111:0:99999:7:::\n' "$HH" >"$r/etc/shadow"
  printf 'ssh-ed25519 AAAA root\n' >"$r/root/.ssh/authorized_keys"; chmod 600 "$r/root/.ssh/authorized_keys"
  printf '<Printer Office>\n</Printer>\n' >"$r/etc/cups/printers.conf"
  ln -s ../usr/share/zoneinfo/Europe/Berlin "$r/etc/localtime"
  : >"$r/.devstate-owners"
  (cd "$r" && find home/omk -mindepth 0) | while IFS= read -r p; do own "$r" "$p" 1000 1000; done
  for p in var/lib/iwd var/lib/iwd/Home.psk var/lib/tailscale var/lib/tailscale/tailscaled.state etc/cups etc/cups/printers.conf; do own "$r" "$p" 0 0; done
  own "$r" var/lib/omarkable/state/pin.hash 0 0
  own "$r" etc/sudoers.d/20-omarkable-firstrun 0 0
}

BIN=$W/bin TBIN=$W/tbin
mkdir -p "$BIN" "$TBIN"
ln -sf "$HERE/fakes/devstate-tablet/ssh" "$BIN/ssh"
for t in systemctl chown bluetoothctl setpriv; do ln -sf "$HERE/fakes/devstate-tablet/tablet-cmd" "$TBIN/$t"; done
FR=$HERE/fakes/devstate-tablet/firstrun-root OM=$HERE/fakes/devstate-tablet/omarkable
unset OMK_DEVSTATE_KEYS OMK_DEVSTATE_KEY OMK_DEVSTATE_INSTALLER

BASHES="" SEEN=""
for b in /bin/bash "$(command -v bash)" /opt/homebrew/bin/bash /usr/local/bin/bash /usr/bin/bash; do
  [ -x "$b" ] || continue
  v=$("$b" -c 'echo ${BASH_VERSINFO[0]}')
  case " $SEEN " in *" $v "*) continue ;; esac
  SEEN="$SEEN $v" BASHES="$BASHES $b"
done

BIG=0
for B in $BASHES; do
  V=$($B -c 'echo ${BASH_VERSINFO[0]}')
  S=$W/store-$V TAB=$W/tablet-$V LOG=$W/log-$V OUT=$W/out-$V
  D() { env PATH="$BIN:$PATH" HOME="$W/home" OMK_DEVSTATE_DIR="$S" FAKE_LOG="$LOG" FAKE_TABLET_ROOT="$TAB" \
    FAKE_TABLET_BIN="$TBIN" OMK_DEVSTATE_FIRSTRUN="$FR" OMK_DEVSTATE_OMARKABLE="$OM" OMK_DEVSTATE_KEYS="~/none.pub" $B "$TOOL" "$@"; }
  # DT SECS ARGS: D under run_to
  DT() { local t=$1; shift; run_to "$t" env PATH="$BIN:$PATH" HOME="$W/home" OMK_DEVSTATE_DIR="$S" FAKE_LOG="$LOG" \
    FAKE_TABLET_ROOT="$TAB" FAKE_TABLET_BIN="$TBIN" OMK_DEVSTATE_FIRSTRUN="$FR" OMK_DEVSTATE_OMARKABLE="$OM" \
    OMK_DEVSTATE_KEYS="~/none.pub" $B "$TOOL" "$@"; }
  secrets_absent() { local f; for f in "$@"; do lacks "$f" "$PP"; lacks "$f" "$LK"; lacks "$f" "$OP"; lacks "$f" "$TS"; lacks "$f" "$HH"; done; }

  CASE="bash $V: everything save"
  mk_tablet "$TAB" serial-one; fill_tablet "$TAB"; : >"$LOG"
  D save --host fake-full --name s1 >"$OUT" 2>&1; is "$CASE: exit" "$?" 0
  SET=$S/s1 M=$S/s1/files.jsonl
  is "$CASE: set 0700" "$(mode_of "$SET")" drwx------
  is "$CASE: manifest 0600" "$(mode_of "$SET/manifest")" -rw-------
  is "$CASE: files.jsonl 0600" "$(mode_of "$M")" -rw-------
  is "$CASE: the manifest's first line marks a set" "$(head -n 1 "$SET/manifest" 2>/dev/null)" omarkable-devstate-set
  has "$SET/manifest" "parts everything"
  has "$SET/manifest" "device serial-"
  for p in home/omk/.config/1Password/1password.sqlite home/omk/.config/1Password/settings/settings.json \
    home/omk/.local/share/gurk/gurk.sqlite home/omk/.config/BraveSoftware/Brave-Browser/Default/Preferences \
    home/omk/.bash_history home/omk/.ssh/authorized_keys home/omk/Drive/notes.txt home/omk/.config/omarkable/rmsync/rmapi.conf \
    var/lib/iwd/Home.psk "var/lib/bluetooth/$A1/$D1/info" var/lib/tailscale/tailscaled.state var/lib/omarkable/state/pin.hash \
    var/lib/omarkable/state/session.conf etc/sudoers.d/20-omarkable-firstrun root/.ssh/authorized_keys etc/cups/printers.conf; do
    has "$M" "\"p\":\"$p\""
  done
  has "$M" '"p":"etc/shadow#omk"'
  # modes and owners as on the tablet: the 1Password folder 0700 and its database 0600, the user's; Wi-Fi root's
  has "$M" '{"g":1000,"m":448,"p":"home/omk/.config/1Password","t":"d","u":1000}'
  grep -F '"p":"home/omk/.config/1Password/1password.sqlite"' "$M" | grep -qF '"g":1000,"h":"' && ok || bad "1Password db owner"
  grep -F '"p":"home/omk/.config/1Password/1password.sqlite"' "$M" | grep -qF '"m":384' && ok || bad "1Password db mode"
  grep -F '"p":"var/lib/iwd/Home.psk"' "$M" | grep -qF '"g":0,' && ok || bad "Wi-Fi owner root"
  grep -F '"p":"home/omk/current-book"' "$M" | grep -qF '"l":"Documents/book.epub"' && ok || bad "a link keeps its target"
  # the sha256 of each file in the manifest is its content's
  is "$CASE: 1Password db sha256" "$(grep -F '"p":"home/omk/.config/1Password/1password.sqlite"' "$M" | sed 's/.*"h":"\([0-9a-f]*\)".*/\1/')" \
    "$(sum_of "$TAB/home/omk/.config/1Password/1password.sqlite")"
  # caches and Mac metadata left out; a fifo is no file
  for p in home/omk/.cache home/omk/.config/koreader/cache "Default/Cache" "Default/Code Cache" "Brave-Browser/ShaderCache" "Drive/._notes" "home/omk/.fifo"; do
    lacks "$M" "$p"
  done
  has "$M" "home/omk/.config/koreader/settings.reader.lua"
  is "$CASE: objects 0600" "$(find "$SET/objects" -type f ! -perm 600 | wc -l | tr -d ' ')" 0
  has "$OUT" "saved: $SET"
  has "$OUT" "verified: every file's sha256 on the tablet matches the copy"
  secrets_absent "$OUT" "$SET/manifest" "$M"
  D save --host fake-full --name s1 >"$OUT" 2>&1; is "$CASE: an existing set is never overwritten" "$?" 1

  CASE="bash $V: verify"
  D verify s1 >"$OUT" 2>&1; is "$CASE: exit" "$?" 0
  has "$OUT" "all"
  o=$(find "$SET/objects" -type f | head -n 1); cp -p "$o" "$W/obj.keep"; chmod 600 "$o"; printf 'x' >>"$o"
  D verify s1 >"$OUT" 2>&1; is "$CASE: a damaged object fails" "$?" 1
  cat "$W/obj.keep" >"$o"; truncate -s "$(wc -c <"$W/obj.keep")" "$o" 2>/dev/null || cp "$W/obj.keep" "$o"
  D verify s1 >"$OUT" 2>&1; is "$CASE: repaired: exit" "$?" 0

  CASE="bash $V: incremental save"
  sleep 1; printf 'new note\n' >"$TAB/home/omk/Documents/new.txt"; own "$TAB" home/omk/Documents/new.txt 1000 1000
  printf 'ls -la\ncd\n' >"$TAB/home/omk/.bash_history"
  D save --host fake-full --name s2 >"$OUT" 2>&1; is "$CASE: exit" "$?" 0
  has "$S/s2/manifest" "sent 2"
  has "$S/s2/manifest" "previous s1"
  h=$(grep -F '"p":"home/omk/.config/1Password/1password.sqlite"' "$S/s2/files.jsonl" | sed 's/.*"h":"\([0-9a-f]*\)".*/\1/')
  i1=$(ls -i "$S/s1/objects/${h:0:2}/$h" 2>/dev/null | awk '{print $1}') i2=$(ls -i "$S/s2/objects/${h:0:2}/$h" 2>/dev/null | awk '{print $1}')
  [ -n "$i1" ] && [ "$i1" = "$i2" ] && ok || bad "an unchanged file is linked from the previous set ($i1 $i2)"
  has "$S/s2/files.jsonl" "home/omk/Documents/new.txt"

  CASE="bash $V: restore onto a wiped tablet"
  cp -Rp "$TAB" "$W/orig-$V"
  mk_tablet "$TAB" serial-one; mkdir -p "$TAB/home/omk/.config"; printf 'fresh\n' >"$TAB/home/omk/.config/fresh.conf"; : >"$LOG"
  D restore s2 --host fake-full --dry-run >"$OUT" 2>&1; is "$CASE: dry run: exit" "$?" 0
  has "$OUT" "dry run: nothing written"
  [ ! -e "$TAB/home/omk/.config/1Password" ] && ok || bad "the dry run wrote"
  D restore s2 --host fake-full </dev/null >"$OUT" 2>&1; is "$CASE: no answer: exit" "$?" 0
  [ ! -e "$TAB/home/omk/.config/1Password" ] && ok || bad "restore wrote without a yes"
  D restore s2 --host fake-full --yes >"$OUT" 2>&1; is "$CASE: exit" "$?" 0
  has "$OUT" "verified against the manifest"
  for p in home/omk/.config/1Password/1password.sqlite home/omk/.config/1Password/settings/settings.json home/omk/.bash_history \
    home/omk/Documents/new.txt home/omk/.ssh/authorized_keys var/lib/iwd/Home.psk "var/lib/bluetooth/$A1/$D1/info" \
    var/lib/tailscale/tailscaled.state var/lib/omarkable/state/pin.hash etc/sudoers.d/20-omarkable-firstrun etc/cups/printers.conf \
    root/.ssh/authorized_keys home/omk/Drive/notes.txt; do
    cmp -s "$W/orig-$V/$p" "$TAB/$p" && ok || bad "$p not byte-identical"
    is "$CASE: $p mode" "$(mode_of "$TAB/$p")" "$(mode_of "$W/orig-$V/$p")"
  done
  is "$CASE: 1Password folder mode" "$(mode_of "$TAB/home/omk/.config/1Password")" drwx------
  is "$CASE: the link" "$(readlink "$TAB/home/omk/current-book")" Documents/book.epub
  cmp -s "$W/orig-$V/etc/shadow" "$TAB/etc/shadow" && ok || bad "the shadow line is not back"
  grep -qx 'home/omk/.config/1Password/1password.sqlite 1000 1000' "$TAB/.devstate-owners" && ok || bad "1Password db owner not restored"
  grep -qx 'var/lib/iwd/Home.psk 0 0' "$TAB/.devstate-owners" && ok || bad "Wi-Fi owner not restored"
  [ ! -e "$TAB/home/omk/.cache" ] && ok || bad "a cache came back"
  [ -f "$TAB/home/omk/.config/fresh.conf" ] && ok || bad "restore removed a file the set does not have"
  has "$LOG" "systemctl stop bluetooth"
  has "$LOG" "systemctl start bluetooth"
  has "$LOG" "systemctl stop tailscaled"
  secrets_absent "$OUT" "$LOG"
  D restore s2 --host fake-full --yes >"$OUT" 2>&1; is "$CASE: again: exit" "$?" 0
  has "$OUT" "0 to write"

  CASE="bash $V: another device"
  mk_tablet "$TAB" serial-two
  D restore s2 --host fake-full --yes >"$OUT" 2>&1; is "$CASE: exit" "$?" 4
  has "$OUT" "refused"
  [ ! -e "$TAB/home/omk/.config/1Password" ] && ok || bad "a refused restore wrote"
  D restore s2 --host fake-full --yes --force >"$OUT" 2>&1; is "$CASE: --force: exit" "$?" 0
  cmp -s "$W/orig-$V/home/omk/.config/1Password/1password.sqlite" "$TAB/home/omk/.config/1Password/1password.sqlite" && ok || bad "--force did not restore"
  D restore s2 --host fake-full --only wifi --yes >"$OUT" 2>&1; is "$CASE: --only on an everything set: exit" "$?" 2

  CASE="bash $V: --only dev keeps the narrow parts"
  mk_tablet "$TAB" serial-one; fill_tablet "$TAB"; mkdir -p "$TAB/var/lib/bluetooth/$A1"; printf '[General]\n' >"$TAB/var/lib/bluetooth/$A1/settings"
  D save --host fake-full --name narrow --only dev >"$OUT" 2>&1; is "$CASE: exit" "$?" 0
  has "$S/narrow/manifest" "parts bluetooth wifi rmsync files"
  [ ! -e "$S/narrow/files.jsonl" ] && ok || bad "--only dev made an everything set"
  D list >"$OUT" 2>&1; is "$CASE: list: exit" "$?" 0
  has "$OUT" "everything:"
  secrets_absent "$OUT"

  CASE="bash $V: refusals"
  mkdir -p "$W/repo-$V" && git -C "$W/repo-$V" init -q
  env PATH="$BIN:$PATH" HOME="$W/home" OMK_DEVSTATE_DIR="$W/repo-$V/store" FAKE_LOG="$LOG" FAKE_TABLET_ROOT="$TAB" \
    FAKE_TABLET_BIN="$TBIN" $B "$TOOL" save --host fake-full --name g >"$OUT" 2>&1; is "$CASE: a store in a git repository: exit" "$?" 2
  [ ! -e "$W/repo-$V/store" ] && ok || bad "a refused save made the store"
  D save --host nohost --name gone >"$OUT" 2>&1; is "$CASE: no tablet: exit" "$?" 3
  [ ! -e "$S/gone" ] && ok || bad "a failed save left a set"
  D verify nosuch >"$OUT" 2>&1; is "$CASE: verify of no set: exit" "$?" 1

  CASE="bash $V: pin borrow and return"
  mk_tablet "$TAB" serial-one; fill_tablet "$TAB"; : >"$LOG"
  mkdir -p "$W/pin-$V"
  for p in var/lib/omarkable/state/pin.hash etc/sudoers.d/20-omarkable-firstrun etc/shadow; do cp -p "$TAB/$p" "$W/pin-$V/${p##*/}"; done
  D pin return --host fake-full >"$OUT" 2>&1; is "$CASE: return with nothing borrowed: exit" "$?" 5
  D pin --check --host fake-full >"$OUT" 2>&1; is "$CASE: check before: exit" "$?" 0
  has "$OUT" "never borrowed"
  D pin borrow --host fake-full >"$OUT" 2>&1; is "$CASE: borrow: exit" "$?" 0
  BD=$S/pin/borrowed
  is "$CASE: borrowed folder 0700" "$(mode_of "$BD")" drwx------
  is "$CASE: bundle 0600" "$(mode_of "$BD/bundle.json")" -rw-------
  cmp -s "$W/pin-$V/pin.hash" "$TAB/var/lib/omarkable/state/pin.hash" && bad "the PIN did not change" || ok
  cmp -s "$W/pin-$V/shadow" "$TAB/etc/shadow" && bad "the shadow line did not change" || ok
  has "$LOG" "firstrun-root reset"
  has "$LOG" "firstrun-root pin"
  b1=$(sum_of "$BD/bundle.json")
  D pin borrow --host fake-full >"$OUT" 2>&1; is "$CASE: a second borrow is refused: exit" "$?" 5
  is "$CASE: his saved state untouched" "$(sum_of "$BD/bundle.json")" "$b1"
  D pin --check --host fake-full >"$OUT" 2>&1; is "$CASE: check while borrowed: exit" "$?" 0
  has "$OUT" "borrowed since"
  # the agents lock themselves out with wrong tries
  printf '7 9999999999\n' >"$TAB/var/lib/omarkable/state/lock.failures"
  D pin return --host fake-full >"$OUT" 2>&1; is "$CASE: return: exit" "$?" 0
  for p in var/lib/omarkable/state/pin.hash etc/sudoers.d/20-omarkable-firstrun etc/shadow; do
    cmp -s "$W/pin-$V/${p##*/}" "$TAB/$p" && ok || bad "$p not byte-identical after return"
  done
  [ ! -e "$TAB/var/lib/omarkable/state/lock.failures" ] && ok || bad "the agents' lockout stayed"
  [ ! -e "$TAB/var/lib/omarkable/state/pin.reset" ] && [ ! -e "$TAB/var/lib/omarkable/state/pin.hash.undo" ] && ok || bad "reset files stayed"
  has "$OUT" "a pin is set"
  [ ! -e "$BD" ] && ok || bad "the borrowed state is still marked borrowed"
  D pin return --host fake-full >"$OUT" 2>&1; is "$CASE: a second return is refused: exit" "$?" 5
  D pin --check --host fake-full >"$OUT" 2>&1; is "$CASE: check after: exit" "$?" 0
  has "$OUT" "returned"
  has "$OUT" "his own PIN state is in place"
  # a failed test PIN puts his state back at once
  D pin borrow --host fake-full >/dev/null 2>&1
  D pin return --host fake-full >/dev/null 2>&1
  FAKE_PIN_FAIL=1 D pin borrow --host fake-full >"$OUT" 2>&1; is "$CASE: test PIN fails: exit" "$?" 1
  cmp -s "$W/pin-$V/pin.hash" "$TAB/var/lib/omarkable/state/pin.hash" && ok || bad "a failed borrow left his PIN changed"
  [ ! -e "$BD" ] && ok || bad "a failed borrow stayed borrowed"
  lacks "$LOG" "$(printf '1%.0s' 1 2 3 4 5 6)"
  secrets_absent "$OUT" "$LOG"
  D pin bogus >"$OUT" 2>&1; is "$CASE: unknown pin verb: exit" "$?" 2

  # --- the diff review of 2026-12-29 (findings 1-14): each case below failed before its fix ---
  CASE="bash $V: a restore of thousands of files streams (no pipe deadlock)"
  if [ "$BIG" = 0 ]; then
    BIG=1 S0=$S S=$W/big-$V
    mk_tablet "$TAB" serial-one; fill_tablet "$TAB"
    python3 - "$TAB/home/omk/many" <<'PY'
import os, sys
for i in range(4000):
    d = os.path.join(sys.argv[1], "%02d" % (i % 40))
    os.makedirs(d, exist_ok=True)
    with open(os.path.join(d, "note-%04d.txt" % i), "w") as f:
        f.write(("note %d\n" % i) * 3)
PY
    D save --host fake-full --name big --full >"$OUT" 2>&1; is "$CASE: save: exit" "$?" 0
    cp -p "$TAB/home/omk/many/07/note-0007.txt" "$W/n7-$V"
    mk_tablet "$TAB" serial-one
    DT 150 restore big --host fake-full --yes >"$OUT" 2>&1; is "$CASE: restore: exit (124: it hung)" "$?" 0
    has "$OUT" "verified against the manifest"
    is "$CASE: every file back" "$(find "$TAB/home/omk/many" -type f 2>/dev/null | wc -l | tr -d ' ')" 4000
    cmp -s "$W/n7-$V" "$TAB/home/omk/many/07/note-0007.txt" && ok || bad "a note is not byte-identical"
    S=$S0
  fi

  CASE="bash $V: the everything restore checks the Bluetooth adapter"
  S0=$S S=$W/bt-$V A2=$(mac BB 02)
  mk_tablet "$TAB" serial-one; fill_tablet "$TAB"
  cp -p "$TAB/var/lib/bluetooth/$A1/$D1/info" "$W/bt-info-$V"
  D save --host fake-full --name bt --full >"$OUT" 2>&1; is "$CASE: save: exit" "$?" 0
  mk_tablet "$TAB" serial-one; mkdir -p "$TAB/var/lib/bluetooth/$A2"; printf '[General]\nAlias=new\n' >"$TAB/var/lib/bluetooth/$A2/settings"
  D restore bt --host fake-full --yes >"$OUT" 2>&1; is "$CASE: another adapter: exit" "$?" 4
  has "$OUT" "--force-adapter"
  [ ! -e "$TAB/home/omk/.config/1Password" ] && [ ! -e "$TAB/var/lib/bluetooth/$A1" ] && ok || bad "a refused restore wrote"
  D restore bt --host fake-full --yes --force-adapter >"$OUT" 2>&1; is "$CASE: --force-adapter: exit" "$?" 0
  cmp -s "$W/bt-info-$V" "$TAB/var/lib/bluetooth/$A2/$D1/info" && ok || bad "the pairing did not move onto this tablet's adapter"
  [ ! -e "$TAB/var/lib/bluetooth/$A1" ] && ok || bad "the saved adapter's folder was written beside this tablet's"
  has "$TAB/var/lib/bluetooth/$A2/settings" "Alias=new"
  cmp -s "$W/orig-$V/home/omk/.config/1Password/1password.sqlite" "$TAB/home/omk/.config/1Password/1password.sqlite" && ok || bad "--force-adapter did not restore the rest"
  D restore bt --host fake-full --yes --force-adapter >"$OUT" 2>&1; is "$CASE: again: exit" "$?" 0
  has "$OUT" "0 to write"
  S=$S0

  CASE="bash $V: a set name never leaves the store"
  mk_tablet "$TAB" serial-one; fill_tablet "$TAB"
  env DS_FROM="$TAB" OMK_DEVSTATE_DIR="$S" python3 "$REPO/tools/dev/devstate_all.py" host save "a/../../evil" >"$OUT" 2>&1
  is "$CASE: save: exit" "$?" 2
  [ ! -e "$W/evil" ] && [ ! -e "$W/evil.partial" ] && ok || bad "a set name with ../ wrote outside the store"
  env OMK_DEVSTATE_DIR="$S" python3 "$REPO/tools/dev/devstate_all.py" host verify "../x" >"$OUT" 2>&1; is "$CASE: verify: exit" "$?" 2
  rm -rf "$W/evil" "$W/evil.partial" "$S/.a"

  CASE="bash $V: a missing object stops the restore before its first write"
  cp -R "$S/s2" "$S/s2dmg"
  h=$(grep -F '"p":"home/omk/.config/1Password/1password.sqlite"' "$S/s2dmg/files.jsonl" | sed 's/.*"h":"\([0-9a-f]*\)".*/\1/')
  rm -f "$S/s2dmg/objects/${h:0:2}/$h"
  mk_tablet "$TAB" serial-one; : >"$LOG"
  D restore s2dmg --host fake-full --yes >"$OUT" 2>&1; is "$CASE: exit" "$?" 1
  has "$OUT" "missing"
  lacks "$OUT" "Traceback"
  [ ! -e "$TAB/home/omk/.bash_history" ] && ok || bad "a restore of a damaged set wrote files"
  lacks "$LOG" "systemctl stop"
  rm -rf "$S/s2dmg"

  CASE="bash $V: a stuck systemctl times out and is named"
  mk_tablet "$TAB" serial-one
  FAKE_SYSTEMCTL_HANG=start OMK_DEVSTATE_SYSTEMCTL_TIMEOUT=2 DT 100 restore s2 --host fake-full --yes >"$OUT" 2>&1
  is "$CASE: exit" "$?" 1
  has "$OUT" "did not finish"
  has "$OUT" "start bluetooth"

  CASE="bash $V: a connection dropped mid-transfer is reported, never a traceback"
  mk_tablet "$TAB" serial-one
  FAKE_SSH_CUT="tablet put" FAKE_SSH_CUT_BYTES=150 DT 60 restore s2 --host fake-full --yes >"$OUT" 2>&1; is "$CASE: restore: exit" "$?" 1
  has "$OUT" "interrupted"
  lacks "$OUT" "Traceback"
  mk_tablet "$TAB" serial-one; fill_tablet "$TAB"
  FAKE_SSH_CUT="tablet scan --send" FAKE_SSH_CUT_BYTES=3000 DT 60 save --host fake-full --name cut --full >"$OUT" 2>&1; is "$CASE: save: exit" "$?" 1
  has "$OUT" "interrupted"
  lacks "$OUT" "Traceback"
  [ ! -e "$S/cut" ] && [ ! -e "$S/.cut.partial" ] && ok || bad "an interrupted save left a set or its .partial"

  CASE="bash $V: a file cut short leaves no temp file on the tablet"
  mk_tablet "$TAB" serial-one; mkdir -p "$TAB/home/omk"
  { printf '{"stop":[]}\n{"p":"home/omk/cut.txt","t":"f","m":384,"u":1000,"g":1000,"mt":1,"s":100,"send":100}\n'; printf 'only ten b'; } |
    env OMK_DEVSTATE_ROOT="$TAB" python3 "$REPO/tools/dev/devstate_all.py" tablet put >"$OUT" 2>&1
  is "$CASE: temp files left" "$(find "$TAB" -name '.*.devstate-[0-9]*' | wc -l | tr -d ' ')" 0
  [ ! -e "$TAB/home/omk/cut.txt" ] && ok || bad "a cut file was put in place"
  has "$OUT" '"err"'

  CASE="bash $V: a shadow line that cannot be put leaves no temp file in etc"
  if command -v chflags >/dev/null 2>&1; then
    mk_tablet "$TAB" serial-one; chflags uchg "$TAB/etc/shadow"
    ln_=$(printf 'omk:x:20111:0:99999:7:::\n'); n_=$(( ${#ln_} + 1 ))
    { printf '{"stop":[]}\n{"p":"etc/shadow#omk","t":"x","s":%d,"send":%d}\n%s\n' "$n_" "$n_" "$ln_"; } |
      env OMK_DEVSTATE_ROOT="$TAB" python3 "$REPO/tools/dev/devstate_all.py" tablet put >"$OUT" 2>&1
    chflags nouchg "$TAB/etc/shadow"
    is "$CASE: temp files left" "$(find "$TAB/etc" -name 'shadow.devstate-*' | wc -l | tr -d ' ')" 0
    has "$OUT" '"err"'
  fi

  CASE="bash $V: a stale .partial that cannot be removed stops the save"
  mkdir -p "$S/.st.partial/keep"; : >"$S/.st.partial/keep/f"; chmod 500 "$S/.st.partial/keep"
  D save --host fake-full --name st --full >"$OUT" 2>&1; is "$CASE: exit" "$?" 1
  has "$OUT" "cannot remove"
  [ ! -e "$S/st" ] && ok || bad "a save over an unremovable .partial kept a set"
  chmod -R u+w "$S/.st.partial" "$S/st" 2>/dev/null; rm -rf "$S/.st.partial" "$S/st"

  CASE="bash $V: a damaged object of the previous set is fetched again, never linked"
  S0=$S S=$W/inc-$V
  mk_tablet "$TAB" serial-one; fill_tablet "$TAB"
  D save --host fake-full --name i1 --full >"$OUT" 2>&1; is "$CASE: first save: exit" "$?" 0
  h=$(grep -F '"p":"home/omk/.local/share/gurk/gurk.sqlite"' "$S/i1/files.jsonl" | sed 's/.*"h":"\([0-9a-f]*\)".*/\1/')
  chmod 600 "$S/i1/objects/${h:0:2}/$h"; printf 'SIGNAL DB\n' >"$S/i1/objects/${h:0:2}/$h"   # same size, other bytes
  D save --host fake-full --name i2 >"$OUT" 2>&1; is "$CASE: second save: exit" "$?" 0
  has "$OUT" "fetched again"
  D verify i2 >"$OUT" 2>&1; is "$CASE: the new set verifies" "$?" 0
  is "$CASE: its object is the tablet's file" "$(sum_of "$S/i2/objects/${h:0:2}/$h")" "$(sum_of "$TAB/home/omk/.local/share/gurk/gurk.sqlite")"
  S=$S0

  CASE="bash $V: pin return with his own saved lockout"
  S0=$S S=$W/pinl-$V
  mk_tablet "$TAB" serial-one; fill_tablet "$TAB"
  printf '2 9999999999\n' >"$TAB/var/lib/omarkable/state/lock.failures"; chmod 600 "$TAB/var/lib/omarkable/state/lock.failures"
  own "$TAB" var/lib/omarkable/state/lock.failures 0 0
  cp -p "$TAB/var/lib/omarkable/state/lock.failures" "$W/lf-$V"
  D pin borrow --host fake-full >"$OUT" 2>&1; is "$CASE: borrow: exit" "$?" 0
  D pin return --host fake-full >"$OUT" 2>&1; is "$CASE: return: exit" "$?" 0
  cmp -s "$W/lf-$V" "$TAB/var/lib/omarkable/state/lock.failures" && ok || bad "his own lockout counter is not byte-identical"
  has "$OUT" "his own"
  [ ! -e "$S/pin/borrowed" ] && ok || bad "still borrowed"

  CASE="bash $V: pin return replaces bundle.json, never rewrites it in place"
  mk_tablet "$TAB" serial-one; fill_tablet "$TAB"
  D pin borrow --host fake-full >"$OUT" 2>&1; is "$CASE: borrow: exit" "$?" 0
  i0=$(ino_of "$S/pin/borrowed/bundle.json")
  D pin return --host fake-full >"$OUT" 2>&1; is "$CASE: return: exit" "$?" 0
  r=$(ls -d "$S"/pin/returned-* 2>/dev/null | tail -n 1); i1=$(ino_of "$r/bundle.json")
  [ -n "$i0" ] && [ -n "$i1" ] && [ "$i0" != "$i1" ] && ok || bad "bundle.json was rewritten in place ($i0 $i1)"
  is "$CASE: returned bundle 0600" "$(mode_of "$r/bundle.json")" -rw-------
  has "$r/bundle.json" '"returned"'

  CASE="bash $V: pin borrow --check and a borrow beside another"
  D pin borrow --check --host fake-full >"$OUT" 2>&1; is "$CASE: pin borrow --check: exit" "$?" 2
  [ ! -e "$S/pin/borrowed" ] && ok || bad "borrow --check borrowed"
  python3 -c 'import fcntl, sys, time
f = open(sys.argv[1], "a"); fcntl.flock(f, fcntl.LOCK_EX); open(sys.argv[2], "w").close(); time.sleep(30)' "$S/pin/.lock" "$W/locked-$V" &
  lp=$!; n=0; while [ ! -e "$W/locked-$V" ] && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n + 1)); done
  D pin borrow --host fake-full >"$OUT" 2>&1; is "$CASE: a borrow while another runs: exit" "$?" 5
  has "$OUT" "running"
  [ ! -e "$S/pin/borrowed" ] && ok || bad "a borrow ran beside another"
  kill "$lp" 2>/dev/null; wait "$lp" 2>/dev/null
  S=$S0

  CASE="bash $V: usage"
  D --help >"$OUT" 2>&1
  lacks "$OUT" "save takes bluetooth,wifi,rmsync,files,keys by default"
  has "$OUT" "without --only"
done

echo "test-devstate-all: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]

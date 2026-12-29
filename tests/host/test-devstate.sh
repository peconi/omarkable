#!/usr/bin/env bash
# shellcheck disable=SC2088  # the keys list holds a literal ~/ that the tool expands
# test-devstate.sh: tools/dev/devstate.sh (the developer's saved tablet state: Bluetooth pairings,
# Wi-Fi networks, the reMarkable cloud pairing, files, settings) against a fake full-mode tablet, a
# folder on this computer reached through tests/host/fakes/devstate-tablet/ssh. Checks: save into a private
# store (0700 folders, 0600 files, never inside a git repository), --only, --name, --from-root, list
# with names only, restore's dry run first (and nothing without --yes or a typed y), the default parts
# (bluetooth, wifi, rmsync), files and settings only with --only, bluetoothd stopped and started around
# the pairings, the adapter check and --force-adapter, settings only through the product's commands in
# the session, a light-mode or missing tablet refused, and no link key, passphrase or token in any output.
# The fake tablet's Drive behaves like exFAT (tests/host/fakes/devstate-tablet/cp: a copy keeping owners
# copies the content, then fails): files still restores KOReader after the Drive, a real failure in one
# folder skips none of the others and fails the run; settings go in an order where none undoes another.
# Runs under every bash it finds (macOS's 3.2 and a newer one). Exit 0 when every case passed.
set -u
HERE=$(cd "$(dirname "$0")" && pwd -P)
REPO=$(cd "$HERE/../.." && pwd -P)
TOOL=$REPO/tools/dev/devstate.sh
W=$(mktemp -d "${TMPDIR:-/tmp}/omk-devstate-test.XXXXXX")
trap 'rm -rf "$W"' EXIT
PASS=0 FAIL=0
ok() { PASS=$((PASS + 1)); }
bad() { FAIL=$((FAIL + 1)); printf 'FAIL [%s] %s\n' "$CASE" "$*"; }
has() { if grep -qF -- "$2" "$1" 2>/dev/null; then ok; else bad "$1 lacks: $2"; fi; }
lacks() { if grep -qF -- "$2" "$1" 2>/dev/null; then bad "$1 has: $2"; else ok; fi; }
is() { if [ "$2" = "$3" ]; then ok; else bad "$1: got '$2', want '$3'"; fi; }
mode_of() { ls -ld "$1" 2>/dev/null | cut -c1-10; }
# FILE A B: the first line holding A comes before the first line holding B
before() {
  local a b
  a=$(grep -nF -- "$2" "$1" 2>/dev/null | head -n 1 | cut -d: -f1); b=$(grep -nF -- "$3" "$1" 2>/dev/null | head -n 1 | cut -d: -f1)
  if [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ]; then ok; else bad "$1: '$2' (line ${a:-none}) not before '$3' (line ${b:-none})"; fi
}

# The fake tablet's secrets are built at run time, so no secret-looking literal sits in this file.
LK=$(seq 10 25 | tr -d '\n')
PP=pw$(seq 3 9 | tr -d '\n')
TK=tok$(seq 100 115 | tr -d '\n')
# addresses built at run time too (no MAC address literal for the leak scan to read as a real one)
mac() { printf '%s:%s:%s:%s:%s:%s' "$1" "$1" "$1" "$1" "$1" "$2"; }
A1=$(mac AA 01) A2=$(mac AA 02) D1=$(mac 1C 66)

# A fake full-mode tablet: ROOT ADAPTER
mk_tablet() {
  local r=$1 a=$2
  rm -rf "$r"; mkdir -p "$r/usr/lib/omarkable/full" "$r/usr/local/share/omarkable" "$r/var/lib/bluetooth/$a" \
    "$r/var/lib/iwd" "$r/var/lib/omarkable/state" "$r/home/omk/.config/omarkable" "$r/home/omk/Documents" \
    "$r/home/omk/Drive" "$r/home/omk/.local/state/omarkable/theme" "$r/run/user/1000"
  printf '#!/bin/sh\n' >"$r/usr/lib/omarkable/full/boot-ok"; chmod 755 "$r/usr/lib/omarkable/full/boot-ok"
  : >"$r/usr/local/share/omarkable/setup-chroot.sh"
  printf '[General]\nAlias=omarkable\n' >"$r/var/lib/bluetooth/$a/settings"
  printf '[General]\nName=omarkable\n' >"$r/var/lib/omarkable/state/session.conf"
  : >"$r/run/user/1000/sway-ipc.1000.42.sock"
}
# The owner's state on it
fill_tablet() {
  local r=$1 a=$2
  mkdir -p "$r/var/lib/bluetooth/$a/$D1" "$r/var/lib/bluetooth/$a/cache" "$r/home/omk/.config/omarkable/rmsync" \
    "$r/home/omk/.config/koreader/cache" "$r/home/omk/Documents/book.sdr"
  printf '[General]\nName=Test Mouse\n\n[LinkKey]\nKey=%s\n' "$LK" >"$r/var/lib/bluetooth/$a/$D1/info"
  printf '[General]\nName=Test Mouse\n' >"$r/var/lib/bluetooth/$a/cache/$D1"
  printf '[Security]\nPassphrase=%s\n' "$PP" >"$r/var/lib/iwd/Test Net.psk"
  printf '[Settings]\nAutoConnect=true\n' >"$r/var/lib/iwd/=74657374.open"
  printf 'devicetoken: %s\n' "$TK" >"$r/home/omk/.config/omarkable/rmsync/rmapi.conf"
  printf 'Test Author\n' >"$r/home/omk/.config/omarkable/rmsync/author"
  printf 'a book\n' >"$r/home/omk/Documents/book.epub"
  printf 'page 12\n' >"$r/home/omk/Documents/book.sdr/metadata.epub.lua"
  printf 'on the drive\n' >"$r/home/omk/Drive/notes.txt"
  printf 'return {}\n' >"$r/home/omk/.config/koreader/settings.reader.lua"
  # macOS: a file with an extended attribute, which bsdtar would otherwise store (AppleDouble, xattr headers)
  if command -v xattr >/dev/null 2>&1; then xattr -w com.example.devstate-test 1 "$r/home/omk/.config/omarkable/rmsync/author" 2>/dev/null || :; fi
  printf 'cache\n' >"$r/home/omk/.config/koreader/cache/big.bin"
  cat >"$r/var/lib/omarkable/state/session.conf" <<'EOC'
#OMK_SCALE=1.75
OMK_CMD_STYLE=mac
OMK_MOD_KEY=meta
OMK_SCALE=1.75
OMK_REFRESH_LEVEL=calm
OMK_COLOR_BAR=off
OMK_COLOR_WALLPAPER=on
OMK_COLOR_APPS=auto
OMK_BAR_BACKGROUND=solid
OMK_POWER_PROFILE=balanced
EOC
  printf '{\n "background": "1-paper-wink",\n "id": "omarkable",\n "variant": "color"\n}\n' >"$r/home/omk/.local/state/omarkable/theme/current.json"
  printf '{ "omarkable": "1-paper-wink" }\n' >"$r/home/omk/.local/state/omarkable/theme/backgrounds.json"
}

BIN=$W/bin TBIN=$W/tbin
mkdir -p "$BIN" "$TBIN"
ln -sf "$HERE/fakes/devstate-tablet/ssh" "$BIN/ssh"
for t in systemctl chown bluetoothctl setpriv omarkable-rmsync omarkable-theme omarkable-display omarkable-usbmode; do
  ln -sf "$HERE/fakes/devstate-tablet/tablet-cmd" "$TBIN/$t"
done
ln -sf "$HERE/fakes/devstate-tablet/cp" "$TBIN/cp"
FAKE_INSTALLER=$HERE/fakes/devstate-tablet/install-omarchy
unset OMK_DEVSTATE_KEYS OMK_DEVSTATE_KEY OMK_DEVSTATE_INSTALLER

# The owner keys part: keys generated here (never the developer's), a personal pair (ED25519, RSA 2048)
# beside an automation key and another personal-looking key that are not on the list.
K=$W/keys; mkdir -p "$K"
for k in "ed25519 id_ed25519" "rsa id_rsa" "ed25519 deploy_ed25519" "ecdsa id_ecdsa"; do
  set -- $k
  if [ "$1" = rsa ]; then ssh-keygen -q -t rsa -b 2048 -N '' -C "devstate-test-$2" -f "$K/$2" </dev/null
  else ssh-keygen -q -t "$1" -N '' -C "devstate-test-$2" -f "$K/$2" </dev/null; fi
done
fp() { ssh-keygen -lf "$1" | awk '{ print $2 }'; }
blob() { awk '{ print $2 }' "$1"; }
FPE=$(fp "$K/id_ed25519.pub") FPR=$(fp "$K/id_rsa.pub") FPD=$(fp "$K/deploy_ed25519.pub")
mk_khome() { rm -rf "$1"; mkdir -p "$1/.ssh"; cp "$K"/* "$1/.ssh/"; chmod 700 "$1/.ssh"; }

# every bash here with its own major version: macOS's 3.2 and a newer one where installed
BASHES="" SEEN=""
for b in /bin/bash "$(command -v bash)" /opt/homebrew/bin/bash /usr/local/bin/bash /usr/bin/bash; do
  [ -x "$b" ] || continue
  v=$("$b" -c 'echo ${BASH_VERSINFO[0]}')
  case " $SEEN " in *" $v "*) continue ;; esac
  SEEN="$SEEN $v" BASHES="$BASHES $b"
done

for B in $BASHES; do
  V=$($B -c 'echo ${BASH_VERSINFO[0]}')
  S=$W/store-$V TAB=$W/tablet-$V LOG=$W/log-$V OUT=$W/out-$V
  # D ARGS...: the tool with the fakes, the store at $S, home in the work folder
  D() { env PATH="$BIN:$PATH" HOME="$W/home" OMK_DEVSTATE_DIR="$S" FAKE_LOG="$LOG" FAKE_TABLET_ROOT="$TAB" \
    FAKE_TABLET_BIN="$TBIN" FAKE_TOKEN="$TK" OMK_DEVSTATE_INSTALLER="$FAKE_INSTALLER" $B "$TOOL" "$@"; }
  # DK ARGS...: the same with a home holding the generated keys and a store of its own
  KH=$W/khome-$V KS=$W/kstore-$V
  DK() { env PATH="$BIN:$PATH" HOME="$KH" OMK_DEVSTATE_DIR="$KS" FAKE_LOG="$LOG" FAKE_TABLET_ROOT="$TAB" \
    FAKE_TABLET_BIN="$TBIN" FAKE_TOKEN="$TK" OMK_DEVSTATE_INSTALLER="$FAKE_INSTALLER" $B "$TOOL" "$@"; }
  secrets_absent() { local f; for f in "$@"; do lacks "$f" "$LK"; lacks "$f" "$PP"; lacks "$f" "$TK"; done; }

  CASE="bash $V: usage"
  D bogus >"$OUT" 2>&1; is "$CASE: exit" "$?" 2
  D save --only bluetooth,nope >"$OUT" 2>&1; is "$CASE: unknown part" "$?" 2
  has "$OUT" "unknown part"

  CASE="bash $V: save"
  mk_tablet "$TAB" "$A1"; fill_tablet "$TAB" "$A1"; : >"$LOG"
  D save --host fake-full --name first --only dev >"$OUT" 2>&1; rc=$?
  is "$CASE: exit" "$rc" 0
  SET=$S/first
  is "$CASE: store 0700" "$(mode_of "$S")" drwx------
  is "$CASE: set 0700" "$(mode_of "$SET")" drwx------
  for p in bluetooth wifi rmsync files; do is "$CASE: $p.tgz 0600" "$(mode_of "$SET/$p.tgz")" -rw-------; done
  # a clean gzip stream (no tar block padding after it), so GNU tar and gzip on a tablet read it without a warning
  for p in bluetooth wifi rmsync files; do gzip -t "$SET/$p.tgz" >/dev/null 2>&1; is "$CASE: $p.tgz is a clean gzip stream" "$?" 0; done
  # no macOS metadata in a set: GNU tar on the tablet would warn about xattr headers and unpack ._ files
  for p in bluetooth wifi rmsync files; do
    is "$CASE: $p.tgz holds no macOS metadata" "$(gzip -dc "$SET/$p.tgz" | LC_ALL=C grep -a -c -e 'LIBARCHIVE.xattr' -e '/\._')" 0
  done
  [ ! -e "$SET/settings.tgz" ] && ok || bad "settings saved without --only"
  is "$CASE: manifest 0600" "$(mode_of "$SET/manifest")" -rw-------
  has "$SET/manifest" "parts bluetooth wifi rmsync files"
  has "$SET/manifest" "host fake-full"
  is "$CASE: the manifest's first line marks a set" "$(head -n 1 "$SET/manifest")" omarkable-devstate-set
  has "$SET/index" "bluetooth device $A1 $D1 Test Mouse"
  has "$SET/index" "wifi network Test Net.psk"
  has "$SET/index" "files Documents 2"
  tar -tzf "$SET/files.tgz" >"$W/files.list"
  lacks "$W/files.list" "koreader/cache"
  has "$W/files.list" "home/omk/.config/koreader/settings.reader.lua"
  tar -tzf "$SET/rmsync.tgz" >"$W/rmsync.list"
  has "$W/rmsync.list" "home/omk/.config/omarkable/rmsync/rmapi.conf"
  has "$OUT" "saved: $SET"
  secrets_absent "$OUT" "$SET/manifest" "$SET/index"
  D save --host fake-full --name first --only dev >"$OUT" 2>&1; is "$CASE: an existing set is never overwritten" "$?" 1

  CASE="bash $V: save --only settings,wifi, a timestamped name"
  D save --host fake-full --only settings,wifi >"$OUT" 2>&1; is "$CASE: exit" "$?" 0
  SET2=$(sed -n 's/^devstate: saved: //p' "$OUT")
  case ${SET2##*/} in 20[0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9][0-9][0-9][0-9][0-9]) ok ;; *) bad "timestamp name: ${SET2##*/}" ;; esac
  [ -f "$SET2/settings.tgz" ] && [ -f "$SET2/wifi.tgz" ] && [ ! -e "$SET2/bluetooth.tgz" ] && ok || bad "--only saved the wrong parts"
  has "$SET2/index" "settings theme omarkable color 1-paper-wink"

  CASE="bash $V: list"
  D list >"$OUT" 2>&1; is "$CASE: exit" "$?" 0
  has "$OUT" "first"
  has "$OUT" "Test Mouse"
  has "$OUT" "Test Net"
  has "$OUT" "rmsync: paired"
  secrets_absent "$OUT"

  CASE="bash $V: restore dry run"
  mk_tablet "$TAB" "$A1"; : >"$LOG"
  (cd "$TAB" && find . | LC_ALL=C sort) >"$W/before"
  D restore first --host fake-full --dry-run >"$OUT" 2>&1; is "$CASE: exit" "$?" 0
  has "$OUT" "bluetooth: add Test Mouse"
  has "$OUT" "wifi: add Test Net.psk"
  has "$OUT" "rmsync: add the saved pairing"
  lacks "$OUT" "files:"
  has "$OUT" "dry run: nothing written"
  (cd "$TAB" && find . | LC_ALL=C sort) >"$W/after"
  cmp -s "$W/before" "$W/after" && ok || bad "the dry run changed the tablet"
  lacks "$LOG" "systemctl"
  secrets_absent "$OUT"

  CASE="bash $V: restore without an answer"
  : >"$LOG"
  D restore first --host fake-full </dev/null >"$OUT" 2>&1; is "$CASE: exit" "$?" 0
  has "$OUT" "nothing restored"
  [ ! -e "$TAB/var/lib/bluetooth/$A1/$D1" ] && ok || bad "restored without --yes"

  CASE="bash $V: restore --yes, default parts"
  : >"$LOG"
  D restore --host fake-full --yes first >"$OUT" 2>&1; is "$CASE: exit" "$?" 0
  has "$TAB/var/lib/bluetooth/$A1/$D1/info" "$LK"
  is "$CASE: info 0600" "$(mode_of "$TAB/var/lib/bluetooth/$A1/$D1/info")" -rw-------
  is "$CASE: device dir 0700" "$(mode_of "$TAB/var/lib/bluetooth/$A1/$D1")" drwx------
  is "$CASE: bluetoothd stopped, then started" "$(grep '^systemctl' "$LOG" | tr '\n' '|')" "systemctl stop bluetooth|systemctl start bluetooth|"
  has "$LOG" "chown -R root:root"
  has "$OUT" "1 paired device(s) known"
  has "$TAB/var/lib/iwd/Test Net.psk" "$PP"
  is "$CASE: psk 0600" "$(mode_of "$TAB/var/lib/iwd/Test Net.psk")" -rw-------
  has "$TAB/home/omk/.config/omarkable/rmsync/rmapi.conf" "$TK"
  has "$LOG" "chown -R omk:omk"
  has "$LOG" "omarkable-rmsync status"
  has "$OUT" "paired: yes"
  has "$OUT" "[redacted]"
  [ ! -e "$TAB/home/omk/Documents/book.epub" ] && ok || bad "files restored without --only"
  lacks "$LOG" "omarkable-display"
  secrets_absent "$OUT"
  D restore --host fake-full --yes first >"$OUT" 2>&1; is "$CASE: a second run: exit" "$?" 0
  has "$OUT" "wifi: Test Net.psk already there"

  CASE="bash $V: restore --only files,settings"
  : >"$LOG"
  printf 'y\n' | D restore first --host fake-full --only files,settings >"$OUT" 2>&1; is "$CASE: settings not in the set: exit" "$?" 0
  has "$OUT" "settings: not in this set"
  has "$TAB/home/omk/Documents/book.epub" "a book"
  has "$TAB/home/omk/Documents/book.sdr/metadata.epub.lua" "page 12"
  has "$TAB/home/omk/Drive/notes.txt" "on the drive"
  # the exFAT Drive refused the owners after copying: fine, and KOReader still comes after it
  has "$OUT" "files: Drive: copied"
  lacks "$OUT" "FAILED"
  has "$TAB/home/omk/.config/koreader/settings.reader.lua" "return {}"
  has "$OUT" "files: copied, owned by omk"
  [ ! -e "$TAB/home/omk/.config/koreader/cache" ] && ok || bad "KOReader's cache came back"
  has "$LOG" "chown -R omk:omk $TAB/home/omk/Documents"
  : >"$LOG"
  D restore "${SET2##*/}" --host fake-full --only settings --yes >"$OUT" 2>&1; is "$CASE: settings: exit" "$?" 0
  has "$LOG" "omarkable-theme set omarkable --variant color"
  has "$LOG" "omarkable-theme background set 1-paper-wink"
  has "$LOG" "omarkable-display level calm"
  has "$LOG" "omarkable-display color wallpaper on"
  has "$LOG" "omarkable-display size medium"
  # a profile sets its own refresh level: the saved level goes after it
  before "$LOG" "omarkable-display profile balanced" "omarkable-display level calm"
  # a color tick that turns color off or on switches the theme's variant: the theme goes after the ticks
  before "$LOG" "omarkable-display color bar off" "omarkable-theme set omarkable --variant color"
  before "$LOG" "omarkable-display color wallpaper on" "omarkable-theme set omarkable --variant color"
  before "$LOG" "omarkable-display color-apps auto" "omarkable-theme set omarkable --variant color"
  before "$LOG" "omarkable-theme set omarkable" "omarkable-theme background set 1-paper-wink"
  has "$LOG" "session SWAYSOCK=/run/user/1000/sway-ipc.1000.42.sock"
  has "$OUT" "OMK_CMD_STYLE is mac in the set"
  lacks "$TAB/var/lib/omarkable/state/session.conf" "OMK_CMD_STYLE"
  has "$TAB/home/omk/.local/state/omarkable/theme/backgrounds.json" "1-paper-wink"
  rm -f "$TAB/run/user/1000/sway-ipc.1000.42.sock"; : >"$LOG"
  D restore "${SET2##*/}" --host fake-full --only settings --yes >"$OUT" 2>&1; is "$CASE: settings without a session: exit" "$?" 1
  has "$OUT" "no running session"
  lacks "$LOG" "omarkable-display"

  CASE="bash $V: restore files, one folder really fails"
  mk_tablet "$TAB" "$A1"; rm -rf "$TAB/home/omk/Documents"; : >"$TAB/home/omk/Documents"; : >"$LOG"
  D restore first --host fake-full --only files,rmsync --yes >"$OUT" 2>&1; rc=$?
  [ "$rc" != 0 ] && ok || bad "a failed folder: exit 0"
  has "$OUT" "files: Documents: FAILED"
  has "$TAB/home/omk/Drive/notes.txt" "on the drive"
  has "$TAB/home/omk/.config/koreader/settings.reader.lua" "return {}"
  has "$OUT" "files: FAILED: Documents"
  has "$TAB/home/omk/.config/omarkable/rmsync/rmapi.conf" "$TK"
  mk_tablet "$TAB" "$A1"; : >"$LOG"
  FAKE_DRIVE_FULL=1 D restore first --host fake-full --only files --yes >"$OUT" 2>&1; rc=$?
  [ "$rc" != 0 ] && ok || bad "nothing copied onto the Drive: exit 0"
  has "$OUT" "files: Drive: FAILED"
  has "$OUT" "No space left on device"
  [ ! -e "$TAB/home/omk/Drive/notes.txt" ] && ok || bad "the full Drive got the file"
  has "$TAB/home/omk/Documents/book.epub" "a book"
  has "$TAB/home/omk/.config/koreader/settings.reader.lua" "return {}"
  secrets_absent "$OUT"

  # a fresh install has no drive yet: the Drive's files would land in a plain folder that the drive,
  # once made, mounts over (first real run, 2026-12-28); that folder is refused, the others copied
  mk_tablet "$TAB" "$A1"; : >"$LOG"
  FAKE_NO_DRIVE=1 D restore first --host fake-full --only files --yes >"$OUT" 2>&1; rc=$?
  [ "$rc" != 0 ] && ok || bad "no drive on the tablet: exit 0"
  has "$OUT" "files: Drive: FAILED: this tablet has no drive yet"
  has "$OUT" "omarkable-usbmode drive"
  [ ! -e "$TAB/home/omk/Drive/notes.txt" ] && ok || bad "the Drive's files went into a plain folder"
  has "$TAB/home/omk/Documents/book.epub" "a book"
  has "$TAB/home/omk/.config/koreader/settings.reader.lua" "return {}"
  mk_tablet "$TAB" "$A1"; : >"$LOG"
  FAKE_NO_DRIVE=1 D restore first --host fake-full --only files --dry-run >"$OUT" 2>&1
  has "$OUT" "files: Drive: no drive on this tablet yet"

  CASE="bash $V: another adapter"
  mk_tablet "$TAB" "$A2"; : >"$LOG"
  D restore first --host fake-full --yes >"$OUT" 2>&1; is "$CASE: refused: exit" "$?" 4
  has "$OUT" "pairings are per adapter"
  [ ! -e "$TAB/var/lib/bluetooth/$A1" ] && [ ! -e "$TAB/var/lib/iwd/Test Net.psk" ] && ok || bad "wrote before the adapter refusal"
  lacks "$LOG" "systemctl"
  D restore first --host fake-full --yes --force-adapter --only bluetooth >"$OUT" 2>&1; is "$CASE: --force-adapter: exit" "$?" 0
  has "$TAB/var/lib/bluetooth/$A2/$D1/info" "Test Mouse"
  [ ! -e "$TAB/var/lib/bluetooth/$A1" ] && ok || bad "--force-adapter wrote under the saved adapter"
  rm -rf "$TAB/var/lib/bluetooth/$A2"
  D restore first --host fake-full --yes --force-adapter --only bluetooth >"$OUT" 2>&1; is "$CASE: no adapter on the tablet: exit" "$?" 4
  has "$OUT" "no Bluetooth adapter"

  CASE="bash $V: refusals"
  mk_tablet "$TAB" "$A1"; rm -rf "$TAB/usr/lib/omarkable/full"; mkdir -p "$TAB/home/root/omarkable/bin"
  printf '#!/bin/sh\n' >"$TAB/home/root/omarkable/bin/omk-chroot"; chmod 755 "$TAB/home/root/omarkable/bin/omk-chroot"
  D restore first --host fake-full --yes >"$OUT" 2>&1; is "$CASE: light mode: exit" "$?" 3
  has "$OUT" "full mode only"
  D save --host fake-full --name light >"$OUT" 2>&1; is "$CASE: light mode save: exit" "$?" 3
  [ ! -e "$S/light" ] && ok || bad "a refused save left a set"
  D save --host nohost --name nohost >"$OUT" 2>&1; is "$CASE: no tablet: exit" "$?" 3
  D restore missing-set --host fake-full --dry-run >"$OUT" 2>&1; is "$CASE: unknown set: exit" "$?" 1
  mkdir -p "$W/repo" && git -C "$W/repo" init -q
  env PATH="$BIN:$PATH" HOME="$W/home" OMK_DEVSTATE_DIR="$W/repo/devstate" FAKE_LOG="$LOG" FAKE_TABLET_ROOT="$TAB" \
    FAKE_TABLET_BIN="$TBIN" $B "$TOOL" save --host fake-full >"$OUT" 2>&1; is "$CASE: a store in a git repository: exit" "$?" 2
  has "$OUT" "inside a git repository"
  [ ! -e "$W/repo/devstate" ] && ok || bad "made a store inside a git repository"

  CASE="bash $V: save --from-root"
  mk_tablet "$W/root-$V" "$A1"; fill_tablet "$W/root-$V" "$A1"; : >"$LOG"
  D save --from-root "$W/root-$V" --name fromroot --only bluetooth,files,settings >"$OUT" 2>&1; is "$CASE: exit" "$?" 0
  lacks "$LOG" "ssh"
  has "$S/fromroot/manifest" "host from-root"
  has "$S/fromroot/index" "bluetooth device $A1 $D1 Test Mouse"
  secrets_absent "$OUT"

  CASE="bash $V: keys save"
  mk_tablet "$TAB" "$A1"; fill_tablet "$TAB" "$A1"; mk_khome "$KH"; : >"$LOG"
  DK save --host fake-full --name k1 --only keys >"$OUT" 2>&1; is "$CASE: exit" "$?" 0
  has "$KS/k1/manifest" "parts keys"
  is "$CASE: keys.list 0600" "$(mode_of "$KS/k1/keys.list")" -rw-------
  has "$KS/k1/index" "keys key ~/.ssh/id_ed25519.pub ED25519 256 $FPE"
  has "$KS/k1/index" "keys key ~/.ssh/id_rsa.pub RSA 2048 $FPR"
  before "$KS/k1/index" "id_ed25519.pub" "id_rsa.pub"
  # never all of ~/.ssh: an automation key and another key sitting beside them stay out
  lacks "$KS/k1/index" "deploy_ed25519"; lacks "$KS/k1/index" "id_ecdsa"; lacks "$KS/k1/keys.list" "$FPD"
  # fingerprints only: no key body, no comment, nothing of a private key, in the set or the output
  for f in "$KS/k1/keys.list" "$KS/k1/index" "$OUT"; do
    lacks "$f" "$(blob "$K/id_ed25519.pub")"; lacks "$f" "$(blob "$K/id_rsa.pub")"; lacks "$f" "devstate-test-"; lacks "$f" "PRIVATE"
  done
  lacks "$LOG" "installer"
  DK list >"$OUT" 2>&1
  has "$OUT" "keys: 2 key(s): ~/.ssh/id_ed25519.pub (ED25519, named in Forgot PIN?), ~/.ssh/id_rsa.pub (RSA 2048)"
  # in the default parts
  DK save --host fake-full --name k2 --only dev >"$OUT" 2>&1; is "$CASE: default save: exit" "$?" 0
  has "$KS/k2/manifest" "parts bluetooth wifi rmsync files keys"

  CASE="bash $V: keys list"
  OMK_DEVSTATE_KEYS="~/.ssh/deploy_ed25519.pub" DK save --host fake-full --name k3 --only keys >"$OUT" 2>&1; is "$CASE: exit" "$?" 0
  has "$KS/k3/index" "keys key ~/.ssh/deploy_ed25519.pub ED25519 256 $FPD"; lacks "$KS/k3/index" "id_ed25519.pub"
  OMK_DEVSTATE_KEYS="~/.ssh/id_ed25519" DK save --host fake-full --name k4 --only keys >"$OUT" 2>&1; is "$CASE: a private key file: exit" "$?" 2
  has "$OUT" "not a .pub file"; [ ! -e "$KS/k4" ] && ok || bad "a refused save left a set"
  OMK_DEVSTATE_KEYS="~/.ssh/*.pub" DK save --host fake-full --name k4 --only keys >"$OUT" 2>&1; is "$CASE: a pattern: exit" "$?" 2
  has "$OUT" "never a pattern"
  cp "$KH/.ssh/id_ecdsa" "$KH/.ssh/inside.pub"
  OMK_DEVSTATE_KEYS="~/.ssh/inside.pub" DK save --host fake-full --name k4 --only keys >"$OUT" 2>&1; is "$CASE: a private key in a .pub: exit" "$?" 2
  has "$OUT" "private key"; lacks "$OUT" "PRIVATE KEY-----"
  OMK_DEVSTATE_KEYS="~/.ssh/missing.pub" DK save --host fake-full --name k4 --only keys >"$OUT" 2>&1; is "$CASE: none there: exit" "$?" 1
  has "$OUT" "keys: none of the listed keys is on this computer"
  rm -f "$KH/.ssh/id_rsa.pub"
  DK save --host fake-full --name k5 --only keys >"$OUT" 2>&1; is "$CASE: no id_rsa.pub: exit" "$?" 0
  has "$KS/k5/index" "id_ed25519.pub"; lacks "$KS/k5/index" "id_rsa.pub"

  CASE="bash $V: keys restore"
  mk_tablet "$TAB" "$A1"; mk_khome "$KH"; : >"$LOG"
  DK restore k1 --host fake-full --dry-run >"$OUT" 2>&1; is "$CASE: dry run: exit" "$?" 0
  has "$OUT" "keys: would add ~/.ssh/id_ed25519.pub (ED25519 256 $FPE), named in the lock screen's Forgot PIN? help"
  has "$OUT" "keys: would add ~/.ssh/id_rsa.pub (RSA 2048 $FPR)"
  lacks "$LOG" "installer"
  DK restore k1 --host root@fake-full --yes >"$OUT" 2>&1; is "$CASE: exit" "$?" 0
  has "$LOG" "installer --add-key $KH/.ssh/id_ed25519.pub --host fake-full --yes"
  has "$LOG" "installer --add-key $KH/.ssh/id_rsa.pub --host fake-full"
  has "$LOG" "installer answer n"
  before "$LOG" "--add-key $KH/.ssh/id_ed25519.pub" "--add-key $KH/.ssh/id_rsa.pub"
  has "$TAB/root/.ssh/authorized_keys" "$(blob "$K/id_ed25519.pub")"; has "$TAB/root/.ssh/authorized_keys" "$(blob "$K/id_rsa.pub")"
  lacks "$TAB/root/.ssh/authorized_keys" "$(blob "$K/deploy_ed25519.pub")"; lacks "$TAB/root/.ssh/authorized_keys" "$(blob "$K/id_ecdsa.pub")"
  has "$TAB/var/lib/omarkable/state/install.env" "OMK_SSH_OWNER_KEY_HINT=~/.ssh/id_ed25519"
  has "$OUT" "devstate: keys: added ~/.ssh/id_rsa.pub (RSA 2048 $FPR)"
  has "$OUT" "devstate: restored: keys"
  # a key that changed since the save is not added; the others are, and the run fails
  cp "$K/deploy_ed25519.pub" "$KH/.ssh/id_rsa.pub"; mk_tablet "$TAB" "$A1"; : >"$LOG"
  DK restore k1 --host fake-full --yes >"$OUT" 2>&1; is "$CASE: a changed key: exit" "$?" 1
  has "$OUT" "keys: ~/.ssh/id_rsa.pub changed since the save"
  lacks "$LOG" "--add-key $KH/.ssh/id_rsa.pub"; has "$LOG" "--add-key $KH/.ssh/id_ed25519.pub"
  lacks "$TAB/root/.ssh/authorized_keys" "$(blob "$K/deploy_ed25519.pub")"
  # the installer failing on one key fails the part, the next key still goes
  mk_khome "$KH"; mk_tablet "$TAB" "$A1"; : >"$LOG"
  FAKE_INSTALLER_FAIL=id_ed25519.pub DK restore k1 --host fake-full --yes >"$OUT" 2>&1; is "$CASE: installer failed: exit" "$?" 1
  has "$OUT" "keys: adding ~/.ssh/id_ed25519.pub failed"; has "$LOG" "--add-key $KH/.ssh/id_rsa.pub"
  # a set saved before this part: this computer's list goes on (the owner's rule: his keys on every restore)
  mk_tablet "$TAB" "$A1"; fill_tablet "$TAB" "$A1"; : >"$LOG"
  DK save --host fake-full --name nokeys --only wifi >"$OUT" 2>&1
  DK restore nokeys --host fake-full --yes >"$OUT" 2>&1; is "$CASE: an older set: exit" "$?" 0
  has "$OUT" "keys: not in this set; this computer's list"
  has "$LOG" "--add-key $KH/.ssh/id_ed25519.pub"; has "$LOG" "--add-key $KH/.ssh/id_rsa.pub"
  # --only without keys leaves them alone
  : >"$LOG"; DK restore k2 --host fake-full --only wifi --yes >"$OUT" 2>&1
  lacks "$LOG" "installer"

  CASE="bash $V: Drive metadata"
  # what a Mac writes onto a drive it mounts: never saved, never restored, and a Drive with only that is empty
  mk_tablet "$TAB" "$A1"; fill_tablet "$TAB" "$A1"
  mkdir -p "$TAB/home/omk/Drive/.Spotlight-V100/Store-V2" "$TAB/home/omk/Drive/.fseventsd" "$TAB/home/omk/Drive/.Trashes" "$TAB/home/omk/Drive/sub"
  for f in .Spotlight-V100/Store-V2/store.db .fseventsd/fseventsd-uuid .Trashes/x .DS_Store ._notes.txt sub/.DS_Store sub/._a sub/a.txt; do
    printf 'x\n' >"$TAB/home/omk/Drive/$f"
  done
  D save --host fake-full --name meta --only files >"$OUT" 2>&1; is "$CASE: save: exit" "$?" 0
  tar -tzf "$S/meta/files.tgz" >"$W/meta.list"
  has "$W/meta.list" "home/omk/Drive/notes.txt"; has "$W/meta.list" "home/omk/Drive/sub/a.txt"
  for f in .Spotlight-V100 .fseventsd .Trashes .DS_Store ._notes.txt sub/._a; do lacks "$W/meta.list" "home/omk/Drive/$f"; done
  has "$S/meta/index" "files Drive 2"
  rm -rf "$TAB/home/omk/Drive/notes.txt" "$TAB/home/omk/Drive/sub"
  D save --host fake-full --name metaonly --only files >"$OUT" 2>&1; is "$CASE: save, only metadata: exit" "$?" 0
  tar -tzf "$S/metaonly/files.tgz" >"$W/meta.list"; lacks "$W/meta.list" "home/omk/Drive"
  has "$S/metaonly/index" "files Drive 0"
  # an older set that holds only metadata in its Drive: nothing to restore there, even without a drive
  mkdir -p "$W/old/home/omk/Drive/.Spotlight-V100" "$W/old/home/omk/Documents"
  printf 'x\n' >"$W/old/home/omk/Drive/.Spotlight-V100/store.db"; printf 'x\n' >"$W/old/home/omk/Drive/.DS_Store"
  printf 'doc\n' >"$W/old/home/omk/Documents/old.txt"
  cp -R "$S/metaonly" "$S/oldmeta"; (cd "$W/old" && COPYFILE_DISABLE=1 tar -czf "$S/oldmeta/files.tgz" home)
  mk_tablet "$TAB" "$A1"
  FAKE_NO_DRIVE=1 D restore oldmeta --host fake-full --only files --yes >"$OUT" 2>&1; is "$CASE: restore: exit" "$?" 0
  has "$OUT" "files: Drive: only macOS metadata in this set; nothing to restore there"
  lacks "$OUT" "FAILED"
  [ ! -e "$TAB/home/omk/Drive/.Spotlight-V100" ] && [ ! -e "$TAB/home/omk/Drive/.DS_Store" ] && ok || bad "metadata restored into the Drive"
  has "$TAB/home/omk/Documents/old.txt" "doc"
done

printf 'test-devstate: %s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" = 0 ]

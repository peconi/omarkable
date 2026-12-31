#!/usr/bin/env bash
# test-wvkbd-pkg.sh: off-device checks of omarkable's prebuilt wvkbd package
# (rootfs/bin/omarkable-wvkbd-pkg, rootfs/config/wvkbd-pkg.env, packages/wvkbd-omarkable, and the
# update path and base setup that run it).
#
#   bash device/tests/test-wvkbd-pkg.sh     -> "OK (N checks)"
#
# A fake root, a fake share (setup-chroot.sh's WVKBD_VER line, rootfs/wvkbd's layout files and
# patches) and fake wvkbd programs (scripts that print wvkbd's usage on -h and record their start),
# packed as the real package is laid out and pinned through file:// URLs:
# - an updated tablet with no keyboard programs -> the package installed (programs, patch list,
#   stamp, license, notice), no compiler; omarkable-osk then runs wvkbd-omarkable with --longpress
#   and the overlay; a second apply downloads nothing and changes nothing;
# - a download whose sha256 is not the pinned one, a package with another file, a program that is
#   not the pinned build, a program that does not run here -> refused, the keyboard left as it was;
# - an older build (another stamp) -> replaced, the old files kept; rollback puts them back and the
#   package stays off until enable; a moved pin -> the package installed before is replaced; a build
#   from source of the same sources -> left alone;
# - the package drops itself: another wvkbd version or other layout files -> nothing installed and
#   the cached package deleted;
# - the shipped pin agrees with the shipped sources, and the update path, the base setup and the
#   restart rules use it.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
TOOL=$REPO/rootfs/bin/omarkable-wvkbd-pkg
OSK=$REPO/rootfs/bin/omarkable-osk
N=0 FAILS=0
ok() { N=$((N + 1)); }
bad() { N=$((N + 1)); FAILS=$((FAILS + 1)); echo "FAIL: $*" >&2; }
check() { local what=$1; shift; if "$@"; then ok; else bad "$what"; fi; }
sha() { if command -v sha256sum >/dev/null 2>&1; then sha256sum < "$1" | cut -d' ' -f1; else shasum -a 256 < "$1" | cut -d' ' -f1; fi; }
shas() { if command -v sha256sum >/dev/null 2>&1; then sha256sum | cut -d' ' -f1; else shasum -a 256 | cut -d' ' -f1; fi; }

T=$(mktemp -d "${TMPDIR:-/tmp}/omk-wvkbd-test.XXXXXX")
trap 'rm -rf "$T"' EXIT
VER=$(sed -n 's/^WVKBD_VER=//p' "$REPO/rootfs/setup-chroot.sh")

# --- the fake share: the product's wvkbd sources ---
SH=$T/share
mkdir -p "$SH/config" "$SH/wvkbd"
cp -R "$REPO/rootfs/wvkbd/." "$SH/wvkbd/"
printf 'WVKBD_VER=%s\n' "$VER" > "$SH/setup-chroot.sh"
STAMP=$(cat "$SH/wvkbd/layout.omarkable.h" "$SH/wvkbd/keymap.omarkable.h" "$SH/wvkbd/config.omarkable.h" "$SH/wvkbd/patches/$VER"/*.patch | shas)
PLIST=$(for p in "$SH/wvkbd/patches/$VER"/*.patch; do [ -f "$p" ] && basename "$p" .patch; done)

# --- fake programs and packages ---
prog() {   # NAME TAG -> a fake wvkbd program on stdout
  printf '#!/usr/bin/env bash\n# %s %s\ncase ${1:-} in -h) echo "usage: wvkbd [-hov] --longpress MS"; exit 0 ;; esac\n' "$1" "$2"
  printf 'echo "%s $*" >> "$OSK_RAN"\n' "$1"
}
mkpkg() {   # FILE TAG [STAMP] [EXTRA-FILE] [BROKEN]: a package laid out as build-package.sh lays it out
  local d; d=$(mktemp -d "$T/pk.XXXXXX")
  mkdir -p "$d/usr/local/bin" "$d/usr/local/lib/omarkable" "$d/usr/local/share/licenses/wvkbd-omarkable"
  prog wvkbd-mobintl "$2" > "$d/usr/local/bin/wvkbd-mobintl"
  prog wvkbd-omarkable "$2" > "$d/usr/local/bin/wvkbd-omarkable"
  [ -z "${5:-}" ] || printf '#!/bin/sh\necho "cannot load libpango" >&2; exit 127\n' > "$d/usr/local/bin/wvkbd-omarkable"
  chmod 0755 "$d/usr/local/bin/"*
  printf '%s\n' "$PLIST" > "$d/usr/local/lib/omarkable/wvkbd-patches"
  printf '%s\n' "${3:-$STAMP}" > "$d/usr/local/lib/omarkable/wvkbd-omarkable.sha256"
  echo "GNU GENERAL PUBLIC LICENSE Version 3" > "$d/usr/local/share/licenses/wvkbd-omarkable/LICENSE"
  echo "wvkbd $VER with omarkable's patches; source: wvkbd-omarkable-source.tar.gz" > "$d/usr/local/share/licenses/wvkbd-omarkable/NOTICE"
  [ -z "${4:-}" ] || { mkdir -p "$d/$(dirname "$4")"; echo x > "$d/$4"; }
  (cd "$d" && tar -czf "$T/pkgs/$1" usr)
  cp "$d/usr/local/bin/wvkbd-mobintl" "$T/pkgs/$1.mobintl"; cp "$d/usr/local/bin/wvkbd-omarkable" "$T/pkgs/$1.omarkable"
  rm -rf "$d"
}
mkdir -p "$T/pkgs"
PF=wvkbd-omarkable-$VER-1-aarch64.tar.gz
mkpkg "$PF" good
mkpkg extra.tar.gz good "" usr/local/bin/evil
mkpkg broken.tar.gz good "" "" broken
mkpkg new.tar.gz rebuilt

pinfile() {   # PACKAGE-FILE-IN-pkgs [SHA-OVERRIDE] [BIN-SOURCE] -> $T/pin.env
  local f=$1 bins=${3:-$1}
  cat > "$T/pin.env" <<EOF
WVKBD_PKG_FOR=$VER
WVKBD_PKG_STAMP=$STAMP
WVKBD_PKG_VERSION=$VER-1
WVKBD_PKG_FILE=$PF
WVKBD_PKG_URL=file://$T/pkgs/$f
WVKBD_PKG_SHA256=${2:-$(sha "$T/pkgs/$f")}
WVKBD_PKG_MOBINTL_SHA256=$(sha "$T/pkgs/$bins.mobintl")
WVKBD_PKG_OMARKABLE_SHA256=$(sha "$T/pkgs/$bins.omarkable")
EOF
}
R=$T/root
fresh() { rm -rf "$R" "$T/state" "$T/log" "$T/ran"; mkdir -p "$R"; }
run() {   # omarkable-wvkbd-pkg ARGS in the fake root; stdout to $T/out, code to $RC
  OMK_SHARE=$SH OMK_WVKBD_PIN=$T/pin.env OMK_WVKBD_ROOT=$R OMK_WVKBD_STATE=$T/state \
    OMK_WVKBD_LOG=$T/log bash "$TOOL" "$@" > "$T/out" 2> "$T/err"
  RC=$?
}
st() { sed -n "s/^$1=//p" "$T/state/state" 2>/dev/null; }
B=$R/usr/local/bin
installed_good() {
  [ "$(sha "$B/wvkbd-mobintl")" = "$(sha "$T/pkgs/$PF.mobintl")" ] &&
    [ "$(sha "$B/wvkbd-omarkable")" = "$(sha "$T/pkgs/$PF.omarkable")" ] &&
    [ "$(cat "$R/usr/local/lib/omarkable/wvkbd-patches")" = "$PLIST" ] &&
    [ "$(cat "$R/usr/local/lib/omarkable/wvkbd-omarkable.sha256")" = "$STAMP" ] &&
    [ -x "$B/wvkbd-omarkable" ] && [ -f "$R/usr/local/share/licenses/wvkbd-omarkable/LICENSE" ] &&
    [ -f "$R/usr/local/share/licenses/wvkbd-omarkable/NOTICE" ]
}
no_leftovers() { [ -z "$(find "$R" "$T/state" -name '*.omk-new' -o -name '*.omk-old' -o -name 'new.*' -o -name '*.part' 2>/dev/null)" ]; }
osk() {   # omarkable-osk ARGS as the session runs it, the fake root's programs on PATH
  mkdir -p "$T/rt"
  printf 'OMK_FEAT_OSK_LAYOUT=on\nOMK_FEAT_OSK_LONGPRESS=on\nOMK_FEAT_OSK_OVERLAY=on\n' > "$T/session.conf"
  PATH="$B:$PATH" OMK_STATE_CONF=$T/session.conf OMK_SHARE=$SH XDG_RUNTIME_DIR=$T/rt OSK_RAN=$T/ran \
    OMK_WVKBD_PATCHES=$R/usr/local/lib/omarkable/wvkbd-patches bash "$OSK" "$@" > /dev/null 2>&1
}

# 1. an updated tablet with no keyboard programs (the 1.0.1205 update path): installed, no compiler
fresh; pinfile "$PF"
osk start; check "before: no keyboard program to start" [ ! -s "$T/ran" ]
run apply
check "missing: apply exits 0 (rc $RC: $(cat "$T/err"))" [ "$RC" = 0 ]
check "missing: the package's files installed" installed_good
check "missing: the changed programs printed for the restart" [ "$(cat "$T/out")" = "installed: usr/local/bin/wvkbd-mobintl
installed: usr/local/bin/wvkbd-omarkable" ]
if [ "$(st state)" = current ] && [ "$(st pkg_sha)" = "$(sha "$T/pkgs/$PF")" ]; then ok; else bad "missing: state current, package sha recorded"; fi
check "missing: the package is cached" [ -f "$T/state/$PF" ]
check "missing: no temp files left" no_leftovers
check "missing: the log says installed" grep -q "installed: wvkbd $VER-1" "$T/log"
osk start
check "after: osk-layout starts wvkbd-omarkable ($(cat "$T/ran" 2>/dev/null))" grep -q '^wvkbd-omarkable ' "$T/ran"
check "after: with the long press (patch list found)" grep -q -- '--longpress 300' "$T/ran"
check "after: the overlay switch acts (patch list names 0002)" grep -qx '0002-overlay-signals' "$R/usr/local/lib/omarkable/wvkbd-patches"
# 2. current: nothing downloaded, nothing changed
mv "$T/pkgs/$PF" "$T/pkgs/$PF.away"; rm -f "$T/state/$PF"
m1=$(ls -li "$B/wvkbd-omarkable")
run apply
check "current: exit 0" [ "$RC" = 0 ]
if [ ! -s "$T/out" ] && [ ! -f "$T/state/$PF" ]; then ok; else bad "current: nothing printed, nothing downloaded"; fi
check "current: the program untouched" [ "$(ls -li "$B/wvkbd-omarkable")" = "$m1" ]
check "current: state current" [ "$(st state)" = current ]
mv "$T/pkgs/$PF.away" "$T/pkgs/$PF"

# 3. refused: a sha256 that is not the pinned one, nothing installed
fresh; pinfile "$PF" 0000000000000000000000000000000000000000000000000000000000000000
run apply
check "bad sha: exit 4" [ "$RC" = 4 ]
if [ ! -e "$B/wvkbd-omarkable" ] && [ ! -e "$B/wvkbd-mobintl" ]; then ok; else bad "bad sha: nothing installed"; fi
check "bad sha: logged REFUSED" grep -q 'REFUSED .*sha256 is not the pinned' "$T/log"
if [ ! -e "$T/state/$PF" ] && no_leftovers; then ok; else bad "bad sha: no download left"; fi
# a package with another file in it
fresh; pinfile extra.tar.gz "" extra.tar.gz
run apply
if [ "$RC" = 4 ] && [ ! -e "$B/wvkbd-omarkable" ] && [ ! -e "$B/evil" ]; then ok; else bad "extra file: exit 4, nothing installed"; fi
check "extra file: logged" grep -q 'REFUSED .*not exactly' "$T/log"
# a package whose programs are not the pinned builds (the package sha fits, the program pins do not)
fresh; pinfile new.tar.gz "" "$PF"
run apply
if [ "$RC" = 4 ] && [ ! -e "$B/wvkbd-omarkable" ]; then ok; else bad "other programs: exit 4, nothing installed"; fi
check "other programs: logged" grep -q 'not the pinned builds' "$T/log"
# a program that does not run here (a library missing): the old keyboard stays
fresh; pinfile broken.tar.gz "" broken.tar.gz
mkdir -p "$B"; prog wvkbd-mobintl old > "$B/wvkbd-mobintl"; chmod 0755 "$B/wvkbd-mobintl"; o=$(sha "$B/wvkbd-mobintl")
run apply
check "does not run: exit 4" [ "$RC" = 4 ]
if [ "$(sha "$B/wvkbd-mobintl")" = "$o" ] && [ ! -e "$B/wvkbd-omarkable" ] && no_leftovers; then ok; else bad "does not run: the old program stays, nothing added"; fi
check "does not run: logged" grep -q 'does not run on this system' "$T/log"

# 4. an older build (other layout files): replaced, kept, rollback, enable
fresh; pinfile "$PF"
mkdir -p "$B" "$R/usr/local/lib/omarkable"
prog wvkbd-mobintl old > "$B/wvkbd-mobintl"; prog wvkbd-omarkable old > "$B/wvkbd-omarkable"; chmod 0755 "$B"/*
echo 0001-longpress > "$R/usr/local/lib/omarkable/wvkbd-patches"; echo oldstamp > "$R/usr/local/lib/omarkable/wvkbd-omarkable.sha256"
oo=$(sha "$B/wvkbd-omarkable")
run apply
if [ "$RC" = 0 ] && installed_good; then ok; else bad "older: exit 0, installed"; fi
if [ "$(sha "$T/state/prev/usr/local/bin/wvkbd-omarkable")" = "$oo" ] && [ "$(cat "$T/state/prev/usr/local/lib/omarkable/wvkbd-omarkable.sha256")" = oldstamp ]; then ok; else bad "older: the old files kept"; fi
run rollback
if [ "$RC" = 0 ] && [ "$(sha "$B/wvkbd-omarkable")" = "$oo" ] && [ "$(cat "$R/usr/local/lib/omarkable/wvkbd-omarkable.sha256")" = oldstamp ]; then ok; else bad "rollback: exit 0, the old files back"; fi
check "rollback: disabled" [ -e "$T/state/disabled" ]
run apply
if [ "$RC" = 0 ] && [ "$(sha "$B/wvkbd-omarkable")" = "$oo" ] && grep -q 'disabled' "$T/log"; then ok; else bad "disabled: apply leaves the old build"; fi
run enable; run apply
if [ "$RC" = 0 ] && installed_good; then ok; else bad "enable: the next apply installs again"; fi
fresh; pinfile "$PF"; run rollback
check "rollback with nothing kept: exit 4" [ "$RC" = 4 ]

# 5. the pin moved (a rebuilt package of the same sources): replaced; a build from source: left alone
fresh; pinfile "$PF"; run apply
pinfile new.tar.gz "" new.tar.gz
run apply
if [ "$RC" = 0 ] && [ "$(sha "$B/wvkbd-omarkable")" = "$(sha "$T/pkgs/new.tar.gz.omarkable")" ] && [ "$(st pkg_sha)" = "$(sha "$T/pkgs/new.tar.gz")" ]; then ok; else bad "moved pin: the new build installed"; fi
fresh; pinfile "$PF"
mkdir -p "$B" "$R/usr/local/lib/omarkable"
prog wvkbd-mobintl src > "$B/wvkbd-mobintl"; prog wvkbd-omarkable src > "$B/wvkbd-omarkable"; chmod 0755 "$B"/*
printf '%s\n' "$PLIST" > "$R/usr/local/lib/omarkable/wvkbd-patches"; echo "$STAMP" > "$R/usr/local/lib/omarkable/wvkbd-omarkable.sha256"
os=$(sha "$B/wvkbd-omarkable")
run apply
if [ "$RC" = 0 ] && [ "$(st state)" = local ] && [ "$(sha "$B/wvkbd-omarkable")" = "$os" ] && [ ! -f "$T/state/$PF" ]; then ok; else bad "from source, same sources: left alone"; fi

# 6. the package drops itself: another wvkbd version, or other layout files
fresh; pinfile "$PF"; mkdir -p "$T/state"; cp "$T/pkgs/$PF" "$T/state/$PF"
printf 'WVKBD_VER=9.9.9\n' > "$SH/setup-chroot.sh"
cp -R "$SH/wvkbd/patches/$VER" "$SH/wvkbd/patches/9.9.9"   # the same patches: only the version differs
run apply
if [ "$RC" = 0 ] && [ ! -e "$B/wvkbd-omarkable" ] && [ ! -e "$T/state/$PF" ] && [ "$(st state)" = stale ]; then ok; else bad "other wvkbd: nothing installed, cache deleted"; fi
printf 'WVKBD_VER=%s\n' "$VER" > "$SH/setup-chroot.sh"; rm -rf "$SH/wvkbd/patches/9.9.9"
fresh; pinfile "$PF"
echo '/* changed */' >> "$SH/wvkbd/layout.omarkable.h"
run apply
if [ "$RC" = 0 ] && [ ! -e "$B/wvkbd-omarkable" ] && [ "$(st state)" = stale ]; then ok; else bad "other layout files: nothing installed"; fi
cp "$REPO/rootfs/wvkbd/layout.omarkable.h" "$SH/wvkbd/layout.omarkable.h"

# 7. the shipped pin, the sources, the update path and the base setup
SPIN=$REPO/rootfs/config/wvkbd-pkg.env
pinv() { sed -n "s/^$1=//p" "$SPIN"; }
check "pin file shipped" [ -f "$SPIN" ]
check "pin: the wvkbd version is setup-chroot's" [ "$(pinv WVKBD_PKG_FOR)" = "$VER" ]
RSTAMP=$(cat "$REPO/rootfs/wvkbd/layout.omarkable.h" "$REPO/rootfs/wvkbd/keymap.omarkable.h" "$REPO/rootfs/wvkbd/config.omarkable.h" "$REPO/rootfs/wvkbd/patches/$VER"/*.patch | shas)
check "pin: the stamp is the shipped layout and patches' (a layout or patch change needs a new package: packages/wvkbd-omarkable/README.md)" [ "$(pinv WVKBD_PKG_STAMP)" = "$RSTAMP" ]
SSTAMP=$(S=$REPO/rootfs; eval "$(sed -n '/^wvkbd_layout_sha() {/,/^}/p' "$REPO/rootfs/setup-chroot.sh")"; S=$REPO/rootfs WVKBD_VER=$VER wvkbd_layout_sha)
check "the tool's stamp is setup-chroot's ($SSTAMP)" [ "$(OMK_SHARE=$REPO/rootfs bash "$TOOL" stamp)" = "$SSTAMP" ]
if [ "$(pinv WVKBD_PKG_FILE)" = "wvkbd-omarkable-$(pinv WVKBD_PKG_VERSION)-aarch64.tar.gz" ] && [ "$(pinv WVKBD_PKG_URL)" = "https://github.com/peconi/omarkable-kernel/releases/download/wvkbd-omarkable-$(pinv WVKBD_PKG_VERSION)/$(pinv WVKBD_PKG_FILE)" ]; then ok; else bad "pin: file name, version and URL agree"; fi
check "pin: three sha256 values" [ "$(grep -cE '^WVKBD_PKG_(SHA256|MOBINTL_SHA256|OMARKABLE_SHA256)=[0-9a-f]{64}$' "$SPIN")" = 3 ]
check "the update path applies it and catches its exit code" grep -q 'omarkable-wvkbd-pkg" apply > "\$CHANGED.wvkbd" || wvkbd_rc=\$?' "$REPO/device/omk-apply.sh"
check "the update path warns on its exit code" grep -q 'warning: omarkable-wvkbd-pkg apply' "$REPO/device/omk-apply.sh"
# step 3c as omk-apply.sh runs it (set -euo pipefail): a failing package tool never stops the update,
# and the programs it installed join the changed list
step3c=$(sed -n '/# --- 3c\./,/^  fi$/p' "$REPO/device/omk-apply.sh")
mkdir -p "$T/s3/bin"
for code in 4 0; do
  printf '#!/usr/bin/env bash\necho "installed: usr/local/bin/wvkbd-omarkable"\nexit %s\n' "$code" > "$T/s3/bin/omarkable-wvkbd-pkg"
  : > "$T/s3/changed"
  out=$(bash -c 'set -euo pipefail; S=$1 CHANGED=$2; log() { echo "LOG $*"; }; eval "$3"; echo AFTER' _ "$T/s3" "$T/s3/changed" "$step3c" 2>&1)
  if [ "$code" = 4 ]; then
    if [[ $out == *"LOG warning: omarkable-wvkbd-pkg apply: exit 4"*AFTER* ]]; then ok; else bad "step 3c: a tool exiting 4 stopped the update or was not logged ($out)"; fi
  else
    if [[ $out == AFTER ]] && grep -qx 'usr/local/bin/wvkbd-omarkable' "$T/s3/changed"; then ok; else bad "step 3c: exit 0 ($out, changed: $(cat "$T/s3/changed"))"; fi
  fi
done
printf 'usr/local/bin/wvkbd-omarkable\n' > "$T/changed"
check "a new keyboard program asks for a reload" [ "$(bash "$REPO/device/omk-apply.sh" _need full "$T/changed" 2>/dev/null)" = reload ]
check "the reload restarts the keyboard when its program changed" bash -c 'grep -A1 "usr/local/bin/wvkbd-. \"\$CHANGED\"; then" "$1" | grep -q "swaymsg exec .omarkable-osk restart."' _ "$REPO/device/omk-apply.sh"
check "setup-chroot tries the package before compiling" grep -q 'omarkable-wvkbd-pkg" apply' "$REPO/rootfs/setup-chroot.sh"
check "the build script is shipped" [ -f "$REPO/packages/wvkbd-omarkable/build-package.sh" ]

if [ "$FAILS" -gt 0 ]; then echo "FAILED ($FAILS of $N checks)"; exit 1; fi
echo "OK ($N checks)"

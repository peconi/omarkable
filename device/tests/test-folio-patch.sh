#!/usr/bin/env bash
# test-folio-patch.sh: off-device checks of omarkable's temporary Folio touch patch
# (rootfs/bin/omarkable-folio-patch, rootfs/config/folio-patch.env, packages/folio, the pacman hook
# rootfs/config/pacman/zz-omarkable-folio-patch.hook, and the update path that runs it).
#
#   bash device/tests/test-folio-patch.sh     -> "OK (N checks)"
#
# A fake root (usr/bin/folio, pacman's cache), a fake pacman (a one-line database; -U unpacks a fake
# package's usr/bin/folio and takes the version from its .PKGINFO) and file:// URLs for the pinned
# downloads:
# - the exact upstream build the patch is for -> patched, upstream's package and signature kept;
#   a second apply does nothing;
# - an unknown build (another version, or the right version with another binary) -> refused, logged,
#   nothing downloaded or installed;
# - a newer folio that already carries #660 -> nothing, touch_menu=yes; a newer one without it ->
#   dropped, the cached packages deleted; the pacman hook's re-check after such an upgrade;
# - a download whose sha256 is not the pinned one -> refused, nothing installed;
# - rollback puts upstream's package back and keeps the patch off until enable;
# - the shipped pin, PKGBUILD and patch agree, and the update path, the base setup and the default
#   apps installer run it without failing on it.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
TOOL=$REPO/rootfs/bin/omarkable-folio-patch
N=0 FAILS=0
ok() { N=$((N + 1)); }
bad() { N=$((N + 1)); FAILS=$((FAILS + 1)); echo "FAIL: $*" >&2; }
check() { local what=$1; shift; if "$@"; then ok; else bad "$what"; fi; }
sha() { if command -v sha256sum >/dev/null 2>&1; then sha256sum < "$1" | cut -d' ' -f1; else shasum -a 256 < "$1" | cut -d' ' -f1; fi; }

T=$(mktemp -d "${TMPDIR:-/tmp}/omk-folio-test.XXXXXX")
trap 'rm -rf "$T"' EXIT

# --- fakes ---
mkdir -p "$T/bin" "$T/pkgs"
cat > "$T/bin/pacman" <<'EOF'
#!/usr/bin/env bash
# fake pacman: $FAKE_DB holds "folio VERSION" (or nothing); -U FILE unpacks usr/bin/folio into $FAKE_ROOT
echo "$*" >> "$FAKE_CALLS"
case $1 in
  -Q) [ -s "$FAKE_DB" ] && cat "$FAKE_DB" || exit 1 ;;
  -U)
    [ "${FAKE_U_FAIL:-0}" = 1 ] && exit 1
    f=${!#}; d=$(mktemp -d); tar -xf "$f" -C "$d" || exit 1
    mkdir -p "$FAKE_ROOT/usr/bin"; cp "$d/usr/bin/folio" "$FAKE_ROOT/usr/bin/folio"
    echo "folio $(sed -n 's/^pkgver = //p' "$d/.PKGINFO")" > "$FAKE_DB"; rm -rf "$d"
    # the pacman hook, run inside this transaction as libalpm does (FAKE_HOOK: its command)
    [ -z "${FAKE_HOOK:-}" ] || $FAKE_HOOK ;;
  *) exit 1 ;;
esac
EOF
cat > "$T/bin/vercmp" <<'EOF'
#!/usr/bin/env python3
import re, sys
k = lambda v: [int(x) for x in re.split(r"[.-]", v) if x.isdigit()]
a, b = k(sys.argv[1]), k(sys.argv[2])
print((a > b) - (a < b))
EOF
chmod +x "$T/bin/pacman" "$T/bin/vercmp"

mkpkg() {   # NAME VERSION BINARY-CONTENT -> $T/pkgs/NAME
  local d; d=$(mktemp -d)
  mkdir -p "$d/usr/bin"; printf '%s' "$3" > "$d/usr/bin/folio"
  printf 'pkgname = folio\npkgver = %s\n' "$2" > "$d/.PKGINFO"
  (cd "$d" && tar -czf "$T/pkgs/$1" .PKGINFO usr); rm -rf "$d"
}
UP_BIN='ELF upstream folio 0.8.7 qrc:/FolioUI/FolderGrid.qml'
OUR_BIN='ELF folio 0.8.7 qrc:/FolioUI/FolderGrid.qml qrc:/FolioUI/MenuHandler.qml'
mkpkg folio-0.8.7-1-aarch64.pkg.tar.zst 0.8.7-1 "$UP_BIN"
printf 'upstream signature' > "$T/pkgs/folio-0.8.7-1-aarch64.pkg.tar.zst.sig"
mkpkg folio-0.8.7-1.1-aarch64.pkg.tar.zst 0.8.7-1.1 "$OUR_BIN"
printf '%s' "$UP_BIN" > "$T/up.bin"; printf '%s' "$OUR_BIN" > "$T/our.bin"

cat > "$T/pin.env" <<EOF
FOLIO_PATCH_FOR=0.8.7-1
FOLIO_PATCH_FOR_BIN_SHA256=$(sha "$T/up.bin")
FOLIO_PATCH_FOR_FILE=folio-0.8.7-1-aarch64.pkg.tar.zst
FOLIO_PATCH_FOR_URL=file://$T/pkgs/folio-0.8.7-1-aarch64.pkg.tar.zst
FOLIO_PATCH_FOR_PKG_SHA256=$(sha "$T/pkgs/folio-0.8.7-1-aarch64.pkg.tar.zst")
FOLIO_PATCH_FOR_SIG_SHA256=$(sha "$T/pkgs/folio-0.8.7-1-aarch64.pkg.tar.zst.sig")
FOLIO_PATCH_VERSION=0.8.7-1.1
FOLIO_PATCH_BIN_SHA256=$(sha "$T/our.bin")
FOLIO_PATCH_FILE=folio-0.8.7-1.1-aarch64.pkg.tar.zst
FOLIO_PATCH_URL=file://$T/pkgs/folio-0.8.7-1.1-aarch64.pkg.tar.zst
FOLIO_PATCH_SHA256=$(sha "$T/pkgs/folio-0.8.7-1.1-aarch64.pkg.tar.zst")
EOF

fresh() {   # VERSION BINARY-CONTENT: a new fake root with that folio installed
  R=$T/root.$((N + 0)).$RANDOM
  mkdir -p "$R/usr/bin" "$R/var/cache/pacman/pkg"
  printf '%s' "$2" > "$R/usr/bin/folio"
  export FAKE_ROOT=$R FAKE_DB=$R/db FAKE_CALLS=$R/calls
  if [ -n "$1" ]; then echo "folio $1" > "$FAKE_DB"; else : > "$FAKE_DB"; fi
  : > "$FAKE_CALLS"
}
run() {   # ARGS... -> $OUT, $RC
  OUT=$(PATH="$T/bin:$PATH" OMK_FOLIO_PIN=$T/pin.env OMK_FOLIO_ROOT=$R OMK_FOLIO_PACMAN=$T/bin/pacman \
    OMK_FOLIO_VERCMP=$T/bin/vercmp bash "$TOOL" "$@" 2>&1); RC=$?
}
state() { sed -n "s/^$1=//p" "$R/var/lib/omarkable/folio-patch/state" 2>/dev/null; }
installs() { grep -c '^-U' "$FAKE_CALLS"; }

[ -f "$TOOL" ] || { echo "FAIL: $TOOL missing" >&2; exit 1; }

# 1. the exact upstream build -> patched, upstream's package kept; again -> nothing
fresh 0.8.7-1 "$UP_BIN"
run apply
check "right build: exit 0 ($OUT)" [ "$RC" = 0 ]
check "right build: pacman -U of the rebuild" grep -q -- "-U --noconfirm $R/var/lib/omarkable/folio-patch/folio-0.8.7-1.1-aarch64.pkg.tar.zst" "$FAKE_CALLS"
check "right build: folio is now 0.8.7-1.1" grep -qx 'folio 0.8.7-1.1' "$FAKE_DB"
check "right build: state active" [ "$(state state)" = active ]
check "right build: touch_menu=yes" [ "$(state touch_menu)" = yes ]
check "right build: upstream's package kept" [ "$(sha "$R/var/lib/omarkable/folio-patch/orig/folio-0.8.7-1-aarch64.pkg.tar.zst")" = "$(sha "$T/pkgs/folio-0.8.7-1-aarch64.pkg.tar.zst")" ]
check "right build: upstream's signature kept" [ -f "$R/var/lib/omarkable/folio-patch/orig/folio-0.8.7-1-aarch64.pkg.tar.zst.sig" ]
check "right build: logged" grep -q 'patched: folio 0.8.7-1 -> 0.8.7-1.1' "$R/var/log/omarkable-folio-patch.log"
run apply
if [ "$RC" = 0 ] && [ "$(installs)" = 1 ]; then ok; else bad "second apply: exit 0, no second install"; fi
check "second apply: says active" grep -q 'active' <<< "$OUT"

# 1b. upstream's package already in pacman's cache: kept from there (no download needed)
fresh 0.8.7-1 "$UP_BIN"
cp "$T/pkgs/folio-0.8.7-1-aarch64.pkg.tar.zst" "$T/pkgs/folio-0.8.7-1-aarch64.pkg.tar.zst.sig" "$R/var/cache/pacman/pkg/"
sed 's|^FOLIO_PATCH_FOR_URL=.*|FOLIO_PATCH_FOR_URL=file:///nonexistent/folio.pkg|' "$T/pin.env" > "$T/pin-cache.env"
OUT=$(PATH="$T/bin:$PATH" OMK_FOLIO_PIN=$T/pin-cache.env OMK_FOLIO_ROOT=$R OMK_FOLIO_PACMAN=$T/bin/pacman OMK_FOLIO_VERCMP=$T/bin/vercmp bash "$TOOL" apply 2>&1); RC=$?
if [ "$RC" = 0 ] && grep -qx 'folio 0.8.7-1.1' "$FAKE_DB"; then ok; else bad "cached original: patched without downloading it ($OUT)"; fi

# 2. unknown builds -> refused and logged, nothing fetched or installed
fresh 0.8.6-1 "ELF folio 0.8.6"
run apply
check "older version: refused (exit 3)" [ "$RC" = 3 ]
check "older version: REFUSED logged" grep -q 'REFUSED: folio 0.8.6-1' "$R/var/log/omarkable-folio-patch.log"
check "older version: no install" [ "$(installs)" = 0 ]
check "older version: nothing downloaded" [ ! -e "$R/var/lib/omarkable/folio-patch/folio-0.8.7-1.1-aarch64.pkg.tar.zst" ]
check "older version: touch_menu=no" [ "$(state touch_menu)" = no ]
fresh 0.8.7-1 "ELF a locally rebuilt folio 0.8.7"
run apply
if [ "$RC" = 3 ] && [ "$(installs)" = 0 ]; then ok; else bad "right version, other binary: refused (exit 3)"; fi
fresh 0.8.7-1.1 "ELF someone else's 0.8.7-1.1"
run apply
if [ "$RC" = 3 ] && [ "$(installs)" = 0 ]; then ok; else bad "patch's version, other binary: refused (exit 3)"; fi

# 3. a newer upstream build with #660 -> nothing, touch_menu=yes
fresh 0.8.8-1 "ELF folio 0.8.8 qrc:/FolioUI/MenuHandler.qml"
mkdir -p "$R/var/lib/omarkable/folio-patch/orig"; : > "$R/var/lib/omarkable/folio-patch/orig/old.pkg"
run apply
if [ "$RC" = 0 ] && [ "$(installs)" = 0 ]; then ok; else bad "fixed upstream: exit 0, no install"; fi
if [ "$(state state)" = fixed ] && [ "$(state touch_menu)" = yes ]; then ok; else bad "fixed upstream: state fixed, touch_menu=yes"; fi
check "fixed upstream: kept packages deleted" [ ! -e "$R/var/lib/omarkable/folio-patch/orig" ]
# the same version string as upstream's but already fixed (a rebuilt 0.8.7-1 with the change)
fresh 0.8.7-2 "ELF folio 0.8.7-2 MenuHandler"
run apply
if [ "$RC" = 0 ] && [ "$(state state)" = fixed ]; then ok; else bad "0.8.7-2 with the fix: fixed"; fi

# 4. a newer upstream build without #660 -> dropped (never patched over)
fresh 0.8.8-1 "ELF folio 0.8.8"
run apply
if [ "$RC" = 0 ] && [ "$(installs)" = 0 ]; then ok; else bad "newer, no fix: exit 0, no install"; fi
if [ "$(state state)" = dropped ] && [ "$(state touch_menu)" = no ]; then ok; else bad "newer, no fix: dropped, touch_menu=no"; fi
check "newer, no fix: logged" grep -q 'newer than 0.8.7-1' "$R/var/log/omarkable-folio-patch.log"

# 5. downloads that are not the pinned files -> refused, nothing installed
fresh 0.8.7-1 "$UP_BIN"
sed "s|^FOLIO_PATCH_SHA256=.*|FOLIO_PATCH_SHA256=$(printf '0%.0s' $(seq 64))|" "$T/pin.env" > "$T/pin-badsha.env"
OUT=$(PATH="$T/bin:$PATH" OMK_FOLIO_PIN=$T/pin-badsha.env OMK_FOLIO_ROOT=$R OMK_FOLIO_PACMAN=$T/bin/pacman OMK_FOLIO_VERCMP=$T/bin/vercmp bash "$TOOL" apply 2>&1); RC=$?
if [ "$RC" = 4 ] && [ "$(installs)" = 0 ]; then ok; else bad "bad rebuild sha256: exit 4, no install"; fi
check "bad rebuild sha256: no file left" [ -z "$(ls "$R/var/lib/omarkable/folio-patch/" | grep 1.1)" ]
check "bad rebuild sha256: folio unchanged" grep -qx 'folio 0.8.7-1' "$FAKE_DB"
fresh 0.8.7-1 "$UP_BIN"
sed "s|^FOLIO_PATCH_FOR_URL=.*|FOLIO_PATCH_FOR_URL=file:///nonexistent/x.pkg|" "$T/pin.env" > "$T/pin-noorig.env"
OUT=$(PATH="$T/bin:$PATH" OMK_FOLIO_PIN=$T/pin-noorig.env OMK_FOLIO_ROOT=$R OMK_FOLIO_PACMAN=$T/bin/pacman OMK_FOLIO_VERCMP=$T/bin/vercmp bash "$TOOL" apply 2>&1); RC=$?
if [ "$RC" = 4 ] && [ "$(installs)" = 0 ]; then ok; else bad "no original for rollback: not patched (exit 4)"; fi
fresh 0.8.7-1 "$UP_BIN"
export FAKE_U_FAIL=1; run apply; unset FAKE_U_FAIL
if [ "$RC" = 4 ] && [ "$(state state)" = patchable ]; then ok; else bad "pacman -U fails: exit 4, state stays patchable"; fi

# 6. rollback, the patch stays off, enable brings it back
fresh 0.8.7-1 "$UP_BIN"
run apply
run rollback
check "rollback: exit 0 ($OUT)" [ "$RC" = 0 ]
if grep -qx 'folio 0.8.7-1' "$FAKE_DB" && [ "$(sha "$R/usr/bin/folio")" = "$(sha "$T/up.bin")" ]; then ok; else bad "rollback: upstream's 0.8.7-1 back"; fi
check "rollback: touch_menu=no" [ "$(state touch_menu)" = no ]
run apply
if [ "$RC" = 0 ] && [ "$(installs)" = 2 ] && grep -qx 'folio 0.8.7-1' "$FAKE_DB"; then ok; else bad "after rollback: apply leaves upstream's build"; fi
run enable
run apply
if [ "$RC" = 0 ] && grep -qx 'folio 0.8.7-1.1' "$FAKE_DB"; then ok; else bad "enable + apply: patched again"; fi

# 7. the pacman hook's re-check after an upgrade never installs anything
fresh 0.8.7-1 "$UP_BIN"
run apply
echo "folio 0.8.8-1" > "$FAKE_DB"; printf 'ELF folio 0.8.8' > "$R/usr/bin/folio"
run hook
if [ "$RC" = 0 ] && [ "$(state state)" = dropped ]; then ok; else bad "hook after upgrade: exit 0, dropped"; fi
check "hook after upgrade: no install" [ "$(installs)" = 1 ]
if [ ! -e "$R/var/lib/omarkable/folio-patch/folio-0.8.7-1.1-aarch64.pkg.tar.zst" ] && [ ! -e "$R/var/lib/omarkable/folio-patch/orig" ]; then ok; else bad "hook after upgrade: cached packages deleted"; fi
echo "folio 0.8.7-1" > "$FAKE_DB"; printf '%s' "$UP_BIN" > "$R/usr/bin/folio"
run hook
if grep -q 're-applies' <<< "$OUT" && [ "$(installs)" = 1 ]; then ok; else bad "hook after a reinstall of upstream's 0.8.7-1: says the next update re-applies, installs nothing"; fi
fresh "" ""
rm -f "$R/usr/bin/folio"
run apply
if [ "$RC" = 0 ] && [ "$(installs)" = 0 ] && [ "$(state state)" = none ]; then ok; else bad "folio not installed: exit 0, nothing"; fi

# 7b. the signature is a bonus: upstream's package kept is enough (the pin's sha256 vouches for it, and
# pacman takes a local package without one: LocalFileSigLevel = Optional)
fresh 0.8.7-1 "$UP_BIN"
cp "$T/pkgs/folio-0.8.7-1-aarch64.pkg.tar.zst" "$R/var/cache/pacman/pkg/"
runc() { OUT=$(PATH="$T/bin:$PATH" OMK_FOLIO_PIN=$T/pin-cache.env OMK_FOLIO_ROOT=$R OMK_FOLIO_PACMAN=$T/bin/pacman OMK_FOLIO_VERCMP=$T/bin/vercmp bash "$TOOL" "$@" 2>&1); RC=$?; }
runc apply
if [ "$RC" = 0 ] && grep -qx 'folio 0.8.7-1.1' "$FAKE_DB"; then ok; else bad "no signature to keep (not cached, offline): patched anyway ($OUT)"; fi
check "no signature: upstream's package kept" [ "$(sha "$R/var/lib/omarkable/folio-patch/orig/folio-0.8.7-1-aarch64.pkg.tar.zst")" = "$(sha "$T/pkgs/folio-0.8.7-1-aarch64.pkg.tar.zst")" ]
check "no signature: logged" grep -q 'signature' "$R/var/log/omarkable-folio-patch.log"
runc rollback
if [ "$RC" = 0 ] && grep -qx 'folio 0.8.7-1' "$FAKE_DB"; then ok; else bad "no signature: rollback puts upstream's package back ($OUT)"; fi

# 7c. one run at a time: apply waits for another run's lock (and gives up after OMK_FOLIO_LOCK_WAIT
# seconds); the hook, run by the pacman inside an apply, never waits: that apply records the state
if command -v flock >/dev/null 2>&1; then
  fresh 0.8.7-1 "$UP_BIN"
  L=$R/var/lib/omarkable/folio-patch/lock; mkdir -p "${L%/*}"; rm -f "$T/held"
  bash -c 'exec 9> "$1" && flock 9 && : > "$2" && exec sleep 30' _ "$L" "$T/held" & holder=$!
  for _ in $(seq 50); do [ -e "$T/held" ] && break; sleep 0.1; done
  export OMK_FOLIO_LOCK_WAIT=1
  run apply
  if [ "$RC" = 4 ] && [ "$(installs)" = 0 ]; then ok; else bad "another run holds the lock: apply gives up (exit 4), installs nothing ($RC $OUT)"; fi
  check "another run holds the lock: logged" grep -q 'another omarkable-folio-patch is running' "$R/var/log/omarkable-folio-patch.log"
  printf 'state=active\ntouch_menu=yes\ntime=the other run\n' > "$R/var/lib/omarkable/folio-patch/state"
  run hook
  if [ "$RC" = 0 ] && [ "$(state time)" = "the other run" ]; then ok; else bad "hook while another run holds the lock: exit 0, the state left to that run ($RC $OUT)"; fi
  kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
  # the hook inside apply's own pacman -U: no wait on apply's lock, and apply records the state
  fresh 0.8.7-1 "$UP_BIN"
  export FAKE_HOOK="bash $TOOL hook" OMK_FOLIO_LOCK_WAIT=5
  t0=$SECONDS; run apply; took=$((SECONDS - t0))
  unset FAKE_HOOK OMK_FOLIO_LOCK_WAIT
  if [ "$RC" = 0 ] && [ "$took" -lt 4 ] && [ "$(state state)" = active ] && grep -q 'its pacman runs this hook' "$R/var/log/omarkable-folio-patch.log"; then ok
  else bad "the hook inside apply's pacman: skipped at once, apply records active ($RC, ${took}s, $OUT)"; fi
  run apply
  unset OMK_FOLIO_LOCK_WAIT
  if [ "$RC" = 0 ] && grep -qx 'folio 0.8.7-1.1' "$FAKE_DB"; then ok; else bad "lock released: apply patches ($OUT)"; fi
else
  echo "SKIP: no flock here, the lock checks did not run" >&2
fi

# 7d. the state file goes through a unique temp file (a leftover state.new is no obstacle); a state
# directory that cannot be made is said, never ignored
fresh 0.8.7-1 "$UP_BIN"
mkdir -p "$R/var/lib/omarkable/folio-patch/state.new"
run apply
if [ "$RC" = 0 ] && [ "$(state state)" = active ]; then ok; else bad "a leftover state.new: the state is still written ($OUT)"; fi
check "no temp state file left" [ -z "$(ls -A "$R/var/lib/omarkable/folio-patch" | grep '^\.state\.')" ]
fresh 0.8.7-1 "$UP_BIN"
: > "$T/notadir"
runs() { OUT=$(PATH="$T/bin:$PATH" OMK_FOLIO_STATE=$T/notadir/x OMK_FOLIO_PIN=$T/pin.env OMK_FOLIO_ROOT=$R OMK_FOLIO_PACMAN=$T/bin/pacman OMK_FOLIO_VERCMP=$T/bin/vercmp bash "$TOOL" "$@" 2>&1); RC=$?; }
runs apply
if [ "$RC" = 4 ] && [ "$(installs)" = 0 ] && grep -q 'cannot create the state directory' <<< "$OUT"; then ok; else bad "no state directory: apply says so, exit 4, installs nothing ($RC $OUT)"; fi
runs hook
if [ "$RC" = 0 ] && grep -q 'cannot create the state directory' <<< "$OUT"; then ok; else bad "no state directory: the hook says so, exit 0 ($RC $OUT)"; fi

# 8. what ships
PIN=$REPO/rootfs/config/folio-patch.env
pinv() { sed -n "s/^$1=//p" "$PIN"; }
for k in FOLIO_PATCH_FOR FOLIO_PATCH_FOR_BIN_SHA256 FOLIO_PATCH_FOR_FILE FOLIO_PATCH_FOR_URL FOLIO_PATCH_FOR_PKG_SHA256 \
  FOLIO_PATCH_FOR_SIG_SHA256 FOLIO_PATCH_VERSION FOLIO_PATCH_BIN_SHA256 FOLIO_PATCH_FILE FOLIO_PATCH_URL FOLIO_PATCH_SHA256; do
  check "pin has $k" [ -n "$(pinv "$k")" ]
done
for k in FOLIO_PATCH_FOR_BIN_SHA256 FOLIO_PATCH_FOR_PKG_SHA256 FOLIO_PATCH_FOR_SIG_SHA256 FOLIO_PATCH_BIN_SHA256 FOLIO_PATCH_SHA256; do
  check "pin $k is a sha256" grep -Eqx '[0-9a-f]{64}' <<< "$(pinv "$k")"
done
PKB=$REPO/packages/folio/PKGBUILD
check "PKGBUILD version = the pin's patch version" [ "$(sed -n 's/^pkgver=//p' "$PKB")-$(sed -n 's/^pkgrel=//p' "$PKB")" = "$(pinv FOLIO_PATCH_VERSION)" ]
check "PKGBUILD's patch sha256 = the patch file's" grep -q "'$(sha "$REPO/packages/folio/folio-pr660-2cc2f9d.patch")'" "$PKB"
check "the patch is omacom/folio#660's MenuHandler" grep -q '^+++ b/src/MenuHandler.qml' "$REPO/packages/folio/folio-pr660-2cc2f9d.patch"
check "the rebuild sorts after the build it replaces" [ "$("$T/bin/vercmp" "$(pinv FOLIO_PATCH_VERSION)" "$(pinv FOLIO_PATCH_FOR)")" = 1 ]
check "the rebuild's file name carries its version" grep -q -- "-$(pinv FOLIO_PATCH_VERSION)-aarch64.pkg.tar.zst$" <<< "$(pinv FOLIO_PATCH_FILE)"
check "the rebuild comes from a GitHub release" grep -q '^https://github.com/[^/]*/[^/]*/releases/download/' <<< "$(pinv FOLIO_PATCH_URL)"
check "upstream's package comes from Omarchy's own repository" grep -q '^https://pkgs.omarchy.org/' <<< "$(pinv FOLIO_PATCH_FOR_URL)"
HOOK=$REPO/rootfs/config/pacman/zz-omarkable-folio-patch.hook
check "pacman hook: on folio" grep -qx 'Target = folio' "$HOOK"
check "pacman hook: install, upgrade and remove" [ "$(grep -c '^Operation = \(Install\|Upgrade\|Remove\)$' "$HOOK")" = 3 ]
if grep -q 'When = PostTransaction' "$HOOK" && grep -q 'omarkable-folio-patch.* hook; exit 0' "$HOOK"; then ok; else bad "pacman hook: after the transaction, the hook mode, never fails"; fi
# the hook's Exec as libalpm runs it: split into words (quotes group, nothing expands: no shell) and
# executed, here with the tool's path in the share swapped for the repo's and the fake root
fresh 0.8.7-1 "$UP_BIN"
run apply
echo "folio 0.8.8-1" > "$FAKE_DB"; printf 'ELF folio 0.8.8' > "$R/usr/bin/folio"
PATH="$T/bin:$PATH" OMK_FOLIO_PIN=$T/pin.env OMK_FOLIO_ROOT=$R OMK_FOLIO_PACMAN=$T/bin/pacman OMK_FOLIO_VERCMP=$T/bin/vercmp \
  python3 - "$(sed -n 's/^Exec = //p' "$HOOK")" "$TOOL" <<'PY' >/dev/null 2>&1
import os, shlex, subprocess, sys
argv = [a.replace("/usr/local/share/omarkable/bin/omarkable-folio-patch", sys.argv[2]) for a in shlex.split(sys.argv[1])]
if not os.path.exists(argv[0]):   # macOS has /bin/sh, not /usr/bin/sh
    argv[0] = os.path.basename(argv[0])
sys.exit(subprocess.call(argv))
PY
if [ "$(state state)" = dropped ] && [ "$(state touch_menu)" = no ]; then ok; else bad "pacman hook's Exec runs the hook mode: dropped after an upgrade"; fi
check "setup-chroot installs the pacman hook" grep -q 'zz-omarkable-folio-patch.hook" /etc/pacman.d/hooks/zz-omarkable-folio-patch.hook' "$REPO/rootfs/setup-chroot.sh"
check "the update path applies it and only warns" grep -q 'omarkable-folio-patch" apply.*|| log "warning' "$REPO/device/omk-apply.sh"
check "the default apps installer applies it after installing folio" grep -q 'omarkable-folio-patch" apply' "$REPO/apps/defaults/install.sh"
check "pacman -U goes past Omarchy's direct-pacman guard" grep -q 'OMARCHY_ALLOW_DIRECT_PACMAN=1' "$TOOL"
check "no IgnorePkg anywhere for folio" sh -c "! grep -rn 'IgnorePkg.*folio' '$REPO/rootfs' '$REPO/full' '$REPO/device' 2>/dev/null | grep -v '/tests/' | grep -q ."

if [ "$FAILS" = 0 ]; then echo "OK ($N checks)"; else echo "FAILED: $FAILS of $N checks" >&2; exit 1; fi

#!/usr/bin/env bash
# tools/tests/test-version.sh: omarkable's version, vTRAIN.N-SHA7, from the checkout to the tablet.
# Runs on the Mac and on Linux (bash 3.2 or later), no tablet needed:
#   1. tools/version.sh in scratch git repositories: the format, --train/--n/--sha/--id/--json,
#      -dirty for changed tracked files (untracked ones do not count), --strict, --write, a copy
#      without .git (reads VERSION), a copy inside another checkout (never that one's history)
#   2. this checkout: the version matches TRAIN, git rev-list --count HEAD and the short hash
#   3. omarkable-version (rootfs/bin, POSIX sh) on a fake root: every field, the os-release it writes
#      (VERSION, VERSION_ID, BUILD_ID, PRETTY_NAME), a link replaced and not written through, the
#      reMarkable OS's own file refused, no VERSION file
#   4. the carriers: the payload lists VERSION and its manifest covers it (host/), the dev loop
#      stages it (device/omk-sync.sh), install-light.sh copies it into the root, setup and the
#      pacman hook write os-release through omarkable-version, the full-mode install marker
#      records it, `omarkable --version` on the stock side reads it
# Exit 0 when every check passed.
set -u
REPO=$(cd "$(dirname "$0")/../.." && pwd -P)
T=$(mktemp -d "${TMPDIR:-/tmp}/omk-version-test.XXXXXX")
T=$(cd "$T" && pwd -P)
trap 'rm -rf "$T"' EXIT
pass=0 fail=0
ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; [ $# -gt 1 ] && printf '     %s\n' "$2"; }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got [$2], want [$3]"; fi; }
has() { if grep -q -- "$2" "$3" 2>/dev/null; then ok "$1"; else bad "$1" "no '$2' in ${3#"$REPO"/}"; fi; }
G() { git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"; }

[ -f "$REPO/tools/version.sh" ] || { bad "tools/version.sh exists"; echo "$pass passed, $fail failed"; exit 1; }
eq "TRAIN is the owner's 1.0" "$(cat "$REPO/TRAIN" 2>/dev/null)" "1.0"

# --- 1. tools/version.sh in scratch repositories ---
if command -v git >/dev/null 2>&1; then
  R=$T/repo
  mkdir -p "$R/tools"
  cp "$REPO/tools/version.sh" "$R/tools/"
  echo 1.0 > "$R/TRAIN"
  G -C "$R" init -q
  for i in 1 2 3; do echo "$i" > "$R/f"; G -C "$R" add -A; G -C "$R" commit -q -m "c$i"; done
  sha=$(G -C "$R" rev-parse --short=7 HEAD)
  V() { bash "$R/tools/version.sh" "$@"; }
  eq "version" "$(V)" "v1.0.3-$sha"
  eq "--train" "$(V --train)" "1.0"
  eq "--n is the commit count" "$(V --n)" "3"
  eq "--sha" "$(V --sha)" "$sha"
  eq "--id (os-release VERSION_ID)" "$(V --id)" "1.0.3"
  eq "--json" "$(V --json)" "{\"version\":\"v1.0.3-$sha\",\"train\":\"1.0\",\"n\":3,\"sha\":\"$sha\",\"id\":\"1.0.3\",\"dirty\":false}"
  if command -v python3 >/dev/null 2>&1; then
    eq "--json parses" "$(V --json | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d["n"], d["dirty"])')" "3 False"
  fi
  echo new > "$R/untracked"
  eq "an untracked file is not dirty" "$(V)" "v1.0.3-$sha"
  echo changed > "$R/f"
  eq "a changed tracked file marks -dirty" "$(V)" "v1.0.3-$sha-dirty"
  eq "--json says dirty" "$(V --json | sed 's/.*"dirty":\([a-z]*\).*/\1/')" "true"
  V --strict > "$T/strict.out" 2>&1; rc=$?
  if [ "$rc" = 1 ] && grep -q 'uncommitted changes' "$T/strict.out"; then ok "--strict refuses a dirty tree"; else bad "--strict on a dirty tree (rc=$rc)" "$(cat "$T/strict.out")"; fi
  G -C "$R" checkout -q -- f
  eq "--strict on a clean tree" "$(V --strict)" "v1.0.3-$sha"
  eq "--write prints the version" "$(V --write "$T/VERSION")" "v1.0.3-$sha"
  eq "--write writes one line" "$(cat "$T/VERSION")" "v1.0.3-$sha"
  echo 300 > "$R/NBASE"
  eq "NBASE is added to the commit count" "$(V --n)" "303"
  echo x3 > "$R/NBASE"
  V > "$T/nbase.out" 2>&1; rc=$?
  if [ "$rc" != 0 ] && grep -q "NBASE" "$T/nbase.out"; then ok "a bad NBASE is refused"; else bad "a bad NBASE (rc=$rc)"; fi
  rm -f "$R/NBASE"
  touch -t 202001010000 "$T/VERSION"; V --write "$T/VERSION" >/dev/null
  if [ -z "$(find "$T/VERSION" -newer "$R/f" 2>/dev/null)" ]; then ok "--write leaves an unchanged file alone"; else bad "--write rewrote an unchanged file"; fi
  echo 1.1 > "$R/TRAIN"; G -C "$R" commit -q -am train
  eq "a new train (owner's word) keeps counting" "$(V)" "v1.1.4-$(G -C "$R" rev-parse --short=7 HEAD)"
  echo nonsense > "$R/TRAIN"; G -C "$R" commit -q -am bad
  V > /dev/null 2>&1; eq "a TRAIN that is not MAJOR.MINOR fails" "$?" "1"
  # A copy without .git: its VERSION file, nothing from the checkout around it.
  C=$R/release
  mkdir -p "$C/tools"; cp "$REPO/tools/version.sh" "$C/tools/"; echo 1.0 > "$C/TRAIN"
  bash "$C/tools/version.sh" > "$T/nover.out" 2>&1; rc=$?
  if [ "$rc" = 1 ] && grep -q 'no VERSION file' "$T/nover.out"; then ok "a copy inside another checkout never uses that checkout's history"; else bad "copy without .git or VERSION (rc=$rc)" "$(cat "$T/nover.out")"; fi
  echo v1.0.612-3eae645 > "$C/VERSION"
  eq "a release copy reads its VERSION" "$(bash "$C/tools/version.sh")" "v1.0.612-3eae645"
  eq "a release copy: --n" "$(bash "$C/tools/version.sh" --n)" "612"
  eq "a release copy: --id" "$(bash "$C/tools/version.sh" --id)" "1.0.612"
  echo v1.0.612-3eae645-dirty > "$C/VERSION"
  bash "$C/tools/version.sh" --strict > /dev/null 2>&1; eq "a release copy of a dirty build: --strict refuses" "$?" "1"
  echo garbage > "$C/VERSION"
  bash "$C/tools/version.sh" > /dev/null 2>&1; eq "a VERSION that is not a version fails" "$?" "1"
  bash "$R/tools/version.sh" --bogus > /dev/null 2>&1; eq "an unknown option is a usage error" "$?" "2"
else
  echo "skip scratch-repository checks (no git)"
fi

# --- 2. this checkout ---
if command -v git >/dev/null 2>&1 && [ -e "$REPO/.git" ]; then
  v=$(bash "$REPO/tools/version.sh")
  want="v$(cat "$REPO/TRAIN").$(git -C "$REPO" rev-list --count HEAD)-$(git -C "$REPO" rev-parse --short=7 HEAD)"
  case $v in "$want" | "$want-dirty") ok "this checkout is $v" ;; *) bad "this checkout's version" "got [$v], want [$want]" ;; esac
fi

# --- 3. omarkable-version on a fake root ---
OV=$REPO/rootfs/bin/omarkable-version
F=$T/root
mkdir -p "$F/usr/local/share/omarkable" "$F/etc" "$F/usr/lib"
cp "$REPO/rootfs/os-release" "$F/usr/local/share/omarkable/os-release"
ov() { sh "$OV" --root "$F" "$@"; }
ov > "$T/none.out" 2>/dev/null; rc=$?
eq "no VERSION file: exit 1" "$rc" "1"
eq "no VERSION file: says unknown" "$(cat "$T/none.out")" "unknown"
eq "no VERSION file: os-release is rootfs/os-release" "$(ov --os-release)" "$(cat "$REPO/rootfs/os-release")"
echo v1.0.612-3eae645 > "$F/usr/local/share/omarkable/VERSION"
eq "omarkable-version" "$(ov)" "v1.0.612-3eae645"
eq "--pretty is the short display: omarkable and the build number, no hash" "$(ov --pretty)" "omarkable 1.0.612"
eq "--long keeps the whole version with its hash" "$(ov --long)" "omarkable v1.0.612-3eae645"
eq "omarkable version: the short display" "$(sh "$REPO/rootfs/bin/omarkable" version --root "$F")" "omarkable 1.0.612"
eq "omarkable version --long: the whole version" "$(sh "$REPO/rootfs/bin/omarkable" version --long --root "$F")" "omarkable v1.0.612-3eae645"
eq "omarkable --version: the short display" "$(sh "$REPO/rootfs/bin/omarkable" --version --root "$F")" "omarkable 1.0.612"
eq "--train" "$(ov --train)" "1.0"
eq "--n" "$(ov --n)" "612"
eq "--sha" "$(ov --sha)" "3eae645"
eq "--id" "$(ov --id)" "1.0.612"
# docs/install.md's example of the root's /etc/os-release is what --os-release writes for that version
osr=$(ov --os-release)
ex=$(grep 'in the omarkable root (`PRETTY_NAME=' "$REPO/docs/install.md" | grep -oE '`(PRETTY_NAME|VERSION|VERSION_ID|BUILD_ID)=[^`]*`' | tr -d '`')
[ "$(printf '%s\n' "$ex" | grep -c .)" = 4 ] && ok "docs/install.md shows the root's four os-release lines" || bad "docs/install.md shows the root's four os-release lines" "$ex"
while IFS= read -r l; do
  [ -n "$l" ] || continue
  if printf '%s\n' "$osr" | grep -qxF -- "$l"; then ok "docs/install.md's $l is what omarkable-version writes"
  else bad "docs/install.md's $l is what omarkable-version writes" "it writes $(printf '%s\n' "$osr" | grep "^${l%%=*}=")"; fi
done <<< "$ex"
eq "--json" "$(ov --json)" '{"version":"v1.0.612-3eae645","train":"1.0","n":612,"sha":"3eae645","id":"1.0.612","dirty":false}'
ov --os-release > "$T/osr"
for l in 'NAME="omarkable"' 'PRETTY_NAME="omarkable 1.0.612"' 'ID=omarkable' 'ID_LIKE=arch' \
  'VERSION="1.0.612 (3eae645)"' 'VERSION_ID=1.0.612' 'BUILD_ID=3eae645' 'LOGO=omarkable'; do
  if grep -qxF "$l" "$T/osr"; then ok "os-release has $l"; else bad "os-release has $l" "$(cat "$T/osr")"; fi
done
eq "os-release: one BUILD_ID (rolling is gone)" "$(grep -c '^BUILD_ID=' "$T/osr")" "1"
eq "os-release sources as shell" "$(. "$T/osr" && echo "${NAME:-} ${VERSION_ID:-} ${BUILD_ID:-}")" "omarkable 1.0.612 3eae645"
# /etc/os-release as Arch ships it: a link into /usr/lib. Replaced by a file, the target untouched.
printf 'NAME="Arch Linux ARM"\nID=archarm\n' > "$F/usr/lib/os-release"
ln -s ../usr/lib/os-release "$F/etc/os-release"
ov --write-os-release; rc=$?
eq "--write-os-release: exit 0" "$rc" "0"
if [ -f "$F/etc/os-release" ] && [ ! -L "$F/etc/os-release" ] && grep -qxF 'VERSION_ID=1.0.612' "$F/etc/os-release"; then
  ok "--write-os-release replaced the link with omarkable's file"; else bad "--write-os-release result" "$(ls -l "$F/etc")"; fi
eq "the base system's /usr/lib/os-release is untouched" "$(cat "$F/usr/lib/os-release")" "$(printf 'NAME="Arch Linux ARM"\nID=archarm')"
eq "no temporary file left" "$(ls "$F/etc")" "os-release"
touch -t 202001010000 "$F/etc/os-release"; ov --write-os-release
if [ -z "$(find "$F/etc/os-release" -newer "$F/usr/lib/os-release" 2>/dev/null)" ]; then ok "--write-os-release leaves a current file alone"; else bad "--write-os-release rewrote a current file"; fi
echo v1.0.613-0abcdef-dirty > "$F/usr/local/share/omarkable/VERSION"
ov --write-os-release
if grep -qxF 'VERSION="1.0.613 (0abcdef-dirty)"' "$F/etc/os-release" && grep -qxF 'BUILD_ID=0abcdef-dirty' "$F/etc/os-release"; then
  ok "a dirty build is visible in os-release"; else bad "dirty build in os-release" "$(cat "$F/etc/os-release")"; fi
eq "a dirty build: --sha is the hash alone" "$(ov --sha)" "0abcdef"
eq "a dirty build: --pretty shows only the number" "$(ov --pretty)" "omarkable 1.0.613"
eq "a dirty build: --long keeps -dirty" "$(ov --long)" "omarkable v1.0.613-0abcdef-dirty"
grep -qxF 'PRETTY_NAME="omarkable 1.0.613"' "$F/etc/os-release" && ok "a dirty build: PRETTY_NAME is the short display" || bad "a dirty build: PRETTY_NAME" "$(cat "$F/etc/os-release")"
S=$T/stock; mkdir -p "$S/etc" "$S/usr/local/share/omarkable"
cp "$REPO/rootfs/os-release" "$S/usr/local/share/omarkable/os-release"
printf 'NAME="Codex Linux"\nIMG_VERSION="3.29.1.0"\n' > "$S/etc/os-release"
sh "$OV" --root "$S" --write-os-release 2>/dev/null; rc=$?
eq "the reMarkable OS's own os-release is refused (exit 3)" "$rc" "3"
eq "the reMarkable OS's own os-release is unchanged" "$(head -n 1 "$S/etc/os-release")" 'NAME="Codex Linux"'
echo 'not-a-version' > "$F/usr/local/share/omarkable/VERSION"
ov > /dev/null 2>&1; eq "a VERSION that is not a version: exit 1" "$?" "1"
eq "a VERSION that is not a version: os-release keeps the template" "$(ov --os-release)" "$(cat "$REPO/rootfs/os-release")"

# --- 4. the carriers ---
# host: the payload lists VERSION and the manifest (computed on both sides) covers the file.
P=$T/payload; mkdir -p "$P/device" "$P/rootfs"; echo x > "$P/device/a"; echo v1.0.5-abcdef0 > "$P/VERSION"
m=$(cd "$P" && sh -c '. "$1" && omk_manifest device VERSION' sh "$REPO/host/remote/manifest.sh")
case $m in *"  VERSION"*) ok "the payload manifest covers the VERSION file" ;; *) bad "the payload manifest covers the VERSION file" "$m" ;; esac
case $m in *"missing VERSION"*) bad "the manifest calls VERSION missing" ;; *) ok "the manifest does not call VERSION missing" ;; esac
dirs=$(OMK_REPO=$P bash -c '. "$1"; omk_payload_dirs light; echo "$OMK_PAYLOAD_DIRS"' sh "$REPO/host/payload.sh")
eq "the payload carries VERSION" "$dirs" "device rootfs VERSION"
has "the host installer writes VERSION with tools/version.sh" 'tools/version.sh" --write "$OMK_REPO/VERSION"' "$REPO/host/payload.sh"
has "the host installer prints the version it installs" 'omarkable version to install: ' "$REPO/host/payload.sh"
eq "the host installer's short display" "$(bash -c '. "$1"; omk_version_short v1.0.612-3eae645-dirty; omk_version_short unknown' sh "$REPO/host/payload.sh")" "$(printf '1.0.612\nunknown')"
grep -qxF '/VERSION' "$REPO/.gitignore" && ok "the generated VERSION is ignored by git" || bad "the generated VERSION is ignored by git"
# device: the dev loop, install-light, setup, the hook, full mode's marker, the launcher.
has "the dev loop stages VERSION from tools/version.sh" 'omk-tree.sh" "$REPO" "$STAGE" --version "$ver"' "$REPO/device/omk-sync.sh"
rm -rf "$T/tree"; bash "$REPO/device/omk-tree.sh" "$REPO" "$T/tree" >/dev/null 2>&1
eq "device/omk-tree.sh writes the checkout's version as share/VERSION" "$(cat "$T/tree/share/VERSION" 2>/dev/null)" "$(bash "$REPO/tools/version.sh" 2>/dev/null)"
has "install-light.sh copies VERSION into the root" 'cp "$SRC/VERSION" "$vshare/VERSION.omk-new"' "$REPO/device/install-light.sh"
has "install-light.sh writes the root's os-release from the stock side" 'omarkable-version" --root "$OMK_ROOT" --write-os-release' "$REPO/device/install-light.sh"
has "install-light.sh prints the version it installs by its number" 'installing omarkable ${new_show' "$REPO/device/install-light.sh"
has "setup-chroot.sh writes os-release through omarkable-version" 'omarkable-version" --write-os-release' "$REPO/rootfs/setup-chroot.sh"
has "the pacman hook writes os-release through omarkable-version" 'omarkable-version; \[ -f $v \] || exit 0; sh $v --write-os-release' "$REPO/rootfs/config/pacman/zz-omarkable-os-release.hook"
has "full mode's install marker records the version" 'omarkable_version=$(head -n 1 "$OMK_STAGE_ROOT/usr/local/share/omarkable/VERSION"' "$REPO/full/install-full.sh"
H=$T/x/omarkable
mkdir -p "$H/root/usr/local/share/omarkable" "$H/payload"
eq "omarkable --version without a VERSION file" "$(OMK_HOME=$H sh "$REPO/device/bin/omarkable" --version 2>&1)" "omarkable (version unknown)"
echo v1.0.600-1111111 > "$H/payload/VERSION"
eq "omarkable --version falls back to the payload" "$(OMK_HOME=$H sh "$REPO/device/bin/omarkable" --version 2>&1)" "omarkable 1.0.600"
echo v1.0.612-3eae645 > "$H/root/usr/local/share/omarkable/VERSION"
eq "omarkable --version reads the root's VERSION" "$(OMK_HOME=$H sh "$REPO/device/bin/omarkable" --version 2>&1)" "omarkable 1.0.612"
eq "omarkable version --long (stock side) keeps the hash" "$(OMK_HOME=$H sh "$REPO/device/bin/omarkable" version --long 2>&1)" "omarkable v1.0.612-3eae645"

echo "$pass passed, $fail failed"
[ "$fail" = 0 ]

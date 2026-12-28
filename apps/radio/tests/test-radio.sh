#!/usr/bin/env bash
# apps/radio/tests/test-radio.sh: Radio Atlas for omarkable (apps/radio/install.sh and the session's
# link to it in omarkable-shell-profile), no tablet and no network needed (bash 3.2 or later, Mac or
# Linux).
#   1. the pins: upstream's original repository, a full commit, the tarball's sha256, the packages
#      the plugin's README lists
#   2. the installer into a scratch root from a stand-in tarball (a copy of install.sh with the
#      stand-in's sha256 as its pin): the plugin as upstream ships it minus previews, tests and CI,
#      the current link, a rerun changes nothing, an old version removed, --remove
#   3. refusals: a tarball whose sha256 is not the pin, upstream's validator refusing, opt-out
#      (OMK_APPS_RADIO=0), configs only and dry run download nothing
#   4. the session: the plugin linked into ~/.config/omarchy/plugins once, a user's removal kept, a
#      link whose copy is gone taken away, a user's own copy left alone, the globe in the bar's tray
#      drawer (shell.json's "tray" section), in use or not, and its panel loaded with the radio service
#      (PipeWire and the plugin; never in light mode); the session helper, tile and autostart line
#      installed with the plugin and taken off by --remove; the watcher (test_radio_watch.py)
#   5. patches applied at install (apps/radio/patches): applied, recorded, upstream's copy of each
#      file kept, a new patch set applied to an installed copy offline (configs only), a patch that
#      does not apply refused; then the real patches on the pinned tarball (OMK_RADIO_TEST_TARBALL,
#      else a cached copy, else one download; skipped offline): each applies without fuzz, and
#      radio-run-drain.py shows upstream's radio-run cutting the station list short behind a slow
#      reader ("Station data was not valid") and the patched one handing all of it over
# Exit 0 when every check passed.
set -u
HERE=$(cd "$(dirname "$0")/.." && pwd)
REPO=$(cd "$HERE/../.." && pwd)
INST=$HERE/install.sh
T=$(mktemp -d "${TMPDIR:-/tmp}/omk-radio-test.XXXXXX")
trap 'rm -rf "$T"' EXIT
pass=0 fail=0
ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; [ $# -gt 1 ] && printf '     %s\n' "$2"; }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got [$2], want [$3]"; fi; }
contains() { case $2 in *"$3"*) ok "$1";; *) bad "$1" "[$3] not in: $2";; esac; }
pin() { sed -n "s/^$1=//p" "$INST" | head -n 1; }
sha() { sha256sum < "$1" | cut -d' ' -f1; }

# 1. The pins
C=$(pin RA_COMMIT); V=$(pin RA_VER); S=$(pin RA_SHA256); U=$(pin RA_URL); ID=$(pin RA_ID)
printf '%s' "$C" | grep -Eqx '[0-9a-f]{40}' && ok "pin: a full commit" || bad "pin: commit [$C]"
printf '%s' "$S" | grep -Eqx '[0-9a-f]{64}' && ok "pin: the tarball's sha256" || bad "pin: sha256 [$S]"
eq "pin: upstream's original repository, that commit" "$U" 'https://codeload.github.com/AksharP5/omarchy-radio-atlas/tar.gz/$RA_COMMIT'
eq "pin: the version names the commit" "${V##*-}" "$(printf '%s' "$C" | cut -c1-7)"
eq "pin: the plugin id" "$ID" akshar.radio-atlas
pk=" $(sed 's/#.*//' "$HERE/packages.txt" | awk NF | tr '\n' ' ') "
for p in mpv bubblewrap socat python python-dbus python-gobject iproute2 jq curl coreutils util-linux; do
  contains "packages: $p (the plugin's README)" "$pk" " $p "
done
grep -q 'packages.txt' "$INST" && ok "packages: install.sh installs packages.txt" || bad "packages: install.sh does not read packages.txt"

# 2. A stand-in of upstream's tarball, laid out as GitHub's (one top folder named after the commit)
top=omarchy-radio-atlas-$C
mkdir -p "$T/src/$top/assets" "$T/src/$top/tests" "$T/src/$top/.github/workflows" "$T/src/$top/docs" "$T/src/$top/tools"
cat > "$T/src/$top/manifest.json" <<'EOF'
{"schemaVersion": 1, "id": "akshar.radio-atlas", "name": "Radio Atlas", "version": "0.2.0",
 "kinds": ["panel", "bar-widget"], "entryPoints": {"panel": "RadioAtlas.qml", "barWidget": "BarWidget.qml"}}
EOF
echo 'Item {}' > "$T/src/$top/RadioAtlas.qml"; echo 'BarWidget {}' > "$T/src/$top/BarWidget.qml"
printf '#!/bin/sh\necho player\n' > "$T/src/$top/radio-player"; chmod 755 "$T/src/$top/radio-player"
echo '{}' > "$T/src/$top/assets/countries.json"
for f in preview.gif preview.png tests/run .github/workflows/ci.yml docs/globe-performance.md tools/build-countries.sh .gitignore; do
  echo x > "$T/src/$top/$f"
done
(cd "$T/src" && tar -czf "$T/ra.tar.gz" "$top")
FAKE_SHA=$(sha "$T/ra.tar.gz")
mkdir -p "$T/inst"
sed "s/^RA_SHA256=.*/RA_SHA256=$FAKE_SHA/" "$INST" > "$T/inst/install.sh"
cp "$HERE/packages.txt" "$T/inst/"
mkdir -p "$T/inst/bin"; cp "$HERE/bin/omarkable-radio" "$T/inst/bin/"; cp "$HERE/org.omarkable.radio.desktop" "$HERE/autostart.conf" "$T/inst/"
[ "$(grep -c "^RA_SHA256=$FAKE_SHA\$" "$T/inst/install.sh")" = 1 ] && ok "stand-in: the installer copy pins the stand-in" || bad "stand-in: pin not swapped"
mkdir -p "$T/bin"   # no omarchy-plugin-validate on this PATH unless a case adds one
BASEPATH=$T/bin:/usr/bin:/bin:/usr/sbin:/sbin
run() { # ROOT ARGS...: the installer copy into a scratch root
  local r=$1; shift
  env PATH="$BASEPATH" OMARCHY_PATH="$T/no-omarchy" OMK_ROOT="$r" OMK_RADIO_TARBALL="$T/ra.tar.gz" "$@"
}
R=$T/root; P=$R/usr/local/lib/omarkable/radio-atlas
out=$(run "$R" bash "$T/inst/install.sh" 2>&1); rc=$?
eq "install: exit 0" "$rc" 0
[ -f "$P/$V/$ID/manifest.json" ] && [ -f "$P/$V/$ID/RadioAtlas.qml" ] && [ -f "$P/$V/$ID/assets/countries.json" ] &&
  ok "install: the plugin under /usr/local/lib/omarkable/radio-atlas/<version>" || bad "install: plugin files ($out)"
[ -x "$P/$V/$ID/radio-player" ] && ok "install: its helpers stay executable" || bad "install: radio-player not executable"
gone=""; for f in preview.gif preview.png tests .github docs tools .gitignore; do [ -e "$P/$V/$ID/$f" ] && gone="$gone $f"; done
eq "install: previews, tests and CI files left out" "$gone" ""
eq "install: current links that version's plugin" "$(readlink "$P/current")" "$V/$ID"
eq "install: the tarball's sha256 recorded" "$(cat "$P/$V/.tarball.sha256")" "$FAKE_SHA"
out=$(run "$R" bash "$T/inst/install.sh" 2>&1); rc=$?
case $out in *installed*|*linked*) bad "install: a rerun changed something" "$out";; *) [ "$rc" = 0 ] && ok "install: a rerun changes nothing" || bad "install: rerun exit $rc";; esac
mkdir -p "$P/0.1.9-old/$ID"; echo '{}' > "$P/0.1.9-old/$ID/manifest.json"
rm -f "$P/$V/.tarball.sha256"   # a broken copy is fetched again
out=$(run "$R" bash "$T/inst/install.sh" 2>&1)
[ ! -e "$P/0.1.9-old" ] && [ -f "$P/$V/.tarball.sha256" ] && ok "install: an old version removed, a broken copy fetched again" || bad "install: old version or refetch ($out)"

# 3. Refusals
R2=$T/root2; P2=$R2/usr/local/lib/omarkable/radio-atlas
out=$(run "$R2" bash "$INST" 2>&1); rc=$?
[ "$rc" != 0 ] && [ ! -e "$P2" ] && ok "refuse: a tarball that is not the pinned one installs nothing" || bad "refuse: checksum (exit $rc, $out)"
contains "refuse: says checksum mismatch" "$out" "checksum mismatch"
printf '#!/bin/sh\necho "$1" > "%s/validated"; exit 1\n' "$T" > "$T/bin/omarchy-plugin-validate"; chmod 755 "$T/bin/omarchy-plugin-validate"
out=$(run "$R2" bash "$T/inst/install.sh" 2>&1); rc=$?
[ "$rc" != 0 ] && [ ! -e "$P2/$V" ] && ok "refuse: upstream's omarchy-plugin-validate refusing installs nothing" || bad "refuse: validator (exit $rc, $out)"
printf '#!/bin/sh\n[ -f "$1/manifest.json" ] && [ ! -e "$1/preview.gif" ] && echo checked > "%s/validated"; exit 0\n' "$T" > "$T/bin/omarchy-plugin-validate"
out=$(run "$R2" bash "$T/inst/install.sh" 2>&1); rc=$?
[ "$rc" = 0 ] && [ "$(cat "$T/validated" 2>/dev/null)" = checked ] &&
  ok "install: upstream's validator checks the plugin folder before it goes in place" || bad "install: validator not run on the folder (exit $rc, $out)"
rm -f "$T/bin/omarchy-plugin-validate"
for c in OMK_APPS_RADIO=0 OMK_APP_CONFIGS_ONLY=1 OMK_DRY_RUN=1; do
  out=$(run "$T/root-${c%%=*}" "$c" bash "$T/inst/install.sh" 2>&1); rc=$?
  [ "$rc" = 0 ] && [ ! -e "$T/root-${c%%=*}/usr/local/lib/omarkable/radio-atlas" ] && ok "install: $c changes nothing" || bad "install: $c (exit $rc, $out)"
done
out=$(run "$R" bash "$T/inst/install.sh" --remove 2>&1); rc=$?
[ "$rc" = 0 ] && [ ! -e "$P" ] && ok "remove: --remove takes the plugin off" || bad "remove ($out)"
out=$(run "$R" bash "$T/inst/install.sh" --bogus 2>&1); rc=$?
[ "$rc" != 0 ] && ok "install: an unknown argument is refused" || bad "install: --bogus accepted"

# 4. The session's link (omarkable-shell-profile) and the bar entry
run "$R" bash "$T/inst/install.sh" >/dev/null 2>&1
CFG=$REPO/rootfs/config/omarchy
mkdir -p "$T/psrc/extensions" "$T/up" "$T/skel" "$T/home"
cp "$CFG/shell.json" "$CFG/shell-fallbacks.json" "$CFG/shell.toml" "$T/psrc/"; cp "$CFG/extensions/omarchy-menu.jsonc" "$T/psrc/extensions/"
H=$T/home; PL=$H/.config/omarchy/plugins/$ID; MK=$H/.local/state/omarkable/managed/radio-atlas-linked
prof() { # SERVICES
  env HOME="$H" OMARCHY_PATH="$T/up" OMK_SHELL_PROFILE_SRC="$T/psrc" OMK_SKEL="$T/skel" OMK_BAR_SERVICES="$1" \
    OMK_RADIO_PLUGIN="$P/current" OMK_NVIM_PRESYNC=0 OMK_STATE_CONF="$T/none.conf" PATH=/usr/bin:/bin:/usr/sbin:/sbin \
    bash "$REPO/rootfs/bin/omarkable-shell-profile" 2>&1
}
onbar() { python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(any(e.get("id")==sys.argv[2] for s in d["bar"]["layout"].values() for e in s))' "$H/.config/omarchy/shell.json" "$ID"; }
record() { python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print({"id": sys.argv[2]} in d.get("plugins", []))' "$H/.config/omarchy/shell.json" "$ID"; }
out=$(prof upower,networkmanager,bluez,pipewire,radio)
eq "session: plugin linked where upstream's shell loads user plugins" "$(readlink "$PL")" "$P/current"
[ -f "$PL/manifest.json" ] && [ -f "$MK" ] && ok "session: the link resolves, the link recorded" || bad "session: link ($out)"
intray() { python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print([e.get("id") for e in d["bar"]["layout"].get("tray", [])] == [sys.argv[2]])' "$H/.config/omarchy/shell.json" "$ID"; }
eq "session: the globe in the tray drawer while Radio Atlas is not in use" "$(intray)" True
eq "session: its panel loaded all the same (plugins[] record)" "$(record)" True
out=$(prof upower,networkmanager,bluez,pipewire,radio,radio-in-use)
eq "session: the globe still in the tray drawer while it is in use" "$(intray)" True
cmp -s "$H/.config/omarchy/shell.json" "$CFG/shell.json" && ok "session: with every service the shipped shell.json as it is" || bad "session: shell.json rewritten with every service"
out=$(prof upower,networkmanager,bluez,pipewire,radio)
case $out in *Radio*) bad "session: a second run linked again" "$out";; *) ok "session: a second run leaves the link";; esac
out=$(prof upower,networkmanager,bluez,pipewire)
eq "session: no globe without the radio service" "$(onbar)" False
eq "session: no panel record without the radio service" "$(record)" False
out=$(prof "")
eq "session: no globe in light mode (no services)" "$(onbar)" False
rm -f "$PL"; out=$(prof upower,networkmanager,bluez,pipewire,radio)
[ ! -e "$PL" ] && [ ! -L "$PL" ] && ok "session: a user's removal (omarchy plugin remove) stays" || bad "session: link came back after removal"
rm -f "$MK"; prof upower,networkmanager,bluez,pipewire,radio >/dev/null
run "$R" bash "$T/inst/install.sh" --remove >/dev/null 2>&1
out=$(prof upower,networkmanager,bluez,pipewire)
[ ! -L "$PL" ] && [ ! -e "$MK" ] && ok "session: a link whose copy is gone is taken away with its record" || bad "session: dangling link kept ($out)"
mkdir -p "$PL"; echo '{"id": "akshar.radio-atlas"}' > "$PL/manifest.json"
run "$R" bash "$T/inst/install.sh" >/dev/null 2>&1
prof upower,networkmanager,bluez,pipewire,radio >/dev/null
[ -d "$PL" ] && [ ! -L "$PL" ] && grep -q akshar "$PL/manifest.json" && ok "session: a user's own copy (omarchy plugin add) left alone" || bad "session: user's own copy replaced"

# 5. Patches applied at install (apps/radio/patches): the installer's steps with a stand-in patch on
#    the stand-in tarball, then the real patches on the pinned tarball and the bug they fix
shacat() { cat "$@" | sha256sum | cut -d' ' -f1; }
mkdir -p "$T/inst2/patches" "$T/inst2/bin"; cp "$T/inst/install.sh" "$HERE/packages.txt" "$HERE/org.omarkable.radio.desktop" "$HERE/autostart.conf" "$T/inst2/"
cp "$HERE/bin/omarkable-radio" "$T/inst2/bin/"
mkp() { # TEXT: a stand-in patch turning the stand-in radio-player's "echo player" into "echo TEXT"
  printf -- '--- a/radio-player\n+++ b/radio-player\n@@ -1,2 +1,2 @@\n #!/bin/sh\n-echo %s\n+echo %s\n' "${2:-player}" "$1" > "$T/inst2/patches/0001-standin.patch"
}
R3=$T/root3; P3=$R3/usr/local/lib/omarkable/radio-atlas; RP=$P3/$V/$ID/radio-player
mkp patched-one
out=$(run "$R3" bash "$T/inst2/install.sh" 2>&1); rc=$?
eq "patch: install with a patch, exit 0" "$rc" 0
eq "patch: the patched file installed" "$(sed -n 2p "$RP" 2>/dev/null)" "echo patched-one"
[ -x "$RP" ] && ok "patch: a patched helper stays executable" || bad "patch: radio-player not executable"
eq "patch: upstream's copy of the file kept beside the plugin" "$(sed -n 2p "$P3/$V/.omk-orig/radio-player" 2>/dev/null)" "echo player"
eq "patch: the patch set recorded" "$(cat "$P3/$V/.patches.sha256" 2>/dev/null)" "$(shacat "$T/inst2/patches/"*.patch)"
eq "patch: no .orig or .rej files in the plugin" "$(find "$P3/$V/$ID" -name '*.orig' -o -name '*.rej' | head -n 1)" ""
out=$(run "$R3" bash "$T/inst2/install.sh" 2>&1)
case $out in *installed*|*patched*|*linked*) bad "patch: a rerun changed something" "$out";; *) ok "patch: a rerun changes nothing";; esac
mkp patched-two
out=$(run "$R3" OMK_APP_CONFIGS_ONLY=1 OMK_RADIO_TARBALL="$T/missing" bash "$T/inst2/install.sh" 2>&1); rc=$?
eq "patch: a new patch set reaches the installed copy offline, configs only (an update)" "$rc:$(sed -n 2p "$RP")" "0:echo patched-two"
contains "patch: the log names the patches applied" "$out" "(0001-standin)"
eq "patch: applied to upstream's line, not on top of the old patch" "$(grep -c echo "$RP")" 1
eq "patch: the new set recorded" "$(cat "$P3/$V/.patches.sha256" 2>/dev/null)" "$(shacat "$T/inst2/patches/"*.patch)"
rm -rf "$P3/$V/.omk-orig" "$P3/$V/.patches.sha256"; printf '#!/bin/sh\necho player\n' > "$RP"
out=$(run "$R3" OMK_APP_CONFIGS_ONLY=1 OMK_RADIO_TARBALL="$T/missing" bash "$T/inst2/install.sh" 2>&1); rc=$?
eq "patch: a copy installed before patches existed is patched offline" "$rc:$(sed -n 2p "$RP")" "0:echo patched-two"
before=$(cat "$RP"); mkp broken nothing-like-this
out=$(run "$R3" OMK_APP_CONFIGS_ONLY=1 OMK_RADIO_TARBALL="$T/missing" bash "$T/inst2/install.sh" 2>&1); rc=$?
[ "$rc" != 0 ] && [ "$(cat "$RP")" = "$before" ] && [ ! -e "$P3/$V.omk-new" ] &&
  ok "patch: one that does not apply is refused, the installed copy unchanged" || bad "patch: broken patch (exit $rc, $out)"
eq "patch: current still links that version" "$(readlink "$P3/current")" "$V/$ID"
out=$(run "$T/root4" bash "$T/inst2/install.sh" 2>&1); rc=$?
[ "$rc" != 0 ] && [ ! -e "$T/root4/usr/local/lib/omarkable/radio-atlas/$V" ] &&
  ok "patch: a fresh install whose patch does not apply installs nothing" || bad "patch: fresh install with a broken patch (exit $rc, $out)"

n=0; for f in "$HERE/patches/"*.patch; do [ -f "$f" ] || continue; n=$((n + 1))
  grep -q '^Upstream issue' "$f" && ok "patches: $(basename "$f") carries the text of its upstream issue" || bad "patches: $(basename "$f") has no 'Upstream issue' text"
done
[ "$n" -ge 1 ] && ok "patches: apps/radio/patches holds the fixes applied at install ($n)" || bad "patches: none in apps/radio/patches"
# The pinned tarball: OMK_RADIO_TEST_TARBALL, else a cached copy, else downloaded once (skipped offline)
TGZ=${OMK_RADIO_TEST_TARBALL:-${XDG_CACHE_HOME:-$HOME/.cache}/omarkable/radio-atlas-$C.tar.gz}
if [ -z "${OMK_RADIO_TEST_TARBALL:-}" ] && { [ ! -f "$TGZ" ] || [ "$(sha "$TGZ")" != "$S" ]; }; then
  mkdir -p "$(dirname "$TGZ")" && curl -fsSL --max-time 60 -o "$TGZ.part" "https://codeload.github.com/AksharP5/omarchy-radio-atlas/tar.gz/$C" 2>/dev/null &&
    mv "$TGZ.part" "$TGZ" || rm -f "$TGZ.part"
fi
if [ -f "$TGZ" ] && [ "$(sha "$TGZ")" = "$S" ]; then
  mkdir -p "$T/real/up" && tar -xzf "$TGZ" -C "$T/real/up" --strip-components=1 && cp -R "$T/real/up" "$T/real/fixed"
  applied=1; for f in "$HERE/patches/"*.patch; do [ -f "$f" ] || continue
    patch -d "$T/real/fixed" -p1 -N -s -t -F 0 -i "$f" >/dev/null 2>&1 || { applied=0; bad "patches: $(basename "$f") does not apply to $C"; }
  done
  [ "$applied" = 1 ] && ok "patches: each applies to the pinned commit without fuzz"
  # "Station data was not valid": radio-run stopped forwarding 0.1 s after radio-fetch exited while a
  # slow reader (the busy shell) still had chunks of the station list to take
  eq "drain: upstream's radio-run cuts a large result short behind a slow reader (the bug; this check can go red)" \
    "$(python3 "$HERE/tests/radio-run-drain.py" "$T/real/up/radio-run")" truncated
  eq "drain: the patched radio-run hands over all of it" "$(python3 "$HERE/tests/radio-run-drain.py" "$T/real/fixed/radio-run")" complete
else
  echo "skip patches on the pinned tarball: not cached and no network (set OMK_RADIO_TEST_TARBALL=FILE)"
fi

# 6. The session helper, tile and autostart line (installed with the plugin, configs only too), and the
#    watcher that puts the globe on the bar while Radio Atlas is in use
R4=$T/root4
run "$R4" bash "$T/inst/install.sh" >/dev/null 2>&1
[ -x "$R4/usr/local/bin/omarkable-radio" ] && [ -f "$R4/usr/local/share/applications/org.omarkable.radio.desktop" ] &&
  [ -f "$R4/etc/omarkable/autostart.d/60-radio.conf" ] && ok "session part: helper, tile and autostart line installed" ||
  bad "session part: missing in $R4"
rm -f "$R4/usr/local/bin/omarkable-radio"
run "$R4" env OMK_APP_CONFIGS_ONLY=1 bash "$T/inst/install.sh" >/dev/null 2>&1
[ -x "$R4/usr/local/bin/omarkable-radio" ] && ok "session part: brought back configs only (an update)" || bad "session part: not restored configs only"
run "$R4" bash "$T/inst/install.sh" --remove >/dev/null 2>&1
[ ! -e "$R4/usr/local/bin/omarkable-radio" ] && [ ! -e "$R4/usr/local/share/applications/org.omarkable.radio.desktop" ] &&
  [ ! -e "$R4/etc/omarkable/autostart.d/60-radio.conf" ] && ok "session part: --remove takes them off" || bad "session part: left after --remove"
wout=$(python3 "$HERE/tests/test_radio_watch.py" 2>&1); wrc=$?
eq "watcher: test_radio_watch.py ($(printf '%s' "$wout" | tail -n 1))" "$wrc" 0

echo "$pass passed, $fail failed"
[ "$fail" = 0 ]

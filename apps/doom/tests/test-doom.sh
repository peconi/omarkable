#!/usr/bin/env bash
# apps/doom/tests/test-doom.sh: DOOM for omarkable (Chocolate Doom on the shareware WAD), no tablet
# needed (bash 3.2 or later, Mac or Linux; python3; bsdtar for the WAD cases, as on the tablet).
#   1. the pins: Chocolate Doom's version, source and binary sha256 and its release URL (build.sh
#      reads the same pins); DOOM1.WAD v1.9's sha256 and Debian's package with its two URLs
#   2. the installer into a scratch root with test pins: binary and WAD checked, the WAD's license
#      kept beside it, the helper, defaults and tile; a rerun changes nothing; a wrong binary or WAD
#      is refused; dry run and configs-only fetch nothing; --remove takes it all off again
#   3. omarkable-doom: the WAD, Wayland and the app id, the fast refresh policy while it runs and the
#      policy found plus a full refresh after, the defaults copied once and the user's kept
#   4. the e-ink defaults (sound muted, arrows plus A and D, Ctrl fire, Space use, no mouse, full
#      screen with the software renderer, no ENDOOM) and the tile, its grid glyph and the packages
#   5. nothing of the game is in the repository
# Exit 0 when every check passed.
set -u
HERE=$(cd "$(dirname "$0")/.." && pwd)
REPO=$(cd "$HERE/../.." && pwd)
T=$(mktemp -d "${TMPDIR:-/tmp}/omk-doom-test.XXXXXX")
trap 'rm -rf "$T"' EXIT
pass=0 fail=0
ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; [ $# -gt 1 ] && printf '     %s\n' "$2"; }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got [$2], want [$3]"; fi; }
has() { if printf '%s\n' "$2" | grep -qx -- "$3"; then ok "$1"; else bad "$1" "no line [$3] in: $(printf '%s' "$2" | tr '\n' ' ')"; fi; }
contains() { case $2 in *"$3"*) ok "$1";; *) bad "$1" "[$3] not in: $2";; esac; }
sha() { if command -v sha256sum >/dev/null; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi; }
I=$HERE/install.sh
pinv() { sed -n "s/^$1=//p" "$I" | head -n 1; }

# 1. the pins
eq "Chocolate Doom 3.1.1" "$(pinv CHOCO_VER)" 3.1.1
for v in CHOCO_SRC_SHA256 CHOCO_BIN_SHA256 WAD_DEB_SHA256; do
  printf '%s' "$(pinv $v)" | grep -qE '^[0-9a-f]{64}$' && ok "$v is a SHA-256" || bad "$v" "$(pinv $v)"
done
eq "DOOM1.WAD v1.9 shareware's sha256" "$(pinv WAD_SHA256)" 1d7d43be501e67d927e415e0b8f3e29c3bf33075e859721816f652a526cac771
eq "its size" "$(pinv WAD_SIZE)" 4196020
grep -q '^CHOCO_URL=https://github.com/[^ ]*/releases/download/chocolate-doom-\$CHOCO_VER/\$CHOCO_ASSET$' "$I" && ok "the binary comes from a release, by version" || bad "CHOCO_URL"
grep -q '^https://snapshot.debian.org/file/[0-9a-f]\{40\}"$' "$I" && ok "the WAD's package also from snapshot.debian.org, by its hash" || bad "snapshot URL"
grep -q '^WAD_URLS="https://deb.debian.org/debian/pool/non-free/d/doom-wad-shareware/\$WAD_DEB$' "$I" && ok "the WAD's package from deb.debian.org first" || bad "deb.debian.org URL"
for v in CHOCO_VER CHOCO_SRC_SHA256 CHOCO_BIN_SHA256 CHOCO_ASSET; do
  grep -q "^$v=\$(pin $v)$" "$HERE/build.sh" && ok "build.sh reads $v from install.sh" || bad "build.sh pin $v"
done
grep -q 'DCMAKE_SKIP_RPATH=ON' "$HERE/build.sh" && grep -q -- '--build-id=none' "$HERE/build.sh" && ok "build.sh: no run path, no build id (the same bytes in any folder)" || bad "build.sh reproducibility flags"

# 2. the installer, with test pins over fake files
APP=$T/app
cp -R "$HERE" "$APP"
printf 'fake chocolate-doom\n' > "$T/choco"
mkdir -p "$T/pkg/usr/share/games/doom" "$T/pkg/usr/share/doc/doom-wad-shareware" "$T/debdir"
printf 'IWAD fake shareware\n' > "$T/pkg/usr/share/games/doom/doom1.wad"
printf 'LIMITED USE SOFTWARE LICENSE AGREEMENT (test)\nThe DOOM shareware wad is freely distributable.\n' > "$T/pkg/usr/share/doc/doom-wad-shareware/copyright"
make_deb() { # out: a Debian package (ar of debian-binary, control.tar.xz, data.tar.xz) of $T/pkg
  (cd "$T/pkg" && tar -cJf "$T/debdir/data.tar.xz" ./usr) && printf '2.0\n' > "$T/debdir/debian-binary" &&
    (cd "$T/debdir" && tar -cJf control.tar.xz debian-binary) &&
    python3 - "$1" "$T/debdir" <<'EOF'
import os, sys
out, d = sys.argv[1], sys.argv[2]
with open(out, "wb") as f:
    f.write(b"!<arch>\n")
    for n in ("debian-binary", "control.tar.xz", "data.tar.xz"):
        b = open(os.path.join(d, n), "rb").read()
        f.write(("%-16s%-12s%-6s%-6s%-8s%-10s`\n" % (n, "0", "0", "0", "100644", len(b))).encode())
        f.write(b + (b"\n" if len(b) % 2 else b""))
EOF
}
make_deb "$T/fake.deb"
setpin() { sed -i.bak "s|^$1=.*|$1=$2|" "$APP/install.sh" && rm -f "$APP/install.sh.bak"; }
setpin CHOCO_BIN_SHA256 "$(sha "$T/choco")"
setpin WAD_SHA256 "$(sha "$T/pkg/usr/share/games/doom/doom1.wad")"
setpin WAD_DEB_SHA256 "$(sha "$T/fake.deb")"
R=$T/root
run() { env OMK_ROOT="$R" OMK_DOOM_BIN="$T/choco" OMK_DOOM_DEB="$T/fake.deb" TMPDIR="$T" bash "$APP/install.sh" 2>&1; }
if command -v bsdtar >/dev/null; then
  out=$(run); rc=$?
  eq "installer: exit 0" "$rc" 0
  for f in usr/local/lib/omarkable/doom/3.1.1/chocolate-doom usr/local/share/games/doom/doom1.wad \
           usr/local/share/games/doom/doom1.wad.copyright usr/local/bin/omarkable-doom \
           usr/local/share/omarkable/doom/default.cfg usr/local/share/omarkable/doom/chocolate-doom.cfg \
           usr/local/share/applications/org.omarkable.doom.desktop; do
    [ -f "$R/$f" ] && ok "installer: /$f" || bad "installer: no /$f" "$out"
  done
  eq "installer: chocolate-doom linked" "$(readlink "$R/usr/local/bin/chocolate-doom")" "$R/usr/local/lib/omarkable/doom/3.1.1/chocolate-doom"
  contains "installer: the WAD's license kept, unmodified" "$(cat "$R/usr/local/share/games/doom/doom1.wad.copyright")" "freely distributable"
  eq "installer: the helper is executable" "$([ -x "$R/usr/local/bin/omarkable-doom" ] && echo yes)" yes
  out=$(run); rc=$?
  eq "installer: a rerun exits 0" "$rc" 0
  case $out in *install*|*download*|*linked*) bad "installer: a rerun changes nothing" "$out";; *) ok "installer: a rerun changes nothing";; esac
  # a WAD of the wrong content in the package is refused, the installed one kept
  rm -f "$R/usr/local/share/games/doom/doom1.wad"
  printf 'PWAD modified\n' > "$T/pkg/usr/share/games/doom/doom1.wad"; make_deb "$T/bad.deb"
  setpin WAD_DEB_SHA256 "$(sha "$T/bad.deb")"
  out=$(env OMK_ROOT="$R" OMK_DOOM_DEB="$T/bad.deb" TMPDIR="$T" bash "$APP/install.sh" 2>&1); rc=$?
  [ "$rc" != 0 ] && ok "installer: a package with another doom1.wad is refused" || bad "installer: wrong WAD accepted" "$out"
  contains "installer: says so" "$out" "checksum mismatch for doom1.wad"
  [ ! -e "$R/usr/local/share/games/doom/doom1.wad" ] && ok "installer: no wrong WAD written" || bad "installer: wrong WAD written"
  out=$(env OMK_ROOT="$R" OMK_DOOM_DEB="$T/fake.deb" TMPDIR="$T" bash "$APP/install.sh" 2>&1); rc=$?
  [ "$rc" != 0 ] && ok "installer: a package with another sha256 is refused" || bad "installer: wrong package accepted" "$out"
  setpin WAD_DEB_SHA256 "$(sha "$T/fake.deb")"
  # a base image carries the shareware WAD (the owner's decision: id's terms allow passing it on
  # unmodified): an OMK_LEAVE_OUT list from the image builder never keeps it out
  R4=$T/root4
  out=$(env OMK_ROOT="$R4" OMK_DOOM_BIN="$T/choco" OMK_DOOM_DEB="$T/fake.deb" TMPDIR="$T" OMK_LEAVE_OUT="claude-code 1password doom1.wad" bash "$APP/install.sh" 2>&1); rc=$?
  eq "installer: exit 0 with a leave-out list" "$rc" 0
  [ -f "$R4/usr/local/share/games/doom/doom1.wad" ] && [ -f "$R4/usr/local/share/games/doom/doom1.wad.copyright" ] \
    && ok "installer: the WAD and its copyright file go in whatever OMK_LEAVE_OUT says" || bad "installer: the WAD was left out" "$out"
else
  echo "SKIP the installer's WAD cases: no bsdtar (Debian and Ubuntu: apt install libarchive-tools)"
fi
R2=$T/root2
printf 'not the build\n' > "$T/other"
out=$(env OMK_ROOT="$R2" OMK_DOOM_BIN="$T/other" OMK_DOOM_DEB="$T/fake.deb" TMPDIR="$T" bash "$APP/install.sh" 2>&1); rc=$?
[ "$rc" != 0 ] && ok "installer: a binary with the wrong sha256 is refused" || bad "installer: wrong binary accepted" "$out"
[ ! -e "$R2/usr/local/lib/omarkable/doom/3.1.1/chocolate-doom" ] && ok "installer: nothing of it installed" || bad "installer: wrong binary installed"
R3=$T/root3
out=$(env OMK_ROOT="$R3" OMK_DRY_RUN=1 bash "$APP/install.sh" 2>&1); rc=$?
eq "dry run: exit 0" "$rc" 0
contains "dry run: plans the binary" "$out" "would download Chocolate Doom 3.1.1"
contains "dry run: plans the WAD" "$out" "would download doom-wad-shareware_1.9.fixed-5_all.deb"
[ ! -e "$R3" ] && ok "dry run: writes nothing" || bad "dry run wrote" "$(find "$R3" | head -5)"
out=$(env OMK_ROOT="$R3" OMK_APP_CONFIGS_ONLY=1 bash "$APP/install.sh" 2>&1); rc=$?
eq "configs only: exit 0" "$rc" 0
contains "configs only: no binary download" "$out" "configs only: skipped downloading Chocolate Doom"
contains "configs only: no WAD download" "$out" "configs only: skipped downloading DOOM1.WAD"
[ -f "$R3/usr/local/bin/omarkable-doom" ] && [ ! -e "$R3/usr/local/share/games/doom/doom1.wad" ] && ok "configs only: the helper, no WAD" || bad "configs only"
if [ -d "$R/usr/local" ]; then
  out=$(env OMK_ROOT="$R" bash "$APP/install.sh" --remove 2>&1); rc=$?
  eq "remove: exit 0" "$rc" 0
  left=$(find "$R/usr/local" -type f -o -type l | sed "s|$R||")
  eq "remove: every file off again" "$left" ""
fi

# 3. omarkable-doom with a fake chocolate-doom and a fake omarkable-refresh
mkdir -p "$T/fb" "$T/run" "$T/home"
cat > "$T/fb/chocolate-doom" <<EOF
#!/bin/sh
printf '%s\n' "\$@" > "$T/doom.args"
printf 'SDL_VIDEODRIVER=%s\nSDL_APP_ID=%s\nSDL_VIDEO_WAYLAND_WMCLASS=%s\n' "\$SDL_VIDEODRIVER" "\$SDL_APP_ID" "\$SDL_VIDEO_WAYLAND_WMCLASS" > "$T/doom.env"
echo "game" >> "$T/refresh.log"
exit 0
EOF
cat > "$T/fb/omarkable-refresh" <<EOF
#!/bin/sh
echo "\$1" >> "$T/refresh.log"
case \$1 in auto|fast|quality) echo "\$1" > "$T/run/omarkable-refresh.mode" ;; esac
EOF
chmod +x "$T/fb/chocolate-doom" "$T/fb/omarkable-refresh"
printf 'IWAD\n' > "$T/doom1.wad"
D() { env -u SDL_VIDEODRIVER PATH="$T/fb:$PATH" HOME="$T/home" XDG_DATA_HOME="$T/home/.local/share" XDG_RUNTIME_DIR="$T/run" \
  OMK_DOOM_WAD="$T/doom1.wad" OMK_DOOM_SHARE="$HERE/config" bash "$HERE/bin/omarkable-doom" "$@"; }
echo quality > "$T/run/omarkable-refresh.mode"
D -warp 1 1; rc=$?
eq "helper: exit status of the game" "$rc" 0
a=$(cat "$T/doom.args")
eq "helper: the shareware WAD, then the options" "$(printf '%s' "$a" | tr '\n' ' ')" "-iwad $T/doom1.wad -warp 1 1"
has "helper: Wayland" "$(cat "$T/doom.env")" SDL_VIDEODRIVER=wayland
has "helper: its own app id" "$(cat "$T/doom.env")" SDL_APP_ID=org.omarkable.doom
eq "helper: fast while it runs, the policy found and a full refresh after" "$(tr '\n' ' ' < "$T/refresh.log")" "fast game quality full "
eq "helper: the policy found is remembered again" "$(cat "$T/run/omarkable-refresh.mode")" quality
[ -f "$T/home/.local/share/chocolate-doom/default.cfg" ] && [ -f "$T/home/.local/share/chocolate-doom/chocolate-doom.cfg" ] && ok "helper: the e-ink defaults copied on the first start" || bad "helper: no defaults copied"
echo 'sfx_volume 8' > "$T/home/.local/share/chocolate-doom/default.cfg"
rm -f "$T/run/omarkable-refresh.mode" "$T/refresh.log"
D; rc=$?
eq "helper: the user's own settings kept" "$(cat "$T/home/.local/share/chocolate-doom/default.cfg")" "sfx_volume 8"
eq "helper: no policy remembered before: auto, then none remembered again" "$(tr '\n' ' ' < "$T/refresh.log")" "fast game auto full "
[ ! -e "$T/run/omarkable-refresh.mode" ] && ok "helper: leaves Settings' record as found (none)" || bad "helper: wrote a policy record"
out=$(env PATH="$T/fb:$PATH" HOME="$T/home" XDG_RUNTIME_DIR="$T/run" OMK_DOOM_WAD="$T/none.wad" bash "$HERE/bin/omarkable-doom" 2>&1); rc=$?
eq "helper: no WAD, exit 1" "$rc" 1
contains "helper: says where it comes from" "$out" "apps/doom/install.sh"

# 4. the e-ink defaults, the tile and the packages
dc=$(cat "$HERE/config/default.cfg"); cc=$(cat "$HERE/config/chocolate-doom.cfg")
for l in "sfx_volume 0" "music_volume 0" "snd_musicdevice 0" "key_up 72" "key_down 80" "key_left 75" "key_right 77" \
         "key_strafeleft 30" "key_straferight 32" "key_fire 29" "key_use 57" "use_mouse 0"; do
  has "defaults: $l" "$dc" "$l"
done
for l in "fullscreen 1" "force_software_renderer 1" "show_endoom 0" "show_diskicon 0" "grabmouse 0" "startup_delay 0"; do
  has "defaults: $l" "$cc" "$l"
done
grep -h -v -E '^[a-z_0-9]+ [^ ]+$' "$HERE/config/default.cfg" "$HERE/config/chocolate-doom.cfg" | grep -q . && bad "defaults: only 'name value' lines (Chocolate Doom's parser has no comments)" || ok "defaults: only 'name value' lines"
dt=$(cat "$HERE/org.omarkable.doom.desktop")
for l in "Name=DOOM" "Exec=omarkable-doom" "TryExec=chocolate-doom" "StartupWMClass=org.omarkable.doom"; do has "tile: $l" "$dt" "$l"; done
contains "tile: a game" "$dt" "Categories=Game;"
g=$(cat "$REPO/rootfs/lib/omarkable_grid.py")
contains "grid: the doom glyph (the skull)" "$g" 'GL.update({"doom": g(0xF068C)})'
contains "grid: DOOM's tile takes it" "$g" '("doom", "doom")'
pk=$(sed 's/#.*//' "$REPO/packages/default.txt" | awk NF | awk '{print $1}')
has "packages: sdl2-compat" "$pk" sdl2-compat
has "packages: sdl2_mixer" "$pk" sdl2_mixer

# 5. nothing of the game in the repository
if git -C "$REPO" rev-parse >/dev/null 2>&1; then
  tracked=$(git -C "$REPO" ls-files | grep -i -E '\.(wad|deb|lzh)$|chocolate-doom-linux|doom19s' || true)
  eq "repo: no WAD, package or binary tracked" "$tracked" ""
fi

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" = 0 ]

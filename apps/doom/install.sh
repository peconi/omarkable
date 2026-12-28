#!/usr/bin/bash
# apps/doom/install.sh: DOOM on omarkable. Of course it runs Doom: the original shareware episode
# (Episode 1, Knee-Deep in the Dead: DOOM1.WAD v1.9, which id Software lets everyone copy and pass on
# unmodified and free of charge) in Chocolate Doom (chocolate-doom.org, GPL-2.0-or-later, the source
# port that stays faithful to the original), as a default app: the app grid tile "DOOM" and a
# launcher entry. Runs INSIDE the root as root; safe to run again.
# Installs:
#   /usr/local/lib/omarkable/doom/<version>/chocolate-doom   omarkable's build of upstream's release
#                                       (apps/doom/build.sh), from omarkable's release, SHA-256
#                                       checked, never kept in the repo
#   /usr/local/bin/chocolate-doom       link to that version
#   /usr/local/share/games/doom/doom1.wad   id Software's shareware WAD, unmodified, taken from
#                                       Debian's doom-wad-shareware package (deb.debian.org, then the
#                                       same file on snapshot.debian.org), package and WAD SHA-256
#                                       checked, never kept in the repo
#   /usr/local/share/games/doom/doom1.wad.copyright   that package's copyright file, unmodified: id's
#                                       license and John Carmack's word that the shareware WAD is
#                                       freely distributable
#   /usr/local/bin/omarkable-doom       starts the game for e-ink (docs/guide/apps.md "DOOM")
#   /usr/local/share/omarkable/doom/    the e-ink defaults the first start copies for the user
#   /usr/local/share/applications/org.omarkable.doom.desktop   the app grid tile and launcher entry
# Packages (Arch Linux ARM, packages/default.txt): sdl2-compat and sdl2_mixer.
# Usage:
#   bash install.sh            install or update
#   bash install.sh --remove   take every file above off again (the user's settings and saved games
#                              in ~/.local/share/chocolate-doom stay)
# Environment:
#   OMK_DRY_RUN=1              print the plan, change nothing
#   OMK_APP_CONFIGS_ONLY=1     configs only: no pacman, no download (an update reruns the installer so)
#   OMK_DOOM_BIN=/path         use this already built or downloaded binary (still checked)
#   OMK_DOOM_DEB=/path         use this already downloaded doom-wad-shareware package (still checked)
set -euo pipefail

# Chocolate Doom: upstream's release 3.1.1 (2025-08-16), built by apps/doom/build.sh (which reads
# these pins) from the tag tarball below.
CHOCO_VER=3.1.1
# shellcheck disable=SC2034
CHOCO_SRC_SHA256=1edcc41254bdc194beb0d33e267fae306556c4d24110a1d3d3f865717f25da23
CHOCO_BIN_SHA256=2aa14c9d0dce99f8fbdfa6997feeab4fd60486e88fdbb80d963aab2f964e4655
CHOCO_ASSET=chocolate-doom-linux-arm64
CHOCO_URL=https://github.com/peconi/omarkable/releases/download/chocolate-doom-$CHOCO_VER/$CHOCO_ASSET
# DOOM1.WAD v1.9 shareware: 4,196,020 bytes, MD5 f0cefca49926d00903cf57551d901abe (the well-known
# sum). This SHA-256 was read from two independent copies on 2026-12-26: Debian's package below and
# id's own doom19s.zip from the idgames archive (gamers.org), extracted from its DOOMS_19.1 and .2.
WAD_SHA256=1d7d43be501e67d927e415e0b8f3e29c3bf33075e859721816f652a526cac771
WAD_SIZE=4196020
WAD_DEB=doom-wad-shareware_1.9.fixed-5_all.deb
WAD_DEB_SHA256=5802f176c0303e228095b5312def53de602781cf4c53e79842257484a0d9e938
WAD_URLS="https://deb.debian.org/debian/pool/non-free/d/doom-wad-shareware/$WAD_DEB
https://snapshot.debian.org/file/732562ea15f0a6623611bdb739a03af72d8dbaf1"
PKGS="sdl2-compat sdl2_mixer"

HERE=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
DRY=${OMK_DRY_RUN:-0}
ROOT=${OMK_ROOT:-}          # tests install into a scratch root; empty on the tablet
PREFIX=$ROOT/usr/local/lib/omarkable/doom
BIN_DIR=$PREFIX/$CHOCO_VER
LINK=$ROOT/usr/local/bin/chocolate-doom
WAD_DIR=$ROOT/usr/local/share/games/doom
WAD=$WAD_DIR/doom1.wad
WAD_LICENSE=$WAD_DIR/doom1.wad.copyright
HELPER=$ROOT/usr/local/bin/omarkable-doom
SHARE=$ROOT/usr/local/share/omarkable/doom
DESKTOP=$ROOT/usr/local/share/applications/org.omarkable.doom.desktop

log() { printf 'omarkable-doom: %s\n' "$*" >&2; }
die() { log "error: $*"; exit 1; }
skip_fetch() { [ "${OMK_APP_CONFIGS_ONLY:-0}" = 1 ] || return 1; log "configs only: skipped $* (run this install.sh as root, online, for it)"; }
plan() { if [ "$DRY" = 1 ]; then log "dry run: would $*"; return 0; fi; log "$*"; return 1; }
end_grid() { # the resident app grid lists the apps once at its start; the session restarts it
  [ "$DRY" = 1 ] || [ -n "$ROOT" ] || pkill -u "${OMK_USER:-omk}" -x -f '/usr/bin/python3 /usr/local/bin/omarkable-grid --daemon' 2>/dev/null || true
}

if [ -z "$ROOT" ]; then
  [ "$(id -u)" = 0 ] || die "run as root inside the root"
  [ "$(uname -m)" = aarch64 ] || die "this installer pins the aarch64 build; machine is $(uname -m)"
fi

if [ "${1:-}" = --remove ]; then
  for f in "$DESKTOP" "$HELPER" "$LINK" "$WAD" "$WAD_LICENSE"; do
    if [ -e "$f" ] || [ -L "$f" ]; then plan "remove $f" || rm -f "$f"; fi
  done
  for d in "$PREFIX" "$SHARE"; do
    if [ -d "$d" ]; then plan "remove $d" || rm -rf "${d:?}"; fi
  done
  [ "$DRY" = 1 ] || rmdir "$WAD_DIR" 2>/dev/null || true
  end_grid
  [ "$DRY" = 1 ] || log "removed; your settings and saved games in ~/.local/share/chocolate-doom are kept"
  exit 0
fi

for f in bin/omarkable-doom config/default.cfg config/chocolate-doom.cfg org.omarkable.doom.desktop; do
  [ -f "$HERE/$f" ] || die "missing $HERE/$f"
done

same() { [ -f "$2" ] && [ "$(sha256sum < "$1")" = "$(sha256sum < "$2")" ]; }
put() { # src dst mode: copy only when the content differs (a rerun changes nothing)
  if same "$1" "$2"; then [ "$DRY" = 1 ] || chmod "$3" "$2"; return 0; fi
  plan "install $2" && return 0
  mkdir -p "$(dirname "$2")" && install -m "$3" "$1" "$2.omk-new" && mv -f "$2.omk-new" "$2"
}
sha_ok() { [ -f "$2" ] && [ "$(sha256sum < "$2" | cut -d' ' -f1)" = "$1" ]; }   # pin file
tmp=""
tmpdir() { [ -n "$tmp" ] || { tmp=$(mktemp -d "${TMPDIR:-/var/tmp}/omk-doom.XXXXXX"); trap 'rm -rf "$tmp"' EXIT; }; }

# 1. SDL2 (sdl2-compat over SDL3) and SDL2_mixer from Arch Linux ARM. apps/defaults installs them
#    from packages/default.txt first; this only covers an install that predates them.
if [ -z "$ROOT" ]; then
  missing=""
  for p in $PKGS; do pacman -Q "$p" >/dev/null 2>&1 || missing="$missing $p"; done
  if [ -n "$missing" ] && ! skip_fetch "pacman:$missing" && ! plan "pacman -S$missing"; then
    # shellcheck disable=SC2086
    pacman -S --needed --noconfirm $missing || pacman -Syu --needed --noconfirm $missing
  fi
fi

# 2. Chocolate Doom, pinned and checksum-checked (about 1.5 MB; nothing of it is kept in the repo).
have_bin() { [ -x "$BIN_DIR/chocolate-doom" ] && sha_ok "$CHOCO_BIN_SHA256" "$BIN_DIR/chocolate-doom"; }
if ! have_bin && ! skip_fetch "downloading Chocolate Doom $CHOCO_VER" && ! plan "download Chocolate Doom $CHOCO_VER ($CHOCO_ASSET) into $BIN_DIR"; then
  tmpdir
  if [ -n "${OMK_DOOM_BIN:-}" ]; then
    cp "$OMK_DOOM_BIN" "$tmp/chocolate-doom"
  elif ! curl -fsSL --retry 3 -o "$tmp/chocolate-doom" "$CHOCO_URL"; then
    die "could not download $CHOCO_URL; build it with apps/doom/build.sh on a Linux computer and run again with OMK_DOOM_BIN=/path/to/$CHOCO_ASSET"
  fi
  sha_ok "$CHOCO_BIN_SHA256" "$tmp/chocolate-doom" || die "checksum mismatch for $CHOCO_ASSET"
  mkdir -p "$BIN_DIR" && install -m 0755 "$tmp/chocolate-doom" "$BIN_DIR/chocolate-doom"
  log "installed $BIN_DIR/chocolate-doom"
fi
if [ "$DRY" != 1 ] && have_bin; then
  [ "$(readlink "$LINK" 2>/dev/null || true)" = "$BIN_DIR/chocolate-doom" ] || { mkdir -p "$(dirname "$LINK")"; ln -sfn "$BIN_DIR/chocolate-doom" "$LINK"; log "linked $LINK"; }
  for d in "$PREFIX"/*; do
    [ -d "$d" ] && [ "$d" != "$BIN_DIR" ] && { rm -rf "${d:?}"; log "removed old version $d"; }
  done
fi

# 3. The shareware WAD and its license, from Debian's package (a WAD already in place and matching
#    the pin is kept; nothing else is ever written over). A base image carries both too (id's terms
#    allow passing the unmodified WAD on; docs/images.md section 4c).
if ! sha_ok "$WAD_SHA256" "$WAD" && ! skip_fetch "downloading DOOM1.WAD (shareware)" && ! plan "download $WAD_DEB and install the shareware DOOM1.WAD into $WAD_DIR"; then
  tmpdir
  deb=$tmp/$WAD_DEB
  if [ -n "${OMK_DOOM_DEB:-}" ]; then
    cp "$OMK_DOOM_DEB" "$deb"
  else
    for u in $WAD_URLS; do
      curl -fsSL --retry 3 -o "$deb" "$u" && sha_ok "$WAD_DEB_SHA256" "$deb" && break
      log "no good copy from $u"; rm -f "$deb"
    done
  fi
  [ -f "$deb" ] || die "could not download $WAD_DEB (tried: $(echo "$WAD_URLS" | tr '\n' ' '))"
  sha_ok "$WAD_DEB_SHA256" "$deb" || die "checksum mismatch for $WAD_DEB"
  mkdir -p "$tmp/deb" "$tmp/data"
  (cd "$tmp/deb" && bsdtar -xf "$deb") || die "could not unpack $WAD_DEB (bsdtar, from libarchive)"
  bsdtar -xf "$tmp"/deb/data.tar.* -C "$tmp/data" ./usr/share/games/doom/doom1.wad ./usr/share/doc/doom-wad-shareware/copyright ||
    die "$WAD_DEB holds no doom1.wad"
  sha_ok "$WAD_SHA256" "$tmp/data/usr/share/games/doom/doom1.wad" || die "checksum mismatch for doom1.wad in $WAD_DEB"
  mkdir -p "$WAD_DIR"
  install -m 0644 "$tmp/data/usr/share/doc/doom-wad-shareware/copyright" "$WAD_LICENSE"
  install -m 0644 "$tmp/data/usr/share/games/doom/doom1.wad" "$WAD.omk-new" && mv -f "$WAD.omk-new" "$WAD"
  log "installed $WAD ($WAD_SIZE bytes, the shareware episode) and its license $WAD_LICENSE"
fi

# 4. The e-ink start helper, its defaults and the app grid tile.
put "$HERE/bin/omarkable-doom" "$HELPER" 0755
put "$HERE/config/default.cfg" "$SHARE/default.cfg" 0644
put "$HERE/config/chocolate-doom.cfg" "$SHARE/chocolate-doom.cfg" 0644
new_tile=0
same "$HERE/org.omarkable.doom.desktop" "$DESKTOP" || new_tile=1
put "$HERE/org.omarkable.doom.desktop" "$DESKTOP" 0644
[ "$new_tile" = 1 ] && end_grid

if [ "$DRY" != 1 ] && [ -z "$ROOT" ] && have_bin && sha_ok "$WAD_SHA256" "$WAD"; then
  log "Chocolate Doom $CHOCO_VER and the shareware episode ready: open DOOM from the app grid"
fi
exit 0

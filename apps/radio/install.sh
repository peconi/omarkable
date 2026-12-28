#!/usr/bin/bash
# apps/radio/install.sh: Radio Atlas for omarkable (github.com/AksharP5/omarchy-radio-atlas, MIT,
# Akshar Patel; the winner of Omarchy's first plugin competition): live radio from Radio Browser on a
# globe, opened from the bar, played by mpv through PipeWire with its own MPRIS bridge. An Omarchy
# Shell plugin, run unchanged where upstream's shell loads user plugins (~/.config/omarchy/plugins).
# Runs INSIDE the root as root; safe to run again. On by default (about 0.9 MiB for the plugin and
# 15 MiB of packages, mostly mpv); OMK_APPS_RADIO=0 leaves it out.
#
# Upstream installs it with `omarchy plugin add https://github.com/AksharP5/omarchy-radio-atlas.git
# --enable`: a git clone of the default branch's head, upstream's `omarchy-plugin-validate`, then
# the bar entry. omarkable takes the same steps with a pinned copy instead (the commit below, its
# tarball's sha256 checked, validated by upstream's own validator), because `plugin add` always takes
# whatever the head is that day and needs the running shell, and an install runs before any session:
#   /usr/local/lib/omarkable/radio-atlas/<version>/akshar.radio-atlas   the plugin, as upstream ships
#                                       it minus its preview images, tests and CI files
#   /usr/local/lib/omarkable/radio-atlas/current   link to that version's plugin folder
# omarkable's fixes to the pinned plugin are patches in apps/radio/patches (name order, each with the
# text of its upstream issue), applied with patch(1) and no fuzz before upstream's validator runs:
# to the downloaded tree, and to an installed copy of the same pin whenever the patch set changed,
# offline, so an update (which runs this configs only) brings a new patch along. Upstream's copy of
# every patched file stays in <version>/.omk-orig, so a new patch set starts from upstream's bytes;
# <version>/.patches.sha256 records the set applied. Never edit the plugin's files in place.
# omarkable-shell-profile links ~/.config/omarchy/plugins/akshar.radio-atlas to `current` once (a
# user's `omarchy plugin remove akshar.radio-atlas` stays removed) and keeps the plugin's panel loaded
# where PipeWire runs (full mode; shell-fallbacks.json, service "radio"); its globe is on the bar only
# while Radio Atlas is open or a station plays (service "radio-in-use", marked by the session's
# watcher below). Opened from the app grid's Radio Atlas tile or Omarchy menu > Trigger > Radio Atlas:
#   /usr/local/bin/omarkable-radio                              open, and the session's watcher
#   /usr/local/share/applications/org.omarkable.radio.desktop   the app grid tile
#   /etc/omarkable/autostart.d/60-radio.conf                    starts `omarkable-radio watch` E-ink: the globe is
# drawn only when something changes (a drag, a zoom, a pick, new stations); nothing animates while it
# sits open (docs/app-integration.md, "Radio Atlas").
#
# Usage:
#   bash install.sh             install or update it (every installer run keeps the pin current)
#   bash install.sh --remove    take the plugin off again (favorites and history stay in
#                               ~/.local/share/radio-atlas/; the session drops its link)
# Environment:
#   OMK_APPS_RADIO=0            do not install it (an installed copy stays until --remove)
#   OMK_DRY_RUN=1               print the plan, change nothing
#   OMK_APP_CONFIGS_ONLY=1      configs only: no pacman, no download (an update reruns the installer so)
#   OMK_RADIO_TARBALL=/path     use this already downloaded tarball (still checked against the sha256)
#   OMK_ROOT=DIR                tests: a scratch root; every path below is under it, no pacman
set -euo pipefail

# upstream commit 52424dd "docs: show the globe rotating between stations in the README (#97)"
# (2026-12-16), main after v0.2.0 (manifest version 0.2.0); its fixes for helper deadlines and
# Qt 6.12 colors came after the tag
RA_COMMIT=52424ddc7afec15e2ff97e325a62bf5556dde60b
RA_VER=0.2.0-52424dd
# GitHub's tarball of that commit (codeload and /archive/ gave the same bytes on 2026-12-27)
RA_SHA256=659ee8659d895a33e434c1840759ebfa7bb7909cf138911c82e5df040f28ae94
RA_URL=https://codeload.github.com/AksharP5/omarchy-radio-atlas/tar.gz/$RA_COMMIT
RA_ID=akshar.radio-atlas

HERE=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
DRY=${OMK_DRY_RUN:-0}
ROOT=${OMK_ROOT:-}
PREFIX=$ROOT/usr/local/lib/omarkable/radio-atlas
VDIR=$PREFIX/$RA_VER
PLUGIN=$VDIR/$RA_ID
CURRENT=$PREFIX/current
HELPER=$ROOT/usr/local/bin/omarkable-radio
DESKTOP=$ROOT/usr/local/share/applications/org.omarkable.radio.desktop
AUTOSTART=$ROOT/etc/omarkable/autostart.d/60-radio.conf
PATCHES=$HERE/patches

log() { printf 'omarkable-radio: %s\n' "$*" >&2; }
die() { log "error: $*"; exit 1; }
skip_fetch() { [ "${OMK_APP_CONFIGS_ONLY:-0}" = 1 ] || return 1; log "configs only: skipped $* (run this install.sh as root, online, for it)"; }
plan() { if [ "$DRY" = 1 ]; then log "dry run: would $*"; return 0; fi; log "$*"; return 1; }

if [ -z "$ROOT" ]; then
  [ "$(id -u)" = 0 ] || die "run as root inside the root"
fi
# What the plugin runs (its README's list; apps/radio/packages.txt): mpv, bubblewrap and socat are new
# in omarkable's root, the rest is there already (pacman --needed).
[ -f "$HERE/packages.txt" ] || die "missing $HERE/packages.txt"
RA_PKGS=$(sed 's/#.*//' "$HERE/packages.txt" | awk NF | tr '\n' ' ')

if [ "${1:-}" = --remove ]; then
  if [ -d "$PREFIX" ] || [ -L "$CURRENT" ]; then plan "remove $PREFIX" || rm -rf "${PREFIX:?}"; fi
  for f in "$HELPER" "$DESKTOP" "$AUTOSTART"; do
    if [ -e "$f" ]; then plan "remove $f" || rm -f "$f"; fi
  done
  [ "$DRY" = 1 ] || log "removed; stop a playing station first with radio-player stop; your favorites stay in ~/.local/share/radio-atlas/"
  exit 0
fi
[ $# -eq 0 ] || die "unknown argument: $1 (only --remove)"

if [ "${OMK_APPS_RADIO:-1}" = 0 ]; then
  log "left out (OMK_APPS_RADIO=0)"
  [ -e "$CURRENT" ] && log "an installed copy stays; take it off with: bash $HERE/install.sh --remove"
  exit 0
fi

# 1. The packages it runs (packages.txt; pacman, skipped in tests and for a configs-only run).
if [ -z "$ROOT" ]; then
  missing=""
  for p in $RA_PKGS; do pacman -Q "$p" >/dev/null 2>&1 || missing="$missing $p"; done
  # shellcheck disable=SC2086 # word splitting of the package list is intended
  if [ -n "$missing" ] && ! skip_fetch "installing${missing} (pacman)" && ! plan "install${missing} (pacman)"; then
    i=0
    while [ -e /var/lib/pacman/db.lck ]; do
      [ "$i" -ge 600 ] && die "pacman is locked (/var/lib/pacman/db.lck) for 10 minutes"
      sleep 1; i=$((i + 1))
    done
    OMARCHY_ALLOW_DIRECT_PACMAN=1 pacman -S --needed --noconfirm $missing ||
      OMARCHY_ALLOW_DIRECT_PACMAN=1 pacman -Syu --needed --noconfirm $missing ||
      die "could not install${missing}"
  fi
fi

# 2. The plugin at the pinned commit, its tarball checked, patched (apps/radio/patches), validated
#    by upstream's own validator.
patch_files() { local f; for f in "$PATCHES"/*.patch; do if [ -f "$f" ]; then echo "$f"; fi; done; }
PATCH_LIST=$(patch_files)
patch_set() { local f; for f in $PATCH_LIST; do cat "$f"; done; }
PATCH_ID=$(patch_set | sha256sum | cut -d' ' -f1)
NO_PATCHES=$(printf '' | sha256sum | cut -d' ' -f1)
have_pin() { [ -f "$PLUGIN/manifest.json" ] && [ "$(cat "$VDIR/.tarball.sha256" 2>/dev/null)" = "$RA_SHA256" ]; }
installed_patches() { cat "$VDIR/.patches.sha256" 2>/dev/null || echo "$NO_PATCHES"; }  # older installs: none
have_plugin() { have_pin && [ "$(installed_patches)" = "$PATCH_ID" ]; }
apply_patches() { # TREE ORIG: put upstream's files kept in ORIG back into TREE, then apply every patch
  local tree=$1 orig=$2 f p
  if [ -d "$orig" ]; then
    while IFS= read -r p; do cp -p "$orig/$p" "$tree/$p" || return 1; done < <(cd "$orig" && find . -type f)
  fi
  for f in $PATCH_LIST; do
    for p in $(sed -n 's|^+++ b/||p' "$f" | cut -f1); do
      [ -f "$tree/$p" ] || { log "$(basename "$f") changes $p, which the plugin does not have"; return 1; }
      if [ ! -f "$orig/$p" ]; then mkdir -p "$orig/$(dirname "$p")" && cp -p "$tree/$p" "$orig/$p" || return 1; fi
    done
    patch -d "$tree" -p1 -N -s -t -F 0 -i "$f" >&2 || { log "$(basename "$f") does not apply"; return 1; }
  done
  if [ -n "$(find "$tree" \( -name '*.orig' -o -name '*.rej' \) -print)" ]; then log "patch left .orig or .rej files"; return 1; fi
}
swap_in() { # $VDIR.omk-new becomes $VDIR: the old copy is renamed away first, then removed
  chmod -R u+rwX,go+rX,go-w "$VDIR.omk-new"
  rm -rf "${VDIR:?}.omk-old"
  if [ -e "$VDIR" ]; then mv "$VDIR" "$VDIR.omk-old"; fi
  mv "$VDIR.omk-new" "$VDIR"
  rm -rf "${VDIR:?}.omk-old"
}
patch_names() { local f n=""; for f in $PATCH_LIST; do n="$n $(basename "$f" .patch)"; done; echo "${n# }"; }
validator() { # upstream's omarchy-plugin-validate: on PATH, else in the Omarchy tree; none in tests
  command -v omarchy-plugin-validate 2>/dev/null && return 0
  [ -x "${OMARCHY_PATH:-/usr/share/omarchy}/bin/omarchy-plugin-validate" ] &&
    echo "${OMARCHY_PATH:-/usr/share/omarchy}/bin/omarchy-plugin-validate"
  return 0
}
if ! have_pin && ! skip_fetch "downloading Radio Atlas $RA_VER" && ! plan "download Radio Atlas $RA_VER into $PLUGIN"; then
  tmp=$(mktemp -d "${TMPDIR:-/var/tmp}/omk-radio.XXXXXX")
  trap 'rm -rf "$tmp"' EXIT
  if [ -n "${OMK_RADIO_TARBALL:-}" ]; then
    cp "$OMK_RADIO_TARBALL" "$tmp/ra.tar.gz"
  elif ! curl -fsSL --retry 3 -o "$tmp/ra.tar.gz" "$RA_URL"; then
    die "could not download $RA_URL (offline?); run this installer again once the tablet is online"
  fi
  got=$(sha256sum < "$tmp/ra.tar.gz" | cut -d' ' -f1)
  [ "$got" = "$RA_SHA256" ] || die "checksum mismatch for Radio Atlas $RA_VER (got $got)"
  mkdir -p "$tmp/x"
  tar -xzf "$tmp/ra.tar.gz" -C "$tmp/x" --strip-components=1 \
    --exclude='*/preview.gif' --exclude='*/preview.png' --exclude='*/tests' --exclude='*/.github' \
    --exclude='*/docs' --exclude='*/tools' --exclude='*/.gitignore'
  [ "$(jq -r .id "$tmp/x/manifest.json" 2>/dev/null)" = "$RA_ID" ] || die "the tarball holds no $RA_ID manifest"
  apply_patches "$tmp/x" "$tmp/orig" || die "a patch in $PATCHES does not apply to Radio Atlas $RA_VER; nothing installed"
  v=$(validator)
  if [ -n "$v" ]; then "$v" "$tmp/x" >/dev/null || die "upstream's omarchy-plugin-validate refused the plugin"; fi
  rm -rf "${VDIR:?}.omk-new"
  mkdir -p "$VDIR.omk-new"
  mv "$tmp/x" "$VDIR.omk-new/$RA_ID"
  if [ -d "$tmp/orig" ]; then mv "$tmp/orig" "$VDIR.omk-new/.omk-orig"; fi
  echo "$RA_SHA256" > "$VDIR.omk-new/.tarball.sha256"
  echo "$PATCH_ID" > "$VDIR.omk-new/.patches.sha256"
  swap_in
  log "installed Radio Atlas $RA_VER in $PLUGIN${PATCH_LIST:+ (patched: $(patch_names))}"
elif have_pin && ! have_plugin && ! plan "patch Radio Atlas $RA_VER in $PLUGIN (the patch set changed)"; then
  # the same pin with another patch set (an update, configs only): patch a copy of the installed one,
  # from upstream's bytes, offline; a patch that does not apply leaves the installed copy as it is
  rm -rf "${VDIR:?}.omk-new"
  cp -Rp "$VDIR" "$VDIR.omk-new"
  if ! apply_patches "$VDIR.omk-new/$RA_ID" "$VDIR.omk-new/.omk-orig"; then
    rm -rf "${VDIR:?}.omk-new"
    die "a patch in $PATCHES does not apply to the installed Radio Atlas $RA_VER; it stays as it was"
  fi
  v=$(validator)
  if [ -n "$v" ] && ! "$v" "$VDIR.omk-new/$RA_ID" >/dev/null; then
    rm -rf "${VDIR:?}.omk-new"
    die "upstream's omarchy-plugin-validate refused the patched plugin; the installed copy stays as it was"
  fi
  echo "$PATCH_ID" > "$VDIR.omk-new/.patches.sha256"
  swap_in
  names=$(patch_names)
  log "patched Radio Atlas $RA_VER in $PLUGIN (${names:-patches taken off})"
fi
if [ "$DRY" != 1 ] && have_plugin; then
  [ "$(readlink "$CURRENT" 2>/dev/null || true)" = "$RA_VER/$RA_ID" ] || { ln -sfn "$RA_VER/$RA_ID" "$CURRENT"; log "linked $CURRENT"; }
  for d in "$PREFIX"/*; do
    [ -d "$d" ] && [ ! -L "$d" ] && [ "$d" != "$VDIR" ] && { rm -rf "${d:?}"; log "removed old version $d"; }
  done
fi
# 3. The session's part: open, the watcher that puts the globe on the bar while Radio Atlas is in use,
#    the app grid tile and the autostart line (configs only too: an update brings them).
same() { [ -f "$2" ] && [ "$(sha256sum < "$1")" = "$(sha256sum < "$2")" ]; }
put() { # src dst mode: copy only when the content differs (a rerun changes nothing)
  if same "$1" "$2"; then [ "$DRY" = 1 ] || chmod "$3" "$2"; return 0; fi
  plan "install $2" && return 0
  mkdir -p "$(dirname "$2")" && install -m "$3" "$1" "$2.omk-new" && mv -f "$2.omk-new" "$2"
}
if [ "$DRY" = 1 ] || have_plugin; then
  put "$HERE/bin/omarkable-radio" "$HELPER" 0755
  put "$HERE/org.omarkable.radio.desktop" "$DESKTOP" 0644
  put "$HERE/autostart.conf" "$AUTOSTART" 0644
fi
if [ "$DRY" != 1 ] && have_plugin; then
  log "Radio Atlas $RA_VER ready: open it from the app grid or Omarchy menu > Trigger > Radio Atlas; its globe is on the bar while it plays (full mode: sound through Bluetooth headphones)"
fi
exit 0

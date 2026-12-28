#!/usr/bin/bash
# apps/discord/install.sh: Discord for omarkable through discordo (github.com/ayn2op/discordo, a
# Discord client for the terminal, GPL-3.0, run as a separate program). OPT-IN: third-party Discord
# clients are against Discord's Terms of Service, and Discord can limit or ban an account it sees
# using one, so nothing is installed unless the user asks for it (docs/messaging.md, "Discord").
# Runs INSIDE the root as root; safe to run again.
# Installs:
#   /usr/local/lib/omarkable/discordo/<version>/discordo   omarkable's build of the pinned upstream
#                                       commit (apps/discord/build.sh, reproducible), from omarkable's
#                                       release, SHA-256 checked, never kept in the repo
#   /usr/local/bin/discordo             link to that version
#   /usr/local/bin/omarkable-discord    opens discordo in its own terminal window, black on white
#   /usr/local/share/omarkable/discord/config.toml   the e-ink configuration (light theme, no
#                                       images, no typing redraws, silent); a user's own
#                                       ~/.config/discordo/config.toml wins over it
#   /usr/local/share/applications/org.omarkable.discord.desktop   the app grid tile "Discord"
# Usage:
#   OMK_APPS_DISCORD=1 bash install.sh   install (or update) Discord
#   bash install.sh                       update it when installed already; otherwise say how to opt
#                                         in and change nothing (the installers' loop runs every app)
#   bash install.sh --remove              take every file above off again (the login token stays in
#                                         the keyring until discordo's own log out removes it)
# Environment:
#   OMK_DRY_RUN=1                 print the plan, change nothing
#   OMK_APP_CONFIGS_ONLY=1        configs only: no download (an update reruns the installer so)
#   OMK_DISCORDO_BIN=/path        use this already built or downloaded binary (still checked)
set -euo pipefail

# upstream commit 976d758 "main: use the system time zone on Android" (2026-11-17), discordo's main
# (read by apps/discord/build.sh, which builds exactly this commit)
# shellcheck disable=SC2034
DISCORDO_COMMIT=976d7584f1a9db706c4304eba0d2b1782ffc4450
DISCORDO_VER=2026.11.17-976d758
# apps/discord/build.sh at that commit (Go 1.27.5, CGO off, tag no_voice); rebuilt twice, same bytes
DISCORDO_BIN_SHA256=b050bedbab1ce2172c73855b3e89e9b2e4e0dd8873e13ef6a469889ccb0bf9a8
DISCORDO_ASSET=discordo-linux-arm64
DISCORDO_URL=https://github.com/peconi/omarkable/releases/download/discordo-$DISCORDO_VER/$DISCORDO_ASSET

HERE=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
DRY=${OMK_DRY_RUN:-0}
ROOT=${OMK_ROOT:-}          # tests install into a scratch root; empty on the tablet
PREFIX=$ROOT/usr/local/lib/omarkable/discordo
BIN_DIR=$PREFIX/$DISCORDO_VER
LINK=$ROOT/usr/local/bin/discordo
HELPER=$ROOT/usr/local/bin/omarkable-discord
CONFIG=$ROOT/usr/local/share/omarkable/discord/config.toml
DESKTOP=$ROOT/usr/local/share/applications/org.omarkable.discord.desktop

log() { printf 'omarkable-discord: %s\n' "$*" >&2; }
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
  for f in "$DESKTOP" "$HELPER" "$LINK" "$CONFIG"; do
    if [ -e "$f" ] || [ -L "$f" ]; then plan "remove $f" || rm -f "$f"; fi
  done
  if [ -d "$PREFIX" ]; then plan "remove $PREFIX" || rm -rf "${PREFIX:?}"; fi
  end_grid
  [ "$DRY" = 1 ] || log "removed; your discordo settings in ~/.config/discordo (if any) are kept"
  exit 0
fi

# Opt-in: install only when asked; once installed, every rerun keeps it current.
if [ "${OMK_APPS_DISCORD:-0}" != 1 ] && [ ! -e "$HELPER" ]; then
  log "not installed (opt-in): Discord's terms forbid third-party clients and an account can be"
  log "limited or banned for using one. To install it anyway: OMK_APPS_DISCORD=1 bash $HERE/install.sh"
  exit 0
fi

for f in bin/omarkable-discord config.toml org.omarkable.discord.desktop; do
  [ -f "$HERE/$f" ] || die "missing $HERE/$f"
done

same() { [ -f "$2" ] && [ "$(sha256sum < "$1")" = "$(sha256sum < "$2")" ]; }
put() { # src dst mode: copy only when the content differs (a rerun changes nothing)
  if same "$1" "$2"; then [ "$DRY" = 1 ] || chmod "$3" "$2"; return 0; fi
  plan "install $2" && return 0
  mkdir -p "$(dirname "$2")" && install -m "$3" "$1" "$2.omk-new" && mv -f "$2.omk-new" "$2"
}

# 1. discordo, pinned and checksum-checked (about 30 MB; nothing of it is kept in the repo).
have_bin() { [ -x "$BIN_DIR/discordo" ] && echo "$DISCORDO_BIN_SHA256  $BIN_DIR/discordo" | sha256sum -c --quiet >/dev/null 2>&1; }
if ! have_bin && ! skip_fetch "downloading discordo $DISCORDO_VER" && ! plan "download discordo $DISCORDO_VER ($DISCORDO_ASSET) into $BIN_DIR"; then
  tmp=$(mktemp -d "${TMPDIR:-/var/tmp}/omk-discordo.XXXXXX")
  trap 'rm -rf "$tmp"' EXIT
  if [ -n "${OMK_DISCORDO_BIN:-}" ]; then
    cp "$OMK_DISCORDO_BIN" "$tmp/discordo"
  elif ! curl -fsSL --retry 3 -o "$tmp/discordo" "$DISCORDO_URL"; then
    die "could not download $DISCORDO_URL; build it with apps/discord/build.sh on a Linux computer and run again with OMK_DISCORDO_BIN=/path/to/$DISCORDO_ASSET"
  fi
  echo "$DISCORDO_BIN_SHA256  $tmp/discordo" | sha256sum -c --quiet || die "checksum mismatch for $DISCORDO_ASSET"
  mkdir -p "$BIN_DIR" && install -m 0755 "$tmp/discordo" "$BIN_DIR/discordo"
  log "installed $BIN_DIR/discordo"
fi
if [ "$DRY" != 1 ] && have_bin; then
  [ "$(readlink "$LINK" 2>/dev/null || true)" = "$BIN_DIR/discordo" ] || { mkdir -p "$(dirname "$LINK")"; ln -sfn "$BIN_DIR/discordo" "$LINK"; log "linked $LINK"; }
  for d in "$PREFIX"/*; do
    [ -d "$d" ] && [ "$d" != "$BIN_DIR" ] && { rm -rf "${d:?}"; log "removed old version $d"; }
  done
  [ -n "$ROOT" ] || "$LINK" -version >/dev/null || die "$LINK does not run"
fi

# 2. The window helper, the e-ink configuration and the app grid tile.
put "$HERE/bin/omarkable-discord" "$HELPER" 0755
put "$HERE/config.toml" "$CONFIG" 0644
new_tile=0
same "$HERE/org.omarkable.discord.desktop" "$DESKTOP" || new_tile=1
put "$HERE/org.omarkable.discord.desktop" "$DESKTOP" 0644
[ "$new_tile" = 1 ] && end_grid

[ "$DRY" = 1 ] || log "discordo $DISCORDO_VER ready: open Discord from the app grid (log in with the QR code and the Discord app on your phone)"

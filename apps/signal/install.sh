#!/usr/bin/bash
# apps/signal/install.sh: Signal for omarkable through gurk (gurk-rs, a Signal client for the
# terminal, AGPL-3.0, run as a separate program). Runs INSIDE the root as root; safe to run again.
# Installs:
#   /usr/local/lib/omarkable/gurk/<version>/gurk   the official aarch64 release binary (pinned
#                                                  GitHub release, SHA-256 checked, never kept in
#                                                  the repo)
#   /usr/local/bin/gurk                            link to that version
#   /usr/local/bin/omarkable-signal                opens gurk in its own terminal window; the first
#                                                  start shows the link QR code big, dark on white
#   /usr/local/share/applications/org.omarkable.signal.desktop   the app grid tile "Signal"
# Environment:
#   OMK_DRY_RUN=1                 print the plan, change nothing
#   OMK_APP_CONFIGS_ONLY=1  configs only: no pacman, no download (an update reruns the installer so)
#   OMK_GURK_TARBALL=/path        use this already downloaded release tarball (still checked)
set -euo pipefail

GURK_VER=0.11.0
# From the release's asset digests (GitHub API) and checked against a download on 2026-12-25.
GURK_ASSET=gurk-aarch64-unknown-linux-gnu.tar.gz
GURK_TAR_SHA256=fbdde2b0969119c0c0acc645e8abdd3dd45cd08c1cca431ef783d0308f769c57
GURK_BIN_SHA256=f28fa871791c2a6b02418df609eb8f6d28ecdfa1ecb72db7ea99da16769328fc
GURK_URL=https://github.com/boxdot/gurk-rs/releases/download/v$GURK_VER/$GURK_ASSET

HERE=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
DRY=${OMK_DRY_RUN:-0}
PREFIX=/usr/local/lib/omarkable/gurk
BIN_DIR=$PREFIX/$GURK_VER
LINK=/usr/local/bin/gurk
HELPER=/usr/local/bin/omarkable-signal
DESKTOP=/usr/local/share/applications/org.omarkable.signal.desktop

log() { printf 'omarkable-signal: %s\n' "$*" >&2; }
die() { log "error: $*"; exit 1; }
# Configs only (OMK_APP_CONFIGS_ONLY=1, as device/omk-apply.sh reruns the installer of an app an
# update changed): a package or download step that would run is skipped and logged; files as always.
skip_fetch() { [ "${OMK_APP_CONFIGS_ONLY:-0}" = 1 ] || return 1; log "configs only: skipped $* (run this install.sh as root, online, for it)"; }
plan() { if [ "$DRY" = 1 ]; then log "dry run: would $*"; return 0; fi; log "$*"; return 1; }

[ "$(id -u)" = 0 ] || die "run as root inside the root"
[ "$(uname -m)" = aarch64 ] || die "this installer pins the aarch64 build; machine is $(uname -m)"
for f in bin/omarkable-signal org.omarkable.signal.desktop; do
  [ -f "$HERE/$f" ] || die "missing $HERE/$f"
done

same() { [ -f "$2" ] && [ "$(sha256sum < "$1")" = "$(sha256sum < "$2")" ]; }
put() { # src dst mode: copy only when the content differs (a rerun changes nothing)
  if same "$1" "$2"; then [ "$DRY" = 1 ] || chmod "$3" "$2"; return 0; fi
  plan "install $2" && return 0
  install -D -m "$3" "$1" "$2.omk-new" && mv -f "$2.omk-new" "$2"
}

# 1. gurk, pinned and checksum-checked (44 MB unpacked; the tarball is not kept).
have_bin() { [ -x "$BIN_DIR/gurk" ] && echo "$GURK_BIN_SHA256  $BIN_DIR/gurk" | sha256sum -c --quiet >/dev/null 2>&1; }
if ! have_bin && ! skip_fetch "downloading gurk $GURK_VER" && ! plan "download gurk $GURK_VER ($GURK_ASSET) into $BIN_DIR"; then
  tmp=$(mktemp -d /var/tmp/omk-gurk.XXXXXX)
  trap 'rm -rf "$tmp"' EXIT
  if [ -n "${OMK_GURK_TARBALL:-}" ]; then
    cp "$OMK_GURK_TARBALL" "$tmp/$GURK_ASSET"
  else
    curl -fsSL --retry 3 -o "$tmp/$GURK_ASSET" "$GURK_URL"
  fi
  echo "$GURK_TAR_SHA256  $tmp/$GURK_ASSET" | sha256sum -c --quiet || die "checksum mismatch for $GURK_ASSET"
  tar -xzf "$tmp/$GURK_ASSET" -C "$tmp" gurk
  echo "$GURK_BIN_SHA256  $tmp/gurk" | sha256sum -c --quiet || die "checksum mismatch for the binary in $GURK_ASSET"
  install -D -m 0755 "$tmp/gurk" "$BIN_DIR/gurk"
  log "installed $BIN_DIR/gurk"
fi
if [ "$DRY" != 1 ] && have_bin; then
  [ "$(readlink "$LINK" 2>/dev/null || true)" = "$BIN_DIR/gurk" ] || { ln -sfn "$BIN_DIR/gurk" "$LINK"; log "linked $LINK"; }
  for d in "$PREFIX"/*; do
    [ -d "$d" ] && [ "$d" != "$BIN_DIR" ] && { rm -rf "${d:?}"; log "removed old version $d"; }
  done
  "$LINK" --version >/dev/null || die "$LINK does not run"
fi

# 2. The window helper and the app grid tile.
put "$HERE/bin/omarkable-signal" "$HELPER" 0755
new_tile=0
same "$HERE/org.omarkable.signal.desktop" "$DESKTOP" || new_tile=1
put "$HERE/org.omarkable.signal.desktop" "$DESKTOP" 0644
# The session's resident app grid lists the apps once when it starts; end it so the session starts
# it again with the new tile (as device/omk-apply.sh does). Seen on the tablet: no tile until then.
if [ "$new_tile" = 1 ] && [ "$DRY" != 1 ]; then
  pkill -u "${OMK_USER:-omk}" -x -f '/usr/bin/python3 /usr/local/bin/omarkable-grid --daemon' 2>/dev/null || true
fi

[ "$DRY" = 1 ] || log "$("$LINK" --version) ready: open Signal from the app grid (the first start links it to your phone)"

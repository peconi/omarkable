#!/usr/bin/bash
# apps/localsend/install.sh: LocalSend for omarkable. Runs INSIDE the chroot as root; safe to run again.
# Installs the official LocalSend CLI (pinned GitHub release, SHA-256 checked, never kept in the repo),
# tmux (the receiver runs in a detached tmux session), the session helper omarkable-localsend and
# the sway autostart snippet that starts the receiver with the session.
# Environment:
#   OMK_LOCALSEND_TARBALL=/path   use this already downloaded release tarball (still checksum-checked)
#   OMK_LOCALSEND_AUTOSTART=0     do not start the receiver with the session
#   OMK_APP_CONFIGS_ONLY=1  configs only: no pacman, no download (an update reruns the installer so)
#   OMK_USER=omk                  the session user (gets ~/Downloads)
set -euo pipefail

LS_VER=1.19.1
# From the release's asset digests (GitHub API) and checked against a download on 2026-12-24.
LS_ASSET=LocalSend-CLI-$LS_VER-linux-arm-64.tar.gz
LS_TAR_SHA256=2f472d5da0fe2cf941503506e687d5e6dcd02bd315265506e925ac5a86a2ba65
LS_BIN_SHA256=879cf101e941c25dd5f20fb546135a114ab1339401fb277733a431f2f1e636fc
LS_URL=https://github.com/localsend/localsend/releases/download/v$LS_VER/$LS_ASSET

HERE=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
PREFIX=/usr/local/lib/omarkable/localsend
BIN_DIR=$PREFIX/$LS_VER
LINK=/usr/local/bin/localsend-cli
HELPER=/usr/local/bin/omarkable-localsend
AUTOSTART_DIR=/etc/omarkable/autostart.d
AUTOSTART=$AUTOSTART_DIR/50-localsend.conf
U=${OMK_USER:-omk}

log() { printf 'omarkable-localsend: %s\n' "$*" >&2; }
die() { log "error: $*"; exit 1; }
# Configs only (OMK_APP_CONFIGS_ONLY=1, as device/omk-apply.sh reruns the installer of an app an
# update changed): a package or download step that would run is skipped and logged; files as always.
skip_fetch() { [ "${OMK_APP_CONFIGS_ONLY:-0}" = 1 ] || return 1; log "configs only: skipped $* (run this install.sh as root, online, for it)"; }

[ "$(id -u)" = 0 ] || die "run as root inside the chroot"
[ "$(uname -m)" = aarch64 ] || die "this installer pins the aarch64 build; machine is $(uname -m)"
[ -f "$HERE/bin/omarkable-localsend" ] || die "missing $HERE/bin/omarkable-localsend"

# Copy only when the content differs, so a rerun changes nothing. Prints what changed.
# (sha256sum, not cmp: the chroot's base set has no diffutils.)
same() { [ -f "$2" ] && [ "$(sha256sum < "$1")" = "$(sha256sum < "$2")" ]; }
put() { # src dst mode
  if same "$1" "$2"; then chmod "$3" "$2"; return 0; fi
  install -D -m "$3" "$1" "$2.omk-new" && mv -f "$2.omk-new" "$2"
  log "installed $2"
}

# 1. tmux from the Arch Linux ARM repos (also in packages/default.txt).
if ! pacman -Q tmux >/dev/null 2>&1 && ! skip_fetch "installing tmux (pacman)"; then
  log "installing tmux"
  # A stale sync database 404s on download; then refresh with a full upgrade (no partial upgrades).
  pacman -S --needed --noconfirm tmux || pacman -Syu --needed --noconfirm tmux
fi

# 2. The official LocalSend CLI, pinned and checksum-checked.
have_bin() { [ -x "$BIN_DIR/localsend-cli" ] && echo "$LS_BIN_SHA256  $BIN_DIR/localsend-cli" | sha256sum -c --quiet >/dev/null 2>&1; }
if ! have_bin && skip_fetch "downloading LocalSend CLI $LS_VER"; then
  :   # the installed CLI and its link stay as they are
elif ! have_bin; then
  tmp=$(mktemp -d /var/tmp/omk-localsend.XXXXXX)
  trap 'rm -rf "$tmp"' EXIT
  if [ -n "${OMK_LOCALSEND_TARBALL:-}" ]; then
    cp "$OMK_LOCALSEND_TARBALL" "$tmp/$LS_ASSET"
  else
    log "downloading LocalSend CLI $LS_VER"
    curl -fsSL --retry 3 -o "$tmp/$LS_ASSET" "$LS_URL"
  fi
  echo "$LS_TAR_SHA256  $tmp/$LS_ASSET" | sha256sum -c --quiet || die "checksum mismatch for $LS_ASSET"
  tar -xzf "$tmp/$LS_ASSET" -C "$tmp" localsend-cli
  echo "$LS_BIN_SHA256  $tmp/localsend-cli" | sha256sum -c --quiet || die "checksum mismatch for the binary in $LS_ASSET"
  install -D -m 0755 "$tmp/localsend-cli" "$BIN_DIR/localsend-cli"
  log "installed $BIN_DIR/localsend-cli"
fi
# Point the command at this version and drop older versions (unless configs only skipped it).
if have_bin; then
  [ "$(readlink "$LINK" 2>/dev/null || true)" = "$BIN_DIR/localsend-cli" ] || { ln -sfn "$BIN_DIR/localsend-cli" "$LINK"; log "linked $LINK"; }
  for d in "$PREFIX"/*; do
    [ -d "$d" ] && [ "$d" != "$BIN_DIR" ] && { rm -rf "${d:?}"; log "removed old version $d"; }
  done
  "$LINK" --version >/dev/null || die "$LINK does not run"
fi

# 3. Session helper (receiver, bar status, send) and the sway autostart snippet.
put "$HERE/bin/omarkable-localsend" "$HELPER" 0755
if [ "${OMK_LOCALSEND_AUTOSTART:-1}" = 0 ]; then
  [ -e "$AUTOSTART" ] && { rm -f "$AUTOSTART"; log "removed $AUTOSTART"; }
elif [ -d "$AUTOSTART_DIR" ]; then
  put "$HERE/autostart.conf" "$AUTOSTART" 0644
else
  log "warning: $AUTOSTART_DIR missing (rootfs not set up?); start the receiver with: omarkable-localsend start"
fi

# 4. The session user's download folder (the helper writes its config.toml on first start).
if id "$U" >/dev/null 2>&1; then
  H=$(getent passwd "$U" | cut -d: -f6)
  [ -d "$H/Downloads" ] || install -d -o "$U" -g "$U" -m 0755 "$H/Downloads"
fi

log "LocalSend CLI $("$LINK" --version | awk '{print $2}') ready: receive into ~/Downloads, send with omarkable-localsend send"

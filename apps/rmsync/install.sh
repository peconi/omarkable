#!/usr/bin/bash
# apps/rmsync/install.sh: reMarkable cloud sync for omarkable. Runs INSIDE the chroot (or the full-mode
# root) as root; safe to run again. Installs:
#   /usr/local/lib/omarkable/rmsync/rmapi-VER/rmapi   rmapi by ddvk (AGPL-3.0), the pinned GitHub release,
#                                                    SHA-256 checked, never kept in the repo; run as a
#                                                    separate program, unmodified
#   /usr/local/lib/omarkable/rmsync/rmapi            link to the current version
#   /usr/local/lib/omarkable/rmsync/venv/            Python venv with rmscene and rmc (MIT), hash-pinned
#   /usr/local/bin/omarkable-rmsync                  the CLI and TUI (bin/omarkable-rmsync)
#   /usr/local/share/applications/org.omarkable.rmsync.desktop   app grid entry "reMarkable"
#   /usr/lib/systemd/user/omarkable-rmsync.{service,timer}   the quiet daily sync, enabled for every
#                                                    user (/etc/systemd/user/timers.target.wants)
#   /etc/omarkable/autostart.d/60-rmsync.conf        the session start: a restored pairing's first
#                                                    sync, or one when the last is a day old
# plus python, librsvg (rsvg-convert) and fzf from the Arch Linux ARM repositories.
# Environment:
#   OMK_DRY_RUN=1                print the plan, change nothing
#   OMK_APP_CONFIGS_ONLY=1  configs only: no pacman, no download (an update reruns the installer so)
#   OMK_RMSYNC_RMAPI_TARBALL=F   use this already downloaded rmapi release tarball (still checksum-checked)
set -euo pipefail

RMAPI_VER=0.0.35
# From the release's asset digests (GitHub API, matching a download on 2026-12-25). x86_64 is
# pinned too so the installer can be tested in an x86_64 Arch root; the tablet uses aarch64.
case "$(uname -m)" in
  aarch64) RMAPI_ASSET=rmapi-linux-arm64.tar.gz
           TAR_SHA256=645c170d8119b4dcb652cf79612e362fcb032dc0e5869ff520eec1324da39637
           BIN_SHA256=544da553a210051e5d0ade2bd24d16c30fa6fa7236215b460c6b7f6d62ec3029 ;;
  x86_64)  RMAPI_ASSET=rmapi-linux-amd64.tar.gz
           TAR_SHA256=117616151d11937446ead6972b0934f97155443087f8406141db38fd1ac8fb25
           BIN_SHA256=330411631afdbc2a8ab9427f89e19725cd7421e20980612b41398b563fb0103f ;;
  *) printf 'omarkable-rmsync: error: no pinned rmapi build for %s\n' "$(uname -m)" >&2; exit 1 ;;
esac
RMAPI_URL=https://github.com/ddvk/rmapi/releases/download/v$RMAPI_VER/$RMAPI_ASSET

HERE=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
DRY=${OMK_DRY_RUN:-0}
PREFIX=/usr/local/lib/omarkable/rmsync
RMAPI_DIR=$PREFIX/rmapi-$RMAPI_VER
VENV=$PREFIX/venv
CLI=/usr/local/bin/omarkable-rmsync
DESKTOP=/usr/local/share/applications/org.omarkable.rmsync.desktop
UNITS=/usr/lib/systemd/user
TIMER_WANT=/etc/systemd/user/timers.target.wants/omarkable-rmsync.timer
AUTOSTART_DIR=/etc/omarkable/autostart.d
PKGS="python librsvg fzf"

log() { printf 'omarkable-rmsync: %s\n' "$*" >&2; }
die() { log "error: $*"; exit 1; }
# Configs only (OMK_APP_CONFIGS_ONLY=1, as device/omk-apply.sh reruns the installer of an app an
# update changed): a package or download step that would run is skipped and logged; files as always.
skip_fetch() { [ "${OMK_APP_CONFIGS_ONLY:-0}" = 1 ] || return 1; log "configs only: skipped $* (run this install.sh as root, online, for it)"; }
# plan "what": in a dry run print it and return 0 (skip the step); otherwise log it and return 1 (do it).
plan() { if [ "$DRY" = 1 ]; then log "dry run: would $*"; return 0; fi; log "$*"; return 1; }

[ "$(id -u)" = 0 ] || die "run as root inside the chroot"
[ -f /etc/arch-release ] && command -v pacman >/dev/null || die "not an Arch Linux (ARM) root"
for f in bin/omarkable-rmsync org.omarkable.rmsync.desktop requirements.txt requirements-build.txt \
         omarkable-rmsync.service omarkable-rmsync.timer autostart.conf; do
  [ -f "$HERE/$f" ] || die "missing $HERE/$f"
done

# Copy only when the content differs, so a rerun changes nothing (no diffutils in the base set).
same() { [ -f "$2" ] && [ "$(sha256sum < "$1")" = "$(sha256sum < "$2")" ]; }
put() { # src dst mode
  if same "$1" "$2"; then [ "$DRY" = 1 ] || chmod "$3" "$2"; return 0; fi
  plan "install $2" && return 0
  install -D -m "$3" "$1" "$2.omk-new" && mv -f "$2.omk-new" "$2"
}

# 1. Packages from the Arch Linux ARM repositories.
missing=""
for p in $PKGS; do pacman -Q "$p" >/dev/null 2>&1 || missing="$missing $p"; done
if [ -n "$missing" ] && ! skip_fetch "installing$missing (pacman)" && ! plan "install$missing (pacman)"; then
  i=0
  while [ -e /var/lib/pacman/db.lck ]; do
    [ "$i" -ge 600 ] && die "pacman is locked (/var/lib/pacman/db.lck) for 10 minutes"
    sleep 5; i=$((i + 5))
  done
  # shellcheck disable=SC2086  # word splitting of the package list is wanted
  # A stale sync database 404s on download; then refresh with a full upgrade (no partial upgrades).
  pacman -S --needed --noconfirm $missing || pacman -Syu --needed --noconfirm $missing
fi

# 2. rmapi, pinned and checksum-checked; a separate program we only run (AGPL-3.0, source at
#    https://github.com/ddvk/rmapi/tree/v$RMAPI_VER).
have_rmapi() { [ -x "$RMAPI_DIR/rmapi" ] && echo "$BIN_SHA256  $RMAPI_DIR/rmapi" | sha256sum -c --quiet >/dev/null 2>&1; }
if ! have_rmapi && ! skip_fetch "downloading rmapi $RMAPI_VER" && ! plan "download rmapi $RMAPI_VER ($RMAPI_ASSET) and check its SHA-256"; then
  tmp=$(mktemp -d /var/tmp/omk-rmsync.XXXXXX)
  trap 'rm -rf "$tmp"' EXIT
  if [ -n "${OMK_RMSYNC_RMAPI_TARBALL:-}" ]; then
    cp "$OMK_RMSYNC_RMAPI_TARBALL" "$tmp/$RMAPI_ASSET"
  else
    curl -fsSL --retry 3 -o "$tmp/$RMAPI_ASSET" "$RMAPI_URL"
  fi
  echo "$TAR_SHA256  $tmp/$RMAPI_ASSET" | sha256sum -c --quiet || die "checksum mismatch for $RMAPI_ASSET"
  tar -xzf "$tmp/$RMAPI_ASSET" -C "$tmp" rmapi
  echo "$BIN_SHA256  $tmp/rmapi" | sha256sum -c --quiet || die "checksum mismatch for the binary in $RMAPI_ASSET"
  install -D -m 0755 "$tmp/rmapi" "$RMAPI_DIR/rmapi"
  log "installed $RMAPI_DIR/rmapi"
fi
if [ "$DRY" != 1 ] && have_rmapi; then
  [ "$(readlink "$PREFIX/rmapi" 2>/dev/null || true)" = "$RMAPI_DIR/rmapi" ] || { ln -sfn "$RMAPI_DIR/rmapi" "$PREFIX/rmapi"; log "linked $PREFIX/rmapi"; }
  for d in "$PREFIX"/rmapi-*; do
    [ -d "$d" ] && [ "$d" != "$RMAPI_DIR" ] && { rm -rf "${d:?}"; log "removed old rmapi $d"; }
  done
  "$PREFIX/rmapi" version >/dev/null || die "$PREFIX/rmapi does not run"
fi

# 3. The venv with rmscene and rmc, every file hash-pinned (requirements*.txt). Rebuilt only when
#    the pins or the system Python change. rmc comes from a pinned commit (its PyPI release still
#    wants rmscene 0.6), built with the pinned poetry-core and no build isolation.
stamp=$(cat "$HERE/requirements-build.txt" "$HERE/requirements.txt" | sha256sum | cut -c1-16)
pyver=$(python3 -c 'import sys; print("%d.%d" % sys.version_info[:2])' 2>/dev/null || echo none)
want="$stamp $pyver"
if [ "$(cat "$VENV/.omk-stamp" 2>/dev/null)" != "$want" ] && ! skip_fetch "rebuilding $VENV (pip downloads)" && ! plan "build $VENV (rmscene, rmc; Python $pyver)"; then
  rm -rf "$VENV.omk-new"
  python3 -m venv "$VENV.omk-new"
  pipi() { "$VENV.omk-new/bin/python3" -m pip install --quiet --disable-pip-version-check --no-input \
    --require-hashes --no-deps "$@"; }
  pipi -r "$HERE/requirements-build.txt"
  pipi --no-build-isolation -r "$HERE/requirements.txt"
  "$VENV.omk-new/bin/python3" -m pip check --disable-pip-version-check >/dev/null || die "the venv's dependencies do not fit together"
  "$VENV.omk-new/bin/python3" -c 'import rmscene, rmc.exporters.svg' || die "rmscene/rmc do not import"
  echo "$want" > "$VENV.omk-new/.omk-stamp"
  # venvs hard-code their path: build under .omk-new, then fix the activation scripts on the move.
  rm -rf "$VENV.omk-old"
  [ -d "$VENV" ] && mv "$VENV" "$VENV.omk-old"
  mv "$VENV.omk-new" "$VENV"
  grep -rlF "$VENV.omk-new" "$VENV/bin" 2>/dev/null | while IFS= read -r f; do sed -i "s|$VENV.omk-new|$VENV|g" "$f"; done
  rm -rf "$VENV.omk-old"
  "$VENV/bin/python3" -c 'import rmscene, rmc' || die "$VENV does not work after the move"
  log "built $VENV"
fi

# 4. The CLI and the app grid entry.
put "$HERE/bin/omarkable-rmsync" "$CLI" 0755
put "$HERE/org.omarkable.rmsync.desktop" "$DESKTOP" 0644
# 5. The quiet sync: the daily user timer for every user (what `systemctl --global enable` makes, by
#    hand: no systemd runs in a chroot), and the session start's run. Both skip quietly when
#    `omarkable-rmsync auto off`, offline or on a low battery; neither writes to the cloud.
put "$HERE/omarkable-rmsync.service" "$UNITS/omarkable-rmsync.service" 0644
put "$HERE/omarkable-rmsync.timer" "$UNITS/omarkable-rmsync.timer" 0644
if [ "$(readlink "$TIMER_WANT" 2>/dev/null || true)" != "$UNITS/omarkable-rmsync.timer" ] \
   && ! plan "enable omarkable-rmsync.timer for every user ($TIMER_WANT)"; then
  mkdir -p "${TIMER_WANT%/*}" && ln -sfn "$UNITS/omarkable-rmsync.timer" "$TIMER_WANT"
fi
if [ -d "$AUTOSTART_DIR" ]; then
  put "$HERE/autostart.conf" "$AUTOSTART_DIR/60-rmsync.conf" 0644
else
  log "warning: $AUTOSTART_DIR missing (rootfs not set up?); no first sync at session start"
fi

if [ "$DRY" != 1 ]; then
  log "ready: $("$CLI" --version), rmapi $("$PREFIX/rmapi" version 2>/dev/null | tr -d '\n'). Pair with: omarkable-rmsync pair"
fi

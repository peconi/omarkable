#!/usr/bin/bash
# apps/usbmode/install.sh: USB modes for omarkable (Settings > USB: Network, Drive, reMarkable
# files). Runs INSIDE the root as root; safe to run again. Installs:
#   /usr/local/bin/omarkable-usbmode                       the switch (root; the session user runs it
#                                                          through sudo)
#   /etc/sudoers.d/50-omarkable-usbmode                    that sudo rule
#   /etc/systemd/system/omarkable-usbmode.service          at start: Network, ~/Drive mounted
#                                                          (enabled in full mode only)
#   dosfstools, mtools, exfatprogs (pacman)                the exFAT drive, the FAT copy of the
#                                                          reMarkable mirror (mtools: no mount)
# The modes themselves work in full mode on omarkable's kernel v6.12.49-omk3 or later, which has the
# USB drive function built in (docs/usb.md); elsewhere Settings shows why not.
# Environment:
#   OMK_DRY_RUN=1      print the plan, change nothing
#   OMK_APP_CONFIGS_ONLY=1  configs only: no pacman, no download (an update reruns the installer so)
#   OMK_USER=omk       the session user
set -euo pipefail

HERE=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
DRY=${OMK_DRY_RUN:-0}
U=${OMK_USER:-omk}
CLI=/usr/local/bin/omarkable-usbmode
SUDOERS=/etc/sudoers.d/50-omarkable-usbmode
UNIT=/etc/systemd/system/omarkable-usbmode.service

log() { printf 'omarkable-usbmode: %s\n' "$*" >&2; }
die() { log "error: $*"; exit 1; }
# Configs only (OMK_APP_CONFIGS_ONLY=1, as device/omk-apply.sh reruns the installer of an app an
# update changed): a package or download step that would run is skipped and logged; files as always.
skip_fetch() { [ "${OMK_APP_CONFIGS_ONLY:-0}" = 1 ] || return 1; log "configs only: skipped $* (run this install.sh as root, online, for it)"; }

[ "$(id -u)" = 0 ] || die "run as root inside the root"
for f in bin/omarkable-usbmode sudoers omarkable-usbmode.service; do
  [ -f "$HERE/$f" ] || die "missing $HERE/$f"
done

same() { [ -f "$2" ] && [ "$(sha256sum < "$1")" = "$(sha256sum < "$2")" ]; }
put() { # src dst mode: copy only when the content differs (a rerun changes nothing)
  if same "$1" "$2"; then [ "$DRY" = 1 ] || chmod "$3" "$2"; return 0; fi
  if [ "$DRY" = 1 ]; then log "dry run: would install $2"; return 0; fi
  install -D -m "$3" "$1" "$2.omk-new" && mv -f "$2.omk-new" "$2"
  log "installed $2"
}

# 1. FAT and exFAT tools (about 2.5 MB together).
missing=""
for p in dosfstools mtools exfatprogs; do pacman -Q "$p" >/dev/null 2>&1 || missing="$missing $p"; done
if [ -n "$missing" ] && ! skip_fetch "installing$missing (pacman)"; then
  if [ "$DRY" = 1 ]; then
    log "dry run: would install$missing"
  else
    i=0
    while [ -e /var/lib/pacman/db.lck ]; do
      [ "$i" -ge 600 ] && die "pacman is locked (/var/lib/pacman/db.lck) for 10 minutes"
      sleep 5; i=$((i + 5))
    done
    log "installing$missing"
    # shellcheck disable=SC2086
    pacman -S --needed --noconfirm $missing || pacman -Syu --needed --noconfirm $missing
  fi
fi

# 2. The switch and its sudo rule.
put "$HERE/bin/omarkable-usbmode" "$CLI" 0755
if id "$U" >/dev/null 2>&1; then
  tmp=$(mktemp /var/tmp/omk-usbmode-sudoers.XXXXXX)
  trap 'rm -f "$tmp"' EXIT
  sed "s/^omk /$U /" "$HERE/sudoers" > "$tmp"
  if command -v visudo >/dev/null 2>&1 && ! visudo -cqf "$tmp"; then
    die "the sudoers template does not parse"
  fi
  put "$tmp" "$SUDOERS" 0440
else
  log "warning: no user $U; skipping the sudo rule (run omarkable-usbmode as root)"
fi

# 3. Full mode (a booted root with omarkable's USB gadget): the start unit.
if [ -x /usr/lib/omarkable/full/usb-gadget ] && [ -d /run/systemd/system ]; then
  put "$HERE/omarkable-usbmode.service" "$UNIT" 0644
  if [ "$DRY" != 1 ]; then
    systemctl daemon-reload
    systemctl is-enabled --quiet omarkable-usbmode.service 2>/dev/null || { systemctl enable --quiet omarkable-usbmode.service; log "enabled omarkable-usbmode.service"; }
  fi
else
  log "light mode: the USB cable stays the reMarkable's network link (USB modes are a full-mode feature)"
fi
[ "$DRY" = 1 ] || "$CLI" status | sed 's/^/omarkable-usbmode: /' >&2 || true

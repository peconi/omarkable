#!/usr/bin/bash
# apps/tailscale/install.sh: Tailscale on the tablet (docs/guide/tailscale.md). Runs INSIDE the root as root
# (light root at install time, which the full-mode slot is copied from, or the booted slot through
# device/omk-sync.sh); safe to run again; OMK_DRY_RUN=1 only prints. The tailscale package itself comes
# with the default set (apps/defaults/default.txt).
# Installs:
#   qrencode (packages.txt)                         the sign-in window's QR code
#   /usr/local/bin/tailscale                        the CLI against omarkable's daemon; 'up' starts it and
#                                                   shows the sign-in window (bin/tailscale)
#   /usr/local/bin/omarkable-tailscale              the daemon: full mode upstream's tailscaled.service on
#                                                   the kernel's TUN device (userspace networking where the
#                                                   kernel has none), light mode the session user's
#                                                   userspace daemon
#   /usr/local/bin/omarkable-tailscale-login        the sign-in window: QR code, link, notification
#   /usr/local/bin/omarchy-launch-browser           shim: upstream's Tailscale panel's sign-in link opens
#                                                   the sign-in window; everything else upstream's script
#   /etc/systemd/system/tailscaled.service.d/10-omarkable.conf
#                                                   full mode: after the data partition's apps, TUN or
#                                                   userspace, the session user as operator
#   /etc/sudoers.d/omarkable-tailscale              full mode: the session user may run exactly
#                                                   'systemctl enable --now tailscaled.service'
#   /usr/local/lib/omarkable/tailscale/iptables-legacy/{iptables,ip6tables}
#                                                   links to the legacy iptables, first on tailscaled's PATH
#                                                   where the kernel lacks nftables (omarkable's kernel)
#   /etc/omarkable/autostart.d/60-tailscale.conf    light mode: the daemon with the session once logged in
# tailscaled.service is not enabled here: the first 'tailscale up' (the bar's toggle) enables it, as
# upstream's Install > Service > Tailscale does.
# Environment:
#   OMK_DRY_RUN=1           print what would change, change nothing
#   OMK_APP_CONFIGS_ONLY=1  configs only: no pacman, no download (an update reruns the installer so)
#   OMK_USER=omk            the session user
set -euo pipefail

HERE=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
DRY=${OMK_DRY_RUN:-0}
U=${OMK_USER:-omk}
R=${OMK_ROOT:-}            # tests: a scratch root; every path below is under it
BIN=$R/usr/local/bin
DROPIN=$R/etc/systemd/system/tailscaled.service.d/10-omarkable.conf
SUDOERS=$R/etc/sudoers.d/omarkable-tailscale
LEGACY=$R/usr/local/lib/omarkable/tailscale/iptables-legacy
AUTOSTART=$R/etc/omarkable/autostart.d

log() { printf 'omarkable-tailscale: %s\n' "$*" >&2; }
die() { log "error: $*"; exit 1; }
skip_fetch() { [ "${OMK_APP_CONFIGS_ONLY:-0}" = 1 ] || return 1; log "configs only: skipped $* (run this install.sh as root, online, for it)"; }
plan() { if [ "$DRY" = 1 ]; then log "dry run: would $*"; return 0; fi; log "$*"; return 1; }

[ -n "$R" ] || [ "$(id -u)" = 0 ] || die "run as root inside the root"
for f in bin/tailscale bin/omarkable-tailscale bin/omarkable-tailscale-login bin/omarchy-launch-browser \
         config/tailscaled-omarkable.conf config/sudoers-tailscale config/autostart-tailscale.conf packages.txt; do
  [ -f "$HERE/$f" ] || die "missing $HERE/$f"
done
case "$U" in ''|*[!a-z0-9_-]*) die "OMK_USER must be a plain user name" ;; esac

sum() { sha256sum < "$1" 2>/dev/null || shasum -a 256 < "$1"; }
same() { [ -f "$2" ] && [ "$(sum "$1")" = "$(sum "$2")" ]; }
put() { # src dst mode
  if same "$1" "$2"; then [ "$DRY" = 1 ] || chmod "$3" "$2"; return 0; fi
  plan "install ${2#"$R"}" && return 0
  mkdir -p "$(dirname "$2")"
  install -m "$3" "$1" "$2.omk-new" && mv -f "$2.omk-new" "$2"
}
link() { # target dst
  [ "$(readlink "$2" 2>/dev/null)" = "$1" ] && return 0
  plan "link ${2#"$R"} -> $1" && return 0
  mkdir -p "$(dirname "$2")"
  ln -sfn "$1" "$2"
}
tmp=$(mktemp -d "${TMPDIR:-/var/tmp}/omk-tailscale.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

# 1. Packages (skipped in tests: OMK_ROOT set).
pkgs=$(sed 's/#.*//' "$HERE/packages.txt" | awk NF)
if [ -z "$R" ]; then
  missing=""
  for p in $pkgs; do pacman -Q "$p" >/dev/null 2>&1 || missing="$missing $p"; done
  if [ -n "$missing" ] && ! skip_fetch "installing${missing} (pacman)" && ! plan "install${missing} (pacman)"; then
    i=0
    while [ -e /var/lib/pacman/db.lck ]; do
      [ "$i" -ge 600 ] && die "pacman is locked (/var/lib/pacman/db.lck) for 10 minutes"
      sleep 5; i=$((i + 5))
    done
    # shellcheck disable=SC2086 # one word per package
    pacman -S --needed --noconfirm $missing || pacman -Syu --needed --noconfirm $missing || log "warning: could not install${missing}; the sign-in window shows the link without a QR code"
  fi
fi

# 2. The CLI wrapper, the daemon helper, the sign-in window and the browser shim. A running tailscaled
#    restarts (step 5) only when what starts it changed.
dchanged=0
{ same "$HERE/bin/omarkable-tailscale" "$BIN/omarkable-tailscale" && same "$HERE/config/tailscaled-omarkable.conf" "$DROPIN"; } || dchanged=1
put "$HERE/bin/tailscale" "$BIN/tailscale" 0755
put "$HERE/bin/omarkable-tailscale" "$BIN/omarkable-tailscale" 0755
put "$HERE/bin/omarkable-tailscale-login" "$BIN/omarkable-tailscale-login" 0755
put "$HERE/bin/omarchy-launch-browser" "$BIN/omarchy-launch-browser" 0755

# 3. Full mode: upstream's tailscaled.service with omarkable's drop-in, its one sudo rule, legacy iptables.
put "$HERE/config/tailscaled-omarkable.conf" "$DROPIN" 0644
sed "s/^omk /$U /" "$HERE/config/sudoers-tailscale" > "$tmp/sudoers"
if [ -z "$R" ] && command -v visudo >/dev/null 2>&1 && ! visudo -cqf "$tmp/sudoers"; then
  log "warning: visudo rejects the sudo rule; not installed (the bar's toggle then needs: sudo systemctl enable --now tailscaled)"
else
  put "$tmp/sudoers" "$SUDOERS" 0440
fi
link /usr/bin/iptables-legacy "$LEGACY/iptables"
link /usr/bin/ip6tables-legacy "$LEGACY/ip6tables"

# 4. Light mode: the daemon with the session once logged in.
if [ -d "$AUTOSTART" ]; then put "$HERE/config/autostart-tailscale.conf" "$AUTOSTART/60-tailscale.conf" 0644; fi

# 5. In a booted root, systemd reads the drop-in now; a running tailscaled restarts into it.
booted=0
[ -z "$R" ] && [ -d /run/systemd/system ] && [ "$(stat -L -c %d:%i / 2>/dev/null)" = "$(stat -L -c %d:%i /proc/1/root 2>/dev/null)" ] && booted=1
if [ "$booted" = 1 ] && [ "$DRY" != 1 ]; then
  systemctl daemon-reload
  if [ "$dchanged" = 1 ] && systemctl is-active --quiet tailscaled.service; then
    systemctl restart tailscaled.service || log "warning: tailscaled did not restart"
  fi
fi

if [ "$DRY" = 1 ]; then log "dry run: nothing changed"; else log "ready: tailscale up (or the bar's Tailscale toggle) shows the sign-in"; fi

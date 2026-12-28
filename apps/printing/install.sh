#!/usr/bin/bash
# apps/printing/install.sh: network printing the Omarchy way. Runs INSIDE the root as root (the light
# root at install time, which the full-mode slot is copied from, or the booted slot through
# device/omk-sync.sh --apps); safe to run again; OMK_DRY_RUN=1 only prints.
# What upstream Omarchy does, and so what this does:
#   packages        the Printing section of apps/defaults/default.txt (upstream's omarchy-base.packages
#                   set: avahi, nss-mdns, cups, cups-filters, ghostscript, cups-pk-helper,
#                   system-config-printer); no cups-browsed and no cups-pdf, which upstream removed
#   services        cups.socket and cups.path (CUPS starts on demand), avahi-daemon.service
#                   (upstream's install/config/enable-services.sh); a booted root also starts them
#   /etc/cups/cups-files.conf
#                   upstream's hardened policy from omarchy-settings (the desktop user is not a CUPS
#                   administrator; Print Settings goes through cups-pk-helper and polkit), installed
#                   once the cups package owns the file, exactly as omarchy-settings' own scriptlet
#                   does; without omarchy-settings, cups keeps its own
#   /etc/nsswitch.conf
#                   the hosts line with mdns_minimal before resolve (printer.local names): upstream's
#                   file from omarchy-settings when the root has none of its own with mdns_minimal,
#                   else that line edited in place
#   /etc/polkit-1/rules.d/50-omarkable-printing.rules
#                   the session user may use cups-pk-helper's actions without a prompt (the user has
#                   no password and no logind session; config/polkit-printing.rules)
# Driverless printers (IPP Everywhere, AirPrint) need nothing more: CUPS lists them as temporary queues
# and the GTK Print dialog shows them. Light mode runs no service of the root beside the reMarkable
# OS, so printing works in full mode (docs/guide/printing.md).
# Environment:
#   OMK_DRY_RUN=1   print what would change, change nothing
#   OMK_APP_CONFIGS_ONLY=1  configs only: no pacman, no download (an update reruns the installer so)
#   OMK_USER=omk    the session user
#   OMK_ROOT=DIR    tests: a scratch root; every path below is under it, no pacman, no ownership
set -euo pipefail

HERE=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
DRY=${OMK_DRY_RUN:-0}
U=${OMK_USER:-omk}
R=${OMK_ROOT:-}
DEFAULTS=$HERE/../defaults/default.txt
OVR=$R/usr/share/omarchy/etc-overrides
NSS=$R/etc/nsswitch.conf
CUPSFILES=$R/etc/cups/cups-files.conf
POLKIT=$R/etc/polkit-1/rules.d/50-omarkable-printing.rules
UNITS="cups.socket cups.path avahi-daemon.service"
MDNS='mdns_minimal [NOTFOUND=return]'
UPSTREAM_HOSTS="hosts: mymachines $MDNS resolve [!UNAVAIL=return] files myhostname dns"

log() { printf 'omarkable-printing: %s\n' "$*" >&2; }
die() { log "error: $*"; exit 1; }
# Configs only (OMK_APP_CONFIGS_ONLY=1, as device/omk-apply.sh reruns the installer of an app an
# update changed): a package or download step that would run is skipped and logged; files as always.
skip_fetch() { [ "${OMK_APP_CONFIGS_ONLY:-0}" = 1 ] || return 1; log "configs only: skipped $* (run this install.sh as root, online, for it)"; }
# plan "what": in a dry run print it and return 0 (skip the step); otherwise log it and return 1 (do it).
plan() { if [ "$DRY" = 1 ]; then log "dry run: would $*"; return 0; fi; log "$*"; return 1; }

[ -n "$R" ] || [ "$(id -u)" = 0 ] || die "run as root inside the root"
case "$U" in ''|*[!a-z0-9_-]*) die "OMK_USER must be a plain user name" ;; esac
for f in "$HERE/config/polkit-printing.rules" "$DEFAULTS"; do [ -f "$f" ] || die "missing $f"; done

sum() { sha256sum < "$1" 2>/dev/null || shasum -a 256 < "$1"; }
same() { [ -f "$2" ] && [ "$(sum "$1")" = "$(sum "$2")" ]; }
put() { # src dst mode: copy only when the content differs (a rerun changes nothing)
  if same "$1" "$2"; then [ "$DRY" = 1 ] || chmod "$3" "$2"; return 1; fi
  plan "install ${2#"$R"}" && return 1
  mkdir -p "$(dirname "$2")"
  install -m "$3" "$1" "$2.omk-new" && mv -f "$2.omk-new" "$2"
}
tmp=$(mktemp -d "${TMPDIR:-/var/tmp}/omk-printing.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

# 1. Packages: the Printing section of the default app set (skipped in tests: OMK_ROOT set).
pkgs=$(awk '/^# ---/ { on = ($0 ~ /^# --- Printing/); next } on { sub(/#.*/, ""); if (NF) print $1 }' "$DEFAULTS")
[ -n "$pkgs" ] || die "no Printing section in $DEFAULTS"
if [ -z "$R" ]; then
  missing=""
  for p in $pkgs; do pacman -Q "$p" >/dev/null 2>&1 || missing="$missing $p"; done
  if [ -n "$missing" ] && ! skip_fetch "installing${missing} (pacman)" && ! plan "install${missing} (pacman)"; then
    i=0
    while [ -e /var/lib/pacman/db.lck ]; do
      [ "$i" -ge 600 ] && die "pacman is locked (/var/lib/pacman/db.lck) for 10 minutes"
      sleep 5; i=$((i + 5))
    done
    # -S alone first (no system upgrade, so Omarchy's update guard lets it through); when the sync
    # database is too old for the mirror, one full transaction (-Syu, never a partial upgrade), which
    # Omarchy's guard allows only with OMARCHY_ALLOW_DIRECT_PACMAN=1.
    # shellcheck disable=SC2086 # one word per package
    OMARCHY_ALLOW_DIRECT_PACMAN=1 pacman -S --needed --noconfirm $missing ||
      OMARCHY_ALLOW_DIRECT_PACMAN=1 pacman -Syu --needed --noconfirm $missing
  fi
fi

# 2. CUPS's authorization: upstream's hardened policy, once cups owns the file (omarchy-settings'
# _etc_overrides_apply: sysusers first, because on a first install pacman makes cups' group only
# after the last scriptlet, and the policy names cups-browsed's group).
policy_changed=0
if [ -f "$OVR/cups-cups-files.conf" ] && [ -f "$CUPSFILES" ] && ! same "$OVR/cups-cups-files.conf" "$CUPSFILES"; then
  if ! plan "install /etc/cups/cups-files.conf (upstream's hardened CUPS policy)"; then
    if [ -n "$R" ]; then
      install -m 0640 "$OVR/cups-cups-files.conf" "$CUPSFILES"
    else
      systemd-sysusers cups.conf omarchy-cups-browsed.conf
      install -m 0640 -o root -g cups "$OVR/cups-cups-files.conf" "$CUPSFILES"
      rm -f "$CUPSFILES.pacnew"
    fi
    policy_changed=1
  fi
fi

# 3. printer.local names: mdns_minimal in the hosts line (nss-mdns).
if ! grep -Eq '^hosts:.*[[:space:]]mdns_minimal([[:space:]]|$)' "$NSS" 2>/dev/null; then
  if [ -f "$OVR/nsswitch.conf" ] && grep -Eq '^hosts:.*[[:space:]]mdns_minimal' "$OVR/nsswitch.conf"; then
    put "$OVR/nsswitch.conf" "$NSS" 0644 || true
  elif ! plan "add mdns_minimal to the hosts line of /etc/nsswitch.conf"; then
    # Before the first of resolve or dns (as upstream's line has it); a root with no hosts line gets
    # upstream's whole line.
    if [ -f "$NSS" ] && grep -q '^hosts:' "$NSS"; then
      awk -v m="$MDNS" '/^hosts:/ { out = "hosts:"; done = 0
          for (i = 2; i <= NF; i++) { if (!done && ($i == "resolve" || $i == "dns")) { out = out " " m; done = 1 }; out = out " " $i }
          if (!done) out = out " " m
          print out; next } { print }' "$NSS" > "$tmp/nsswitch.conf"
    else
      { [ -f "$NSS" ] && cat "$NSS"; printf '%s\n' "$UPSTREAM_HOSTS"; } > "$tmp/nsswitch.conf"
    fi
    install -m 0644 "$tmp/nsswitch.conf" "$NSS.omk-new" && mv -f "$NSS.omk-new" "$NSS"
  fi
fi

# 4. polkit: the session user manages printers through cups-pk-helper without a prompt.
if [ -d "$R/usr/share/polkit-1" ] || [ -x "$R/usr/lib/polkit-1/polkitd" ]; then
  sed "s/subject.user === \"omk\"/subject.user === \"$U\"/" "$HERE/config/polkit-printing.rules" > "$tmp/rules"
  put "$tmp/rules" "$POLKIT" 0644 || true
else
  log "warning: no polkit in this root; Print Settings cannot manage printers (printing itself works)"
fi

# 5. Services, as upstream enables them; a booted root also starts them now.
sc() { systemctl ${R:+--root="$R"} "$@"; }
for u in $UNITS; do
  sc is-enabled --quiet "$u" 2>/dev/null && continue
  plan "enable $u" && continue
  sc enable "$u" >/dev/null 2>&1 || log "warning: could not enable $u"
done
booted=0
[ -z "$R" ] && [ -d /run/systemd/system ] && [ "$(stat -L -c %d:%i / 2>/dev/null)" = "$(stat -L -c %d:%i /proc/1/root 2>/dev/null)" ] && booted=1
[ "${OMK_PRINTING_TEST_BOOTED:-0}" = 1 ] && booted=1   # tests: the booted steps against a fake systemctl
if [ "$booted" = 1 ]; then
  for u in $UNITS; do
    systemctl is-active --quiet "$u" 2>/dev/null && continue
    plan "start $u" && continue
    systemctl start "$u" || log "warning: $u did not start"
  done
  if [ "$policy_changed" = 1 ]; then systemctl try-restart cups.service || true; fi
fi

if [ "$DRY" = 1 ]; then log "dry run: nothing changed"; else log "ready: network printing (Settings > Network > Printers; docs/guide/printing.md)"; fi

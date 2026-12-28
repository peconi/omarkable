#!/usr/bin/bash
# apps/barpanels/install.sh: what upstream Omarchy's own bar panels read, so full mode's bar opens
# Omarchy's dropdowns (battery with power profiles, Wi-Fi) instead of Settings. Runs INSIDE the root
# as root (light root at install time, which the full-mode slot is copied from, or the booted slot
# through device/omk-sync.sh --apps); safe to run again; OMK_DRY_RUN=1 only prints.
# Installs:
#   upower, networkmanager (packages.txt)        UPower for the battery panel, NetworkManager for the
#                                                Wi-Fi panel (iwd stays the Wi-Fi daemon, as its backend)
#   /usr/local/lib/omarkable/barpanels/omarkable-powerprofiles
#                                                power-profiles-daemon's D-Bus interface over
#                                                omarkable-display's profiles (the battery panel's
#                                                profile buttons), with its D-Bus policy and unit:
#   /etc/dbus-1/system.d/omarkable-powerprofiles.conf
#   /etc/systemd/system/omarkable-powerprofiles.service   (enabled)
#   /usr/share/dbus-1/system-services/{org.freedesktop.UPower.PowerProfiles,net.hadess.PowerProfiles}.service
#                                                D-Bus activation, as power-profiles-daemon ships it:
#                                                Quickshell's PowerProfiles asks the bus to start the
#                                                service when the shell comes up first, and without
#                                                these never attached for the session (the battery
#                                                panel's profile row then missed changes from Settings)
#   /usr/local/bin/omarchy-battery-status + /usr/local/lib/omarkable/barpanels/battery/upower
#                                                upstream's battery script, run with a upower that
#                                                corrects the fuel gauge's energy figures (UPower's
#                                                34 Wh for the 21.6 Wh pack: bin/upower says why), so
#                                                the battery panel's size and time left are right
#   /etc/NetworkManager/conf.d/50-omarkable.conf iwd as the Wi-Fi backend, the USB cable's network
#                                                left to systemd-networkd, DNS through resolved
#   /etc/systemd/system/iwd.service.d/omarkable-netconfig.conf + omarkable-iwd-netconfig
#                                                iwd gives addresses only while NetworkManager is off
#   /etc/polkit-1/rules.d/50-omarkable-networkmanager.rules
#                                                the session user may change Wi-Fi without a prompt
#                                                (without polkit: NetworkManager's auth-polkit=false)
#   NetworkManager.service                       enabled only with OMK_BARPANELS_NM=1 (off by default:
#                                                below)
# Light mode runs none of it (no service of the root runs beside the stock OS): its bar keeps the
# Wi-Fi and battery status items (omarkable-shell-profile, shell-fallbacks.json).
# Environment:
#   OMK_DRY_RUN=1          print what would change, change nothing
#   OMK_APP_CONFIGS_ONLY=1  configs only: no pacman, no download (an update reruns the installer so)
#   OMK_BARPANELS_NM=1     NetworkManager owns Wi-Fi (iwd as its backend) and the bar shows
#                          Omarchy's Wi-Fi panel. Default 0: iwd alone, and the bar's Wi-Fi status
#                          item (it opens Settings > Network). Why off: on the tablet (2026-12-25,
#                          NetworkManager 1.58, iwd as its backend) every time iwd went away while
#                          NetworkManager ran (a restart of iwd), NetworkManager deleted iwd's saved
#                          network from /var/lib/iwd and Wi-Fi stayed down until it was entered again.
#   OMK_USER=omk           the session user
set -euo pipefail

HERE=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
DRY=${OMK_DRY_RUN:-0}
U=${OMK_USER:-omk}
NM=${OMK_BARPANELS_NM:-0}
R=${OMK_ROOT:-}            # tests: a scratch root; every path below is under it
LIB=$R/usr/local/lib/omarkable/barpanels
DBUS=$R/etc/dbus-1/system.d/omarkable-powerprofiles.conf
ACT=$R/usr/share/dbus-1/system-services
BATT=$R/usr/local/bin/omarchy-battery-status
UNIT=$R/etc/systemd/system/omarkable-powerprofiles.service
NMCONF=$R/etc/NetworkManager/conf.d/50-omarkable.conf
NMNOPK=$R/etc/NetworkManager/conf.d/51-omarkable-no-polkit.conf
IWDDROP=$R/etc/systemd/system/iwd.service.d/omarkable-netconfig.conf
POLKIT=$R/etc/polkit-1/rules.d/50-omarkable-networkmanager.rules

log() { printf 'omarkable-barpanels: %s\n' "$*" >&2; }
die() { log "error: $*"; exit 1; }
# Configs only (OMK_APP_CONFIGS_ONLY=1, as device/omk-apply.sh reruns the installer of an app an
# update changed): a package or download step that would run is skipped and logged; files as always.
skip_fetch() { [ "${OMK_APP_CONFIGS_ONLY:-0}" = 1 ] || return 1; log "configs only: skipped $* (run this install.sh as root, online, for it)"; }
# plan "what": in a dry run print it and return 0 (skip the step); otherwise log it and return 1 (do it).
plan() { if [ "$DRY" = 1 ]; then log "dry run: would $*"; return 0; fi; log "$*"; return 1; }

[ -n "$R" ] || [ "$(id -u)" = 0 ] || die "run as root inside the root"
for f in bin/omarkable-powerprofiles bin/omarkable-iwd-netconfig bin/upower bin/omarchy-battery-status \
         config/omarkable-powerprofiles.conf config/omarkable-powerprofiles.service \
         config/dbus-org.freedesktop.UPower.PowerProfiles.service config/dbus-net.hadess.PowerProfiles.service \
         config/NetworkManager-omarkable.conf config/iwd-omarkable.conf config/polkit-networkmanager.rules packages.txt; do
  [ -f "$HERE/$f" ] || die "missing $HERE/$f"
done
case "$U" in ''|*[!a-z0-9_-]*) die "OMK_USER must be a plain user name" ;; esac

# Copy only when the content differs, so a rerun changes nothing.
sum() { sha256sum < "$1" 2>/dev/null || shasum -a 256 < "$1"; }
same() { [ -f "$2" ] && [ "$(sum "$1")" = "$(sum "$2")" ]; }
put() { # src dst mode
  if same "$1" "$2"; then [ "$DRY" = 1 ] || chmod "$3" "$2"; return 0; fi
  plan "install ${2#"$R"}" && return 0
  mkdir -p "$(dirname "$2")"
  install -m "$3" "$1" "$2.omk-new" && mv -f "$2.omk-new" "$2"
}
drop() { # dst: remove a file of ours
  [ -e "$1" ] || return 0
  plan "remove ${1#"$R"}" && return 0
  rm -f "$1"
}
tmp=$(mktemp -d "${TMPDIR:-/var/tmp}/omk-barpanels.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
# A file with the session user's name in place of omk.
foruser() { sed "s/\"omk\"/\"$U\"/; s/^Environment=OMK_USER=omk\$/Environment=OMK_USER=$U/" "$1" > "$tmp/$(basename "$1")"; echo "$tmp/$(basename "$1")"; }

# 1. Packages (skipped in tests: OMK_ROOT set).
pkgs=$(sed 's/#.*//' "$HERE/packages.txt" | awk NF)
[ "$NM" = 1 ] || pkgs=$(printf '%s\n' "$pkgs" | grep -vx networkmanager || true)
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
    pacman -S --needed --noconfirm $missing || pacman -Syu --needed --noconfirm $missing
  fi
fi

# 2. The power profiles on D-Bus.
put "$HERE/bin/omarkable-powerprofiles" "$LIB/omarkable-powerprofiles" 0755
put "$HERE/config/omarkable-powerprofiles.conf" "$DBUS" 0644
put "$(foruser "$HERE/config/omarkable-powerprofiles.service")" "$UNIT" 0644
put "$HERE/config/dbus-org.freedesktop.UPower.PowerProfiles.service" "$ACT/org.freedesktop.UPower.PowerProfiles.service" 0644
put "$HERE/config/dbus-net.hadess.PowerProfiles.service" "$ACT/net.hadess.PowerProfiles.service" 0644

# 2a. The battery panel's numbers (UPower's energy for the Paper Pro's 1S-equivalent fuel gauge).
put "$HERE/bin/upower" "$LIB/battery/upower" 0755
put "$HERE/bin/omarchy-battery-status" "$BATT" 0755

# 3. NetworkManager over iwd (or iwd alone).
put "$HERE/bin/omarkable-iwd-netconfig" "$LIB/omarkable-iwd-netconfig" 0755
put "$HERE/config/iwd-omarkable.conf" "$IWDDROP" 0644
if [ "$NM" = 1 ]; then
  put "$HERE/config/NetworkManager-omarkable.conf" "$NMCONF" 0644
  if [ -d "$R/usr/share/polkit-1" ] || [ -x "$R/usr/lib/polkit-1/polkitd" ]; then
    put "$(foruser "$HERE/config/polkit-networkmanager.rules")" "$POLKIT" 0644
    drop "$NMNOPK"
  else
    # No polkit to ask: NetworkManager would refuse the session user everything.
    printf '# omarkable (apps/barpanels): no polkit in this root, so NetworkManager allows the session user.\n[main]\nauth-polkit=false\n' > "$tmp/nopk.conf"
    put "$tmp/nopk.conf" "$NMNOPK" 0644
  fi
else
  drop "$NMCONF"; drop "$NMNOPK"; drop "$POLKIT"
fi

# 4. Services. In a booted root also start them now (iwd restarts once to hand addresses over).
booted=0
[ -z "$R" ] && [ -d /run/systemd/system ] && [ "$(stat -L -c %d:%i / 2>/dev/null)" = "$(stat -L -c %d:%i /proc/1/root 2>/dev/null)" ] && booted=1
[ "${OMK_BARPANELS_TEST_BOOTED:-0}" = 1 ] && booted=1   # tests: the booted steps against a fake systemctl
enable() { # unit
  if [ -n "$R" ]; then
    plan "enable $1" && return 0
    mkdir -p "$R/etc/systemd/system/multi-user.target.wants"
    ln -sfn "/etc/systemd/system/$1" "$R/etc/systemd/system/multi-user.target.wants/$1"
    return 0
  fi
  systemctl is-enabled --quiet "$1" 2>/dev/null && return 0
  plan "enable $1" && return 0
  systemctl enable "$1" >/dev/null 2>&1 || log "warning: could not enable $1"
}
enable omarkable-powerprofiles.service
if [ "$NM" = 1 ]; then
  enable NetworkManager.service
elif [ -z "$R" ] && systemctl is-enabled --quiet NetworkManager.service 2>/dev/null; then
  plan "disable NetworkManager.service" || systemctl disable NetworkManager.service >/dev/null 2>&1 || true
fi
# Whether iwd's own address setting (/etc/iwd/main.conf) already matches who gives addresses now:
# iwd itself without NetworkManager, NetworkManager while it is enabled (omarkable-iwd-netconfig
# writes it before each iwd start).
IWDCONF=$R${OMK_IWD_CONF:-/etc/iwd/main.conf}
netconfig_ok() {
  local want=true
  systemctl is-enabled --quiet NetworkManager.service 2>/dev/null && want=false
  grep -q "^[[:space:]]*EnableNetworkConfiguration[[:space:]]*=[[:space:]]*${want}[[:space:]]*\$" "$IWDCONF" 2>/dev/null
}
if [ "$booted" = 1 ] && [ "$DRY" != 1 ]; then
  systemctl daemon-reload
  # the bus reads the activation files again (dbus-broker and dbus-daemon both answer ReloadConfig)
  busctl call org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus ReloadConfig >/dev/null 2>&1 || true
  # iwd never goes away while NetworkManager runs: NetworkManager then deletes iwd's saved network
  # (OMK_BARPANELS_NM above). So NetworkManager stops first, and iwd restarts only when its address
  # setting has to change (a rerun with nothing to change keeps Wi-Fi up).
  if systemctl is-active --quiet NetworkManager.service 2>/dev/null && { [ "$NM" != 1 ] || ! netconfig_ok; }; then
    systemctl stop NetworkManager.service || true
  fi
  netconfig_ok || systemctl try-restart iwd.service || true
  if [ "$NM" = 1 ] && ! systemctl is-active --quiet NetworkManager.service 2>/dev/null; then
    systemctl start NetworkManager.service || log "warning: NetworkManager did not start"
  fi
  systemctl restart omarkable-powerprofiles.service || log "warning: omarkable-powerprofiles did not start"
fi

if [ "$DRY" = 1 ]; then log "dry run: nothing changed"; else log "ready: the bar's battery and Wi-Fi panels (full mode)"; fi

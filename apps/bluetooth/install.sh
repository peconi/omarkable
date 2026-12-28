#!/usr/bin/bash
# apps/bluetooth/install.sh: Bluetooth keyboards and mice for omarkable. Runs INSIDE the chroot as
# root during install-light (and by hand); safe to run again; OMK_DRY_RUN=1 only prints.
# Installs:
#   /usr/local/bin/omarkable-bt                      the CLI (Settings page, bar, terminal)
#   /usr/local/lib/omarkable/bluetooth/omarkable-bt-hw   the hardware helper for a booted root
#   /home/root/omarkable/bt/omarkable-bt-hw          the same helper on the STOCK side (light mode;
#                                                    written through /proc/1/root, as the CLI runs it)
#   /etc/sudoers.d/40-omarkable-bluetooth            the session user may run omarkable-bt as root
#   /etc/omarkable/autostart.d/60-bluetooth.conf     the session brings Bluetooth up if left on
#   /usr/local/bin/omarkable-bt-pairwindow           full mode: the adapter pairable only while someone
#                                                    looks for devices (docs/bluetooth.md, Pairing in full mode)
#   /etc/systemd/user/omarkable-bt-pairwindow.service  its user unit
#   /etc/omarkable/autostart.d/61-bluetooth-agent.conf  the session starts the guard, which runs upstream's
#                                                    pairing agent (bt-agent.service, bluez-tools) while
#                                                    Bluetooth is on; in light
#                                                    mode both units stay inert (no user manager, no bluetoothd
#                                                    in the root), but full mode's slot is built from this root
# Nothing touches the radio during install: Bluetooth stays off until `omarkable-bt on`.
# The kernel side needs no build: the stock kernel ships btnxpuart, bluetooth, uhid (docs/bluetooth.md).
# Environment:
#   OMK_DRY_RUN=1            print what would change, change nothing
#   OMK_APP_CONFIGS_ONLY=1  configs only: no pacman, no download (an update reruns the installer so)
#   OMK_BT_AUTOSTART=0       no autostart snippet
#   OMK_BT_WITH_BLUEZ=1      also install BlueZ (bluez, bluez-utils, bluez-tools: upstream Omarchy's set) in this root
#                            and enable bluetooth.service; the default in a booted root (full mode),
#                            never in light mode's chroot, which uses the stock bluetoothd
#   OMK_USER=omk             the session user
set -euo pipefail

HERE=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
DRY=${OMK_DRY_RUN:-0}
U=${OMK_USER:-omk}
CLI=/usr/local/bin/omarkable-bt
LIBDIR=/usr/local/lib/omarkable/bluetooth
STOCK_BT=/proc/1/root/home/root/omarkable/bt
SUDOERS=/etc/sudoers.d/40-omarkable-bluetooth
AUTOSTART_DIR=/etc/omarkable/autostart.d
AUTOSTART=$AUTOSTART_DIR/60-bluetooth.conf
AGENT_AUTOSTART=$AUTOSTART_DIR/61-bluetooth-agent.conf
GUARD=/usr/local/bin/omarkable-bt-pairwindow
GUARD_UNIT=/etc/systemd/user/omarkable-bt-pairwindow.service

log() { printf 'omarkable-bluetooth: %s\n' "$*" >&2; }
die() { log "error: $*"; exit 1; }
# Configs only (OMK_APP_CONFIGS_ONLY=1, as device/omk-apply.sh reruns the installer of an app an
# update changed): a package or download step that would run is skipped and logged; files as always.
skip_fetch() { [ "${OMK_APP_CONFIGS_ONLY:-0}" = 1 ] || return 1; log "configs only: skipped $* (run this install.sh as root, online, for it)"; }

[ "$(id -u)" = 0 ] || die "run as root inside the chroot"
for f in bin/omarkable-bt bin/omarkable-bt-pairwindow config/omarkable-bt-pairwindow.service stock/omarkable-bt-hw \
         autostart.conf agent-autostart.conf sudoers; do
  [ -f "$HERE/$f" ] || die "missing $HERE/$f"
done

# Inside the light-mode chroot / and PID 1's root differ; in a booted root they are the same.
in_chroot() { [ "$(stat -L -c %d:%i / 2>/dev/null)" != "$(stat -L -c %d:%i /proc/1/root 2>/dev/null)" ]; }
booted_root() { ! in_chroot && [ -d /run/systemd/system ]; }
WITH_BLUEZ=${OMK_BT_WITH_BLUEZ:-$(booted_root && echo 1 || echo 0)}

same() { [ -f "$2" ] && [ "$(sha256sum < "$1")" = "$(sha256sum < "$2")" ]; }
put() { # src dst mode: copy only when the content differs (a rerun changes nothing)
  if same "$1" "$2"; then
    [ "$DRY" = 1 ] || chmod "$3" "$2"
    return 0
  fi
  if [ "$DRY" = 1 ]; then log "dry run: would install $2"; return 0; fi
  install -D -m "$3" "$1" "$2.omk-new" && mv -f "$2.omk-new" "$2"
  log "installed $2"
}

# 1. The CLI needs python3 with GObject introspection (Gio talks D-Bus); both are in the base set.
if ! python3 -c 'import gi; gi.require_version("Gio", "2.0"); from gi.repository import Gio' 2>/dev/null && ! skip_fetch "installing python-gobject (pacman)"; then
  if [ "$DRY" = 1 ]; then
    log "dry run: would install python-gobject"
  else
    log "installing python-gobject"
    pacman -S --needed --noconfirm python-gobject || pacman -Syu --needed --noconfirm python-gobject
  fi
fi
put "$HERE/bin/omarkable-bt" "$CLI" 0755
put "$HERE/stock/omarkable-bt-hw" "$LIBDIR/omarkable-bt-hw" 0755
put "$HERE/bin/omarkable-bt-pairwindow" "$GUARD" 0755
put "$HERE/config/omarkable-bt-pairwindow.service" "$GUARD_UNIT" 0644

# 2. The stock-side helper (light mode): modprobe and the stock bluetoothd live outside the root.
if in_chroot; then
  if [ -d "${STOCK_BT%/bt}" ]; then
    put "$HERE/stock/omarkable-bt-hw" "$STOCK_BT/omarkable-bt-hw" 0755
  else
    log "warning: /home/root/omarkable not visible through /proc/1/root; Bluetooth cannot come up"
  fi
fi

# 3. sudo rule: the host bus refuses the session user's uid, so the CLI re-runs itself as root.
if id "$U" >/dev/null 2>&1; then
  tmp=$(mktemp /var/tmp/omk-bt-sudoers.XXXXXX)
  trap 'rm -f "$tmp"' EXIT
  sed "s/^omk /$U /" "$HERE/sudoers" > "$tmp"
  if command -v visudo >/dev/null 2>&1 && ! visudo -cqf "$tmp"; then
    die "the sudoers template does not parse"
  fi
  put "$tmp" "$SUDOERS" 0440
else
  log "warning: no user $U; skipping the sudo rule (run omarkable-bt as root)"
fi

# 4. Session autostart (brings Bluetooth up only when the user left it on).
if [ "${OMK_BT_AUTOSTART:-1}" = 0 ]; then
  if [ -e "$AUTOSTART" ]; then
    if [ "$DRY" = 1 ]; then log "dry run: would remove $AUTOSTART"; else rm -f "$AUTOSTART"; log "removed $AUTOSTART"; fi
  fi
elif [ -d "$AUTOSTART_DIR" ]; then
  put "$HERE/autostart.conf" "$AUTOSTART" 0644
else
  log "warning: $AUTOSTART_DIR missing (rootfs not set up?); bring Bluetooth up with: omarkable-bt on"
fi
# The guard starts with every session and runs the pairing agent while Bluetooth is on (without
# bluetoothd it waits).
if [ -d "$AUTOSTART_DIR" ]; then
  put "$HERE/agent-autostart.conf" "$AGENT_AUTOSTART" 0644
fi

# 5. Booted (full) mode: this root's own BlueZ (the slot build adds it too: full/install-full.sh
# OMK_FULL_PKGS; this covers a root set up before that). Light mode must not run a second bluetoothd.
# The controller itself comes up from omarkable-bluetooth-hw.service (full/overlay), which the dev
# loop and the slot installer enable.
if [ "$WITH_BLUEZ" = 1 ]; then
  if in_chroot; then
    log "warning: OMK_BT_WITH_BLUEZ=1 in light mode's chroot: skipped (the reMarkable's bluetoothd serves it)"
  elif [ "$DRY" = 1 ]; then
    log "dry run: would install bluez bluez-utils bluez-tools and enable bluetooth.service"
  else
    if ! pacman -Q bluez bluez-utils bluez-tools >/dev/null 2>&1 && ! skip_fetch "installing bluez bluez-utils bluez-tools (pacman)"; then
      export OMARCHY_ALLOW_DIRECT_PACMAN=1
      pacman -S --needed --noconfirm bluez bluez-utils bluez-tools || pacman -Syu --needed --noconfirm bluez bluez-utils bluez-tools
    fi
    if pacman -Q bluez >/dev/null 2>&1; then
      systemctl enable bluetooth.service >/dev/null 2>&1 || log "warning: could not enable bluetooth.service"
    fi
    # A session already running gets the guard (which runs the agent while Bluetooth is on) now, a new
    # copy of it included; later sessions start it themselves.
    uid=$(id -u "$U" 2>/dev/null || true)
    if [ -n "$uid" ] && [ -S "/run/user/$uid/bus" ] && pacman -Q bluez-tools >/dev/null 2>&1; then
      timeout 20 systemctl --user --machine="$U@" daemon-reload >/dev/null 2>&1 || true
      timeout 20 systemctl --user --machine="$U@" restart omarkable-bt-pairwindow.service >/dev/null 2>&1 \
        || log "warning: could not start omarkable-bt-pairwindow.service for $U"
    fi
  fi
fi

if [ "$DRY" = 1 ]; then
  log "dry run: nothing changed"
else
  "$CLI" --help >/dev/null || die "$CLI does not run"
  log "ready: omarkable-bt on, then omarkable-bt scan / pair ADDR (docs/bluetooth.md)"
fi

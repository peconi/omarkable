#!/usr/bin/bash
# apps/nettui/install.sh: Omarchy 3's Wi-Fi and Bluetooth TUIs, impala (iwd) and bluetui (BlueZ),
# beside omarkable's Settings and the bar's panels, which drive the same daemons. Upstream Quattro
# retired both for its own panels; the owner wants them (a terminal UI wherever one exists, AGENTS.md
# first principle 6). Runs INSIDE the root as root; safe to run again; OMK_DRY_RUN=1 only prints.
# The packages come from apps/defaults (default.txt: impala, bluetui). Installs:
#   BIN/omarkable-nettui    starts one through upstream's omarchy-launch-or-focus-tui, as upstream's
#                           omarchy-launch-wifi and omarchy-launch-bluetooth did at v3.8.4; in light
#                           mode a note instead (the reMarkable OS runs Wi-Fi and Bluetooth there)
#   APPS/impala.desktop     launcher and app grid entries (the packages ship none)
#   APPS/bluetui.desktop
#   APPS/wiremix.desktop    (wiremix: Omarchy 3's audio mixer TUI, on the session user's PipeWire)
# The Omarchy menu rows (Setup > Wi-Fi, Setup > Bluetooth) are in rootfs/config/omarchy/extensions/
# omarchy-menu.jsonc and the Settings rows in rootfs/lib/omarkable_grid.py; both call omarkable-nettui.
# Environment:
#   OMK_DRY_RUN=1          print the plan, change nothing
#   OMK_APPS_DIR=DIR       where the entries go (default /usr/local/share/applications; tests)
#   OMK_BIN_DIR=DIR        where the command goes (default /usr/local/bin; tests)
set -euo pipefail

DRY=${OMK_DRY_RUN:-0}
APPS=${OMK_APPS_DIR:-/usr/local/share/applications}
BIN=${OMK_BIN_DIR:-/usr/local/bin}
HERE=$(cd "$(dirname "$0")" && pwd)

log() { printf 'omarkable-nettui: %s\n' "$*" >&2; }
die() { log "error: $*"; exit 1; }

[ -n "${OMK_APPS_DIR:-}" ] || [ "$(id -u)" = 0 ] || die "run as root inside the root"

changed=0
# put DEST MODE CONTENT: write DEST only when it differs (a rerun changes nothing).
put() {
  local dest=$1 mode=$2 want=$3
  if [ -f "$dest" ] && [ "$(cat "$dest")" = "$want" ]; then log "up to date: $dest"; return 0; fi
  if [ "$DRY" = 1 ]; then log "dry run: would write $dest"; return 0; fi
  mkdir -p "${dest%/*}"
  printf '%s\n' "$want" > "$dest.omk-new"
  chmod "$mode" "$dest.omk-new"
  mv -f "$dest.omk-new" "$dest"
  changed=1
  log "wrote $dest"
}

put "$BIN/omarkable-nettui" 0755 "$(cat "$HERE/bin/omarkable-nettui")"

# entry ID NAME GENERIC KIND TUI ICON KEYWORDS
entry() {
  printf '%s\n' "[Desktop Entry]" "Type=Application" "Name=$2" "GenericName=$3" \
    "Comment=$3 in a terminal: $5 on this system's $4 (full mode), beside Settings and the bar" \
    "Exec=omarkable-nettui $1" "TryExec=$5" "Terminal=false" "Icon=$6" \
    "Categories=Settings;Network;ConsoleOnly;" "Keywords=$7" "X-omarkable-app=$5"
}
put "$APPS/impala.desktop" 0644 "$(entry wifi Impala Wi-Fi iwd impala network-wireless 'wifi;wi-fi;wireless;network;iwd;tui;')"
put "$APPS/bluetui.desktop" 0644 "$(entry bluetooth Bluetui Bluetooth BlueZ bluetui bluetooth 'bluetooth;pair;headphones;bluez;tui;')"
put "$APPS/wiremix.desktop" 0644 "$(entry audio Wiremix 'Sound mixer' PipeWire wiremix audio-volume-high 'sound;audio;volume;mixer;pipewire;tui;')"

if [ "$changed" = 1 ] && [ -z "${OMK_APPS_DIR:-}" ]; then
  # the resident app grid lists the apps once at its start (as apps/whatsapp does); not in tests
  pkill -u "${OMK_USER:-omk}" -x -f '/usr/bin/python3 /usr/local/bin/omarkable-grid --daemon' 2>/dev/null || true
fi
log "impala, bluetui and wiremix: Omarchy menu > Setup, Super+Ctrl+Shift+W, B and M, Settings, the launcher"

#!/usr/bin/bash
# apps/whatsapp/install.sh: WhatsApp for omarkable as a Brave web app, the way Omarchy ships it
# (WhatsApp Web in its own app window: no tabs, no address bar, its own window class). Runs INSIDE
# the root as root; safe to run again. Installs:
#   /usr/local/share/applications/WhatsApp.desktop   the app grid tile "WhatsApp": upstream Omarchy's
#                                                    own launcher (omarchy-launch-webapp, its window
#                                                    class and its bundled whatsapp icon), read from
#                                                    the installed omarchy package at install time,
#                                                    plus omarkable's comment, keywords and the window
#                                                    class Brave gives the app window on sway
# The desktop id is upstream's (WhatsApp.desktop), so a user's own copy made with
# omarchy-webapp-install replaces this one instead of adding a second tile.
# Environment:
#   OMK_DRY_RUN=1          print the plan, change nothing
#   OMARCHY_PATH=DIR       upstream's share (default /usr/share/omarchy)
#   OMK_APPS_DIR=DIR       where the entry goes (default /usr/local/share/applications; tests)
set -euo pipefail

DRY=${OMK_DRY_RUN:-0}
UP=${OMARCHY_PATH:-/usr/share/omarchy}/applications/WhatsApp.desktop
DEST=${OMK_APPS_DIR:-/usr/local/share/applications}/WhatsApp.desktop
URL=https://web.whatsapp.com/
# Brave names an --app window after the URL as Chromium does, with its own prefix: on omarkable's
# sway (Wayland) the window's app_id read "brave-web.whatsapp.com__-Default" (swaymsg -t get_tree,
# 2026-12-25). Upstream's entry says chrome-..., the class Chrome and Chromium use.
CLASS=brave-web.whatsapp.com__-Default

log() { printf 'omarkable-whatsapp: %s\n' "$*" >&2; }
die() { log "error: $*"; exit 1; }

[ -n "${OMK_APPS_DIR:-}" ] || [ "$(id -u)" = 0 ] || die "run as root inside the root"

# Upstream's entry when the omarchy package has it, else the same lines written out.
if [ -f "$UP" ]; then
  src=$(cat "$UP")
else
  log "warning: $UP missing (older omarchy package); writing the same entry"
  src="[Desktop Entry]
Version=1.0
Name=WhatsApp
Exec=omarchy-launch-webapp $URL
Terminal=false
Type=Application
Icon=whatsapp
StartupNotify=true"
fi
grep -q "^Exec=omarchy-launch-webapp $URL\$" <<< "$src" || die "$UP does not open $URL with omarchy-launch-webapp"

want=$(printf '%s\n' "$src" | grep -v -E '^(StartupWMClass|Comment|Keywords|Categories|TryExec|X-omarkable-app)=' \
  | grep -v '^$'
  printf '%s\n' "Comment=WhatsApp Web in its own Brave window; link it once with your phone" \
    "TryExec=omarchy-launch-webapp" "Categories=Network;InstantMessaging;Chat;" \
    "Keywords=whatsapp;messages;chat;messenger;" "StartupWMClass=$CLASS" "X-omarkable-app=whatsapp")

if [ -f "$DEST" ] && [ "$(cat "$DEST")" = "$want" ]; then
  log "WhatsApp tile up to date ($DEST)"
  exit 0
fi
if [ "$DRY" = 1 ]; then log "dry run: would install $DEST"; exit 0; fi
mkdir -p "${DEST%/*}"
printf '%s\n' "$want" > "$DEST.omk-new"
chmod 0644 "$DEST.omk-new"
mv -f "$DEST.omk-new" "$DEST"
# The session's resident app grid lists the apps once when it starts; end it so the session starts
# it again with the new tile (as device/omk-apply.sh does). Not in tests (OMK_APPS_DIR).
[ -n "${OMK_APPS_DIR:-}" ] || pkill -u "${OMK_USER:-omk}" -x -f '/usr/bin/python3 /usr/local/bin/omarkable-grid --daemon' 2>/dev/null || true
log "installed $DEST: WhatsApp opens in Brave as an app window; the first start shows the QR code to link it"

#!/usr/bin/bash
# apps/media/install.sh: pictures and music the way upstream Omarchy ships them, with the owner's rule
# that a terminal UI wins where one exists (AGENTS.md, first principle 6). Runs INSIDE the root as root;
# safe to run again; OMK_DRY_RUN=1 only prints.
#
# The packages come from apps/defaults (default.txt, omarchy-repo.txt): upstream's own picture viewer
# and media player omaview and its music TUI cliamp from [omarchy] (both in upstream's
# omarchy-base.packages at the pin), plus kimageformats and libheif, the Qt image plugin omaview reads
# HEIC with (omaview's README: "HEIC, AVIF and JPEG XL when kimageformats is installed"), and chafa,
# pictures in the terminal (sixel in foot). What upstream does needs nothing here: omarchy-settings'
# /usr/share/applications/mimeapps.list already opens pictures and videos in omaview. This adds:
#   APPS/cliamp.desktop   the cliamp package's own entry, started through upstream's
#                         omarchy-launch-tui (the terminal and the org.omarchy.cliamp window of
#                         upstream's Music TUI binding). Same desktop id, so it replaces that entry
#                         in the launcher and the app grid instead of adding a second one.
#   APPS/omarkable-cliamp-play.desktop  songs (the audio types below): the same window with
#                         `cliamp --auto-play FILES`, so a song opened in Files plays at once; hidden
#                         from the launcher (NoDisplay, and the grid hides omarkable- entries).
#   APPS/mimeapps.list    the audio types of upstream's mimeapps.list, played in cliamp instead of
#                         omaview (the TUI rule; docs/app-integration.md). Earlier in XDG_DATA_DIRS
#                         than /usr/share, and it names no other type, so pictures and videos keep
#                         upstream's omaview and a user's ~/.config/mimeapps.list still wins.
# Environment:
#   OMK_DRY_RUN=1          print the plan, change nothing
#   OMK_APPS_DIR=DIR       where both files go (default /usr/local/share/applications; tests)
#   OMK_PKG_APPS_DIR=DIR   where the packages' entries are (default /usr/share/applications; tests)
#   OMARCHY_PATH=DIR       upstream's share (default /usr/share/omarchy)
set -euo pipefail

DRY=${OMK_DRY_RUN:-0}
APPS=${OMK_APPS_DIR:-/usr/local/share/applications}
PKG=${OMK_PKG_APPS_DIR:-/usr/share/applications}
OP=${OMARCHY_PATH:-/usr/share/omarchy}

log() { printf 'omarkable-media: %s\n' "$*" >&2; }
die() { log "error: $*"; exit 1; }

[ -n "${OMK_APPS_DIR:-}" ] || [ "$(id -u)" = 0 ] || die "run as root inside the root"

changed=0
# put DEST CONTENT: write DEST only when it differs (a rerun changes nothing).
put() {
  local dest=$1 want=$2
  if [ -f "$dest" ] && [ "$(cat "$dest")" = "$want" ]; then log "up to date: $dest"; return 0; fi
  if [ "$DRY" = 1 ]; then log "dry run: would write $dest"; return 0; fi
  mkdir -p "${dest%/*}"
  printf '%s\n' "$want" > "$dest.omk-new"
  chmod 0644 "$dest.omk-new"
  mv -f "$dest.omk-new" "$dest"
  changed=1
  log "wrote $dest"
}

# The audio types upstream opens in omaview: from omarchy-settings' list, else upstream's default copy,
# else the same names written out (upstream 4.6.3).
audio_types() {
  local f
  for f in "$PKG/mimeapps.list" "$OP/default/applications/mimeapps.list"; do
    if [ -f "$f" ] && grep -q '^audio/[^=]*=' "$f"; then
      sed -n 's/^\(audio\/[^=]*\)=.*/\1/p' "$f"
      return 0
    fi
  done
  printf '%s\n' audio/mpeg audio/flac audio/ogg audio/x-wav audio/wav audio/mp4 audio/aac audio/opus \
    audio/x-vorbis+ogg audio/x-matroska
}

src=$PKG/cliamp.desktop
if [ ! -f "$src" ]; then
  log "cliamp is not installed ($src missing): nothing to set up (apps/defaults installs it)"
  exit 0
fi
grep -q '^Exec=cliamp' "$src" || die "$src does not start cliamp"
types=$(audio_types)
mime=$(printf '%s;' $types)

entry=$(grep -v -E '^(Exec|Terminal|TryExec|MimeType|X-omarkable-app)=' "$src" | grep -v '^$'
  printf '%s\n' "Exec=omarchy-launch-tui cliamp %F" "Terminal=false" "TryExec=cliamp" "X-omarkable-app=music")
put "$APPS/cliamp.desktop" "$entry"
# Songs: the same terminal and window, playing at once. cliamp only queues a file it is given, and
# auto_play in its config would also make a start from the launcher play its welcome track from the
# internet (both seen on the tablet), so only this entry passes --auto-play.
play=$(printf '%s\n' "[Desktop Entry]" "Type=Application" "Name=cliamp" "GenericName=Music Player" \
  "Comment=Play the song in cliamp, the music TUI" "Icon=cliamp" "Exec=omarchy-launch-tui cliamp --auto-play %F" \
  "Terminal=false" "TryExec=cliamp" "NoDisplay=true" "MimeType=$mime")
put "$APPS/omarkable-cliamp-play.desktop" "$play"

list=$(printf '%s\n' "# omarkable (apps/media): songs open in cliamp, the music TUI (a terminal UI where one" \
  "# exists, docs/app-integration.md). Pictures and videos: upstream's omaview, from" \
  "# /usr/share/applications/mimeapps.list. Your own ~/.config/mimeapps.list wins over both." \
  "[Default Applications]"
  for t in $types; do printf '%s=omarkable-cliamp-play.desktop\n' "$t"; done)
put "$APPS/mimeapps.list" "$list"

if [ "$changed" = 1 ] && [ -z "${OMK_APPS_DIR:-}" ]; then
  # The session's resident app grid lists the apps once when it starts; end it so the session starts it
  # again with the Music tile (as apps/whatsapp does). Not in tests.
  pkill -u "${OMK_USER:-omk}" -x -f '/usr/bin/python3 /usr/local/bin/omarkable-grid --daemon' 2>/dev/null || true
fi
log "pictures and videos open in omaview (HEIC through kimageformats), songs in cliamp; chafa shows a picture in the terminal"

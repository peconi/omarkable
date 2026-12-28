#!/usr/bin/bash
# apps/fastfetch/install.sh: omarkable's fastfetch ("About this tablet"). Runs INSIDE the chroot as
# root; safe to run again. Installs:
#   /etc/xdg/fastfetch/config.jsonc            the default fastfetch for every user (Omarchy's About
#                                              layout, the tablet's hardware via omarkable-sysinfo);
#                                              it comes before Omarchy's /etc/fastfetch, and a user's
#                                              own ~/.config/fastfetch/config.jsonc still wins
#   /usr/local/bin/fastfetch                   wrapper: the mark as a sixel image in foot, text elsewhere
#   /usr/local/bin/omarkable-sysinfo           the tablet's values from sysfs/procfs, one field per call
#   /usr/local/bin/omarkable-about             the About window (floating foot, any key closes it)
#   /usr/local/lib/omarkable/fastfetch/        the mark (SVG), its text logo, the sixel renderer and
#                                              the image pre-rendered for the session's terminal
#   /usr/local/share/applications/org.omarkable.about.desktop   launcher entry "About this tablet"
#   /usr/local/bin/neofetch -> fastfetch       while the real neofetch (gone from Arch) is not installed
# Environment:
#   OMK_DRY_RUN=1                       print the plan, change nothing
#   OMK_APP_CONFIGS_ONLY=1  configs only: no pacman, no download (an update reruns the installer so)
#   OMK_FASTFETCH_PRERENDER="570"       mark sizes (pixels) to pre-render; 570 fits foot's 39 px cells
#                                       (JetBrainsMono Nerd Font 11 at scale 2), others render on first use
set -euo pipefail

HERE=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
DRY=${OMK_DRY_RUN:-0}
LIB=/usr/local/lib/omarkable/fastfetch
BIN=/usr/local/bin
CONF=/etc/xdg/fastfetch/config.jsonc
DESKTOP=/usr/local/share/applications/org.omarkable.about.desktop
PRERENDER=${OMK_FASTFETCH_PRERENDER:-570}
# The dog-ear's color in the omarkable theme: its terminal color 2 in the color and the paper variant
# (omarkable-theme palette omarkable color|paper; tests/test-fastfetch.sh checks they still match).
ACCENTS="4f6e2f 233411"

log() { printf 'omarkable-fastfetch: %s\n' "$*" >&2; }
die() { log "error: $*"; exit 1; }
# Configs only (OMK_APP_CONFIGS_ONLY=1, as device/omk-apply.sh reruns the installer of an app an
# update changed): a package or download step that would run is skipped and logged; files as always.
skip_fetch() { [ "${OMK_APP_CONFIGS_ONLY:-0}" = 1 ] || return 1; log "configs only: skipped $* (run this install.sh as root, online, for it)"; }
# plan "what": in a dry run print it and return 0 (skip the step); otherwise log it and return 1 (do it).
plan() { if [ "$DRY" = 1 ]; then log "dry run: would $*"; return 0; fi; log "$*"; return 1; }

[ "$(id -u)" = 0 ] || die "run as root inside the chroot"
[ -f /etc/arch-release ] && command -v pacman >/dev/null || die "not an Arch Linux ARM root"
for f in bin/fastfetch bin/omarkable-sysinfo bin/omarkable-about bin/omarkable-fastfetch-logo \
         config/config.jsonc logo/mark-accent.svg logo/mark.txt org.omarkable.about.desktop; do
  [ -f "$HERE/$f" ] || die "missing $HERE/$f"
done

# Copy only when the content differs, so a rerun changes nothing (no diffutils in the base set).
same() { [ -f "$2" ] && [ "$(sha256sum < "$1")" = "$(sha256sum < "$2")" ]; }
put() { # src dst mode
  if same "$1" "$2"; then [ "$DRY" = 1 ] || chmod "$3" "$2"; return 0; fi
  plan "install $2" && return 0
  install -D -m "$3" "$1" "$2.omk-new" && mv -f "$2.omk-new" "$2"
}

# 1. fastfetch itself (apps/defaults installs it; this keeps the app working on its own).
if ! pacman -Q fastfetch >/dev/null 2>&1 && ! skip_fetch "installing fastfetch (pacman)"; then
  if ! plan "install fastfetch (pacman)"; then
    i=0
    while [ -e /var/lib/pacman/db.lck ]; do
      [ "$i" -ge 600 ] && die "pacman is locked (/var/lib/pacman/db.lck) for 10 minutes"
      sleep 5; i=$((i + 5))
    done
    # A stale sync database 404s on download; then refresh with a full upgrade (no partial upgrades).
    pacman -S --needed --noconfirm fastfetch || pacman -Syu --needed --noconfirm fastfetch
  fi
fi

# 2. Files.
put "$HERE/bin/omarkable-fastfetch-logo" "$LIB/omarkable-fastfetch-logo" 0755
put "$HERE/logo/mark-accent.svg" "$LIB/mark-accent.svg" 0644
if [ -e "$LIB/mark.svg" ]; then   # the mark without its accent, before the logo had color
  plan "remove $LIB/mark.svg" || rm -f "$LIB/mark.svg"
fi
put "$HERE/logo/mark.txt" "$LIB/logo.txt" 0644
put "$HERE/bin/omarkable-sysinfo" "$BIN/omarkable-sysinfo" 0755
put "$HERE/bin/omarkable-about" "$BIN/omarkable-about" 0755
put "$HERE/bin/fastfetch" "$BIN/fastfetch" 0755
put "$HERE/config/config.jsonc" "$CONF" 0644
put "$HERE/org.omarkable.about.desktop" "$DESKTOP" 0644

# 2b. `neofetch` is fastfetch here: neofetch left Arch's repositories, and its users type it out of
# habit. The link goes away when a real neofetch is installed (/usr/local/bin comes first on PATH).
if [ -e /usr/bin/neofetch ]; then
  if [ "$(readlink "$BIN/neofetch" 2>/dev/null)" = fastfetch ]; then
    plan "remove $BIN/neofetch (the real neofetch is installed)" || rm -f "$BIN/neofetch"
  fi
elif [ ! -e "$BIN/neofetch" ] || [ -L "$BIN/neofetch" ]; then   # never over a file someone put there
  [ "$(readlink "$BIN/neofetch" 2>/dev/null)" = fastfetch ] || plan "link $BIN/neofetch to fastfetch" || ln -sfn fastfetch "$BIN/neofetch"
fi

# 3. The images for the session's terminal in the omarkable theme (color and paper), so the first About
# opens without rendering one (about a second on the tablet); other sizes, inks and accents (other
# themes) go to the user's cache on first use. Images of a changed mark are rendered again, and
# images no longer listed are dropped.
stamp=$(sha256sum < "$HERE/logo/mark-accent.svg" | cut -c1-16)
if [ "$DRY" != 1 ] && [ "$(cat "$LIB/mark.stamp" 2>/dev/null)" != "$stamp" ]; then
  rm -f "$LIB"/mark-*.sixel
  echo "$stamp" > "$LIB/mark.stamp"
fi
for px in $PRERENDER; do
  case $px in ''|*[!0-9]*) die "OMK_FASTFETCH_PRERENDER: '$px' is not a pixel size" ;; esac
  for acc in $ACCENTS; do
    out=$LIB/mark-$px-000000-$acc.sixel
    [ -s "$out" ] && continue
    plan "render the mark at $px px as a sixel image ($out)" && continue
    command -v rsvg-convert >/dev/null || { log "warning: rsvg-convert missing; the image logo renders on first use"; break 2; }
    "$LIB/omarkable-fastfetch-logo" sixel "$px" --accent "$acc" --out "$out"
  done
done
if [ "$DRY" != 1 ]; then
  for f in "$LIB"/mark-*.sixel; do
    [ -e "$f" ] || continue
    keep=0
    for px in $PRERENDER; do for acc in $ACCENTS; do
      [ "${f##*/}" = "mark-$px-000000-$acc.sixel" ] && keep=1
    done; done
    [ "$keep" = 1 ] || { rm -f "$f"; log "removed $f"; }
  done
fi

if [ "$DRY" != 1 ]; then
  out=$("$BIN/omarkable-sysinfo" tablet)
  log "fastfetch ready (${out:-unknown tablet}): run fastfetch, or open About this tablet from the launcher"
fi

#!/usr/bin/bash
# apps/pen/install.sh: the pen and reading apps for omarkable. Runs INSIDE the chroot as root;
# safe to run again (changes only what differs). OMK_DRY_RUN=1 prints what it would do and changes
# nothing.
#   - Xournal++ (Arch Linux ARM [extra]): handwritten notes and PDF annotation with pen pressure
#     and the eraser end.
#   - KOReader (official aarch64 Linux release, pinned, SHA-256 checked, never kept in the repo):
#     EPUB, PDF, CBZ and DjVu reader with highlights and notes, made for e-ink.
#   - omarkable-pen: the launcher wrapper (environment, per-user defaults, handedness), linked as
#     /usr/local/bin/koreader and /usr/local/bin/xournalpp, plus desktop entries for the launcher.
#   - a libinput quirk that turns off tablet smoothing for the Paper Pro pen (lower ink latency).
#   - KOReader's starter library: public-domain classics from Standard Ebooks (CC0), pinned by
#     SHA-256 in books.txt and downloaded by books.sh into the user's ~/Documents/Books (never kept
#     in the repo; offline it logs and skips, it never fails the install).
#   - KOReader's English dictionaries (dicts.txt: the English Wiktionary and WordNet, from the hosts
#     KOReader's own dictionary list names), pinned by SHA-256 and downloaded by dicts.sh into the
#     user's ~/.config/koreader/data/dict, so holding a word in a book shows its definition.
# Environment:
#   OMK_DRY_RUN=1                  report only
#   OMK_APP_CONFIGS_ONLY=1  configs only: no pacman, no download (an update reruns the installer so)
#   OMK_KOREADER_TARBALL=/path     use this already downloaded release tarball (still checksum-checked)
#   OMK_PEN_KOREADER=0             skip KOReader;  OMK_PEN_XOURNALPP=0  skip Xournal++
#   OMK_PEN_BOOKS=0                skip the starter books;  OMK_USER=omk  the user who gets them
#   OMK_PEN_DICTS=0                skip the dictionaries
set -euo pipefail

KO_VER=v2026.07.1
KO_ASSET=koreader-linux-arm64-$KO_VER.tar.xz
# From the release's asset digest (GitHub API) and checked against a download on 2026-12-24.
KO_SHA256=68b399a99a88bf3f036f5e8b67d043215a28e11d375cf0823900aef7b1523a0b
KO_URL=https://github.com/koreader/koreader/releases/download/$KO_VER/$KO_ASSET

HERE=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
KO_PREFIX=/usr/local/lib/omarkable/koreader
SHARE=/usr/local/share/omarkable/pen
APPS=/usr/local/share/applications
QUIRKS=/etc/libinput/local-overrides.quirks
DRY=${OMK_DRY_RUN:-0}

log() { printf 'omarkable-pen: %s\n' "$*" >&2; }
die() { log "error: $*"; exit 1; }
# Configs only (OMK_APP_CONFIGS_ONLY=1, as device/omk-apply.sh reruns the installer of an app an
# update changed): a package or download step that would run is skipped and logged; files as always.
skip_fetch() { [ "${OMK_APP_CONFIGS_ONLY:-0}" = 1 ] || return 1; log "configs only: skipped $* (run this install.sh as root, online, for it)"; }
dry() { [ "$DRY" = 1 ]; }

[ "$(id -u)" = 0 ] || die "run as root inside the chroot"
[ "$(uname -m)" = aarch64 ] || die "this installer pins aarch64 builds; machine is $(uname -m)"
for f in bin/omarkable-pen config/xournalpp/settings.xml config/xournalpp/toolbar.ini \
         config/xournalpp/omarkable.gpl config/koreader/settings.reader.lua config/libinput-pen.quirks \
         config/koreader/omarkable-defaults.lua config/koreader/patches/2-omarkable-standardebooks.lua \
         config/koreader/patches/2-omarkable-opds-search.lua config/koreader/patches/2-omarkable-opds-catalogs.lua \
         config/koreader/patches/2-omarkable-searchall.lua \
         applications/rocks.koreader.KOReader.desktop applications/com.github.xournalpp.xournalpp.desktop \
         books.sh books.txt dicts.sh dicts.txt; do
  [ -f "$HERE/$f" ] || die "missing $HERE/$f"
done
dry && log "dry run: nothing will be changed"

# Copy only when the content differs (sha256sum: the base set has no cmp).
same() { [ -f "$2" ] && [ "$(sha256sum < "$1")" = "$(sha256sum < "$2")" ]; }
put() { # src dst mode
  if same "$1" "$2"; then
    dry || chmod "$3" "$2"
    return 0
  fi
  if dry; then log "would install $2"; return 0; fi
  install -D -m "$3" "$1" "$2.omk-new" && mv -f "$2.omk-new" "$2"
  log "installed $2"
}
link() { # target linkname
  [ "$(readlink "$2" 2>/dev/null || true)" = "$1" ] && return 0
  if dry; then log "would link $2 -> $1"; return 0; fi
  ln -sfn "$1" "$2"
  log "linked $2 -> $1"
}
wait_pacman() {
  local i=0
  while [ -e /var/lib/pacman/db.lck ]; do
    [ $i -lt 120 ] || die "pacman is locked for 10 minutes (/var/lib/pacman/db.lck)"
    [ $i = 0 ] && log "waiting for another pacman to finish"
    sleep 5; i=$((i + 1))
  done
}

# 1. Xournal++ from the Arch Linux ARM repositories.
if [ "${OMK_PEN_XOURNALPP:-1}" != 0 ] && ! pacman -Q xournalpp >/dev/null 2>&1 && ! skip_fetch "installing xournalpp (pacman)"; then
  if dry; then
    log "would install xournalpp (pacman)"
  else
    wait_pacman
    log "installing xournalpp"
    # A stale sync database 404s on download; then refresh with a full upgrade (no partial upgrades).
    pacman -S --needed --noconfirm xournalpp || { wait_pacman; pacman -Syu --needed --noconfirm xournalpp; }
  fi
fi

# 2. KOReader, the official aarch64 Linux build, pinned and checksum-checked. It bundles its own
#    SDL3 and libraries and needs glibc 2.35 or newer.
KO_DIR=$KO_PREFIX/$KO_VER
ko_missing() { [ "$(cat "$KO_DIR/.omk-sha256" 2>/dev/null || true)" != "$KO_SHA256" ] || [ ! -x "$KO_DIR/bin/koreader" ]; }
if [ "${OMK_PEN_KOREADER:-1}" != 0 ] && ko_missing && skip_fetch "downloading KOReader $KO_VER"; then
  :   # the installed KOReader, its link and its icons stay as they are
elif [ "${OMK_PEN_KOREADER:-1}" != 0 ]; then
  if ko_missing; then
    if dry; then
      log "would download $KO_ASSET and install it to $KO_DIR"
    else
      tmp=$(mktemp -d /var/tmp/omk-koreader.XXXXXX)
      trap 'rm -rf "$tmp"' EXIT
      if [ -n "${OMK_KOREADER_TARBALL:-}" ]; then
        cp "$OMK_KOREADER_TARBALL" "$tmp/$KO_ASSET"
      else
        log "downloading KOReader $KO_VER (29 MB)"
        curl -fsSL --retry 3 -o "$tmp/$KO_ASSET" "$KO_URL"
      fi
      echo "$KO_SHA256  $tmp/$KO_ASSET" | sha256sum -c --quiet || die "checksum mismatch for $KO_ASSET"
      mkdir -p "$tmp/x" "$KO_PREFIX"
      tar -xJf "$tmp/$KO_ASSET" -C "$tmp/x"
      [ -x "$tmp/x/bin/koreader" ] && [ -f "$tmp/x/lib/koreader/reader.lua" ] || die "unexpected layout in $KO_ASSET"
      echo "$KO_SHA256" > "$tmp/x/.omk-sha256"
      rm -rf "${KO_DIR:?}.omk-new"
      mv "$tmp/x" "$KO_DIR.omk-new"
      rm -rf "${KO_DIR:?}"
      mv "$KO_DIR.omk-new" "$KO_DIR"
      chmod -R a+rX "$KO_DIR"
      log "installed KOReader $KO_VER in $KO_DIR"
    fi
  fi
  link "$KO_DIR" "$KO_PREFIX/current"
  for d in "$KO_PREFIX"/v*; do
    [ -d "$d" ] && [ "$d" != "$KO_DIR" ] || continue
    if dry; then log "would remove old version $d"; else rm -rf "${d:?}"; log "removed old version $d"; fi
  done
  for s in 256x256 512x512; do
    icon=$KO_DIR/share/icons/hicolor/$s/apps/rocks.koreader.KOReader.png
    [ -f "$icon" ] && put "$icon" "/usr/local/share/icons/hicolor/$s/apps/rocks.koreader.KOReader.png" 0644
  done
fi

# 3. The wrapper, its links and the per-user defaults it copies on first start.
put "$HERE/bin/omarkable-pen" /usr/local/bin/omarkable-pen 0755
[ "${OMK_PEN_KOREADER:-1}" != 0 ] && link omarkable-pen /usr/local/bin/koreader
[ "${OMK_PEN_XOURNALPP:-1}" != 0 ] && link omarkable-pen /usr/local/bin/xournalpp
put "$HERE/config/xournalpp/settings.xml" "$SHARE/xournalpp/settings.xml" 0644
put "$HERE/config/xournalpp/toolbar.ini" "$SHARE/xournalpp/toolbar.ini" 0644
put "$HERE/config/xournalpp/omarkable.gpl" "$SHARE/xournalpp/omarkable.gpl" 0644
put "$HERE/config/koreader/settings.reader.lua" "$SHARE/koreader/settings.reader.lua" 0644
put "$HERE/config/koreader/omarkable-defaults.lua" "$SHARE/koreader/omarkable-defaults.lua" 0644
# The starter library's step and list, for the session's delivery from the seed (books.sh --deliver).
put "$HERE/books.sh" "$SHARE/books.sh" 0644
put "$HERE/books.txt" "$SHARE/books.txt" 0644
# The dictionaries' step and list, for the session start's download (dicts.sh --session).
put "$HERE/dicts.sh" "$SHARE/dicts.sh" 0644
put "$HERE/dicts.txt" "$SHARE/dicts.txt" 0644
put "$HERE/config/koreader/patches/2-omarkable-standardebooks.lua" "$SHARE/koreader/patches/2-omarkable-standardebooks.lua" 0644
put "$HERE/config/koreader/patches/2-omarkable-opds-search.lua" "$SHARE/koreader/patches/2-omarkable-opds-search.lua" 0644
put "$HERE/config/koreader/patches/2-omarkable-opds-catalogs.lua" "$SHARE/koreader/patches/2-omarkable-opds-catalogs.lua" 0644
put "$HERE/config/koreader/patches/2-omarkable-searchall.lua" "$SHARE/koreader/patches/2-omarkable-searchall.lua" 0644

# 4. Desktop entries (same IDs as the upstream ones, so the launcher lists each app once and starts
#    it through the wrapper).
[ "${OMK_PEN_KOREADER:-1}" != 0 ] && put "$HERE/applications/rocks.koreader.KOReader.desktop" "$APPS/rocks.koreader.KOReader.desktop" 0644
[ "${OMK_PEN_XOURNALPP:-1}" != 0 ] && put "$HERE/applications/com.github.xournalpp.xournalpp.desktop" "$APPS/com.github.xournalpp.xournalpp.desktop" 0644
if ! dry && command -v update-desktop-database >/dev/null 2>&1; then update-desktop-database -q "$APPS" || true; fi

# 5. libinput quirk for the pen, as a marked block in the local overrides file (other parts may
#    keep their own blocks there).
BEGIN='# BEGIN omarkable pen (apps/pen/install.sh)'
END='# END omarkable pen'
new=$(mktemp /var/tmp/omk-quirks.XXXXXX)
if [ -f "$QUIRKS" ]; then
  awk -v b="$BEGIN" -v e="$END" '$0 == b {skip = 1} !skip {print} $0 == e {skip = 0}' "$QUIRKS" > "$new"
fi
{ echo "$BEGIN"; cat "$HERE/config/libinput-pen.quirks"; echo "$END"; } >> "$new"
put "$new" "$QUIRKS" 0644
rm -f "$new"

# 6. KOReader's starter library (books.txt: Standard Ebooks, CC0, and the King James Bible): the seed in
#    /usr/local/share/omarkable/books (the base image carries it; only a missing or wrong file is
#    downloaded), then the user's ~/Documents/Books. Downloads, so configs-only runs skip it (the
#    session start still delivers from the seed); books.sh logs and skips what it cannot fetch.
if [ "${OMK_PEN_KOREADER:-1}" != 0 ] && [ "${OMK_PEN_BOOKS:-1}" != 0 ] && ! skip_fetch "the starter books (books.txt)"; then
  OMK_DRY_RUN=$DRY bash "$HERE/books.sh" || log "starter books skipped (books.sh exit $?)"
fi

# 7. KOReader's English dictionaries (dicts.txt: the English Wiktionary, CC BY-SA 3.0 and GFDL, and
#    Princeton's WordNet 1.7), into the user's ~/.config/koreader/data/dict: a dictionary is
#    downloaded only when its folder is missing and the user never deleted it, checked against its
#    SHA-256 before it is unpacked. Downloads, so configs-only runs skip it (the session start fetches
#    what is missing: dicts.sh --session); dicts.sh logs and skips what it cannot fetch.
if [ "${OMK_PEN_KOREADER:-1}" != 0 ] && [ "${OMK_PEN_DICTS:-1}" != 0 ] && ! skip_fetch "the dictionaries (dicts.txt)"; then
  OMK_DRY_RUN=$DRY bash "$HERE/dicts.sh" || log "dictionaries skipped (dicts.sh exit $?)"
fi

if dry; then
  log "dry run done"
else
  log "ready: KOReader $KO_VER (koreader), Xournal++ $(pacman -Q xournalpp 2>/dev/null | awk '{print $2}') (xournalpp)"
fi

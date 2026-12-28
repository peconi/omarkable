#!/usr/bin/bash
# apps/pen/books.sh: KOReader's starter library. The public-domain EPUBs pinned in books.txt
# (Standard Ebooks, CC0; the King James Bible from eBible.org) live in a read-only seed in the system
# tree, /usr/local/share/omarkable/books, which the base image carries, and are copied from there into
# the session user's ~/Documents/Books, the folder KOReader opens on its first start.
#   books.sh            (apps/pen/install.sh, as root) fills the seed: a book is downloaded only when
#                       its seed file is missing or does not match its SHA-256 (a copy the user already
#                       has that matches is taken instead), then delivers to the user.
#   books.sh --deliver  (omarkable-session-init, as the session user, at every session start) delivers
#                       from the seed only: never a network request.
# Delivery: a seed file is copied only after its SHA-256 matched; a file already in the folder is left
# alone; a book the user deleted is not brought back (~/.config/omarkable/starter-books lists the books
# delivered or found there). Downloads: a hidden temp file in the same folder, checked, then renamed,
# so nothing half-written ever shows; offline or unreachable: one log line, the rest is skipped, the
# next run fetches what is missing; a book whose pin no longer matches (a corrected edition) is
# skipped with a log line. It never fails: the exit status is 0. In a base image build
# (/var/lib/omarkable/base-image-build, tools/image/build.sh) it fills the seed only.
# Environment:
#   OMK_USER=omk          the session user (--deliver as a user: that user)
#   OMK_DRY_RUN=1         report only
#   OMK_BOOKS_LIST=FILE   the list (default: books.txt next to this script)
#   OMK_BOOKS_SEED=DIR    the seed (default: /usr/local/share/omarkable/books)
#   OMK_BOOKS_DIR=DIR     the folder (default: the user's ~/Documents/Books)
#   OMK_BOOKS_STATE=FILE  the record of delivered books (default: the user's ~/.config/omarkable/starter-books)
#   OMK_BOOKS_IMAGE_MARK=FILE  the base image build's mark (default: /var/lib/omarkable/base-image-build)
#   OMK_BOOKS_CURL=curl   the downloader (the test uses a fake)
#   OMK_BOOKS_PAUSE=1     seconds between two downloads (one download at a time)
# SPDX-License-Identifier: MIT
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
LIST=${OMK_BOOKS_LIST:-$HERE/books.txt}
MODE=all
[ "${1:-}" = --deliver ] && MODE=deliver
if [ "$MODE" = deliver ] && [ "$(id -u)" != 0 ]; then U=${OMK_USER:-$(id -un)}; else U=${OMK_USER:-omk}; fi
SEED=${OMK_BOOKS_SEED:-/usr/local/share/omarkable/books}
IMAGE_MARK=${OMK_BOOKS_IMAGE_MARK:-/var/lib/omarkable/base-image-build}
DRY=${OMK_DRY_RUN:-0}
CURL=${OMK_BOOKS_CURL:-curl}
PAUSE=${OMK_BOOKS_PAUSE:-1}
UA="omarkable-installer (KOReader starter books; https://github.com/peconi/omarkable)"

log() { printf 'omarkable-pen: starter books: %s\n' "$*" >&2; }

[ -r "$LIST" ] || { log "no list at $LIST: skipped"; exit 0; }
H=""
if [ -z "${OMK_BOOKS_DIR:-}" ] || [ -z "${OMK_BOOKS_STATE:-}" ]; then
  H=$(getent passwd "$U" 2>/dev/null | cut -d: -f6)
  [ -n "$H" ] && [ -d "$H" ] || H=""
fi
HOMEOK=1
if [ -z "$H" ] && { [ -z "${OMK_BOOKS_DIR:-}" ] || [ -z "${OMK_BOOKS_STATE:-}" ]; }; then HOMEOK=0; fi
DIR=${OMK_BOOKS_DIR:-$H/Documents/Books}
STATE=${OMK_BOOKS_STATE:-$H/.config/omarkable/starter-books}
OWN=0
[ "$(id -u)" = 0 ] && id "$U" >/dev/null 2>&1 && OWN=1

mkd() { # creates a folder and its missing parents, owned by the user when run as root
  [ -d "$1" ] && return 0
  mkd "$(dirname "$1")" || return 1
  mkdir "$1" || return 1
  [ $OWN = 1 ] && chown "$U:" "$1"
  return 0
}
remember() { # name: a book delivered or found in the folder
  grep -qxF "$1" "$STATE" 2>/dev/null && return 0
  mkd "$(dirname "$STATE")" || return 0
  printf '%s\n' "$1" >> "$STATE"
  [ $OWN = 1 ] && chown "$U:" "$STATE"
  return 0
}
valid() { # sha url name
  case $1 in *[!0-9a-f]*) return 1 ;; esac
  [ ${#1} = 64 ] || return 1
  case $2 in
    https://standardebooks.org/ebooks/*/downloads/*.epub) ;;
    https://ebible.org/epub/*/*) return 1 ;;
    https://ebible.org/epub/*.epub) ;;   # the King James Bible: Standard Ebooks has no Bible
    *) return 1 ;;
  esac
  case $3 in ''|.*|*/*) return 1 ;; *.epub) return 0 ;; esac
  return 1
}

PART=""
trap '[ -n "$PART" ] && rm -f "$PART"' EXIT
NETRC=0
get() { # url file: 0 fetched, 2 network down (curl's exit in NETRC), 1 other failure
  "$CURL" -fsSL --retry 2 --connect-timeout 20 --max-time 900 -A "$UA" -o "$2" "$1" </dev/null
  NETRC=$?
  case $NETRC in
    0) return 0 ;;
    5|6|7|28|35|52|55|56) return 2 ;;
    *) return 1 ;;
  esac
}
fetch() { # sha url name dir: 0 in dir, 2 network down, 1 skipped (logged)
  local sha=$1 url=$2 name=$3 to=$4 next got rc
  PART=$to/.$name.omk-part
  rm -f "$PART"
  get "$url" "$PART"; rc=$?
  if [ $rc != 0 ]; then rm -f "$PART"; [ $rc = 1 ] && log "$name: download failed (curl exit $NETRC): skipped"; return $rc; fi
  if [ "$(head -c 2 "$PART")" != PK ]; then
    # Standard Ebooks answers a download link with a thank-you page; its meta refresh carries the
    # real link with a short-lived download token.
    next=$(tr '\n' ' ' < "$PART" | sed -n 's/.*http-equiv="refresh" content="[0-9]*; *url=\([^"]*\)".*/\1/p' | sed 's/&amp;/\&/g')
    rm -f "$PART"
    case $next in
      /*) next=https://standardebooks.org$next ;;
      https://standardebooks.org/*) ;;
      *) log "$name: Standard Ebooks sent no EPUB and no download link: skipped"; return 1 ;;
    esac
    get "$next" "$PART"; rc=$?
    if [ $rc != 0 ]; then rm -f "$PART"; [ $rc = 1 ] && log "$name: download failed (curl exit $NETRC): skipped"; return $rc; fi
  fi
  got=$(sha256sum < "$PART" | cut -c1-64)
  if [ "$got" != "$sha" ]; then
    rm -f "$PART"
    log "$name: checksum mismatch (got $got; Standard Ebooks may have released a corrected edition, refresh apps/pen/books.txt): skipped"
    return 1
  fi
  chmod 0644 "$PART"
  mv -f "$PART" "$to/$name" || { rm -f "$PART"; return 1; }
  PART=""
  return 0
}
matches() { [ -f "$2" ] && [ "$(sha256sum < "$2" | cut -c1-64)" = "$1" ]; }   # sha file
deliver() { # sha name: copies the seed's file into the folder (temp file, check, rename)
  local sha=$1 name=$2
  mkd "$DIR" || return 1
  PART=$DIR/.$name.omk-part
  cp "$SEED/$name" "$PART" 2>/dev/null && matches "$sha" "$PART" || { rm -f "$PART"; PART=""; return 1; }
  chmod 0644 "$PART"
  [ $OWN = 1 ] && chown "$U:" "$PART"
  mv -f "$PART" "$DIR/$name" || { rm -f "$PART"; PART=""; return 1; }
  PART=""
}

# 1. The seed (not with --deliver): download only what is missing or does not match.
total=0 seeded=0 fetched=0 failed=0 left=0 down=""
if [ "$MODE" = all ]; then
  while read -r sha url name <&3; do
    case $sha in ''|'#'*) continue ;; esac
    total=$((total + 1))
    if ! valid "$sha" "$url" "$name"; then log "bad line in $LIST: $sha $url $name"; failed=$((failed + 1)); continue; fi
    if matches "$sha" "$SEED/$name"; then seeded=$((seeded + 1)); continue; fi
    if [ -n "$down" ]; then left=$((left + 1)); continue; fi
    if [ "$DRY" = 1 ]; then log "would download $name into $SEED"; continue; fi
    [ -d "$SEED" ] || mkdir -p "$SEED" || { log "cannot create $SEED: skipped"; break; }
    if [ $HOMEOK = 1 ] && matches "$sha" "$DIR/$name" && cp "$DIR/$name" "$SEED/.$name.omk-part" && matches "$sha" "$SEED/.$name.omk-part"; then
      chmod 0644 "$SEED/.$name.omk-part"; chown 0:0 "$SEED/.$name.omk-part" 2>/dev/null
      mv -f "$SEED/.$name.omk-part" "$SEED/$name" && { seeded=$((seeded + 1)); continue; }
    fi
    rm -f "$SEED/.$name.omk-part"
    [ $((fetched + failed)) -gt 0 ] && sleep "$PAUSE"
    fetch "$sha" "$url" "$name" "$SEED"
    case $? in
      0) fetched=$((fetched + 1)); seeded=$((seeded + 1)); log "downloaded $name into $SEED" ;;
      2) down=$NETRC; left=$((left + 1)) ;;
      *) failed=$((failed + 1)) ;;
    esac
  done 3< "$LIST"
  [ -n "$down" ] && log "offline or the book's site unreachable (curl exit $down): $left book(s) not downloaded; run apps/pen/install.sh again when online"
  [ "$DRY" = 1 ] || log "seed: $seeded of $total in $SEED ($fetched downloaded, $((failed + left)) skipped)"
fi

# 2. Delivery into the user's folder, from the seed only.
if [ -f "$IMAGE_MARK" ] && [ "$MODE" = all ]; then log "base image build: the seed only (the first session start delivers)"; exit 0; fi
if [ $HOMEOK = 0 ]; then log "no home folder for user $U yet: skipped (the first session start delivers)"; exit 0; fi
total=0 have=0 new=0 gone=0 missing=0
while read -r sha url name <&3; do
  case $sha in ''|'#'*) continue ;; esac
  valid "$sha" "$url" "$name" || continue
  total=$((total + 1))
  if [ -e "$DIR/$name" ]; then have=$((have + 1)); [ "$DRY" = 1 ] || remember "$name"; continue; fi
  if grep -qxF "$name" "$STATE" 2>/dev/null; then gone=$((gone + 1)); continue; fi
  if ! matches "$sha" "$SEED/$name"; then missing=$((missing + 1)); continue; fi
  if [ "$DRY" = 1 ]; then log "would copy $name into $DIR"; continue; fi
  if deliver "$sha" "$name"; then new=$((new + 1)); remember "$name"; log "added $name"; else missing=$((missing + 1)); fi
done 3< "$LIST"
[ $gone -gt 0 ] && [ "$MODE" = all ] && log "$gone book(s) deleted by the user earlier, not brought back"
if [ "$DRY" != 1 ] && { [ "$MODE" = all ] || [ $new -gt 0 ]; }; then
  log "$((have + new)) of $total in $DIR ($new new, $have already there, $gone deleted by the user, $missing not in the seed)"
fi
exit 0

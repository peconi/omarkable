#!/usr/bin/bash
# apps/pen/dicts.sh: KOReader's English dictionaries. The StarDict dictionaries pinned in dicts.txt
# (the English Wiktionary, CC BY-SA 3.0 and GFDL; Princeton's WordNet 1.7) are downloaded from the
# hosts KOReader's own "Download dictionaries" list names into the session user's KOReader
# dictionary folder, ~/.config/koreader/data/dict, so a word held in a book shows its definition.
#   dicts.sh            (apps/pen/install.sh, as root, online) fills the user's folder; files owned by
#                       the user.
#   dicts.sh --session  (omarkable-session-init, as the session user, in the background at every
#                       session start) the same for that user, so a tablet installed from the base
#                       image (no user yet at build time) or updated in configs-only mode gets them at
#                       its first start online. Nothing missing: no network request at all.
# A dictionary is downloaded only when its folder is missing and was never delivered: a folder
# already there (KOReader's own downloader uses the same name) is left alone, and one the user
# deleted is not brought back (~/.config/omarkable/koreader-dicts lists the dictionaries delivered or
# found). An archive is checked against its SHA-256 before anything is unpacked, must hold exactly
# the listed top folder with regular files only and a .ifo, and is unpacked into a hidden temp folder
# beside the dictionaries, then renamed into place, so KOReader never sees half a dictionary.
# One run at a time (a lock folder in the dictionary folder). Offline or unreachable: one log line,
# the rest waits for the next run. It never fails: exit 0.
# In a base image build (/var/lib/omarkable/base-image-build) it does nothing.
# Environment:
#   OMK_USER=omk             the session user (--session or as a user: that user)
#   OMK_DRY_RUN=1            report only
#   OMK_DICTS_LIST=FILE      the list (default: dicts.txt next to this script)
#   OMK_DICTS_DIR=DIR        the folder (default: the user's ~/.config/koreader/data/dict)
#   OMK_DICTS_STATE=FILE     the record (default: the user's ~/.config/omarkable/koreader-dicts)
#   OMK_DICTS_IMAGE_MARK=FILE  the base image build's mark
#   OMK_DICTS_CURL=curl      the downloader (the test uses a fake)
#   OMK_DICTS_PAUSE=1        seconds between two downloads
#   OMK_DICTS_MIN_FREE_KB=153600  free space the folder's file system needs before a download
# SPDX-License-Identifier: MIT
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
LIST=${OMK_DICTS_LIST:-$HERE/dicts.txt}
if [ "${1:-}" = --session ] || [ "$(id -u)" != 0 ]; then U=${OMK_USER:-$(id -un)}; else U=${OMK_USER:-omk}; fi
IMAGE_MARK=${OMK_DICTS_IMAGE_MARK:-/var/lib/omarkable/base-image-build}
DRY=${OMK_DRY_RUN:-0}
CURL=${OMK_DICTS_CURL:-curl}
PAUSE=${OMK_DICTS_PAUSE:-1}
MINFREE=${OMK_DICTS_MIN_FREE_KB:-153600}
UA="omarkable-installer (KOReader dictionaries; https://github.com/peconi/omarkable)"

log() { printf 'omarkable-pen: dictionaries: %s\n' "$*" >&2; }

[ -f "$IMAGE_MARK" ] && { log "base image build: skipped (the first session start downloads)"; exit 0; }
[ -r "$LIST" ] || { log "no list at $LIST: skipped"; exit 0; }
H=""
if [ -z "${OMK_DICTS_DIR:-}" ] || [ -z "${OMK_DICTS_STATE:-}" ]; then
  H=$(getent passwd "$U" 2>/dev/null | cut -d: -f6)
  [ -n "$H" ] && [ -d "$H" ] || { log "no home folder for user $U yet: skipped (the first session start downloads)"; exit 0; }
fi
DIR=${OMK_DICTS_DIR:-$H/.config/koreader/data/dict}
STATE=${OMK_DICTS_STATE:-$H/.config/omarkable/koreader-dicts}
OWN=0
[ "$(id -u)" = 0 ] && [ "$U" != root ] && id "$U" >/dev/null 2>&1 && OWN=1

mkd() { # creates a folder and its missing parents, owned by the user when run as root
  [ -d "$1" ] && return 0
  mkd "$(dirname "$1")" || return 1
  mkdir "$1" || return 1
  [ $OWN = 1 ] && chown "$U:" "$1"
  return 0
}
remember() { # name: a dictionary delivered or found in the folder
  grep -qxF "$1" "$STATE" 2>/dev/null && return 0
  mkd "$(dirname "$STATE")" || return 0
  printf '%s\n' "$1" >> "$STATE"
  [ $OWN = 1 ] && chown "$U:" "$STATE"
  return 0
}
valid() { # sha url name
  case $1 in *[!0-9a-f]*) return 1 ;; esac
  [ ${#1} = 64 ] || return 1
  case $2 in https://*.tar.gz) ;; *) return 1 ;; esac
  case $3 in ''|.*|*/*) return 1 ;; esac
  return 0
}

PART="" NEW="" LOCK=$DIR/.omk-dicts.lock LOCKED=0
cleanup() {
  [ -n "$PART" ] && rm -f "$PART"
  [ -n "$NEW" ] && rm -rf "$NEW"
  [ $LOCKED = 1 ] && rm -rf "$LOCK"
  return 0
}
trap cleanup EXIT
# One run at a time (install.sh as root and a session start's run may overlap): a lock folder with
# the holder's pid; a lock whose process is gone (or one left without a pid for 10 minutes, or one
# older than 2 hours: a reused pid) is taken over.
lock() {
  local pid
  [ $LOCKED = 1 ] && return 0
  if ! mkdir "$LOCK" 2>/dev/null; then
    pid=$(cat "$LOCK/pid" 2>/dev/null)
    if [ -n "$pid" ]; then
      # A live pid holds it, unless the lock is older than any run takes (two downloads of at most
      # 3 x 15 minutes: 2 hours), when that pid now names another process (the holder was killed).
      ps -p "$pid" >/dev/null 2>&1 && [ -z "$(find "$LOCK" -maxdepth 0 -mmin +120 2>/dev/null)" ] && return 1
    elif [ -z "$(find "$LOCK" -maxdepth 0 -mmin +10 2>/dev/null)" ]; then
      return 1
    fi
    rm -rf "$LOCK"
    mkdir "$LOCK" 2>/dev/null || return 1
  fi
  LOCKED=1
  echo $$ > "$LOCK/pid"
  return 0
}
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
layout_ok() { # archive name: exactly one top folder, the listed one; no absolute path, no ..
  local m
  m=$(tar -tzf "$1" 2>/dev/null) || return 1
  [ -n "$m" ] || return 1
  printf '%s\n' "$m" | while IFS= read -r e; do
    case $e in
      "$2"|"$2/"|"$2/"*) ;;
      *) echo bad; break ;;
    esac
    case /$e/ in */../*|*/./*) echo bad; break ;; esac
  done | grep -q bad && return 1
  return 0
}
install_one() { # sha url name: 0 installed, 2 network down, 1 skipped (logged)
  local sha=$1 url=$2 name=$3 got rc
  PART=$DIR/.$name.tar.gz.omk-part
  NEW=$DIR/.$name.omk-new
  rm -f "$PART"; rm -rf "$NEW"
  get "$url" "$PART"; rc=$?
  if [ $rc != 0 ]; then rm -f "$PART"; [ $rc = 1 ] && log "$name: download failed (curl exit $NETRC): skipped"; return $rc; fi
  got=$(sha256sum < "$PART" | cut -c1-64)
  if [ "$got" != "$sha" ]; then
    rm -f "$PART"
    log "$name: checksum mismatch (got $got; the host may have changed the file, refresh apps/pen/dicts.txt): skipped"
    return 1
  fi
  if ! layout_ok "$PART" "$name"; then
    rm -f "$PART"; log "$name: unexpected archive layout (one top folder named after the list expected): skipped"; return 1
  fi
  mkdir "$NEW" && tar -xzf "$PART" -C "$NEW" --no-same-owner 2>/dev/null || { rm -f "$PART"; rm -rf "$NEW"; log "$name: could not unpack: skipped"; return 1; }
  rm -f "$PART"; PART=""
  if [ -n "$(find "$NEW" ! -type f ! -type d | head -n 1)" ] || [ -z "$(find "$NEW/$name" -maxdepth 1 -name '*.ifo' -type f | head -n 1)" ]; then
    rm -rf "$NEW"; log "$name: unexpected archive layout (regular files and a .ifo expected): skipped"; return 1
  fi
  chmod -R u+rwX,go+rX,go-w "$NEW"
  [ $OWN = 1 ] && chown -R "$U:" "$NEW"
  # A folder of that name that appeared meanwhile (KOReader's own downloader) is kept as it is: mv
  # would put this copy inside it.
  if [ -e "$DIR/$name" ]; then rm -rf "$NEW"; NEW=""; log "$name: appeared in $DIR meanwhile: kept"; return 3; fi
  mv "$NEW/$name" "$DIR/$name" || { rm -rf "$NEW"; return 1; }
  rm -rf "$NEW"; NEW=""
  return 0
}

total=0 have=0 new=0 gone=0 failed=0 left=0 down=""
while read -r sha url name <&3; do
  case $sha in ''|'#'*) continue ;; esac
  total=$((total + 1))
  if ! valid "$sha" "$url" "$name"; then log "bad line in $LIST: $sha $url $name"; failed=$((failed + 1)); continue; fi
  if [ -e "$DIR/$name" ]; then have=$((have + 1)); [ "$DRY" = 1 ] || remember "$name"; continue; fi
  if grep -qxF "$name" "$STATE" 2>/dev/null; then gone=$((gone + 1)); continue; fi
  if [ -n "$down" ]; then left=$((left + 1)); continue; fi
  if [ "$DRY" = 1 ]; then log "would download $name into $DIR"; continue; fi
  mkd "$DIR" || { log "cannot create $DIR: skipped"; break; }
  lock || { log "another run is downloading dictionaries into $DIR: skipped"; left=$((left + 1)); break; }
  free=$(df -Pk "$DIR" 2>/dev/null | awk 'NR == 2 {print $4}')
  if [ -n "$free" ] && [ "$free" -lt "$MINFREE" ] 2>/dev/null; then
    log "only ${free} KB free in $DIR (${MINFREE} KB wanted): skipped"; left=$((left + 1)); break
  fi
  [ $((new + failed)) -gt 0 ] && sleep "$PAUSE"
  install_one "$sha" "$url" "$name"
  case $? in
    0) new=$((new + 1)); remember "$name"; log "added $name" ;;
    3) have=$((have + 1)); remember "$name" ;;
    2) down=$NETRC; left=$((left + 1)) ;;
    *) failed=$((failed + 1)) ;;
  esac
done 3< "$LIST"
[ -n "$down" ] && log "offline or the dictionary host unreachable (curl exit $down): $left dictionary(ies) not downloaded; the next session start tries again"
if [ "$DRY" != 1 ] && { [ $new -gt 0 ] || [ $failed -gt 0 ] || [ -n "$down" ] || [ "${1:-}" != --session ]; }; then
  log "$((have + new)) of $total in $DIR ($new new, $have already there, $gone deleted by the user, $((failed + left)) skipped)"
fi
exit 0

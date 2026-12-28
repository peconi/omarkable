#!/usr/bin/env bash
# devstate.sh: a developer tool, not a product feature. Keeps the owner's own state of a test tablet
# (Bluetooth pairings, Wi-Fi networks, the reMarkable cloud pairing, his files, optionally his session
# settings) in a private folder on this computer, so a dev reinstall does not mean pairing and adding
# everything again. A release test stays clean: nothing is ever restored unless you ask.
#
#   tools/dev/devstate.sh save    [--host H] [--only PARTS] [--name NAME] [--from-root DIR]
#   tools/dev/devstate.sh restore [SET] [--host H] [--only PARTS] [--force-adapter] [--dry-run] [--yes]
#   tools/dev/devstate.sh list
#
#   PARTS          comma separated: bluetooth, wifi, rmsync, files, settings.
#                  save takes bluetooth,wifi,rmsync,files by default (settings only with --only);
#                  restore puts back bluetooth,wifi,rmsync by default (files and settings only with --only)
#   --host H       ssh destination of the tablet in full mode (default $OMK_DEVSTATE_HOST, else
#                  $OMK_SYNC_HOST, else root@10.11.99.1); an alias such as omk-full
#   --name NAME    the set's name (default the UTC time, 2026-12-28T191500); never overwritten
#   --from-root D  save from a folder laid out like the tablet's / (an unpacked backup) instead of ssh
#   SET            a set's name (default the newest)
#   --dry-run      restore: show what would change and stop. Without --yes restore always shows this
#                  first and asks before it writes anything (no answer is no)
#   --force-adapter  restore pairings saved for another Bluetooth adapter onto this tablet's adapter
#                  (pairings belong to an adapter's address; without it a different adapter is refused)
#
# The sets live in $OMK_DEVSTATE_DIR (default ~/.config/omarkable/devstate/<set>/): folders 0700, files
# 0600, refused inside a git repository. They hold secrets (link keys, Wi-Fi passphrases, the cloud
# token): this tool never prints them, list shows names and counts only. The tablet half is
# tools/dev/devstate-tablet.sh, sent over ssh at each run; restore works in full mode only.
# Exit: 0 done, 1 failed, 2 usage, 3 no full-mode tablet reachable, 4 refused: another Bluetooth adapter.
set -u

HERE=$(cd "$(dirname "$0")" && pwd -P)
TABLET=$HERE/devstate-tablet.sh
STORE=${OMK_DEVSTATE_DIR:-$HOME/.config/omarkable/devstate}
ALL_PARTS="bluetooth wifi rmsync files settings"
SSH_OPTS="-o BatchMode=yes -o ConnectTimeout=8 -o ServerAliveInterval=10"

usage() { sed -n '2,32p' "$0" | sed 's/^# \{0,1\}//'; }
log() { printf 'devstate: %s\n' "$*"; }
die() { rc=$1; shift; printf 'devstate: %s\n' "$*" >&2; exit "$rc"; }

VERB=${1:-}
[ $# -gt 0 ] && shift
HOST="" ONLY="" NAME="" FROM="" SET="" FORCE=0 DRY=0 YES=0
while [ $# -gt 0 ]; do
  case $1 in
    --host) [ $# -ge 2 ] || die 2 "--host needs a value"; HOST=$2; shift ;;
    --only) [ $# -ge 2 ] || die 2 "--only needs a value"; ONLY=$2; shift ;;
    --name) [ $# -ge 2 ] || die 2 "--name needs a value"; NAME=$2; shift ;;
    --from-root) [ $# -ge 2 ] || die 2 "--from-root needs a folder"; FROM=$2; shift ;;
    --force-adapter) FORCE=1 ;;
    --dry-run) DRY=1 ;;
    --yes) YES=1 ;;
    -h | --help) usage; exit 0 ;;
    -*) usage >&2; die 2 "unknown option $1" ;;
    *) [ -z "$SET" ] || die 2 "one set at a time"; SET=$1 ;;
  esac
  shift
done
[ -n "$HOST" ] || HOST=${OMK_DEVSTATE_HOST:-${OMK_SYNC_HOST:-root@10.11.99.1}}
case $HOST in *[!A-Za-z0-9@._:-]* | -*) die 2 "bad --host $HOST" ;; esac

parts_of() { # LIST DEFAULT: the parts asked for, checked, in the tool's order
  local want p ok out=""
  want=$(printf '%s' "${1:-$2}" | tr ',' ' ')
  for p in $want; do
    ok=0; for a in $ALL_PARTS; do [ "$p" = "$a" ] && ok=1; done
    [ "$ok" = 1 ] || die 2 "unknown part $p (parts: $ALL_PARTS)"
  done
  for a in $ALL_PARTS; do for p in $want; do [ "$p" = "$a" ] && out="$out $a" && break; done; done
  printf '%s' "${out# }"
}

# The store: private, never inside a git repository (a set must never be committed).
store_check() {
  local d=$STORE
  while [ ! -d "$d" ] && [ "$d" != / ] && [ -n "$d" ]; do d=$(dirname "$d"); done
  if git -C "$d" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    die 2 "refused: $STORE is inside a git repository; the sets hold secrets (set OMK_DEVSTATE_DIR elsewhere)"
  fi
}
store_make() {
  store_check
  (umask 077 && mkdir -p "$STORE") && chmod 700 "$STORE" || die 1 "cannot make $STORE"
}

# remote VERB ARGS...: the tablet half, on the tablet over ssh (or on a folder with --from-root).
# The script travels inside the command as base64, so stdin stays free for a part's archive. Its
# arguments are part names and adapter addresses only, all checked before they get here.
remote() {
  if [ -n "$FROM" ]; then OMK_DEVSTATE_ROOT=$FROM bash "$TABLET" "$@"; return; fi
  local b64
  b64=$(base64 <"$TABLET" | tr -d '\n')
  # shellcheck disable=SC2086,SC2029
  ssh $SSH_OPTS "$HOST" "bash -c \"\$(printf %s $b64 | base64 -d)\" devstate-tablet $*"
}

tablet_info() { # into $INFO; exit 3 unless a full-mode tablet answers
  INFO=$(remote info </dev/null 2>/dev/null) || INFO=""
  case $INFO in
    *"mode full"*) ;;
    *"mode light"* | *"mode none"*) die 3 "$HOST is not running omarkable in full mode (devstate works with full mode only)" ;;
    *) die 3 "no tablet answers at $HOST" ;;
  esac
}

index_part() { # SETDIR PART: names and counts of a saved part, never a secret
  local s=$1 p=$2 f=$1/$2.tgz m a d
  case $p in
    bluetooth)
      tar -tzf "$f" | sed -n 's|^var/lib/bluetooth/\([0-9A-F:]\{17\}\)/$|\1|p; s|^var/lib/bluetooth/\([0-9A-F:]\{17\}\)/settings$|\1|p' | sort -u |
        while read -r a; do echo "bluetooth adapter $a"; done
      tar -tzf "$f" | grep -E '^var/lib/bluetooth/[0-9A-F:]{17}/[0-9A-F:]{17}/info$' | while IFS= read -r m; do
        a=${m#var/lib/bluetooth/}; d=${a#*/}; a=${a%%/*}; d=${d%%/*}
        echo "bluetooth device $a $d $(tar -xOzf "$f" "$m" | sed -n 's/^Name=//p' | head -n 1)"
      done ;;
    wifi) tar -tzf "$f" | sed -n 's|^var/lib/iwd/\([^/][^/]*\)$|wifi network \1|p' ;;
    rmsync) echo "rmsync files $(tar -tzf "$f" | grep -cv '/$')" ;;
    files)
      for d in Documents Drive .config/koreader; do
        echo "files $d $(tar -tzf "$f" | grep -v '/$' | grep -c "^home/omk/$d/")"
      done ;;
    settings)
      tar -xOzf "$f" home/omk/.local/state/omarkable/theme/current.json 2>/dev/null >"$s/.cur" || :
      printf 'settings theme %s %s %s\n' "$(sed -n 's/.*"id": *"\([^"]*\)".*/\1/p' "$s/.cur" | head -n 1)" \
        "$(sed -n 's/.*"variant": *"\([^"]*\)".*/\1/p' "$s/.cur" | head -n 1)" \
        "$(sed -n 's/.*"background": *"\([^"]*\)".*/\1/p' "$s/.cur" | head -n 1)"
      rm -f "$s/.cur"
      tar -xOzf "$f" var/lib/omarkable/state/session.conf 2>/dev/null |
        grep -E '^OMK_(SCALE|REFRESH_LEVEL|COLOR_BAR|COLOR_WALLPAPER|COLOR_APPS|BAR_BACKGROUND|POWER_PROFILE|ROTATION|CMD_STYLE|MOD_KEY|XKB_LAYOUT|HANDEDNESS)=[A-Za-z0-9._-]*$' |
        sed 's/^/settings key /' || : ;;
  esac
}

do_save() {
  local parts p rc dest tmp n=0
  parts=$(parts_of "$ONLY" "bluetooth,wifi,rmsync,files") || exit 2
  [ -n "$NAME" ] || NAME=$(date -u +%Y-%m-%dT%H%M%S)
  case $NAME in *[!A-Za-z0-9._-]* | .* | '') die 2 "bad --name $NAME (letters, digits, . _ -)" ;; esac
  store_check
  if [ -n "$FROM" ]; then
    [ -d "$FROM" ] || die 2 "--from-root: no folder $FROM"
    FROM=$(cd "$FROM" && pwd -P)
  else
    tablet_info
  fi
  store_make
  dest=$STORE/$NAME
  [ ! -e "$dest" ] || die 1 "a set named $NAME exists already: $dest"
  tmp=$STORE/.$NAME.partial
  rm -rf "$tmp" && (umask 077 && mkdir "$tmp") || die 1 "cannot write $tmp"
  umask 077
  for p in $parts; do
    remote save "$p" </dev/null >"$tmp/$p.tgz"
    rc=$?
    if [ "$rc" = 5 ]; then rm -f "$tmp/$p.tgz"; log "$p: nothing on the tablet"; continue; fi
    if [ "$rc" != 0 ] || ! tar -tzf "$tmp/$p.tgz" >/dev/null 2>&1; then rm -rf "$tmp"; die 1 "$p: saving failed (exit $rc)"; fi
    index_part "$tmp" "$p" >>"$tmp/index"
    n=$((n + 1)); log "$p: saved"
  done
  [ "$n" -gt 0 ] || { rm -rf "$tmp"; die 1 "nothing saved"; }
  {
    echo "omarkable-devstate-set"   # first line: tools/check-no-keys.sh finds a set by it
    echo "saved $(date -u +%Y-%m-%dT%H:%M:%SZ)"
    if [ -n "$FROM" ]; then echo "host from-root"; else echo "host $HOST"; fi
    echo "parts$(for p in $parts; do [ -f "$tmp/$p.tgz" ] && printf ' %s' "$p"; done)"
  } >"$tmp/manifest"
  touch "$tmp/index"
  chmod 600 "$tmp"/* && chmod 700 "$tmp" && mv "$tmp" "$dest" || die 1 "cannot finish $dest"
  log "saved: $dest"
}

summary() { # SETDIR: one set for people, names only
  local s=$1 n
  printf '%s  (%s, from %s)\n' "${s##*/}" "$(sed -n 's/^saved //p' "$s/manifest")" "$(sed -n 's/^host //p' "$s/manifest")"
  if [ -f "$s/bluetooth.tgz" ]; then
    n=$(grep -c '^bluetooth device ' "$s/index")
    printf '  bluetooth: %s pairing(s), adapter %s: %s\n' "$n" "$(sed -n 's/^bluetooth adapter //p' "$s/index" | tr '\n' ' ' | sed 's/ $//')" \
      "$(sed -n 's/^bluetooth device [^ ]* [^ ]* //p' "$s/index" | tr '\n' ',' | sed 's/,$//; s/,/, /g')"
  fi
  if [ -f "$s/wifi.tgz" ]; then
    printf '  wifi: %s network(s): %s\n' "$(grep -c '^wifi network ' "$s/index")" \
      "$(sed -n 's/^wifi network //p' "$s/index" | tr '\n' ',' | sed 's/,$//; s/,/, /g')"
  fi
  if [ -f "$s/rmsync.tgz" ]; then printf '  rmsync: paired (%s file(s))\n' "$(sed -n 's/^rmsync files //p' "$s/index")"; fi
  if [ -f "$s/files.tgz" ]; then
    printf '  files: %s\n' "$(sed -n 's/^files \([^ ]*\) \([0-9]*\)$/\1 \2/p' "$s/index" | tr '\n' ',' | sed 's/,$//; s/,/, /g')"
  fi
  if [ -f "$s/settings.tgz" ]; then
    printf '  settings: theme %s; %s\n' "$(sed -n 's/^settings theme //p' "$s/index")" \
      "$(sed -n 's/^settings key OMK_//p' "$s/index" | tr '\n' ' ' | sed 's/ $//')"
  fi
}

do_list() {
  local s found=0
  [ -d "$STORE" ] || { log "no saved sets in $STORE"; return 0; }
  for s in "$STORE"/*; do
    [ -f "$s/manifest" ] || continue
    found=1; summary "$s"
  done
  [ "$found" = 1 ] || log "no saved sets in $STORE"
}

do_restore() {
  local parts p s have to="" sa ta n
  parts=$(parts_of "$ONLY" "bluetooth,wifi,rmsync") || exit 2
  [ -n "$FROM" ] && die 2 "--from-root is for save"
  if [ -z "$SET" ]; then
    for s in "$STORE"/*; do [ -f "$s/manifest" ] && SET=${s##*/}; done
    [ -n "$SET" ] || die 1 "no saved sets in $STORE"
  fi
  case $SET in *[!A-Za-z0-9._-]* | .*) die 2 "bad set name $SET" ;; esac
  s=$STORE/$SET
  [ -f "$s/manifest" ] || die 1 "no set named $SET in $STORE (tools/dev/devstate.sh list)"
  have=""
  for p in $parts; do
    if [ -f "$s/$p.tgz" ]; then have="$have $p"; else log "$p: not in this set"; fi
  done
  [ -n "$have" ] || die 1 "none of the asked parts is in $SET"
  tablet_info
  log "set $SET onto $HOST"
  # Pairings belong to the adapter's address: refuse another adapter unless told.
  case " $have " in
    *" bluetooth "*)
      ta=$(printf '%s\n' "$INFO" | sed -n 's/^adapter //p')
      sa=$(sed -n 's/^bluetooth adapter //p' "$s/index")
      if [ -z "$ta" ]; then
        die 4 "refused: the tablet shows no Bluetooth adapter yet; switch Bluetooth on once, then try again"
      fi
      for a in $sa; do
        if ! printf '%s\n' "$ta" | grep -qxF "$a"; then
          if [ "$FORCE" = 1 ]; then
            [ "$(printf '%s\n' "$ta" | wc -l | tr -d ' ')" = 1 ] || die 4 "refused: the tablet has several adapters; --force-adapter needs exactly one"
            to="--to-adapter $ta"
            log "bluetooth: --force-adapter: the pairings saved for adapter $a go onto this tablet's adapter $ta"
          else
            die 4 "refused: pairings are per adapter: this set's are for adapter $a, this tablet's is $(printf '%s' "$ta" | tr '\n' ' '). --force-adapter moves them (the devices may still need pairing again)"
          fi
        fi
      done ;;
  esac
  for p in $have; do
    if [ "$p" = bluetooth ]; then remote plan "$p" $to <"$s/$p.tgz"; else remote plan "$p" <"$s/$p.tgz"; fi ||
      die 1 "$p: the dry run failed on the tablet"
  done
  if [ "$DRY" = 1 ]; then log "dry run: nothing written"; return 0; fi
  if [ "$YES" != 1 ]; then
    printf 'devstate: restore these parts (%s) onto %s? [y/N] ' "${have# }" "$HOST"
    ans=""; IFS= read -r ans || ans=""
    [ -t 0 ] || echo "$ans"
    case $ans in y | Y | yes) ;; *) log "nothing restored"; return 0 ;; esac
  fi
  n=0
  # Wi-Fi last: whatever happens to the network, the other parts are in place first.
  for p in bluetooth rmsync files settings wifi; do
    case " $have " in *" $p "*) ;; *) continue ;; esac
    if [ "$p" = bluetooth ]; then remote apply "$p" $to <"$s/$p.tgz"; else remote apply "$p" <"$s/$p.tgz"; fi ||
      { log "$p: FAILED"; n=$((n + 1)); }
  done
  [ "$n" = 0 ] || die 1 "$n part(s) failed"
  log "restored:$have"
}

case $VERB in
  save) do_save ;;
  restore) do_restore ;;
  list) do_list ;;
  -h | --help | help) usage ;;
  *) usage >&2; exit 2 ;;
esac

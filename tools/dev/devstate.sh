#!/usr/bin/env bash
# devstate.sh: a developer tool, not a product feature. Keeps the owner's own state of a test tablet
# (Bluetooth pairings, Wi-Fi networks, the reMarkable cloud pairing, his files, optionally his session
# settings) in a private folder on this computer, so a dev reinstall does not mean pairing and adding
# everything again. A release test stays clean: nothing is ever restored unless you ask.
#
#   tools/dev/devstate.sh save    [--host H] [--only PARTS] [--name NAME] [--from-root DIR] [--full]
#   tools/dev/devstate.sh restore [SET] [--host H] [--only PARTS] [--force-adapter] [--force] [--dry-run] [--yes]
#   tools/dev/devstate.sh list
#   tools/dev/devstate.sh verify [SET]
#   tools/dev/devstate.sh pin borrow|return|--check [--host H] [--force]
#
#   save           without --only: EVERYTHING (tools/dev/devstate_all.py, its ROOTS and EXCLUDE lists):
#                  the session user's whole home (every app's data: 1Password, Signal, Brave, KOReader,
#                  shell history, ~/.ssh, the Drive's files), Wi-Fi, Bluetooth, Tailscale, every
#                  omarkable setting with the PIN hash and lockout, the user's shadow line, the PIN's
#                  sudo rule, hostname, time zone, locale, printers, root's authorized_keys; caches
#                  excluded. Content addressed: only files changed since the previous everything set
#                  travel, the rest is linked from it; every file's sha256 is taken on the tablet and
#                  checked against the copy, and the manifest (files.jsonl: path, type, mode, owner,
#                  size, mtime, sha256) is verified before the set is kept. --full: no previous set
#   restore        an everything set: all of it back with its modes and owners (the services that read
#                  it stopped and started around it), then verified against the manifest; refused on
#                  another device (exit 4) unless --force. An old set: the parts as before
#   verify SET     rehash every object of an everything set against its manifest
#   pin borrow     save the owner's PIN state byte for byte (pin.hash, lock.failures, pin.reset,
#                  pin.hash.undo, the PIN's sudoers rule, his shadow line) into the store, then set the
#                  agents' test PIN the product's way (omarkable pin reset, then the helper's pin
#                  command); refused while a borrowed state is saved (exit 5)
#   pin return     his saved state back byte for byte (sha256 of each file checked), his lockout
#                  counter as it was (none the agents caused; his own saved one comes back with its
#                  wait), `omarkable pin status` must say a PIN is set; refused when nothing is
#                  borrowed (exit 5). A borrow and a return hold a lock (exit 5 while another runs)
#   pin --check    borrowed or returned, and whether the tablet holds his state; changes nothing
#   PARTS          comma separated: bluetooth, wifi, rmsync, files, settings, keys; dev is the narrow
#                  set (bluetooth,wifi,rmsync,files,keys) the tool saved before everything mode.
#                  save without --only saves everything (above); save --only PARTS saves just those
#                  parts. Restoring such a set puts back bluetooth,wifi,rmsync,keys by default (files
#                  and settings only with --only)
#   keys           the owner's own SSH public keys, from this computer: save records each one's name
#                  and fingerprint (never a key body), restore adds each through the installer
#                  (install-omarchy.sh --add-key FILE), so it logs in as root on the tablet; the first
#                  is the key the lock screen's Forgot PIN? help names. The list: $OMK_DEVSTATE_KEYS
#                  (comma separated .pub files, ~/ allowed), default ~/.ssh/id_ed25519.pub and
#                  ~/.ssh/id_rsa.pub, those present; never all of ~/.ssh. A set saved before this
#                  part gets this computer's list. $OMK_DEVSTATE_KEY: the installer's --key (default:
#                  the one key the ssh config gives the host, else the installer's own default)
#   --host H       ssh destination of the tablet in full mode (default $OMK_DEVSTATE_HOST, else
#                  $OMK_SYNC_HOST, else root@10.11.99.1); an alias such as omk-full
#   --name NAME    the set's name (default the UTC time, 2026-12-28T191500); never overwritten
#   --from-root D  save from a folder laid out like the tablet's / (an unpacked backup) instead of ssh
#   SET            a set's name (default the newest)
#   --dry-run      restore: show what would change and stop. Without --yes restore always shows this
#                  first and asks before it writes anything (no answer is no)
#   --force-adapter  restore pairings saved for another Bluetooth adapter onto this tablet's adapter
#                  (pairings belong to an adapter's address; without it a different adapter is refused),
#                  for an everything set and a parts set alike
#
# The sets live in $OMK_DEVSTATE_DIR (default ~/.config/omarkable/devstate/<set>/): folders 0700, files
# 0600, refused inside a git repository. They hold secrets (link keys, Wi-Fi passphrases, the cloud
# token): this tool never prints them, list shows names and counts only. The tablet half is
# tools/dev/devstate-tablet.sh, sent over ssh at each run; restore works in full mode only.
# Exit: 0 done, 1 failed, 2 usage, 3 no full-mode tablet reachable, 4 refused: another Bluetooth adapter
# or another device, 5 refused: a PIN borrow over a saved one, or a return with none saved.
set -u

HERE=$(cd "$(dirname "$0")" && pwd -P)
TABLET=$HERE/devstate-tablet.sh
REPO=$(cd "$HERE/../.." && pwd -P)
INSTALLER=${OMK_DEVSTATE_INSTALLER:-$REPO/install-omarchy.sh}
ALLPY=$HERE/devstate_all.py
PY=${OMK_DEVSTATE_PYTHON:-python3}
STORE=${OMK_DEVSTATE_DIR:-$HOME/.config/omarkable/devstate}
ALL_PARTS="bluetooth wifi rmsync files settings keys"
SSH_OPTS="-o BatchMode=yes -o ConnectTimeout=8 -o ServerAliveInterval=10"

usage() { awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; }
log() { printf 'devstate: %s\n' "$*"; }
die() { rc=$1; shift; printf 'devstate: %s\n' "$*" >&2; exit "$rc"; }

VERB=${1:-}
[ $# -gt 0 ] && shift
HOST="" ONLY="" NAME="" FROM="" SET="" FORCE=0 DRY=0 YES=0 FULL=0 FORCEDEV=0 PINVERB=""
if [ "$VERB" = pin ]; then PINVERB=${1:-}; [ $# -gt 0 ] && shift; fi
while [ $# -gt 0 ]; do
  case $1 in
    --full) FULL=1 ;;
    --force) FORCEDEV=1 ;;
    --check)
      [ "$VERB" = pin ] || die 2 "--check is for pin"
      case $PINVERB in "" | --check | check) PINVERB=--check ;; *) die 2 "pin $PINVERB takes no --check (pin --check is a verb of its own)" ;; esac ;;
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
  # dev: the narrow set the tool saved before everything mode
  want=$(for p in $want; do if [ "$p" = dev ]; then printf ' bluetooth wifi rmsync files keys'; else printf ' %s' "$p"; fi; done)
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
    keys) awk -F'\t' '$1 == "key" { print "keys key " $5 " " $4 " " $3 " " $2 }' "$s/keys.list" ;;
  esac
}

# --- keys: the owner's own SSH public keys (never all of ~/.ssh), added the installer's way ---
keys_lib() { # omk_pubkey_ok and omk_key_fingerprint: the installer's own checks
  command -v omk_pubkey_ok >/dev/null 2>&1 && return 0
  # shellcheck source=host/keys.sh disable=SC1091
  . "$REPO/host/keys.sh" || die 1 "cannot read $REPO/host/keys.sh"
}
# shellcheck disable=SC2088
key_file() { case $1 in "~/"*) printf '%s/%s' "$HOME" "${1#\~/}" ;; *) printf '%s' "$1" ;; esac; }
# shellcheck disable=SC2088
key_name() { case $1 in "$HOME"/*) printf '~/%s' "${1#"$HOME"/}" ;; *) printf '%s' "$1" ;; esac; }
# The list into $KEYS, one "FINGERPRINT<tab>BITS<tab>TYPE<tab>NAME" line per key present on this
# computer. Refuses (exit 2) a pattern, a file that is not .pub, a private key, an unknown key type.
keys_check() {
  local list=${OMK_DEVSTATE_KEYS:-} e f line fp bits type ifs=$IFS
  # shellcheck disable=SC2088
  [ -n "$list" ] || list="~/.ssh/id_ed25519.pub,~/.ssh/id_rsa.pub"
  keys_lib
  KEYS=""
  set -f; IFS=,; set -- $list; IFS=$ifs; set +f
  for e in "$@"; do
    [ -n "$e" ] || continue
    case $e in *[*?[]*) die 2 "keys: $e: one file per entry, never a pattern" ;; esac
    case $e in *.pub) ;; *) die 2 "keys: $e is not a .pub file (a private key never leaves this computer)" ;; esac
    f=$(key_file "$e")
    if [ ! -f "$f" ]; then [ -z "${OMK_DEVSTATE_KEYS:-}" ] || log "keys: $e: no such file"; continue; fi
    if grep -q 'PRIVATE KEY' "$f"; then die 2 "keys: $e holds a private key; it never leaves this computer"; fi
    line=""; IFS= read -r line <"$f" || [ -n "$line" ] || die 2 "keys: $e is empty"
    omk_pubkey_ok "$line" || die 2 "keys: $e is not an ed25519, ecdsa, FIDO, mldsa44-ed25519 or RSA public key"
    fp=$(omk_key_fingerprint "$f"); [ -n "$fp" ] || die 2 "keys: ssh-keygen cannot read $e"
    bits=$(ssh-keygen -lf "$f" 2>/dev/null </dev/null | awk 'NR == 1 { print $1 }')
    type=$(ssh-keygen -lf "$f" 2>/dev/null </dev/null | awk 'NR == 1 { t = $NF; gsub(/[()]/, "", t); print t }')
    KEYS="$KEYS$fp	$bits	$type	$(key_name "$f")
"
  done
}
# plan|apply: each key of $KEYS, checked against its file here (a key that changed since the save is
# not added), then added by install-omarchy.sh --add-key FILE; the first answers yes to the Forgot PIN?
# naming (--yes), the others no. Returns 1 when any key was not added.
keys_run() {
  local act=$1 fp bits type name f now first=1 bad=0 what addr="${HOST#*@}" h key out rc
  keys_lib
  if [ "$act" = apply ]; then
    h=$(ssh -G "$addr" 2>/dev/null </dev/null | awk '$1 == "hostname" { print $2; exit }')
    key=${OMK_DEVSTATE_KEY:-}
    if [ -z "$key" ]; then
      key=$(ssh -G "$addr" 2>/dev/null </dev/null | awk '$1 == "identityfile" && $2 !~ /\/id_[a-z0-9_]+$/ { print $2 }')
      [ "$(printf '%s\n' "$key" | grep -c .)" = 1 ] || key=""
      key=$(key_file "$key")
    fi
    [ -z "$h" ] || addr=$h
  fi
  while IFS="$(printf '\t')" read -r fp bits type name; do
    [ -n "$fp" ] || continue
    what="$name ($type $bits $fp)"
    f=$(key_file "$name")
    now=""; [ -f "$f" ] && now=$(omk_key_fingerprint "$f")
    if [ -z "$now" ]; then log "keys: $name is not on this computer; not added"; bad=$((bad + 1)); first=0; continue; fi
    if [ "$now" != "$fp" ]; then log "keys: $name changed since the save ($fp, now $now); not added"; bad=$((bad + 1)); first=0; continue; fi
    if [ "$act" = plan ]; then
      if [ "$first" = 1 ]; then log "keys: would add $what, named in the lock screen's Forgot PIN? help"; else log "keys: would add $what"; fi
    else
      if [ "$first" = 1 ]; then out=$("$INSTALLER" --add-key "$f" --host "$addr" ${key:+--key "$key"} --yes </dev/null 2>&1); rc=$?
      else out=$(printf 'n\n' | "$INSTALLER" --add-key "$f" --host "$addr" ${key:+--key "$key"} 2>&1); rc=$?; fi
      printf '%s\n' "$out" | grep -E '^ *(ok|warning|error):' | sed 's/^ */  /' || :
      if [ "$rc" = 0 ]; then log "keys: added $what"; else log "keys: adding $name failed (install-omarchy.sh exit $rc)"; bad=$((bad + 1)); fi
    fi
    first=0
  done <<EOF
$KEYS
EOF
  [ "$bad" = 0 ]
}

# all ARGS: the everything and PIN halves (devstate_all.py) with this run's host, store and --from-root
all() { DS_HOST=$HOST DS_FROM=$FROM DS_SSH_OPTS=$SSH_OPTS OMK_DEVSTATE_DIR=$STORE "$PY" "$ALLPY" host "$@"; }
is_all_set() { [ -f "$1/files.jsonl" ] && grep -qx 'parts everything' "$1/manifest" 2>/dev/null; }

do_save_all() {
  [ -n "$NAME" ] || NAME=$(date -u +%Y-%m-%dT%H%M%S)
  case $NAME in *[!A-Za-z0-9._-]* | .* | '') die 2 "bad --name $NAME (letters, digits, . _ -)" ;; esac
  store_check
  if [ -n "$FROM" ]; then
    [ -d "$FROM" ] || die 2 "--from-root: no folder $FROM"
    FROM=$(cd "$FROM" && pwd -P)
  fi
  store_make
  if [ "$FULL" = 1 ]; then all save "$NAME" --full; else all save "$NAME"; fi
}

do_save() {
  local parts p rc dest tmp n=0
  [ -n "$ONLY" ] || { do_save_all; return; }
  parts=$(parts_of "$ONLY" "bluetooth,wifi,rmsync,files,keys") || exit 2
  [ -n "$NAME" ] || NAME=$(date -u +%Y-%m-%dT%H%M%S)
  case $NAME in *[!A-Za-z0-9._-]* | .* | '') die 2 "bad --name $NAME (letters, digits, . _ -)" ;; esac
  KEYS=""; case " $parts " in *" keys "*) keys_check ;; esac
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
    if [ "$p" = keys ]; then
      if [ -z "$KEYS" ]; then log "keys: none of the listed keys is on this computer"; continue; fi
      printf '%s' "$KEYS" | awk 'NF { print "key\t" $0 }' >"$tmp/keys.list" || { rm -rf "$tmp"; die 1 "keys: saving failed"; }
      index_part "$tmp" keys >>"$tmp/index"
      n=$((n + 1)); log "keys: saved ($(grep -c '^key' "$tmp/keys.list") fingerprint(s), never a key body)"; continue
    fi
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
    echo "parts$(for p in $parts; do { [ -f "$tmp/$p.tgz" ] || [ -f "$tmp/$p.list" ]; } && printf ' %s' "$p"; done)"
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
  if [ -f "$s/keys.list" ]; then
    printf '  keys: %s key(s): %s\n' "$(grep -c '^key' "$s/keys.list")" \
      "$(awk -F'\t' '$1 == "key" { n++; printf "%s%s (%s%s)", (n > 1 ? ", " : ""), $5, $4, (n == 1 ? ", named in Forgot PIN?" : " " $3) }' "$s/keys.list")"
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
    found=1
    if is_all_set "$s"; then all list "${s##*/}"; else summary "$s"; fi
  done
  [ "$found" = 1 ] || log "no saved sets in $STORE"
}

do_restore() {
  local parts p s have to="" sa ta n
  parts=$(parts_of "$ONLY" "bluetooth,wifi,rmsync,keys") || exit 2
  [ -n "$FROM" ] && die 2 "--from-root is for save"
  if [ -z "$SET" ]; then
    for s in "$STORE"/*; do [ -f "$s/manifest" ] && SET=${s##*/}; done
    [ -n "$SET" ] || die 1 "no saved sets in $STORE"
  fi
  case $SET in *[!A-Za-z0-9._-]* | .*) die 2 "bad set name $SET" ;; esac
  s=$STORE/$SET
  [ -f "$s/manifest" ] || die 1 "no set named $SET in $STORE (tools/dev/devstate.sh list)"
  if is_all_set "$s"; then
    [ -z "$ONLY" ] || die 2 "$SET is an everything set: it restores whole (no --only)"
    set -- "$SET"; [ "$FORCEDEV" = 1 ] && set -- "$@" --force; [ "$DRY" = 1 ] && set -- "$@" --dry-run
    [ "$FORCE" = 1 ] && set -- "$@" --force-adapter
    [ "$YES" = 1 ] && set -- "$@" --yes
    all restore "$@"; return
  fi
  have=""
  KEYS=""
  for p in $parts; do
    if [ -f "$s/$p.tgz" ]; then have="$have $p"
    elif [ "$p" = keys ] && [ -f "$s/keys.list" ]; then
      have="$have keys"; KEYS=$(awk -F'\t' '$1 == "key" { print $2 "\t" $3 "\t" $4 "\t" $5 }' "$s/keys.list")
    elif [ "$p" = keys ]; then
      # the owner's rule: his own keys go onto the tablet with every restore
      keys_check
      if [ -n "$KEYS" ]; then have="$have keys"; log "keys: not in this set; this computer's list instead"
      else log "keys: not in this set, and none of the listed keys is on this computer"; fi
    else log "$p: not in this set"; fi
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
    if [ "$p" = keys ]; then keys_run plan || :; continue; fi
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
  for p in keys bluetooth rmsync files settings wifi; do
    case " $have " in *" $p "*) ;; *) continue ;; esac
    if [ "$p" = keys ]; then keys_run apply || { log "keys: FAILED"; n=$((n + 1)); }; continue; fi
    if [ "$p" = bluetooth ]; then remote apply "$p" $to <"$s/$p.tgz"; else remote apply "$p" <"$s/$p.tgz"; fi ||
      { log "$p: FAILED"; n=$((n + 1)); }
  done
  [ "$n" = 0 ] || die 1 "$n part(s) failed"
  log "restored:$have"
}

do_verify() {
  local s
  if [ -z "$SET" ]; then for s in "$STORE"/*; do is_all_set "$s" && SET=${s##*/}; done; fi
  [ -n "$SET" ] || die 1 "no everything set in $STORE"
  case $SET in *[!A-Za-z0-9._-]* | .*) die 2 "bad set name $SET" ;; esac
  all verify "$SET"
}

do_pin() {
  case $PINVERB in borrow | return | --check | check) ;; *) usage >&2; die 2 "pin: borrow, return or --check" ;; esac
  store_check
  if [ "$FORCEDEV" = 1 ]; then all pin "$PINVERB" --force; else all pin "$PINVERB"; fi
}

case $VERB in
  save) do_save ;;
  restore) do_restore ;;
  list) do_list ;;
  verify) do_verify ;;
  pin) do_pin ;;
  -h | --help | help) usage ;;
  *) usage >&2; exit 2 ;;
esac

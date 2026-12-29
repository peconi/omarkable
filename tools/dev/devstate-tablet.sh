#!/usr/bin/env bash
# devstate-tablet.sh: the tablet half of tools/dev/devstate.sh, a developer tool (never shipped to a
# tablet, never part of the product). devstate.sh sends this file over ssh and runs it as root in full
# mode; nothing of it stays on the tablet.
#
#   devstate-tablet.sh info                       mode, the Bluetooth adapters, the session user
#   devstate-tablet.sh save PART                  the part as a tar.gz on stdout (exit 5: nothing there)
#   devstate-tablet.sh plan PART [--to-adapter A] tar.gz on stdin: what apply would change; writes nothing
#   devstate-tablet.sh apply PART [--to-adapter A] tar.gz on stdin: put the part back the product's way
#
# PART: bluetooth (/var/lib/bluetooth: adapters, paired devices with their keys), wifi (iwd's network
# files in /var/lib/iwd), rmsync (the reMarkable cloud pairing in ~omk/.config/omarkable/rmsync, never the
# mirror), files (~omk/Documents, ~omk/Drive, KOReader's settings and reading positions), settings
# (session.conf, the theme and the wallpaper picks; restored only through the product's own commands).
# It never prints a link key, a Wi-Fi passphrase or a token: only names and counts.
# OMK_DEVSTATE_ROOT: a folder standing in for / (the tests' fake tablet, and `devstate.sh save
# --from-root` on the computer). Exit: 0 done, 1 failed, 2 usage, 5 nothing to save for that part.
set -u -o pipefail

R=${OMK_DEVSTATE_ROOT:-}
U=omk
H=home/$U
BT=var/lib/bluetooth
IWD=var/lib/iwd
RMS=$H/.config/omarkable/rmsync
CONF=var/lib/omarkable/state/session.conf
TH=$H/.local/state/omarkable/theme
SETTLE=${OMK_DEVSTATE_SETTLE:-2}

log() { printf 'devstate: %s\n' "$*"; }
die() { printf 'devstate-tablet: %s\n' "$*" >&2; exit 1; }
is_mac() { grep -Eqx '[0-9A-F]{2}(:[0-9A-F]{2}){5}' <<<"$1"; }
uid_of() { id -u "$1" 2>/dev/null || echo 1000; }

# --- info ---
info() {
  if [ -x "$R/usr/lib/omarkable/full/boot-ok" ] && [ -f "$R/usr/local/share/omarkable/setup-chroot.sh" ]; then echo "mode full"
  elif [ -x "$R/home/root/omarkable/bin/omk-chroot" ]; then echo "mode light"
  else echo "mode none"; fi
  local a
  for a in "$R/$BT"/*; do
    [ -d "$a" ] && is_mac "${a##*/}" && echo "adapter ${a##*/}"
  done
  echo "user $U"
}

# --- save ---
save() {
  local part=$1 t rc=0
  t=$(mktemp -d "${TMPDIR:-/tmp}/devstate.XXXXXX") || die "no temporary folder"
  case $part in
    bluetooth) [ -d "$R/$BT" ] && echo "$BT" > "$t/list" ;;
    wifi)
      [ -d "$R/$IWD" ] && (cd "$R/" && find "$IWD" -maxdepth 1 -type f \( -name '*.psk' -o -name '*.open' -o -name '*.8021x' \) | LC_ALL=C sort) > "$t/list" ;;
    rmsync) [ -d "$R/$RMS" ] && echo "$RMS" > "$t/list" ;;
    files)
      for d in "$H/Documents" "$H/.config/koreader"; do [ -d "$R/$d" ] && echo "$d"; done > "$t/list"
      # the Drive without what a Mac writes onto a drive it mounts: its files and empty folders one by one
      if [ -d "$R/$H/Drive" ]; then
        (cd "$R/" && find "$H/Drive" -mindepth 1 "${MAC_META[@]}" -prune -o \( -type f -o -type d -empty \) -print | LC_ALL=C sort) >> "$t/list"
      fi ;;
    settings)
      for d in "$CONF" "$TH/current.json" "$TH/backgrounds.json"; do [ -f "$R/$d" ] && echo "$d"; done > "$t/list" ;;
    *) rm -rf "$t"; die "unknown part $part" ;;
  esac
  if [ ! -s "$t/list" ]; then rm -rf "$t"; exit 5; fi
  # gzip apart from tar: bsdtar pads its own -z output to a whole tar block, which gzip on the tablet
  # then reports as trailing garbage (exit 2) when a set saved on a Mac is restored
  # bsdtar (a Mac, --from-root): no AppleDouble files, no extended attributes
  tarf=""
  if grep -q bsdtar <<<"$(tar --version 2>/dev/null)"; then tarf="--no-mac-metadata --no-xattrs"; fi
  # shellcheck disable=SC2086
  COPYFILE_DISABLE=1 tar $tarf -C "$R/" --exclude "$H/.config/koreader/cache" -cf - -T "$t/list" | gzip -c || rc=1
  rm -rf "$t"
  return $rc
}

# --- plan and apply: the part's tar.gz is unpacked into a private temporary folder first ---
unpack() {
  umask 077
  T=$(mktemp -d "${TMPDIR:-/tmp}/devstate.XXXXXX") || die "no temporary folder"
  trap 'rm -rf "$T"' EXIT
  tar --no-same-owner -xzf - -C "$T" || die "the saved part did not unpack"
}
same() { cmp -s "$1" "$2"; }

# Bluetooth: the saved paired devices (DEVICE folders with their info file) of every saved adapter.
bt_pairs() { local a d; for a in "$T/$BT"/*; do is_mac "${a##*/}" || continue
  for d in "$a"/*; do is_mac "${d##*/}" && [ -f "$d/info" ] && echo "${a##*/} ${d##*/}"; done; done; return 0; }
bt_name() { sed -n 's/^Name=//p' "$1" | head -n 1; }
bluetooth() { # plan|apply TO-ADAPTER
  local act=$1 to=$2 a d ta n=0 new
  bt_pairs > "$T/pairs"
  [ -s "$T/pairs" ] || { log "bluetooth: no paired device in this set"; return 0; }
  while read -r a d; do
    ta=${to:-$a}
    if [ -f "$R/$BT/$ta/$d/info" ]; then new="replace"; else new="add"; fi
    log "bluetooth: $new $(bt_name "$T/$BT/$a/$d/info") ($d) on adapter $ta"
  done < "$T/pairs"
  [ "$act" = apply ] || return 0
  systemctl stop bluetooth || die "bluetooth: could not stop bluetoothd"
  while read -r a d; do
    ta=${to:-$a}
    mkdir -p "$R/$BT/$ta" || die "bluetooth: cannot write $BT/$ta"
    rm -rf "$R/$BT/${ta:?}/${d:?}" && cp -pR "$T/$BT/$a/$d" "$R/$BT/$ta/$d" || die "bluetooth: copy failed"
    if [ -f "$T/$BT/$a/cache/$d" ]; then mkdir -p "$R/$BT/$ta/cache" && cp -p "$T/$BT/$a/cache/$d" "$R/$BT/$ta/cache/$d"; fi
    n=$((n + 1))
  done < "$T/pairs"
  chown -R root:root "$R/$BT"
  find "$R/$BT" -type d -exec chmod 700 {} +
  find "$R/$BT" -type f -exec chmod 600 {} +
  systemctl start bluetooth || die "bluetooth: bluetoothd did not start again"
  sleep "$SETTLE"
  log "bluetooth: $n pairing(s) restored, bluetoothd restarted, $(bluetoothctl devices Paired 2>/dev/null | grep -c '^Device ') paired device(s) known to it"
}

wifi() { # plan|apply
  local act=$1 f b n=0 w=0
  for f in "$T/$IWD"/*; do
    [ -f "$f" ] || continue
    b=${f##*/}; n=$((n + 1))
    if [ -f "$R/$IWD/$b" ] && same "$f" "$R/$IWD/$b"; then log "wifi: $b already there"; continue; fi
    if [ -f "$R/$IWD/$b" ]; then log "wifi: replace $b"; else log "wifi: add $b"; fi
    [ "$act" = apply ] || continue
    mkdir -p "$R/$IWD" && chmod 700 "$R/$IWD" || die "wifi: cannot write $IWD"
    cp "$f" "$R/$IWD/.devstate-new" && chmod 600 "$R/$IWD/.devstate-new" && chown root:root "$R/$IWD/.devstate-new" &&
      mv -f "$R/$IWD/.devstate-new" "$R/$IWD/$b" || die "wifi: could not write $b"
    w=$((w + 1))
  done
  [ "$n" -gt 0 ] || log "wifi: no network in this set"
  [ "$act" = apply ] || return 0
  # iwd watches /var/lib/iwd and loads a new or changed network file by itself; no restart, so a
  # connection over Wi-Fi stays up.
  log "wifi: $w network file(s) written (mode 0600); iwd loads them from /var/lib/iwd by itself"
}

as_user() { # CMD...: as the session user, outside the session
  setpriv --reuid="$U" --regid="$U" --init-groups -- env -i HOME="/home/$U" USER="$U" PATH=/usr/local/bin:/usr/bin \
    XDG_RUNTIME_DIR="/run/user/$(uid_of "$U")" "$@"
}
# no link key, passphrase or token ever reaches the output, even from a command's own status text
redact() { sed -E 's/[A-Za-z0-9._~+\/=-]{32,}/[redacted]/g'; }

rmsync() { # plan|apply
  local act=$1 n
  [ -d "$T/$RMS" ] || { log "rmsync: no pairing in this set"; return 0; }
  n=$(find "$T/$RMS" -type f | wc -l | tr -d ' ')
  if [ -d "$R/$RMS" ]; then log "rmsync: replace the tablet's pairing with the saved one ($n file(s))"
  else log "rmsync: add the saved pairing ($n file(s))"; fi
  [ "$act" = apply ] || return 0
  mkdir -p "$R/$H/.config/omarkable" && chown "$U:$U" "$R/$H/.config" "$R/$H/.config/omarkable" || die "rmsync: cannot write $RMS"
  rm -rf "$R/$RMS.devstate-new" && cp -pR "$T/$RMS" "$R/$RMS.devstate-new" || die "rmsync: copy failed"
  chown -R "$U:$U" "$R/$RMS.devstate-new"
  chmod 700 "$R/$RMS.devstate-new" && find "$R/$RMS.devstate-new" -type f -exec chmod 600 {} +
  rm -rf "$R/${RMS:?}" && mv "$R/$RMS.devstate-new" "$R/$RMS" || die "rmsync: could not put the pairing in place"
  log "rmsync: pairing restored; omarkable-rmsync status:"
  as_user omarkable-rmsync status 2>&1 | redact | head -n 8 | sed 's/^/  /'
  return 0
}

# What a Mac writes onto a drive it mounts (Spotlight's index, FSEvents, its trash, Finder's folder
# settings, AppleDouble files): never saved from the Drive, never restored into it, and a Drive that
# holds only that counts as empty.
MAC_META=( \( -name .Spotlight-V100 -o -name .fseventsd -o -name .Trashes -o -name .TemporaryItems -o -name .DS_Store -o -name '._*' \) )
# The Drive is exFAT, which keeps no owners and no modes: onto it only the content and the times
# (GNU cp --preserve=timestamps; a cp without it keeps all it can with -p and fails on the owners).
drive_copy() { # SRC DST
  case $(cp --help 2>&1) in
    *--preserve*) cp -R --preserve=timestamps "$1/." "$2/" ;;
    *) cp -pR "$1/." "$2/" ;;
  esac
}
# SRC DST: every file under SRC is under DST, byte for byte
all_same() { local f; while IFS= read -r f; do same "$f" "$2/${f#"$1/"}" || return 1; done < <(find "$1" -type f); return 0; }
# A fresh install has no drive yet (omarkable-usbmode status: "drive: none"): the Drive's files would go
# into a plain folder that the drive, once made, mounts over and hides. Without the tool (an older
# build) the folder is used as before.
no_drive() { command -v omarkable-usbmode >/dev/null 2>&1 && omarkable-usbmode status 2>/dev/null | grep -q '^drive: none'; }
DRIVE_HINT="make it first (omarkable-usbmode drive, or Settings > USB > Drive, once), then restore --only files again"
# Each folder reports its own result and a failed one skips none of the others; the part fails at the end.
files() { # plan|apply
  local act=$1 d new chg same_ f rel bad=""
  for d in Documents Drive .config/koreader; do
    [ -d "$T/$H/$d" ] || continue
    if [ "$d" = Drive ]; then
      find "$T/$H/$d" -mindepth 1 "${MAC_META[@]}" -prune -exec rm -rf {} + 2>/dev/null
      if [ -z "$(find "$T/$H/$d" -type f | head -n 1)" ]; then
        log "files: $d: only macOS metadata in this set; nothing to restore there"; continue
      fi
    fi
    new=0 chg=0 same_=0
    while IFS= read -r f; do
      rel=${f#"$T/$H/$d/"}
      if [ ! -e "$R/$H/$d/$rel" ]; then new=$((new + 1)); elif same "$f" "$R/$H/$d/$rel"; then same_=$((same_ + 1)); else chg=$((chg + 1)); fi
    done < <(find "$T/$H/$d" -type f)
    log "files: $d: $new new, $chg changed, $same_ already there"
    if [ "$d" = Drive ] && no_drive; then
      if [ "$act" = apply ]; then
        log "files: $d: FAILED: this tablet has no drive yet; $DRIVE_HINT"; bad="$bad $d"
      else
        log "files: $d: no drive on this tablet yet; $DRIVE_HINT"
      fi
      continue
    fi
    [ "$act" = apply ] || continue
    if ! mkdir -p "$R/$H/$d" 2>"$T/err"; then
      log "files: $d: FAILED: cannot make the folder: $(head -n 1 "$T/err")"; bad="$bad $d"; continue
    fi
    if [ "$d" = Drive ]; then
      # a copy that only failed to keep owners or modes is done once every saved file is there
      if ! drive_copy "$T/$H/$d" "$R/$H/$d" 2>"$T/err" && ! all_same "$T/$H/$d" "$R/$H/$d"; then
        log "files: $d: FAILED: $(head -n 1 "$T/err")"; bad="$bad $d"; continue
      fi
      chown -R "$U:$U" "$R/$H/$d" 2>/dev/null || true
      log "files: $d: copied (content and times; the Drive keeps no owners)"
      continue
    fi
    if ! cp -pR "$T/$H/$d/." "$R/$H/$d/" 2>"$T/err"; then
      log "files: $d: FAILED: $(head -n 1 "$T/err")"; bad="$bad $d"; continue
    fi
    if ! chown -R "$U:$U" "$R/$H/$d"; then log "files: $d: FAILED: chown to $U"; bad="$bad $d"; continue; fi
    log "files: $d: copied"
  done
  [ "$act" = apply ] || return 0
  chown "$U:$U" "$R/$H/.config" 2>/dev/null || true
  if [ -n "$bad" ]; then log "files: FAILED:$bad (every other folder copied)"; return 1; fi
  log "files: copied, owned by $U"
}

# Settings: only through the product's own commands, in the running session as its user.
conf_get() { [ -f "$1" ] && sed -n "s/^$2=//p" "$1" | tail -n 1 | tr -d "\"'" || true; }
json_get() { [ -f "$1" ] && grep -o "\"$2\": *\"[^\"]*\"" "$1" | head -n 1 | sed 's/.*: *"\(.*\)"/\1/' || true; }
word() { grep -Eqx '[A-Za-z0-9._-]{1,64}' <<<"$1"; }
sway_sock() { local u s; u=$(uid_of "$U")
  for s in "$R/run/user/$u/sway-ipc.$u".*.sock; do
    if [ -S "$s" ] || { [ -n "$R" ] && [ -e "$s" ]; }; then echo "${s#"$R"}"; return 0; fi
  done; return 0; }
as_session() { # CMD...: in the live session as its user
  setpriv --reuid="$U" --regid="$U" --init-groups -- env -i HOME="/home/$U" USER="$U" PATH=/usr/local/bin:/usr/bin \
    XDG_RUNTIME_DIR="/run/user/$(uid_of "$U")" SWAYSOCK="$SOCK" "$@"
}
# The order matters, so that no command undoes another (rootfs/bin/omarkable-display): a power profile
# sets its own refresh level (PROFILES), so the profile goes first and the saved level after it; a color
# tick that turns all color off or on switches the theme's variant (apply_color runs omarkable-theme
# variant), so the theme with its saved variant goes after the ticks, and its background after the theme.
# bar, rotation and size change nothing else.
settings_cmds() { # the product commands for the saved settings, one per line, in that order
  local c=$T/$CONF j=$T/$TH/current.json v id var bg
  id=$(json_get "$j" id); var=$(json_get "$j" variant); bg=$(json_get "$j" background)
  v=$(conf_get "$c" OMK_POWER_PROFILE); case $v in saver | balanced | performance) echo "omarkable-display profile $v" ;; esac
  v=$(conf_get "$c" OMK_REFRESH_LEVEL); case $v in calm | balanced | crisp) echo "omarkable-display level $v" ;; esac
  v=$(conf_get "$c" OMK_COLOR_BAR); case $v in on | off) echo "omarkable-display color bar $v" ;; esac
  v=$(conf_get "$c" OMK_COLOR_WALLPAPER); case $v in on | off) echo "omarkable-display color wallpaper $v" ;; esac
  v=$(conf_get "$c" OMK_COLOR_APPS); case $v in auto | all | off) echo "omarkable-display color-apps $v" ;; esac
  v=$(conf_get "$c" OMK_BAR_BACKGROUND); case $v in solid | transparent) echo "omarkable-display bar $v" ;; esac
  v=$(conf_get "$c" OMK_ROTATION); case $v in auto | locked) echo "omarkable-display rotation $v" ;; esac
  v=$(conf_get "$c" OMK_SCALE)
  case $v in 1.5) echo "omarkable-display size compact" ;; 1.75) echo "omarkable-display size medium" ;; 2 | 2.0) echo "omarkable-display size large" ;; esac
  if word "$id"; then
    if word "$var"; then echo "omarkable-theme set $id --variant $var"; else echo "omarkable-theme set $id"; fi
  fi
  word "$bg" && echo "omarkable-theme background set $bg"
  return 0
}
settings() { # plan|apply
  local act=$1 cmd k sv tv bad=0
  settings_cmds > "$T/cmds"
  while IFS= read -r cmd; do log "settings: $cmd"; done < "$T/cmds"
  # the keyboard style has no setter without the PIN: say what differs, never write session.conf
  for k in OMK_CMD_STYLE OMK_MOD_KEY OMK_XKB_LAYOUT OMK_HANDEDNESS; do
    sv=$(conf_get "$T/$CONF" "$k"); tv=$(conf_get "$R/$CONF" "$k")
    if [ -n "$sv" ] && [ "$sv" != "$tv" ]; then
      log "settings: $k is $sv in the set, ${tv:-unset} on the tablet: change it with omarkable-firstrun --reconfigure (it asks the PIN)"
    fi
  done
  if [ -f "$T/$TH/backgrounds.json" ]; then log "settings: the wallpaper picks per theme (backgrounds.json)"; fi
  [ "$act" = apply ] || return 0
  SOCK=$(sway_sock)
  [ -n "$SOCK" ] || die "settings: no running session (sway) to apply them in; nothing applied"
  if [ -f "$T/$TH/backgrounds.json" ]; then
    mkdir -p "$R/$TH" && cp "$T/$TH/backgrounds.json" "$R/$TH/backgrounds.json" && chown "$U:$U" "$R/$TH/backgrounds.json" ||
      die "settings: could not write backgrounds.json"
  fi
  while IFS= read -r cmd; do
    # shellcheck disable=SC2086
    if as_session $cmd > /dev/null 2>&1; then log "settings: done: $cmd"; else log "settings: FAILED: $cmd"; bad=1; fi
    sleep "$SETTLE"
  done < "$T/cmds"
  return $bad
}

[ $# -ge 1 ] || die "usage: devstate-tablet.sh info|save PART|plan PART|apply PART"
verb=$1; shift
case $verb in
  info) info ;;
  save) [ $# = 1 ] || die "usage: save PART"; save "$1" ;;
  plan | apply)
    [ $# -ge 1 ] || die "usage: $verb PART [--to-adapter MAC]"
    part=$1; shift; to=""
    if [ "${1:-}" = --to-adapter ]; then is_mac "${2:-}" || die "bad adapter"; to=$2; fi
    case $part in bluetooth | wifi | rmsync | files | settings) ;; *) die "unknown part $part" ;; esac
    unpack
    case $part in
      bluetooth) bluetooth "$verb" "$to" ;;
      *) "$part" "$verb" ;;
    esac ;;
  *) die "unknown verb $verb" ;;
esac

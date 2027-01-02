#!/bin/sh
# omk-storage.sh: full mode's user data on the reMarkable's data partition (docs/storage.md).
#
# Sourced by full/install-full.sh on the reMarkable side, where the data partition is the stock
# /home, and by omarkable-storage in full mode, where it is mounted at /run/omarkable/data after
# the reMarkable's own key unlocked it. POSIX sh with BusyBox tools (it runs on the stock OS).
#
# What omarkable keeps on the data partition, and nothing else (xochitl's notebooks under
# root/.local/share/remarkable and light mode's root under root/omarkable are never written):
#   omarkable/                     0755 root, with the marker file .omarkable-data
#   omarkable/full-home/omk/       0700 omk: full mode's /home/omk (a bind mount at boot)
#   omarkable/full-cache/pacman/   0755 root: full mode's /var/cache/pacman/pkg (a bind mount)
#   omarkable/full-state/PATH/     system state kept across reinstalls, at its own path below it:
#                                  var/lib/tailscale (0700 root), Tailscale's node key and login
# The slot keeps /home/omk as the mount point. /etc/omarkable/storage.env in the slot says where
# the home lives: OMK_STORAGE=data (the data partition) or slot (absent means slot).

OMK_DATA_DIRNAME=omarkable
OMK_DATA_MARK=.omarkable-data
OMK_DATA_INCOMPLETE=.omarkable-copy-incomplete   # in full-home/, while a copy is not verified yet
OMK_STORAGE_ENV_REL=etc/omarkable/storage.env
OMK_STORAGE_USER=omk
# shellcheck disable=SC2034  # read by omarkable-storage (the bar)
OMK_STORAGE_LOW_KB=307200   # 300 MiB free on the slot: the bar warns below this

omk_data_top() { echo "$1/$OMK_DATA_DIRNAME"; }
omk_data_home() { echo "$1/$OMK_DATA_DIRNAME/full-home/$OMK_STORAGE_USER"; }
omk_data_pacman() { echo "$1/$OMK_DATA_DIRNAME/full-cache/pacman"; }
# System state that outlives the slot: bound over its place at every start (omarkable-storage), so a
# reinstall or a new slot keeps it (Tailscale's node and login; before, each reinstall logged the
# owner out of his tailnet and added a new node). Removed with the rest only by REMOVE DATA.
omk_data_state_dir() { echo "$1/$OMK_DATA_DIRNAME/full-state"; }   # data_root
# shellcheck disable=SC2034  # read by omarkable-storage
OMK_DATA_STATE_PATHS="/var/lib/tailscale"

# The omarkable directory on the data partition: absent, ours (a real directory with our marker)
# or foreign (anything else: a symlink, a file, a directory without the marker). Foreign is never
# written or removed.
omk_data_top_state() {   # data_root
  _t=$(omk_data_top "$1")
  if [ -L "$_t" ]; then echo foreign
  elif [ ! -e "$_t" ]; then echo absent
  elif [ -d "$_t" ] && [ -f "$_t/$OMK_DATA_MARK" ] && [ ! -L "$_t/$OMK_DATA_MARK" ]; then echo ours
  else echo foreign; fi
}

# full-home/omk: absent, empty, incomplete (a copy that was not verified), populated, foreign.
omk_data_home_state() {   # data_root
  _t=$(omk_data_top "$1"); _h=$(omk_data_home "$1")
  for _p in "$_t/full-home" "$_h"; do [ -L "$_p" ] && { echo foreign; return 0; }; done
  if [ ! -e "$_h" ]; then echo absent
  elif [ ! -d "$_h" ]; then echo foreign
  elif [ -e "$_t/full-home/$OMK_DATA_INCOMPLETE" ]; then echo incomplete
  elif [ -z "$(ls -A "$_h" 2>/dev/null)" ]; then echo empty
  else echo populated; fi
}

# The value of OMK_STORAGE in a slot tree: data or slot.
omk_storage_env_value() {   # slot_root
  _v=$(sed -n 's/^OMK_STORAGE=//p' "$1/$OMK_STORAGE_ENV_REL" 2>/dev/null | tr -d '"' | sed -n '1p')
  [ "$_v" = data ] && echo data || echo slot
}

omk_storage_env_write() {   # slot_root value
  mkdir -p "$1/etc/omarkable" || return 1
  {
    echo "# omarkable full mode: where the session user's home lives (docs/storage.md)."
    echo "# data = on the reMarkable's data partition (omarkable/full-home/omk there, /home/omarkable/full-home/omk"
    echo "# on the reMarkable side), slot = in this system slot. Changed by omarkable-storage and install-full.sh storage."
    echo "OMK_STORAGE=$2"
  } > "$1/$OMK_STORAGE_ENV_REL.new" && chmod 0644 "$1/$OMK_STORAGE_ENV_REL.new" \
    && mv -f "$1/$OMK_STORAGE_ENV_REL.new" "$1/$OMK_STORAGE_ENV_REL" || return 1
  [ "$(omk_storage_env_value "$1")" = "$2" ]
}

# Create the layout (idempotent): the marker, full-home/omk 0700 owned by uid:gid, the pacman cache.
omk_data_make_dirs() {   # data_root uid gid
  _t=$(omk_data_top "$1")
  case $(omk_data_top_state "$1") in
    foreign) echo "$_t exists and is not omarkable's (no $OMK_DATA_MARK); nothing written" >&2; return 1 ;;
  esac
  [ "$(omk_data_home_state "$1")" = foreign ] && { echo "$(omk_data_home "$1") is not a plain directory; nothing written" >&2; return 1; }
  mkdir -p "$_t" && chmod 0755 "$_t" || return 1
  if [ ! -f "$_t/$OMK_DATA_MARK" ]; then
    {
      echo "omarkable full mode's files on the reMarkable's data partition (docs/storage.md)."
      echo "full-home/omk: the home of full mode's session user; full-cache: package downloads;"
      echo "full-apps: the large apps; full-state: system state kept across reinstalls (Tailscale's login)."
      echo "Removed only on request: ./uninstall-omarchy.sh --full asks (the default keeps it)."
    } > "$_t/$OMK_DATA_MARK" || return 1
  fi
  mkdir -p "$_t/full-home" "$_t/full-cache/pacman" && chmod 0755 "$_t/full-home" "$_t/full-cache" "$_t/full-cache/pacman" || return 1
  _h=$(omk_data_home "$1")
  if [ ! -d "$_h" ]; then mkdir "$_h" && chown "$2:$3" "$_h" && chmod 0700 "$_h" || return 1; fi
  return 0
}

# File count (every non-directory) and the bytes of the regular files under a directory, on one
# filesystem. "files=N bytes=M". The sum is printed with %.0f: BusyBox awk's %d stops at 2147483647.
omk_tally() {   # dir
  _n=$(find "$1" -xdev ! -type d 2>/dev/null | wc -l | tr -d ' ')
  # find -exec ... {} + (BusyBox's xargs has no -0, and find on the stock OS is BusyBox's)
  _b=$(find "$1" -xdev -type f -exec stat -c %s {} + 2>/dev/null | awk '{ s += $1 } END { printf "%.0f", s }')
  echo "files=$_n bytes=${_b:-0}"
}

# One line per entry: path, type, mode, owner, group, and for everything but directories size and
# modification time (a directory's size depends on the filesystem's history, not its content).
omk_manifest() {   # dir
  (cd "$1" && find . -xdev -exec stat -c '%n|%F|%a|%u|%g|%s|%Y' {} + 2>/dev/null) \
    | awk -F'|' 'BEGIN { OFS = "|" } $2 == "directory" { $6 = "-"; $7 = "-" } { print }' | LC_ALL=C sort
}

# The token and state files whose bytes must survive exactly: omarkable's own config, state and
# data (the reMarkable sync's device token rmapi.conf, its author id, its sync state), relative to
# the home, sorted.
omk_secret_files() {   # home
  (cd "$1" 2>/dev/null && find .config/omarkable .local/state/omarkable -xdev -type f 2>/dev/null) | LC_ALL=C sort
}
omk_secret_sums() {   # home
  omk_secret_files "$1" | while IFS= read -r _f; do
    printf '%s  %s\n' "$(sha256sum "$1/$_f" 2>/dev/null | cut -d' ' -f1)" "$_f"
  done
}

# ---------------------------------------------------------------- apps on the data partition (data-apps.txt)
# The large apps (Brave, 1Password, Codex, Claude Code, the compiler, KOReader, ...) live in
# omarkable/full-apps/ on the data partition, each at its own path below it
# (omarkable/full-apps/opt/1Password), and are bound over their place in the slot at every start
# like the home (docs/storage.md section 11). The list is data-apps.txt beside this library (in
# the slot: /usr/lib/omarkable/full/data-apps.txt).
omk_data_apps_dir() { echo "$1/$OMK_DATA_DIRNAME/full-apps"; }   # data_root
# "PATH PACKAGE KIND" per entry: KIND is dir (the default) or file (a third column "file": one
# large file, such as the GitHub CLI's binary); PACKAGE "-" for an app installed outside pacman.
# PATH is /usr/include, one or two levels below /opt, /usr/lib, /usr/share or
# /usr/local/lib/omarkable, or (a file only) a program in /usr/bin; no dot names.
omk_data_apps_list() {   # list_file
  sed -e 's/#.*//' "$1" 2>/dev/null | awk -v c='[A-Za-z0-9_+-][A-Za-z0-9._+-]*' '
    BEGIN { re = "^/(opt|usr/lib|usr/share|usr/local/lib/omarkable)/" c "(/" c ")?$"; rb = "^/usr/bin/" c "$" }
    NF >= 2 && ($1 == "/usr/include" || $1 ~ re || ($1 ~ rb && $3 == "file")) { print $1, $2, ($3 == "file" ? "file" : "dir") }'
}
# One sum over an app's files: every entry's type, mode, owner, size and time (a directory), or
# the mode, owner, size, time and content of one file.
omk_app_sum() {   # path
  if [ -d "$1" ] && [ ! -L "$1" ]; then omk_manifest "$1" | sha256sum | cut -d' ' -f1
  else { stat -c '%a|%u|%g|%s|%Y' "$1" 2>/dev/null; sha256sum < "$1" 2>/dev/null; } | sha256sum | cut -d' ' -f1; fi
}
# Copy an app (a directory or one file) to its place on the data partition.
omk_app_copy() {   # src dst
  if [ -d "$1" ] && [ ! -L "$1" ]; then omk_storage_copy "$1" "$2"
  else mkdir -p "${2%/*}" && cp -p "$1" "$2.omk-new" && mv -f "$2.omk-new" "$2"; fi
}

OMK_RMSYNC_TOKEN_REL=.config/omarkable/rmsync/rmapi.conf
# The long-lived credential in rmapi.conf is the device token; the user token next to it is renewed
# by rmapi as it expires, so only the device token line is compared after a copy has been used.
omk_device_token_sum() {   # rmapi.conf -> sha256 of its devicetoken line (never printed)
  grep '^devicetoken:' "$1" 2>/dev/null | sha256sum | cut -d' ' -f1
}

# Compare a copy with its source: every entry's type, mode, owner, size and time (the manifest),
# the file count and bytes, and the token and state files by sha256. Prints what it compared;
# never prints a file's content.
omk_storage_verify() {   # src dst
  _vs=$(omk_tally "$1"); _vd=$(omk_tally "$2")
  echo "source: $_vs"
  echo "copy:   $_vd"
  [ "$_vs" = "$_vd" ] || { echo "the copy's file count or bytes differ from the source" >&2; return 1; }
  _ms=$(omk_manifest "$1" | sha256sum | cut -d' ' -f1); _md=$(omk_manifest "$2" | sha256sum | cut -d' ' -f1)
  [ "$_ms" = "$_md" ] || { echo "the copy's owners, modes, sizes or times differ from the source" >&2; return 1; }
  echo "owners, modes, sizes and times: identical ($(omk_manifest "$2" | wc -l | tr -d ' ') entries)"
  _ss=$(omk_secret_sums "$1"); _sd=$(omk_secret_sums "$2")
  [ "$_ss" = "$_sd" ] || { echo "the token and state files differ (sha256)" >&2; return 1; }
  echo "token and state files: $(printf '%s\n' "$_ss" | grep -c .) identical by sha256"
  if [ -f "$1/$OMK_RMSYNC_TOKEN_REL" ]; then
    _ts=$(stat -c '%a %u %g' "$1/$OMK_RMSYNC_TOKEN_REL"); _td=$(stat -c '%a %u %g' "$2/$OMK_RMSYNC_TOKEN_REL" 2>/dev/null)
    [ "$_ts" = "$_td" ] || { echo "the reMarkable sync token's mode or owner differs" >&2; return 1; }
    echo "reMarkable sync token: mode $(echo "$_td" | cut -d' ' -f1), owner $(echo "$_td" | cut -d' ' -f2)"
  fi
  return 0
}

# Copy a home (or a cache) into its place on the data partition. The source must be quiet (the
# session stopped); a vanished file is a failure here, not a warning.
omk_storage_copy() {   # src dst
  rsync -aHAX --numeric-ids --one-file-system --delete "$1/" "$2/"
}

# ---------------------------------------------------------------- install-full.sh storage
# The same layout set up from the reMarkable side, where the data partition is the stock /home:
# for a new install (after `install`, before `switch`) and for an installed system whose slot
# already carries omarkable-storage. These use install-full.sh's helpers and variables (block,
# omk_write, with_slot_ro, check_target_idle, lp, $S, $OMK_FULL_DIR, $OMK_TGT_SLOT, $OMK_TGT_DEV,
# $OMK_VERIFY_MNT, $OMK_UPDATER_UNITS, $OMK_STAGE_APPS, $OMK_STAGE_APPS_ENV).
OMK_STORAGE_MNT=/run/omarkable-full/storage   # the omarkable slot, read-write while storage.env is written

st_slot_facts() {   # tree: facts about the omarkable slot for the plan
  # the wants link is absolute (/etc/systemd/system/...): it dangles under this mount, so -L, not -e
  if [ -x "$1/usr/bin/omarkable-storage" ] && [ -f "$1/usr/lib/omarkable/full/omk-storage.sh" ] \
      && [ -L "$1/etc/systemd/system/multi-user.target.wants/omarkable-storage.service" ]; then echo "slot_storage_tool=yes"
  else echo "slot_storage_tool=no"; fi
  echo "slot_user=$(awk -F: -v u="$OMK_STORAGE_USER" '$1 == u { print $3 ":" $4 }' "$1/etc/passwd" 2>/dev/null)"
  echo "slot_storage_env=$(omk_storage_env_value "$1")"
  if [ -f "$1/usr/lib/omarkable/full/data-apps.txt" ]; then echo "slot_data_apps=yes"; else echo "slot_data_apps=no"; fi
  echo "slot_home: $(omk_tally "$1/home/$OMK_STORAGE_USER")"
  echo "slot_home_kb=$(du -sxk "$1/home/$OMK_STORAGE_USER" 2>/dev/null | cut -f1)"
}

storage_inventory_stock() {
  model=$(tr -d '\000' < "$S/proc/device-tree/model" 2>/dev/null || echo "?")
  echo "device_model=$model"
  [ "$model" = "reMarkable Ferrari" ] || block "not a reMarkable Paper Pro (model: $model)"
  if omk_identify_slots; then echo "target_slot=$OMK_TGT_SLOT (/dev/$OMK_TGT_DEV)"; else block "the inactive slot could not be identified with certainty"; return 0; fi
  [ -f "$OMK_FULL_DIR/state/installed-root_$OMK_TGT_SLOT.env" ] || block "omarkable full mode is not installed on root_$OMK_TGT_SLOT (install it first)"
  [ "$(lp swu_status)" = 0 ] || block "a stock update is staged (swu_status=$(lp swu_status)); it would overwrite root_$OMK_TGT_SLOT"
  st_hdev=$(awk '$5 == "/home" { for (i = 7; i < NF; i++) if ($i == "-") d = $(i + 2) } END { print d }' "$S/proc/self/mountinfo" 2>/dev/null)
  echo "data_partition=$st_hdev"
  [ "$st_hdev" = /dev/mapper/home-encrypted-disk ] || block "/home is not the reMarkable's encrypted data partition (home-encrypted-disk)"
  st_facts=$(with_slot_ro "$OMK_TGT_DEV" st_slot_facts) || { block "root_$OMK_TGT_SLOT could not be read"; return 0; }
  printf '%s\n' "$st_facts" | grep -v '^slot_home_kb='
  st_tool=$(printf '%s\n' "$st_facts" | sed -n 's/^slot_storage_tool=//p')
  st_user=$(printf '%s\n' "$st_facts" | sed -n 's/^slot_user=//p')
  st_env=$(printf '%s\n' "$st_facts" | sed -n 's/^slot_storage_env=//p')
  st_kb=$(printf '%s\n' "$st_facts" | sed -n 's/^slot_home_kb=//p')
  st_apps=$(st_apps_pending) || block "the app directories prepare kept out of the image are missing or changed in $OMK_STAGE_APPS; run prepare again"
  if [ -n "$st_apps" ]; then
    echo "data_apps_to_copy=$st_apps"
    [ "$(printf '%s\n' "$st_facts" | sed -n 's/^slot_data_apps=//p')" = yes ] \
      || block "root_$OMK_TGT_SLOT cannot bind the app directories (no data-apps.txt in it): prepare and install again"
  fi
  [ "$st_tool" = yes ] || block "root_$OMK_TGT_SLOT has no omarkable-storage yet (installed before this feature): in full mode, bring it with device/omk-sync.sh and run omarkable-storage setup there, or prepare and install again"
  case $st_user in [0-9]*:[0-9]*) ;; *) block "root_$OMK_TGT_SLOT has no user $OMK_STORAGE_USER" ;; esac
  st_top=$(omk_data_top_state "$S/home"); st_hs=$(omk_data_home_state "$S/home")
  echo "data_dir=$st_top home_on_data=$st_hs"
  [ "$st_top" = foreign ] && block "/home/$OMK_DATA_DIRNAME is not omarkable's (no $OMK_DATA_MARK); nothing is written there"
  [ "$st_hs" = foreign ] && block "/home/$OMK_DATA_DIRNAME/full-home/$OMK_STORAGE_USER is not a plain directory"
  st_need_kb=0
  [ "$st_hs" != populated ] && st_need_kb=${st_kb:-0}
  [ -n "$st_apps" ] && st_need_kb=$(( st_need_kb + $(du -sk "$OMK_STAGE_APPS" 2>/dev/null | cut -f1) ))
  if [ "$st_need_kb" -gt 0 ]; then
    st_free=$(df -Pk "$S/home" 2>/dev/null | awk 'NR == 2 { print $4 }')
    [ "${st_free:-0}" -gt $(( st_need_kb + 1048576 )) ] || block "not enough free space in /home for the home and the app directories (needs their size plus 1 GiB)"
  fi
  return 0
}

# The apps prepare kept out of the image (OMK_STAGE_APPS_ENV: PATH PACKAGE KIND files=N bytes=M
# manifest=SHA) that /home/omarkable/full-apps does not hold as recorded yet, on one line. Fails
# when the stage's own copy no longer matches the record.
st_app_matches() {   # path record_tally record_manifest
  [ -e "$1" ] && [ "$(omk_tally "$1")" = "$2" ] && [ "manifest=$(omk_app_sum "$1")" = "$3" ]
}
st_apps_pending() {
  [ -f "$OMK_STAGE_APPS_ENV" ] || return 0
  _base=$(omk_data_apps_dir "$S/home"); _out=
  while read -r _d _p _k _f _b _m; do
    [ -n "$_d" ] || continue
    st_app_matches "$OMK_STAGE_APPS$_d" "$_f $_b" "$_m" || return 1
    st_app_matches "$_base$_d" "$_f $_b" "$_m" || _out="$_out${_out:+ }$_d"
  done < "$OMK_STAGE_APPS_ENV"
  echo "$_out"
}
st_apps_stock() {   # copy each pending app directory to the data partition and compare it with the record
  _base=$(omk_data_apps_dir "$S/home")
  while read -r _d _p _k _f _b _m; do
    [ -n "$_d" ] || continue
    st_app_matches "$_base$_d" "$_f $_b" "$_m" && continue
    mkdir -p "$_base" && chmod 0755 "$_base" || return 1
    [ "$_k" = file ] || { mkdir -p "$_base$_d" && chmod 0755 "$_base$_d"; } || return 1
    omk_app_copy "$OMK_STAGE_APPS$_d" "$_base$_d" || return 1
    st_app_matches "$_base$_d" "$_f $_b" "$_m" || { echo "the copy of $_d on the data partition does not match prepare's record" >&2; return 1; }
    echo "data apps: $_d ($_p) on the data partition: $_f $_b"
  done < "$OMK_STAGE_APPS_ENV"
  sync
}

storage_steps_stock() {
  if [ "$st_top" = ours ] && [ "$st_hs" = populated ] && [ "$st_env" = data ] && [ -z "$st_apps" ]; then
    echo "NOTHING_TO_DO: root_$OMK_TGT_SLOT keeps its home in /home/$OMK_DATA_DIRNAME/full-home/$OMK_STORAGE_USER already"
    return 0
  fi
  omk_write "create /home/$OMK_DATA_DIRNAME (marker $OMK_DATA_MARK), full-home/$OMK_STORAGE_USER (0700, $st_user) and full-cache/pacman; nothing else in /home is written" \
    omk_data_make_dirs "$S/home" "${st_user%%:*}" "${st_user#*:}" || return 1
  if [ "$st_hs" != populated ]; then
    omk_write "copy root_$OMK_TGT_SLOT's /home/$OMK_STORAGE_USER (mounted read-only) to /home/$OMK_DATA_DIRNAME/full-home/$OMK_STORAGE_USER (rsync -aHAX --numeric-ids), then verify owners, modes, sizes, times, file count, bytes and the sha256 of the token and state files" \
      st_seed_stock || return 1
  elif [ "$OMK_EXECUTE" != 1 ]; then
    echo "keep: /home/$OMK_DATA_DIRNAME/full-home/$OMK_STORAGE_USER already holds a home; root_$OMK_TGT_SLOT's copy is not copied over it"
  fi
  if [ -n "$st_apps" ]; then
    omk_write "copy the app directories prepare kept out of the image ($st_apps) from $OMK_STAGE_APPS to /home/$OMK_DATA_DIRNAME/full-apps (rsync -aHAX --numeric-ids --delete), then compare file count, bytes and manifest with prepare's record" \
      st_apps_stock || return 1
  fi
  if [ "$st_env" != data ]; then
    omk_write "write /etc/omarkable/storage.env (OMK_STORAGE=data) into root_$OMK_TGT_SLOT: mounted read-write at $OMK_STORAGE_MNT while the stock updater is stopped, then read back on a read-only mount" \
      st_env_stock || return 1
  fi
}

st_seed_stock() {
  _sh=$(omk_data_home "$S/home"); _rc=0
  mkdir -p "$OMK_VERIFY_MNT" && mount -t ext4 -o ro,noload "/dev/$OMK_TGT_DEV" "$OMK_VERIFY_MNT" || return 1
  : > "$(omk_data_top "$S/home")/full-home/$OMK_DATA_INCOMPLETE" || _rc=1
  [ "$_rc" = 0 ] && { omk_storage_copy "$OMK_VERIFY_MNT/home/$OMK_STORAGE_USER" "$_sh" || _rc=1; }
  [ "$_rc" = 0 ] && { omk_storage_verify "$OMK_VERIFY_MNT/home/$OMK_STORAGE_USER" "$_sh" || _rc=1; }
  umount "$OMK_VERIFY_MNT" 2>/dev/null || _rc=1
  rmdir "$OMK_VERIFY_MNT" 2>/dev/null || true
  [ "$_rc" = 0 ] && rm -f "$(omk_data_top "$S/home")/full-home/$OMK_DATA_INCOMPLETE" && sync
  return "$_rc"
}

st_env_stock() {
  # shellcheck disable=SC2086
  systemctl mask --runtime --now $OMK_UPDATER_UNITS >/dev/null 2>&1 || return 1
  check_target_idle "$OMK_TGT_DEV" || return 1
  mkdir -p "$OMK_STORAGE_MNT" && mount -t ext4 -o rw,noatime "/dev/$OMK_TGT_DEV" "$OMK_STORAGE_MNT" || return 1
  _rc=0
  omk_storage_env_write "$OMK_STORAGE_MNT" data || _rc=1
  sync; umount "$OMK_STORAGE_MNT" || _rc=1
  [ "$_rc" = 0 ] && [ "$(with_slot_ro "$OMK_TGT_DEV" omk_storage_env_value)" = data ] || _rc=1
  return "$_rc"
}

# storage remove: the uninstaller's question "keep or remove your omarkable files" (default keep).
storage_remove_inventory() {
  model=$(tr -d '\000' < "$S/proc/device-tree/model" 2>/dev/null || echo "?")
  [ "$model" = "reMarkable Ferrari" ] || block "not a reMarkable Paper Pro (model: $model)"
  st_top=$(omk_data_top_state "$S/home")
  echo "data_dir=/home/$OMK_DATA_DIRNAME ($st_top)"
  case $st_top in
    absent) echo "NOTHING_TO_DO: /home/$OMK_DATA_DIRNAME does not exist"; return 0 ;;
    foreign) block "/home/$OMK_DATA_DIRNAME is not omarkable's (no $OMK_DATA_MARK); it is never removed" ;;
    ours) echo "data_dir_content: $(omk_tally "$(omk_data_top "$S/home")")"
      omk_write "remove /home/$OMK_DATA_DIRNAME (full mode's home, large apps, package cache and kept system state, Tailscale's login among it); nothing else in /home" st_remove_data ;;
  esac
  return 0
}

st_remove_data() {
  _t=$(omk_data_top "$S/home")
  case $_t in "$S/home/$OMK_DATA_DIRNAME") ;; *) echo "refusing to remove $_t" >&2; return 1 ;; esac
  [ "$(omk_data_top_state "$S/home")" = ours ] || { echo "$_t is not omarkable's" >&2; return 1; }
  if awk -v r="$_t" 'index($5, r "/") == 1 || $5 == r { f = 1 } END { exit f ? 0 : 1 }' /proc/self/mountinfo; then
    echo "something is mounted inside $_t" >&2; return 1
  fi
  rm -rf "$_t" && [ ! -e "$_t" ]
}

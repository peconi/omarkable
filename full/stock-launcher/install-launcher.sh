#!/bin/sh
# install-launcher.sh: the reMarkable-side launcher of omarkable full mode (docs/stock-launcher.md).
# Called as `install-full.sh launcher <command> [options]`; runs ON THE TABLET, on the stock
# reMarkable OS, as root.
#
# Commands:
#   status            read-only: files, units (the runtime one and the startup unit on the
#                     reMarkable's system partition), keyboard, the launcher's last journal lines
#   install           copy the launcher to /home/root/omarkable/full/launcher, put its unit in
#                     /run/systemd/system (a runtime unit: it lasts until the reMarkable OS
#                     restarts) and start it
#   install --persist the same, plus the startup unit on the running reMarkable slot (root_a), so
#                     the chord works after every reMarkable start: one unit file and its wants link
#                     in /etc/systemd/system, written while root_a is remounted read-write for that
#                     write only, read back, root_a read-only again at once. The owner approved this
#                     one exception to "nothing is written to the stock slot" (AGENTS.md rule 3,
#                     docs/stock-launcher.md section 5). A reMarkable update replaces root_a and drops
#                     it; install --persist puts it back (and records the new root's own unit set).
#   remove            stop it, remove the units (the startup unit on root_a too, root_a read back as
#                     it was before) and the launcher's files
#
# install needs a decision while the reMarkable's automatic updates are on, the same one switch
# needs (the launcher passes it to every switch it runs):
#   --auto-update off|keep
#
# install and remove are dry runs unless all three are given, as every install-full.sh write:
#   --execute  --plan-id ID (from the dry run)  --confirm "LAUNCHER root_b" (install),
#   "STARTUP root_a" (install --persist: it writes root_a) or "REMOVE LAUNCHER" (remove)
# Exit codes: 0 done (or dry run printed), 2 usage, 3 refused by a check, 4 plan id mismatch,
# 5 confirmation missing or wrong, 6 a write or the check after it failed (install takes back
# what it put in place).
#
# Test hook: OMK_FULL_SYSROOT (a fake tree with fake-partition-config) prefixes /run, /sys, /proc
# and /dev, as for install-full.sh, and its fake-stock-root stands for the stock root; with it
# --execute writes only inside that tree.

set -eu

here=$(cd "$(dirname "$0")" && pwd -P)
# shellcheck source=full/lib/omk-slot.sh
. "$here/../lib/omk-slot.sh"

OMK_HOME=${OMK_HOME:-/home/root/omarkable}
case $OMK_HOME in /*/omarkable) ;; *) echo "refusing OMK_HOME=$OMK_HOME (must be an absolute path ending in /omarkable)" >&2; exit 2 ;; esac
case $OMK_HOME in *..* | *//*) echo "refusing OMK_HOME=$OMK_HOME" >&2; exit 2 ;; esac

S=$OMK_FULL_SYSROOT
if [ -n "$S" ]; then
  [ "$(cd "$S" 2>/dev/null && pwd -P)" != / ] && [ -f "$S/fake-partition-config" ] \
    || { echo "refused: OMK_FULL_SYSROOT must point at a fake tree" >&2; exit 2; }
fi
OMK_FULL_DIR=$OMK_HOME/full
LDIR=$OMK_FULL_DIR/launcher
SRC_BIN=$here/omarkable-stock-launcher
SRC_UNIT=$here/omarkable-stock-launcher.service
UNIT_NAME=omarkable-stock-launcher.service
UNIT_DIR=$S/run/systemd/system
UNIT=$UNIT_DIR/$UNIT_NAME
INSTALLER=$OMK_HOME/payload/full/install-full.sh
OMK_XOCHITL_CONF=/home/root/.config/remarkable/xochitl.conf
[ -n "$S" ] && OMK_XOCHITL_CONF=$S$OMK_XOCHITL_CONF
OMK_LOCK=$S/run/omarkable-full.lock

# The startup unit on the running stock root. /etc there is an overlay with a RAM upper layer, so
# the root is reached through a second mount of it (a bind mount of /, which carries no overlay).
# With the test hook, the tree's fake-bin/mount and umount stand in for the real ones (a test never
# mounts anything), and a tree without fake-stock-root has no startup unit to look at.
ROOT_SRC=/; MOUNT=mount; UMOUNT=umount
[ -n "$S" ] && { ROOT_SRC=$S/fake-stock-root; MOUNT=$S/fake-bin/mount; UMOUNT=$S/fake-bin/umount; }
RMNT=$S/run/omarkable-full/stock-root
MARK=$S/run/omarkable-full/stock-root.mark
P_DIR=etc/systemd/system
P_UNIT=$P_DIR/$UNIT_NAME
P_WANTS=$P_DIR/multi-user.target.wants
P_LINK=$P_WANTS/$UNIT_NAME
P_LINK_TARGET=/$P_UNIT
P_ENV=$LDIR/startup.env           # what the running root looked like before install --persist (root=)
P_LIST=$LDIR/startup-before.list  # /etc/systemd/system on that root before it, one path per line

usage() { sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; }
cmd=; execute=0; plan_id_given=${OMK_FULL_PLAN_ID:-}; confirm_given=${OMK_FULL_CONFIRM:-}; au_decision=; persist=0
while [ $# -gt 0 ]; do
  case $1 in
    status | install | remove) [ -z "$cmd" ] || { usage >&2; exit 2; }; cmd=$1 ;;
    _persist-state | _uninstall) [ -z "$cmd" ] || { usage >&2; exit 2; }; cmd=$1 ;;   # for install-full.sh uninstall
    --persist) persist=1 ;;
    --auto-update) [ $# -ge 2 ] || { usage >&2; exit 2; }; au_decision=$2; shift
      case $au_decision in off | keep) ;; *) echo "--auto-update takes off or keep" >&2; exit 2 ;; esac ;;
    --execute) execute=1 ;;
    --plan-id) [ $# -ge 2 ] || { usage >&2; exit 2; }; plan_id_given=$2; shift ;;
    --confirm) [ $# -ge 2 ] || { usage >&2; exit 2; }; confirm_given=$2; shift ;;
    -h | --help) usage; exit 0 ;;
    *) echo "unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done
[ -n "$cmd" ] || { echo "launcher takes status, install or remove" >&2; usage >&2; exit 2; }
[ "$cmd" = install ] || [ -z "$au_decision" ] || { echo "--auto-update goes with launcher install" >&2; exit 2; }
[ "$cmd" = install ] || [ "$persist" = 0 ] || { echo "--persist goes with launcher install" >&2; exit 2; }

blockers=
block() { echo "BLOCKED: $*"; blockers="${blockers}  - $*
"; }
have() { command -v "$1" >/dev/null 2>&1; }
sha_of() { sha256sum "$1" 2>/dev/null | cut -d' ' -f1; }
stock_auto_update() {
  v=$(awk -F= '/^\[/ { g = $0; next } g == "[General]" && $1 == "AutoUpdate" { print $2 }' "$OMK_XOCHITL_CONF" 2>/dev/null | sed -n '1p')
  case $v in false) echo off ;; *) echo on ;; esac
}
unit_state() { systemctl is-active "$UNIT_NAME" 2>/dev/null | sed -n '1p'; }

# ---------------------------------------------------------------- the stock root, a second time
# mountinfo of a mount point: its own flag (field 6) and its filesystem's (the super options).
mnt_flag() { awk -v m="$1" '$5 == m { print substr($6, 1, 2); exit }' "$S/proc/self/mountinfo" 2>/dev/null; }
fs_flag() { awk -v m="$1" '$5 == m { for (i = 7; i <= NF; i++) if ($i == "-") { print substr($(i + 3), 1, 2); exit } }' "$S/proc/self/mountinfo" 2>/dev/null; }
root_fs_ro() { [ "$(fs_flag /)" = ro ]; }   # the stock root's filesystem itself
rmnt_mounted() { [ -n "$(mnt_flag "$RMNT")" ]; }
P_RW=0
rmnt_close() {   # unmount the second mount (read-only first, should a run have died in the window)
  if rmnt_mounted; then
    root_fs_ro || "$MOUNT" -o remount,ro "$RMNT" 2>/dev/null || true
    "$UMOUNT" "$RMNT" || return 1
  fi
  rmdir "$RMNT" 2>/dev/null || true
}
rmnt_open() {   # bind / at $RMNT, read-only (the bind keeps the root's read-only flag; made sure)
  [ -z "$S" ] || [ -x "$MOUNT" ] || { echo "the test hook needs $MOUNT" >&2; return 1; }
  mkdir -p "$RMNT" || return 1
  if rmnt_mounted; then rmnt_close || return 1; mkdir -p "$RMNT" || return 1; fi
  "$MOUNT" -o bind "$ROOT_SRC" "$RMNT" || return 1
  "$MOUNT" -o remount,bind,ro "$RMNT" || { "$UMOUNT" "$RMNT"; return 1; }
  grep -q '^NAME="Codex Linux"' "$RMNT/etc/os-release" 2>/dev/null && [ -d "$RMNT/$P_DIR" ] \
    || { echo "$RMNT does not show the reMarkable OS's root" >&2; rmnt_close; return 1; }
}
newer_list() { (cd "$RMNT" && find . -xdev -newer "$MARK" 2>/dev/null) | sort; }
rmnt_rw() {   # the filesystem writable through $RMNT only: / keeps its own read-only flag
  rm -f "$MARK" "$MARK.before" "$MARK.after"; : > "$MARK" || return 1
  sleep 1   # find -newer compares whole seconds: everything written from here on is newer
  newer_list > "$MARK.before"
  P_RW=1
  "$MOUNT" -o remount,rw "$RMNT" || return 1
  # writable through the second mount only: / keeps its own read-only flag
  [ "$(mnt_flag /)" = ro ] && [ "$(mnt_flag "$RMNT")" = rw ] && [ "$(fs_flag /)" = rw ] \
    || { echo "after the remount: / $(mnt_flag /) (filesystem $(fs_flag /)), $RMNT $(mnt_flag "$RMNT"); expected / ro, filesystem rw, $RMNT rw" >&2; return 1; }
}
rmnt_ro() {
  sync
  _i=0
  # mount's own error ("mount point is busy") is shown only when the last try fails too: a busy first
  # try that the retry below fixes is normal on the tablet and read like a failure.
  while ! _merr=$("$MOUNT" -o remount,ro "$RMNT" 2>&1); do
    _i=$((_i + 1))
    [ "$_i" -lt 3 ] || { [ -z "$_merr" ] || printf '%s\n' "$_merr" >&2; echo "root_${OMK_RUN_SLOT:-a} could not be remounted read-only (busy); it is read-only again after the next restart" >&2; return 1; }
    # The /etc overlay keeps the lower files it has looked up (systemd's daemon-reload) in the dentry
    # cache; a removed file pinned that way counts as still in use, and the kernel refuses the remount
    # read-only (busy, seen on the tablet). Dropping the unused dentries and inodes lets it go.
    sync; echo 2 > "$S/proc/sys/vm/drop_caches" 2>/dev/null || true
    sleep 1
  done
  root_fs_ro || { echo "root_${OMK_RUN_SLOT:-a} still reads as read-write in mountinfo after the remount read-only" >&2; return 1; }
  P_RW=0
}

ST_UNIT=unknown; ST_LINK=unknown; ST_WANTS=unknown; ST_SHA=
startup_state() {   # read-only: the startup unit and its link on the running stock root
  ST_UNIT=unknown; ST_LINK=unknown; ST_WANTS=unknown; ST_SHA=
  if [ -n "$S" ] && [ ! -d "$ROOT_SRC" ]; then ST_UNIT=absent; ST_LINK=absent; ST_WANTS=absent; return 0; fi
  rmnt_open > /dev/null 2>&1 || return 0
  ST_UNIT=absent
  if [ -L "$RMNT/$P_UNIT" ] || { [ -e "$RMNT/$P_UNIT" ] && [ ! -f "$RMNT/$P_UNIT" ]; }; then ST_UNIT=other
  elif [ -f "$RMNT/$P_UNIT" ]; then
    ST_SHA=$(sha_of "$RMNT/$P_UNIT")
    if [ "$ST_SHA" = "$(sha_of "$SRC_UNIT")" ]; then ST_UNIT=present; else ST_UNIT=differs; fi
  fi
  ST_WANTS=absent; [ -d "$RMNT/$P_WANTS" ] && ST_WANTS=present
  ST_LINK=absent
  if [ -L "$RMNT/$P_LINK" ]; then
    if [ "$(readlink "$RMNT/$P_LINK")" = "$P_LINK_TARGET" ]; then ST_LINK=present; else ST_LINK=other; fi
  elif [ -e "$RMNT/$P_LINK" ]; then ST_LINK=other; fi
  rmnt_close > /dev/null 2>&1 || true
}
startup_present() { [ "$ST_UNIT" = present ] || [ "$ST_UNIT" = differs ] || [ "$ST_LINK" = present ]; }

# ---------------------------------------------------------------- inventory (stable values only)
inventory() {
  model=$(tr -d '\000' < "$S/proc/device-tree/model" 2>/dev/null || echo "?")
  echo "device_model=$model"
  [ "$model" = "reMarkable Ferrari" ] || block "not a reMarkable Paper Pro (model: $model)"
  if ! grep -q '^NAME="Codex Linux"' "$S/etc/os-release" 2>/dev/null; then
    block "run this on the reMarkable OS (the stock OS): the launcher lives on the reMarkable side; in omarkable the power menu's Reboot into reMarkable is the way back"
    return 0
  fi
  if omk_identify_slots; then
    echo "running_slot=$OMK_RUN_SLOT target_slot=$OMK_TGT_SLOT"
  else
    block "the slots could not be identified with certainty (see the messages above; a switch may be pending)"; return 0
  fi
  files=absent; [ -f "$LDIR/omarkable-stock-launcher" ] && files=present
  unitf=absent; [ -f "$UNIT" ] && unitf=present
  echo "launcher_files=$files runtime_unit=$unitf"
  startup_state
  echo "startup_unit=$ST_UNIT startup_link=$ST_LINK wants_dir=$ST_WANTS (on root_$OMK_RUN_SLOT: /$P_UNIT, /$P_LINK)"
  if [ "$persist" = 1 ] || [ "$cmd" = remove ]; then
    [ "$ST_UNIT" = unknown ] && block "the running reMarkable root could not be mounted a second time, read-only, at $RMNT to check it"
    [ "$ST_UNIT" = other ] && block "/$P_UNIT on root_$OMK_RUN_SLOT is not a plain file; omarkable does not touch it"
    [ "$ST_LINK" = other ] && block "/$P_LINK on root_$OMK_RUN_SLOT is not omarkable's link to $P_LINK_TARGET; omarkable does not touch it"
  fi
  if [ "$cmd" = install ]; then
    m=$OMK_FULL_DIR/state/installed-root_$OMK_TGT_SLOT.env
    [ -f "$m" ] && echo "omarkable_installed=root_$OMK_TGT_SLOT" \
      || block "omarkable full mode is not installed on root_$OMK_TGT_SLOT ($m missing): nothing for the launcher to start; install it first"
    [ -f "$INSTALLER" ] && echo "switch_command=sh $INSTALLER switch" \
      || block "$INSTALLER is missing: the launcher runs that installer's switch (push the payload again)"
    [ -f "$SRC_BIN" ] && [ -f "$SRC_UNIT" ] || block "the launcher's files are missing next to $0"
    echo "launcher_sha256=$(sha_of "$SRC_BIN")"
    echo "unit_sha256=$(sha_of "$SRC_UNIT")"
    for t in dd hexdump systemctl sha256sum sh; do have "$t" || block "missing tool on the stock OS: $t"; done
    [ "$persist" = 1 ] && for t in mount umount find readlink; do have "$t" || block "missing tool on the stock OS: $t"; done
    au=$(stock_auto_update); echo "stock_auto_update=$au"
    if [ "$au" = on ]; then
      case $au_decision in
        off) echo "auto_update_decision=off: the first switch the launcher runs switches the reMarkable's automatic updates off" ;;
        keep) echo "auto_update_decision=keep: the next reMarkable update will erase omarkable's slot" ;;
        *) block "the reMarkable's automatic updates are on, and every switch needs a decision about them: --auto-update off (recommended) or --auto-update keep" ;;
      esac
    fi
    echo "chord=Ctrl + Alt + the reMarkable key, held together twice within 5 s, on the Type Folio"
    if [ "$persist" = 1 ]; then
      echo "lasts=across reMarkable restarts (the startup unit on root_$OMK_RUN_SLOT), until launcher remove, the uninstaller or a reMarkable update"
    else
      echo "lasts=until the reMarkable OS restarts (a runtime unit in /run/systemd/system; the stock root is not written)"
    fi
  fi
  return 0
}

# ---------------------------------------------------------------- writes
put_file() {   # src dst mode: copy beside the target, rename into place, sha256 read back
  mkdir -p "$(dirname "$2")" || return 1
  cp "$1" "$2.omk-new" && chmod "$3" "$2.omk-new" && mv "$2.omk-new" "$2" || { rm -f "$2.omk-new"; return 1; }
  sync 2>/dev/null || true
  [ "$(sha_of "$2")" = "$(sha_of "$1")" ] || { echo "$2 does not read back as $1" >&2; return 1; }
}
write_env() {
  _au=; [ "$(stock_auto_update)" = on ] && _au=$au_decision
  mkdir -p "$LDIR" && { echo "auto_update=$_au"; echo "installed_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"; } > "$LDIR/launcher.env.omk-new" \
    && mv "$LDIR/launcher.env.omk-new" "$LDIR/launcher.env"
}
start_unit() { systemctl daemon-reload && systemctl restart "$UNIT_NAME"; }
check_running() {   # active now and still active a moment later (a script error would have ended it)
  [ "$(unit_state)" = active ] || return 1
  [ -n "$S" ] || sleep 3
  [ "$(unit_state)" = active ]
}
stop_unit() { systemctl stop "$UNIT_NAME" 2>/dev/null || true; }
remove_unit() { rm -f "$UNIT" && systemctl daemon-reload; }
remove_files() {
  case $LDIR in "$OMK_HOME"/full/launcher) ;; *) echo "refusing to remove $LDIR" >&2; return 1 ;; esac
  rm -rf "$LDIR"
}
check_gone() {
  [ ! -e "$UNIT" ] && [ ! -e "$LDIR" ] && [ "$(unit_state)" != active ] || return 1
  startup_state; [ "$ST_UNIT" = absent ] && [ "$ST_LINK" = absent ]
}

# The startup unit on the running root. P_WROTE_* say what this run put there, for the take-back.
P_WROTE_UNIT=0; P_WROTE_LINK=0; P_MADE_WANTS=0
# The record (P_ENV, P_LIST) belongs to one reMarkable root: the slot and the release it was taken on
# (root=root_a 3.29.1.0). A reMarkable update replaces the root (on the other slot, with its own unit
# set), so a record of another root says nothing about this one: install --persist records again, and
# remove then checks only the launcher's own paths (freshuser U1: 3.30's own units failed the check
# against 3.29's list in every first uninstall after an update).
root_id() {   # the running root, read through $RMNT: root_<slot> <IMG_VERSION>
  _v=$(sed -n 's/^IMG_VERSION=//p' "$RMNT/etc/os-release" 2>/dev/null | tr -d '"' | sed -n '1p')
  echo "root_${OMK_RUN_SLOT:-?} ${_v:-unknown}"
}
record_root() { sed -n 's/^root=//p' "$P_ENV" 2>/dev/null | sed -n '1p'; }
record_matches() {   # the record was taken on this root
  [ -f "$P_ENV" ] && [ -f "$P_LIST" ] || return 1
  _rr=$(record_root); [ -n "$_rr" ] && [ "$_rr" = "$(root_id)" ]
}
startup_record() {   # install --persist: how this root's /etc/systemd/system looked before
  record_matches && return 0
  mkdir -p "$LDIR" || return 1
  _wb=$ST_WANTS; startup_present && _wb=present   # an older install made it already: never remove it
  (cd "$RMNT/$P_DIR" && find . | sort) | grep -v -x -e "./$UNIT_NAME" -e "./multi-user.target.wants/$UNIT_NAME" > "$P_LIST.omk-new" || true
  { echo "root=$(root_id)"; echo "wants_dir_before=$_wb"; echo "recorded_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"; } > "$P_ENV.omk-new" \
    && mv "$P_LIST.omk-new" "$P_LIST" && mv "$P_ENV.omk-new" "$P_ENV"
}
startup_put() { P_WROTE_UNIT=1; put_file "$SRC_UNIT" "$RMNT/$P_UNIT" 0644; }
startup_link() {
  if [ ! -d "$RMNT/$P_WANTS" ]; then P_MADE_WANTS=1; mkdir "$RMNT/$P_WANTS" || return 1; fi
  P_WROTE_LINK=1
  ln -s "$P_LINK_TARGET" "$RMNT/$P_LINK" || return 1
  sync 2>/dev/null || true
  [ "$(readlink "$RMNT/$P_LINK")" = "$P_LINK_TARGET" ] || { echo "$RMNT/$P_LINK does not read back as a link to $P_LINK_TARGET" >&2; return 1; }
}
startup_del() {
  [ "$ST_LINK" = present ] && { rm -f "$RMNT/$P_LINK" || return 1; }
  rm -f "$RMNT/$P_UNIT" "$RMNT/$P_UNIT.omk-new" || return 1
  if record_matches && [ "$(sed -n 's/^wants_dir_before=//p' "$P_ENV" 2>/dev/null)" = absent ] && [ -d "$RMNT/$P_WANTS" ]; then
    rmdir "$RMNT/$P_WANTS" 2>/dev/null || true   # only when omarkable made it on this root and it is empty
  fi
  sync 2>/dev/null || true
  [ ! -e "$RMNT/$P_UNIT" ] && [ ! -L "$RMNT/$P_LINK" ]
}
startup_check() {   # install|remove, with root_a read-only again: what changed is what was meant
  newer_list > "$MARK.after"
  printf '%s\n' "./$P_DIR" "./$P_WANTS" "./$P_UNIT" "./$P_LINK" > "$MARK.allowed"
  _extra=$(grep -v -x -F -f "$MARK.before" "$MARK.after" | grep -v -x -F -f "$MARK.allowed" || true)
  [ -z "$_extra" ] || { echo "root_${OMK_RUN_SLOT:-a} changed outside the launcher's two paths:" >&2; printf '%s\n' "$_extra" >&2; return 1; }
  if [ "$1" = install ]; then
    [ "$(sha_of "$RMNT/$P_UNIT")" = "$(sha_of "$SRC_UNIT")" ] && [ "$(readlink "$RMNT/$P_LINK")" = "$P_LINK_TARGET" ] \
      || { echo "the startup unit or its link does not read back on root_${OMK_RUN_SLOT:-a}" >&2; return 1; }
  else
    [ ! -e "$RMNT/$P_UNIT" ] && [ ! -L "$RMNT/$P_LINK" ] || { echo "the startup unit or its link is still on root_${OMK_RUN_SLOT:-a}" >&2; return 1; }
    if record_matches; then
      (cd "$RMNT/$P_DIR" && find . | sort) > "$MARK.now"
      cmp -s "$P_LIST" "$MARK.now" || { echo "/$P_DIR on root_${OMK_RUN_SLOT:-a} differs from its state before the install:" >&2; diff "$P_LIST" "$MARK.now" >&2 || true; return 1; }
    elif [ -f "$P_LIST" ]; then
      # which note: the record may only lack its root= line (an older omarkable wrote it; no update is
      # known then), or name a root of another release (a reMarkable update since) or of the other slot
      _rr=$(record_root); _now=$(root_id)
      if [ -z "$_rr" ]; then
        echo "note: $P_LIST has no root= line (an older omarkable wrote it), so it is not compared with $_now: only the launcher's own paths are checked"
      elif [ "${_rr#* }" != "${_now#* }" ]; then
        echo "note: $P_LIST was taken on $_rr, this is $_now (a reMarkable update since): only the launcher's own paths are checked"
      else
        echo "note: $P_LIST was taken on $_rr, this is $_now (the same release on the other slot): only the launcher's own paths are checked"
      fi
    fi
    # never an omarkable file left in /etc/systemd/system, whatever the record says
    _left=$(cd "$RMNT/$P_DIR" && find . -name '*omarkable*' | sort)
    [ -z "$_left" ] || { echo "omarkable files are still in /$P_DIR on root_${OMK_RUN_SLOT:-a}:" >&2; printf '%s\n' "$_left" >&2; return 1; }
  fi
  rm -f "$MARK" "$MARK.before" "$MARK.after" "$MARK.allowed" "$MARK.now"
}
startup_takeback() {   # after a failure: what this run put on root_a comes off, read-only, unmounted
  if [ "$P_RW" = 1 ]; then
    [ "$P_WROTE_LINK" = 1 ] && rm -f "$RMNT/$P_LINK"
    [ "$P_MADE_WANTS" = 1 ] && rmdir "$RMNT/$P_WANTS" 2>/dev/null
    [ "$P_WROTE_UNIT" = 1 ] && rm -f "$RMNT/$P_UNIT" "$RMNT/$P_UNIT.omk-new"
    rmnt_ro || true
  fi
  rmnt_close || true
  rm -f "$MARK" "$MARK.before" "$MARK.after" "$MARK.allowed" "$MARK.now"
}
startup_install_steps() {
  if [ "$ST_UNIT" = present ] && [ "$ST_LINK" = present ]; then
    echo "startup_unit: already on root_$OMK_RUN_SLOT and the same as the payload's; nothing is written to root_$OMK_RUN_SLOT"
    return 0
  fi
  _w=; [ "$ST_WANTS" = absent ] && _w="; makes the multi-user.target.wants folder first"
  omk_write "mount the running reMarkable root (root_$OMK_RUN_SLOT) a second time at $RMNT, read-only (a bind mount: the root itself, without /etc's RAM overlay)" rmnt_open || return 1
  omk_write "record in $P_ENV how /$P_DIR on root_$OMK_RUN_SLOT looks now (for remove)" startup_record || return 1
  omk_write "remount that mount read-write: root_$OMK_RUN_SLOT is writable through $RMNT only, for the next two steps (/ stays read-only)" rmnt_rw || return 1
  [ "$ST_UNIT" = present ] || omk_write "put the startup unit $RMNT/$P_UNIT (the unit text above, mode 0644), sha256 read back" startup_put || return 1
  [ "$ST_LINK" = present ] || omk_write "link $RMNT/$P_LINK -> $P_LINK_TARGET (what systemctl enable writes$_w), read back" startup_link || return 1
  omk_write "sync, remount root_$OMK_RUN_SLOT read-only and check that it is" rmnt_ro || return 1
  omk_check "root_$OMK_RUN_SLOT changed in these two paths only (and their folders' times): /$P_UNIT, /$P_LINK" startup_check install || return 1
  omk_write "unmount $RMNT" rmnt_close || return 1
}
startup_remove_steps() {
  startup_present || return 0
  omk_write "mount the running reMarkable root (root_$OMK_RUN_SLOT) a second time at $RMNT, read-only (a bind mount: the root itself, without /etc's RAM overlay)" rmnt_open || return 1
  omk_write "remount that mount read-write: root_$OMK_RUN_SLOT is writable through $RMNT only, for the next step (/ stays read-only)" rmnt_rw || return 1
  omk_write "remove the startup unit /$P_UNIT and its link /$P_LINK from root_$OMK_RUN_SLOT" startup_del || return 1
  omk_write "sync, remount root_$OMK_RUN_SLOT read-only and check that it is" rmnt_ro || return 1
  omk_check "root_$OMK_RUN_SLOT reads back as before the launcher was installed: neither path, /$P_DIR as recorded in $P_LIST" startup_check remove || return 1
  omk_write "unmount $RMNT" rmnt_close || return 1
}

install_steps() {
  omk_write "copy the launcher to $LDIR/omarkable-stock-launcher (mode 0755), sha256 read back" put_file "$SRC_BIN" "$LDIR/omarkable-stock-launcher" 0755 || return 1
  omk_write "record the automatic-update decision in $LDIR/launcher.env" write_env || return 1
  omk_write "put the runtime unit $UNIT (mode 0644; gone when the reMarkable OS restarts), sha256 read back" put_file "$SRC_UNIT" "$UNIT" 0644 || return 1
  omk_write "systemctl daemon-reload, then start $UNIT_NAME" start_unit || return 1
  omk_check "$UNIT_NAME is active and still running a moment later" check_running || return 1
  if [ "$persist" = 1 ]; then startup_install_steps || return 1; fi
}
remove_steps() {
  omk_write "stop $UNIT_NAME" stop_unit || return 1
  omk_write "remove the runtime unit $UNIT and reload systemd" remove_unit || return 1
  startup_remove_steps || return 1
  omk_write "remove the launcher's files: $LDIR" remove_files || return 1
  omk_check "no unit (runtime or on root_$OMK_RUN_SLOT), no launcher files, nothing running" check_gone || return 1
}

make_plan() {
  inventory
  [ -n "${OMK_TGT_SLOT:-}" ] || return 0
  case $cmd in
    install) install_steps ;;
    remove)
      if [ "$files" = absent ] && [ "$unitf" = absent ] && [ "$(unit_state)" != active ] && ! startup_present; then
        echo "NOTHING_TO_DO: the launcher is not installed"; return 0
      fi
      remove_steps ;;
  esac
  return 0
}

if [ "$cmd" = status ]; then
  if grep -q '^NAME="Codex Linux"' "$S/etc/os-release" 2>/dev/null; then echo "side=stock"; else echo "side=not the reMarkable OS"; fi
  [ -f "$LDIR/omarkable-stock-launcher" ] && echo "launcher=$LDIR/omarkable-stock-launcher $(sha_of "$LDIR/omarkable-stock-launcher")" || echo "launcher=not installed"
  [ -f "$SRC_BIN" ] && echo "payload_launcher=$(sha_of "$SRC_BIN")"
  [ -f "$UNIT" ] && echo "runtime_unit=$UNIT" || echo "runtime_unit=absent (not installed, or the reMarkable OS restarted since)"
  echo "unit_state=$(unit_state || true)"
  startup_state
  case $ST_UNIT in
    present) echo "startup_unit=present (/$P_UNIT on the running reMarkable root, sha256 $ST_SHA, matches the payload; link $ST_LINK): the launcher starts at every reMarkable start" ;;
    differs) echo "startup_unit=differs (/$P_UNIT on the running reMarkable root, sha256 $ST_SHA, not the payload's; link $ST_LINK): install --persist updates it" ;;
    absent) echo "startup_unit=absent (not installed, or a reMarkable update replaced its root; link $ST_LINK): sh $INSTALLER launcher install --persist puts it there" ;;
    *) echo "startup_unit=$ST_UNIT (link $ST_LINK)" ;;
  esac
  [ -f "$LDIR/launcher.env" ] && sed 's/^/env: /' "$LDIR/launcher.env"
  [ -f "$LDIR/omarkable-stock-launcher" ] && OMK_HOME=$OMK_HOME sh "$LDIR/omarkable-stock-launcher" status 2>/dev/null | sed 's/^/launcher: /'
  if [ -z "$S" ] && have journalctl; then journalctl -b -u "$UNIT_NAME" -n 8 --no-pager -o cat 2>/dev/null | sed 's/^/log: /'; fi
  exit 0
fi

if [ "$cmd" = _persist-state ]; then   # read-only, one word: present, absent or unknown
  startup_state
  case $ST_UNIT$ST_LINK in *unknown*) echo unknown ;; absentabsent) echo absent ;; *) echo present ;; esac
  exit 0
fi

if [ "$cmd" = _uninstall ]; then
  # A step of install-full.sh uninstall (its plan lists it; its phrase is the consent): the startup
  # unit comes off the running reMarkable root before anything copies that root, and the launcher
  # stops. The launcher's files go with the rest of full/.
  [ "${OMK_LAUNCHER_CALLER:-}" = install-full ] && [ -f "$OMK_LOCK" ] \
    || { echo "refused: _uninstall is a step of install-full.sh uninstall (it runs while that holds $OMK_LOCK)" >&2; exit 2; }
  omk_identify_slots > /dev/null 2>&1 || OMK_RUN_SLOT=a
  # shellcheck disable=SC2034  # read by omk-slot.sh's omk_write and omk_check
  OMK_EXECUTE=1
  startup_state
  [ "$ST_UNIT" != unknown ] || { echo "the running reMarkable root could not be mounted a second time at $RMNT" >&2; exit 6; }
  # shellcheck disable=SC2154  # rc is assigned inside the trap string
  trap 'rc=$?; [ "$rc" = 0 ] || startup_takeback; exit $rc' EXIT INT TERM HUP
  omk_write "stop $UNIT_NAME" stop_unit
  omk_write "remove the runtime unit $UNIT and reload systemd" remove_unit || exit 6
  startup_remove_steps || { echo "the launcher's startup unit could not be removed from root_$OMK_RUN_SLOT (see above)" >&2; exit 6; }
  echo "OMK_LAUNCHER_STARTUP_REMOVED"
  exit 0
fi

OMK_EXECUTE=0
plan_text=$(make_plan) || true
if [ "$execute" = 1 ]; then plan_hdr="(the plan, checked again before it is performed)"; else plan_hdr="(dry run: nothing below has been written)"; fi
echo "=== omarkable full mode: launcher $cmd$( [ "$persist" = 1 ] && echo ' --persist') $plan_hdr"
printf '%s\n' "$plan_text"
case $plan_text in
  *BLOCKED:*) echo "REFUSED: fix every BLOCKED line above first."; exit 3 ;;
  *NOTHING_TO_DO:*) exit 0 ;;
esac
plan_id=$(printf '%s\n' "$plan_text" | sha256sum | cut -c1-16)
echo "PLAN_ID=$plan_id"
if [ "$cmd" = install ] && [ "$persist" = 1 ]; then phrase="STARTUP root_$(printf '%s\n' "$plan_text" | sed -n 's/^running_slot=\(.\) target_slot=.$/\1/p')"
elif [ "$cmd" = install ]; then phrase="LAUNCHER root_$(printf '%s\n' "$plan_text" | sed -n 's/^running_slot=. target_slot=\(.\)$/\1/p')"
else phrase="REMOVE LAUNCHER"; fi
popt=; [ "$persist" = 1 ] && popt=" --persist"
if [ "$execute" != 1 ]; then
  echo "To perform exactly this plan: sh $INSTALLER launcher $cmd$popt${au_decision:+ --auto-update $au_decision} --execute --plan-id $plan_id --confirm \"$phrase\""
  exit 0
fi
[ "$plan_id_given" = "$plan_id" ] || { echo "refused: plan id '$plan_id_given' does not match the current plan $plan_id; review the new plan" >&2; exit 4; }
if [ -z "$confirm_given" ] && [ -t 0 ]; then printf 'Type "%s" to continue: ' "$phrase"; IFS= read -r confirm_given || confirm_given=; fi
[ "$confirm_given" = "$phrase" ] || { echo "refused: confirmation must be exactly \"$phrase\"" >&2; exit 5; }

blockers=
inventory > /dev/null 2>&1 || true
# the reason travels with the refusal (on the tablet a re-check once refused right after an install)
[ -z "$blockers" ] || { printf 'REFUSED: the state changed while planning:\n%s' "$blockers" >&2; exit 3; }
mkdir -p "$(dirname "$OMK_LOCK")"
if ! (set -C; : > "$OMK_LOCK") 2>/dev/null; then
  echo "refused: another full-mode run holds $OMK_LOCK" >&2; exit 3
fi
# shellcheck disable=SC2034  # read by omk-slot.sh's omk_write and omk_check
OMK_EXECUTE=1
case $cmd in
  install)
    # shellcheck disable=SC2154  # rc is assigned inside the trap string
    trap 'rc=$?; if [ "$rc" != 0 ]; then startup_takeback; stop_unit; rm -f "$UNIT" "$UNIT.omk-new"; systemctl daemon-reload >/dev/null 2>&1 || true; remove_files >/dev/null 2>&1 || true; fi; rm -f "$OMK_LOCK" || true; exit $rc' EXIT INT TERM HUP
    install_steps || { echo "launcher install failed; what it had put in place was taken back (root_${OMK_RUN_SLOT:-a} included); nothing else changed" >&2; exit 6; }
    if [ "$persist" = 1 ]; then
      echo "OMK_LAUNCHER_INSTALLED: hold Ctrl + Alt + the reMarkable key twice within 5 s to switch to omarkable (now and after every reMarkable start: the startup unit is on root_$OMK_RUN_SLOT)"
    else
      echo "OMK_LAUNCHER_INSTALLED: hold Ctrl + Alt + the reMarkable key twice within 5 s to switch to omarkable (until the reMarkable OS restarts)"
    fi
    ;;
  remove)
    # shellcheck disable=SC2154
    trap 'rc=$?; [ "$rc" = 0 ] || startup_takeback; rm -f "$OMK_LOCK" || true; exit $rc' EXIT INT TERM HUP
    remove_steps || { echo "launcher remove failed (see above)" >&2; exit 6; }
    echo "OMK_LAUNCHER_REMOVED"
    ;;
esac

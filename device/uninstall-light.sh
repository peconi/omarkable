#!/bin/sh
# omarkable light mode: remove the light install under /home/root/omarkable. The stock OS is
# untouched.
# Called by the host as: sh /home/root/omarkable/payload/device/uninstall-light.sh
# Environment:
#   OMK_DRY_RUN=1        print what would happen, change nothing
#   OMK_UNINSTALL_ALL=1  remove all of /home/root/omarkable, full mode's backup and state included
#                        (the host's --all, after full mode was uninstalled)
# Without OMK_UNINSTALL_ALL, full mode's backup of the slot it replaced and its state
# (full/backup, full/state) are kept when they exist: ./uninstall-omarchy.sh --full needs them to
# put the reMarkable OS back on that slot. Full mode's stage and image are removed.
# Refuses while a light-mode session runs (stop it first: omarkable stop).
# Exit codes: 0 removed (or nothing to remove), 1 could not remove everything, 3 refused.
set -eu

_dir=$(dirname "$(readlink -f "$0")")
. "$_dir/lib/omk-common.sh"
omk_check_home
DRY=${OMK_DRY_RUN:-0}
ALL=${OMK_UNINSTALL_ALL:-0}

[ "$(id -u)" = 0 ] || omk_die "must run as root"
[ -d "$OMK_HOME" ] || { omk_log "nothing to remove ($OMK_HOME does not exist)"; exit 0; }

# A running session uses the root this removes; stopping it here would also restart the
# reMarkable UI behind the user's back. The user ends it.
if omk_session_active; then
  omk_log "refused: a light-mode session is running. Stop it first with:"
  omk_log "  $OMK_HOME/bin/omarkable stop      (or restart the tablet), then run this again"
  exit 3
fi

# Full mode's backup and state stay unless OMK_UNINSTALL_ALL=1: they are the way to put the
# reMarkable OS back on the slot full mode uses.
keep_full=0
if [ "$ALL" != 1 ]; then
  for _f in "$OMK_HOME"/full/state/installed-root_*.env "$OMK_HOME"/full/backup/*.img.gz "$OMK_HOME"/full/state/auto-update.env; do
    [ -f "$_f" ] && keep_full=1
  done
fi

# remove_tree PATH: delete PATH, staying on the /home filesystem (-xdev) as a second guard.
remove_tree() {
  find "$1" -xdev -depth ! -type d -exec rm -f {} + 2>/dev/null || true
  find "$1" -xdev -depth -type d -exec rmdir {} + 2>/dev/null || true
  rm -f "$1" 2>/dev/null || true
}

# What goes: every top-level entry of $OMK_HOME; with keep_full, every entry of full/ except
# backup/ and state/.
targets() {
  for _e in "$OMK_HOME"/* "$OMK_HOME"/.[!.]*; do
    [ -e "$_e" ] || [ -L "$_e" ] || continue
    if [ "$keep_full" = 1 ] && [ "$_e" = "$OMK_HOME/full" ]; then
      for _g in "$OMK_HOME"/full/* "$OMK_HOME"/full/.[!.]*; do
        [ -e "$_g" ] || [ -L "$_g" ] || continue
        case $_g in "$OMK_HOME"/full/backup | "$OMK_HOME"/full/state) ;; *) echo "$_g" ;; esac
      done
    else
      echo "$_e"
    fi
  done
}

if [ "$DRY" = 1 ]; then
  omk_log "dry run: would unmount $(omk_mounts_under "$OMK_HOME" 2>/dev/null | wc -l | tr -d ' ') mounts and remove $OMK_HOME ($(du -sh "$OMK_HOME" 2>/dev/null | cut -f1))"
  if [ "$keep_full" = 1 ]; then
    omk_log "dry run: would keep $OMK_HOME/full/backup and $OMK_HOME/full/state (full mode's way back; ./uninstall-omarchy.sh --full uses them)"
  fi
  exit 0
fi

systemctl reset-failed "$OMK_UNIT.service" 2>/dev/null || true
if [ "$(systemctl is-active xochitl.service 2>/dev/null || true)" != active ]; then
  omk_log "note: xochitl is not running; 'systemctl reset-failed xochitl; systemctl start xochitl' brings the reMarkable UI back"
fi

# Unmount everything under the light-mode home (deepest first), then prove nothing is left:
# a leftover /dev, /sys or /run/udev mount inside the tree would let rm reach the live system.
for _m in $(omk_mounts_under "$OMK_HOME" 2>/dev/null); do umount "$_m" 2>/dev/null || true; done
for _m in $(omk_mounts_under "$OMK_HOME" 2>/dev/null); do umount "$_m" 2>/dev/null || true; done
if [ -n "$(omk_mounts_under "$OMK_HOME" 2>/dev/null)" ]; then
  omk_log "still mounted (close shells inside the chroot, then run this again):"
  omk_mounts_under "$OMK_HOME" >&2
  exit 1
fi

# Without a root, light mode was never installed: what is here is the payload a full-mode install
# or uninstall copied. Say that, not "light mode removed".
light=1
[ -d "$OMK_HOME/root" ] || light=0
if [ "$keep_full" = 1 ]; then
  omk_log "removing $OMK_HOME (keeping full/backup and full/state)"
elif [ "$light" = 0 ]; then
  omk_log "Removing the files left in $OMK_HOME. Light mode was not installed."
else
  omk_log "removing $OMK_HOME"
fi
cd /
list=$(targets)
if [ -n "$list" ]; then
  printf '%s\n' "$list" | while IFS= read -r _t; do remove_tree "$_t"; done
fi
if [ "$keep_full" = 1 ]; then
  left=$(targets)
  if [ -n "$left" ]; then
    omk_log "could not remove everything under $OMK_HOME:"
    printf '%s\n' "$left" | head -n 20 >&2
    exit 1
  fi
  omk_log "light mode removed; kept $OMK_HOME/full/backup and $OMK_HOME/full/state for ./uninstall-omarchy.sh --full"
else
  rmdir "$OMK_HOME" 2>/dev/null || true
  if [ -e "$OMK_HOME" ]; then
    omk_log "could not remove everything under $OMK_HOME:"
    find "$OMK_HOME" -xdev | head -n 20 >&2
    exit 1
  fi
  if [ "$light" = 0 ]; then
    omk_log "Removed the files left in $OMK_HOME. Light mode was not installed. The reMarkable OS is unchanged."
  else
    omk_log "light mode removed; the stock reMarkable OS was not changed"
  fi
fi

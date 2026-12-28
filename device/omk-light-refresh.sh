#!/bin/sh
# omk-light-refresh.sh: put light mode's reMarkable-side files in line with the root's copy.
#
# Light mode keeps its launcher, chroot tool, libraries and panel bridge on the reMarkable side
# (OMK_HOME: bin/, lib/, payload/bridge/dist/), outside the root that every update path writes
# (omarkable update, tools/push-update.sh, device/omk-sync.sh). The light tree carries copies in the
# root's share (share/stock/, device/omk-tree.sh); this script replaces each installed file that
# differs from its copy, atomically (a new file renamed into place, so a running launcher or bridge
# keeps its old copy until it exits). Runs on the stock OS: POSIX sh with BusyBox tools.
#
#   sh omk-light-refresh.sh [--dry-run] SRC OMK_HOME
#     SRC       the copies, normally /home/root/omarkable/root/usr/local/share/omarkable/stock
#     OMK_HOME  light mode's home, normally /home/root/omarkable
#
# Prints "refreshed: PATH" (or with --dry-run "would refresh: PATH") per file. Without a light
# install (no OMK_HOME/bin/omarkable) or without SRC it does nothing. Exit: 0 done (also when nothing
# differed), 1 a file could not be replaced, 2 usage.
set -eu
DRY=0
if [ "${1:-}" = --dry-run ]; then DRY=1; shift; fi
[ $# -eq 2 ] || { echo "usage: omk-light-refresh.sh [--dry-run] SRC OMK_HOME" >&2; exit 2; }
SRC=$1 H=$2
[ -d "$SRC" ] || exit 0
[ -f "$H/bin/omarkable" ] || exit 0
rc=0
# put NAME DEST MODE: SRC/NAME at DEST when the two differ and DEST's folder exists.
put() {
  _s=$SRC/$1 _d=$2
  [ -f "$_s" ] && [ -d "$(dirname "$_d")" ] || return 0
  if [ -f "$_d" ] && cmp -s "$_s" "$_d"; then return 0; fi
  if [ "$DRY" = 1 ]; then echo "would refresh: $_d"; return 0; fi
  if cp "$_s" "$_d.omk-new" && chmod "$3" "$_d.omk-new" && mv -f "$_d.omk-new" "$_d"; then
    echo "refreshed: $_d"
  else
    rm -f "$_d.omk-new"
    echo "omk-light-refresh: could not replace $_d" >&2
    rc=1
  fi
}
put omarkable "$H/bin/omarkable" 0755
put omk-chroot.sh "$H/bin/omk-chroot" 0755
put omk-common.sh "$H/lib/omk-common.sh" 0644
put omk-light.sh "$H/lib/omk-light.sh" 0644
put omarkable-panel "$H/payload/bridge/dist/aarch64/omarkable-panel" 0755
exit "$rc"

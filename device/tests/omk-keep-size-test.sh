#!/usr/bin/bash
# omk-keep-size-test.sh: on the tablet, as root, in full mode beside the running session: the user's
# Interface size and Menu text survive a dev-loop apply (device/omk-apply.sh) and the sway reload it
# runs. The operator saw Large come back "whenever you do something" (2026-12-25).
#
#   bash omk-keep-size-test.sh [OMK_APPLY]     (default /var/lib/omarkable/sync/device/omk-apply.sh)
#
# 1. keeps a copy of state/session.conf;
# 2. sets Interface size Large through the display daemon (what its memory then holds), then saves
#    OMK_SCALE=1.75 and OMK_MENU_TEXT=large through omarkable-settings-root, the way Settings without a
#    daemon, the first-run wizard or a tool write it;
# 3. runs OMK_APPLY on a copy of the installed share (the apply changes no file) with --restart reload;
# 4. after the daemon's reapply: session.conf still says 1.75 and large, sway's output scale is 1.75,
#    the daemon reports size medium and menu text large;
# 5. puts session.conf back and applies its size (prints what it restored).
# Prints PASS or FAIL lines and exits 1 on any FAIL.
set -u
APPLY=${1:-/var/lib/omarkable/sync/device/omk-apply.sh}
STATE=/var/lib/omarkable/state
S=/usr/local/share/omarkable
U=omk
UIDN=1000
fails=0
pass() { echo "PASS: $*"; }
fail() { echo "FAIL: $*"; fails=$((fails + 1)); }

[ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 2; }
[ -x /usr/lib/omarkable/full/boot-ok ] || { echo "full mode only" >&2; exit 2; }
[ -f "$APPLY" ] || { echo "no $APPLY" >&2; exit 2; }
sock=$(ls /run/user/$UIDN/sway-ipc.$UIDN.*.sock 2>/dev/null | head -n 1)
[ -S "$sock" ] || { echo "no running sway session" >&2; exit 2; }
as_user() { setpriv --reuid=$U --regid=$U --init-groups -- env -i HOME=/home/$U USER=$U PATH=/usr/local/bin:/usr/bin \
  XDG_RUNTIME_DIR=/run/user/$UIDN SWAYSOCK="$sock" "$@"; }
scale_now() { as_user swaymsg -t get_outputs -r | python3 -c 'import json,sys; print([o for o in json.load(sys.stdin) if o.get("active")][0]["scale"])'; }
conf_val() { sed -n "s/^$1=//p" "$STATE/session.conf" | tail -n 1; }

work=$(mktemp -d /var/tmp/omk-keep.XXXXXX)
cp -p "$STATE/session.conf" "$work/session.conf.orig"
trap 'rm -rf "$work"' EXIT

# 2. the daemon holds Large; the file then gets Medium and Menu text Large from another writer
as_user omarkable-display size large > /dev/null || fail "omarkable-display size large"
sleep 3
sudo_set() { /usr/local/bin/omarkable-settings-root set "$@"; }
sudo_set OMK_SCALE 1.75 OMK_MENU_TEXT large || fail "omarkable-settings-root set"
[ "$(conf_val OMK_SCALE)" = 1.75 ] && [ "$(conf_val OMK_MENU_TEXT)" = large ] || fail "session.conf did not take the values"

# 3. the apply over an unchanged copy of the share, with the sway reload a sync of sway files runs
mkdir -p "$work/src"
cp -a "$S" "$work/src/share"
bash "$APPLY" "$work/src" --restart reload > "$work/apply.log" 2>&1 || fail "omk-apply exited $? (see below)"
grep -E '^(changed|restart|done):' "$work/apply.log" | sed 's/^/  apply: /'
sleep 6   # sway's exec_always reapply runs 0.5 s after the reload, the bridge release 1.8 s later

# 4. the user's values won
[ "$(conf_val OMK_SCALE)" = 1.75 ] && pass "session.conf keeps OMK_SCALE=1.75" || fail "session.conf OMK_SCALE=$(conf_val OMK_SCALE)"
[ "$(conf_val OMK_MENU_TEXT)" = large ] && pass "session.conf keeps OMK_MENU_TEXT=large" || fail "session.conf OMK_MENU_TEXT=$(conf_val OMK_MENU_TEXT)"
sc=$(scale_now)
[ "$sc" = 1.75 ] && pass "sway output scale 1.75 after the apply" || fail "sway output scale $sc after the apply"
st=$(as_user omarkable-display status)
case $st in *'"size": "medium"'*) pass "display daemon reports size medium" ;; *) fail "display daemon: $(echo "$st" | grep -o '"size": "[a-z]*"')" ;; esac
case $st in *'"menu_text": "large"'*) pass "display daemon reports menu text large" ;; *) fail "display daemon: $(echo "$st" | grep -o '"menu_text": "[a-z]*"')" ;; esac

# 5. back to the owner's file
cp -p "$work/session.conf.orig" "$STATE/session.conf"
case $(sed -n 's/^OMK_SCALE=//p' "$STATE/session.conf" | tail -n 1) in
  1.5) back=compact ;; 2) back=large ;; *) back=medium ;;
esac
menu=$(sed -n 's/^OMK_MENU_TEXT=//p' "$STATE/session.conf" | tail -n 1)
as_user omarkable-display size "$back" > /dev/null
as_user omarkable-display menu-text "${menu:-medium}" > /dev/null
echo "restored session.conf (size $back, menu text ${menu:-medium})"
[ "$fails" = 0 ] && { echo "ALL PASS"; exit 0; }
echo "$fails FAILED"; exit 1

#!/bin/sh
# test-firstrun-root.sh: omarkable-firstrun-root's apply, timezone and pin commands in a scratch state
# directory (OMK_FIRSTRUN_SYSTEM=0: no password, sudoers or /etc/localtime change). Run as root on the
# tablet (or any Linux with python3, openssl and a tz database):
#   sh device/tests/test-firstrun-root.sh [PATH-TO-omarkable-firstrun-root]
# Exit 0 when every check passed.
H=${1:-/usr/local/bin/omarkable-firstrun-root}
[ "$(id -u)" = 0 ] || { echo "SKIP: needs root"; exit 0; }
S=$(mktemp -d /tmp/omk-frroot.XXXXXX) || exit 1
trap 'rm -rf "$S"' EXIT
export OMK_STATE_DIR=$S OMK_FIRSTRUN_SYSTEM=0
fail=0
ok() { echo "ok   $*"; }
bad() { echo "FAIL $*"; fail=1; }
lt=$(readlink /etc/localtime)
printf '# test\nOMK_TIMEZONE=America/New_York\nOMK_BRAND_STYLE=omarchy\n' > "$S/session.conf"

# 1. no PIN for now: done, no hash, answers merged, other lines kept
printf 'kind=none\nsecret=\nmod=meta\ncmd=mac\nhand=right\nlayout=us\ntz=America/New_York\n' | "$H" apply > "$S/o1" 2>&1
if grep -q result=ok "$S/o1" && [ ! -e "$S/pin.hash" ] && grep -q nopin "$S/firstrun.done" \
   && grep -qx OMK_CMD_STYLE=mac "$S/session.conf" && grep -qx OMK_XKB_LAYOUT=us "$S/session.conf" \
   && grep -qx OMK_BRAND_STYLE=omarchy "$S/session.conf" && [ "$(grep -c OMK_TIMEZONE "$S/session.conf")" = 1 ]; then
  ok "kind=none: firstrun.done (nopin), no pin.hash, answers merged, other lines kept"
else bad "kind=none"; cat "$S/o1"; fi
"$H" status | grep -qx kind=none && ok "status: kind=none" || bad "status after no PIN"

# 2. a first PIN later, without an old one (none was ever set)
printf 'kind=pin\nsecret=246810\nmod=meta\ncmd=mac\nhand=right\n' | "$H" apply > "$S/o2" 2>&1
mode=$(stat -c %a "$S/pin.hash" 2>/dev/null)
if grep -q result=ok "$S/o2" && [ "$mode" = 600 ]; then ok "first PIN after no PIN: no current PIN asked, pin.hash 0600"
else bad "first PIN later (mode=$mode)"; cat "$S/o2"; fi
printf '246810\n' | "$H" verify | grep -q result=ok && ok "the new PIN verifies" || bad "verify new PIN"

# 3. a set PIN cannot be removed, and changing it needs the current one
printf 'kind=none\nsecret=\nmod=meta\ncmd=mac\nhand=right\n' | "$H" apply > "$S/o3" 2>&1; rc=$?
[ $rc = 4 ] && grep -q result=haspin "$S/o3" && [ -s "$S/pin.hash" ] && ok "kind=none refused while a PIN is set" || bad "remove PIN (rc=$rc)"
printf 'kind=pin\nsecret=135791\nmod=meta\ncmd=mac\nhand=right\n' | "$H" apply > "$S/o4" 2>&1; rc=$?
[ $rc = 4 ] && grep -q result=needold "$S/o4" && ok "changing a PIN needs the current one" || bad "change without old (rc=$rc)"

# 4. bad values refused, nothing changed
for bad_kv in 'tz=../../etc/passwd' 'tz=posix/Europe/Oslo' 'tz=Mars/Base' 'layout=../x' 'layout=zz'; do
  printf 'kind=pin\nsecret=111111\nmod=meta\ncmd=mac\nhand=right\nold=246810\n%s\n' "$bad_kv" | "$H" apply > "$S/o5" 2>&1; rc=$?
  [ $rc = 2 ] || bad "$bad_kv accepted (rc=$rc)"
done
printf '246810\n' | "$H" verify | grep -q result=ok && ok "bad time zones and layouts refused, PIN unchanged" || bad "PIN changed by a refused apply"

# 5. timezone command: no PIN needed, OMK_TIMEZONE replaced, /etc/localtime untouched with SYSTEM=0
printf 'tz=Europe/Oslo\n' | "$H" timezone > "$S/o6" 2>&1
if grep -q result=ok "$S/o6" && grep -qx OMK_TIMEZONE=Europe/Oslo "$S/session.conf" && [ "$(grep -c OMK_TIMEZONE "$S/session.conf")" = 1 ] \
   && [ "$(readlink /etc/localtime)" = "$lt" ]; then ok "timezone: OMK_TIMEZONE set, /etc/localtime untouched (test mode)"
else bad "timezone command"; cat "$S/o6"; fi
printf 'tz=Nowhere/Land\n' | "$H" timezone > /dev/null 2>&1 && bad "timezone accepted Nowhere/Land" || ok "timezone refuses an unknown zone"

# 6. pin command (Settings > General > PIN): the PIN alone, the current one needed, removal
conf_before=$(cksum < "$S/session.conf"); done_before=$(cksum < "$S/firstrun.done")
printf 'kind=pin\nsecret=135791\n' | "$H" pin > "$S/o7" 2>&1; rc=$?
[ $rc = 4 ] && grep -q result=needold "$S/o7" && ok "pin: changing needs the current PIN" || bad "pin without old (rc=$rc)"
printf 'kind=pin\nsecret=135791\nold=000000\n' | "$H" pin > "$S/o8" 2>&1; rc=$?
[ $rc = 1 ] && grep -q result=wrong "$S/o8" && printf '246810\n' | "$H" verify | grep -q result=ok \
  && ok "pin: a wrong current PIN refused, PIN unchanged" || bad "pin with a wrong old (rc=$rc)"
printf 'kind=pin\nsecret=135791\nold=246810\n' | "$H" pin > "$S/o9" 2>&1
if grep -q result=ok "$S/o9" && printf '135791\n' | "$H" verify | grep -q result=ok \
   && [ "$(cksum < "$S/session.conf")" = "$conf_before" ] && [ "$(cksum < "$S/firstrun.done")" = "$done_before" ]; then
  ok "pin: changed with the current PIN; session.conf and firstrun.done untouched"
else bad "pin change"; cat "$S/o9"; fi
printf 'kind=none\nold=135791\n' | "$H" pin > "$S/o10" 2>&1
if grep -q result=ok "$S/o10" && [ ! -e "$S/pin.hash" ] && "$H" status | grep -qx kind=none; then
  ok "pin: kind=none removes the PIN after the current one"
else bad "pin remove"; cat "$S/o10"; fi
printf 'kind=none\n' | "$H" pin > "$S/o11" 2>&1; rc=$?
[ $rc = 2 ] && grep -q result=none "$S/o11" && ok "pin: nothing to remove without a PIN" || bad "pin remove twice (rc=$rc)"
printf 'kind=pin\nsecret=112233\n' | "$H" pin > "$S/o12" 2>&1
grep -q result=ok "$S/o12" && [ "$(stat -c %a "$S/pin.hash" 2>/dev/null)" = 600 ] \
  && ok "pin: a new PIN with none set needs no old one, pin.hash 0600" || bad "pin set after removal"

# 7. status, the lock screen's call at every session start, loads none of what only the other commands need
mods=$(python3 -I -X importtime "$H" status 2>&1 >/dev/null | awk -F'|' '/^import time:/ {gsub(/ /, "", $3); print $3}' \
  | grep -xE 'hmac|re|secrets|string|subprocess' | tr '\n' ' ')
[ -z "$mods" ] && ok "status imports none of hmac, re, secrets, string, subprocess" || bad "status imports: $mods"
exit $fail

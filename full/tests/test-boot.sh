#!/bin/sh
# Offline tests for full mode's start order (docs/full-mode.md section 4a): the desktop service starts
# beside omarkable-storage instead of after it and waits for it in its own script before anything reads
# /home/omk; the stop order (desktop first, then the home) still holds; omarkable-boot-ok starts once the
# desktop is on the panel and acknowledges only while the session runs, within 310 s of the start; the
# resident app grid waits until the panel shows the desktop. Unit files are read as text, the scripts
# run against fake tools (a fake clock: each `sleep` moves /proc/uptime on instead of waiting).
# Run: sh full/tests/test-boot.sh   (OMK_REPO_UNDER_TEST=DIR tests another checkout)
set -u
here=$(cd "$(dirname "$0")" && pwd -P)
repo=${OMK_REPO_UNDER_TEST:-$(cd "$here/../.." && pwd -P)}
ov=$repo/full/overlay
sd=$ov/etc/systemd/system
session=$ov/usr/lib/omarkable/full/session
ready=$ov/usr/lib/omarkable/full/session-ready
bootok=$ov/usr/lib/omarkable/full/boot-ok
sinit=$repo/rootfs/bin/omarkable-session-init
work=$(mktemp -d "${TMPDIR:-/tmp}/omk-boot-test.XXXXXX") || exit 1
work=$(cd "$work" && pwd -P)
trap 'rm -rf "$work"' EXIT
pass=0; fail=0
ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && [ -f "$2" ] && sed 's/^/     | /' "$2" | tail -n 30; return 0; }
BASH_BIN=$(command -v bash)

# Values of KEY= in a unit file, one line, space separated (several lines of the key are joined).
ukey() { [ -f "$sd/$1" ] && sed -n "s/^$2=//p" "$sd/$1" | tr '\n' ' '; }
has() { case " $(ukey "$1" "$2") " in *" $3 "*) return 0 ;; esac; return 1; }
# First line number of a fixed string in a file (0 when absent).
lno() { n=$(grep -n -F -- "$2" "$1" 2>/dev/null | sed -n '1s/:.*//p'); echo "${n:-0}"; }

# ---- fake tools. The fake clock: $FAKE/cs holds centiseconds since the kernel started, the fake
# /proc/uptime is written from it; `sleep N` adds N and then runs the events whose time has come
# ($FAKE/events: "CENTISECONDS COMMAND" lines, each run once).
bin=$work/bin; mkdir -p "$bin"
cat > "$bin/sleep" <<'EOF'
#!/bin/sh
echo "$1" >> "$FAKE/sleeps"
cs=$(cat "$FAKE/cs")
add=$(printf '%s\n' "$1" | awk '{ printf "%d", $1 * 100 + 0.5 }')
cs=$((cs + add)); echo "$cs" > "$FAKE/cs"
printf '%d.%02d 0.00\n' $((cs / 100)) $((cs % 100)) > "$FAKE/uptime"
if [ -f "$FAKE/events" ]; then
  while read -r at cmd; do
    [ -n "$at" ] || continue
    if [ "$cs" -ge "$at" ]; then sh -c "$cmd"; else echo "$at $cmd"; fi
  done < "$FAKE/events" > "$FAKE/events.left"
  mv "$FAKE/events.left" "$FAKE/events"
fi
exit 0
EOF
cat > "$bin/systemctl" <<'EOF'
#!/bin/sh
echo "systemctl $*" >> "$FAKE/calls"
case "$*" in
  "is-active --quiet omarkable-session.service") [ -f "$FAKE/session-active" ] ;;
  "start omarkable-storage.service")
    # the storage start job: done after FAKE_STORAGE_TICKS real 0.1 s steps, or never (hang)
    n=0; while [ ! -f "$FAKE/storage-hangs" ] && [ "$n" -lt "${FAKE_STORAGE_TICKS:-3}" ]; do /bin/sleep 0.1; n=$((n + 1)); done
    while [ -f "$FAKE/storage-hangs" ]; do /bin/sleep 0.1; done
    echo "storage done" >> "$FAKE/calls"; exit 0 ;;
  *) exit 0 ;;
esac
EOF
cat > "$bin/ip" <<'EOF'
#!/bin/sh
[ -f "$FAKE/usb-up" ] && case "$*" in *usb0*) echo "3: usb0    inet 10.11.99.1/29 brd 10.11.99.7 scope global usb0" ;; esac
exit 0
EOF
cat > "$bin/ss" <<'EOF'
#!/bin/sh
[ -f "$FAKE/sshd-up" ] && echo "LISTEN 0 128 0.0.0.0:22 0.0.0.0:*"
exit 0
EOF
# A small timeout of our own (macOS has none): timeout [-k N] SECONDS COMMAND...
cat > "$bin/timeout" <<'EOF'
#!/bin/sh
[ "$1" = -k ] && shift 2
lim=$1; shift
"$@" &
p=$!
n=0
while kill -0 "$p" 2>/dev/null; do
  if [ "$n" -ge $((lim * 10)) ]; then kill "$p" 2>/dev/null; pkill -P "$p" 2>/dev/null; echo "timeout $lim" >> "$FAKE/calls"; exit 124; fi
  /bin/sleep 0.1; n=$((n + 1))
done
wait "$p"
EOF
chmod +x "$bin"/*

# A fresh fake tablet state at uptime $1 seconds.
FAKE=; export FAKE
fresh() {
  FAKE=$work/fake.$1.$$.$pass.$fail; rm -rf "$FAKE"; mkdir -p "$FAKE/run" "$FAKE/lib" "$FAKE/state/logs/user"
  echo "$(($1 * 100))" > "$FAKE/cs"; printf '%d.00 0.00\n' "$1" > "$FAKE/uptime"
  : > "$FAKE/calls"; : > "$FAKE/sleeps"
}

# ================================================================ unit wiring
# 1. The session no longer waits for the home in systemd: it starts beside omarkable-storage
if [ -f "$sd/omarkable-session.service" ] && ! has omarkable-session.service After omarkable-storage.service \
   && has omarkable-session.service Wants omarkable-storage.service \
   && ! grep -q -E '^(Requires|BindsTo|Requisite)=.*omarkable-storage' "$sd/omarkable-session.service"; then
  ok "session unit: starts beside omarkable-storage (no After=), still Wants= it, never Requires= or BindsTo= it"
else bad "session unit: After=[$(ukey omarkable-session.service After)] Wants=[$(ukey omarkable-session.service Wants)]"; fi

# 2. ... and storage keeps its own start point, its time limit and its stop step, without Before= the session
if ! has omarkable-storage.service Before omarkable-session.service && has omarkable-storage.service After local-fs.target \
   && [ "$(ukey omarkable-storage.service TimeoutStartSec)" = "150 " ] \
   && [ "$(ukey omarkable-storage.service ExecStart)" = "/usr/bin/omarkable-storage boot " ] \
   && [ "$(ukey omarkable-storage.service ExecStop)" = "/usr/bin/omarkable-storage shutdown " ]; then
  ok "storage unit: no Before= the session; After=local-fs.target, 150 s limit, boot and shutdown steps unchanged"
else bad "storage unit: Before=[$(ukey omarkable-storage.service Before)] After=[$(ukey omarkable-storage.service After)]"; fi

# 3. The stop order stays: desktop first, then the home. A target the session starts once it has the
#    home, After= storage and Before= the session; never in the boot transaction (no [Install]), so it
#    cannot make the session's start wait for storage again.
t=omarkable-session-home.target
if [ -f "$sd/$t" ] && has "$t" After omarkable-storage.service && has "$t" Before omarkable-session.service \
   && ! grep -q '^\[Install\]' "$sd/$t" && ! grep -q -E '^(Wants|Requires)=' "$sd/$t"; then
  ok "stop order: $t is After= storage and Before= the session, with no [Install] and no Wants="
else bad "stop order target $t"; fi

# 4. The start's ready point: a oneshot pulled in by the session that ends when the panel shows the
#    desktop; boot-ok is ordered after it (and still after multi-user.target, sshd and the USB gadget)
r=omarkable-session-ready.service
if [ -f "$sd/$r" ] && [ "$(ukey "$r" Type)" = "oneshot " ] && [ "$(ukey "$r" RemainAfterExit)" = "yes " ] \
   && has "$r" After omarkable-session.service && [ "$(ukey "$r" ExecStart)" = "/usr/lib/omarkable/full/session-ready " ] \
   && ! grep -q '^\[Install\]' "$sd/$r" && has omarkable-session.service Wants "$r"; then
  ok "ready point: $r (oneshot, After= the session, pulled in by its Wants=, not enabled on its own)"
else bad "ready unit $r"; fi
if has omarkable-boot-ok.service After "$r" && has omarkable-boot-ok.service After multi-user.target \
   && has omarkable-boot-ok.service After sshd.service && has omarkable-boot-ok.service After omarkable-usb-gadget.service \
   && [ "$(ukey omarkable-boot-ok.service ExecStart)" = "/usr/lib/omarkable/full/boot-ok " ]; then
  ok "boot-ok unit: After= the session's ready point, multi-user.target, sshd and the USB gadget"
else bad "boot-ok unit: After=[$(ukey omarkable-boot-ok.service After)]"; fi

# 5. A panel-ready mark left by a killed run never counts for the next one
if [ "$(ukey omarkable-session.service ExecStartPre)" = "-/usr/bin/rm -f /run/omarkable/panel-ready " ]; then
  ok "session unit: clears a stale /run/omarkable/panel-ready before the script runs"
else bad "session unit: ExecStartPre=[$(ukey omarkable-session.service ExecStartPre)]"; fi

# 5b. A stop is a clean end: the exit status the script's TERM trap gives is one the unit counts as
#     success, so `systemctl stop` leaves it inactive, not failed; a crash still restarts it
tl=$(grep -E "^trap '[^']*' INT TERM HUP\$" "$session" | head -n 1)
rc=0; sh -c "$tl"'; kill -TERM $$; sleep 5 & wait $!; exit 99' >/dev/null 2>&1 || rc=$?
if [ -n "$tl" ] && [ "$rc" != 99 ] && { [ "$rc" = 0 ] || has omarkable-session.service SuccessExitStatus "$rc"; } \
   && [ "$(ukey omarkable-session.service Restart)" = "on-failure " ]; then
  ok "session unit: a stop (the script's TERM trap exits $rc) ends inactive, not failed; a crash still restarts"
else bad "session unit: TERM trap [$tl] exits $rc, SuccessExitStatus=[$(ukey omarkable-session.service SuccessExitStatus)] Restart=[$(ukey omarkable-session.service Restart)]"; fi

# ================================================================ the session script's order
# 6. What needs no home runs while the home opens; everything that reads /home/omk comes after the wait
s_seatd=$(lno "$session" '/usr/bin/seatd -g seat')
# the calls themselves: lines that are exactly the function name
s_warm=$(grep -n -x 'warm_start' "$session" 2>/dev/null | sed -n '1s/:.*//p'); s_warm=${s_warm:-0}
s_wait=$(grep -n -x 'wait_home' "$session" 2>/dev/null | sed -n '1s/:.*//p'); s_wait=${s_wait:-0}
s_ens=$(lno "$session" '/usr/bin/omarkable-storage ensure-home'); s_tgt=$(lno "$session" 'start omarkable-session-home.target')
s_conf=$(lno "$session" '"$SESSION_CONF_GEN" > /etc/omarkable/session.conf.new'); s_rend=$(lno "$session" 'renderer=$(/usr/local/bin/omarkable-gpu renderer')
s_sway=$(lno "$session" '$dbus /usr/bin/sway')
echo "seatd=$s_seatd warm=$s_warm wait=$s_wait ensure=$s_ens target=$s_tgt conf=$s_conf renderer=$s_rend sway=$s_sway" > "$work/o6"
if [ "$s_seatd" -gt 0 ] && [ "$s_warm" -gt 0 ] && [ "$s_wait" -gt "$s_seatd" ] && [ "$s_wait" -gt "$s_warm" ] \
   && [ "$s_ens" -gt "$s_wait" ] && [ "$s_tgt" -gt "$s_ens" ] && [ "$s_conf" -gt "$s_wait" ] && [ "$s_rend" -gt "$s_wait" ] \
   && [ "$s_sway" -gt "$s_conf" ] && [ "$s_sway" -gt "$s_tgt" ] && grep -q -- '--no-block start omarkable-session-home.target' "$session"; then
  ok "session script: seatd and the cache warm-up before the home wait; ensure-home, the stop-order target, session.conf, the renderer and sway after it"
else bad "session script order" "$work/o6"; fi

# 6b. omarkable-storage binds the large apps in the same step as the home (full/lib/data-apps.txt,
#     docs/storage.md section 11), so only what starts after the home wait may run them: no system unit
#     that starts beside the session (not After= storage or the session's home target) runs a program
#     from that list, and the warm-up before the wait reads none of them (it would read the slot's empty
#     mount points).
dlist=$repo/full/lib/data-apps.txt
sed 's/#.*//' "$dlist" 2>/dev/null | awk 'NF >= 2 { print $1 }' > "$work/dpaths"
: > "$work/o6b"
for u in "$sd"/*.service "$repo"/apps/*/config/*.service "$repo"/rootfs/systemd/*.service; do
  [ -f "$u" ] || continue
  case " $(sed -n 's/^After=//p' "$u" | tr '\n' ' ') " in *omarkable-storage.service*|*omarkable-session-home.target*) continue ;; esac
  grep -E '^Exec[A-Za-z]*=' "$u" | grep -F -f "$work/dpaths" | sed "s|^|$(basename "$u") starts before the apps are bound: |" >> "$work/o6b"
done
sed -n '/^warm_list()/,/^}/p' "$session" | grep -F -f "$work/dpaths" | sed 's/^/warm-up reads a bound app: /' >> "$work/o6b"
if [ -s "$work/dpaths" ] && [ ! -s "$work/o6b" ]; then
  ok "apps on the data partition: nothing that starts before the home wait (system units, the warm-up) runs or reads one"
else bad "apps on the data partition used before their binds" "$work/o6b"; fi

# 7. The home wait: joins omarkable-storage's start job and returns when it is done; a hanging job is
#    left after the script's own limit (which covers the unit's 150 s), and the session goes on to
#    ensure-home's temporary home
fn=$(sed -n '/^wait_home() {/,/^}/p' "$session")
hw=$(sed -n 's/^HOME_WAIT=\([0-9][0-9]*\)$/\1/p' "$session")
if [ -n "$fn" ] && [ -n "$hw" ] && [ "$hw" -ge 150 ] && [ "$hw" -le 200 ]; then
  run_wait() {   # limit in seconds
    PATH="$bin:$PATH" LOGS=$FAKE HOME_WAIT=$1 sh -c "log() { echo \"\$*\" >> \"\$FAKE/log\"; }
$fn
wait_home" > "$FAKE/out" 2>&1
  }
  fresh 4; run_wait 5; rc=$?
  if [ $rc = 0 ] && grep -q '^storage done' "$FAKE/calls" && ! grep -q 'did not finish' "$FAKE/log" 2>/dev/null; then ok "home wait: returns once omarkable-storage's start job is done"
  else bad "home wait, normal (rc=$rc)" "$FAKE/calls"; fi
  fresh 4; : > "$FAKE/storage-hangs"; t0=$(date +%s); run_wait 1; rc=$?; t1=$(date +%s); rm -f "$FAKE/storage-hangs"
  if [ $rc = 0 ] && [ $((t1 - t0)) -le 4 ] && grep -q 'did not finish' "$FAKE/log"; then ok "home wait: a hanging storage start is left after the limit ($hw s on the tablet), logged"
  else bad "home wait, hanging (rc=$rc, $((t1 - t0)) s)" "$FAKE/log"; fi
else bad "home wait: no wait_home() or HOME_WAIT outside 150..200 s (HOME_WAIT=$hw)"; fi

# 8. The warm-up never delays anything: low priority, a time limit, never waited for, killed with the
#    session, and OMK_BOOT_WARM=0 in state/session.conf turns it off
fw=$(sed -n '/^warm_start() {/,/^}/p' "$session")
if printf '%s\n' "$fw" | grep -q 'OMK_BOOT_WARM:-1}" = 0' && printf '%s\n' "$fw" | grep -q 'nice -n 19 ionice -c 3' \
   && printf '%s\n' "$fw" | grep -q 'timeout -k' && printf '%s\n' "$fw" | grep -q ') &$' \
   && grep -q 'for p in $PANEL_PID $SWAY_PID $SEATD_PID $WARM_PID' "$session"; then
  ok "cache warm-up: nice 19 and idle I/O, a time limit, in the background, ended with the session, OMK_BOOT_WARM=0 turns it off"
else bad "cache warm-up"; fi

# ================================================================ the ready point (session-ready)
# 9. session-ready returns once the panel is ready, and gives up 310 s after the start (never 0 without
#    the mark)
if [ -f "$ready" ]; then
  sed -e "s#/run/omarkable/panel-ready#\$FAKE/run/panel-ready#g" -e "s#/proc/uptime#\$FAKE/uptime#g" "$ready" > "$work/session-ready"
  fresh 9; echo "1050 touch $FAKE/run/panel-ready" > "$FAKE/events"
  PATH="$bin:$PATH" sh "$work/session-ready" > "$FAKE/out" 2>&1; rc=$?
  if [ $rc = 0 ] && [ "$(cat "$FAKE/cs")" -ge 1050 ] && [ "$(cat "$FAKE/cs")" -le 1100 ]; then ok "session-ready: done when the panel is ready (polled every 0.2 s or less)"
  else bad "session-ready with a ready panel (rc=$rc, cs=$(cat "$FAKE/cs"))" "$FAKE/out"; fi
  fresh 300
  PATH="$bin:$PATH" timeout 10 sh "$work/session-ready" > "$FAKE/out" 2>&1; rc=$?
  if [ $rc = 1 ] && [ "$(cat "$FAKE/cs")" -ge 31000 ] && [ "$(cat "$FAKE/cs")" -le 31100 ]; then ok "session-ready: gives up at 310 s of uptime without the panel (exit 1)"
  else bad "session-ready without a panel (rc=$rc, cs=$(cat "$FAKE/cs"))" "$FAKE/out"; fi
else bad "session-ready: missing $ready"; fi

# ================================================================ boot-ok
# 10. The acknowledgement: only with the panel ready AND the desktop service running (plus the slot,
#     the USB address and sshd as before); within 310 s of the start, however late it started
sed -e "s#/usr/lib/omarkable/full/#\$FAKE/lib/#g" -e "s#/run/omarkable#\$FAKE/run#g" -e "s#/proc/uptime#\$FAKE/uptime#g" "$bootok" > "$work/boot-ok"
fake_slot() {
  printf 'omarkable_slot=b\nstock_slot=a\n' > "$FAKE/lib/stock-pin.env"
  cat > "$FAKE/lib/omk-slot.sh" <<'EOF'
omk_root_part() { echo b; }
omk_ack_boot() { echo "ACK" >> "$FAKE/calls"; return 0; }
EOF
}
run_bootok() { PATH="$bin:$PATH" timeout 20 sh "$work/boot-ok" > "$FAKE/out" 2>&1; }
fresh 17; fake_slot; : > "$FAKE/usb-up"; : > "$FAKE/sshd-up"; : > "$FAKE/session-active"; : > "$FAKE/run/panel-ready"
run_bootok; rc=$?
if [ $rc = 0 ] && grep -q '^ACK' "$FAKE/calls" && [ -e "$FAKE/run/boot-ok" ]; then ok "boot-ok: acknowledges a start with the panel ready and the session running"
else bad "boot-ok, good start (rc=$rc)" "$FAKE/out"; fi
fresh 290; fake_slot; : > "$FAKE/usb-up"; : > "$FAKE/sshd-up"; : > "$FAKE/run/panel-ready"
run_bootok; rc=$?
if [ $rc = 1 ] && ! grep -q '^ACK' "$FAKE/calls" && [ ! -e "$FAKE/run/boot-ok" ]; then ok "boot-ok: a panel-ready mark without a running session is never acknowledged"
else bad "boot-ok, session not running (rc=$rc)" "$FAKE/out"; fi
fresh 290; fake_slot; : > "$FAKE/usb-up"; : > "$FAKE/sshd-up"; : > "$FAKE/session-active"
run_bootok; rc=$?
if [ $rc = 1 ] && ! grep -q '^ACK' "$FAKE/calls"; then ok "boot-ok: a running session without the panel ready is never acknowledged"
else bad "boot-ok, panel not ready (rc=$rc)" "$FAKE/out"; fi
fresh 295; fake_slot; : > "$FAKE/sshd-up"; : > "$FAKE/session-active"; : > "$FAKE/run/panel-ready"
run_bootok; rc=$?
if [ $rc = 1 ] && ! grep -q '^ACK' "$FAKE/calls" && [ "$(cat "$FAKE/cs")" -ge 31000 ] && [ "$(cat "$FAKE/cs")" -le 31200 ]; then
  ok "boot-ok: without 10.11.99.1 on USB it gives up at 310 s of uptime"
else bad "boot-ok, no USB address (rc=$rc, cs=$(cat "$FAKE/cs"))" "$FAKE/out"; fi
fresh 300; fake_slot; : > "$FAKE/usb-up"; : > "$FAKE/sshd-up"; : > "$FAKE/session-active"; echo "30550 touch $FAKE/run/panel-ready" > "$FAKE/events"
run_bootok; rc=$?
if [ $rc = 0 ] && grep -q '^ACK' "$FAKE/calls" && [ "$(cat "$FAKE/cs")" -le 30700 ]; then ok "boot-ok: a panel ready at 305.5 s is acknowledged within about a second (polls every second)"
else bad "boot-ok, late but in time (rc=$rc, cs=$(cat "$FAKE/cs"))" "$FAKE/out"; fi
fresh 400; fake_slot; : > "$FAKE/usb-up"; : > "$FAKE/sshd-up"
run_bootok; rc=$?
if [ $rc = 1 ] && ! grep -q '^ACK' "$FAKE/calls" && [ "$(cat "$FAKE/cs")" -le 40100 ]; then ok "boot-ok: started after 310 s (a late ready point) it checks once and does not wait 5 more minutes"
else bad "boot-ok, started late (rc=$rc, cs=$(cat "$FAKE/cs"))" "$FAKE/out"; fi

# ================================================================ the resident grid
# 11. Full mode: omarkable-session-init starts the resident grid only after the panel shows the desktop
#     plus the bar's time; light mode keeps its 3 s
sbin=$work/sbin; mkdir -p "$sbin"
cat > "$sbin/swaymsg" <<'EOF'
#!/bin/sh
[ -f "$FAKE/sway-alive" ]
EOF
cat > "$sbin/omarkable-grid" <<'EOF'
#!/bin/sh
echo "grid ready=$([ -e "$FAKE/run/panel-ready" ] && echo yes || echo no) cs=$(cat "$FAKE/cs")" >> "$FAKE/calls"
rm -f "$FAKE/sway-alive"
exit 0
EOF
cat > "$sbin/omarkable-display" <<'EOF'
#!/bin/sh
while [ -f "$FAKE/sway-alive" ]; do /bin/sleep 0.05; done
exit 0
EOF
chmod +x "$sbin"/*
run_init() {   # env assignments for the run
  : > "$FAKE/sway-alive"
  env PATH="$sbin:$bin:$PATH" OMK_STATE_DIR="$FAKE/state" OMK_PANEL_READY="$FAKE/run/panel-ready" "$@" \
    timeout 20 "$BASH_BIN" "$sinit" > "$FAKE/out" 2>&1
}
fresh 12; echo "1600 touch $FAKE/run/panel-ready" > "$FAKE/events"
run_init OMK_FULL_MODE=1; rc=$?
g=$(sed -n 's/^grid ready=\([a-z]*\) cs=\([0-9]*\)$/\1 \2/p' "$FAKE/calls" | sed -n '1p')
if [ $rc = 0 ] && [ "${g%% *}" = yes ] && [ "${g##* }" -ge 2400 ] && ! grep -qx 3 "$FAKE/sleeps"; then
  ok "session-init (full mode): the resident grid starts 8 s after the panel is ready, not 3 s after sway"
else bad "session-init full mode (rc=$rc, grid: ${g:-not started})" "$FAKE/sleeps"; fi
fresh 12
run_init; rc=$?
g=$(sed -n 's/^grid ready=\([a-z]*\) cs=\([0-9]*\)$/\1 \2/p' "$FAKE/calls" | sed -n '1p')
if [ $rc = 0 ] && [ -n "$g" ] && grep -qx 3 "$FAKE/sleeps" && ! grep -qx 0.5 "$FAKE/sleeps"; then ok "session-init (light mode): the grid after 3 s, no wait for a panel mark"
else bad "session-init light mode (rc=$rc, grid: ${g:-not started})" "$FAKE/sleeps"; fi

# ================================================================ logins as the session user
# 12. An SSH login (or runuser, su) as omk opens a logind session: without linger, logind mounts a fresh
#     tmpfs over /run/user/1000 (hiding sway's, Wayland's and the shell's sockets) and removes the
#     directory when the last such session ends (the desktop itself holds none), which broke the live
#     desktop on the tablet (2026-12-26). The fix: the session user lingers, and the desktop starts on
#     logind's own runtime dir, so no login mounts over it and no logout removes it.
u=omarkable-session.service
if has "$u" Wants user-runtime-dir@1000.service && has "$u" After user-runtime-dir@1000.service; then
  ok "session unit: Wants= and After= user-runtime-dir@1000.service (the desktop's sockets go into logind's runtime dir)"
else bad "session unit: Wants=[$(ukey "$u" Wants)] After=[$(ukey "$u" After)]"; fi
# 12b. The script makes the session user linger (a flag file, so later starts make no call), before
#      the runtime dir is prepared and seatd or sway open a socket in it; a failing loginctl never
#      ends the desktop.
s_ling=$(grep -n -x 'linger_user' "$session" 2>/dev/null | sed -n '1s/:.*//p'); s_ling=${s_ling:-0}
s_rund=$(lno "$session" 'mkdir -p "$RUNDIR"')
fn=$(sed -n '/^linger_user() {/,/^}/p' "$session")
cat > "$bin/loginctl" <<'EOF'
#!/bin/sh
echo "loginctl $*" >> "$FAKE/calls"
[ -f "$FAKE/loginctl-fails" ] && exit 1
[ "$1" = enable-linger ] && : > "$FAKE/linger/$2"
exit 0
EOF
chmod +x "$bin/loginctl"
run_linger() {
  PATH="$bin:/usr/bin:/bin" "$BASH_BIN" -c "set -u; OMK_USER=omk; LOGS=\$FAKE; LINGER_DIR=\$FAKE/linger
log() { echo \"log: \$*\" >> \"\$FAKE/calls\"; }
$fn
linger_user; echo \"rc=\$?\" >> \"\$FAKE/calls\"" > "$FAKE/out" 2>&1
}
fresh 5; mkdir -p "$FAKE/linger"; run_linger
c1=$(grep -c '^loginctl enable-linger omk$' "$FAKE/calls"); f1=$([ -e "$FAKE/linger/omk" ] && echo yes || echo no)
cp "$FAKE/calls" "$work/o12b"
run_linger; c2=$(grep -c '^loginctl ' "$FAKE/calls")
fresh 5; mkdir -p "$FAKE/linger"; : > "$FAKE/loginctl-fails"; run_linger
c3=$(grep -c '^rc=0$' "$FAKE/calls"); w3=$(grep -c '^log: warning' "$FAKE/calls")
echo "linger=$s_ling rundir=$s_rund first=$c1 flag=$f1 second=$c2 fails: rc0=$c3 warning=$w3" >> "$work/o12b"
if [ -n "$fn" ] && [ "$s_ling" -gt 0 ] && [ "$s_ling" -lt "$s_rund" ] && [ "$c1" = 1 ] && [ "$f1" = yes ] && [ "$c2" = 1 ] \
   && [ "$c3" = 1 ] && [ "$w3" = 1 ] && grep -q '^LINGER_DIR=/var/lib/systemd/linger$' "$session"; then
  ok "session script: enable-linger for the session user once (none with the flag set), before the runtime dir and seatd; a failure only warns"
else bad "session script: linger" "$work/o12b"; fi
# 12c. The lingering user manager's services run in /home/omk (dbus-broker, measured on the tablet): it
#      starts after the home is open and stops before omarkable-storage unmounts it.
d=$sd/user@1000.service.d/10-omarkable.conf
if [ -f "$d" ] && sed -n 's/^After=//p' "$d" | tr ' ' '\n' | grep -qx omarkable-storage.service \
   && ! grep -q -E '^(Requires|BindsTo|Wants)=' "$d"; then
  ok "user@1000 drop-in: After=omarkable-storage.service (starts on the opened home, stops before it closes)"
else bad "user@1000 drop-in missing or without After=omarkable-storage.service" "$d"; fi

# 12d. The panel bridge's own wake lock "omarkable-panel": a bridge the teardown KILLs (its engine shutdown
#      took longer than the 2 s), or one that died, cannot drop it, and the lock left kept full mode's
#      auto-sleep from ever firing (2026-12-26, bridge 0.4.1). teardown() releases it after the KILL; the
#      unit releases it after every stop, also when the script itself was killed and ran no teardown.
fn=$(sed -n '/^teardown() {/,/^}/p' "$session")
fresh 6; mkdir -p "$FAKE/sys/power"; : > "$FAKE/sys/power/wake_unlock"
fn_t=$(printf '%s\n' "$fn" | sed "s|/sys/power/|$FAKE/sys/power/|g")
PATH="$bin:$PATH" sh -c "kill() { echo \"kill \$*\" >> \"\$FAKE/calls\"; }
log() { echo \"log: \$*\" >> \"\$FAKE/calls\"; }
rm() { echo \"rm \$*\" >> \"\$FAKE/calls\"; }
end_desktop_sessions() { echo \"end_desktop_sessions \$*\" >> \"\$FAKE/calls\"; }
PANEL_PID=101 SWAY_PID=102 SEATD_PID=103 WARM_PID=104
$fn_t
teardown" > "$FAKE/out" 2>&1
t_kill=$(printf '%s\n' "$fn" | grep -n -F 'kill -KILL' | sed -n '1s/:.*//p'); t_kill=${t_kill:-0}
t_unl=$(printf '%s\n' "$fn" | grep -n -F 'echo omarkable-panel > /sys/power/wake_unlock' | sed -n '1s/:.*//p'); t_unl=${t_unl:-0}
{ echo "kill line=$t_kill unlock line=$t_unl wake_unlock=[$(cat "$FAKE/sys/power/wake_unlock")]"
  echo "ExecStopPost=[$(ukey omarkable-session.service ExecStopPost)]"; cat "$FAKE/calls" "$FAKE/out"; } > "$work/o12d"
if [ -n "$fn" ] && grep -q '^kill -KILL 101$' "$FAKE/calls" && [ "$(cat "$FAKE/sys/power/wake_unlock")" = omarkable-panel ] \
   && [ "$t_kill" -gt 0 ] && [ "$t_unl" -gt "$t_kill" ] \
   && grep -q -x -F "ExecStopPost=-/usr/bin/sh -c 'echo omarkable-panel > /sys/power/wake_unlock 2>/dev/null || true'" "$sd/omarkable-session.service"; then
  ok "session teardown: the bridge's wake lock released after the KILL; the unit releases it after every stop (ExecStopPost)"
else bad "session teardown: the bridge's wake lock" "$work/o12d"; fi

# ================================================================ syntax and lint
okk=1; : > "$work/o12"
for f in "$session" "$ready" "$bootok"; do
  [ -f "$f" ] || { echo "missing $f" >> "$work/o12"; okk=0; continue; }
  sh -n "$f" >> "$work/o12" 2>&1 || okk=0
done
"$BASH_BIN" -n "$sinit" >> "$work/o12" 2>&1 || okk=0
if command -v shellcheck >/dev/null 2>&1; then
  shellcheck -S warning -s sh "$session" "$ready" "$bootok" >> "$work/o12" 2>&1 || okk=0
  shellcheck -S warning -s bash "$sinit" >> "$work/o12" 2>&1 || okk=0
fi
if [ "$okk" = 1 ]; then ok "syntax and shellcheck: session, session-ready, boot-ok, omarkable-session-init"; else bad "syntax or shellcheck" "$work/o12"; fi

# ================================================================ the session's bus and environment
# 13. The desktop runs on the user's own D-Bus bus (the lingering user manager's dbus-broker at
#     $RUNDIR/bus), never a private dbus-run-session bus, on which Secret Service calls hung about 17 s
#     and failed (gnome-keyring lives on the user bus); dbus-run-session only when the user bus never
#     comes. And the session's environment reaches the user manager before the shell starts (upstream's
#     autostart: dbus-update-activation-environment --systemd --all), so what it starts finds the desktop.
blk=$(sed -n '/^bus=; dbus=$/,/^fi$/p' "$session")
fresh 13
# a short folder: a Unix socket's path has room for about 100 bytes
rd=$(mktemp -d /tmp/omkbus.XXXXXX)
printf '#!/bin/sh\necho "sleep $*" >> "%s/calls"\n' "$FAKE" > "$bin/sleep"; chmod +x "$bin/sleep"
python3 -c 'import socket, sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$rd/bus"
r1=$(PATH="$bin:$PATH" RUNDIR="$rd" sh -c "log() { :; }; $blk"'
echo "bus=[$bus] dbus=[$dbus]"' 2>&1 | sed "s|$rd|RUNDIR|")
rm -f "$rd/bus" "$FAKE/calls"
r2=$(PATH="$bin:$PATH" RUNDIR="$rd" sh -c "log() { :; }; $blk"'
echo "bus=[$bus] dbus=[$dbus]"' 2>&1)
waits=$(grep -c '^sleep ' "$FAKE/calls" 2>/dev/null)
rm -f "$bin/sleep"; rm -rf "$rd"
launch=$(sed -n '/^XDG_SESSION_TYPE=wayland /,/\/usr\/bin\/sway >>/p' "$session")
echo "with the user bus: $r1 | without: $r2 (waits $waits) | launch: $launch" > "$work/o13"
if [ -n "$blk" ] && [ "$r1" = "bus=[DBUS_SESSION_BUS_ADDRESS=unix:path=RUNDIR/bus] dbus=[]" ] &&
   case $r2 in "bus=[] dbus=[/usr/bin/dbus-run-session --]"|"bus=[] dbus=[]") true ;; *) false ;; esac &&
   [ "$waits" = 150 ] && printf '%s\n' "$launch" | grep -q 'OMARCHY_PATH=/usr/share/omarchy \$bus' &&
   printf '%s\n' "$launch" | grep -q '\$dbus /usr/bin/sway'; then
  ok "session script: sway on the user bus (DBUS_SESSION_BUS_ADDRESS=unix:path=\$RUNDIR/bus); dbus-run-session only when no user bus came within 15 s"
else bad "session script: the session bus" "$work/o13"; fi
bar=$repo/rootfs/bin/omarkable-bar
fn=$(sed -n '/^import_env() {/,/^}/p' "$bar")
sup=$(sed -n '/^supervise() {/,/^}/p' "$bar")
mkdir -p "$work/ie1" "$work/ie2"
printf '#!/bin/sh\necho "dbus-update-activation-environment $*" >> "%s/calls"\n' "$work/ie1" > "$work/ie1/dbus-update-activation-environment"
printf '#!/bin/sh\necho "systemctl $*" >> "%s/calls"\n' "$work/ie2" > "$work/ie2/systemctl"
for d in ie1 ie2; do printf '#!/bin/sh\nshift; exec "$@"\n' > "$work/$d/timeout"; chmod +x "$work/$d"/*; done
env -i PATH="$work/ie1:/usr/bin:/bin" WAYLAND_DISPLAY=wayland-1 SWAYSOCK=/run/s bash -c "log() { :; }; $fn
import_env"
env -i PATH="$work/ie2:/usr/bin:/bin" WAYLAND_DISPLAY=wayland-1 SWAYSOCK=/run/s bash -c "log() { :; }; $fn
import_env"
c1=$(cat "$work/ie1/calls" 2>/dev/null); c2=$(cat "$work/ie2/calls" 2>/dev/null)
s_imp=$(printf '%s\n' "$sup" | grep -n 'import_env' | sed -n '1s/:.*//p'); s_out=$(printf '%s\n' "$sup" | grep -n 'wait_output' | sed -n '1s/:.*//p')
s_bar=$(printf '%s\n' "$sup" | grep -n 'run_bar' | sed -n '1s/:.*//p')
echo "upstream's way: [$c1] fallback: [$c2] supervise: import=$s_imp output=$s_out bar=$s_bar" > "$work/o13b"
if [ "$c1" = "dbus-update-activation-environment --systemd --all" ] &&
   [ "$c2" = "systemctl --user import-environment WAYLAND_DISPLAY SWAYSOCK XDG_CURRENT_DESKTOP XDG_SESSION_TYPE" ] &&
   [ -n "$s_imp" ] && [ -n "$s_bar" ] && [ "$s_imp" -lt "$s_out" ] && [ "$s_imp" -lt "$s_bar" ]; then
  ok "omarkable-bar: the session's environment (WAYLAND_DISPLAY, SWAYSOCK, ...) goes to the user manager before the shell starts, upstream's way first"
else bad "omarkable-bar: session environment for the user manager" "$work/o13b"; fi

# ================================================================ the desktop's logind session (polkit)
# 14. polkit finds an authentication agent by logind session: Omarchy Shell's agent (Quickshell's
#     PolkitAgent) registers for its own process's session, and with sway started by setpriv in this
#     system unit there was none ("failed to create subject for listener: No session for pid"), so every
#     pkexec in the desktop (Tailscale's "Authorize operator") failed with "Error creating textual
#     authentication agent" (tablet, 2026-12-28). sway now runs in a session of its own, opened through
#     PAM by runuser (type wayland, class user, no seat), with the same environment as before.
fl=$work/fl; mkdir -p "$fl"
cat > "$fl/runuser" <<'EOF'
#!/bin/sh
{ echo "TYPE=${XDG_SESSION_TYPE:-} CLASS=${XDG_SESSION_CLASS:-} SEAT=${XDG_SEAT:-} VTNR=${XDG_VTNR:-}"; printf '%s\n' "$@"; } > "$FAKE/runuser"
EOF
chmod +x "$fl/runuser"
fresh 14
launch=$(sed -n '/^XDG_SESSION_TYPE=wayland /,/\/usr\/bin\/sway >>/p' "$session")
launch_t=$(printf '%s\n' "$launch" | sed -e "s|/usr/bin/runuser|$fl/runuser|" -e 's|>> "$LOGS/sway.log" 2>&1 &|> "$FAKE/sway.out" 2>\&1|')
env -i PATH="$PATH" FAKE="$FAKE" sh -c "OMK_USER=omk RUNDIR=/run/user/1000 lang=C.UTF-8 PATH_USER=/usr/bin bus= dbus= renderer=pixman render_dev= LOGS=\$FAKE
$launch_t" > "$FAKE/out" 2>&1
a1=$(sed -n 1p "$FAKE/runuser" 2>/dev/null); a2=$(sed -n '2,5p' "$FAKE/runuser" 2>/dev/null | tr '\n' ' ')
{ echo "launch: $launch"; echo "runuser env: $a1"; echo "argv: $a2"; cat "$FAKE/runuser" "$FAKE/out" 2>/dev/null; } > "$work/o14"
if [ -n "$launch" ] && [ "$a1" = "TYPE=wayland CLASS=user SEAT= VTNR=" ] && [ "$a2" = "-u omk -- /usr/bin/env " ] \
   && [ "$(tail -n 1 "$FAKE/runuser")" = /usr/bin/sway ] && grep -q -x 'XDG_SESSION_TYPE=wayland' "$FAKE/runuser" \
   && grep -q -x 'OMARCHY_PATH=/usr/share/omarchy' "$FAKE/runuser" && grep -q -x 'LIBSEAT_BACKEND=seatd' "$FAKE/runuser" \
   && ! grep -q -E '^/usr/bin/setpriv' "$session"; then
  ok "session script: sway in a logind session of its own (runuser through PAM: type wayland, class user, no seat), the same environment inside"
else bad "session script: sway's logind session" "$work/o14"; fi

# 14b. The session's processes live in its scope, outside the unit's cgroup, so the teardown ends the
#      session itself (TERM with the processes, KILL what is left), and only the desktop's: the session
#      user's wayland sessions, never an SSH login (tty), the user manager or another user's session.
cat > "$fl/loginctl" <<'EOF'
#!/bin/sh
case "$1" in
  list-sessions) cat "$FAKE/sessions" ;;
  show-session) cat "$FAKE/type.$2" 2>/dev/null ;;
  *) echo "loginctl $*" >> "$FAKE/calls" ;;
esac
EOF
# (test 13 removed the fake clock's sleep: a recording one here)
printf '#!/bin/sh\necho "$1" >> "$FAKE/sleeps"\n' > "$fl/sleep"
chmod +x "$fl/loginctl" "$fl/sleep"
fn_s=$(sed -n '/^desktop_sessions() {/,/^}/p; /^end_desktop_sessions() {/,/^}/p; /^end_leftover_desktop() {/,/^}/p' "$session")
fn=$(sed -n '/^teardown() {/,/^}/p' "$session")
fake_sessions() {
  printf '%s\n' "2 1000 omk - 1163 manager - no -" "7 1000 omk - 500 user - no -" "9 1000 omk - 600 user pts/0 no -" \
    "5 0 root - 700 user - no -" > "$FAKE/sessions"
  echo manager > "$FAKE/type.2"; echo wayland > "$FAKE/type.7"; echo tty > "$FAKE/type.9"; echo wayland > "$FAKE/type.5"
}
fresh 15; fake_sessions; mkdir -p "$FAKE/sys/power"
fn_t=$(printf '%s\n' "$fn" | sed "s|/sys/power/|$FAKE/sys/power/|g")
PATH="$fl:$bin:$PATH" sh -c "kill() { echo \"kill \$*\" >> \"\$FAKE/calls\"; }
log() { echo \"log: \$*\" >> \"\$FAKE/calls\"; }
rm() { :; }
OMK_UID=1000 PANEL_PID=101 SWAY_PID=102 SEATD_PID=103 WARM_PID=104
$fn_s
$fn_t
teardown" > "$FAKE/out" 2>&1
grep -E '^(kill -(TERM|KILL)|loginctl)' "$FAKE/calls" | tr '\n' '|' > "$work/o14b.seq"
{ cat "$work/o14b.seq"; echo; cat "$FAKE/out"; } > "$work/o14b"
exp='kill -TERM 101|kill -TERM 102|kill -TERM 103|kill -TERM 104|loginctl terminate-session 7|kill -KILL 101|kill -KILL 102|kill -KILL 103|loginctl kill-session --signal=KILL 7|'
if [ -n "$fn_s" ] && [ "$(cat "$work/o14b.seq")" = "$exp" ]; then
  ok "session teardown: ends the desktop's logind session (terminate, then KILL what is left), never an SSH login, the user manager or root's"
else bad "session teardown: the desktop's logind session" "$work/o14b"; fi

# 14c. A session left by a run that was killed (no teardown) is ended by the unit's ExecStopPost and at the
#      next start before seatd and sway; with none left, no call and no wait.
fresh 16; fake_sessions
PATH="$fl:$bin:$PATH" sh -c "log() { echo \"log: \$*\" >> \"\$FAKE/calls\"; }
OMK_UID=1000
$fn_s
end_leftover_desktop" > "$FAKE/out" 2>&1
c1=$(grep -E '^loginctl' "$FAKE/calls" | tr '\n' '|'); w1=$(cat "$FAKE/sleeps")
fresh 17; printf '%s\n' "2 1000 omk - 1163 manager - no -" > "$FAKE/sessions"; echo manager > "$FAKE/type.2"
PATH="$fl:$bin:$PATH" sh -c "log() { echo \"log: \$*\" >> \"\$FAKE/calls\"; }
OMK_UID=1000
$fn_s
end_leftover_desktop" > "$FAKE/out" 2>&1
c2=$(cat "$FAKE/calls"); w2=$(cat "$FAKE/sleeps")
s_end=$(grep -n -x 'end_leftover_desktop' "$session" | sed -n '1s/:.*//p'); s_end=${s_end:-0}
s_seatd=$(lno "$session" '/usr/bin/seatd -g seat'); s_trap=$(lno "$session" 'trap teardown EXIT')
s_mode=$(lno "$session" 'if [ "${1:-}" = --end-desktop-sessions ]; then end_leftover_desktop; stop_portals; exit 0; fi')
echo "leftover: [$c1] sleeps [$w1] none: [$c2] sleeps [$w2] lines: start=$s_end seatd=$s_seatd mode=$s_mode trap=$s_trap" > "$work/o14c"
if [ "$c1" = "loginctl terminate-session 7|loginctl kill-session --signal=KILL 7|" ] && [ "$w1" = 2 ] && [ -z "$c2" ] && [ -z "$w2" ] \
   && [ "$s_end" -gt 0 ] && [ "$s_end" -lt "$s_seatd" ] && [ "$s_mode" -gt 0 ] && [ "$s_mode" -lt "$s_trap" ] \
   && grep -q -x -F 'ExecStopPost=-/usr/lib/omarkable/full/session --end-desktop-sessions' "$sd/omarkable-session.service"; then
  ok "session: a leftover desktop session ended by ExecStopPost (--end-desktop-sessions) and at the start before seatd; none left, no call"
else bad "session: leftover desktop sessions" "$work/o14c"; fi

# 14d. The portals in the lingering user manager: xdg-desktop-portal-gtk exits 1 when sway goes, so each
#      session restart left failed user units. The teardown stops them while sway still runs (before
#      any kill) and clears their failed state; every start (before sway) and ExecStopPost clear it too.
fresh 18; fake_sessions; mkdir -p "$FAKE/sys/power"
fn_p=$(sed -n '/^PORTAL_UNITS=/p; /^portal_manager_up() {/,/^}/p; /^stop_portals() {/,/^}/p; /^wait_gone() {/,/^}/p' "$session")
PATH="$fl:$bin:$PATH" sh -c "kill() { echo \"kill \$*\" >> \"\$FAKE/calls\"; }
log() { :; }
rm() { :; }
OMK_USER=omk OMK_UID=1000 PANEL_PID=101 SWAY_PID=102 SEATD_PID=103 WARM_PID=104
$fn_p
$fn_s
$fn_t
teardown" > "$FAKE/out" 2>&1
grep -E '^(kill -(TERM|KILL)|systemctl --user)' "$FAKE/calls" | sed -n '1,3p' | tr '\n' '|' > "$work/o14d.seq"
pu='xdg-desktop-portal-gtk.service xdg-desktop-portal-hyprland.service xdg-desktop-portal.service'
exp="systemctl --user -M omk@.host stop $pu|systemctl --user -M omk@.host reset-failed $pu|kill -TERM 101|"
s_sp=$(grep -n -x 'stop_portals' "$session" | sed -n '1s/:.*//p'); s_sp=${s_sp:-0}
s_sway=$(grep -n '^/usr/bin/runuser -u' "$session" | sed -n '1s/:.*//p'); s_sway=${s_sway:-0}
{ cat "$work/o14d.seq"; echo; echo "start line $s_sp, sway line $s_sway"; cat "$FAKE/out"; } > "$work/o14d"
if [ "$(cat "$work/o14d.seq")" = "$exp" ] && [ "$s_sp" -gt 0 ] && [ "$s_sp" -lt "$s_sway" ] && [ "$s_mode" -gt 0 ] \
   && ! grep -q 'xdg-desktop-portal' "$sd"/*.service; then
  ok "session: the user manager's portals stopped and their failed state cleared before sway goes, at every start and by ExecStopPost (upstream's units untouched)"
else bad "session: the portals at the session's end" "$work/o14d"; fi

# 14e. The teardown waits for the desktop to go, not a fixed 2 s: the whole stop is on every restart's
#      critical path (the home is unmounted only after this unit stops; 4.3 to 5.3 s of the restart on
#      v1.0.814, tablet 2026-12-29). Gone at once: no wait at all. Never gone: at most 2 s, then KILL.
fresh 19; printf '%s\n' "2 1000 omk - 1163 manager - no -" > "$FAKE/sessions"; echo manager > "$FAKE/type.2"
mkdir -p "$FAKE/sys/power"
PATH="$fl:$bin:$PATH" sh -c "kill() { case \$1 in -0) return 1 ;; esac; echo \"kill \$*\" >> \"\$FAKE/calls\"; }
log() { :; }
rm() { :; }
OMK_USER=omk OMK_UID=1000 PANEL_PID=101 SWAY_PID=102 SEATD_PID=103 WARM_PID=104
stop_portals() { :; }
$fn_s
$(sed -n '/^wait_gone() {/,/^}/p' "$session")
$fn_t
teardown" > "$FAKE/out" 2>&1
w1=$(tr '\n' ' ' < "$FAKE/sleeps"); k1=$(grep -c '^kill -KILL' "$FAKE/calls")
fresh 20; fake_sessions; mkdir -p "$FAKE/sys/power"
PATH="$fl:$bin:$PATH" sh -c "kill() { echo \"kill \$*\" >> \"\$FAKE/calls\"; }
log() { :; }
rm() { :; }
OMK_USER=omk OMK_UID=1000 PANEL_PID=101 SWAY_PID=102 SEATD_PID=103 WARM_PID=104
stop_portals() { :; }
$fn_s
$(sed -n '/^wait_gone() {/,/^}/p' "$session")
$fn_t
teardown" > "$FAKE/out2" 2>&1
w2=$(awk '{ t += $1 } END { printf "%.1f", t }' "$FAKE/sleeps"); k2=$(grep -c '^kill -KILL' "$FAKE/calls")
echo "gone at once: sleeps [$w1] KILLs $k1 | never gone: slept $w2 s, KILLs $k2" > "$work/o14e"
if [ -z "$w1" ] && [ "$k1" = 3 ] && [ "$w2" = 2.0 ] && [ "$k2" = 3 ]; then
  ok "session teardown: waits for the desktop to go (none when it is gone at once, at most 2 s), no fixed 2 s"
else bad "session teardown: the wait after TERM" "$work/o14e"; fi

# 14f. The portals: no `systemctl --user -M` while the system shuts down (systemd refuses its transient
#      unit, and each refused call cost 0.3 to 0.9 s of the restart) or while the user manager is not
#      running (at boot it starts after omarkable-storage: the call waited about 5 s for it, a fresh
#      manager has no failed units); a running manager outside a shutdown gets both calls as before.
sf=$work/sf; mkdir -p "$sf"
cat > "$sf/systemctl" <<'EOF'
#!/bin/sh
case "$1" in
  is-system-running) cat "$FAKE/sysstate"; exit 0 ;;
  is-active) [ -f "$FAKE/manager-up" ] ;;
  *) echo "systemctl $*" >> "$FAKE/calls" ;;
esac
EOF
chmod +x "$sf/systemctl"
fn_p=$(sed -n '/^PORTAL_UNITS=/p; /^portal_manager_up() {/,/^}/p; /^stop_portals() {/,/^}/p' "$session")
r14f=
for c in "stopping up" "running down" "running up" "starting down"; do
  fresh 21; echo "${c% *}" > "$FAKE/sysstate"; [ "${c#* }" = up ] && : > "$FAKE/manager-up"
  PATH="$sf:$fl:$bin:$PATH" sh -c "OMK_USER=omk OMK_UID=1000
$fn_p
stop_portals" > /dev/null 2>&1
  r14f="$r14f${c}=$(grep -c -- '--user -M omk@.host' "$FAKE/calls") "
done
echo "$r14f" > "$work/o14f"
if [ "$r14f" = "stopping up=0 running down=0 running up=2 starting down=0 " ]; then
  ok "session: the portals left alone while the system shuts down or the user manager is not up; stopped and cleared otherwise"
else bad "session: the portal calls at boot and shutdown" "$work/o14f"; fi

# 14g. The TERM trap runs at once: a stop that arrives while the main loop sleeps used to wait for that
#      sleep to end (a shell runs a trap only after its foreground child returns), up to 2 s per restart (the fake 2 s sleep lasts 30 s here, so a deferred trap cannot pass under load).
loop=$(sed -n '/^power_request() {$/,/^}$/p; /^watch_desktop() {$/,/^}$/p' "$session")
sl=$work/sl; mkdir -p "$sl"
printf '#!/bin/sh\n[ "$1" = 2 ] && { echo $$ >> "%s/pids"; exec /bin/sleep 30; }\nexec /bin/sleep "$@"\n' "$sl" > "$sl/sleep"; chmod +x "$sl/sleep"
/bin/sleep 30 & la=$!; /bin/sleep 30 & lb=$!; /bin/sleep 30 & lc=$!
PATH="$sl:$PATH" bash -c "trap 'echo trapped; exit 143' TERM
die() { echo died; exit 1; }; log() { :; }
PANEL_PID=$la SWAY_PID=$lb SEATD_PID=$lc
$loop
watch_desktop" > "$work/o14g" 2>&1 &
lp=$!
/bin/sleep 0.5; kill -TERM "$lp" 2>/dev/null
i=0; while [ "$i" -lt 25 ] && kill -0 "$lp" 2>/dev/null; do /bin/sleep 0.1; i=$((i + 1)); done
if kill -0 "$lp" 2>/dev/null; then g14="still running 2.5 s after TERM"; kill -KILL "$lp" 2>/dev/null; else g14="ended after $i polls"; fi
wait "$lp" 2>/dev/null
kill "$la" "$lb" "$lc" $(cat "$sl/pids" 2>/dev/null) 2>/dev/null
echo "$g14 | loop lines $(printf '%s\n' "$loop" | wc -l)" >> "$work/o14g"
if [ -n "$loop" ] && grep -q '^trapped' "$work/o14g" && [ "$g14" != "still running 2.5 s after TERM" ]; then
  ok "session: a stop during the main loop's 2 s sleep runs the teardown at once"
else bad "session: the TERM trap during the main loop" "$work/o14g"; fi

# ================================================================ the last frame at shutdown
# 16. Every way down ends with a blank panel (the owner, 2026-12-29: "long press / power off to clear screen
#     fully"): the bridge draws the panel white with one full refresh when it ends while the system goes down
#     (bridge/src/goodbye.h, tested in bridge/tests/test-goodbye.c), never on a session restart.
# 16a. The session asks for it.
if grep -q -- '--rotate "$OMK_ROTATE" --clear-at-shutdown' "$session"; then
  ok "session: the bridge clears the panel to white when the system goes down (--clear-at-shutdown)"
else bad "session: the bridge's --clear-at-shutdown"; fi

# 16b. The teardown gives a bridge drawing that white page up to 10 s before any KILL while the system goes
#      down (a KILL mid-refresh leaves a half-drawn panel while the tablet is off); a restart keeps 2 s.
pb=$work/pb; mkdir -p "$pb"
printf '#!/bin/sh\n[ "$1" = is-system-running ] && cat "$FAKE/state.sys"\nexit 0\n' > "$pb/systemctl"
printf '#!/bin/sh\necho "$1" >> "$FAKE/sleeps"\n' > "$pb/sleep"
printf '#!/bin/sh\ncase "$1" in list-sessions) : ;; *) echo "loginctl $*" >> "$FAKE/calls" ;; esac\n' > "$pb/loginctl"
chmod +x "$pb/systemctl" "$pb/sleep" "$pb/loginctl"
fn_w=$(sed -n '/^GONE_TICKS=/p; /^wait_gone() {/,/^}/p' "$session")
fn_td=$(sed -n '/^teardown() {/,/^}/p' "$session" | sed "s|/sys/power/|$work/pb-|g")
fn_ds=$(sed -n '/^desktop_sessions() {/,/^}/p; /^end_desktop_sessions() {/,/^}/p' "$session")
for st in stopping running; do
  fresh 16; echo "$st" > "$FAKE/state.sys"
  PATH="$pb:$PATH" sh -c "kill() { echo \"kill \$*\" >> \"\$FAKE/calls\"; return 0; }
log() { :; }
stop_portals() { :; }
rm() { :; }
OMK_UID=1000 PANEL_PID=101 SWAY_PID=102 SEATD_PID=103 WARM_PID=104
$fn_ds
$fn_w
$fn_td
teardown" > "$FAKE/out" 2>&1
  echo "$st: $(grep -c '^0.2$' "$FAKE/sleeps") polls, then $(grep -c '^kill -KILL' "$FAKE/calls") KILLs" >> "$work/o16b"
done
if [ -n "$fn_w" ] && grep -qx 'stopping: 50 polls, then 3 KILLs' "$work/o16b" && grep -qx 'running: 10 polls, then 3 KILLs' "$work/o16b"; then
  ok "session teardown: up to 10 s for the bridge's white page while the system goes down, 2 s on a restart"
else bad "session teardown: the wait for the bridge's white page at shutdown" "$work/o16b"; fi

# 16c. Settings > Power off ends sway, and with it the bridge (its compositor is gone), often before the
#      main loop sees runuser end: the power off request still counts, never a desktop restart instead.
fn_wd=$(sed -n '/^power_request() {$/,/^}$/p; /^watch_desktop() {$/,/^}$/p' "$session")
for req in poweroff none; do
  fresh 16; mkdir -p "$FAKE/state/requests"; [ "$req" = none ] || : > "$FAKE/state/requests/$req"
  printf '#!/bin/sh\necho "systemctl $*" >> "$FAKE/calls"\n' > "$pb/systemctl"; chmod +x "$pb/systemctl"
  rc=0
  PATH="$pb:$PATH" sh -c "kill() { [ \"\$2\" = 101 ] && return 1; return 0; }
wait() { return 7; }
die() { echo \"died: \$*\"; exit 1; }
log() { echo \"log: \$*\" >> \"\$FAKE/calls\"; }
sync() { :; }
STATE=\$FAKE/state PANEL_PID=101 SWAY_PID=102 SEATD_PID=103
$fn_wd
watch_desktop
echo fell through" > "$FAKE/out" 2>&1 || rc=$?
  { echo "== $req: exit $rc"; cat "$FAKE/out" "$FAKE/calls"; ls "$FAKE/state/requests"; } >> "$work/o16c"
  case $req in
    poweroff) [ "$rc" = 0 ] && grep -qx 'systemctl --no-block poweroff' "$FAKE/calls" && ! grep -q died "$FAKE/out" \
                && [ ! -e "$FAKE/state/requests/poweroff" ] && g16c_req=yes ;;
    none) [ "$rc" = 1 ] && grep -q 'died: panel bridge exited (7)' "$FAKE/out" && ! grep -q '^systemctl' "$FAKE/calls" \
            && g16c_none=yes ;;
  esac
done
if [ -n "$fn_wd" ] && [ "${g16c_req:-}" = yes ] && [ "${g16c_none:-}" = yes ]; then
  ok "session: a power off request counts when the bridge ends before sway (no restart instead); without one the desktop restarts"
else bad "session: the power off request when the bridge ends first" "$work/o16c"; fi

# 16d. The long press stays logind's power off (it works even when the desktop hangs); the short press is
#      the session's (sway binds it on the release: device/tests/test-display.py PowerOffClearsThePanel).
lg=$ov/etc/systemd/logind.conf.d/10-omarkable.conf
if grep -qx 'HandlePowerKey=ignore' "$lg" && grep -qx 'HandlePowerKeyLongPress=poweroff' "$lg"; then
  ok "logind: the power key's short press is the session's, the long press powers off"
else bad "logind: HandlePowerKey=ignore and HandlePowerKeyLongPress=poweroff" "$lg"; fi

printf '%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" = 0 ]

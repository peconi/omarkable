#!/usr/bin/env bash
# test-launchboost.sh: off-device check of the launch boost (rootfs/bin/omarkable-launchboost, docs/development.md,
# Launch boost) on a fake busfreq directory and a fake boot clock. Runs on the host (macOS or Linux; the service
# needs a bash 4 or newer, found below).
#   - the switch: off (no line, the default) takes no request; on, a request holds the bus (enable 0) and lets go
#     once its time is up; requests do not stack (the end is the latest, never a sum); one hold lasts at most 10 s,
#     then 2 s without a boost; a 0 someone else wrote is never taken over or put back
#   - a request or release split by a slice's timeout (bash's read -t hands back the part it read) still counts
#   - a sleep: release --sleep lets go and refuses boosts until awake (or 120 s); the boot clock running past the
#     end (a resume) lets go at once; a killed service's hold is put back by its stop (release)
#   - every launch path asks: the grid client (apps, Settings and its tabs; not palm, usbmode or sleep), the grid's
#     app start and its Settings tile, the uwsm-app shim, the omarchy-shell shim (an open only, never while
#     locked), the system menu; the suspend path; perf-tablet's --bus high and its app starts; the unit, install
#     and apply lists
# OMK_REPO: test another tree (the red run on origin/main).
set -u
if [ "${BASH_VERSINFO[0]}" -lt 4 ]; then   # macOS's /bin/bash 3.2 has no fractional read -t
  for b in /opt/homebrew/bin/bash /usr/local/bin/bash; do [ -x "$b" ] && exec "$b" "$0" "$@"; done
  echo "test-launchboost.sh needs bash 4 or newer"; exit 1
fi
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=${OMK_REPO:-$(cd "$HERE/../.." && pwd)}
LB=$REPO/rootfs/bin/omarkable-launchboost
T=$(mktemp -d "${TMPDIR:-/tmp}/omk-lb-test.XXXXXX")
fail=0 DPID=
ok() { echo "ok   $*"; }
bad() { echo "FAIL $*"; fail=1; }
cleanup() { [ -n "$DPID" ] && kill "$DPID" 2>/dev/null; exec 4>&- 2>/dev/null; rm -rf "$T"; }
trap cleanup EXIT
B4=
for b in /opt/homebrew/bin/bash /usr/local/bin/bash /usr/bin/bash /bin/bash; do
  [ -x "$b" ] && [ "$("$b" -c 'echo ${BASH_VERSINFO[0]}')" -ge 4 ] && { B4=$b; break; }
done
[ -n "$B4" ] || { echo "no bash 4 or newer for the service"; exit 1; }

mkdir -p "$T/bus" "$T/run" "$T/bin"
echo "Bus frequency scaling is enabled" > "$T/bus/enable"   # what the kernel shows
: > "$T/session.conf"
clock() { echo "$1 1.00" > "$T/uptime.new"; mv -f "$T/uptime.new" "$T/uptime"; }   # atomic: the service never reads a half-written clock
clock 100.00
export OMK_BUSFREQ=$T/bus OMK_LAUNCHBOOST_RUN=$T/run OMK_STATE_CONF=$T/session.conf OMK_LAUNCHBOOST_CLOCK=$T/uptime
en() { cat "$T/bus/enable"; }
isdown() { case $(en) in 0) return 0 ;; esac; return 1; }   # held High by the boost
isup() { case $(en) in 1|*enabled) return 0 ;; esac; return 1; }
req() { "$B4" "$LB" request "$@"; }
waitfor() { local i; for i in $(seq 1 30); do eval "$1" && return 0; sleep 0.05; done; return 1; }
settle() { sleep 0.45; }   # longer than the service's 250 ms clock slice
start_daemon() { "$B4" "$LB" daemon 2>>"$T/daemon.err" & DPID=$!; waitfor '[ -p "$T/run/launchboost" ]'; }

if [ ! -f "$LB" ]; then
  bad "no rootfs/bin/omarkable-launchboost (the launch boost's root helper)"
else
  start_daemon || bad "the service made no FIFO"
  req 1500; settle
  isup && ok "switch off (no line, the default): a request leaves the bus alone" || bad "switch off but enable is $(en)"
  echo OMK_FEAT_LAUNCH_BOOST=off > "$T/session.conf"; req 1500; settle
  isup && ok "switch off by its line: nothing" || bad "an off line still boosted: $(en)"
  echo OMK_FEAT_LAUNCH_BOOST=on > "$T/session.conf"
  req 1500
  waitfor 'isdown && [ -e "$T/run/launchboost.held" ]' && ok "switch on: a request holds the bus (enable 0)" \
    || bad "switch on, the bus not held: $(en)"
  clock 101.40; settle
  isdown && ok "still held 1.4 s into a 1.5 s boost" || bad "let go too early: $(en)"
  clock 101.60
  waitfor 'isup && [ ! -e "$T/run/launchboost.held" ]' && ok "released after its 1500 ms (enable 1, no marker)" \
    || bad "not released after 1.5 s: $(en)"
  # no stacking: three requests at the same moment end at the latest, not at a sum
  clock 110.00; req 1500; waitfor isdown || bad "second boost not taken"
  clock 111.00; req 1500; req 1500; req 1500; settle
  clock 112.40; settle
  isdown && ok "a later request moves the end (still held at 2.4 s)" || bad "a later request did not extend: $(en)"
  clock 112.60
  waitfor isup && ok "requests do not stack: released at 2.5 s, not 5.5 s" || bad "stacked: $(en) at 2.6 s"
  # the hold cap and the pause after it
  clock 200.00; req 5000; waitfor isdown || bad "a 5 s boost not taken"
  clock 204.00; req 5000; settle; clock 208.00; req 5000; settle
  clock 209.90; settle
  isdown && ok "a renewed boost holds up to the 10 s cap" || bad "let go before the cap: $(en)"
  clock 210.10
  waitfor isup && ok "one hold ends at 10 s however often it is renewed" || bad "held past the 10 s cap: $(en)"
  clock 210.50; req 1500; settle
  isup && ok "no boost for 2 s after a capped hold" || bad "a boost right after the cap: $(en)"
  clock 212.20; req 1500
  waitfor isdown && ok "boosts again after the pause" || bad "no boost after the pause: $(en)"
  clock 214.00; waitfor isup || bad "not released at 214"
  # a line that comes in two parts with a slice's timeout between them is still one request: bash's read -t
  # hands back what it read of the line so far (often just its first byte), and the service keeps it
  clock 220.00; req 1500; waitfor isdown || bad "boost before the split request not taken"
  { printf 'boo' 1<>"$T/run/launchboost"; } 2>/dev/null; settle
  { printf 'st 5000\n' 1<>"$T/run/launchboost"; } 2>/dev/null; settle
  clock 223.00; settle
  isdown && ok "a request split by a slice's timeout still counts (held 3 s into a 5 s boost)" \
    || bad "a split request was lost (let go at 3 s): $(en)"
  clock 230.00; req 5000; waitfor isdown || bad "boost before the split release not taken"
  { printf 'rel' 1<>"$T/run/launchboost"; } 2>/dev/null; settle
  { printf 'ease\n' 1<>"$T/run/launchboost"; } 2>/dev/null
  waitfor 'isup && [ ! -e "$T/run/launchboost.held" ]' && ok "a split release still lets go" \
    || bad "a split release was lost: $(en)"
  # bad requests are ignored, the service lives on
  { printf 'boost abc\nboost 99999999\nrm -rf /\nboost\n\n' 1<>"$T/run/launchboost"; } 2>/dev/null; settle
  isup && kill -0 "$DPID" 2>/dev/null && ok "malformed requests ignored, the service still runs" \
    || bad "a malformed request changed the bus or ended the service"
  # someone else's 0 (the bench's --bus high) is never taken over or put back
  echo 0 > "$T/bus/enable"; clock 300.00; req 1500; settle; clock 305.00; settle
  isdown && [ ! -e "$T/run/launchboost.held" ] && ok "a 0 someone else wrote stays as it was" \
    || bad "the boost took over someone else's 0: $(en)"
  echo 1 > "$T/bus/enable"
  # the suspend path
  clock 400.00; req 3000; waitfor isdown || bad "boost before the sleep not taken"
  "$B4" "$LB" release --sleep
  waitfor 'isup && [ ! -e "$T/run/launchboost.held" ]' && [ -e "$T/run/launchboost.asleep" ] && ok "release --sleep lets go at once" || bad "release --sleep: $(en)"
  settle; req 1500; settle
  isup && ok "no boost between release --sleep and awake" || bad "a boost during a sleep: $(en)"
  "$B4" "$LB" awake; req 1500
  waitfor isdown && ok "boosts again after awake" || bad "no boost after awake: $(en)"
  # one writer: while the service runs, release hands the let-go to it (a release of its own racing the
  # service's marker-then-write could leave the bus held); here the service is frozen, so release waits
  clock 450.00; req 3000; waitfor isdown || bad "boost before the hand-over not taken"
  kill -STOP "$DPID"; "$B4" "$LB" release & RPID=$!; sleep 0.3
  isdown && ok "release with the service up leaves the write to the service" || bad "release wrote the bus itself beside a live service"
  kill -CONT "$DPID"; wait "$RPID"
  waitfor 'isup && [ ! -e "$T/run/launchboost.held" ]' && ok "the service let go on release's word" || bad "after the hand-over: $(en)"
  # a resume: the boot clock runs on through a suspend
  clock 900.00
  waitfor isup && ok "a boost never outlives a sleep (the boot clock passed its end: let go at once)" \
    || bad "held after the clock jumped: $(en)"
  "$B4" "$LB" release --sleep; clock 1021.00; req 1500
  waitfor isdown && ok "a stale sleep mark (over 120 s) no longer blocks" || bad "a stale sleep mark blocked: $(en)"
  clock 1030.00; waitfor isup || bad "not released at 1030"
  # a killed service: its stop (ExecStopPost = release) puts the bus back
  clock 1100.00; req 5000; waitfor isdown || bad "boost before the kill not taken"
  kill -9 "$DPID"; wait "$DPID" 2>/dev/null; DPID=
  "$B4" "$LB" release
  isup && [ ! -e "$T/run/launchboost.held" ] && ok "a killed service's hold is put back by release (the unit's stop)" \
    || bad "a killed service left the bus held: $(en)"
  out=$("$B4" "$LB" status)
  [ "$out" = "switch=on held=no enable=1" ] && ok "status: $out" || bad "status: $out"
  rm -f "$T/run/launchboost"; t0=$(date +%s)
  req 1500; rc=$?
  [ $rc = 0 ] && [ $(( $(date +%s) - t0 )) -le 1 ] && ok "request without the service: exit 0 at once" \
    || bad "request without the service: rc $rc"
fi

# --- the launch paths: each writes one request into a FIFO standing in for the service's ---
mkfifo "$T/fifo"; exec 4<>"$T/fifo"
export OMK_LAUNCHBOOST_FIFO=$T/fifo
got() { local l= all=; while IFS= read -r -t 0.3 l <&4; do all="$all${all:+;}$l"; done; echo "$all"; }
python3 - "$T/omarkable-grid.sock" <<'PY' &
import socket, sys
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.bind(sys.argv[1]); s.listen(8)
while True:
    c, _ = s.accept(); c.recv(64); c.sendall(b"ok\n"); c.close()
PY
GPID=$!
waitfor '[ -S "$T/omarkable-grid.sock" ]'
for case in "apps:boost 1500" "settings:boost 2500" "settings usb:boost 2500" "general:boost 2500" \
            "palm auto:" "usbmode:" "sleep:" "wake:"; do
  args=${case%%:*} want=${case#*:}
  XDG_RUNTIME_DIR=$T python3 "$REPO/rootfs/bin/omarkable-grid" $args >/dev/null 2>&1
  g=$(got)
  [ "$g" = "$want" ] && ok "grid client '$args': ${want:-no boost}" || bad "grid client '$args': got '$g', want '$want'"
done
kill "$GPID" 2>/dev/null

python3 - "$REPO/rootfs/lib/omarkable_grid.py" <<'PY' && ok "grid: an app start asks 3000 ms before spawn, the Settings tile 2500 before show" || bad "grid: launch() does not ask for a boost before it opens"
import ast, os, stat, sys
src = open(sys.argv[1]).read()
tree = ast.parse(src)
fn = next(n for n in ast.walk(tree) if isinstance(n, ast.FunctionDef) and n.name == "launch_boost")
ns = {"os": os, "stat": stat, "LAUNCH_BOOST": os.environ["OMK_LAUNCHBOOST_FIFO"]}
exec(compile(ast.Module([fn], []), "lb", "exec"), ns)
ns["launch_boost"](3000)
m = next(n for n in ast.walk(tree) if isinstance(n, ast.FunctionDef) and n.name == "launch"
         and n.args.args and n.args.args[0].arg == "self")
calls = [(c.func.attr if isinstance(c.func, ast.Attribute) else getattr(c.func, "id", ""),
          [getattr(a, "value", None) for a in c.args]) for c in ast.walk(m) if isinstance(c, ast.Call)]
seq = [(n, a) for n, a in calls if n in ("launch_boost", "spawn", "show")]
assert ("launch_boost", [2500]) in seq and ("launch_boost", [3000]) in seq, seq
assert seq.index(("launch_boost", [2500])) < seq.index(("show", ["settings"])), seq
assert seq.index(("launch_boost", [3000])) < [n for n, a in seq].index("spawn"), seq
PY
g=$(got); [ "$g" = "boost 3000" ] && ok "grid module's launch_boost writes 'boost 3000'" || bad "grid module's launch_boost wrote '$g'"

printf '#!/bin/sh\nexit 0\n' > "$T/bin/setsid"; printf '#!/bin/sh\nexit 1\n' > "$T/bin/pkill"
printf '#!/bin/sh\nexit 1\n' > "$T/bin/fuzzel"; chmod +x "$T/bin/"*
SWAYSOCK=x PATH="$T/bin:$PATH" bash "$REPO/rootfs/shims/uwsm-app" -- true
g=$(got); [ "$g" = "boost 3000" ] && ok "uwsm-app shim (menu rows, key bindings): boost 3000" || bad "uwsm-app shim: got '$g'"
SWAYSOCK=x PATH="$T/bin:$PATH" bash "$REPO/rootfs/shims/uwsm-app" ping >/dev/null
g=$(got); [ -z "$g" ] && ok "uwsm-app ping: no boost" || bad "uwsm-app ping boosted: '$g'"
SH=$REPO/rootfs/shims/omarchy-shell
XDG_RUNTIME_DIR=$T OMK_REAL_OMARCHY_SHELL=true bash "$SH" -q menu toggle
g=$(got); [ "$g" = "boost 1500" ] && ok "omarchy-shell shim: a menu opening asks 1500" || bad "omarchy-shell open: got '$g'"
XDG_RUNTIME_DIR=$T OMK_REAL_OMARCHY_SHELL=true bash "$SH" shell call omarchy-menu summon
g=$(got); [ "$g" = "boost 1500" ] && ok "omarchy-shell shim: shell call ... summon asks 1500" || bad "omarchy-shell call summon: got '$g'"
XDG_RUNTIME_DIR=$T OMK_REAL_OMARCHY_SHELL=true bash "$SH" menu hide
g=$(got); [ -z "$g" ] && ok "omarchy-shell shim: a hide asks nothing" || bad "omarchy-shell hide boosted: '$g'"
echo $$ > "$T/omarkable-locked"
XDG_RUNTIME_DIR=$T OMK_REAL_OMARCHY_SHELL=true bash "$SH" menu toggle 2>/dev/null; rc=$?
g=$(got); [ $rc = 1 ] && [ -z "$g" ] && ok "omarchy-shell shim: locked, refused and no boost" || bad "locked: rc $rc, got '$g'"
rm -f "$T/omarkable-locked"
HOME=$T PATH="$T/bin:$PATH" bash "$REPO/rootfs/bin/omarkable-menu-system" >/dev/null 2>&1
g=$(got); [ "$g" = "boost 1500" ] && ok "system menu: boost 1500" || bad "system menu: got '$g'"
unset OMK_LAUNCHBOOST_FIFO

# --- the suspend path and the bench ---
rm -f "$T/run/launchboost.asleep" "$T/run/launchboost.held"; echo 1 > "$T/bus/enable"
OMK_LAUNCHBOOST=$LB python3 - "$REPO" "$T" <<'PY' && ok "suspend: release --sleep before /sys/power/state, awake after" || bad "suspend path: no launch boost release around the sleep"
import ast, importlib.machinery, importlib.util, os, sys
repo, t = sys.argv[1:]
path = os.path.join(repo, "rootfs/bin/omarkable-settings-root")
loader = importlib.machinery.SourceFileLoader("omk_sr_lb", path)
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("omk_sr_lb", loader)); loader.exec_module(m)
open(os.path.join(t, "run/launchboost.held"), "w").write("100\n"); open(os.path.join(t, "bus/enable"), "w").write("0\n")
m.launch_boost("sleep")
assert open(os.path.join(t, "bus/enable")).read().strip() == "1"
assert os.path.exists(os.path.join(t, "run/launchboost.asleep"))
m.launch_boost("awake")
assert not os.path.exists(os.path.join(t, "run/launchboost.asleep"))
src = open(path).read()
fn = next(n for n in ast.walk(ast.parse(src)) if isinstance(n, ast.FunctionDef) and n.name == "suspend_guarded")
body = ast.get_source_segment(src, fn)
i, j, k = body.find('launch_boost("sleep")'), body.find('write_once("/sys/power/state"'), body.find('launch_boost("awake")')
assert -1 < i < j < k, (i, j, k)
PY
echo 1 > "$T/bus/enable"; echo 100 > "$T/run/launchboost.held"; echo 0 > "$T/bus/enable"
OMK_LAUNCHBOOST=$LB OMK_LAUNCHBOOST_HELD=$T/run/launchboost.held python3 - "$REPO" "$T" <<'PY' && ok "perf-tablet --bus high: a boost's hold is let go first, the switch's own 1 put back" || bad "perf-tablet --bus high took a boost's 0 as the value found"
import importlib.util, os, sys
repo, t = sys.argv[1:]
sys.path.insert(0, os.path.join(repo, "tools/bench/perf"))
spec = importlib.util.spec_from_file_location("perf_tablet", os.path.join(repo, "tools/bench/perf/perf-tablet.py"))
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
m.BUSFREQ = os.path.join(t, "bus")
with m.bus_forced("high"):
    assert open(os.path.join(t, "bus/enable")).read().strip() == "0"
assert open(os.path.join(t, "bus/enable")).read().strip() == "1", open(os.path.join(t, "bus/enable")).read()
assert "launch_boost" in m.conditions("as-found")
import inspect
src = inspect.getsource(m.launch_runs)
assert -1 < src.find("launch_boost_request(3000)") < src.find('swaymsg("exec"'), "no app boost before the start"
PY

# --- the switch, the unit and the install lists ---
python3 - "$REPO" <<'PY' && ok "omarkable-display: launch-boost is a switch (OMK_FEAT_LAUNCH_BOOST), off by default" || bad "omarkable-display has no launch-boost switch that is off by default"
import importlib.machinery, importlib.util, os, sys
p = os.path.join(sys.argv[1], "rootfs/bin/omarkable-display")
loader = importlib.machinery.SourceFileLoader("omk_disp_lb", p)
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("omk_disp_lb", loader)); loader.exec_module(m)
k = m.feature_key("launch-boost")
assert k == "OMK_FEAT_LAUNCH_BOOST", k
assert not m.feature_on({}, k) and m.feature_on({k: "on"}, k) and not m.feature_on({k: "off"}, k)
PY
U=$REPO/full/overlay/etc/systemd/system/omarkable-launchboost.service
grep -q '^ExecStopPost=.*omarkable-launchboost release' "$U" 2>/dev/null && grep -q 'ConditionPathExists=/sys/devices/platform/busfreq/enable' "$U" \
  && ok "unit: a stop lets go; skipped without busfreq" || bad "unit missing or without ExecStopPost release / busfreq condition"
grep -q '^OMK_ENABLE_IN_FULL=.*omarkable-launchboost.service' "$REPO/full/install-full.sh" && ok "full install enables the unit" || bad "OMK_ENABLE_IN_FULL lacks omarkable-launchboost.service"
grep -q 'systemctl restart omarkable-launchboost.service' "$REPO/device/omk-apply.sh" && ok "apply (dev loop and updates) restarts the service on a change" || bad "omk-apply.sh never restarts omarkable-launchboost.service"
[ $fail = 0 ] && echo "all checks passed" || { [ -s "$T/daemon.err" ] && sed 's/^/daemon: /' "$T/daemon.err"; echo "FAILED"; }
exit $fail

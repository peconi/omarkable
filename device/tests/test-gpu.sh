#!/bin/sh
# Offline tests for Graphics acceleration: rootfs/bin/omarkable-gpu against a fake /sys, kernel
# record and session.conf; the full-mode session takes sway's renderer from it; the Settings row
# switches through it. Run: sh device/tests/test-gpu.sh   (OMK_REPO_UNDER_TEST=DIR tests another copy)
set -u
here=$(cd "$(dirname "$0")" && pwd -P)
repo=${OMK_REPO_UNDER_TEST:-$here/../..}
gpu=$repo/rootfs/bin/omarkable-gpu
session=$repo/full/overlay/usr/lib/omarkable/full/session
grid=$repo/rootfs/lib/omarkable_grid.py
work=$(mktemp -d "${TMPDIR:-/tmp}/omk-gpu-test.XXXXXX") || exit 1
trap 'rm -rf "$work"' EXIT
pass=0; fail=0
ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && sed 's/^/     | /' "$2"; }

# fixture: kernel record (or none), device tree variant (or none), an etnaviv render node (or none)
fx() {   # kernel(stock|omarkable|omarkable-gpu|none) gpu(yes|no) renderer-setting(''|auto|pixman|gles2)
  r=$work/r; rm -rf "$r"; mkdir -p "$r/state" "$r/dt" "$r/sys/class/drm/renderD128/device" "$r/dev" "$r/bin"
  [ "$1" != none ] && printf 'kernel=%s\nkernel_release=x\n' "$1" > "$r/kernel.env"
  if [ "$2" = yes ]; then
    mkdir -p "$r/sys/bus/platform/drivers/etnaviv"; ln -s "$r/sys/bus/platform/drivers/etnaviv" "$r/sys/class/drm/renderD128/device/driver"
    : > "$r/dev/renderD128"; printf 'gpu\0' > "$r/dt/omarkable,variant"
  fi
  printf '# settings\nOMK_POWER_PROFILE=balanced\n' > "$r/state/session.conf"
  [ -n "$3" ] && echo "OMK_RENDERER=$3" >> "$r/state/session.conf"
  # a fake omarkable-kernel: records its calls, prints a plan with an id (or a blocker)
  printf '#!/bin/sh\necho "kernel-cmd $*" >> "%s/calls"\ncase "$*" in *--execute*) exit 0 ;; esac\n[ -f "%s/block" ] && { echo "BLOCKED: no file"; exit 3; }\necho "PLAN_ID=abc123"\n' "$r" "$r" > "$r/bin/omarkable-kernel"
  printf '#!/bin/sh\nexec "$@"\n' > "$r/bin/sudo"
  # a fake systemd-run: records its options, runs the command after --
  printf '#!/bin/sh\necho "systemd-run $*" >> "%s/units"\nwhile [ $# -gt 0 ] && [ "$1" != -- ]; do shift; done; shift; exec "$@"\n' "$r" > "$r/bin/systemd-run"
  chmod +x "$r/bin/omarkable-kernel" "$r/bin/sudo" "$r/bin/systemd-run"
  # the release's kernel pin (GPU fitImage named) and its files on the tablet
  mkdir -p "$r/kernel/v6.12.49-omk6"; : > "$r/kernel/v6.12.49-omk6/fitImage"; : > "$r/kernel/v6.12.49-omk6/fitImage-gpu"
  printf 'OMK_KERNEL_TAG=v6.12.49-omk6\nOMK_KERNEL_FITIMAGE=fitImage\nOMK_KERNEL_GPU_FITIMAGE=fitImage-gpu\n' > "$r/kernel-pin.env"
}
g() {   # args...
  PATH="$r/bin:$PATH" OMK_GPU_STATE=$r/state OMK_GPU_KERNEL_ENV=$r/kernel.env OMK_GPU_SYSFS=$r/sys OMK_GPU_DT=$r/dt \
    OMK_GPU_KERNEL_CMD=$r/bin/omarkable-kernel OMK_GPU_RENDER_NODE=$r/dev/renderD128 OMK_GPU_PIN=$r/kernel-pin.env \
    OMK_GPU_ARTIFACTS=$r/kernel OMK_GPU_LOG=$r/switch.log OMK_GPU_FALLBACK=$r/gpu-renderer-failed bash "$gpu" "$@"
}

[ -f "$gpu" ] || { bad "rootfs/bin/omarkable-gpu exists"; printf '%s passed, %s failed\n' "$pass" "$fail"; exit 1; }

# 1. renderer: Graphics acceleration on means the GPU draws (the owner, 2026-12-29: "If they can
#    tinker via CLI, why can't the button in settings just still work?"): auto (the default) is gles2
#    when the omarkable-gpu kernel's etnaviv render node is there, pixman otherwise; pixman set by
#    hand keeps software rendering; gles2 without the render node is pixman.
fx omarkable-gpu yes ""; a=$(g renderer)
fx omarkable-gpu yes gles2; b=$(g renderer)
fx omarkable-gpu no gles2; c=$(g renderer)
fx omarkable yes pixman; d=$(g renderer)
fx none no ""; e=$(g renderer)
fx omarkable-gpu yes auto; f1=$(g renderer)
fx omarkable no ""; h1=$(g renderer)
fx omarkable-gpu yes pixman; i1=$(g renderer)
if [ "$a" = gles2 ] && [ "$b" = gles2 ] && [ "$c" = pixman ] && [ "$d" = pixman ] && [ "$e" = pixman ] \
   && [ "$f1" = gles2 ] && [ "$h1" = pixman ] && [ "$i1" = pixman ]; then
  ok "renderer: auto is gles2 on the GPU kernel with etnaviv's render node, pixman on the plain kernel or without the node"
else bad "renderer ($a/$b/$c/$d/$e/$f1/$h1/$i1)"; fi

# 1b. a GPU renderer that did not start (the session's marker in /run) means pixman until the next
#     boot, so the desktop comes back on software rendering instead of failing again
fx omarkable-gpu yes ""; echo "sway exited" > "$r/gpu-renderer-failed"; a=$(g renderer); s1b=$(g status --json)
if [ "$a" = pixman ] && echo "$s1b" | grep -q '"renderer_fallback": "yes"' && echo "$s1b" | python3 -c 'import json,sys; json.load(sys.stdin)'; then
  ok "renderer: after a failed GPU start the next session uses pixman, and status says so"
else bad "renderer fallback ($a | $s1b)"; fi

# 1c. on is refused while session.conf forces software rendering (the switch would not turn the GPU
#     on); the reason names the line, and nothing runs. auto and gles2 may switch.
fx omarkable no pixman; j=$(g check on); rc=$?; n1c=$( [ -e "$r/calls" ] && wc -l < "$r/calls" | tr -d ' ' || echo 0)
fx omarkable no pixman; k=$(g switch on --yes); rck=$?
fx omarkable no auto; l=$(g check on); rcl=$?
fx omarkable-gpu yes pixman; m=$(g check off); rcm=$?
if [ $rc = 3 ] && [ "$n1c" = 0 ] && echo "$j" | grep -q 'OMK_RENDERER=pixman' && [ $rck = 3 ] && [ ! -e "$r/units" ] \
   && [ $rcl = 0 ] && [ "$l" = '{"ok": true}' ] && [ $rcm = 0 ]; then
  ok "on refused while OMK_RENDERER=pixman (named in the reason, nothing run); auto may switch; off always may"
else bad "on with OMK_RENDERER=pixman ($rc $j | $rck $k | $rcl $l | $rcm $m)"; fi

# 2. status: on with the omarkable-gpu kernel, off with omarkable, unavailable otherwise (light mode)
fx omarkable-gpu yes ""; s1=$(g status --json)
fx omarkable no ""; s2=$(g status --json)
fx none no ""; rm -f "$r/bin/omarkable-kernel"; s3=$(OMK_GPU_KERNEL_CMD=$r/bin/none g status --json)
fx stock no ""; s4=$(g status --json)
if echo "$s1" | grep -q '"state": "on"' && echo "$s1" | grep -q '"gpu": "yes"' && echo "$s1" | grep -q '"device_tree": "gpu"' \
   && echo "$s2" | grep -q '"state": "off"' && echo "$s3" | grep -q '"state": "unavailable"' && echo "$s4" | grep -q '"state": "unavailable"' \
   && echo "$s1" | python3 -c 'import json,sys; json.load(sys.stdin)'; then
  ok "status --json: on, off, unavailable (light mode, a slot on the stock kernel); valid JSON"
else bad "status ($s1 | $s2 | $s3 | $s4)"; fi

# 3. on: the plan first, then the execute with that plan id only after the typed phrase
fx omarkable no ""; echo "KERNEL root_b" | g on > "$work/o3" 2>&1; rc=$?
if [ $rc = 0 ] && [ "$(sed -n 1p "$r/calls")" = "kernel-cmd set omarkable-gpu" ] \
   && [ "$(sed -n 2p "$r/calls")" = 'kernel-cmd set omarkable-gpu --execute --plan-id abc123 --confirm KERNEL root_b' ] \
   && grep -q 'needs a restart' "$work/o3" && grep -q 'sway draws the screen with the GPU (GLES2)' "$work/o3"; then
  ok "on: plan (GPU kernel and GLES2 sway said), typed KERNEL root_b, then omarkable-kernel set omarkable-gpu --execute with the plan's id"
else bad "on with the phrase (rc=$rc)" "$work/o3"; sed 's/^/     | /' "$r/calls" 2>/dev/null; fi

# 4. anything else cancels; a blocked plan never asks; already on does nothing; off goes to omarkable
fx omarkable-gpu yes ""; echo "yes" | g off > "$work/o4" 2>&1; rc=$?; n4=$(wc -l < "$r/calls" | tr -d ' ')
if [ $rc = 1 ] && [ "$n4" = 1 ] && grep -q 'Cancelled' "$work/o4"; then ok "a wrong phrase cancels after the plan; nothing executed"
else bad "cancel (rc=$rc, calls $n4)" "$work/o4"; fi
fx omarkable no ""; : > "$r/block"; echo "KERNEL root_b" | g on > "$work/o4b" 2>&1; rc=$?; n4=$(wc -l < "$r/calls" | tr -d ' ')
if [ $rc = 3 ] && [ "$n4" = 1 ] && grep -q 'blocker' "$work/o4b" && ! grep -q 'type KERNEL' "$work/o4b"; then
  ok "a blocked plan never asks for the phrase and executes nothing"
else bad "blocked plan (rc=$rc, calls $n4)" "$work/o4b"; fi
fx omarkable-gpu yes ""; g on > "$work/o4c" 2>&1 < /dev/null; rc=$?
if [ $rc = 0 ] && grep -q 'already on' "$work/o4c" && [ ! -e "$r/calls" ]; then ok "on when already on: says so, runs nothing"
else bad "already on (rc=$rc)" "$work/o4c"; fi
fx omarkable-gpu yes ""; echo "KERNEL root_b" | g off > "$work/o4d" 2>&1; rc=$?
if [ $rc = 0 ] && grep -q 'kernel-cmd set omarkable --execute --plan-id abc123' "$r/calls"; then ok "off: the plain omarkable kernel, the same typed flow"
else bad "off (rc=$rc)" "$work/o4d"; fi

# 5. light mode: on refuses with the reason, runs nothing
fx none no ""; rm -f "$r/bin/omarkable-kernel"; OMK_GPU_KERNEL_CMD=$r/bin/none g on > "$work/o5" 2>&1 < /dev/null; rc=$?
if [ $rc = 3 ] && grep -q 'needs full mode' "$work/o5"; then ok "on in light mode refuses: no GPU without omarkable's kernel"
else bad "light mode (rc=$rc)" "$work/o5"; fi

# 6. the full-mode session starts sway with omarkable-gpu's renderer (pixman when anything is off)
if grep -q 'renderer=$(/usr/local/bin/omarkable-gpu renderer' "$session" && grep -q 'WLR_RENDERER="$renderer"' "$session" \
   && grep -q 'WLR_RENDER_DRM_DEVICE=$render_dev' "$session" && ! grep -q 'WLR_RENDERER=pixman WLR_HEADLESS' "$session" \
   && grep -q '\*) renderer=pixman; render_dev= ;;' "$session"; then
  ok "session: sway's renderer comes from omarkable-gpu renderer, with pixman as the fallback"
else bad "session renderer hook"; fi

# 7. Settings: the Graphics acceleration row reads omarkable-gpu status and switches through the root
#    helper after its own confirm card: no terminal, no typed phrase on the screen (the owner,
#    2026-12-29: "an outdated / confusing prompt ... 'Here is the plan; nothing is written yet.'")
if grep -q '"Graphics acceleration"' "$grid" && grep -q '"omarkable-gpu", "status", "--json"' "$grid" \
   && ! grep -q '"-e", "omarkable-gpu"' "$grid" && ! grep -q 'KERNEL root_b' "$grid" \
   && grep -q 'root("gpu", "check", v' "$grid" && grep -q 'root("gpu", "switch", a\["want"\]' "$grid" \
   && ! grep -q 'Coming with the GPU kernel' "$grid" && python3 -m py_compile "$grid" 2>/dev/null; then
  ok "Settings: Graphics acceleration Off/On from omarkable-gpu status, switched through the root helper (no terminal, no phrase)"
else bad "Settings row"; fi

# 8. status --json says whether this release ships the GPU kernel and its files are on the tablet
fx omarkable no ""; s8a=$(g status --json)
fx omarkable no ""; printf 'OMK_KERNEL_TAG=v6.12.49-omk2\nOMK_KERNEL_FITIMAGE=fitImage\n' > "$r/kernel-pin.env"; s8b=$(g status --json)
fx omarkable no ""; rm -f "$r/kernel/v6.12.49-omk6/fitImage-gpu"; s8c=$(g status --json)
if echo "$s8a" | grep -q '"gpu_kernel": "available"' && echo "$s8b" | grep -q '"gpu_kernel": "missing"' \
   && echo "$s8b" | grep -q 'has no GPU kernel' && echo "$s8c" | grep -q '"gpu_kernel": "missing"' \
   && echo "$s8c" | grep -q 'not on this tablet' && echo "$s8b" | python3 -c 'import json,sys; json.load(sys.stdin)'; then
  ok "status --json: gpu_kernel available, or missing with the reason (no GPU fitImage in the pin, its file absent)"
else bad "gpu_kernel in status ($s8a | $s8b | $s8c)"; fi

# 9. check on: the dry run only, one JSON line, never a plan id, phrase or plan text
fx omarkable no ""; g check on > "$work/o9" 2>&1; rc=$?
if [ $rc = 0 ] && [ "$(cat "$work/o9")" = '{"ok": true}' ] && [ "$(cat "$r/calls")" = "kernel-cmd set omarkable-gpu" ]; then
  ok "check on: {\"ok\": true} after the dry run, nothing executed, nothing else printed"
else bad "check on (rc=$rc)" "$work/o9"; fi
fx omarkable no ""; : > "$r/block"; g check on > "$work/o9b" 2>&1; rc=$?
if [ $rc = 3 ] && grep -q '"ok": false' "$work/o9b" && grep -q 'safety check refused' "$work/o9b" \
   && ! grep -q 'BLOCKED\|abc123\|KERNEL root_b' "$work/o9b" && python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$work/o9b"; then
  ok "check on with a blocker: ok false with a plain reason (no BLOCKED line, id or phrase)"
else bad "check blocked (rc=$rc)" "$work/o9b"; fi
fx omarkable no ""; rm -f "$r/kernel/v6.12.49-omk6/fitImage-gpu"; g check on > "$work/o9c" 2>&1; rc=$?
if [ $rc = 3 ] && grep -q 'not on this tablet' "$work/o9c" && [ ! -e "$r/calls" ]; then
  ok "check on without the GPU kernel's file: refused with the reason, no dry run"
else bad "check missing (rc=$rc)" "$work/o9c"; fi

# 10. switch on --yes: the dry run, then exactly that plan through systemd-run (a unit outside the
#     session, so the restart cannot stop it halfway); the plan's text goes to the log only
fx omarkable no ""; g switch on --yes > "$work/o10" 2>&1; rc=$?
if [ $rc = 0 ] && [ "$(cat "$work/o10")" = '{"ok": true}' ] && [ "$(sed -n 1p "$r/calls")" = "kernel-cmd set omarkable-gpu" ] \
   && [ "$(sed -n 2p "$r/calls")" = 'kernel-cmd set omarkable-gpu --execute --plan-id abc123 --confirm KERNEL root_b' ] \
   && grep -q -- '--collect --wait' "$r/units" && grep -Eq -- '--unit omarkable-kernel-switch-[0-9]+\.service ' "$r/units" \
   && grep -q 'PLAN_ID=abc123' "$r/switch.log"; then
  ok "switch on --yes: dry run, then that plan's execute in a transient unit; only {\"ok\": true} on stdout"
else bad "switch --yes (rc=$rc)" "$work/o10"; sed 's/^/     | /' "$r/calls" "$r/units" 2>/dev/null; fi
fx omarkable no ""; : > "$r/block"; g switch on --yes > "$work/o10b" 2>&1; rc=$?; n10=$(wc -l < "$r/calls" | tr -d ' ')
if [ $rc = 3 ] && [ "$n10" = 1 ] && [ ! -e "$r/units" ] && grep -q '"ok": false' "$work/o10b"; then
  ok "switch on --yes with a blocker: nothing executed"
else bad "switch blocked (rc=$rc, calls $n10)" "$work/o10b"; fi
fx omarkable-gpu yes ""; g check on > "$work/o10d" 2>&1; rc=$?; g switch on --yes > "$work/o10e" 2>&1; rc2=$?
if [ $rc = 0 ] && [ $rc2 = 0 ] && [ "$(cat "$work/o10d")" = '{"ok": true}' ] && [ "$(cat "$work/o10e")" = '{"ok": true}' ] && [ ! -e "$r/calls" ]; then
  ok "check and switch --yes when already there: ok, nothing run"
else bad "already there (rc=$rc/$rc2)" "$work/o10d"; fi
fx omarkable no ""; g switch on > "$work/o10c" 2>&1; rc=$?
if [ $rc = 2 ] && [ ! -e "$r/calls" ]; then ok "switch without --yes is a usage error, runs nothing"
else bad "switch without --yes (rc=$rc)" "$work/o10c"; fi

# 11. the root helper's gpu command: fixed arguments only, omarkable-gpu from its own directory
sr=$repo/rootfs/bin/omarkable-settings-root
o11=$(python3 - "$sr" <<'EOF' 2>/dev/null
import importlib.machinery, importlib.util, os, sys
loader = importlib.machinery.SourceFileLoader("sr", sys.argv[1])
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("sr", loader)); loader.exec_module(m)
seen = []
os.execv = lambda path, argv: seen.append(argv) or (_ for _ in ()).throw(SystemExit(0))
for args in (["check", "on"], ["switch", "off"], ["switch", "stock"], ["execute", "on"], ["check", "on", "--plan-id", "x"]):
    try:
        m.cmd_gpu(args)
    except SystemExit as e:
        seen.append(("exit", e.code))
d = os.path.dirname(os.path.realpath(sys.argv[1]))
print(seen[0] == ["bash", d + "/omarkable-gpu", "check", "on"], seen[2] == ["bash", d + "/omarkable-gpu", "switch", "off", "--yes"],
      seen[4:] == [("exit", 2)] * 3)
EOF
)
if [ "$o11" = "True True True" ]; then ok "settings-root gpu check|switch on|off: omarkable-gpu beside it, --yes added for switch, anything else refused"
else bad "settings-root gpu ($o11)"; fi

# 12. the session: a start that fails on gles2 (sway, its socket, the bridge, the first refresh)
#     leaves the marker omarkable-gpu reads, so systemd's restart comes up on pixman; on pixman it
#     leaves none. The function is run from the session file itself.
fn=$(sed -n '/^start_fail() {/,/^}/p' "$session"); m12a=; o12=; o12b=
if [ -n "$fn" ]; then
  o12=$(cd "$work" && GPU_FALLBACK=$work/m12 bash -c "log() { echo \"log \$*\"; }; die() { echo \"die \$*\"; exit 1; }; $fn
renderer=gles2; start_fail 'sway exited'" 2>&1); m12a=$(cat "$work/m12" 2>/dev/null); rm -f "$work/m12"
  o12b=$(cd "$work" && GPU_FALLBACK=$work/m12 bash -c "log() { :; }; die() { echo \"die \$*\"; exit 1; }; $fn
renderer=pixman; start_fail 'sway exited'" 2>&1)
fi
n12=$(grep -c 'start_fail "' "$session")
if [ -n "$fn" ] && [ "$m12a" = "sway exited" ] && echo "$o12" | grep -q 'die sway exited' && [ ! -e "$work/m12" ] \
   && echo "$o12b" | grep -q 'die sway exited' && [ "$n12" -ge 4 ] \
   && grep -q '^GPU_FALLBACK=/run/omarkable/gpu-renderer-failed$' "$session" \
   && grep -q 'FALLBACK=${OMK_GPU_FALLBACK:-/run/omarkable/gpu-renderer-failed}' "$gpu"; then
  ok "session: a failed start on gles2 leaves the marker (the next start is pixman); none on pixman; 4 start checks use it"
else bad "session start_fail ($m12a | $o12 | $o12b | uses $n12)"; fi

# 13. the panel bridge takes the frames sway offers on GLES2 (XBGR8888/ABGR8888, red and blue swapped
#     on arrival; the measured runs used that), so the desktop starts with the GPU on. Behaviour:
#     bridge/tests/test-pixfmt.c; here the wiring.
wl=$repo/bridge/src/wl.c
if grep -q 'omk_pixfmt_kind(fmt)' "$wl" && grep -q 'omk_pixfmt_to_xrgb(' "$wl" && grep -q 'src/pixfmt.c' "$repo/bridge/Makefile" \
   && ! grep -q 'offers no XRGB8888/ARGB8888 shm buffer' "$wl"; then
  ok "bridge: XBGR8888/ABGR8888 frames accepted through src/pixfmt.c (built into the bridge)"
else bad "bridge XBGR8888 wiring"; fi

# 14. Omarchy Shell stays on Qt Quick's software renderer with the GPU on: the measured numbers are
#     sway on GLES2 with the shell in software (Qt's GL backend measured slower and +50 MB)
if grep -q 'QT_QUICK_BACKEND=software' "$repo/rootfs/bin/omarkable-bar" && grep -q 'unset QSG_RHI_BACKEND' "$repo/rootfs/bin/omarkable-bar"; then
  ok "Omarchy Shell keeps Qt Quick's software renderer (the measured configuration)"
else bad "Quickshell backend"; fi

# 15. the confirm card says what On does: the GPU kernel AND the screen drawn by the GPU
if python3 - "$grid" <<'PY'
import importlib.machinery, sys, types, re
src = open(sys.argv[1]).read()
m = re.search(r'^GPU_NOTE = .*?\n\n', src, re.S | re.M); c = re.search(r'^def gpu_card_text.*?(?=^def |\Z)', src, re.S | re.M)
ns = {}
exec(m.group(0), ns); exec(src[src.index('GPU_CITE ='):src.index('\n', src.index('GPU_CITE ='))], ns); exec(c.group(0), ns)
on = ns["gpu_card_text"]("on", "")["body"]; off = ns["gpu_card_text"]("off", "")["body"]
ok = ("draws the screen with the GPU" in on and "79 ms" in on and "31 ms" in on and "44 %" in on and "12 %" in on
      and "software rendering" in off and "screen drawn by the GPU" in ns["GPU_NOTE"])
sys.exit(0 if ok else 1)
PY
then ok "confirm card: On = the GPU kernel and the screen drawn by the GPU, with the measured numbers"
else bad "confirm card text"; fi

printf '%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" = 0 ]

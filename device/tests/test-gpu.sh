#!/bin/sh
# Offline tests for Graphics acceleration: rootfs/bin/omarkable-gpu against a fake /sys, kernel
# record and session.conf; the full-mode session takes sway's renderer from it; the Settings row
# switches through it. Run: sh device/tests/test-gpu.sh   (OMK_REPO_UNDER_TEST=DIR tests another copy)
set -u
here=$(cd "$(dirname "$0")" && pwd -P)
repo=${OMK_REPO_UNDER_TEST:-$here/../..}
gpu=$repo/rootfs/bin/omarkable-gpu
session=$repo/full/overlay/usr/lib/omarkable/full/session
grid=$repo/rootfs/bin/omarkable-grid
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
  chmod +x "$r/bin/omarkable-kernel" "$r/bin/sudo"
}
g() {   # args...
  PATH="$r/bin:$PATH" OMK_GPU_STATE=$r/state OMK_GPU_KERNEL_ENV=$r/kernel.env OMK_GPU_SYSFS=$r/sys OMK_GPU_DT=$r/dt \
    OMK_GPU_KERNEL_CMD=$r/bin/omarkable-kernel OMK_GPU_RENDER_NODE=$r/dev/renderD128 bash "$gpu" "$@"
}

[ -f "$gpu" ] || { bad "rootfs/bin/omarkable-gpu exists"; printf '%s passed, %s failed\n' "$pass" "$fail"; exit 1; }

# 1. renderer: pixman unless the GPU is there AND the setting asks for gles2; auto means pixman
fx omarkable-gpu yes ""; a=$(g renderer)
fx omarkable-gpu yes gles2; b=$(g renderer)
fx omarkable-gpu no gles2; c=$(g renderer)
fx omarkable yes pixman; d=$(g renderer)
fx none no ""; e=$(g renderer)
if [ "$a" = pixman ] && [ "$b" = gles2 ] && [ "$c" = pixman ] && [ "$d" = pixman ] && [ "$e" = pixman ]; then
  ok "renderer: auto is pixman; gles2 only when asked for and etnaviv's render node is there"
else bad "renderer ($a/$b/$c/$d/$e)"; fi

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
   && grep -q 'needs a restart' "$work/o3"; then
  ok "on: plan, typed KERNEL root_b, then omarkable-kernel set omarkable-gpu --execute with the plan's id"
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

# 7. Settings: the Graphics acceleration row reads omarkable-gpu status and switches in a terminal
if grep -q '"Graphics acceleration"' "$grid" && grep -q '"omarkable-gpu", "status", "--json"' "$grid" \
   && grep -q '"-e", "omarkable-gpu", v\]' "$grid" && grep -q 'type KERNEL root_b to confirm' "$grid" \
   && ! grep -q 'Coming with the GPU kernel' "$grid" && python3 -m py_compile "$grid" 2>/dev/null; then
  ok "Settings: Graphics acceleration Off/On from omarkable-gpu status, switching in a terminal with the typed phrase"
else bad "Settings row"; fi

printf '%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" = 0 ]

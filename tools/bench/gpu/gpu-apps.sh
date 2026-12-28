#!/usr/bin/env bash
# gpu-apps.sh: Omarchy Shell (Quickshell) and Brave with the GPU against software, for
# docs/hardware.md's GPU rows. Runs on the tablet, as root, in full mode, against the live session
# (sway's renderer as it was started; a Qt or Chromium client gets the GPU only when sway runs
# gles2, because wlroots' pixman renderer takes no GPU buffers).
#   bash gpu-apps.sh shell software|gpu    restart Omarchy Shell with QT_QUICK_BACKEND=software or
#                                          Qt Quick's OpenGL backend, open and close the Omarchy menu
#                                          5 times, print menu latency, CPU and memory; the shell is
#                                          left running as the session's own supervisor starts it
#   bash gpu-apps.sh brave software|gpu    start Brave on a local page for 40 s, print CPU and memory
#                                          of all its processes and whether its GPU process opened
#                                          the etnaviv render node
# MIT License, part of omarkable (https://github.com/peconi/omarkable).
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
PROBE=$HERE/omk-sc-latency
U=omk; RUN=/run/user/1000
SWAY=$(pgrep -u "$U" -x sway | head -n 1)
SOCK=$(ls "$RUN"/sway-ipc.*."$SWAY".sock 2>/dev/null | head -n 1)
asuser() { setpriv --reuid="$U" --regid="$U" --init-groups env -i PATH=/usr/local/bin:/usr/bin HOME=/home/$U \
  XDG_RUNTIME_DIR=$RUN WAYLAND_DISPLAY=wayland-1 SWAYSOCK="$SOCK" OMARCHY_PATH=/usr/share/omarchy LANG=C.UTF-8 "$@"; }
ticks_of() { local t=0 p; for p in "$@"; do t=$((t + $(awk '{ print $14 + $15 }' "/proc/$p/stat" 2>/dev/null || echo 0))); done; echo "$t"; }
rss_of() { local t=0 p; for p in "$@"; do t=$((t + $(awk '/VmRSS/ { print $2 }' "/proc/$p/status" 2>/dev/null || echo 0))); done; echo "$t"; }
uses_gpu() { local p fd n=0; for p in "$@"; do for fd in /proc/"$p"/fd/*; do [ "$(readlink "$fd" 2>/dev/null)" = /dev/dri/renderD128 ] && n=$((n + 1)); done; done; echo "$n"; }
HZ=$(getconf CLK_TCK)
echo "sway_renderer=$(tr '\0' '\n' < "/proc/$SWAY/environ" | sed -n 's/^WLR_RENDERER=//p')"

case ${1:-} in
shell)
  mode=${2:-software}
  pkill -u "$U" -f 'omarkable-bar --supervise'; pkill -u "$U" -x quickshell; sleep 2
  if [ "$mode" = gpu ]; then qtenv=(QSG_RHI_BACKEND=opengl); else qtenv=(QT_QUICK_BACKEND=software); fi
  asuser "${qtenv[@]}" QT_QPA_PLATFORM=wayland QT_WAYLAND_FRAME_CALLBACK_TIMEOUT=5000 QS_DISABLE_FILE_WATCHER=1 \
    QS_NO_RELOAD_POPUP=1 QS_DISABLE_CRASH_HANDLER=1 \
    MALLOC_CONF=narenas:2,tcache_max:4096,background_thread:true,dirty_decay_ms:1000,muzzy_decay_ms:0,thp:never \
    setsid quickshell -n -p /usr/share/omarchy/shell > "/var/lib/omarkable/kernel/quickshell-$mode.log" 2>&1 &
  sleep 15
  qs=$(pgrep -u "$U" -x quickshell | head -n 1)
  echo "shell=$mode pid=$qs rss_kb=$(rss_of "$qs") open_renderD128=$(uses_gpu "$qs")"
  t0=$(ticks_of "$qs"); sleep 30; t1=$(ticks_of "$qs")
  echo "idle_30s_cpu_s=$(awk -v t=$((t1 - t0)) -v hz="$HZ" 'BEGIN { printf "%.2f", t / hz }')"
  t0=$(ticks_of "$qs")
  asuser "$PROBE" --count 6 --settle-ms 1500 --timeout-ms 5000 -- omarkable-bar menu root ::: wtype -k Escape | grep -E '^update|^summary'
  t1=$(ticks_of "$qs")
  echo "menu_6_toggles_cpu_s=$(awk -v t=$((t1 - t0)) -v hz="$HZ" 'BEGIN { printf "%.2f", t / hz }') rss_kb_after=$(rss_of "$qs")"
  grep -iE 'rhi|opengl|egl|software' "/var/lib/omarkable/kernel/quickshell-$mode.log" | head -5
  # back to the session's own shell
  pkill -u "$U" -x quickshell; sleep 1
  asuser swaymsg 'exec omarkable-bar --supervise' >/dev/null
  ;;
brave)
  mode=${2:-software}
  page=/var/lib/omarkable/kernel/gpu-test.html
  cat > "$page" <<'HTML'
<!doctype html><title>gpu test</title><body style="font:40px sans-serif">
<h1>omarkable GPU test</h1><canvas id=c width=800 height=400></canvas>
<script>const g=document.getElementById('c').getContext('2d');let i=0;
setInterval(()=>{g.clearRect(0,0,800,400);g.fillRect((i++*20)%800,100,100,100)},500);</script>
HTML
  chmod 644 "$page"
  if [ "$mode" = gpu ]; then flags=(--ignore-gpu-blocklist --enable-features=Vulkan:disabled); else flags=(--disable-gpu); fi
  prof=$(mktemp -d /tmp/omk-brave.XXXXXX); chown "$U:$U" "$prof"
  asuser setsid brave --ozone-platform=wayland --user-data-dir="$prof" --no-first-run --no-default-browser-check \
    "${flags[@]}" "file://$page" > "/var/lib/omarkable/kernel/brave-$mode.log" 2>&1 &
  sleep 40
  pids=$(pgrep -u "$U" -f "user-data-dir=$prof" | tr '\n' ' ')
  # shellcheck disable=SC2086
  echo "brave=$mode processes=$(echo $pids | wc -w) cpu_s_40s=$(awk -v t="$(ticks_of $pids)" -v hz="$HZ" 'BEGIN { printf "%.1f", t / hz }') rss_mb=$(( $(rss_of $pids) / 1024 )) open_renderD128=$(uses_gpu $pids)"
  gp=$(pgrep -u "$U" -f "type=gpu-process.*$prof|$prof.*type=gpu-process" | head -n 1)
  [ -n "$gp" ] && echo "gpu_process=$gp maps_etnaviv=$(grep -c -E 'etnaviv|libgallium' /proc/"$gp"/maps)"
  grep -iE 'gpu|egl|gles|angle|etnaviv' "/var/lib/omarkable/kernel/brave-$mode.log" | sort | uniq -c | sort -rn | head -6
  # shellcheck disable=SC2086
  kill $pids 2>/dev/null; sleep 3; pkill -u "$U" -f "user-data-dir=$prof"; rm -rf "$prof"
  ;;
*) echo "usage: gpu-apps.sh shell|brave software|gpu" >&2; exit 2 ;;
esac

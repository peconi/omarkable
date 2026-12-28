#!/bin/sh
# measure.sh: runs ON the tablet (stock OS shell, BusyBox). Memory and CPU of processes by name
# (their /proc/PID/comm, which is cut at 15 characters), for the native-Omarchy spike.
#   measure.sh mem NAME...            VmRSS and PSS per process, and the sum
#   measure.sh cpu SECONDS NAME...    CPU used over SECONDS, in % of one core, per process
#   measure.sh free                   system memory (MemTotal, MemAvailable, used)
set -eu
# MEASURE_ROOT=/path: only processes whose root directory is that path (one chroot's session).
pids_of() {
  for p in /proc/[0-9]*; do
    [ "$(cat "$p/comm" 2>/dev/null)" = "$1" ] || continue
    [ -z "${MEASURE_ROOT:-}" ] || [ "$(readlink "$p/root" 2>/dev/null)" = "$MEASURE_ROOT" ] || continue
    echo "${p#/proc/}"
  done
  true
}
ticks() { awk '{ print $14 + $15 }' "/proc/$1/stat" 2>/dev/null || echo 0; }

cmd=${1:-}; [ $# -gt 0 ] && shift
case "$cmd" in
  mem)
    tr=0; tp=0
    for n in "$@"; do
      for p in $(pids_of "$n"); do
        r=$(awk '/^VmRSS:/ { print $2 }' "/proc/$p/status")
        s=$(awk '/^Pss:/ { print $2 }' "/proc/$p/smaps_rollup")
        printf '%-16s pid %-6s rss %6.1f MiB  pss %6.1f MiB\n' "$n" "$p" "$(echo "$r" | awk '{ print $1 / 1024 }')" "$(echo "$s" | awk '{ print $1 / 1024 }')"
        tr=$((tr + r)); tp=$((tp + s))
      done
    done
    printf '%-16s            rss %6.1f MiB  pss %6.1f MiB\n' total "$(echo $tr | awk '{ print $1 / 1024 }')" "$(echo $tp | awk '{ print $1 / 1024 }')"
    ;;
  cpu)
    secs=$1; shift
    list=
    for n in "$@"; do for p in $(pids_of "$n"); do list="$list $n:$p:$(ticks "$p")"; done; done
    sleep "$secs"
    hz=100
    for e in $list; do
      n=${e%%:*}; rest=${e#*:}; p=${rest%%:*}; t0=${rest#*:}
      t1=$(ticks "$p")
      printf '%-16s pid %-6s cpu %5.1f %% of one core\n' "$n" "$p" "$(echo "$t0 $t1 $secs $hz" | awk '{ print ($2 - $1) * 100 / ($3 * $4) }')"
    done
    ;;
  free)
    awk '/^MemTotal:/ { t = $2 } /^MemAvailable:/ { a = $2 } END { printf "MemTotal %.0f MiB, MemAvailable %.0f MiB, used %.0f MiB\n", t / 1024, a / 1024, (t - a) / 1024 }' /proc/meminfo
    ;;
  *) sed -n '2,6p' "$0" >&2; exit 2 ;;
esac

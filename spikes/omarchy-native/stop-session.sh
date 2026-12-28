#!/bin/sh
# stop-session.sh: runs ON the tablet. Ends every process whose root is the spike root (the
# spike's compositor, shell and clients), SIGTERM first, SIGKILL after 5 s. Never touches
# processes of light mode's root or of the stock OS.
R=/home/root/omarkable/spike-root
pids() { for p in /proc/[0-9]*; do [ "$(readlink "$p/root" 2>/dev/null)" = "$R" ] && echo "${p#/proc/}"; done; true; }
# shellcheck disable=SC2046  # pids are plain numbers; splitting is intended
set -- $(pids)
[ $# -eq 0 ] && { echo "stop-session: nothing running in $R"; exit 0; }
kill -TERM "$@" 2>/dev/null
for _ in 1 2 3 4 5; do sleep 1; [ -z "$(pids)" ] && break; done
left=$(pids)
[ -n "$left" ] && kill -KILL $left 2>/dev/null
echo "stop-session: stopped $# processes${left:+ (SIGKILL: $(echo $left | wc -w))}"

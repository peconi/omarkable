#!/usr/bin/env bash
# throttle.sh PGID: runs on the shared build VM next to a build started with setsid. Pauses the
# build's whole process group (SIGSTOP) while the machine is busy with other work (1-minute load
# minus the build's own -j4 above 6), resumes it (SIGCONT) when the load falls below 6, and exits
# when the build is gone. The VM's owner project has priority; this keeps our build out of its way.
set -u
pg=$1
jobs=${JOBS:-4}
state=run
while kill -0 -- "-$pg" 2>/dev/null; do
  load=$(cut -d' ' -f1 /proc/loadavg)
  if [ "$state" = run ] && awk -v l="$load" -v j="$jobs" 'BEGIN { exit !(l - j > 6) }'; then
    kill -STOP -- "-$pg" && state=stop && echo "$(date '+%T') load $load: paused"
  elif [ "$state" = stop ] && awk -v l="$load" 'BEGIN { exit !(l < 6) }'; then
    kill -CONT -- "-$pg" && state=run && echo "$(date '+%T') load $load: resumed"
  fi
  sleep 30
done
echo "$(date '+%T') build gone"

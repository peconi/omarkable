#!/usr/bin/env bash
# Host tests of the bridge's pure C parts (no tablet, no engine): builds and runs them with the
# host compiler. Expected last line: "N passed, 0 failed" (the totals of all tests).
#   test-refresh.c     the refresh bookkeeping (src/refresh.c)
#   test-damage.c      what a frame really changed (src/damage.c)
#   test-engine-sim.c  the session simulator's display engine (src/engine-sim.c, needs zlib)
#   test-wakelock.c    the bridge's wake lock is dropped on every exit it can see (src/wakelock.c)
#   test-colorzone.c   which parts of a change get the color waveform (src/colorzone.c): the visible
#                      wallpaper, the ticked bar, the color apps, never a key typed in another window
#   test-cursor.c      the mouse cursor on the panel (src/cursor.c): frames carry it only while the
#                      session says a mouse is connected, and every change takes one whole frame
#   test-pixfmt.c      the frame formats the bridge takes (src/pixfmt.c): XBGR8888 from sway's GLES2
#                      renderer (Graphics acceleration on) with red and blue swapped in damaged rows
#   test-goodbye.c     the white frame at shutdown (src/goodbye.c): only when the system goes down
#                      (systemctl is-system-running = stopping), never on a session restart, no second
#                      flash over a white page that is already full-refreshed
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
out=$(mktemp -d "${TMPDIR:-/tmp}/omk-bridge-test.XXXXXX")
trap 'rm -rf "$out"' EXIT
"${CC:-cc}" -std=gnu11 -O1 -Wall -Wextra -Werror -I"$here/../src" -o "$out/test-refresh" \
    "$here/test-refresh.c" "$here/../src/refresh.c"
"${CC:-cc}" -std=gnu11 -O1 -Wall -Wextra -Werror -I"$here/../src" -o "$out/test-damage" \
    "$here/test-damage.c" "$here/../src/damage.c"
"${CC:-cc}" -std=gnu11 -O1 -Wall -Wextra -Werror -I"$here/../src" -o "$out/test-engine-sim" \
    "$here/test-engine-sim.c" "$here/../src/engine-sim.c" -lz -lpthread
"${CC:-cc}" -std=gnu11 -O1 -Wall -Wextra -Werror -I"$here/../src" -o "$out/test-wakelock" \
    "$here/test-wakelock.c" "$here/../src/wakelock.c"
"${CC:-cc}" -std=gnu11 -O1 -Wall -Wextra -Werror -I"$here/../src" -o "$out/test-colorzone" \
    "$here/test-colorzone.c" "$here/../src/colorzone.c"
"${CC:-cc}" -std=gnu11 -O1 -Wall -Wextra -Werror -I"$here/../src" -o "$out/test-cursor" \
    "$here/test-cursor.c" "$here/../src/cursor.c"
"${CC:-cc}" -std=gnu11 -O1 -Wall -Wextra -Werror -I"$here/../src" -o "$out/test-pixfmt" \
    "$here/test-pixfmt.c" "$here/../src/pixfmt.c"
"${CC:-cc}" -std=gnu11 -O1 -Wall -Wextra -Werror -I"$here/../src" -o "$out/test-goodbye" \
    "$here/test-goodbye.c" "$here/../src/goodbye.c"
p=0 f=0
for t in test-refresh test-damage test-engine-sim test-wakelock test-colorzone test-cursor test-pixfmt test-goodbye; do
    rc=0
    "$out/$t" > "$out/$t.log" 2>&1 || rc=$?
    grep -v -E '^[0-9]+ passed, [0-9]+ failed$' "$out/$t.log" || true
    line=$(grep -E '^[0-9]+ passed, [0-9]+ failed$' "$out/$t.log" | tail -n 1 || true)
    [ -n "$line" ] || { echo "$t: no result line (exit $rc)"; f=$((f + 1)); continue; }
    n=${line#*passed, }
    p=$((p + ${line%% passed*}))
    f=$((f + ${n%% failed*}))
    if [ "$rc" != 0 ] && [ "${n%% failed*}" = 0 ]; then f=$((f + 1)); fi
done
echo "$p passed, $f failed"
[ "$f" = 0 ]

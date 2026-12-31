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
#   test-settle.c      the settle window (src/settle.c): a one-off change drawn as one panel update after
#                      50 ms of compositor quiet (cap 200 ms), our apps' `batch`, ink, typing and drags
#                      kept on the immediate path
#   test-panelpower.c  the panel's power chip up on input (src/panelpower.c): enable_nowait written on
#                      pen, finger or key, rate-limited, never while the rails are up or the panel held
#   test-directink.c   direct ink (src/directink.c, OMK_FEAT_DIRECT_INK): off = today's path untouched; on =
#                      a provisional Pen swap per pen report within the budget, replaced by the app's frame,
#                      no leftovers after the eraser, highlighter, a moved page or a ruler line
#   test-feat.c        the developer switches (src/feat.c) with a fake engine and clock: every switch off
#                      is today's command log byte for byte; draw-once draws a one-off change once,
#                      flash-on-view flashes only after a view change the user caused, color-ink-final
#                      draws color ink final at once
#   status keys        every key of the status file (src/main.c write_status) appears once: its
#                      readers keep one value per key (the battery bench, pen-panel.py)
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
"${CC:-cc}" -std=gnu11 -O1 -Wall -Wextra -Werror -I"$here/../src" -o "$out/test-settle" \
    "$here/test-settle.c" "$here/../src/settle.c"
"${CC:-cc}" -std=gnu11 -O1 -Wall -Wextra -Werror -I"$here/../src" -o "$out/test-panelpower" \
    "$here/test-panelpower.c" "$here/../src/panelpower.c"
"${CC:-cc}" -std=gnu11 -O1 -Wall -Wextra -Werror -I"$here/../src" -o "$out/test-directink" \
    "$here/test-directink.c" "$here/../src/directink.c"
"${CC:-cc}" -std=gnu11 -O1 -Wall -Wextra -Werror -I"$here/../src" -o "$out/test-feat" \
    "$here/test-feat.c" "$here/../src/feat.c" "$here/../src/refresh.c"
p=0 f=0
for t in test-refresh test-damage test-engine-sim test-wakelock test-colorzone test-cursor test-pixfmt test-goodbye test-settle test-panelpower test-directink test-feat; do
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
# The status file's keys: each printed once (a second line of the same key silently replaces the first in
# every reader). Keys printed with a running number (zone%d=) are not matched by the pattern.
keys=$(sed -n '/^static void write_status/,/^}/p' "$here/../src/main.c" | grep -oE '("|\\n)[a-z][a-z0-9_]*=%' |
    sed -E 's/^("|\\n)//; s/=%$//' || true)
n_keys=$(printf '%s\n' "$keys" | grep -c . || true)
dups=$(printf '%s\n' "$keys" | sort | uniq -d)
if [ "$n_keys" -gt 50 ] && [ -z "$dups" ]; then
    p=$((p + 1))
else
    echo "FAIL status keys: $n_keys found, printed twice: ${dups:-none}"
    f=$((f + 1))
fi
echo "$p passed, $f failed"
[ "$f" = 0 ]

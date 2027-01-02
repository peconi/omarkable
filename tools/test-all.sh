#!/usr/bin/env bash
# test-all.sh: every host test of AGENTS.md "Check and test" in one go, no tablet needed. The same
# suites in the same order as the all-in-one chain it replaced; AGENTS.md and `tools/dev.sh test`
# call it, and it stops at the first failure unless told otherwise.
#
#   tools/test-all.sh [--keep-going] [PATTERN ...]
#   tools/test-all.sh --list
#
#   PATTERN        run only the suites whose command contains one of the patterns (plain text, not a
#                  regular expression), for example `tools/test-all.sh tests/host bridge/` or
#                  `tools/test-all.sh apps/`; handy to split a slow run into parts
#   --keep-going   run every selected suite and list the failed ones at the end
#   --list         print the suites, numbered, and exit
#
# Each suite runs from the repository root with this shell's environment and stdin, as the chain did.
# A new host test goes into SUITES below and into the AGENTS.md table in the same commit
# (tools/tests/test-dev.sh checks that the two agree). device/tests/test-display.py runs as one suite
# per group of its classes (its GROUPS, each well under 360 s on the Mac); test-dev.sh checks that every
# group is here once and that every class of the file is in a group.
# Exit: 0 every selected suite passed, 1 a suite failed or a pattern matched nothing, 2 usage.
set -u

REPO=$(cd "$(dirname "$0")/.." && pwd -P)

SUITES=(
  "tools/check-no-vendor-files.sh"
  "tools/check-no-keys.sh"
  "bash tools/tests/test-check-no-keys.sh"
  "bash tools/tests/test-version.sh"
  "bash tools/tests/test-publish-public.sh"
  "bash tools/tests/test-dev.sh"
  "bash tools/tests/test-install-speed.sh"
  "bash tools/tests/test-image.sh"
  "bash tools/compat/tests/test-watch-stock.sh"
  "bash tools/compat/tests/test-newrel-rootfs.sh"
  "python3 tools/compat/tests/test_rm_releases.py"
  "python3 tools/compat/tests/test_stock_compat.py"
  "bash tests/host/run.sh"
  "bash tests/host/test-clean-wipe.sh"
  "bash tests/host/test-devstate.sh"
  "bash tests/host/test-devstate-all.sh"
  "bash bridge/tests/run.sh"
  "sh full/tests/test-install-full.sh"
  "sh full/tests/test-storage.sh"
  "sh full/tests/test-boot.sh"
  "sh full/tests/test-ttyleak.sh"
  "sh full/tests/test-stage-steps.sh"
  "sh full/stock-launcher/tests/test-stock-launcher.sh"
  "bash tools/test-busybox.sh"
  "device/tests/test-grid-client.sh"
  "device/tests/test-launchboost.sh"
  "sh device/tests/test-gpu.sh"
  "device/tests/test-omarchy-profile.sh"
  "bash device/tests/test-update.sh"
  "python3 device/tests/test-themes.py"
  "python3 device/tests/test-display.py --group sleep"
  "python3 device/tests/test-display.py --group power"
  "python3 device/tests/test-display.py --group lock"
  "python3 device/tests/test-display.py --group net"
  "python3 device/tests/test-display.py --group bar"
  "python3 device/tests/test-display.py --group rest"
  "python3 device/tests/test-settings-scroll.py"
  "python3 device/tests/test-settings-gpu-bar.py"
  "python3 device/tests/test-settings-fast.py"
  "python3 device/tests/test-grid-socket.py"
  "python3 device/tests/test-settings-pen-asleep.py"
  "python3 device/tests/test-slumber.py"
  "python3 device/tests/test-firstrun-screens.py"
  "python3 device/tests/test-gestures.py"
  "python3 device/tests/test-priority.py"
  "bash device/tests/test-folio-patch.sh"
  "bash device/tests/test-wvkbd-pkg.sh"
  "python3 device/tests/test-grid-drag.py"
  "python3 device/tests/test-light-parity.py"
  "python3 device/tests/test-power-quickwins.py"
  "python3 device/tests/test-speedtest.py"
  "python3 device/tests/test-bar-and-windows.py"
  "python3 device/tests/test-app-defaults.py"
  "python3 apps/rmsync/tests/test_rmsync.py"
  "apps/localsend/tests/test-watch.sh"
  "apps/fastfetch/tests/test-fastfetch.sh"
  "python3 apps/bluetooth/tests/test_omarkable_bt.py"
  "python3 apps/audio/tests/test_audio.py"
  "python3 apps/barpanels/tests/test_barpanels.py"
  "python3 apps/printing/tests/test_printing.py"
  "python3 apps/media/tests/test_media.py"
  "python3 apps/nettui/tests/test_nettui.py"
  "apps/usbmode/tests/test-usbmode.sh"
  "apps/signal/tests/test-signal.sh"
  "apps/whatsapp/tests/test-whatsapp.sh"
  "apps/pen/tests/test-books.sh"
  "apps/pen/tests/test-dicts.sh"
  "python3 apps/tailscale/tests/test-tailscale.py"
  "apps/discord/tests/test-discord.sh"
  "apps/doom/tests/test-doom.sh"
  "apps/radio/tests/test-radio.sh"
  "python3 tools/sim/tests/test_sim.py"
  "python3 tools/dev/tests/test_review_diff.py"
  "python3 tools/dev/tests/test_release_gate.py"
  "python3 tools/bench/battery/tests/test_battbench.py"
  "python3 tools/bench/pen/tests/test_swap_trace.py"
  "python3 tools/bench/perf/tests/test_perf_tablet.py"
  "python3 tools/render-modes.py --check"
  "python3 tools/render-commands.py --check"
)

# Test hook for tools/tests/test-dev.sh: a file with one suite command per line replaces SUITES.
if [ -n "${OMK_TEST_ALL_SUITES:-}" ]; then
  SUITES=()
  while IFS= read -r line || [ -n "$line" ]; do
    [ -n "$line" ] && SUITES[${#SUITES[@]}]=$line
  done < "$OMK_TEST_ALL_SUITES"
  [ ${#SUITES[@]} -gt 0 ] || { echo "test-all: no suites in $OMK_TEST_ALL_SUITES" >&2; exit 2; }
fi

usage() { sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; }
log_() { printf 'test-all: %s\n' "$*"; }

KEEP=0 LIST=0 PATTERNS="" NPAT=0
while [ $# -gt 0 ]; do
  case $1 in
    -k | --keep-going) KEEP=1 ;;
    -l | --list) LIST=1 ;;
    -h | --help) usage; exit 0 ;;
    --) shift; break ;;
    -*) echo "test-all: unknown option $1" >&2; usage >&2; exit 2 ;;
    *) [ -n "$1" ] || { echo "test-all: empty pattern" >&2; exit 2; }
       PATTERNS="$PATTERNS$1
"; NPAT=$((NPAT + 1)) ;;
  esac
  shift
done
while [ $# -gt 0 ]; do
  [ -n "$1" ] || { echo "test-all: empty pattern" >&2; exit 2; }
  PATTERNS="$PATTERNS$1
"; NPAT=$((NPAT + 1)); shift
done

TOTAL=${#SUITES[@]}
if [ "$LIST" = 1 ]; then
  i=0
  while [ $i -lt "$TOTAL" ]; do printf '%2d  %s\n' $((i + 1)) "${SUITES[$i]}"; i=$((i + 1)); done
  exit 0
fi

selected() { # $1 = suite command; true when no pattern was given or one of them is part of it
  [ "$NPAT" = 0 ] && return 0
  local p
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    case $1 in *"$p"*) return 0 ;; esac
  done <<EOF
$PATTERNS
EOF
  return 1
}

cd "$REPO" || exit 1
START=$(date +%s)
ran=0 passed=0 failed="" i=0
while [ $i -lt "$TOTAL" ]; do
  cmd=${SUITES[$i]}
  n=$((i + 1))
  i=$n
  selected "$cmd" || continue
  ran=$((ran + 1))
  log_ "[$n/$TOTAL] $cmd"
  t0=$(date +%s)
  ( eval "$cmd" )
  rc=$?
  secs=$(( $(date +%s) - t0 ))
  if [ "$rc" = 0 ]; then
    passed=$((passed + 1))
    log_ "[$n/$TOTAL] ok in ${secs} s"
  else
    log_ "[$n/$TOTAL] FAILED (exit $rc) in ${secs} s: $cmd"
    failed="$failed  [$n/$TOTAL] $cmd (exit $rc)
"
    [ "$KEEP" = 1 ] || break
  fi
done
secs=$(( $(date +%s) - START ))

if [ "$ran" = 0 ]; then
  log_ "no suite matches the pattern(s); tools/test-all.sh --list shows them"
  exit 1
fi
if [ -n "$failed" ]; then
  log_ "$passed passed, failed:"
  printf '%s' "$failed"
  [ "$KEEP" = 1 ] || log_ "stopped at the first failure; --keep-going runs the rest too"
  exit 1
fi
if [ "$ran" = "$TOTAL" ]; then
  log_ "all $TOTAL suites passed in ${secs} s"
else
  log_ "$ran of $TOTAL suites run, all passed, in ${secs} s"
fi
exit 0

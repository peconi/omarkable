#!/usr/bin/env bash
# swap-trace.sh: where the 70 to 125 ms between the panel bridge's swap and the panel's first frame go
# (docs/pen.md, "Swap to the first panel frame"). Run ON THE TABLET as root (full mode):
#
#   bash swap-trace.sh [SECONDS] [OUT]        default 20 s, /tmp/omk-swap-trace.txt
#
# For SECONDS it records, on one clock: the bridge's own markers per swap and per input that may draw
# (the control command `trace on`), the LCDIF interrupt (one per panel frame) and the G2194 driver's
# "pgood took N us" line (its dynamic debug turned on for the run, recorded through the printk:console
# event). Meanwhile write dots with the pen (a lone dot after 5 s, a dot 100 ms after another, a short
# line), type a few keys after a pause, or let anything change on the screen. Then it puts everything
# back (events, filter, dynamic debug, the bridge's markers off), keeps the raw trace in OUT and prints
# the split (tools/bench/pen/swap_trace.py beside this file, if python3 is there).
# Reads nothing of the user's; writes only OUT. Needs tracefs (CONFIG_FTRACE); without dynamic debug the
# pgood column stays empty and the rest still works.
set -u
secs=${1:-20}
out=${2:-/tmp/omk-swap-trace.txt}
here=$(cd "$(dirname "$0")" && pwd)
[ "$(id -u)" = 0 ] || { echo "swap-trace: run as root" >&2; exit 1; }
case "$secs" in ''|*[!0-9]*) echo "usage: swap-trace.sh [SECONDS] [OUT]" >&2; exit 2 ;; esac

T=/sys/kernel/tracing
[ -e "$T/trace_marker" ] || mount -t tracefs nodev "$T" 2>/dev/null
[ -e "$T/trace_marker" ] || { T=/sys/kernel/debug/tracing; mount -t debugfs nodev /sys/kernel/debug 2>/dev/null; }
[ -e "$T/trace_marker" ] || { echo "swap-trace: no tracefs (kernel without CONFIG_FTRACE?)" >&2; exit 1; }
DD=/sys/kernel/debug/dynamic_debug/control
[ -e "$DD" ] || mount -t debugfs nodev /sys/kernel/debug 2>/dev/null
irq=$(awk '/lcdif/ { sub(":", "", $1); print $1; exit }' /proc/interrupts)
[ -n "$irq" ] || { echo "swap-trace: no lcdif line in /proc/interrupts" >&2; exit 1; }
ctl=$(ls /run/user/*/omarkable-panel.ctl 2>/dev/null | head -n 1)
[ -p "$ctl" ] || { echo "swap-trace: the panel bridge is not running (no control FIFO)" >&2; exit 1; }
tell() { timeout 2 sh -c 'printf "%s\n" "$1" > "$2"' sh "$1" "$ctl"; }

dd_on=0
cleanup() {
  tell "trace off" 2>/dev/null
  echo 0 > "$T/tracing_on"
  echo 0 > "$T/events/irq/irq_handler_entry/enable" 2>/dev/null
  echo 0 > "$T/events/irq/irq_handler_entry/filter" 2>/dev/null
  [ -e "$T/events/printk/console/enable" ] && echo 0 > "$T/events/printk/console/enable"
  [ "$dd_on" = 1 ] && echo 'file g2194-regulator.c -p' > "$DD" 2>/dev/null
  echo > "$T/trace"
}
trap cleanup EXIT INT TERM

echo 0 > "$T/tracing_on"
echo > "$T/trace"
echo "irq == $irq" > "$T/events/irq/irq_handler_entry/filter"
echo 1 > "$T/events/irq/irq_handler_entry/enable"
if [ -e "$T/events/printk/console/enable" ]; then echo 1 > "$T/events/printk/console/enable"; fi
if [ -e "$DD" ] && echo 'file g2194-regulator.c +p' > "$DD" 2>/dev/null; then dd_on=1; else
  echo "swap-trace: no dynamic debug for g2194-regulator.c: no pgood column" >&2; fi
echo 1 > "$T/tracing_on"
tell "trace on" || { echo "swap-trace: the bridge did not read its FIFO" >&2; exit 1; }
echo "swap-trace: recording ${secs} s (lcdif irq $irq): write dots, type after a pause ..."
sleep "$secs"
tell "trace off"
echo 0 > "$T/tracing_on"
cat "$T/trace" > "$out"
echo "swap-trace: raw trace in $out ($(grep -c 'omk swap' "$out") swaps, $(grep -c irq_handler_entry "$out") frames)"
if command -v python3 >/dev/null 2>&1 && [ -f "$here/swap_trace.py" ]; then python3 "$here/swap_trace.py" "$out"; fi

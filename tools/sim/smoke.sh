#!/usr/bin/env bash
# smoke.sh: the session simulator's regression walk (docs/simulator.md, section 4). Drives the running
# simulator through the app grid, Settings (all four tabs), the Omarchy menu, a theme switch, two gestures,
# a pen stroke in Xournal++ and the keyboard, saving a simulated-panel and a compositor screenshot of each
# step, then puts the theme back and closes what it opened.
#
#   tools/sim/smoke.sh [--out DIR]       (default $OMK_SIM_SHOTS, else ./sim-shots)
#
# Taps aim at the default layout (Interface size Medium, landscape, the omarkable theme, Settings opening on
# Display & power); a step whose screen differs shows it in its screenshot. Needs `tools/sim/sim.sh up`.
# Exit: 0 when every step ran (look at the screenshots), 1 when one failed, 3 the simulator is not up.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd -P)
SIM="$HERE/sim.sh"
OUT=${OMK_SIM_SHOTS:-./sim-shots}
[ "${1:-}" = --out ] && OUT=$2
export OMK_SIM_SHOTS=$OUT
step() { printf 'smoke: %s\n' "$*" >&2; }
"$SIM" ssh true 2>/dev/null || { step "the simulator is not up (tools/sim/sim.sh up)"; exit 3; }
theme=$("$SIM" ssh "sed -n 's/.*\"theme\": *\"\\([^\"]*\\)\".*/\\1/p' /home/omk/.local/state/omarkable/theme/current.json" 2>/dev/null || true)
step "theme now: ${theme:-unknown}"

"$SIM" shot 01-desktop
step "app grid: a finger tap on the bar's Apps button"
"$SIM" tap 156 36; sleep 2; "$SIM" shot 02-app-grid
step "Settings: a pen tap on its tile, then the four tabs"
"$SIM" pen tap 1390 660; sleep 3; "$SIM" shot 03-settings-display-power
"$SIM" tap 826 84; sleep 3; "$SIM" shot 04-settings-network
"$SIM" tap 1011 84; sleep 3; "$SIM" shot 05a-settings-usb
"$SIM" tap 1196 84; sleep 3; "$SIM" shot 05b-settings-general
"$SIM" tap 2080 84; sleep 2
step "Omarchy menu: the logo, Appearance, Theme"
"$SIM" tap 66 36; sleep 3; "$SIM" shot 06-omarchy-menu
"$SIM" tap 1018 500; sleep 3; "$SIM" shot 07-menu-appearance
"$SIM" tap 974 400; sleep 3; "$SIM" shot 08-menu-theme
step "theme switch: Kanagawa from the menu"
"$SIM" tap 1000 600; sleep 20; "$SIM" shot 09-theme-kanagawa
step "gestures: a bottom-edge swipe (the grid), a two-finger tap (the Window menu)"
"$SIM" swipe 1080 1612 1080 1250; sleep 3; "$SIM" shot 10-gesture-bottom-swipe-grid
"$SIM" key Escape; sleep 2
"$SIM" two-finger 1080 810; sleep 3; "$SIM" shot 11-gesture-two-finger-window-menu
"$SIM" key Escape; sleep 2
step "Xournal++ from the grid by pen, three pen strokes"
"$SIM" swipe 1080 1612 1080 1250; sleep 3
"$SIM" pen tap 1390 340; sleep 12; "$SIM" shot 12-xournalpp-open
"$SIM" pen stroke 600,700 700,560 800,760 900,560 1000,760 1100,560 1200,760 1300,600 1400,700 --pressure 2600
"$SIM" pen stroke 600,900 1400,900 --pressure 1200
"$SIM" pen stroke 600,1000 1000,1150 1400,1000 --pressure 3800
sleep 2; "$SIM" shot 13-xournalpp-pen-strokes
step "keyboard: a terminal by Super+Return, a typed line"
"$SIM" key super+Return; sleep 4
"$SIM" type 'echo omarkable session simulator; uname -m'; "$SIM" key Return; sleep 3
"$SIM" shot 14-keyboard-terminal

step "putting things back: the theme ${theme:-omarkable}, closing the terminal and Xournal++"
"$SIM" exec swaymsg '[app_id="foot"] kill' >/dev/null || true
"$SIM" exec swaymsg '[app_id="com.github.xournalpp.xournalpp"] kill' >/dev/null || true
sleep 2
# Xournal++ asks whether to save the unsaved page: discard it
"$SIM" exec swaymsg '[app_id="com.github.xournalpp.xournalpp"] kill' >/dev/null 2>&1 || true
"$SIM" exec omarkable-theme set "${theme:-omarkable}" >/dev/null 2>&1 || step "warning: could not put the theme back"
step "done: screenshots in $OUT"

#!/usr/bin/bash
# shots.sh PREFIX: runs INSIDE the spike root as the spike user, through session.sh exec (so it
# talks to the running session). Takes the spike's screenshots and times the Omarchy menu's IPC:
#   PREFIX-idle.png   the desktop after a key press (dismisses a screensaver)
#   PREFIX-menu.png   with the Omarchy menu open (omarchy-menu toggle root, Super+Space upstream)
#   PREFIX-foot.png   with a foot terminal open (Omarchy's default terminal)
set -u
p=${1:?prefix}
ms() { echo $(( ($(date +%s%N) - $1) / 1000000 )); }
wtype -k Shift_L; sleep 2
grim "$HOME/$p-idle.png"
t=$(date +%s%N); omarchy-menu toggle root; echo "menu ipc round trip: $(ms "$t") ms"
sleep 3
grim "$HOME/$p-menu.png"
omarchy-menu close; sleep 1
setsid foot > /dev/null 2>&1 < /dev/null &
sleep 6
t=$(date +%s%N); grim "$HOME/$p-foot.png"; echo "grim full-screen capture: $(ms "$t") ms"
ls -l "$HOME/$p"-*.png

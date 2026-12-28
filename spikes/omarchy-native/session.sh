#!/usr/bin/bash
# session.sh: runs INSIDE the spike root as the spike user (spike-chroot.sh user ...).
#   session.sh hypr          Hyprland on the vkms card, rendering with Mesa llvmpipe, started the
#                            way Omarchy's config starts it (its autostart launches Omarchy Shell)
#   session.sh sway          comparison: sway headless on the pixman renderer with waybar
#   session.sh exec CMD...   run CMD as a client of the running session (finds its socket)
# No input devices reach the session (the root has no udev database), so it never reads the
# tablet's keyboard or pen; typing tests use wtype (virtual-keyboard protocol).
set -euo pipefail
export XDG_RUNTIME_DIR=/run/user/1000
export OMARCHY_PATH=/usr/share/omarchy
log=$HOME/spike-logs
mkdir -p "$log"

vkms_card() {
  local c
  for c in /sys/class/drm/card[0-9]*; do
    case "$c" in *-*) continue ;; esac
    if grep -q vkms <<< "$(readlink -f "$c/device")"; then echo "/dev/dri/${c##*/}"; return 0; fi
  done
  return 1
}

case "${1:-}" in
  hypr)
    card=$(vkms_card) || { echo "session: no vkms card (insmod vkms.ko first)" >&2; exit 1; }
    # The panel's size on the virtual output, at the scale light mode uses (OMK_SCALE=2).
    mon=$HOME/.config/hypr/monitors.lua
    if [ -f "$mon" ] && ! grep -q 'spike: panel size' "$mon"; then
      printf '\n-- spike: panel size on the vkms output\nhl.monitor({ output = "Virtual-1", mode = "2160x1620@60", position = "0x0", scale = 2 })\n' >> "$mon"
    fi
    export XDG_SESSION_TYPE=wayland XDG_CURRENT_DESKTOP=Hyprland XDG_SESSION_DESKTOP=Hyprland
    export LIBSEAT_BACKEND=noop          # no logind or seatd here: libseat opens devices directly
    export AQ_DRM_DEVICES=$card          # only the virtual card; card0 belongs to the panel engine
    export LIBGL_ALWAYS_SOFTWARE=1 GALLIUM_DRIVER=llvmpipe
    # Omarchy Shell (Quickshell) on Qt Quick's software renderer, with Omamobile's frame-callback
    # timeout for it (their patch 0045: Qt Wayland's 100 ms default wakes the renderer).
    export QT_QUICK_BACKEND=software QT_WAYLAND_FRAME_CALLBACK_TIMEOUT=5000
    unset QSG_RHI_BACKEND
    exec dbus-run-session -- Hyprland > "$log/hyprland.log" 2>&1
    ;;
  sway)
    # session.sh sway [waybar|shell]: the bar is waybar (today's light mode) or Omarchy Shell,
    # started the way Omarchy's Hyprland autostart starts it.
    bar=${2:-waybar}
    export XDG_SESSION_TYPE=wayland XDG_CURRENT_DESKTOP=sway
    export WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1 WLR_HEADLESS_OUTPUTS=1
    # Composite every frame like Hyprland does here (its direct_scanout is off and shm buffers
    # cannot be scanned out): without this wlroots hands a fullscreen client's buffer straight to
    # the headless output and the frame-time test measures nothing.
    export WLR_SCENE_DISABLE_DIRECT_SCANOUT=1
    export QT_QUICK_BACKEND=software QT_WAYLAND_FRAME_CALLBACK_TIMEOUT=5000
    mkdir -p "$HOME/.config/spike-sway"
    {
      echo 'output HEADLESS-1 mode 2160x1620 scale 2'
      echo 'default_border none'          # tablet profile: no window borders
      echo 'gaps inner 6'
      echo 'gaps outer 6'
      echo 'bindsym Mod4+space exec omarchy-menu toggle root'
      if [ "$bar" = shell ]; then
        echo 'exec omarchy-provision-first-run'
        echo 'exec omarchy-launch-shell'
      else
        printf 'bar {\n  swaybar_command waybar\n}\n'
      fi
    } > "$HOME/.config/spike-sway/config"
    exec dbus-run-session -- sway -c "$HOME/.config/spike-sway/config" > "$log/sway-$bar.log" 2>&1
    ;;
  exec)
    shift
    sock=$(cd "$XDG_RUNTIME_DIR" && ls -t wayland-[0-9] 2>/dev/null | head -n 1)
    [ -n "$sock" ] || { echo "session: no Wayland socket in $XDG_RUNTIME_DIR" >&2; exit 1; }
    export WAYLAND_DISPLAY=$sock
    sig=$(ls -t "$XDG_RUNTIME_DIR/hypr" 2>/dev/null | head -n 1 || true)
    [ -n "$sig" ] && export HYPRLAND_INSTANCE_SIGNATURE=$sig
    swaysock=$(ls -t "$XDG_RUNTIME_DIR"/sway-ipc.* 2>/dev/null | head -n 1 || true)
    [ -n "$swaysock" ] && export SWAYSOCK=$swaysock
    export LIBGL_ALWAYS_SOFTWARE=1 GALLIUM_DRIVER=llvmpipe QT_QUICK_BACKEND=software
    exec "$@"
    ;;
  *) sed -n '2,9p' "$0" >&2; exit 2 ;;
esac

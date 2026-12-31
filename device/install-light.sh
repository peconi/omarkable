#!/bin/sh
# omarkable light mode: install the Arch Linux ARM chroot and the session beside the stock OS.
# Called by the host as: sh /home/root/omarkable/payload/device/install-light.sh
# Environment:
#   OMK_DRY_RUN=1   print the plan, change nothing
#   OMK_YES=1       no questions (this script asks none; accepted for the host's --yes)
#   OMK_UPGRADE=1   re-run the chroot setup (pacman -Syu) even if nothing changed
#   OMK_SMOKE=0     skip the off-screen sway test at the end (default: run it when anything changed)
# Exit 0 = installed. Non-zero = failed, message on stderr, the launcher stays disabled.
# Everything lives under /home/root/omarkable; the stock partitions are never written.
set -eu

_dir=$(dirname "$(readlink -f "$0")")
. "$_dir/lib/omk-common.sh"
omk_check_home
DRY=${OMK_DRY_RUN:-0}
SRC=$(dirname "$_dir")       # the payload root: device/, rootfs/, bridge/...
TARBALL=$OMK_CACHE/alarm-aarch64.tar.gz
ALARM_URL=http://os.archlinuxarm.org/os/ArchLinuxARM-aarch64-latest.tar.gz
NEED_MB=4096
changed=0

step() { omk_log "$*"; }
plan() { if [ "$DRY" = 1 ]; then omk_log "dry run: $*"; return 0; fi; return 1; }

# --- 0. preflight ---
[ "$(id -u)" = 0 ] || omk_die "must run as root"
model=$(tr -d '\0' < /proc/device-tree/model 2>/dev/null || true)
case "$model" in
  "reMarkable Ferrari") ;;
  *) [ "${OMK_FORCE_MODEL:-0}" = 1 ] || omk_die "this is not a reMarkable Paper Pro (model: ${model:-unknown})" ;;
esac
for t in tar gzip md5sum chroot mount umount systemd-run awk find; do
  command -v "$t" >/dev/null 2>&1 || omk_die "missing tool on the tablet: $t"
done
[ -f "$SRC/rootfs/packages.txt" ] && [ -f "$SRC/rootfs/setup-chroot.sh" ] || omk_die "payload incomplete: $SRC/rootfs"
omk_session_active && omk_die "a session is running; run 'omarkable stop' first"
# The version this payload installs (payload/VERSION, from the host's tools/version.sh) and the one
# the root holds now (both read again by omarkable-version, fastfetch and /etc/os-release).
new_ver=$(head -n 1 "$SRC/VERSION" 2>/dev/null || true)
old_ver=$(head -n 1 "$OMK_ROOT$OMK_SHARE_IN_ROOT/VERSION" 2>/dev/null || true)
# What users see: the build number (v1.0.612-3eae645 -> 1.0.612); the VERSION file keeps the whole line.
ver_show() { case $1 in v[0-9]*.[0-9]*.[0-9]*-*) _s=${1%%-*}; echo "omarkable ${_s#v}" ;; '') echo "$2" ;; *) echo "omarkable $1" ;; esac; }
new_show=$(ver_show "$new_ver" "omarkable (no version)")
step "installing omarkable ${new_show#omarkable }; installed now: $(ver_show "$old_ver" none)"
mkdir -p /home/root 2>/dev/null || true
free_mb=$(df -m /home | awk 'NR > 1 && NF >= 4 { v = $(NF-2) } END { print v + 0 }')
if [ ! -f "$OMK_ROOT/.omk-rootfs" ] && [ "$free_mb" -lt "$NEED_MB" ]; then
  omk_die "need ${NEED_MB} MB free on /home, have ${free_mb} MB"
fi

if [ "$DRY" != 1 ]; then
  mkdir -p "$OMK_HOME/bin" "$OMK_HOME/lib" "$OMK_LOGS" "$OMK_CACHE"
  exec 3>>"$OMK_LOGS/install.log"
  printf '%s install start\n' "$(date '+%F %T')" >&3
fi

# On failure: leave the chroot unmounted and the launcher disabled ("installed" marker removed).
# The chroot may already be mounted by someone else (an omk-chroot shell, a bridge test): only
# unmount what this run mounted, and never fail because another user keeps it busy.
mounted_here=0
on_exit() {
  _rc=$?
  if [ "$mounted_here" = 1 ] && [ -n "$(omk_mounts_under "$OMK_ROOT")" ]; then
    "$_dir/omk-chroot.sh" umount >/dev/null 2>&1 || omk_log "warning: chroot still in use; left mounted"
  fi
  if [ "$_rc" != 0 ]; then
    [ "$DRY" = 1 ] || rm -f "$OMK_STATE/installed"
    omk_log "install FAILED (exit $_rc); see $OMK_LOGS/install.log"
  fi
}
trap on_exit EXIT

# --- 1. network facts (for the later OTA update feature) ---
if ! plan "record network state in $OMK_STATE/network.env"; then
  wifi_if=$(ip -4 route show default 2>/dev/null | awk '{ for (i = 1; i < NF; i++) if ($i == "dev") { print $(i+1); exit } }')
  wifi_ip=$(ip -4 -o addr show dev "${wifi_if:-wlan0}" 2>/dev/null | awk '{ print $4; exit }')
  gw=$(ip -4 route show default 2>/dev/null | awk '{ print $3; exit }')
  dns=$(awk '/^nameserver/ { printf "%s%s", s, $2; s = " " }' /etc/resolv.conf 2>/dev/null)
  ssid=$(nmcli -t -f ACTIVE,SSID dev wifi 2>/dev/null | awk -F: '$1 == "yes" { print $2; exit }' || true)
  online=no
  wget -q -T 8 -O /dev/null "http://os.archlinuxarm.org/" 2>/dev/null && online=yes
  omk_write_if_changed "$OMK_STATE/network.env" <<EOF
# Written by install-light.sh; read by omarkable tools (OTA updates). Stays on the tablet.
OMK_NET_IFACE=${wifi_if:-}
OMK_NET_IPV4=${wifi_ip:-}
OMK_NET_GATEWAY=${gw:-}
OMK_NET_DNS="${dns:-}"
OMK_NET_SSID="${ssid:-}"
OMK_NET_USB_IPV4=10.11.99.1
OMK_NET_ARCHLINUXARM_REACHABLE=$online
EOF
  [ "$online" = yes ] || omk_log "warning: os.archlinuxarm.org is not reachable; pacman in the chroot needs the internet (Wi-Fi)"
fi

# --- 2. root filesystem ---
if [ -f "$OMK_ROOT/.omk-rootfs" ]; then
  step "root filesystem present ($(cat "$OMK_ROOT/.omk-rootfs"))"
else
  if [ ! -f "$TARBALL" ]; then
    if ! plan "download $ALARM_URL to $TARBALL and verify its md5"; then
      step "downloading the Arch Linux ARM root (about 800 MB)"
      wget -q -O "$TARBALL.md5" "$ALARM_URL.md5" || omk_die "cannot download $ALARM_URL.md5"
      wget -q -O "$TARBALL.part" "$ALARM_URL" || omk_die "cannot download $ALARM_URL"
      want=$(cut -d' ' -f1 < "$TARBALL.md5")
      got=$(md5sum < "$TARBALL.part" | cut -d' ' -f1)
      [ -n "$want" ] && [ "$want" = "$got" ] || { rm -f "$TARBALL.part"; omk_die "md5 mismatch: want $want got $got"; }
      mv -f "$TARBALL.part" "$TARBALL"
    fi
  elif [ -f "$TARBALL.md5" ] && [ "$DRY" != 1 ]; then
    step "verifying $TARBALL"
    want=$(cut -d' ' -f1 < "$TARBALL.md5")
    got=$(md5sum < "$TARBALL" | cut -d' ' -f1)
    [ "$want" = "$got" ] || omk_die "md5 mismatch for $TARBALL: want $want got $got (delete it and re-run)"
  fi
  if ! plan "extract $TARBALL into $OMK_ROOT"; then
    partial=$OMK_HOME/root.partial
    [ -z "$(omk_mounts_under "$partial")" ] || omk_die "something is mounted under $partial"
    rm -rf "$partial"
    mkdir -p "$partial"
    step "extracting the root filesystem (a few minutes)"
    # BusyBox tar: numeric owners; it drops xattrs, which the tarball uses only for the file
    # capabilities of newuidmap/newgidmap (user namespaces; not used in the chroot).
    tar --numeric-owner -xzf "$TARBALL" -C "$partial"
    [ -x "$partial/usr/bin/bash" ] && [ -f "$partial/etc/pacman.conf" ] || omk_die "extracted tree looks wrong"
    printf 'ArchLinuxARM-aarch64 md5 %s extracted %s\n' "$(md5sum < "$TARBALL" | cut -d' ' -f1)" "$(date '+%F')" > "$partial/.omk-rootfs"
    [ -z "$(omk_mounts_under "$OMK_ROOT")" ] || omk_die "something is mounted under $OMK_ROOT"
    rm -rf "$OMK_ROOT"
    mv "$partial" "$OMK_ROOT"
    changed=1
  fi
fi

# --- 3. launcher and chroot helper on the stock side ---
if ! plan "install $OMK_HOME/bin/omarkable, $OMK_HOME/bin/omk-chroot, $OMK_HOME/lib/omk-common.sh, $OMK_HOME/lib/omk-light.sh"; then
  out=$( {
    omk_install_file "$_dir/bin/omarkable" "$OMK_HOME/bin/omarkable" 0755
    omk_install_file "$_dir/omk-chroot.sh" "$OMK_HOME/bin/omk-chroot" 0755
    omk_install_file "$_dir/lib/omk-common.sh" "$OMK_HOME/lib/omk-common.sh" 0644
    omk_install_file "$_dir/lib/omk-light.sh" "$OMK_HOME/lib/omk-light.sh" 0644
  } )
  [ -n "$out" ] && { step "updated: $(echo $out)"; changed=1; }
  if [ ! -f "$OMK_STATE/session.conf" ]; then
    cat > "$OMK_STATE/session.conf" <<'EOF'
# omarkable session settings (shell syntax). Defaults shown; uncomment to change.
#OMK_OUTPUT_MODE=2160x1620   # landscape (Type Folio); 1620x2160 for portrait
#OMK_SCALE=1.75
#OMK_ROTATE=90               # 0, 90, 180, 270: output image onto the portrait panel (bridge --rotate)
#OMK_TOUCH_MATRIX=""         # libinput calibration matrix, empty = derived from OMK_ROTATE
#OMK_PEN_MATRIX=""           # empty = same as touch
#OMK_PANEL_ARGS=""           # extra omarkable-panel arguments, e.g. --color
OMK_COLOR=off                # new installs: color in the apps only (Settings > Display & power > Color)
#OMK_COLOR_BAR=off           # on: the status bar in color
#OMK_COLOR_WALLPAPER=off     # on: the wallpaper in color wherever no window covers it
#OMK_COLOR_APPS=auto         # auto: the color apps' windows in color; all: every window; off
#OMK_COLOR_APPS_ADD=         # app ids added to omarkable's list of color apps (omarkable-display color-apps)
#OMK_COLOR_APPS_REMOVE=      # app ids taken off it
#OMK_REFRESH_LEVEL=calm      # calm, balanced or crisp (Settings > Display & power > Refresh)
#OMK_SESSION_TIMEOUT=0       # seconds, 0 = no limit
#OMK_CMD_STYLE=pc            # pc: Ctrl+C/Ctrl+V as usual; mac: the Cmd key (Left Alt) is Super (Cmd+W, Cmd+C, Cmd+V)
#OMK_MOD_KEY=meta            # pc style's Super key: meta (the reMarkable key), alt (Left Alt), capslock
#OMK_XKB_LAYOUT=us           # keyboard layout; OMK_XKB_VARIANT, OMK_XKB_OPTIONS for more
#OMK_BRAND_STYLE=omarchy     # omarchy (Omarchy's own lettering) or main: bar, wallpaper, lock screen
#OMK_WALLPAPER=""            # image path, empty = the style's wallpaper, none = plain white
#OMK_SWAY_ARGS=""            # extra sway arguments, e.g. -d for a debug log
# New installs start with these switches on (omarkable-display feature list; each measured alone first)
OMK_FEAT_DRAW_ONCE=on        # a menu, window or page turn drawn once in its final gray or color
OMK_FEAT_FLASH_ON_VIEW=on    # the full refresh right after a view change you made, never while you read
OMK_FEAT_DIRECT_INK=on       # Xournal++ ink drawn from the pen's own reports
OMK_FEAT_OSK_DARK=on         # the on-screen keyboard: black keys, white letters, as the reMarkable's
OMK_FEAT_OSK_COMPACT=on      # its height fixed: about 62 mm portrait, 49 mm landscape
OMK_FEAT_OSK_LAYOUT=on       # omarkable's layout with a shortcut row
OMK_FEAT_OSK_SHORTCUTS=on    # the row's Undo, Redo, Copy, Paste act per app; its Hide key
OMK_FEAT_OSK_LONGPRESS=on    # hold a letter for its accents; hold Shift for Caps Lock
OMK_FEAT_OSK_OVERLAY=on      # the keyboard lies over KOReader, Xournal++ and the viewer
#OMK_FEAT_COLOR_INK_FINAL=off
#OMK_FEAT_SLUMBER=off
EOF
    changed=1
  fi
fi

# --- 4. chroot contents: packages, user, configs ---
payload_sum=$( cd "$SRC" && omk_tree_sum rootfs branding/dist apps )
done_sum=$(cat "$OMK_STATE/rootfs-setup.sum" 2>/dev/null || true)
if [ "$payload_sum" = "$done_sum" ] && [ "${OMK_UPGRADE:-0}" != 1 ] && [ -f "$OMK_ROOT/usr/bin/sway" ]; then
  step "chroot setup up to date"
elif ! plan "copy rootfs/ into the chroot ($OMK_SHARE_IN_ROOT) and run setup-chroot.sh (pacman -Syu + $(sed 's/#.*//' "$SRC/rootfs/packages.txt" | awk 'NF' | wc -l) packages)"; then
  rm -f "$OMK_STATE/installed"
  omk_is_mounted "$OMK_ROOT/proc" || mounted_here=1
  "$_dir/omk-chroot.sh" mount
  share=$OMK_ROOT$OMK_SHARE_IN_ROOT
  rm -rf "$share.omk-new"
  mkdir -p "$share.omk-new"
  ( cd "$SRC/rootfs" && tar -cf - . ) | ( cd "$share.omk-new" && tar -xf - )
  [ -f "$SRC/VERSION" ] && cp "$SRC/VERSION" "$share.omk-new/VERSION"
  # Branding images for the bar and lock screen (branding/dist/*.png), when the payload has them.
  if [ -d "$SRC/branding/dist" ]; then
    mkdir -p "$share.omk-new/branding"
    for f in "$SRC"/branding/dist/*.png "$SRC"/branding/dist/styles.json; do [ -f "$f" ] && cp "$f" "$share.omk-new/branding/"; done
    # The second style (OMK_BRAND_STYLE=omarchy) lives in branding/dist/style2/.
    if [ -d "$SRC/branding/dist/style2" ]; then
      mkdir -p "$share.omk-new/branding/style2"
      for f in "$SRC"/branding/dist/style2/*.png; do [ -f "$f" ] && cp "$f" "$share.omk-new/branding/style2/"; done
    fi
  fi
  # Apps (apps/<name>/install.sh, owners: the apps parts), run below after the base setup.
  if [ -d "$SRC/apps" ]; then
    mkdir -p "$share.omk-new/apps"
    ( cd "$SRC/apps" && tar -cf - . ) | ( cd "$share.omk-new/apps" && tar -xf - )
  fi
  chown -R 0:0 "$share.omk-new"
  rm -rf "$share"
  mv "$share.omk-new" "$share"
  step "setting up the chroot (pacman needs the internet; first run takes 10-20 minutes)"
  "$_dir/omk-chroot.sh" run /usr/bin/bash "$OMK_SHARE_IN_ROOT/setup-chroot.sh" 2>&1 | tee -a "$OMK_LOGS/install.log" >&2
  # tee hides the exit status: check the setup's own success marker and what it must have produced.
  [ -f "$OMK_ROOT/var/lib/omarkable/setup-ok" ] || omk_die "chroot setup failed (see $OMK_LOGS/install.log)"
  [ -x "$OMK_ROOT/usr/bin/sway" ] && [ -x "$OMK_ROOT/usr/bin/foot" ] && [ -x "$OMK_ROOT/usr/bin/seatd" ] || omk_die "chroot setup failed (sway, foot or seatd missing)"
  grep -q "^$OMK_USER:" "$OMK_ROOT/etc/passwd" || omk_die "chroot setup failed (no $OMK_USER user)"
  if [ "$mounted_here" = 1 ]; then
    "$_dir/omk-chroot.sh" umount || omk_log "warning: chroot still in use; left mounted"
    mounted_here=0
  fi
  echo "$payload_sum" > "$OMK_STATE/rootfs-setup.sum"
  changed=1
fi

# --- 4b. apps: every apps/<name>/install.sh inside the chroot, in name order ---
# Each installer is idempotent. A failing app logs a warning and does not fail the base install;
# state/apps-setup.sum is written only when all of them succeeded, so the next install retries.
apps_dir=$OMK_ROOT$OMK_SHARE_IN_ROOT/apps
apps_done=$(cat "$OMK_STATE/apps-setup.sum" 2>/dev/null || true)
if [ "$DRY" = 1 ]; then
  [ -d "$SRC/apps" ] && omk_log "dry run: would run $(ls "$SRC"/apps/*/install.sh 2>/dev/null | wc -l) app installers (apps/*/install.sh) inside the chroot"
elif [ -d "$apps_dir" ] && { [ "$payload_sum" != "$apps_done" ] || [ "${OMK_UPGRADE:-0}" = 1 ]; }; then
  apps_ok=1
  omk_is_mounted "$OMK_ROOT/proc" || mounted_here=1
  "$_dir/omk-chroot.sh" mount
  for inst in "$apps_dir"/*/install.sh; do
    [ -f "$inst" ] || continue
    name=$(basename "$(dirname "$inst")")
    step "app: $name"
    _arc=0
    "$_dir/omk-chroot.sh" run /usr/bin/bash "$OMK_SHARE_IN_ROOT/apps/$name/install.sh" >> "$OMK_LOGS/install.log" 2>&1 || _arc=$?
    if [ "$_arc" != 0 ]; then
      omk_log "warning: app $name failed to install (exit $_arc; see $OMK_LOGS/install.log); the base install goes on"
      apps_ok=0
    fi
  done
  if [ "$mounted_here" = 1 ]; then
    "$_dir/omk-chroot.sh" umount || omk_log "warning: chroot still in use; left mounted"
    mounted_here=0
  fi
  [ "$apps_ok" = 1 ] && echo "$payload_sum" > "$OMK_STATE/apps-setup.sum"
  changed=1
fi

# --- 4c. the version: payload/VERSION into the root and its /etc/os-release (a new version alone
# needs no chroot setup, so this runs on its own; omarkable-version writes only what differs) ---
vshare=$OMK_ROOT$OMK_SHARE_IN_ROOT
if [ -f "$SRC/VERSION" ] && [ -f "$vshare/bin/omarkable-version" ]; then
  if [ "$new_ver" != "$(head -n 1 "$vshare/VERSION" 2>/dev/null || true)" ]; then
    plan "record omarkable $new_ver in $vshare/VERSION" || { cp "$SRC/VERSION" "$vshare/VERSION.omk-new" && mv -f "$vshare/VERSION.omk-new" "$vshare/VERSION"; }
  fi
  plan "write the root's /etc/os-release with omarkable $new_ver" || sh "$vshare/bin/omarkable-version" --root "$OMK_ROOT" --write-os-release ||
    omk_log "warning: the root's /etc/os-release was not updated"
fi

# --- 5. smoke test off-screen, then enable the launcher ---
if [ "$DRY" = 1 ]; then
  omk_log "dry run: would run 'omarkable test-headless' and write $OMK_STATE/installed"
  exit 0
fi
if [ ! -f "$OMK_STATE/installed" ]; then changed=1; fi
marker="light $(cut -d' ' -f1-3 < "$OMK_ROOT/.omk-rootfs")"
if [ "${OMK_SMOKE:-1}" = 1 ] && { [ "$changed" = 1 ] || [ "${OMK_SMOKE:-}" = 1 ]; }; then
  echo "$marker" > "$OMK_STATE/installed"
  step "off-screen test: sway (headless, pixman) + foot + grim"
  _trc=0
  "$OMK_HOME/bin/omarkable" test-headless 4 >&2 || _trc=$?
  if [ "$_trc" = 3 ]; then
    omk_log "warning: off-screen test skipped (another sway runs in the chroot)"
  elif [ "$_trc" != 0 ]; then
    rm -f "$OMK_STATE/installed"
    omk_die "off-screen sway test failed (see $OMK_LOGS/test-headless-sway.log)"
  fi
else
  echo "$marker" | omk_write_if_changed "$OMK_STATE/installed" >/dev/null
fi
[ "$changed" = 1 ] && step "installed $new_show. Start the desktop with: $OMK_HOME/bin/omarkable start" || step "nothing else to do; $new_show is installed"
printf '%s install ok (changed=%s)\n' "$(date '+%F %T')" "$changed" >&3

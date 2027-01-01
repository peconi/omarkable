# Runs ON the tablet (POSIX sh, BusyBox tools). Read-only: prints key=value lines, changes nothing.
printf 'model=%s\n' "$(tr -d '\000' </proc/device-tree/model 2>/dev/null)"
printf 'secboot=%s\n' "$(cat /sys/devices/platform/lpgpr/secboot 2>/dev/null)"
printf 'os_version=%s\n' "$(sed -n 's/^IMG_VERSION=//p' /etc/os-release 2>/dev/null | tr -d '"' | head -n 1)"
printf 'os_name=%s\n' "$(sed -n 's/^PRETTY_NAME=//p' /etc/os-release 2>/dev/null | tr -d '"' | head -n 1)"
# shellcheck disable=SC2046
set -- $(df -Pk /home 2>/dev/null | tail -n 1)
printf 'home_avail_kb=%s\n' "${4:-}"
if [ -d /home/root/omarkable ]; then echo omk_dir=1; else echo omk_dir=0; fi
if [ -d /home/root/omarkable/root ]; then echo omk_root=1; else echo omk_root=0; fi
if [ -f /home/root/omarkable/payload/device/uninstall-light.sh ]; then echo omk_uninstall=1; else echo omk_uninstall=0; fi
# The tablet's own battery and charger, by name: other supplies (the Marker pen) also report a capacity.
printf 'battery_capacity=%s\n' "$(cat /sys/class/power_supply/max1726x_battery/capacity 2>/dev/null)"
printf 'battery_status=%s\n' "$(cat /sys/class/power_supply/max1726x_battery/status 2>/dev/null)"
printf 'charger_status=%s\n' "$(cat /sys/class/power_supply/max77963-charger/status 2>/dev/null)"
printf 'charger_online=%s\n' "$(cat /sys/class/power_supply/max77963-charger/online 2>/dev/null)"
# For full mode and the uninstaller: the system's ID, a finished light install, a running light
# session (its transient unit file exists only while the unit is loaded), full mode's files and the
# reMarkable's automatic-update setting ([General] AutoUpdate; empty = absent = on).
printf 'os_id=%s\n' "$(sed -n 's/^ID=//p' /etc/os-release 2>/dev/null | tr -d '"' | head -n 1)"
if [ -f /home/root/omarkable/state/installed ]; then echo omk_installed=1; else echo omk_installed=0; fi
if [ -f /run/systemd/transient/omarkable-session.service ]; then echo omk_session=1; else echo omk_session=0; fi
if [ -d /home/root/omarkable/full ]; then echo full_dir=1; else echo full_dir=0; fi
for f in /home/root/omarkable/full/state/installed-root_*.env; do
  [ -f "$f" ] && printf 'full_installed=%s\n' "$(basename "$f" .env | sed 's/^installed-//')"
done
printf 'auto_update=%s\n' "$(awk -F= '/^\[/ { g = $0; next } g == "[General]" && $1 == "AutoUpdate" { print $2 }' /home/root/.config/remarkable/xochitl.conf 2>/dev/null | head -n 1)"
# The stock kernel and the display engine's entry points (the names of bridge/src/engine.c and
# full/install-full.sh, compared by tools/compat/tests): engine_abi 3 or 4 is the swapBuffers overload
# the bridge will call, 0 means the engine lacks one it needs, empty means it could not be read.
printf 'stock_kernel=%s\n' "$(cat /proc/sys/kernel/osrelease 2>/dev/null)"
e=/usr/lib/plugins/scenegraph/libqsgepaper.so
if [ -f "$e" ] && command -v strings >/dev/null 2>&1; then
  s=$(strings -n 8 "$e" 2>/dev/null | grep -x -F -e _ZN13EPFramebuffer8instanceEv \
    -e _ZN13EPFramebuffer11swapBuffersE5QRect12EPScreenMode6QFlagsINS_10UpdateFlagEE \
    -e _ZN13EPFramebuffer11swapBuffersE5QRect13EPContentType12EPScreenMode6QFlagsINS_10UpdateFlagEE || true)
  case $s in
    *_ZN13EPFramebuffer8instanceEv*)
      case $s in *_ZN13EPFramebuffer11swapBuffersE5QRect12EPScreenMode6QFlagsINS_10UpdateFlagEE*) a=3 ;; *_ZN13EPFramebuffer11swapBuffersE5QRect13EPContentType12EPScreenMode6QFlagsINS_10UpdateFlagEE*) a=4 ;; *) a=0 ;; esac ;;
    *) a=0 ;;
  esac
  printf 'engine_abi=%s\n' "$a"
else
  echo engine_abi=
fi
echo omk-probe-end

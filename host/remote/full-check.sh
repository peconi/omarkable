# Runs ON the tablet in omarkable full mode (POSIX sh). Read-only: is this full mode, which slot runs,
# its boot error counter, and whether omarkable-boot-ok acknowledged this start (it writes
# /run/omarkable/boot-ok after SSH, the USB network and the panel are up, docs/full-mode.md).
printf 'os_id=%s\n' "$(sed -n 's/^ID=//p' /etc/os-release 2>/dev/null | tr -d '"' | head -n 1)"
rp=$(cat /sys/devices/platform/lpgpr/root_part 2>/dev/null)
printf 'root_part=%s\n' "$rp"
case $rp in a | b) printf 'errcnt=%s\n' "$(cat "/sys/devices/platform/lpgpr/root${rp}_errcnt" 2>/dev/null)" ;; esac
printf 'swu_applied=%s\n' "$(cat /sys/devices/platform/lpgpr/swu_applied 2>/dev/null)"
if [ -e /run/omarkable/boot-ok ]; then echo boot_ok=1; else echo boot_ok=0; fi
if [ -e /run/omarkable/panel-ready ]; then echo panel_ready=1; else echo panel_ready=0; fi
printf 'kernel_release=%s\n' "$(cat /proc/sys/kernel/osrelease 2>/dev/null)"
echo omk-full-check-end

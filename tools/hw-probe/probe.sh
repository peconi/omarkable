#!/bin/sh
# shellcheck disable=SC2010  # sysfs names are plain, so ls | grep is fine here
# omarkable hw-probe: read-only hardware inventory of a reMarkable Paper Pro (ferrari).
#
# Safe to run as root on the stock OS, in the omarkable chroot or in full mode:
#   - it only READS /proc, /sys, /dev listings, the device tree and the kernel log;
#   - it never loads modules, writes sysfs, touches fuses, starts or stops services;
#   - it never reads /sys/power/wakeup_count (that read can block) or /dev/hwrng;
#   - it never reads the sleep monitor's sample_buffer (each read consumes a sample
#     that reMarkable's own metrics service collects);
#   - it prints no serial numbers, MAC addresses, Bluetooth addresses or keys
#     (soc0 serial/machine_id, keyboard serials and srk_hash are skipped, and any
#     MAC-shaped string is masked on the way out).
# Works with BusyBox sh (stock OS) and bash. Usage: sh probe.sh [--brief]
#
# MIT License, part of omarkable (https://github.com/peconi/omarkable).

BRIEF=0
[ "${1:-}" = "--brief" ] && BRIEF=1
DT=/sys/firmware/devicetree/base
LC_ALL=C
export LC_ALL

# read a file, strip NULs, empty if unreadable
r() { [ -r "$1" ] && tr -d '\000' < "$1" 2>/dev/null; }
# key: value line, only when the value is not empty
kv() { [ -n "$2" ] && printf '  %-28s %s\n' "$1" "$2"; }
sec() { printf '\n== %s\n' "$1"; }
have() { command -v "$1" >/dev/null 2>&1; }
# run a command with a time limit when timeout(1) exists (BusyBox and coreutils both have it)
tmo() { if have timeout; then timeout "$@"; else shift; "$@"; fi; }
# device-tree node status ("okay" when the property is absent)
dtstatus() { if [ -d "$DT$1" ]; then s=$(r "$DT$1/status"); echo "${s:-okay}"; else echo "absent"; fi; }
# is a driver bound to a platform device whose name contains $1
bound() { for d in /sys/bus/platform/drivers/*/; do ls "$d" 2>/dev/null | grep -q -- "$1" && { basename "$d"; return 0; }; done; return 1; }
# module available: builtin, loaded or present as a file
modstate() {
  m=$1; kr=$(uname -r)
  if grep -q "/$m.ko" "/lib/modules/$kr/modules.builtin" 2>/dev/null; then echo built-in
  elif grep -q "^$(echo "$m" | tr - _) " /proc/modules 2>/dev/null; then echo loaded
  elif find "/lib/modules/$kr" -name "$m.ko*" 2>/dev/null | grep -q .; then echo module
  else echo absent; fi
}

main() {
echo "omarkable hw-probe (read-only) $(date -u '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null)"

sec "Identity"
kv model "$(r $DT/model)"
kv compatible "$(r $DT/compatible | tr '\000' ' ')"
kv soc_id "$(r /sys/devices/soc0/soc_id)"
kv soc_family "$(r /sys/devices/soc0/family)"
kv soc_revision "$(r /sys/devices/soc0/revision)"
kv kernel "$(uname -r)"
kv os "$(grep -E '^(PRETTY_NAME|IMG_VERSION)=' /etc/os-release 2>/dev/null | cut -d= -f2 | tr -d '"' | tr '\n' ' ')"
kv uptime "$(cut -d' ' -f1 /proc/uptime) s"

sec "CPU"
kv cores "$(grep -c '^processor' /proc/cpuinfo)"
kv cpu_part "$(grep -m1 'CPU part' /proc/cpuinfo | awk '{print $NF}') (0xd03 = Cortex-A53)"
kv features "$(grep -m1 Features /proc/cpuinfo | cut -d: -f2)"
P=/sys/devices/system/cpu/cpufreq/policy0
kv cpufreq_driver "$(r $P/scaling_driver)"
kv governor "$(r $P/scaling_governor)"
kv governors "$(r $P/scaling_available_governors)"
kv frequencies_khz "$(r $P/scaling_available_frequencies)"
kv min_max_khz "$(r $P/scaling_min_freq) / $(r $P/scaling_max_freq)"
kv cur_khz "$(r $P/scaling_cur_freq)"
kv transition_ns "$(r $P/cpuinfo_transition_latency)"
[ -r $P/stats/time_in_state ] && kv time_in_state_10ms "$(tr '\n' ' ' < $P/stats/time_in_state)"
for o in "$DT"/opp-table/opp-*; do
  [ -r "$o/opp-hz" ] || continue
  hz=$(hexdump -v -e '/1 "%02x"' "$o/opp-hz"); uv=$(hexdump -v -e '/1 "%02x"' "$o/opp-microvolt")
  kv "opp $(basename "$o")" "$(( 0x$hz / 1000000 )) MHz at $(( 0x$uv / 1000 )) mV"
done
kv speed_grade_log "$(dmesg 2>/dev/null | grep -m1 'speed grade' | sed 's/^\[[^]]*\] //')"
kv cpuidle_driver "$(r /sys/devices/system/cpu/cpuidle/current_driver) / $(r /sys/devices/system/cpu/cpuidle/current_governor)"
for s in /sys/devices/system/cpu/cpu0/cpuidle/state*; do
  [ -d "$s" ] && kv "idle $(basename "$s")" "$(r "$s/name"), exit latency $(r "$s/latency") us, target residency $(r "$s/residency") us"
done

sec "Memory and storage"
kv MemTotal "$(grep MemTotal /proc/meminfo | awk '{print $2" kB"}')"
kv MemAvailable "$(grep MemAvailable /proc/meminfo | awk '{print $2" kB"}')"
kv CmaTotal "$(grep CmaTotal /proc/meminfo | awk '{print $2" kB"}')"
kv swap "$(awk 'NR>1{printf "%s %s kB; ", $1, $3}' /proc/swaps)"
kv zram_algorithm "$(r /sys/block/zram0/comp_algorithm)"
sz=$(r /sys/block/mmcblk0/size); [ -n "$sz" ] && kv emmc_bytes "$((sz * 512))"
kv emmc_name "$(r /sys/block/mmcblk0/device/name)"
kv emmc_rpmb "$([ -e /dev/mmcblk0rpmb ] && echo present || echo absent)"
for c in /sys/bus/mmc/devices/mmc*; do
  [ -d "$c" ] || continue
  # CID fields except the serial number; life-time estimates from EXT_CSD
  kv "mmc $(basename "$c")" "type=$(r "$c/type") name=$(r "$c/name") manfid=$(r "$c/manfid") oemid=$(r "$c/oemid") rev=$(r "$c/rev") fwrev=$(r "$c/fwrev") hwrev=$(r "$c/hwrev") date=$(r "$c/date")"
  [ -r "$c/life_time" ] && kv "mmc $(basename "$c") wear" "life_time=$(r "$c/life_time") (A/B, 0x01 = 0-10 % used) pre_eol=$(r "$c/pre_eol_info") (0x01 normal)"
done
kv mmc_timing_log "$(dmesg 2>/dev/null | grep -E 'new .*(HS400|HS200|high speed|ultra high speed).* (MMC|SDIO) card' | sed 's/^\[[^]]*\] //' | tr '\n' ';')"
[ -r /sys/kernel/debug/mmc0/ios ] && kv mmc0_ios "$(grep -E 'clock|timing spec|bus width' /sys/kernel/debug/mmc0/ios | tr -s ' \t' ' ' | tr '\n' ';')"
kv tun_loop_fuse "tun=$([ -e /dev/net/tun ] && echo y || echo n) loop=$([ -e /dev/loop-control ] && echo y || echo n) fuse=$([ -e /dev/fuse ] && echo y || echo n)"

sec "Device tree: SoC blocks (status in this device tree)"
for n in /gpu@38000000 /vpu_g1@38300000 /vpu_g2@38310000 /vpu_h1@38320000 /vpu_v4l2 \
         /soc@0/blk-ctrl@38330000 /soc@0/pcie@33800000 /soc@0/bus@32c00000/pcie-phy@32f00000 \
         /soc@0/bus@30800000/ethernet@30be0000 /soc@0/bus@30800000/mailbox@30aa0000 \
         /soc@0/bus@30800000/crypto@30900000 /soc@0/bus@30800000/crypto@30900000/jr@1000 \
         /soc@0/bus@30800000/crypto@30900000/jr@2000 /soc@0/bus@30800000/crypto@30900000/jr@3000 \
         /soc@0/bus@30000000/snvs@30370000 /soc@0/bus@30000000/efuse@30350000 /soc@0/bus@30000000/tmu@30260000 \
         /soc@0/bus@30000000/watchdog@30280000 /soc@0/bus@32c00000/csi@32e20000 /soc@0/bus@32c00000/mipi-csi@32e30000 \
         /soc@0/bus@32c00000/lcdif@32e00000 /soc@0/bus@32c00000/mipi_dsi@32e10000 \
         /soc@0/bus@32c00000/usb@32e40000 /soc@0/bus@32c00000/usb@32e50000 /soc@0/nand-controller@33002000 \
         /soc@0/bus@30800000/spi@30bb0000 /soc@0/bus@30000000/spba-bus@30000000/audio-controller@30080000 \
         /soc@0/bus@30000000/spba-bus@30000000/sai@30010000 /soc@0/bus@30000000/spba-bus@30000000/spdif@30090000 \
         /soc@0/bus@30400000/pwm@30660000 /soc@0/ddr-pmu@3d800000 /busfreq /firmware/optee; do
  kv "${n##*/}" "$(dtstatus "$n")"
done
if [ "$BRIEF" = 0 ]; then
  sec "Device tree: every node with a compatible string (path | compatible | status)"
  find "$DT/" -name compatible 2>/dev/null | sort | while read -r c; do
    d=${c%/compatible}; st=$(r "$d/status")
    echo "  ${d#$DT} | $(tr '\000' ',' < "$c" | sed 's/,$//') | ${st:-okay}"
  done
  sec "Bound platform drivers"
  for d in /sys/bus/platform/drivers/*; do
    devs=$(ls "$d" 2>/dev/null | grep -v -E '^(bind|unbind|uevent|module|new_id|remove_id)$' | tr '\n' ' ')
    [ -n "$devs" ] && echo "  $(basename "$d"): $devs"
  done
fi

sec "I2C and SPI peripherals"
for d in /sys/bus/i2c/devices/*-*; do
  [ -r "$d/name" ] && kv "i2c $(basename "$d")" "$(r "$d/name") (driver: $(basename "$(readlink "$d/driver" 2>/dev/null)" 2>/dev/null))"
done
for d in /sys/bus/spi/devices/*; do
  [ -e "$d" ] && kv "spi $(basename "$d")" "$(r "$d/modalias") (driver: $(basename "$(readlink "$d/driver" 2>/dev/null)" 2>/dev/null))"
done
for d in /sys/bus/sdio/devices/*; do
  [ -e "$d" ] && kv "sdio $(basename "$d")" "vendor $(r "$d/vendor") device $(r "$d/device") (driver: $(basename "$(readlink "$d/driver" 2>/dev/null)" 2>/dev/null))"
done

sec "Security: CAAM, RNG, trusted keys"
kv caam_driver "$(bound 30900000.crypto || echo 'not bound')"
kv caam_job_rings_bound "$(ls /sys/bus/platform/drivers/caam_jr 2>/dev/null | grep -c '\.jr$')"
kv caam_algorithms "$(grep -c 'driver.*-caam' /proc/crypto) registered (/proc/crypto)"
kv caam_algos "$(awk -F': ' '/^name/{n=$2}/^driver/{if($2 ~ /caam$/) printf "%s ", n}' /proc/crypto | tr ' ' '\n' | grep -v -E 'authenc|echainiv|seqiv' | sort -u | tr '\n' ' ')"
kv armv8_ce_algos "$(awk -F': ' '/^name/{n=$2}/^driver/{if($2 ~ /-ce$/) printf "%s ", n}' /proc/crypto)"
kv xts_aes_used_by_dmcrypt "$(awk -F': ' '/^name/{n=$2}/^driver/{d=$2}/^priority/{if(n=="xts(aes)") printf "%s(prio %s) ", d, $2}' /proc/crypto)"
kv hwrng "$(r /sys/class/misc/hw_random/rng_current) (available: $(r /sys/class/misc/hw_random/rng_available))"
kv caam_keygen "$([ -e /dev/caam-keygen ] && echo '/dev/caam-keygen present (black keys and blobs)' || echo absent)"
kv trusted_source "$(tr ' ' '\n' < /proc/cmdline | grep '^trusted.source=' | cut -d= -f2)"
kv kernel_key_types "$(awk '{print $8}' /proc/keys 2>/dev/null | sort | uniq -c | awk '{printf "%s x%s, ", $2, $1}')"
sec "Security: OP-TEE (TrustZone)"
kv optee_driver "$(bound firmware:optee || echo 'not bound')"
kv tee_devices "$(ls /dev/tee* 2>/dev/null | tr '\n' ' ')"
kv tee_bus_devices "$(ls /sys/bus/tee/devices 2>/dev/null | tr '\n' ' ')"
kv tee_supplicant "$(pidof tee-supplicant >/dev/null 2>&1 && echo running || echo 'not running')"
kv user_TAs "$(ls /lib/optee_armtz /usr/lib/optee_armtz 2>/dev/null | grep '\.ta$' | tr '\n' ' ')"
kv optee_log "$(dmesg 2>/dev/null | grep -i -m2 'optee: revision\|optee: version' | sed 's/^\[[^]]*\] //' | tr '\n' ' ')"
sec "Security: SNVS, watchdog, boot state (reMarkable lpgpr)"
kv snvs "rtc=$(bound snvs-rtc-lp >/dev/null && echo bound || echo no) pwrkey=$(bound snvs-powerkey >/dev/null && echo bound || echo no) lpgpr=$(bound snvs-lpgpr >/dev/null && echo bound || echo no)"
kv rtc0 "$(r /sys/class/rtc/rtc0/name)"
W=/sys/class/watchdog/watchdog0
kv watchdog "$(r $W/identity) timeout=$(r $W/timeout)s state=$(r $W/state) bootstatus=$(r $W/bootstatus)"
L=/sys/devices/platform/lpgpr
for a in secboot lock_dirty device_type arb_index root_part boot_flow facmode shutdown_state srk1 srk2 srk3 srk4; do
  kv "lpgpr $a" "$(r $L/$a)"
done
kv reboot_reason_btc "$(r /sys/devices/platform/boot-time-counter/time_ms) ms (boot time counter)"

sec "Graphics, video, coprocessor"
kv gpu_dt "$(dtstatus /gpu@38000000)"
kv gpu_driver "$(bound 38000000.gpu || echo none) $( [ -e /dev/galcore ] && echo galcore)"
kv drm_cards "$(ls /sys/class/drm 2>/dev/null | tr '\n' ' ')"
kv render_node "$(ls /dev/dri/renderD* 2>/dev/null || echo none)"
kv vpu_dt "g1=$(dtstatus /vpu_g1@38300000) g2=$(dtstatus /vpu_g2@38310000) h1=$(dtstatus /vpu_h1@38320000)"
kv video_devices "$(ls /dev/video* 2>/dev/null | tr '\n' ' ')"
kv remoteproc "$(ls /sys/class/remoteproc 2>/dev/null | tr '\n' ' ')"
kv m4_mailbox_dt "$(dtstatus /soc@0/bus@30800000/mailbox@30aa0000) (driver: $(bound 30aa0000.mailbox || echo none))"
kv rpmsg "$(ls /sys/bus/rpmsg/devices 2>/dev/null | tr '\n' ' ')"
kv fpga_manager "$(r /sys/class/fpga_manager/fpga0/name) state=$(r /sys/class/fpga_manager/fpga0/state)"

sec "Power: battery, charger, sleep"
B=/sys/class/power_supply/max1726x_battery
for a in status capacity voltage_now voltage_ocv current_now current_avg power_now power_avg charge_now charge_full cycle_count temp health time_to_empty_avg time_to_full_now; do
  kv "battery $a" "$(r $B/$a)"
done
kv battery_note "charge_* are 1S-equivalent (driver multiplies by cell-count 2); voltage_* is the 2S pack; current_* is pack current"
for s in /sys/class/power_supply/*; do
  [ "$s" = "$B" ] && continue
  kv "supply $(basename "$s")" "type=$(r "$s/type") online=$(r "$s/online") status=$(r "$s/status") capacity=$(r "$s/capacity") mode=$(r "$s/charger_mode") v=$(r "$s/voltage_now")"
done
kv sleep_states "$(r /sys/power/state)"
kv mem_sleep "$(r /sys/power/mem_sleep)"
kv autosleep "$(r /sys/power/autosleep)"
kv wake_locks_held "$(r /sys/power/wake_lock)"
kv hibernation_image "$(r /sys/power/image_size) bytes, resume=$(r /sys/power/resume)"
kv suspend_stats "success=$(r /sys/power/suspend_stats/success) fail=$(r /sys/power/suspend_stats/fail)"
kv sleep_monitor_last "$(r /sys/devices/platform/sleep-monitor/last_sleep_state)"
kv busfreq "$(r /sys/devices/platform/busfreq/enable 2>/dev/null) | $(r /sys/devices/platform/busfreq/time_in_mode 2>/dev/null)"
for z in /sys/class/thermal/thermal_zone*; do
  [ -d "$z" ] || continue
  t=""; for tp in "$z"/trip_point_*_temp; do [ -r "$tp" ] && t="$t $(r "$tp")($(r "${tp%_temp}_type"))"; done
  kv "thermal $(r "$z/type")" "$(r "$z/temp") m°C, policy $(r "$z/policy"), trips:$t"
done
for c in /sys/class/thermal/cooling_device*; do
  [ -d "$c" ] && kv "cooling $(basename "$c")" "$(r "$c/type") state $(r "$c/cur_state")/$(r "$c/max_state")"
done
for b in /sys/class/backlight/*; do
  [ -d "$b" ] && kv "backlight $(basename "$b")" "$(r "$b/brightness")/$(r "$b/max_brightness") (actual $(r "$b/actual_brightness"))"
done
for h in /sys/class/hwmon/hwmon*; do
  [ -d "$h" ] || continue
  v=""; for f in "$h"/temp*_input "$h"/in*_input; do [ -r "$f" ] && v="$v $(basename "$f")=$(r "$f")"; done
  kv "hwmon $(r "$h/name")" "${v:- (no inputs)}"
done

sec "Sensors and input"
for i in /sys/bus/iio/devices/iio:device*; do
  [ -d "$i" ] || continue
  ch=$(ls "$i" | grep -E '_raw$|_input$' | tr '\n' ' ')
  kv "iio $(basename "$i")" "$(r "$i/name") freq=$(r "$i/sampling_frequency") avail=[$(r "$i/sampling_frequency_available")] $ch"
done
grep -E '^N: Name=' /proc/bus/input/devices | sed 's/^N: Name=/  input: /'
kv leds "$(ls /sys/class/leds 2>/dev/null | tr '\n' ' ')"
kv nfc_ctn730 "$([ -e /dev/ctn730 ] && echo '/dev/ctn730 present' || echo absent) (pen charger: $(r /sys/class/power_supply/nfc-marker-battery/status))"

sec "USB: device mode (gadget) and host mode (OTG)"
for u in /sys/class/udc/*; do [ -e "$u" ] && kv "udc $(basename "$u")" "state=$(r "$u/state") speed=$(r "$u/current_speed") function=$(r "$u/function")"; done
for g in /sys/kernel/config/usb_gadget/*; do
  [ -d "$g" ] || continue
  kv "gadget $(basename "$g")" "udc=$(r "$g/UDC") functions=$(ls "$g/functions" 2>/dev/null | tr '\n' ' ')"
done
kv gadget_functions_builtin "$(grep -o 'usb_f_[a-z_0-9]*' "/lib/modules/$(uname -r)/modules.builtin" 2>/dev/null | sort -u | tr '\n' ' ')"
kv gadget_functions_modules "$(find "/lib/modules/$(uname -r)" -name 'usb_f_*' 2>/dev/null | sed 's#.*/##; s#\.ko.*##' | tr '\n' ' ')"
for p in /sys/class/typec/port*; do
  [ -d "$p" ] || continue
  kv "typec $(basename "$p")" "port_type=$(r "$p/port_type") power_role=$(r "$p/power_role") data_role=$(r "$p/data_role") op_mode=$(r "$p/power_operation_mode") preferred=$(r "$p/preferred_role")"
done
for s in /sys/class/usb_role/*; do [ -e "$s" ] && kv "usb_role $(basename "$s")" "$(r "$s/role")"; done
kv charger_otg_mode "$(r /sys/class/power_supply/max77963-charger/charger_mode) (OTG Supply = the charger boosts VBUS for a device)"
kv usb_host_devices "$(ls /sys/bus/usb/devices 2>/dev/null | tr '\n' ' ')"
for m in usbcore ehci-hcd ci_hdrc usb-storage uas usbhid hid-generic hidraw cdc_ether cdc_ncm r8152 ax88179_178a asix uvcvideo cdc-acm btusb typec_fusb303b fusb303b; do
  printf '  %-28s %s\n' "class driver $m" "$(modstate "$m")"
done
kv hidraw_class "$([ -d /sys/class/hidraw ] && echo present || echo absent)"

sec "Wireless"
for n in /sys/class/net/*; do
  [ -e "$n/device" ] || continue
  kv "net $(basename "$n")" "driver=$(basename "$(readlink "$n/device/driver" 2>/dev/null)" 2>/dev/null) operstate=$(r "$n/operstate")"
done
if have iw; then
  kv wlan0_power_save "$(tmo 5 iw dev wlan0 get power_save 2>/dev/null | cut -d: -f2)"
  PH=$(tmo 5 iw dev wlan0 info 2>/dev/null | awk '/wiphy/{print "phy#"$2}')
  if [ -n "$PH" ]; then
    tmo 5 iw "$PH" info 2>/dev/null > /tmp/omk-hwprobe-iw.$$ || true
    kv bands "$(grep -E '^\s*Band [0-9]' /tmp/omk-hwprobe-iw.$$ | tr -d '\t:' | tr '\n' ' ')"
    kv ht_vht_he "HT=$(grep -c 'HT Capabilities' /tmp/omk-hwprobe-iw.$$) VHT=$(grep -c 'VHT Capabilities' /tmp/omk-hwprobe-iw.$$) HE=$(grep -c 'HE Iftypes\|HE MAC Capabilities' /tmp/omk-hwprobe-iw.$$)"
    kv iftypes "$(sed -n '/Supported interface modes/,/[a-z]:$/p' /tmp/omk-hwprobe-iw.$$ | grep '\*' | sed 's/.*\* //' | tr '\n' ' ')"
    kv ciphers "$(sed -n '/Supported Ciphers/,/Available Antennas\|Supported interface/p' /tmp/omk-hwprobe-iw.$$ | grep '\*' | sed 's/.*\* //; s/ (.*//' | tr '\n' ' ')"
    kv wowlan "$(sed -n '/WoWLAN support/,/^\s*[A-Z][a-z].*:$/p' /tmp/omk-hwprobe-iw.$$ | grep '\*' | sed 's/.*\* //' | tr '\n' ';')"
    kv wowlan_now "$(tmo 5 iw "$PH" wowlan show 2>/dev/null | tr '\n' ' ')"
    rm -f /tmp/omk-hwprobe-iw.$$
  fi
fi
kv rfkill "$(for k in /sys/class/rfkill/rfkill*; do [ -d "$k" ] && printf '%s(%s soft=%s hard=%s) ' "$(r "$k/name")" "$(r "$k/type")" "$(r "$k/soft")" "$(r "$k/hard")"; done)"
kv bt_dt "$(dtstatus /soc@0/bus@30800000/spba-bus@30800000/serial@30880000/bluetooth) ($(r $DT/soc@0/bus@30800000/spba-bus@30800000/serial@30880000/bluetooth/compatible))"
kv bt_hci "$(ls /sys/class/bluetooth 2>/dev/null | tr '\n' ' ')"
if have hciconfig && [ -d /sys/class/bluetooth/hci0 ]; then
  tmo 5 hciconfig -a hci0 2>/dev/null | grep -E 'HCI Version|LMP Version|Manufacturer|Bus:' | sed 's/^\s*/  bt: /'
fi
if have btmgmt && [ -d /sys/class/bluetooth/hci0 ]; then
  tmo 5 btmgmt --index 0 info </dev/null 2>/dev/null | grep -E 'version|supported settings|current settings' | sed 's/^\s*/  bt: /'
fi
kv wlan_bt_firmware "$(ls /lib/firmware/nxp 2>/dev/null | tr '\n' ' ')"

sec "Kernel log highlights"
dmesg 2>/dev/null | grep -i -E 'caam|optee|speed grade|fusb303b|imx-cpufreq|busfreq|sleep_monitor|sleep-monitor|Enter (s2idle|deep|hibernate)|Exit (s2idle|deep)|PM: suspend|max77963|ctn730|btnxpuart|wlan: (FW|Driver)' \
  | sed 's/^\[[^]]*\] //' | tail -n 40 | sed 's/^/  /'
}

# Mask anything that looks like a MAC or Bluetooth address on the way out.
main 2>/dev/null | sed -E 's/([0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}/XX:XX:XX:XX:XX:XX/g'

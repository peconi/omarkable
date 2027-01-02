#!/bin/sh
# Fake full/install-full.sh for the host tests: the real command line (commands, --execute,
# --plan-id, --confirm, --auto-update, --from), plan ids, typed phrases, BLOCKED/REFUSED,
# NOTHING_TO_DO and the completion markers, acting on the fake tablet's files ($FAKE_DEV,
# $FAKE_DEVCFG). Each call is recorded in device-scripts.log. The real script's own logic is
# tested in full/tests/test-install-full.sh.
H=$FAKE_DEV/home/root/omarkable
F=$H/full
X=$FAKE_DEV/home/root/.config/remarkable/xochitl.conf
cmd=plan execute=0 pid='' confirm='' au='' from='' kernel='' sub='' persist='' bk=''
D=$FAKE_DEV/home/omarkable
# the launcher's startup unit on the running reMarkable root (launcher install --persist)
LU=$FAKE_DEV/stock-root/etc/systemd/system/omarkable-stock-launcher.service
while [ $# -gt 0 ]; do
  case $1 in
    prepare | plan | install | switch | status | uninstall | storage) cmd=$1 ;;
    launcher) cmd=launcher; sub=$2; shift ;;
    bootloader) cmd=bootloader-$2; shift
      if [ "$cmd" = bootloader-setting ]; then sub=$2; shift; fi ;;
    --persist) persist=1 ;;
    remove) sub=remove ;;
    --execute) execute=1 ;;
    --plan-id) pid=$2; shift ;;
    --confirm) confirm=$2; shift ;;
    --auto-update) au=$2; shift ;;
    --from) from=$2; shift ;;
    --kernel) kernel=$2; shift ;;
    --backup) bk=$2; shift ;;
    *) echo "fake install-full: unknown argument $1" >&2; exit 2 ;;
  esac
  shift
done
[ "$cmd" = plan ] && cmd=install
[ "$cmd" = launcher ] && cmd="launcher-$sub${persist:+-persist}"
[ "$cmd" = bootloader-setting ] && cmd="bootloader-setting-$sub"
printf 'install-full %s execute=%s plan-id=%s confirm=%s auto-update=%s kernel=%s%s%s\n' "$cmd" "$execute" "$pid" "$confirm" "$au" "$kernel" "${bk:+ backup=$bk}" "${from:+ from=$from}" >>"$FAKE_LOG_DIR/device-scripts.log"
KREL_OMK=6.12.49-omarkable-3.29.1.0 KREL_STOCK=6.12.49+git-imx8mm-ferrari-geadc2c7b4701
autoupd() { if grep -q '^AutoUpdate=false' "$X" 2>/dev/null; then echo off; else echo on; fi; }
slot_b() { cat "$FAKE_DEVCFG/slot_b" 2>/dev/null || echo stock; }
blocked=''
block() { echo "BLOCKED: $*"; blocked=1; }
# Full mode's boot partition against the reMarkable OS's ($FAKE_DEVCFG/bootloader: absent or equal =
# the same area; differ = a pinned source, every guard passes; unpinned = a source no pin lists;
# guard = a pinned source whose guard fails; chord = the chord's installer predates the guard (codes: the
# kind's own, or FAKE_OFFER_CODE; none prints no code line); oldpayload = a payload without bootloader status; weird = a
# status whose bootloader_aligned is neither yes nor no). $FAKE_DEVCFG/bootloader_target unknown: the
# switch's guard would refuse full mode's area as it is; $FAKE_DEVCFG/bootloader_marker OP: a bootloader
# write that did not finish (both block the switch like the real guard).
ba() { cat "$FAKE_DEVCFG/bootloader" 2>/dev/null || echo equal; }
ba_marker() { cat "$FAKE_DEVCFG/bootloader_marker" 2>/dev/null; }
ba_known() { if [ -n "$(ba_marker)" ] || { [ "$(ba)" != equal ] && [ "$(cat "$FAKE_DEVCFG/bootloader_target" 2>/dev/null)" = unknown ]; }; then echo no; else echo yes; fi; }
# the reason code line (FAKE_OFFER_CODE=none: a status with no code line at all)
ba_code() { [ "${FAKE_OFFER_CODE:-$1}" = none ] || echo "bootloader_align_offer_code=${FAKE_OFFER_CODE:-$1}"; }
ba_set() { v=$(sed -n 's/^align=//p' "$F/state/bootloader.env" 2>/dev/null); case $v in auto) echo yes ;; off) echo no ;; *) echo ask ;; esac; }
ba_inv() {
  echo "bootloader_source=mmcblk0boot0 (started the running reMarkable OS on root_a) u-boot=2025.04-ge5f45eb01208 sha256=aaaa"
  echo "bootloader_target=mmcblk0boot1 (starts root_b, full mode) u-boot=2025.04-gcaca3f2591c5 sha256=bbbb"
  case $(ba) in equal) echo bootloader_aligned=yes ;; weird) echo bootloader_aligned=maybe ;; *) echo bootloader_aligned=no ;; esac
  echo "bootloader_setting=$(ba_set)"
  if [ "$(ba)" = unpinned ]; then echo bootloader_source_pinned=no; else echo bootloader_source_pinned=3.30.0.121; fi
}
case $cmd in
  status) echo "stock_auto_update=$(autoupd)"; exit 0 ;;
  bootloader-status)
    [ "$(ba)" = oldpayload ] && { echo "bootloader takes status, align or restore" >&2; exit 2; }
    # like ssh without -n: the remote side gets (and here takes) whatever the host's stdin still holds
    [ -t 0 ] || cat >/dev/null 2>&1
    ba_inv
    echo "bootloader_target_known=$(ba_known)"
    [ -n "$(ba_marker)" ] && echo "bootloader_write_unfinished=$(ba_marker)"
    case $(ba) in
      differ) echo bootloader_align_offer=yes ;;
      unpinned) echo bootloader_align_offer=no; echo "bootloader_align_offer_reason=the reMarkable OS's imx-boot (release 3.31.0.1) is not one of reMarkable's imx-boot files omarkable lists (full/lib/imx-boot.sha256)"
        ba_code unpinned ;;
      guard) echo bootloader_align_offer=no; echo "bootloader_align_offer_reason=/dev/mmcblk0boot0 does not hold the running reMarkable OS's /boot/u-boot.itb (TF-A, OP-TEE, U-Boot) at 384 KiB"
        ba_code source-check ;;
      chord) echo bootloader_align_offer=no; echo "bootloader_align_offer_reason=the Type Folio chord's installer /home/root/omarkable/payload/full/install-full.sh predates the bootloader guard"
        ba_code chord-outdated ;;
    esac
    # $FAKE_DEVCFG/bootloader_after_status: the areas change right after this status (before the align plan)
    [ -f "$FAKE_DEVCFG/bootloader_after_status" ] && mv -f "$FAKE_DEVCFG/bootloader_after_status" "$FAKE_DEVCFG/bootloader"
    exit 0 ;;
  bootloader-setting-*)
    case $sub in yes) v=auto ;; no) v=off ;; ask) v=ask ;; *) echo "bootloader setting takes yes, no or ask" >&2; exit 2 ;; esac
    mkdir -p "$F/state" && printf 'align=%s\n' "$v" >"$F/state/bootloader.env"
    echo "OMK_BOOTLOADER_SETTING=$sub"; exit 0 ;;
  bootloader-align)
    ba_inv
    [ -f "$F/state/installed-root_b.env" ] || block "full mode is not installed on root_b"
    [ "$(ba)" = guard ] && block "/dev/mmcblk0boot0 does not hold the running reMarkable OS's /boot/u-boot.itb (TF-A, OP-TEE, U-Boot) at 384 KiB"
    [ -n "${FAKE_ALIGN_PLAN_UNPINNED:-}" ] && echo bootloader_source_pinned=no
    if [ "$(ba)" = equal ] && [ -z "$(ba_marker)" ]; then echo "NOTHING_TO_DO: /dev/mmcblk0boot1 already holds the reMarkable OS's imx-boot"; exit 0; fi
    if [ "$(ba)" = equal ]; then echo "would write: clear the unfinished-write marker"; else echo "would write: save /dev/mmcblk0boot1 whole, then copy the reMarkable OS's imx-boot area"; fi
    phrase="ALIGN boot1"; [ -n "${FAKE_ALIGN_NOPHRASE:-}" ] && phrase="" ;;
  prepare)
    [ -d "$H/root" ] || { echo "BLOCKED: no light-mode Arch Linux ARM root at $H/root"; echo "REFUSED: fix every BLOCKED line above first."; exit 3; }
    if [ "$execute" = 0 ]; then echo "would write: build the image"; echo "To build exactly this: install-full.sh prepare --execute"; exit 0; fi
    [ -n "${FAKE_PREPARE_FAIL:-}" ] && { echo "prepare failed; nothing outside $F was changed" >&2; exit 6; }
    [ -n "${FAKE_PREPARE_TOOBIG:-}" ] && { echo "full mode's system does not fit its slot: 3184 MiB measured, the budget is 3051 MiB: 133 MiB over." >&2; echo "    sudo env OMARCHY_ALLOW_DIRECT_PACMAN=1 pacman -Rns inkscape" >&2; exit 7; }
    mkdir -p "$F/stage"
    if [ "$kernel" = omarkable ]; then
      # like the real one: the pinned kernel files must be in full/kernel/<tag>, matching the pin
      pin=$(dirname "$0")/kernel-pin.env; tag=$(sed -n 's/^OMK_KERNEL_TAG=//p' "$pin")
      kf=$F/kernel/$tag/$(sed -n 's/^OMK_KERNEL_FITIMAGE=//p' "$pin")
      [ "$(sha256sum "$kf" 2>/dev/null | cut -d' ' -f1)" = "$(sed -n 's/^OMK_KERNEL_FITIMAGE_SHA256=//p' "$pin")" ] \
        || { echo "prepare failed: omarkable's kernel files are not in $F/kernel/$tag" >&2; exit 6; }
    fi
    { echo "host_key_ed25519=$(cat "$FAKE_DEVCFG/image_hostkey" 2>/dev/null || echo 'ssh-ed25519 AAAAC3NzaFAKEFULLKEY')"; echo "kernel=${kernel:-stock}"; } >"$F/stage/image.env"
    echo "prepared $F/stage/root.img for root_b"
    exit 0 ;;
  install)
    [ -f "$F/stage/image.env" ] || block "no prepared image; run prepare --execute"
    [ -n "$kernel" ] && ! grep -qx "kernel=$kernel" "$F/stage/image.env" 2>/dev/null && block "the image holds another kernel than $kernel"
    [ "$(autoupd)" = on ] && [ -z "$au" ] && block "the reMarkable's automatic updates are on; decide: --auto-update off or keep"
    case ${bk:-keep} in keep | skip) ;; *) echo "--backup takes keep or skip" >&2; exit 2 ;; esac
    echo "target_holds=$(slot_b)"
    phrase="ERASE root_b" ;;
  switch)
    [ -f "$F/state/installed-root_b.env" ] || block "nothing installed on root_b"
    [ "$(ba_known)" = yes ] || block "/dev/mmcblk0boot1 holds no known imx-boot, or a bootloader write to it did not finish"
    [ "$(autoupd)" = on ] && [ -z "$au" ] && block "the reMarkable's automatic updates are on; decide: --auto-update off or keep"
    phrase="BOOT root_b" ;;
  launcher-install-persist)
    [ -f "$F/state/installed-root_b.env" ] || block "omarkable full mode is not installed on root_b"
    [ -n "${FAKE_LAUNCHER_REFUSE:-}" ] && block "the running reMarkable root could not be mounted a second time"
    echo "running_slot=a target_slot=b"
    phrase="STARTUP root_a" ;;
  launcher-remove)
    [ -f "$LU" ] || { echo "NOTHING_TO_DO: the launcher is not installed"; exit 0; }
    phrase="REMOVE LAUNCHER" ;;
  uninstall)
    if [ "$(slot_b)" = stock ] && [ ! -d "$F" ] && [ ! -f "$LU" ]; then echo "NOTHING_TO_DO: root_b holds the reMarkable OS and $F does not exist; full mode is not installed"; exit 0; fi
    echo "target_holds=$(slot_b)"
    phrase="RESTORE root_b" ;;
  storage)
    if [ "$sub" = remove ]; then
      [ -f "$D/.omarkable-data" ] || { echo "NOTHING_TO_DO: /home/omarkable does not exist"; exit 0; }
      echo "data_dir_content: files=3 bytes=1234"
      phrase="REMOVE DATA"; cmd=storage-remove
    else
      [ -f "$F/state/installed-root_b.env" ] || block "omarkable full mode is not installed on root_b"
      if [ -d "$D/full-home/omk" ] && [ "$(cat "$FAKE_DEVCFG/slot_b_storage" 2>/dev/null)" = data ]; then
        echo "NOTHING_TO_DO: root_b keeps its home in /home/omarkable/full-home/omk already"; exit 0
      fi
      phrase="HOME root_b"
    fi ;;
esac
echo "=== omarkable full mode: $cmd (dry run: nothing below has been written)"
echo "target_slot=b (/dev/mmcblk0p3)"
echo "stock_auto_update=$(autoupd)"
[ -n "$blocked" ] && { echo "REFUSED: fix every BLOCKED line above first."; exit 3; }
echo "PLAN_ID=fake-$cmd"
if [ "$execute" != 1 ]; then echo "To perform exactly this plan: install-full.sh $cmd --execute --plan-id fake-$cmd --confirm \"$phrase\""; exit 0; fi
[ "$pid" = "fake-$cmd" ] || { echo "refused: plan id '$pid' does not match the current plan fake-$cmd" >&2; exit 4; }
[ "$confirm" = "$phrase" ] || { echo "refused: confirmation must be exactly \"$phrase\"" >&2; exit 5; }
case $cmd in
  install)
    mkdir -p "$F/state" "$F/backup"
    [ -f "$F/backup/root_b-1.img.gz" ] || { echo stock-slot >"$F/backup/root_b-1.img.gz"; echo "abc  raw-mmcblk0p3" >"$F/backup/root_b-1.img.gz.sha256"; }
    { echo slot=b; sed -n 's/^host_key_ed25519=/host_key_ed25519=/p' "$F/stage/image.env"; } >"$F/state/installed-root_b.env"
    sed -n 's/^kernel=//p' "$F/stage/image.env" >"$FAKE_DEVCFG/slot_b_kernel"
    echo omarkable >"$FAKE_DEVCFG/slot_b"
    if [ "$au" = off ] && [ "$(autoupd)" = on ]; then
      prev=$(sed -n 's/^AutoUpdate=//p' "$X"); { echo auto_update=off; echo "previous=${prev:-absent}"; } >"$F/state/auto-update.env"
      { grep -v '^AutoUpdate=' "$X"; echo AutoUpdate=false; } >"$X.new" && mv "$X.new" "$X"
    fi
    echo "installed on root_b; the tablet still starts stock. Next: switch" ;;
  switch)
    if [ -z "${FAKE_SWITCH_FALLBACK:-}" ]; then
      echo full >"$FAKE_DEVCFG/os"
      mkdir -p "$FAKE_DEV_FULL/proc/sys/kernel"
      if [ "$(cat "$FAKE_DEVCFG/slot_b_kernel" 2>/dev/null)" = omarkable ]; then echo "$KREL_OMK"; else echo "$KREL_STOCK"; fi >"$FAKE_DEV_FULL/proc/sys/kernel/osrelease"
    fi
    echo "OMK_FULL_REBOOT_QUEUED" ;;
  bootloader-align)
    [ -n "${FAKE_ALIGN_FAIL:-}" ] && { echo "/dev/mmcblk0boot1 does not hold the reMarkable OS's imx-boot; its saved image: $F/backup/mmcblk0boot1-bbbb.img" >&2; exit 6; }
    # like the real one: the clear of a leftover align marker over equal areas keeps a recorded no
    v=auto; [ "$(ba)" = equal ] && [ -n "$(ba_marker)" ] && [ "$(ba_set)" = no ] && v=off
    echo equal >"$FAKE_DEVCFG/bootloader"; rm -f "$FAKE_DEVCFG/bootloader_marker"
    mkdir -p "$F/state" && printf 'align=%s\n' "$v" >"$F/state/bootloader.env"
    [ -n "${FAKE_ALIGN_NODONE:-}" ] && exit 0
    echo "OMK_BOOTLOADER_DONE: /dev/mmcblk0boot1 u-boot 2025.04-ge5f45eb01208 sha256 aaaa, automatic alignment auto; the boot selection was not touched. Next: install-full.sh switch" ;;
  launcher-install-persist)
    mkdir -p "$(dirname "$LU")" "$F/launcher" && echo unit >"$LU" && echo launcher >"$F/launcher/omarkable-stock-launcher"
    echo "OMK_LAUNCHER_INSTALLED: hold Ctrl + Alt + the reMarkable key twice within 5 s" ;;
  launcher-remove)
    rm -f "$LU"; rm -rf "$F/launcher"
    echo "OMK_LAUNCHER_REMOVED" ;;
  uninstall)
    [ -n "${FAKE_UNINSTALL_FAIL:-}" ] && { echo "restored slot does not match the backup" >&2; exit 6; }
    rm -f "$LU"   # like the real one: the startup unit comes off root_a first
    echo stock >"$FAKE_DEVCFG/slot_b"
    prev=$(sed -n 's/^previous=//p' "$F/state/auto-update.env" 2>/dev/null)
    case $prev in
      absent) grep -v '^AutoUpdate=' "$X" >"$X.new" && mv "$X.new" "$X" ;;
      ?*) { grep -v '^AutoUpdate=' "$X"; echo "AutoUpdate=$prev"; } >"$X.new" && mv "$X.new" "$X" ;;
    esac
    rm -rf "$F"
    echo "OMK_FULL_UNINSTALLED: root_b holds the reMarkable OS" ;;
  storage)
    mkdir -p "$D/full-home/omk" "$D/full-cache/pacman" && echo x >"$D/.omarkable-data"
    echo data >"$FAKE_DEVCFG/slot_b_storage"
    echo "OMK_STORAGE_DONE: root_b keeps its home in /home/omarkable/full-home/omk" ;;
  storage-remove)
    rm -rf "$D"
    echo "OMK_STORAGE_REMOVED: /home/omarkable is gone" ;;
esac
exit 0

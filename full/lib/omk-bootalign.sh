# shellcheck shell=sh
# omk-bootalign.sh: start full mode through the same reMarkable bootloader as the reMarkable OS.
#
# The Paper Pro starts each root slot through its own eMMC boot partition: mmcblk0boot0 starts
# root_a, mmcblk0boot1 starts root_b (SPL abpart_check in reMarkable's U-Boot picks the root from
# EXT_CSD BOOT_PARTITION_ENABLE, the field that also tells the ROM which boot partition to start). Each boot partition holds a full reMarkable imx-boot: SPL,
# TF-A, OP-TEE and U-Boot, signed by reMarkable. A reMarkable update writes the new imx-boot only
# into the boot partition of the slot it installs, so full mode, which lives on the other slot,
# keeps the previous release's imx-boot and OP-TEE. reMarkable 3.30's key store refuses the
# reMarkable passcode under 3.29's OP-TEE. This library copies the imx-boot area of the reMarkable
# OS's boot partition into full mode's, byte for byte, the way reMarkable's own
# update-bootloader.sh writes it (33 KiB offset, force_ro lifted only for the write, read back).
# Nothing of omarkable's is written: only reMarkable's signed bootloader, from one of its boot
# partitions to the other. Design and the way back: docs/bootloader-align.md.
#
# Layout of a boot partition (reMarkable U-Boot include/configs/ferrari.h):
#   0       .. 33792    reserved (never written here)
#   33792   .. 2655232  imx-boot, 2560 KiB (the only area this library writes)
#   2655232 .. 4192256  persist (boot1's is mounted read-only at /var/lib/remarkable)
#   4192256 .. 4194304  devconfig (Developer Mode's sealed state; main copy in boot0)
#
# Needs omk-slot.sh (OMK_FULL_SYSROOT, OMK_EXECUTE, omk_say). Test hook: OMK_FULL_SYSROOT makes
# /dev/<node> and /sys/block/<node>/force_ro plain files under the fake tree.

OMK_BA_OFF_K=33            # imx-boot starts 33 KiB into the boot partition
OMK_BA_LEN_K=2560          # its area: 2560 KiB, up to persist
OMK_BA_PART_K=4096         # a boot partition: 4 MiB
OMK_BA_END_K=$((OMK_BA_OFF_K + OMK_BA_LEN_K))

omk_ba_dev() { echo "$OMK_FULL_SYSROOT/dev/$1"; }
omk_ba_ro_file() { echo "$OMK_FULL_SYSROOT/sys/block/$1/force_ro"; }
omk_ba_short() { echo "${1#mmcblk0}"; }   # mmcblk0boot0 -> boot0

omk_ba_sha() { sha256sum | cut -c1-64; }   # stdin -> sha256
omk_ba_region() { dd if="$(omk_ba_dev "$1")" bs=1024 skip="$OMK_BA_OFF_K" count="$OMK_BA_LEN_K" 2>/dev/null; }
omk_ba_head() { dd if="$(omk_ba_dev "$1")" bs=1024 count="$OMK_BA_OFF_K" 2>/dev/null; }
omk_ba_tail() { dd if="$(omk_ba_dev "$1")" bs=1024 skip="$OMK_BA_END_K" 2>/dev/null; }
omk_ba_region_sha() { omk_ba_region "$1" | omk_ba_sha; }
# Everything outside the imx-boot area (the reserved head, persist, devconfig) as one sum.
omk_ba_outside_sha() { { omk_ba_head "$1"; omk_ba_tail "$1"; } | omk_ba_sha; }

# Size in bytes of a boot partition (sysfs counts 512-byte sectors).
omk_ba_size() {
  _s=$(omk_read "$OMK_FULL_SYSROOT/sys/class/block/$1/size" 2>/dev/null) || return 1
  echo $((_s * 512))
}

# BYTES bytes from OFFSET KiB into FILE (a boot partition or a saved image of one), with dd alone. The
# reMarkable OS's head is BusyBox's, which has no -c, and its dd's iflag=count_bytes is not on macOS:
# whole KiB blocks first, then the remainder one byte at a time. Tested under the reMarkable OS's own
# tools by tools/test-busybox.sh.
omk_ba_bytes() {   # file offset_k bytes
  case $2 in '' | *[!0-9]*) return 1 ;; esac
  case $3 in '' | *[!0-9]*) return 1 ;; esac
  _bbk=$(($3 / 1024)); _bbr=$(($3 % 1024))
  if [ "$_bbk" -gt 0 ]; then dd if="$1" bs=1024 skip="$2" count="$_bbk" 2>/dev/null || return 1; fi
  if [ "$_bbr" -gt 0 ]; then dd if="$1" bs=1 skip=$(($2 * 1024 + _bbk * 1024)) count="$_bbr" 2>/dev/null || return 1; fi
  return 0
}

# The i.MX image vector table at the start of the area: tag 0xd1, length 0x0020, version 0x40/0x41.
# The *_at forms read a file (a saved partition image); the others a boot partition by node name.
omk_ba_ivt_at() { omk_ba_bytes "$1" "$OMK_BA_OFF_K" 4 | hexdump -v -e '/1 "%02x"'; }
omk_ba_ivt() { omk_ba_ivt_at "$(omk_ba_dev "$1")"; }
omk_ba_ivt_ok() { case $(omk_ba_ivt "$1") in d100204[01]) return 0 ;; *) return 1 ;; esac; }

# U-Boot proper's version inside the area (2025.04-ge5f45eb01208), empty when none is found.
omk_ba_uboot_at() {
  dd if="$1" bs=1024 skip="$OMK_BA_OFF_K" count="$OMK_BA_LEN_K" 2>/dev/null | LC_ALL=C tr -c 'A-Za-z0-9 .-' '\n' \
    | LC_ALL=C grep -o 'U-Boot 20[0-9][0-9]\.[0-9][0-9]-g[0-9a-f]*' | sed -n '1s/^U-Boot //p'
}
omk_ba_uboot() { omk_ba_uboot_at "$(omk_ba_dev "$1")"; }
# The release whose imx-boot file (reMarkable's, pinned in PINS as "release bytes sha256") a saved
# partition image holds at 33 KiB; nothing and 1 when it holds none of them. A write stopped midway
# keeps the new i.MX header and a U-Boot string, so only the whole file's sum tells a torn area apart
# (review bootcheck3 T3).
omk_ba_known_image_at() {   # partition-image pins
  [ -f "$2" ] || return 1
  while read -r _kr _kl _ks; do
    case $_kr in '' | '#'*) continue ;; esac
    [ "$(omk_ba_bytes "$1" "$OMK_BA_OFF_K" "$_kl" | omk_ba_sha)" = "$_ks" ] && { echo "$_kr"; return 0; }
  done < "$2"
  return 1
}
# A saved partition image whose imx-boot area is an i.MX boot image with a U-Boot version and, byte for
# byte, one of reMarkable's pinned imx-boot files: the only kind bootloader restore writes back.
omk_ba_image_ok() {   # partition-image pins
  case $(omk_ba_ivt_at "$1") in d100204[01]) ;; *) return 1 ;; esac
  [ -n "$(omk_ba_uboot_at "$1")" ] || return 1
  omk_ba_known_image_at "$1" "$2" >/dev/null
}

omk_ba_force_ro() {   # node [0|1]: print, or set and read back
  _f=$(omk_ba_ro_file "$1")
  if [ $# -lt 2 ]; then omk_read "$_f"; return; fi
  printf '%s\n' "$2" > "$_f" 2>/dev/null || { omk_say "could not write $2 to $_f"; return 1; }
  [ "$(omk_read "$_f")" = "$2" ] || { omk_say "$_f did not read back as $2"; return 1; }
}

# Push what was written to the card and drop the cached copy, so the read-back reads the eMMC.
omk_ba_flush() {   # node
  sync
  [ -n "$OMK_FULL_SYSROOT" ] && return 0
  if command -v blockdev >/dev/null 2>&1; then blockdev --flushbufs "/dev/$1" 2>/dev/null || true; fi
  echo 1 > /proc/sys/vm/drop_caches 2>/dev/null || true
}

# The two boot partitions for a running reMarkable OS on RUN (a|b) and full mode on TGT.
# Sets OMK_BA_SRC OMK_BA_TGT and their sums and U-Boot versions; prints them.
omk_ba_inventory() {   # run_slot tgt_slot
  OMK_BA_SRC=$(omk_slot_bootnode "$1") || return 1
  OMK_BA_TGT=$(omk_slot_bootnode "$2") || return 1
  OMK_BA_SRC_SHA=$(omk_ba_region_sha "$OMK_BA_SRC")
  OMK_BA_TGT_SHA=$(omk_ba_region_sha "$OMK_BA_TGT")
  OMK_BA_SRC_VER=$(omk_ba_uboot "$OMK_BA_SRC")
  OMK_BA_TGT_VER=$(omk_ba_uboot "$OMK_BA_TGT")
  echo "bootloader_source=$OMK_BA_SRC (started the running reMarkable OS on root_$1) u-boot=${OMK_BA_SRC_VER:-unknown} sha256=$OMK_BA_SRC_SHA"
  echo "bootloader_target=$OMK_BA_TGT (starts root_$2, full mode) u-boot=${OMK_BA_TGT_VER:-unknown} sha256=$OMK_BA_TGT_SHA"
  if [ "$OMK_BA_SRC_SHA" = "$OMK_BA_TGT_SHA" ]; then echo "bootloader_aligned=yes"; else echo "bootloader_aligned=no"; fi
}

# Checks before any write; prints one "problem: ..." line per failure, returns 1 on any.
omk_ba_checks() {   # src tgt
  _bad=0
  for _n in "$1" "$2"; do
    [ "$(omk_ba_size "$_n")" = $((OMK_BA_PART_K * 1024)) ] || { echo "problem: /dev/$_n is not a 4 MiB eMMC boot partition (size $(omk_ba_size "$_n" || echo unknown))"; _bad=1; }
    omk_node_matches "$_n" 2>/dev/null || { echo "problem: /dev/$_n is not the block device sysfs describes"; _bad=1; }
    case $(omk_ba_force_ro "$_n" 2>/dev/null) in 0 | 1) ;; *) echo "problem: $(omk_ba_ro_file "$_n") is not readable"; _bad=1 ;; esac
  done
  omk_ba_ivt_ok "$1" || { echo "problem: /dev/$1 holds no i.MX boot image at 33 KiB (header $(omk_ba_ivt "$1"))"; _bad=1; }
  [ -n "$(omk_ba_uboot "$1")" ] || { echo "problem: no U-Boot version found in /dev/$1's imx-boot area"; _bad=1; }
  return "$_bad"
}

# Save a whole boot partition (4 MiB, with persist and devconfig) to FILE and FILE.sha256; keeps an
# existing FILE whose sum matches. The file is checked against a second read of the partition.
omk_ba_backup() {   # node file
  _d=$(omk_ba_dev "$1")
  _want=$(dd if="$_d" bs=1024 count="$OMK_BA_PART_K" 2>/dev/null | omk_ba_sha)
  if [ -f "$2" ] && [ -f "$2.sha256" ] && [ "$(cut -c1-64 "$2.sha256")" = "$_want" ] && [ "$(omk_ba_sha < "$2")" = "$_want" ]; then
    return 0
  fi
  mkdir -p "$(dirname "$2")" || return 1
  dd if="$_d" of="$2.part" bs=1024 count="$OMK_BA_PART_K" 2>/dev/null || { rm -f "$2.part"; return 1; }
  _got=$(omk_ba_sha < "$2.part")
  [ "$_got" = "$_want" ] && [ "$(wc -c < "$2.part" | tr -d ' ')" = $((OMK_BA_PART_K * 1024)) ] \
    || { omk_say "the backup of /dev/$1 does not match the partition ($_got, want $_want)"; rm -f "$2.part"; return 1; }
  printf '%s  %s\n' "$_want" "$(basename "$2")" > "$2.sha256" && mv -f "$2.part" "$2"
}

# Write an imx-boot area (a 2560 KiB file) into NODE at 33 KiB and check it: the area must read
# back as the file, and everything outside it must be unchanged. force_ro goes back to 1 on every
# path. Returns 1 on any mismatch (the caller restores the saved area).
omk_ba_write_area() {   # area_file node
  _d=$(omk_ba_dev "$2")
  _want=$(omk_ba_sha < "$1")
  [ "$(wc -c < "$1" | tr -d ' ')" = $((OMK_BA_LEN_K * 1024)) ] || { omk_say "$1 is not $OMK_BA_LEN_K KiB"; return 1; }
  _out0=$(omk_ba_outside_sha "$2")
  _ro0=$(omk_ba_force_ro "$2") || return 1
  # the caller's unfinished-write marker and record, and the saved partition, reach the card before
  # the first byte: after a power loss the marker must still be there (the guard's fallback would
  # accept a torn area, which keeps an i.MX header and a U-Boot string)
  sync
  omk_ba_force_ro "$2" 0 || return 1
  _wrc=0
  dd if="$1" of="$_d" bs=1024 seek="$OMK_BA_OFF_K" count="$OMK_BA_LEN_K" conv=notrunc,fsync 2>/dev/null || _wrc=1
  # test hook only: the next OMK_BA_TEST_CORRUPT_N writes (default 1) land wrong, to prove the restore
  if [ -n "$OMK_FULL_SYSROOT" ] && [ -n "${OMK_BA_TEST_CORRUPT:-}" ] && [ -f "$OMK_FULL_SYSROOT/fake-partition-config" ]; then
    printf 'X' | dd of="$_d" bs=1 seek="$OMK_BA_TEST_CORRUPT" conv=notrunc 2>/dev/null
    OMK_BA_TEST_CORRUPT_N=$((${OMK_BA_TEST_CORRUPT_N:-1} - 1))
    [ "$OMK_BA_TEST_CORRUPT_N" -gt 0 ] || OMK_BA_TEST_CORRUPT=
  fi
  omk_ba_flush "$2"
  omk_ba_force_ro "$2" 1 || _wrc=1
  [ "$_ro0" = 1 ] || omk_say "note: /dev/$2 had force_ro=$_ro0 before; it is 1 now"
  [ "$_wrc" = 0 ] || { omk_say "writing /dev/$2 failed"; return 1; }
  _got=$(omk_ba_region_sha "$2")
  [ "$_got" = "$_want" ] || { omk_say "/dev/$2's imx-boot area reads back as $_got, wrote $_want"; return 1; }
  _out1=$(omk_ba_outside_sha "$2")
  [ "$_out1" = "$_out0" ] || { omk_say "/dev/$2 changed outside the imx-boot area ($_out0 -> $_out1)"; return 1; }
}

# The imx-boot area of a saved partition image (omk_ba_backup) into FILE.
omk_ba_area_of_backup() {   # backup area_file
  dd if="$1" of="$2" bs=1024 skip="$OMK_BA_OFF_K" count="$OMK_BA_LEN_K" 2>/dev/null
}

# Copy the reMarkable OS's imx-boot area (SRC) into full mode's boot partition (TGT), after saving
# TGT whole to BACKUP. On a bad read-back TGT's previous area is written back from BACKUP and
# checked; the boot selection is never touched here. With PLAN_SHA, TGT's area must still be the one
# the plan read, or nothing is saved or written.
omk_ba_align() {   # src tgt backup workdir [plan_sha]
  _src=$1 _tgt=$2 _bk=$3 _wd=$4
  mkdir -p "$_wd" || return 1
  _new=$(omk_ba_region_sha "$_src")
  _old=$(omk_ba_region_sha "$_tgt")
  # review bootcheck3 R1: a reMarkable update stopped mid-write leaves another area, which must neither
  # be saved under the plan's name nor be the one a read-back failure puts back
  if [ -n "${5:-}" ] && [ "$_old" != "$5" ]; then omk_say "/dev/$_tgt's imx-boot area is no longer the one the plan read ($5, now $_old); nothing saved or written"; return 1; fi
  if [ "$_new" = "$_old" ]; then omk_say "/dev/$_tgt already holds /dev/$_src's imx-boot ($_new)"; return 0; fi
  omk_ba_backup "$_tgt" "$_bk" || { omk_say "could not save /dev/$_tgt; nothing written"; return 1; }
  # the saved image must hold exactly the area that is about to be replaced
  omk_ba_area_of_backup "$_bk" "$_wd/old-area" || return 1
  [ "$(omk_ba_sha < "$_wd/old-area")" = "$_old" ] || { omk_say "$_bk does not hold /dev/$_tgt's current area; nothing written"; return 1; }
  omk_ba_region "$_src" > "$_wd/new-area" || return 1
  [ "$(omk_ba_sha < "$_wd/new-area")" = "$_new" ] || { omk_say "/dev/$_src changed while it was read; nothing written"; return 1; }
  if omk_ba_write_area "$_wd/new-area" "$_tgt"; then
    rm -f "$_wd/new-area" "$_wd/old-area"
    return 0
  fi
  omk_say "the copy did not read back right; writing /dev/$_tgt's previous imx-boot area back from $_bk"
  if omk_ba_write_area "$_wd/old-area" "$_tgt"; then
    omk_say "/dev/$_tgt holds its previous imx-boot area again ($_old); the boot selection was not touched"
  elif omk_ba_write_area "$_wd/new-area" "$_tgt"; then
    # never leave a torn area: the source just started the running reMarkable OS on this tablet
    omk_say "the previous area did not read back either; /dev/$_tgt holds the reMarkable OS's own imx-boot area ($_new), read back; the boot selection was not touched"
    rm -f "$_wd/new-area" "$_wd/old-area"
    return 0
  else
    omk_say "CRITICAL: /dev/$_tgt holds no verified imx-boot; the boot selection still starts the reMarkable OS from /dev/$_src, and switch and uninstall refuse this slot until bootloader restore or align succeeds. Saved image: $_bk. docs/bootloader-align.md, section 6"
  fi
  rm -f "$_wd/new-area" "$_wd/old-area"
  return 1
}

# Write the imx-boot area saved in BACKUP back to TGT (the way back). When it does not read back and
# SRC is given, SRC's area (the running reMarkable OS's) is written instead, so no torn area stays.
# With PLAN_SHA, TGT's area must still be the one the plan read, or nothing is written.
omk_ba_restore() {   # tgt backup workdir [src] [plan_sha]
  [ -f "$2" ] && [ -f "$2.sha256" ] || { omk_say "no saved image $2"; return 1; }
  [ "$(omk_ba_sha < "$2")" = "$(cut -c1-64 "$2.sha256")" ] || { omk_say "$2 does not match $2.sha256"; return 1; }
  if [ -n "${5:-}" ]; then
    _rb=$(omk_ba_region_sha "$1")
    [ "$_rb" = "$5" ] || { omk_say "/dev/$1's imx-boot area is no longer the one the plan read ($5, now $_rb); nothing written"; return 1; }
  fi
  mkdir -p "$3" || return 1
  omk_ba_area_of_backup "$2" "$3/old-area" || return 1
  if omk_ba_write_area "$3/old-area" "$1"; then rm -f "$3/old-area"; return 0; fi
  rm -f "$3/old-area"
  [ -n "${4:-}" ] || return 1
  omk_say "the saved area did not read back; writing the reMarkable OS's own imx-boot area from /dev/$4 instead"
  omk_ba_region "$4" > "$3/src-area" && omk_ba_write_area "$3/src-area" "$1" \
    && omk_say "/dev/$1 holds the reMarkable OS's own imx-boot area, read back"
  rm -f "$3/src-area"
  return 1
}

# Proof that SRC holds the bootloader that started the running reMarkable OS: its u-boot.itb part
# (TF-A, OP-TEE, U-Boot; imx-boot = a 359424-byte SPL part + u-boot.itb, at 384 KiB in the partition)
# equals the running root's /boot/u-boot.itb, and for a release listed in PINS ("release bytes
# sha256") the whole imx-boot equals reMarkable's file. Prints "problem: ..." lines.
omk_ba_source_proof() {   # src itb pins release
  _pbad=0
  if [ -f "$2" ]; then
    _isz=$(wc -c < "$2" | tr -d ' ')
    _iw=$(omk_ba_sha < "$2")
    _ig=$(omk_ba_bytes "$(omk_ba_dev "$1")" 384 "$_isz" | omk_ba_sha)
    [ "$_ig" = "$_iw" ] || { echo "problem: /dev/$1 does not hold the running reMarkable OS's /boot/u-boot.itb (TF-A, OP-TEE, U-Boot) at 384 KiB"; _pbad=1; }
  else
    echo "problem: the running reMarkable OS has no $2 to check /dev/$1 against"; _pbad=1
  fi
  _pin=$(awk -v v="$4" '$1 == v { print $2, $3; exit }' "$3" 2>/dev/null)
  if [ -n "$_pin" ]; then
    _pl=${_pin% *}; _ps=${_pin#* }
    _pg=$(omk_ba_bytes "$(omk_ba_dev "$1")" "$OMK_BA_OFF_K" "$_pl" | omk_ba_sha)
    [ "$_pg" = "$_ps" ] || { echo "problem: /dev/$1's imx-boot is not reMarkable's $4 file (sha256 $_pg, expected $_ps)"; _pbad=1; }
  fi
  return "$_pbad"
}

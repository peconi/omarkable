# shellcheck shell=sh
# omk-slot.sh: read and change the reMarkable Paper Pro (ferrari) A/B boot selection.
#
# STATUS: DRAFT. NOT RUN AGAINST A DEVICE. Every function that writes is guarded by
# OMK_EXECUTE=1; without it the write is printed and skipped.
#
# Sourced by full/install-full.sh on the stock OS and by the omarkable full-mode root
# (/usr/lib/omarkable/full/omk-slot.sh) for the boot acknowledgement and for
# omarkable-return-to-remarkable. POSIX sh: runs under the stock bash with BusyBox tools
# and under Arch Linux ARM's bash.
#
# How ferrari picks a slot (reMarkable U-Boot 2025.04, board/reMarkable/ferrari/spl.c,
# abpart_check, and the stock /usr/sbin/rootdev):
#   - the eMMC EXT_CSD PARTITION_CONFIG boot-enable field picks the slot: boot partition 1
#     (mmcblk0boot0) starts root_a (p2), boot partition 2 (mmcblk0boot1) starts root_b (p3);
#   - before each start SPL raises that slot's 2-bit error counter in SNVS LPGPR; at 3 it
#     enables the other boot partition and resets; with swu_applied set it only clears that
#     flag, without it it toggles a fallback bit that makes U-Boot pass RESCUE=1 to systemd;
#   - SPL writes root_part (read-only in sysfs); a healthy system writes its own counter
#     and swu_applied back to 0 (stock: /usr/sbin/rm-sanity.sh, 60 s after boot).
#
# Test hook: OMK_FULL_SYSROOT prefixes every /sys, /proc and /dev path read here, and
# OMK_MMC names the mmc-utils binary. Never set them on a real device.

OMK_FULL_SYSROOT=${OMK_FULL_SYSROOT:-}
OMK_MMC=${OMK_MMC:-mmc}
OMK_EXECUTE=${OMK_EXECUTE:-0}
OMK_LPGPR=$OMK_FULL_SYSROOT/sys/devices/platform/lpgpr
OMK_EMMC=mmcblk0

omk_say() { printf '%s\n' "$*" >&2; }
omk_fail() { printf 'refused: %s\n' "$*" >&2; return 1; }

# Print a file's first line with surrounding whitespace removed; fail when unreadable.
omk_read() {
  [ -r "$1" ] || { omk_say "cannot read $1"; return 1; }
  sed -n '1{s/^[[:space:]]*//;s/[[:space:]]*$//;p;}' "$1"
}

omk_other_slot() {
  case $1 in a) echo b ;; b) echo a ;; *) return 1 ;; esac
}

# Slot letter -> GPT partition number, eMMC boot partition number, boot partition node.
omk_slot_partno() { case $1 in a) echo 2 ;; b) echo 3 ;; *) return 1 ;; esac; }
omk_slot_bootpart() { case $1 in a) echo 1 ;; b) echo 2 ;; *) return 1 ;; esac; }
omk_slot_bootnode() { case $1 in a) echo mmcblk0boot0 ;; b) echo mmcblk0boot1 ;; *) return 1 ;; esac; }

omk_lp_get() { omk_read "$OMK_LPGPR/$1"; }

# Running slot as recorded by SPL (a or b), validated.
omk_root_part() {
  _rp=$(omk_lp_get root_part) || return 1
  case $_rp in a | b) echo "$_rp" ;; *) omk_say "root_part says '$_rp'"; return 1 ;; esac
}

# PARTITION_CONFIG byte as a decimal number, read fresh from the eMMC (MMC_SEND_EXT_CSD).
omk_partition_config() {
  _out=$("$OMK_MMC" extcsd read "$OMK_FULL_SYSROOT/dev/$OMK_EMMC" 2>/dev/null) || { omk_say "mmc extcsd read failed"; return 1; }
  _hex=$(printf '%s\n' "$_out" | sed -n 's/.*\[PARTITION_CONFIG: \(0x[0-9a-fA-F][0-9a-fA-F]*\)\].*/\1/p' | sed -n '1p')
  [ -n "$_hex" ] || { omk_say "no PARTITION_CONFIG in mmc extcsd output"; return 1; }
  echo $((_hex))
}

# eMMC boot partition the ROM will start next (1 or 2), from PARTITION_CONFIG bits 5..3.
omk_next_bootpart() {
  _pc=$(omk_partition_config) || return 1
  echo $(((_pc >> 3) & 7))
}

omk_bootpart_slot() { case $1 in 1) echo a ;; 2) echo b ;; *) return 1 ;; esac; }

# root= from the kernel command line that U-Boot built from the slot it started.
omk_cmdline_root() {
  for _w in $(cat "$OMK_FULL_SYSROOT/proc/cmdline"); do
    case $_w in root=*) echo "${_w#root=}"; return 0 ;; esac
  done
  return 1
}

# major:minor of the device mounted at /.
omk_root_majmin() {
  awk '$5 == "/" { print $3; exit }' "$OMK_FULL_SYSROOT/proc/self/mountinfo"
}

omk_block_majmin() { omk_read "$OMK_FULL_SYSROOT/sys/class/block/$1/dev"; }

omk_partname() {
  sed -n 's/^PARTNAME=//p' "$OMK_FULL_SYSROOT/sys/class/block/$1/uevent" 2>/dev/null | sed -n '1p'
}

# True when a process keeps DEV open: fuser says so on three looks about a second apart, after udev
# has settled. After a read-write mount of a slot is closed, udev's watch rule runs blkid on it, which
# holds the device for a moment: on a fresh install that made the launcher step (right after the
# storage step) refuse the slots as "open by a process" with no process left to name.
omk_dev_open() {   # dev
  if command -v udevadm >/dev/null 2>&1; then udevadm settle --timeout=10 >/dev/null 2>&1 || true; fi
  _o=0
  while fuser "$1" >/dev/null 2>&1; do
    _o=$((_o + 1))
    [ "$_o" -ge 3 ] && return 0
    sleep 1
  done
  return 1
}

# True when a block device (by major:minor) is mounted anywhere, used as swap, or held.
omk_block_busy() {
  _name=$1
  _mm=$(omk_block_majmin "$_name") || return 0
  if awk -v mm="$_mm" '$3 == mm { found = 1 } END { exit found ? 0 : 1 }' "$OMK_FULL_SYSROOT/proc/self/mountinfo"; then
    omk_say "/dev/$_name is mounted"; return 0
  fi
  if grep -q "^/dev/${_name}[[:space:]]" "$OMK_FULL_SYSROOT/proc/swaps" 2>/dev/null; then
    omk_say "/dev/$_name is used as swap"; return 0
  fi
  _holders=$(ls "$OMK_FULL_SYSROOT/sys/class/block/$_name/holders" 2>/dev/null)
  if [ -n "$_holders" ]; then
    omk_say "/dev/$_name is held by: $_holders"; return 0
  fi
  # An open file descriptor (a dd or a mount helper from an earlier run still going), not udev's
  # probe of a moment (omk_dev_open).
  if [ -z "$OMK_FULL_SYSROOT" ] && command -v fuser >/dev/null 2>&1 && omk_dev_open "/dev/$_name"; then
    omk_say "/dev/$_name is open by a process: $(fuser "/dev/$_name" 2>/dev/null)"; return 0
  fi
  return 1
}

# Identify the running and the inactive slot with certainty. Sets OMK_RUN_SLOT,
# OMK_TGT_SLOT, OMK_RUN_DEV, OMK_TGT_DEV. Every independent source must agree, or it fails:
# SPL's root_part, U-Boot's root= on the kernel command line, the device actually mounted
# at /, the GPT partition names, and the eMMC boot partition selected for the next start.
omk_identify_slots() {
  OMK_RUN_SLOT=; OMK_TGT_SLOT=; OMK_RUN_DEV=; OMK_TGT_DEV=
  _bad=0
  _rp=$(omk_root_part) || return 1
  _other=$(omk_other_slot "$_rp") || return 1
  _rn=$(omk_slot_partno "$_rp"); _tn=$(omk_slot_partno "$_other")
  _rdev=${OMK_EMMC}p$_rn; _tdev=${OMK_EMMC}p$_tn

  _croot=$(omk_cmdline_root) || { omk_say "no root= on the kernel command line"; _bad=1; }
  [ "$_croot" = "/dev/$_rdev" ] || { omk_say "root_part=$_rp but kernel root=$_croot"; _bad=1; }

  _mm=$(omk_root_majmin)
  _rmm=$(omk_block_majmin "$_rdev") || _bad=1
  [ -n "$_mm" ] && [ "$_mm" = "$_rmm" ] || { omk_say "/ is mounted from $_mm, not /dev/$_rdev ($_rmm)"; _bad=1; }

  [ "$(omk_partname "$_rdev")" = "root_$_rp" ] || { omk_say "/dev/$_rdev is not labeled root_$_rp"; _bad=1; }
  [ "$(omk_partname "$_tdev")" = "root_$_other" ] || { omk_say "/dev/$_tdev is not labeled root_$_other"; _bad=1; }

  _next=$(omk_next_bootpart) || _bad=1
  [ "$_next" = "$(omk_slot_bootpart "$_rp")" ] || { omk_say "next start is boot partition $_next, not the running slot's; a switch is already pending"; _bad=1; }
  if [ -r "$OMK_FULL_SYSROOT/sys/class/block/$OMK_EMMC/device/boot_part" ]; then
    _bp=$(omk_read "$OMK_FULL_SYSROOT/sys/class/block/$OMK_EMMC/device/boot_part")
    [ "$_bp" = "$_next" ] || { omk_say "sysfs boot_part=$_bp disagrees with EXT_CSD ($_next)"; _bad=1; }
  fi

  _rs=$(omk_read "$OMK_FULL_SYSROOT/sys/class/block/$_rdev/size") || _bad=1
  _ts=$(omk_read "$OMK_FULL_SYSROOT/sys/class/block/$_tdev/size") || _bad=1
  [ -n "$_rs" ] && [ "$_rs" = "$_ts" ] || { omk_say "slot sizes differ ($_rs vs $_ts sectors)"; _bad=1; }

  if omk_block_busy "$_tdev"; then _bad=1; fi
  omk_node_matches "$_tdev" || _bad=1

  [ "$_bad" = 0 ] || return 1
  # shellcheck disable=SC2034  # results for the caller
  OMK_RUN_SLOT=$_rp OMK_TGT_SLOT=$_other OMK_RUN_DEV=$_rdev OMK_TGT_DEV=$_tdev
  return 0
}

# Print every boot-state value we may change, one KEY=VALUE per line (for backups and plans).
omk_boot_state() {
  printf 'root_part=%s\n' "$(omk_lp_get root_part 2>/dev/null)"
  printf 'roota_errcnt=%s\n' "$(omk_lp_get roota_errcnt 2>/dev/null)"
  printf 'rootb_errcnt=%s\n' "$(omk_lp_get rootb_errcnt 2>/dev/null)"
  printf 'swu_applied=%s\n' "$(omk_lp_get swu_applied 2>/dev/null)"
  printf 'swu_status=%s\n' "$(omk_lp_get swu_status 2>/dev/null)"
  printf 'boot_flow=%s\n' "$(omk_lp_get boot_flow 2>/dev/null)"
  printf 'secboot=%s\n' "$(omk_lp_get secboot 2>/dev/null)"
  _pc=$(omk_partition_config 2>/dev/null) && printf 'partition_config=0x%02x\n' "$_pc"
}

# Run a write, or print it when OMK_EXECUTE is not 1. Usage: omk_write "what" cmd args...
omk_write() {
  _what=$1; shift
  if [ "$OMK_EXECUTE" = 1 ]; then
    omk_say "write: $_what"
    # A failing step names itself, so a stop is never silent (its command's own error is above).
    "$@" || { _wrc=$?; omk_say "FAILED (exit $_wrc): $_what"; return "$_wrc"; }
  else
    printf 'would write: %s\n    command: %s\n' "$_what" "$*"
  fi
}

# Run a read-only re-check during a real run; in a dry run only say it will happen.
omk_check() {
  _what=$1; shift
  if [ "$OMK_EXECUTE" = 1 ]; then
    "$@" || { omk_say "check failed: $_what"; return 1; }
  else
    printf 'will check: %s\n' "$_what"
  fi
}

# Run a command with its output held back; on a failure print what failed, its exit code and its
# own output (stderr and stdout), so no step of a stage stops without saying why.
omk_loud() {   # "what" cmd args...
  _lw=$1; shift
  if _lo=$("$@" 2>&1); then return 0; else _lr=$?; fi
  omk_say "$_lw failed (exit $_lr):"
  [ -z "$_lo" ] || printf '%s\n' "$_lo" | sed 's/^/    /' >&2
  return "$_lr"
}

# Mask system units in ROOT's /etc/systemd/system (ROOT / means the running system). systemctl mask
# refuses a unit that is already a link or a file there ("already exists and is a symlink to"): Arch's
# systemd install scriptlet runs `systemctl enable getty@.service`, which leaves
# /etc/systemd/system/autovt@.service -> /usr/lib/systemd/system/getty@.service in every root. A link
# to /dev/null (a mask) is kept; any other link is removed and a file moved to
# ROOT/var/lib/omarkable/unit-backup/ first. Nothing under /usr/lib is touched. Prints one line per
# change; a failure prints systemctl's own error and returns non-zero.
omk_mask_units() {   # ROOT UNIT...
  _mr=${1%/}; shift
  _todo=
  for _mu in "$@"; do
    case $_mu in '' | -* | */* | . | ..) omk_say "not a unit name: '$_mu'"; return 1 ;; esac
    _mp=$_mr/etc/systemd/system/$_mu
    if [ -L "$_mp" ]; then
      _mt=$(readlink "$_mp")
      [ "$_mt" = /dev/null ] && continue
      rm -f "$_mp" || { omk_say "could not remove the link $_mp (to $_mt) to mask $_mu"; return 1; }
      echo "removed the link $_mp -> $_mt (systemctl mask refuses an existing link)"
    elif [ -d "$_mp" ]; then
      omk_say "$_mp is a directory; $_mu cannot be masked"; return 1
    elif [ -e "$_mp" ]; then
      mkdir -p "$_mr/var/lib/omarkable/unit-backup" && mv -f "$_mp" "$_mr/var/lib/omarkable/unit-backup/$_mu" \
        || { omk_say "could not move $_mp aside to mask $_mu"; return 1; }
      echo "moved the unit file $_mp to $_mr/var/lib/omarkable/unit-backup/$_mu (systemctl mask refuses an existing file)"
    fi
    _todo="$_todo $_mu"
  done
  [ -n "$_todo" ] || return 0
  if [ -n "$_mr" ]; then
    # shellcheck disable=SC2086  # unit names: no spaces or globs (checked above)
    omk_loud "systemctl --root=$_mr mask$_todo" systemctl --root="$_mr" mask $_todo || return 1
  else
    # shellcheck disable=SC2086
    omk_loud "systemctl mask$_todo" systemctl mask $_todo || return 1
  fi
  echo "masked$_todo"
}

# Write one lpgpr attribute and read it back.
omk_lp_set() {
  _attr=$1; _val=$2
  if [ "$OMK_EXECUTE" != 1 ]; then
    printf 'would write: lpgpr %s=%s\n    command: echo %s > %s\n' "$_attr" "$_val" "$_val" "$OMK_LPGPR/$_attr"
    return 0
  fi
  printf '%s\n' "$_val" > "$OMK_LPGPR/$_attr" || return 1
  [ "$(omk_lp_get "$_attr")" = "$_val" ] || { omk_say "lpgpr $_attr did not read back as $_val"; return 1; }
}

# Make SLOT the next slot to start: the same command the stock rootdev --switch uses,
# then a fresh EXT_CSD read-back. On a failed read-back it writes the previous value back.
omk_select_slot() {
  _slot=$1
  _want=$(omk_slot_bootpart "$_slot") || return 1
  _node=$(omk_slot_bootnode "$_slot")
  _before=$(omk_next_bootpart) || return 1
  if [ "$OMK_EXECUTE" != 1 ]; then
    printf 'would write: eMMC PARTITION_CONFIG boot partition %s -> %s (next start: root_%s)\n    command: %s bootpart enable %s 0 /dev/%s\n' \
      "$_before" "$_want" "$_slot" "$OMK_MMC" "$_want" "$_node"
    return 0
  fi
  "$OMK_MMC" bootpart enable "$_want" 0 "$OMK_FULL_SYSROOT/dev/$_node" || { omk_say "mmc bootpart enable failed"; return 1; }
  _after=$(omk_next_bootpart) || _after=unknown
  if [ "$_after" != "$_want" ]; then
    omk_say "PARTITION_CONFIG read back as boot partition $_after, wanted $_want; writing $_before back"
    _bnode=$(omk_slot_bootnode "$(omk_bootpart_slot "$_before")")
    "$OMK_MMC" bootpart enable "$_before" 0 "$OMK_FULL_SYSROOT/dev/$_bnode"
    return 1
  fi
  omk_say "next start: root_$_slot (boot partition $_after)"
}

# This omarkable start was good: clear the running slot's error counter (what the stock
# rm-sanity.sh does for the stock OS), and keep swu_applied at 1 while omarkable runs. SPL reads
# swu_applied only when it falls back: with the flag set it just clears it; without it, it
# toggles a fallback bit (not visible in sysfs, so it cannot be cleared from Linux) that makes
# U-Boot pass RESCUE=1 to every later start of the stock OS. omarkable is always the "newly
# applied" system in this sense, so a later fallback from it leaves the stock OS clean. The stock
# OS clears the flag itself (rm-sanity.sh, 60 s after it starts), and
# omarkable-return-to-remarkable clears it before selecting stock.
omk_ack_boot() {
  _rp=$(omk_root_part) || return 1
  # A read-back that disagrees once is retried before the start counts as not good.
  for _try in 1 2 3; do
    omk_lp_set "root${_rp}_errcnt" 0 && break
    [ "$_try" = 3 ] && return 1
    sleep 1
  done
  [ "$(omk_lp_get swu_applied)" = 1 ] || omk_lp_set swu_applied 1
}

# True when /dev/NAME is a block device whose major:minor is what sysfs says for NAME, so a
# write to the node reaches exactly the partition the checks looked at.
omk_node_matches() {
  _n=$1
  _want=$(omk_block_majmin "$_n") || return 1
  if [ -n "$OMK_FULL_SYSROOT" ]; then
    # Test hook only: a fake tree cannot hold device nodes, so it records the node's numbers.
    _got=$(cat "$OMK_FULL_SYSROOT/dev/$_n.majmin" 2>/dev/null) || { omk_say "no /dev/$_n"; return 1; }
  else
    [ -b "/dev/$_n" ] || { omk_say "/dev/$_n is not a block device"; return 1; }
    _hex=$(stat -L -c '%t:%T' "/dev/$_n" 2>/dev/null) || { omk_say "cannot stat /dev/$_n"; return 1; }
    _got=$(printf '%d:%d' "0x${_hex%%:*}" "0x${_hex##*:}")
  fi
  [ "$_got" = "$_want" ] || { omk_say "/dev/$_n is $_got, sysfs says $_want"; return 1; }
}

#!/bin/bash
# SPDX-License-Identifier: MIT
# crypt-bench.sh: measures what disk encryption costs on the reMarkable Paper Pro, for
# docs/encryption.md. Runs on the tablet as root (stock side, Developer Mode) and works only under
# $B (default /home/root/omarkable/bench): a 1 GiB image file, its loop device, LUKS2 mappings on
# it and their mount points. It never touches a partition, never stops xochitl, and every step is a
# short burst (RUNTIME seconds of I/O, then an idle baseline of IDLE seconds).
#
#   crypt-bench.sh info                    kernel, CPU, memory, crypto drivers (no serials)
#   crypt-bench.sh modules-load            insmod loop + adiantum set from $B/modules (never /lib/modules)
#   crypt-bench.sh cs-bench                cryptsetup benchmark (+ adiantum), PBKDF defaults
#   crypt-bench.sh argon2                  argon2id unlock time and peak RSS at 64..512 MiB, 1 and 2 s
#   crypt-bench.sh img-create              the 1 GiB image, written with zeros (real blocks, no holes)
#   crypt-bench.sh fio LABEL TARGET [ro]   the fio job set against a file or block device
#   crypt-bench.sh loop-up | loop-down     loop device over the image (direct I/O)
#   crypt-bench.sh luks-up xts|adiantum [nowq] | luks-down
#   crypt-bench.sh smallfile LABEL DIR     untar a 16k-file package set, cold read it, delete it
#   crypt-bench.sh mkfs-mount DEV | umount-fs
#   crypt-bench.sh pack-tar                the package-set tarball in a tmpfs under $B
#   crypt-bench.sh calibrate               watts per busy core (fio cpuio on 1, 2, 4 cores)
#   crypt-bench.sh cleanup                 close and remove everything, rmmod what we loaded
#
# Programs come from the omarkable chroot ($R) run through its own dynamic loader, so they see
# host paths without any extra mount in the shared root: fio, cryptsetup 2.8, losetup, GNU tar,
# GNU time, python3. Results (fio JSON, /proc/stat and power samples) go to $OUT.
set -euo pipefail

B=${OMK_BENCH:-/home/root/omarkable/bench}
R=${OMK_ROOT:-/home/root/omarkable/root}
OUT=${OUT:-$B/results/run}
RUNTIME=${RUNTIME:-10}
IDLE=${IDLE:-5}
IMG=$B/img/bench.img
KEY=$B/keys/bench.key
MNT=$B/mnt/fs
TMP=$B/tmp
ST=$B/state
LD=$R/usr/lib/ld-linux-aarch64.so.1
PS=/sys/class/power_supply
mkdir -p "$OUT/fio" "$OUT/raw" "$B/img" "$B/keys" "$B/mnt" "$ST"
chmod 700 "$B/keys"

x() { local p=$1; shift; "$LD" --library-path "$R/usr/lib" "$R/usr/bin/$p" "$@"; }
cs() { x cryptsetup "$@"; }
py() { PYTHONHOME=$R/usr x python3 "$@"; }
log() { printf '%s %s\n' "$(cut -d' ' -f1 /proc/uptime)" "$*" | tee -a "$OUT/log.txt" >&2; }
die() { log "ERROR: $*"; exit 1; }

# One snapshot: uptime, the aggregate cpu line of /proc/stat, cpufreq time_in_state of policy0.
snap() {
  local up rest
  read -r up rest < /proc/uptime
  echo "uptime $up"
  grep '^cpu ' /proc/stat
  if [ -r /sys/devices/system/cpu/cpufreq/policy0/stats/time_in_state ]; then
    sed 's/^/freq /' /sys/devices/system/cpu/cpufreq/policy0/stats/time_in_state
  fi
  # CPU time (utime + stime, in USER_HZ ticks) of all kernel threads: dm-crypt, loop and block
  # work runs there (kcryptd and loop workqueues on kworkers), not in the process doing the I/O.
  awk '{ s = $0; sub(/^.*\) /, "", s); split(s, f, " ");
         if (f[2] == 2 || FILENAME == "/proc/2/stat") k += f[12] + f[13] }
       END { print "kthr", k }' /proc/[0-9]*/stat 2>/dev/null
}

# Power sampler: input (USB charger) current and voltage plus battery current and voltage, every
# 0.25 s. With the battery full, the charger's input is the whole system's draw.
sampler() {
  local up rest ci cv bi bv
  while :; do
    read -r up rest < /proc/uptime
    read -r ci < "$PS/max77963-charger/current_now" || ci=0
    read -r cv < "$PS/max77963-charger/voltage_now" || cv=0
    read -r bi < "$PS/max1726x_battery/current_now" || bi=0
    read -r bv < "$PS/max1726x_battery/voltage_now" || bv=0
    echo "$up $ci $cv $bi $bv"
    sleep 0.25
  done
}

# measure LABEL CMD...: IDLE seconds of baseline (stat + power), then CMD with stat + power.
measure() {
  local label=$1; shift
  local d=$OUT/raw/$label
  mkdir -p "$d"
  sync
  sleep 1
  snap > "$d/idle0"
  sampler > "$d/power-idle" & local sp=$!
  sleep "$IDLE"
  kill $sp; wait $sp 2>/dev/null || true
  snap > "$d/idle1"
  sampler > "$d/power-run" & sp=$!
  snap > "$d/run0"
  local rc=0
  # GNU time gives the CPU time of the command and every child it waited for.
  "$LD" --library-path "$R/usr/lib" "$R/usr/bin/time" -o "$d/time" -f '%e %U %S' "$@" || rc=$?
  snap > "$d/run1"
  kill $sp; wait $sp 2>/dev/null || true
  echo "$rc" > "$d/rc"
  log "measured $label rc=$rc"
  return $rc
}

cmd_info() {
  {
    echo "== uname"; uname -r -m
    echo "== cpu"; grep -m1 -E '^Features' /proc/cpuinfo; grep -c '^processor' /proc/cpuinfo
    echo "== cpufreq"; cat /sys/devices/system/cpu/cpufreq/policy0/scaling_governor \
      /sys/devices/system/cpu/cpufreq/policy0/scaling_available_frequencies
    echo "== mem"; grep -E '^(MemTotal|MemAvailable|SwapTotal)' /proc/meminfo
    echo "== emmc"; cat /sys/block/mmcblk0/device/name /sys/block/mmcblk0/device/type 2>/dev/null || true
    echo "== mounts"; grep -E ' (/|/home) ' /proc/mounts
    echo "== stock home mapping (key elided)"; dmsetup table home-encrypted-disk | awk '{$5="<key>"; print}'
    echo "== crypto drivers"; awk '/^name/{n=$3} /^driver/{d=$3} /^priority/{print n, d, $3}' /proc/crypto \
      | grep -E '^(xts\(aes\)|aes|sha256|xchacha12|xchacha20|adiantum|nhpoly1305|ecb\(aes\)|cbc\(aes\)) ' | sort -u
    echo "== cryptsetup"; cs --version
    echo "== cryptsetup defaults"; cs --help | sed -n '/Default compiled-in/,$p'
    echo "== fio"; x fio --version
  } > "$OUT/info.txt" 2>&1
  cat "$OUT/info.txt"
}

# Loads our modules; stock modules that get pulled in (libpoly1305, chacha-neon, AF_ALG) are
# recorded so cleanup removes exactly what was not loaded before.
cmd_modules_load() {
  [ -f "$ST/lsmod-before" ] || lsmod | awk 'NR>1{print $1}' | sort > "$ST/lsmod-before"
  lsmod | grep -q '^loop ' || insmod "$B/modules/loop.ko"
  modprobe libpoly1305
  modprobe chacha-neon
  lsmod | grep -q '^nhpoly1305 ' || insmod "$B/modules/nhpoly1305.ko"
  lsmod | grep -q '^nhpoly1305_neon ' || insmod "$B/modules/nhpoly1305-neon.ko"
  lsmod | grep -q '^adiantum ' || insmod "$B/modules/adiantum.ko"
  grep -E '^ *[0-9]+ loop$' /proc/devices
  lsmod | grep -E '^(loop|adiantum|nhpoly1305|nhpoly1305_neon|chacha_neon|libpoly1305|libchacha) '
  cat /proc/sys/kernel/tainted
}

cmd_cs_bench() {
  {
    echo "== cryptsetup benchmark (defaults)"
    cs benchmark
    echo "== adiantum"
    cs benchmark -c xchacha12,aes-adiantum-plain64 -s 256
    cs benchmark -c xchacha20,aes-adiantum-plain64 -s 256
    echo "== argon2id, 1 s target, 4 threads, memory per run"
    for m in 65536 131072 262144 524288; do
      cs benchmark --pbkdf argon2id --pbkdf-memory "$m" --pbkdf-parallel 4 --iter-time 1000
    done
  } 2>&1 | tee "$OUT/cryptsetup-benchmark.txt"
}

cmd_argon2() {
  local hdr=$B/img/argon2-hdr.img f=$OUT/argon2.txt
  [ -f "$KEY" ] || x dd if=/dev/urandom of="$KEY" bs=64 count=1 status=none
  x dd if=/dev/zero of="$hdr" bs=1M count=32 status=none
  : > "$f"
  # t = 1000 or 2000: cryptsetup's own benchmark picks the iterations for that time and lowers the
  # memory when even its minimum of 4 iterations takes longer. t = min4: memory exactly as asked,
  # 4 iterations, to show the unlock time floor of that memory size.
  for m in 65536 131072 262144 524288; do
    for t in 1000 2000 min4; do
      log "argon2id memory=${m}KiB iter-time=${t}"
      local fmt0 fmt1 how
      if [ "$t" = min4 ]; then how=(--pbkdf-force-iterations 4); else how=(--iter-time "$t"); fi
      fmt0=$(cut -d' ' -f1 /proc/uptime)
      cs luksFormat -q --type luks2 --pbkdf argon2id --pbkdf-memory "$m" --pbkdf-parallel 4 \
        "${how[@]}" --key-file "$KEY" "$hdr"
      fmt1=$(cut -d' ' -f1 /proc/uptime)
      local dump
      dump=$(cs luksDump "$hdr" | awk '/^Keyslots:/{k=1} k && /(PBKDF|Time cost|Memory|Threads):/{gsub(/^[ \t]+/,""); printf "%s; ", $0}')
      for i in 1 2 3; do
        local r
        r=$(x time -f '%e %U %S %M' "$LD" --library-path "$R/usr/lib" "$R/usr/bin/cryptsetup" \
          open --test-passphrase --key-file "$KEY" "$hdr" 2>&1 | tail -n 1)
        echo "argon2id target_ms=$t memory_kib=$m run=$i format_s=$(awk -v a="$fmt0" -v b="$fmt1" 'BEGIN{print b-a}') wall_user_sys_maxrsskib=$r slot: $dump" | tee -a "$f"
      done
    done
  done
  for t in 1000 2000; do
    cs luksFormat -q --type luks2 --pbkdf pbkdf2 --hash sha256 --iter-time "$t" --key-file "$KEY" "$hdr"
    local it
    it=$(cs luksDump "$hdr" | awk '/^Keyslots:/{k=1} k && /Iterations:/{print $2; exit}')
    for i in 1 2 3; do
      local r
      r=$(x time -f '%e %U %S %M' "$LD" --library-path "$R/usr/lib" "$R/usr/bin/cryptsetup" \
        open --test-passphrase --key-file "$KEY" "$hdr" 2>&1 | tail -n 1)
      echo "pbkdf2-sha256 target_ms=$t iterations=$it run=$i wall_user_sys_maxrsskib=$r" | tee -a "$f"
    done
  done
  rm -f "$hdr"
}

cmd_img_create() {
  [ -f "$IMG" ] && { log "image exists"; return 0; }
  log "writing 1 GiB image $IMG"
  x dd if=/dev/zero of="$IMG" bs=1M count=1024 oflag=direct status=none
  sync
  ls -la "$IMG"
}

# fio job set. TARGET is a file (size taken from it) or a block device. "ro" = read jobs only.
cmd_fio() {
  local label=$1 target=$2 mode=${3:-rw}
  local common=(--ioengine=libaio --direct=1 --time_based=1 --runtime="$RUNTIME"
    --filename="$target" --norandommap=1 --randrepeat=0 --output-format=json --group_reporting=1)
  if [ -f "$target" ]; then
    common+=(--size="$(stat -c %s "$target")")
  fi
  local jobs="seqread:read:1M:4 randread-qd1:randread:4k:1 randread-qd16:randread:4k:16"
  [ "$mode" = ro ] || jobs="$jobs seqwrite:write:1M:4 randwrite-qd1:randwrite:4k:1 randwrite-qd16:randwrite:4k:16"
  local j name rw bs qd extra
  for j in $jobs; do
    IFS=: read -r name rw bs qd <<< "$j"
    extra=()
    case $rw in
      *write) extra=(--end_fsync=1) ;;
      *) [ "$mode" = ro ] && extra=(--readonly) ;;
    esac
    measure "$label-$name" "$LD" --library-path "$R/usr/lib" "$R/usr/bin/fio" --name="$name" --rw="$rw" --bs="$bs" --iodepth="$qd" "${common[@]}" \
      "${extra[@]}" --output="$OUT/fio/$label-$name.json"
  done
}

cmd_loop_up() {
  [ -f "$ST/loopdev" ] && { cat "$ST/loopdev"; return 0; }
  local dev
  dev=$(x losetup --find --show --direct-io=on "$IMG")
  echo "$dev" > "$ST/loopdev"
  x losetup --list --output NAME,SIZELIMIT,OFFSET,DIO,LOG-SEC,BACK-FILE "$dev" | tee -a "$OUT/log.txt"
}

cmd_loop_down() {
  [ -f "$ST/loopdev" ] || return 0
  x losetup -d "$(cat "$ST/loopdev")"
  rm -f "$ST/loopdev"
}

# LUKS2 on the loop device. The keyslot uses PBKDF2 with a forced low count here because unlock
# cost is measured separately (argon2); the data path is the same.
cmd_luks_up() {
  local kind=$1 flags=${2:-}
  local dev name=omkbench
  dev=$(cat "$ST/loopdev")
  [ -f "$KEY" ] || x dd if=/dev/urandom of="$KEY" bs=64 count=1 status=none
  case $kind in
    xts) cs luksFormat -q --type luks2 --cipher aes-xts-plain64 --key-size 512 --sector-size 4096 \
           --pbkdf pbkdf2 --pbkdf-force-iterations 1000 --key-file "$KEY" "$dev" ;;
    adiantum) cs luksFormat -q --type luks2 --cipher xchacha12,aes-adiantum-plain64 --key-size 256 \
           --sector-size 4096 --pbkdf pbkdf2 --pbkdf-force-iterations 1000 --key-file "$KEY" "$dev" ;;
    *) die "luks-up xts|adiantum" ;;
  esac
  local perf=()
  [ "$flags" = nowq ] && perf=(--perf-no_read_workqueue --perf-no_write_workqueue)
  cs open --type luks2 --key-file "$KEY" "${perf[@]}" "$dev" "$name"
  echo "/dev/mapper/$name" > "$ST/luksdev"
  { echo "== luks $kind $flags"; cs status "$name" | grep -v -i -E 'key|uuid'; } | tee -a "$OUT/log.txt"
}

cmd_luks_down() {
  [ -e /dev/mapper/omkbench ] && cs close omkbench
  rm -f "$ST/luksdev"
}

cmd_mkfs_mount() {
  local dev=$1
  mkdir -p "$MNT"
  x mkfs.ext4 -q -F "$dev"
  mount -t ext4 -o rw,relatime "$dev" "$MNT"
  echo "$MNT" > "$ST/mounted"
}

cmd_umount_fs() {
  if grep -q " $MNT " /proc/mounts; then umount "$MNT"; fi
  rm -f "$ST/mounted"
}

# The package set: /usr/include of the chroot (about 16,000 small files, 190 MB), as an
# uncompressed tar in a tmpfs, so reading the source costs no disk I/O in any variant.
cmd_pack_tar() {
  mkdir -p "$TMP"
  grep -q " $TMP " /proc/mounts || mount -t tmpfs -o size=320m,mode=0700 omkbench-tmp "$TMP"
  [ -f "$TMP/pkgset.tar" ] || x tar -C "$R/usr" -cf "$TMP/pkgset.tar" include
  ls -la "$TMP/pkgset.tar"
  x tar -tf "$TMP/pkgset.tar" | grep -c -v '/$' | sed 's/^/files: /'
}

cmd_smallfile() {
  local label=$1 dir=$2
  mkdir -p "$dir/work"
  measure "$label-untar" sh -c "'$LD' --library-path '$R/usr/lib' '$R/usr/bin/tar' -C '$dir/work' -xf '$TMP/pkgset.tar' && '$LD' --library-path '$R/usr/lib' '$R/usr/bin/sync' -f '$dir/work'"
  py "$B/scripts/dropcache.py" "$dir/work"
  measure "$label-read" env PYTHONHOME="$R/usr" "$LD" --library-path "$R/usr/lib" "$R/usr/bin/python3" "$B/scripts/readtree.py" "$dir/work"
  measure "$label-delete" sh -c "rm -rf '$dir/work/include' && '$LD' --library-path '$R/usr/lib' '$R/usr/bin/sync' -f '$dir/work'"
  rmdir "$dir/work" 2>/dev/null || true
}

# Power per busy core: fio's cpuio engine keeps 1, 2 and 4 cores at 100 % for RUNTIME seconds.
cmd_calibrate() {
  local n
  for n in 1 2 4; do
    measure "calib-cpu$n" "$LD" --library-path "$R/usr/lib" "$R/usr/bin/fio" --name=burn --ioengine=cpuio \
      --cpuload=100 --numjobs="$n" --time_based=1 --runtime="$RUNTIME" --output-format=json \
      --output="$OUT/fio/calib-cpu$n.json"
  done
}

cmd_cleanup() {
  cmd_umount_fs || true
  cmd_luks_down || true
  cmd_loop_down || true
  if grep -q " $TMP " /proc/mounts; then umount "$TMP"; fi
  rm -rf "$B/img" "$B/keys" "$TMP" "$B/mnt" "$B/work-home"
  local m
  for m in adiantum nhpoly1305_neon nhpoly1305 loop; do
    lsmod | grep -q "^$m " && rmmod "$m"
  done
  if [ -f "$ST/lsmod-before" ]; then
    # Stock modules autoloaded during the bench (AF_ALG for cryptsetup benchmark, chacha, poly1305).
    for m in algif_skcipher algif_hash af_alg chacha_neon chacha_generic libchacha libpoly1305; do
      if lsmod | grep -q "^$m " && ! grep -qx "$m" "$ST/lsmod-before"; then
        rmmod "$m" 2>/dev/null || log "could not rmmod $m"
      fi
    done
  fi
  lsmod | awk 'NR>1{print $1}' | sort > "$ST/lsmod-after"
  if [ -f "$ST/lsmod-before" ]; then
    diff "$ST/lsmod-before" "$ST/lsmod-after" && log "module list back to the state before the bench"
  fi
  ls /dev/mapper; grep -E '^ *[0-9]+ loop$' /proc/devices || log "no loop driver loaded"
}

c=${1:-}
[ -n "$c" ] && shift
case $c in
  info) cmd_info ;;
  modules-load) cmd_modules_load ;;
  cs-bench) cmd_cs_bench ;;
  argon2) cmd_argon2 ;;
  img-create) cmd_img_create ;;
  fio) cmd_fio "$@" ;;
  loop-up) cmd_loop_up ;;
  loop-down) cmd_loop_down ;;
  luks-up) cmd_luks_up "$@" ;;
  luks-down) cmd_luks_down ;;
  mkfs-mount) cmd_mkfs_mount "$@" ;;
  umount-fs) cmd_umount_fs ;;
  pack-tar) cmd_pack_tar ;;
  smallfile) cmd_smallfile "$@" ;;
  calibrate) cmd_calibrate ;;
  cleanup) cmd_cleanup ;;
  *) sed -n '3,25p' "$0"; exit 2 ;;
esac

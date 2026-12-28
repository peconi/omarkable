#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# spike-tablet.sh: the encryption-system spike on the tablet (docs/encryption-system.md section 9).
# Runs in full mode (omarkable's kernel: loop and trusted keys), as root. Touches no slot and no
# partition: a CAAM test key that lives only in this process's keyring, a RAM file and one
# throwaway file on the data partition in omarkable's own directory, all removed at the end
# (also on any failure, by the EXIT trap).
#
#   spike-tablet.sh info | seal | bench | all      results under $OUT (default /tmp/omk-cryptsys)
#
# Needs omk-cryptinit next to this script (built by full/crypt/build.sh).
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
CI=$here/omk-cryptinit
OUT=${OUT:-/tmp/omk-cryptsys}
DATA=/run/omarkable/data/omarkable
RAMF=/dev/shm/omk-cryptsys.img
DATAF=$DATA/crypt-spike-$$.img
MB=${MB:-256}
mkdir -p "$OUT"
log() { printf '[%s] %s\n' "$(date +%T)" "$*" | tee -a "$OUT/log.txt"; }

LOOPS=() MAPS=() LOADED_LOOP=0
cleanup() {
  set +e
  for m in "${MAPS[@]}"; do "$CI" remove "$m" >/dev/null 2>&1 || true; done
  for l in "${LOOPS[@]}"; do losetup -d "$l" 2>/dev/null || true; done
  rm -f "$RAMF" "$DATAF" "$OUT/blob" 2>/dev/null || true
  [ "$LOADED_LOOP" = 1 ] && { rmmod loop 2>/dev/null || true; }
  return 0
}
trap cleanup EXIT INT TERM

need_full() {
  [ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 3; }
  [ -x "$CI" ] || { echo "no $CI" >&2; exit 3; }
  case $(uname -r) in *omarkable*) ;; *) echo "needs omarkable's kernel (full mode)" >&2; exit 3 ;; esac
}

cpu_busy() { awk '/^cpu / { print $2 + $3 + $4 + $7 + $8; exit }' /proc/stat; }   # user nice system irq softirq (jiffies)

info() {
  {
    echo "== uname"; uname -a
    echo "== cmdline"; tr ' ' '\n' < /proc/cmdline | grep -E '^(root|trusted\.source)=' || true
    echo "== xts and caam in /proc/crypto (name driver priority)"
    awk '/^name/ { n = $3 } /^driver/ { d = $3 } /^priority/ { p = $3 } /^$/ { if (n ~ /xts|aes/ && (d ~ /caam|ce|neon|generic/)) print n, d, p; n = d = p = "" }' /proc/crypto | sort -u
    echo "== CAAM and trusted keys in the kernel log"
    dmesg | grep -iE 'caam|trusted|insecure test key' | tail -20 || true
    echo "insecure_test_key_lines=$(dmesg | grep -c 'insecure test key' || true)"
    echo "== keyutils"; command -v keyctl || echo "no keyctl"
    echo "== data partition"; findmnt -no SOURCE,TARGET,OPTIONS /run/omarkable/data || echo "not mounted"
    df -k /run/omarkable/data 2>/dev/null | tail -1 || true
    echo "== memory"; grep -E 'MemAvailable|MemTotal' /proc/meminfo
    echo "== what a panel prompt before the system would need (KiB): display runtime, waveforms, bridge"
    du -sk /usr/lib/omarkable/vendor /usr/share/remarkable /usr/lib/omarkable/bin/omarkable-panel 2>/dev/null || true
    echo "== loaded modules (name size)"; awk '{ print $1, $2 }' /proc/modules
    echo "== boot timing"; systemd-analyze 2>/dev/null | head -2 || true
  } 2>&1 | tee "$OUT/info.txt"
}

loop_up() {   # file -> loop device (direct I/O, so the page cache sits only above dm-crypt)
  if ! grep -q '^loop ' /proc/modules && [ ! -e /dev/loop-control ]; then modprobe loop && LOADED_LOOP=1; fi
  local l
  case $1 in
    /dev/shm/*) l=$(losetup --find --show "$1") ;;                   # tmpfs has no O_DIRECT
    *) l=$(losetup --find --show --direct-io=on "$1") ;;
  esac
  LOOPS+=("$l"); echo "$l"
}

seal() {
  need_full
  local t0 t1 l d n sect
  log "seal: a new 64-byte key generated and sealed by the CAAM (trusted key, kernel RNG)"
  t0=$(date +%s%N); "$CI" new-key omk:spike 64 > "$OUT/blob"; t1=$(date +%s%N)
  log "seal: blob $(tr -d '\n' < "$OUT/blob" | wc -c) hex chars in $(( (t1 - t0) / 1000000 )) ms (the key itself never left the kernel)"
  dd if=/dev/zero of="$RAMF" bs=1M count=64 status=none
  l=$(loop_up "$RAMF"); sect=$(( 64 * 2048 ))
  t0=$(date +%s%N); d=$("$CI" open omkspike "$l" 0 "$sect" 4096 aes-xts-plain64 64 "$OUT/blob"); t1=$(date +%s%N); MAPS+=(omkspike)
  log "open #1 (unseal + dm-crypt): $(( (t1 - t0) / 1000000 )) ms, $d; table: $(dmsetup table omkspike 2>/dev/null | sed 's/ [0-9a-f]\{64,\} / <key> /' || echo '?')"
  head -c 4194304 /dev/urandom > "$OUT/pattern"
  dd if="$OUT/pattern" of="$d" bs=1M oflag=direct status=none conv=fsync
  "$CI" remove omkspike; MAPS=()
  n=$(cmp -s <(head -c 4194304 "$RAMF") "$OUT/pattern" && echo same || echo differs)
  log "ciphertext on the loop vs the plaintext: $n (must differ)"
  t0=$(date +%s%N); d=$("$CI" open omkspike "$l" 0 "$sect" 4096 aes-xts-plain64 64 "$OUT/blob" ro); t1=$(date +%s%N); MAPS+=(omkspike)
  n=$(cmp -s <(dd if="$d" bs=1M count=4 iflag=direct status=none) "$OUT/pattern" && echo same || echo differs)
  log "open #2 from the same blob ($(( (t1 - t0) / 1000000 )) ms): plaintext read back $n (must be same: the CAAM unsealed the same key)"
  "$CI" remove omkspike; MAPS=()
  # a damaged blob must be refused by the CAAM (its MAC), not give a different key
  awk '{ c = substr($0, 41, 1); r = (c == "0") ? "1" : "0"; print substr($0, 1, 40) r substr($0, 42) }' "$OUT/blob" > "$OUT/blob.bad"
  if "$CI" open omkspikebad "$l" 0 "$sect" 4096 aes-xts-plain64 64 "$OUT/blob.bad" ro > /dev/null 2> "$OUT/bad.err"; then
    MAPS+=(omkspikebad); log "damaged blob: ACCEPTED (unexpected)"
  else log "damaged blob: refused: $(tr '\n' ' ' < "$OUT/bad.err")"; fi
  rm -f "$OUT/blob.bad" "$OUT/pattern"
  log "insecure_test_key_lines=$(dmesg | grep -c 'insecure test key' || true) (0: blobs use this chip's unique key)"
  losetup -d "$l"; LOOPS=(); rm -f "$RAMF"
}

# one dd run: prints MiB/s and CPU-seconds per GiB
ddrun() {   # label if of extra...
  local label=$1 src=$2 dst=$3; shift 3
  sync; echo 3 > /proc/sys/vm/drop_caches
  local c0 c1 t0 t1 ms cpu
  c0=$(cpu_busy); t0=$(date +%s%N)
  dd if="$src" of="$dst" bs=1M count="$MB" status=none "$@"
  t1=$(date +%s%N); c1=$(cpu_busy)
  ms=$(( (t1 - t0) / 1000000 ))
  cpu=$(( (c1 - c0) * 1000 / $(getconf CLK_TCK) ))   # CPU milliseconds
  awk -v l="$label" -v mb="$MB" -v ms="$ms" -v cpu="$cpu" 'BEGIN { printf "%-44s %7.1f MiB/s  %5.2f CPU-s per GiB\n", l, mb * 1000 / ms, cpu / 1000 * 1024 / mb }' | tee -a "$OUT/bench.txt"
}

bench_dev() {   # tag loopdev blob
  local tag=$1 l=$2 sect d
  sect=$(( $(blockdev --getsz "$l") ))
  ddrun "$tag plain loop write" /dev/zero "$l" oflag=direct conv=fsync
  ddrun "$tag plain loop read" "$l" /dev/null iflag=direct
  for v in "aes-xts-plain64 4096" "aes-xts-plain64 512" "capi:xts(ecb-aes-caam)-plain64 4096"; do
    set -- $v
    d=$("$CI" open omkbench "$l" 0 "$sect" "$2" "$1" 64 "$OUT/blob") || { log "$tag $1 $2: open failed"; continue; }
    MAPS+=(omkbench)
    ddrun "$tag dm-crypt $1 sector $2 write" /dev/zero "$d" oflag=direct conv=fsync
    ddrun "$tag dm-crypt $1 sector $2 read" "$d" /dev/null iflag=direct
    "$CI" remove omkbench; MAPS=()
  done
}

bench() {
  need_full
  [ -s "$OUT/blob" ] || "$CI" new-key omk:spike 64 > "$OUT/blob"
  : > "$OUT/bench.txt"
  log "bench: RAM file ($MB MiB, cipher-bound, no eMMC)"
  dd if=/dev/zero of="$RAMF" bs=1M count=$(( MB + 16 )) status=none
  local l; l=$(loop_up "$RAMF"); bench_dev ram "$l"; losetup -d "$l"; LOOPS=(); rm -f "$RAMF"
  if findmnt -n /run/omarkable/data > /dev/null && [ -f "$DATA/.omarkable-data" ]; then
    log "bench: throwaway file on the data partition ($MB MiB; it sits on reMarkable's own dm-crypt layer, so this is one extra layer on top)"
    dd if=/dev/zero of="$DATAF" bs=1M count=$(( MB + 16 )) status=none conv=fsync
    l=$(loop_up "$DATAF"); bench_dev p5file "$l"; losetup -d "$l"; LOOPS=(); rm -f "$DATAF"
  else log "bench: the data partition is not mounted at /run/omarkable/data; skipped"; fi
  log "bench done: $OUT/bench.txt"
}

case ${1:-} in
  info) info ;;
  seal) seal ;;
  bench) bench ;;
  all) info; seal; bench ;;
  *) sed -n '3,10p' "$0" >&2; exit 2 ;;
esac

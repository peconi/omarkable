#!/bin/sh
# test-bootalign-images.sh: full/lib/omk-bootalign.sh against reMarkable's REAL imx-boot files, with a
# release's own tools: tools/test-busybox.sh runs it with each release's BusyBox and bash
# (OMK_TEST_DEVICE_TOOLS); without that it uses the host's. The library runs on the reMarkable OS, so the
# i.MX header, the U-Boot version, the source proof (the running root's /boot/u-boot.itb and the pinned
# imx-boot), the copy and the way back are checked the way the tablet runs them. Needs the unpacked
# releases (tools/compat, docs/compat.md): OMK_STOCK_DIR (default ~/stock)/<release>/{root,swu/imx-boot}.
#   OMK_TEST_RELEASE=3.30.0.121 sh full/tests/test-bootalign-images.sh
# The running reMarkable OS is OMK_TEST_RELEASE on root_b (its imx-boot in mmcblk0boot1); full mode's
# mmcblk0boot0 holds an older release (OMK_TEST_TARGET_RELEASE; the owner's tablet: 3.29.1.0 under 3.30).
set -u
here=$(cd "$(dirname "$0")" && pwd -P)
full=${OMK_FULL_UNDER_TEST:-$here/..}
STOCK=${OMK_STOCK_DIR:-$HOME/stock}
V=${OMK_TEST_RELEASE:-3.30.0.121}
case $V in 3.30.*) T=3.29.1.0 ;; 3.29.*) T=3.26.0.68 ;; *) T=3.29.1.0 ;; esac
T=${OMK_TEST_TARGET_RELEASE:-$T}
for x in "$STOCK/$V/swu/imx-boot" "$STOCK/$T/swu/imx-boot" "$STOCK/$V/root/boot/u-boot.itb" "$STOCK/$T/root/boot/u-boot.itb" "$STOCK/$V/root/etc/os-release"; do
  [ -f "$x" ] || { echo "no $x (OMK_STOCK_DIR holds the unpacked reMarkable releases: tools/compat)"; exit 2; }
done
work=$(mktemp -d "${TMPDIR:-/tmp}/omk-bootimg.XXXXXX") || exit 1
work=$(cd "$work" && pwd -P)
trap 'rm -rf "$work"' EXIT
pass=0; fail=0
ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && sed 's/^/     | /' "$2"; }
DEV_PATH=$PATH; DEV_SH="sh"
if [ -n "${OMK_TEST_DEVICE_TOOLS:-}" ]; then DEV_PATH=$OMK_TEST_DEVICE_TOOLS; DEV_SH=$OMK_TEST_DEVICE_TOOLS/sh; fi
if command -v sha256sum >/dev/null 2>&1; then hsha() { sha256sum | cut -c1-64; }; else hsha() { shasum -a 256 | cut -c1-64; }; fi
area() { dd if="$1" bs=1024 skip=33 count=2560 2>/dev/null | hsha; }
outside() { { dd if="$1" bs=1024 count=33 2>/dev/null; dd if="$1" bs=1024 skip=2593 2>/dev/null; } | hsha; }
# the U-Boot version the host's tools find in a file (the library's own pipeline, host side)
hver() { LC_ALL=C tr -c 'A-Za-z0-9 .-' '\n' < "$1" | LC_ALL=C grep -o 'U-Boot 20[0-9][0-9]\.[0-9][0-9]-g[0-9a-f]*' | sed -n '1s/^U-Boot //p'; }
rel=$(sed -n 's/^IMG_VERSION=//p' "$STOCK/$V/root/etc/os-release" | tr -d '"' | sed -n 1p)
echo "running reMarkable $rel (root_b, mmcblk0boot1); full mode's mmcblk0boot0 holds $T's imx-boot"

# 4 MiB boot partitions as on the tablet: 0xff filler, reMarkable's imx-boot at 33 KiB, random bytes
# in persist and devconfig (so a write outside the area would show)
R=$work/sys; mkdir -p "$R/dev"
mkpart() {   # node imx-boot majmin
  f=$R/dev/$1
  dd if=/dev/zero bs=1024 count=4096 2>/dev/null | tr '\000' '\377' > "$f"
  dd if=/dev/urandom of="$f" bs=1024 seek=2593 count=1503 conv=notrunc 2>/dev/null
  dd if="$2" of="$f" bs=1024 seek=33 conv=notrunc 2>/dev/null
  mkdir -p "$R/sys/class/block/$1" "$R/sys/block/$1"
  echo 8192 > "$R/sys/class/block/$1/size"; echo "$3" > "$R/sys/class/block/$1/dev"; echo "$3" > "$R/dev/$1.majmin"
  echo 1 > "$R/sys/block/$1/force_ro"
}
mkpart mmcblk0boot1 "$STOCK/$V/swu/imx-boot" 179:16
mkpart mmcblk0boot0 "$STOCK/$T/swu/imx-boot" 179:8
b0=$R/dev/mmcblk0boot0; b1=$R/dev/mmcblk0boot1
orig0=$(hsha < "$b0"); orig1=$(hsha < "$b1"); out0=$(outside "$b0"); a1=$(area "$b1")
export R full V T rel STOCK work

dev() {   # out-file code: the slot and bootloader libraries under the release's tools and shell
  o=$1; shift
  PATH=$DEV_PATH OMK_FULL_SYSROOT=$R "$DEV_SH" -c '. "$full/lib/omk-slot.sh"; . "$full/lib/omk-bootalign.sh"; OMK_EXECUTE=1; eval "$1"' sh "$*" > "$o" 2>&1
}

# 1. the i.MX image vector table at 33 KiB of both partitions (tag d1, length 0020, version 40/41)
dev "$work/o1" 'echo "src=$(omk_ba_ivt mmcblk0boot1) tgt=$(omk_ba_ivt mmcblk0boot0)"; omk_ba_ivt_ok mmcblk0boot1 && omk_ba_ivt_ok mmcblk0boot0'; rc=$?
if [ $rc = 0 ] && grep -q '^src=d100204[01] tgt=d100204[01]$' "$work/o1"; then ok "$rel tools: the i.MX header of $V's and $T's imx-boot reads d100204x"
else bad "$rel tools: i.MX header (rc=$rc)" "$work/o1"; fi

# 2. U-Boot proper's version, the same the host's tools find in reMarkable's file
w1=$(hver "$STOCK/$V/swu/imx-boot"); w0=$(hver "$STOCK/$T/swu/imx-boot")
dev "$work/o2" 'echo "src=$(omk_ba_uboot mmcblk0boot1) tgt=$(omk_ba_uboot mmcblk0boot0)"'
if [ -n "$w1" ] && [ -n "$w0" ] && grep -q "^src=$w1 tgt=$w0\$" "$work/o2"; then ok "$rel tools: U-Boot versions $w1 ($V) and $w0 ($T)"
else bad "$rel tools: U-Boot versions (want $w1 / $w0)" "$work/o2"; fi

# 3. the source proof: the running root's u-boot.itb at 384 KiB and, for a pinned release, reMarkable's
#    whole imx-boot; the other release's itb and a wrong pin are refused
pins=$full/lib/imx-boot.sha256
pinned=$(awk -v v="$rel" '$1 == v { print $3 }' "$pins")
if [ -n "$pinned" ]; then
  if [ "$(hsha < "$STOCK/$V/swu/imx-boot")" = "$pinned" ]; then ok "the pin of $rel is reMarkable's imx-boot file"; else bad "the pin of $rel is not $V's swu/imx-boot"; fi
fi
dev "$work/o3a" 'omk_ba_source_proof mmcblk0boot1 "$STOCK/$V/root/boot/u-boot.itb" "$full/lib/imx-boot.sha256" "$rel"'; rc=$?
if [ $rc = 0 ] && [ ! -s "$work/o3a" ]; then ok "$rel tools: the source proof accepts $V's own bootloader (u-boot.itb${pinned:+ and the pinned imx-boot})"
else bad "$rel tools: source proof of the real source (rc=$rc)" "$work/o3a"; fi
dev "$work/o3b" 'omk_ba_source_proof mmcblk0boot1 "$STOCK/$T/root/boot/u-boot.itb" /dev/null "$rel"'; rc=$?
if [ $rc = 1 ] && grep -q "does not hold the running reMarkable OS's /boot/u-boot.itb" "$work/o3b"; then ok "$rel tools: the source proof refuses another release's u-boot.itb"
else bad "$rel tools: source proof with $T's itb (rc=$rc)" "$work/o3b"; fi
echo "$rel $(wc -c < "$STOCK/$V/swu/imx-boot" | tr -d ' ') 0000000000000000000000000000000000000000000000000000000000000000" > "$work/badpins"
PATH=$DEV_PATH OMK_FULL_SYSROOT=$R "$DEV_SH" -c '. "$full/lib/omk-slot.sh"; . "$full/lib/omk-bootalign.sh"; omk_ba_source_proof mmcblk0boot1 "$STOCK/$V/root/boot/u-boot.itb" "$1" "$rel"' sh "$work/badpins" > "$work/o3c" 2>&1; rc=$?
if [ $rc = 1 ] && grep -q "is not reMarkable's $rel file" "$work/o3c"; then ok "$rel tools: the source proof refuses an imx-boot that is not the pinned file"
else bad "$rel tools: source proof with a wrong pin (rc=$rc)" "$work/o3c"; fi

# 4. the checks before a write pass on two real boot partitions
dev "$work/o4" 'omk_ba_checks mmcblk0boot1 mmcblk0boot0'; rc=$?
if [ $rc = 0 ]; then ok "$rel tools: the checks before a write pass (size, node, force_ro, header, U-Boot)"; else bad "$rel tools: checks (rc=$rc)" "$work/o4"; fi

# 5. the copy: boot0's area becomes boot1's, boot0 saved whole first, nothing outside the area or in the
#    source changes, force_ro back to 1
dev "$work/o5" 'omk_ba_align mmcblk0boot1 mmcblk0boot0 "$R/bk/boot0.img" "$R/wd"'; rc=$?
if [ $rc = 0 ] && [ "$(area "$b0")" = "$a1" ] && [ "$(outside "$b0")" = "$out0" ] && [ "$(hsha < "$b1")" = "$orig1" ] \
   && [ "$(hsha < "$R/bk/boot0.img")" = "$orig0" ] && [ "$(cut -c1-64 "$R/bk/boot0.img.sha256")" = "$orig0" ] \
   && [ "$(cat "$R/sys/block/mmcblk0boot0/force_ro")" = 1 ]; then
  ok "$rel tools: the copy puts $V's imx-boot area into boot0, saved whole first, nothing else changed"
else bad "$rel tools: the copy (rc=$rc)" "$work/o5"; fi
dev "$work/o5b" 'omk_ba_inventory b a'
if grep -q 'bootloader_aligned=yes' "$work/o5b" && grep -q "bootloader_target=mmcblk0boot0 .*u-boot=$w1 " "$work/o5b"; then ok "$rel tools: aligned after the copy, boot0 names $w1"
else bad "$rel tools: inventory after the copy" "$work/o5b"; fi

# 6. the way back: the saved area returns, boot0 byte for byte as before
dev "$work/o6" 'omk_ba_restore mmcblk0boot0 "$R/bk/boot0.img" "$R/wd"'; rc=$?
if [ $rc = 0 ] && [ "$(hsha < "$b0")" = "$orig0" ] && [ "$(cat "$R/sys/block/mmcblk0boot0/force_ro")" = 1 ]; then ok "$rel tools: restore puts boot0 back byte for byte"
else bad "$rel tools: restore (rc=$rc)" "$work/o6"; fi

# 7. the saved partition is one of reMarkable's pinned imx-boot files (restore writes back only those);
#    the same image torn after its header and U-Boot string (a write stopped midway) is none of them
dev "$work/o7a" 'omk_ba_known_image_at "$R/bk/boot0.img" "$full/lib/imx-boot.sha256" && omk_ba_image_ok "$R/bk/boot0.img" "$full/lib/imx-boot.sha256" && echo image-ok'; rc=$?
cp "$R/bk/boot0.img" "$work/torn.img"; printf 'Z' | dd of="$work/torn.img" bs=1 seek=$((33792 + 1200000)) conv=notrunc 2>/dev/null
dev "$work/o7b" 'omk_ba_known_image_at "$work/torn.img" "$full/lib/imx-boot.sha256"; echo "known=$?"; omk_ba_image_ok "$work/torn.img" "$full/lib/imx-boot.sha256"; echo "ok=$?"; echo "ivt=$(omk_ba_ivt_at "$work/torn.img") uboot=$(omk_ba_uboot_at "$work/torn.img")"'
if [ $rc = 0 ] && [ "$(sed -n 1p "$work/o7a")" = "$T" ] && grep -q '^image-ok$' "$work/o7a" && grep -q '^known=1$' "$work/o7b" && grep -q '^ok=1$' "$work/o7b" \
   && grep -q "^ivt=d100204[01] uboot=$w0\$" "$work/o7b"; then ok "$rel tools: the saved boot0 is reMarkable's pinned $T imx-boot; torn after its header and U-Boot string, it is refused"
else bad "$rel tools: pinned saved image (rc=$rc)" "$work/o7a"; sed 's/^/     | /' "$work/o7b"; fi

printf '%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" = 0 ]

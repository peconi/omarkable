#!/bin/bash
# The offline checks of a new reMarkable Paper Pro release, run by tools/compat/watch-stock.sh on the arm64
# build host (the FireFly) right after fetch-stock.sh extracted it and stock-compat.py compared it
# (docs/compat.md, "The watcher"). Nothing here touches a tablet.
#
#   tools/compat/newrel-checks.sh VERSION BASE
#
# VERSION the new release, BASE the supported release it is compared with; both extracted under
# $OMK_STOCK_DIR (default ~/stock). Prints one line per check and a last line
#   CHECKS_RESULT=PASS | CHECKS_RESULT=FINDINGS n: name, name
# Checks:
#   capability   host/remote/probe.sh's display-engine read on the new root (engine_abi): 3 or 4 is what the
#                host installer accepts (host/device.sh omk_check_os), 0 is refused
#   kernel       install-full.sh plan on a fake tablet root made from the new release's os-release, kernel
#                release, fitImage, display engine and swupdate args (the full-mode test suite's fixture):
#                which kernel full mode picks without --kernel, and that nothing blocks
#   bootloader   reMarkable's imx-boot of the release (swu/imx-boot): size inside the window the bootloader
#                copy handles, its sha256 against full/lib/imx-boot.sha256 (a new imx-boot needs a pin row,
#                printed ready to add), update-bootloader.sh unchanged from BASE
#   rootfs       its root file system's superblock (mkfs time, UUID, no label) against
#                full/lib/remarkable-rootfs.list (a new release needs its row, printed ready to add)
#   keystore     the passcode path: homekey present, its "Error retrieving PIN" answer (omarkable-storage
#                shows the passcode pad on it) still in it, tee-supplicant present, homekey.service when BASE had one
#   busybox      tools/test-busybox.sh --local VERSION: the reMarkable-side shell under the release's own
#                BusyBox (set OMK_NEWREL_BUSYBOX=skip to leave it out, tests only)
# Exit 0 always when it could run (the verdict is the last line); 2 usage or a missing tree.
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
REPO=${OMK_WATCH_REPO:-$(cd "$here/../.." && pwd -P)}
STOCK=${OMK_STOCK_DIR:-$HOME/stock}
V=${1:-}; B=${2:-}
[ -n "$V" ] && [ -n "$B" ] || { echo "usage: newrel-checks.sh VERSION BASE" >&2; exit 2; }
N=$STOCK/$V; O=$STOCK/$B
[ -d "$N/root/etc" ] || { echo "newrel-checks: no extracted release $N" >&2; exit 2; }
WINDOW=3111936   # the bytes the bootloader copy handles from 33 KiB (docs/bootloader-align.md)
finds=()
line() { echo "CHECK $1: $2"; case $2 in FINDING*) finds[${#finds[@]}]=$1 ;; esac; }
sha() { sha256sum "$1" 2>/dev/null | cut -d' ' -f1; }

# capability: the probe's own engine read, pointed at the new root
abi() {
  sed -e "s#^e=/usr/lib/plugins#e=$1/usr/lib/plugins#" "$REPO/host/remote/probe.sh" | sh 2>/dev/null \
    | sed -n 's/^engine_abi=//p' | head -n 1
}
if ! grep -q '^e=/usr/lib/plugins/scenegraph/libqsgepaper.so' "$REPO/host/remote/probe.sh"; then
  line capability "FINDING the probe's display-engine read moved (host/remote/probe.sh): update newrel-checks.sh"
else
  a=$(abi "$N/root"); b=$(abi "$O/root")
  case $a in
    3 | 4) line capability "OK engine_abi=$a (base $B: ${b:-?}): the host installer accepts it (untested-release prompt, then install)" ;;
    0) line capability "FINDING engine_abi=0: the display engine lacks an entry point the bridge needs; the host installer refuses this release" ;;
    *) line capability "FINDING engine_abi unreadable ('$a'): the display check cannot run on this release" ;;
  esac
fi

# kernel choice: install-full.sh plan with the full-mode suite's fixture
T=$REPO/full/tests/test-install-full.sh
end=$(grep -n '^no_writes()' "$T" 2>/dev/null | head -n 1 | cut -d: -f1)
if [ -z "$end" ] || ! grep -q '^fixture()' "$T" || ! grep -q '^prepared_image()' "$T" || ! grep -q '^runit()' "$T"; then
  line kernel "FINDING the full-mode test fixture changed (fixture, prepared_image, runit in $T): update newrel-checks.sh"
else
  P=$(mktemp -d "${TMPDIR:-/tmp}/omk-newrel.XXXXXX")
  sed -n "1,${end}p" "$T" > "$REPO/full/tests/.newrel-prelude.sh"
  (
    export OMK_FULL_UNDER_TEST=$REPO/full
    # shellcheck disable=SC1091
    . "$REPO/full/tests/.newrel-prelude.sh" > /dev/null 2>&1
    trap 'rm -rf "$work"' EXIT
    S0=$N/root; K=$(ls "$S0/lib/modules" | head -n 1)
    fixture a > /dev/null 2>&1; prepared_image b > /dev/null 2>&1
    # the fixture's fake tablet root and home: never the build host's own paths
    [ -n "${work:-}" ] && [ -d "$work" ] || exit 1
    case ${R:-}:${H:-} in "$work"/?*:"$work"/?*) ;; *) exit 1 ;; esac
    [ -d "$R/etc" ] && [ -d "$H" ] || exit 1
    cp "$S0/etc/os-release" "$R/etc/os-release"
    echo "$K" > "$R/proc/sys/kernel/osrelease"; rm -rf "$R/lib/modules"/*; mkdir -p "$R/lib/modules/$K"
    cp "$S0/boot/fitImage" "$R/boot/fitImage"
    cp "$S0/usr/lib/plugins/scenegraph/libqsgepaper.so" "$R/usr/lib/plugins/scenegraph/libqsgepaper.so"
    mkdir -p "$R/usr/lib/swupdate/conf.d"
    cp "$S0/usr/lib/swupdate/conf.d/09-swupdate-args" "$R/usr/lib/swupdate/conf.d/" 2>/dev/null
    FIT=$(sha256sum "$R/boot/fitImage" | cut -d' ' -f1)
    # the release the tablet will report (its os-release), as install-full.sh reads it there
    IV=$(sed -n 's/^IMG_VERSION=//p' "$S0/etc/os-release" | tr -d '"' | head -n 1)
    sed -i -e "s/^stock_os=.*/stock_os=${IV:-$V}/" -e "s/^fitimage_sha256=.*/fitimage_sha256=$FIT/" "$H/full/stage/image.env"
    runit "$P/plan" plan; echo "rc=$?" > "$P/rc"
    runit "$P/plan-omk" plan --kernel omarkable; echo "rc=$?" > "$P/rc-omk"
  ) > /dev/null 2>&1
  rm -f "$REPO/full/tests/.newrel-prelude.sh"
  rc=$(sed -n 's/^rc=//p' "$P/rc" 2>/dev/null); rco=$(sed -n 's/^rc=//p' "$P/rc-omk" 2>/dev/null)
  k=$(grep -m1 -E '^(image_)?kernel=' "$P/plan" 2>/dev/null | sed 's/ *(.*//'); ea=$(grep -m1 '^stock_engine_abi' "$P/plan" 2>/dev/null)
  blk=$(grep -m1 'BLOCKED' "$P/plan" 2>/dev/null)
  if [ "$rc" = 0 ] && [ -n "$k" ] && [ -z "$blk" ]; then
    if [ "$rco" = 0 ]; then ko="omarkable's kernel also accepted"; else ko="--kernel omarkable refused (exit ${rco:-?}: its kernel is built for another release)"; fi
    line kernel "OK install-full.sh plan picks $k (${ea:-stock_engine_abi ?}), nothing blocks; $ko"
  else
    line kernel "FINDING install-full.sh plan exit ${rc:-?}: ${blk:-${k:-no kernel line}} ($(grep -m1 -E 'BLOCKED|refus|error' "$P/plan" 2>/dev/null | cut -c1-160))"
  fi
  rm -rf "$P"
fi

# bootloader area
ib=$N/swu/imx-boot
if [ ! -f "$ib" ]; then
  line bootloader "FINDING no imx-boot in the release's update file"
else
  s=$(sha "$ib"); z=$(stat -c %s "$ib")
  pins=$REPO/full/lib/imx-boot.sha256
  pinrel=$(awk -v s="$s" '!/^#/ && $3 == s { print $1 }' "$pins" | head -n 1)
  ub=same; [ "$(sha "$N/swu/update-bootloader.sh")" = "$(sha "$O/swu/update-bootloader.sh")" ] || ub=CHANGED
  if [ "$z" -gt "$WINDOW" ]; then
    line bootloader "FINDING imx-boot is $z bytes, more than the $WINDOW the bootloader copy handles"
  elif [ "$ub" = CHANGED ]; then
    line bootloader "FINDING update-bootloader.sh differs from $B's: reMarkable changed where or how imx-boot is written (docs/bootloader-align.md)"
  elif awk -v v="$V" '!/^#/ && $1 == v { f = 1 } END { exit !f }' "$pins"; then
    line bootloader "OK imx-boot pinned in full/lib/imx-boot.sha256 ($z bytes), update-bootloader.sh same as $B"
  elif [ -n "$pinrel" ]; then
    line bootloader "OK the same imx-boot as $pinrel ($z bytes); pin row to add: $V $z $s"
  else
    line bootloader "FINDING a new imx-boot ($z bytes): the bootalign pins need a row in full/lib/imx-boot.sha256: $V $z $s"
  fi
fi

# the root file system's superblock: the uninstaller knows an older backup of the slot as this release's
# by its mkfs time and UUID, with no label (full/lib/remarkable-rootfs.list, backup_holds; review bootcheck6
# L-W1). The rows alone decide (review bootcheck7 L4: reMarkable's build time 1302044400 is Yocto's default
# for any reproducible build), so a new release always needs its row: printed ready to add, like the
# imx-boot pin above.
rf=$N/rootfs.ext4.verity
rl=$REPO/full/lib/remarkable-rootfs.list
if [ ! -f "$rf" ]; then
  line rootfs "FINDING no rootfs.ext4.verity in $N"
else
  rt=$(od -An -tu4 -j 1288 -N 4 "$rf" | tr -d ' '); ru=$(od -An -tx1 -j 1128 -N 16 "$rf" | tr -d ' \n')
  rlab=$(dd if="$rf" bs=1 skip=1144 count=16 2>/dev/null | tr -d '\000')
  if [ -n "$rlab" ]; then
    line rootfs "FINDING its root has the label '$rlab': backup_holds takes only an unlabelled root for a reMarkable release, so an older backup of it reads as unknown (full/install-full.sh needs a change, then the row: $V $rt $ru)"
  elif awk -v v="$V" -v t="$rt" -v u="$ru" '!/^#/ && $1 == v && $2 == t && $3 == u { f = 1 } END { exit !f }' "$rl"; then
    line rootfs "OK its root's superblock is listed in full/lib/remarkable-rootfs.list"
  else
    line rootfs "FINDING its root's superblock (mkfs time $rt) is not in full/lib/remarkable-rootfs.list: an older backup of it reads as unknown until it has the row; row to add: $V $rt $ru"
  fi
fi

# the passcode / key store path
hk=$N/root/usr/sbin/homekey
if [ ! -f "$hk" ]; then
  line keystore "FINDING /usr/sbin/homekey is gone: full mode's storage cannot unlock the reMarkable's home this way"
elif ! grep -aq 'Error retrieving PIN' "$hk"; then
  line keystore "FINDING homekey no longer says 'Error retrieving PIN': omarkable-storage would not show the passcode pad"
elif ls "$O/root"/{lib,usr/lib}/systemd/system/homekey.service > /dev/null 2>&1 \
     && ! ls "$N/root"/{lib,usr/lib}/systemd/system/homekey.service > /dev/null 2>&1; then
  line keystore "FINDING homekey.service is gone (it was in $B)"
elif [ ! -e "$N/root/usr/sbin/tee-supplicant" ] && [ ! -e "$N/root/usr/bin/tee-supplicant" ]; then
  line keystore "FINDING tee-supplicant is gone"
else
  hs=same; [ "$(sha "$hk")" = "$(sha "$O/root/usr/sbin/homekey")" ] || hs="changed (a device unlock test shows it)"
  line keystore "OK homekey with its passcode answer and tee-supplicant present; homekey $hs"
fi

# the reMarkable-side shell under the release's own BusyBox
if [ "${OMK_NEWREL_BUSYBOX:-}" = skip ]; then
  line busybox "SKIPPED (OMK_NEWREL_BUSYBOX=skip)"
else
  bl=$(mktemp "${TMPDIR:-/tmp}/omk-newrel-bb.XXXXXX")
  ( cd "$REPO" && OMK_STOCK_DIR=$STOCK nice -n 19 bash tools/test-busybox.sh --local "$V" ) > "$bl" 2>&1; brc=$?
  if [ "$brc" = 0 ] && grep -q 'ALL PASSED' "$bl"; then
    line busybox "OK tools/test-busybox.sh --local $V: ALL PASSED"
  else
    line busybox "FINDING tools/test-busybox.sh --local $V exit $brc: $(grep -m2 -E 'FAIL|refus|invalid|unrecognized' "$bl" | tr '\n' ' ' | cut -c1-200)"
    sed 's/^/    | /' "$bl" | tail -n 30
  fi
  rm -f "$bl"
fi

if [ ${#finds[@]} -eq 0 ]; then echo "CHECKS_RESULT=PASS"
else echo "CHECKS_RESULT=FINDINGS ${#finds[@]}: $(printf '%s\n' "${finds[@]}" | paste -sd, - | sed 's/,/, /g')"; fi
exit 0

#!/bin/sh
# omarkable full-mode rehearsal, runs ON the tablet (stock OS shell) as root.
# Runs `omarkable-panel --test-pattern` INSIDE the omarkable Arch chroot with the runtime made
# by collect-vendor.sh: the stock loader and glibc from vendor/lib (so the Arch glibc version
# does not matter), the waveforms bind-mounted read-only at their stock path, and the devconfig
# shim on PATH. Nothing of the stock OS is used from outside except the kernel and sysfs/dev.
# xochitl is stopped and ALWAYS restarted by panel-test.sh. Mounts are undone at the end.
#   setsid sh chroot-probe.sh [omarkable-panel args] </dev/null >LOG 2>&1 &
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
OMK=/home/root/omarkable
R=$OMK/root
V=$OMK/vendor
BIN=$HERE/../dist/aarch64/omarkable-panel
T=$R/run/omk-bridge-test   # under the chroot's /run (a tmpfs), gone when it is unmounted
IN=/run/omk-bridge-test    # the same path seen from inside

[ -x "$V/lib/ld-linux-aarch64.so.1" ] || { echo "chroot-probe: run collect-vendor.sh first"; exit 1; }
[ -x "$R/usr/bin/env" ] || { echo "chroot-probe: no chroot at $R"; exit 1; }
"$OMK/bin/omk-chroot" mount || { echo "chroot-probe: chroot mount failed"; exit 1; }

created_share=0
cleanup() {
    umount "$R/usr/share/remarkable" 2>/dev/null
    [ "$created_share" = 1 ] && rmdir "$R/usr/share/remarkable"
    umount "$T/vendor" 2>/dev/null
    rm -rf "$T"
    echo "chroot-probe: mounts undone"
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP

mkdir -p "$T/vendor" "$T/bin"
mount --bind "$V" "$T/vendor" && mount -o remount,bind,ro "$T/vendor" || exit 1
cp "$BIN" "$T/bin/omarkable-panel"
if [ ! -d "$R/usr/share/remarkable" ]; then
    mkdir "$R/usr/share/remarkable"
    created_share=1
fi
mount --bind /usr/share/remarkable "$R/usr/share/remarkable" &&
    mount -o remount,bind,ro "$R/usr/share/remarkable" || exit 1

[ $# -eq 0 ] && set -- --test-pattern --hold 3
echo "chroot-probe: glibc inside the chroot: $(chroot "$R" /usr/bin/ldd --version 2>/dev/null | head -n 1)"
OMK_PANEL_WRAP="chroot $R /usr/bin/env -i PATH=$IN/vendor/bin:/usr/bin $IN/vendor/lib/ld-linux-aarch64.so.1 --library-path $IN/vendor/lib" \
OMK_PANEL_BIN=$IN/bin/omarkable-panel \
    sh "$HERE/panel-test.sh" 40 -- --vendor "$IN/vendor/lib" "$@"
rc=$?
echo "chroot-probe: panel-test exit $rc"
exit $rc

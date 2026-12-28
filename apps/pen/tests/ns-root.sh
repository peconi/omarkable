#!/bin/sh
# ns-root.sh: the private test root for the off-screen pen tests. Runs on the STOCK OS as root,
# under `unshare -m` (offscreen.sh starts it), so every mount below exists only in this mount
# namespace and disappears with its last process.
#
# The test root is an overlay: the main chroot read-only below, the test's own changes in
# $PT/upper. It has its own /run (its own seatd socket) and its own udev database that lists
# ONLY the synthetic test pen (penclone.py): libinput skips every device without udev data, so the
# Type Folio, the touch screen and the real pen are never opened. Nothing here touches the main
# root's /run, the panel or xochitl.
# SPDX-License-Identifier: MIT
set -eu
R=${OMK_ROOT:-/home/root/omarkable/root}
PT=${OMK_PEN_TEST:-/home/root/omarkable/pen-test}
P=$PT/root
U=omk

mount --make-rprivate /
mkdir -p "$PT/upper" "$PT/work" "$P"
mount -t overlay omk-pen-test -o "lowerdir=$R,upperdir=$PT/upper,workdir=$PT/work" "$P"
mount -t proc proc "$P/proc"
mount -t sysfs sysfs "$P/sys"
mount -t devtmpfs -o mode=0755,nosuid devtmpfs "$P/dev"
mount -t devpts -o nosuid,noexec,gid=5,mode=0620,ptmxmode=0666 devpts "$P/dev/pts"
mount -t tmpfs -o nosuid,nodev,mode=1777 shm "$P/dev/shm"
mount -t tmpfs -o nosuid,nodev,mode=0755,size=32m run "$P/run"
mkdir -p "$P/run/udev/data" "$P/run/user/1000"
cp "$PT"/udev-data/* "$P/run/udev/data/"
chown 1000:1000 "$P/run/user/1000"
chmod 0700 "$P/run/user/1000"
cp /etc/resolv.conf "$P/etc/resolv.conf" 2>/dev/null || true

chroot "$P" /usr/bin/seatd -g seat -l info > "$PT/seatd.log" 2>&1 &
i=0
while [ ! -S "$P/run/seatd.sock" ]; do
  i=$((i + 1)); [ $i -lt 50 ] || { echo "ns-root: seatd did not start" >&2; exit 1; }; sleep 0.1
done

exec chroot "$P" /usr/bin/setpriv --reuid=$U --regid=$U --init-groups -- \
  /usr/bin/env -i -C /home/$U HOME=/home/$U USER=$U LOGNAME=$U SHELL=/usr/bin/bash \
  LANG=C.UTF-8 NO_AT_BRIDGE=1 GTK_A11Y=none PATH=/usr/local/bin:/usr/bin XDG_RUNTIME_DIR=/run/user/1000 \
  XDG_SESSION_TYPE=wayland XDG_CURRENT_DESKTOP=sway TERMINAL=foot OMK_PEN_TEST=1 \
  WLR_BACKENDS=headless,libinput WLR_RENDERER=pixman WLR_HEADLESS_OUTPUTS=1 WLR_LIBINPUT_NO_DEVICES=1 \
  LIBSEAT_BACKEND=seatd SEATD_SOCK=/run/seatd.sock \
  /usr/bin/sway -c /var/tmp/omk-pen-test/sway.conf

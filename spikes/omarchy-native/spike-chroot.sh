#!/bin/sh
# spike-chroot: mount, enter and unmount the native-Omarchy spike root on the tablet.
#   spike-chroot.sh mount            fresh proc/sys/dev/devpts/shm/run instances in the root
#   spike-chroot.sh umount           undo every mount under the root (fails if still in use)
#   spike-chroot.sh status           list the mounts under the root
#   spike-chroot.sh run CMD...       CMD as root inside the root (mounts first)
#   spike-chroot.sh user CMD...      CMD as the spike user (omk, uid 1000)
# A separate root from omarkable's light mode (/home/root/omarkable/root, owned by rootfs): this
# one is /home/root/omarkable/spike-root and is used only by spikes/omarchy-native.
# The root is a private self-bind and every mount is a fresh instance, so nothing propagates
# back to the stock OS. /run/udev is NOT bound unless SPIKE_UDEV=1: without the udev database
# libinput inside the root finds no input devices, so a compositor started here never reads
# the tablet's keyboard, pen or touch, which stay with xochitl.
set -eu
R=/home/root/omarkable/spike-root
PATH_IN=/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin
U=omk

die() { echo "spike-chroot: $*" >&2; exit 1; }
mounts_under() { awk -v p="$R" '$2 == p || index($2, p "/") == 1 { print $2 }' /proc/mounts | sort -r; }
is_mounted() { awk -v p="$1" '$2 == p { f = 1 } END { exit f ? 0 : 1 }' /proc/mounts; }
mnt() { is_mounted "$3" && return 0; mkdir -p "$3"; mount -t "$1" -o "$4" "$2" "$3"; }

do_mount() {
  [ -x "$R/usr/bin/bash" ] || die "no root at $R"
  if ! is_mounted "$R"; then mount --bind "$R" "$R"; mount --make-private "$R"; fi
  mnt proc proc "$R/proc" nosuid,nodev,noexec
  mnt sysfs sysfs "$R/sys" nosuid,nodev,noexec
  mnt devtmpfs devtmpfs "$R/dev" mode=0755,nosuid
  mnt devpts devpts "$R/dev/pts" nosuid,noexec,gid=5,mode=0620,ptmxmode=0666
  mnt tmpfs shm "$R/dev/shm" nosuid,nodev,mode=1777
  mnt tmpfs run "$R/run" nosuid,nodev,mode=0755,size=128m
  if [ "${SPIKE_UDEV:-0}" = 1 ] && [ -d /run/udev ] && ! is_mounted "$R/run/udev"; then
    mkdir -p "$R/run/udev"; mount --bind -o ro /run/udev "$R/run/udev"; mount --make-private "$R/run/udev"
  fi
  mkdir -p "$R/run/user/1000" && chown 1000:1000 "$R/run/user/1000" && chmod 0700 "$R/run/user/1000"
  [ -L "$R/etc/resolv.conf" ] && rm -f "$R/etc/resolv.conf"
  cat /etc/resolv.conf > "$R/etc/resolv.conf"
}

do_umount() {
  for m in $(mounts_under); do umount "$m" 2>/dev/null || true; done
  for m in $(mounts_under); do umount "$m" 2>/dev/null || echo "still mounted: $m" >&2; done
  if [ -n "$(mounts_under)" ]; then
    for p in /proc/[0-9]*; do
      [ "$(readlink "$p/root" 2>/dev/null || true)" = "$R" ] && echo "  in use by ${p#/proc/}: $(tr '\0' ' ' < "$p/cmdline" | cut -c1-80)" >&2
    done
    return 1
  fi
}

cmd=${1:-status}; [ $# -gt 0 ] && shift
case "$cmd" in
  mount) do_mount ;;
  umount) do_umount ;;
  status) mounts_under ;;
  run)
    do_mount
    exec chroot "$R" /usr/bin/env -i HOME=/root TERM=xterm-256color LANG=C.UTF-8 PATH="$PATH_IN" "$@" ;;
  user)
    do_mount
    exec chroot "$R" /usr/bin/setpriv --reuid=$U --regid=$U --init-groups -- /usr/bin/env -i \
      HOME=/home/$U USER=$U LOGNAME=$U TERM=xterm-256color LANG=C.UTF-8 PATH="$PATH_IN" \
      XDG_RUNTIME_DIR=/run/user/1000 "$@" ;;
  *) sed -n '2,8p' "$0" >&2; exit 2 ;;
esac

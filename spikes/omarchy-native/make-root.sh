#!/bin/sh
# make-root.sh: runs ON the tablet (stock OS shell). Extracts the Arch Linux ARM root into
# /home/root/omarkable/spike-root (refuses if it exists), reusing light mode's downloaded tarball
# when it is there and checking it against its .md5, then copies the spike files into the root
# and runs setup-in-root.sh there. Never touches /home/root/omarkable/root (light mode's root).
#   sh make-root.sh            extract (first time) and set up
#   SPIKE_LOG=path             where setup output goes (default /home/root/omarkable/spike/setup.log)
set -eu
H=/home/root/omarkable
R=$H/spike-root
D=$H/spike                      # the files push.sh copied over
C=$H/cache/alarm-aarch64.tar.gz
URL=http://os.archlinuxarm.org/os/ArchLinuxARM-aarch64-latest.tar.gz
die() { echo "make-root: $*" >&2; exit 1; }

case "$R" in /home/root/omarkable/spike-root) ;; *) die "bad root path" ;; esac
if [ ! -x "$R/usr/bin/bash" ]; then
  if [ ! -f "$C" ]; then
    C=$D/alarm-aarch64.tar.gz
    if [ ! -f "$C" ]; then
      wget -q -O "$C.md5" "$URL.md5" && wget -q -O "$C.part" "$URL" && mv "$C.part" "$C" || die "download failed"
    fi
  fi
  want=$(cut -d' ' -f1 < "$C.md5"); got=$(md5sum < "$C" | cut -d' ' -f1)
  [ -n "$want" ] && [ "$want" = "$got" ] || die "md5 mismatch for $C: want $want got $got"
  echo "make-root: tarball md5 OK ($got)"
  [ -z "$(awk -v p="$R" '$2 == p || index($2, p "/") == 1' /proc/mounts)" ] || die "something is mounted under $R"
  rm -rf "$R.partial" && mkdir -p "$R.partial"
  tar --numeric-owner -xzf "$C" -C "$R.partial"
  [ -x "$R.partial/usr/bin/bash" ] || die "extracted tree looks wrong"
  mv "$R.partial" "$R"
  echo "make-root: extracted into $R"
fi
mkdir -p "$R/root/spike" "$R/opt/spike"
cp -R "$D/packages.txt" "$D/pacman-stable.conf" "$D/mirrorlist-stable" "$D/keys" "$D/setup-in-root.sh" "$R/root/spike/"
# Session files the spike user runs (readable outside /root), and the systemd-cat shim.
cp "$D/session.sh" "$D/frametime.c" "$R/opt/spike/"
mkdir -p "$R/usr/local/bin" && cp "$D/shims/systemd-cat" "$R/usr/local/bin/systemd-cat" && chmod 0755 "$R/usr/local/bin/systemd-cat"
[ "${SPIKE_SKIP_SETUP:-0}" = 1 ] && exit 0
sh "$D/spike-chroot.sh" run /usr/bin/bash /root/spike/setup-in-root.sh

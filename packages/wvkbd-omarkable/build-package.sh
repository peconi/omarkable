#!/usr/bin/env bash
# build-package.sh: omarkable's prebuilt wvkbd package for aarch64 (the on-screen keyboard an
# UPDATED tablet installs without a compiler: rootfs/bin/omarkable-wvkbd-pkg, pinned in
# rootfs/config/wvkbd-pkg.env). README.md beside this file has the whole procedure.
#
#   build-package.sh TARBALL OUT_DIR [PKGREL]
#
# Run on an aarch64 Arch Linux ARM root of Omarchy's stable mirrors (the tablet's libraries) with
# gcc, make, pkgconf, patch, wayland-protocols, wayland, libxkbcommon and pango. TARBALL is wvkbd's
# release tarball of setup-chroot.sh's WVKBD_VER (its sha256 is checked). Builds with
# rootfs/wvkbd/build-wvkbd.sh exactly as a new install does (wvkbd-mobintl and wvkbd-omarkable,
# omarkable's TEMPORARY patches for that version, the patch list) and writes into OUT_DIR:
#   wvkbd-omarkable-VER-REL-aarch64.tar.gz   usr/local/bin/wvkbd-{mobintl,omarkable},
#       usr/local/lib/omarkable/{wvkbd-patches,wvkbd-omarkable.sha256} (the layout stamp
#       setup-chroot.sh keeps), usr/local/share/licenses/wvkbd-omarkable/{LICENSE,NOTICE}
#   wvkbd-omarkable-VER-REL-source.tar.gz    the corresponding source (GPL-3.0): wvkbd's tarball,
#       omarkable's patches, layout files and build scripts
#   SHA256SUMS, and the pin lines for rootfs/config/wvkbd-pkg.env on stdout.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
W=$repo/rootfs/wvkbd
[ $# -ge 2 ] || { echo "usage: build-package.sh TARBALL OUT_DIR [PKGREL]" >&2; exit 2; }
tarball=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
mkdir -p "$2"; out=$(cd "$2" && pwd)
rel=${3:-1}
[ "$(uname -m)" = aarch64 ] || { echo "build-package.sh: build on aarch64 (the tablet's architecture)" >&2; exit 1; }
ver=$(sed -n 's/^WVKBD_VER=//p' "$repo/rootfs/setup-chroot.sh")
vsha=$(sed -n 's/^WVKBD_SHA256=//p' "$repo/rootfs/setup-chroot.sh")
name=wvkbd-omarkable-$ver-$rel
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

WVKBD_VER=$ver WVKBD_SHA256=$vsha WVKBD_KEEP_TREE=$work/tree bash "$W/build-wvkbd.sh" "$tarball" "$work/bin"
# setup-chroot.sh's wvkbd_layout_sha(): the stamp omarkable-wvkbd-pkg compares with the shipped files
# (a version without patches has no patch files: nullglob, or cat fails on the literal pattern)
shopt -s nullglob
patches=("$W/patches/$ver"/*.patch)
shopt -u nullglob
stamp=$(cat "$W/layout.omarkable.h" "$W/keymap.omarkable.h" "$W/config.omarkable.h" ${patches[@]+"${patches[@]}"} |
  sha256sum | cut -d' ' -f1)
"$work/bin/wvkbd-omarkable" -h 2>&1 | grep -qi usage || { echo "build-package.sh: wvkbd-omarkable -h printed no usage" >&2; exit 1; }

R=$work/root
L=$R/usr/local/share/licenses/wvkbd-omarkable
install -D -m 0755 "$work/bin/wvkbd-mobintl" "$R/usr/local/bin/wvkbd-mobintl"
install -D -m 0755 "$work/bin/wvkbd-omarkable" "$R/usr/local/bin/wvkbd-omarkable"
# stripped like makepkg strips a package (the debug info holds the random build folder, so an
# unstripped build is not reproducible); the build id goes too, for the same reason
strip --strip-all --remove-section=.note.gnu.build-id "$R/usr/local/bin/wvkbd-mobintl" "$R/usr/local/bin/wvkbd-omarkable"
install -D -m 0644 "$work/bin/wvkbd-patches" "$R/usr/local/lib/omarkable/wvkbd-patches"
printf '%s\n' "$stamp" > "$work/stamp" && install -D -m 0644 "$work/stamp" "$R/usr/local/lib/omarkable/wvkbd-omarkable.sha256"
install -D -m 0644 "$work/tree/LICENSE" "$L/LICENSE"
cc_ver=$(gcc --version | head -n 1)
{
  echo "wvkbd-omarkable $ver-$rel: wvkbd $ver for omarkable (aarch64)"
  echo
  echo "wvkbd (https://github.com/jjsullivan5196/wvkbd) is free software under the GNU General Public"
  echo "License, version 3 (LICENSE beside this file). These programs are wvkbd $ver built from its"
  echo "release tarball (sha256 $vsha)"
  echo "with omarkable's changes, which are under GPL-3.0 like wvkbd:"
  while IFS= read -r p; do [ -n "$p" ] && echo "  - patches/$ver/$p.patch"; done < "$work/bin/wvkbd-patches"
  echo "  - omarkable's layout (layout.omarkable.h, keymap.omarkable.h, config.omarkable.h; MIT in"
  echo "    omarkable's repository), compiled into wvkbd-omarkable, which as a whole is GPL-3.0."
  echo
  echo "Corresponding source: $name-source.tar.gz, published next to this package"
  echo "(https://github.com/peconi/omarkable-kernel/releases/tag/wvkbd-omarkable-$ver-$rel), and"
  echo "omarkable's repository (rootfs/wvkbd, packages/wvkbd-omarkable). Built with $cc_ver"
  echo "on Arch Linux ARM (Omarchy's stable mirrors) by packages/wvkbd-omarkable/build-package.sh."
  echo "Layout stamp: $stamp"
} > "$work/NOTICE"
install -D -m 0644 "$work/NOTICE" "$L/NOTICE"

# reproducible archives: sorted, fixed owner and time, gzip without a name or time
(cd "$R" && tar --sort=name --owner=0 --group=0 --numeric-owner --mtime='2026-01-01 00:00Z' -cf - usr) |
  gzip -9n > "$out/$name-aarch64.tar.gz"
S=$work/src/$name-source
mkdir -p "$S/omarkable/rootfs/wvkbd" "$S/omarkable/packages/wvkbd-omarkable"
cp "$tarball" "$S/wvkbd-$ver.tar.gz"
cp -R "$W/." "$S/omarkable/rootfs/wvkbd/"
cp "$here/build-package.sh" "$here/README.md" "$S/omarkable/packages/wvkbd-omarkable/"
cp "$work/NOTICE" "$S/NOTICE"
{ echo "Rebuild: in an aarch64 Arch Linux ARM root with the build tools, from this folder:"
  echo "  bash omarkable/packages/wvkbd-omarkable/build-package.sh wvkbd-$ver.tar.gz out $rel"
  echo "(build-package.sh reads WVKBD_VER and WVKBD_SHA256 from omarkable's rootfs/setup-chroot.sh:"
  echo " WVKBD_VER=$ver, WVKBD_SHA256=$vsha)"; } > "$S/BUILD"
mkdir -p "$S/omarkable/rootfs" && printf 'WVKBD_VER=%s\nWVKBD_SHA256=%s\n' "$ver" "$vsha" > "$S/omarkable/rootfs/setup-chroot.sh"
(cd "$work/src" && tar --sort=name --owner=0 --group=0 --numeric-owner --mtime='2026-01-01 00:00Z' -cf - "$name-source") |
  gzip -9n > "$out/$name-source.tar.gz"
(cd "$out" && sha256sum "$name-aarch64.tar.gz" "$name-source.tar.gz" > SHA256SUMS)

cat <<EOF
WVKBD_PKG_FOR=$ver
WVKBD_PKG_STAMP=$stamp
WVKBD_PKG_VERSION=$ver-$rel
WVKBD_PKG_FILE=$name-aarch64.tar.gz
WVKBD_PKG_URL=https://github.com/peconi/omarkable-kernel/releases/download/wvkbd-omarkable-$ver-$rel/$name-aarch64.tar.gz
WVKBD_PKG_SHA256=$(sha256sum < "$out/$name-aarch64.tar.gz" | cut -d' ' -f1)
WVKBD_PKG_MOBINTL_SHA256=$(sha256sum < "$R/usr/local/bin/wvkbd-mobintl" | cut -d' ' -f1)
WVKBD_PKG_OMARKABLE_SHA256=$(sha256sum < "$R/usr/local/bin/wvkbd-omarkable" | cut -d' ' -f1)
EOF

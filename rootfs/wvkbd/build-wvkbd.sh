#!/usr/bin/env bash
# build-wvkbd.sh: build the pinned wvkbd release: wvkbd-mobintl (wvkbd's own layout, the keyboard by
# default) and wvkbd-omarkable (omarkable's layout from this folder, the osk-layout switch).
#
#   build-wvkbd.sh SRC_TARBALL OUT_DIR    unpack, check the sha256, build both into OUT_DIR
#
# Used by rootfs/setup-chroot.sh (which fetches the tarball and installs into /usr/local/bin) and by
# the host test build on an arm64 builder. Needs gcc, make, pkgconf, wayland-protocols and the
# wayland, libxkbcommon and pango headers (and patch). Our three layout files are added to the tree
# and selected with LAYOUT=omarkable, as wvkbd's Makefile provides; wvkbd's sources change only by
# the temporary patches below (GPL-3.0 like wvkbd, NOTICE).
set -euo pipefail
WVKBD_VER=${WVKBD_VER:-0.21.1}
WVKBD_SHA256=${WVKBD_SHA256:-b49506ef1f03247bbd62347c4a50c9312ac1205f1015dd0babbcaaac37ed5c12}
here=$(cd "$(dirname "$0")" && pwd)
tarball=$1 out=$2
echo "$WVKBD_SHA256  $tarball" | sha256sum -c --quiet
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
tar -xzf "$tarball" -C "$work"
tree=$work/wvkbd-$WVKBD_VER
cp "$here/layout.omarkable.h" "$here/keymap.omarkable.h" "$here/config.omarkable.h" "$tree/"
mkdir -p "$out"
# omarkable's TEMPORARY wvkbd patches (owner-approved only; docs/app-integration.md, the wvkbd row):
# made for exactly one wvkbd version, in patches/<version>/. They drop themselves: when the pin moves
# to another version, its folder does not exist and wvkbd builds unchanged. OUT_DIR/wvkbd-patches
# lists the patches applied (omarkable-osk reads it to know what the keyboard can do).
: > "$out/wvkbd-patches"
for p in "$here/patches/$WVKBD_VER"/*.patch; do
  [ -f "$p" ] || continue
  patch -d "$tree" -p1 --forward --quiet < "$p"
  basename "$p" .patch >> "$out/wvkbd-patches"
done
make -C "$tree" -j4 wvkbd-mobintl >/dev/null
make -C "$tree" -j4 LAYOUT=omarkable wvkbd-omarkable >/dev/null
install -m 0755 "$tree/wvkbd-mobintl" "$tree/wvkbd-omarkable" "$out/"
chmod 0644 "$out/wvkbd-patches"
# tests: keep the built tree (objects included)
[ -z "${WVKBD_KEEP_TREE:-}" ] || cp -a "$tree" "$WVKBD_KEEP_TREE"

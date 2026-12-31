# wvkbd-omarkable: the prebuilt on-screen keyboard

An update does not compile, so the keyboard omarkable builds on a new install (wvkbd with
omarkable's layout and its TEMPORARY patches, `rootfs/wvkbd`) also ships as a prebuilt aarch64
package. `omarkable-wvkbd-pkg apply` (run by every `omarkable update` and dev-loop apply, step 3c of
`device/omk-apply.sh`, and first by `setup-chroot.sh` before it compiles) installs it when a keyboard
program is missing, when the installed build is of older layout files or patches, or when the pin
moved past the package it installed before. It keeps the files it replaces
(`/var/lib/omarkable/wvkbd-pkg/prev`, `omarkable-wvkbd-pkg rollback`), refuses a download whose
sha256 is not the pinned one, a package that holds any other file and a program that does not start
on the tablet, and drops itself when the shipped wvkbd version, layout or patches are no longer the
ones it was built from (`device/tests/test-wvkbd-pkg.sh` fails until the package is rebuilt).

## Rebuild after a change of the layout, the patches or the wvkbd pin

1. On the FireFly (`ssh omk-build-arm`), in a clean Arch Linux ARM root of Omarchy's stable mirrors
   with `gcc make pkgconf patch wayland-protocols wayland libxkbcommon pango` (the 2026-12-31 build
   used `~/omarkable-build/wvkbd-root`, a copy of the Folio build root plus wayland-protocols), run
   under `nice -n 19`, inside `unshare -m --propagation private`:
   `bash packages/wvkbd-omarkable/build-package.sh wvkbd-VER.tar.gz out PKGREL`
   (PKGREL 1 for a new wvkbd version, else the next number).
2. Put the printed pin lines into `rootfs/config/wvkbd-pkg.env`; run `device/tests/test-wvkbd-pkg.sh`.
3. Publish (owner's go only) as a prerelease of `peconi/omarkable-kernel`, tag
   `wvkbd-omarkable-VER-PKGREL`, with the package, the source archive and `SHA256SUMS`
   (`gh release create ... --prerelease --latest=false`), so the kernel release stays the latest.

The source archive is the GPL-3.0 corresponding source of the two programs: wvkbd's release
tarball, omarkable's patches and layout files, and these build scripts (NOTICE in the package).

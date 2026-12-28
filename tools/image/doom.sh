#!/usr/bin/env bash
# tools/image/doom.sh: Chocolate Doom in a base image (docs/images.md section 4c). The DOOM app's
# installer downloads omarkable's build of Chocolate Doom from omarkable's release, which did not exist
# before the repository was public, so the image builder hands it the same build from the build host:
# apps/doom/build.sh's output (the binary and upstream's source tarball, both sha256-pinned in
# apps/doom/install.sh). Chocolate Doom is GPL-2.0-or-later, so the image's sources get its tarball.
#
#   tools/image/doom.sh find WORK
#        prints bin=PATH and src=PATH for the binary and its source tarball: OMK_DOOM_BIN, else
#        WORK/doom/chocolate-doom-linux-arm64, with chocolate-doom-VERSION.tar.gz in the same folder
#        (copy apps/doom/build.sh's out/ folder there). Exit 1 with a DOOM: line when the binary is
#        missing or not the pinned build, or its source tarball is missing or another file.
#   tools/image/doom.sh record TREE SRC OUT MANIFEST
#        when TREE carries Chocolate Doom (usr/local/lib/omarkable/doom/*/chocolate-doom): copies SRC
#        (checked against the pin) to OUT/chocolate-doom-VERSION.tar.gz and puts one app line for it into
#        MANIFEST (the sources manifest, tools/image/sources.sh). Exit 1 when SRC is missing or another
#        file; without Chocolate Doom in TREE it changes nothing.
# Environment: OMK_DOOM_BIN, OMK_DOOM_PINS (the file with the pins; default apps/doom/install.sh).
# The pinned binary comes from the x86_64 build host's cross compiler; a native arm64 build with another
# compiler gives other bytes and is refused.
set -u -o pipefail
REPO=$(cd "$(dirname "$0")/../.." && pwd -P)
PINS=${OMK_DOOM_PINS:-$REPO/apps/doom/install.sh}
die() { printf 'DOOM: %s\n' "$*" >&2; exit "${2:-1}"; }
pin() { sed -n "s/^$1=//p" "$PINS" | head -n 1; }
sha() { (sha256sum "$1" 2>/dev/null || shasum -a 256 "$1") | cut -d' ' -f1; }
[ -f "$PINS" ] || die "no pins file $PINS" 2
VER=$(pin CHOCO_VER) SRC_SHA=$(pin CHOCO_SRC_SHA256) BIN_SHA=$(pin CHOCO_BIN_SHA256) ASSET=$(pin CHOCO_ASSET)
[ -n "$VER" ] && [ -n "$SRC_SHA" ] && [ -n "$BIN_SHA" ] && [ -n "$ASSET" ] || die "the pins in $PINS are incomplete" 2
TARBALL=chocolate-doom-$VER.tar.gz

case ${1:-} in
  find)
    [ $# -eq 2 ] || die "find WORK" 2
    bin=${OMK_DOOM_BIN:-$2/doom/$ASSET}
    [ -f "$bin" ] || die "no Chocolate Doom binary for this image ($bin): copy apps/doom/build.sh's out/ folder from the build host to $2/doom/ (or set OMK_DOOM_BIN)"
    [ "$(sha "$bin")" = "$BIN_SHA" ] || die "$bin does not match the pinned build ($BIN_SHA; apps/doom/build.sh on the x86_64 build host)"
    src=$(dirname "$bin")/$TARBALL
    [ -f "$src" ] || die "no source tarball $src beside the binary (the image must carry Chocolate Doom's source)"
    [ "$(sha "$src")" = "$SRC_SHA" ] || die "$src does not match the pinned source ($SRC_SHA)"
    printf 'bin=%s\nsrc=%s\n' "$bin" "$src" ;;
  record)
    [ $# -eq 5 ] || die "record TREE SRC OUT MANIFEST" 2
    tree=$2 src=$3 out=$4 man=$5
    if ! ls "$tree"/usr/local/lib/omarkable/doom/*/chocolate-doom >/dev/null 2>&1; then
      echo "doom: no Chocolate Doom in $tree, no source to add"; exit 0
    fi
    [ -n "$src" ] && [ -f "$src" ] || die "Chocolate Doom is in the image but no source tarball was recorded for it"
    [ "$(sha "$src")" = "$SRC_SHA" ] || die "$src does not match the pinned source ($SRC_SHA)"
    [ -f "$man" ] || die "no sources manifest $man"
    cp "$src" "$out/$TARBALL.partial" && mv -f "$out/$TARBALL.partial" "$out/$TARBALL" || die "could not copy $src to $out"
    { grep -v '^app name=chocolate-doom ' "$man"
      printf 'app name=chocolate-doom version=%s app=doom license=GPL-2.0-or-later upstream=https://www.chocolate-doom.org/ source=%s sha256=%s build=apps/doom/build.sh\n' \
        "$VER" "$TARBALL" "$SRC_SHA"; } > "$man.partial" && mv -f "$man.partial" "$man" || die "could not write $man"
    echo "doom: $out/$TARBALL and its line in $man" ;;
  *) sed -n '2,/^set -u/p' "$0" | sed '$d; s/^# \{0,1\}//'; [ -z "${1:-}" ] || [ "$1" = -h ] || [ "$1" = --help ] || exit 2 ;;
esac

#!/usr/bin/env bash
# apps/doom/build.sh: builds Chocolate Doom (chocolate-doom.org, GPL-2.0-or-later) for the tablet
# from upstream's release source at the version apps/doom/install.sh pins. Neither Arch Linux ARM
# nor Omarchy's aarch64 repository packages Chocolate Doom or Crispy Doom, so omarkable builds it
# here and publishes the binary with its source on its own release; install.sh checks it against the
# same sha256. Runs on a Linux x86_64 build host (aarch64-linux-gnu-gcc, Ubuntu's or Debian's cross
# compiler) or a Linux aarch64 one (gcc); bash 4+, curl, tar with xz, sha256sum. CMake is the host's,
# else Kitware's release (sha256-pinned) inside the build folder. Never on the tablet. Nothing outside
# the build folder is touched.
#
#   apps/doom/build.sh [DIR]     build into DIR (default ./build-doom), print the sha256
#   apps/doom/build.sh --check   also exit 1 unless the binary matches install.sh's pin
#
# The build: upstream's tag tarball (sha256-pinned), SDL2's headers and link libraries from Arch
# Linux ARM's own sdl2-compat and sdl2_mixer packages (sha256-pinned; the tablet runs the same
# packages), only the chocolate-doom program (no Heretic, Hexen, Strife or setup), SDL2_mixer on
# (sound stays off by default, Bluetooth headphones can turn it up), SDL2_net, libsamplerate,
# libpng and FluidSynth off (no network games, no resampling, PNG screenshots or MIDI synth: fewer
# packages on the slot), -O2, stripped, no build id and no run path, file paths mapped,
# SOURCE_DATE_EPOCH set: the same inputs give the same bytes in any build folder.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
pin() { sed -n "s/^$1=//p" "$HERE/install.sh" | head -n 1; }
CHOCO_VER=$(pin CHOCO_VER)
CHOCO_SRC_SHA256=$(pin CHOCO_SRC_SHA256)
CHOCO_BIN_SHA256=$(pin CHOCO_BIN_SHA256)
CHOCO_ASSET=$(pin CHOCO_ASSET)
SRC_URL=https://github.com/chocolate-doom/chocolate-doom/archive/refs/tags/chocolate-doom-$CHOCO_VER.tar.gz
ALARM=http://mirror.archlinuxarm.org/aarch64/extra
# file:sha256 (the sha256 Arch Linux ARM's extra.db lists for the file)
ALARM_PKGS="sdl2-compat-2.32.76-1-aarch64.pkg.tar.xz:6f0e35b08337d29c2d0d831bcf21b9d131aebb8f8c3c2f86b8225d22de4d4637
sdl2_mixer-2.8.2-1-aarch64.pkg.tar.xz:ab1d1d77bc8082f9372e027d826361194520fb95b62ffef552206e6483270bb6"
CMAKE_VER=3.31.6
CMAKE_SHA256_x86_64=5a1133ff103c71eb5120e2cc3de922733e7d8a26a98ae716397e8676adb367bf
CMAKE_SHA256_aarch64=b4cc788d63112b2749b40627e719eb5d3b8ed8f00c36d77189f4019cfe64bc9e
check=0
if [ "${1:-}" = --check ]; then check=1; shift; fi
DIR=${1:-$PWD/build-doom}
case $CHOCO_VER in ""|*[!0-9.]*) echo "build: no CHOCO_VER pin in install.sh" >&2; exit 2;; esac
[ -n "$CHOCO_SRC_SHA256" ] || { echo "build: no CHOCO_SRC_SHA256 pin in install.sh" >&2; exit 2; }
mkdir -p "$DIR"
DIR=$(cd "$DIR" && pwd)
case $(uname -s)-$(uname -m) in
  Linux-x86_64) CC=aarch64-linux-gnu-gcc ;;
  Linux-aarch64) CC=gcc ;;
  *) echo "build: run on Linux x86_64 or aarch64" >&2; exit 2 ;;
esac
command -v "$CC" >/dev/null || { echo "build: $CC not found (Debian and Ubuntu: apt install gcc-aarch64-linux-gnu)" >&2; exit 2; }

fetch() { # url file sha256
  if [ ! -f "$2" ] || ! echo "$3  $2" | sha256sum -c --quiet >/dev/null 2>&1; then
    curl -fsSL --retry 3 -o "$2.part" "$1"
    echo "$3  $2.part" | sha256sum -c --quiet || { echo "build: checksum mismatch for $1" >&2; rm -f "$2.part"; exit 1; }
    mv "$2.part" "$2"
  fi
}

# Sources and the sysroot of SDL2's headers and libraries.
fetch "$SRC_URL" "$DIR/chocolate-doom-$CHOCO_VER.tar.gz" "$CHOCO_SRC_SHA256"
SYS=$DIR/sysroot
rm -rf "$SYS" && mkdir -p "$SYS"
while IFS=: read -r f sha; do
  [ -n "$f" ] || continue
  fetch "$ALARM/$f" "$DIR/$f" "$sha"
  tar -xJf "$DIR/$f" -C "$SYS" usr/include usr/lib 2>/dev/null || tar -xJf "$DIR/$f" -C "$SYS"
done <<EOF
$ALARM_PKGS
EOF
SRC=$DIR/chocolate-doom-chocolate-doom-$CHOCO_VER
rm -rf "$SRC" && tar -xzf "$DIR/chocolate-doom-$CHOCO_VER.tar.gz" -C "$DIR"

# CMake: the host's, else Kitware's release inside the build folder.
CMAKE=$(command -v cmake || true)
if [ -z "$CMAKE" ]; then
  m=$(uname -m)
  CMAKE=$DIR/cmake-$CMAKE_VER-linux-$m/bin/cmake
  if [ ! -x "$CMAKE" ]; then
    case $m in x86_64) csha=$CMAKE_SHA256_x86_64 ;; *) csha=$CMAKE_SHA256_aarch64 ;; esac
    fetch "https://github.com/Kitware/CMake/releases/download/v$CMAKE_VER/cmake-$CMAKE_VER-linux-$m.tar.gz" \
      "$DIR/cmake-$CMAKE_VER-linux-$m.tar.gz" "$csha"
    tar -xzf "$DIR/cmake-$CMAKE_VER-linux-$m.tar.gz" -C "$DIR"
  fi
fi

B=$DIR/build
rm -rf "$B" && mkdir -p "$B"
epoch=$(date -u -d "2025-08-16T00:00:00Z" +%s)   # the day of upstream's 3.1.1 release
export SOURCE_DATE_EPOCH=$epoch
flags="-O2 -g0 -ffile-prefix-map=$SRC=chocolate-doom-$CHOCO_VER -ffile-prefix-map=$B=build"
(
  cd "$B"
  env -i PATH=/usr/bin:/bin HOME="$DIR" SOURCE_DATE_EPOCH="$epoch" \
    "$CMAKE" "$SRC" -DCMAKE_BUILD_TYPE=Release \
      -DCMAKE_SYSTEM_NAME=Linux -DCMAKE_SYSTEM_PROCESSOR=aarch64 -DCMAKE_C_COMPILER="$CC" \
      -DCMAKE_C_FLAGS_RELEASE="$flags" -DCMAKE_SKIP_RPATH=ON \
      -DCMAKE_EXE_LINKER_FLAGS="-s -Wl,--build-id=none -Wl,--allow-shlib-undefined -Wl,-rpath-link,$SYS/usr/lib" \
      -DCMAKE_FIND_ROOT_PATH="$SYS" -DCMAKE_FIND_ROOT_PATH_MODE_PROGRAM=NEVER \
      -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=ONLY -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=ONLY \
      -DCMAKE_DISABLE_FIND_PACKAGE_PkgConfig=ON \
      -DSDL2_INCLUDE_DIR="$SYS/usr/include/SDL2" -DSDL2_LIBRARY="$SYS/usr/lib/libSDL2.so" \
      -DSDL2_MAIN_LIBRARY="$SYS/usr/lib/libSDL2main.a" \
      -DSDL2_MIXER_INCLUDE_DIR="$SYS/usr/include/SDL2" -DSDL2_MIXER_LIBRARY="$SYS/usr/lib/libSDL2_mixer.so" \
      -DENABLE_SDL2_NET=OFF -DENABLE_SDL2_MIXER=ON \
      -DCMAKE_DISABLE_FIND_PACKAGE_SampleRate=ON -DCMAKE_DISABLE_FIND_PACKAGE_PNG=ON \
      -DCMAKE_DISABLE_FIND_PACKAGE_FluidSynth=ON >"$DIR/cmake.log"
  env -i PATH=/usr/bin:/bin HOME="$DIR" SOURCE_DATE_EPOCH="$epoch" \
    nice -n 19 "$CMAKE" --build . --target chocolate-doom -j4 >"$DIR/build.log"
)
OUT=$DIR/out
mkdir -p "$OUT"
cp "$B/src/chocolate-doom" "$OUT/$CHOCO_ASSET"
cp "$DIR/chocolate-doom-$CHOCO_VER.tar.gz" "$OUT/"
sha=$(sha256sum "$OUT/$CHOCO_ASSET" | cut -d' ' -f1)
printf 'chocolate-doom %s: %s  %s\n' "$CHOCO_VER" "$sha" "$OUT/$CHOCO_ASSET"
if [ "$check" = 1 ]; then
  [ "$sha" = "$CHOCO_BIN_SHA256" ] || { echo "build: sha256 differs from install.sh's pin $CHOCO_BIN_SHA256" >&2; exit 1; }
  echo "build: matches install.sh's pin"
fi

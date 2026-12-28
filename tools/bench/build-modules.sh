#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# build-modules.sh: cross-builds the block and crypto modules the stock reMarkable Paper Pro
# kernel (6.12.49+git-imx8mm-ferrari-geadc2c7b4701, OS 3.29.1.0) lacks, for the encryption bench
# and for a LUKS2 data image: loop.ko (the stock kernel has no loop driver), and adiantum.ko,
# nhpoly1305.ko, nhpoly1305-neon.ko (to compare Adiantum with AES-XTS).
#
# Needs the kernel tree that spikes/omarchy-native/build-vkms.sh prepared and fully built in $W
# (Module.symvers with vmlinux's CRCs), plus kcrc.py, the booted Image and a copy of the tablet's
# /proc/kallsyms in $W (see spikes/omarchy-native/README.md). Builds out of tree with M=, so the
# shared tree's .config is not changed, then copies the running kernel's own CRCs into each
# module's __versions (CONFIG_MODVERSIONS; the tablet's kernel was built with GCC 16, the build
# host has GCC 13, and 6 of loop's 97 imports hash differently).
# Environment: W (default ~/omarkable-build), JOBS (default 4), NICE (default 19).
set -euo pipefail

W=${W:-$HOME/omarkable-build}
JOBS=${JOBS:-4}
NICE=${NICE:-19}
M=$W/crypt-mods
export ARCH=arm64 CROSS_COMPILE=${CROSS_COMPILE:-aarch64-linux-gnu-}

[ -f "$W/src/Module.symvers" ] || { echo "no built kernel tree in $W/src (run build-vkms.sh build)" >&2; exit 1; }
rm -rf "$M"
mkdir -p "$M"
cd "$W/src"
cp drivers/block/loop.c crypto/adiantum.c crypto/nhpoly1305.c \
  arch/arm64/crypto/nhpoly1305-neon-glue.c arch/arm64/crypto/nh-neon-core.S "$M/"
cat > "$M/Kbuild" <<'EOF'
# Modules the stock reMarkable Paper Pro kernel lacks (omarkable tools/bench).
ccflags-y += -DCONFIG_BLK_DEV_LOOP_MIN_COUNT=8
obj-m += loop.o adiantum.o nhpoly1305.o nhpoly1305-neon.o
nhpoly1305-neon-y := nh-neon-core.o nhpoly1305-neon-glue.o
EOF
nice -n "$NICE" make -C "$W/src" M="$M" -j"$JOBS" modules
cd "$M"
python3 "$W/kcrc.py" "$W/Image" "$W/kallsyms.txt" fix loop.ko adiantum.ko nhpoly1305.ko nhpoly1305-neon.ko
# Imports from stock modules (libpoly1305: poly1305_core_*) are not in the kernel Image; their
# CRCs matched the stock poly1305_generic.ko's __versions on 3.29.1.0, and insmod accepted them.
for m in *.ko; do
  printf '%s: %s, depends: %s\n' "$m" "$(modinfo -F vermagic "$m")" "$(modinfo -F depends "$m")"
done
sha256sum ./*.ko

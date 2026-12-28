#!/usr/bin/env bash
# Cross-builds vkms.ko (and drm_shmem_helper.ko, which it needs and the stock kernel lacks) for
# the reMarkable Paper Pro's stock kernel 6.12.49+git-imx8mm-ferrari-geadc2c7b4701 (OS 3.29.1.0),
# from reMarkable's published source tarball. Runs on an x86_64 or arm64 Linux build host with
# gcc-aarch64-linux-gnu, bc, bison, flex, libssl-dev, libelf-dev, kmod (Ubuntu 24.04 tested).
#
#   build-vkms.sh config    unpack, configure, check the kernel release string, stop
#   build-vkms.sh build     the whole kernel (for Module.symvers with vmlinux's CRCs), then copy
#                           the two modules, Module.symvers and .config to $W/out
#
# The whole kernel is built because CONFIG_MODVERSIONS is on: each module records the CRC of
# every kernel symbol it uses, and only a full build of the same source and config produces the
# CRCs the running kernel checks. Nothing here touches the tablet.
# Environment: W (work dir, default ~/omarkable-build), JOBS (default 4), NICE (default 19).
set -euo pipefail

W=${W:-$HOME/omarkable-build}
JOBS=${JOBS:-4}
NICE=${NICE:-19}
REL=6.12.49+git-imx8mm-ferrari-geadc2c7b4701
URL=https://media.githubusercontent.com/media/reMarkable/linux-imx-rm/rmpp_6.12.49_v3.29.x/linux-imx-rel-6.0-y-3.29.1.0-eadc2c7b4701.tar.gz
SHA256=0195788788e506fa2b2e7cf32112f6eee14930a8ad4d58be2b9960582c7d62bc
export ARCH=arm64 CROSS_COMPILE=${CROSS_COMPILE:-aarch64-linux-gnu-}

step=${1:-config}
mkdir -p "$W"
cd "$W"
if [ ! -f linux.tar.gz ]; then
  curl -fsSL -o linux.tar.gz.part "$URL"
  mv linux.tar.gz.part linux.tar.gz
fi
echo "$SHA256  linux.tar.gz" | sha256sum -c --quiet
if [ ! -d src ]; then
  rm -rf src.part && mkdir src.part
  tar -xzf linux.tar.gz -C src.part --strip-components=1
  mv src.part src
fi
cd src

if [ ! -f .omk-configured ]; then
  make -s ferrari_defconfig
  # The running kernel's release string is 6.12.49 plus this local version (no git tree here, so
  # setlocalversion adds nothing else). vkms is the only change; it selects DRM_GEM_SHMEM_HELPER.
  scripts/config --set-str LOCALVERSION "+git-imx8mm-ferrari-geadc2c7b4701" --disable LOCALVERSION_AUTO \
    --module DRM_VKMS
  make -s olddefconfig
  touch .omk-configured
fi
# ferrari_defconfig ships LOCALVERSION "+git+eadc2c7b4701" with LOCALVERSION_AUTO=y; kernelrelease
# reads include/config/auto.conf, so regenerate it from the edited .config first.
make -s syncconfig
got=$(make -s kernelrelease)
[ "$got" = "$REL" ] || { echo "kernel release is '$got', want '$REL'" >&2; exit 1; }
grep -E '^CONFIG_(DRM_VKMS|DRM_GEM_SHMEM_HELPER|MODVERSIONS|MODULE_SIG|MODULE_SIG_FORCE|PREEMPT|SMP)=' .config || true
# What olddefconfig changed against reMarkable's defconfig (compiler-dependent options show here).
make -s savedefconfig
diff -u arch/arm64/configs/ferrari_defconfig defconfig > ../defconfig.diff || true
echo "defconfig diff: $(grep -c '^[-+][^-+]' ../defconfig.diff || true) changed lines (../defconfig.diff)"
[ "$step" = config ] && exit 0

nice -n "$NICE" make -j"$JOBS" Image modules
mkdir -p "$W/out"
cp drivers/gpu/drm/vkms/vkms.ko drivers/gpu/drm/drm_shmem_helper.ko Module.symvers .config "$W/out/"
for m in "$W"/out/*.ko; do
  printf '%s: ' "$(basename "$m")"; modinfo -F vermagic "$m"
done
sha256sum "$W"/out/*.ko

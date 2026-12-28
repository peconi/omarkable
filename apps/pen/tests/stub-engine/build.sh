#!/bin/sh
# Builds the stand-in engine (stub.c) into DIR (default ./out): libQt6Core.so.6, libQt6Gui.so.6 and
# libqsgepaper.so. Needs a C compiler for the target (run inside the chroot on the tablet).
# SPDX-License-Identifier: MIT
set -eu
cd "$(dirname "$0")"
OUT=${1:-out}
CC=${CC:-cc}
mkdir -p "$OUT"
$CC -O2 -shared -fPIC -DPART_CORE -o "$OUT/libQt6Core.so.6" stub.c
$CC -O2 -shared -fPIC -DPART_GUI -o "$OUT/libQt6Gui.so.6" stub.c
$CC -O2 -shared -fPIC -DPART_ENGINE -o "$OUT/libqsgepaper.so" stub.c
ls -l "$OUT"

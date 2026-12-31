#!/usr/bin/env bash
# Builds apps/defaults/lib/aarch64/omk-qt-noblink.so (the Qt no-blink shim) for the tablet with zig
# (brew install zig), the same toolchain as bridge/build.sh: aarch64, glibc 2.36, stripped.
set -euo pipefail
cd "$(dirname "$0")"
zig cc -target aarch64-linux-gnu.2.36 -O2 -shared -fPIC -s -o aarch64/omk-qt-noblink.so omk-qt-noblink.c
file aarch64/omk-qt-noblink.so 2>/dev/null || ls -l aarch64/omk-qt-noblink.so

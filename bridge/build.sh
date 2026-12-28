#!/usr/bin/env bash
# Builds bridge/dist/aarch64/omarkable-panel for the reMarkable Paper Pro (aarch64, glibc).
# Targets glibc 2.36, so the binary runs on the stock reMarkable OS (glibc 2.43 on Codex 6.0)
# and inside the Arch Linux ARM chroot. Nothing from reMarkable is needed at build time.
# Uses zig (any host: brew install zig) when present, else a linux/arm64 Docker container.
set -euo pipefail
cd "$(dirname "$0")"
if command -v zig >/dev/null 2>&1 && [ "${OMK_BUILD_DOCKER:-0}" != 1 ]; then
    make clean >/dev/null
    make CC="zig cc -target aarch64-linux-gnu.2.36" STRIP=: LDFLAGS="-rdynamic -s"
else
    IMAGE=omarkable-bridge-build:bookworm
    if ! docker image inspect "$IMAGE" >/dev/null 2>&1; then
        docker build --platform linux/arm64 -t "$IMAGE" - <<'DOCKERFILE'
FROM debian:bookworm-slim
RUN apt-get update -qq && apt-get install -y -qq --no-install-recommends gcc libc6-dev make binutils >/dev/null && rm -rf /var/lib/apt/lists/*
DOCKERFILE
    fi
    docker run --rm --platform linux/arm64 -u "$(id -u):$(id -g)" -v "$PWD":/src -w /src "$IMAGE" \
        sh -c 'make clean >/dev/null && make'
fi
file dist/aarch64/omarkable-panel 2>/dev/null || ls -l dist/aarch64/omarkable-panel

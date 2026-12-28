#!/usr/bin/env bash
# apps/discord/build.sh: builds discordo (a Discord client for the terminal, GPL-3.0) for the
# tablet, reproducibly, from upstream's source at the commit apps/discord/install.sh pins.
# discordo publishes no release binaries (only CI artifacts that expire), so omarkable builds it
# here and publishes the result on its own release; install.sh checks it against the same sha256.
# Runs on a Linux x86_64 or aarch64 build host (bash 4+, curl, git, tar, sha256sum); never on the
# tablet. Nothing outside the build folder is touched: Go, its caches and the source live there.
#
#   apps/discord/build.sh [DIR]     build into DIR (default ./build-discordo), print the sha256
#   apps/discord/build.sh --check   also exit 1 unless the binary matches install.sh's pin
#
# The build: Go at the pinned release (SHA-256 checked), CGO off, GOOS=linux GOARCH=arm64, tag
# no_voice (the Paper Pro has no sound output; voice needs cgo audio), -trimpath, -buildvcs=false,
# -ldflags '-s -w -buildid=', module downloads verified against go.sum and the Go checksum database.
# The same inputs give the same bytes, so anyone can rebuild and compare with the pinned sha256.
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
pin() { sed -n "s/^$1=//p" "$HERE/install.sh" | head -n 1; }
DISCORDO_COMMIT=$(pin DISCORDO_COMMIT)
DISCORDO_BIN_SHA256=$(pin DISCORDO_BIN_SHA256)
GO_VERSION=1.27.5
GO_SHA256_linux_amd64=174b28eaedab04ef98bf14ee72d24122d14f66fcde618c76028b61d9f88fff91
GO_SHA256_linux_arm64=${OMK_GO_SHA256_linux_arm64:-}
SRC_URL=https://github.com/ayn2op/discordo.git

check=0
if [ "${1:-}" = --check ]; then check=1; shift; fi
DIR=${1:-$PWD/build-discordo}
case $DISCORDO_COMMIT in *[!0-9a-f]*|"") echo "build: no DISCORDO_COMMIT pin in install.sh" >&2; exit 2;; esac
[ "${#DISCORDO_COMMIT}" = 40 ] || { echo "build: DISCORDO_COMMIT must be a full sha" >&2; exit 2; }
mkdir -p "$DIR"
DIR=$(cd "$DIR" && pwd)

case $(uname -s)-$(uname -m) in
  Linux-x86_64) goarch=amd64; gosha=$GO_SHA256_linux_amd64 ;;
  Linux-aarch64) goarch=arm64; gosha=$GO_SHA256_linux_arm64 ;;
  *) echo "build: run on Linux x86_64 or aarch64" >&2; exit 2 ;;
esac
[ -n "$gosha" ] || { echo "build: no pinned Go sha256 for linux-$goarch (set OMK_GO_SHA256_linux_$goarch from go.dev/dl)" >&2; exit 2; }

GOROOT_DIR=$DIR/go-$GO_VERSION
if [ ! -x "$GOROOT_DIR/bin/go" ]; then
  tgz=$DIR/go$GO_VERSION.linux-$goarch.tar.gz
  curl -fsSL --retry 3 -o "$tgz" "https://go.dev/dl/go$GO_VERSION.linux-$goarch.tar.gz"
  echo "$gosha  $tgz" | sha256sum -c --quiet || { echo "build: Go tarball checksum mismatch" >&2; exit 1; }
  rm -rf "$GOROOT_DIR.tmp" && mkdir -p "$GOROOT_DIR.tmp"
  tar -xzf "$tgz" -C "$GOROOT_DIR.tmp" && mv "$GOROOT_DIR.tmp/go" "$GOROOT_DIR" && rm -rf "$GOROOT_DIR.tmp" "$tgz"
fi

SRC=$DIR/discordo
if [ ! -d "$SRC/.git" ]; then git clone -q "$SRC_URL" "$SRC"; fi
git -C "$SRC" fetch -q origin "$DISCORDO_COMMIT" 2>/dev/null || git -C "$SRC" fetch -q origin
git -C "$SRC" -c advice.detachedHead=false checkout -q "$DISCORDO_COMMIT"
[ "$(git -C "$SRC" rev-parse HEAD)" = "$DISCORDO_COMMIT" ] || { echo "build: checkout is not $DISCORDO_COMMIT" >&2; exit 1; }
[ -z "$(git -C "$SRC" status --porcelain)" ] || { echo "build: source tree is not clean" >&2; exit 1; }

OUT=$DIR/out
mkdir -p "$OUT"
(
  cd "$SRC"
  env -i PATH="$GOROOT_DIR/bin:/usr/bin:/bin" HOME="$DIR" \
    GOROOT="$GOROOT_DIR" GOPATH="$DIR/gopath" GOCACHE="$DIR/gocache" GOMODCACHE="$DIR/gopath/pkg/mod" \
    GOTOOLCHAIN=local GOFLAGS=-modcacherw GOPROXY=https://proxy.golang.org,direct GOSUMDB=sum.golang.org \
    CGO_ENABLED=0 GOOS=linux GOARCH=arm64 \
    nice -n 19 go build -tags no_voice -trimpath -buildvcs=false -ldflags='-s -w -buildid=' \
    -o "$OUT/discordo-linux-arm64" .
)
sha=$(sha256sum "$OUT/discordo-linux-arm64" | cut -d' ' -f1)
printf 'discordo %s (go %s): %s  %s\n' "$DISCORDO_COMMIT" "$GO_VERSION" "$sha" "$OUT/discordo-linux-arm64"
if [ "$check" = 1 ]; then
  [ "$sha" = "$DISCORDO_BIN_SHA256" ] || { echo "build: sha256 differs from install.sh's pin $DISCORDO_BIN_SHA256" >&2; exit 1; }
  echo "build: matches install.sh's pin"
fi

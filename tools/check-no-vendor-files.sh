#!/usr/bin/env bash
# Fails when a tracked or staged file looks like reMarkable's proprietary runtime (libraries,
# waveforms, bitstreams) or a binary copied off a tablet. Run before every commit.
set -eu
cd "$(git rev-parse --show-toplevel)"
bad=0
while IFS= read -r f; do
  [ -f "$f" ] || continue
  case "$f" in
    *.eink|*.bit|*libqsgepaper*|*cumulus*fw*|*.im4p) echo "vendor-looking file: $f"; bad=1; continue ;;
    # Books are downloaded at install time and pinned by SHA-256 (apps/pen/books.txt), never committed.
    *.epub|*.EPUB|*.kepub|*.azw3|*.mobi) echo "ebook file (downloaded at install, never committed): $f"; bad=1; continue ;;
  esac
  # ELF binaries are allowed only under bridge/dist and the Qt no-blink shim (our own builds, each
  # with its source and build script beside it).
  if head -c 4 "$f" 2>/dev/null | grep -q 'ELF'; then
    case "$f" in bridge/dist/*|apps/defaults/lib/aarch64/omk-qt-noblink.so) ;;
      *) echo "ELF binary outside the allowed paths (bridge/dist/, apps/defaults/lib/aarch64/omk-qt-noblink.so): $f"; bad=1 ;;
    esac
  fi
done < <(git ls-files --cached --others --exclude-standard)
[ "$bad" -eq 0 ] && echo "check-no-vendor-files: OK"
exit "$bad"

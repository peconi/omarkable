#!/usr/bin/env bash
# tools/pacman-templates.sh: copy upstream Omarchy's aarch64 pacman templates (pacman-<channel>.conf and
# mirrorlist-<channel> for stable, rc and edge, from the pinned submodule's default/pacman/aarch64/)
# into rootfs/config/pacman/omarchy-aarch64/, byte for byte. omarkable-pacman renders the tablet's
# /etc/pacman.conf and mirrorlist from these. Run it after bumping the upstream pin (docs/upstream.md).
#   tools/pacman-templates.sh            copy (prints what changed)
#   tools/pacman-templates.sh --check    exit 1 when the shipped copies differ from the submodule's
# In a worktree without the submodule it reads the main checkout's. Exit: 0 current or copied,
# 1 differ (--check), 2 no submodule.
set -u
REPO=$(cd "$(dirname "$0")/.." && pwd -P)
DEST=$REPO/rootfs/config/pacman/omarchy-aarch64
UP=""
for c in "$REPO/upstream/omarchy" "$(cd "$(git -C "$REPO" rev-parse --git-common-dir 2>/dev/null)/.." 2>/dev/null && pwd)/upstream/omarchy"; do
  [ -f "$c/default/pacman/aarch64/pacman-stable.conf" ] && { UP=$c; break; }
done
[ -n "$UP" ] || { echo "pacman-templates: no upstream/omarchy submodule (git submodule update --init upstream/omarchy)" >&2; exit 2; }
rc=0
mkdir -p "$DEST"
for ch in stable rc edge; do
  for f in "pacman-$ch.conf" "mirrorlist-$ch"; do
    if ! cmp -s "$UP/default/pacman/aarch64/$f" "$DEST/$f"; then
      if [ "${1:-}" = --check ]; then echo "pacman-templates: $f differs from upstream's" >&2; rc=1
      else cp "$UP/default/pacman/aarch64/$f" "$DEST/$f" && echo "copied $f"; fi
    fi
  done
done
[ "$rc" = 0 ] && [ "${1:-}" = --check ] && echo "pacman-templates: current (upstream $(git -C "$UP" describe --tags --always 2>/dev/null))"
exit "$rc"

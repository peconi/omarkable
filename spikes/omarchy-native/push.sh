#!/usr/bin/env bash
# push.sh: host side. Copies the spike's device files and upstream's aarch64 pacman configuration
# (from the pinned submodule) to /home/root/omarkable/spike/ on the tablet.
#   spikes/omarchy-native/push.sh [ssh-host]     default host: omk-tablet
set -eu
host=${1:-omk-tablet}
here=$(cd "$(dirname "$0")" && pwd)
top=$(git -C "$here" rev-parse --show-toplevel)
pin=$(git -C "$top" ls-files -s -- upstream/omarchy | awk '$1 == "160000" { print $2 }')
up="git -C $top/upstream/omarchy"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/omk-spike-push.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/spike/keys" "$tmp/spike/shims"
cp "$here"/spike-chroot.sh "$here"/make-root.sh "$here"/setup-in-root.sh "$here"/packages.txt \
   "$here"/session.sh "$here"/measure.sh "$here"/frametime.c "$tmp/spike/"
cp "$here"/shims/systemd-cat "$tmp/spike/shims/"
$up show "$pin:default/pacman/aarch64/pacman-stable.conf" > "$tmp/spike/pacman-stable.conf"
$up show "$pin:default/pacman/aarch64/mirrorlist-stable" > "$tmp/spike/mirrorlist-stable"
for k in $($up ls-tree --name-only "$pin" default/pacman/keys/); do
  $up show "$pin:$k" > "$tmp/spike/keys/$(basename "$k")"
done
COPYFILE_DISABLE=1 tar -C "$tmp" -cf - spike | ssh "$host" 'mkdir -p /home/root/omarkable && tar -C /home/root/omarkable -oxf -'
echo "pushed to $host:/home/root/omarkable/spike/"

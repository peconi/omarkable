#!/usr/bin/env bash
# newrel-checks.sh's rootfs check (review bootcheck7 L4): the uninstaller knows an older backup of a
# release only by its row in full/lib/remarkable-rootfs.list, so the release watch names the row a new
# release needs, ready to add (reMarkable's build time 1302044400 alone is no longer taken), and flags a
# labelled root. Fake extracted releases under a temporary OMK_STOCK_DIR, the root superblocks of the real
# images (full/tests/data/remarkable-rootfs-superblocks.b64).
set -u
here=$(cd "$(dirname "$0")" && pwd -P); REPO=$(cd "$here/../../.." && pwd -P)
work=$(mktemp -d "${TMPDIR:-/tmp}/omk-newrel.XXXXXX"); trap 'rm -rf "$work"' EXIT
pass=0; fail=0
ok() { pass=$((pass + 1)); echo "  ok   $1"; }
bad() { fail=$((fail + 1)); echo "  FAIL $1"; [ -n "${2:-}" ] && sed 's/^/     | /' "$2"; }
sb() { awk -v r="$1" '$1 == r { print $2; exit }' "$REPO/full/tests/data/remarkable-rootfs-superblocks.b64" | base64 -d; }
# rel VERSION SUPERBLOCK-RELEASE [UUID-FIRST-BYTE] [LABEL]: an extracted release whose root image starts
# with that release's superblock, its UUID's first byte or its label changed when given
rel() {
  d=$work/stock/$1; mkdir -p "$d/root/etc"
  { head -c 1024 /dev/zero; sb "$2"; head -c 4096 /dev/zero; } > "$d/rootfs.ext4.verity"
  [ -n "${3:-}" ] && printf "\\$(printf '%03o' "$3")" | dd of="$d/rootfs.ext4.verity" bs=1 seek=1128 conv=notrunc 2>/dev/null
  [ -n "${4:-}" ] && printf '%s' "$4" | dd of="$d/rootfs.ext4.verity" bs=1 seek=1144 conv=notrunc 2>/dev/null
  return 0
}
checks() { OMK_STOCK_DIR=$work/stock OMK_WATCH_REPO=$REPO OMK_NEWREL_BUSYBOX=skip bash "$REPO/tools/compat/newrel-checks.sh" "$1" 3.30.0.121 2>&1 | grep '^CHECK rootfs:'; }
rel 3.30.0.121 3.30.0.121
uuid30=$(sb 3.30.0.121 | od -An -tx1 -j 104 -N 16 | tr -d ' \n')
# 1. a listed release's own root: OK
checks 3.30.0.121 > "$work/o1"
if grep -q '^CHECK rootfs: OK .*listed' "$work/o1"; then ok "a listed release's root is OK"; else bad "a listed release's root" "$work/o1"; fi
# 2. a new release made at reMarkable's build time with its own UUID: a FINDING with the row to add
rel 3.31.0.1 3.30.0.121 171
uuid31=ab${uuid30#??}
checks 3.31.0.1 > "$work/o2"
if grep -q "^CHECK rootfs: FINDING .*row to add: 3.31.0.1 1302044400 $uuid31\$" "$work/o2"; then
  ok "a new release's root (build time 1302044400, its own UUID) is a FINDING that prints its row"
else bad "a new release's root at the build time 1302044400 is not flagged with its row" "$work/o2"; fi
# 3. a labelled root: a FINDING (backup_holds takes only unlabelled ones)
rel 3.31.0.2 3.30.0.121 "" foo
checks 3.31.0.2 > "$work/o3"
if grep -q "^CHECK rootfs: FINDING its root has the label 'foo'" "$work/o3"; then ok "a labelled root is a FINDING"; else bad "a labelled root" "$work/o3"; fi
echo "test-newrel-rootfs: $pass passed, $fail failed"
[ "$fail" = 0 ]

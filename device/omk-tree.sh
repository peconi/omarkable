#!/usr/bin/env bash
# omk-tree.sh: lay out the tree that device/omk-apply.sh applies (the "sync tree"), from a checkout of
# this repository. One builder for every way an update reaches a tablet: the dev loop
# (device/omk-sync.sh), a computer's push (tools/push-update.sh) and the tablet's own updater
# (omarkable-update, which builds it from the commit it fetched). Runs on macOS (bash 3.2, BSD tools),
# Linux hosts and inside the omarkable root (bash 5, GNU tools).
#
#   device/omk-tree.sh REPO STAGE [--full] [--version V] [--stamp TEXT]
#
#   STAGE/share/                 rootfs/, branding/dist/ (*.png, styles.json, style2/*.png) as branding/,
#                                apps/ as apps/; VERSION (V) and .omk-sync (TEXT, default "V date")
#   STAGE/device/omk-apply.sh
#   STAGE/share/stock/           light mode's reMarkable-side files: the launcher, omk-chroot.sh,
#                                omk-common.sh, omk-light.sh, omk-light-refresh.sh, the bridge (if built)
#   --full: STAGE/full/overlay/, STAGE/full/lib/*, STAGE/full/install-full.sh, STAGE/full/kernel-pin.env
#           and STAGE/full/units.env (install-full.sh's unit lists: enables and masks); the panel
#           bridge (if built) as full/overlay/usr/lib/omarkable/bin/omarkable-panel, mode 0755
#   --version V: the line written to share/VERSION (default: REPO's tools/version.sh; none when that
#           finds no version, and the tablet then keeps its VERSION)
# STAGE must not exist yet or be empty. Prints the version written (or nothing). Exit: 0 built,
# 1 failed, 2 usage.
set -eu

usage() { sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; }
REPO="" STAGE="" FULL=0 VER="" HAVE_VER=0 STAMP=""
while [ $# -gt 0 ]; do
  case $1 in
    --full) FULL=1 ;;
    --version) [ $# -ge 2 ] || { usage >&2; exit 2; }; VER=$2; HAVE_VER=1; shift ;;
    --stamp) [ $# -ge 2 ] || { usage >&2; exit 2; }; STAMP=$2; shift ;;
    -h | --help) usage; exit 0 ;;
    -*) echo "omk-tree: unknown option $1" >&2; exit 2 ;;
    *) if [ -z "$REPO" ]; then REPO=$1; elif [ -z "$STAGE" ]; then STAGE=$1; else echo "omk-tree: extra argument $1" >&2; exit 2; fi ;;
  esac
  shift
done
[ -n "$REPO" ] && [ -n "$STAGE" ] || { usage >&2; exit 2; }
for d in rootfs apps device; do
  [ -d "$REPO/$d" ] || { echo "omk-tree: $REPO has no $d/ (not an omarkable checkout)" >&2; exit 1; }
done
[ -f "$REPO/rootfs/setup-chroot.sh" ] && [ -f "$REPO/device/omk-apply.sh" ] ||
  { echo "omk-tree: $REPO lacks rootfs/setup-chroot.sh or device/omk-apply.sh" >&2; exit 1; }
if [ -e "$STAGE" ] && [ -n "$(ls -A "$STAGE" 2>/dev/null)" ]; then
  echo "omk-tree: $STAGE is not empty" >&2; exit 1
fi

mkdir -p "$STAGE/share/branding/style2" "$STAGE/share/apps" "$STAGE/device"
cp -R "$REPO/rootfs/." "$STAGE/share/"
for f in "$REPO"/branding/dist/*.png "$REPO/branding/dist/styles.json"; do [ -f "$f" ] && cp "$f" "$STAGE/share/branding/"; done
for f in "$REPO"/branding/dist/style2/*.png; do [ -f "$f" ] && cp "$f" "$STAGE/share/branding/style2/"; done
cp -R "$REPO/apps/." "$STAGE/share/apps/"
cp "$REPO/device/omk-apply.sh" "$STAGE/device/"
# Light mode's reMarkable-side files (the launcher, its chroot tool and libraries, the panel bridge)
# live outside the root, so every tree carries copies in share/stock/ (update payloads are built
# with --full for both modes), and device/omk-light-refresh.sh (carried too) puts them in place on
# the reMarkable side. Full mode does not use them.
mkdir -p "$STAGE/share/stock"
for f in device/bin/omarkable device/omk-chroot.sh device/lib/omk-common.sh device/lib/omk-light.sh \
  device/omk-light-refresh.sh bridge/dist/aarch64/omarkable-panel; do
  [ -f "$REPO/$f" ] && cp "$REPO/$f" "$STAGE/share/stock/"
done
if [ "$FULL" = 1 ]; then
  [ -d "$REPO/full/overlay" ] || { echo "omk-tree: $REPO has no full/overlay" >&2; exit 1; }
  mkdir -p "$STAGE/full/lib"
  cp -R "$REPO/full/overlay" "$STAGE/full/overlay"
  # Full mode's panel bridge, where install-full.sh puts it: in the overlay, omk-apply installs it
  # when it differs and the updater keeps the one it replaces for a rollback, like any overlay file.
  if [ -f "$REPO/bridge/dist/aarch64/omarkable-panel" ]; then
    mkdir -p "$STAGE/full/overlay/usr/lib/omarkable/bin"
    cp "$REPO/bridge/dist/aarch64/omarkable-panel" "$STAGE/full/overlay/usr/lib/omarkable/bin/omarkable-panel"
    chmod 0755 "$STAGE/full/overlay/usr/lib/omarkable/bin/omarkable-panel"
  fi
  # The slot's own copies of the installer (omarkable-kernel runs them from
  # /usr/lib/omarkable/full): the slot library, install-full.sh and its kernel pin.
  cp "$REPO"/full/lib/* "$STAGE/full/lib/"
  cp "$REPO/full/install-full.sh" "$REPO/full/kernel-pin.env" "$STAGE/full/"
  # The installer's unit lists, so the running root gets the same enables and masks as a new slot.
  grep -E '^OMK_(ENABLE_IN_FULL|MASK_IN_FULL|MASK_GENERATORS|USER_MASK_IN_FULL|USER_UNMASK_IN_FULL)="' "$REPO/full/install-full.sh" > "$STAGE/full/units.env"
fi
# The version this tree builds (tools/version.sh: vTRAIN.N-SHA7, -dirty with uncommitted changes) as
# the root's VERSION file, the one source fastfetch, omarkable-version and /etc/os-release read.
if [ "$HAVE_VER" = 0 ]; then
  VER=$(bash "$REPO/tools/version.sh" 2>/dev/null) || VER=""
fi
if [ -n "$VER" ]; then
  case $VER in
    v[0-9]*.[0-9]*.[0-9]*-[0-9a-f]*) ;;
    *) echo "omk-tree: not a version: '$VER'" >&2; exit 1 ;;
  esac
  printf '%s\n' "$VER" > "$STAGE/share/VERSION"
fi
[ -n "$STAMP" ] || STAMP="${VER:-unknown} $(date -u +%Y-%m-%dT%H:%M:%SZ)"
printf '%s\n' "$STAMP" > "$STAGE/share/.omk-sync"
find "$STAGE" -name '.DS_Store' -delete
[ -z "$VER" ] || echo "$VER"

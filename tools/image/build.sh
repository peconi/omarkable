#!/usr/bin/env bash
# tools/image/build.sh: build omarkable's base image FROM SCRATCH on a Linux build host (docs/images.md).
#
# The base image is the device-independent part of full mode's system slot: a fresh Arch Linux ARM
# root from the tarball, upstream Omarchy's packages and omarkable's payload (rootfs/setup-chroot.sh
# and every apps/*/install.sh, as light mode runs them), then full mode's own device-independent steps
# (full/install-full.sh base-image: the keep and leave-out lists, the full-mode packages, the overlay,
# the units). It never starts from a tablet's root or light-mode root, and it holds no per-device
# material: no SSH host keys, an empty machine-id, no pacman keyring (only Omarchy's public key),
# no Wi-Fi, no authorized_keys, no settings, no logs, no shell history, and no reMarkable file.
# The tablet adds all of those at install (install-full.sh prepare --from-image).
#
# Usage (as root, on Linux): natively on an arm64 build host (the preferred builder: no qemu, no binfmt),
# or on x86_64 through qemu-user binfmt for aarch64 (the fallback); both run the same steps in the same
# private mount namespace and the same audit (docs/images.md section 3).
#   tools/image/build.sh all  [--work DIR] [--out DIR] [--tarball FILE] [--version V] [--channel C]
#   tools/image/build.sh root  ...   only the fresh root (WORK/omarkable/root)
#   tools/image/build.sh apps  ...   run the app installers again on the fresh root (idempotent)
#   tools/image/build.sh image ...   only the base tree and its archive (needs `root` first)
#   tools/image/build.sh archive ... only the archive, audit and record of the base tree already built
# Options:
#   --work DIR     build folder (default /var/tmp/omarkable-image); everything is written under it
#   --out DIR      where the artifacts go (default WORK/out)
#   --tarball FILE the Arch Linux ARM aarch64 tarball (default: download ArchLinuxARM-aarch64-latest
#                  into WORK and check it against the MD5 archlinuxarm.org publishes)
#   --version V    the omarkable version (default: tools/version.sh in this checkout)
#   --channel C    the channel recorded in the build record (default stable)
#   --jobs N       parallel jobs for anything that compiles (default 4)
#   --proprietary leave-out|include
#                  third-party software we may not pass on (packages/proprietary.txt: 1Password,
#                  Claude Code): leave-out (the default, OMK_IMAGE_PROPRIETARY) keeps it out
#                  of the image and lists it in /var/lib/omarkable/image-left-out.txt, which the tablet
#                  installs after its first start from the official sources (omarkable-left-out);
#                  include puts it in the image as a tablet install would
# Environment: SOURCE_DATE_EPOCH (default: the commit time of HEAD) clamps every newer file time;
# OMK_IMAGE_NICE (default 19) the nice level. DOOM: the image carries the shareware DOOM1.WAD and
# omarkable's pinned Chocolate Doom build, taken from WORK/doom/ (apps/doom/build.sh's out/ folder from
# the x86_64 build host: the binary and its source tarball) or OMK_DOOM_BIN (tools/image/doom.sh find);
# the source tarball goes next to the sources manifest. Without them the DOOM app fails and says so.
# Outputs in OUT: omarkable-base-VERSION-aarch64.tar.gz (the base tree, sorted, numeric owners, file
# times clamped, gzip -n), its .sha256, build-VERSION.env (the build record) and audit-VERSION.txt
# (tools/image/audit.sh, run on every build; a finding fails the build and no archive is kept),
# sources-VERSION.txt (every package with its version, license and source URLs: the GPL source offer,
# tools/image/sources.sh; `sources.sh fetch` downloads them into a folder, nothing is uploaded) and
# owners-VERSION.txt (tools/image/owners.py: every file's owner against its package's record). The build
# record has the time of each phase (time_*_s) and the builder (native or qemu-user).
set -euo pipefail
umask 022

REPO=$(cd "$(dirname "$0")/../.." && pwd -P)
ALARM_NAME=ArchLinuxARM-aarch64-latest.tar.gz
ALARM_URL=http://os.archlinuxarm.org/os/$ALARM_NAME
CHROOT_PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin
SHARE=/usr/local/share/omarkable
MARK=var/lib/omarkable/base-image-build   # written into a root this script extracted itself

die() { printf 'build: %s\n' "$*" >&2; exit 1; }
log() { printf 'build: %s\n' "$*" >&2; }

cmd=${1:-}
[ $# -gt 0 ] && shift
case $cmd in all | root | apps | image | archive) ;; -h | --help | '') sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;; *) die "unknown command $cmd (all, root, image)" ;; esac
WORK=/var/tmp/omarkable-image OUT='' TARBALL='' VERSION='' CHANNEL=stable JOBS=4 PROPRIETARY=${OMK_IMAGE_PROPRIETARY:-leave-out}
while [ $# -gt 0 ]; do
  case $1 in
    --work | --out | --tarball | --version | --channel | --jobs | --proprietary)
      [ $# -ge 2 ] || die "$1 needs a value"
      case $1 in --work) WORK=$2 ;; --out) OUT=$2 ;; --tarball) TARBALL=$2 ;; --version) VERSION=$2 ;; --channel) CHANNEL=$2 ;; --jobs) JOBS=$2 ;; --proprietary) PROPRIETARY=$2 ;; esac
      shift ;;
    *) die "unknown option $1" ;;
  esac
  shift
done
case $WORK in /*) ;; *) die "--work takes an absolute path" ;; esac
case $WORK in / | /usr* | /etc* | /home | /root | *..*) die "refusing --work $WORK" ;; esac
case $CHANNEL in *[!a-z0-9-]* | '') die "--channel takes lowercase letters, digits and dashes" ;; esac
case $JOBS in *[!0-9]* | '' | 0) die "--jobs takes a positive number" ;; esac
case $PROPRIETARY in leave-out | include) ;; *) die "--proprietary takes leave-out or include" ;; esac
OUT=${OUT:-$WORK/out}
H=$WORK/omarkable          # install-full.sh's OMK_HOME (must end in /omarkable)
R=$H/root                  # the fresh root (install-full.sh reads it as its source root)
LOGS=$WORK/logs
[ "$(uname -s)" = Linux ] || die "runs on Linux only (a build host or VM, never the operator's Mac)"
[ "$(id -u)" = 0 ] || die "run as root (sudo)"
if [ "$(uname -m)" = aarch64 ]; then
  BUILDER=native   # an arm64 build host runs the root's programs itself: no qemu, no binfmt
else
  grep -qs '^enabled' /proc/sys/fs/binfmt_misc/qemu-aarch64 \
    || die "no aarch64 binfmt: install qemu-user-static and binfmt-support (apt), then rerun"
  BUILDER=qemu-user
fi
for t in tar gzip sha256sum md5sum curl rsync unshare chroot mount umount find sort nice; do command -v "$t" >/dev/null || die "missing tool: $t"; done
if [ -z "$VERSION" ]; then VERSION=$(bash "$REPO/tools/version.sh") || die "no version (tools/version.sh)"; fi
case $VERSION in v[0-9]*) ;; *) die "version '$VERSION' does not look like vTRAIN.N-SHA7" ;; esac
if [ -z "${SOURCE_DATE_EPOCH:-}" ]; then
  SOURCE_DATE_EPOCH=$(git -C "$REPO" log -1 --format=%ct 2>/dev/null || true)
  [ -n "$SOURCE_DATE_EPOCH" ] || die "set SOURCE_DATE_EPOCH (no git history here)"
fi
export SOURCE_DATE_EPOCH
NICE=${OMK_IMAGE_NICE:-19}
mkdir -p "$WORK" "$LOGS" "$OUT"
log "builder: $(uname -m), $BUILDER; proprietary software: $PROPRIETARY"
TIMES=$LOGS/times.env
# phase_done NAME START: the phase's seconds into the times file (a rerun of a phase replaces its line)
phase_done() {
  local s=$(( $(date +%s) - $2 ))
  { grep -v "^time_$1_s=" "$TIMES" 2>/dev/null || true; echo "time_$1_s=$s"; } > "$TIMES.new" && mv -f "$TIMES.new" "$TIMES"
  log "phase $1: ${s} s"
}
# The names packages/proprietary.txt lists (KIND NAME APP LICENSE), and its rows.
proprietary_rows() { sed 's/#.*//' "$REPO/packages/proprietary.txt" | awk 'NF >= 3 { print $1, $2, $3, $4 }'; }

mounts_under() { awk -v r="$1" 'index($5, r "/") == 1 || $5 == r { print $5 }' /proc/self/mountinfo; }
kill_in_root() {   # processes whose root is $1 (gpg-agent and friends left by pacman-key)
  local p
  for p in /proc/[0-9]*; do [ "$(readlink "$p/root" 2>/dev/null)" = "$1" ] && kill -KILL "${p#/proc/}" 2>/dev/null; done
  return 0
}
wait_for_load() {   # a shared build host: start heavy steps only while the 1-minute load is below 6
  local l i=0
  while :; do
    l=$(cut -d' ' -f1 /proc/loadavg); l=${l%%.*}
    [ "$l" -lt 6 ] && return 0
    [ "$i" = 0 ] && log "load is $l; waiting for it to drop below 6"
    i=$((i + 1)); sleep 20
  done
}

# in_root CMD...: CMD inside the fresh root, in a private mount namespace with fresh proc, sysfs,
# devtmpfs, devpts and tmpfs instances on a private self-bind of the root. Nothing propagates back
# to the build host's /dev, /proc or /sys: the namespace and its mounts end with the command.
in_root() {
  local root=$1; shift
  nice -n "$NICE" unshare -m --propagation private /bin/sh -s "$root" "$CHROOT_PATH" "$JOBS" "$@" <<'EOS'
set -e
r=$1 p=$2 j=$3; shift 3
mount --bind "$r" "$r"; mount --make-private "$r"
mount -t proc proc "$r/proc" -o nosuid,nodev,noexec
mount -t sysfs sysfs "$r/sys" -o nosuid,nodev,noexec
mount -t devtmpfs devtmpfs "$r/dev" -o mode=0755,nosuid
for l in fd:/proc/self/fd stdin:/proc/self/fd/0 stdout:/proc/self/fd/1 stderr:/proc/self/fd/2; do
  [ -e "$r/dev/${l%%:*}" ] || [ -L "$r/dev/${l%%:*}" ] || ln -s "${l#*:}" "$r/dev/${l%%:*}"
done
mkdir -p "$r/dev/pts" "$r/dev/shm"
mount -t devpts devpts "$r/dev/pts" -o nosuid,noexec,gid=5,mode=0620,ptmxmode=0666
mount -t tmpfs shm "$r/dev/shm" -o nosuid,nodev,mode=1777
mount -t tmpfs run "$r/run" -o nosuid,nodev,mode=0755,size=256m
mount -t tmpfs tmp "$r/tmp" -o nosuid,nodev,mode=1777
rm -f "$r/etc/resolv.conf"; cp -L /etc/resolv.conf "$r/etc/resolv.conf"
exec chroot "$r" /usr/bin/env -i HOME=/root LANG=C.UTF-8 TERM=dumb PATH="$p" MAKEFLAGS="-j$j" OMK_YES=1 "$@"
EOS
}

alarm_tarball() {
  if [ -n "$TARBALL" ]; then [ -f "$TARBALL" ] || die "no tarball at $TARBALL"; return 0; fi
  TARBALL=$WORK/$ALARM_NAME
  local md5
  md5=$(curl -q -fsSL --retry 3 "$ALARM_URL.md5" | awk '{ print $1; exit }') || die "could not read $ALARM_URL.md5"
  case $md5 in *[!0-9a-f]* | '') die "the published MD5 is malformed" ;; esac
  if [ ! -f "$TARBALL" ] || [ "$(md5sum < "$TARBALL" | cut -d' ' -f1)" != "$md5" ]; then
    log "downloading $ALARM_URL"
    curl -q -fL --retry 3 -C - -o "$TARBALL.part" "$ALARM_URL" || die "download failed"
    [ "$(md5sum < "$TARBALL.part" | cut -d' ' -f1)" = "$md5" ] || { rm -f "$TARBALL.part"; die "the tarball does not match the published MD5"; }
    mv -f "$TARBALL.part" "$TARBALL"
  fi
}

build_root() {
  [ -z "$(mounts_under "$H")" ] || die "something is mounted under $H; refusing to touch it"
  local t0; t0=$(date +%s)
  alarm_tarball
  local tsha; tsha=$(sha256sum < "$TARBALL" | cut -d' ' -f1)
  log "fresh root from $(basename "$TARBALL") (sha256 $tsha)"
  rm -rf "$R" "$R.partial"
  mkdir -p "$R.partial"
  tar --numeric-owner --xattrs --xattrs-include='*' -xpzf "$TARBALL" -C "$R.partial" 2>"$LOGS/extract.log" \
    || { tail -n 5 "$LOGS/extract.log" >&2; die "extracting the tarball failed"; }
  mv "$R.partial" "$R"
  mkdir -p "$R/var/lib/omarkable"
  printf 'tarball=%s\ntarball_sha256=%s\nstarted_utc=%s\n' "$(basename "$TARBALL")" "$tsha" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$R/$MARK"
  # The payload, laid out as device/install-light.sh lays it out in a light root.
  mkdir -p "$R$SHARE" "$R$SHARE/branding/style2" "$R$SHARE/apps"
  (cd "$REPO/rootfs" && tar -cf - .) | (cd "$R$SHARE" && tar -xf - --no-same-owner)
  printf '%s\n' "$VERSION" > "$R$SHARE/VERSION"
  for f in "$REPO"/branding/dist/*.png "$REPO"/branding/dist/styles.json; do [ -f "$f" ] && cp "$f" "$R$SHARE/branding/"; done
  for f in "$REPO"/branding/dist/style2/*.png; do [ -f "$f" ] && cp "$f" "$R$SHARE/branding/style2/"; done
  (cd "$REPO/apps" && tar -cf - .) | (cd "$R$SHARE/apps" && tar -xf - --no-same-owner)
  chown -R 0:0 "$R$SHARE"
  phase_done download_extract "$t0"
  wait_for_load
  t0=$(date +%s)
  log "setup-chroot.sh (keyring, packages, users, configs; log: $LOGS/setup-chroot.log)"
  in_root "$R" /usr/bin/bash "$SHARE/setup-chroot.sh" > "$LOGS/setup-chroot.log" 2>&1 || true
  kill_in_root "$R"
  [ -f "$R/var/lib/omarkable/setup-ok" ] && [ -x "$R/usr/bin/sway" ] || { tail -n 20 "$LOGS/setup-chroot.log" >&2; die "setup-chroot.sh failed"; }
  phase_done setup_chroot "$t0"
  run_apps
}

run_apps() {
  local inst name failed="" extra leave="" t0 n row doom="" doom_bin="" doom_src=""
  t0=$(date +%s)
  [ -f "$R/$MARK" ] || die "no fresh root at $R (run: $0 root)"
  sed -i '/^apps_failed=/d; /^finished_utc=/d; /^proprietary=/d; /^doom_source=/d' "$R/$MARK"
  # omarkable's Chocolate Doom build and its source (its release download needs the public repository)
  if [ -f "$R$SHARE/apps/doom/install.sh" ]; then
    if doom=$(bash "$REPO/tools/image/doom.sh" find "$WORK"); then
      doom_bin=$(sed -n 's/^bin=//p' <<< "$doom"); doom_src=$(sed -n 's/^src=//p' <<< "$doom")
      log "DOOM: Chocolate Doom from $doom_bin, its source $doom_src"
    else
      log "DOOM: no pinned Chocolate Doom build for this image; the DOOM app will fail (its release download needs the public repository)"
    fi
  fi
  [ "$PROPRIETARY" = leave-out ] && leave=$(proprietary_rows | awk '{ printf "%s%s", s, $2; s = " " }')
  for inst in "$R$SHARE"/apps/*/install.sh; do
    name=$(basename "$(dirname "$inst")")
    wait_for_load
    log "app: $name"
    extra=(OMK_LEAVE_OUT="$leave")
    if [ "$name" = doom ] && [ -n "$doom_bin" ]; then
      install -m 0755 "$doom_bin" "$R/var/tmp/omk-doom-bin" && extra+=(OMK_DOOM_BIN=/var/tmp/omk-doom-bin)
    fi
    if ! in_root "$R" /usr/bin/env "${extra[@]}" /usr/bin/bash "$SHARE/apps/$name/install.sh" > "$LOGS/app-$name.log" 2>&1; then
      failed="$failed $name"; log "app $name FAILED (log: $LOGS/app-$name.log)"
    fi
    kill_in_root "$R"
    rm -f "$R/var/tmp/omk-doom-bin"
  done
  sh "$R$SHARE/bin/omarkable-version" --root "$R" --write-os-release >/dev/null 2>&1 || log "warning: os-release not written"
  # What the image leaves out, for the tablet (omarkable-left-out); nothing of it may be in the root.
  if [ "$PROPRIETARY" = leave-out ]; then
    { echo "# Left out of this base image (not under a free license; packages/proprietary.txt). Installed after"
      echo "# the first start from the official sources: omarkable-left-out (the computer runs it when online)."
      proprietary_rows; } > "$R/var/lib/omarkable/image-left-out.txt"
    while read -r row n _rest; do
      case $row in
        package) ! grep -qE "/$n-[^-/]+-[^-/]+$" <<< "$(ls -d "$R/var/lib/pacman/local/$n"-* 2>/dev/null)" \
          || die "$n is installed in $R although the image leaves it out: build the root again ($0 root)" ;;
        file) [ -z "$(find "$R/usr" "$R/opt" -xdev -name "$n" -type f 2>/dev/null | head -n 1)" ] \
          || die "$n is in $R although the image leaves it out: build the root again ($0 root)" ;;
      esac
    done < <(proprietary_rows)
  else
    rm -f "$R/var/lib/omarkable/image-left-out.txt"
  fi
  printf 'apps_failed=%s\nproprietary=%s\ndoom_source=%s\nfinished_utc=%s\n' "${failed# }" "$PROPRIETARY" "$doom_src" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >> "$R/$MARK"
  phase_done apps "$t0"
  # The same rule as light mode's installer: a failing app warns and the base goes on. The build record
  # names it; OMK_IMAGE_STRICT_APPS=1 makes it fatal.
  if [ -n "$failed" ]; then
    [ "${OMK_IMAGE_STRICT_APPS:-0}" = 1 ] && die "app installers failed:$failed (logs in $LOGS)"
    log "warning: app installers failed:$failed (logs in $LOGS); the image goes on without them, as a tablet install would"
  fi
  log "fresh root ready: $R"
}

# clamp_times DIR: every file time newer than SOURCE_DATE_EPOCH becomes SOURCE_DATE_EPOCH (package
# files keep their own older times), so a rebuild of the same inputs gives the same archive.
clamp_times() { find "$1" -xdev -newermt "@$SOURCE_DATE_EPOCH" -exec touch -h -d "@$SOURCE_DATE_EPOCH" {} + 2>/dev/null || true; }

build_image() {
  [ -f "$R/$MARK" ] || die "no fresh root at $R (run: $0 root); an image is never built from any other root"
  grep -q '^finished_utc=' "$R/$MARK" || die "the fresh root at $R did not finish (see $R/$MARK)"
  APPS_FAILED=$(sed -n 's/^apps_failed=//p' "$R/$MARK")
  [ -z "$(mounts_under "$H")" ] || die "something is mounted under $H"
  wait_for_load
  local t0; t0=$(date +%s)
  # install-full.sh reads omarkable's panel bridge build from OMK_HOME/payload, as on a tablet
  rm -rf "$H/payload" && mkdir -p "$H/payload/bridge" && cp -a "$REPO/bridge/dist" "$H/payload/bridge/" || die "could not lay out the payload"
  log "full mode's device-independent steps (install-full.sh base-image; log: $LOGS/base-image.log)"
  OMK_HOME=$H OMK_BASE_VERSION=$VERSION OMK_BASE_CHANNEL=$CHANNEL nice -n "$NICE" unshare -m --propagation private \
    sh "$REPO/full/install-full.sh" base-image --execute > "$LOGS/base-image.log" 2>&1 \
    || { tail -n 30 "$LOGS/base-image.log" >&2; die "install-full.sh base-image failed"; }
  kill_in_root "$H/full/stage/root"
  phase_done base_image "$t0"
  build_archive
}

build_archive() {
  local T=$H/full/stage/root name=omarkable-base-$VERSION-aarch64.tar.gz
  [ -f "$R/$MARK" ] && grep -q '^finished_utc=' "$R/$MARK" || die "no finished fresh root at $R"
  APPS_FAILED=$(sed -n 's/^apps_failed=//p' "$R/$MARK")
  [ -f "$T/usr/lib/omarkable/full/base-image.env" ] || die "base-image left no base-image.env"
  local t0; t0=$(date +%s)
  clamp_times "$T"
  log "archive $name (sorted, numeric owners, gzip -n)"
  rm -f "$OUT/$name" "$OUT/$name.partial"
  # GNU format with numeric owners and no extended attributes: the stock BusyBox tar unpacks it on the
  # tablet (long names, hard links, numeric ids); file capabilities travel in base-caps.txt instead.
  # Every file keeps its real owner and group (never --owner=0 --group=0: the first image stored all
  # of them as root, so /home/omk was root's and package files lost their groups; the tablet now
  # repairs such an image with do_restore_owners, docs/images.md section 7).
  (cd "$T" && tar --sort=name --numeric-owner --format=gnu --no-xattrs --no-acls --no-selinux \
     --mtime="@$SOURCE_DATE_EPOCH" --clamp-mtime -cf - .) | nice -n "$NICE" gzip -n -6 > "$OUT/$name.partial"
  phase_done archive "$t0"; t0=$(date +%s)
  log "audit (tools/image/audit.sh)"
  local aopts=()
  [ -n "${OMK_AUDIT_PATTERNS:-}" ] && aopts+=(--patterns "$OMK_AUDIT_PATTERNS")
  [ -n "${OMK_AUDIT_ALLOW:-}" ] && aopts+=(--allow "$OMK_AUDIT_ALLOW")
  if ! bash "$REPO/tools/image/audit.sh" ${aopts[@]+"${aopts[@]}"} "$OUT/$name.partial" > "$OUT/audit-$VERSION.txt" 2>&1; then
    tail -n 40 "$OUT/audit-$VERSION.txt" >&2
    rm -f "$OUT/$name.partial"
    die "the audit found per-device or personal data; no archive kept (report: $OUT/audit-$VERSION.txt)"
  fi
  mv -f "$OUT/$name.partial" "$OUT/$name"
  phase_done audit "$t0"; t0=$(date +%s)
  # The GPL source offer: every package of the tree, its license and the URLs of its source (the
  # repositories' databases of the fresh root say where each one came from). Nothing is downloaded here.
  bash "$REPO/tools/image/sources.sh" manifest "$T" "$R/var/lib/pacman/sync" "$OUT/sources-$VERSION.txt" --image "$name" \
    || die "could not write the sources manifest"
  # Chocolate Doom (GPL-2.0-or-later, omarkable's own build): its source tarball next to the manifest
  bash "$REPO/tools/image/doom.sh" record "$T" "$(sed -n 's/^doom_source=//p' "$R/$MARK")" "$OUT" "$OUT/sources-$VERSION.txt" >&2 \
    || die "Chocolate Doom is in the image without its source (tools/image/doom.sh)"
  # Every file's owner against its package's record, /home/omk owned by omk (a report; the first image
  # stored everything as root).
  if command -v python3 >/dev/null; then
    python3 "$REPO/tools/image/owners.py" "$T" > "$OUT/owners-$VERSION.txt" 2>&1 || die "file owners differ from the packages' records (report: $OUT/owners-$VERSION.txt)"
  else
    log "warning: no python3 on this host; the owner check did not run"
  fi
  phase_done sources_owners "$t0"
  local sha size used
  sha=$(sha256sum < "$OUT/$name" | cut -d' ' -f1); size=$(stat -c %s "$OUT/$name")
  used=$(du -sxk "$T" | cut -f1)
  printf '%s  %s\n' "$sha" "$name" > "$OUT/$name.sha256"
  {
    echo "version=$VERSION"
    echo "channel=$CHANNEL"
    echo "file=$name"
    echo "sha256=$sha"
    echo "size=$size"
    echo "tree_kib=$used"
    echo "source_date_epoch=$SOURCE_DATE_EPOCH"
    echo "apps_failed=$APPS_FAILED"
    echo "proprietary=$(sed -n 's/^proprietary=//p' "$R/$MARK")"
    echo "left_out=$(sed 's/#.*//' "$R/var/lib/omarkable/image-left-out.txt" 2>/dev/null | awk 'NF >= 2 { printf "%s%s", s, $2; s = "," }')"
    echo "sources=sources-$VERSION.txt"
    echo "sources_packages=$(grep -c '^package ' "$OUT/sources-$VERSION.txt")"
    echo "sources_apps=$(sed -n 's/^app .*source=\([^ ]*\).*/\1/p' "$OUT/sources-$VERSION.txt" | paste -sd, -)"
    echo "builder=$(uname -m) $BUILDER"
    cat "$TIMES" 2>/dev/null || true
    echo "built_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    sed -n 's/^\(tarball\|tarball_sha256\)=/alarm_\1=/p' "$R/$MARK"
    sed -n 's/^\(omarchy_[a-z_]*\|kernel_[a-z_]*\)=/\1=/p' "$T/usr/lib/omarkable/full/base-image.env"
  } > "$OUT/build-$VERSION.env"
  log "done: $OUT/$name ($size bytes, sha256 $sha); record: $OUT/build-$VERSION.env"
}

case $cmd in
  root) build_root ;;
  apps) run_apps ;;
  image) build_image ;;
  archive) build_archive ;;
  all) build_root; build_image ;;
esac

#!/usr/bin/env bash
# apps/usbmode/tests/test-usbmode.sh: omarkable-usbmode against a fake configfs, fake systemd and
# fake disk tools. Runs on the Mac and on Linux (bash 3.2 or later); no tablet, no root.
# Checks: where the USB drive function comes from (built into the running kernel or a module of
# its own tree, never a module loaded by hand), the refusals (light mode, no USB drive function,
# no room, a timer that cannot be armed),
# the order of a switch (the automatic return is armed before the network goes down), the gadget's
# files, Keep, the automatic return, the read-only reMarkable files mode and the way back; the drive
# on the data partition (exFAT, the sizes and the 8 GB first drive, 2 GB always kept free), an older
# FAT drive on the system slot moved there with its files, drive-resize (grow, shrink only when the
# files fit and with a yes, a bad copy caught by the sha256 check), drive-remove's confirmation and
# the terminal menu.
# The fake file systems: mkfs writes an id into the image, the id's folder under $T/fat holds the
# files, mount copies them into the mount point and umount of a read-write mount copies them back.
# OMK_USBMODE_BIN=<an older copy> runs these checks against it (the red run of a change).
# Exit 0 when every check passed.
set -u
HERE=$(cd "$(dirname "$0")/.." && pwd)
BIN=${OMK_USBMODE_BIN:-$HERE/bin/omarkable-usbmode}
T=$(mktemp -d "${TMPDIR:-/tmp}/omk-usbmode-test.XXXXXX")
trap 'rm -rf "$T"' EXIT
pass=0 fail=0
ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; [ $# -gt 1 ] && printf '     %s\n' "$2"; }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got [$2], want [$3]"; fi; }
has() { if grep -q -- "$3" "$2" 2>/dev/null; then ok "$1"; else bad "$1" "no [$3] in $2: $(tr '\n' '|' < "$2" 2>/dev/null)"; fi; }
hasnt() { if grep -q -- "$3" "$2" 2>/dev/null; then bad "$1" "[$3] in $2"; else ok "$1"; fi; }

# --- fakes ---
mkdir -p "$T/bin" "$T/cfs" "$T/udc/ci_hdrc.0" "$T/home/reMarkable/Notebooks" "$T/lib" "$T/run" "$T/ram" \
  "$T/fat" "$T/data/omarkable"
: > "$T/data/omarkable/.omarkable-data"
export FT=$T
LOG=$T/log
cat > "$T/bin/systemctl" <<'EOF'
#!/bin/sh
echo "systemctl $*" >> "$FT/log"
case "$1 $2" in
  "restart omarkable-usb-gadget.service") mkdir -p "$FT/cfs/omarkable"; echo ci_hdrc.0 > "$FT/cfs/omarkable/UDC" ;;
  "stop omarkable-usb-gadget.service") rm -rf "$FT/cfs/omarkable" ;;
esac
exit 0
EOF
cat > "$T/bin/systemd-run" <<'EOF'
#!/bin/sh
echo "systemd-run $*" >> "$FT/log"
[ "${FAKE_RUN_FAIL:-0}" = 1 ] && exit 1
exit 0
EOF
for fs in fat exfat; do
  [ $fs = fat ] && oem='MSDOS5.0' || oem='EXFAT   '
  cat > "$T/bin/mkfs.$fs" <<EOF
#!/bin/sh
echo "mkfs.$fs \$*" >> "\$FT/log"
for a in "\$@"; do f=\$a; done
n=\$(( \$(cat "\$FT/fatn" 2>/dev/null || echo 0) + 1 )); echo \$n > "\$FT/fatn"
rm -rf "\$FT/fat/\$n"; mkdir -p "\$FT/fat/\$n"
printf 'EB3${oem}ID%s:' \$n | dd of="\$f" conv=notrunc 2>/dev/null
EOF
done
cat > "$T/bin/mcopy" <<'EOF'
#!/bin/sh
echo "mcopy $*" >> "$FT/log"
EOF
cat > "$T/bin/mount" <<'EOF'
#!/bin/sh
echo "mount $*" >> "$FT/log"
t="" o=""
while [ $# -gt 2 ]; do case $1 in -t) t=$2; shift 2 ;; -o) o=$2; shift 2 ;; *) shift ;; esac; done
img=$1 dir=$2
if [ -n "${FAKE_MOUNT_FAIL:-}" ]; then case $img in *"$FAKE_MOUNT_FAIL"*) exit 32 ;; esac; fi
id=$(dd if="$img" bs=1 skip=13 count=10 2>/dev/null | cut -d: -f1)
mkdir -p "$dir"
if [ -n "$id" ] && [ -d "$FT/fat/$id" ]; then cp -R "$FT/fat/$id/." "$dir/"; fi
echo "$img $dir $t $o 0 0" >> "$FT/mounts"
EOF
cat > "$T/bin/umount" <<'EOF'
#!/bin/sh
echo "umount $*" >> "$FT/log"
[ "${FAKE_UMOUNT_BUSY:-0}" = 1 ] && exit 32
line=$(grep " $1 " "$FT/mounts" | tail -n 1)
[ -n "$line" ] || exit 32
img=${line%% *}; rest=${line#* }; rest=${rest#* }; rest=${rest#* }; o=${rest%% *}
case ",$o," in
  *,rw,*)
    id=$(dd if="$img" bs=1 skip=13 count=10 2>/dev/null | cut -d: -f1)
    if [ -n "$id" ]; then
      rm -rf "$FT/fat/$id"; mkdir -p "$FT/fat/$id"; cp -R "$1/." "$FT/fat/$id/"
      case $img in *.rebuild)
        if [ "${FAKE_CORRUPT:-0}" = 1 ]; then f=$(find "$FT/fat/$id" -type f | head -n 1); [ -n "$f" ] && echo x >> "$f"; fi ;;
      esac
    fi ;;
esac
find "$1" -mindepth 1 -delete 2>/dev/null
grep -v " $1 " "$FT/mounts" > "$FT/mounts.new"; mv "$FT/mounts.new" "$FT/mounts"
EOF
cat > "$T/bin/df" <<'EOF'
#!/bin/sh
for a in "$@"; do p=$a; done
case $p in "$FT/data"*) kb=${FAKE_DATA_FREE_KB:-20971520} ;; *) kb=${FAKE_FREE_KB:-307200} ;; esac
echo "Filesystem 1024-blocks Used Available Capacity Mounted"
echo "/dev/x 99999999 1 $kb 93% /"
EOF
cat > "$T/bin/du" <<'EOF'
#!/bin/sh
if [ -n "${FAKE_DU_KB:-}" ]; then for a in "$@"; do p=$a; done; printf '%s\t%s\n' "$FAKE_DU_KB" "$p"; exit 0; fi
exec /usr/bin/du "$@"
EOF
cat > "$T/bin/modprobe" <<'EOF'
#!/bin/sh
echo "modprobe $*" >> "$FT/log"
exit ${FAKE_MODPROBE_RC:-0}
EOF
printf '#!/bin/sh\necho "yazi $*" >> "$FT/log"\n' > "$T/bin/yazi"
printf '#!/bin/sh\nexit 1\n' > "$T/bin/fallocate"   # fall back to a sparse test file
printf '#!/bin/sh\nexit 0\n' > "$T/net-gadget"
chmod +x "$T"/bin/* "$T/net-gadget"
: > "$T/mounts"
printf 'MemTotal: 2009000 kB\nMemAvailable: 1300000 kB\n' > "$T/meminfo"
echo notebook > "$T/home/reMarkable/Notebooks/a.pdf"

export OMK_USBMODE_TEST=1 OMK_USBMODE_MS=1 OMK_USBMODE_EXFAT=1 OMK_USBMODE_CONFIGFS=$T/cfs OMK_USBMODE_UDC_DIR=$T/udc \
  OMK_USBMODE_NET_GADGET=$T/net-gadget OMK_USBMODE_RUN=$T/run OMK_USBMODE_LIB=$T/lib OMK_USBMODE_RAM=$T/ram \
  OMK_USBMODE_DATA=$T/data/omarkable OMK_USBMODE_UI=plain \
  OMK_USBMODE_HOME=$T/home OMK_USBMODE_MEMINFO=$T/meminfo OMK_USBMODE_MOUNTS=$T/mounts PATH="$T/bin:$PATH"
G=$T/cfs/omarkable-drive
L=$G/functions/mass_storage.0/lun.0
DIMG=$T/data/omarkable/full-drive/drive.img
SIMG=$T/lib/drive.img
D=$T/home/Drive
run() { : > "$LOG"; bash "$BIN" "$@" > "$T/out" 2>&1; echo $? > "$T/rc"; }
rc() { cat "$T/rc"; }
st() { sed -n "s/^$1=//p" "$T/run/state" 2>/dev/null; }
mb() { [ -f "$1" ] && echo $(( $(wc -c < "$1") / 1048576 )) || echo none; }
fsof() { dd if="$1" bs=1 skip=3 count=8 2>/dev/null | tr -d ' '; }
js() { python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(eval(sys.argv[2]))' "$T/out" "$1" 2>/dev/null; }
sumof() { (cd "$1" && find . -type f -exec sha256sum {} + | LC_ALL=C sort -k 2); }
leftovers() { find "$T/data/omarkable/full-drive" "$T/lib" -name 'drive.img?*' 2>/dev/null | wc -l | tr -d ' '; }

# 1. status: the drive's sizes and room come from the data partition, 2 GB of it always kept free
run status --json
eq "status exits 0" "$(rc)" 0
eq "status --json: network, available, 120 s" "$(js '(d["mode"], d["available"], d["return_s"])')" "('network', True, 120)"
eq "the sizes: 1, 4, 8 and 16 GB" "$(js '[s["mb"] for s in d["sizes"]]')" "[1024, 4096, 8192, 16384]"
eq "20 GB free, 2 GB kept: room 18432 MB, every size fits" "$(js '(d["room_mb"], d["reserve_mb"], [s["fits"] for s in d["sizes"]])')" "(18432, 2048, [True, True, True, True])"
eq "the first drive: 8 GB" "$(js 'd["default_mb"]')" 8192
FAKE_DATA_FREE_KB=6291456 run status --json
eq "6 GB free: 1 and 4 GB fit, the first drive 4 GB" "$(js '([s["fits"] for s in d["sizes"]], d["default_mb"], d["room_mb"])')" "([True, True, False, False], 4096, 4096)"
FAKE_DATA_FREE_KB=2621440 run status --json
eq "2.5 GB free: nothing fits, no first drive" "$(js '([s["fits"] for s in d["sizes"]], d["default_mb"])')" "([False, False, False, False], None)"
rm "$T/data/omarkable/.omarkable-data"
run status --json
eq "data partition not open: no size fits" "$(js '[s["fits"] for s in d["sizes"]]')" "[False, False, False, False]"
has "data partition not open: says why" "$T/out" "data partition"
run drive
eq "data partition not open: drive refused" "$(rc)" 1
hasnt "data partition not open: nothing on the system slot" "$LOG" "mkfs"
: > "$T/data/omarkable/.omarkable-data"
OMK_USBMODE_EXFAT=0 run drive
eq "no exFAT: drive refused" "$(rc)" 1
has "no exFAT: names exfatprogs" "$T/out" exfatprogs
hasnt "no exFAT: no FAT drive instead" "$LOG" "mkfs.fat"

# 1b. the USB drive function comes from the running kernel itself (built in, as in omarkable's
# kernel v6.12.49-omk3, or a module of its own tree), never from a module loaded by hand
mkdir -p "$T/kmod"
ms() { OMK_USBMODE_MS='' OMK_USBMODE_KMODDIR=$T/kmod "$@"; }
avail() { js '"yes" if d["available"] else "no"'; }
echo kernel/drivers/usb/gadget/function/usb_f_mass_storage.ko > "$T/kmod/modules.builtin"
FAKE_MODPROBE_RC=1 ms run status --json
eq "built into the running kernel (modules.builtin): available" "$(avail)" yes
: > "$T/kmod/modules.builtin"
ms run status --json
eq "a module in the running kernel's own tree (modprobe): available" "$(avail)" yes
has "the module is asked for by name, through modprobe" "$LOG" "modprobe -q usb_f_mass_storage"
FAKE_MODPROBE_RC=1 ms run status --json
eq "neither built in nor in the kernel's tree: unavailable" "$(avail)" no
has "unavailable: names the kernel it needs" "$T/out" "v6.12.49-omk3"
FAKE_MODPROBE_RC=1 ms run drive --size 4096
eq "no USB drive function in the kernel: drive refused" "$(rc)" 1
hasnt "no USB drive function: the cable is not touched" "$LOG" systemctl
hasnt "never insmod from a path" "$BIN" insmod
hasnt "a module loaded by hand (/sys/module) does not count" "$BIN" "/sys/module"

# 2. refusals that must not touch the cable
OMK_USBMODE_NET_GADGET=$T/none run drive --size 4096
eq "light mode: drive refused" "$(rc)" 1
has "light mode: says why" "$T/out" "full mode"
hasnt "light mode: no systemctl call" "$LOG" systemctl
OMK_USBMODE_MS=0 run drive --size 4096
eq "no USB drive function: refused" "$(rc)" 1
has "no USB drive function: names the kernel option" "$T/out" USB_CONFIGFS_MASS_STORAGE
FAKE_DATA_FREE_KB=6291456 run drive --size 8192
eq "8 GB with 6 GB free (2 GB kept): refused" "$(rc)" 1
has "no room: says how much is free" "$T/out" "4096 MB free"
[ ! -e "$DIMG" ] && ok "no room: no image made" || bad "no room: an image was made"
FAKE_DATA_FREE_KB=2621440 run drive
eq "no size fits: the first drive is refused" "$(rc)" 1
run drive --size 100
eq "a size not offered: refused" "$(rc)" 1
FAKE_RUN_FAIL=1 run drive --size 1024
eq "timer cannot be armed: refused" "$(rc)" 1
hasnt "timer cannot be armed: the network stays up" "$LOG" "stop omarkable-usb-gadget"
[ ! -d "$G" ] && ok "timer cannot be armed: no drive gadget" || bad "timer cannot be armed: drive gadget made"
eq "timer cannot be armed: still network" "$(bash "$BIN" status | sed -n 's/^mode: //p')" network
rm -f "$DIMG"

# 3. Drive: the first drive is 8 GB of exFAT on the data partition; the order; the gadget
run drive
eq "drive (first time, no size) exits 0" "$(rc)" 0
eq "the first drive is 8 GB" "$(mb "$DIMG")" 8192
eq "it is exFAT" "$(fsof "$DIMG")" EXFAT
has "made with mkfs.exfat and the label" "$LOG" "mkfs.exfat -L PAPERPRO"
hasnt "no FAT drive" "$LOG" "mkfs.fat"
[ ! -e "$SIMG" ] && ok "nothing on the system slot" || bad "a drive on the system slot"
grep -q 'fallocate -l' "$BIN" && ok "real blocks first (fallocate), never sparse on the tablet" || bad "no fallocate"
has "automatic return armed for 120 s" "$LOG" "systemd-run --quiet --unit=omarkable-usbmode-return --on-active=120s"
arm=$(grep -n "systemd-run" "$LOG" | head -1 | cut -d: -f1); down=$(grep -n "stop omarkable-usb-gadget" "$LOG" | head -1 | cut -d: -f1)
if [ -n "$arm" ] && [ -n "$down" ] && [ "$arm" -lt "$down" ]; then ok "the return is armed before the network goes down"; else bad "arm/down order" "arm line $arm, down line $down"; fi
eq "lun file is the drive image" "$(cat "$L/file")" "$DIMG"
eq "drive is writable" "$(cat "$L/ro")" 0
eq "drive is removable" "$(cat "$L/removable")" 1
eq "gadget bound to the controller" "$(cat "$G/UDC")" ci_hdrc.0
[ -L "$G/configs/c.1/mass_storage.0" ] && ok "function linked into the config" || bad "function not linked"
[ ! -d "$T/cfs/omarkable" ] && ok "network gadget gone" || bad "network gadget still there"
eq "state: drive" "$(st MODE)" drive
d=$(st DEADLINE); left=$(( d - $(date +%s) ))
if [ "$left" -gt 100 ] && [ "$left" -le 120 ]; then ok "deadline in about 120 s ($left)"; else bad "deadline" "$left"; fi
run status --json
eq "status --json in drive mode: the active size, the time left, where and what" "$(js '(d["mode"], d["active_mb"], d["remaining"] > 100, d["drive"]["where"], d["drive"]["fs"])')" "('drive', 8192, True, 'data', 'exfat')"
OMK_USBMODE_LIB=$T/elsewhere OMK_USBMODE_DATA=$T/elsewhere run status --json
grep -q '"active_mb": 8192' "$T/out" && ok "active size read from the gadget, not the image path" || bad "active size with another image path" "$(cat "$T/out")"
run drive --size 4096
eq "another size while a drive exists: refused" "$(rc)" 1
has "another size: points at drive-resize" "$T/out" "drive-resize 4096"
run drive-resize 16384
eq "drive-resize in Drive mode: refused" "$(rc)" 1
has "drive-resize in Drive mode: Network first" "$T/out" "Network first"

# 4. Keep, then the timer firing does nothing
run keep
eq "keep exits 0" "$(rc)" 0
has "keep stops the timer" "$LOG" "systemctl stop omarkable-usbmode-return.timer"
eq "keep clears the deadline" "$(st DEADLINE)" ""
run auto-return
eq "auto-return after keep: exits 0" "$(rc)" 0
hasnt "auto-return after keep: network untouched" "$LOG" "omarkable-usb-gadget"
eq "auto-return after keep: still drive" "$(st MODE)" drive

# 5. Back to Network by hand: the gadget goes, the network comes back, ~/Drive is mounted (exFAT)
run network
eq "network exits 0" "$(rc)" 0
[ ! -d "$G" ] && ok "drive gadget removed" || bad "drive gadget left"
has "network gadget restarted" "$LOG" "systemctl restart omarkable-usb-gadget.service"
has "drive mounted at ~/Drive as exFAT" "$LOG" "mount -t exfat -o loop,rw"
hasnt "no FAT-only mount option for exFAT" "$LOG" "flush"
grep -q " $D " "$T/mounts" && ok "Drive folder in the mount table" || bad "Drive folder not mounted"
eq "state: network" "$(st MODE)" network

# 6. Not kept: the timer brings Network back
run drive
eq "drive again (image kept) exits 0" "$(rc)" 0
has "Drive folder unmounted before the computer gets the image" "$LOG" "umount $D"
run auto-return
eq "auto-return exits 0" "$(rc)" 0
has "auto-return restarts the network" "$LOG" "systemctl restart omarkable-usb-gadget.service"
[ ! -d "$G" ] && ok "auto-return removed the drive gadget" || bad "auto-return left the gadget"
eq "auto-return: network" "$(st MODE)" network

# 7. reMarkable files: a read-only copy in memory, dropped on the way back
run files
eq "files exits 0" "$(rc)" 0
has "the mirror is copied with mtools" "$LOG" "mcopy -s"
has "copied from the mirror" "$LOG" "$T/home/reMarkable/"
eq "files image is in memory" "$(cat "$L/file")" "$T/ram/files.img"
eq "files is read-only" "$(cat "$L/ro")" 1
run network
[ ! -e "$T/ram/files.img" ] && ok "files image dropped on the way back" || bad "files image left in memory"

# 8. A gadget that does not come up falls back to Network
rm -rf "$T/udc/ci_hdrc.0"
run drive
eq "no controller: exit 1" "$(rc)" 1
has "no controller: network restarted" "$LOG" "systemctl restart omarkable-usb-gadget.service"
eq "no controller: network" "$(st MODE)" network
mkdir -p "$T/udc/ci_hdrc.0"

# 9. the read-only test knob
OMK_USBMODE_DRIVE_RO=1 run drive
eq "OMK_USBMODE_DRIVE_RO=1: drive offered read-only" "$(cat "$L/ro" 2>/dev/null)" 1
run network

# 10. drive-remove: says what it deletes, and deletes only with --yes
echo "my notes" > "$D/note.txt"
run drive-remove
eq "drive-remove without --yes: exit 3" "$(rc)" 3
has "drive-remove without --yes: names the files it would delete" "$T/out" "1 file"
eq "drive-remove without --yes: the drive stays" "$(mb "$DIMG")" 8192
run drive-remove --yes
eq "drive-remove --yes exits 0" "$(rc)" 0
[ ! -e "$DIMG" ] && ok "drive image removed" || bad "drive image left"
has "Drive folder unmounted first" "$LOG" "umount $D"

# 11. the boot unit mounts ~/Drive only after the home is bound from the data partition
UNIT="$(dirname "$0")/../omarkable-usbmode.service"
grep -E "^After=.*omarkable-storage\.service" "$UNIT" >/dev/null && ok "usbmode boot unit is After=omarkable-storage" || bad "usbmode boot unit can mount ~/Drive before the home is bound"

# 12. An older FAT drive on the system slot moves to the data partition at start: exFAT, its files
# copied and checked
mkslot() { # a 64 MB FAT drive in the slot holding a file and a Mac's hidden folder
  rm -f "$SIMG" "$DIMG"; dd if=/dev/zero of="$SIMG" bs=1048576 count=0 seek=64 2>/dev/null
  FT=$T "$T/bin/mkfs.fat" -n PAPERPRO "$SIMG"
  id=$(dd if="$SIMG" bs=1 skip=13 count=10 2>/dev/null | cut -d: -f1)
  mkdir -p "$T/fat/$id/.fseventsd" "$T/fat/$id/Papers"
  echo "my notes" > "$T/fat/$id/note.txt"; echo fse > "$T/fat/$id/.fseventsd/fseventsd-uuid"
  echo "a paper" > "$T/fat/$id/Papers/p 1.pdf"
  (cd "$T/fat/$id" && find . -type f -exec sha256sum {} + | LC_ALL=C sort -k 2) > "$T/slot-sums"
}
umount "$D" 2>/dev/null
mkslot
FAKE_DATA_FREE_KB=2621440 run boot
eq "no room on the data partition: boot exits 0" "$(rc)" 0
[ -f "$SIMG" ] && [ ! -e "$DIMG" ] && ok "no room: the drive stays on the system slot" || bad "no room: the drive moved"
has "no room: ~/Drive still mounted (from the slot)" "$T/mounts" "$SIMG $D "
has "no room: says it stays" "$T/out" "stays where it is"
umount "$D" 2>/dev/null
run boot
eq "boot with an older drive exits 0" "$(rc)" 0
[ ! -e "$SIMG" ] && ok "moved: the system slot's drive is gone" || bad "moved: the slot's drive is still there"
eq "moved: an 8 GB drive on the data partition" "$(mb "$DIMG")" 8192
eq "moved: exFAT" "$(fsof "$DIMG")" EXFAT
has "moved: ~/Drive mounted from the data partition" "$T/mounts" "$DIMG $D "
eq "moved: the same files, the same sha256" "$(sumof "$D")" "$(cat "$T/slot-sums")"
has "moved: says the files were checked" "$T/out" "checked"
eq "moved: no temporary image left" "$(leftovers)" 0

# 13. drive-resize: grow keeping the files
run drive-resize 16384 --plan
eq "--plan exits 0" "$(rc)" 0
has "--plan says what happens" "$T/out" "Grow the drive from 8192 MB to 16384 MB"
has "--plan names the files" "$T/out" "3 files"
eq "--plan changes nothing" "$(mb "$DIMG")" 8192
run drive-resize 16384
eq "grow exits 0" "$(rc)" 0
eq "grown to 16 GB" "$(mb "$DIMG")" 16384
eq "grow: still exFAT" "$(fsof "$DIMG")" EXFAT
eq "grow: the same files, the same sha256" "$(sumof "$D")" "$(cat "$T/slot-sums")"
has "grow: ~/Drive mounted again" "$T/mounts" "$DIMG $D "
eq "grow: the old drive deleted, nothing left over" "$(leftovers)" 0
run drive-resize 16384
eq "the same size again: exits 0, nothing to do" "$(rc)" 0
hasnt "the same size: no new drive made" "$LOG" mkfs

# 14. shrink: only with a yes, and only when the files fit
run drive-resize 4096
eq "shrink without --yes: exit 3" "$(rc)" 3
has "shrink without --yes: says what happens" "$T/out" "frees 12288 MB"
eq "shrink without --yes: unchanged" "$(mb "$DIMG")" 16384
FAKE_DU_KB=5242880 run drive-resize 4096 --yes
eq "files of 5 GB in 4 GB: refused" "$(rc)" 1
has "too big: says how much the files use" "$T/out" "use 5120 MB"
has "too big: asks to remove or move files first" "$T/out" "remove or move some files"
eq "too big: unchanged" "$(mb "$DIMG")" 16384
run drive-resize 4096 --yes
eq "shrink --yes exits 0" "$(rc)" 0
eq "shrunk to 4 GB" "$(mb "$DIMG")" 4096
eq "shrink: the same files, the same sha256" "$(sumof "$D")" "$(cat "$T/slot-sums")"

# 15. a copy that does not check out leaves the old drive as it was
FAKE_CORRUPT=1 run drive-resize 8192
eq "bad copy: exit 1" "$(rc)" 1
has "bad copy: says so" "$T/out" "did not check out"
eq "bad copy: the old size" "$(mb "$DIMG")" 4096
eq "bad copy: the old files" "$(sumof "$D")" "$(cat "$T/slot-sums")"
has "bad copy: ~/Drive mounted again" "$T/mounts" "$DIMG $D "
eq "bad copy: no temporary image left" "$(leftovers)" 0
FAKE_DATA_FREE_KB=6291456 run drive-resize 8192
eq "grow with no room: refused" "$(rc)" 1
eq "grow with no room: unchanged" "$(mb "$DIMG")" 4096

# 16. what Settings reads: which sizes the drive can change to now
run status --json
eq "status: the drive's files, hidden ones and size" "$(js '(d["drive"]["files"], d["drive"]["hidden"], d["drive"]["size_mb"])')" "(3, 1, 4096)"
eq "status: resize to 1, 8, 16 GB yes, to its own size no" "$(js '[s["resize"] for s in d["sizes"]]')" "[True, False, True, True]"
eq "status: the files fit in every size" "$(js '[s["files_fit"] for s in d["sizes"]]')" "[True, True, True, True]"
FAKE_DU_KB=2097152 run status --json
eq "status: 2 GB of files do not fit in 1 GB" "$(js '[s["files_fit"] for s in d["sizes"]]')" "[False, True, True, True]"
eq "status: 2 GB of files cannot shrink to 1 GB" "$(js '[s["resize"] for s in d["sizes"]]')" "[False, False, True, True]"

# 17. the terminal menu: change the size, open the folder, remove the drive
printf 'Change drive size\n8 GB\ny\n\nOpen\nClose\n' > "$T/in"
: > "$LOG"; bash "$BIN" tui < "$T/in" > "$T/out" 2>&1; echo $? > "$T/rc"
eq "tui exits 0" "$(rc)" 0
eq "tui: grown to 8 GB" "$(mb "$DIMG")" 8192
has "tui: showed the plan first" "$T/out" "Grow the drive from 4096 MB to 8192 MB"
has "tui: opened ~/Drive in yazi" "$LOG" "yazi $D"
printf 'Remove drive\ndelete\n\nClose\n' > "$T/in"
bash "$BIN" tui < "$T/in" > "$T/out" 2>&1
eq "tui: a wrong word deletes nothing" "$(mb "$DIMG")" 8192
has "tui: names the files it would delete" "$T/out" "3 files"
printf 'Remove drive\nDELETE\n\nClose\n' > "$T/in"
bash "$BIN" tui < "$T/in" > "$T/out" 2>&1
[ ! -e "$DIMG" ] && ok "tui: DELETE removes the drive" || bad "tui: DELETE did not remove the drive"

# 18. reMarkable files before the library is on the tablet (a pairing restored by a reinstall, never
# synced): refused in plain words that name the sync, and status says so, for Settings > USB's Sync
# now row and the terminal menu's own Sync choice.
printf '#!/bin/sh\necho "omarkable-rmsync $*" >> "%s"\n' "$LOG" > "$T/bin/omarkable-rmsync"; chmod +x "$T/bin/omarkable-rmsync"
mv "$T/home/reMarkable" "$T/home/reMarkable.away"
run files
eq "files without the library: refused" "$(rc)" 1
has "files without the library: plain words" "$T/out" "Your reMarkable library is not on this tablet yet. Sync it first"
has "files without the library: names the sync command" "$T/out" "omarkable-rmsync sync"
mkdir "$T/home/reMarkable"
run files
eq "files with an empty mirror: refused" "$(rc)" 1
has "files with an empty mirror: plain words" "$T/out" "not on this tablet yet"
eq "files refused: still in Network mode" "$(st MODE)" network
run status --json
eq "status: the library is not ready" "$(js 'd["files"]["ready"]')" False
run status
has "status: says the library is not on the tablet" "$T/out" "reMarkable library: not on this tablet yet"
printf 'Sync the reMarkable library now\n\nClose\n' > "$T/in"
: > "$LOG"; bash "$BIN" tui < "$T/in" > "$T/out" 2>&1
has "tui: offers the sync while the library is missing" "$T/out" ") Sync the reMarkable library now"
has "tui: the sync runs omarkable-rmsync sync" "$LOG" "omarkable-rmsync sync"
rmdir "$T/home/reMarkable"; mv "$T/home/reMarkable.away" "$T/home/reMarkable"
run status --json
eq "status: the library is ready" "$(js 'd["files"]["ready"]')" True
printf 'Close\n' > "$T/in"
bash "$BIN" tui < "$T/in" > "$T/out" 2>&1
if grep -q ") Sync the reMarkable library now" "$T/out"; then bad "tui: no sync choice once the library is there"; else ok "tui: no sync choice once the library is there"; fi

# --help and -h answer before the sudo step: the usage on stdout, exit 0, sudo never run (the
# command reference renders it on a computer, where sudo is a stand-in that fails).
# 19. An open Settings > USB page is told after every change (docs/usb.md 6.2): the session's resident
# grid gets `omarkable-grid usbmode` once the change is done, as the session user at its runtime
# folder (through runuser from root); a status read and a timer with nothing to return tell nothing.
GL=$T/grid.log
cat > "$T/bin/omarkable-grid" <<'EOF'
#!/bin/sh
echo "grid $* xdg=$XDG_RUNTIME_DIR mode=$(sed -n 's/^MODE=//p' "$FT/run/state") gadget=$([ -d "$FT/cfs/omarkable-drive" ] && echo up || echo down)" >> "$FT/grid.log"
EOF
printf '#!/bin/sh\necho "runuser $*" >> "$FT/grid.log"\n' > "$T/bin/runuser"
chmod +x "$T/bin/omarkable-grid" "$T/bin/runuser"
me=$(id -un); myuid=$(id -u)
grun() { : > "$GL"; OMK_USER=$me run "$@"; }
told() { grep -c '^grid usbmode ' "$GL" 2>/dev/null | tr -d ' '; }
grun network
grun drive
eq "grid told: drive exits 0" "$(rc)" 0
eq "grid told: drive, once" "$(told)" 1
has "grid told: drive, after the switch" "$GL" "grid usbmode xdg=/run/user/$myuid mode=drive gadget=up"
grun keep
eq "grid told: keep, once" "$(told)" 1
has "grid told: keep" "$GL" "grid usbmode xdg=/run/user/$myuid mode=drive gadget=up"
grun network
eq "grid told: network, once" "$(told)" 1
has "grid told: network, after the gadget went" "$GL" "grid usbmode xdg=/run/user/$myuid mode=network gadget=down"
grun drive
grun auto-return
eq "grid told: auto-return exits 0" "$(rc)" 0
eq "grid told: auto-return, once" "$(told)" 1
has "grid told: auto-return, back on Network" "$GL" "grid usbmode xdg=/run/user/$myuid mode=network gadget=down"
grun auto-return
eq "grid not told: auto-return with nothing to return" "$(told)" 0
grun status --json
eq "grid not told: status" "$(told)" 0
ouid=$(id -u daemon 2>/dev/null)
if [ -n "$ouid" ] && [ "$ouid" != "$myuid" ]; then
  grun drive; : > "$GL"; OMK_USER=daemon run network
  has "grid told as the session user (runuser) at its runtime folder" "$GL" \
    "runuser -u daemon -- env XDG_RUNTIME_DIR=/run/user/$ouid $T/bin/omarkable-grid usbmode"
else
  ok "grid told through runuser: no other user here to check it with"
fi
rm -f "$T/bin/omarkable-grid" "$T/bin/runuser"
: > "$GL"; OMK_USER=$me run network
eq "no grid installed: network still exits 0" "$(rc)" 0

mkdir -p "$T/helpbin"
printf '#!/bin/sh\necho "sudo $*" >> "%s/sudo.log"\nexit 1\n' "$T" > "$T/helpbin/sudo"
chmod +x "$T/helpbin/sudo"
for h in --help -h; do
  rm -f "$T/sudo.log"
  out=$(env -u OMK_USBMODE_TEST PATH="$T/helpbin:$PATH" bash "$BIN" "$h" 2>/dev/null); rc=$?
  if [ "$rc" = 0 ] && [ ! -e "$T/sudo.log" ] && printf '%s\n' "$out" | grep -q '^  omarkable-usbmode drive-resize MB' \
    && ! printf '%s\n' "$out" | grep -q '^set -u'; then
    ok "$h: the usage before any sudo, exit 0"
  else
    bad "$h: rc=$rc, sudo: $(cat "$T/sudo.log" 2>/dev/null)" "$(printf '%s\n' "$out" | head -3)"
  fi
done

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" = 0 ]

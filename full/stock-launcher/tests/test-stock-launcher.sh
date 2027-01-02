#!/bin/sh
# Offline tests for the reMarkable-side launcher (full/stock-launcher/): the chord watcher
# (omarkable-stock-launcher) against recorded input events and a fake install-full.sh, and
# `install-full.sh launcher status|install|remove` against a fake stock tablet tree with a
# recording systemctl. Nothing here touches a real /sys, /run or /dev.
# Run: sh full/stock-launcher/tests/test-stock-launcher.sh
# shellcheck disable=SC2034  # results are read inside the eval'd conditions of check()
set -u
here=$(cd "$(dirname "$0")" && pwd -P)
sl=$here/..
full=$sl/..
launcher=$sl/omarkable-stock-launcher
work=$(mktemp -d "${TMPDIR:-/tmp}/omk-launcher-test.XXXXXX") || exit 1
work=$(cd "$work" && pwd -P)
# the fake stock root is made read-only by the fake mount; give the cleanup its write bits back
trap 'chmod -R u+w "$work" 2>/dev/null; rm -rf "$work"' EXIT
# tools/test-busybox.sh: the code under test (the launcher, install-full.sh) runs with the reMarkable
# OS's own tools and shell (OMK_TEST_DEVICE_TOOLS, nothing of the host's on its PATH); the harness
# keeps the host's.
DEV_PATH=$PATH; DEV_SH="sh"
if [ -n "${OMK_TEST_DEVICE_TOOLS:-}" ]; then DEV_PATH=$OMK_TEST_DEVICE_TOOLS; DEV_SH=$OMK_TEST_DEVICE_TOOLS/sh; fi
pass=0; fail=0
ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && [ -f "$2" ] && sed 's/^/     | /' "$2"; }
check() { if eval "$2"; then ok "$1"; else bad "$1" "${3:-}"; fi; }

# ---------------------------------------------------------------- input events
# One aarch64 input_event: tv_sec (8), tv_usec (8), type (2), code (2), value (4), little-endian.
le() { _n=$1; _i=0; while [ "$_i" -lt "$2" ]; do printf "\\$(printf '%03o' $((_n & 255)))"; _n=$((_n >> 8)); _i=$((_i + 1)); done; }
ev() { le "$1" 4; le 0 4; le "$2" 4; le 0 4; le "$3" 2; le "$4" 2; le "$5" 4; }   # sec usec type code value
key() { ev "$1" "$2" 1 "$3" "$4"; ev "$1" "$2" 0 0 0; }                                   # sec usec code value
CTRL=29; ALT=56; META=126; RALT=100; KEY_O=24; KEY_A=30
chord() {   # sec [ctrl alt meta]: press the three, release them
  _c=${2:-$CTRL}; _a=${3:-$ALT}; _m=${4:-$META}
  key "$1" 0 "$_c" 1; key "$1" 10000 "$_a" 1; key "$1" 20000 "$_m" 1
  key "$1" 300000 "$_m" 0; key "$1" 310000 "$_a" 0; key "$1" 320000 "$_c" 0
}

# ---------------------------------------------------------------- the watcher's fakes
stub=$work/stub; mkdir -p "$stub"
printf '#!/bin/sh\necho "sleep $*" >> "%s/sleep.log"\nexit 0\n' "$work" > "$stub/sleep"; chmod +x "$stub/sleep"
cat > "$work/fake-install-full.sh" <<EOF
#!/bin/sh
echo "\$*" >> "$work/inst.log"
mode=\$(cat "$work/inst.mode" 2>/dev/null)
case " \$* " in
  *" --execute "*)
    [ "\$mode" = execfail ] && { echo "write: something"; echo "check failed: x" >&2; exit 6; }
    echo "write: rootb_errcnt=2"; echo OMK_FULL_REBOOT_QUEUED; exit 0 ;;
esac
echo "=== omarkable full mode: switch (dry run: nothing below has been written)"
[ "\$mode" = refuse ] && { echo "BLOCKED: the stock OS started 30 s ago"; echo "REFUSED: fix every BLOCKED line above first."; exit 3; }
echo "would write: lpgpr rootb_errcnt=2"
echo "PLAN_ID=0123456789abcdef"
if [ "\$mode" = badphrase ]; then
  echo "To perform exactly this plan: x switch --execute --plan-id 0123456789abcdef --confirm \"ERASE root_b\""
else
  echo "To perform exactly this plan: x switch\${2:+ \$2 \$3} --execute --plan-id 0123456789abcdef --confirm \"BOOT root_b\""
fi
EOF
H=$work/home/root/omarkable
ltree() {   # a fake stock tablet for the watcher; $1 = uptime in seconds
  LS=$work/ls; rm -rf "$LS" "$H"; mkdir -p "$LS/etc" "$LS/proc" "$LS/run" "$LS/sys/power" "$LS/sys/class/backlight/rm_frontlight" "$H/full/launcher"
  : > "$LS/fake-launcher-tree"
  printf 'NAME="Codex Linux"\nIMG_VERSION="3.29.1.0"\n' > "$LS/etc/os-release"
  echo "${1:-3600}.25 100.00" > "$LS/proc/uptime"
  echo 800 > "$LS/sys/class/backlight/rm_frontlight/brightness"; echo 2047 > "$LS/sys/class/backlight/rm_frontlight/max_brightness"
  : > "$LS/sys/power/wake_lock"; : > "$LS/sys/power/wake_unlock"
  : > "$work/inst.log"; : > "$work/sleep.log"; rm -f "$work/inst.mode"
  EVF=$work/events.bin; : > "$EVF"
}
watch_run() {   # out: run the watcher over $EVF
  PATH="$stub:$DEV_PATH" OMK_HOME=$H OMK_LAUNCHER_SYSROOT=$LS OMK_LAUNCHER_DEVICE=$EVF \
    OMK_LAUNCHER_INSTALLER=$work/fake-install-full.sh "$DEV_SH" "$launcher" run > "$1" 2>&1
}
calls() { grep -c . "$work/inst.log" 2>/dev/null || true; }

# L1: the chord twice within 5 s runs the dry run, then exactly its plan with plan id and phrase
ltree; { chord 1000; chord 1002; } > "$EVF"; watch_run "$work/l1"
check "L1 chord twice within 5 s: dry run, then that plan with its id and phrase" \
  '[ "$(calls)" = 2 ] && [ "$(sed -n 1p "$work/inst.log")" = "switch" ] && [ "$(sed -n 2p "$work/inst.log")" = "switch --execute --plan-id 0123456789abcdef --confirm BOOT root_b" ] && grep -q "restarts into omarkable" "$work/l1"' "$work/l1"
check "L1b feedback: one blink when armed, two when switching; front light level put back" \
  'grep -q "front light: 1 blink" "$work/l1" && grep -q "front light: 2 blink" "$work/l1" && [ "$(cat "$LS/sys/class/backlight/rm_frontlight/brightness")" = 800 ]' "$work/l1"
check "L1c a wake lock with a timeout is held while the switch runs" \
  'grep -qx "omarkable-launcher 300000000000" "$LS/sys/power/wake_lock"'
check "L1d no wait when the reMarkable OS has run for over 2 minutes (only the blinks' short naps)" '! grep -qv "^sleep 0.3$" "$work/sleep.log"' "$work/sleep.log"

# L2: one chord only arms
ltree; chord 1000 > "$EVF"; watch_run "$work/l2"
check "L2 one chord arms and changes nothing" '[ "$(calls)" = 0 ] && grep -q "hold it once more" "$work/l2"' "$work/l2"

# L3: two chords 6 s apart: each only arms
ltree; { chord 1000; chord 1006; } > "$EVF"; watch_run "$work/l3"
check "L3 two chords 6 s apart do nothing" '[ "$(calls)" = 0 ] && [ "$(grep -c "hold it once more" "$work/l3")" = 2 ]' "$work/l3"

# L4: Ctrl + Alt without the reMarkable key, twice
ltree; { key 1000 0 $CTRL 1; key 1000 0 $ALT 1; key 1000 1 $ALT 0; key 1000 1 $CTRL 0; key 1001 0 $CTRL 1; key 1001 0 $ALT 1; key 1001 1 $ALT 0; key 1001 1 $CTRL 0; } > "$EVF"
watch_run "$work/l4"
check "L4 two of the three keys do nothing" '[ "$(calls)" = 0 ] && ! grep -q "chord seen" "$work/l4"' "$work/l4"

# L5: ordinary typing
ltree; { key 1000 0 $KEY_O 1; key 1000 1 $KEY_O 0; key 1000 2 $KEY_A 1; key 1000 3 $KEY_A 0; key 1000 4 $META 1; key 1000 5 $META 0; } > "$EVF"
watch_run "$work/l5"
check "L5 typing does nothing" '[ "$(calls)" = 0 ] && ! grep -q "chord seen" "$work/l5"' "$work/l5"

# L6: one chord held with key repeats counts once
ltree; { key 1000 0 $CTRL 1; key 1000 1 $ALT 1; key 1000 2 $META 1; key 1000 500000 $META 2; key 1001 0 $META 2; key 1001 30000 $ALT 2; key 1002 0 $META 0; key 1002 1 $ALT 0; key 1002 2 $CTRL 0; } > "$EVF"
watch_run "$work/l6"
check "L6 a held chord with key repeats counts once" '[ "$(calls)" = 0 ] && [ "$(grep -c "hold it once more" "$work/l6")" = 1 ]' "$work/l6"

# L7: the right Alt works as well (either Alt)
ltree; { chord 1000 $CTRL $RALT $META; chord 1001 $CTRL $RALT $META; } > "$EVF"; watch_run "$work/l7"
check "L7 either Alt key" '[ "$(calls)" = 2 ]' "$work/l7"

# L8: the installer refuses: no execute, four blinks
ltree; echo refuse > "$work/inst.mode"; { chord 1000; chord 1001; } > "$EVF"; watch_run "$work/l8"
check "L8 a refused dry run performs nothing and blinks four times" \
  '[ "$(calls)" = 1 ] && grep -q "refused: install-full.sh switch did not offer a plan" "$work/l8" && grep -q "front light: 4 blink" "$work/l8" && grep -q "BLOCKED: the stock OS started" "$work/l8"' "$work/l8"

# L9: a plan whose phrase is not BOOT root_X is never performed
ltree; echo badphrase > "$work/inst.mode"; { chord 1000; chord 1001; } > "$EVF"; watch_run "$work/l9"
check "L9 only a BOOT root_a/root_b phrase is passed on" '[ "$(calls)" = 1 ] && grep -q "refused" "$work/l9"' "$work/l9"

# L10: the switch fails: refused, four blinks
ltree; echo execfail > "$work/inst.mode"; { chord 1000; chord 1001; } > "$EVF"; watch_run "$work/l10"
check "L10 a failed switch is reported, with four blinks" \
  '[ "$(calls)" = 2 ] && grep -q "refused: the switch did not complete" "$work/l10" && grep -q "front light: 4 blink" "$work/l10" && grep -q "switch: check failed" "$work/l10"' "$work/l10"

# L11: right after a stock start it waits for the 2 minutes switch needs, then switches
ltree 100; { chord 1000; chord 1001; } > "$EVF"; watch_run "$work/l11"
check "L11 waits until the reMarkable OS has run for 125 s" \
  'grep -qx "sleep 25" "$work/sleep.log" && [ "$(calls)" = 2 ]' "$work/l11"

# L12: the automatic-update decision recorded at install goes to both switch calls
ltree; echo "auto_update=off" > "$H/full/launcher/launcher.env"; { chord 1000; chord 1001; } > "$EVF"; watch_run "$work/l12"
check "L12 the recorded --auto-update off reaches the dry run and the switch" \
  '[ "$(sed -n 1p "$work/inst.log")" = "switch --auto-update off" ] && [ "$(sed -n 2p "$work/inst.log")" = "switch --auto-update off --execute --plan-id 0123456789abcdef --confirm BOOT root_b" ]' "$work/inst.log"

# L13: after a switch has started, more chords do nothing
ltree; { chord 1000; chord 1001; chord 1002; chord 1003; } > "$EVF"; watch_run "$work/l13"
check "L13 one switch per run" '[ "$(calls)" = 2 ]' "$work/l13"

# L14: not the reMarkable OS: it does not watch at all
ltree; printf 'NAME="omarkable"\nID=omarkable\n' > "$LS/etc/os-release"; { chord 1000; chord 1001; } > "$EVF"; watch_run "$work/l14"
check "L14 does nothing outside the reMarkable OS" '[ "$(calls)" = 0 ] && grep -q "not the reMarkable OS" "$work/l14"' "$work/l14"

# L16: the device-test helper writes events the watcher reads as the chord (same byte layout)
ltree; PATH="$stub:$DEV_PATH" OMK_INJECT_DEVICE=$EVF "$DEV_SH" "$here/inject-chord.sh" 1 2 > "$work/l16a" 2>&1
watch_run "$work/l16"
check "L16 inject-chord.sh writes whole events the watcher reads as two chords" \
  '[ "$(($(wc -c < "$EVF")))" = $((2 * 12 * 24)) ] && [ "$(calls)" = 2 ]' "$work/l16"

# L15: the sysroot hook needs a fake tree
ltree; rm "$LS/fake-launcher-tree"; PATH=$DEV_PATH OMK_LAUNCHER_SYSROOT=$LS "$DEV_SH" "$launcher" status > "$work/l15" 2>&1; rc=$?
check "L15 the test hook refuses a tree without its marker" '[ "$rc" = 2 ]' "$work/l15"

# ---------------------------------------------------------------- install-full.sh launcher ...
bin=$work/bin; mkdir -p "$bin"; slog=$work/systemctl.log
cat > "$bin/systemctl" <<EOF
#!/bin/sh
echo "systemctl \$*" >> "$slog"
case \$1 in
  is-active) if [ -f "\$OMK_FULL_SYSROOT/run/fake-started" ] && [ ! -f "\$OMK_FULL_SYSROOT/fake-unit-fails" ]; then echo active; exit 0; fi
             [ -f "\$OMK_FULL_SYSROOT/fake-unit-fails" ] && { echo failed; exit 3; }; echo inactive; exit 3 ;;
  daemon-reload) exit 0 ;;
  restart|start) [ -f "\$OMK_FULL_SYSROOT/run/systemd/system/\$2" ] || exit 5; : > "\$OMK_FULL_SYSROOT/run/fake-started"; exit 0 ;;
  stop) rm -f "\$OMK_FULL_SYSROOT/run/fake-started"; exit 0 ;;
esac
exit 99
EOF
cat > "$bin/mmc" <<'EOF'
#!/bin/sh
[ "$1 $2" = "extcsd read" ] && { echo "Boot configuration bytes [PARTITION_CONFIG: $(cat "$OMK_FULL_SYSROOT/fake-partition-config")]"; exit 0; }
exit 99
EOF
if ! command -v sha256sum >/dev/null 2>&1; then printf '#!/bin/sh\nexec shasum -a 256 "$@"\n' > "$bin/sha256sum"; fi
# A fake mount/umount for the stock root (launcher install --persist): a bind mount becomes a
# symlink plus its line in the fake mountinfo, the filesystem's read-only state is the tree's write
# bits (so a write outside the read-write window really fails) plus the super options of its
# mountinfo lines, and each mount's own flag is its per-mount options field. It refuses any path
# outside the fake tree, so a test can never mount anything for real.
mlog=$work/mount.log
cat > "$bin/mount" <<EOF
#!/bin/sh
echo "mount \$*" >> "$mlog"
[ "\$1" = -o ] || exit 99
o=\$2; shift 2
case \$# in 1) src=; dst=\$1 ;; 2) src=\$1; dst=\$2 ;; *) exit 99 ;; esac
case \$dst in "\$OMK_FULL_SYSROOT"/run/*) ;; *) echo "fake mount: refusing \$dst" >&2; exit 98 ;; esac
[ -f "\$OMK_FULL_SYSROOT/fake-mount-fails" ] && grep -qx "\$o" "\$OMK_FULL_SYSROOT/fake-mount-fails" && { echo "mount: \$dst: busy" >&2; exit 32; }
# a removed file the /etc overlay still pins keeps a read-only remount busy until the dentry cache is dropped
[ "\$o" = remount,ro ] && [ -f "\$OMK_FULL_SYSROOT/fake-overlay-pins" ] && ! grep -qx 2 "\$OMK_FULL_SYSROOT/proc/sys/vm/drop_caches" 2>/dev/null && { echo "mount: \$dst: mount point is busy." >&2; exit 32; }
mi=\$OMK_FULL_SYSROOT/proc/self/mountinfo
mi_set() {   # field (6: one mount's own flag, 0: the filesystem's) value [mount point]
  awk -v f="\$1" -v v="\$2" -v m="\${3:-}" '{ if (f == 6 && \$5 == m) sub(/^r[ow]/, v, \$6); if (f == 0) sub(/^r[ow]/, v, \$NF); print }' "\$mi" > "\$mi.new" && mv "\$mi.new" "\$mi"
}
case \$o in
  bind) [ "\$src" = "\$OMK_FULL_SYSROOT/fake-stock-root" ] || { echo "fake mount: refusing bind of \$src" >&2; exit 98; }
        [ -d "\$dst" ] && [ ! -L "\$dst" ] && rmdir "\$dst" && /bin/ln -s "\$src" "\$dst" || exit 32
        so=\$(awk '\$5 == "/" { print \$NF; exit }' "\$mi"); echo "99 22 179:2 / \$dst ro,relatime shared:1 - ext4 /dev/root \$so" >> "\$mi" ;;
  remount,rw) [ -L "\$dst" ] || exit 32; chmod -R u+w "\$(readlink "\$dst")"; mi_set 6 rw "\$dst"; mi_set 0 rw
        if [ -f "\$OMK_FULL_SYSROOT/fake-mount-root-too" ]; then mi_set 6 rw /; fi ;;
  remount,ro) [ -L "\$dst" ] || exit 32; chmod -R a-w "\$(readlink "\$dst")"; mi_set 6 ro "\$dst"; mi_set 0 ro
        if [ -f "\$OMK_FULL_SYSROOT/fake-mount-root-too" ]; then mi_set 6 ro /; fi ;;
  remount,bind,ro) [ -L "\$dst" ] || exit 32; mi_set 6 ro "\$dst" ;;
  remount,bind,rw) [ -L "\$dst" ] || exit 32; mi_set 6 rw "\$dst" ;;
  *) exit 99 ;;
esac
EOF
cat > "$bin/umount" <<EOF
#!/bin/sh
echo "umount \$*" >> "$mlog"
case \$1 in "\$OMK_FULL_SYSROOT"/run/*) ;; *) exit 98 ;; esac
[ -L "\$1" ] && rm "\$1" && mkdir "\$1" || exit 32
mi=\$OMK_FULL_SYSROOT/proc/self/mountinfo
awk -v m="\$1" '\$5 != m' "\$mi" > "\$mi.new" && mv "\$mi.new" "\$mi"
EOF
chmod +x "$bin"/* "$stub"/*

stree() {   # a fake stock tablet running root_a with omarkable installed on root_b
  R=$work/sys; [ -d "$R" ] && chmod -R u+w "$R"; rm -rf "$R" "$H"; mkdir -p "$R/proc/device-tree" "$R/proc/self" "$R/etc" "$R/run" "$R/dev" \
    "$R/sys/devices/platform/lpgpr" "$R/sys/class/block/mmcblk0/device" "$R/home/root/.config/remarkable"
  printf 'reMarkable Ferrari\000' > "$R/proc/device-tree/model"
  printf 'NAME="Codex Linux"\nIMG_VERSION="3.29.1.0"\n' > "$R/etc/os-release"
  echo "console=ttymxc1,115200 root=/dev/mmcblk0p2 rootwait=5 quiet ro rootfstype=ext4 panic=2" > "$R/proc/cmdline"
  printf '22 1 179:2 / / ro,relatime shared:1 - ext4 /dev/root ro\n' > "$R/proc/self/mountinfo"
  printf 'Filename Type Size Used Priority\n' > "$R/proc/swaps"
  echo 0x08 > "$R/fake-partition-config"; echo 1 > "$R/sys/class/block/mmcblk0/device/boot_part"
  for k in roota_errcnt rootb_errcnt swu_status swu_applied; do echo 0 > "$R/sys/devices/platform/lpgpr/$k"; done
  echo a > "$R/sys/devices/platform/lpgpr/root_part"
  for n in 2 3; do
    d=$R/sys/class/block/mmcblk0p$n; mkdir -p "$d/holders"; echo "179:$n" > "$d/dev"; echo 8388608 > "$d/size"; echo "179:$n" > "$R/dev/mmcblk0p$n.majmin"
    [ $n = 2 ] && echo PARTNAME=root_a > "$d/uevent" || echo PARTNAME=root_b > "$d/uevent"
  done
  printf '[General]\nAutoUpdate=false\n' > "$R/home/root/.config/remarkable/xochitl.conf"
  # the running stock root itself as the bind mount sees it (no /etc overlay), read-only
  FR=$R/fake-stock-root; mkdir -p "$FR/etc/systemd/system/multi-user.target.wants" "$FR/usr/bin" "$FR/boot"
  printf 'NAME="Codex Linux"\nIMG_VERSION="3.29.1.0"\n' > "$FR/etc/os-release"
  printf '[Unit]\nDescription=xochitl\n' > "$FR/etc/systemd/system/xochitl.service"
  ln -s /etc/systemd/system/xochitl.service "$FR/etc/systemd/system/multi-user.target.wants/xochitl.service"
  echo stock-kernel > "$FR/boot/fitImage"; echo bin > "$FR/usr/bin/xochitl"
  chmod -R a-w "$FR"
  mkdir -p "$R/fake-bin"; cp "$bin/mount" "$bin/umount" "$R/fake-bin/"
  : > "$mlog"
  mkdir -p "$H/full/state" "$H/payload/full"
  echo "target_slot=b" > "$H/full/state/installed-root_b.env"
  # the payload as the host installer pushes it: this full/ directory
  cp -R "$full/install-full.sh" "$full/lib" "$full/stock-launcher" "$H/payload/full/"
  : > "$slog"
}
lrun() {   # out args...: install-full.sh launcher ARGS from the fake payload
  _o=$1; shift
  PATH="$bin:$DEV_PATH" OMK_FULL_SYSROOT=$R OMK_HOME=$H OMK_MMC=mmc "$DEV_SH" "$H/payload/full/install-full.sh" launcher "$@" > "$_o" 2>&1
}
writes() { grep -v -e 'is-active' "$slog" 2>/dev/null | grep -c . || true; }

# I1: the dispatch (old install-full.sh: "unknown argument: launcher")
stree; lrun "$work/i1" status; rc=$?
check "I1 install-full.sh launcher status reaches the launcher (read-only)" '[ "$rc" = 0 ] && grep -qx "side=stock" "$work/i1" && grep -q "launcher=not installed" "$work/i1" && [ "$(writes)" = 0 ]' "$work/i1"

# I2: the install plan writes nothing
stree; lrun "$work/i2" install; rc=$?
check "I2 install dry run: plan, PLAN_ID, the phrase, nothing written" \
  '[ "$rc" = 0 ] && grep -q "^PLAN_ID=" "$work/i2" && grep -q -- "--confirm \"LAUNCHER root_b\"" "$work/i2" && grep -q "would write: put the runtime unit" "$work/i2" && [ ! -e "$H/full/launcher" ] && [ ! -e "$R/run/systemd" ] && [ "$(writes)" = 0 ]' "$work/i2"
id=$(sed -n 's/^PLAN_ID=//p' "$work/i2")

# I3: wrong plan id, wrong phrase
lrun "$work/i3a" install --execute --plan-id 0000000000000000 --confirm "LAUNCHER root_b" < /dev/null; rc1=$?
lrun "$work/i3b" install --execute --plan-id "$id" --confirm "BOOT root_b" < /dev/null; rc2=$?
check "I3 a wrong plan id (4) or phrase (5) writes nothing" '[ "$rc1" = 4 ] && [ "$rc2" = 5 ] && [ ! -e "$H/full/launcher" ] && [ "$(writes)" = 0 ]' "$work/i3b"

# I4: the real install: files read back, runtime unit, started, active
snap() { find "$R" -type f ! -path "$R/run/*" -exec cksum {} + | sort; }
snap > "$work/snap-before"
lrun "$work/i4" install --execute --plan-id "$id" --confirm "LAUNCHER root_b" < /dev/null; rc=$?
check "I4 install puts the launcher and the runtime unit in place and starts it" \
  '[ "$rc" = 0 ] && grep -q OMK_LAUNCHER_INSTALLED "$work/i4" && cmp -s "$sl/omarkable-stock-launcher" "$H/full/launcher/omarkable-stock-launcher" && cmp -s "$sl/omarkable-stock-launcher.service" "$R/run/systemd/system/omarkable-stock-launcher.service" && grep -q "systemctl daemon-reload" "$slog" && grep -q "systemctl restart omarkable-stock-launcher.service" "$slog" && [ -x "$H/full/launcher/omarkable-stock-launcher" ] && [ ! -e "$R/run/omarkable-full.lock" ]' "$work/i4"
snap > "$work/snap-after"; diff "$work/snap-before" "$work/snap-after" > "$work/i4b"
check "I4b nothing is written outside the omarkable folder and /run" '! grep -q . "$work/i4b"' "$work/i4b"
lrun "$work/i4c" status
check "I4c status shows it installed and active" 'grep -q "unit_state=active" "$work/i4c" && grep -q "runtime_unit=$R/run/systemd/system" "$work/i4c"' "$work/i4c"

# I5: remove
lrun "$work/i5" remove; rc=$?; rid=$(sed -n 's/^PLAN_ID=//p' "$work/i5")
lrun "$work/i5b" remove --execute --plan-id "$rid" --confirm "REMOVE LAUNCHER" < /dev/null; rc2=$?
check "I5 remove: plan, then unit, files and process gone" \
  '[ "$rc" = 0 ] && [ "$rc2" = 0 ] && grep -q OMK_LAUNCHER_REMOVED "$work/i5b" && [ ! -e "$R/run/systemd/system/omarkable-stock-launcher.service" ] && [ ! -e "$H/full/launcher" ] && grep -q "systemctl stop omarkable-stock-launcher.service" "$slog"' "$work/i5b"
lrun "$work/i5c" remove; rc=$?
check "I5c remove with nothing installed: NOTHING_TO_DO" '[ "$rc" = 0 ] && grep -q NOTHING_TO_DO "$work/i5c"' "$work/i5c"

# I6: a unit that does not stay up: the install is taken back
stree; : > "$R/fake-unit-fails"; lrun "$work/i6a" install; id=$(sed -n 's/^PLAN_ID=//p' "$work/i6a")
lrun "$work/i6" install --execute --plan-id "$id" --confirm "LAUNCHER root_b" < /dev/null; rc=$?
check "I6 a launcher that does not run is taken back (exit 6)" \
  '[ "$rc" = 6 ] && [ ! -e "$R/run/systemd/system/omarkable-stock-launcher.service" ] && [ ! -e "$H/full/launcher" ] && [ ! -e "$R/run/omarkable-full.lock" ]' "$work/i6"

# I7: refusals
stree; rm "$H/full/state/installed-root_b.env"; lrun "$work/i7a" install; rc1=$?
stree; printf 'NAME="omarkable"\nID=omarkable\n' > "$R/etc/os-release"; lrun "$work/i7b" install; rc2=$?
stree; printf '[General]\n' > "$R/home/root/.config/remarkable/xochitl.conf"; lrun "$work/i7c" install; rc3=$?
check "I7 refused without omarkable installed, in full mode, and with automatic updates on and no decision" \
  '[ "$rc1" = 3 ] && grep -q "not installed on root_b" "$work/i7a" && [ "$rc2" = 3 ] && grep -q "reMarkable side" "$work/i7b" && [ "$rc3" = 3 ] && grep -q "auto-update off" "$work/i7c" && [ "$(writes)" = 0 ]' "$work/i7c"

# I8: with automatic updates on, --auto-update off is recorded for the launcher's switches
lrun "$work/i8a" install --auto-update off; rc=$?; id=$(sed -n 's/^PLAN_ID=//p' "$work/i8a")
lrun "$work/i8" install --auto-update off --execute --plan-id "$id" --confirm "LAUNCHER root_b" < /dev/null; rc2=$?
check "I8 --auto-update off goes into launcher.env" '[ "$rc" = 0 ] && [ "$rc2" = 0 ] && grep -qx "auto_update=off" "$H/full/launcher/launcher.env"' "$work/i8"

# I9: the slot's flat copy of install-full.sh has no launcher
fl=$work/flat; mkdir -p "$fl"; cp "$full/install-full.sh" "$fl/"; cp "$full/lib/omk-slot.sh" "$fl/"
PATH="$bin:$DEV_PATH" OMK_FULL_SYSROOT=$R OMK_HOME=$H "$DEV_SH" "$fl/install-full.sh" launcher status > "$work/i9" 2>&1; rc=$?
check "I9 the slot copy of install-full.sh points to the reMarkable side" '[ "$rc" = 2 ] && grep -q "from the payload on the reMarkable side" "$work/i9"' "$work/i9"

# ---------------------------------------------------------------- the startup unit on root_a (--persist)
rsnap() {   # the fake stock root: every path, links with their target, files with their checksum
  (cd "$FR" && find . | sort | while IFS= read -r p; do
    if [ -L "$p" ]; then echo "$p -> $(readlink "$p")"; elif [ -f "$p" ]; then echo "$p $(cksum < "$p")"; else echo "$p/"; fi
  done)
}
PU=etc/systemd/system/omarkable-stock-launcher.service
PL=etc/systemd/system/multi-user.target.wants/omarkable-stock-launcher.service
RMNT_T=$R/run/omarkable-full/stock-root
root_ro() { grep -qx '22 1 179:2 / / ro,relatime shared:1 - ext4 /dev/root ro' "$R/proc/self/mountinfo" && ! grep -q stock-root "$R/proc/self/mountinfo" && [ ! -w "$FR/etc/systemd/system" ]; }
remounts_rw() { grep -c 'remount,rw' "$mlog" 2>/dev/null || true; }

# P1: the plan names root_a, the two paths and its own phrase; it mounts nothing read-write
stree; rsnap > "$work/rs-before"; lrun "$work/p1" install --persist; rc=$?
check "P1 install --persist dry run: root_a's two paths in the plan, phrase STARTUP root_a, nothing written" \
  '[ "$rc" = 0 ] && grep -q "startup_unit=absent" "$work/p1" && grep -q "would write: .*$PU" "$work/p1" && grep -q -- "--confirm \"STARTUP root_a\"" "$work/p1" && [ "$(remounts_rw)" = 0 ] && [ "$(rsnap)" = "$(cat "$work/rs-before")" ] && [ ! -L "$RMNT_T" ] && [ ! -e "$H/full/launcher" ] && [ "$(writes)" = 0 ]' "$work/p1"
pid=$(sed -n 's/^PLAN_ID=//p' "$work/p1")
lrun "$work/p1b" install --persist --execute --plan-id "$pid" --confirm "LAUNCHER root_b" < /dev/null; rc=$?
check "P1b the runtime phrase does not perform a plan that writes root_a (exit 5)" '[ "$rc" = 5 ] && [ "$(remounts_rw)" = 0 ] && [ "$(rsnap)" = "$(cat "$work/rs-before")" ]' "$work/p1b"

# P2: the real install: exactly the unit and its wants link on root_a, read back, root_a read-only again
lrun "$work/p2" install --persist --execute --plan-id "$pid" --confirm "STARTUP root_a" < /dev/null; rc=$?
rsnap > "$work/rs-after"
diff "$work/rs-before" "$work/rs-after" | sed -n 's/^[<>] //p' | sort > "$work/p2-diff"
printf '%s\n' "./$PL -> /etc/systemd/system/omarkable-stock-launcher.service" "./$PU $(cksum < "$sl/omarkable-stock-launcher.service")" | sort > "$work/p2-want"
check "P2 install --persist writes exactly the unit file and its wants link on root_a" \
  '[ "$rc" = 0 ] && grep -q OMK_LAUNCHER_INSTALLED "$work/p2" && cmp -s "$work/p2-diff" "$work/p2-want"' "$work/p2"
check "P2b root_a is read-only again, the second mount is gone, / itself was never remounted" \
  'root_ro && [ ! -L "$RMNT_T" ] && [ "$(remounts_rw)" = 1 ] && ! grep -q "remount,[a-z,]* /\$" "$mlog" && ! grep -q "remount.* $R\$" "$mlog" && [ ! -e "$R/run/omarkable-full.lock" ]' "$mlog"
check "P2c the order: read-write, the writes, read-only, then the check of what changed" \
  'awk "/^write: remount/ {a=NR} /^write: put the startup unit/ {b=NR} /^write: link/ {c=NR} /^write: sync, remount/ {d=NR} END {exit !(a && a<b && b<c && c<d)}" "$work/p2"' "$work/p2"
check "P2d the runtime unit runs as well (this session), and the decision about root_a is recorded" \
  'cmp -s "$sl/omarkable-stock-launcher.service" "$R/run/systemd/system/omarkable-stock-launcher.service" && grep -qx "wants_dir_before=present" "$H/full/launcher/startup.env"' "$work/p2"
lrun "$work/p3" status
check "P3 status says the startup unit is on root_a and matches the payload" 'grep -q "^startup_unit=present" "$work/p3" && grep -q "matches the payload" "$work/p3"' "$work/p3"

# P4: a second install --persist leaves root_a alone (already in place)
: > "$mlog"; lrun "$work/p4a" install --persist; pid=$(sed -n 's/^PLAN_ID=//p' "$work/p4a")
lrun "$work/p4" install --persist --execute --plan-id "$pid" --confirm "STARTUP root_a" < /dev/null; rc=$?
check "P4 install --persist again: nothing written to root_a (already in place)" \
  '[ "$rc" = 0 ] && grep -q "startup_unit=present" "$work/p4a" && [ "$(remounts_rw)" = 0 ] && [ "$(rsnap)" = "$(cat "$work/rs-after")" ]' "$work/p4"

# P5: remove takes both paths off root_a: root_a reads back as before the install
: > "$mlog"; lrun "$work/p5a" remove; rid=$(sed -n 's/^PLAN_ID=//p' "$work/p5a")
lrun "$work/p5" remove --execute --plan-id "$rid" --confirm "REMOVE LAUNCHER" < /dev/null; rc=$?
check "P5 remove: the plan lists root_a, and root_a reads back exactly as before the install, read-only" \
  '[ "$rc" = 0 ] && grep -q "would write: .*root_a" "$work/p5a" && grep -q OMK_LAUNCHER_REMOVED "$work/p5" && [ "$(rsnap)" = "$(cat "$work/rs-before")" ] && root_ro && [ ! -L "$RMNT_T" ] && [ ! -e "$H/full/launcher" ] && [ "$(remounts_rw)" = 1 ]' "$work/p5"
lrun "$work/p5c" remove; rc=$?
check "P5c remove again: NOTHING_TO_DO" '[ "$rc" = 0 ] && grep -q NOTHING_TO_DO "$work/p5c"' "$work/p5c"

# P5b: as on the tablet, the /etc overlay pins the removed files: the remount read-only is busy until
# the kernel's dentry cache is dropped; remove does that and finishes
stree; lrun "$work/p5d" install --persist; pid=$(sed -n 's/^PLAN_ID=//p' "$work/p5d")
lrun "$work/p5e" install --persist --execute --plan-id "$pid" --confirm "STARTUP root_a" < /dev/null
mkdir -p "$R/proc/sys/vm"; : > "$R/proc/sys/vm/drop_caches"; : > "$R/fake-overlay-pins"
lrun "$work/p5f" remove; rid=$(sed -n 's/^PLAN_ID=//p' "$work/p5f")
lrun "$work/p5g" remove --execute --plan-id "$rid" --confirm "REMOVE LAUNCHER" < /dev/null; rc=$?
check "P5b remove when the overlay pins the removed files: dentry cache dropped, read-only again, done" \
  '[ "$rc" = 0 ] && grep -qx 2 "$R/proc/sys/vm/drop_caches" && grep -q OMK_LAUNCHER_REMOVED "$work/p5g" && [ "$(rsnap)" = "$(cat "$work/rs-before")" ] && root_ro' "$work/p5g"
check "P5b the busy first try is not shown when the retry succeeds (no raw mount error)" \
  '! grep -q "mount point is busy" "$work/p5g"' "$work/p5g"
check "P5b --execute shows its plan under a header that does not say dry run" \
  '! grep -q "(dry run: nothing below has been written)" "$work/p5g" && grep -q "checked again before it is performed" "$work/p5g"' "$work/p5g"
rm -f "$R/fake-overlay-pins"

# P6: a write inside the window fails: what was written is taken off root_a, read-only again, exit 6
stree; lrun "$work/p6a" install --persist; pid=$(sed -n 's/^PLAN_ID=//p' "$work/p6a")
printf '#!/bin/sh\necho "ln: failed" >&2\nexit 1\n' > "$work/ln-fails"; mkdir -p "$work/lnbin"; cp "$work/ln-fails" "$work/lnbin/ln"; chmod +x "$work/lnbin/ln"
PATH="$work/lnbin:$bin:$DEV_PATH" OMK_FULL_SYSROOT=$R OMK_HOME=$H OMK_MMC=mmc "$DEV_SH" "$H/payload/full/install-full.sh" launcher install --persist --execute --plan-id "$pid" --confirm "STARTUP root_a" > "$work/p6" 2>&1 < /dev/null; rc=$?
check "P6 a failed write on root_a: taken back, read-only again, the second mount gone, exit 6" \
  '[ "$rc" = 6 ] && [ "$(rsnap)" = "$(cat "$work/rs-before")" ] && root_ro && [ ! -L "$RMNT_T" ] && [ ! -e "$R/run/systemd/system/omarkable-stock-launcher.service" ] && [ ! -e "$H/full/launcher" ] && [ ! -e "$R/run/omarkable-full.lock" ]' "$work/p6"

# P7: remount read-only refused (busy): the install reports it (exit 6) after taking its files back
stree; lrun "$work/p7a" install --persist; pid=$(sed -n 's/^PLAN_ID=//p' "$work/p7a")
echo "remount,ro" > "$R/fake-mount-fails"
lrun "$work/p7" install --persist --execute --plan-id "$pid" --confirm "STARTUP root_a" < /dev/null; rc=$?
check "P7 root_a cannot be made read-only again: exit 6 and the reason, never a silent success" \
  '[ "$rc" = 6 ] && grep -q "read-only" "$work/p7" && ! grep -q OMK_LAUNCHER_INSTALLED "$work/p7"' "$work/p7"
rm -f "$R/fake-mount-fails"

# P10: a mount command that made / itself writable as well: nothing is written, read-only again, exit 6
stree; lrun "$work/p10a" install --persist; pid=$(sed -n 's/^PLAN_ID=//p' "$work/p10a")
: > "$R/fake-mount-root-too"
lrun "$work/p10" install --persist --execute --plan-id "$pid" --confirm "STARTUP root_a" < /dev/null; rc=$?
check "P10 / writable during the window is refused before any write: exit 6, root_a as before, read-only" \
  '[ "$rc" = 6 ] && grep -q "expected / ro" "$work/p10" && [ "$(rsnap)" = "$(cat "$work/rs-before")" ] && root_ro && ! grep -q "^write: put the startup unit" "$work/p10"' "$work/p10"
rm -f "$R/fake-mount-root-too"

# P8: the uninstaller takes the startup unit off root_a first, before anything is copied from it
stree; lrun "$work/p8a" install --persist; pid=$(sed -n 's/^PLAN_ID=//p' "$work/p8a")
lrun "$work/p8b" install --persist --execute --plan-id "$pid" --confirm "STARTUP root_a" < /dev/null
mkdir -p "$R/fake-mnt/mmcblk0p3/usr/lib/omarkable/full" "$R/fake-mnt/mmcblk0p3/etc"; printf 'ID=omarkable\n' > "$R/fake-mnt/mmcblk0p3/etc/os-release"
PATH="$bin:$DEV_PATH" OMK_FULL_SYSROOT=$R OMK_HOME=$H OMK_MMC=mmc "$DEV_SH" "$H/payload/full/install-full.sh" uninstall --from running > "$work/p8" 2>&1; rc=$?
check "P8 uninstall's plan removes the startup unit from root_a before it copies root_a" \
  '[ "$rc" = 0 ] && grep -q "launcher_startup_unit=present" "$work/p8" && awk "/^would write: remove the reMarkable-side launcher/ {a=NR} /^would write: copy the running reMarkable slot/ {b=NR} END {exit !(a && b && a<b)}" "$work/p8"' "$work/p8"
# P9: the uninstaller's removal step itself, as install-full.sh runs it (holding the full-mode lock)
: > "$R/run/omarkable-full.lock"; : > "$mlog"
PATH="$bin:$DEV_PATH" OMK_FULL_SYSROOT=$R OMK_HOME=$H OMK_LAUNCHER_CALLER=install-full "$DEV_SH" "$H/payload/full/stock-launcher/install-launcher.sh" _uninstall > "$work/p9" 2>&1; rc=$?
check "P9 uninstall's step: unit and link off root_a (read back as before), read-only, the runtime unit stopped" \
  '[ "$rc" = 0 ] && [ "$(rsnap)" = "$(cat "$work/rs-before")" ] && root_ro && [ ! -e "$R/run/systemd/system/omarkable-stock-launcher.service" ] && grep -q "systemctl stop omarkable-stock-launcher.service" "$slog"' "$work/p9"
rm -f "$R/run/omarkable-full.lock"
PATH="$bin:$DEV_PATH" OMK_FULL_SYSROOT=$R OMK_HOME=$H OMK_LAUNCHER_CALLER=install-full "$DEV_SH" "$H/payload/full/stock-launcher/install-launcher.sh" _uninstall > "$work/p9b" 2>&1; rc=$?
check "P9b the step refuses to run on its own (no full-mode lock held)" '[ "$rc" = 2 ]' "$work/p9b"
mkdir -p "$R/fake-mnt/mmcblk0p3/boot"; printf 'NAME="Codex Linux"\n' > "$R/fake-mnt/mmcblk0p3/etc/os-release"; rm -rf "$R/fake-mnt/mmcblk0p3/usr"; echo k > "$R/fake-mnt/mmcblk0p3/boot/fitImage"
chmod -R u+w "$H/full"; rm -rf "$H/full"
PATH="$bin:$DEV_PATH" OMK_FULL_SYSROOT=$R OMK_HOME=$H OMK_MMC=mmc "$DEV_SH" "$H/payload/full/install-full.sh" uninstall > "$work/p9c" 2>&1; rc=$?
check "P9c uninstall with nothing else left still reports nothing to do once root_a is clean" '[ "$rc" = 0 ] && grep -q NOTHING_TO_DO "$work/p9c" && grep -q "launcher_startup_unit=absent" "$work/p9c"' "$work/p9c"

# P11-P13: a reMarkable update after the first install --persist (freshuser U1). The record of
# /etc/systemd/system was taken on 3.29.1.0; the update brings a root with other stock units
# (3.30 added timezone-sync.timer and dropped crashuploader); the launcher is put on the new root
# again. Uninstall's removal step then compared the new root with 3.29's list and failed (exit 6)
# on files of reMarkable's own image, in every first uninstall after an update.
rm_update() {   # the fake stock root becomes release $1 with another unit set, the startup unit gone
  chmod -R u+w "$FR"
  rm -f "$FR/$PU" "$FR/$PL"
  printf 'NAME="Codex Linux"\nIMG_VERSION="%s"\n' "$1" > "$FR/etc/os-release"
  printf 'NAME="Codex Linux"\nIMG_VERSION="%s"\n' "$1" > "$R/etc/os-release"
  rm -f "$FR/etc/systemd/system/multi-user.target.wants/crashuploader.service"
  mkdir -p "$FR/etc/systemd/system/timers.target.wants"
  printf '[Unit]\nDescription=timezone sync\n' > "$FR/etc/systemd/system/timezone-sync.timer"
  ln -s /etc/systemd/system/timezone-sync.timer "$FR/etc/systemd/system/timers.target.wants/timezone-sync.timer"
  chmod -R a-w "$FR"
}
persist_install() {   # out: launcher install --persist, plan then execute
  lrun "$1a" install --persist; _pid=$(sed -n 's/^PLAN_ID=//p' "$1a")
  lrun "$1" install --persist --execute --plan-id "$_pid" --confirm "STARTUP root_a" < /dev/null
}
un_step() {   # out: uninstall's removal step, as install-full.sh runs it (holding the full-mode lock)
  : > "$R/run/omarkable-full.lock"
  PATH="$bin:$DEV_PATH" OMK_FULL_SYSROOT=$R OMK_HOME=$H OMK_LAUNCHER_CALLER=install-full "$DEV_SH" "$H/payload/full/stock-launcher/install-launcher.sh" _uninstall > "$1" 2>&1; _rc=$?
  rm -f "$R/run/omarkable-full.lock"; return $_rc
}
stree; chmod -R u+w "$FR"; printf '[Unit]\n' > "$FR/etc/systemd/system/crashuploader.service"
ln -s /etc/systemd/system/crashuploader.service "$FR/etc/systemd/system/multi-user.target.wants/crashuploader.service"; chmod -R a-w "$FR"
persist_install "$work/p11"
rm_update 3.30.0.121; rsnap > "$work/rs-330"
persist_install "$work/p11b"; rc=$?
check "P11 install --persist on the updated root records that root's own unit set (slot and release)" \
  '[ "$rc" = 0 ] && grep -qx "root=root_a 3.30.0.121" "$H/full/launcher/startup.env" && grep -q "timezone-sync.timer" "$H/full/launcher/startup-before.list" && ! grep -q "wants/crashuploader" "$H/full/launcher/startup-before.list"' "$work/p11b"
un_step "$work/p11c"; rc=$?
check "P11b uninstall's step after a reMarkable update: passes, the updated root reads back as before the launcher, read-only" \
  '[ "$rc" = 0 ] && grep -q OMK_LAUNCHER_STARTUP_REMOVED "$work/p11c" && [ "$(rsnap)" = "$(cat "$work/rs-330")" ] && root_ro && [ ! -L "$RMNT_T" ]' "$work/p11c"

# P12: a record written by an older payload (no root= line, taken on 3.29) and the startup unit put on
# the updated root by that payload (it kept the old record): the tablet of freshuser run 1. The step
# checks the launcher's own paths and passes; the stock files of the new release do not matter.
stree; persist_install "$work/p12"; rm_update 3.30.0.121; rsnap > "$work/rs-330b"
chmod -R u+w "$FR"; cp "$sl/omarkable-stock-launcher.service" "$FR/$PU"; ln -s /etc/systemd/system/omarkable-stock-launcher.service "$FR/$PL"; chmod -R a-w "$FR"
sed -i.bak '/^root=/d' "$H/full/launcher/startup.env"; rm -f "$H/full/launcher/startup.env.bak"
un_step "$work/p12b"; rc=$?
check "P12 an older record (another release, no root= line): the step passes, the launcher's paths are gone, the rest untouched" \
  '[ "$rc" = 0 ] && grep -q OMK_LAUNCHER_STARTUP_REMOVED "$work/p12b" && [ "$(rsnap)" = "$(cat "$work/rs-330b")" ] && root_ro && grep -q "only the launcher" "$work/p12b"' "$work/p12b"
# P12b-P12d (freshuser2 F3): the note says what is known. A record without root= says only that (it was the
# same 3.30 root_b on the tablet, with no update, and the note claimed one); a record of another release
# says a reMarkable update since; one of the same release on the other slot says so.
check "P12b a record without root= says so and claims no reMarkable update" \
  'grep -q "has no root= line (an older omarkable wrote it), so it is not compared with root_a 3.30.0.121" "$work/p12b" && ! grep -q "update since" "$work/p12b"' "$work/p12b"
p12_rec() {   # out root-line: the startup unit back on root_a, the record naming that root
  chmod -R u+w "$FR"; cp "$sl/omarkable-stock-launcher.service" "$FR/$PU"; ln -sf /etc/systemd/system/omarkable-stock-launcher.service "$FR/$PL"; chmod -R a-w "$FR"
  printf 'root=%s\n' "$2" >> "$H/full/launcher/startup.env"
  un_step "$1"
}
stree; persist_install "$work/p12c0"; rm_update 3.30.0.121; sed -i.bak '/^root=/d' "$H/full/launcher/startup.env"; rm -f "$H/full/launcher/startup.env.bak"
p12_rec "$work/p12c" "root_a 3.29.1.0"; rc=$?
check "P12c a record of another release: the note says a reMarkable update since" \
  '[ "$rc" = 0 ] && grep -q "was taken on root_a 3.29.1.0, this is root_a 3.30.0.121 (a reMarkable update since)" "$work/p12c"' "$work/p12c"
stree; persist_install "$work/p12d0"; rm_update 3.30.0.121; sed -i.bak '/^root=/d' "$H/full/launcher/startup.env"; rm -f "$H/full/launcher/startup.env.bak"
p12_rec "$work/p12d" "root_b 3.30.0.121"; rc=$?
check "P12d a record of the same release on the other slot: the note says so, no update" \
  '[ "$rc" = 0 ] && grep -q "was taken on root_b 3.30.0.121, this is root_a 3.30.0.121 (the same release on the other slot)" "$work/p12d" && ! grep -q "update since" "$work/p12d"' "$work/p12d"

# P13: whatever the record, no omarkable file may stay in /etc/systemd/system: a leftover one fails the
# step (exit 6) and is named
stree; persist_install "$work/p13"; rm_update 3.30.0.121
chmod -R u+w "$FR"; cp "$sl/omarkable-stock-launcher.service" "$FR/$PU"; ln -s /etc/systemd/system/omarkable-stock-launcher.service "$FR/$PL"
printf '[Unit]\n' > "$FR/etc/systemd/system/omarkable-leftover.service"; chmod -R a-w "$FR"
un_step "$work/p13b"; rc=$?
check "P13 an omarkable unit left in /etc/systemd/system fails the step and is named (exit 6)" \
  '[ "$rc" = 6 ] && grep -q "omarkable-leftover.service" "$work/p13b" && root_ro' "$work/p13b"

# ---------------------------------------------------------------- static checks
u=$sl/omarkable-stock-launcher.service
check "S1 the unit runs the installed launcher and only if it exists" \
  'grep -qx "ExecStart=/bin/sh /home/root/omarkable/full/launcher/omarkable-stock-launcher run" "$u" && grep -qx "ConditionPathExists=/home/root/omarkable/full/launcher/omarkable-stock-launcher" "$u"'
check "S2 the unit cannot hold up or fail the stock start (no OnFailure, Requires, Before, RequiredBy, xochitl)" \
  '! grep -q -e "^OnFailure" -e "^Requires=" -e "^Before=" -e "^RequiredBy" -e "^Also=" -e xochitl "$u"'
check "S2b at a reMarkable start it is only wanted by multi-user.target, after /home is mounted" \
  '[ "$(grep -c "^WantedBy=" "$u")" = 1 ] && grep -qx "WantedBy=multi-user.target" "$u" && [ "$(sed -n "/^\[Install\]/,\$p" "$u" | grep -c "=")" = 1 ] && grep -qx "After=home.mount" "$u" && grep -qx "RequiresMountsFor=/home/root" "$u"'
check "S3 the paths the installer and the unit use agree" \
  'grep -q "LDIR=\$OMK_FULL_DIR/launcher" "$sl/install-launcher.sh" && grep -q "UNIT_NAME=omarkable-stock-launcher.service" "$sl/install-launcher.sh"'
for f in "$launcher" "$sl/install-launcher.sh" "$full/install-full.sh" "$here/inject-chord.sh"; do
  if sh -n "$f" 2>"$work/syn"; then ok "S4 sh -n $(basename "$f")"; else bad "S4 sh -n $(basename "$f")" "$work/syn"; fi
done
if command -v shellcheck >/dev/null 2>&1; then
  if shellcheck -S warning -s sh "$launcher" "$sl/install-launcher.sh" "$here/inject-chord.sh" "$0" > "$work/sc" 2>&1; then ok "S5 shellcheck"; else bad "S5 shellcheck" "$work/sc"; fi
fi

echo "$pass passed, $fail failed"
[ "$fail" = 0 ]

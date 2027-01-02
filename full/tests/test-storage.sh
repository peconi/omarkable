#!/bin/sh
# Offline tests for full mode's user data on the reMarkable's data partition: full/lib/omk-storage.sh
# and full/overlay/usr/bin/omarkable-storage (docs/storage.md). A fake tablet tree with fake mount,
# dmsetup, blkid, unshare (the unlock), systemctl, rsync, stat and rmsync tools; the fakes record
# every call, so each test can assert what was (and was not) done.
# Run: sh full/tests/test-storage.sh   (OMK_FULL_UNDER_TEST=DIR tests another copy of full/)
set -u
here=$(cd "$(dirname "$0")" && pwd -P)
full=${OMK_FULL_UNDER_TEST:-$here/..}
tool=$full/overlay/usr/bin/omarkable-storage
lib=$full/lib/omk-storage.sh
work=$(mktemp -d "${TMPDIR:-/tmp}/omk-storage-test.XXXXXX") || exit 1
work=$(cd "$work" && pwd -P)
trap 'rm -rf "$work"' EXIT
pass=0; fail=0
ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && [ -f "$2" ] && sed 's/^/     | /' "$2" | tail -n 40; }
check() { if eval "$2"; then ok "$1"; else bad "$1" "${3:-}"; fi; }

for f in "$tool" "$lib"; do
  [ -f "$f" ] || { echo "FAIL missing $f"; echo "0 passed, 1 failed"; exit 1; }
done
BASH_BIN=$(command -v bash)

# ---- fake tools (FAKE points at the state directory of the current tablet)
bin=$work/bin; mkdir -p "$bin"
cat > "$bin/mountpoint" <<'EOF'
#!/bin/sh
[ "$1" = -q ] && shift
p=$(printf '%s' "$1" | sed 's:/*$::')
grep -qx -- "$p .*" "$FAKE/mounts" 2>/dev/null || awk -v p="$p" '$1 == p { f = 1 } END { exit f ? 0 : 1 }' "$FAKE/mounts" 2>/dev/null
EOF
cat > "$bin/mount" <<'EOF'
#!/bin/sh
echo "mount $*" >> "$FAKE/calls"
t=; o=; bind=0; priv=0
while [ $# -gt 0 ]; do
  case $1 in -t) t=$2; shift ;; -o) o=$2; shift ;; --bind) bind=1 ;; --make-private) priv=1 ;; *) break ;; esac
  shift
done
[ "$priv" = 1 ] && exit 0
if [ $# = 1 ]; then src=; dst=$1; else src=$1; dst=$2; fi
dst=$(printf '%s' "$dst" | sed 's:/*$::')
case $o in remount*)
  if [ -f "$FAKE/remount-fail" ] && grep -qxF -- "$dst" "$FAKE/remount-fail"; then exit 32; fi
  # the mount's options follow the remount (findmnt below reads them)
  awk -v p="$dst" -v o="$o" '$1 == p { $4 = ($4 == "" ? o : $4 "," o) } { print }' "$FAKE/mounts" > "$FAKE/mounts.new" && mv "$FAKE/mounts.new" "$FAKE/mounts"
  exit 0 ;;
esac
if [ -f "$FAKE/mount-fail" ] && grep -qF -- "$dst" "$FAKE/mount-fail"; then exit 32; fi
echo "$dst $src ${t:-bind} $o" >> "$FAKE/mounts"
# A bind onto an empty directory shows the source there (the slot view of free-old and setup).
if [ "$bind" = 1 ] && [ -d "$dst" ] && [ -z "$(ls -A "$dst")" ] && [ -d "$src" ]; then rmdir "$dst" && ln -s "$src" "$dst"; fi
exit 0
EOF
cat > "$bin/umount" <<'EOF'
#!/bin/sh
echo "umount $*" >> "$FAKE/calls"
for a in "$@"; do case $a in -*) ;; *) dst=$a ;; esac; done
dst=$(printf '%s' "$dst" | sed 's:/*$::')
if [ -f "$FAKE/umount-busy" ] && grep -qxF -- "$dst" "$FAKE/umount-busy"; then exit 32; fi
awk -v p="$dst" '$1 != p' "$FAKE/mounts" > "$FAKE/mounts.new" 2>/dev/null; mv "$FAKE/mounts.new" "$FAKE/mounts"
[ -L "$dst" ] && rm "$dst" && mkdir "$dst"
exit 0
EOF
# findmnt -rn -o VFS-OPTIONS --mountpoint P: the options of the last mount on P
cat > "$bin/findmnt" <<'EOF'
#!/bin/sh
[ -f "$FAKE/findmnt-fail" ] && exit 1
for a in "$@"; do p=$a; done
p=$(printf '%s' "$p" | sed 's:/*$::')
awk -v p="$p" '$1 == p { o = $4; f = 1 } END { if (!f) exit 1; print "rw," o }' "$FAKE/mounts"
EOF
# sync: recorded; with FAKE/sync-watch (lines "SLOTDIR DATAFILE") it records what each one held at that moment
cat > "$bin/sync" <<'EOF'
#!/bin/sh
echo "sync $*" >> "$FAKE/calls"
[ -f "$FAKE/sync-fail" ] && exit 1
if [ -f "$FAKE/sync-watch" ]; then
  while read -r a b; do
    echo "sync-saw slot=$([ -n "$(ls -A "$a" 2>/dev/null)" ] && echo yes || echo no) data=$([ -f "$b" ] && echo yes || echo no)" >> "$FAKE/calls"
  done < "$FAKE/sync-watch"
fi
exit 0
EOF
cat > "$bin/dmsetup" <<'EOF'
#!/bin/sh
echo "dmsetup $*" >> "$FAKE/calls"
case $1 in
  create) mkdir -p "$OMK_STORAGE_ROOT/dev/mapper" && : > "$OMK_STORAGE_ROOT/dev/mapper/$2" ;;
  remove) rm -f "$OMK_STORAGE_ROOT/dev/mapper/$2" ;;
esac
EOF
cat > "$bin/blkid" <<'EOF'
#!/bin/sh
last=; for a in "$@"; do last=$a; done
key=; prev=; for a in "$@"; do [ "$prev" = -s ] && key=$a; prev=$a; done
case $last in
  /dev/mmcblk0p5) [ -f "$FAKE/p5-plain" ] && echo ext4; exit 0 ;;
  *mapper*)
    if [ "$key" = TYPE ]; then cat "$FAKE/mapper-type" 2>/dev/null || echo ext4; else cat "$FAKE/mapper-label" 2>/dev/null || echo home; fi ;;
esac
EOF
cat > "$bin/dumpe2fs" <<'EOF'
#!/bin/sh
echo "Filesystem state:         $(cat "$FAKE/fs-state" 2>/dev/null || echo clean)"
EOF
cat > "$bin/unshare" <<'EOF'
#!/bin/sh
echo "unshare $*" >> "$FAKE/calls"
case $(cat "$FAKE/unlock" 2>/dev/null || echo ok) in
  ok) mkdir -p "$OMK_STORAGE_ROOT/dev/mapper" && : > "$OMK_STORAGE_ROOT/dev/mapper/omarkable-rmhome" ;;
  hang) exec sleep 1000 ;;
  ask) exit 5 ;;   # the reMarkable's homekey asked for the passcode (unlock_ns's exit 5)
  unchecked) exit 8 ;;   # it asked, and this OP-TEE is not the one the reMarkable slot starts (exit 8)
  pass:*)          # the passcode arrives on stdin (never an argument); the right one opens the partition
    want=$(sed -n 's/^pass://p' "$FAKE/unlock"); IFS= read -r got || [ -n "$got" ] || got=
    # the passcode never in the environment of what the unlock starts (only on this stdin)
    env | grep -qF -- "$got" && [ -n "$got" ] && echo "ENV-LEAK" >> "$FAKE/calls"
    echo "token login" >> "$FAKE/calls"
    [ "$got" = "$want" ] || exit 6
    mkdir -p "$OMK_STORAGE_ROOT/dev/mapper" && : > "$OMK_STORAGE_ROOT/dev/mapper/omarkable-rmhome" ;;
  *) exit 1 ;;
esac
EOF
cat > "$bin/timeout" <<'EOF'
#!/usr/bin/env python3
import subprocess, sys
a = sys.argv[1:]
if a and a[0] == "-k": a = a[2:]
secs = float(a[0]); cmd = a[1:]
p = subprocess.Popen(cmd)
try:
    sys.exit(p.wait(timeout=secs))
except subprocess.TimeoutExpired:
    p.kill(); p.wait(); sys.exit(124)
EOF
cat > "$bin/stat" <<'EOF'
#!/usr/bin/env python3
# GNU stat -c for the tests (macOS has BSD stat): %n %F %a %u %g %s %Y %d %U
import os, sys, stat as S, pwd
args = sys.argv[1:]; fmt = None; follow = False; files = []
i = 0
while i < len(args):
    if args[i] == "-c": fmt = args[i + 1]; i += 2; continue
    if args[i] == "-L": follow = True; i += 1; continue
    files.append(args[i]); i += 1
prefix = os.environ.get("FAKE_DATA_DEV_PREFIX", "")
rc = 0
for f in files:
    try:
        st = os.stat(f) if follow else os.lstat(f)
    except OSError:
        sys.stderr.write("stat: cannot stat '%s'\n" % f); rc = 1; continue
    real = os.path.realpath(f)
    dev = "2" if (prefix and (real == prefix or real.startswith(prefix + "/")) and not os.environ.get("FAKE_SAME_DEV")) else "1"
    if os.environ.get("FAKE_ALL_DATA_DEV"): dev = "2"
    t = "directory" if S.S_ISDIR(st.st_mode) else "symbolic link" if S.S_ISLNK(st.st_mode) else "regular file" if S.S_ISREG(st.st_mode) else "other"
    try: user = pwd.getpwuid(st.st_uid).pw_name
    except KeyError: user = str(st.st_uid)
    m = {"n": f, "F": t, "a": "%o" % S.S_IMODE(st.st_mode), "u": str(st.st_uid), "g": str(st.st_gid),
         "s": str(st.st_size), "Y": str(int(st.st_mtime)), "d": dev, "U": user}
    out = ""; j = 0
    while j < len(fmt):
        if fmt[j] == "%" and j + 1 < len(fmt): out += m.get(fmt[j + 1], ""); j += 2
        else: out += fmt[j]; j += 1
    print(out)
sys.exit(rc)
EOF
cat > "$bin/rsync" <<'EOF'
#!/usr/bin/env python3
# rsync -a ... SRC/ DST/ for the tests: mirror SRC into DST (symlinks, modes, times; --delete)
import os, shutil, sys
a = [x for x in sys.argv[1:] if not x.startswith("-")]
with open(os.environ["FAKE"] + "/calls", "a") as c: c.write("rsync " + " ".join(sys.argv[1:]) + "\n")
if os.path.exists(os.environ["FAKE"] + "/rsync-fail"): sys.exit(23)
src, dst = a[0].rstrip("/"), a[1].rstrip("/")
os.makedirs(dst, exist_ok=True)
def mirror(s, d):
    names = set(os.listdir(s))
    for n in os.listdir(d):
        if n not in names:
            p = os.path.join(d, n)
            shutil.rmtree(p) if os.path.isdir(p) and not os.path.islink(p) else os.remove(p)
    for n in names:
        sp, dp = os.path.join(s, n), os.path.join(d, n)
        if os.path.islink(sp):
            if os.path.lexists(dp): os.remove(dp)
            os.symlink(os.readlink(sp), dp)
            l = os.lstat(sp); os.utime(dp, ns=(l.st_atime_ns, l.st_mtime_ns), follow_symlinks=False)
        elif os.path.isdir(sp):
            os.makedirs(dp, exist_ok=True); mirror(sp, dp); shutil.copystat(sp, dp)
        else:
            shutil.copy2(sp, dp)
mirror(src, dst); shutil.copystat(src, dst)
EOF
cat > "$bin/systemctl" <<'EOF'
#!/bin/sh
echo "systemctl $*" >> "$FAKE/calls"
# tailscaled.service has its own state here (enabled-tailscaled, active-tailscaled); every other unit the session's
unit=; for a in "$@"; do case $a in -*) ;; *) unit=$a ;; esac; done
case $unit in
  tailscaled*)
    case $1 in
      is-enabled) [ -f "$FAKE/enabled-tailscaled" ] ;;
      is-active) [ -f "$FAKE/active-tailscaled" ] ;;
      start) : > "$FAKE/active-tailscaled" ;;
      stop) [ -f "$FAKE/stop-fail-tailscaled" ] && exit 1; rm -f "$FAKE/active-tailscaled" ;;
    esac
    exit ;;
esac
case $1 in
  is-active) [ -f "$FAKE/session-active" ] ;;
  stop) rm -f "$FAKE/session-active" ;;
  start) : > "$FAKE/session-active" ;;
esac
EOF
cat > "$bin/pgrep" <<'EOF'
#!/bin/sh
[ -s "$FAKE/omk-pids" ] && { cat "$FAKE/omk-pids"; exit 0; }
exit 1
EOF
cat > "$bin/df" <<'EOF'
#!/bin/sh
echo "Filesystem 1024-blocks Used Available Capacity Mounted on"
echo "/dev/root 4096000 3000000 $(cat "$FAKE/df-free" 2>/dev/null || echo 2000000) 60% /"
EOF
cat > "$bin/omarkable-rmsync" <<'EOF'
#!/bin/sh
echo "omarkable-rmsync $*" >> "$FAKE/calls"
case $1 in
  status) echo "cloud:     https://example.invalid"; echo "paired:    $(cat "$FAKE/rmsync-paired" 2>/dev/null || echo 'yes (token in ~/.config/omarkable/rmsync/rmapi.conf, mode 600)')" ;;
  sync) echo "cloud: 3 documents; new $(cat "$FAKE/rmsync-new" 2>/dev/null || echo 0), changed 0, moved 0, removed 0, unchanged 3" ;;
esac
EOF
if ! command -v sha256sum >/dev/null 2>&1; then printf '#!/bin/sh\nexec shasum -a 256 "$@"\n' > "$bin/sha256sum"; fi
# BusyBox's xargs (the stock OS) has no -0: the library must not need it.
realxargs=$(command -v xargs)
printf '#!/bin/sh\nfor a in "$@"; do [ "$a" = -0 ] && { echo "xargs: invalid option -- 0" >&2; exit 1; }; done\nexec %s "$@"\n' "$realxargs" > "$bin/xargs"
chmod +x "$bin"/*

TUID=$(id -u); TGID=$(id -g)
# ---- a fake full-mode tablet: the slot's /home/omk with the reMarkable sync's token and a mirror
tablet() {   # name
  T=$work/$1; rm -rf "$T"; mkdir -p "$T"
  FAKE=$T/fake; mkdir -p "$FAKE"; : > "$FAKE/mounts"; : > "$FAKE/calls"
  : > "$T/fake-tablet"
  mkdir -p "$T/proc" "$T/sys/class/block/mmcblk0p5" "$T/etc/omarkable" "$T/etc/skel/.config" "$T/run" \
    "$T/var/cache/pacman/pkg" "$T/home/omk/.config/omarkable/rmsync" "$T/home/omk/.local/state/omarkable/rmsync" \
    "$T/home/omk/reMarkable/Notes" "$T/home/omk/.cache/BraveSoftware" "$T/dev/mapper"
  echo "console=ttymxc1,115200 root=/dev/mmcblk0p3 rootwait=5 ro" > "$T/proc/cmdline"
  printf 'MAJOR=179\nMINOR=5\nDEVNAME=mmcblk0p5\nPARTN=5\nPARTNAME=home\n' > "$T/sys/class/block/mmcblk0p5/uevent"
  echo 102055869 > "$T/sys/class/block/mmcblk0p5/size"
  echo "skel" > "$T/etc/skel/.bashrc"
  printf 'devicetoken: fake-device\nusertoken: fake-user-1\n' > "$T/home/omk/.config/omarkable/rmsync/rmapi.conf"; chmod 600 "$T/home/omk/.config/omarkable/rmsync/rmapi.conf"
  echo "11111111-2222" > "$T/home/omk/.config/omarkable/rmsync/author"
  echo '{"docs": 3}' > "$T/home/omk/.local/state/omarkable/rmsync/state.json"
  echo "%PDF notes" > "$T/home/omk/reMarkable/Notes/a.pdf"
  echo "cache" > "$T/home/omk/.cache/BraveSoftware/x"
  ln -s reMarkable/Notes "$T/home/omk/notes-link"
  echo "pkg" > "$T/var/cache/pacman/pkg/a.pkg.tar.zst"
  # the data partition once mounted: the reMarkable's own home with xochitl's files
  mkdir -p "$T/run/omarkable/data/root/.local/share/remarkable/xochitl"
  echo "notebook" > "$T/run/omarkable/data/root/.local/share/remarkable/xochitl/doc.metadata"
  export FAKE
}
st() {   # args... : run the tool on the current tablet
  OMK_STORAGE_ROOT=$T OMK_STORAGE_LIB=$lib OMK_STORAGE_TEST_UID=$TUID OMK_STORAGE_TEST_GID=$TGID \
    FAKE_DATA_DEV_PREFIX=$T/run/omarkable/data PATH="$bin:$PATH" "$BASH_BIN" "$tool" "$@"
}
state() { sed -n "s/^$1=//p" "$T/run/omarkable/storage.state" 2>/dev/null | tr -d '"'; }
called() { grep -q -- "$1" "$FAKE/calls"; }
xochitl_untouched() { [ "$(cat "$T/run/omarkable/data/root/.local/share/remarkable/xochitl/doc.metadata")" = notebook ] && [ "$(ls -A "$T/run/omarkable/data/root/.local/share/remarkable/xochitl")" = doc.metadata ]; }
set_data() { echo "OMK_STORAGE=data" > "$T/etc/omarkable/storage.env"; }
populate_data() {   # a verified home on the data partition
  d=$T/run/omarkable/data/omarkable; mkdir -p "$d/full-home/omk" "$d/full-cache/pacman"; echo x > "$d/.omarkable-data"
  echo "data home" > "$d/full-home/omk/hello"
}

# ---------------------------------------------------------------- the library
tablet lib
# shellcheck source=full/lib/omk-storage.sh
. "$lib"
D=$T/run/omarkable/data
check "lib: no omarkable directory on a fresh data partition" '[ "$(omk_data_top_state "$D")" = absent ] && [ "$(omk_data_home_state "$D")" = absent ]'
omk_data_make_dirs "$D" "$TUID" "$TGID" > "$T/out" 2>&1
check "lib: make_dirs creates the marker, full-home/omk (0700) and full-cache/pacman" \
  '[ "$(omk_data_top_state "$D")" = ours ] && [ "$(omk_data_home_state "$D")" = empty ] && [ "$(PATH="$bin:$PATH" stat -c %a "$D/omarkable/full-home/omk")" = 700 ] && [ -d "$D/omarkable/full-cache/pacman" ]' "$T/out"
omk_data_make_dirs "$D" "$TUID" "$TGID" > "$T/out2" 2>&1
check "lib: make_dirs again changes nothing" '[ "$(omk_data_top_state "$D")" = ours ] && [ ! -s "$T/out2" ]'
mkdir -p "$work/foreign/omarkable"
check "lib: a directory without the marker is foreign and refused" \
  '[ "$(omk_data_top_state "$work/foreign")" = foreign ] && ! omk_data_make_dirs "$work/foreign" "$TUID" "$TGID" 2>/dev/null && [ ! -e "$work/foreign/omarkable/full-home" ]'
mkdir -p "$work/foreign2" && ln -s /tmp "$work/foreign2/omarkable"
check "lib: a symlink in its place is foreign" '[ "$(omk_data_top_state "$work/foreign2")" = foreign ]'
check "lib: xochitl's files on the data partition are untouched" 'xochitl_untouched'
check "lib: the tally counts files and bytes with BusyBox's tools (no xargs -0)" \
  '[ "$(PATH="$bin:$PATH"; omk_tally "$T/home/omk")" = "files=6 bytes=91" ] && [ "$(PATH="$bin:$PATH"; omk_manifest "$T/home/omk" | wc -l | tr -d " ")" -gt 6 ]'
# Over 2 GiB: BusyBox awk's printf %d stops at 2147483647 (the uninstaller showed "bytes=2147483647" for a
# home of several GB on the tablet, 2026-12-26), so the sum is printed with %.0f.
mkdir -p "$work/bigbin"
printf '#!/bin/sh\nshift 2\nfor f in "$@"; do echo 3000000000; done\n' > "$work/bigbin/stat"; chmod +x "$work/bigbin/stat"
nreg=$(find "$T/home/omk" -xdev -type f | wc -l | tr -d ' ')
check "lib: the tally adds sizes past 2 GiB exactly ($nreg files of 3000000000 bytes)" \
  '[ "$(PATH="$work/bigbin:$bin:$PATH"; omk_tally "$T/home/omk")" = "files=6 bytes=$((nreg * 3000000000))" ] && [ "$nreg" -ge 2 ]'
check "lib: the tally never prints its sum with %d (BusyBox awk clamps it at 2147483647)" \
  '! grep -n "printf \"%d\", s" "$here/../lib/omk-storage.sh"'
(PATH="$bin:$PATH"; omk_storage_copy "$T/home/omk" "$D/omarkable/full-home/omk") > /dev/null 2>&1
(PATH="$bin:$PATH"; omk_storage_verify "$T/home/omk" "$D/omarkable/full-home/omk") > "$T/v" 2>&1
check "lib: a faithful copy verifies (count, bytes, manifest, token sha256 and mode)" 'grep -q "token and state files: 3 identical by sha256" "$T/v" && grep -q "reMarkable sync token: mode 600" "$T/v"' "$T/v"
printf 'devicetoken: fake-devicX\nusertoken: fake-user-1\n' > "$D/omarkable/full-home/omk/.config/omarkable/rmsync/rmapi.conf"
touch -r "$T/home/omk/.config/omarkable/rmsync/rmapi.conf" "$D/omarkable/full-home/omk/.config/omarkable/rmsync/rmapi.conf"
(PATH="$bin:$PATH"; omk_storage_verify "$T/home/omk" "$D/omarkable/full-home/omk") > "$T/v" 2>&1
check "lib: one changed byte in the token fails the verification" '! (PATH="$bin:$PATH"; omk_storage_verify "$T/home/omk" "$D/omarkable/full-home/omk") >/dev/null 2>&1 && grep -q "differ" "$T/v"' "$T/v"
cp -p "$T/home/omk/.config/omarkable/rmsync/rmapi.conf" "$D/omarkable/full-home/omk/.config/omarkable/rmsync/rmapi.conf"
chmod 644 "$D/omarkable/full-home/omk/.config/omarkable/rmsync/rmapi.conf"
check "lib: a token readable by others fails the verification" '! (PATH="$bin:$PATH"; omk_storage_verify "$T/home/omk" "$D/omarkable/full-home/omk") >/dev/null 2>&1'
chmod 600 "$D/omarkable/full-home/omk/.config/omarkable/rmsync/rmapi.conf"
rm "$D/omarkable/full-home/omk/reMarkable/Notes/a.pdf"
check "lib: a missing file fails the verification" '! (PATH="$bin:$PATH"; omk_storage_verify "$T/home/omk" "$D/omarkable/full-home/omk") >/dev/null 2>&1'

# ---------------------------------------------------------------- boot
tablet boot-off
st boot > "$T/out" 2>&1; rc=$?
check "boot: without storage.env the home stays in the slot, nothing unlocked or mounted" \
  '[ $rc = 0 ] && [ "$(state OMK_STORAGE_STATE)" = slot ] && ! called unshare && ! called "^mount"' "$FAKE/calls"

tablet boot-ok; set_data; populate_data
st boot > "$T/out" 2>&1; rc=$?
check "boot: storage on, unlock works: the data home is bound to /home/omk, the pacman cache too" \
  '[ $rc = 0 ] && [ "$(state OMK_STORAGE_STATE)" = data ] && called unshare && grep -q "^$T/home/omk $T/run/omarkable/data/omarkable/full-home/omk bind" "$FAKE/mounts" && grep -q "^$T/var/cache/pacman/pkg " "$FAKE/mounts"' "$FAKE/calls"
check "boot: the data partition is mounted rw,nosuid,nodev,noatime (never formatted, never checked here)" \
  'grep -q "^$T/run/omarkable/data .*ext4 rw,nosuid,nodev,noatime" "$FAKE/mounts" && ! called mkfs && ! called e2fsck && ! called fsck' "$FAKE/mounts"
check "boot: xochitl's files are untouched" 'xochitl_untouched'
st boot > /dev/null 2>&1
check "boot: a second run maps nothing again" '[ "$(grep -c "^unshare" "$FAKE/calls")" = 1 ] && [ "$(grep -c "^$T/home/omk " "$FAKE/mounts")" = 1 ]' "$FAKE/calls"
st shutdown > "$T/out" 2>&1
check "shutdown: binds, the data partition and the mapping are released" \
  '[ ! -s "$FAKE/mounts" ] && called "dmsetup remove omarkable-rmhome" && [ ! -e "$T/run/omarkable/storage.state" ]' "$FAKE/calls"

tablet boot-busy; set_data; populate_data; st boot > /dev/null 2>&1; echo "$T/home/omk" > "$FAKE/umount-busy"
st shutdown > "$T/out" 2>&1; rc=$?
check "shutdown: a busy home is left for systemd's final unmount; the mapping stays open under it" \
  '[ $rc = 0 ] && ! called "dmsetup remove" && grep -q "^$T/home/omk " "$FAKE/mounts"' "$FAKE/calls"

tablet boot-fail; set_data; populate_data; echo fail > "$FAKE/unlock"
st boot > "$T/out" 2>&1; rc=$?
check "boot: a failed unlock still exits 0 with a temporary home (tmpfs) and the reason" \
  '[ $rc = 0 ] && [ "$(state OMK_STORAGE_STATE)" = fallback ] && grep -q "^$T/home/omk omarkable-temp-home tmpfs size=256m" "$FAKE/mounts" && grep -q "not lost" "$T/home/omk/STORAGE-NOT-MOUNTED.txt" && [ -n "$(state OMK_STORAGE_REASON)" ]' "$FAKE/calls"
check "boot: a failed unlock is recorded" '[ -f "$T/var/lib/omarkable/storage/unlock-failed" ]'
: > "$FAKE/calls"; : > "$FAKE/mounts"; rm -f "$T/run/omarkable/storage.state"
st boot > "$T/out" 2>&1
check "boot: after a failed unlock the next start does not try again (each try counts in the key store)" \
  '! called unshare && [ "$(state OMK_STORAGE_STATE)" = fallback ] && grep -q "retry" "$T/run/omarkable/storage.state"' "$FAKE/calls"
echo ok > "$FAKE/unlock"; : > "$FAKE/mounts"
st retry > "$T/out" 2>&1
check "retry: forgets the failure and opens the data partition" '[ ! -f "$T/var/lib/omarkable/storage/unlock-failed" ] && [ "$(state OMK_STORAGE_STATE)" = data ]' "$T/out"

tablet boot-hang; set_data; populate_data; echo hang > "$FAKE/unlock"
t0=$(date +%s)
(OMK_STORAGE_UNLOCK_TIMEOUT=2; export OMK_STORAGE_UNLOCK_TIMEOUT; st boot) > "$T/out" 2>&1; rc=$?
t1=$(date +%s)
check "boot: a hanging unlock is cut off by its time limit (no hang), temporary home" \
  '[ $rc = 0 ] && [ $((t1 - t0)) -lt 15 ] && [ "$(state OMK_STORAGE_STATE)" = fallback ]' "$T/out"

tablet boot-plain; set_data; populate_data; : > "$FAKE/p5-plain"
st boot > /dev/null 2>&1
check "boot: a data partition that is plain ext4 is never touched (stock would encrypt it in place)" \
  '! called unshare && [ "$(state OMK_STORAGE_STATE)" = fallback ]'

tablet boot-wrongfs; set_data; populate_data; echo crypto_garbage > "$FAKE/mapper-type"
st boot > /dev/null 2>&1
check "boot: an unlocked device that is not the reMarkable's home filesystem is closed again, never mounted" \
  'called "dmsetup remove omarkable-rmhome" && ! grep -q "run/omarkable/data " "$FAKE/mounts" && [ "$(state OMK_STORAGE_STATE)" = fallback ]' "$FAKE/calls"

tablet boot-errors; set_data; populate_data; echo "clean with errors" > "$FAKE/fs-state"
st boot > /dev/null 2>&1
check "boot: a filesystem with recorded errors is left for the reMarkable's own check" \
  '! grep -q "run/omarkable/data " "$FAKE/mounts" && [ "$(state OMK_STORAGE_STATE)" = fallback ] && grep -q "errors" "$T/run/omarkable/storage.state"'

tablet boot-notsetup; set_data
st boot > /dev/null 2>&1
check "boot: storage on but no home on the data partition: temporary home, data partition closed again" \
  '[ "$(state OMK_STORAGE_STATE)" = fallback ] && called "dmsetup remove" && grep -q "setup" "$T/run/omarkable/storage.state"' "$FAKE/calls"

tablet ensure; set_data
st ensure-home > /dev/null 2>&1
check "ensure-home: storage on but nothing mounted (the service did not finish): temporary home" \
  'grep -q "^$T/home/omk omarkable-temp-home tmpfs" "$FAKE/mounts" && [ "$(state OMK_STORAGE_STATE)" = fallback ]'
tablet ensure-off
st ensure-home > /dev/null 2>&1
check "ensure-home: storage off: nothing mounted" '[ ! -s "$FAKE/mounts" ]'

tablet unlock-ns; echo "$T/run/omarkable/storage-stock" > "$FAKE/mount-fail"
st _unlock-ns /dev/mmcblk0p2 > "$T/out" 2>&1; rc=$?
check "unlock: a failing step inside the namespace returns 1 and its cleanup runs without errors" \
  '[ $rc = 1 ] && ! grep -q "unbound variable" "$T/out" "$T/var/log/omarkable/storage.log" 2>/dev/null' "$T/out"

# The unlock's waits (tablet, 2026-12-29: a fixed 2 s for the supplicant and a fixed 1 s after its TERM
# were 3 s of every start). Fakes of their own: chroot runs a fake supplicant (it opens the fake
# teepriv0 at once, or never with supp-never-ready) and homekey; sleep records what it waits.
ub=$work/bin-unlock; mkdir -p "$ub"
cat > "$ub/chroot" <<'EOF'
#!/bin/sh
root=$1; shift
echo "chroot $*" >> "$FAKE/calls"
case $1 in
  */tee-supplicant)
    if [ ! -f "$FAKE/supp-never-ready" ]; then
      mkdir -p "$root/dev" "$OMK_STORAGE_ROOT/proc/$$/fd"; : > "$root/dev/teepriv0"
      ln -sf "$root/dev/teepriv0" "$OMK_STORAGE_ROOT/proc/$$/fd/3"
    fi
    trap 'echo "supplicant TERM" >> "$FAKE/calls"; exit 0' TERM
    while :; do /bin/sleep 0.05; done ;;
  */homekey)
    echo "homekey $2" >> "$FAKE/calls"
    # No ask (no passcode now): homekey logs in to the user token with its built-in PIN. Under another
    # OP-TEE than the one that stored the token's PIN (builtin-refused) the login is refused and counted
    # (tablet 2027-01-01: the passcode turned off on 3.30, full mode on 3.29's OP-TEE).
    if [ "$2" = load ] && [ ! -f "$FAKE/homekey-asks" ]; then
      if [ -f "$FAKE/builtin-refused" ]; then
        echo "homekey login user-token built-in PIN refused" >> "$FAKE/calls"
        echo "Error loading from keystore: Operation not permitted" >&2; echo "failed to log in to token" >&2; exit 1
      fi
      echo "homekey login user-token built-in PIN accepted" >> "$FAKE/calls"
    fi
    # Stock 3.30 homekey + systemd-ask-password 259.5 (disassembled and emulated under qemu-aarch64,
    # docs/storage.md section 4a): ask_password_agent opens /run/systemd/ask-password/ BEFORE checking
    # the kernel keyring, so without that directory it fails immediately with ENOENT and stops before
    # any token login. When the directory exists it checks @s/@u for a cached userpin key first (so a
    # stale key in @u would hijack the login), then writes an ask.* INI file with a SOCK_DGRAM Socket=
    # path and waits for an agent datagram "+<passcode>".
    if [ "$2" = load ] && [ -f "$FAKE/homekey-asks" ]; then
      if [ ! -d "$root/run/systemd/ask-password" ]; then
        echo "Failed to open directory '/run/systemd/ask-password/': No such file or directory" >&2
        echo "Failed to query password: No such file or directory" >&2
        echo "Error retrieving PIN: Input/output error" >&2
        exit 251
      fi
      got=
      if [ -f "$FAKE/keyring-userpin-s" ]; then
        got=$(cat "$FAKE/keyring-userpin-s"); echo "homekey got pin from keyring @s" >> "$FAKE/calls"
      elif [ -f "$FAKE/keyring-userpin-u" ]; then
        got=$(cat "$FAKE/keyring-userpin-u"); echo "homekey got pin from keyring @u" >> "$FAKE/calls"
      else
        [ -f "$FAKE/ask-no-id" ] && export FAKE_ASK_NO_ID=1
        got=$(python3 - "$root/run/systemd/ask-password" <<'PY'
import os, socket, sys
d = sys.argv[1]
os.chdir(d)
s = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
s.settimeout(3.0)
sock_name = "sck.test1234"
ask_name = "ask.test1234"
try:
    if os.path.exists(sock_name): os.unlink(sock_name)
    s.bind(sock_name)
    with open(ask_name, "w") as f:
        f.write("[Ask]\nPID=1234\nSocket=/run/systemd/ask-password//" + sock_name + "\nAcceptCached=1\n" + ("" if os.environ.get("FAKE_ASK_NO_ID") else "Id=homekey\n"))
    data, _ = s.recvfrom(4096)
    if data.startswith(b"+"):
        sys.stdout.buffer.write(data[1:].split(b"\x00", 1)[0])
        sys.exit(0)
    sys.exit(1)
except Exception:
    sys.exit(1)
finally:
    s.close()
    for p in (ask_name, sock_name):
        try: os.unlink(p)
        except OSError: pass
PY
        ) || { echo "Error retrieving PIN: Input/output error" >&2; exit 251; }
        echo "homekey got pin from ask-password agent" >> "$FAKE/calls"
      fi
      if [ "$got" = "$(cat "$FAKE/homekey-asks")" ]; then echo "homekey login user-token accepted" >> "$FAKE/calls"
      else echo "homekey login user-token refused" >> "$FAKE/calls"; echo "failed to log in to token" >&2; exit 237; fi
    fi ;;
  */pkcs11-tool)
    # The stock pkcs11-tool's token list (OpenSC format, the tablet's slots): user-token's flags from
    # $FAKE/token-flags, device-token's from $FAKE/device-token-flags; without token-flags it fails.
    [ -f "$FAKE/token-flags" ] || { echo "error: PKCS11 function C_GetSlotList failed" >&2; exit 1; }
    dflags="login required, rng, token initialized, PIN initialized, user PIN to be changed"
    [ -f "$FAKE/device-token-flags" ] && dflags=$(cat "$FAKE/device-token-flags")
    for s in 0:device-token:"$dflags" 1:user-token:"$(cat "$FAKE/token-flags")"; do
      n=${s%%:*}; r=${s#*:}; label=${r%%:*}; fl=${r#*:}
      printf 'Slot %s (0x%s): OP-TEE PKCS11 TA - TEE UUID fd02c9da-306c-48c7-a49c-bbd827ae86ee\n' "$n" "$n"
      printf '  token label        : %s\n  token manufacturer : Linaro\n  token model        : OP-TEE TA\n' "$label"
      printf '  token flags        : %s\n  hardware version   : 0.0\n  firmware version   : 0.1\n  pin min/max        : 4/128\n' "$fl"
    done
    printf 'Slot 2 (0x2): OP-TEE PKCS11 TA - TEE UUID fd02c9da-306c-48c7-a49c-bbd827ae86ee\n  token state:   uninitialized\n' ;;
esac
EOF
cat > "$ub/keyctl" <<'EOF'
#!/bin/sh
case $1 in
  session) shift 2; exec "$@" ;;
  search)
    ring=$2; type=$3; desc=$4
    if [ "$type" = user ] && [ "$desc" = userpin ]; then
      if [ "$ring" = "@s" ] && [ -f "$FAKE/keyring-userpin-s" ]; then echo 4242; exit 0; fi
      if [ "$ring" = "@u" ] && [ -f "$FAKE/keyring-userpin-u" ]; then echo 4243; exit 0; fi
    fi
    exit 1 ;;
  padd)
    ring=$4
    if [ "$ring" = "@u" ]; then cat > "$FAKE/keyring-userpin-u"; kid=4243; else cat > "$FAKE/keyring-userpin-s"; kid=4242; fi
    echo "keyctl padd $2 $3 $4" >> "$FAKE/calls"; echo "$kid" ;;
  revoke)
    echo "keyctl revoke $2" >> "$FAKE/calls"
    [ "$2" = 4242 ] && rm -f "$FAKE/keyring-userpin-s"
    [ "$2" = 4243 ] && rm -f "$FAKE/keyring-userpin-u" ;;
  unlink) echo "keyctl unlink $2 $3" >> "$FAKE/calls" ;;
esac
EOF
cat > "$ub/dmesg" <<'EOF'
#!/bin/sh
cat "$FAKE/dmesg" 2>/dev/null
EOF
chmod +x "$ub/dmesg"
cat > "$ub/sleep" <<'EOF'
#!/bin/sh
echo "$1" >> "$FAKE/sleeps"; exec /bin/sleep "$1"
EOF
chmod +x "$ub/chroot" "$ub/keyctl" "$ub/sleep"
unlock_tablet() {   # name
  tablet "$1"; : > "$FAKE/sleeps"
  mkdir -p "$T/run/omarkable/storage-stock/usr/sbin"
  for x in homekey tee-supplicant; do printf '#!/bin/sh\n' > "$T/run/omarkable/storage-stock/usr/sbin/$x"; chmod +x "$T/run/omarkable/storage-stock/usr/sbin/$x"; done
  # the OP-TEE running now (the kernel's line) is the one in the reMarkable slot's firmware
  echo "[    0.110301] optee: revision 4.8 (0c61cd7129875b4e)" > "$FAKE/dmesg"
  mkdir -p "$T/run/omarkable/storage-stock/usr/lib/firmware"
  printf 'ELF...4.8.0.imx\n0c61cd7129875b4e\n...' > "$T/run/omarkable/storage-stock/usr/lib/firmware/tee.elf"
}
slept() { awk '{ s += $1 } END { printf "%.2f", s }' "$FAKE/sleeps"; }
unlock_tablet unlock-ready
PATH="$ub:$PATH" st _unlock-ns /dev/mmcblk0p2 > "$T/out" 2>&1; rc=$?
check "unlock: homekey runs once the supplicant holds teepriv0 and the cleanup waits only for its exit, not a fixed 2 s + 1 s" \
  '[ $rc = 0 ] && called "homekey load" && called "supplicant TERM" && [ -e "$T/dev/mapper/omarkable-rmhome" ] && [ "$(slept | tr -d .)" -lt 100 ]' "$FAKE/sleeps"
unlock_tablet unlock-never; : > "$FAKE/supp-never-ready"
PATH="$ub:$PATH" st _unlock-ns /dev/mmcblk0p2 > "$T/out" 2>&1; rc=$?
check "unlock: a supplicant that never opens teepriv0 still gets the old 2 s, then homekey runs as before (logged)" \
  '[ $rc = 0 ] && called "homekey load" && [ "$(slept | tr -d .)" -ge 200 ] && grep -q "did not open" "$T/var/log/omarkable/storage.log"' "$FAKE/sleeps"

# The reMarkable's passcode (3.30: homekey asks systemd-ask-password 259.5, answered by our ask-password agent).
unlock_tablet unlock-329
PATH="$ub:$PATH" st _unlock-ns /dev/mmcblk0p2 0 > "$T/out" 2>&1; rc=$?
check "passcode: a homekey that never asks (3.29.1.0) takes the old path: no key handed over, the partition opens" \
  '[ $rc = 0 ] && called "homekey load" && ! called "keyctl padd" && [ -e "$T/dev/mapper/omarkable-rmhome" ]' "$FAKE/calls"
unlock_tablet unlock-asks; printf '%s' 246813 > "$FAKE/homekey-asks"
PATH="$ub:$PATH" st _unlock-ns /dev/mmcblk0p2 0 < /dev/null > "$T/out" 2>&1; rc=$?
check "passcode: homekey asks and none was given: exit 5 at once (no agent waited for), no login tried (no try of the 7 spent), nothing mapped" \
  '[ $rc = 5 ] && ! called "homekey login" && ! called "homekey waits for an agent" && [ ! -e "$T/dev/mapper/omarkable-rmhome" ] && grep -q "asks for the reMarkable passcode" "$T/var/log/omarkable/storage.log"' "$FAKE/calls"
unlock_tablet unlock-pass; printf '%s' 246813 > "$FAKE/homekey-asks"
printf '%s' 246813 | PATH="$ub:$PATH" st _unlock-ns /dev/mmcblk0p2 1 > "$T/out" 2>&1; rc=$?
check "passcode: the passcode from stdin reaches homekey via the ask-password agent (not keyring padd), cleans up, and opens the partition" \
  '[ $rc = 0 ] && ! called "keyctl padd" && called "homekey got pin from ask-password agent" && called "homekey login user-token accepted" && [ ! -e "$T/run/omarkable/storage-stock/run/systemd/ask-password" ] && [ -e "$T/dev/mapper/omarkable-rmhome" ]' "$FAKE/calls"
check "passcode: it is in no log and on no command line" \
  '! grep -q 246813 "$FAKE/calls" "$T/var/log/omarkable/storage.log" "$T/out"'
unlock_tablet unlock-stale-u; printf '%s' 246813 > "$FAKE/homekey-asks"; printf '%s' stale99 > "$FAKE/keyring-userpin-u"
printf '%s' 246813 | PATH="$ub:$PATH" st _unlock-ns /dev/mmcblk0p2 1 > "$T/out" 2>&1; rc=$?
check "passcode: a stale userpin key in @u is revoked before homekey runs so it cannot hijack the login" \
  '[ $rc = 0 ] && called "keyctl revoke 4243" && called "homekey got pin from ask-password agent" && called "homekey login user-token accepted" && [ ! -e "$FAKE/keyring-userpin-u" ] && [ -e "$T/dev/mapper/omarkable-rmhome" ]' "$FAKE/calls"
# review fixes: the agent answers only an ask that names homekey (Id=homekey); the internal command
# without its argument is a usage error, not a crash
unlock_tablet unlock-noid; printf '%s' 246813 > "$FAKE/homekey-asks"; : > "$FAKE/ask-no-id"
printf '%s' 246813 | PATH="$ub:$PATH" st _unlock-ns /dev/mmcblk0p2 1 > "$T/out" 2>&1; rc=$?
check "passcode: an ask without Id=homekey gets no answer from the agent (no login, nothing mapped)" \
  '[ $rc != 0 ] && ! called "homekey login" && [ ! -e "$T/dev/mapper/omarkable-rmhome" ]' "$FAKE/calls"
st _askpass-agent < /dev/null > "$T/out" 2>&1; rc=$?
check "passcode: _askpass-agent without the stock root is a usage error (exit 2), not an unbound variable" \
  '[ $rc = 2 ] && ! grep -q "unbound variable" "$T/out"' "$T/out"
unlock_tablet unlock-wrong; printf '%s' 246813 > "$FAKE/homekey-asks"
printf '%s' 111111 | PATH="$ub:$PATH" st _unlock-ns /dev/mmcblk0p2 1 > "$T/out" 2>&1; rc=$?
check "passcode: a passcode the token refuses: exit 6, one login, cleaned up, nothing mapped" \
  '[ $rc = 6 ] && [ "$(grep -c "homekey login" "$FAKE/calls")" = 1 ] && [ ! -e "$T/run/omarkable/storage-stock/run/systemd/ask-password" ] && [ ! -e "$T/dev/mapper/omarkable-rmhome" ]' "$FAKE/calls"

# The key store checks a passcode only inside the OP-TEE build that stored it (tablet 2027-01-01: full
# mode on root_a started 3.29's imx-boot, OP-TEE 4.8 0f992e96, the reMarkable OS 3.30 its own, 0c61cd71;
# the right passcode was refused and counted). So a passcode reaches homekey only while the OP-TEE
# running now is the one in the reMarkable slot's firmware.
unlock_tablet unlock-mismatch; printf '%s' 246813 > "$FAKE/homekey-asks"
echo "[    0.110301] optee: revision 4.8 (0f992e9626996f8e)" > "$FAKE/dmesg"
printf '%s' 246813 | PATH="$ub:$PATH" st _unlock-ns /dev/mmcblk0p2 1 > "$T/out" 2>&1; rc=$?
check "passcode: another OP-TEE than the reMarkable slot's: exit 8 before homekey runs (no try of the 7), the log says why" \
  '[ $rc = 8 ] && ! called "homekey load" && ! called "homekey login" && [ ! -e "$T/dev/mapper/omarkable-rmhome" ] && grep -q "0f992e9626996f8e.*not the one" "$T/var/log/omarkable/storage.log"' "$FAKE/calls"
unlock_tablet unlock-unknown; printf '%s' 246813 > "$FAKE/homekey-asks"; : > "$FAKE/dmesg"
printf '%s' 246813 | PATH="$ub:$PATH" st _unlock-ns /dev/mmcblk0p2 1 > "$T/out" 2>&1; rc=$?
check "passcode: the running OP-TEE unknown: exit 8, homekey never runs" \
  '[ $rc = 8 ] && ! called "homekey load"' "$FAKE/calls"
unlock_tablet unlock-noelf; printf '%s' 246813 > "$FAKE/homekey-asks"; rm -f "$T/run/omarkable/storage-stock/usr/lib/firmware/tee.elf"
printf '%s' 246813 | PATH="$ub:$PATH" st _unlock-ns /dev/mmcblk0p2 1 > "$T/out" 2>&1; rc=$?
check "passcode: no OP-TEE image in the reMarkable slot: exit 8, homekey never runs" \
  '[ $rc = 8 ] && ! called "homekey load"' "$FAKE/calls"
unlock_tablet unlock-sysfs; printf '%s' 246813 > "$FAKE/homekey-asks"; : > "$FAKE/dmesg"
mkdir -p "$T/sys/class/tee/tee0"; echo "4.8 (0c61cd7129875b4e)" > "$T/sys/class/tee/tee0/revision"
printf '%s' 246813 | PATH="$ub:$PATH" st _unlock-ns /dev/mmcblk0p2 1 > "$T/out" 2>&1; rc=$?
check "passcode: the revision from sysfs when the kernel has it: matching, the passcode logs in" \
  '[ $rc = 0 ] && called "homekey login user-token accepted"' "$FAKE/calls"
unlock_tablet unlock-asks-mismatch; printf '%s' 246813 > "$FAKE/homekey-asks"
echo "[    0.110301] optee: revision 4.8 (0f992e9626996f8e)" > "$FAKE/dmesg"
PATH="$ub:$PATH" st _unlock-ns /dev/mmcblk0p2 0 < /dev/null > "$T/out" 2>&1; rc=$?
check "passcode: at boot homekey asks under another OP-TEE: exit 8 (not 5), no login" \
  '[ $rc = 8 ] && called "homekey load" && ! called "homekey login"' "$FAKE/calls"

# A passcode set and then turned off again on 3.30 (tablet 2027-01-01): homekey asks nothing and logs in
# with its built-in PIN, which 3.29's OP-TEE refuses and counts as one of the 7 tries. The user token's
# flags, read without a login by the stock pkcs11-tool, say whether a passcode was ever set: 3.30 marks
# the token with 0x10000000 and keeps the mark after the passcode is turned off. Under another OP-TEE
# than the slot's and with that mark, no login at all (exit 8, the safe screen); without it, as before.
P11="chroot /usr/bin/pkcs11-tool --module /usr/lib/libckteec.so.0 --list-token-slots"
flag_tablet() {   # name user-token-flags [matching]
  unlock_tablet "$1"; printf '%s\n' "$2" > "$FAKE/token-flags"
  mkdir -p "$T/run/omarkable/storage-stock/usr/bin"; printf '#!/bin/sh\n' > "$T/run/omarkable/storage-stock/usr/bin/pkcs11-tool"
  chmod +x "$T/run/omarkable/storage-stock/usr/bin/pkcs11-tool"
  [ "${3:-}" = matching ] || echo "[    0.110301] optee: revision 4.8 (0f992e9626996f8e)" > "$FAKE/dmesg"
}
no_login_read() { [ "$(grep -c "pkcs11-tool" "$FAKE/calls")" = 1 ] && called "$P11" && ! grep -q -e '--login' -e '--pin' -e '--so-pin' -e '--init' "$FAKE/calls"; }
flag_tablet flag-never "login required, rng, token initialized, PIN initialized, user PIN to be changed"
PATH="$ub:$PATH" st _unlock-ns /dev/mmcblk0p2 0 < /dev/null > "$T/out" 2>&1; rc=$?
check "token flags: never set (no 0x10000000), another OP-TEE: homekey logs in with its built-in PIN as before and the partition opens" \
  '[ $rc = 0 ] && called "homekey load" && called "homekey login user-token built-in PIN accepted" && [ -e "$T/dev/mapper/omarkable-rmhome" ]' "$FAKE/calls"
flag_tablet flag-set "login required, rng, token initialized, PIN initialized, other flags=0x10000000"; printf '%s' 246813 > "$FAKE/homekey-asks"
PATH="$ub:$PATH" st _unlock-ns /dev/mmcblk0p2 0 < /dev/null > "$T/out" 2>&1; rc=$?
check "token flags: a passcode set (0x10000000), another OP-TEE: exit 8 before homekey runs, no login, nothing mapped, the log says why" \
  '[ $rc = 8 ] && ! called "homekey load" && ! called "homekey login" && [ ! -e "$T/dev/mapper/omarkable-rmhome" ] && grep -q "passcode was set (flag 0x10000000" "$T/var/log/omarkable/storage.log" && grep -q "no login: a passcode was set" "$T/var/log/omarkable/storage.log"' "$FAKE/calls"
check "token flags: read once with the stock pkcs11-tool --list-token-slots in the reMarkable root, never with --login, --pin or --init" \
  'no_login_read' "$FAKE/calls"
flag_tablet flag-off "login required, rng, token initialized, PIN initialized, user PIN to be changed, other flags=0x10000000"; : > "$FAKE/builtin-refused"
PATH="$ub:$PATH" st _unlock-ns /dev/mmcblk0p2 0 < /dev/null > "$T/out" 2>&1; rc=$?
check "token flags: a passcode set then turned off (PIN to be changed, 0x10000000 kept), another OP-TEE: exit 8, homekey never runs, so its built-in PIN spends no try" \
  '[ $rc = 8 ] && ! called "homekey load" && ! called "homekey login" && [ ! -e "$T/dev/mapper/omarkable-rmhome" ] && no_login_read' "$FAKE/calls"
flag_tablet flag-other "login required, rng, token initialized, PIN initialized, user PIN to be changed, other flags=0x10000040"; : > "$FAKE/builtin-refused"
PATH="$ub:$PATH" st _unlock-ns /dev/mmcblk0p2 0 < /dev/null > "$T/out" 2>&1; rc=$?
check "token flags: 0x10000000 among other unknown bits counts too (exit 8, no homekey)" '[ $rc = 8 ] && ! called "homekey load"' "$FAKE/calls"
flag_tablet flag-device "login required, rng, token initialized, PIN initialized, user PIN to be changed"
echo "login required, rng, token initialized, PIN initialized, other flags=0x10000000" > "$FAKE/device-token-flags"
PATH="$ub:$PATH" st _unlock-ns /dev/mmcblk0p2 0 < /dev/null > "$T/out" 2>&1; rc=$?
check "token flags: only user-token's flags count (the mark on device-token alone: homekey runs as before)" \
  '[ $rc = 0 ] && called "homekey login user-token built-in PIN accepted"' "$FAKE/calls"
flag_tablet flag-unreadable "x"; rm -f "$FAKE/token-flags"
PATH="$ub:$PATH" st _unlock-ns /dev/mmcblk0p2 0 < /dev/null > "$T/out" 2>&1; rc=$?
check "token flags: a token list that cannot be read leaves the unlock as it was (homekey runs), logged" \
  '[ $rc = 0 ] && called "homekey load" && grep -q "flags could not be read" "$T/var/log/omarkable/storage.log"' "$FAKE/calls"
flag_tablet flag-matching "login required, rng, token initialized, PIN initialized, user PIN to be changed, other flags=0x10000000" matching
PATH="$ub:$PATH" st _unlock-ns /dev/mmcblk0p2 0 < /dev/null > "$T/out" 2>&1; rc=$?
check "token flags: the OP-TEE running is the slot's own: no change (no token read, homekey's built-in login opens the partition)" \
  '[ $rc = 0 ] && ! called "pkcs11-tool" && called "homekey login user-token built-in PIN accepted" && [ -e "$T/dev/mapper/omarkable-rmhome" ]' "$FAKE/calls"

tablet boot-unchecked; set_data; populate_data; echo unchecked > "$FAKE/unlock"
st boot > /dev/null 2>&1
check "passcode: at boot under another OP-TEE: temporary home, the state says the passcode cannot be checked (the pad stays away), the files are safe and how to fix it (the installer again, or bootloader align; turning the passcode off does not help: no such advice), no failed-unlock mark" \
  '[ "$(state OMK_STORAGE_STATE)" = fallback ] && [ "$(state OMK_STORAGE_ASK)" = passcode ] && [ "$(state OMK_STORAGE_PASSCODE_CHECK)" = unavailable ] && grep -q "safe and untouched" "$T/run/omarkable/storage.state" && grep -q "installer" "$T/run/omarkable/storage.state" && grep -q "bootloader align" "$T/run/omarkable/storage.state" && ! grep -q "fix is being tested" "$T/run/omarkable/storage.state" && ! grep -qi -e "Security > Passcode" -e "passcode off" "$T/run/omarkable/storage.state" && [ ! -e "$T/var/lib/omarkable/storage/unlock-failed" ]' "$T/run/omarkable/storage.state"
echo unchecked > "$FAKE/unlock"; : > "$FAKE/calls"
printf '246813\n' | st unlock > "$T/out" 2>&1; rc=$?
check "passcode: unlock under another OP-TEE tries nothing, counts nothing, says the files are safe and gives no turn-it-off advice" \
  '[ $rc != 0 ] && [ ! -e "$T/var/lib/omarkable/storage/passcode-tries" ] && ! called "token login" && grep -q "safe and untouched" "$T/out" && ! grep -qi -e "Security > Passcode" -e "passcode off" "$T/out"' "$T/out"
tablet boot-asks; set_data; populate_data; echo ask > "$FAKE/unlock"
st boot > /dev/null 2>&1
check "passcode: at boot the reMarkable asks: temporary home, the reason names omarkable-storage unlock, no failed-unlock mark (nothing was tried)" \
  '[ "$(state OMK_STORAGE_STATE)" = fallback ] && grep -q "asks for its passcode.*omarkable-storage unlock" "$T/run/omarkable/storage.state" && [ ! -e "$T/var/lib/omarkable/storage/unlock-failed" ]' "$T/run/omarkable/storage.state"
check "temporary home: without a saved copy it still gets sway and foot files that include omarkable's defaults (the output line)" \
  'grep -qx "include /usr/local/share/omarkable/config/sway/config" "$T/home/omk/.config/sway/config" && grep -qx "include=/usr/local/share/omarkable/config/foot/foot.ini" "$T/home/omk/.config/foot/foot.ini"'
echo "pass:246813" > "$FAKE/unlock"; : > "$FAKE/calls"
printf '246813\n' | st unlock > "$T/out" 2>&1; rc=$?
check "passcode: unlock reads it from stdin, opens the partition and moves the desktop to the real home" \
  '[ $rc = 0 ] && [ "$(state OMK_STORAGE_STATE)" = data ] && grep -q "^$T/home/omk $T/run/omarkable/data/omarkable/full-home/omk bind" "$FAKE/mounts"' "$T/out"
check "passcode: unlock puts it on no command line and in no log" \
  '! grep -q 246813 "$FAKE/calls" "$T/var/log/omarkable/storage.log" "$T/out"'
tablet unlock-wrong2; set_data; populate_data; echo "pass:246813" > "$FAKE/unlock"
printf '111111\n' | st unlock > "$T/out" 2>&1; rc=$?
check "passcode: a wrong one is refused with the reason, tried once, never again by itself" \
  '[ $rc = 6 ] && grep -q "did not accept that passcode" "$T/out" && [ "$(grep -c "^unshare" "$FAKE/calls")" = 1 ] && [ ! -e "$T/dev/mapper/omarkable-rmhome" ]' "$T/out"
printf '' | st unlock > "$T/out" 2>&1; rc=$?
check "passcode: unlock without one refuses and tries nothing" '[ $rc = 3 ] && [ "$(grep -c "^unshare" "$FAKE/calls")" = 1 ]' "$T/out"
tablet unlock-busy; set_data; populate_data; echo ask > "$FAKE/unlock"; st boot > /dev/null 2>&1
echo "pass:246813" > "$FAKE/unlock"; echo "$T/home/omk" > "$FAKE/umount-busy"
printf '246813\n' | st unlock > "$T/out" 2>&1
check "passcode: a temporary home still busy at the switch is not bound over and the state stays fallback (never data on a temporary home)" \
  '[ "$(state OMK_STORAGE_STATE)" = fallback ] && grep -q "temporary home was busy" "$T/run/omarkable/storage.state" && ! grep -q "^$T/home/omk $T/run/omarkable/data/omarkable/full-home/omk bind" "$FAKE/mounts"' "$T/run/omarkable/storage.state"

# The on-panel passcode pad (omarkable-lock, omarkable-firstrun-ui passcode) reads the ask and the tries
# left from the state, and hands the passcode to `omarkable-storage unlock` on stdin through sudo. The
# reMarkable's key store locks after 7 wrong passcodes in a row, so unlock stops after 3 wrong ones here
# (kept as a count on disk, never the passcode) until the passcode opened it or `retry`.
tablet pad-state; set_data; populate_data; echo ask > "$FAKE/unlock"; st boot > /dev/null 2>&1
check "pad: at boot the reMarkable asks: the state says so for the panel (OMK_STORAGE_ASK=passcode), 3 tries left" \
  '[ "$(state OMK_STORAGE_ASK)" = passcode ] && [ "$(state OMK_STORAGE_PASSCODE_LEFT)" = 3 ]' "$T/run/omarkable/storage.state"
tablet pad-329; set_data; populate_data; st boot > /dev/null 2>&1
check "pad: a homekey that never asks (3.29.1.0) puts no ask in the state, so no pad is shown" \
  '[ "$(state OMK_STORAGE_STATE)" = data ] && ! grep -q "OMK_STORAGE_ASK\|OMK_STORAGE_PASSCODE" "$T/run/omarkable/storage.state"' "$T/run/omarkable/storage.state"
tablet pad-cap; set_data; populate_data; echo ask > "$FAKE/unlock"; st boot > /dev/null 2>&1
echo "pass:246813" > "$FAKE/unlock"; : > "$FAKE/calls"
for i in 1 2 3; do printf '92837%s\n' "$i" | st unlock > "$T/out$i" 2>&1; echo $? > "$T/rc$i"; done
check "pad: each wrong passcode exits 6 and says the tries left on its own line (left=2, 1, 0)" \
  '[ "$(cat "$T/rc1" "$T/rc2" "$T/rc3" | tr -d "\n")" = 666 ] && grep -qx "left=2" "$T/out1" && grep -qx "left=1" "$T/out2" && grep -qx "left=0" "$T/out3"' "$T/out3"
check "pad: the state follows the tries left and still asks" \
  '[ "$(state OMK_STORAGE_PASSCODE_LEFT)" = 0 ] && [ "$(state OMK_STORAGE_ASK)" = passcode ] && [ "$(state OMK_STORAGE_STATE)" = fallback ]' "$T/run/omarkable/storage.state"
logins=$(grep -c "^token login" "$FAKE/calls")
printf '246813\n' | st unlock > "$T/out4" 2>&1; rc=$?
check "pad: after 3 wrong passcodes even the right one is refused (exit 7, says retry) without a login, so the reMarkable keeps 4 of its 7" \
  '[ $rc = 7 ] && [ "$logins" = 3 ] && [ "$(grep -c "^token login" "$FAKE/calls")" = 3 ] && [ ! -e "$T/dev/mapper/omarkable-rmhome" ] && grep -q "omarkable-storage retry" "$T/out4"' "$T/out4"
check "pad: the count on disk is a number only; no passcode in any file, log, command line or environment" \
  '[ "$(cat "$T/var/lib/omarkable/storage/passcode-tries")" = 3 ] && ! grep -rqs -e 246813 -e 92837 "$T/var" "$T/run" "$T/home" "$FAKE/calls" && ! grep -q ENV-LEAK "$FAKE/calls"'
echo ask > "$FAKE/unlock"; st retry > /dev/null 2>&1
check "pad: omarkable-storage retry forgets the count: 3 tries again" \
  '[ ! -e "$T/var/lib/omarkable/storage/passcode-tries" ] && [ "$(state OMK_STORAGE_PASSCODE_LEFT)" = 3 ] && [ ! -e "$T/run/omarkable/storage-unlock.lock" ]' "$T/run/omarkable/storage.state"
echo "pass:246813" > "$FAKE/unlock"
printf '928371\n' | st unlock > /dev/null 2>&1; printf '246813\n' | st unlock > "$T/out" 2>&1; rc=$?
check "pad: the right passcode after a wrong one opens the partition, the count goes, the ask leaves the state" \
  '[ $rc = 0 ] && [ ! -e "$T/var/lib/omarkable/storage/passcode-tries" ] && [ "$(state OMK_STORAGE_STATE)" = data ] && ! grep -q OMK_STORAGE_ASK "$T/run/omarkable/storage.state"' "$T/out"
# One unlock at a time (the pad and a terminal): the count is read and written under a lock, so two
# at once cannot spend more than the cap (Cerebras deep review, low); a lock left by a dead unlock is taken.
tablet pad-one; set_data; populate_data; echo ask > "$FAKE/unlock"; st boot > /dev/null 2>&1
echo "pass:246813" > "$FAKE/unlock"; : > "$FAKE/calls"
/bin/sleep 30 & live=$!
echo "$live" > "$T/run/omarkable/storage-unlock.lock"
printf '928371\n' | st unlock > "$T/out" 2>&1; rc=$?
echo ask > "$FAKE/unlock"; st retry > "$T/out2" 2>&1; rc2=$?
check "pad: while another unlock runs, unlock and retry refuse and try nothing" \
  '[ $rc = 3 ] && grep -q "another unlock" "$T/out" && [ $rc2 = 3 ] && ! grep -q "^token login" "$FAKE/calls" && [ ! -e "$T/var/lib/omarkable/storage/passcode-tries" ]' "$T/out"
kill "$live" 2>/dev/null; wait "$live" 2>/dev/null
echo "pass:246813" > "$FAKE/unlock"
printf '928371\n' | st unlock > "$T/out" 2>&1; rc=$?
check "pad: a lock left by an unlock that is gone is taken, and released after" \
  '[ $rc = 6 ] && [ ! -e "$T/run/omarkable/storage-unlock.lock" ] && [ "$(cat "$T/var/lib/omarkable/storage/passcode-tries")" = 1 ]' "$T/out"
check "pad: the session user may run exactly omarkable-storage unlock without a password, nothing else of it" \
  'grep -qx "omk ALL=(root) NOPASSWD: /usr/bin/omarkable-storage unlock" "$full/overlay/etc/sudoers.d/20-omarkable-full" && [ "$(grep -v "^#" "$full/overlay/etc/sudoers.d/20-omarkable-full" | grep -c omarkable-storage)" = 1 ]'

# A process left in the reMarkable root after the unlock is killed, and only such a process (its root
# read from one listing of every process's root, not one readlink per process: 1 s of every start).
tablet reap; set_data; populate_data
( /bin/sleep 30 > /dev/null 2>&1 & echo $! > "$FAKE/straggler" ); ( /bin/sleep 30 > /dev/null 2>&1 & echo $! > "$FAKE/other" )
straggler=$(cat "$FAKE/straggler"); other=$(cat "$FAKE/other")
mkdir -p "$T/proc/$straggler" "$T/proc/$other"
ln -s "$T/run/omarkable/storage-stock" "$T/proc/$straggler/root"; ln -s / "$T/proc/$other/root"
st boot > /dev/null 2>&1; /bin/sleep 0.2
check "boot: a process still running in the reMarkable root of the unlock is killed, no other" \
  '! kill -0 "$straggler" 2>/dev/null && kill -0 "$other" 2>/dev/null'
kill "$straggler" "$other" 2>/dev/null

# ---------------------------------------------------------------- the bar (low-space guard)
tablet bar; echo 120000 > "$FAKE/df-free"
check "bar: under 300 MB free in the slot it warns with the number, short enough for the bar" '[ "$(st bar | sed "s/^[^ ]* //")" = "117 MB" ]'
echo 900000 > "$FAKE/df-free"
check "bar: with enough space it prints nothing" '[ -z "$(st bar)" ]'
mkdir -p "$T/run/omarkable"; printf 'OMK_STORAGE_STATE=fallback\n' > "$T/run/omarkable/storage.state"
check "bar: a temporary home is shown" 'st bar | grep -q "temp home"'

# ---------------------------------------------------------------- setup
tablet setup; : > "$FAKE/session-active"
st setup > "$T/plan" 2>&1; rc=$?
check "setup: the dry run prints a plan id and the moves, copies nothing, writes no storage.env" \
  '[ $rc = 0 ] && grep -q "^PLAN_ID=" "$T/plan" && ! called rsync && [ ! -e "$T/etc/omarkable/storage.env" ] && [ ! -e "$T/run/omarkable/data/omarkable" ] && [ -f "$FAKE/session-active" ]' "$T/plan"
pid=$(sed -n 's/^PLAN_ID=//p' "$T/plan")
st setup --execute --plan-id 0000000000000000 --confirm "HOME root_b" > "$T/out" 2>&1; rc=$?
check "setup: a wrong plan id is refused (4)" '[ $rc = 4 ] && ! called rsync' "$T/out"
st setup --execute --plan-id "$pid" --confirm "home root_b" > "$T/out" 2>&1 </dev/null; rc=$?
check "setup: a wrong phrase is refused (5)" '[ $rc = 5 ] && ! called rsync' "$T/out"
echo "4242 4243" > "$FAKE/omk-pids"
st setup --execute --plan-id "$pid" --confirm "HOME root_b" > "$T/out" 2>&1; rc=$?
check "setup: refused while processes of omk still run after the desktop stopped; the desktop comes back" \
  '[ $rc = 3 ] && ! called rsync && [ -f "$FAKE/session-active" ] && [ ! -e "$T/etc/omarkable/storage.env" ]' "$T/out"
rm -f "$FAKE/omk-pids"
st setup --execute --plan-id "$pid" --confirm "HOME root_b" > "$T/out" 2>&1; rc=$?
H=$T/run/omarkable/data/omarkable/full-home/omk
check "setup: copies, verifies, writes storage.env=data, binds and restarts the desktop" \
  '[ $rc = 0 ] && called rsync && [ "$(sed -n "s/^OMK_STORAGE=//p" "$T/etc/omarkable/storage.env")" = data ] && grep -q "^$T/home/omk $H bind" "$FAKE/mounts" && [ -f "$FAKE/session-active" ] && grep -q "token and state files: 3 identical by sha256" "$T/out"' "$T/out"
check "setup: the token keeps its bytes and mode 0600 in the new home" \
  'cmp -s "$T/home/omk/.config/omarkable/rmsync/rmapi.conf" "$H/.config/omarkable/rmsync/rmapi.conf" && [ "$(PATH="$bin:$PATH" stat -c %a "$H/.config/omarkable/rmsync/rmapi.conf")" = 600 ]'
check "setup: the old copy stays in the slot; xochitl untouched; no incomplete marker left" \
  '[ -f "$T/home/omk/reMarkable/Notes/a.pdf" ] && xochitl_untouched && [ ! -e "$T/run/omarkable/data/omarkable/full-home/.omarkable-copy-incomplete" ] && [ -f "$T/var/lib/omarkable/storage/migrated.env" ]'
n_rsync=$(grep -c '^rsync' "$FAKE/calls")
st setup > "$T/out2" 2>&1; rc=$?
check "setup: run again, nothing to do and nothing copied" '[ $rc = 0 ] && grep -q "^NOTHING_TO_DO" "$T/out2" && [ "$(grep -c "^rsync" "$FAKE/calls")" = "$n_rsync" ]' "$T/out2"

tablet setup-keep; populate_data
st setup > "$T/plan" 2>&1; pid=$(sed -n 's/^PLAN_ID=//p' "$T/plan")
st setup --execute --plan-id "$pid" --confirm "HOME root_b" > "$T/out" 2>&1; rc=$?
check "setup: a home already on the data partition is kept, never overwritten by the slot's copy" \
  '[ $rc = 0 ] && grep -q "^keep: omarkable/full-home/omk already holds a home" "$T/plan" && ! called rsync && [ "$(cat "$T/run/omarkable/data/omarkable/full-home/omk/hello")" = "data home" ]' "$T/out"

tablet setup-foreign; mkdir -p "$T/run/omarkable/data/omarkable"
st setup > "$T/plan" 2>&1; rc=$?
check "setup: an omarkable directory without the marker is refused (3)" '[ $rc = 3 ] && grep -q "BLOCKED: omarkable/ on the data partition is not omarkable" "$T/plan"' "$T/plan"

tablet setup-copyfail; echo 1 > "$FAKE/rsync-fail"
st setup > "$T/plan" 2>&1; pid=$(sed -n 's/^PLAN_ID=//p' "$T/plan")
st setup --execute --plan-id "$pid" --confirm "HOME root_b" > "$T/out" 2>&1; rc=$?
check "setup: a failed copy leaves storage.env alone, binds nothing, keeps the incomplete marker (6)" \
  '[ $rc = 6 ] && [ ! -e "$T/etc/omarkable/storage.env" ] && ! grep -q "^$T/home/omk " "$FAKE/mounts" && [ -e "$T/run/omarkable/data/omarkable/full-home/.omarkable-copy-incomplete" ]' "$T/out"

# ---------------------------------------------------------------- free-old
migrated() {   # a tablet after setup
  tablet "$1"
  st setup > "$T/plan" 2>&1; pid=$(sed -n 's/^PLAN_ID=//p' "$T/plan")
  st setup --execute --plan-id "$pid" --confirm "HOME root_b" > "$T/setup.out" 2>&1
}
migrated free; : > "$FAKE/calls"
st free-old > "$T/plan" 2>&1; rc=$?
check "free-old: the dry run lists the rmsync checks and removes nothing" \
  '[ $rc = 0 ] && grep -q "will check: omarkable-rmsync status says paired" "$T/plan" && [ -f "$T/home/omk/reMarkable/Notes/a.pdf" ] && ! called omarkable-rmsync' "$T/plan"
pid=$(sed -n 's/^PLAN_ID=//p' "$T/plan")
echo "no (omarkable-rmsync pair)" > "$FAKE/rmsync-paired"
st free-old --execute --plan-id "$pid" --confirm "FREE root_b" > "$T/out" 2>&1; rc=$?
check "free-old: refused when the new home is not paired" '[ $rc = 3 ] && [ -f "$T/home/omk/reMarkable/Notes/a.pdf" ]' "$T/out"
rm "$FAKE/rmsync-paired"; echo 2 > "$FAKE/rmsync-new"
st free-old --execute --plan-id "$pid" --confirm "FREE root_b" > "$T/out" 2>&1; rc=$?
check "free-old: refused when a dry-run sync would download something" '[ $rc = 3 ] && [ -f "$T/home/omk/reMarkable/Notes/a.pdf" ]' "$T/out"
rm "$FAKE/rmsync-new"
(FAKE_ALL_DATA_DEV=1; export FAKE_ALL_DATA_DEV; st free-old) > "$T/plan2" 2>&1; rc=$?
check "free-old: refused when the old copy is not on the slot's filesystem (never the data partition)" \
  '[ $rc = 3 ] && grep -q "BLOCKED: the old copy is not on the slot" "$T/plan2" && [ -f "$H/hello" -o -f "$T/run/omarkable/data/omarkable/full-home/omk/reMarkable/Notes/a.pdf" ]' "$T/plan2"
NT=$T/run/omarkable/data/omarkable/full-home/omk/.config/omarkable/rmsync/rmapi.conf
printf 'devicetoken: another-device\nusertoken: fake-user-1\n' > "$NT"
st free-old > "$T/plan3" 2>&1; rc=$?
check "free-old: refused when the device token in the new home is not the old copy's" \
  '[ $rc = 3 ] && grep -q "BLOCKED: the reMarkable sync.s device token in the new home is not the one" "$T/plan3" && [ -f "$T/home/omk/reMarkable/Notes/a.pdf" ]' "$T/plan3"
# rmapi renews the user token beside the device token on every run: that alone is no reason to refuse
printf 'devicetoken: fake-device\nusertoken: fake-user-2-renewed\n' > "$NT"
st free-old > "$T/plan" 2>&1; pid=$(sed -n 's/^PLAN_ID=//p' "$T/plan")
st free-old --execute --plan-id "$pid" --confirm "FREE root_b" > "$T/out" 2>&1; rc=$?
check "free-old: after the user token was renewed, removes the slot's old copy and package cache, keeps the directories and the data copy" \
  '[ $rc = 0 ] && [ -d "$T/home/omk" ] && [ -z "$(ls -A "$T/home/omk")" ] && [ -z "$(ls -A "$T/var/cache/pacman/pkg")" ] && [ -f "$T/run/omarkable/data/omarkable/full-home/omk/reMarkable/Notes/a.pdf" ] && grep -q "^freed: slot free space" "$T/out" && xochitl_untouched' "$T/out"
st free-old > "$T/out2" 2>&1; rc=$?
check "free-old: run again, nothing to do" '[ $rc = 0 ] && grep -q "^NOTHING_TO_DO" "$T/out2"' "$T/out2"

tablet free-early
st free-old > "$T/out" 2>&1; rc=$?
check "free-old: refused before setup (the home is not on the data partition)" '[ $rc = 3 ] && [ -f "$T/home/omk/reMarkable/Notes/a.pdf" ]' "$T/out"

# ---------------------------------------------------------------- status
migrated status
st status > "$T/out" 2>&1
check "status: names where the home is and the slot's free space" 'grep -q "^state=data" "$T/out" && grep -q "^slot_free_mb=" "$T/out" && grep -q "/home/omarkable/full-home/omk on the reMarkable side" "$T/out"' "$T/out"
st status --json > "$T/out" 2>&1
check "status --json: one JSON object" 'python3 -c "import json,sys; d=json.load(open(sys.argv[1])); assert d[\"state\"]==\"data\" and d[\"low\"] is False" "$T/out"' "$T/out"

# ---------------------------------------------------------------- app directories on the data partition
# data-apps.txt in the slot (a test list here, with two entries that must be ignored)
apps_list() {
  mkdir -p "$T/usr/lib/omarkable/full"
  printf '# test list\n/opt/1Password  1password\n/usr/lib/openai-codex openai-codex\n/usr/lib/gcc gcc\n/etc/passwd evil\n/usr/lib/.. dots\n/usr/lib/a/b/c deep\n/usr /usr\n' > "$T/usr/lib/omarkable/full/data-apps.txt"
}
tablet apps; set_data; populate_data; apps_list
A=$T/run/omarkable/data/omarkable/full-apps
mkdir -p "$A/opt/1Password" "$T/opt/1Password"; echo elf > "$A/opt/1Password/1password"   # prepared on the data partition
mkdir -p "$T/usr/lib/gcc/aarch64"; echo cc1 > "$T/usr/lib/gcc/aarch64/cc1"                     # installed in the slot only
st boot > "$T/out" 2>&1; rc=$?
check "apps: boot binds an app directory kept on the data partition over its empty mount point in the slot" \
  '[ $rc = 0 ] && [ "$(state OMK_STORAGE_STATE)" = data ] && grep -q "^$T/opt/1Password $A/opt/1Password bind" "$FAKE/mounts"' "$FAKE/calls"
check "apps: a listed directory the slot does not have gets an empty one on the data partition, bound (pacman installs land there)" \
  '[ -d "$A/usr/lib/openai-codex" ] && grep -q "^$T/usr/lib/openai-codex $A/usr/lib/openai-codex bind" "$FAKE/mounts"' "$FAKE/mounts"
check "apps: a directory whose files are in the slot (none on the data partition) stays in the slot" \
  '! grep -q "^$T/usr/lib/gcc " "$FAKE/mounts" && [ -f "$T/usr/lib/gcc/aarch64/cc1" ] && [ ! -e "$A/usr/lib/gcc" ]' "$FAKE/mounts"
check "apps: entries outside /opt, /usr/lib, /usr/share and /usr/local/lib/omarkable, deeper ones or dot names are ignored" \
  '! grep -q -e "passwd" -e "/usr/lib/\.\." -e "/usr/lib/a/" -e "^$T/usr " "$FAKE/mounts" && [ ! -e "$A/etc" ] && [ ! -e "$A/usr/lib/a" ] && xochitl_untouched' "$FAKE/mounts"
check "lib: the list takes two levels (a font family directory), /usr/include and single files, a program in /usr/bin only as a file" \
  '[ "$(printf "/usr/share/fonts/noto-cjk noto-fonts-cjk\n/usr/include headers\n/opt/google/chrome/x y\n/usr/lib/claude-code claude-code file\n/usr/bin/gh github-cli file\n/usr/bin dir\n/usr/bin/x x\n" > "$T/l2"; omk_data_apps_list "$T/l2")" = "$(printf "/usr/share/fonts/noto-cjk noto-fonts-cjk dir\n/usr/include headers dir\n/usr/lib/claude-code claude-code file\n/usr/bin/gh github-cli file")" ]'
st status > "$T/out" 2>&1
check "apps: status says where each app directory lives" \
  'grep -q "^app: /opt/1Password (1password): data partition" "$T/out" && grep -q "^app: /usr/lib/gcc (gcc): slot" "$T/out"' "$T/out"
st boot > /dev/null 2>&1
check "apps: a second start binds nothing twice" '[ "$(grep -c "^$T/opt/1Password " "$FAKE/mounts")" = 1 ]' "$FAKE/mounts"
printf 'opt/1Password/libxul.so\n' | st apps-guard > "$T/out" 2>&1; rc=$?
check "apps guard: pacman may change an app directory that is bound" '[ $rc = 0 ]' "$T/out"
st shutdown > "$T/out" 2>&1
check "apps: shutdown unbinds the app directories and the home and closes the data partition" \
  '[ ! -s "$FAKE/mounts" ] && called "dmsetup remove omarkable-rmhome"' "$FAKE/calls"
printf 'opt/1Password/libxul.so\nusr/bin/1password\n' | st apps-guard > "$T/out" 2>&1; rc=$?
check "apps guard: refuses while the directory is not bound (pacman would fill the slot) and says why" \
  '[ $rc = 1 ] && grep -q "/opt/1Password" "$T/out" && grep -q "data partition" "$T/out"' "$T/out"
printf 'usr/bin/vim\nusr/share/vim/x\n' | st apps-guard > "$T/out" 2>&1; rc=$?
check "apps guard: a transaction that touches no listed directory passes" '[ $rc = 0 ]' "$T/out"
rm "$T/etc/omarkable/storage.env"
printf 'opt/1Password/libxul.so\n' | st apps-guard > "$T/out" 2>&1; rc=$?
check "apps guard: with the home in the slot (storage off) pacman installs into the slot as before" '[ $rc = 0 ]' "$T/out"

tablet apps-fail; set_data; populate_data; apps_list; echo fail > "$FAKE/unlock"
st boot > /dev/null 2>&1
check "apps: a failed unlock binds no app directory (the temporary home only)" \
  '! grep -q "/usr/lib/" "$FAKE/mounts" && [ "$(state OMK_STORAGE_STATE)" = fallback ]' "$FAKE/mounts"
tablet apps-busy; set_data; populate_data; apps_list; st boot > /dev/null 2>&1; echo "$T/usr/lib/openai-codex" > "$FAKE/umount-busy"
st shutdown > /dev/null 2>&1
check "apps: a busy app directory is left for systemd's final unmount; the data partition stays open under it" \
  '! called "dmsetup remove" && grep -q "^$T/usr/lib/openai-codex " "$FAKE/mounts" && ! grep -q "^$T/opt/1Password " "$FAKE/mounts"' "$FAKE/calls"

# omarkable-storage apps: the apps installed in the slot before the move go to the data partition
tablet apps-move; set_data; populate_data; apps_list
A=$T/run/omarkable/data/omarkable/full-apps
mkdir -p "$T/opt/1Password/browser" "$T/var/lib/pacman/local/1password-1.0-1"
echo xul > "$T/opt/1Password/libxul.so"; echo pref > "$T/opt/1Password/browser/omarkable.js"; ln -s libxul.so "$T/opt/1Password/libxul-link.so"
st boot > /dev/null 2>&1
check "apps move: boot leaves an app that is still in the slot where it is" \
  '! grep -q "^$T/opt/1Password " "$FAKE/mounts" && [ -f "$T/opt/1Password/libxul.so" ] && [ ! -e "$A/opt/1Password" ]' "$FAKE/mounts"
st apps > "$T/plan" 2>&1; rc=$?
check "apps move: the dry run lists the move with a plan id and copies nothing" \
  '[ $rc = 0 ] && grep -q "^PLAN_ID=" "$T/plan" && grep -q "would: copy /opt/1Password to omarkable/full-apps/opt/1Password" "$T/plan" && [ ! -e "$A/opt/1Password" ] && ! called rsync' "$T/plan"
pid=$(sed -n 's/^PLAN_ID=//p' "$T/plan")
st apps --execute --plan-id "$pid" --confirm "apps root_b" > "$T/out" 2>&1 </dev/null; rc=$?
check "apps move: a wrong phrase is refused (5)" '[ $rc = 5 ] && ! called rsync' "$T/out"
st apps --execute --plan-id "$pid" --confirm "APPS root_b" > "$T/out" 2>&1; rc=$?
check "apps move: copies, verifies, binds the copy over the slot's place and removes the slot's copy" \
  '[ $rc = 0 ] && [ -f "$A/opt/1Password/libxul.so" ] && [ -L "$A/opt/1Password/libxul-link.so" ] && grep -q "^$T/opt/1Password $A/opt/1Password bind" "$FAKE/mounts" && [ -d "$T/opt/1Password" ] && [ -z "$(ls -A "$T/opt/1Password")" ] && grep -q "slot free space" "$T/out" && xochitl_untouched' "$T/out"
check "apps move: the bind allows the sandbox helpers' setuid bit like the slot did, never device files" 'grep -q "remount,bind,suid,nodev $T/opt/1Password" "$FAKE/calls"' "$FAKE/calls"
st apps > "$T/out2" 2>&1; rc=$?
check "apps move: run again, nothing to do" '[ $rc = 0 ] && grep -q "^NOTHING_TO_DO" "$T/out2"' "$T/out2"
st status > "$T/out" 2>&1
check "apps move: status shows the app on the data partition" 'grep -q "^app: /opt/1Password (1password): data partition$" "$T/out"' "$T/out"

tablet apps-copyfail; set_data; populate_data; apps_list; mkdir -p "$T/opt/1Password"; echo xul > "$T/opt/1Password/libxul.so"
st boot > /dev/null 2>&1; echo 1 > "$FAKE/rsync-fail"
st apps > "$T/plan" 2>&1; pid=$(sed -n 's/^PLAN_ID=//p' "$T/plan")
st apps --execute --plan-id "$pid" --confirm "APPS root_b" > "$T/out" 2>&1; rc=$?
check "apps move: a failed copy binds nothing and keeps the slot's copy (6)" \
  '[ $rc = 6 ] && [ -f "$T/opt/1Password/libxul.so" ] && ! grep -q "^$T/opt/1Password " "$FAKE/mounts"' "$T/out"
tablet apps-early; apps_list
st apps > "$T/out" 2>&1; rc=$?
check "apps move: refused while the home is not on the data partition" '[ $rc = 3 ] && grep -q "BLOCKED: the home is not on the data partition" "$T/out"' "$T/out"

tablet apps-bar; set_data; apps_list; mkdir -p "$T/var/lib/pacman/local/1password-1.0-1" "$T/run/omarkable"
printf 'OMK_STORAGE_STATE=data\n' > "$T/run/omarkable/storage.state"
check "bar: an installed app whose directory is neither bound nor in the slot: the bar says the apps are unavailable" 'st bar | grep -q "no apps"'
printf 'OMK_STORAGE_STATE=fallback\n' > "$T/run/omarkable/storage.state"
check "bar: a temporary home says the apps are unavailable too" 'st bar | grep -q "temp home, no apps"'
mkdir -p "$T/opt/1Password"; echo x > "$T/opt/1Password/libxul.so"
printf 'opt/1Password/libxul.so\n' | st apps-guard > "$T/out" 2>&1; rc=$?
check "apps guard: an app still in the slot is updated in place, as before" '[ $rc = 0 ]' "$T/out"

# one large file (Claude Code's binary): bound over an empty file; pacman replaces it through the hooks
tablet apps-file; set_data; populate_data
mkdir -p "$T/usr/lib/omarkable/full" "$T/var/lib/pacman/local/claude-code-1.0-1"
printf '/usr/lib/claude-code claude-code file\n/opt/1Password 1password\n' > "$T/usr/lib/omarkable/full/data-apps.txt"
A=$T/run/omarkable/data/omarkable/full-apps
mkdir -p "$T/usr/lib"; printf 'ELF claude 1\n' > "$T/usr/lib/claude-code"; chmod 755 "$T/usr/lib/claude-code"
st boot > /dev/null 2>&1
check "apps file: boot leaves a file that is still in the slot where it is" '! grep -q "^$T/usr/lib/claude-code " "$FAKE/mounts" && [ -s "$T/usr/lib/claude-code" ]' "$FAKE/mounts"
st apps > "$T/plan" 2>&1; pid=$(sed -n 's/^PLAN_ID=//p' "$T/plan")
st apps --execute --plan-id "$pid" --confirm "APPS root_b" > "$T/out" 2>&1; rc=$?
check "apps file: apps copies it, leaves an empty file of the same mode in the slot and binds the copy over it" \
  '[ $rc = 0 ] && [ "$(cat "$A/usr/lib/claude-code")" = "ELF claude 1" ] && [ -f "$T/usr/lib/claude-code" ] && [ ! -s "$T/usr/lib/claude-code" ] && [ "$(PATH="$bin:$PATH" stat -c %a "$T/usr/lib/claude-code")" = 755 ] && grep -q "^$T/usr/lib/claude-code $A/usr/lib/claude-code bind" "$FAKE/mounts"' "$T/out"
st apps > "$T/out2" 2>&1
check "apps file: run again, nothing to do" 'grep -q "^NOTHING_TO_DO" "$T/out2"' "$T/out2"
printf 'usr/lib/claude-code\n' | st apps-guard > "$T/out" 2>&1; rc=$?
check "apps file: before pacman replaces it, the hook unbinds it (a mount point cannot be replaced)" \
  '[ $rc = 0 ] && ! grep -q "^$T/usr/lib/claude-code " "$FAKE/mounts" && called "umount -l $T/usr/lib/claude-code"' "$FAKE/calls"
printf 'ELF claude 2 newer\n' > "$T/usr/lib/claude-code"   # what pacman writes
st apps-post > "$T/out" 2>&1
check "apps file: after pacman, the new file moves to the data partition and is bound again; the slot keeps an empty file" \
  '[ "$(cat "$A/usr/lib/claude-code")" = "ELF claude 2 newer" ] && [ ! -s "$T/usr/lib/claude-code" ] && grep -q "^$T/usr/lib/claude-code " "$FAKE/mounts"' "$FAKE/calls"
printf 'usr/lib/claude-code\n' | st apps-guard > /dev/null 2>&1; rm -f "$T/usr/lib/claude-code"   # pacman -R
st apps-post > "$T/out" 2>&1
check "apps file: after pacman removed it, its copy on the data partition is removed too" '[ ! -e "$A/usr/lib/claude-code" ] && ! grep -q "claude-code" "$FAKE/mounts"' "$FAKE/mounts"

# ---------------------------------------------------------------- wiring
hook=$full/overlay/etc/pacman.d/hooks/00-omarkable-data-apps.hook
post=$full/overlay/etc/pacman.d/hooks/zz-omarkable-data-apps.hook
hook_dirs=$(sed -n 's:^Target = :/:p' "$hook" 2>/dev/null | sort)
list_dirs=$(sed 's/#.*//' "$full/lib/data-apps.txt" 2>/dev/null | awk 'NF >= 2 { print $1 ($3 == "file" ? "" : "/*") }' | sort)
post_files=$(sed -n 's:^Target = :/:p' "$post" 2>/dev/null | sort)
list_files=$(sed 's/#.*//' "$full/lib/data-apps.txt" 2>/dev/null | awk 'NF >= 3 && $3 == "file" { print $1 }' | sort)
check "wiring: data-apps.txt keeps Brave, 1Password, Codex, Claude Code, the compiler and KOReader on the data partition, and no Firefox (not shipped)" \
  '! grep -qi firefox "$full/lib/data-apps.txt" "$hook" "$post" && (for x in "/opt/brave-bin/*" "/opt/1Password/*" "/usr/lib/openai-codex/*" "/usr/lib/claude-code/*" "/usr/lib/gcc/*" "/usr/include/*" "/usr/local/lib/omarkable/koreader/*" /usr/bin/gh; do printf "%s\n" "$list_dirs" | grep -qxF -- "$x" || exit 1; done)'
check "wiring: the pacman hook after a transaction moves exactly data-apps.txt's files" \
  '[ -n "$list_files" ] && [ "$post_files" = "$list_files" ] && grep -q "^When = PostTransaction" "$post" && grep -q "^Exec = /usr/bin/omarkable-storage apps-post" "$post"'
check "wiring: the pacman hook guards exactly data-apps.txt's directories, before the transaction, and aborts on a refusal" \
  '[ -n "$list_dirs" ] && [ "$hook_dirs" = "$list_dirs" ] && grep -q "^When = PreTransaction" "$hook" && grep -q "^AbortOnFail" "$hook" && grep -q "^NeedsTargets" "$hook" && grep -q "^Exec = /usr/bin/omarkable-storage apps-guard" "$hook"'
check "wiring: the installer copies data-apps.txt into the slot beside the library" 'grep -q "omk-slot.sh omk-storage.sh data-apps.txt" "$full/install-full.sh"'
# The session starts beside omarkable-storage and waits for it in its script (full/tests/test-boot.sh
# covers the order); the stop order comes from omarkable-session-home.target.
check "wiring: the session only wants omarkable-storage, waits for it in its script, and stops before it" \
  'grep -q "^Wants=omarkable-storage.service" "$full/overlay/etc/systemd/system/omarkable-session.service" && ! grep -q "^Requires=omarkable-storage" "$full/overlay/etc/systemd/system/omarkable-session.service" && grep -q "systemctl start omarkable-storage.service" "$full/overlay/usr/lib/omarkable/full/session" && grep -q "^After=omarkable-storage.service" "$full/overlay/etc/systemd/system/omarkable-session-home.target" && grep -q "^Before=omarkable-session.service" "$full/overlay/etc/systemd/system/omarkable-session-home.target"'
check "wiring: the session script calls ensure-home before the desktop" 'grep -q "omarkable-storage ensure-home" "$full/overlay/usr/lib/omarkable/full/session"'
check "wiring: the installer enables omarkable-storage.service and copies the library into the slot" \
  'grep -q "^OMK_ENABLE_IN_FULL=.*omarkable-storage.service" "$full/install-full.sh" && grep -q "omk-slot.sh omk-storage.sh" "$full/install-full.sh"'
check "wiring: the service never blocks the start for long and releases the data partition at shutdown" \
  'grep -q "^TimeoutStartSec=150" "$full/overlay/etc/systemd/system/omarkable-storage.service" && grep -q "^ExecStop=/usr/bin/omarkable-storage shutdown" "$full/overlay/etc/systemd/system/omarkable-storage.service"'
# ---------------------------------------------------------------- after the unlock
# On a tablet with a reMarkable passcode the computer's installer ends (omarkable update --system,
# omarkable-left-out) while full mode's first screen still waits for the passcode, so the data partition
# (pacman's downloads, the large apps) is closed and both failed (bootalign2 F3, 2027-01-01). Each now
# keeps a job for after the unlock and says so; the unlock, or a session start with the files open,
# runs each once in the background. A tablet whose files open at start never keeps one.
cat > "$bin/systemd-run" <<'EOF'
#!/bin/sh
echo "systemd-run $*" >> "$FAKE/calls"
while [ $# -gt 0 ]; do case $1 in --*) shift ;; *) break ;; esac; done
exec "$OMK_TEST_BASH" "$@"
EOF
cat > "$bin/ip" <<'EOF'
#!/bin/sh
[ -f "$FAKE/offline" ] && exit 0
case $* in "route show default") echo "default via 10.0.0.1 dev wlan0" ;; esac
exit 0
EOF
cat > "$bin/setpriv" <<'EOF'
#!/bin/sh
echo "setpriv $*" >> "$FAKE/calls"
while [ $# -gt 0 ]; do [ "$1" = -- ] && { shift; break; }; shift; done
exec "$@"
EOF
# the notification runs with a cleared environment: the fake setpriv records its whole command line
printf '#!/bin/sh\nexit 0\n' > "$bin/notify-send"
chmod +x "$bin/systemd-run" "$bin/ip" "$bin/setpriv" "$bin/notify-send"
OMK_TEST_BASH=$BASH_BIN; export OMK_TEST_BASH
fake_jobs() {   # the two commands in the slot, recording each run; FAKE/fail-NAME makes one fail
  mkdir -p "$T/usr/local/bin"
  for j in update left-out; do
    printf '#!/bin/sh\necho "%s $*" >> "$FAKE/jobs"\necho "%s output"\n[ -f "$FAKE/fail-%s" ] && { echo "omarkable-%s: not finished: defaults" >&2; exit 1; }\nexit 0\n' \
      "$j" "$j" "$j" "$j" > "$T/usr/local/bin/omarkable-$j"
    chmod +x "$T/usr/local/bin/omarkable-$j"
  done
}
AU=var/lib/omarkable/storage/after-unlock
MSG="Your files are locked. This runs after you unlock with your reMarkable passcode."
tablet au-locked; set_data; populate_data; fake_jobs; echo ask > "$FAKE/unlock"; st boot > /dev/null 2>&1
st locked; rc=$?
check "after the unlock: locked while the reMarkable waits for its passcode (a temporary home)" '[ $rc = 0 ]'
st after-unlock add left-out > "$T/out1" 2>&1; rc1=$?
st after-unlock add system refresh > "$T/out2" 2>&1; rc2=$?
st after-unlock add system > "$T/out3" 2>&1; rc3=$?
check "after the unlock: each command keeps its job (a refresh asked once stays), exits 0 and says plainly the files are locked; nothing runs yet" \
  '[ "$rc1$rc2$rc3" = 000 ] && [ "$(cat "$T/out1")" = "$MSG" ] && [ "$(cat "$T/out3")" = "$MSG" ] && [ -f "$T/$AU/left-out" ] && [ "$(cat "$T/$AU/system")" = refresh ] && [ ! -e "$FAKE/jobs" ] && ! called systemd-run' "$T/out1"
st after-unlock add something > "$T/out" 2>&1; rc=$?
check "after the unlock: only the two known jobs are kept" '[ $rc = 2 ] && [ ! -e "$T/$AU/something" ]' "$T/out"
st status > "$T/out" 2>&1
check "after the unlock: status names the jobs that wait" 'grep -qx "after_unlock: system left-out (each runs once after unlock)" "$T/out"' "$T/out"
st ensure-home > /dev/null 2>&1
check "after the unlock: a session start on the temporary home runs nothing" '[ ! -e "$FAKE/jobs" ] && ! called systemd-run'
echo "pass:246813" > "$FAKE/unlock"; : > "$FAKE/calls"
printf '246813\n' | st unlock > "$T/out" 2>&1; rc=$?
check "after the unlock: the unlock opens the files and starts the kept jobs once, in the background (unit omarkable-after-unlock), the system update first as the installer ran them, and forgets them" \
  '[ $rc = 0 ] && [ "$(state OMK_STORAGE_STATE)" = data ] && [ "$(grep -c "^systemd-run .*--unit=omarkable-after-unlock .*_after-unlock-jobs" "$FAKE/calls")" = 1 ] && [ "$(cat "$FAKE/jobs")" = "$(printf "update system --yes --refresh\nleft-out --yes")" ] && [ ! -e "$T/$AU/system" ] && [ ! -e "$T/$AU/left-out" ]' "$T/var/log/omarkable/storage.log"
check "after the unlock: their own output goes to after-unlock.log; no notification when they succeed" \
  'grep -q "^update output" "$T/var/log/omarkable/after-unlock.log" && grep -q "^left-out output" "$T/var/log/omarkable/after-unlock.log" && ! called notify-send' "$T/var/log/omarkable/after-unlock.log"
: > "$FAKE/calls"; st ensure-home > /dev/null 2>&1
check "after the unlock: the next session start runs nothing again" '[ "$(wc -l < "$FAKE/jobs" | tr -d " ")" = 2 ] && ! called systemd-run'
tablet au-fail; set_data; populate_data; fake_jobs; echo ask > "$FAKE/unlock"; st boot > /dev/null 2>&1
st after-unlock add left-out > /dev/null 2>&1; : > "$FAKE/fail-left-out"
echo "pass:246813" > "$FAKE/unlock"; printf '246813\n' | st unlock > /dev/null 2>&1
check "after the unlock: a job that fails shows a notification on the desktop, as its user, with its own last line, the log and how to run it again; it is not run again by itself" \
  'called "setpriv --reuid=$TUID .* notify-send -a omarkable -u critical" && grep -q "not finished: defaults" "$FAKE/calls" && grep -q "^Details: /var/log/omarkable/after-unlock.log" "$FAKE/calls" && grep -q "^Try again in a terminal: sudo omarkable-left-out" "$FAKE/calls" && [ ! -e "$T/$AU/left-out" ] && grep -q "after-unlock: left-out failed" "$T/var/log/omarkable/storage.log"' "$FAKE/calls"
tablet au-session; set_data; populate_data; fake_jobs; st boot > /dev/null 2>&1
mkdir -p "$T/$AU" && : > "$T/$AU/left-out"
st ensure-home > /dev/null 2>&1
check "after the unlock: a session start with the files open runs a job kept before a restart" '[ "$(cat "$FAKE/jobs" 2>/dev/null)" = "left-out --yes" ] && called systemd-run'
tablet au-never; set_data; populate_data; fake_jobs; st boot > /dev/null 2>&1
st locked; rc=$?
st ensure-home > /dev/null 2>&1
check "after the unlock: a tablet whose files open at start (no passcode) is never locked and keeps or runs nothing" \
  '[ $rc = 1 ] && [ "$(state OMK_STORAGE_STATE)" = data ] && [ ! -e "$T/$AU" ] && ! called systemd-run && [ ! -e "$FAKE/jobs" ]'
tablet au-slot; fake_jobs; st boot > /dev/null 2>&1; st locked; rc=$?
check "after the unlock: a home kept in the slot is never locked" '[ $rc = 1 ]'
# ---- review bootcheck5 L4, L5 and the surviving mutants S3, S5, S6, S9
LOCKF=run/omarkable/after-unlock.lock
# L4: a job whose command finds the files closed again keeps itself again (it exits 0 with the message):
# the log must not call it finished
tablet au-again; set_data; populate_data; fake_jobs; st boot > /dev/null 2>&1
mkdir -p "$T/$AU" && : > "$T/$AU/system"
# (the files really closed: the state says so, as after the command's own check)
printf '#!/bin/sh\necho "update $*" >> "$FAKE/jobs"\n: > "%s/%s/system"\nsed "s/^OMK_STORAGE_STATE=.*/OMK_STORAGE_STATE=fallback/" "%s/run/omarkable/storage.state" > "%s/st.x" && mv "%s/st.x" "%s/run/omarkable/storage.state"\necho "%s"\nexit 0\n' "$T" "$AU" "$T" "$T" "$T" "$T" "$MSG" > "$T/usr/local/bin/omarkable-update"
st _after-unlock-jobs > /dev/null 2>&1
check "after the unlock: a job that kept itself again (the files closed while it started) is logged as waiting again, not as finished, and no failure is shown" \
  'grep -q "after-unlock: system waits again" "$T/var/log/omarkable/storage.log" && ! grep -q "after-unlock: system finished" "$T/var/log/omarkable/storage.log" && [ -f "$T/$AU/system" ] && ! called notify-send && [ "$(grep -c "^update" "$FAKE/jobs")" = 1 ]' "$T/var/log/omarkable/storage.log"
# review bootcheck6 L-B1: a job asked for again while the runner runs it (the files still open) runs once
# more in the same run, not after the next unlock
tablet au-readd; set_data; populate_data; fake_jobs; st boot > /dev/null 2>&1
mkdir -p "$T/$AU" && : > "$T/$AU/system"
printf '#!/bin/sh\necho "update $*" >> "$FAKE/jobs"\n[ -e "%s/readd.done" ] || { : > "%s/readd.done"; : > "%s/%s/system"; }\nexit 0\n' "$T" "$T" "$T" "$AU" > "$T/usr/local/bin/omarkable-update"
st _after-unlock-jobs > /dev/null 2>&1
check "after the unlock (L-B1): a job asked for again while it ran, with the files still open, runs once more in the same run" \
  '[ "$(grep -c "^update system" "$FAKE/jobs")" = 2 ] && [ ! -e "$T/$AU/system" ] && grep -q "after-unlock: system finished" "$T/var/log/omarkable/storage.log" && ! called notify-send' "$T/var/log/omarkable/storage.log"
# L-B1: a job asked for while a later one runs (system during left-out) runs in the same run too
tablet au-readd2; set_data; populate_data; fake_jobs; st boot > /dev/null 2>&1
mkdir -p "$T/$AU" && : > "$T/$AU/left-out"
printf '#!/bin/sh\necho "left-out $*" >> "$FAKE/jobs"\n: > "%s/%s/system"\nexit 0\n' "$T" "$AU" > "$T/usr/local/bin/omarkable-left-out"
st _after-unlock-jobs > /dev/null 2>&1
check "after the unlock (L-B1): a job asked for while another one runs starts in the same run" \
  '[ "$(cat "$FAKE/jobs")" = "$(printf "left-out --yes\nupdate system --yes")" ] && [ ! -e "$T/$AU/system" ]' "$T/var/log/omarkable/storage.log"
# L-B1: bounded: a job that asks for itself on every run (the files open) runs at most 3 times, then
# waits for the next unlock or session start, and says so
tablet au-readd3; set_data; populate_data; fake_jobs; st boot > /dev/null 2>&1
mkdir -p "$T/$AU" && : > "$T/$AU/system"
printf '#!/bin/sh\necho "update $*" >> "$FAKE/jobs"\n: > "%s/%s/system"\nexit 0\n' "$T" "$AU" > "$T/usr/local/bin/omarkable-update"
st _after-unlock-jobs > /dev/null 2>&1
check "after the unlock (L-B1): a job that asks for itself every time runs at most 3 times in one run, then waits" \
  '[ "$(grep -c "^update system" "$FAKE/jobs")" = 3 ] && [ -f "$T/$AU/system" ] && grep -q "after-unlock: system was asked for again; it waits for the next unlock or session start" "$T/var/log/omarkable/storage.log"' "$T/var/log/omarkable/storage.log"
# L4: a stale lock file naming a live process (a PID reused after a crash) does not skip the run
tablet au-pid; set_data; populate_data; fake_jobs; st boot > /dev/null 2>&1
mkdir -p "$T/$AU" && : > "$T/$AU/left-out"; echo $$ > "$T/$LOCKF"
st _after-unlock-jobs > /dev/null 2>&1
check "after the unlock: a lock file left with a live PID in it (PID reuse) does not skip the run" '[ "$(cat "$FAKE/jobs" 2>/dev/null)" = "left-out --yes" ]' "$T/var/log/omarkable/storage.log"
# S6: while a runner holds the lock, a second runs nothing
mkdir -p "$T/$AU" && : > "$T/$AU/left-out"; : > "$FAKE/jobs"
( flock 9 && st _after-unlock-jobs > /dev/null 2>&1 ) 9> "$T/$LOCKF"
check "after the unlock: a second runner while one holds the lock runs nothing" \
  '[ ! -s "$FAKE/jobs" ] && [ -f "$T/$AU/left-out" ] && grep -q "after-unlock: already running" "$T/var/log/omarkable/storage.log"' "$T/var/log/omarkable/storage.log"
# L4: an add waits for the jobs' lock (two adds at once could drop a refresh): held past the wait, nothing
# is written and the caller is told
tablet au-addlock; set_data; populate_data; fake_jobs; echo ask > "$FAKE/unlock"; st boot > /dev/null 2>&1
mkdir -p "$T/$AU"; printf 'refresh\n' > "$T/$AU/system"
( export OMK_STORAGE_AU_LOCK_WAIT=1; flock 8 && st after-unlock add system > "$T/out" 2>&1; echo $? > "$T/rc" ) 8> "$T/$AU/.lock"
check "after the unlock: an add waits for the jobs' lock and writes nothing while another holds it" \
  '[ "$(cat "$T/rc")" = 6 ] && [ "$(cat "$T/$AU/system")" = refresh ] && grep -q "could not keep the job" "$T/out"' "$T/out"
st after-unlock add system > /dev/null 2>&1
check "after the unlock: with the lock free the add keeps the job, and the refresh asked for before stays" '[ "$(cat "$T/$AU/system")" = refresh ]'
# S3: the files close while the first job runs: the next job waits (each job checks the state itself)
tablet au-close; set_data; populate_data; fake_jobs; st boot > /dev/null 2>&1
mkdir -p "$T/$AU" && : > "$T/$AU/system" && : > "$T/$AU/left-out"
printf '#!/bin/sh\necho "update $*" >> "$FAKE/jobs"\nsed "s/^OMK_STORAGE_STATE=.*/OMK_STORAGE_STATE=fallback/" "%s/run/omarkable/storage.state" > "%s/st.x" && mv "%s/st.x" "%s/run/omarkable/storage.state"\nexit 0\n' "$T" "$T" "$T" "$T" > "$T/usr/local/bin/omarkable-update"
st _after-unlock-jobs > /dev/null 2>&1
check "after the unlock: when the files close during a job, the next one is not run and stays kept" \
  '[ "$(cat "$FAKE/jobs")" = "update system --yes" ] && [ -f "$T/$AU/left-out" ] && grep -q "after-unlock: the files are closed again; left-out waits" "$T/var/log/omarkable/storage.log"' "$T/var/log/omarkable/storage.log"
# S9: an add while the files are open already starts the run at once and says nothing about a lock
tablet au-open; set_data; populate_data; fake_jobs; st boot > /dev/null 2>&1; : > "$FAKE/calls"
st after-unlock add left-out > "$T/out" 2>&1; rc=$?
check "after the unlock: an add while the files are open starts the jobs at once, with no locked message" \
  '[ $rc = 0 ] && called "systemd-run .*--unit=omarkable-after-unlock" && ! grep -q "locked" "$T/out"' "$T/out"
# S5: add refuses a user that is not root on a tablet (no test tree), before anything else
OMK_STORAGE_LIB=$lib "$BASH_BIN" "$tool" after-unlock add system > "$work/au-user" 2>&1; rc=$?
check "after the unlock: add refuses a user that is not root" '[ $rc = 3 ] && grep -q "refused: run as root" "$work/au-user"' "$work/au-user"
# L5: under another OP-TEE (no unlock can happen until the bootloader is copied) the message says to run
# the installer again first, and promises no unlock before that
tablet au-nocheck; set_data; populate_data; fake_jobs; echo unchecked > "$FAKE/unlock"; st boot > /dev/null 2>&1
st after-unlock add system > "$T/out" 2>&1; rc=$?
check "after the unlock: on a tablet whose key store cannot check the passcode the message says to run the installer again first" \
  '[ $rc = 0 ] && [ "$(state OMK_STORAGE_PASSCODE_CHECK)" = unavailable ] && grep -q "Run the installer again on your computer and answer yes to the bootloader question" "$T/out" && ! grep -qx "$MSG" "$T/out" && [ -f "$T/$AU/system" ]' "$T/out"

# ---- review bootcheck6: the surviving mutants N12, N14
# N12: the runner takes a job only under the jobs' lock: while an add holds it past the wait, the runner
# runs nothing and the job stays kept
tablet au-takelock; set_data; populate_data; fake_jobs; st boot > /dev/null 2>&1
mkdir -p "$T/$AU" && : > "$T/$AU/system"; : > "$FAKE/jobs"
( export OMK_STORAGE_AU_LOCK_WAIT=1; flock 8 && st _after-unlock-jobs > /dev/null 2>&1 ) 8> "$T/$AU/.lock"
check "after the unlock: the runner takes no job while another holds the jobs' lock, and the job stays kept" \
  '[ ! -s "$FAKE/jobs" ] && [ -f "$T/$AU/system" ] && grep -q "after-unlock: system.s file is busy; it waits" "$T/var/log/omarkable/storage.log"' "$T/var/log/omarkable/storage.log"
# N14: a job never holds the runner's lock (fd 9): nothing it leaves running can keep later runs out
tablet au-fd9; set_data; populate_data; fake_jobs; st boot > /dev/null 2>&1
mkdir -p "$T/$AU" && : > "$T/$AU/left-out"
printf '#!/bin/sh\nif (: >&9) 2>/dev/null; then echo fd9-open >> "$FAKE/jobs"; else echo fd9-closed >> "$FAKE/jobs"; fi\nexit 0\n' > "$T/usr/local/bin/omarkable-left-out"
st _after-unlock-jobs > /dev/null 2>&1
check "after the unlock: a job runs without the runner's lock descriptor (fd 9)" '[ "$(cat "$FAKE/jobs" 2>/dev/null)" = fd9-closed ]' "$T/var/log/omarkable/storage.log"

# ---------------------------------------------------------------- Tailscale's state on the data partition
# leftout (2027-01-01): /var/lib/tailscale lived on the slot, so every reinstall logged the owner out of his
# tailnet and added a new node. Now it lives in omarkable/full-state/var/lib/tailscale on the data partition,
# bound over the slot's directory at start (like the home and the apps), and removed only with REMOVE DATA.
TS=/var/lib/tailscale
ts_slot() {   # the slot's own state, as tailscaled wrote it before this change
  mkdir -p "$T$TS/profiles"; chmod 0700 "$T$TS"
  printf '{"_machinekey":"privkey:abc","_current-profile":"p1"}\n' > "$T$TS/tailscaled.state"; chmod 0600 "$T$TS/tailscaled.state"
  echo "derp" > "$T$TS/derpmap.cached.json"; echo "prof" > "$T$TS/profiles/p1"
}
ts_sum() { (cd "$1" && find . -type f | LC_ALL=C sort | while IFS= read -r f; do printf '%s ' "$f"; cat "$f"; done) | cksum; }
ts_data() { S=$T/run/omarkable/data/omarkable/full-state$TS; }
tablet ts-migrate; set_data; populate_data; ts_slot; ts_data
want=$(ts_sum "$T$TS")
st boot > "$T/out" 2>&1; rc=$?
check "tailscale: the first start after the change copies the slot's state to the data partition, identical, mode 0700" \
  '[ $rc = 0 ] && [ -f "$S/tailscaled.state" ] && [ "$(ts_sum "$S")" = "$want" ] && [ "$(stat -c %a "$S")" = 700 ] && [ "$(stat -c %a "$S/tailscaled.state")" = 600 ]' "$T/var/log/omarkable/storage.log"
check "tailscale: it is bound over /var/lib/tailscale, without suid, devices or programs" \
  'grep -q "^$T$TS $S bind" "$FAKE/mounts" && grep -q "remount,bind,nosuid,nodev,noexec $T$TS" "$FAKE/calls"' "$FAKE/calls"
# (the fake bind shows the source only over an empty directory: the slot's directory was emptied first)
check "tailscale: the slot keeps no copy of the node key once the data partition holds the verified one" \
  '[ -L "$T$TS" ] && grep -q "state: $TS copied to the data partition" "$T/var/log/omarkable/storage.log"' "$T/var/log/omarkable/storage.log"
st boot > /dev/null 2>&1
check "tailscale: a second start binds once and copies nothing again" \
  '[ "$(grep -c "^$T$TS " "$FAKE/mounts")" = 1 ] && [ "$(grep -c "copied to the data partition" "$T/var/log/omarkable/storage.log")" = 1 ]' "$FAKE/mounts"
st state-ready > "$T/out" 2>&1; rc=$?
check "tailscale: state-ready says yes once it is bound" '[ $rc = 0 ]' "$T/out"
st status > "$T/out" 2>&1
check "tailscale: status says where its state lives" 'grep -q "^system_state: $TS (tailscale): data partition" "$T/out"' "$T/out"
st shutdown > /dev/null 2>&1
check "tailscale: shutdown unbinds it with the rest" '! grep -q "^$T$TS " "$FAKE/mounts"' "$FAKE/mounts"

tablet ts-reinstall; set_data; populate_data; ts_data
mkdir -p "$S"; chmod 0700 "$S"; echo '{"_machinekey":"privkey:kept"}' > "$S/tailscaled.state"
st boot > "$T/out" 2>&1
check "tailscale: after a reinstall (empty slot) the kept state is bound: the same node, still logged in" \
  'grep -q "^$T$TS $S bind" "$FAKE/mounts" && grep -q kept "$S/tailscaled.state" && ! grep -q "copied to the data partition" "$T/var/log/omarkable/storage.log"' "$FAKE/mounts"

tablet ts-both; set_data; populate_data; ts_slot; ts_data
mkdir -p "$S"; chmod 0700 "$S"; echo '{"_machinekey":"privkey:kept"}' > "$S/tailscaled.state"
st boot > "$T/out" 2>&1
check "tailscale: a slot copy that differs from the kept one is never deleted; the kept one is used, the log says so" \
  'grep -q "^$T$TS $S bind" "$FAKE/mounts" && grep -q abc "$T$TS/tailscaled.state" && grep -q kept "$S/tailscaled.state" && grep -q "differs" "$T/var/log/omarkable/storage.log"' "$T/var/log/omarkable/storage.log"

tablet ts-fresh; set_data; populate_data; ts_data
st boot > /dev/null 2>&1
check "tailscale: a tablet that never ran it gets an empty 0700 directory on the data partition, bound (the first login lands there)" \
  '[ -d "$S" ] && [ "$(stat -c %a "$S")" = 700 ] && grep -q "^$T$TS $S bind" "$FAKE/mounts"' "$FAKE/mounts"

tablet ts-slotmode; ts_slot
st state-ready > "$T/out" 2>&1; rc=$?
check "tailscale: with the home in the slot (storage.env slot) its state stays in the slot and tailscaled starts as before" \
  '[ $rc = 0 ] && ! grep -q "$TS" "$FAKE/mounts" && [ -f "$T$TS/tailscaled.state" ]' "$T/out"

# A passcode tablet before the unlock: tailscaled does not start (state-ready says no, so systemd skips it); it
# starts once the passcode opens the files. Never on the slot's old copy, never as a new node.
tablet ts-passcode; set_data; populate_data; ts_slot; ts_data; echo ask > "$FAKE/unlock"; : > "$FAKE/enabled-tailscaled"
want=$(ts_sum "$T$TS")
st boot > /dev/null 2>&1
st state-ready > "$T/out" 2>&1; rc=$?
check "tailscale: before the passcode, state-ready exits 1 (systemd skips tailscaled), says why, moves and binds nothing" \
  '[ $rc = 1 ] && grep -q "passcode" "$T/out" && ! grep -q "$TS" "$FAKE/mounts" && [ "$(ts_sum "$T$TS")" = "$want" ] && [ ! -e "$S" ]' "$T/out"
echo "pass:246813" > "$FAKE/unlock"; : > "$FAKE/calls"
printf '246813\n' | st unlock > "$T/out" 2>&1; rc=$?
check "tailscale: the unlock moves the state, binds it and starts tailscaled (enabled, not running)" \
  '[ $rc = 0 ] && grep -q "^$T$TS $S bind" "$FAKE/mounts" && [ "$(ts_sum "$S")" = "$want" ] && called "systemctl start --no-block tailscaled.service"' "$FAKE/calls"
check "tailscale: the log says the start was queued, not that tailscaled started (--no-block)" \
  'grep -q "tailscaled: its start is queued" "$T/var/log/omarkable/storage.log" && ! grep -q "tailscaled started" "$T/var/log/omarkable/storage.log"' "$T/var/log/omarkable/storage.log"
tablet ts-passcode-off; set_data; populate_data; echo ask > "$FAKE/unlock"
st boot > /dev/null 2>&1; echo "pass:246813" > "$FAKE/unlock"
printf '246813\n' | st unlock > /dev/null 2>&1
check "tailscale: the unlock starts no tailscaled the owner never turned on" '! called "start --no-block tailscaled"' "$FAKE/calls"
# review tsstate (deep, low): retry after a failed unlock opens the files too, so it starts tailscaled as the unlock does
tablet ts-retry; set_data; populate_data; ts_slot; ts_data; echo fail > "$FAKE/unlock"; : > "$FAKE/enabled-tailscaled"
st boot > /dev/null 2>&1; echo ok > "$FAKE/unlock"; : > "$FAKE/calls"
st retry > "$T/out" 2>&1; rc=$?
check "tailscale: retry binds the state and starts tailscaled (enabled, not running)" \
  '[ $rc = 0 ] && grep -q "^$T$TS $S bind" "$FAKE/mounts" && called "systemctl start --no-block tailscaled.service"' "$FAKE/calls"

# An update that brings this change restarts a running tailscaled before any restart of the tablet: its
# ExecCondition (state-ready) moves and binds the state then, with the data partition already open.
tablet ts-live; set_data; populate_data; ts_data
st boot > /dev/null 2>&1; "$bin/umount" "$T$TS"; rm -rf "$T/run/omarkable/data/omarkable/full-state"; ts_slot
want=$(ts_sum "$T$TS")
st state-ready > "$T/out" 2>&1; rc=$?
check "tailscale: state-ready on an open data partition moves and binds the state at once (the update's restart)" \
  '[ $rc = 0 ] && grep -q "^$T$TS $S bind" "$FAKE/mounts" && [ "$(ts_sum "$S")" = "$want" ]' "$T/var/log/omarkable/storage.log"
check "tailscale: inside its ExecCondition (tailscaled starting, not running) nothing is stopped or started" \
  '! called "systemctl stop tailscaled" && ! called "systemctl start --no-block tailscaled"' "$FAKE/calls"

# smoke12 S1: the first update to this build restarted tailscaled (the app's configs-only install) while the old
# omarkable-storage answered 'unknown command', so it ran on the slot's unbound copy; a later state-ready then
# moved and bound the state UNDER the running daemon (it kept writing to the removed slot copy). A running
# tailscaled is stopped first, the state moved (copy, compare, sync, bind), and then it is started again.
line_of() { grep -n -- "$1" "$FAKE/calls" | head -n 1 | cut -d: -f1; }
tablet ts-running; set_data; populate_data; ts_data
st boot > /dev/null 2>&1; "$bin/umount" "$T$TS"; rm -rf "$T/run/omarkable/data/omarkable/full-state"; ts_slot
want=$(ts_sum "$T$TS"); : > "$FAKE/active-tailscaled"; : > "$FAKE/calls"
st state-ready > "$T/out" 2>&1; rc=$?
ls_stop=$(line_of "systemctl stop tailscaled.service"); ls_bind=$(line_of "mount --bind $S $T$TS")
ls_start=$(line_of "systemctl start --no-block tailscaled.service")
check "tailscale: a running tailscaled is stopped before its state moves and binds, and started again after" \
  '[ $rc = 0 ] && [ -n "$ls_stop" ] && [ -n "$ls_bind" ] && [ -n "$ls_start" ] && [ "$ls_stop" -lt "$ls_bind" ] && [ "$ls_bind" -lt "$ls_start" ] && [ "$(ts_sum "$S")" = "$want" ]' "$FAKE/calls"
check "tailscale: the log says tailscaled was stopped for the move and its start queued again" \
  'grep -q "state: tailscaled stopped" "$T/var/log/omarkable/storage.log" && grep -q "tailscaled: its start is queued again" "$T/var/log/omarkable/storage.log"' "$T/var/log/omarkable/storage.log"
tablet ts-running-stopfail; set_data; populate_data; ts_data
st boot > /dev/null 2>&1; "$bin/umount" "$T$TS"; rm -rf "$T/run/omarkable/data/omarkable/full-state"; ts_slot
want=$(ts_sum "$T$TS"); : > "$FAKE/active-tailscaled"; : > "$FAKE/stop-fail-tailscaled"
st state-ready > "$T/out" 2>&1; rc=$?
check "tailscale: a running tailscaled that cannot be stopped: nothing moves or binds under it, state-ready exits 1" \
  '[ $rc = 1 ] && ! grep -q "^$T$TS " "$FAKE/mounts" && [ "$(ts_sum "$T$TS")" = "$want" ] && [ ! -e "$S" ] && grep -q "could not be stopped" "$T/var/log/omarkable/storage.log"' "$T/var/log/omarkable/storage.log"
rm -f "$FAKE/active-tailscaled" "$FAKE/stop-fail-tailscaled"

# review rel12s (low): a move that fails after the stop leaves the state in the slot; the tailscaled that ran on it
# runs on it again (its ExecCondition lets it start there once), and the next start asks for the move again
tablet ts-running-movefail; set_data; populate_data; ts_data
st boot > /dev/null 2>&1; "$bin/umount" "$T$TS"; rm -rf "$T/run/omarkable/data/omarkable/full-state"; ts_slot
want=$(ts_sum "$T$TS"); mkdir -p "${S%/*/*}"; : > "${S%/*}"   # a file where the copy's parent goes: the copy fails
: > "$FAKE/active-tailscaled"; : > "$FAKE/calls"
st state-ready > "$T/out" 2>&1; rc=$?
check "tailscale: a move that fails after the stop keeps the slot's copy and queues the start again" \
  '[ $rc = 1 ] && [ "$(ts_sum "$T$TS")" = "$want" ] && ! grep -q "^$T$TS " "$FAKE/mounts" && called "systemctl start --no-block tailscaled.service" && [ -e "$T/run/omarkable/tailscaled-slot-once" ]' "$T/var/log/omarkable/storage.log"
rm -f "$FAKE/active-tailscaled"   # its ExecCondition: the unit activating, no daemon yet
st state-ready > "$T/out" 2>&1; rc=$?
check "tailscale: its ExecCondition then lets it start on the slot's copy, once" \
  '[ $rc = 0 ] && [ ! -e "$T/run/omarkable/tailscaled-slot-once" ] && ! grep -q "^$T$TS " "$FAKE/mounts" && grep -q "starts on the slot.s copy once more" "$T/var/log/omarkable/storage.log"' "$T/var/log/omarkable/storage.log"
st state-ready > "$T/out" 2>&1; rc=$?
check "tailscale: the next start asks for the move again (fail closed)" '[ $rc = 1 ]' "$T/out"
rm -f "${S%/*}"
tablet ts-running-bindfail; set_data; populate_data; ts_data
st boot > /dev/null 2>&1; "$bin/umount" "$T$TS"; rm -rf "$T/run/omarkable/data/omarkable/full-state"; ts_slot
echo "$T$TS" > "$FAKE/mount-fail"; : > "$FAKE/active-tailscaled"
st state-ready > "$T/out" 2>&1; rc=$?
check "tailscale: a bind that fails after the move (the slot's directory now empty) is never started on" \
  '[ $rc = 1 ] && [ ! -e "$T/run/omarkable/tailscaled-slot-once" ]' "$T/var/log/omarkable/storage.log"
rm -f "$FAKE/mount-fail" "$FAKE/active-tailscaled"

# review bootcheck10 (S3 survived): a bound state whose options findmnt cannot read is not ready (fail closed)
tablet ts-findmnt; set_data; populate_data; ts_slot; ts_data
st boot > /dev/null 2>&1
st state-ready > /dev/null 2>&1; rc0=$?
: > "$FAKE/findmnt-fail"
st state-ready > "$T/out" 2>&1; rc=$?
rm -f "$FAKE/findmnt-fail"
check "tailscale: a bound state whose mount options cannot be read (findmnt fails) is not ready" \
  '[ $rc0 = 0 ] && [ $rc = 1 ] && grep -q "^$T$TS $S bind" "$FAKE/mounts"' "$T/out"

tablet ts-bindfail; set_data; populate_data; ts_slot; ts_data; echo "$T$TS" > "$FAKE/mount-fail"
want=$(ts_sum "$T$TS")
st boot > /dev/null 2>&1
st state-ready > "$T/out" 2>&1; rc=$?
check "tailscale: a bind that fails keeps tailscaled from starting on an empty slot directory; the verified copy stays" \
  '[ $rc = 1 ] && [ "$(ts_sum "$S")" = "$want" ]' "$T/out"

# review tsstate (deep, low): a bind that cannot be made nosuid, nodev, noexec is unbound again and not used
tablet ts-remountfail; set_data; populate_data; ts_slot; ts_data; echo "$T$TS" > "$FAKE/remount-fail"
st boot > /dev/null 2>&1
st state-ready > "$T/out" 2>&1; rc=$?
check "tailscale: a bind whose nosuid, nodev, noexec remount fails is unbound, logged, and state-ready says no" \
  '[ $rc = 1 ] && called "mount --bind $S $T$TS" && called "umount $T$TS" && ! grep -q "^$T$TS " "$FAKE/mounts" && grep -q "state: $TS: the bind could not be made nosuid, nodev, noexec; unbound again" "$T/var/log/omarkable/storage.log"' "$T/var/log/omarkable/storage.log"

tablet ts-copyfail; set_data; populate_data; ts_slot; ts_data; : > "$FAKE/rsync-fail"
want=$(ts_sum "$T$TS")
st boot > /dev/null 2>&1
check "tailscale: a copy that fails leaves the slot's state where it was, untouched, and nothing half-copied" \
  '[ "$(ts_sum "$T$TS")" = "$want" ] && [ ! -e "$S" ] && [ ! -e "$S.omk-new" ] && ! grep -q "^$T$TS " "$FAKE/mounts"' "$T/var/log/omarkable/storage.log"

tablet ts-marker; d=$T/run/omarkable/data
OMK_STORAGE_USER=omk sh -c '. "$1"; omk_data_make_dirs "$2" "$3" "$4"' sh "$lib" "$d" "$TUID" "$TGID" > /dev/null 2>&1
check "tailscale: the data partition's marker names full-state (kept by Enter, removed only with REMOVE DATA)" \
  'grep -q "full-state" "$d/omarkable/.omarkable-data"' "$d/omarkable/.omarkable-data"

# review bootcheck9 M1: the verified copy is on the data partition's disk (a sync) before the slot's copy is
# removed; on real ext4 a crash without it kept the removal and lost the new copy (ts-crash-probe.sh).
tablet ts-sync; set_data; populate_data; ts_slot; ts_data; echo "$T$TS $S/tailscaled.state" > "$FAKE/sync-watch"
st boot > /dev/null 2>&1
check "tailscale: the copy is synced to the data partition's disk while the slot still holds its own, and only then removed" \
  'grep -q "^sync-saw slot=yes data=yes" "$FAKE/calls" && [ -L "$T$TS" ] && grep -q "verified, synced); the slot.s copy is removed" "$T/var/log/omarkable/storage.log"' "$FAKE/calls"
tablet ts-syncfail; set_data; populate_data; ts_slot; ts_data; : > "$FAKE/sync-fail"
want=$(ts_sum "$T$TS")
st boot > /dev/null 2>&1
check "tailscale: a sync that fails keeps both copies (the verified one is bound), and the log says so" \
  '[ "$(ts_sum "$T$TS")" = "$want" ] && [ "$(ts_sum "$S")" = "$want" ] && grep -q "^$T$TS $S bind" "$FAKE/mounts" && grep -q "could not be synced to its disk; the slot.s copy stays too" "$T/var/log/omarkable/storage.log"' "$T/var/log/omarkable/storage.log"

# review bootcheck9 (low): the copy is compared by content too, not only by names, sizes, modes and times
tablet ts-corrupt; set_data; populate_data; ts_slot; ts_data
mkdir -p "$work/bin2"
cat > "$work/bin2/rsync" <<'EOF'
#!/bin/sh
"$REAL_RSYNC" "$@" || exit $?
for d in "$@"; do last=$d; done
f=${last%/}/tailscaled.state; [ -f "$f" ] || exit 0
python3 -c 'import os, sys; p = sys.argv[1]; s = os.stat(p); b = bytearray(open(p, "rb").read()); b[2] ^= 1; open(p, "wb").write(bytes(b)); os.utime(p, ns=(s.st_atime_ns, s.st_mtime_ns))' "$f"
EOF
chmod +x "$work/bin2/rsync"
want=$(ts_sum "$T$TS")
OMK_STORAGE_ROOT=$T OMK_STORAGE_LIB=$lib OMK_STORAGE_TEST_UID=$TUID OMK_STORAGE_TEST_GID=$TGID REAL_RSYNC=$bin/rsync \
  FAKE_DATA_DEV_PREFIX=$T/run/omarkable/data PATH="$work/bin2:$bin:$PATH" "$BASH_BIN" "$tool" boot > /dev/null 2>&1
check "tailscale: a copy whose content differs (same size and time) is refused: the slot's copy stays, nothing is bound" \
  'called "^rsync" && [ "$(ts_sum "$T$TS")" = "$want" ] && [ ! -e "$S" ] && [ ! -e "$S.omk-new" ] && ! grep -q "^$T$TS " "$FAKE/mounts" && grep -q "the copy to the data partition failed" "$T/var/log/omarkable/storage.log"' "$T/var/log/omarkable/storage.log"

# review bootcheck9 (low): an empty directory on the data partition is no copy: the slot's is moved, not hidden
tablet ts-emptydata; set_data; populate_data; ts_slot; ts_data; mkdir -p "$S"; chmod 0700 "$S"
want=$(ts_sum "$T$TS")
st boot > /dev/null 2>&1
check "tailscale: an empty copy on the data partition does not hide a slot copy with files: that one is moved and bound" \
  '[ "$(ts_sum "$S")" = "$want" ] && grep -q "^$T$TS $S bind" "$FAKE/mounts" && grep -q "state: $TS copied to the data partition" "$T/var/log/omarkable/storage.log"' "$T/var/log/omarkable/storage.log"

# review bootcheck9 (low): with the files open, a failed move says so, not that the data partition is locked
tablet ts-copyfail2; set_data; populate_data; ts_slot; ts_data; : > "$FAKE/rsync-fail"
st boot > /dev/null 2>&1
st state-ready > "$T/out" 2>&1; rc=$?
check "tailscale: state-ready after a failed move on an open data partition exits 1 and says the move failed, not that it is not open" \
  '[ $rc = 1 ] && grep -q "could not be moved to or bound from the data partition, which is open" "$T/out" && ! grep -q "which is not open" "$T/out"' "$T/out"

# review rel12lows (deep, low): a bind whose remount fails and that cannot be unbound either is not taken as bound
tablet ts-stuck; set_data; populate_data; ts_slot; ts_data; echo "$T$TS" > "$FAKE/remount-fail"; echo "$T$TS" > "$FAKE/umount-busy"
st boot > /dev/null 2>&1
st state-ready > "$T/out" 2>&1; rc=$?
st status > "$T/out2" 2>&1
check "tailscale: a bind left without nosuid, nodev, noexec (remount and unmount failed): state-ready exits 1, status says it is not used" \
  '[ $rc = 1 ] && grep -q "^$T$TS $S bind" "$FAKE/mounts" && grep -q "could not be moved to or bound from" "$T/out" && grep -q "^system_state: $TS (tailscale): bound without nosuid, nodev, noexec, so not used" "$T/out2"' "$T/out"

if command -v shellcheck >/dev/null 2>&1; then
  shellcheck -S warning -s bash "$tool" > "$work/sc" 2>&1 && shellcheck -S warning -s sh "$lib" >> "$work/sc" 2>&1; sc_rc=$?
  check "shellcheck: omarkable-storage and omk-storage.sh" '[ $sc_rc = 0 ]' "$work/sc"
fi

echo "$pass passed, $fail failed"
[ "$fail" = 0 ]

#!/usr/bin/env bash
# tests/host/test-clean-wipe.sh: reMarkable-clean-wipe.sh and its tablet side host/remote/rm-restore.sh
# against a fake reMarkable Paper Pro. No tablet needed: a fake ssh runs the tablet-side commands
# under sh in a fake device tree (OMK_RMR_ROOT), with stand-ins for reMarkable's updater (swupdate-ipc
# plays a check with reMarkable's update service: an offered release, none, or a failure), its
# journal, reMarkable's installer (swupdate-from-image-file), mount, systemctl (its reboot plays
# reMarkable's rm-apply-ota) and df; --image files are test images built and signed here with a
# throwaway RSA key (openssl). A fake curl only records calls: this computer never downloads.
# Covers the dry run, the default source (reMarkable's own update service asked by the tablet, the
# tablet's id and token never leaving it), nothing offered, --image (signature, part hashes, release),
# both slots, every refusal before a write (the tablet's checks, the typed phrases, the plan id),
# omarkable removed first, the automatic-update setting put back, the notebook wipe and its cloud
# guard, the password never on argv or in a file, a failed updater or installer, a fallback start,
# and that no third-party copy of reMarkable's software is named anywhere.
# Usage: tests/host/test-clean-wipe.sh [-k] [NAME-FILTER]   (-k keeps the work folder)
# Runs every host case twice: the oldest bash found (macOS /bin/bash 3.2) with BSD checksum tools
# (shasum) and the newest (bash 4+) with GNU ones (sha256sum); one bash runs both.
# Test cases are called through a list (SC2329); fake scripts are written literally (SC2016).
# EXTRA_ENV is split into env assignments on purpose (SC2086).
# shellcheck disable=SC2329,SC2016,SC2086
set -u

HERE=$(cd "$(dirname "$0")" && pwd -P)
REPO=$(cd "$HERE/../.." && pwd -P)
KEEP=0
if [ "${1:-}" = -k ]; then KEEP=1; shift; fi
FILTER=${1:-}
WORK=$(mktemp -d "${TMPDIR:-/tmp}/omk-cw-tests.XXXXXX") || exit 1
WORK=$(cd "$WORK" && pwd -P) || exit 1
cleanup() { if [ "$KEEP" = 1 ]; then echo "kept: $WORK"; else rm -rf "$WORK"; fi; }
trap cleanup EXIT

PASS=0 FAIL=0 FAILED=""
PW="pw-CW-$$-secret"

ok() { PASS=$((PASS + 1)); }
bad() { FAIL=$((FAIL + 1)); FAILED="$FAILED
  $CASE: $1"; printf '  FAIL %s: %s\n' "$CASE" "$1"; }
eq() { if [ "$2" = "$3" ]; then ok; else bad "$1 (got '$2', want '$3')"; fi; }
has() { if grep -qF -- "$2" "$3" 2>/dev/null; then ok; else bad "$1 (no '$2' in ${3##*/})"; fi; }
hasnt() { if grep -qF -- "$2" "$3" 2>/dev/null; then bad "$1 ('$2' found in ${3##*/})"; else ok; fi; }
exists() { if [ -e "$2" ]; then ok; else bad "$1 (missing ${2#"$WORK"/})"; fi; }
absent() { if [ -e "$2" ]; then bad "$1 (${2#"$WORK"/} exists)"; else ok; fi; }

real() { command -v "$1" 2>/dev/null || true; }
for t in openssl python3; do
  [ -n "$(real "$t")" ] || { echo "test-clean-wipe: needs $t"; exit 1; }
done
REAL_SHA256SUM=$(real sha256sum)
REAL_SHASUM=$(real shasum)
REAL_MD5SUM=$(real md5sum)
REAL_MD5=$(real md5)
export REAL_SHA256SUM REAL_SHASUM REAL_MD5SUM REAL_MD5

# --- test images: a reMarkable-style .swu (cpio newc) signed with a throwaway key ---
FIX=$WORK/fixtures
mkdir -p "$FIX"
openssl genrsa -out "$FIX/key.pem" 2048 >/dev/null 2>&1 && openssl rsa -in "$FIX/key.pem" -pubout -out "$FIX/pub.pem" >/dev/null 2>&1 &&
  openssl genrsa -out "$FIX/other.pem" 2048 >/dev/null 2>&1 || { echo "test-clean-wipe: openssl could not make test keys"; exit 1; }
cat >"$FIX/mkswu.py" <<'PYEOF'
# mkswu.py OUT VERSION KEY [tamper]: a test update image laid out like reMarkable's: sw-description,
# sw-description.sig (RSA SHA-256 by openssl), the parts it lists with their sha256, a trailer.
import hashlib, subprocess, sys, os
out, version, key = sys.argv[1], sys.argv[2], sys.argv[3]
tamper = len(sys.argv) > 4 and sys.argv[4] == "tamper"
root = "test-image-%s-ferrari-public.ext4.verity.gz" % version
parts = [(root, (b"root filesystem " + version.encode()) * 3001),
         ("imx-boot", b"bootloader " * 77), ("preinstall.sh", b"#!/bin/sh\nexit 0\n"),
         ("update-bootloader.sh", b"#!/bin/sh\nexit 0\n"), ("postinstall.sh", b"#!/bin/sh\nexit 0\n")]
def h(b): return hashlib.sha256(b).hexdigest()
def copy(n, dev):
    s = '            %s: {\n                images: (\n                {\n' % n
    s += '                    filename = "%s";\n                    compressed = "zlib";\n' % root
    s += '                    device = "/dev/disk/by-partlabel/%s";\n                    sha256 = "%s";\n                });\n' % (dev, h(parts[0][1]))
    s += '                files: (\n                {\n                    filename = "imx-boot";\n'
    s += '                    path = "/tmp/imx-boot-tmp";\n                    sha256 = "%s";\n                });\n' % h(parts[1][1])
    s += '                scripts: (\n'
    s += ',\n'.join('                {\n                    filename = "%s";\n                    sha256 = "%s";\n                }' % (f, h(b)) for f, b in parts[2:])
    s += ');\n            };\n'
    return s
desc = 'software = {\n    version = "%s";\n\n    ferrari = {\n        hardware-compatibility: [ "1.0" ];\n        stable: {\n' % version
desc += copy("copy1", "root_a") + copy("copy2", "root_b") + '        };\n    };\n}\n'
desc = desc.encode()
d = os.path.dirname(out) or "."
open(os.path.join(d, ".desc"), "wb").write(desc)
sig = subprocess.run(["openssl", "dgst", "-sha256", "-sign", key, os.path.join(d, ".desc")], check=True, capture_output=True).stdout
os.remove(os.path.join(d, ".desc"))
if tamper:
    parts[1] = ("imx-boot", b"bootloader " * 76 + b"BADLOADER  ")
entries = [("sw-description", desc), ("sw-description.sig", sig)] + parts + [("TRAILER!!!", b"")]
buf = bytearray()
for i, (name, data) in enumerate(entries):
    nb = name.encode() + b"\0"
    hdr = "070702" + "".join("%08x" % v for v in (i + 1, 0o100644, 0, 0, 1, 0, len(data), 0, 0, 0, 0, len(nb), sum(data) & 0xffffffff))
    buf += hdr.encode() + nb
    while len(buf) % 4: buf += b"\0"
    buf += data
    while len(buf) % 4: buf += b"\0"
open(out, "wb").write(bytes(buf))
PYEOF
mk() { python3 "$FIX/mkswu.py" "$@" || { echo "test-clean-wipe: mkswu failed"; exit 1; }; }
mk "$FIX/good.swu" 3.29.1.0 "$FIX/key.pem"
mk "$FIX/older.swu" 3.29.0.153 "$FIX/key.pem"
mk "$FIX/badsig.swu" 3.29.1.0 "$FIX/other.pem"
mk "$FIX/tampered.swu" 3.29.1.0 "$FIX/key.pem" tamper
mk "$FIX/legacy.swu" 3.20.0.92 "$FIX/key.pem"
fsha() { if [ -n "$REAL_SHA256SUM" ]; then "$REAL_SHA256SUM" "$1" | cut -d' ' -f1; else "$REAL_SHASUM" -a 256 "$1" | cut -d' ' -f1; fi; }
fsize() { wc -c <"$1" | tr -d ' '; }
GOOD_FILE=remarkable-production-image-3.29.1.0-ferrari-public.swu

# --- the tablet's side: stand-ins on its PATH ---
DEVBIN=$WORK/devbin
mkdir -p "$DEVBIN"
cat >"$DEVBIN/mount" <<'EOS'
#!/bin/sh
# mount -t ext4 -o ro,noload /dev/mmcblk0pN DIR: a copy of that fake slot.
dev='' dir='' ro=no
while [ $# -gt 0 ]; do
  case $1 in -t) shift 2 ;; -o) case $2 in ro,noload) ro=yes ;; esac; shift 2 ;; *) if [ -z "$dev" ]; then dev=$1; else dir=$1; fi; shift ;; esac
done
echo "mount $dev $dir ro=$ro" >>"$OMK_RMR_ROOT/state/mounts.log"
[ "$ro" = yes ] || { echo "fake mount: only ro,noload is allowed" >&2; exit 32; }
[ -e "$OMK_RMR_ROOT/state/mount_fail" ] && exit 32
case $dev in /dev/mmcblk0p2) s=a ;; /dev/mmcblk0p3) s=b ;; *) exit 32 ;; esac
cp -R "$OMK_RMR_ROOT/slots/$s/." "$dir/"
EOS
cat >"$DEVBIN/umount" <<'EOS'
#!/bin/sh
d=$1
[ -d "$d" ] || exit 1
rm -rf "$d"/* "$d"/.[!.]* 2>/dev/null
exit 0
EOS
cat >"$DEVBIN/df" <<'EOS'
#!/bin/sh
echo "Filesystem 1024-blocks Used Available Capacity Mounted on"
echo "tmpfs 1005000 17000 $(cat "$OMK_RMR_ROOT/state/tmp_avail_kb" 2>/dev/null || echo 900000) 2% /tmp"
EOS
cat >"$DEVBIN/systemctl" <<'EOS'
#!/bin/sh
# Records every call. is-enabled answers from state/; --no-block reboot plays the restart, with
# reMarkable's rm-apply-ota (switch when swu_status=1) and rm-sanity (swu_applied back to 0).
S=$OMK_RMR_ROOT/state L=$OMK_RMR_ROOT/sys/devices/platform/lpgpr
echo "systemctl $*" >>"$S/systemctl.log"
case "$*" in
  "is-enabled rm-apply-ota.service") cat "$S/rm_apply_ota"; exit 0 ;;
  "is-active swupdate.service") cat "$S/swupdate_active"; exit 0 ;;
  "--no-block reboot")
    echo reboot >>"$S/reboots.log"
    cur=$(cat "$L/root_part")
    new=$cur
    if [ "$(cat "$L/swu_status")" = 1 ] && [ ! -e "$S/fallback" ]; then
      if [ "$cur" = a ]; then new=b; else new=a; fi
    fi
    echo 0 >"$L/swu_status"
    echo 0 >"$L/swu_applied"
    echo "$new" >"$L/root_part"
    if [ "$new" = a ]; then dev=/dev/mmcblk0p2; else dev=/dev/mmcblk0p3; fi
    echo "console=ttymxc1,115200 root=$dev rootwait=5 quiet ro" >"$OMK_RMR_ROOT/proc/cmdline"
    cp "$OMK_RMR_ROOT/slots/$new/etc/os-release" "$OMK_RMR_ROOT/etc/os-release"
    echo "boot-$(cat "$S/reboots.log" | wc -l | tr -d ' ')" >"$OMK_RMR_ROOT/proc/sys/kernel/random/boot_id"
    exit 0 ;;
esac
exit 0
EOS
cat >"$DEVBIN/swupdate-from-image-file" <<'EOS'
#!/bin/sh
# reMarkable's installer, played: writes the release the image names to the slot not running and
# marks it installed (swu_status=1), unless state/ says to fail.
S=$OMK_RMR_ROOT/state L=$OMK_RMR_ROOT/sys/devices/platform/lpgpr
echo "swupdate-from-image-file $*" >>"$S/swupdate.log"
[ -f "$1" ] || { echo "error: $1 file not found"; exit 1; }
[ -e "$S/swu_fail" ] && { echo "ERROR: fake installer failing on purpose"; exit 1; }
v=$(head -c 4096 "$1" | tr -d '\000' | sed -n 's/^[[:space:]]*version = "\([0-9.]*\)";.*/\1/p' | head -n 1)
if [ "$(cat "$L/root_part")" = a ]; then t=b; else t=a; fi
rm -rf "$OMK_RMR_ROOT/slots/$t"
mkdir -p "$OMK_RMR_ROOT/slots/$t/etc" "$OMK_RMR_ROOT/slots/$t/boot"
printf '%s\n' 'ID=codex' 'NAME="Codex Linux"' "IMG_VERSION=\"$v\"" >"$OMK_RMR_ROOT/slots/$t/etc/os-release"
: >"$OMK_RMR_ROOT/slots/$t/boot/fitImage"
[ -e "$S/swu_nomark" ] || echo 1 >"$L/swu_status"
echo "SWUpdate was successful !"
EOS
cat >"$DEVBIN/swupdate-ipc" <<'EOS'
#!/bin/sh
# reMarkable's updater over its IPC socket, played. hawkbitcfg -t (check now) asks the fake update
# service: state/offer names the release it offers (none: nothing happens, as when the tablet is up
# to date); state/offer_fail makes the download fail; state/ipc_old is an updater without -t.
# The help is played as reMarkable 3.29.1.0's swupdate-ipc prints it (read on the tablet 2026-12-28):
# the commands and their options come from `swupdate-ipc -h`; `hawkbitcfg -h` prints nothing.
S=$OMK_RMR_ROOT/state L=$OMK_RMR_ROOT/sys/devices/platform/lpgpr
echo "swupdate-ipc $*" >>"$S/ipc.log"
case "$*" in
  "-h" | "")
    printf '%s\n' 'swupdate-ipc COMMAND [OPTIONS]' '	 aes <key> <ivt>' \
      '	 setversion <minversion> <maxversion> <current>' \
      '	 sendtohawkbit <action id> <status> <finished> <execution> <detail 1> <detail 2> ..' '	 hawkbitcfg ' \
      '		-p, --polling-time      : Set polling time (0=from server) to ask the backend server' \
      '		-e, --enable            : Enable polling of backend server' \
      '		-d, --disable           : Disable polling of backend server'
    [ -e "$S/ipc_old" ] || printf '%s\n' '		-t, --trigger           : Enable and check for update'
    printf '%s\n' '	 gethawkbit' '	 getupdateinfo' '	 sysrestart [OPTION]'
    exit 0 ;;
  "hawkbitcfg -h")
    exit 0 ;;
  "hawkbitcfg -t")
    [ -e "$S/ipc_old" ] && { echo "unknown option -t" >&2; exit 1; }
    [ -s "$S/offer" ] || exit 0
    echo "[START] : Software Update started !" >>"$S/journal"
    if [ -e "$S/offer_fail" ]; then echo "[FAILURE] : SWUPDATE failed [0] ERROR : download interrupted" >>"$S/journal"; exit 0; fi
    v=$(cat "$S/offer")
    if [ "$(cat "$L/root_part")" = a ]; then t=b; else t=a; fi
    rm -rf "$OMK_RMR_ROOT/slots/$t"
    mkdir -p "$OMK_RMR_ROOT/slots/$t/etc" "$OMK_RMR_ROOT/slots/$t/boot"
    printf '%s\n' 'ID=codex' 'NAME="Codex Linux"' "IMG_VERSION=\"$v\"" >"$OMK_RMR_ROOT/slots/$t/etc/os-release"
    : >"$OMK_RMR_ROOT/slots/$t/boot/fitImage"
    [ -e "$S/swu_nomark" ] || echo 1 >"$L/swu_status"
    echo "[SUCCESS] : SWUPDATE successful !" >>"$S/journal"
    exit 0 ;;
esac
exit 0
EOS
cat >"$DEVBIN/journalctl" <<'EOS'
#!/bin/sh
echo "journalctl $*" >>"$OMK_RMR_ROOT/state/journalctl.log"
cat "$OMK_RMR_ROOT/state/journal" 2>/dev/null
exit 0
EOS
chmod 755 "$DEVBIN"/*
ln -sf "$HERE/fakes/hashshim" "$DEVBIN/sha256sum"

# new_tablet DIR: a stock Paper Pro on root_a with 3.29.1.0 on both slots, AutoUpdate absent, two
# notebooks, signed out of the cloud, on Wi-Fi; reMarkable's updater running with the settings
# reMarkable's memfaultd writes (the tablet's id and gateway token are test secrets that must never
# leave it), and reMarkable's update service offering $OFFERED.
new_tablet() {
  local D=$1
  mkdir -p "$D/proc/device-tree" "$D/proc/sys/kernel/random" "$D/sys/devices/platform/lpgpr" "$D/sys/power" "$D/run" "$D/tmp" \
    "$D/sys/class/power_supply/max1726x_battery" "$D/etc/systemd/system" "$D/state" "$D/usr/share/swupdate" "$D/usr/lib/swupdate/conf.d" \
    "$D/home/root/.ssh" "$D/home/root/.config/remarkable" "$D/home/root/.local/share/remarkable/xochitl" \
    "$D/home/root/.local/share/remarkable/user-auth/0000-test" "$D/slots/a/etc" "$D/slots/a/boot" "$D/slots/b/etc" "$D/slots/b/boot"
  printf 'reMarkable Ferrari\000' >"$D/proc/device-tree/model"
  echo "console=ttymxc1,115200 root=/dev/mmcblk0p2 rootwait=5 quiet ro" >"$D/proc/cmdline"
  echo boot-0 >"$D/proc/sys/kernel/random/boot_id"
  : >"$D/proc/mounts"
  echo a >"$D/sys/devices/platform/lpgpr/root_part"
  for k in roota_errcnt rootb_errcnt swu_status swu_applied; do echo 0 >"$D/sys/devices/platform/lpgpr/$k"; done
  : >"$D/sys/power/wake_lock"
  : >"$D/sys/power/wake_unlock"
  echo 83 >"$D/sys/class/power_supply/max1726x_battery/capacity"
  echo Discharging >"$D/sys/class/power_supply/max1726x_battery/status"
  for s in a b; do
    printf '%s\n' 'ID=codex' 'NAME="Codex Linux"' 'IMG_VERSION="3.29.1.0"' >"$D/slots/$s/etc/os-release"
    : >"$D/slots/$s/boot/fitImage"
  done
  cp "$D/slots/a/etc/os-release" "$D/etc/os-release"
  echo enabled >"$D/state/rm_apply_ota"
  echo active >"$D/state/swupdate_active"
  echo "$OFFERED" >"$D/state/offer"
  printf '%s\n' 'globals :' '{' '  verbose = false;' '};' 'suricatta :' '{' '  confirm = 0;' '  polldelay = 1800;' \
    '  url = "https://device.cloud.remarkable.com/api/v0/hawkbit";' '  id = "SERIAL-SECRET-91c2";' '  tenant = "default";' \
    '  gatewaytoken = "TOKEN-SECRET-7f3a";' '};' 'identify = (' '  {' '    name = "memfault__current_version";' \
    '    value = "3.29.1.0";' '  } );' >"$D/tmp/swupdate.cfg"
  mkdir -p "$D/proc/net"
  printf '%s\n' 'Iface	Destination	Gateway 	Flags	RefCnt	Use	Metric	Mask		MTU	Window	IRTT' \
    'wlan0	00000000	0102A8C0	0003	0	0	600	00000000	0	0	0' 'wlan0	0002A8C0	00000000	0001	0	0	600	00FFFFFF	0	0	0' >"$D/proc/net/route"
  cp "$FIX/pub.pem" "$D/usr/share/swupdate/swupdate-payload-key-pub.pem"
  # A stand-in for reMarkable's updater settings: only the line the tablet side reads.
  printf '%s\n' 'SWUPDATE_ARGS=" -k /usr/share/swupdate/swupdate-payload-key-pub.pem"' \
    'SWUPDATE_ARGS+=" -H ferrari:1.0 ${selection} -f ${CFGFILE}"' >"$D/usr/lib/swupdate/conf.d/09-swupdate-args"
  printf '[General]\nDeveloperPassword=x\nUserToken=\nInputLocale=en_US\n\n[Tooltips]\nseen=1\n' >"$D/home/root/.config/remarkable/xochitl.conf"
  : >"$D/home/root/.local/share/remarkable/user-auth/0000-test/credentials.json"
  for n in 11111111-aaaa 22222222-bbbb; do
    echo '{"visibleName":"note"}' >"$D/home/root/.local/share/remarkable/xochitl/$n.metadata"
    echo '{}' >"$D/home/root/.local/share/remarkable/xochitl/$n.content"
    mkdir -p "$D/home/root/.local/share/remarkable/xochitl/$n"
    echo page >"$D/home/root/.local/share/remarkable/xochitl/$n/p1.rm"
  done
}

# --- the computer's side ---
TOOLS="sh env awk sed grep find sort cut tr wc head tail cat cp mv rm mkdir rmdir chmod date dirname basename mktemp sleep ls od expr uname touch readlink tee openssl dd du stty"
BASHES=""
for b in /bin/bash /usr/local/bin/bash /opt/homebrew/bin/bash /usr/bin/bash; do
  [ -x "$b" ] || continue
  v=$("$b" -c 'echo ${BASH_VERSINFO[0]}')
  case " $BASHES " in *" v$v="*) continue ;; esac
  BASHES="$BASHES v$v=$b"
done

build_bin() {
  local dir=$1 flavor=$2 bash=$3 t p
  mkdir -p "$dir"
  for t in $TOOLS; do
    p=$(real "$t")
    [ -n "$p" ] && ln -sf "$p" "$dir/$t"
  done
  ln -sf "$bash" "$dir/bash"
  ln -sf "$HERE/fakes/ssh-keygen" "$dir/ssh-keygen"
  if [ "$flavor" = gnu ]; then ln -sf "$HERE/fakes/hashshim" "$dir/sha256sum"; else ln -sf "$HERE/fakes/hashshim" "$dir/shasum"; fi
  cat >"$dir/ssh" <<'EOS'
#!/usr/bin/env bash
# Fake ssh: pins the host key like accept-new, logs in with the key or (askpass) the password, then
# runs the command on the fake tablet (sh -s on stdin, or sh -c with /home/root rewritten).
set -u
{ printf 'ssh'; for a in "$@"; do printf ' [%s]' "$a"; done; printf '\n'; } >>"$FAKE_LOG/argv.log"
key='' kh='' strict='' batch=no pubkey=yes host=''
while [ $# -gt 0 ]; do
  case $1 in
    -F | -p | -l) shift 2 ;;
    -i) key=$2; shift 2 ;;
    -o)
      case $2 in
        UserKnownHostsFile=*) kh=${2#*=} ;;
        StrictHostKeyChecking=*) [ -n "$strict" ] || strict=${2#*=} ;;
        BatchMode=*) batch=${2#*=} ;;
        PubkeyAuthentication=*) pubkey=${2#*=} ;;
      esac
      shift 2 ;;
    -t | -T | -n | -q) shift ;;
    -*) echo "fake ssh: unsupported option $1" >&2; exit 98 ;;
    *) host=$1; shift; break ;;
  esac
done
cmd="$*"
[ "${FAKE_NET:-up}" = up ] || { echo "ssh: connect to host ${host#*@} port 22: Operation timed out" >&2; exit 255; }
hk=${FAKE_HOSTKEY:-ssh-ed25519 AAAAC3NzaFAKECWHOSTKEY}
[ -f "$FAKE_DEV/state/hostkey" ] && hk=$(cat "$FAKE_DEV/state/hostkey")
line=$(awk -v h="${host#*@}" '$1 == h' "$kh" 2>/dev/null)
if [ -n "$line" ]; then
  [ "$line" = "${host#*@} $hk" ] || { echo "@    WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!     @" >&2; echo "Host key verification failed." >&2; exit 255; }
else
  case ${strict:-ask} in accept-new | no) echo "${host#*@} $hk" >>"$kh" ;; *) echo "Host key verification failed." >&2; exit 255 ;; esac
fi
ak=$FAKE_DEV/home/root/.ssh/authorized_keys
if [ "$pubkey" = yes ] && [ -n "$key" ] && [ -f "$key.pub" ] && [ -f "$ak" ] && grep -qxF "$(cat "$key.pub")" "$ak"; then
  :
else
  [ "$batch" = yes ] && { echo "root@${host#*@}: Permission denied (publickey)." >&2; exit 255; }
  [ -n "${SSH_ASKPASS:-}" ] && [ "${SSH_ASKPASS_REQUIRE:-}" = force ] || { echo "fake ssh: no askpass" >&2; exit 97; }
  pw=$("$SSH_ASKPASS" "password: ")
  [ "$pw" = "${FAKE_ROOT_PW:-}" ] || { echo "root@${host#*@}: Permission denied (publickey,password)." >&2; exit 255; }
  echo password-auth:ok >>"$FAKE_LOG/auth.log"
fi
unset pw OMK_ASKPASS_SECRET SSH_ASKPASS SSH_ASKPASS_REQUIRE
export OMK_RMR_ROOT=$FAKE_DEV PATH=$FAKE_DEVBIN:$PATH
cd "$FAKE_DEV/home/root" || exit 99
if [ "$cmd" = "sh -s" ]; then
  sh -s
else
  sh -c "$(printf '%s' "$cmd" | sed "s#/home/root#$FAKE_DEV/home/root#g")"
fi
EOS
  cat >"$dir/curl" <<'EOS'
#!/usr/bin/env bash
# Fake curl: only records the call. This computer never downloads reMarkable's software.
{ printf 'curl'; for a in "$@"; do printf ' [%s]' "$a"; done; printf '\n'; } >>"$FAKE_LOG/curl.log"
echo "curl: (7) the clean-wipe tests allow no download" >&2
exit 7
EOS
  chmod 755 "$dir/ssh" "$dir/curl"
}

# new_case NAME: a fresh sandbox: home, caches, a fake tablet, a repo copy.
new_case() {
  CASE=$1
  C=$WORK/$FLAVOR-$BASHV/$CASE
  mkdir -p "$C/home/.ssh" "$C/cache" "$C/tmp" "$C/log" "$C/images" "$C/repo"
  cp -R "$BIN" "$C/bin"
  D=$C/dev
  new_tablet "$D"
  # The computer already has its key on the tablet (most cases); the password case removes it.
  printf 'ssh-ed25519 AAAAC3NzaTESTKEY omarkable\n' >"$C/home/.ssh/omarkable_ed25519.pub"
  printf 'PRIVATE\n' >"$C/home/.ssh/omarkable_ed25519"
  cp "$C/home/.ssh/omarkable_ed25519.pub" "$D/home/root/.ssh/authorized_keys"
  cp "$REPO/reMarkable-clean-wipe.sh" "$C/repo/"
  cp -R "$REPO/host" "$C/repo/"
  # A stand-in uninstaller: records its arguments; a real run takes omarkable off the fake tablet.
  cat >"$C/repo/uninstall-omarchy.sh" <<'EOS'
#!/bin/sh
echo "uninstall-omarchy.sh $*" >>"$FAKE_LOG/uninstall.log"
case " $* " in *" --dry-run "*) echo "Dry run finished. Nothing was changed."; exit "${FAKE_UNINSTALL_RC:-0}" ;; esac
[ "${FAKE_UNINSTALL_RC:-0}" = 0 ] || { echo "uninstall failing on purpose"; exit "$FAKE_UNINSTALL_RC"; }
rm -rf "$FAKE_DEV/home/root/omarkable"
printf '%s\n' 'ID=codex' 'NAME="Codex Linux"' 'IMG_VERSION="3.27.3.0"' >"$FAKE_DEV/slots/b/etc/os-release"
echo "omarkable is removed from the tablet"
EOS
  chmod 755 "$C/repo/uninstall-omarchy.sh"
}

# run ARGS...: run the script in the sandbox; output in $C/out, exit status in $RC. Stdin: $C/stdin.
run() {
  [ -f "$C/stdin" ] || : >"$C/stdin"
  (
    cd "$C/repo" || exit 99
    env -i PATH="$C/bin" HOME="$C/home" TMPDIR="$C/tmp" XDG_CACHE_HOME="$C/cache" \
      OMK_CW_POLL=0 OMK_CW_OFFER_WAIT=1 FAKE_LOG="$C/log" FAKE_DEV="$D" FAKE_DEVBIN="$DEVBIN" FAKE_IMAGES="$C/images" FAKE_ROOT_PW="$PW" \
      REAL_SHA256SUM="$REAL_SHA256SUM" REAL_SHASUM="$REAL_SHASUM" REAL_MD5SUM="$REAL_MD5SUM" REAL_MD5="$REAL_MD5" \
      ${EXTRA_ENV:-} "$C/bin/bash" ./reMarkable-clean-wipe.sh --wait 20 "$@" <"$C/stdin" >"$C/out" 2>&1
  )
  RC=$?
}

tablet_snapshot() { (cd "$D" && find . -path ./state -prune -o -type f -print | LC_ALL=C sort | while read -r f; do printf '%s %s\n' "$(fsha "$f")" "$f"; done); }
calls() { cat "$D/state/$1.log" 2>/dev/null | wc -l | tr -d ' '; }
CONF_SHA=

# --- host cases ---
# The release reMarkable's (fake) update service offers; the tablet runs 3.29.1.0.
OFFERED=3.29.2.7
# The tablet's id and reMarkable's gateway token in the fake /tmp/swupdate.cfg: never off the tablet.
SECRETS="TOKEN-SECRET-7f3a SERIAL-SECRET-91c2"
no_secrets() {
  local s
  for s in $SECRETS; do
    hasnt "$1: the updater's secret stays on the tablet (output)" "$s" "$C/out"
    hasnt "$1: the updater's secret stays on the tablet (argv)" "$s" "$C/log/argv.log"
  done
}
triggers() { cat "$D/state/ipc.log" 2>/dev/null | awk '/hawkbitcfg -t/ { n++ } END { print n + 0 }'; }

case_dry_run() {
  new_case dry_run
  tablet_snapshot >"$C/before"
  run --dry-run
  eq "dry run exits 0" "$RC" 0
  has "dry run: the source is reMarkable's own update service" "source: reMarkable's own update service, asked by the tablet itself" "$C/out"
  has "dry run: the tablet's plan names reMarkable's service" "service=device.cloud.remarkable.com" "$C/out"
  has "dry run ends with its line" "Dry run finished. Nothing was changed." "$C/out"
  has "dry run shows the tablet's plan" "PLAN_ID=" "$C/out"
  has "dry run names the slot" "Plan: reMarkable's update on root_b" "$C/out"
  eq "dry run asks reMarkable nothing" "$(triggers)" 0
  absent "dry run: this computer downloads nothing" "$C/log/curl.log"
  eq "dry run runs no installer" "$(calls swupdate)" 0
  eq "dry run restarts nothing" "$(calls reboots)" 0
  tablet_snapshot >"$C/after"
  if cmp -s "$C/before" "$C/after"; then ok; else bad "dry run changed the tablet: $(diff "$C/before" "$C/after" | head -n 3 | tr '\n' ' ')"; fi
  absent "dry run leaves no mount folder" "$D/run/omk-rm-restore"
  no_secrets "dry run"
}

case_one_slot() {
  new_case one_slot
  CONF_SHA=$(fsha "$D/home/root/.config/remarkable/xochitl.conf")
  EXTRA_ENV="OMK_CONFIRM_REINSTALL_B=REINSTALL_root_b" run
  # (EXTRA_ENV cannot carry a space; the phrase is typed on stdin below)
  eq "a wrong phrase from the environment stops it: exit 13" "$RC" 13
  eq "a wrong phrase: reMarkable is not asked" "$(triggers)" 0
  printf 'REINSTALL root_b\n' >"$C/stdin"
  run
  eq "one slot: exit 0" "$RC" 0
  has "one slot: the done line" "Done: root_b holds reMarkable $OFFERED from reMarkable's own update service" "$C/out"
  eq "one slot: the tablet asked reMarkable's update service once" "$(triggers)" 1
  local t d
  t=$(grep -n 'hawkbitcfg -t' "$D/state/ipc.log" | head -n 1 | cut -d: -f1)
  d=$(grep -n 'hawkbitcfg -d' "$D/state/ipc.log" | tail -n 1 | cut -d: -f1)
  if [ -n "$t" ] && [ -n "$d" ] && [ "$t" -lt "$d" ]; then ok; else bad "the updater's polling must be off again after the check (lines ${t:-none} ${d:-none})"; fi
  absent "one slot: this computer downloads nothing" "$C/log/curl.log"
  eq "one slot: no image file, no file installer" "$(calls swupdate)" 0
  eq "one slot: one restart" "$(calls reboots)" 1
  eq "one slot: the tablet runs root_b" "$(cat "$D/sys/devices/platform/lpgpr/root_part")" b
  has "one slot: root_b holds the offered release" "IMG_VERSION=\"$OFFERED\"" "$D/slots/b/etc/os-release"
  has "one slot: root_a keeps its release as the fallback" 'IMG_VERSION="3.29.1.0"' "$D/slots/a/etc/os-release"
  hasnt "one slot: reMarkable's updater is never stopped" "stop update-engine.service" "$D/state/systemctl.log"
  hasnt "one slot: the updater is never masked" "mask" "$D/state/systemctl.log"
  absent "one slot: the work folder is removed" "$D/home/root/.cache/omarkable-clean-wipe"
  eq "one slot: notebooks kept" "$(find "$D/home/root/.local/share/remarkable/xochitl" -name '*.metadata' | wc -l | tr -d ' ')" 2
  eq "one slot: xochitl.conf untouched" "$(fsha "$D/home/root/.config/remarkable/xochitl.conf")" "$CONF_SHA"
  has "one slot: only read-only mounts" "ro=yes" "$D/state/mounts.log"
  hasnt "one slot: never a writable mount" "ro=no" "$D/state/mounts.log"
  has "one slot: a wake lock while it runs" "omarkable-clean-wipe" "$D/sys/power/wake_lock"
  hasnt "one slot: never scp" "scp" "$C/log/argv.log"
  no_secrets "one slot"
}

case_no_offer() {
  new_case no_offer
  rm -f "$D/state/offer"
  tablet_snapshot >"$C/before"
  printf 'REINSTALL root_b\n' >"$C/stdin"
  run
  eq "nothing offered: exit 7" "$RC" 7
  has "nothing offered: says so" "offers this tablet no release newer than 3.29.1.0" "$C/out"
  has "nothing offered: names the file option" "--image FILE" "$C/out"
  eq "nothing offered: asked once" "$(triggers)" 1
  has "nothing offered: the updater's polling is off again" "hawkbitcfg -d" "$D/state/ipc.log"
  has "nothing offered: check-now read from swupdate-ipc's own help" "swupdate-ipc -h" "$D/state/ipc.log"
  hasnt "nothing offered: never hawkbitcfg -h (it prints nothing on 3.29.1.0)" "hawkbitcfg -h" "$D/state/ipc.log"
  eq "nothing offered: no restart" "$(calls reboots)" 0
  tablet_snapshot >"$C/after"
  # (the wake lock is taken and released again: the kernel's lists, not the tablet's files)
  grep -v ' ./sys/power/' "$C/before" >"$C/before.f"; grep -v ' ./sys/power/' "$C/after" >"$C/after.f"
  if cmp -s "$C/before.f" "$C/after.f"; then ok; else bad "nothing offered changed the tablet: $(diff "$C/before.f" "$C/after.f" | head -n 3 | tr '\n' ' ')"; fi
  new_case service_fails
  : >"$D/state/offer_fail"
  printf 'REINSTALL root_b\n' >"$C/stdin"
  run
  eq "the updater fails: exit 15" "$RC" 15
  has "the updater fails: says so" "reMarkable's updater did not finish" "$C/out"
  has "the updater fails: shows its journal line" "SWUPDATE failed" "$C/out"
  eq "the updater fails: no restart" "$(calls reboots)" 0
  new_case service_nomark
  : >"$D/state/swu_nomark"
  printf 'REINSTALL root_b\n' >"$C/stdin"
  run
  eq "the update is not marked: exit 15" "$RC" 15
  eq "the update is not marked: no restart" "$(calls reboots)" 0
}

case_declined() {
  new_case declined
  printf 'no\n' >"$C/stdin"
  run
  eq "declined: exit 13" "$RC" 13
  has "declined: says nothing was installed" "Nothing was installed" "$C/out"
  eq "declined: reMarkable is not asked" "$(triggers)" 0
  eq "declined: no installer" "$(calls swupdate)" 0
  eq "declined: no restart" "$(calls reboots)" 0
}

case_image_checks() {
  new_case image_corrupt
  printf 'not an image\n' >"$C/my.swu"
  printf 'REINSTALL root_b\n' >"$C/stdin"
  run --image "$C/my.swu"
  eq "a file that is no image: exit 10" "$RC" 10
  has "a file that is no image: says so" "names no release" "$C/out"
  absent "a file that is no image: nothing on the tablet" "$D/home/root/.cache/omarkable-clean-wipe"
  eq "a file that is no image: no installer" "$(calls swupdate)" 0
  new_case bad_signature
  cp "$FIX/badsig.swu" "$C/my.swu"
  printf 'REINSTALL root_b\n' >"$C/stdin"
  run --image "$C/my.swu"
  eq "bad signature: exit 10" "$RC" 10
  has "bad signature: says so" "reMarkable's signature does not verify with the tablet's update key" "$C/out"
  absent "bad signature: nothing on the tablet" "$D/home/root/.cache/omarkable-clean-wipe"
  eq "bad signature: no installer" "$(calls swupdate)" 0
  new_case tampered_part
  cp "$FIX/tampered.swu" "$C/my.swu"
  printf 'REINSTALL root_b\n' >"$C/stdin"
  run --image "$C/my.swu"
  eq "tampered part: exit 10" "$RC" 10
  has "tampered part: names the part" "the part imx-boot does not match its signed sha256" "$C/out"
  eq "tampered part: no installer" "$(calls swupdate)" 0
  new_case image_file
  cp "$FIX/good.swu" "$C/my.swu"
  printf 'REINSTALL root_b\n' >"$C/stdin"
  run --image "$C/my.swu"
  eq "--image: exit 0" "$RC" 0
  has "--image: signature checked" "reMarkable's signature verifies with the tablet's own update key" "$C/out"
  has "--image: parts checked" "every part matches the sha256 in the signed sw-description (5 parts" "$C/out"
  eq "--image: reMarkable's installer ran once" "$(calls swupdate)" 1
  has "--image: on the copied file" "swupdate-from-image-file $D/home/root/.cache/omarkable-clean-wipe/remarkable-update.swu" "$D/state/swupdate.log"
  eq "--image: reMarkable's update service is not asked" "$(triggers)" 0
  absent "--image: no download" "$C/log/curl.log"
  has "--image: root_b holds 3.29.1.0" 'IMG_VERSION="3.29.1.0"' "$D/slots/b/etc/os-release"
  has "--image: the done line" "Done: root_b holds reMarkable 3.29.1.0" "$C/out"
  local stop boot
  stop=$(grep -n 'stop update-engine.service swupdate.service swupdate.socket' "$D/state/systemctl.log" | head -n 1 | cut -d: -f1)
  boot=$(grep -n -- '--no-block reboot' "$D/state/systemctl.log" | head -n 1 | cut -d: -f1)
  if [ -n "$stop" ] && [ -n "$boot" ] && [ "$stop" -lt "$boot" ]; then ok; else bad "--image: the updater stop must come before the restart (stop line ${stop:-none}, reboot line ${boot:-none})"; fi
  absent "--image: the work folder is removed" "$D/home/root/.cache/omarkable-clean-wipe"
}

case_both_slots() {
  new_case both_slots
  cp "$FIX/good.swu" "$C/my.swu"
  printf 'REINSTALL root_b\nREINSTALL root_a\n' >"$C/stdin"
  run --both --image "$C/my.swu"
  eq "both slots: exit 0" "$RC" 0
  eq "both slots: the installer ran twice" "$(calls swupdate)" 2
  eq "both slots: two restarts" "$(calls reboots)" 2
  eq "both slots: back on root_a" "$(cat "$D/sys/devices/platform/lpgpr/root_part")" a
  has "both slots: root_a holds 3.29.1.0" 'IMG_VERSION="3.29.1.0"' "$D/slots/a/etc/os-release"
  has "both slots: root_b holds 3.29.1.0" 'IMG_VERSION="3.29.1.0"' "$D/slots/b/etc/os-release"
  has "both slots: the done line" "Done: both slots hold reMarkable 3.29.1.0" "$C/out"
  new_case both_second_declined
  cp "$FIX/good.swu" "$C/my.swu"
  printf 'REINSTALL root_b\n\n' >"$C/stdin"
  run --both --image "$C/my.swu"
  eq "both, second phrase missing: exit 13" "$RC" 13
  eq "both, second phrase missing: one installer run" "$(calls swupdate)" 1
  eq "both, second phrase missing: the tablet runs root_b" "$(cat "$D/sys/devices/platform/lpgpr/root_part")" b
  new_case both_without_image
  run --both
  eq "--both without --image: exit 2" "$RC" 2
  has "--both without --image: says why" "--both needs --image" "$C/out"
}

case_versions() {
  new_case versions
  cp "$FIX/good.swu" "$C/my.swu"
  cp "$FIX/older.swu" "$C/old.swu"
  run --image "$C/my.swu" --version 3.29.0.153
  eq "--version and a file of another release: exit 7" "$RC" 7
  has "--version and a file of another release: says so" "holds release 3.29.1.0, not 3.29.0.153" "$C/out"
  eq "--version and a file of another release: no installer" "$(calls swupdate)" 0
  printf 'REINSTALL root_b\n' >"$C/stdin"
  run --image "$C/old.swu"
  eq "--image of an older release: exit 0" "$RC" 0
  has "--image of an older release: root_b holds it" 'IMG_VERSION="3.29.0.153"' "$D/slots/b/etc/os-release"
  new_case legacy_image
  cp "$FIX/legacy.swu" "$C/legacy.swu"
  run --image "$C/legacy.swu"
  eq "a release before 3.22: exit 7" "$RC" 7
  has "a release before 3.22: says why" "older A/B schema" "$C/out"
  eq "a release before 3.22: no installer" "$(calls swupdate)" 0
  new_case bad_option
  run --version latest
  eq "--version without --image: exit 2" "$RC" 2
  has "--version without --image: says why" "--version goes with --image" "$C/out"
  run --version 3.29
  eq "--version 3.29: exit 2" "$RC" 2
  run --frobnicate
  eq "an unknown option: exit 2" "$RC" 2
}

case_omarkable_present() {
  new_case omarkable_present
  mkdir -p "$D/home/root/omarkable/full/state"
  echo previous=absent >"$D/home/root/omarkable/full/state/auto-update.env"
  printf '%s\n' 'NAME="omarkable"' 'ID=omarkable' >"$D/slots/b/etc/os-release"
  printf '[General]\nAutoUpdate=false\nInputLocale=en_US\n' >"$D/home/root/.config/remarkable/xochitl.conf"
  printf 'REINSTALL root_b\n' >"$C/stdin"
  run --dry-run
  eq "omarkable present, dry run: exit 0" "$RC" 0
  has "omarkable present, dry run: the uninstaller's dry run" "uninstall-omarchy.sh --all --host 10.11.99.1" "$C/log/uninstall.log"
  has "omarkable present, dry run: passes --dry-run on" "--dry-run" "$C/log/uninstall.log"
  exists "omarkable present, dry run: omarkable stays" "$D/home/root/omarkable"
  run
  eq "omarkable present: exit 0" "$RC" 0
  eq "omarkable present: the uninstaller ran (dry, then real)" "$(wc -l <"$C/log/uninstall.log" | tr -d ' ')" 2
  has "omarkable present: with --all and our key" "--all --host 10.11.99.1 --key $C/home/.ssh/omarkable_ed25519" "$C/log/uninstall.log"
  absent "omarkable present: omarkable is gone" "$D/home/root/omarkable"
  hasnt "omarkable present: AutoUpdate back to absent (the recorded value)" "AutoUpdate" "$D/home/root/.config/remarkable/xochitl.conf"
  has "omarkable present: other settings kept" "InputLocale=en_US" "$D/home/root/.config/remarkable/xochitl.conf"
  has "omarkable present: root_b then holds the offered release" "IMG_VERSION=\"$OFFERED\"" "$D/slots/b/etc/os-release"
  new_case uninstall_fails
  mkdir -p "$D/home/root/omarkable"
  printf 'REINSTALL root_b\n' >"$C/stdin"
  EXTRA_ENV="FAKE_UNINSTALL_RC=15" run
  eq "the uninstall fails: exit 15" "$RC" 15
  eq "the uninstall fails: reMarkable is not asked" "$(triggers)" 0
}

case_tablet_refuses() {
  new_case tablet_refuses
  echo 1 >"$D/sys/devices/platform/lpgpr/swu_status"
  printf 'REINSTALL root_b\n' >"$C/stdin"
  run
  eq "staged update: exit 12" "$RC" 12
  has "staged update: the reason" "already installed and waiting for a restart" "$C/out"
  eq "staged update: reMarkable is not asked" "$(triggers)" 0
  new_case no_service_settings
  rm -f "$D/tmp/swupdate.cfg"
  printf 'REINSTALL root_b\n' >"$C/stdin"
  run
  eq "no updater settings: exit 12" "$RC" 12
  has "no updater settings: the reason" "has no update server settings" "$C/out"
  eq "no updater settings: reMarkable is not asked" "$(triggers)" 0
  new_case offline
  head -n 1 "$D/proc/net/route" >"$D/proc/net/route.1" && mv "$D/proc/net/route.1" "$D/proc/net/route"
  printf 'REINSTALL root_b\n' >"$C/stdin"
  run
  eq "offline: exit 12" "$RC" 12
  has "offline: the reason" "no internet connection" "$C/out"
  new_case old_updater
  : >"$D/state/ipc_old"
  printf 'REINSTALL root_b\n' >"$C/stdin"
  run
  eq "an updater without check-now: exit 12" "$RC" 12
  has "an updater without check-now: the reason" "no check-now command" "$C/out"
  eq "an updater without check-now: reMarkable is not asked" "$(triggers)" 0
}

case_installer_fails() {
  new_case installer_fails
  : >"$D/state/swu_fail"
  cp "$FIX/good.swu" "$C/my.swu"
  printf 'REINSTALL root_b\n' >"$C/stdin"
  run --image "$C/my.swu"
  eq "installer fails: exit 15" "$RC" 15
  has "installer fails: the tablet keeps its slot" "keeps running the slot it runs now" "$C/out"
  eq "installer fails: no restart" "$(calls reboots)" 0
  has "installer fails: the update service comes back" "start swupdate.socket swupdate.service update-engine.service" "$D/state/systemctl.log"
  new_case fell_back
  : >"$D/state/fallback"
  printf 'REINSTALL root_b\n' >"$C/stdin"
  run
  eq "the new slot does not start: exit 17" "$RC" 17
  has "the new slot does not start: says it fell back" "fell back" "$C/out"
}

case_notebooks() {
  new_case notebooks_signed_in
  echo '{"token":"t"}' >"$D/home/root/.local/share/remarkable/user-auth/0000-test/credentials.json"
  printf 'REINSTALL root_b\nWIPE NOTEBOOKS\n' >"$C/stdin"
  run --wipe-notebooks
  eq "wipe while signed in: exit 12 before anything" "$RC" 12
  eq "wipe while signed in: reMarkable is not asked" "$(triggers)" 0
  eq "wipe while signed in: notebooks kept" "$(find "$D/home/root/.local/share/remarkable/xochitl" -name '*.metadata' | wc -l | tr -d ' ')" 2
  new_case notebooks_kept
  printf 'REINSTALL root_b\n\n' >"$C/stdin"
  run --wipe-notebooks
  eq "wipe declined: exit 0" "$RC" 0
  eq "wipe declined: notebooks kept" "$(find "$D/home/root/.local/share/remarkable/xochitl" -name '*.metadata' | wc -l | tr -d ' ')" 2
  new_case notebooks_wiped
  CONF_SHA=$(fsha "$D/home/root/.config/remarkable/xochitl.conf")
  printf 'REINSTALL root_b\nWIPE NOTEBOOKS\n' >"$C/stdin"
  run --wipe-notebooks
  eq "wipe: exit 0" "$RC" 0
  eq "wipe: the notebook folder is empty" "$(find "$D/home/root/.local/share/remarkable/xochitl" -mindepth 1 | wc -l | tr -d ' ')" 0
  exists "wipe: the folder itself stays" "$D/home/root/.local/share/remarkable/xochitl"
  eq "wipe: xochitl.conf untouched" "$(fsha "$D/home/root/.config/remarkable/xochitl.conf")" "$CONF_SHA"
  exists "wipe: the SSH key stays" "$D/home/root/.ssh/authorized_keys"
  local s r t
  s=$(grep -n 'stop xochitl.service' "$D/state/systemctl.log" | cut -d: -f1)
  r=$(grep -n 'reset-failed xochitl.service' "$D/state/systemctl.log" | cut -d: -f1)
  t=$(grep -n 'start xochitl.service' "$D/state/systemctl.log" | cut -d: -f1)
  if [ -n "$s" ] && [ -n "$r" ] && [ -n "$t" ] && [ "$s" -lt "$r" ] && [ "$r" -lt "$t" ]; then ok; else bad "xochitl: stop, reset-failed, start in that order (lines ${s:-none} ${r:-none} ${t:-none})"; fi
}

case_password() {
  new_case password
  : >"$D/home/root/.ssh/authorized_keys"
  printf '%s\nREINSTALL root_b\n' "$PW" >"$C/stdin"
  run
  rm -f "$C/stdin"
  eq "password: exit 0" "$RC" 0
  has "password: one password login" "password-auth:ok" "$C/log/auth.log"
  has "password: the key is on the tablet now" "AAAAC3NzaTESTKEY" "$D/home/root/.ssh/authorized_keys"
  hasnt "password: never on argv" "$PW" "$C/log/argv.log"
  hasnt "password: never in the output" "$PW" "$C/out"
  if grep -rqF -- "$PW" "$C" 2>/dev/null; then bad "password: found in a file under the case folder"; else ok; fi
}

case_unreachable() {
  new_case unreachable
  EXTRA_ENV="FAKE_NET=down" run --wait 1
  eq "no tablet: exit 4" "$RC" 4
}

# The owner's ruling: reMarkable's software comes from reMarkable only; no third-party copy is a
# default, an option or a named source: the script and its helpers name no server but reMarkable's,
# and nothing here or in the docs holds a download address for an update file.
case_no_third_party() {
  CASE=no_third_party
  absent "the old release list is gone" "$REPO/host/remarkable-releases.txt"
  local f u
  for f in reMarkable-clean-wipe.sh host/swu.sh host/remote/rm-restore.sh; do
    { grep -o -E 'https?://[A-Za-z0-9.-]+' "$REPO/$f" || true; } | sort -u >"$WORK/urls"
    while read -r u; do
      case $u in https://*remarkable.com) ok ;; *) bad "$f names a server that is not reMarkable's: $u" ;; esac
    done <"$WORK/urls"
  done
  for f in reMarkable-clean-wipe.sh host/swu.sh host/remote/rm-restore.sh docs/recovery.md docs/commands.md docs/commands.json AGENTS.md; do
    hasnt "$f names no cloud storage copy" "amazonaws" "$REPO/$f"
    if grep -q -E 'https?://[^ )"]*[.]swu' "$REPO/$f"; then bad "$f holds a download address for an update file"; else ok; fi
  done
  hasnt "the script needs no download tool" "curl" "$REPO/reMarkable-clean-wipe.sh"
}

HOST_CASES="case_dry_run case_one_slot case_no_offer case_declined case_image_checks case_both_slots case_versions case_omarkable_present case_tablet_refuses case_installer_fails case_notebooks case_password case_unreachable case_no_third_party"

# --- the tablet side alone (rm-restore.sh against a fake root) ---
H=$REPO/host/remote/rm-restore.sh
helper() { (cd "$D/home/root" && env OMK_RMR_ROOT="$D" PATH="$DEVBIN:$PATH" sh "$H" "$@" >"$C/out" 2>&1); RC=$?; }
helper_case() {
  CASE=$1
  C=$WORK/helper/$CASE
  D=$C/dev
  mkdir -p "$C"
  new_tablet "$D"
  mkdir -p "$D/home/root/.cache/omarkable-clean-wipe"
  cp "$FIX/good.swu" "$D/home/root/.cache/omarkable-clean-wipe/$GOOD_FILE"
  GSHA=$(fsha "$FIX/good.swu")
}
plan_blocked() { # LABEL TEXT: the plan exits 3 and names TEXT
  helper plan "$GOOD_FILE" "$GSHA" "${3:-3.29.1.0}"
  eq "$1: plan exits 3" "$RC" 3
  has "$1: says why" "$2" "$C/out"
}

svc_blocked() { # LABEL TEXT: the service plan exits 3 and names TEXT
  helper service-plan
  eq "$1: service plan exits 3" "$RC" 3
  has "$1: says why" "$2" "$C/out"
}
svc_update() { helper service-update --plan-id "$1" --confirm "$2" --offer-wait 1 --poll 0; }

helper_cases() {
  helper_case plan_ok
  tablet_snapshot >"$C/before"
  helper plan "$GOOD_FILE" "$GSHA" 3.29.1.0
  eq "plan: exit 0" "$RC" 0
  has "plan: target" "target_slot=b (/dev/mmcblk0p3, now: codex 3.29.1.0)" "$C/out"
  has "plan: a plan id" "PLAN_ID=" "$C/out"
  hasnt "plan: nothing blocked" "BLOCKED" "$C/out"
  tablet_snapshot >"$C/after"
  if cmp -s "$C/before" "$C/after"; then ok; else bad "plan changed the tablet"; fi
  eq "plan: no installer" "$(calls swupdate)" 0
  absent "plan: no mount folder left" "$D/run/omk-rm-restore"
  helper status
  has "status: slots" "running_slot=a" "$C/out"
  has "status: the other slot read read-only" "inactive_version=3.29.1.0" "$C/out"
  has "status: boot id" "boot_id=boot-0" "$C/out"
  has "status: signed out" "cloud_signed_in=no" "$C/out"
  has "status: AutoUpdate absent" "auto_update=absent" "$C/out"

  helper_case legacy;      plan_blocked "a release before 3.22" "older A/B schema" 3.20.0.92
  helper_case masked;      echo masked-runtime >"$D/state/rm_apply_ota"; plan_blocked "rm-apply-ota masked" "rm-apply-ota.service) is 'masked-runtime'"
  helper_case applied;     echo 1 >"$D/sys/devices/platform/lpgpr/swu_applied"; plan_blocked "swu_applied=1" "less than a minute ago"
  helper_case unclear;     echo "root=/dev/mmcblk0p3" >"$D/proc/cmdline"; plan_blocked "root_part and root= disagree" "running slot is unclear"
  helper_case omk_slot;    printf '%s\n' 'NAME="omarkable"' 'ID=omarkable' >"$D/slots/b/etc/os-release"; plan_blocked "omarkable on the target" "still holds omarkable full mode"
  helper_case battery;     echo 12 >"$D/sys/class/power_supply/max1726x_battery/capacity"; plan_blocked "low battery" "battery at 12 %"
  helper_case charging;    echo 12 >"$D/sys/class/power_supply/max1726x_battery/capacity"; echo Charging >"$D/sys/class/power_supply/max1726x_battery/status"
  helper plan "$GOOD_FILE" "$GSHA" 3.29.1.0; eq "low battery but charging: plan ok" "$RC" 0
  helper_case tmp_small;   echo 1000 >"$D/state/tmp_avail_kb"; plan_blocked "/tmp too small" "reMarkable's installer unpacks the image there"
  helper_case wrong_sha;   GSHA=0000000000000000000000000000000000000000000000000000000000000000; plan_blocked "wrong sha256" "does not match its sha256"
  helper_case wrong_ver;   plan_blocked "the image names another release" "the image says it is release '3.29.1.0', not 3.29.0.153" 3.29.0.153
  helper_case lock;        : >"$D/run/omarkable-full.lock"; plan_blocked "a full-mode step runs" "an omarkable full-mode step is running"
  helper_case not_stock;   printf '%s\n' 'NAME="omarkable"' 'ID=omarkable' >"$D/etc/os-release"; plan_blocked "not the reMarkable OS" "does not run the reMarkable OS"
  helper_case no_installer
  mv "$DEVBIN/swupdate-from-image-file" "$WORK/swupdate-from-image-file.away"
  plan_blocked "no installer on the tablet" "swupdate-from-image-file is missing"
  mv "$WORK/swupdate-from-image-file.away" "$DEVBIN/swupdate-from-image-file"

  helper_case install_guards
  helper plan "$GOOD_FILE" "$GSHA" 3.29.1.0
  pid=$(sed -n 's/^PLAN_ID=//p' "$C/out")
  helper install "$GOOD_FILE" "$GSHA" 3.29.1.0 --plan-id 0123456789abcdef --confirm "REINSTALL root_b"
  eq "install with another plan id: exit 4" "$RC" 4
  helper install "$GOOD_FILE" "$GSHA" 3.29.1.0 --plan-id "$pid" --confirm "REINSTALL root_a"
  eq "install with the wrong phrase: exit 4" "$RC" 4
  helper install "$GOOD_FILE" "$GSHA" 3.29.1.0 --plan-id "$pid"
  eq "install without a phrase: exit 4" "$RC" 4
  eq "refused installs run no installer" "$(calls swupdate)" 0
  eq "refused installs stop no service" "$(grep -vc 'is-enabled' "$D/state/systemctl.log" 2>/dev/null)" 0
  : >"$D/state/swu_nomark"
  helper install "$GOOD_FILE" "$GSHA" 3.29.1.0 --plan-id "$pid" --confirm "REINSTALL root_b"
  eq "installer finished without marking the update: exit 5" "$RC" 5
  has "installer finished without marking the update: says so" "did not mark the update" "$C/out"
  rm -f "$D/state/swu_nomark"

  helper_case install_ok
  helper plan "$GOOD_FILE" "$GSHA" 3.29.1.0
  pid=$(sed -n 's/^PLAN_ID=//p' "$C/out")
  helper install "$GOOD_FILE" "$GSHA" 3.29.1.0 --plan-id "$pid" --confirm "REINSTALL root_b"
  eq "install: exit 0" "$RC" 0
  has "install: the marker line" "OMK_RMR_INSTALLED slot=b version=3.29.1.0" "$C/out"
  eq "install: swu_status=1 left for rm-apply-ota" "$(cat "$D/sys/devices/platform/lpgpr/swu_status")" 1
  hasnt "install: the update service is not started again before the restart" "start swupdate" "$D/state/systemctl.log"

  helper_case svc_plan_ok
  tablet_snapshot >"$C/before"
  helper service-plan
  eq "service plan: exit 0" "$RC" 0
  has "service plan: reMarkable's service, by host only" "service=device.cloud.remarkable.com" "$C/out"
  has "service plan: target" "target_slot=b (/dev/mmcblk0p3, now: codex 3.29.1.0)" "$C/out"
  has "service plan: a plan id" "PLAN_ID=" "$C/out"
  hasnt "service plan: nothing blocked" "BLOCKED" "$C/out"
  for s in $SECRETS; do hasnt "service plan: the updater's secrets are never printed" "$s" "$C/out"; done
  tablet_snapshot >"$C/after"
  if cmp -s "$C/before" "$C/after"; then ok; else bad "service plan changed the tablet"; fi
  eq "service plan: reMarkable is not asked" "$(triggers)" 0
  helper_case svc_no_cfg;   rm -f "$D/tmp/swupdate.cfg"; svc_blocked "no updater settings" "has no update server settings"
  helper_case svc_other;    sed 's#https://device.cloud.remarkable.com#https://hawkbit.example.org#' "$D/tmp/swupdate.cfg" >"$D/tmp/c" && mv "$D/tmp/c" "$D/tmp/swupdate.cfg"
  svc_blocked "another update server" "not at reMarkable's update service"
  helper_case svc_offline;  head -n 1 "$D/proc/net/route" >"$D/proc/net/r1" && mv "$D/proc/net/r1" "$D/proc/net/route"; svc_blocked "no default route" "no internet connection"
  helper_case svc_inactive; echo inactive >"$D/state/swupdate_active"; svc_blocked "the updater not running" "(swupdate.service) is not running"
  helper_case svc_old;      : >"$D/state/ipc_old"; svc_blocked "an updater without check-now" "no check-now command"
  helper_case svc_staged;   echo 1 >"$D/sys/devices/platform/lpgpr/swu_status"; svc_blocked "a staged update" "already installed and waiting"

  helper_case svc_guards
  helper service-plan
  pid=$(sed -n 's/^PLAN_ID=//p' "$C/out")
  svc_update 0123456789abcdef "REINSTALL root_b"
  eq "service update with another plan id: exit 4" "$RC" 4
  svc_update "$pid" "REINSTALL root_a"
  eq "service update with the wrong phrase: exit 4" "$RC" 4
  helper service-update --plan-id "$pid" --offer-wait 1 --poll 0
  eq "service update without a phrase: exit 4" "$RC" 4
  eq "refused service updates ask reMarkable nothing" "$(triggers)" 0

  helper_case svc_ok
  helper service-plan
  pid=$(sed -n 's/^PLAN_ID=//p' "$C/out")
  svc_update "$pid" "REINSTALL root_b"
  eq "service update: exit 0" "$RC" 0
  has "service update: the marker line" "OMK_RMR_INSTALLED slot=b version=$OFFERED" "$C/out"
  eq "service update: swu_status=1 left for rm-apply-ota" "$(cat "$D/sys/devices/platform/lpgpr/swu_status")" 1
  has "service update: the updater's polling off again" "hawkbitcfg -d" "$D/state/ipc.log"
  hasnt "service update: reMarkable's updater is not stopped" "stop" "$D/state/systemctl.log"
  for s in $SECRETS; do hasnt "service update: the updater's secrets are never printed" "$s" "$C/out"; done

  helper_case svc_none
  rm -f "$D/state/offer"
  helper service-plan
  pid=$(sed -n 's/^PLAN_ID=//p' "$C/out")
  svc_update "$pid" "REINSTALL root_b"
  eq "nothing offered: exit 6" "$RC" 6
  has "nothing offered: the marker line" "OMK_RMR_NO_UPDATE" "$C/out"
  eq "nothing offered: nothing marked" "$(cat "$D/sys/devices/platform/lpgpr/swu_status")" 0
  has "nothing offered: root_b unchanged" 'IMG_VERSION="3.29.1.0"' "$D/slots/b/etc/os-release"

  helper_case svc_fail
  : >"$D/state/offer_fail"
  helper service-plan
  pid=$(sed -n 's/^PLAN_ID=//p' "$C/out")
  svc_update "$pid" "REINSTALL root_b"
  eq "the updater fails: exit 5" "$RC" 5
  has "the updater fails: says so" "FAILED" "$C/out"

  helper_case svc_nomark
  : >"$D/state/swu_nomark"
  helper service-plan
  pid=$(sed -n 's/^PLAN_ID=//p' "$C/out")
  svc_update "$pid" "REINSTALL root_b"
  eq "the update is not marked: exit 5" "$RC" 5
  has "the update is not marked: says so" "did not mark the update" "$C/out"

  helper_case auto_update
  printf '[General]\nAutoUpdate=false\nInputLocale=en_US\n[Tooltips]\nx=1\n' >"$D/home/root/.config/remarkable/xochitl.conf"
  helper auto-update-restore absent
  has "AutoUpdate absent: reported" "auto_update=absent" "$C/out"
  hasnt "AutoUpdate absent: the key is gone" "AutoUpdate" "$D/home/root/.config/remarkable/xochitl.conf"
  has "AutoUpdate absent: other keys kept" "InputLocale=en_US" "$D/home/root/.config/remarkable/xochitl.conf"
  has "AutoUpdate absent: other groups kept" "[Tooltips]" "$D/home/root/.config/remarkable/xochitl.conf"
  helper auto-update-restore false
  has "AutoUpdate false: set" "auto_update=false" "$C/out"
  helper auto-update-restore 'x;y'
  eq "AutoUpdate: a strange value is refused" "$RC" 2

  helper_case wipe_guards
  helper notebooks-plan
  pid=$(sed -n 's/^PLAN_ID=//p' "$C/out")
  helper notebooks-wipe --plan-id "$pid" --confirm "WIPE"
  eq "notebook wipe with the wrong phrase: exit 4" "$RC" 4
  helper notebooks-wipe --plan-id 0000 --confirm "WIPE NOTEBOOKS"
  eq "notebook wipe with another plan id: exit 4" "$RC" 4
  eq "refused wipes delete nothing" "$(find "$D/home/root/.local/share/remarkable/xochitl" -name '*.metadata' | wc -l | tr -d ' ')" 2
  printf '[General]\nUserToken=abc\n' >"$D/home/root/.config/remarkable/xochitl.conf"
  helper notebooks-plan
  eq "notebook plan while signed in (UserToken): exit 3" "$RC" 3
}

# --- run ---
# The matrix: the first bash found (the oldest) with BSD tools, the last (the newest) with GNU tools.
set -- $BASHES
MATRIX="bsd=$1 gnu=${!#}"
for m in $MATRIX; do
  FLAVOR=${m%%=*}
  spec=${m#*=}
  BASHV=${spec%%=*}
  BASHP=${spec#*=}
  BIN=$WORK/bin-$FLAVOR-$BASHV
  build_bin "$BIN" "$FLAVOR" "$BASHP"
  for tc in $HOST_CASES; do
    case $tc in *"$FILTER"*) ;; *) [ -n "$FILTER" ] && continue ;; esac
    EXTRA_ENV=
    "$tc"
  done
done
HELPER_CASES=helper_cases
case $HELPER_CASES in *"$FILTER"*) helper_cases ;; esac

if [ "$FAIL" = 0 ]; then
  echo "test-clean-wipe: $PASS passed, $FAIL failed"
else
  echo "test-clean-wipe: failed:$FAILED"
  echo "test-clean-wipe: $PASS passed, $FAIL failed"
  exit 1
fi

# shellcheck shell=sh
# Runs ON the tablet, on the reMarkable OS, as root (POSIX sh, BusyBox tools). The tablet side of
# reMarkable-clean-wipe.sh: it puts reMarkable's own release on the spare slot with reMarkable's own
# updater, never by writing a partition itself. By default the tablet's own updater (reMarkable's
# swupdate in hawkBit mode, set up by reMarkable's memfaultd with the tablet's own identity) asks
# reMarkable's update service for the release it offers this tablet, downloads it from reMarkable
# and writes it; with a file the user obtained from reMarkable, reMarkable's local installer
# (/usr/sbin/swupdate-from-image-file) writes it. The updater's settings in /tmp/swupdate.cfg hold
# the tablet's id and reMarkable's gateway token: this script only ever prints the server's host.
# The host sends this file on stdin after a `set -- ARGS` line (`ssh root@tablet sh -s`).
#
#   status                         read-only: key=value lines, ending in rmr-status-end
#   pubkey                         read-only: reMarkable's update signing key (its public half)
#   plan NAME SHA256 VERSION [--no-image]
#                                  read-only: checks for writing VERSION (the image NAME in the work
#                                  folder) to the spare slot; BLOCKED lines, target_slot=, PLAN_ID=
#   install NAME SHA256 VERSION --plan-id ID --confirm "REINSTALL root_X"
#                                  the same checks again, then reMarkable's installer; ends in
#                                  OMK_RMR_INSTALLED when the slot holds VERSION and is marked to start
#   service-plan                   read-only: checks for asking reMarkable's update service with the
#                                  tablet's own updater; BLOCKED lines, service=HOST, target_slot=, PLAN_ID=
#   service-update --plan-id ID --confirm "REINSTALL root_X" [--offer-wait S] [--poll S]
#                                  the same checks again, then the updater's own check-now
#                                  (swupdate-ipc hawkbitcfg -t); ends in OMK_RMR_INSTALLED when the
#                                  slot holds a reMarkable release and is marked to start, or in
#                                  OMK_RMR_NO_UPDATE (exit 6) when reMarkable offered nothing newer
#   reboot                         restart (reMarkable's rm-apply-ota switches to the new slot)
#   awake on|off                   a kernel wake lock while long steps run (expires by itself)
#   notebooks-plan                 read-only: what a notebook wipe would delete, PLAN_ID=
#   notebooks-wipe --plan-id ID --confirm "WIPE NOTEBOOKS"
#                                  delete the notebooks (only while not signed in to the cloud)
#   auto-update-restore VALUE      put [General] AutoUpdate back (absent = remove the key)
#   cleanup                        remove the work folder
#
# Exit: 0 done, 2 usage, 3 BLOCKED (nothing changed), 4 plan id or phrase wrong (nothing changed),
# 5 the step failed, 6 reMarkable's update service offered nothing (nothing changed).
# OMK_RMR_ROOT (tests only) puts every path under a fake root.

R=${OMK_RMR_ROOT:-}
LPGPR=$R/sys/devices/platform/lpgpr
WORK=$R/home/root/.cache/omarkable-clean-wipe
XCONF=$R/home/root/.config/remarkable/xochitl.conf
XDATA=$R/home/root/.local/share/remarkable
PUBKEY=$R/usr/share/swupdate/swupdate-payload-key-pub.pem
SWARGS=$R/usr/lib/swupdate/conf.d/09-swupdate-args
MNT=$R/run/omk-rm-restore/slot
# Written by reMarkable's memfaultd at every start: swupdate's settings plus the hawkBit server
# (suricatta url, tenant, the tablet's id, reMarkable's gateway token) and the identify values.
CFG=$R/tmp/swupdate.cfg
ROUTE=$R/proc/net/route
LOCK=$R/run/omarkable-full.lock
MIN_BATTERY=30
# Releases since 3.22 use the A/B schema of the running tablet; reMarkable's installer refuses to go
# back to an older one ("Downgrade to software version running legacy A/B schema is not supported").
MIN_VERSION=3.22.0.0

rd() { cat "$1" 2>/dev/null | tr -d '\000\n'; }
osval() { sed -n "s/^$2=//p" "$1" 2>/dev/null | tr -d '"' | head -n 1; }
sha_of() { sha256sum "$1" 2>/dev/null | cut -d' ' -f1; }
dev_of() { if [ "$1" = a ]; then echo /dev/mmcblk0p2; else echo /dev/mmcblk0p3; fi; }
other() { if [ "$1" = a ]; then echo b; else echo a; fi; }
ver_ge() { awk -v a="$1" -v b="$2" 'BEGIN { na = split(a, x, "."); nb = split(b, y, "."); for (i = 1; i <= 4; i++) { p = (i <= na) ? x[i] + 0 : 0; q = (i <= nb) ? y[i] + 0 : 0; if (p > q) exit 0; if (p < q) exit 1 } exit 0 }'; }
auto_update_raw() { awk -F= '/^\[/ { g = $0; next } g == "[General]" && $1 == "AutoUpdate" { print $2 }' "$XCONF" 2>/dev/null | sed -n '1p'; }

# The slot this system runs from: SPL's root_part and the kernel's root= must agree.
running_slot() {
  rp=$(rd "$LPGPR/root_part")
  cr=$(tr ' ' '\n' <"$R/proc/cmdline" 2>/dev/null | sed -n 's/^root=//p' | head -n 1)
  case "$rp:$cr" in
    a:/dev/mmcblk0p2) echo a ;;
    b:/dev/mmcblk0p3) echo b ;;
    *) echo "?" ;;
  esac
}

# slot_look SLOT: read the slot's os-release from a read-only mount (ro,noload never changes it).
# Sets SLOT_OS (codex, omarkable, other, unreadable), SLOT_VERSION and SLOT_KERNEL (yes/no).
slot_look() {
  SLOT_OS=unreadable SLOT_VERSION='' SLOT_KERNEL=no
  mkdir -p "$MNT" 2>/dev/null || return 0
  if grep -q " $MNT " "$R/proc/mounts" 2>/dev/null; then return 0; fi
  if mount -t ext4 -o ro,noload "$(dev_of "$1")" "$MNT" 2>/dev/null; then
    case $(osval "$MNT/etc/os-release" ID) in
      omarkable) SLOT_OS=omarkable ;;
      '') SLOT_OS=unreadable ;;
      *)
        if [ "$(osval "$MNT/etc/os-release" NAME)" = "Codex Linux" ]; then SLOT_OS=codex; else SLOT_OS=other; fi
        ;;
    esac
    SLOT_VERSION=$(osval "$MNT/etc/os-release" IMG_VERSION)
    [ -f "$MNT/boot/fitImage" ] && SLOT_KERNEL=yes
    umount "$MNT" 2>/dev/null || true
  fi
  rmdir "$MNT" "${MNT%/*}" 2>/dev/null || true
}

# Signed in to the reMarkable cloud: a user token in xochitl.conf, or stored credentials
# (3.29: ~/.local/share/remarkable/user-auth/<id>/credentials.json, empty when signed out).
paired() {
  t=$(awk -F= '/^\[/ { g = $0; next } g == "[General]" && $1 == "UserToken" { print substr($0, index($0, "=") + 1) }' "$XCONF" 2>/dev/null | head -n 1)
  [ -n "$t" ] && return 0
  for c in "$XDATA"/user-auth/*/credentials.json; do
    [ -s "$c" ] && return 0
  done
  return 1
}

# service_host: the host of the update server the tablet's own updater asks (suricatta's url, https
# only). Nothing else from the settings file is ever printed.
service_host() {
  awk '/^[[:space:]]*suricatta[[:space:]]*[:=]/ { s = 1 } s && /^[[:space:]]*url[[:space:]]*=/ { v = $0; sub(/^[^"]*"/, "", v); sub(/".*$/, "", v); print v; exit }' "$CFG" 2>/dev/null |
    sed -n 's#^https://\([A-Za-z0-9.-]*\).*#\1#p' | head -n 1
}
has_route() { awk 'NR > 1 && $2 == "00000000" { f = 1 } END { exit f ? 0 : 1 }' "$ROUTE" 2>/dev/null; }
# The updater's own check-now: swupdate-ipc hawkbitcfg -t (--trigger: enable and check for update).
# Read from swupdate-ipc's own help (-h lists every command with its options): on reMarkable
# 3.29.1.0 `swupdate-ipc hawkbitcfg -h` prints nothing, so asking the command itself refused the plan
# on every tablet (first real run, 2026-12-28).
ipc_trigger_ok() { swupdate-ipc -h 2>&1 | grep -q -- '--trigger'; }

notebook_count() { find "$XDATA/xochitl" -maxdepth 1 -name '*.metadata' 2>/dev/null | wc -l | tr -d ' '; }

cmd_status() {
  slot=$(running_slot)
  printf 'model=%s\n' "$(rd "$R/proc/device-tree/model")"
  printf 'os_name=%s\n' "$(osval "$R/etc/os-release" NAME)"
  printf 'os_id=%s\n' "$(osval "$R/etc/os-release" ID)"
  printf 'boot_id=%s\n' "$(rd "$R/proc/sys/kernel/random/boot_id")"
  printf 'running_slot=%s\n' "$slot"
  printf 'running_version=%s\n' "$(osval "$R/etc/os-release" IMG_VERSION)"
  if [ "$slot" = a ] || [ "$slot" = b ]; then
    o=$(other "$slot")
    slot_look "$o"
    printf 'inactive_slot=%s\ninactive_os=%s\ninactive_version=%s\ninactive_kernel=%s\n' "$o" "$SLOT_OS" "$SLOT_VERSION" "$SLOT_KERNEL"
  fi
  for k in roota_errcnt rootb_errcnt swu_status swu_applied; do printf '%s=%s\n' "$k" "$(rd "$LPGPR/$k")"; done
  printf 'rm_apply_ota=%s\n' "$(systemctl is-enabled rm-apply-ota.service 2>/dev/null | head -n 1)"
  if [ -d "$R/home/root/omarkable" ]; then echo omarkable_dir=yes; else echo omarkable_dir=no; fi
  if [ -f "$R/etc/systemd/system/omarkable-stock-launcher.service" ]; then echo omarkable_launcher=yes; else echo omarkable_launcher=no; fi
  if [ -f "$R/run/systemd/transient/omarkable-session.service" ]; then echo omarkable_session=yes; else echo omarkable_session=no; fi
  if [ -f "$R/home/root/omarkable/full/state/auto-update.env" ]; then
    printf 'auto_update_recorded=%s\n' "$(sed -n 's/^previous=//p' "$R/home/root/omarkable/full/state/auto-update.env" | head -n 1)"
  else
    echo auto_update_recorded=
  fi
  v=$(auto_update_raw)
  printf 'auto_update=%s\n' "${v:-absent}"
  printf 'battery_capacity=%s\nbattery_status=%s\n' "$(rd "$R/sys/class/power_supply/max1726x_battery/capacity")" "$(rd "$R/sys/class/power_supply/max1726x_battery/status")"
  if paired; then echo cloud_signed_in=yes; else echo cloud_signed_in=no; fi
  printf 'notebooks=%s\n' "$(notebook_count)"
  if command -v swupdate-from-image-file >/dev/null 2>&1; then echo installer=yes; else echo installer=no; fi
  echo rmr-status-end
}

# check_all NAME SHA VERSION WITH_IMAGE: every precondition; sets TARGET, PLAN_ID, prints BLOCKED lines.
check_all() {
  name=$1 want_sha=$2 version=$3 with_image=$4
  BLOCKED=0 TARGET='' PLAN_ID=''
  blk() { echo "BLOCKED: $*"; BLOCKED=1; }
  [ "$(osval "$R/etc/os-release" NAME)" = "Codex Linux" ] || blk "the tablet does not run the reMarkable OS (os-release says $(osval "$R/etc/os-release" NAME))"
  case $(rd "$R/proc/device-tree/model") in
    *"reMarkable Ferrari"*) ;;
    *) blk "this is not a reMarkable Paper Pro ($(rd "$R/proc/device-tree/model"))" ;;
  esac
  slot=$(running_slot)
  case $slot in
    a | b) TARGET=$(other "$slot") ;;
    *) blk "the running slot is unclear (root_part=$(rd "$LPGPR/root_part"), kernel root= does not match)" ;;
  esac
  if [ "$with_image" != service ]; then
    case $version in
      '' | *[!0-9.]*) blk "no release version given" ;;
      *) ver_ge "$version" "$MIN_VERSION" || blk "release $version uses reMarkable's older A/B schema; reMarkable's installer refuses it on this tablet (3.22 or newer only)" ;;
    esac
    case $name in
      '' | */* | .*) blk "bad image name" ;;
    esac
  fi
  [ "$(rd "$LPGPR/swu_status")" = 0 ] || blk "a reMarkable update is already installed and waiting for a restart (swu_status=$(rd "$LPGPR/swu_status")); restart the tablet first"
  [ "$(rd "$LPGPR/swu_applied")" = 0 ] || blk "the reMarkable OS started less than a minute ago (swu_applied=1); wait a minute and run again"
  rao=$(systemctl is-enabled rm-apply-ota.service 2>/dev/null | head -n 1)
  [ "$rao" = enabled ] || blk "reMarkable's slot switch (rm-apply-ota.service) is '$rao', not enabled; restart the tablet first"
  [ -e "$LOCK" ] && blk "an omarkable full-mode step is running ($LOCK)"
  if [ "$with_image" = service ]; then
    if ! command -v swupdate-ipc >/dev/null 2>&1; then
      blk "reMarkable's updater tool swupdate-ipc is missing on this tablet"
    elif ! ipc_trigger_ok; then
      blk "this reMarkable release's updater has no check-now command (swupdate-ipc hawkbitcfg --trigger); use Settings > General > Software on the tablet, or --image FILE"
    fi
    sa=$(systemctl is-active swupdate.service 2>/dev/null | head -n 1)
    [ "$sa" = active ] || blk "reMarkable's updater (swupdate.service) is not running ('$sa'); restart the tablet first"
    sh_=$(service_host)
    case $sh_ in
      '') blk "reMarkable's updater has no update server settings ($CFG, written by reMarkable's memfaultd at every start); restart the tablet first" ;;
      remarkable.com | *.remarkable.com) echo "service=$sh_ (reMarkable's update service, as reMarkable set up the tablet's own updater)" ;;
      *) blk "the tablet's updater points at $sh_, not at reMarkable's update service; nothing is asked" ;;
    esac
    has_route || blk "the tablet has no internet connection (no default route); connect it to Wi-Fi in the reMarkable's Settings"
  else
    command -v swupdate-from-image-file >/dev/null 2>&1 || blk "reMarkable's installer swupdate-from-image-file is missing on this tablet"
  fi
  [ -s "$PUBKEY" ] || blk "reMarkable's update key $PUBKEY is missing"
  grep -q -- '-H ferrari:1.0' "$SWARGS" 2>/dev/null || blk "reMarkable's updater settings ($SWARGS) do not name the Paper Pro hardware"
  cap=$(rd "$R/sys/class/power_supply/max1726x_battery/capacity")
  bst=$(rd "$R/sys/class/power_supply/max1726x_battery/status")
  case $bst in
    Charging | Full) ;;
    *) [ -n "$cap" ] && [ "$cap" -ge "$MIN_BATTERY" ] 2>/dev/null || blk "battery at ${cap:-?} % and not charging; charge it to $MIN_BATTERY % or plug it in" ;;
  esac
  if [ -n "$TARGET" ]; then
    tdev=$(dev_of "$TARGET")
    grep -q "^$tdev " "$R/proc/mounts" 2>/dev/null && blk "root_$TARGET ($tdev) is mounted"
    slot_look "$TARGET"
    case $SLOT_OS in
      omarkable) blk "root_$TARGET still holds omarkable full mode; run ./uninstall-omarchy.sh --full first (reMarkable-clean-wipe.sh does it for you)" ;;
    esac
    echo "target_slot=$TARGET ($tdev, now: ${SLOT_OS} ${SLOT_VERSION:-?})"
  fi
  img_sha=none
  if [ "$with_image" = yes ]; then
    f=$WORK/$name
    if [ ! -f "$f" ]; then
      blk "the image $f is not on the tablet"
    else
      img_sha=$(sha_of "$f")
      [ "$img_sha" = "$want_sha" ] || blk "the image on the tablet does not match its sha256 (got $img_sha)"
      hv=$(head -c 16384 "$f" 2>/dev/null | tr -d '\000' | sed -n 's/^[[:space:]]*version = "\([0-9.]*\)";.*/\1/p' | head -n 1)
      [ "$hv" = "$version" ] || blk "the image says it is release '${hv:-?}', not $version"
      need=$(($(wc -c <"$f") / 1024 + 65536))
      # shellcheck disable=SC2046
      set -- $(df -Pk "$R/tmp" 2>/dev/null | tail -n 1)
      [ -n "${4:-}" ] && [ "${4:-0}" -ge "$need" ] 2>/dev/null || blk "/tmp has ${4:-?} KiB free; reMarkable's installer unpacks the image there and needs $need KiB"
    fi
  elif [ "$with_image" = no ]; then
    echo "image: not copied to the tablet (dry run); a real run copies it to $WORK and checks it here"
  fi
  state="$slot $TARGET $(osval "$R/etc/os-release" IMG_VERSION) ${SLOT_OS}:${SLOT_VERSION} $want_sha $version $(rd "$LPGPR/swu_status")$(rd "$LPGPR/swu_applied") $(rd "$LPGPR/roota_errcnt")$(rd "$LPGPR/rootb_errcnt")"
  PLAN_ID=$(printf '%s' "$state" | sha256sum | cut -c1-16)
}

cmd_plan() {
  with=yes
  [ "${4:-}" = --no-image ] && with=no
  check_all "$1" "$2" "$3" "$with"
  echo "would: stop reMarkable's update service until the restart (update-engine, swupdate), so no automatic update runs beside this one"
  echo "would: run reMarkable's own installer: swupdate-from-image-file $WORK/$1"
  echo "  it checks reMarkable's signature with $PUBKEY, the hardware (ferrari:1.0), every part's sha256"
  echo "  and the chip's signing key (SRK hash), then writes root_${TARGET:-?} and that slot's bootloader copy"
  echo "  (mmcblk0boot$([ "$TARGET" = a ] && echo 0 || echo 1)), as every reMarkable update does"
  echo "would: check that root_${TARGET:-?} then holds release $3 and is marked to start (swu_status=1)"
  echo "would: restart; reMarkable's rm-apply-ota switches to root_${TARGET:-?} on the way down"
  echo "never: notebooks, settings, the data partition, the boot selection by our own hand"
  echo "PLAN_ID=$PLAN_ID"
  [ "$BLOCKED" = 0 ] || exit 3
  exit 0
}

cmd_install() {
  name=$1 sha=$2 version=$3
  shift 3
  pid='' phrase=''
  while [ $# -gt 0 ]; do
    case $1 in
      --plan-id) pid=$2; shift 2 ;;
      --confirm) phrase=$2; shift 2 ;;
      *) echo "unknown option $1" >&2; exit 2 ;;
    esac
  done
  check_all "$name" "$sha" "$version" yes
  [ "$BLOCKED" = 0 ] || exit 3
  if [ -z "$pid" ] || [ "$pid" != "$PLAN_ID" ]; then
    echo "REFUSED: the plan id '$pid' is not this plan's ($PLAN_ID): the tablet changed since the plan. Plan again."
    exit 4
  fi
  if [ "$phrase" != "REINSTALL root_$TARGET" ]; then
    echo "REFUSED: the confirmation must be exactly 'REINSTALL root_$TARGET'."
    exit 4
  fi
  f=$WORK/$name
  echo "stopping reMarkable's update service until the restart"
  systemctl stop update-engine.service swupdate.service swupdate.socket 2>&1 || true
  echo "running reMarkable's installer (about 5 minutes): swupdate-from-image-file $f"
  swupdate-from-image-file "$f" >"$WORK/swupdate.log" 2>&1
  rc=$?
  tail -n 20 "$WORK/swupdate.log" | sed 's/^/  | /'
  if [ "$rc" != 0 ]; then
    echo "FAILED: reMarkable's installer stopped (exit $rc). The tablet keeps running root_$(other "$TARGET")."
    echo "root_$TARGET may be incomplete; it is not marked to start, so the next restart starts root_$(other "$TARGET") as before."
    systemctl start swupdate.socket swupdate.service update-engine.service >/dev/null 2>&1 || true
    exit 5
  fi
  st=$(rd "$LPGPR/swu_status")
  if [ "$st" != 1 ]; then
    echo "FAILED: the installer finished but did not mark the update (swu_status=$st); the next restart would not switch."
    exit 5
  fi
  slot_look "$TARGET"
  if [ "$SLOT_OS" != codex ] || [ "$SLOT_VERSION" != "$version" ] || [ "$SLOT_KERNEL" != yes ]; then
    echo "FAILED: root_$TARGET reads as '$SLOT_OS ${SLOT_VERSION:-?}' (kernel: $SLOT_KERNEL), not the reMarkable OS $version."
    exit 5
  fi
  echo "root_$TARGET holds the reMarkable OS $version (read back read-only); marked to start at the next restart"
  echo "OMK_RMR_INSTALLED slot=$TARGET version=$version"
}

cmd_service_plan() {
  running=$(osval "$R/etc/os-release" IMG_VERSION)
  check_all service none "$running" service
  echo "would: ask reMarkable's own update service now, from this tablet, with its own updater (swupdate-ipc hawkbitcfg -t),"
  echo "  the updater, settings and identity reMarkable set up for the reMarkable app's update check; nothing comes from a computer"
  echo "would: let reMarkable's updater download the release reMarkable offers this tablet (newer than ${running:-?}, or none)"
  echo "  and write it to root_${TARGET:-?} and that slot's bootloader copy after checking reMarkable's signature, the"
  echo "  hardware (ferrari:1.0) and every part, as every reMarkable update does; then switch its polling off again"
  echo "would: check that root_${TARGET:-?} then holds a reMarkable release and is marked to start (swu_status=1)"
  echo "would: restart; reMarkable's rm-apply-ota switches to root_${TARGET:-?} on the way down"
  echo "if reMarkable offers nothing newer: nothing is written and the tablet stays as it is"
  echo "never: notebooks, settings, the data partition, the boot selection by our own hand, the tablet's id or token off the tablet"
  echo "PLAN_ID=$PLAN_ID"
  [ "$BLOCKED" = 0 ] || exit 3
  exit 0
}

# journal_since T0: reMarkable's updater's own log lines since T0 (epoch seconds).
journal_since() { journalctl -u swupdate.service --since "@$1" -o cat --no-pager 2>/dev/null; }
ipc_off() { swupdate-ipc hawkbitcfg -d >/dev/null 2>&1 || true; }

cmd_service_update() {
  pid='' phrase='' owait=240 uwait=2700 poll=5
  while [ $# -gt 0 ]; do
    case $1 in
      --plan-id) pid=$2; shift 2 ;;
      --confirm) phrase=$2; shift 2 ;;
      --offer-wait) owait=$2; shift 2 ;;
      --poll) poll=$2; shift 2 ;;
      *) echo "unknown option $1" >&2; exit 2 ;;
    esac
  done
  case "$owait:$poll" in *[!0-9:]* | :* | *:) echo "--offer-wait and --poll need seconds" >&2; exit 2 ;; esac
  running=$(osval "$R/etc/os-release" IMG_VERSION)
  check_all service none "$running" service
  [ "$BLOCKED" = 0 ] || exit 3
  if [ -z "$pid" ] || [ "$pid" != "$PLAN_ID" ]; then
    echo "REFUSED: the plan id '$pid' is not this plan's ($PLAN_ID): the tablet changed since the plan. Plan again."
    exit 4
  fi
  if [ "$phrase" != "REINSTALL root_$TARGET" ]; then
    echo "REFUSED: the confirmation must be exactly 'REINSTALL root_$TARGET'."
    exit 4
  fi
  mkdir -p "$WORK" || exit 5
  t0=$(date +%s)
  echo "asking reMarkable's update service with the tablet's own updater (swupdate-ipc hawkbitcfg -t)"
  if ! swupdate-ipc hawkbitcfg -t >"$WORK/swupdate-ipc.log" 2>&1; then
    sed 's/^/  | /' "$WORK/swupdate-ipc.log" | tail -n 5
    ipc_off
    echo "FAILED: reMarkable's updater did not take the check. Nothing was written."
    exit 5
  fi
  started=no done_at=''
  while :; do
    el=$(($(date +%s) - t0))
    j=$(journal_since "$t0")
    case $j in *"Software Update started"*) started=yes ;; esac
    case $j in
      *"SWUPDATE failed"*)
        printf '%s\n' "$j" | tail -n 8 | sed 's/^/  | /'
        ipc_off
        echo "FAILED: reMarkable's updater stopped (its journal lines are above). The tablet keeps running root_$(other "$TARGET");"
        echo "root_$TARGET is not marked to start, so the next restart starts root_$(other "$TARGET") as before."
        exit 5 ;;
    esac
    [ "$(rd "$LPGPR/swu_status")" = 1 ] && break
    case $j in *"SWUPDATE successful"*) [ -n "$done_at" ] || done_at=$el ;; esac
    if [ -n "$done_at" ] && [ $((el - done_at)) -ge "$owait" ]; then
      ipc_off
      echo "FAILED: reMarkable's updater finished but did not mark the update (swu_status=$(rd "$LPGPR/swu_status")); the next restart would not switch."
      exit 5
    fi
    if [ "$started" = no ] && [ "$el" -ge "$owait" ]; then
      ipc_off
      echo "reMarkable's update service offered this tablet no release newer than ${running:-?} within $owait s; nothing was written."
      echo "OMK_RMR_NO_UPDATE running=${running:-?}"
      exit 6
    fi
    if [ "$el" -ge "$uwait" ]; then
      ipc_off
      echo "FAILED: reMarkable's updater did not finish within $uwait s. Nothing is marked to start; restart the tablet before trying again."
      exit 5
    fi
    sleep "$poll"
  done
  ipc_off
  slot_look "$TARGET"
  if [ "$SLOT_OS" != codex ] || [ -z "$SLOT_VERSION" ] || [ "$SLOT_KERNEL" != yes ] || ! ver_ge "$SLOT_VERSION" "${running:-0}"; then
    echo "FAILED: root_$TARGET reads as '$SLOT_OS ${SLOT_VERSION:-?}' (kernel: $SLOT_KERNEL), not a reMarkable release at least ${running:-?}."
    exit 5
  fi
  echo "root_$TARGET holds the reMarkable OS $SLOT_VERSION from reMarkable's update service (read back read-only); marked to start at the next restart"
  echo "OMK_RMR_INSTALLED slot=$TARGET version=$SLOT_VERSION"
}

cmd_reboot() {
  echo rmr-reboot-queued
  systemctl --no-block reboot
}

cmd_awake() {
  if [ "$1" = on ]; then
    [ -w "$R/sys/power/wake_lock" ] && echo "omarkable-clean-wipe 3600000000000" >"$R/sys/power/wake_lock"
  else
    [ -w "$R/sys/power/wake_unlock" ] && echo omarkable-clean-wipe >"$R/sys/power/wake_unlock"
  fi
  true
}

notebooks_state() { printf '%s %s %s' "$(notebook_count)" "$(find "$XDATA/xochitl" 2>/dev/null | wc -l | tr -d ' ')" "$(du -sk "$XDATA/xochitl" 2>/dev/null | cut -f1)"; }

cmd_notebooks_plan() {
  BLOCKED=0
  [ "$(osval "$R/etc/os-release" NAME)" = "Codex Linux" ] || { echo "BLOCKED: the tablet does not run the reMarkable OS"; BLOCKED=1; }
  if paired; then
    echo "BLOCKED: the tablet is signed in to the reMarkable cloud. Deleting notebooks now would let the next sync delete"
    echo "BLOCKED: them in the cloud too. Use reMarkable's own reset instead: Settings > General > Reset (it signs out first),"
    echo "BLOCKED: or sign out (Settings > Account) and run this again."
    BLOCKED=1
  fi
  echo "notebooks=$(notebook_count) in $XDATA/xochitl ($(du -sk "$XDATA/xochitl" 2>/dev/null | cut -f1) KiB)"
  echo "would: stop the reMarkable app, delete everything in $XDATA/xochitl, start the app again"
  echo "never: settings, the SSH key, Wi-Fi, the reMarkable OS itself"
  PLAN_ID=$(notebooks_state | sha256sum | cut -c1-16)
  echo "PLAN_ID=$PLAN_ID"
  [ "$BLOCKED" = 0 ] || exit 3
}

cmd_notebooks_wipe() {
  pid='' phrase=''
  while [ $# -gt 0 ]; do
    case $1 in
      --plan-id) pid=$2; shift 2 ;;
      --confirm) phrase=$2; shift 2 ;;
      *) echo "unknown option $1" >&2; exit 2 ;;
    esac
  done
  (cmd_notebooks_plan) >/dev/null || { echo "BLOCKED: run notebooks-plan to see why"; exit 3; }
  want=$(notebooks_state | sha256sum | cut -c1-16)
  [ -n "$pid" ] && [ "$pid" = "$want" ] || { echo "REFUSED: the plan id is not this plan's ($want). Plan again."; exit 4; }
  [ "$phrase" = "WIPE NOTEBOOKS" ] || { echo "REFUSED: the confirmation must be exactly 'WIPE NOTEBOOKS'."; exit 4; }
  systemctl stop xochitl.service 2>&1 || true
  # Only the entries of the notebook folder; the folder itself stays.
  find "$XDATA/xochitl" -mindepth 1 -maxdepth 1 -exec rm -rf {} + 2>&1
  left=$(find "$XDATA/xochitl" -mindepth 1 2>/dev/null | wc -l | tr -d ' ')
  # xochitl.service allows 4 starts in 600 s; reset its counter right before the one start.
  systemctl reset-failed xochitl.service >/dev/null 2>&1 || true
  systemctl start xochitl.service 2>&1 || true
  if [ "$left" != 0 ]; then echo "FAILED: $left entries are left in $XDATA/xochitl"; exit 5; fi
  echo "OMK_RMR_NOTEBOOKS_WIPED"
}

cmd_auto_update_restore() {
  case $1 in
    absent) val='' ;;
    *[!A-Za-z0-9]* | '') echo "refusing the AutoUpdate value '$1'"; exit 2 ;;
    *) val=$1 ;;
  esac
  [ -f "$XCONF" ] || { [ -z "$val" ] && { echo "auto_update=absent"; exit 0; }; mkdir -p "$(dirname "$XCONF")"; : >"$XCONF"; }
  awk -v val="$val" '
    /^\[/ { if (g == "[General]" && !done) { if (val != "") print "AutoUpdate=" val; done = 1 } g = $0; print; next }
    g == "[General]" && /^AutoUpdate=/ { if (!done) { if (val != "") print "AutoUpdate=" val; done = 1 } next }
    { print }
    END { if (!done && val != "") { if (g != "[General]") print "[General]"; print "AutoUpdate=" val } }' "$XCONF" >"$XCONF.omk" || exit 5
  mv -f "$XCONF.omk" "$XCONF" || exit 5
  v=$(auto_update_raw)
  echo "auto_update=${v:-absent}"
}

cmd_cleanup() {
  rm -rf "$WORK" 2>/dev/null
  if [ -e "$WORK" ]; then echo "FAILED: $WORK is still there"; exit 5; fi
  echo rmr-cleaned
}

c=${1:-}
[ $# -gt 0 ] && shift
case $c in
  status) cmd_status ;;
  pubkey) cat "$PUBKEY" ;;
  plan) [ $# -ge 3 ] || exit 2; cmd_plan "$@" ;;
  install) [ $# -ge 3 ] || exit 2; cmd_install "$@" ;;
  service-plan) cmd_service_plan ;;
  service-update) cmd_service_update "$@" ;;
  reboot) cmd_reboot ;;
  awake) cmd_awake "${1:-off}" ;;
  notebooks-plan) cmd_notebooks_plan ;;
  notebooks-wipe) cmd_notebooks_wipe "$@" ;;
  auto-update-restore) [ $# -ge 1 ] || exit 2; cmd_auto_update_restore "$1" ;;
  cleanup) cmd_cleanup ;;
  *) echo "usage: status | pubkey | plan | install | service-plan | service-update | reboot | awake | notebooks-plan | notebooks-wipe | auto-update-restore | cleanup" >&2; exit 2 ;;
esac

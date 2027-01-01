#!/usr/bin/bash
# omk-sim-vm.sh: the session simulator's side inside its Linux VM (docs/simulator.md). Runs as root in
# the VM; tools/sim/sim.sh pushes the checkout to /var/lib/omk-sim/src and calls it over ssh.
#
#   omk-sim-vm.sh setup            VM prerequisites: the generic kernel (uinput), the input devices
#                                  service, the container unit, libinput's and omarkable's udev rules
#   omk-sim-vm.sh build-root       the full-mode root, the way the tablet's installers build it: the Arch
#                                  Linux ARM tarball (md5 checked), rootfs/ + branding + apps laid out as
#                                  install-light.sh lays them, full/overlay plus the slot's installer copies
#                                  as prepare lays them, then rootfs/setup-chroot.sh and every
#                                  apps/*/install.sh inside it (systemd-nspawn, not booted). Skipped when the
#                                  root exists; --force builds a new one. OMK_SIM_APPS="a b" limits the apps
#                                  (default: all, as the real install)
#   omk-sim-vm.sh configure        the simulator's own settings in the root (below), and the simulated
#                                  bridge built from SRC/bridge; run before every start
#   omk-sim-vm.sh start|stop|status   the booted root (systemd-nspawn --boot as omk-sim-root.service)
#   omk-sim-vm.sh build            build-root, configure, start, as one transient unit (sim.sh up runs it
#                                  that way so a long first build survives a dropped ssh)
#
# What "configure" changes in the root, and only in the simulator's root (the tablet never gets these):
#   - skips the units that need the tablet's hardware (boot acknowledgement and its deadline, the USB
#     gadget, the home on the reMarkable's data partition, the front light, iwd, networkd, timesyncd)
#     with a drop-in ConditionVirtualization=!container each: a mask would not last, because the dev
#     loop copies full/overlay's unit files over /etc/systemd/system and enables them
#   - sshd on port 46622 with the simulator's key (/var/lib/omk-sim/authorized_keys) for root
#   - /usr/lib/omarkable/bin/omarkable-panel = the simulated bridge (bridge/src/engine-sim.c), and
#     /usr/lib/omarkable/vendor/lib/ld-linux-aarch64.so.1 = a link to the root's OWN loader, so the real
#     session script starts it unchanged; no file of reMarkable's is anywhere in the VM
#   - SEATD_VTBOUND=0 for the session (a container has no virtual terminals)
#   - state/firstrun.done unless OMK_SIM_FIRSTRUN=1 (start on the desktop, not the wizard)
set -euo pipefail
export LC_ALL=C

B=/var/lib/omk-sim
SRC=$B/src
R=$B/root
OUT=$B/out
CACHE=$B/cache
LOGS=$B/logs
LIB=/usr/local/lib/omk-sim
TARBALL=$CACHE/alarm-aarch64.tar.gz
ALARM_URL=http://os.archlinuxarm.org/os/ArchLinuxARM-aarch64-latest.tar.gz
SSH_PORT=46622
SIM_SKIP="omarkable-boot-ok.service omarkable-boot-deadline.timer omarkable-boot-deadline.service
  omarkable-usb-gadget.service omarkable-storage.service omarkable-frontlight.service omarkable-marker.service
  omarkable-slumber.service omarkable-launchboost.service iwd.service
  systemd-networkd.service systemd-networkd.socket systemd-networkd-wait-online.service
  systemd-timesyncd.service systemd-zram-setup@zram0.service omarkable-bluetooth-hw.service bluetooth.service"
SIM_ENABLE="omarkable-session.service sshd.service"

log() { printf '%s omk-sim-vm: %s\n' "$(date '+%T')" "$*" >&2; }
die() { log "error: $*"; exit 1; }
[ "$(id -u)" = 0 ] || die "run as root"
mkdir -p "$OUT" "$CACHE" "$LOGS"

nspawn_run() { # ROOT CMD...: run a command in a root that is not booted
  local root=$1; shift
  systemd-nspawn -q -D "$root" --as-pid2 --resolv-conf=replace-host --timezone=off --register=no \
    --setenv=LANG=C.UTF-8 --setenv=OMK_YES=1 --setenv=OMK_USER=omk "$@"
}

mounts_under() { awk -v p="$1/" 'index($2, p) == 1 { print $2 }' /proc/mounts; }

cmd_setup() {
  if grep -q cloud <<< "$(uname -r)"; then
    log "the cloud kernel has no uinput: installing Debian's generic kernel (the VM must restart once)"
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq linux-image-arm64 >/dev/null
    DEBIAN_FRONTEND=noninteractive apt-get purge -y -qq linux-image-cloud-arm64 "linux-image-$(uname -r)" >/dev/null 2>&1 || true
    update-grub >/dev/null 2>&1 || true
    exit 10
  fi
  for p in systemd-nspawn gcc python3 make; do command -v "$p" >/dev/null || die "missing $p (the VM's provision step installs it)"; done
  modprobe uinput
  [ -c /dev/uinput ] || die "no /dev/uinput"
  install -d "$LIB"
  install -m 0755 "$SRC/tools/sim/vm/omk-sim-vm.sh" "$LIB/omk-sim-vm.sh"
  install -m 0755 "$SRC/tools/sim/vm/omk-sim-input.py" "$LIB/omk-sim-input.py"
  install -m 0644 "$SRC/tools/sim/vm/omk-sim-input.service" /etc/systemd/system/omk-sim-input.service
  install -m 0644 "$SRC/tools/sim/vm/omk-sim-root.service" /etc/systemd/system/omk-sim-root.service
  # The root's palm-rejection rule on the VM's udev (as light mode puts it on the stock side), so libinput
  # in the simulated session sees pen and touch in one device group.
  install -m 0644 "$SRC/rootfs/config/udev/91-omarkable-pen-touch.rules" /etc/udev/rules.d/91-omarkable-pen-touch.rules
  # The VM's own input devices (Apple's virtual keyboard and digitizer, the ACPI power button) are not
  # the tablet's: libinput in the simulated session ignores every device but the five simulated ones.
  cat > /etc/udev/rules.d/89-omk-sim-only-tablet-input.rules <<'EOF'
# omarkable session simulator (docs/simulator.md): libinput sees only the simulated tablet devices.
SUBSYSTEM!="input", GOTO="omk_sim_end"
KERNEL!="event*", GOTO="omk_sim_end"
ATTRS{name}=="Elan touch input|Elan marker input|rM_Keyboard|30370000.snvs:snvs-powerkey|Hall effect sensors", GOTO="omk_sim_end"
ENV{LIBINPUT_IGNORE_DEVICE}="1"
LABEL="omk_sim_end"
EOF
  udevadm control --reload-rules
  [ -e "$OUT/interrupts" ] || printf '           CPU0       CPU1       CPU2       CPU3       \n' > "$OUT/interrupts"
  systemctl daemon-reload
  systemctl enable -q omk-sim-input.service
  systemctl restart omk-sim-input.service
  udevadm settle
  udevadm trigger --action=change --subsystem-match=input
  log "setup done: $(python3 "$LIB/omk-sim-input.py" list | tr -s ' ' | paste -sd ';' -)"
}

cmd_build_root() {
  local force=0
  [ "${1:-}" = --force ] && force=1
  if [ -f "$R/.omk-rootfs" ] && [ "$force" = 0 ]; then log "root present ($(cat "$R/.omk-rootfs")); --force rebuilds it"; return 0; fi
  [ -f "$SRC/rootfs/setup-chroot.sh" ] || die "no checkout in $SRC (sim.sh pushes it)"
  if [ ! -f "$TARBALL" ]; then
    log "downloading the Arch Linux ARM root (about 800 MB), as install-light.sh does without a pushed tarball"
    wget -q -O "$TARBALL.md5" "$ALARM_URL.md5"
    wget -q -O "$TARBALL.part" "$ALARM_URL"
    mv -f "$TARBALL.part" "$TARBALL"
  fi
  if [ -f "$TARBALL.md5" ]; then
    want=$(cut -d' ' -f1 < "$TARBALL.md5"); got=$(md5sum < "$TARBALL" | cut -d' ' -f1)
    [ "$want" = "$got" ] || die "md5 mismatch for $TARBALL: want $want got $got (delete it and run again)"
  fi
  systemctl stop omk-sim-root.service 2>/dev/null || true
  local P=$B/root.partial t0
  t0=$(date +%s)
  [ -z "$(mounts_under "$P")" ] || die "something is mounted under $P"
  rm -rf "$P"; mkdir -p "$P"
  log "extracting $(basename "$TARBALL")"
  tar --numeric-owner -xpzf "$TARBALL" -C "$P"
  [ -x "$P/usr/bin/bash" ] && [ -f "$P/etc/pacman.conf" ] || die "extracted tree looks wrong"
  printf 'ArchLinuxARM-aarch64 md5 %s extracted %s (omarkable session simulator)\n' "$(md5sum < "$TARBALL" | cut -d' ' -f1)" "$(date '+%F')" > "$P/.omk-rootfs"
  # The share, as install-light.sh lays it out (rootfs/ + VERSION + branding + apps).
  local S=$P/usr/local/share/omarkable
  mkdir -p "$S/branding/style2" "$S/apps"
  cp -a "$SRC/rootfs/." "$S/"
  [ -f "$SRC/VERSION" ] && cp "$SRC/VERSION" "$S/VERSION"
  for f in "$SRC"/branding/dist/*.png "$SRC/branding/dist/styles.json"; do [ -f "$f" ] && cp "$f" "$S/branding/"; done
  for f in "$SRC"/branding/dist/style2/*.png; do [ -f "$f" ] && cp "$f" "$S/branding/style2/"; done
  cp -a "$SRC/apps/." "$S/apps/"
  chown -R 0:0 "$S"
  # full/overlay and the slot's installer copies, as install-full.sh prepare lays them out, so this is a
  # full-mode root (setup-chroot.sh keeps root's password field for key logins on one).
  cp -a "$SRC/full/overlay/." "$P/"
  install -d "$P/usr/lib/omarkable/full"
  for f in "$SRC"/full/lib/* "$SRC/full/install-full.sh" "$SRC/full/kernel-pin.env"; do [ -f "$f" ] && install -m 0644 "$f" "$P/usr/lib/omarkable/full/"; done
  chown -R 0:0 "$P/usr/lib/omarkable" "$P/etc/systemd" "$P/etc/udev" "$P/etc/ssh" 2>/dev/null || true
  [ -f "$P/etc/sudoers.d/20-omarkable-full" ] && chmod 0440 "$P/etc/sudoers.d/20-omarkable-full"
  mkdir -p "$P/var/lib/omarkable/state"
  # state/session.conf exists on every tablet before the setup runs (install-light.sh writes the commented
  # defaults, prepare copies light mode's); setup-chroot.sh reads it for the time zone.
  [ -f "$P/var/lib/omarkable/state/session.conf" ] ||
    printf '# omarkable session settings (shell syntax); the simulator starts with the defaults.\n' > "$P/var/lib/omarkable/state/session.conf"
  log "rootfs/setup-chroot.sh (pacman -Syu and the base session; several minutes)"
  nspawn_run "$P" /usr/bin/bash /usr/local/share/omarkable/setup-chroot.sh
  [ -f "$P/var/lib/omarkable/setup-ok" ] || die "setup-chroot.sh did not finish (no setup-ok)"
  local apps=${OMK_SIM_APPS:-all} inst name failed=""
  for inst in "$S"/apps/*/install.sh; do
    name=$(basename "$(dirname "$inst")")
    case " $apps " in *" all "* | *" $name "*) ;; *) log "app $name: left out (OMK_SIM_APPS)"; continue ;; esac
    log "app $name"
    nspawn_run "$P" /usr/bin/bash "/usr/local/share/omarkable/apps/$name/install.sh" || { log "warning: app $name failed (exit $?)"; failed="$failed $name"; }
  done
  echo "${failed# }" > "$P/var/lib/omarkable/sim-apps-failed"
  [ -z "$(mounts_under "$R")" ] || die "something is mounted under $R"
  rm -rf "$R"
  mv "$P" "$R"
  log "root built in $(( $(date +%s) - t0 )) s ($(du -sh "$R" | cut -f1)); apps failed: ${failed:-none}"
}

cmd_configure() {
  [ -f "$R/.omk-rootfs" ] || die "no root yet (build-root)"
  local u
  # The simulated bridge, built here from the pushed bridge sources (make -C bridge sim).
  log "building the simulated bridge"
  make -s -C "$SRC/bridge" sim CC=gcc SIM_OUT="$B/build/omarkable-panel-sim" > "$LOGS/bridge-build.log" 2>&1 ||
    { cat "$LOGS/bridge-build.log" >&2; die "the simulated bridge did not build"; }
  install -D -m 0755 "$B/build/omarkable-panel-sim" "$R/usr/lib/omarkable/bin/omarkable-panel"
  install -d "$R/usr/lib/omarkable/vendor/lib"
  ln -sfn /usr/lib/ld-linux-aarch64.so.1 "$R/usr/lib/omarkable/vendor/lib/ld-linux-aarch64.so.1"
  printf 'This is the omarkable session simulator: the display runtime is not here. The bridge in\n/usr/lib/omarkable/bin is the simulated one (docs/simulator.md); the loader link points at the root'"'"'s own.\n' \
    > "$R/usr/lib/omarkable/vendor/README.sim"
  install -d "$R/usr/share/remarkable"
  printf 'omarkable session simulator: no waveforms here (they exist only on a tablet).\n' > "$R/usr/share/remarkable/README.sim"
  # Units that need the tablet's hardware: skipped in a container. (A /dev/null mask left by an earlier
  # simulator version goes; the overlay's unit file comes back.)
  for u in $SIM_SKIP; do
    if [ "$(readlink "$R/etc/systemd/system/$u" 2>/dev/null)" = /dev/null ]; then
      rm -f "$R/etc/systemd/system/$u"
      [ -f "$SRC/full/overlay/etc/systemd/system/$u" ] && install -m 0644 "$SRC/full/overlay/etc/systemd/system/$u" "$R/etc/systemd/system/$u"
    fi
    install -d -m 0755 "$R/etc/systemd/system/$u.d"
    printf '# omarkable session simulator: this unit needs the tablet (docs/simulator.md).\n[Unit]\nConditionVirtualization=!container\n' \
      > "$R/etc/systemd/system/$u.d/50-omk-sim.conf"
  done
  # The system configuration prepare writes into every slot (install-full.sh do_sysconfig): its masks and
  # masked generators, read from the installer so the two never drift; the hardware parts stay out.
  local OMK_MASK_IN_FULL="" OMK_MASK_GENERATORS="" g
  eval "$(grep -E '^OMK_(MASK_IN_FULL|MASK_GENERATORS)="' "$SRC/full/install-full.sh")"
  [ -n "$OMK_MASK_IN_FULL" ] && [ -n "$OMK_MASK_GENERATORS" ] || die "no unit lists in full/install-full.sh"
  # the installer's own omk_mask_units: Arch's autovt@.service link is replaced, a failure says why
  # shellcheck disable=SC1091,SC2086
  ( . "$SRC/full/lib/omk-slot.sh" && omk_mask_units "$R" $OMK_MASK_IN_FULL ) || die "could not mask $OMK_MASK_IN_FULL"
  mkdir -p "$R/etc/systemd/system-generators" "$R/var/log/journal" "$R/var/log/omarkable"
  for g in $OMK_MASK_GENERATORS; do ln -sfn /dev/null "$R/etc/systemd/system-generators/$g"; done
  [ -f "$R/etc/vconsole.conf" ] || echo "KEYMAP=us" > "$R/etc/vconsole.conf"
  systemctl --root="$R" enable $SIM_ENABLE >/dev/null 2>&1 || die "could not enable $SIM_ENABLE"
  # The simulated engine's LCDIF counter over /proc/interrupts, before the session starts (its
  # panel-ready check, the bridge's status and frame-counting tests read the lcdif line there).
  cat > "$R/etc/systemd/system/omk-sim-interrupts.service" <<'EOF'
# omarkable session simulator: the simulated panel's LCDIF frame counter as /proc/interrupts (docs/simulator.md).
[Unit]
Description=omarkable session simulator: simulated LCDIF interrupts
DefaultDependencies=no
Before=omarkable-session.service
ConditionPathExists=/var/lib/omarkable/sim/interrupts

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/bin/mount --bind -o ro /var/lib/omarkable/sim/interrupts /proc/interrupts
ExecStop=-/usr/bin/umount /proc/interrupts

[Install]
WantedBy=multi-user.target
EOF
  systemctl --root="$R" enable omk-sim-interrupts.service >/dev/null 2>&1 || die "could not enable omk-sim-interrupts.service"
  install -d -m 0755 "$R/etc/systemd/system/omarkable-session.service.d"
  printf '# omarkable session simulator: a container has no virtual terminals.\n[Service]\nEnvironment=SEATD_VTBOUND=0\n' \
    > "$R/etc/systemd/system/omarkable-session.service.d/50-omk-sim.conf"
  printf '# omarkable session simulator (docs/simulator.md)\nPort %s\n' "$SSH_PORT" > "$R/etc/ssh/sshd_config.d/90-omk-sim.conf"
  install -d -m 0700 "$R/root/.ssh"
  [ -f "$B/authorized_keys" ] && install -m 0600 "$B/authorized_keys" "$R/root/.ssh/authorized_keys"
  # Key logins as root: the password field "*" (as prepare writes it), never "!*".
  sed -i 's/^root:[^:]*:/root:*:/' "$R/etc/shadow"
  install -d "$R/var/lib/omarkable/state" "$R/var/lib/omarkable/sim"
  [ -f "$R/var/lib/omarkable/state/session.conf" ] || printf '# omarkable session settings (shell syntax); the simulator starts with the defaults.\n' \
    > "$R/var/lib/omarkable/state/session.conf"
  if [ "${OMK_SIM_FIRSTRUN:-0}" != 1 ]; then date '+%F %T' > "$R/var/lib/omarkable/state/firstrun.done"; fi
  printf 'OMK_SIM=1\nOMK_SIM_SSH_PORT=%s\n' "$SSH_PORT" > "$R/etc/omarkable/sim.env"
  [ -e "$OUT/interrupts" ] || printf '           CPU0       CPU1       CPU2       CPU3       \n' > "$OUT/interrupts"
  # The simulated devices' nodes in the root's own input group, as the root's udev does in full mode on
  # the tablet (the VM's input group has another gid; the gesture helper and the bridge open the nodes).
  local gid
  gid=$(awk -F: '$1 == "input" { print $3 }' "$R/etc/group")
  [ -n "$gid" ] || die "the root has no input group"
  printf '# omarkable session simulator: the simulated tablet devices in the root'"'"'s input group (gid %s).\nSUBSYSTEM=="input", KERNEL=="event*", ATTRS{name}=="Elan touch input|Elan marker input|rM_Keyboard|30370000.snvs:snvs-powerkey|Hall effect sensors", GROUP="%s", MODE="0660"\n' \
    "$gid" "$gid" > /etc/udev/rules.d/92-omk-sim-input-group.rules
  udevadm control --reload-rules
  udevadm trigger --action=change --subsystem-match=input
  udevadm settle
  local fr="done"
  [ "${OMK_SIM_FIRSTRUN:-0}" = 1 ] && fr=pending
  log "configured: hardware units skipped, sshd :$SSH_PORT, simulated bridge, first run $fr"
}

wait_ssh() {
  local i=0
  while [ "$i" -lt 120 ]; do
    grep -q ":$SSH_PORT " <<< "$(ss -ltn 2>/dev/null)" && return 0
    systemctl is-active -q omk-sim-root.service || { journalctl -u omk-sim-root.service -n 30 --no-pager >&2; die "the root did not stay up"; }
    sleep 0.5; i=$((i + 1))
  done
  die "sshd in the root did not listen on $SSH_PORT within 60 s"
}

cmd_start() {
  systemctl is-active -q omk-sim-input.service || systemctl start omk-sim-input.service
  # A running root restarts, so a new configuration (and the simulated bridge) takes effect.
  if systemctl is-active -q omk-sim-root.service; then systemctl restart omk-sim-root.service; else systemctl start omk-sim-root.service; fi
  wait_ssh
  log "up: the root is booted, sshd on :$SSH_PORT"
}

cmd_stop() {
  systemctl stop omk-sim-root.service 2>/dev/null || true
  log "stopped"
}

cmd_status() {
  printf 'kernel %s\n' "$(uname -r)"
  printf 'root %s\n' "$(cat "$R/.omk-rootfs" 2>/dev/null || echo absent)"
  printf 'input %s\nroot-service %s\n' "$(systemctl is-active omk-sim-input.service)" "$(systemctl is-active omk-sim-root.service)"
  printf 'build %s\n' "$(systemctl is-active omk-sim-build.service 2>/dev/null || true)"
  python3 "$LIB/omk-sim-input.py" list 2>/dev/null || true
  [ -f "$OUT/panel.json" ] && printf 'panel %s' "$(cat "$OUT/panel.json")"
  return 0
}

case ${1:-} in
  setup) cmd_setup ;;
  build-root) shift; cmd_build_root "$@" ;;
  configure) cmd_configure ;;
  start) cmd_start ;;
  stop) cmd_stop ;;
  status) cmd_status ;;
  build) shift; cmd_build_root "$@"; cmd_configure; cmd_start ;;
  *) sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac

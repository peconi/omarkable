#!/usr/bin/env bash
# sim.sh: the omarkable session simulator (docs/simulator.md). The real full-mode root (the Arch Linux ARM
# tarball, rootfs/setup-chroot.sh and every apps/*/install.sh, as the tablet's install runs them) booted in a
# container in a native arm64 Linux VM, with sway headless at the tablet's mode and scale, the real session,
# a simulated panel bridge that writes e-ink-like PNGs, and uinput devices named like the tablet's.
#
#   tools/sim/sim.sh up [--rebuild] [--firstrun]   create or start the VM, push this checkout, build the root
#                                                  once (about 20 to 30 minutes), boot it; again: seconds
#   tools/sim/sim.sh sync [omk-sync options]       device/omk-sync.sh --host sim (the dev loop, unchanged)
#   tools/sim/sim.sh with CMD ...                  a host tool with 'ssh sim' and 'scp' resolved (for example
#                                                  with device/tests/omarchy-menu-audit.sh --host sim)
#   tools/sim/sim.sh down [--vm]                   stop the simulated tablet (--vm: the VM too)
#   tools/sim/sim.sh status | logs [N]             what runs; the session's logs
#   tools/sim/sim.sh shot NAME [--out DIR]         NAME.png (the simulated panel, e-ink look) and
#                                                  NAME-screen.png (grim, the compositor's image) in DIR
#                                                  (default $OMK_SIM_SHOTS, else ./sim-shots)
#   tools/sim/sim.sh tap X Y [X Y ...]             finger taps (device/tests/omk-touchtap.py, unchanged)
#   tools/sim/sim.sh pen tap X Y | pen stroke X,Y X,Y ... [--pressure P] [--eraser] | pen swipe X1 Y1 X2 Y2
#   tools/sim/sim.sh swipe X1 Y1 X2 Y2 | two-finger X Y | long-press X Y
#   tools/sim/sim.sh key CHORD ... | type TEXT | power | folio attach|detach | lid open|close
#   tools/sim/sim.sh exec CMD ...                  a command in the live session as the session user
#   tools/sim/sim.sh ssh [CMD ...]                 a root shell (or command) in the simulated tablet
#   tools/sim/sim.sh ssh-config                    write and print the ssh config (Host sim)
# Coordinates are output pixels of the 2160x1620 landscape output (sway's HEADLESS-1 at scale 1.75).
#
# Settings (environment, or KEY=value lines in ${OMK_SIM_CONF:-~/.config/omarkable/sim.env}):
#   OMK_SIM_VM_HOST    ssh host of the Mac that runs the VM (Lima, vz); empty: this machine
#   OMK_SIM_LIMA_HOME  LIMA_HOME there (default ~/.lima)
#   OMK_SIM_DISK_IMAGE a sparse disk image attached at OMK_SIM_LIMA_HOME's volume when it is missing
#   OMK_SIM_CPUS (4), OMK_SIM_MEMORY (3, GiB), OMK_SIM_DISK (30, GiB), OMK_SIM_APPS (all)
#   OMK_SIM_KEY        the simulator's ssh key (default ~/.ssh/omarkable_sim_ed25519, made when missing)
# Exit: 0 done, 1 failed, 2 usage, 3 the simulator is not up.
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd -P)
REPO=$(cd "$HERE/../.." && pwd -P)
CONF=${OMK_SIM_CONF:-$HOME/.config/omarkable/sim.env}
if [ -f "$CONF" ]; then
  while IFS= read -r line; do
    case $line in OMK_SIM_[A-Z_]*=*) k=${line%%=*}; v=${line#*=}; v=${v#\"}; v=${v%\"}
      eval "[ -n \"\${$k+x}\" ]" || export "$k=$v" ;; esac
  done < "$CONF"
fi
VM_HOST=${OMK_SIM_VM_HOST:-}
LIMA_HOME_R=${OMK_SIM_LIMA_HOME:-}
DISK_IMAGE=${OMK_SIM_DISK_IMAGE:-}
NAME=omk-sim
CPUS=${OMK_SIM_CPUS:-4}
MEM=${OMK_SIM_MEMORY:-3}
DISK=${OMK_SIM_DISK:-30}
KEY=${OMK_SIM_KEY:-$HOME/.ssh/omarkable_sim_ed25519}
STATE_DIR=$HOME/.config/omarkable/sim
SSHCFG=$STATE_DIR/ssh_config
SSHCFG_ALONE=$STATE_DIR/ssh_config.standalone
KNOWN=$STATE_DIR/known_hosts
PORT=46622
VMB=/var/lib/omk-sim

log() { printf 'sim: %s\n' "$*" >&2; }
die() { log "error: $*"; exit "${2:-1}"; }
usage() { awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; }

# --- the VM host (Lima) ---
host_sh() { # SCRIPT: run a shell script on the VM host (bash, Lima on PATH, LIMA_HOME set)
  local pre="export PATH=${OMK_SIM_HOST_PATH:-/opt/homebrew/bin:/usr/local/bin}:\$PATH;" b64
  [ -n "$LIMA_HOME_R" ] && pre="$pre export LIMA_HOME='$LIMA_HOME_R';"
  if [ -n "$VM_HOST" ]; then
    # The script travels base64-encoded (the remote login shell may be zsh); stdin stays free for data.
    b64=$(printf '%s %s' "$pre" "$1" | base64 | tr -d '\n')
    ssh -o BatchMode=yes "$VM_HOST" "bash -c \"\$(echo $b64 | base64 -d)\""
  else bash -c "$pre $1"; fi
}
vm() { # ARGS: run a command as root in the VM (stdin passes through)
  host_sh "limactl shell --workdir / $NAME sudo $*"
}
vm_status() { host_sh "limactl list --format '{{.Status}}' $NAME 2>/dev/null" 2>/dev/null || true; }

ensure_vm() {
  if [ -n "$DISK_IMAGE" ] && [ -n "$LIMA_HOME_R" ]; then
    host_sh "[ -d $LIMA_HOME_R ] || { hdiutil attach -quiet -nobrowse -owners on -mountpoint $(dirname "$LIMA_HOME_R") $DISK_IMAGE && mkdir -p $LIMA_HOME_R; }"
  fi
  host_sh "command -v limactl >/dev/null" || die "Lima is not installed on ${VM_HOST:-this machine} (brew install lima)"
  local st; st=$(vm_status)
  if [ -z "$st" ]; then
    log "creating the VM $NAME (Debian 13 arm64, vz, $CPUS CPUs, $MEM GiB, $DISK GiB disk)"
    local remote_yaml=/tmp/omk-sim-lima-$$.yaml
    if [ -n "$VM_HOST" ]; then scp -q "$HERE/lima/omk-sim.yaml" "$VM_HOST:$remote_yaml"; else cp "$HERE/lima/omk-sim.yaml" "$remote_yaml"; fi
    host_sh "limactl create --tty=false --name $NAME --cpus $CPUS --memory $MEM --disk $DISK $remote_yaml >/dev/null && rm -f $remote_yaml"
    st=Stopped
  fi
  if [ "$st" != Running ]; then
    log "starting the VM"
    host_sh "limactl start --tty=false $NAME >/dev/null"
  fi
}

push_tree() {
  local stage; stage=$(mktemp -d "${TMPDIR:-/tmp}/omk-sim.XXXXXX")
  # shellcheck disable=SC2064
  trap "rm -rf '$stage'" EXIT
  mkdir -p "$stage/src/branding" "$stage/src/bridge" "$stage/src/tools"
  cp -R "$REPO/rootfs" "$REPO/apps" "$REPO/full" "$REPO/device" "$stage/src/"
  cp -R "$REPO/branding/dist" "$stage/src/branding/dist"
  cp -R "$REPO/bridge/src" "$REPO/bridge/Makefile" "$stage/src/bridge/"
  cp -R "$REPO/tools/sim" "$stage/src/tools/sim"
  bash "$REPO/tools/version.sh" > "$stage/src/VERSION" 2>/dev/null || rm -f "$stage/src/VERSION"
  find "$stage" -name .DS_Store -delete
  local tarf=""
  if grep -q bsdtar <<< "$(tar --version 2>/dev/null)"; then tarf="--no-mac-metadata --no-xattrs"; fi
  # shellcheck disable=SC2086
  COPYFILE_DISABLE=1 tar $tarf -C "$stage" -czf - src | vm "sh -c \"rm -rf $VMB/src.new && mkdir -p $VMB/src.new && tar --no-same-owner -xzf - -C $VMB/src.new && rm -rf $VMB/src && mv $VMB/src.new/src $VMB/src && rmdir $VMB/src.new\""
  rm -rf "$stage"
  trap - EXIT
  # The simulator's key for root in the simulated tablet.
  vm "sh -c \"cat > $VMB/authorized_keys\"" < "$KEY.pub"
  # The Arch Linux ARM tarball the installers use, when this machine has it (else the VM downloads it).
  local tb=$HOME/.cache/omarkable/ArchLinuxARM-aarch64-latest.tar.gz
  if [ -f "$tb" ] && [ -f "$tb.md5" ] && ! vm "test -f $VMB/cache/alarm-aarch64.tar.gz" 2>/dev/null; then
    log "copying the cached Arch Linux ARM tarball into the VM"
    vm "sh -c \"mkdir -p $VMB/cache && cat > $VMB/cache/alarm-aarch64.tar.gz.part\"" < "$tb"
    vm "sh -c \"cat > $VMB/cache/alarm-aarch64.tar.gz.md5\"" < "$tb.md5"
    vm "mv $VMB/cache/alarm-aarch64.tar.gz.part $VMB/cache/alarm-aarch64.tar.gz"
  fi
}

write_ssh_config() {
  mkdir -p "$STATE_DIR"
  {
    echo "# omarkable session simulator (tools/sim/sim.sh writes this file; docs/simulator.md)."
    echo "Host sim omk-sim"
    echo "  HostName 127.0.0.1"
    echo "  Port $PORT"
    echo "  User root"
    [ -n "$VM_HOST" ] && echo "  ProxyJump $VM_HOST"
    echo "  IdentityFile $KEY"
    echo "  IdentitiesOnly yes"
    echo "  IdentityAgent none"
    echo "  HostKeyAlias omk-sim"
    echo "  UserKnownHostsFile $KNOWN"
    echo "  StrictHostKeyChecking yes"
    echo "  ConnectTimeout 8"
    echo "  ServerAliveInterval 15"
  } > "$SSHCFG"
  # The user's own config after it (the jump host's definition); outside the Host block, or the Include
  # would apply only to sim.
  { cat "$SSHCFG"; echo "Match all"; echo "Include ~/.ssh/config"; } > "$SSHCFG_ALONE"
}

# The simulated tablet's host key, read through the VM (a trusted path) and pinned before the first login.
pin_host_key() {
  local k i=0
  while [ "$i" -lt 30 ]; do
    k=$(vm "cat $VMB/root/etc/ssh/ssh_host_ed25519_key.pub" 2>/dev/null | awk '{ print $1, $2 }') || k=""
    [ -n "$k" ] && break
    sleep 1; i=$((i + 1))
  done
  [ -n "$k" ] || die "the simulated tablet has no ssh host key yet"
  echo "omk-sim $k" > "$KNOWN"
}

sim_ssh() { ssh -F "$SSHCFG_ALONE" -o BatchMode=yes sim "$@"; }
need_up() { sim_ssh true 2>/dev/null || die "the simulator is not up (tools/sim/sim.sh up)" 3; }

follow_build() { # wait for the transient build unit in the VM, printing its progress
  local seen=0 n out st inv
  inv=$(vm "systemctl show -P InvocationID omk-sim-build.service" 2>/dev/null || true)
  while :; do
    out=$(vm "journalctl _SYSTEMD_INVOCATION_ID=$inv -o cat --no-pager" 2>/dev/null || true)
    n=$(printf '%s\n' "$out" | wc -l | tr -d ' ')
    if [ "$n" -gt "$seen" ]; then printf '%s\n' "$out" | sed -n "$((seen + 1)),\$p" | grep --line-buffered 'omk-sim-vm:\|error\|warning' >&2 || true; seen=$n; fi
    st=$(vm "systemctl is-active omk-sim-build.service" 2>/dev/null || true)
    case $st in active | activating | reloading) sleep 10 ;; *) break ;; esac
  done
  grep -qx success <<< "$(vm "systemctl show -P Result omk-sim-build.service" 2>/dev/null)" ||
    vm "test -f $VMB/root/.omk-rootfs" || die "the build failed (sim.sh logs build)"
}

cmd_up() {
  local rebuild=0 firstrun=0 t0; t0=$(date +%s)
  while [ $# -gt 0 ]; do case $1 in --rebuild) rebuild=1 ;; --firstrun) firstrun=1 ;; *) usage >&2; exit 2 ;; esac; shift; done
  [ -f "$KEY" ] || ssh-keygen -q -t ed25519 -N '' -C omarkable-sim -f "$KEY"
  write_ssh_config
  ensure_vm
  if vm "systemctl is-active -q omk-sim-build.service" 2>/dev/null; then
    log "a build is running in the VM; following it"
  else
    push_tree
    local rc=0
    vm "bash $VMB/src/tools/sim/vm/omk-sim-vm.sh setup" || rc=$?
    if [ "$rc" = 10 ]; then
      log "restarting the VM once for the generic kernel"
      host_sh "limactl stop $NAME >/dev/null && limactl start --tty=false $NAME >/dev/null"
      vm "bash $VMB/src/tools/sim/vm/omk-sim-vm.sh setup"
    elif [ "$rc" != 0 ]; then die "VM setup failed"; fi
    local force="" env="OMK_SIM_FIRSTRUN=$firstrun OMK_SIM_APPS=${OMK_SIM_APPS:-all}"
    [ "$rebuild" = 1 ] && force=--force
    if [ "$rebuild" = 1 ] || ! vm "test -f $VMB/root/.omk-rootfs" 2>/dev/null; then
      log "building the root in the VM (the first time takes 20 to 30 minutes; safe to interrupt and rerun up)"
      vm "systemctl reset-failed omk-sim-build.service" 2>/dev/null || true
      vm "systemd-run --quiet --unit=omk-sim-build --setenv=OMK_SIM_FIRSTRUN=$firstrun --setenv=OMK_SIM_APPS=\"${OMK_SIM_APPS:-all}\" /usr/local/lib/omk-sim/omk-sim-vm.sh build $force"
    else
      vm "env $env $VMB/src/tools/sim/vm/omk-sim-vm.sh configure"
      vm "$VMB/src/tools/sim/vm/omk-sim-vm.sh start"
    fi
  fi
  vm "systemctl is-active -q omk-sim-build.service" 2>/dev/null && follow_build
  vm "systemctl is-active -q omk-sim-root.service" || vm "$VMB/src/tools/sim/vm/omk-sim-vm.sh start"
  pin_host_key
  local i=0
  until sim_ssh true 2>/dev/null; do i=$((i + 1)); [ "$i" -lt 30 ] || die "no ssh to the simulated tablet"; sleep 1; done
  log "up in $(( $(date +%s) - t0 )) s: ssh -F $SSHCFG_ALONE sim (or add 'Include $SSHCFG' to ~/.ssh/config for plain 'ssh sim')"
}

# Host tools (device/omk-sync.sh, device/tests/omarchy-menu-audit.sh, ...) call plain 'ssh HOST' and
# 'scp': a wrapper on PATH makes them find Host sim without touching ~/.ssh/config.
cmd_with() {
  [ $# -gt 0 ] || { usage >&2; exit 2; }
  need_up
  local wrap rc=0 t
  wrap=$(mktemp -d "${TMPDIR:-/tmp}/omk-sim-ssh.XXXXXX")
  for t in ssh scp; do printf '#!/bin/sh\nexec %s -F %s "$@"\n' "$(command -v "$t")" "$SSHCFG_ALONE" > "$wrap/$t"; chmod +x "$wrap/$t"; done
  PATH="$wrap:$PATH" "$@" || rc=$?
  rm -rf "$wrap"
  return "$rc"
}

cmd_sync() {
  local rc=0 t0; t0=$(date +%s)
  cmd_with bash "$REPO/device/omk-sync.sh" --host sim "$@" || rc=$?
  log "sync finished in $(( $(date +%s) - t0 )) s (exit $rc)"
  return "$rc"
}

INPUT_PY=$HERE/vm/omk-sim-input.py
# A local Python script run in the simulated tablet with its arguments quoted for the remote shell
# (ssh joins its arguments into one command line: "type 'a && b'" must stay one argument).
sim_py() { # SCRIPT ARGS...
  local script=$1 q=""; shift
  need_up
  [ $# -gt 0 ] && q=$(printf ' %q' "$@")
  sim_ssh "python3 -$q" < "$script"
}
inject() { sim_py "$INPUT_PY" "$@"; }

session_env='XDG_RUNTIME_DIR=/run/user/1000 WAYLAND_DISPLAY=wayland-1 SWAYSOCK=$(ls /run/user/1000/sway-ipc.1000.*.sock 2>/dev/null | head -n 1) PATH=/usr/local/bin:/usr/bin HOME=/home/omk'
cmd_exec() {
  need_up
  local q="" a
  for a in "$@"; do q="$q '$(printf '%s' "$a" | sed "s/'/'\\\\''/g")'"; done
  sim_ssh "setpriv --reuid=omk --regid=omk --init-groups -- env -i $session_env $q"
}

cmd_shot() {
  local name="" out=${OMK_SIM_SHOTS:-./sim-shots}
  while [ $# -gt 0 ]; do case $1 in --out) out=$2; shift ;; -*) usage >&2; exit 2 ;; *) name=$1 ;; esac; shift; done
  [ -n "$name" ] || { usage >&2; exit 2; }
  need_up
  mkdir -p "$out"
  # Wait until the simulated panel settled: no update for 3 s (past the quality pass of the slowest
  # refresh level but calm) and the image written after the last one.
  local i=0 j
  while [ "$i" -lt 40 ]; do
    j=$(sim_ssh 'cat /var/lib/omarkable/sim/panel.json 2>/dev/null || echo "{}"; date +%s%3N; date -r /var/lib/omarkable/sim/updates.log +%s%3N 2>/dev/null || echo 0' || true)
    if printf '%s' "$j" | python3 -c '
import json, sys
lines = [l for l in sys.stdin.read().split("\n") if l.strip()]
try:
    p = json.loads(lines[0]); now = int(lines[1]); upd = int(lines[2])
except Exception:
    sys.exit(1)
sys.exit(0 if p["written_ms"] >= p["last_update_ms"] and now - upd > 3000 else 1)'; then break; fi
    sleep 0.5; i=$((i + 1))
  done
  sim_ssh 'cat /var/lib/omarkable/sim/panel.png' > "$out/$name.png"
  sim_ssh "setpriv --reuid=omk --regid=omk --init-groups -- env -i $session_env grim -" > "$out/$name-screen.png"
  log "$out/$name.png (simulated panel) and $out/$name-screen.png (compositor)"
}

cmd=${1:-}
[ $# -gt 0 ] && shift
case $cmd in
  up) cmd_up "$@" ;;
  sync) cmd_sync "$@" ;;
  with) cmd_with "$@" ;;
  down)
    [ -f "$SSHCFG_ALONE" ] || write_ssh_config
    vm "$VMB/src/tools/sim/vm/omk-sim-vm.sh stop" || true
    [ "${1:-}" = --vm ] && host_sh "limactl stop $NAME >/dev/null" && log "VM stopped"
    ;;
  status) vm "$VMB/src/tools/sim/vm/omk-sim-vm.sh status" ;;
  logs)
    if [ "${1:-}" = build ]; then vm "journalctl -u omk-sim-build.service -o cat --no-pager" | tail -n "${2:-60}"
    else need_up; sim_ssh "tail -n ${1:-40} /var/log/omarkable/session.log /var/log/omarkable/panel.log; tail -n 20 /var/lib/omarkable/sim/updates.log"; fi ;;
  shot) cmd_shot "$@" ;;
  tap) [ $# -ge 2 ] || { usage >&2; exit 2; }; sim_py "$REPO/device/tests/omk-touchtap.py" touch "$@" ;;
  pen)
    sub=${1:-}; [ $# -gt 0 ] && shift
    case $sub in
      tap) sim_py "$REPO/device/tests/omk-touchtap.py" pen "$@" ;;
      swipe) sim_py "$REPO/device/tests/omk-touchtap.py" penswipe "$@" ;;
      stroke) inject stroke "$@" ;;
      *) usage >&2; exit 2 ;;
    esac ;;
  swipe) inject swipe "$@" ;;
  two-finger) inject two-finger "$@" ;;
  long-press) inject long-press "$@" ;;
  key) inject key "$@" ;;
  type) inject type "$@" ;;
  power) inject power ;;
  folio | lid) inject "$cmd" "$@" ;;
  exec) cmd_exec "$@" ;;
  ssh) [ -f "$SSHCFG_ALONE" ] || write_ssh_config; if [ $# -gt 0 ]; then sim_ssh "$@"; else ssh -F "$SSHCFG_ALONE" sim; fi ;;
  ssh-config) write_ssh_config; cat "$SSHCFG"; log "plain 'ssh sim' and 'device/omk-sync.sh --host sim': add 'Include $SSHCFG' to ~/.ssh/config" ;;
  -h | --help | help) usage ;;
  *) usage >&2; exit 2 ;;
esac

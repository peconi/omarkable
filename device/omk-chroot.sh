#!/bin/sh
# omk-chroot: mount, enter and unmount the omarkable Arch Linux ARM chroot.
#   omk-chroot mount            set up /proc /sys /dev /dev/pts /dev/shm /run (+ /run/udev) inside the root
#   omk-chroot umount [--force] undo every mount under the root, but only once no process uses it
#                               any more (each process inside counts as one reference; --force
#                               unmounts what is not busy even while processes remain)
#   omk-chroot status           list the mounts under the root
#   omk-chroot holders          the processes holding the root: "own PID" (omarkable's background
#                               picture prebuild, which umount stops) or "user PID"
#   omk-chroot enter [CMD...]   root shell (or CMD) inside the chroot; mounts first if needed
#   omk-chroot user [CMD...]    the same as the session user (omk)
# Mounts are fresh instances (proc, sysfs, devtmpfs, devpts, tmpfs), not binds of the host's,
# and the root is a private self-bind, so nothing done inside propagates back to the stock OS.
# Three binds: /run/dbus read-only (the stock system bus, for Wi-Fi through NetworkManager),
# /run/udev read-only (libinput reads the host's udev database from it) and the
# light-mode state/ directory read-write at /var/lib/omarkable/state (the first-run wizard's
# answers; the same path full mode uses).
set -eu

_self=$(readlink -f "$0")
_dir=$(dirname "$_self")
if [ -f "$_dir/lib/omk-common.sh" ]; then . "$_dir/lib/omk-common.sh"; else . "$_dir/../lib/omk-common.sh"; fi
omk_check_home
R=$OMK_ROOT

_mnt() { # type source target options
  if omk_is_mounted "$3"; then return 0; fi
  mkdir -p "$3"
  mount -t "$1" -o "$4" "$2" "$3"
}

do_mount() {
  [ "$(id -u)" = 0 ] || omk_die "must run as root"
  [ -x "$R/usr/bin/bash" ] || omk_die "no root filesystem at $R (run install-light.sh)"
  if ! omk_is_mounted "$R"; then
    mount --bind "$R" "$R"
    mount --make-private "$R"
  fi
  _mnt proc proc "$R/proc" nosuid,nodev,noexec
  _mnt sysfs sysfs "$R/sys" nosuid,nodev,noexec
  _mnt devtmpfs devtmpfs "$R/dev" mode=0755,nosuid
  # A fresh devtmpfs has none of the links udev or systemd make: without /dev/fd, `cmd <(...)` fails
  # for external commands ("comm: /dev/fd/63: No such file or directory") and /dev/stdin-style paths
  # do not resolve.
  for _l in fd:/proc/self/fd stdin:/proc/self/fd/0 stdout:/proc/self/fd/1 stderr:/proc/self/fd/2; do
    [ -e "$R/dev/${_l%%:*}" ] || [ -L "$R/dev/${_l%%:*}" ] || ln -s "${_l#*:}" "$R/dev/${_l%%:*}"
  done
  _mnt devpts devpts "$R/dev/pts" nosuid,noexec,gid=5,mode=0620,ptmxmode=0666
  _mnt tmpfs shm "$R/dev/shm" nosuid,nodev,mode=1777
  _mnt tmpfs run "$R/run" nosuid,nodev,mode=0755,size=64m
  if [ -d /run/udev ] && ! omk_is_mounted "$R/run/udev"; then
    mkdir -p "$R/run/udev"
    mount --bind -o ro /run/udev "$R/run/udev"
    mount --make-private "$R/run/udev"
  fi
  # The stock OS's system bus, read-only, for the Settings screen's Wi-Fi page: it asks the stock
  # NetworkManager (as root through omarkable-settings-root; the host bus refuses uid 1000).
  if [ -S /run/dbus/system_bus_socket ] && ! omk_is_mounted "$R/run/dbus"; then
    mkdir -p "$R/run/dbus"
    mount --bind -o ro /run/dbus "$R/run/dbus"
    mount --make-private "$R/run/dbus"
  fi
  if [ -d "$OMK_STATE" ] && [ -d "$R/var/lib" ] && ! omk_is_mounted "$R/var/lib/omarkable/state"; then
    mkdir -p "$R/var/lib/omarkable/state"
    mount --bind "$OMK_STATE" "$R/var/lib/omarkable/state"
    mount --make-private "$R/var/lib/omarkable/state"
  fi
  mkdir -p "$R/run/user/$OMK_UID"
  chown "$OMK_UID:$OMK_UID" "$R/run/user/$OMK_UID"
  chmod 0700 "$R/run/user/$OMK_UID"
  # DNS: the tablet's resolv.conf (systemd-resolved's uplink list) as a plain file, rewritten
  # only when it changed.
  if [ -L "$R/etc/resolv.conf" ]; then rm -f "$R/etc/resolv.conf"; fi
  omk_write_if_changed "$R/etc/resolv.conf" < /etc/resolv.conf >/dev/null || true
}

# Where the holders are read from: /proc (a test points OMK_CHROOT_PROC at a fake tree).
P=${OMK_CHROOT_PROC:-/proc}

# Processes whose root directory is the chroot: the references that keep its mounts in use.
chroot_users() {
  for _p in "$P"/[0-9]*; do
    [ "$(readlink "$_p/root" 2>/dev/null || true)" = "$R" ] && echo "${_p##*/}"
  done
  return 0
}

sid_of() { sed 's/.*) //' "$P/$1/stat" 2>/dev/null | awk '{ print $4 }'; }

# holders: one "own PID" or "user PID" line per process holding the chroot. Own = omarkable's own
# background work: the theme's background picture prebuild (the pacman hook starts it detached, in
# its own session, during an install or an update) and every program it runs (the same session id).
# It makes any missing picture again at the next session start, so stopping it loses nothing. Every
# other holder was started by the user (a light-mode session, a shell in the chroot).
holders() {
  _sids=" "
  for _p in $(chroot_users); do
    case "$(tr '\0' ' ' < "$P/$_p/cmdline" 2>/dev/null)" in
      *"omarkable-theme backgrounds prebuild"*) _sids="$_sids$(sid_of "$_p") " ;;
    esac
  done
  for _p in $(chroot_users); do
    _s=$(sid_of "$_p")
    case "$_sids" in *" ${_s:-none} "*) echo "own $_p" ;; *) echo "user $_p" ;; esac
  done
}

list_pids() {
  for _p in "$@"; do
    printf '  %s %s\n' "$_p" "$(tr '\0' ' ' < "$P/$_p/cmdline" 2>/dev/null | cut -c1-80)" >&2
  done
}

# shellcheck disable=SC2046
list_users() { list_pids $(chroot_users); }

_kill() { if [ -n "${OMK_CHROOT_TEST_KILL:-}" ]; then "$OMK_CHROOT_TEST_KILL" "$@"; else kill "$@" 2>/dev/null; fi; }

# stop_own PID...: our own prebuild: SIGINT first (Python cleans its work folder up), SIGTERM after
# 5 s, SIGKILL after 8; waits until each has gone (at most 10 s).
stop_own() {
  _kill -INT "$@" || true
  _i=0
  while [ "$_i" -lt 10 ]; do
    _left=
    for _p in "$@"; do [ -d "$P/$_p" ] && _left="$_left $_p"; done
    [ -n "$_left" ] || return 0
    # shellcheck disable=SC2086
    [ "$_i" = 5 ] && { _kill -TERM $_left || true; }
    # shellcheck disable=SC2086
    [ "$_i" = 8 ] && { _kill -KILL $_left || true; }
    sleep 1; _i=$((_i + 1))
  done
  return 0
}

# Reference counted: every process inside the chroot holds a reference, and the mounts go only when
# the last one has left. Unmounting what merely was not busy (proc, sys) under a running app took
# /proc away from another part's running programs.
do_umount() {
  [ "$(id -u)" = 0 ] || omk_die "must run as root"
  _force=0; [ "${1:-}" = --force ] && _force=1
  _h=$(holders)
  _own=$(printf '%s\n' "$_h" | awk '$1 == "own" { print $2 }')
  _user=$(printf '%s\n' "$_h" | awk '$1 == "user" { print $2 }')
  if [ -n "$_user" ] && [ "$_force" = 0 ]; then
    # shellcheck disable=SC2086
    omk_log "programs you started are using the chroot ($(echo $_user | wc -w | tr -d ' '): a light-mode session or a shell in the chroot). The chroot was left mounted:"
    # shellcheck disable=SC2086
    list_pids $_user
    return 1
  fi
  if [ -n "$_own" ] && [ -z "$_user" ]; then
    # shellcheck disable=SC2086
    stop_own $_own
    omk_log "Stopped omarkable's background picture conversion because it kept the chroot mounted. It starts again with your next session."
  fi
  _rc=0
  for _m in $(omk_mounts_under "$R"); do
    umount "$_m" 2>/dev/null || { omk_log "busy: $_m"; _rc=1; }
  done
  # A second pass catches a mount that was busy only because of a child mount above.
  for _m in $(omk_mounts_under "$R"); do
    umount "$_m" 2>/dev/null || { omk_log "still mounted: $_m"; _rc=1; }
  done
  if [ -n "$(omk_mounts_under "$R")" ]; then
    omk_log "processes still using the chroot:"
    list_users
    return 1
  fi
  return "$_rc"
}

# Installer switches that apps/*/install.sh and setup-chroot.sh read; `env -i` below would drop them.
pass_env() { # prints NAME lines for the OMK_ variables to keep
  env | awk -F= '/^OMK_(DRY_RUN|UPGRADE|YES|USER|APPS_[A-Z0-9_]+)=/ { print $1 }'
}

# One locale everywhere: the root's /etc/locale.conf (en_US.UTF-8), never the ssh client's LC_*.
_lang=$(sed -n 's/^LANG=//p' "$R/etc/locale.conf" 2>/dev/null | tr -d '"' | head -n 1)
_lang=${_lang:-C.UTF-8}
_env_root="HOME=/root TERM=${TERM:-xterm-256color} LANG=$_lang PATH=$OMK_CHROOT_PATH"
_env_user="HOME=/home/$OMK_USER USER=$OMK_USER LOGNAME=$OMK_USER TERM=${TERM:-xterm-256color} LANG=$_lang PATH=$OMK_CHROOT_PATH XDG_RUNTIME_DIR=/run/user/$OMK_UID"
# Shells and commands get their own UTS namespace named omarkable, like the session (the stock OS
# keeps its name). in_uts CMD... runs CMD inside the chroot that way (plain chroot if unshare is missing).
in_uts() {
  if [ -x "$R/usr/bin/unshare" ]; then
    # shellcheck disable=SC2016  # $@ is expanded by the inner sh
    exec chroot "$R" /usr/bin/unshare --uts /usr/bin/sh -c 'echo omarkable > /proc/sys/kernel/hostname; exec "$@"' sh "$@"
  fi
  exec chroot "$R" "$@"
}

cmd=${1:-status}
[ $# -gt 0 ] && shift
case "$cmd" in
  mount) do_mount ;;
  umount|unmount) do_umount "$@" ;;
  status) omk_mounts_under "$R" | sort ;;
  holders) holders ;;
  enter|run)
    do_mount
    [ $# -gt 0 ] || set -- /usr/bin/bash -l
    for _v in $(pass_env); do
      eval "_val=\${$_v}"
      set -- "$_v=$_val" "$@"
    done
    # shellcheck disable=SC2086
    in_uts /usr/bin/env -i $_env_root "$@"
    ;;
  user)
    do_mount
    [ $# -gt 0 ] || set -- /usr/bin/bash -l
    # shellcheck disable=SC2086
    in_uts /usr/bin/setpriv --reuid="$OMK_USER" --regid="$OMK_USER" --init-groups -- /usr/bin/env -i $_env_user "$@"
    ;;
  *) sed -n '2,8p' "$_self" >&2; exit 2 ;;
esac

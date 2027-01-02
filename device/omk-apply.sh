#!/usr/bin/bash
# omk-apply.sh: the device half of the dev loop (device/omk-sync.sh pushes a tree and runs this).
# Runs as root INSIDE the omarkable root: the booted full-mode root itself, or the light chroot
# (through omk-chroot run). It applies the pushed tree the way the installers do, with no pacman
# (unless --apps) and no slot write, and is safe to run again:
#   1. SRC/share -> /usr/local/share/omarkable: each top-level entry of the pushed share replaces its
#      installed twin; entries only the installed tree has (pen/, written by apps/pen) stay
#   1b. full mode only: the overlay's programs (SRC/full/overlay/usr/bin: omarkable-storage) and the slot
#      library they source, before any installer runs (an installer that restarts a service runs its
#      helpers at once: tailscaled's ExecCondition asks omarkable-storage); step 4 installs them again
#   2. setup-chroot.sh --configs-only: helper links, desktop entries, sudoers, identity
#      (/etc/os-release and its pacman hook), time zone, system-wide config files
#   3. --apps: every apps/*/install.sh in name order, as install-light.sh runs them (these may use pacman);
#      without --apps, the install.sh of each app whose files changed (share/apps/NAME/, its tests/
#      aside), in name order and configs only (OMK_APP_CONFIGS_ONLY=1: no pacman, no download), so the
#      files an app's installer writes outside the share (/usr/local/bin/omarkable-about) arrive with
#      the update; a failing one warns. A rollback puts the old share/apps/NAME back, so the same step
#      reruns the old installer and its files return too (rollbacks to an applier from before this step
#      leave them as they are)
#   4. full mode only: SRC/full/overlay onto / with the slot's own copies of the installer
#      (SRC/full/lib/*, install-full.sh, kernel-pin.env into /usr/lib/omarkable/full, flat, the way
#      install-full.sh prepare lays them out; omarkable-kernel runs them), as prepare does;
#      the installer's unit lists (enable, mask), systemctl daemon-reload. The panel bridge
#      (SRC/full/overlay/usr/lib/omarkable/bin/omarkable-panel, put there by omk-tree.sh) is installed
#      only when its sha256 differs: a new file made 0755 and renamed into place, the one it replaces
#      kept as omarkable-panel.prev; a new bridge needs a session restart
#   4b. full mode: the session user's lingering user manager catches up with the product's user units
#      (omarkable-*) the steps above wrote: daemon-reload as omk, a newly enabled one started, one whose
#      link went stopped, an enabled timer that is not running started; never a restart
#   5. the changed files, then what the running session needs and, with --restart auto, does it:
#      session  restart the desktop (full: omarkable-session.service; light: the host does it)
#      reload   regenerate /etc/omarkable/session.conf, swaymsg reload
#      shell    restart the bar (omarkable-bar restart, through sway so it stays in the session); also
#               for a changed font (share/fonts/): Qt reads fontconfig once, at the shell's start
#      grid     end the resident app grid (session-init starts a fresh one)
#      helpers  only the resident helpers below (a change to omarkable-gestures or omarkable-display alone)
#      none
#    and, unless that is session or none, every resident helper whose file changed: a fresh display
#    daemon when omarkable-display changed (before the reload, so sway's `reapply` reaches the new
#    daemon) and a fresh gesture helper when omarkable-gestures changed (each long-running process
#    whose files changed restarts, or it keeps running the old code)
# Usage: omk-apply.sh SRC [--apps] [--dry-run] [--restart auto|session|reload|shell|grid|helpers|none]
# Output: "changed: PATH" lines, "restart: WHAT" (what is needed) and "done: WHAT" (what was done).
# Test hooks (tests/host/run.sh, device/tests/test-update.sh): omk-apply.sh _slot-files SRC DEST runs
# only step 4's installer copies into DEST instead of /usr/lib/omarkable/full; _helpers SRC ROOT only step
# 1b's install into ROOT instead of /; _bridge NEW DEST only the
# bridge's install (prints "changed: DEST" when it replaced it); _need full|light CHANGED-FILE only
# step 5's choice of what to restart; _apps CHANGED-FILE SHARE [dry] only step 3's rerun of the changed
# apps' installers from SHARE/apps; _units-manifest ROOT prints step 4b's list of user units under ROOT
# and _units ROOT OLD-MANIFEST runs only step 4b against ROOT (its run/user/1000/systemd/private says
# whether omk's manager runs).
set -euo pipefail
export LC_ALL=C

# The slot's own copies of the installer, as labels relative to SRC: full/lib/* and full/install-full.sh
# with full/kernel-pin.env. Each lands flat in the slot directory under its base name.
slot_files() { # SRC
  local f
  for f in "$1"/full/lib/*; do [ -f "$f" ] && echo "full/lib/${f##*/}"; done
  for f in install-full.sh kernel-pin.env; do [ -f "$1/full/$f" ] && echo "full/$f"; done
  return 0
}
slot_files_changed() { # SRC DEST: the labels whose copy in DEST is missing or differs
  local l
  slot_files "$1" | while IFS= read -r l; do
    { [ -e "$2/${l##*/}" ] && [ "$(sha256sum < "$1/$l")" = "$(sha256sum < "$2/${l##*/}")" ]; } || echo "$l"
  done
}
slot_files_install() { # SRC DEST: each one 0644 (owner root when run as root), renamed into place
  local l n
  mkdir -p "$2"
  slot_files "$1" | while IFS= read -r l; do
    n=$2/${l##*/}
    cp "$1/$l" "$n.omk-new" && chmod 0644 "$n.omk-new" || exit 1
    if [ "$(id -u)" = 0 ]; then chown 0:0 "$n.omk-new" || exit 1; fi
    mv -f "$n.omk-new" "$n" || exit 1
  done
}
# The overlay's programs (usr/bin: omarkable-storage and the rest) and the slot library they source
# (/usr/lib/omarkable/full/omk-storage.sh), in place BEFORE the setup and the apps' installers (step
# 1b): an installer that restarts a service runs that service's helpers at once (tailscaled's
# ExecCondition asks omarkable-storage state-ready), and the old helper must not answer for the new
# unit (smoke12 S1: the first update to the Tailscale state build restarted tailscaled while the old
# omarkable-storage said "unknown command", so it ran on the slot's unbound copy). Step 4 installs
# them again with the rest of the overlay (the same bytes); units and the bridge wait for step 4.
helpers_install() { # SRC ROOT: ROOT empty on the tablet (a fake root in tests)
  local o=$1/full/overlay r=$2 f
  if [ -d "$o/usr/bin" ]; then
    (cd "$o" && find usr/bin \( -type f -o -type l \) -print) | while IFS= read -r f; do
      mkdir -p "$r/$(dirname "$f")" && cp -a "$o/$f" "$r/$f.omk-new" \
        && { [ "$(id -u)" != 0 ] || chown -h 0:0 "$r/$f.omk-new"; } && mv -f "$r/$f.omk-new" "$r/$f" \
        || { rm -f "$r/$f.omk-new"; log "warning: could not install /$f before the apps (step 4 tries again)"; }
    done
  fi
  slot_files_install "$1" "$r/usr/lib/omarkable/full" || log "warning: could not install the slot library before the apps (step 4 tries again)"
}
# The panel bridge: its place in the overlay (and so on /), and its install. The running session keeps
# the old binary's inode until it restarts; the rename never leaves a half-written file at the path.
BRIDGE=usr/lib/omarkable/bin/omarkable-panel
# The session simulator's root (tools/sim, docs/simulator.md) runs a simulated bridge
# (bridge/src/engine-sim.c) at the same path; its /etc/omarkable/sim.env says OMK_SIM=1
# (omk-sim-vm.sh configure). `sim.sh sync` and the updater must keep that one: the tablet's bridge
# needs reMarkable's display engine and stops the simulated session.
sim_root() { grep -qx 'OMK_SIM=1' "${OMK_SIM_ENV:-/etc/omarkable/sim.env}" 2>/dev/null; }
bridge_install() { # NEW DEST: only when the sha256 differs; the replaced one stays as DEST.prev
  local n=$1 b=$2
  if sim_root; then echo "keeping the simulator's simulated panel bridge $b"; return 0; fi
  if [ -e "$b" ] && [ "$(sha256sum < "$n")" = "$(sha256sum < "$b")" ]; then return 0; fi
  mkdir -p "$(dirname "$b")" || return 1
  if [ -e "$b" ]; then cp -p "$b" "$b.prev.omk-new" && mv -f "$b.prev.omk-new" "$b.prev" || return 1; fi
  cp "$n" "$b.omk-new" && chmod 0755 "$b.omk-new" || return 1
  if [ "$(id -u)" = 0 ]; then chown 0:0 "$b.omk-new" || return 1; fi
  mv -f "$b.omk-new" "$b" || return 1
  echo "changed: $b"
}
if [ "${1:-}" = _bridge ]; then
  [ $# = 3 ] && [ -f "$2" ] || { echo "omk-apply: _bridge NEW DEST" >&2; exit 2; }
  bridge_install "$2" "$3"
  exit $?
fi
# Step 5's choice: what the running session needs for the changed paths in a file.
need_for() { # MODE CHANGED-FILE
  if grep -Eq '^(share/(libexec/omarkable-session-booted|systemd/)|full/overlay/(usr/lib/omarkable/full/session|etc/systemd/system/omarkable-session\.service))' "$2"; then echo session
  # full mode's bridge runs from the root (a new one is installed only when it differs: step 4; the
  # simulator keeps its simulated one, so nothing to restart there)
  elif [ "$1" = full ] && ! sim_root && grep -Fqx "full/overlay/$BRIDGE" "$2"; then echo session
  # light mode's bridge runs from the reMarkable side (omk-light-refresh.sh puts the new one there)
  elif [ "$1" = light ] && grep -Eq '^share/stock/omarkable-panel$' "$2"; then echo session
  elif grep -Eq '^share/(config/(sway|firstrun)/|libexec/|branding/|bin/omarkable-(keyboard|brand|session-init|firstrun|lock|osk))' "$2"; then echo reload
  # a keyboard program step 3c installed (the reload restarts the keyboard)
  elif grep -Eq '^usr/local/bin/wvkbd-' "$2"; then echo reload
  elif grep -Eq '^share/(config/(omarchy|waybar)/|shims/|fonts/|bin/omarkable-(bar|shell-profile|status|weather))' "$2"; then echo shell
  elif grep -Eq '^share/(bin/omarkable-grid|lib/omarkable_grid\.py)' "$2"; then echo grid
  elif grep -Eq '^share/bin/omarkable-(gestures|display)$' "$2"; then echo helpers
  else echo none; fi
}
if [ "${1:-}" = _need ]; then
  [ $# = 3 ] && [ -f "$3" ] && { [ "$2" = full ] || [ "$2" = light ]; } || { echo "omk-apply: _need full|light CHANGED-FILE" >&2; exit 2; }
  need_for "$2" "$3"
  exit 0
fi
if [ "${1:-}" = _slot-files ]; then
  [ $# = 3 ] && [ -d "$2/full" ] || { echo "omk-apply: _slot-files SRC DEST" >&2; exit 2; }
  slot_files_changed "$2" "$3" | sed 's/^/changed: /'
  slot_files_install "$2" "$3"
  exit 0
fi

S=/usr/local/share/omarkable
U=omk
UID_OMK=1000
log() { printf 'omk-apply: %s\n' "$*" >&2; }
die() { log "error: $*"; exit 1; }
# Full mode: a text-console getty (getty@ttyN, autovt@ttyN) still running from before its mask is stopped,
# so no keyboard input reaches login (docs/full-mode.md, "Keyboards and the text consoles"). systemd's
# TTYReset hands a stopped getty's VT back in text mode with the keyboard on, so vt-guard locks it again
# (also when no getty ran: the VT is locked from this update on, without a session restart). The serial
# getty (a serial cable, no tablet keyboard) stays.
VT_GUARD=${VT_GUARD:-/usr/lib/omarkable/full/vt-guard}
stop_vt_gettys() {
  local vt
  vt=$(systemctl list-units --plain --no-legend --state=active 'getty@*' 'autovt@*' 2>/dev/null |
    awk '$1 ~ /^(getty|autovt)@tty[0-9]+\.service$/ { printf "%s ", $1 }')
  if [ -n "$vt" ]; then
    # shellcheck disable=SC2086
    systemctl stop ${vt% } && log "stopped ${vt% } (text-console gettys)" || log "warning: could not stop ${vt% }"
  fi
  if [ -x "$VT_GUARD" ]; then "$VT_GUARD" lock >/dev/null 2>&1 || log "warning: vt-guard lock failed"; fi
}

# --- 3 without --apps: the installers of the apps whose files changed ---
changed_apps() { # CHANGED-FILE: the app names, once each, in name order (a change under tests/ alone: none)
  sed -n 's|^share/apps/\([^/][^/]*\)/\(.*\)$|\1 \2|p' "$1" | while read -r n rest; do
    case $rest in tests/*) continue ;; esac
    echo "$n"
  done | sort -u
}
rerun_apps() { # CHANGED-FILE SHARE [dry]: each one's SHARE/apps/NAME/install.sh, configs only
  local n
  for n in $(changed_apps "$1"); do
    [ -f "$2/apps/$n/install.sh" ] || continue   # an app the new version no longer has
    if [ "${3:-}" = dry ]; then echo "app: $n (install.sh, configs only: would run)"; continue; fi
    echo "app: $n (install.sh, configs only)"
    # its own log to stderr: a line of it never reads as one of this script's (restart: ...)
    OMK_APP_CONFIGS_ONLY=1 bash "$2/apps/$n/install.sh" >&2 || log "warning: apps/$n/install.sh failed (exit $?)"
  done
  return 0
}
if [ "${1:-}" = _helpers ]; then
  [ $# = 3 ] && [ -d "$2/full" ] && [ -d "$3" ] || { echo "omk-apply: _helpers SRC ROOT" >&2; exit 2; }
  helpers_install "$2" "$3"
  exit 0
fi
if [ "${1:-}" = _apps ]; then
  [ $# -ge 3 ] && [ $# -le 4 ] && [ -f "$2" ] && [ -d "$3" ] || die "usage: omk-apply.sh _apps CHANGED-FILE SHARE [dry]"
  rerun_apps "$2" "$3" "${4:-}"
  exit 0
fi

# --- 4b. the user units an apply added, changed or removed: omk's own manager, never its session ---
# The installers enable user units for every user by hand, as `systemctl --global enable` does
# (apps/rmsync: the daily timer's link in /etc/systemd/user/timers.target.wants), but omk's lingering
# user manager reads unit files only when it starts: a timer an update added waited for the next
# reboot (the tablet, 2026-12-28). So when the units the product owns (omarkable-*) changed, the
# manager reloads them (daemon-reload as omk, on omk's runtime dir), starts each one newly enabled and
# stops each one whose link went (enable --now, disable --now), and every apply starts an enabled
# product timer that is not running (a tablet that took the link before this step). A running unit is
# never restarted, nor the session. System units need no such step: step 4 reloads systemd after
# every full-mode apply (the app installers run before it and start their own system units in a booted
# root), newly enabled oneshots start there, and the boot chain (omarkable-boot-deadline.timer,
# OnBootSec) must never start outside a boot.
USER_UNIT_DIRS="etc/systemd/user usr/lib/systemd/user"
units_manifest() { # ROOT: the product's user units and links, "PATH SHA256" or "PATH link:TARGET"
  local r=$1 d f
  for d in $USER_UNIT_DIRS; do
    [ -d "$r/$d" ] || continue
    (cd "$r/$d" && find . -mindepth 1 -maxdepth 2 \( -type f -o -type l \) -name 'omarkable-*' -print | sort) | while IFS= read -r f; do
      f=${f#./}
      if [ -L "$r/$d/$f" ]; then printf '%s link:%s\n' "$d/$f" "$(readlink "$r/$d/$f")"
      else printf '%s %s\n' "$d/$f" "$(sha256sum < "$r/$d/$f" | cut -c1-64)"; fi
    done
  done
  return 0
}
units_wanted() { # MANIFEST: the product's units with a wants link, once each
  sed -n 's|^[^ ]*\.wants/\(omarkable-[^ /]*\) link:.*$|\1|p' "$1" | sort -u
}
as_user_manager() { # ARGS: systemctl --user ARGS as the session user, on its own manager
  setpriv --reuid=$U --regid=$U --init-groups -- env -i HOME=/home/$U USER=$U PATH=/usr/local/bin:/usr/bin \
    XDG_RUNTIME_DIR=/run/user/$UID_OMK DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$UID_OMK/bus \
    timeout 30 systemctl --user "$@"
}
units_apply() { # ROOT OLD-MANIFEST: omk's manager catches up with the user units on disk
  local r=$1 tmp u st reloaded=0 changed=0
  tmp=$(mktemp -d)
  units_manifest "$r" > "$tmp/new"
  cmp -s "$2" "$tmp/new" || changed=1
  if [ ! -e "$r/run/user/$UID_OMK/systemd/private" ]; then
    [ "$changed" = 0 ] || log "$U's user manager is not running: the changed user units load at its next start"
    rm -rf "$tmp"; return 0
  fi
  units_reload() {
    [ "$reloaded" = 0 ] || return 0
    reloaded=1
    as_user_manager daemon-reload && echo "done: $U's user units reloaded" || log "warning: $U's user manager did not reload"
  }
  [ "$changed" = 0 ] || units_reload
  units_wanted "$2" > "$tmp/old.w"; units_wanted "$tmp/new" > "$tmp/new.w"
  for u in $(comm -23 "$tmp/old.w" "$tmp/new.w"); do
    as_user_manager stop --no-block "$u" && echo "done: stopped $u ($U)" || log "warning: could not stop $u for $U"
  done
  for u in $(comm -13 "$tmp/old.w" "$tmp/new.w"); do
    as_user_manager start --no-block "$u" && echo "done: started $u ($U)" || log "warning: could not start $u for $U"
  done
  for u in $(comm -12 "$tmp/old.w" "$tmp/new.w"); do
    case $u in *.timer) ;; *) continue ;; esac
    st=$(as_user_manager show -P ActiveState "$u" 2>/dev/null) || st=
    case $st in active | activating | reloading) continue ;; esac
    units_reload
    st=$(as_user_manager show -P LoadState "$u" 2>/dev/null) || st=
    [ "$st" = masked ] && continue
    as_user_manager start --no-block "$u" && echo "done: started $u ($U)" || log "warning: could not start $u for $U"
  done
  rm -rf "$tmp"
  return 0
}
if [ "${1:-}" = _units-manifest ]; then
  [ $# = 2 ] || die "usage: omk-apply.sh _units-manifest ROOT"
  units_manifest "$2"
  exit 0
fi
if [ "${1:-}" = _units ]; then
  [ $# = 3 ] && [ -f "$3" ] || die "usage: omk-apply.sh _units ROOT OLD-MANIFEST"
  units_apply "$2" "$3"
  exit 0
fi

# --- 5's actions: what the running session needs, for the changes listed in $CHANGED ---
swaysock() { local s; for s in "/run/user/$UID_OMK/sway-ipc.$UID_OMK".*.sock; do [ -S "$s" ] && { echo "$s"; return 0; }; done; return 0; }
as_session() { # CMD...: run in the live session as the session user
  local sock; sock=$(swaysock)
  [ -n "$sock" ] || { log "no running sway; nothing to restart"; return 1; }
  setpriv --reuid=$U --regid=$U --init-groups -- env -i HOME=/home/$U USER=$U PATH=/usr/local/bin:/usr/bin \
    XDG_RUNTIME_DIR=/run/user/$UID_OMK SWAYSOCK="$sock" "$@"
}
# The display daemon keeps running the code and the settings it started with: a changed
# omarkable-display gets a fresh daemon (omarkable-session-init starts it again within seconds and it
# reads state/session.conf) before anything reloads sway, so the `reapply` after the reload reaches
# the new daemon, never the old one with its old Interface size.
restart_display() {
  local i=0 st
  grep -q '^share/bin/omarkable-display$' "$CHANGED" || return 0
  pkill -u $U -f 'omarkable-display daemon' || return 0
  sleep 1
  while [ $i -lt 24 ]; do
    st=$(as_session omarkable-display status 2>/dev/null || true)
    case $st in *'"daemon": true'*) echo "done: display daemon restarted"; return 0 ;; esac
    sleep 0.5; i=$((i + 1))
  done
  log "warning: the display daemon did not come back within 13 s"
}
# The gesture helper (sway's `exec omarkable-gestures --supervise`, not exec_always) outlives a sway
# reload: end its daemon and the supervisor starts the new file within 2 s.
restart_gestures() {
  grep -q '^share/bin/omarkable-gestures$' "$CHANGED" || return 0
  pkill -u $U -f 'bin/omarkable-gestures$' && echo "done: gesture helper restarted"
  return 0
}
do_restart() { # $RESTART, $MODE, $CHANGED
  case $RESTART in session | none) ;; *) restart_display; restart_gestures ;; esac
  case $RESTART in
    session)
      if [ "$MODE" = full ]; then
        # KOReader comes back on the book it had open, not its library (omarkable-reopen).
        local plan old new i=0
        plan=$(mktemp /run/omarkable-reopen.XXXXXX) && old=$(swaysock) &&
          as_session "$S/bin/omarkable-reopen" save > "$plan" 2>/dev/null || true
        systemctl reset-failed omarkable-session.service 2>/dev/null || true
        systemctl restart omarkable-session.service
        echo "done: session restarted"
        if [ -s "${plan:-}" ] && grep -q '"workspace"' "$plan"; then
          while new=$(swaysock); { [ -z "$new" ] || [ "$new" = "$old" ]; } && [ $i -lt 60 ]; do sleep 1; i=$((i + 1)); done
          as_session "$S/bin/omarkable-reopen" restore < "$plan" | sed 's/^/done: /' || true
        fi
        [ -n "${plan:-}" ] && rm -f "$plan"
      else
        echo "done: none (light mode: the host restarts the session from the stock side)"
      fi ;;
    reload)
      "$S/libexec/omarkable-session-conf" > /etc/omarkable/session.conf.new && mv -f /etc/omarkable/session.conf.new /etc/omarkable/session.conf
      as_session swaymsg reload >/dev/null && echo "done: sway reloaded" || echo "done: none (no session)"
      # A sway reload restarts neither the bar (Omarchy Shell) nor the resident grid: restart the ones
      # whose files changed in the same sync, or they keep running the old code.
      if grep -Eq '^share/(config/(omarchy|waybar)/|shims/|bin/omarkable-(bar|shell-profile|status|weather))' "$CHANGED"; then
        as_session swaymsg exec 'omarkable-bar restart' >/dev/null && echo "done: bar restarted"
      fi
      if grep -Eq '^share/(bin/omarkable-grid|lib/omarkable_grid\.py)' "$CHANGED"; then
        pkill -u $U -f 'omarkable-grid --daemon' && echo "done: resident grid restarted"
      fi
      # a new keyboard program (step 3c): the running wvkbd keeps the old one until it restarts
      # (omarkable-osk restart: the switches' program, shown again if it was shown)
      if grep -Eq '^usr/local/bin/wvkbd-' "$CHANGED"; then
        as_session swaymsg exec 'omarkable-osk restart' >/dev/null && echo "done: keyboard restarted"
      fi ;;
    shell) as_session swaymsg exec 'omarkable-bar restart' >/dev/null && echo "done: bar restarted" || echo "done: none (no session)"
      if grep -Eq '^share/(bin/omarkable-grid|lib/omarkable_grid\.py)' "$CHANGED"; then
        pkill -u $U -f 'omarkable-grid --daemon' && echo "done: resident grid restarted"
      fi ;;
    grid) pkill -u $U -f 'omarkable-grid --daemon' && echo "done: resident grid restarted" || echo "done: none (no resident grid)" ;;
    helpers) ;;  # restart_display and restart_gestures above, each with its own done line
    none) echo "done: none" ;;
  esac
  return 0
}
# omk-apply.sh _restart WHAT CHANGED-FILE: only step 5's action, for an apply that ran with
# --restart none (omarkable-update records the update first, then restarts what it needs).
if [ "${1:-}" = _restart ]; then
  [ $# = 3 ] && [ -f "$3" ] || die "usage: omk-apply.sh _restart session|reload|shell|grid|helpers|none CHANGED-FILE"
  RESTART=$2 CHANGED=$3
  case $RESTART in session | reload | shell | grid | helpers | none) ;; *) die "bad restart $RESTART" ;; esac
  [ "$(id -u)" = 0 ] || die "run as root"
  if [ -x /usr/lib/omarkable/full/boot-ok ]; then MODE=full; else MODE=light; fi
  do_restart
  exit 0
fi

SRC=${1:-}
shift || true
APPS=0 DRY=0 RESTART=auto
while [ $# -gt 0 ]; do
  case $1 in
    --apps) APPS=1 ;;
    --dry-run) DRY=1 ;;
    --restart) RESTART=${2:-}; shift ;;
    *) echo "omk-apply: unknown argument $1" >&2; exit 2 ;;
  esac
  shift
done
case $RESTART in auto | session | reload | shell | grid | helpers | none) ;; *) echo "omk-apply: bad --restart $RESTART" >&2; exit 2 ;; esac

[ "$(id -u)" = 0 ] || die "run as root"
[ -n "$SRC" ] && [ -d "$SRC/share" ] && [ -f "$SRC/share/setup-chroot.sh" ] || die "usage: omk-apply.sh SRC (SRC/share/setup-chroot.sh missing)"
[ -f /etc/arch-release ] && [ -d "$S" ] || die "not an omarkable root (no /etc/arch-release or $S)"
if [ -x /usr/lib/omarkable/full/boot-ok ]; then MODE=full; else MODE=light; fi

# sha256 manifest of the regular files and links under a directory, paths relative to it.
manifest() { # dir
  [ -d "$1" ] || return 0
  # (Python's compiled bytecode, which setup-chroot.sh writes beside share/lib's modules, is no change)
  (cd "$1" && find . -name __pycache__ -prune -o \( -type f -o -type l \) -print0 | sort -z | while IFS= read -r -d '' f; do
    if [ -L "$f" ]; then printf 'link:%s  %s\n' "$(readlink "$f")" "${f#./}"; else sha256sum "$f" | sed 's|  \./|  |'; fi
  done)
}
CHANGED=$(mktemp)
trap 'rm -f "$CHANGED" "$CHANGED.units" "$CHANGED.wvkbd"' EXIT
diff_into() { # label old-manifest new-manifest: changed, added and removed paths
  join -j 2 -v 1 -v 2 -o 0 <(sort -k2 "$2") <(sort -k2 "$3") 2>/dev/null | sed "s|^|$1|" >> "$CHANGED" || true
  join -j 2 -o 0,1.1,2.1 <(sort -k2 "$2") <(sort -k2 "$3") 2>/dev/null | awk -v p="$1" '$2 != $3 { print p $1 }' >> "$CHANGED" || true
}

# --- 1. the share ---
# Top-level dotfiles too (.[!.]*): the sync stamp share/.omk-sync is one.
for e in "$SRC/share"/* "$SRC/share"/.[!.]*; do
  [ -e "$e" ] || continue
  n=$(basename "$e")
  old=$(mktemp); new=$(mktemp)
  if [ -d "$e" ]; then manifest "$S/$n" > "$old"; manifest "$e" > "$new"
  else { [ -e "$S/$n" ] && (cd "$S" && sha256sum "$n"); } > "$old" || true; (cd "$SRC/share" && sha256sum "$n") > "$new"; fi
  if [ -d "$e" ]; then diff_into "share/$n/" "$old" "$new"; else diff_into "share/" "$old" "$new"; fi
  rm -f "$old" "$new"
done
if [ "$DRY" = 1 ]; then
  log "dry run ($MODE mode): nothing written"
else
  for e in "$SRC/share"/* "$SRC/share"/.[!.]*; do
    [ -e "$e" ] || continue
    n=$(basename "$e")
    rm -rf "$S/.omk-new-$n"
    cp -a "$e" "$S/.omk-new-$n"
    chown -R 0:0 "$S/.omk-new-$n"
    # A rename leaves scripts that run right now on their old inode (bash reads them as it goes).
    if [ -d "$S/$n" ] && [ ! -L "$S/$n" ]; then rm -rf "$S/.omk-old-$n"; mv "$S/$n" "$S/.omk-old-$n"; fi
    mv -f "$S/.omk-new-$n" "$S/$n"
    rm -rf "$S/.omk-old-$n"
  done
fi

# --- 4 (checked before setup, applied after): full mode's overlay ---
if [ "$MODE" = full ] && [ -d "$SRC/full/overlay" ]; then
  O=$SRC/full/overlay
  (cd "$O" && find . -type f -print | sed 's|^\./||' | sort) | while IFS= read -r f; do
    { [ -e "/$f" ] && [ "$(sha256sum < "$O/$f")" = "$(sha256sum < "/$f")" ]; } || echo "full/overlay/$f" >> "$CHANGED"
  done
  slot_files_changed "$SRC" /usr/lib/omarkable/full >> "$CHANGED"
fi

[ "$DRY" = 1 ] || {
  # the user units before the setup and the installers write theirs (4b compares)
  UNITS_OLD=$CHANGED.units
  units_manifest "" > "$UNITS_OLD"
  # --- 1b. full mode: the overlay's programs and the slot library before any installer (helpers_install) ---
  if [ "$MODE" = full ] && [ -d "$SRC/full/overlay" ]; then helpers_install "$SRC" ""; fi
  # --- 2. the base setup's configuration steps (no pacman) ---
  bash "$S/setup-chroot.sh" --configs-only
  # --- 3. apps ---
  if [ "$APPS" = 1 ]; then
    for inst in "$S"/apps/*/install.sh; do
      [ -f "$inst" ] || continue
      log "app: $(basename "$(dirname "$inst")")"
      bash "$inst" || log "warning: $inst failed (exit $?)"
    done
  else
    # the share is already swapped: the new installers, from the installed share (as --apps runs them)
    rerun_apps "$CHANGED" "$S"
  fi
  # --- 3b. Folio's TEMPORARY touch patch (omacom/folio#660), both modes: installs the pinned rebuild
  # over exactly the upstream build it was made from, or drops it once folio is newer or fixed
  # (rootfs/bin/omarkable-folio-patch; its own pacman -U, a download only when it applies). Never
  # fails the update: an offline device or a refused build only logs.
  if [ -f "$S/bin/omarkable-folio-patch" ]; then
    bash "$S/bin/omarkable-folio-patch" apply || log "warning: omarkable-folio-patch apply: exit $? (/var/log/omarkable-folio-patch.log)"
  fi
  # --- 3c. the on-screen keyboard (wvkbd with omarkable's layout and patches), both modes: an update
  # does not compile, so the prebuilt, sha256-pinned package goes in when a keyboard program is
  # missing, older than the shipped layout and patches, or re-pinned (rootfs/bin/omarkable-wvkbd-pkg;
  # a download only then). Its "installed: PATH" lines join the changed list, so step 5 restarts the
  # keyboard. Never fails the update: an offline device or a refused package only logs.
  if [ -f "$S/bin/omarkable-wvkbd-pkg" ]; then
    # (this script runs under set -e and pipefail: the exit code is caught, never a bare pipeline)
    wvkbd_rc=0
    bash "$S/bin/omarkable-wvkbd-pkg" apply > "$CHANGED.wvkbd" || wvkbd_rc=$?
    sed -n 's/^installed: //p' "$CHANGED.wvkbd" >> "$CHANGED" || true
    rm -f "$CHANGED.wvkbd"
    [ "$wvkbd_rc" = 0 ] || log "warning: omarkable-wvkbd-pkg apply: exit $wvkbd_rc (/var/log/omarkable-wvkbd-pkg.log)"
  fi
  # --- 4. full mode: overlay, slot library, units ---
  if [ "$MODE" = full ] && [ -d "$SRC/full/overlay" ]; then
    O=$SRC/full/overlay
    # File by file (modes from the repo, owner root), each replaced by a rename; existing
    # directories keep their own modes (cp -a of the tree would reset /etc/sudoers.d's 0750).
    (cd "$O" && find . \( -type f -o -type l \) -print | sed 's|^\./||') | while IFS= read -r f; do
      [ "$f" = "$BRIDGE" ] && continue
      mkdir -p "/$(dirname "$f")"
      cp -a "$O/$f" "/$f.omk-new" && chown -h 0:0 "/$f.omk-new" && mv -f "/$f.omk-new" "/$f"
    done
    if [ -f "$O/$BRIDGE" ]; then bridge_install "$O/$BRIDGE" "/$BRIDGE" >/dev/null || die "could not install the panel bridge /$BRIDGE"; fi
    slot_files_install "$SRC" /usr/lib/omarkable/full
    [ -f /etc/sudoers.d/20-omarkable-full ] && chmod 0440 /etc/sudoers.d/20-omarkable-full
    if [ -f "$SRC/full/units.env" ]; then
      OMK_ENABLE_IN_FULL='' OMK_MASK_IN_FULL='' OMK_MASK_GENERATORS='' OMK_USER_MASK_IN_FULL='' OMK_USER_UNMASK_IN_FULL=''
      # shellcheck disable=SC1091
      . "$SRC/full/units.env"
      systemctl daemon-reload
      # The slot library's omk_mask_units (the installer's own): a unit that is already a link or a file in
      # /etc/systemd/system (Arch's autovt@.service -> getty@.service) is replaced by the mask, where a plain
      # systemctl mask refuses it; a failure stops the update with systemctl's own error.
      # shellcheck disable=SC1091,SC2086
      mask_out=$(. "$SRC/full/lib/omk-slot.sh" && omk_mask_units / $OMK_MASK_IN_FULL 2>&1) \
        || die "could not mask full mode's units: $mask_out"
      [ -z "$mask_out" ] || printf '%s\n' "$mask_out" | while IFS= read -r l; do log "$l"; done
      for g in $OMK_MASK_GENERATORS; do ln -sfn /dev/null "/etc/systemd/system-generators/$g"; done
      # A text-console getty started before its mask (getty@tty1) keeps running until it is stopped.
      stop_vt_gettys
      # User units, from the next start or reload of the user manager.
      for u in $OMK_USER_MASK_IN_FULL; do
        [ "$(readlink "/etc/systemd/user/$u" 2>/dev/null)" = /dev/null ] || { mkdir -p /etc/systemd/user && ln -sfn /dev/null "/etc/systemd/user/$u" && log "masked $u (user units)"; }
      done
      # Masks an earlier omarkable made (xdg-document-portal, now started only with FUSE by our drop-in,
      # whose name is in the user-unit manifest, so step 4b reloads omk's manager): only links to /dev/null.
      for u in $OMK_USER_UNMASK_IN_FULL; do
        [ "$(readlink "/etc/systemd/user/$u" 2>/dev/null)" != /dev/null ] || { rm -f "/etc/systemd/user/$u" && log "unmasked $u (user units)"; }
      done
      for u in $OMK_ENABLE_IN_FULL; do
        systemctl is-enabled -q "$u" 2>/dev/null || { systemctl enable "$u" >/dev/null 2>&1 && log "enabled $u"; }
      done
      # The Marker's charger daemon (omarkable-marker, a long-running root service): started when it is not
      # running (newly enabled), restarted when its code or unit changed, so it never runs the old rule.
      if systemctl is-enabled -q omarkable-marker.service 2>/dev/null; then
        if ! systemctl is-active -q omarkable-marker.service ||
          grep -Eq '^(share/bin/omarkable-settings-root|full/overlay/etc/systemd/system/omarkable-marker\.service(\.d/.*)?)$' "$CHANGED"; then
          systemctl restart omarkable-marker.service && log "restarted omarkable-marker.service" || log "warning: could not start omarkable-marker.service"
        fi
      fi
      # Slumber's guard (omarkable-slumber, root): started when it is not running, restarted when its code, the
      # Wake-on-WLAN helper it runs or its unit changed (it does nothing while OMK_FEAT_SLUMBER is off).
      if systemctl is-enabled -q omarkable-slumber.service 2>/dev/null; then
        if ! systemctl is-active -q omarkable-slumber.service ||
          grep -Eq '^(share/bin/omarkable-(slumber|wakenet)|full/overlay/etc/systemd/system/omarkable-slumber\.service(\.d/.*)?)$' "$CHANGED"; then
          systemctl restart omarkable-slumber.service && log "restarted omarkable-slumber.service" || log "warning: could not start omarkable-slumber.service"
        fi
      fi
      # The launch boost's service (omarkable-launchboost, root): started when it is not running, restarted when
      # its code or unit changed (it does nothing while OMK_FEAT_LAUNCH_BOOST is off; a stop lets go of a hold).
      if systemctl is-enabled -q omarkable-launchboost.service 2>/dev/null; then
        if ! systemctl is-active -q omarkable-launchboost.service ||
          grep -Eq '^(share/bin/omarkable-launchboost|full/overlay/etc/systemd/system/omarkable-launchboost\.service(\.d/.*)?)$' "$CHANGED"; then
          systemctl restart omarkable-launchboost.service && log "restarted omarkable-launchboost.service" || log "warning: could not start omarkable-launchboost.service"
        fi
      fi
      # A newly enabled oneshot (the front light) runs now rather than at the next start.
      for u in $OMK_ENABLE_IN_FULL; do
        case $u in *.service) ;; *) continue ;; esac
        [ "$(systemctl show -P Type "$u" 2>/dev/null)" = oneshot ] || continue
        systemctl is-active -q "$u" || systemctl start "$u" || log "warning: could not start $u"
      done
    fi
    systemctl daemon-reload
    # New or changed udev rules apply to devices that exist already (the front light's group).
    if grep -q '^full/overlay/etc/udev/rules.d/' "$CHANGED"; then
      { udevadm control --reload-rules && udevadm trigger --action=change --subsystem-match=backlight; } || log "warning: udev reload failed"
    fi
  fi
  # --- 4b. full mode: omk's user manager loads and starts the user units this apply wrote ---
  if [ "$MODE" = full ]; then units_apply "" "$UNITS_OLD"; fi
  rm -f "$UNITS_OLD"
}

# --- 5. what the running session needs ---
sort -u -o "$CHANGED" "$CHANGED"
sed 's/^/changed: /' "$CHANGED"
if [ "$DRY" = 1 ] && [ "$APPS" != 1 ]; then rerun_apps "$CHANGED" "$SRC/share" dry; fi
need=$(need_for "$MODE" "$CHANGED")
echo "restart: $need"
[ "$RESTART" = auto ] && RESTART=$need
[ "$DRY" = 1 ] && { echo "done: nothing (dry run)"; exit 0; }

do_restart

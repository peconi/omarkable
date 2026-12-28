#!/bin/sh
# omk-light.sh: what a light-mode session changes on the stock side and gives back at its end.
# Sourced by device/bin/omarkable (runs on the stock reMarkable OS as root; POSIX sh, BusyBox).
# Nothing here is persistent: the udev rule lives in /run (a tmpfs) and the power state is the
# kernel's run-time state, so a restart of the tablet also undoes both.
#
#   omk_palm_rule_on / omk_palm_rule_off
#       Palm rejection: libinput mutes the touch screen while the pen is near only when both share a
#       LIBINPUT_DEVICE_GROUP. Light mode's libinput reads the STOCK udev database (/run/udev is bound
#       into the root), so the root's own rule (rootfs/config/udev/91-omarkable-pen-touch.rules) is
#       copied to the stock side's /run/udev/rules.d for the session and the two digitizers get one
#       "change" event each, before sway starts; at the end the rule goes and they get another, so the
#       stock database is as before. Only those two devices are triggered (docs/pen.md).
#   omk_power_save / omk_power_restore
#       A power profile chosen in the session (omarkable-settings-root profile) writes the CPU
#       governor and limits, Bluetooth's rfkill block and Wi-Fi power save of the stock kernel. The
#       session start records the stock values in $OMK_STATE/stock-power.env (values only, read back
#       with a parser, never sourced) and the end puts them back before xochitl starts again.
#
#   omk_session_groups "ROOT_GIDS"
#       The groups sway runs with: the root's groups of the session user plus the stock gid of the
#       evdev nodes (below).
#
# Test hooks: OMK_SYS (/sys), OMK_DEV (/dev), OMK_UDEV_RUN_RULES (/run/udev/rules.d), OMK_PALM_RULE_SRC
# (the rule), OMK_IW (iw, default the root's own through its loader). device/tests/test-light-parity.py.

: "${OMK_SYS:=/sys}"
: "${OMK_UDEV_RUN_RULES:=/run/udev/rules.d}"
OMK_PALM_RULE_NAME=91-omarkable-pen-touch.rules

omk__log() { if command -v log >/dev/null 2>&1; then log "$*"; else echo "omk-light: $*" >&2; fi; }

# The event devices of the pen and the touch screen (sysfs paths), one per line.
omk__digitizers() {
  for _e in "$OMK_SYS"/class/input/event*; do
    _n=$(cat "$_e/device/name" 2>/dev/null || true)
    case "$_n" in "Elan marker input"|"Elan touch input") echo "$_e" ;; esac
  done
}

omk__trigger_digitizers() {
  _devs=$(omk__digitizers | tr '\n' ' ')
  [ -n "$_devs" ] || { omk__log "palm rejection: no Elan digitizer found"; return 0; }
  # shellcheck disable=SC2086  # one argument per device path (no spaces in sysfs names)
  udevadm trigger --action=change $_devs 2>/dev/null || omk__log "palm rejection: udevadm trigger failed"
  udevadm settle -t 5 2>/dev/null || true
}

omk_palm_rule_on() {
  _src=${OMK_PALM_RULE_SRC:-${OMK_ROOT:-}/usr/local/share/omarkable/config/udev/$OMK_PALM_RULE_NAME}
  [ -r "$_src" ] || { omk__log "palm rejection: $_src missing; not set"; return 0; }
  mkdir -p "$OMK_UDEV_RUN_RULES" || return 0
  cp "$_src" "$OMK_UDEV_RUN_RULES/.$OMK_PALM_RULE_NAME.new" &&
    mv -f "$OMK_UDEV_RUN_RULES/.$OMK_PALM_RULE_NAME.new" "$OMK_UDEV_RUN_RULES/$OMK_PALM_RULE_NAME" || return 0
  udevadm control --reload 2>/dev/null || true
  omk__trigger_digitizers
}

omk_palm_rule_off() {
  [ -e "$OMK_UDEV_RUN_RULES/$OMK_PALM_RULE_NAME" ] || return 0
  rm -f "$OMK_UDEV_RUN_RULES/$OMK_PALM_RULE_NAME"
  udevadm control --reload 2>/dev/null || true
  omk__trigger_digitizers
}

# The session user's supplementary groups for sway and everything it starts: the root's own groups
# of the user ($1, as `id -G` prints them) plus the gid that owns the evdev nodes. Those nodes are
# the stock OS's (the chroot's devtmpfs is the same instance; its udev made them root:input 0660 with
# the stock input gid, 19 on the Paper Pro), while the root's own input group has another gid (992),
# so the gesture helper, which reads the touch screen and the pen as the session user, could not
# open them. Full mode's own udev uses the root's group. Comma separated, for setpriv --groups.
omk_session_groups() {
  _g=$(echo "$1" | tr -s ' ' '\n' | grep -E '^[0-9]+$' | tr '\n' ' ')
  for _n in "${OMK_DEV:-/dev}"/input/event*; do
    [ -e "$_n" ] || continue
    _ig=$(ls -ldn "$_n" 2>/dev/null | awk '{ print $4 }')
    case "$_ig" in ''|*[!0-9]*) ;; *) case " $_g " in *" $_ig "*) ;; *) _g="$_g $_ig" ;; esac ;; esac
    break
  done
  echo $_g | tr ' ' ','
}

omk__iw() {
  if [ -n "${OMK_IW:-}" ]; then "$OMK_IW" "$@"
  elif [ -n "${OMK_ROOT:-}" ] && [ -x "$OMK_ROOT/usr/bin/iw" ] && [ -x "$OMK_ROOT/usr/lib/ld-linux-aarch64.so.1" ]; then
    "$OMK_ROOT/usr/lib/ld-linux-aarch64.so.1" --library-path "$OMK_ROOT/usr/lib" "$OMK_ROOT/usr/bin/iw" "$@"
  elif command -v iw >/dev/null 2>&1; then iw "$@"
  else return 127
  fi
}

omk__wifi_if() {
  for _w in "$OMK_SYS"/class/net/*; do
    [ -d "$_w/wireless" ] && { basename "$_w"; return 0; }
  done
  return 1
}

# A value safe to keep in the record: letters, digits and a few separators, nothing a shell expands.
omk__clean() { tr -cd 'A-Za-z0-9_.-' | cut -c1-40; }

omk_power_save() {
  _rec=$OMK_STATE/stock-power.env
  # A record left by a session that ended without its poststop holds the stock values already;
  # the running kernel may hold that session's profile now.
  [ -e "$_rec" ] && return 0
  {
    echo "# stock power state before the light-mode session, put back by omk_power_restore"
    for _p in "$OMK_SYS"/devices/system/cpu/cpufreq/policy*; do
      [ -d "$_p" ] || continue
      _n=$(basename "$_p")
      for _k in scaling_governor scaling_min_freq scaling_max_freq; do
        [ -r "$_p/$_k" ] && echo "cpufreq $_n $_k $(omk__clean < "$_p/$_k")"
      done
    done
    for _r in "$OMK_SYS"/class/rfkill/rfkill*; do
      [ "$(cat "$_r/type" 2>/dev/null)" = bluetooth ] || continue
      echo "rfkill $(basename "$_r") soft $(omk__clean < "$_r/soft")"
    done
    if _w=$(omk__wifi_if); then
      _ps=$(omk__iw dev "$_w" get power_save 2>/dev/null | sed -n 's/^Power save: *//p' | omk__clean)
      case "$_ps" in on|off) echo "wifi $_w power_save $_ps" ;; esac
    fi
  } > "$_rec.new" 2>/dev/null && mv -f "$_rec.new" "$_rec" || { rm -f "$_rec.new"; omk__log "could not record the power state"; }
}

omk_power_restore() {
  _rec=$OMK_STATE/stock-power.env
  [ -r "$_rec" ] || return 0
  # max before min going up, min before max going down: write max, min, max again
  while read -r _kind _a _b _v; do
    case "$_kind" in
      cpufreq)
        _f=$OMK_SYS/devices/system/cpu/cpufreq/$_a
        case "$_a/$_b" in */*/*|*..*) continue ;; esac
        case "$_b" in
          scaling_governor) echo "$_v" > "$_f/$_b" 2>/dev/null || true ;;
          scaling_max_freq) echo "$_v" > "$_f/$_b" 2>/dev/null || true ;;
        esac ;;
    esac
  done < "$_rec"
  while read -r _kind _a _b _v; do
    case "$_kind" in
      cpufreq)
        case "$_a/$_b" in */*/*|*..*) continue ;; esac
        _f=$OMK_SYS/devices/system/cpu/cpufreq/$_a
        case "$_b" in
          scaling_min_freq) echo "$_v" > "$_f/$_b" 2>/dev/null || true ;;
          scaling_max_freq) echo "$_v" > "$_f/$_b" 2>/dev/null || true ;;
        esac ;;
      rfkill)
        case "$_a" in rfkill[0-9]*) ;; *) continue ;; esac
        case "$_v" in 0|1) echo "$_v" > "$OMK_SYS/class/rfkill/$_a/soft" 2>/dev/null || true ;; esac ;;
      wifi)
        case "$_v" in on|off) omk__iw dev "$_a" set power_save "$_v" >/dev/null 2>&1 || true ;; esac ;;
    esac
  done < "$_rec"
  rm -f "$_rec"
}

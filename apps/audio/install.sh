#!/usr/bin/bash
# apps/audio/install.sh: sound the Omarchy way, through Bluetooth headphones (full mode). Runs INSIDE
# the root as root (the booted slot through device/omk-sync.sh --apps or by hand); safe to run again;
# OMK_DRY_RUN=1 only prints. The Paper Pro has no speaker and no jack (its kernel has no sound card
# at all), so a Bluetooth headset is the only output; PipeWire's Bluetooth plugin needs no card.
# What upstream Omarchy runs, and so what this installs:
#   packages        PipeWire with WirePlumber (wireplumber is in upstream's omarchy-base.packages;
#                   pipewire is its dependency), pipewire-audio (the Bluetooth and ALSA plugins: A2DP
#                   with SBC, AAC, aptX, aptX HD, LDAC, Opus; HFP), pipewire-pulse (Brave and every PulseAudio
#                   client, pactl), pipewire-alsa (ALSA-only programs), pamixer (upstream's base set):
#                   the PipeWire set an Omarchy install gets. The bar's audio panel (omarchy.audio)
#                   and the Bluetooth panel's switch to the headset call wpctl and pactl.
#   user units      pipewire.socket, pipewire-pulse.socket, wireplumber.service enabled for every
#                   user (Arch's defaults; made sure of here)
#   /etc/wireplumber/wireplumber.conf.d/50-omarkable-bluez-seat.conf
#                   WirePlumber's Bluetooth monitor without logind seat monitoring: omarkable's session
#                   is a lingering user with no seat session, where the monitor would never start
# Headset battery: BlueZ 5.88 reports it on org.bluez.Battery1 without Experimental (LE headsets by
# their Battery Service; classic headsets such as AirPods by their HFP battery reports, which
# PipeWire hands to BlueZ's battery provider API); upstream's Bluetooth panel shows it. Nothing to set.
# Light mode runs beside the reMarkable OS, whose system bus refuses the session user and which runs
# no user manager: only the drop-in lands in its root (the slot is copied from it), no packages.
# Environment:
#   OMK_DRY_RUN=1            print what would change, change nothing
#   OMK_APP_CONFIGS_ONLY=1  configs only: no pacman (an update reruns the installer so)
#   OMK_USER=omk             the session user
#   OMK_ROOT=DIR             tests: a scratch root; every path below is under it, no pacman
set -euo pipefail

HERE=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
DRY=${OMK_DRY_RUN:-0}
U=${OMK_USER:-omk}
R=${OMK_ROOT:-}
# Keep in step with full/install-full.sh OMK_FULL_PKGS (the slot build adds the same set).
OMK_AUDIO_PKGS="pipewire wireplumber pipewire-audio pipewire-pulse pipewire-alsa pamixer"
USER_UNITS="pipewire.socket pipewire-pulse.socket wireplumber.service"
DROPIN=$R/etc/wireplumber/wireplumber.conf.d/50-omarkable-bluez-seat.conf

log() { printf 'omarkable-audio: %s\n' "$*" >&2; }
die() { log "error: $*"; exit 1; }
skip_fetch() { [ "${OMK_APP_CONFIGS_ONLY:-0}" = 1 ] || return 1; log "configs only: skipped $* (run this install.sh as root, online, for it)"; }
# plan "what": in a dry run print it and return 0 (skip the step); otherwise log it and return 1 (do it).
plan() { if [ "$DRY" = 1 ]; then log "dry run: would $*"; return 0; fi; log "$*"; return 1; }

[ -n "$R" ] || [ "$(id -u)" = 0 ] || die "run as root inside the root"
case "$U" in ''|*[!a-z0-9_-]*) die "OMK_USER must be a plain user name" ;; esac
[ -f "$HERE/config/50-omarkable-bluez-seat.conf" ] || die "missing $HERE/config/50-omarkable-bluez-seat.conf"

sum() { sha256sum < "$1" 2>/dev/null || shasum -a 256 < "$1"; }
same() { [ -f "$2" ] && [ "$(sum "$1")" = "$(sum "$2")" ]; }
changed=0

# 1. WirePlumber's Bluetooth monitor without seat monitoring. In every root, light mode's too: the
# full-mode slot is copied from light mode's root, and nothing reads the file there.
if ! same "$HERE/config/50-omarkable-bluez-seat.conf" "$DROPIN"; then
  if ! plan "install ${DROPIN#"$R"}"; then
    mkdir -p "$(dirname "$DROPIN")"
    install -m 0644 "$HERE/config/50-omarkable-bluez-seat.conf" "$DROPIN.omk-new" && mv -f "$DROPIN.omk-new" "$DROPIN"
    changed=1
  fi
fi

# Light mode's chroot (/ and PID 1's root differ; OMK_AUDIO_TEST_LIGHT=1: tests): nothing more.
in_chroot() {
  [ "${OMK_AUDIO_TEST_LIGHT:-0}" = 1 ] && return 0
  [ -z "$R" ] && [ "$(stat -L -c %d:%i / 2>/dev/null)" != "$(stat -L -c %d:%i /proc/1/root 2>/dev/null)" ]
}
if in_chroot; then
  log "light mode: no audio beside the reMarkable OS (Bluetooth headphones work in full mode); packages skipped"
  exit 0
fi

# 2. Packages (never in tests unless OMK_AUDIO_TEST_PACMAN=1 puts a fake pacman on PATH).
if [ -z "$R" ] || [ "${OMK_AUDIO_TEST_PACMAN:-0}" = 1 ]; then
  missing=""
  for p in $OMK_AUDIO_PKGS; do pacman -Q "$p" >/dev/null 2>&1 || missing="$missing $p"; done
  if [ -n "$missing" ] && ! skip_fetch "installing${missing} (pacman)" && ! plan "install${missing} (pacman)"; then
    i=0
    while [ -e "$R/var/lib/pacman/db.lck" ]; do
      [ "$i" -ge 600 ] && die "pacman is locked (/var/lib/pacman/db.lck) for 10 minutes"
      sleep 5; i=$((i + 5))
    done
    # -S alone first (no system upgrade, so Omarchy's update guard lets it through); when the sync
    # database is too old for the mirror, one full transaction (-Syu, never a partial upgrade).
    # shellcheck disable=SC2086 # one word per package
    OMARCHY_ALLOW_DIRECT_PACMAN=1 pacman -S --needed --noconfirm $missing ||
      OMARCHY_ALLOW_DIRECT_PACMAN=1 pacman -Syu --needed --noconfirm $missing
    changed=1
  fi
fi

# 3. The user units, enabled for every user as Arch's packages do.
sc() { systemctl ${R:+--root="$R"} "$@"; }
for u in $USER_UNITS; do
  sc --global is-enabled --quiet "$u" 2>/dev/null && continue
  plan "enable $u for every user" && continue
  sc --global enable "$u" >/dev/null 2>&1 || log "warning: could not enable $u"
  changed=1
done

# 4. A booted root with the session user's manager running: the new plugins and the drop-in take
# effect now (WirePlumber restarted, the PulseAudio socket started), and the bar gains upstream's audio
# item (omarkable-shell-profile adds it once PipeWire's Bluetooth plugin is there).
booted=0
[ -z "$R" ] && [ -d /run/systemd/system ] && booted=1
[ "${OMK_AUDIO_TEST_BOOTED:-0}" = 1 ] && booted=1   # tests: against a fake systemctl
uid=$(id -u "$U" 2>/dev/null || echo "${OMK_AUDIO_TEST_UID:-}")
if [ "$booted" = 1 ] && [ "$changed" = 1 ] && [ -n "$uid" ] && [ -S "$R/run/user/$uid/bus" ]; then
  if ! plan "restart $U's wireplumber.service and start pipewire-pulse.socket"; then
    systemctl --user --machine="$U@" restart wireplumber.service || log "warning: wireplumber did not restart"
    systemctl --user --machine="$U@" start pipewire-pulse.socket || log "warning: pipewire-pulse.socket did not start"
    if command -v omarkable-shell-profile >/dev/null 2>&1 && command -v runuser >/dev/null 2>&1; then
      (cd / && runuser -u "$U" -- env HOME="$(getent passwd "$U" | cut -d: -f6)" XDG_RUNTIME_DIR="/run/user/$uid" \
        omarkable-shell-profile --quiet) || log "warning: omarkable-shell-profile failed; the bar's audio item comes with the next session"
    fi
  fi
fi

if [ "$DRY" = 1 ]; then log "dry run: nothing changed"; else log "ready: Bluetooth headphones (the bar's Bluetooth panel pairs them; docs/guide/bluetooth.md)"; fi

#!/usr/bin/env bash
# wake-tablet.sh: wake a sleeping omarkable tablet over Wi-Fi. Needs Settings > General > Wake from
# the network on the tablet (full mode), or an agent's stay-awake hold, which turns it on by itself.
#
#   tools/wake-tablet.sh [--via HOST | --local] [--magic-only | --tcp-only] [--wait SECS]
#   tools/wake-tablet.sh --setup TABLET_SSH_HOST [--via HOST]
#
# Sends a magic packet (UDP port 9, to the broadcast address and the tablet's IP) and a TCP
# connection attempt to the tablet's SSH port (reMarkable's Wi-Fi driver wakes the tablet on any TCP
# frame), from this computer or, with --via HOST, from HOST over ssh (a computer on the tablet's
# network, for example the Mac mini: `--via macmini`). Only `ssh HOST python3 -` runs there; the
# sender is tools/wake-tablet.py, fed on stdin. --wait SECS then waits until the tablet's SSH port
# answers (exit 1 if it does not), at IP=, at the address the sending host's neighbor table holds for
# the MAC and at NAME (mDNS), so a tablet the router gave another address is still found.
#
# A plain ssh never wakes a sleeping tablet: omarkable's kernel wakes only for a magic packet (Wakes on:
# Magic packet, the default), and a network wake goes back to sleep after 30 s with no SSH session.
# A check of a sleeping tablet is `tools/wake-tablet.sh --wait 30`, then ssh to the address it printed.
#
# The tablet's Wi-Fi MAC and IP come from a private config outside the repository, never from the
# command line and never committed (the MAC identifies one tablet):
#   ${OMK_WAKE_CONF:-$HOME/.config/omarkable/wake.conf}, mode 600, lines KEY=value:
#   MAC (required), IP, VIA (default sending host), BROADCAST (default 255.255.255.255),
#   PORT (default 9), SSH_PORT (default 22), NAME (default omarkable.local; NAME=none for no lookup).
# --setup TABLET_SSH_HOST writes it: reads the address and IP of the tablet's Wi-Fi interface over
# ssh while the tablet is awake, and saves them without printing them.
#
# Exit status: 0 sent (and, with --wait, the tablet answered), 1 no answer or ssh failed, 2 usage
# or config error. Runs on macOS (bash 3.2) and Linux.
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
CONF=${OMK_WAKE_CONF:-$HOME/.config/omarkable/wake.conf}
SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=10)

usage() { sed -n '2,29p' "$0" | sed 's/^# \{0,1\}//'; }
die() { echo "wake-tablet.sh: $1" >&2; exit "${2:-2}"; }

MODE=both WAIT=0 VIA_OPT="" LOCAL=0 SETUP=""
while [ $# -gt 0 ]; do
  case "$1" in
    --via) [ $# -ge 2 ] || die "--via needs a host"; VIA_OPT=$2; shift 2 ;;
    --local) LOCAL=1; shift ;;
    --magic-only) MODE=magic; shift ;;
    --tcp-only) MODE=tcp; shift ;;
    --wait) [ $# -ge 2 ] || die "--wait needs seconds"; WAIT=$2; shift 2 ;;
    --setup) [ $# -ge 2 ] || die "--setup needs the tablet's ssh host"; SETUP=$2; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; die "unknown option: $1" ;;
  esac
done
case "$WAIT" in ''|*[!0-9]*) die "--wait takes whole seconds" ;; esac

valid_mac() { [[ $1 =~ ^([0-9a-f]{2}:){5}[0-9a-f]{2}$ ]]; }
valid_ip() { [[ $1 =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]]; }

if [ -n "$SETUP" ]; then
  # The first Wi-Fi interface: its address, then `ip -4 -o addr` for its IPv4 address.
  remote='for n in /sys/class/net/*; do if [ -e "$n/phy80211" ]; then cat "$n/address"; ip -4 -o addr show "${n##*/}"; break; fi; done'
  out=$(ssh "${SSH_OPTS[@]}" "$SETUP" "$remote") || die "could not read the tablet's Wi-Fi address over ssh $SETUP (is it awake?)" 1
  mac=$(printf '%s\n' "$out" | sed -n '1p' | tr 'A-F' 'a-f')
  ip=$(printf '%s\n' "$out" | awk '$3 == "inet" { split($4, a, "/"); print a[1]; exit }')
  valid_mac "$mac" || die "ssh $SETUP did not return a Wi-Fi address" 1
  if [ -n "$ip" ] && ! valid_ip "$ip"; then ip=""; fi
  mkdir -p "$(dirname "$CONF")"
  (
    umask 077
    {
      echo "# omarkable tools/wake-tablet.sh: the tablet's Wi-Fi address. Private: never commit or share it."
      echo "MAC=$mac"
      if [ -n "$ip" ]; then echo "IP=$ip"; fi
      if [ -n "$VIA_OPT" ]; then echo "VIA=$VIA_OPT"; fi
    } > "$CONF.tmp"
  )
  mv "$CONF.tmp" "$CONF"
  chmod 600 "$CONF"
  if [ -n "$ip" ]; then what="Wi-Fi address and IP"; else what="Wi-Fi address (no IPv4 address: Wi-Fi not connected?)"; fi
  echo "saved the tablet's $what to $CONF (mode 600)"
  exit 0
fi

[ -f "$CONF" ] || die "no config at $CONF. Create it while the tablet is awake: tools/wake-tablet.sh --setup <tablet ssh host> [--via <host on its network>]"

conf_get() {  # KEY: the value of the last KEY= line of the config, quotes and comments stripped
  sed -n "s/^[[:space:]]*$1=[\"']\{0,1\}\([^\"'[:space:]#]*\).*/\1/p" "$CONF" | tail -n 1
}
MAC=$(conf_get MAC | tr 'A-F' 'a-f')
IP=$(conf_get IP)
VIA=$(conf_get VIA)
BCAST=$(conf_get BROADCAST)
PORT=$(conf_get PORT)
SSH_PORT=$(conf_get SSH_PORT)
NAME=$(conf_get NAME)
case "$NAME" in none) NAME="" ;; "") NAME=omarkable.local ;; *[!A-Za-z0-9.-]*) die "NAME in $CONF is not a host name" ;; esac
valid_mac "$MAC" || die "MAC in $CONF is not a MAC address"
if [ -n "$IP" ] && ! valid_ip "$IP"; then die "IP in $CONF is not an IPv4 address"; fi
if [ -n "$BCAST" ] && ! valid_ip "$BCAST"; then die "BROADCAST in $CONF is not an IPv4 address"; fi
case "${PORT:-9}${SSH_PORT:-22}" in *[!0-9]*) die "PORT and SSH_PORT in $CONF must be numbers" ;; esac
if [ -n "$VIA_OPT" ]; then VIA=$VIA_OPT; fi
if [ "$LOCAL" = 1 ]; then VIA=""; fi

args=(--mac "$MAC" --broadcast "${BCAST:-255.255.255.255}" --port "${PORT:-9}" --ssh-port "${SSH_PORT:-22}"
      --mode "$MODE" --wait "$WAIT" --name "$NAME")
if [ -n "$IP" ]; then args+=(--ip "$IP"); fi

if [ -n "$VIA" ]; then
  echo "sending from $VIA"
  ssh "${SSH_OPTS[@]}" "$VIA" python3 - "${args[@]}" < "$HERE/wake-tablet.py"
else
  python3 "$HERE/wake-tablet.py" "${args[@]}"
fi

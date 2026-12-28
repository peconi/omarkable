#!/usr/bin/env bash
# run-on-tablet.sh: install apps/bluetooth into the light-mode chroot on a tablet and run the
# Bluetooth checks end to end. Host side (macOS bash 3.2 or Linux). Leaves Bluetooth OFF.
#
#   apps/bluetooth/tests/run-on-tablet.sh [--keep-on]
#
# Environment: OMK_SSH  the ssh command for the tablet (default: ssh root@10.11.99.1)
# Steps: push apps/bluetooth to the root's share dir, run install.sh twice (the second run must
# change nothing), then as the session user through sudo: status, on, scan, bar; as root: the uhid
# hotplug test against a headless test sway, Wi-Fi checks before/after; finally off (unless
# --keep-on) and a check that no Bluetooth module is left loaded. Addresses in the output are cut
# to their first three octets.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
APP=$(cd "$HERE/.." && pwd)
SSH=${OMK_SSH:-ssh root@10.11.99.1}
KEEP=0
[ "${1:-}" = --keep-on ] && KEEP=1

# shellcheck disable=SC2086
tar -C "$(dirname "$APP")" -cf - bluetooth | $SSH 'set -e
S=/home/root/omarkable/root/usr/local/share/omarkable/apps
[ -d "$S" ] || { echo "no light-mode root at /home/root/omarkable/root" >&2; exit 1; }
rm -rf "$S/bluetooth.omk-new"; mkdir "$S/bluetooth.omk-new"
tar -C "$S/bluetooth.omk-new" -xf -
chown -R 0:0 "$S/bluetooth.omk-new"
rm -rf "$S/bluetooth"; mv "$S/bluetooth.omk-new" "$S/bluetooth"
echo "pushed to $S/bluetooth"'

# shellcheck disable=SC2086
$SSH "KEEP=$KEEP sh -s" <<'EOS'
set -u
mask() { sed -E 's/([0-9A-Fa-f]{2}:[0-9A-Fa-f]{2}:[0-9A-Fa-f]{2})(:[0-9A-Fa-f]{2}){3}/\1:xx:xx:xx/g; s/([0-9A-F]{2}-[0-9A-F]{2}-[0-9A-F]{2})(-[0-9A-F]{2}){3}/\1-xx-xx-xx/g'; }
C=
for c in /home/root/omarkable/bin/omk-chroot /home/root/omarkable/bin/omk-chroot.sh /home/root/omarkable/payload/device/omk-chroot.sh; do
  [ -f "$c" ] && { C="sh $c"; break; }
done
[ -n "$C" ] || { echo "omk-chroot not found" >&2; exit 1; }
APPD=/usr/local/share/omarkable/apps/bluetooth
HW=/home/root/omarkable/bt/omarkable-bt-hw
echo "== install (first run)"
$C run /usr/bin/bash $APPD/install.sh 2>&1
echo "== install (second run: expect no 'installed' line)"
$C run /usr/bin/bash $APPD/install.sh 2>&1
echo "== reset to the stock state (clears a bring-up made by hand)"; $HW reset 2>&1
echo "== baseline"; $HW status; $HW wifi-check
echo "== status as the session user (sudo path)"; $C user omarkable-bt --json status 2>&1 | mask
echo "== on"; t0=$(date +%s); $C user omarkable-bt on 2>&1; echo "on took $(( $(date +%s) - t0 )) s"
$HW status; $HW wifi-check
echo "== bar"; $C user omarkable-bt bar; $C user omarkable-bt bar --text
echo "== scan 15 s (first 25 lines)"; $C user omarkable-bt scan 15 2>&1 | mask | head -n 25
echo "== wifi right after the scan"; $HW wifi-check
echo "== hotplug test"; $C run /usr/bin/bash $APPD/tests/omk-bt-hotplug-test.sh 2>&1 | tail -n 12
if [ "$KEEP" = 1 ]; then
  echo "== left ON (--keep-on)"; $HW status
else
  echo "== off"; $C user omarkable-bt off 2>&1; $HW status
  left=$(grep -E '^(btnxpuart|bluetooth|bnep|crc8|uhid) ' /proc/modules | cut -d' ' -f1 | tr '\n' ' ')
  echo "modules left: ${left:-none}"; echo "bluetooth.service: $(systemctl is-active bluetooth.service)"
  $HW wifi-check
fi
EOS

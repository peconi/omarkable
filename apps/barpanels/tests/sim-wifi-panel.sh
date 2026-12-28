#!/usr/bin/bash
# apps/barpanels/tests/sim-wifi-panel.sh: give the session simulator (tools/sim, no Wi-Fi hardware) a
# stand-in iwd so the bar's Wi-Fi panel (omarkable.wifi) and its root helper run end to end there.
# Runs INSIDE the simulated tablet as root (tools/sim/sim.sh ssh 'bash -s' < this file, or with
# `up`/`down` as $1). Simulator only: it refuses to run without /etc/omarkable/sim.env.
#   up    the fake iwd (fake_iwd.py serve) as the transient unit omk-sim-fake-iwd, its D-Bus
#         policy, an enabled stub iwd.service (so omarkable-shell-profile counts iwd; the simulator's
#         ConditionVirtualization drop-in keeps it from starting), the bar restarted
#   down  all of that removed again, the bar restarted
set -euo pipefail
grep -q '^OMK_SIM=1' /etc/omarkable/sim.env 2>/dev/null || { echo "sim-wifi-panel: simulator only" >&2; exit 2; }
HERE=/usr/local/share/omarkable/apps/barpanels/tests
POL=/etc/dbus-1/system.d/omk-sim-fake-iwd.conf
STUB=/etc/systemd/system/iwd.service
case "${1:-up}" in
  up)
    if [ ! -f /usr/lib/systemd/system/iwd.service ] && [ ! -f "$STUB" ]; then
      printf '[Unit]\nDescription=iwd stand-in for the simulator (sim-wifi-panel.sh)\n[Service]\nExecStart=/bin/true\n[Install]\nWantedBy=multi-user.target\n' > "$STUB"
    fi
    printf '<!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-BUS Bus Configuration 1.0//EN" "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">\n<busconfig><policy user="root"><allow own="net.connman.iwd"/></policy><policy context="default"><allow send_destination="net.connman.iwd"/></policy></busconfig>\n' > "$POL"
    systemctl daemon-reload
    systemctl enable iwd.service >/dev/null 2>&1 || true
    busctl call org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus ReloadConfig >/dev/null 2>&1 || true
    mkdir -p /var/lib/iwd && chmod 700 /var/lib/iwd
    systemctl stop omk-sim-fake-iwd 2>/dev/null || true
    systemd-run --unit=omk-sim-fake-iwd --quiet /usr/bin/python3 "$HERE/fake_iwd.py" serve --store /var/lib/iwd
    for _ in 1 2 3 4 5 6 7 8 9 10; do busctl status net.connman.iwd >/dev/null 2>&1 && break; sleep 0.5; done
    busctl status net.connman.iwd >/dev/null 2>&1 || { echo "sim-wifi-panel: fake iwd did not come up" >&2; exit 1; }
    ;;
  down)
    systemctl stop omk-sim-fake-iwd 2>/dev/null || true
    if [ -f "$STUB" ] && grep -q sim-wifi-panel "$STUB"; then systemctl disable iwd.service >/dev/null 2>&1 || true; rm -f "$STUB"; fi
    rm -f "$POL"
    systemctl daemon-reload
    ;;
  *) echo "usage: sim-wifi-panel.sh up|down" >&2; exit 2 ;;
esac
runuser -u omk -- env XDG_RUNTIME_DIR=/run/user/1000 omarkable-bar restart >/dev/null 2>&1 || true
echo "sim-wifi-panel: ${1:-up}"

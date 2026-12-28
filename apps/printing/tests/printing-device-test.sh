#!/usr/bin/bash
# apps/printing/tests/printing-device-test.sh: network printing on a tablet in full mode (or in the
# session simulator), run as root. Never sends a job to a printer on the network: the only job goes to
# a test printer this script starts itself.
#   1. setup      the printing packages, cups.socket, cups.path and avahi-daemon enabled and running,
#                 upstream's CUPS policy, mdns_minimal in nsswitch.conf (this host's .local name
#                 resolves), the session user allowed cups-pk-helper's actions by polkit and still
#                 refused direct CUPS administration (upstream's hardening)
#   2. discovery  IPP printers on the network (avahi-browse _ipp._tcp) and what CUPS lists
#                 (lpstat -e, its queues plus the driverless printers); names are printed here only
#   3. --query URI  ipptool get-printer-attributes against one printer (read-only, no job)
#   4. print to file  ippeveprinter, CUPS's own IPP Everywhere test printer, run as nobody, advertised
#                 over DNS-SD like a real printer and taking PWG raster only (what most printers take,
#                 so the job goes through cups-filters and Ghostscript); CUPS finds it as a driverless
#                 printer, makes a temporary queue, converts the cups-filters test page (a PDF), and the printer writes
#                 the job into a temporary folder, which this checks (size, PWG raster header)
# Usage: printing-device-test.sh [--query ipp://HOST/ipp/print] [--no-print] [--user omk]
# Exit: 0 every check passed, 1 a check failed, 2 usage.
set -uo pipefail

HERE=$(cd "$(dirname "$(readlink -f "$0")")" && pwd)
QUERY="" PRINT=1 U=omk
while [ $# -gt 0 ]; do
  case $1 in
    --query) QUERY=${2:?}; shift ;;
    --no-print) PRINT=0 ;;
    --user) U=${2:?}; shift ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    *) echo "usage: $0 [--query URI] [--no-print] [--user NAME]" >&2; exit 2 ;;
  esac
  shift
done
[ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 2; }

fails=0
ok() { printf 'PASS %s\n' "$*"; }
bad() { printf 'FAIL %s\n' "$*"; fails=$((fails + 1)); }
check() { local what=$1; shift; if "$@" >/dev/null 2>&1; then ok "$what"; else bad "$what"; fi; }
as_user() { setpriv --reuid="$U" --regid="$U" --init-groups -- env -i HOME="/home/$U" USER="$U" PATH=/usr/bin LANG=C.UTF-8 "$@"; }

# --- 1. setup ---
pkgs=$(awk '/^# ---/ { on = ($0 ~ /^# --- Printing/); next } on { sub(/#.*/, ""); if (NF) print $1 }' "$HERE/../../defaults/default.txt" 2>/dev/null)
[ -n "$pkgs" ] || pkgs="avahi nss-mdns cups cups-filters ghostscript cups-pk-helper system-config-printer"
for p in $pkgs; do check "package $p" pacman -Q "$p"; done
for p in cups-browsed cups-pdf; do if pacman -Q "$p" >/dev/null 2>&1; then bad "$p is installed (upstream removed it)"; else ok "no $p"; fi; done
for u in cups.socket cups.path avahi-daemon.service; do check "$u enabled" systemctl is-enabled --quiet "$u"; done
check "cups.service not enabled at boot (socket-activated)" sh -c '! systemctl is-enabled --quiet cups.service'
check "avahi-daemon running" systemctl is-active --quiet avahi-daemon.service
check "cups.socket listening" systemctl is-active --quiet cups.socket
check "CUPS answers on demand" sh -c '[ "$(LC_ALL=C timeout 15 lpstat -r 2>&1)" = "scheduler is running" ]'
if [ -f /usr/share/omarchy/etc-overrides/cups-cups-files.conf ]; then
  upstream_policy=1
  check "upstream's CUPS policy" sh -c '[ "$(sha256sum < /usr/share/omarchy/etc-overrides/cups-cups-files.conf)" = "$(sha256sum < /etc/cups/cups-files.conf)" ]'
  check "the policy is root:cups 640" sh -c '[ "$(stat -c "%U:%G %a" /etc/cups/cups-files.conf)" = "root:cups 640" ]'
else
  upstream_policy=0
fi
check "mdns_minimal in the hosts line" grep -Eq '^hosts:.*[[:space:]]mdns_minimal' /etc/nsswitch.conf
me="$(cat /etc/hostname 2>/dev/null || hostname).local"
if addr=$(timeout 10 getent hosts "$me"); then ok "$me resolves over mDNS (${addr%% *})"; else bad "$me does not resolve"; fi
if id "$U" >/dev/null 2>&1; then
  for a in printeraddremove printer-local-edit devices-get server-settings; do
    check "polkit allows $U org.opensuse.cupspkhelper.mechanism.$a" \
      as_user sh -c 'exec pkcheck --action-id "org.opensuse.cupspkhelper.mechanism.$1" --process $$' sh "$a"
  done
  check "polkit still refuses $U other admin actions" \
    as_user sh -c '! pkcheck --action-id org.freedesktop.systemd1.manage-units --process $$'
  if [ "$upstream_policy" = 1 ]; then
    if out=$(as_user timeout 15 lpinfo -v 2>&1 </dev/null); then
      bad "$U administers CUPS directly (lpinfo -v worked)"
    else
      case $out in *Forbidden*) ok "CUPS refuses $U direct administration (upstream's hardening)" ;; *) bad "lpinfo -v as $U: $out" ;; esac
    fi
  fi
fi

# --- 2. discovery ---
browse=$(timeout 20 avahi-browse -rpt _ipp._tcp 2>/dev/null | awk -F';' '$1 == "=" && !seen[$4]++ { print $4 " -> " $7 ":" $9 }')
n=$(printf '%s' "$browse" | grep -c . || true)
echo "IPP printers on the network (avahi-browse _ipp._tcp): $n"
[ -z "$browse" ] || printf '%s\n' "$browse" | sed 's/\\032/ /g; s/^/  /'
dests=$(LC_ALL=C timeout 30 lpstat -e 2>/dev/null)
echo "CUPS destinations (lpstat -e): $(printf '%s' "$dests" | grep -c . || true)"
[ -z "$dests" ] || printf '%s\n' "$dests" | sed 's/^/  /'

# --- 3. one printer's attributes, read-only ---
if [ -n "$QUERY" ]; then
  if out=$(timeout 60 ipptool -tv "$QUERY" get-printer-attributes.test 2>&1); then
    ok "ipptool get-printer-attributes $QUERY"
    printf '%s\n' "$out" | grep -E 'printer-make-and-model|printer-state |document-format-supported|ipp-versions-supported' | sed 's/^/  /' | cut -c1-200
  else
    bad "ipptool get-printer-attributes $QUERY"; printf '%s\n' "$out" | tail -n 5
  fi
fi

# --- 4. print to file through the driverless path ---
if [ "$PRINT" = 1 ]; then
  SPOOL=$(mktemp -d /tmp/omk-printtest.XXXXXX)
  mkdir -p "$SPOOL.keys"
  chown nobody:nobody "$SPOOL" "$SPOOL.keys"
  NAME="omarkable print test $$"
  TESTQ=""
  EVE=""
  cleanup() {
    [ -z "$EVE" ] || kill "$EVE" 2>/dev/null
    [ -z "$TESTQ" ] || lpadmin -x "$TESTQ" 2>/dev/null
    rm -rf "$SPOOL" "$SPOOL.keys"
  }
  trap cleanup EXIT
  # -n localhost: CUPS reaches a printer on this machine as localhost, and ippeveprinter refuses a Host
  # header other than its own name; -K: a writable place for the TLS key it advertises _ipps with.
  setpriv --reuid=nobody --regid=nobody --clear-groups -- env HOME="$SPOOL.keys" ippeveprinter -n localhost \
    -K "$SPOOL.keys" -k -d "$SPOOL" -f image/pwg-raster -p 8632 -m "omarkable test printer" "$NAME" > "$SPOOL.log" 2>&1 &
  EVE=$!
  for _ in $(seq 1 30); do
    TESTQ=$(LC_ALL=C lpstat -e 2>/dev/null | grep -x "omarkable_print_test_$$" || true)
    [ -n "$TESTQ" ] && break
    sleep 1
  done
  if [ -z "$TESTQ" ]; then
    bad "CUPS lists the test printer as a driverless destination"; tail -n 5 "$SPOOL.log"
  else
    ok "CUPS lists the test printer as a driverless destination ($TESTQ)"
    t0=$(date +%s)
    DOC=$(ls /usr/share/cups/data/default-testpage.pdf /usr/share/cups/data/testprint 2>/dev/null | head -n 1)
    # as the session user, as an app's Print dialog sends it (root when there is no such user)
    who="as_user"; id "$U" >/dev/null 2>&1 || who="env"
    if job=$("$who" lp -d "$TESTQ" -t omarkable-print-test "${DOC:-/usr/share/cups/data/default-testpage.pdf}" 2>&1); then
      ok "job accepted: $job"
      for _ in $(seq 1 180); do
        [ -z "$(LC_ALL=C lpstat -W not-completed -o "$TESTQ" 2>/dev/null)" ] && break
        sleep 1
      done
      f=$(find "$SPOOL" -type f -size +0 | head -n 1)
      if [ -n "$f" ] && [ "$(head -c 4 "$f")" = "RaS2" ]; then
        ok "the printer wrote the job: $(basename "$f"), $(stat -c %s "$f") bytes of PWG raster, $(( $(date +%s) - t0 )) s"
      else
        bad "no PWG raster job file in $SPOOL"; ls -l "$SPOOL"; LC_ALL=C lpstat -W all -o "$TESTQ" | tail -n 3
      fi
      check "the job completed" sh -c "LC_ALL=C lpstat -W completed -o '$TESTQ' | grep -q ."
    else
      bad "lp: $job"
    fi
  fi
  rm -f "$SPOOL.log"
fi

echo "printing-device-test: $fails failed"
[ "$fails" = 0 ]

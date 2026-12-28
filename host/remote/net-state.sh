# Runs ON the tablet after net-probe.sh. Records the Wi-Fi state in /home/root/omarkable/state/network.env
# for the update feature: a fresh measurement, values reduced to a safe character set, replaced by rename.
s=/home/root/omarkable/state
mkdir -p "$s" || exit 1
{
  echo "# Written by the omarkable host installer (install-omarchy.sh). Read by the update feature."
  printf 'OMK_NET_CHECKED_AT=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "OMK_WIFI_IFACE=wlan0"
  omk_net_probe | while IFS='=' read -r k v; do
    case $k in
      wifi_* | connectivity | internet) ;;
      *) continue ;;
    esac
    v=$(printf '%s' "$v" | tr -cd 'A-Za-z0-9 ._:/@+-')
    printf 'OMK_%s="%s"\n' "$(printf '%s' "$k" | tr '[:lower:]' '[:upper:]')" "$v"
  done
} >"$s/network.env.tmp" || { rm -f "$s/network.env.tmp"; exit 1; }
mv -f "$s/network.env.tmp" "$s/network.env" || exit 1
echo omk-state-ok

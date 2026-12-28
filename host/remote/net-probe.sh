# Runs ON the tablet (POSIX sh, BusyBox tools). Defines omk_net_probe: read-only Wi-Fi and internet state
# as key=value lines. The internet check fetches nothing to disk.
omk_net_probe() {
  # shellcheck disable=SC2046
  set -- $(ip -4 -br addr show wlan0 2>/dev/null | head -n 1)
  printf 'wifi_state=%s\n' "${2:-}"
  printf 'wifi_addr=%s\n' "${3:-}"
  printf 'wifi_ip=%s\n' "${3%%/*}"
  printf 'wifi_gateway=%s\n' "$(ip route show default 2>/dev/null | awk '$1 == "default" { for (i = 1; i < NF; i++) if ($i == "via") { print $(i + 1); exit } }')"
  printf 'wifi_ssid=%s\n' "$(iw dev wlan0 link 2>/dev/null | sed -n 's/^[[:space:]]*SSID: //p' | head -n 1)"
  printf 'connectivity=%s\n' "$(nmcli -t networking connectivity 2>/dev/null)"
  if wget -q -T 8 --spider http://mirror.archlinuxarm.org/aarch64/core/core.db 2>/dev/null; then
    echo internet=ok
  else
    echo internet=fail
  fi
  echo omk-net-end
}

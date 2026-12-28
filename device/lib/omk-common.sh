# omarkable device library: shared paths and helpers, sourced by the scripts in device/.
# POSIX sh; runs on the stock reMarkable OS (BusyBox 1.37 tools, util-linux mount, systemd).
# shellcheck disable=SC2034  # variables are used by the scripts that source this file

OMK_HOME=${OMK_HOME:-/home/root/omarkable}
OMK_ROOT=$OMK_HOME/root
OMK_PAYLOAD=$OMK_HOME/payload
OMK_STATE=$OMK_HOME/state
OMK_CACHE=$OMK_HOME/cache
OMK_LOGS=$OMK_STATE/logs
OMK_UNIT=omarkable-session
OMK_USER=omk
OMK_UID=1000
OMK_PANEL_BIN=${OMK_PANEL_BIN:-$OMK_PAYLOAD/bridge/dist/aarch64/omarkable-panel}
# Inside the chroot: where install-light.sh puts rootfs/ (defaults, helpers, setup script).
OMK_SHARE_IN_ROOT=/usr/local/share/omarkable
OMK_CHROOT_PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin:/bin:/sbin

omk_log() { printf 'omarkable: %s\n' "$*" >&2; }
omk_die() { printf 'omarkable: error: %s\n' "$*" >&2; exit 1; }

# OMK_HOME must be an absolute path whose last component is "omarkable": every rm -rf in these
# scripts is built from it, so a stray override can never point them at / or the stock OS.
omk_check_home() {
  case "$OMK_HOME" in
    /*/omarkable) ;;
    *) omk_die "refusing OMK_HOME=$OMK_HOME (must be an absolute path ending in /omarkable)" ;;
  esac
  case "$OMK_HOME" in
    *..*|*//*) omk_die "refusing OMK_HOME=$OMK_HOME (no .. or // allowed)" ;;
  esac
}

# Mount points at or under $1, deepest first (reverse lexical order puts children first).
omk_mounts_under() {
  awk -v p="$1" '$2 == p || index($2, p "/") == 1 { print $2 }' /proc/mounts | sort -r
}

omk_is_mounted() {
  awk -v p="$1" '$2 == p { f = 1 } END { exit f ? 0 : 1 }' /proc/mounts
}

# Copy $1 to $2 with mode $3 only when the content differs (keeps reinstalls change-free).
# Prints the destination when it changed.
omk_install_file() {
  _src=$1; _dst=$2; _mode=$3
  if [ -f "$_dst" ] && cmp -s "$_src" "$_dst"; then
    chmod "$_mode" "$_dst"
    return 0
  fi
  mkdir -p "$(dirname "$_dst")"
  cp "$_src" "$_dst.omk-new"
  chmod "$_mode" "$_dst.omk-new"
  mv -f "$_dst.omk-new" "$_dst"
  echo "$_dst"
}

# Write stdin to $1 only when the content differs.
omk_write_if_changed() {
  _dst=$1
  _tmp=$(mktemp /tmp/omk-new.XXXXXX)
  cat > "$_tmp"
  if [ -f "$_dst" ] && cmp -s "$_tmp" "$_dst"; then
    rm -f "$_tmp"
    return 0
  fi
  mkdir -p "$(dirname "$_dst")"
  cp "$_tmp" "$_dst.omk-new" && rm -f "$_tmp"
  mv -f "$_dst.omk-new" "$_dst"
  echo "$_dst"
}

omk_session_active() {
  _st=$(systemctl is-active "$OMK_UNIT.service" 2>/dev/null || true)
  case "$_st" in active|activating|deactivating|reloading) return 0 ;; esac
  return 1
}

# Checksum of every file under the given directories (relative names and content), stable order.
omk_tree_sum() {
  ( for _d in "$@"; do [ -d "$_d" ] && find "$_d" -type f; done ) | LC_ALL=C sort | while IFS= read -r _f; do
    printf '%s %s\n' "$(md5sum < "$_f" | cut -d' ' -f1)" "$_f"
  done | md5sum | cut -d' ' -f1
}

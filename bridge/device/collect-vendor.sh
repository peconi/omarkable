#!/bin/sh
# omarkable: collect reMarkable's display runtime on the tablet, for running the panel bridge
# inside a foreign root (full mode; optional in light mode, where the bridge runs on the stock
# side and needs none of this). Runs ON the tablet as root. Nothing collected here ever leaves
# the tablet: it is reMarkable's proprietary software, read from the user's own device.
#
# Copies libqsgepaper.so and its complete shared-library closure, INCLUDING the stock glibc
# and dynamic loader, into $OMK_VENDOR_DIR/lib (default /home/root/omarkable/vendor/lib), so
# the bridge runs with exactly the stock runtime whatever glibc the surrounding root has:
#   $VENDOR/lib/ld-linux-aarch64.so.1 --library-path $VENDOR/lib omarkable-panel ...
# The engine also reads /usr/share/remarkable (waveforms), /sys and /dev/dri/card0 at their
# stock paths (the root it runs in must provide those, e.g. bind mounts), and it picks the
# waveform file by running `devconfig serial_number_epd` through the shell. A foreign root has
# no devconfig, so this script saves that one line (the panel's serial: personal data, mode
# 0600, stays on the tablet) and writes a tiny $VENDOR/bin/devconfig that prints it; put
# $VENDOR/bin on the bridge's PATH there.
# Writes $VENDOR/manifest.txt (OS version and sha256 of every file) so the collected set is
# pinned and a reMarkable OS update that changes the engine is visible.
#   usage: collect-vendor.sh [--dry-run]
set -eu
VENDOR=${OMK_VENDOR_DIR:-/home/root/omarkable/vendor}
ENGINE=/usr/lib/plugins/scenegraph/libqsgepaper.so
LDSO=/lib/ld-linux-aarch64.so.1
DRY=0
[ "${1:-}" = "--dry-run" ] && DRY=1

die() { echo "collect-vendor: $*" >&2; exit 1; }
[ "$(id -u)" = 0 ] || die "must run as root"
[ -f "$ENGINE" ] || die "display engine not found at $ENGINE (not a reMarkable Paper Pro, or a new OS layout)"
[ -x "$LDSO" ] || die "no dynamic loader at $LDSO"

# "libx.so.N => /path (0x...)" lines name a soname and the file the loader picked; the
# loader itself appears as "/lib/ld-linux-aarch64.so.1 (0x...)".
list=$("$LDSO" --list "$ENGINE") || die "the loader cannot resolve $ENGINE"
pairs=$(printf '%s\n' "$list" | awk '
    $2 == "=>" && $3 ~ /^\// { print $1, $3; next }
    $1 ~ /^\// { n = split($1, p, "/"); print p[n], $1 }')
[ -n "$pairs" ] || die "empty library list"
if [ "$DRY" = 1 ]; then
    printf '%s\n' "$pairs"
    printf 'libqsgepaper.so %s\n' "$ENGINE"
    exit 0
fi

tmp=$VENDOR.new.$$
rm -rf "$tmp"
mkdir -p "$tmp/lib"
trap 'rm -rf "$tmp"' EXIT
printf '%s\n' "$pairs" | while read -r name path; do
    cp -L "$path" "$tmp/lib/$name"
done
cp -L "$ENGINE" "$tmp/lib/libqsgepaper.so"
chmod 0755 "$tmp/lib/ld-linux-aarch64.so.1"
if command -v devconfig >/dev/null 2>&1; then
    mkdir -p "$tmp/bin"
    (umask 077 && devconfig serial_number_epd > "$tmp/epd-serial") || die "devconfig serial_number_epd failed"
    cat > "$tmp/bin/devconfig" <<'SHIM'
#!/bin/sh
# omarkable: stands in for the stock devconfig inside a foreign root (panel serial only).
d=$(cd "$(dirname "$0")/.." && pwd)
case "$*" in
    serial_number_epd) cat "$d/epd-serial" ;;
    *) echo "devconfig shim: only serial_number_epd is available" >&2; exit 1 ;;
esac
SHIM
    chmod 0755 "$tmp/bin/devconfig"
fi
{
    echo "# omarkable vendor runtime, collected $(date -u '+%Y-%m-%dT%H:%M:%SZ') on this tablet; never redistribute"
    grep -E '^(PRETTY_NAME|VERSION_ID)=' /etc/os-release 2>/dev/null || true
    echo "BUILD=$(cat /etc/version 2>/dev/null)"
    (cd "$tmp/lib" && sha256sum ./*)
} > "$tmp/manifest.txt"
# Check the copy resolves completely with its own loader and library path.
if "$tmp/lib/ld-linux-aarch64.so.1" --library-path "$tmp/lib" --list "$tmp/lib/libqsgepaper.so" | grep -q 'not found'; then
    die "collected runtime is incomplete"
fi
rm -rf "$VENDOR.old"
[ -d "$VENDOR" ] && mv "$VENDOR" "$VENDOR.old"
mv "$tmp" "$VENDOR"
trap - EXIT
rm -rf "$VENDOR.old"
echo "collect-vendor: $(ls "$VENDOR/lib" | wc -l) files, $(du -sh "$VENDOR" | cut -f1) in $VENDOR"

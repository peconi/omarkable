#!/usr/bin/env bash
# push-update.sh: send this checkout's build to a tablet and install it there with the tablet's own
# updater (omarkable update --from FILE --yes), over the USB-C cable or the network. The way updates
# reach a tablet with no route to GitHub (or a private fork), and the dev loop for anyone with a checkout.
# ./install-omarchy.sh --update runs this.
#
#   tools/push-update.sh [--address A | --host DEST] [--key FILE] [--yes] [--dry-run] [--allow-dirty]
#   tools/push-update.sh --build-only FILE     only build the payload (scp it yourself, then run
#                                              `omarkable update --from FILE` on the tablet)
#   tools/push-update.sh --list                the tablets this computer remembers
#
# Finding the tablet (unless --address or --host): the USB cable first (10.11.99.1), then the Wi-Fi
# address remembered from the last push, then its mDNS name (omarkable-XXXX.local, then
# omarkable.local). Every route logs in with omarkable's key (--key, default
# ~/.ssh/omarkable_ed25519) and checks the tablet's identity against the SSH host keys pinned over
# the cable (~/.ssh/omarkable_known_hosts, the installer's): a network address is never trusted on
# first use. --host DEST uses your own ssh setup instead (an alias from ~/.ssh/config).
# The tablet is remembered in ~/.config/omarkable/tablets.conf (mode 600, never in a repository):
# its name, USB and Wi-Fi addresses, mDNS name, host key fingerprints and the version installed.
#
# The payload: device/omk-tree.sh's tree with the version (tools/version.sh), update.env (version,
# commit, branch), changelog.txt (the commits since the tablet's version) and SHA256SUMS, as one
# .tar.gz. A tree with uncommitted changes is refused unless --allow-dirty.
# Exit: 0 installed (or already current), 1 failed, 2 usage, 3 no tablet found, 4 refused (dirty tree,
# you said no), 5 the tablet's updater failed.
# Test hooks: OMK_TABLETS_CONF, OMK_PUSH_USB_HOST, OMK_KNOWN_HOSTS.
set -u
set -o pipefail

REPO=$(cd "$(dirname "$0")/.." && pwd -P) || exit 1
CONF=${OMK_TABLETS_CONF:-$HOME/.config/omarkable/tablets.conf}
USB_HOST=${OMK_PUSH_USB_HOST:-10.11.99.1}
KH=${OMK_KNOWN_HOSTS:-$HOME/.ssh/omarkable_known_hosts}
KEY=${OMK_KEY:-$HOME/.ssh/omarkable_ed25519}
FULL_ALIAS=omarkable-full
ADDRESS="" DEST="" YES=0 DRY=0 ALLOW_DIRTY=0 BUILD_ONLY="" LIST=0

usage() { sed -n '2,27p' "$0" | sed 's/^# \{0,1\}//'; }
say() { printf '%s\n' "$*"; }
log() { printf 'push-update: %s\n' "$*" >&2; }
die() { local rc=$1; shift; log "$*"; exit "$rc"; }
while [ $# -gt 0 ]; do
  case $1 in
    --address) [ $# -ge 2 ] || die 2 "--address needs an address"; ADDRESS=$2; shift ;;
    --host) [ $# -ge 2 ] || die 2 "--host needs an ssh destination"; DEST=$2; shift ;;
    --key) [ $# -ge 2 ] || die 2 "--key needs a file"; KEY=$2; shift ;;
    -y | --yes) YES=1 ;;
    -n | --dry-run) DRY=1 ;;
    --allow-dirty) ALLOW_DIRTY=1 ;;
    --build-only) [ $# -ge 2 ] || die 2 "--build-only needs a file name"; BUILD_ONLY=$2; shift ;;
    --list) LIST=1 ;;
    -h | --help) usage; exit 0 ;;
    *) die 2 "unknown option $1 (--help)" ;;
  esac
  shift
done
case $ADDRESS in *[!A-Za-z0-9.:%_-]*) die 2 "--address needs a host name or IP address" ;; esac

# --- tablets.conf: one [name] block per tablet, KEY=value lines ---
conf_names() { [ -f "$CONF" ] && sed -n 's/^\[\(.*\)\]$/\1/p' "$CONF"; return 0; }
conf_get() { # NAME KEY
  [ -f "$CONF" ] || return 0
  awk -v n="[$1]" -v k="$2" '$0 == n { s = 1; next } /^\[/ { s = 0 } s && index($0, k "=") == 1 { print substr($0, length(k) + 2) }' "$CONF" | tail -n 1
}
conf_put() { # NAME KEY=VALUE...: replace that tablet's block (other keys kept), mode 600
  local name=$1 kv tmp keys=""
  shift
  mkdir -p "$(dirname "$CONF")" && chmod 700 "$(dirname "$CONF")" 2>/dev/null
  for kv in "$@"; do keys="$keys ${kv%%=*}"; done
  tmp=$CONF.new.$$
  (umask 077
   {
     if [ -f "$CONF" ]; then
       awk -v n="[$name]" '$0 == n { s = 1; next } /^\[/ { s = 0 } !s' "$CONF"
     else
       echo "# omarkable tablets this computer pushed updates to (tools/push-update.sh). Mode 600; never in a repository."
     fi
     echo "[$name]"
     for kv in "$@"; do case ${kv#*=} in '') ;; *) echo "$kv" ;; esac; done
     if [ -f "$CONF" ]; then
       awk -v n="[$name]" -v keys="$keys" 'BEGIN { m = split(keys, a, " "); for (i = 1; i <= m; i++) d[a[i]] = 1 }
         $0 == n { s = 1; next } /^\[/ { s = 0 } s { k = $0; sub(/=.*/, "", k); if (!(k in d) && $0 != "") print }' "$CONF"
     fi
   } > "$tmp") && chmod 600 "$tmp" && mv -f "$tmp" "$CONF"
}
if [ "$LIST" = 1 ]; then
  [ -f "$CONF" ] || { say "No tablet remembered yet ($CONF)."; exit 0; }
  for n in $(conf_names); do
    say "$n: $(conf_get "$n" mode) mode, $(conf_get "$n" version), Wi-Fi $(conf_get "$n" wifi), last push $(conf_get "$n" seen) over $(conf_get "$n" route)"
  done
  exit 0
fi

# --- the payload ---
VER=""
build_payload() { # OUT [TABLET_VERSION]
  local out=$1 tv=${2:-} st sha branch inst
  if ! VER=$(bash "$REPO/tools/version.sh" 2>/dev/null); then die 1 "tools/version.sh found no version for $REPO"; fi
  case $VER in *-dirty)
    [ "$ALLOW_DIRTY" = 1 ] || die 4 "the checkout has uncommitted changes ($VER); commit them, or push anyway with --allow-dirty" ;;
  esac
  st=$(mktemp -d "${TMPDIR:-/tmp}/omk-push.XXXXXX") || die 1 "no temporary folder"
  bash "$REPO/device/omk-tree.sh" "$REPO" "$st/tree" --full --version "$VER" \
    --stamp "push-update $VER $(date -u +%Y-%m-%dT%H:%M:%SZ)" >/dev/null || { rm -rf "$st"; die 1 "device/omk-tree.sh failed"; }
  sha=$(git -C "$REPO" rev-parse HEAD 2>/dev/null || echo "")
  branch=$(git -C "$REPO" rev-parse --abbrev-ref HEAD 2>/dev/null || echo "")
  printf 'VERSION=%s\nSHA=%s\nBRANCH=%s\nBUILT_AT=%s\nBUILT_BY=push-update\n' "$VER" "$sha" "$branch" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$st/tree/update.env"
  # The changelog from the tablet's version when this history knows it.
  inst=${tv#*-}; inst=${inst%-dirty}
  {
    if [ -n "$tv" ] && [ -n "$inst" ] && git -C "$REPO" cat-file -e "$inst^{commit}" 2>/dev/null; then
      if git -C "$REPO" merge-base --is-ancestor "$inst" HEAD 2>/dev/null; then
        echo "Changes since $tv:"
        git -C "$REPO" log --first-parent --format='  %h %s' "$inst..HEAD" | head -n 200
      else
        echo "$VER is not a descendant of $tv. The latest changes in this build:"
        git -C "$REPO" log --first-parent --format='  %h %s' -n 20
      fi
    else
      echo "The latest changes in this build:"
      git -C "$REPO" log --first-parent --format='  %h %s' -n 20 2>/dev/null
    fi
  } > "$st/tree/changelog.txt"
  (cd "$st/tree" && find . -type f ! -name SHA256SUMS | LC_ALL=C sort | while IFS= read -r f; do
     if command -v sha256sum >/dev/null 2>&1; then sha256sum "$f"; else shasum -a 256 "$f"; fi
   done) > "$st/SHA256SUMS" && mv "$st/SHA256SUMS" "$st/tree/SHA256SUMS" || { rm -rf "$st"; die 1 "checksums failed"; }
  local tarf=""
  case $(tar --version 2>/dev/null) in *bsdtar*) tarf="--no-mac-metadata --no-xattrs" ;; esac
  # shellcheck disable=SC2086
  COPYFILE_DISABLE=1 tar $tarf -C "$st/tree" -czf "$out" . || { rm -rf "$st"; die 1 "packing $out failed"; }
  rm -rf "$st"
}
if [ -n "$BUILD_ONLY" ]; then
  build_payload "$BUILD_ONLY"
  say "Payload: $BUILD_ONLY ($VER, $(du -k "$BUILD_ONLY" | cut -f1) KiB)"
  say "On the tablet: omarkable update --from FILE (light mode: copy it into /home/root/omarkable/root first, or give the stock-side path)"
  exit 0
fi

# --- reaching the tablet ---
TMPD=$(mktemp -d "${TMPDIR:-/tmp}/omk-push-run.XXXXXX") || die 1 "no temporary folder"
trap 'rm -rf "$TMPD"' EXIT
# The probe: POSIX sh for the stock side (BusyBox) and full mode. The identity is a hash of the
# device's serial number (the serial itself never leaves the tablet); the same in both modes.
cat > "$TMPD/probe.sh" <<'PROBE'
R=${OMK_PROBE_ROOT:-}
if [ -x "$R/usr/lib/omarkable/full/boot-ok" ] && [ -f "$R/usr/local/share/omarkable/setup-chroot.sh" ]; then m=full; v=$R/usr/local/share/omarkable/VERSION
elif [ -f "$R/home/root/omarkable/root/usr/local/share/omarkable/setup-chroot.sh" ]; then m=light; v=$R/home/root/omarkable/root/usr/local/share/omarkable/VERSION
else m=none; v=; fi
echo "mode=$m"
[ -n "$v" ] && [ -r "$v" ] && echo "version=$(head -n 1 "$v")"
s=
for f in "$R/sys/devices/soc0/serial_number" "$R/proc/device-tree/serial-number" "$R/etc/machine-id"; do
  [ -r "$f" ] && s=$(tr -d '\000\n ' < "$f") && [ -n "$s" ] && break
done
[ -n "$s" ] && echo "id=$(printf 'omarkable:%s' "$s" | sha256sum | cut -c1-12)"
w=$(ip -4 addr show wlan0 2>/dev/null | awk '$1 == "inet" { sub(/\/.*/, "", $2); print $2; exit }')
echo "wifi=$w"
PROBE
SSH_BASE=(-o "UserKnownHostsFile=$KH" -o GlobalKnownHostsFile=/dev/null -o HashKnownHosts=no -o BatchMode=yes
  -o ConnectTimeout=5 -o ServerAliveInterval=10 -o ServerAliveCountMax=3 -o LogLevel=ERROR)
SSH_OPTS=() ROUTE="" TARGET="" ALIAS=""
# probe_with OPTS... -- TARGET: run the probe; 0 when an omarkable root answered (PROBE_OUT set)
PROBE_OUT=""
probe_with() {
  local out=$TMPD/probe.out
  ssh "$@" 'sh -s' < "$TMPD/probe.sh" > "$out" 2> "$TMPD/probe.err" || return 1
  PROBE_OUT=$(cat "$out")
  case $PROBE_OUT in *mode=full* | *mode=light*) return 0 ;; esac
  return 1
}
pkv() { printf '%s\n' "$PROBE_OUT" | sed -n "s/^$1=//p" | head -n 1; }
# try_address LABEL ADDR STRICT: our key and the cable-pinned identities (full mode's alias first)
try_address() {
  local label=$1 addr=$2 strict=$3 a auth=()
  [ -n "$addr" ] || return 1
  [ -f "$KEY" ] && auth=(-o IdentitiesOnly=yes -i "$KEY")
  for a in "$FULL_ALIAS" "$USB_HOST"; do
    if [ "$a" = "$USB_HOST" ] && [ "$addr" = "$USB_HOST" ] && [ "$strict" = 0 ]; then
      # The cable: the stock system's key is pinned on first use, as the installer does.
      SSH_OPTS=(-F /dev/null "${SSH_BASE[@]}" ${auth[@]+"${auth[@]}"} -o StrictHostKeyChecking=accept-new)
    else
      SSH_OPTS=(-F /dev/null "${SSH_BASE[@]}" ${auth[@]+"${auth[@]}"} -o "HostKeyAlias=$a" -o StrictHostKeyChecking=yes)
    fi
    if probe_with "${SSH_OPTS[@]}" "root@$addr"; then ROUTE=$label TARGET=root@$addr ALIAS=$a; return 0; fi
    if grep -qiE 'timed out|refused|no route|unreachable|could not resolve|not known|host is down' "$TMPD/probe.err"; then return 1; fi
  done
  return 1
}
tried=""
if [ -n "$DEST" ]; then
  SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=8)
  probe_with "${SSH_OPTS[@]}" "$DEST" && ROUTE=given TARGET=$DEST
  tried=" $DEST"
elif [ -n "$ADDRESS" ]; then
  strict=1; [ "$ADDRESS" = "$USB_HOST" ] && strict=0
  try_address "$([ "$strict" = 0 ] && echo USB || echo Wi-Fi)" "$ADDRESS" "$strict"
  tried=" $ADDRESS"
else
  try_address USB "$USB_HOST" 0; tried=" $USB_HOST (USB)"
  if [ -z "$ROUTE" ]; then
    for n in $(conf_names); do
      w=$(conf_get "$n" wifi); [ -n "$w" ] || continue
      tried="$tried, $w (Wi-Fi, $n)"
      try_address Wi-Fi "$w" 1 && break
    done
  fi
  if [ -z "$ROUTE" ]; then
    for m in $(for n in $(conf_names); do conf_get "$n" mdns; done) omarkable.local; do
      case " $tried " in *" $m "*) continue ;; esac
      tried="$tried, $m (mDNS)"
      try_address Wi-Fi "$m" 1 && { ROUTE="Wi-Fi (mDNS $m)"; break; }
    done
  fi
fi
if [ -z "$ROUTE" ]; then
  log "no tablet with omarkable answered (tried:$tried)."
  log "Connect the USB-C cable and wake the tablet, or give its address: --address A (or --host ALIAS)."
  log "A network address is accepted only with the SSH identity pinned over the cable (run ./install-omarchy.sh once)."
  exit 3
fi
MODE=$(pkv mode) BEFORE=$(pkv version) TID=$(pkv id) WIFI=$(pkv wifi)
NAME=omarkable
[ -n "$TID" ] && NAME=omarkable-$(printf '%s' "$TID" | tail -c 4)
say "Tablet: $NAME, $MODE mode, ${BEFORE:-no version}"
say "Route:  $ROUTE ($TARGET)"

build_payload "$TMPD/omarkable-update.tar.gz" "$BEFORE"
say "Build:  $VER ($(du -k "$TMPD/omarkable-update.tar.gz" | cut -f1) KiB, checksummed)"
if [ "$VER" = "$BEFORE" ]; then say "The tablet already runs $VER."; fi
FILE=omarkable-update-$VER.tar.gz
INROOT=/var/lib/omarkable/update/incoming/$FILE
if [ "$MODE" = full ]; then UP=$INROOT; else UP=/home/root/omarkable/root$INROOT; fi
if [ "$DRY" = 1 ]; then
  say "Dry run: would copy it to $TARGET:$UP and run: omarkable update --from $INROOT --yes"
  exit 0
fi
if [ "$YES" != 1 ]; then
  printf 'Install %s on %s (%s now)? [y/N] ' "$VER" "$NAME" "${BEFORE:-no version}"
  IFS= read -r a || a=""
  case $a in y | Y | yes) ;; *) say "Not pushed."; exit 4 ;; esac
fi
ssh "${SSH_OPTS[@]}" "$TARGET" "mkdir -p $(dirname "$UP")" </dev/null || die 1 "could not create $(dirname "$UP") on the tablet"
scp -q "${SSH_OPTS[@]}" "$TMPD/omarkable-update.tar.gz" "$TARGET:$UP" || die 1 "copying the payload failed"
extra=""; [ "$ALLOW_DIRTY" = 1 ] && extra=" --allow-dirty"
# On the tablet: the installed updater (omarkable update --from FILE --yes), or on a tablet that has
# none yet (its first update), the payload's own. Light mode runs it inside the chroot. POSIX sh for
# the stock side; R is a test hook (the fake tablet's root).
cat > "$TMPD/run.sh" <<RUN
R=\${OMK_PROBE_ROOT:-}
F=$INROOT
U=/usr/local/bin/omarkable-update
export R F U
S='if [ -x "\$R\$U" ]; then echo "push-update: the installed updater applies it"; exec bash "\$R\$U" update --from "\$R\$F" --yes$extra; fi
echo "push-update: no updater on the tablet yet; the copy in the payload applies it (first update)"
d=\$(mktemp -d) && tar -xzf "\$R\$F" -C "\$d" ./share/bin/omarkable-update && exec bash "\$d/share/bin/omarkable-update" update --from "\$R\$F" --yes$extra'
if [ "$MODE" = full ] || [ -n "\$R" ]; then OMK_UPDATE_TEST_ROOT=\$R bash -c "\$S" < /dev/null
else /home/root/omarkable/bin/omk-chroot run /usr/bin/bash -c "R=; U=\$U; F=\$F; \$S" < /dev/null; fi
RUN
rc=0
ssh "${SSH_OPTS[@]}" "$TARGET" 'sh -s' < "$TMPD/run.sh" 2>&1 | tee "$TMPD/run.out" || rc=$?
# Light mode: the launcher, its libraries and the panel bridge live on the reMarkable side, outside
# the root; the root's new copies (share/stock/) put them in line (docs/update.md section 4).
if [ "$rc" = 0 ] && [ "$MODE" = light ]; then
  # shellcheck disable=SC2016
  ssh "${SSH_OPTS[@]}" "$TARGET" 'R=${OMK_PROBE_ROOT:-}; s=$R/home/root/omarkable/root/usr/local/share/omarkable/stock; [ ! -f "$s/omk-light-refresh.sh" ] || sh "$s/omk-light-refresh.sh" "$s" "$R/home/root/omarkable"' </dev/null ||
    say "Warning: the reMarkable-side files (launcher, bridge) were not all refreshed"
fi
# Light mode: a change that needs the desktop restarted is done from the reMarkable side.
if [ "$rc" = 0 ] && [ "$MODE" = light ] && grep -q '^restart: session' "$TMPD/run.out"; then
  say "Restarting the light-mode session for the update"
  ssh "${SSH_OPTS[@]}" "$TARGET" '/home/root/omarkable/bin/omarkable status | grep -q "session: active" && { /home/root/omarkable/bin/omarkable stop; /home/root/omarkable/bin/omarkable start; }; true' </dev/null || true
fi
probe_with "${SSH_OPTS[@]}" "$TARGET" || true
AFTER=$(pkv version)
[ -n "$(pkv wifi)" ] && WIFI=$(pkv wifi)
say "Version: ${BEFORE:-none} -> ${AFTER:-unknown} (route: $ROUTE)"
FP=""
if [ -n "$ALIAS" ] && [ -f "$KH" ]; then FP=$(ssh-keygen -l -F "$ALIAS" -f "$KH" 2>/dev/null | awk '$1 !~ /^#/ { print $3; exit }'); fi
if [ "$ROUTE" != given ]; then
  hk=hostkey_light; [ "$MODE" = full ] && hk=hostkey_full
  conf_put "$NAME" "id=$TID" "mode=$MODE" "usb=$USB_HOST" "wifi=$WIFI" "mdns=$NAME.local" "$hk=$FP" \
    "version=${AFTER:-$BEFORE}" "route=$(printf '%s' "$ROUTE" | cut -d' ' -f1)" "seen=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  say "Remembered as $NAME in $CONF"
fi
[ "$rc" = 0 ] || die 5 "the tablet's updater failed (exit $rc)"
[ "$AFTER" = "$VER" ] || die 5 "the tablet reports ${AFTER:-no version}, expected $VER"
exit 0

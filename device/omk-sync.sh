#!/usr/bin/env bash
# omk-sync.sh: the dev loop. Pushes this checkout's rootfs/, apps/ and branding/dist/ (plus, in full
# mode, full/overlay/) and its version (tools/version.sh, as the root's VERSION file) to the tablet's
# RUNNING omarkable root over ssh and re-applies them the way
# setup does (device/omk-apply.sh on the tablet: no pacman, no slot write, idempotent), then
# refreshes what the running session needs. A change no longer needs an image or a slot rewrite.
#
#   device/omk-sync.sh [--host H]... [--wifi] [--ssh-config FILE] [--hostname NAME] [--apps] [--dry-run]
#                      [--restart auto|session|reload|shell|grid|helpers|none]
#
#   --host H     ssh destination; repeat or give several (space or comma separated) to try in order,
#                the first that answers wins. Default: $OMK_SYNC_HOST, else root@10.11.99.1.
#                Full mode and the stock OS answer at the same address with different host keys,
#                so keep one alias per mode (docs/full-mode.md "Dev loop").
#   --ssh-config FILE   every ssh call of this run reads FILE (ssh -F); default $OMK_SYNC_SSH_CONFIG.
#                A FILE that is not there is refused (exit 2).
#   --hostname NAME     every ssh call of this run connects to NAME (ssh -o HostName=NAME), the alias
#                keeps its own key checks; default $OMK_SYNC_HOSTNAME.
#   --wifi       the tablet off the cable: --ssh-config from `git config omarkable.sshConfig` (set once
#                per clone to the ssh config that holds the omk-full alias), --hostname omarkable.local,
#                --host omk-full (each one only where not given), so the omk-full alias's HostKeyAlias
#                and StrictHostKeyChecking yes still refuse any other device.
#                Nothing is put on PATH: the route lasts this one command (docs/development.md).
#   --apps       also run apps/*/install.sh (these may run pacman and need Wi-Fi); without it the
#                installer of each app whose files changed still runs, configs only (no pacman, no download)
#   --dry-run    push the tree and list what would change; write nothing in the root
#   --restart    what to refresh in the running session; auto (default) picks it from the changes
#
# Modes, detected on the tablet:
#   full   omarkable booted from its own slot: the root is /, applied directly.
#   light  the stock reMarkable OS with light mode installed: the chroot under
#          /home/root/omarkable/root, applied through omk-chroot; a needed session restart is
#          `omarkable stop` and `omarkable start` on the stock side.
# Exit: 0 applied, 1 failed, 2 usage, 3 no tablet reachable or no omarkable root on it.
set -eu

REPO=$(cd "$(dirname "$0")/.." && pwd -P)
HOSTS=""
APPS=0 DRY=0 RESTART=auto WIFI=0
SSH_CONFIG=${OMK_SYNC_SSH_CONFIG:-} SSH_HOSTNAME=${OMK_SYNC_HOSTNAME:-}
usage() { sed -n '2,33p' "$0" | sed 's/^# \{0,1\}//'; }
while [ $# -gt 0 ]; do
  case $1 in
    --host) [ $# -ge 2 ] || { usage >&2; exit 2; }; HOSTS="$HOSTS $(printf '%s' "$2" | tr ',' ' ')"; shift ;;
    --ssh-config) [ $# -ge 2 ] || { usage >&2; exit 2; }; SSH_CONFIG=$2; shift ;;
    --hostname) [ $# -ge 2 ] || { usage >&2; exit 2; }; SSH_HOSTNAME=$2; shift ;;
    --wifi) WIFI=1 ;;
    --apps) APPS=1 ;;
    --dry-run) DRY=1 ;;
    --restart) [ $# -ge 2 ] || { usage >&2; exit 2; }; RESTART=$2; shift ;;
    -h | --help) usage; exit 0 ;;
    *) echo "omk-sync: unknown argument $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done
case $RESTART in auto | session | reload | shell | grid | helpers | none) ;; *) echo "omk-sync: bad --restart $RESTART" >&2; exit 2 ;; esac
log() { printf 'omk-sync: %s\n' "$*" >&2; }
# --wifi: the clone's ssh config (git config omarkable.sshConfig: the omk-full alias with its own
# known_hosts) and the tablet's mDNS name, each only where not given; the alias stays omk-full unless
# --host names one.
if [ "$WIFI" = 1 ]; then
  if [ -z "$SSH_CONFIG" ]; then
    SSH_CONFIG=$(git -C "$REPO" config --type=path --get omarkable.sshConfig 2>/dev/null) || SSH_CONFIG=""
    [ -n "$SSH_CONFIG" ] || {
      log "--wifi needs the ssh config that holds the omk-full alias: --ssh-config FILE, OMK_SYNC_SSH_CONFIG=FILE, or once per clone: git config omarkable.sshConfig FILE"
      exit 2
    }
  fi
  [ -n "$SSH_HOSTNAME" ] || SSH_HOSTNAME=omarkable.local
  [ -n "${HOSTS// /}" ] || HOSTS=omk-full
fi
[ -n "${HOSTS// /}" ] || HOSTS=$(printf '%s' "${OMK_SYNC_HOST:-root@10.11.99.1}" | tr ',' ' ')
SSH_OPTS="-o BatchMode=yes -o ConnectTimeout=6 -o ServerAliveInterval=10"
# The route of this one run: every ssh call goes through rssh, which adds it. Nothing on PATH.
ROUTE=()
if [ -n "$SSH_CONFIG" ]; then
  [ -f "$SSH_CONFIG" ] && [ -r "$SSH_CONFIG" ] || { log "ssh config $SSH_CONFIG: no such readable file"; exit 2; }
  ROUTE+=(-F "$SSH_CONFIG")
fi
if [ -n "$SSH_HOSTNAME" ]; then
  case $SSH_HOSTNAME in
    *[!A-Za-z0-9.:_-]* | -*) log "bad --hostname $SSH_HOSTNAME (letters, digits, '.', ':', '_' and '-' only)"; exit 2 ;;
  esac
  ROUTE+=(-o "HostName=$SSH_HOSTNAME")
fi
# shellcheck disable=SC2086,SC2029
rssh() { ssh $SSH_OPTS ${ROUTE[@]+"${ROUTE[@]}"} "$@"; }
[ ${#ROUTE[@]} = 0 ] || log "route: ${ROUTE[*]}"

# --- the tablet and its mode ---
HOST="" MODE=""
for h in $HOSTS; do
    m=$(rssh "$h" 'if [ -x /usr/lib/omarkable/full/boot-ok ] && [ -f /usr/local/share/omarkable/setup-chroot.sh ]; then echo full;
    elif [ -x /home/root/omarkable/bin/omk-chroot ] && [ -f /home/root/omarkable/root/usr/local/share/omarkable/setup-chroot.sh ]; then echo light;
    else echo none; fi' 2>/dev/null) || m=""
  case $m in
    full | light) HOST=$h MODE=$m; break ;;
    none) log "$h answers but has no omarkable root (install light mode first)" ;;
    *) log "$h: no answer" ;;
  esac
done
[ -n "$HOST" ] || { log "no tablet with an omarkable root reachable (tried:$HOSTS)"; exit 3; }
log "$HOST: $MODE mode"

# --- the tree, laid out as the installers lay it out (device/omk-tree.sh, the builder the tablet's
# updater and tools/push-update.sh use too) ---
STAGE=$(mktemp -d "${TMPDIR:-/tmp}/omk-sync.XXXXXX")
trap 'rm -rf "$STAGE"' EXIT
rev=$(git -C "$REPO" describe --always --dirty 2>/dev/null || echo unknown)
stamp="$rev $(date -u +%Y-%m-%dT%H:%M:%SZ)"
# The version this tree builds (tools/version.sh: vTRAIN.N-SHA7, -dirty with uncommitted changes) as
# the root's VERSION file, the one source fastfetch, omarkable-version and /etc/os-release read.
if ver=$(bash "$REPO/tools/version.sh" 2>/dev/null); then
  rev=$ver
else
  ver=""
  log "warning: tools/version.sh found no version for this checkout; the tablet keeps its VERSION"
fi
full=""
if [ "$MODE" = full ]; then full=--full; fi
# shellcheck disable=SC2086
bash "$REPO/device/omk-tree.sh" "$REPO" "$STAGE" --version "$ver" $full --stamp "$stamp" >/dev/null
# macOS bsdtar: no AppleDouble files, no extended attributes.
TARF=""
if tar --version 2>/dev/null | grep -q bsdtar; then TARF="--no-mac-metadata --no-xattrs"; fi

if [ "$MODE" = full ]; then
  DEST=/var/lib/omarkable/sync
  # shellcheck disable=SC2086
  COPYFILE_DISABLE=1 tar $TARF -C "$STAGE" -czf - . | rssh "$HOST" \
    "rm -rf $DEST.new && mkdir -p $DEST.new && tar --no-same-owner -xzf - -C $DEST.new && rm -rf $DEST && mv $DEST.new $DEST"
  RUN="bash $DEST/device/omk-apply.sh $DEST"
else
  DEST=/var/lib/omarkable/sync   # inside the chroot (the root's own tar unpacks it)
  CH=/home/root/omarkable/bin/omk-chroot
  # shellcheck disable=SC2086
  COPYFILE_DISABLE=1 tar $TARF -C "$STAGE" -czf - . | rssh "$HOST" \
    "$CH run /usr/bin/bash -c 'rm -rf $DEST.new && mkdir -p $DEST.new && tar --no-same-owner -xzf - -C $DEST.new && rm -rf $DEST && mv $DEST.new $DEST'"
  RUN="$CH run /usr/bin/bash $DEST/device/omk-apply.sh $DEST"
fi
log "pushed $rev ($(du -sk "$STAGE" | cut -f1) KiB) to $HOST:$DEST"

args=""
[ "$APPS" = 1 ] && args="$args --apps"
[ "$DRY" = 1 ] && args="$args --dry-run"
if [ "$MODE" = light ] && [ "$RESTART" = session ]; then args="$args --restart none"; else args="$args --restart $RESTART"; fi
OUT=$(mktemp "${TMPDIR:-/tmp}/omk-sync-out.XXXXXX")
rc=0
rssh "$HOST" "$RUN$args" 2>&1 | tee "$OUT" || rc=$?
need=$(sed -n 's/^restart: //p' "$OUT" | tail -n 1)
rm -f "$OUT"
[ "$rc" = 0 ] && [ -n "$need" ] || { log "apply failed on $HOST"; exit 1; }
# Light mode: the launcher, its libraries and the panel bridge live on the reMarkable side, outside
# the root; the pushed tree's copies (share/stock/) put them in line (a dry run only lists them).
if [ "$MODE" = light ]; then
  rf=""; [ "$DRY" = 1 ] && rf="--dry-run "
  st=/home/root/omarkable/root$DEST/share/stock
  rssh "$HOST" "[ ! -f $st/omk-light-refresh.sh ] || sh $st/omk-light-refresh.sh $rf$st /home/root/omarkable" ||
    log "warning: the reMarkable-side files were not all refreshed"
fi
# Light mode: the session runs from the stock side, so a session restart happens there.
if [ "$MODE" = light ] && [ "$DRY" != 1 ] && { [ "$RESTART" = session ] || { [ "$RESTART" = auto ] && [ "$need" = session ]; }; }; then
  if rssh "$HOST" '/home/root/omarkable/bin/omarkable status' 2>/dev/null | grep -q '^session: active'; then
    log "restarting the light-mode session"
    rssh "$HOST" '/home/root/omarkable/bin/omarkable stop && /home/root/omarkable/bin/omarkable start'
  fi
fi
log "done ($MODE mode, needed: $need)"

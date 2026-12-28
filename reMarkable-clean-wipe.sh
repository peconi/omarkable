#!/usr/bin/env bash
# reMarkable-clean-wipe.sh: puts reMarkable's own software back on a reMarkable Paper Pro over USB-C,
# so the tablet is a plain reMarkable again. Takes omarkable off first (./uninstall-omarchy.sh --all),
# then has the tablet's own updater install the release reMarkable's own update service offers it on
# the spare slot (or, with --image FILE, a file obtained from reMarkable, with reMarkable's own
# installer; --both also the other slot) and restarts into it. Notebooks stay unless you ask otherwise.
# reMarkable's software comes from reMarkable only: this script downloads, stores and ships none.
# Runs on macOS (bash 3.2, BSD tools) and Linux (bash 4+, GNU tools).
# Usage and exit codes: ./reMarkable-clean-wipe.sh --help (details in docs/recovery.md, section 13).
set -u
set -o pipefail

OMK_REPO=$(cd "$(dirname "$0")" && pwd -P) || exit 1
omk_missing_lib() {
  echo "error: $OMK_REPO/host/$1 is missing; this copy of omarkable is incomplete." >&2
  exit 1
}
# shellcheck source=host/common.sh
. "$OMK_REPO/host/common.sh" || omk_missing_lib common.sh
# shellcheck source=host/ssh.sh
. "$OMK_REPO/host/ssh.sh" || omk_missing_lib ssh.sh
# shellcheck source=host/swu.sh
. "$OMK_REPO/host/swu.sh" || omk_missing_lib swu.sh

OMK_TMP=
OMK_BOOT_WAIT_SECS=${OMK_BOOT_WAIT_SECS:-420}
# Seconds between polls while the tablet restarts (the host tests set 0).
OMK_CW_POLL=${OMK_CW_POLL:-5}
case $OMK_CW_POLL in '' | *[!0-9]*) OMK_CW_POLL=5 ;; esac
OMK_CW_VERSION=
# Seconds the tablet waits for reMarkable's updater to start a download after the check (the host
# tests set 1); no start in that time means reMarkable offered nothing newer.
OMK_CW_OFFER_WAIT=${OMK_CW_OFFER_WAIT:-240}
case $OMK_CW_OFFER_WAIT in '' | *[!0-9]*) OMK_CW_OFFER_WAIT=240 ;; esac
# The update file's name in the work folder on the tablet (--image only).
OMK_CW_TABLET_FILE=remarkable-update.swu
OMK_CW_IMAGE=
OMK_CW_BOTH=0
OMK_CW_WIPE=0
OMK_CW_HELPER=$OMK_REPO/host/remote/rm-restore.sh
OMK_CW_WORK=/home/root/.cache/omarkable-clean-wipe

usage() {
  cat <<'EOF'
Usage: ./reMarkable-clean-wipe.sh [OPTIONS]

Puts reMarkable's own software back on a reMarkable Paper Pro connected with a USB-C cable:
  1. omarkable comes off first, when it is there (./uninstall-omarchy.sh --all, with its own questions);
  2. the tablet itself asks reMarkable's own update service, with its own updater and the identity
     reMarkable gave it, for the release reMarkable offers it (as the reMarkable app's update check
     does): after you type REINSTALL root_b (or root_a), reMarkable's updater downloads it from
     reMarkable, checks reMarkable's signature, the hardware and every part, and writes the spare slot;
  3. the tablet restarts into it.
reMarkable offers only a release newer than the one the tablet runs. When it offers none, nothing
changes (the spare slot keeps the reMarkable software the uninstall put back); for a release you
already have as a file from reMarkable, use --image FILE: this computer checks reMarkable's signature
with the tablet's own update key and every part, then reMarkable's own installer on the tablet
(swupdate-from-image-file) writes it, and --both does the other slot too.
Your notebooks, settings and the reMarkable's data partition are kept. The reMarkable's automatic
updates are put back to what they were before omarkable changed them.

Options:
  --image FILE     install this reMarkable update file (.swu, obtained from reMarkable) instead of
                   asking reMarkable's update service; checked here and again by reMarkable's installer
  --version V      with --image: the release the file must hold, such as 3.29.1.0 (default: the
                   release it names)
  --both           with --image: also reinstall the slot the tablet runs from (a second pass after
                   the restart)
  --wipe-notebooks also delete the notebooks on the tablet at the end (type WIPE NOTEBOOKS; refused while
                   the tablet is signed in to the reMarkable cloud, so a sync cannot delete them there)
  -n, --dry-run    show every step; change nothing here or on the tablet
  -y, --yes        accepted for symmetry with the installer; answers none of the typed questions
  --host HOST      the tablet's address (default 10.11.99.1, the USB-C cable)
  --key FILE       SSH key to use (default ~/.ssh/omarkable_ed25519)
  --wait SECONDS   how long to wait for the tablet (default 180) and for a restart (default 420)
  -v, --verbose    print more detail
  -h, --help       show this help

What this cannot do: a tablet that does not start at all needs reMarkable's USB recovery
(docs/recovery.md, section 9); a tablet without Developer Mode cannot be reached over SSH.

Where reMarkable's software comes from: only from reMarkable. By default the tablet asks reMarkable's
update service (device.cloud.remarkable.com) itself, with the updater and identity reMarkable set up
on it; the tablet's id and token never leave it, and no file passes through this computer. With
--image, a file you obtained from reMarkable. omarkable never downloads, stores, ships or mirrors
reMarkable's software and uses no third-party copy (docs/recovery.md, section 13).

For scripts and tests without a terminal, the typed answers can come from the environment:
  OMK_CONFIRM_REINSTALL_B="REINSTALL root_b"  OMK_CONFIRM_REINSTALL_A="REINSTALL root_a"
  OMK_CONFIRM_WIPE_NOTEBOOKS="WIPE NOTEBOOKS" (and the uninstaller's OMK_CONFIRM_* names)

Exit codes:
  0  done (or the dry run finished)     12  the tablet refused the plan (its BLOCKED lines say why)
  2  wrong command-line option          13  you did not type the phrase (nothing changed)
  3  a tool is missing here             15  omarkable could not be removed, or a step failed
  4  tablet not reachable               17  the tablet did not come back on the new slot
  5  SSH login or key problem           130 interrupted (Ctrl-C)
  6  not a reMarkable Paper Pro
  7  nothing to install: reMarkable's update service offers no newer release, or the --image file
     is not the release asked for (or older than 3.22); nothing was changed
 10  the --image file failed reMarkable's checks (nothing was sent to the tablet)
EOF
}

omk_usage_error() {
  printf 'error: %s\n' "$1" >&2
  printf 'Run ./reMarkable-clean-wipe.sh --help for the options.\n' >&2
  exit "$OMK_E_USAGE"
}

omk_parse_args() {
  local v
  while [ $# -gt 0 ]; do
    case $1 in
      --both) OMK_CW_BOTH=1 ;;
      --wipe-notebooks) OMK_CW_WIPE=1 ;;
      -n | --dry-run) OMK_DRY_RUN=1 ;;
      -y | --yes)
        # shellcheck disable=SC2034 # read by host/common.sh (it answers no typed question)
        OMK_YES=1
        ;;
      -v | --verbose) OMK_VERBOSE=1 ;;
      -h | --help)
        usage
        exit 0
        ;;
      --version | --image | --host | --key | --wait)
        [ $# -ge 2 ] || omk_usage_error "$1 needs a value"
        omk_set_value "$1" "$2"
        shift
        ;;
      --version=* | --image=* | --host=* | --key=* | --wait=*)
        v=${1#*=}
        omk_set_value "${1%%=*}" "$v"
        ;;
      *) omk_usage_error "unknown option: $1" ;;
    esac
    shift
  done
  if [ -z "$OMK_CW_IMAGE" ]; then
    [ -z "$OMK_CW_VERSION" ] || omk_usage_error "--version goes with --image: reMarkable's update service offers only the release it chooses for this tablet"
    [ "$OMK_CW_BOTH" = 0 ] || omk_usage_error "--both needs --image FILE: reMarkable's update service offers a release once, and the other slot then keeps the previous reMarkable release as its fallback, as after every reMarkable update"
  fi
}

omk_set_value() {
  case $1 in
    --version)
      case $2 in
        '' | *[!0-9.]* | .* | *..*) omk_usage_error "--version goes with --image and needs a release such as 3.29.1.0" ;;
      esac
      OMK_CW_VERSION=$2
      ;;
    --image)
      case $2 in '' | -*) omk_usage_error "--image needs a file name" ;; esac
      case $2 in /*) OMK_CW_IMAGE=$2 ;; *) OMK_CW_IMAGE=$PWD/$2 ;; esac
      [ -f "$OMK_CW_IMAGE" ] || omk_usage_error "--image: no file $2"
      ;;
    --host)
      case $2 in
        '' | -* | *[!A-Za-z0-9.:%_-]*) omk_usage_error "--host needs a host name or IP address" ;;
      esac
      OMK_HOST=$2
      ;;
    --key)
      case $2 in '' | -*) omk_usage_error "--key needs a file name" ;; esac
      case $2 in /*) OMK_KEY=$2 ;; *) OMK_KEY=$PWD/$2 ;; esac
      ;;
    --wait)
      case $2 in '' | *[!0-9]*) omk_usage_error "--wait needs a number of seconds" ;; esac
      OMK_WAIT_SECS=$2
      OMK_BOOT_WAIT_SECS=$2
      ;;
  esac
}

# shellcheck disable=SC2329
omk_cleanup() {
  if [ -n "$OMK_TMP" ] && [ -d "$OMK_TMP" ]; then rm -rf "$OMK_TMP"; fi
}

# shellcheck disable=SC2329
omk_interrupted() {
  if [ -t 0 ]; then stty echo 2>/dev/null; fi
  printf '\n\nInterrupted. Run reMarkable-clean-wipe.sh again; every step checks what is already done.\n' >&2
  printf 'Nothing switches slots unless the reMarkable installer finished: the tablet keeps starting what it started before.\n' >&2
  exit "$OMK_E_INTERRUPTED"
}

omk_check_host_tools() {
  local t missing=""
  for t in ssh ssh-keygen awk sed grep sort cut tr wc head tail cat cp mv rm mkdir chmod date dirname basename mktemp sleep; do
    omk_have "$t" || missing="$missing $t"
  done
  if [ -n "$OMK_CW_IMAGE" ]; then
    omk_have openssl || missing="$missing openssl"
    omk_have sha256sum || omk_have shasum || missing="$missing sha256sum-or-shasum"
  fi
  if [ -n "$missing" ]; then
    omk_die "$OMK_E_HOSTDEPS" "this computer is missing:$missing" \
      "openssl checks reMarkable's signature of an --image file (macOS has it; on Linux install it with your package manager)."
  fi
  local need
  for need in host/remote/rm-restore.sh uninstall-omarchy.sh; do
    [ -f "$OMK_REPO/$need" ] || omk_die "$OMK_E_PAYLOAD" "this copy of omarkable has no $need." "Update your copy (git pull) and rerun."
  done
  omk_ok "ssh$([ -n "$OMK_CW_IMAGE" ] && echo ", openssl") and the basic tools are here"
}

# omk_cw_q ARG: ARG single-quoted for the tablet's shell.
omk_cw_q() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }

# omk_rmr ARGS...: run host/remote/rm-restore.sh ARGS on the tablet (the script on stdin after a
# `set --` line). Output in $OMK_TMP/rmr.out; returns the script's exit status (255: ssh failed).
omk_rmr() {
  local a args=""
  for a in "$@"; do args="$args $(omk_cw_q "$a")"; done
  { printf 'set --%s\n' "$args"; cat "$OMK_CW_HELPER"; } | omk_remote_script >"$OMK_TMP/rmr.out" 2>&1
}

# omk_rmr_show ARGS...: omk_rmr, with the tablet's output shown between marker lines.
omk_rmr_show() {
  local rc
  omk_info "on the tablet: rm-restore.sh $*"
  omk_info "------------------------------------------------------------ tablet output"
  omk_rmr "$@"
  rc=$?
  sed 's/^/    /' "$OMK_TMP/rmr.out"
  omk_info "------------------------------------------------------------ end of tablet output"
  return "$rc"
}

omk_rmr_value() { sed -n "s/^$1=//p" "$OMK_TMP/rmr.out" | tail -n 1; }

# omk_cw_status: read the reMarkable side (rm-restore.sh status) into OMK_ST_* variables.
omk_cw_status() {
  local line
  if ! omk_rmr status || ! grep -q '^rmr-status-end' "$OMK_TMP/rmr.out"; then
    omk_die "$OMK_E_UNREACHABLE" "reading the tablet failed." "ssh said: $(tail -n 2 "$OMK_TMP/rmr.out" | tr '\n' ' ')" "Check the cable and rerun."
  fi
  cp "$OMK_TMP/rmr.out" "$OMK_TMP/status.out"
  OMK_ST_MODEL='' OMK_ST_OS_NAME='' OMK_ST_SLOT='' OMK_ST_VERSION='' OMK_ST_OTHER='' OMK_ST_OTHER_OS=''
  OMK_ST_OTHER_VERSION='' OMK_ST_SWU_APPLIED='' OMK_ST_OMK_DIR='' OMK_ST_OMK_LAUNCHER='' OMK_ST_AU='' OMK_ST_AU_REC=''
  OMK_ST_SIGNED_IN='' OMK_ST_NOTEBOOKS='' OMK_ST_BOOT_ID=''
  while IFS= read -r line; do
    case $line in
      model=*) OMK_ST_MODEL=${line#*=} ;;
      os_name=*) OMK_ST_OS_NAME=${line#*=} ;;
      running_slot=*) OMK_ST_SLOT=${line#*=} ;;
      running_version=*) OMK_ST_VERSION=${line#*=} ;;
      inactive_slot=*) OMK_ST_OTHER=${line#*=} ;;
      inactive_os=*) OMK_ST_OTHER_OS=${line#*=} ;;
      inactive_version=*) OMK_ST_OTHER_VERSION=${line#*=} ;;
      swu_applied=*) OMK_ST_SWU_APPLIED=${line#*=} ;;
      omarkable_dir=*) OMK_ST_OMK_DIR=${line#*=} ;;
      omarkable_launcher=*) OMK_ST_OMK_LAUNCHER=${line#*=} ;;
      auto_update=*) OMK_ST_AU=${line#*=} ;;
      auto_update_recorded=*) OMK_ST_AU_REC=${line#*=} ;;
      cloud_signed_in=*) OMK_ST_SIGNED_IN=${line#*=} ;;
      notebooks=*) OMK_ST_NOTEBOOKS=${line#*=} ;;
      boot_id=*) OMK_ST_BOOT_ID=${line#*=} ;;
    esac
  done <"$OMK_TMP/status.out"
}

omk_cw_slots_line() {
  local a b other
  case $OMK_ST_OTHER_OS in
    codex) other="reMarkable ${OMK_ST_OTHER_VERSION:-?}" ;;
    omarkable) other="omarkable full mode" ;;
    *) other="${OMK_ST_OTHER_OS:-unreadable}" ;;
  esac
  if [ "$OMK_ST_SLOT" = a ]; then
    a="reMarkable ${OMK_ST_VERSION:-?} (running)" b=$other
  else
    b="reMarkable ${OMK_ST_VERSION:-?} (running)" a=$other
  fi
  omk_info "root_a: $a"
  omk_info "root_b: $b"
}

# --- step: omarkable off the tablet ---
OMK_CW_AU_REC=

# --wipe-notebooks while the tablet is signed in to the reMarkable cloud: refused before anything
# changes (a later sync could delete the notebooks in the cloud as well).
omk_cw_wipe_precheck() {
  [ "$OMK_CW_WIPE" = 1 ] && [ "$OMK_ST_SIGNED_IN" = yes ] || return 0
  omk_die "$OMK_E_DEVICE" "--wipe-notebooks: the tablet is signed in to the reMarkable cloud, so a later sync could delete the notebooks there too." \
    "Nothing was changed. Sign out first (on the tablet: Settings > Account), or use reMarkable's own reset" \
    "(Settings > General > Reset), or run this without --wipe-notebooks to keep the notebooks."
}
omk_cw_remove_omarkable() {
  omk_step "omarkable off the tablet"
  local present=0 args
  if [ "$OMK_TABLET_OS" = full ]; then
    present=1
    omk_info "the tablet runs omarkable full mode"
  else
    omk_cw_status
    OMK_CW_AU_REC=$OMK_ST_AU_REC
    omk_cw_wipe_precheck
    [ "$OMK_ST_OMK_DIR" = yes ] && present=1
    [ "$OMK_ST_OMK_LAUNCHER" = yes ] && present=1
    [ "$OMK_ST_OTHER_OS" = omarkable ] && present=1
  fi
  if [ "$present" = 0 ]; then
    omk_ok "omarkable is not on this tablet; nothing to remove"
    return 0
  fi
  omk_info "omarkable is on this tablet; ./uninstall-omarchy.sh --all takes it off first (it asks its own questions)."
  args=(--all --host "$OMK_HOST" --key "$OMK_KEY" --wait "$OMK_WAIT_SECS")
  [ "$OMK_DRY_RUN" = 1 ] && args[${#args[@]}]=--dry-run
  [ "$OMK_VERBOSE" = 1 ] && args[${#args[@]}]=--verbose
  omk_info "------------------------------------------------------------ uninstall-omarchy.sh ${args[*]}"
  "$OMK_REPO/uninstall-omarchy.sh" "${args[@]}"
  local rc=$?
  omk_info "------------------------------------------------------------ end of uninstall-omarchy.sh"
  if [ "$rc" != 0 ]; then
    omk_die "$OMK_E_UNINSTALL" "omarkable could not be removed (uninstall-omarchy.sh exit $rc; its message is above)." \
      "Nothing of the reMarkable software was changed by this script. Fix what it says and run this again."
  fi
  if [ "$OMK_DRY_RUN" = 1 ] && [ "$OMK_TABLET_OS" = full ]; then
    omk_say ""
    omk_say "Dry run finished. The tablet runs full mode, so the rest of the plan is read from the reMarkable side:"
    omk_say "run this dry run again after the uninstall (or after Reboot into reMarkable)."
    exit "$OMK_E_OK"
  fi
  omk_ssh_target stock
  OMK_TABLET_OS=stock
  omk_ok "omarkable is off the tablet"
}

# --- step: the reMarkable side as it is now ---
omk_cw_read_tablet() {
  omk_step "Reading the reMarkable software"
  omk_cw_status
  case $OMK_ST_MODEL in
    *"reMarkable Ferrari"*) omk_ok "model: reMarkable Paper Pro ($OMK_ST_MODEL)" ;;
    *) omk_die "$OMK_E_MODEL" "this is not a reMarkable Paper Pro (model: ${OMK_ST_MODEL:-unknown})." "reMarkable-clean-wipe.sh is only for the Paper Pro." ;;
  esac
  if [ "$OMK_ST_OS_NAME" != "Codex Linux" ]; then
    omk_die "$OMK_E_DEVICE" "the tablet does not run the reMarkable software (${OMK_ST_OS_NAME:-unknown})."
  fi
  case $OMK_ST_SLOT in a | b) ;; *) omk_die "$OMK_E_DEVICE" "the tablet's running slot is unclear; nothing was changed." ;; esac
  omk_cw_slots_line
  omk_cw_wipe_precheck
  if [ "$OMK_DRY_RUN" != 1 ] && [ "$OMK_ST_OTHER_OS" = omarkable ]; then
    omk_die "$OMK_E_UNINSTALL" "root_$OMK_ST_OTHER still holds omarkable after the uninstall; nothing else was changed."
  fi
}

# --- step: where the release comes from ---
OMK_CW_FILE=
OMK_RM_VERSION=
OMK_RM_SHA=
OMK_RM_FILE=$OMK_CW_TABLET_FILE

# The default: reMarkable's own update service, asked by the tablet itself (no file here).
omk_cw_service_source() {
  omk_step "The reMarkable release and where it comes from"
  omk_ok "source: reMarkable's own update service, asked by the tablet itself (no file passes through this computer)"
  omk_info "the tablet's own updater, set up by reMarkable with the tablet's own identity, asks reMarkable for the"
  omk_info "release it offers this tablet (newer than ${OMK_ST_VERSION:-?}, or none), downloads it from reMarkable and checks"
  omk_info "reMarkable's signature, the hardware and every part itself, as every reMarkable update does"
}

# --image FILE: a reMarkable update file the user obtained from reMarkable, checked here first.
omk_cw_image_file() {
  omk_step "The reMarkable release and its image"
  OMK_CW_FILE=$OMK_CW_IMAGE
  omk_info "image: $(omk_tilde "$OMK_CW_FILE") (--image)"
  OMK_RM_VERSION=$(omk_swu_release "$OMK_CW_FILE")
  [ -n "$OMK_RM_VERSION" ] || omk_die "$OMK_E_DOWNLOAD" "$(omk_tilde "$OMK_CW_FILE") names no release; is it a reMarkable .swu?" "Nothing was sent to the tablet."
  if [ -n "$OMK_CW_VERSION" ] && [ "$OMK_CW_VERSION" != "$OMK_RM_VERSION" ]; then
    omk_die "$OMK_E_OSVERSION" "$(omk_tilde "$OMK_CW_FILE") holds release $OMK_RM_VERSION, not $OMK_CW_VERSION (--version)." "Nothing was sent to the tablet."
  fi
  if omk_ver_lt "$OMK_RM_VERSION" 3.22; then
    omk_die "$OMK_E_OSVERSION" "release $OMK_RM_VERSION uses reMarkable's older A/B schema; reMarkable's installer refuses it on this tablet (3.22 or newer only)." "Nothing was sent to the tablet."
  fi
  OMK_RM_SHA=$(omk_file_sha "$OMK_CW_FILE")
  omk_is_hex "$OMK_RM_SHA" 64 || omk_die "$OMK_E_DOWNLOAD" "could not read $(omk_tilde "$OMK_CW_FILE")." "Nothing was sent to the tablet."
  omk_ok "release $OMK_RM_VERSION, $(omk_human_kb $(($(omk_file_size "$OMK_CW_FILE") / 1024))), sha256 $OMK_RM_SHA"
  if ! omk_rmr pubkey || ! grep -q 'BEGIN PUBLIC KEY' "$OMK_TMP/rmr.out"; then
    omk_die "$OMK_E_DEVICE" "could not read reMarkable's update key from the tablet (/usr/share/swupdate/swupdate-payload-key-pub.pem)."
  fi
  cp "$OMK_TMP/rmr.out" "$OMK_TMP/pubkey.pem"
  if ! omk_swu_check "$OMK_CW_FILE" "$OMK_TMP/pubkey.pem" "$OMK_RM_VERSION"; then
    omk_die "$OMK_E_DOWNLOAD" "the image failed reMarkable's checks: $OMK_SWU_ERROR." "Nothing was sent to the tablet."
  fi
}

# --- the image on the tablet ---
omk_cw_copy_now() {
  omk_ssh_key -T "umask 077; mkdir -p $OMK_CW_WORK && cat > $OMK_CW_WORK/$OMK_RM_FILE.part && mv -f $OMK_CW_WORK/$OMK_RM_FILE.part $OMK_CW_WORK/$OMK_RM_FILE" <"$OMK_CW_FILE"
}

# omk_cw_pass SLOT_EXPECTED: plan, phrase, reMarkable's installer, restart, check. One slot.
omk_cw_pass() {
  local target=$1 phrase var plan_id
  omk_step "Plan: reMarkable $OMK_RM_VERSION on root_$target"
  if [ "$OMK_DRY_RUN" = 1 ]; then
    [ "$OMK_ST_OTHER_OS" = omarkable ] &&
      omk_info "(read before the uninstall above runs: a real run plans root_$target after omarkable is off it)"
    omk_rmr_show plan "$OMK_RM_FILE" "$OMK_RM_SHA" "$OMK_RM_VERSION" --no-image
    if grep -q '^BLOCKED' "$OMK_TMP/rmr.out"; then
      omk_warn "the tablet would refuse this now (the BLOCKED lines above say why)"
    fi
    omk_info "[dry-run] a real run copies the image to $OMK_CW_WORK on the tablet (removed at the end)"
    omk_step "Reinstall root_$target"
    omk_info "[dry-run] a real run asks you to type REINSTALL root_$target, then runs reMarkable's installer"
    omk_step "Restart into root_$target"
    omk_info "[dry-run] a real run restarts; reMarkable's rm-apply-ota switches to root_$target, and this waits for it"
    return 0
  fi
  omk_keep_awake_cw on
  omk_info "copying the image to the tablet ($OMK_CW_WORK, removed at the end)"
  omk_cw_copy_now || omk_die "$OMK_E_DEVICE" "copying the image to the tablet failed (is /home full?). Nothing was installed."
  if ! omk_rmr_show plan "$OMK_RM_FILE" "$OMK_RM_SHA" "$OMK_RM_VERSION"; then
    omk_rmr cleanup >/dev/null 2>&1 || true
    omk_die "$OMK_E_DEVICE" "the tablet refused the plan (the BLOCKED lines above say why). Nothing was installed (the copied image was removed again)."
  fi
  plan_id=$(omk_rmr_value PLAN_ID)
  [ "$(sed -n 's/^target_slot=\([ab]\) .*/\1/p' "$OMK_TMP/rmr.out" | tail -n 1)" = "$target" ] ||
    omk_die "$OMK_E_DEVICE" "the tablet's plan targets another slot than root_$target; nothing was installed."
  omk_step "Reinstall root_$target"
  omk_say ""
  omk_say "reMarkable's installer now writes reMarkable $OMK_RM_VERSION to root_$target and that slot's bootloader copy,"
  omk_say "exactly as a reMarkable update does; then the tablet restarts into root_$target. Notebooks are not touched."
  phrase="REINSTALL root_$target"
  var=OMK_CONFIRM_REINSTALL_B
  [ "$target" = a ] && var=OMK_CONFIRM_REINSTALL_A
  if ! omk_typed "$phrase" "$var" "Type $phrase to continue:"; then
    omk_rmr cleanup >/dev/null 2>&1 || true
    omk_die "$OMK_E_DECLINED" "stopped: $phrase was not typed. Nothing was installed (the copied image was removed again)."
  fi
  if ! omk_rmr_show install "$OMK_RM_FILE" "$OMK_RM_SHA" "$OMK_RM_VERSION" --plan-id "$plan_id" --confirm "$phrase" ||
    ! grep -q '^OMK_RMR_INSTALLED' "$OMK_TMP/rmr.out"; then
    cp "$OMK_TMP/rmr.out" "$OMK_TMP/install.out"
    omk_rmr cleanup >/dev/null 2>&1 || true
    omk_die "$OMK_E_UNINSTALL" "reMarkable's installer did not finish (its message is above)." \
      "The tablet keeps running the slot it runs now and starts it again at the next restart." \
      "Run this again to retry; docs/recovery.md, section 13 explains the messages."
  fi
  omk_ok "root_$target holds reMarkable $OMK_RM_VERSION and is marked to start"
  omk_cw_restart "$target"
}

omk_keep_awake_cw() { omk_rmr awake "$1" >/dev/null 2>&1 || true; }

# omk_cw_service_pass SLOT: plan, phrase, the tablet's own updater asks reMarkable's update service,
# restart, check. The tablet's id and token stay on the tablet; only its own updater uses them.
omk_cw_service_pass() {
  local target=$1 phrase var plan_id rc
  omk_step "Plan: reMarkable's update on root_$target"
  if [ "$OMK_DRY_RUN" = 1 ]; then
    [ "$OMK_ST_OTHER_OS" = omarkable ] &&
      omk_info "(read before the uninstall above runs: a real run plans root_$target after omarkable is off it)"
    omk_rmr_show service-plan
    if grep -q '^BLOCKED' "$OMK_TMP/rmr.out"; then
      omk_warn "the tablet would refuse this now (the BLOCKED lines above say why)"
    fi
    omk_step "Reinstall root_$target"
    omk_info "[dry-run] a real run asks you to type REINSTALL root_$target, then has the tablet's own updater ask reMarkable's"
    omk_info "[dry-run] update service; when reMarkable offers nothing newer, nothing is written"
    omk_step "Restart into root_$target"
    omk_info "[dry-run] a real run restarts; reMarkable's rm-apply-ota switches to root_$target, and this waits for it"
    return 0
  fi
  omk_keep_awake_cw on
  if ! omk_rmr_show service-plan; then
    omk_die "$OMK_E_DEVICE" "the tablet refused the plan (the BLOCKED lines above say why). Nothing was installed."
  fi
  plan_id=$(omk_rmr_value PLAN_ID)
  [ "$(sed -n 's/^target_slot=\([ab]\) .*/\1/p' "$OMK_TMP/rmr.out" | tail -n 1)" = "$target" ] ||
    omk_die "$OMK_E_DEVICE" "the tablet's plan targets another slot than root_$target; nothing was installed."
  omk_step "Reinstall root_$target"
  omk_say ""
  omk_say "The tablet's own updater now asks reMarkable's update service for the release reMarkable offers it. When"
  omk_say "reMarkable offers one, its updater downloads it, checks it and writes it to root_$target and that slot's"
  omk_say "bootloader copy, exactly as a reMarkable update does (minutes, over Wi-Fi); then the tablet restarts into"
  omk_say "root_$target. Notebooks are not touched."
  phrase="REINSTALL root_$target"
  var=OMK_CONFIRM_REINSTALL_B
  [ "$target" = a ] && var=OMK_CONFIRM_REINSTALL_A
  if ! omk_typed "$phrase" "$var" "Type $phrase to continue:"; then
    omk_die "$OMK_E_DECLINED" "stopped: $phrase was not typed. Nothing was installed."
  fi
  omk_rmr_show service-update --plan-id "$plan_id" --confirm "$phrase" --offer-wait "$OMK_CW_OFFER_WAIT" --poll "$OMK_CW_POLL"
  rc=$?
  if [ "$rc" = 6 ] || grep -q '^OMK_RMR_NO_UPDATE' "$OMK_TMP/rmr.out"; then
    omk_rmr cleanup >/dev/null 2>&1 || true
    omk_keep_awake_cw off
    omk_die "$OMK_E_OSVERSION" "reMarkable's update service offers this tablet no release newer than ${OMK_ST_VERSION:-?} now; nothing was changed." \
      "root_$target keeps the reMarkable software it holds (${OMK_ST_OTHER_VERSION:-?}). To reinstall a release you have as a file" \
      "from reMarkable, run this again with --image FILE; docs/recovery.md, section 13 lists reMarkable's own ways."
  fi
  if [ "$rc" != 0 ] || ! grep -q '^OMK_RMR_INSTALLED' "$OMK_TMP/rmr.out"; then
    omk_rmr cleanup >/dev/null 2>&1 || true
    omk_die "$OMK_E_UNINSTALL" "reMarkable's updater did not finish (its message is above)." \
      "The tablet keeps running the slot it runs now and starts it again at the next restart." \
      "Run this again to retry; docs/recovery.md, section 13 explains the messages."
  fi
  OMK_RM_VERSION=$(sed -n 's/^OMK_RMR_INSTALLED .*version=\([0-9.]*\).*/\1/p' "$OMK_TMP/rmr.out" | tail -n 1)
  omk_ok "root_$target holds reMarkable $OMK_RM_VERSION from reMarkable's own update service and is marked to start"
  omk_cw_restart "$target"
}

# omk_cw_restart SLOT: restart, wait for the reMarkable software on SLOT (a new boot id), wait until
# reMarkable's own start check has run (swu_applied back to 0).
omk_cw_restart() {
  local target=$1 old_boot start now
  omk_step "Restart into root_$target"
  old_boot=$OMK_ST_BOOT_ID
  omk_rmr reboot >/dev/null 2>&1 || true
  omk_info "restarting; waiting up to $OMK_BOOT_WAIT_SECS seconds for the reMarkable software (reMarkable's rm-apply-ota switches to root_$target)"
  start=$(date +%s)
  sleep "$OMK_CW_POLL"
  while :; do
    if omk_alive stock; then
      omk_cw_status
      [ -n "$OMK_ST_BOOT_ID" ] && [ "$OMK_ST_BOOT_ID" != "$old_boot" ] && break
    elif [ "$OMK_SSH_STATE" = hostkey ]; then
      omk_die_hostkey
    fi
    now=$(date +%s)
    if [ $((now - start)) -ge "$OMK_BOOT_WAIT_SECS" ]; then
      omk_die "$OMK_E_FULL_BOOT" "the tablet did not answer after the restart." \
        "Wait a few minutes; if the screen stays dark, see docs/recovery.md, sections 5 and 9."
    fi
    sleep "$OMK_CW_POLL"
  done
  if [ "$OMK_ST_SLOT" != "$target" ]; then
    omk_die "$OMK_E_FULL_BOOT" "the tablet came back on root_$OMK_ST_SLOT, not root_$target: reMarkable's slot switch did not run at the restart, or root_$target did not start and the tablet fell back." \
      "The reMarkable software on root_$OMK_ST_SLOT works as before. docs/recovery.md, section 13 says what to try."
  fi
  if [ "$OMK_ST_VERSION" != "$OMK_RM_VERSION" ]; then
    omk_die "$OMK_E_FULL_BOOT" "root_$target runs release ${OMK_ST_VERSION:-?}, not $OMK_RM_VERSION."
  fi
  omk_ok "the tablet runs reMarkable $OMK_RM_VERSION from root_$target"
  # reMarkable's rm-sanity clears swu_applied about a minute after the start; a later step needs it.
  while [ "$OMK_ST_SWU_APPLIED" != 0 ]; do
    now=$(date +%s)
    if [ $((now - start)) -ge "$OMK_BOOT_WAIT_SECS" ]; then
      omk_warn "reMarkable's start check has not run yet (swu_applied=$OMK_ST_SWU_APPLIED); the next step may have to wait"
      break
    fi
    sleep $((OMK_CW_POLL * 2))
    omk_cw_status
  done
}

omk_cw_notebooks() {
  omk_step "Notebooks"
  if [ "$OMK_CW_WIPE" != 1 ]; then
    omk_ok "kept: ${OMK_ST_NOTEBOOKS:-?} notebooks and documents stay on the tablet (--wipe-notebooks deletes them)"
    return 0
  fi
  if ! omk_rmr_show notebooks-plan; then
    if [ "$OMK_DRY_RUN" = 1 ]; then
      omk_warn "a real run would refuse the notebook wipe now (above)"
      return 0
    fi
    omk_die "$OMK_E_DEVICE" "the notebook wipe is refused (above). The reMarkable software is installed; only the notebooks stay."
  fi
  local plan_id
  plan_id=$(omk_rmr_value PLAN_ID)
  if [ "$OMK_DRY_RUN" = 1 ]; then
    omk_info "[dry-run] a real run asks you to type WIPE NOTEBOOKS, then deletes them"
    return 0
  fi
  omk_say ""
  omk_say "This deletes every notebook, PDF and ebook on the tablet. It cannot be undone."
  if ! omk_typed "WIPE NOTEBOOKS" OMK_CONFIRM_WIPE_NOTEBOOKS "Type WIPE NOTEBOOKS to delete them, or press Enter to keep them:"; then
    omk_ok "kept: the notebooks stay on the tablet"
    return 0
  fi
  if omk_rmr_show notebooks-wipe --plan-id "$plan_id" --confirm "WIPE NOTEBOOKS" && grep -q '^OMK_RMR_NOTEBOOKS_WIPED' "$OMK_TMP/rmr.out"; then
    omk_ok "the notebooks are deleted"
  else
    omk_die "$OMK_E_UNINSTALL" "deleting the notebooks failed (above)."
  fi
}

# The reMarkable's automatic updates: back to the value recorded before omarkable switched them
# off (the uninstaller normally did this already; recorded "absent" means the factory default, on).
omk_cw_auto_update() {
  omk_step "The reMarkable's automatic updates"
  if [ "$OMK_DRY_RUN" = 1 ]; then
    if [ -n "$OMK_CW_AU_REC" ]; then
      omk_info "[dry-run] would make sure AutoUpdate is back to $OMK_CW_AU_REC (recorded when omarkable switched it off)"
    else
      omk_info "AutoUpdate=${OMK_ST_AU:-absent} (nothing recorded by omarkable; left as it is)"
    fi
    return 0
  fi
  omk_cw_status
  if [ -n "$OMK_CW_AU_REC" ] && [ "$OMK_ST_AU" != "$OMK_CW_AU_REC" ]; then
    if omk_rmr auto-update-restore "$OMK_CW_AU_REC" && grep -q "^auto_update=$OMK_CW_AU_REC\$" "$OMK_TMP/rmr.out"; then
      omk_ok "AutoUpdate back to $OMK_CW_AU_REC, as recorded before omarkable switched it off"
    else
      omk_warn "could not put AutoUpdate back to $OMK_CW_AU_REC; set it in the reMarkable's Settings > General > Software"
    fi
  elif [ -n "$OMK_CW_AU_REC" ]; then
    omk_ok "AutoUpdate=$OMK_ST_AU, as recorded before omarkable switched it off"
  else
    omk_ok "AutoUpdate=$OMK_ST_AU (omarkable recorded no other value; left as it is)"
  fi
}

omk_main() {
  omk_parse_args "$@"
  OMK_TMP=$(mktemp -d "${TMPDIR:-/tmp}/omarkable-cw.XXXXXX") || {
    echo "error: cannot create a temporary folder" >&2
    exit "$OMK_E_GENERIC"
  }
  trap omk_cleanup EXIT
  trap omk_interrupted INT TERM
  OMK_STEP_TOTAL=12
  [ "$OMK_CW_BOTH" = 1 ] && OMK_STEP_TOTAL=$((OMK_STEP_TOTAL + 3))
  omk_say "reMarkable clean wipe: reMarkable's own software back on the tablet"
  omk_say "omarkable comes with no warranty. Back up your notebooks first. Read docs/disclaimer.md."
  [ "$OMK_DRY_RUN" = 1 ] && omk_say "DRY RUN: nothing will be changed on this computer or on the tablet."

  omk_step "Checking this computer"
  omk_check_host_tools
  omk_step "Connecting to the tablet"
  omk_ssh_setup
  omk_wait_for_tablet
  omk_step "Checking the SSH key"
  omk_ensure_ssh_key
  if [ "$OMK_KEY_READY" != 1 ]; then
    omk_say ""
    omk_say "Dry run finished (without key login the rest needs the tablet)."
    exit "$OMK_E_OK"
  fi

  omk_cw_remove_omarkable
  omk_cw_read_tablet
  if [ -n "$OMK_CW_IMAGE" ]; then omk_cw_image_file; else omk_cw_service_source; fi
  omk_cw_auto_update
  if [ -n "$OMK_CW_IMAGE" ]; then omk_cw_pass "$OMK_ST_OTHER"; else omk_cw_service_pass "$OMK_ST_OTHER"; fi
  if [ "$OMK_CW_BOTH" = 1 ]; then
    if [ "$OMK_DRY_RUN" = 1 ]; then
      omk_step "Plan: reMarkable $OMK_RM_VERSION on root_$OMK_ST_SLOT (--both)"
      omk_info "[dry-run] after the restart a real run plans the other slot the same way, asks you to type REINSTALL root_$OMK_ST_SLOT,"
      omk_info "[dry-run] runs reMarkable's installer again and restarts into root_$OMK_ST_SLOT"
      omk_step "Reinstall root_$OMK_ST_SLOT"
      omk_step "Restart into root_$OMK_ST_SLOT"
    else
      omk_cw_pass "$OMK_ST_OTHER"
    fi
  fi
  omk_cw_notebooks
  if [ "$OMK_DRY_RUN" = 1 ]; then
    omk_say ""
    omk_say "Dry run finished. Nothing was changed."
    exit "$OMK_E_OK"
  fi
  omk_step "Checking the result"
  omk_rmr cleanup >/dev/null 2>&1 || omk_warn "could not remove $OMK_CW_WORK on the tablet (remove it by hand)"
  omk_keep_awake_cw off
  omk_cw_status
  omk_cw_slots_line
  omk_info "reMarkable automatic updates: AutoUpdate=${OMK_ST_AU:-absent}"
  omk_say ""
  if [ "$OMK_CW_BOTH" = 1 ]; then
    omk_say "Done: both slots hold reMarkable $OMK_RM_VERSION, written by reMarkable's own installer. The tablet runs root_$OMK_ST_SLOT."
  elif [ -n "$OMK_CW_IMAGE" ]; then
    omk_say "Done: root_$OMK_ST_SLOT holds reMarkable $OMK_RM_VERSION, written by reMarkable's own installer, and the tablet runs it."
    omk_say "root_$OMK_ST_OTHER keeps reMarkable ${OMK_ST_OTHER_VERSION:-?} as the fallback (--both rewrites it too)."
  else
    omk_say "Done: root_$OMK_ST_SLOT holds reMarkable $OMK_RM_VERSION from reMarkable's own update service, written by the tablet's own updater, and the tablet runs it."
    omk_say "root_$OMK_ST_OTHER keeps reMarkable ${OMK_ST_OTHER_VERSION:-?} as the fallback, as after every reMarkable update."
  fi
  omk_say "Your SSH key stays in /home/root/.ssh/authorized_keys and Developer Mode stays on (docs/recovery.md, section 13)."
  exit "$OMK_E_OK"
}

omk_main "$@"

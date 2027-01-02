#!/usr/bin/env bash
# omarkable uninstaller: takes omarkable off a reMarkable Paper Pro over USB-C and leaves the stock
# reMarkable OS as it was. Runs on macOS (bash 3.2, BSD tools) and Linux (bash 4+, GNU tools).
# Usage and exit codes: ./uninstall-omarchy.sh --help (details in docs/install.md and docs/recovery.md).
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
# shellcheck source=host/device.sh
. "$OMK_REPO/host/device.sh" || omk_missing_lib device.sh
# shellcheck source=host/download.sh
. "$OMK_REPO/host/download.sh" || omk_missing_lib download.sh
# shellcheck source=host/payload.sh
. "$OMK_REPO/host/payload.sh" || omk_missing_lib payload.sh
# shellcheck source=host/full.sh
. "$OMK_REPO/host/full.sh" || omk_missing_lib full.sh

OMK_MODE=
OMK_TMP=
OMK_UN_LIGHT=0
OMK_UN_FULL=0
OMK_UN_HAD_HOME=0
OMK_UN_FROM=

usage() {
  cat <<'EOF'
Usage: ./uninstall-omarchy.sh --light | --full | --all [OPTIONS]

Takes omarkable off a reMarkable Paper Pro connected with a USB-C cable. Every step that removes or
rewrites something asks you to type a word first; --yes never answers those.

Modes:
  --light        remove light mode: /home/root/omarkable on the reMarkable side (refused while a
                 light-mode session runs). Full mode's backup and state stay there when full mode
                 is installed, because --full needs them.
  --full         leave full mode for good. If the tablet runs full mode, it first restarts into the
                 reMarkable OS (type reMarkable). Then, on the reMarkable side: the spare slot
                 gets the reMarkable OS back (from a backup of it, when one holds the reMarkable
                 OS, else a copy of the running reMarkable slot), checked;
                 the reMarkable's automatic updates go back to the value they had; full mode's
                 files (/home/root/omarkable/full) are removed (type RESTORE and the slot the plan names).
  --all          --full, then --light (type REMOVE): nothing of omarkable is left on the tablet.

Options:
  -n, --dry-run  show every step; change nothing here or on the tablet
  -y, --yes      accepted for symmetry with the installer; answers none of the typed questions
  --host HOST    the tablet's address (default 10.11.99.1, the USB-C cable)
  --key FILE     SSH key to use (default ~/.ssh/omarkable_ed25519)
  --wait SECONDS how long to wait for the tablet (default 180) and for a restart (default 420)
  --from running|backup
                 with --full or --all: where the spare slot's reMarkable OS comes from. running:
                 a copy of the reMarkable slot that runs now (always possible); backup: a backup
                 that holds the reMarkable OS, the one of the spare slot's bootloader release,
                 else the newest (refused when none does). Default: that backup when there is
                 one, else running; a backup holding omarkable is never used.
  -v, --verbose  print more detail
  -h, --help     show this help

Full mode's own files on the reMarkable's data partition (/home/omarkable: its home with the
reMarkable sync's mirror and pairing, the browser profile, downloads) are kept unless you type
REMOVE DATA when --full or --all asks; Enter keeps them. A later run asks again.

For scripts and tests without a terminal, the typed answers can come from the environment:
  OMK_CONFIRM_REMARKABLE=reMarkable  OMK_CONFIRM_RESTORE="RESTORE root_b"  OMK_CONFIRM_REMOVE=REMOVE
  OMK_CONFIRM_REMOVE_DATA="REMOVE DATA"

Safe to run again: what is already gone is skipped. Your SSH key stays in the tablet's
/home/root/.ssh/authorized_keys (delete its line ending in "omarkable" by hand if you want).

Exit codes:
  0  done (or nothing to remove)       13  you did not type the word (nothing changed)
  2  wrong command-line option         15  uninstall failed or was partial (rerun to finish)
  3  a tool is missing here            17  the tablet did not come back after a restart
  4  tablet not reachable              18  --light while the tablet runs full mode
  5  SSH login or key problem          19  the SSH key file is not on this computer
  6  not a reMarkable Paper Pro       130  interrupted (Ctrl-C)
EOF
}

omk_usage_error() {
  printf 'error: %s\n' "$1" >&2
  printf 'Run ./uninstall-omarchy.sh --help for the options.\n' >&2
  exit "$OMK_E_USAGE"
}

omk_set_mode() {
  if [ -n "$OMK_MODE" ] && [ "$OMK_MODE" != "$1" ]; then
    omk_usage_error "choose only one of --light, --full, --all"
  fi
  OMK_MODE=$1
}

omk_parse_args() {
  local v
  while [ $# -gt 0 ]; do
    case $1 in
      --light) omk_set_mode light ;;
      --full) omk_set_mode full ;;
      --all) omk_set_mode all ;;
      -n | --dry-run) OMK_DRY_RUN=1 ;;
      -y | --yes) OMK_YES=1 ;;
      -v | --verbose) OMK_VERBOSE=1 ;;
      -h | --help)
        usage
        exit 0
        ;;
      --from | --from=*)
        if [ "$1" = --from ]; then
          [ $# -ge 2 ] || omk_usage_error "$1 needs a value"
          OMK_UN_FROM=$2
          shift
        else
          OMK_UN_FROM=${1#*=}
        fi
        [ -n "$OMK_UN_FROM" ] || omk_usage_error "--from needs a value: running or backup"
        ;;
      --host | --key | --wait)
        [ $# -ge 2 ] || omk_usage_error "$1 needs a value"
        omk_set_value "$1" "$2"
        shift
        ;;
      --host=* | --key=* | --wait=*)
        v=${1#*=}
        omk_set_value "${1%%=*}" "$v"
        ;;
      *) omk_usage_error "unknown option: $1" ;;
    esac
    shift
  done
  [ -n "$OMK_MODE" ] || omk_usage_error "choose what to remove: --light, --full or --all"
  case $OMK_MODE in
    light) OMK_UN_LIGHT=1 ;;
    full) OMK_UN_FULL=1 ;;
    all) OMK_UN_LIGHT=1 OMK_UN_FULL=1 ;;
  esac
  case $OMK_UN_FROM in
    '' | running | backup) ;;
    *) omk_usage_error "--from takes running or backup" ;;
  esac
  [ -z "$OMK_UN_FROM" ] || [ "$OMK_UN_FULL" = 1 ] || omk_usage_error "--from goes with --full or --all"
}

omk_set_value() {
  case $1 in
    --host)
      case $2 in
        '' | -* | *[!A-Za-z0-9.:%_-]*) omk_usage_error "--host needs a host name or IP address" ;;
      esac
      OMK_HOST=$2
      ;;
    --key)
      case $2 in
        '' | -*) omk_usage_error "--key needs a file name" ;;
      esac
      case $2 in
        /*) OMK_KEY=$2 ;;
        *) OMK_KEY=$PWD/$2 ;;
      esac
      ;;
    --wait)
      case $2 in
        '' | *[!0-9]*) omk_usage_error "--wait needs a number of seconds" ;;
      esac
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
  printf '\n\nInterrupted. Run the uninstaller again to finish; every step checks what is already done.\n' >&2
  exit "$OMK_E_INTERRUPTED"
}

omk_check_host_tools() {
  local t missing=""
  for t in ssh ssh-keygen tar awk sed grep find sort cut tr wc head tail cat cp mv rm mkdir chmod date dirname mktemp sleep; do
    omk_have "$t" || missing="$missing $t"
  done
  omk_have sha256sum || omk_have shasum || missing="$missing sha256sum-or-shasum"
  if [ -n "$missing" ]; then
    omk_die "$OMK_E_HOSTDEPS" "this computer is missing:$missing"
  fi
  local need list="device/uninstall-light.sh host/remote/probe.sh"
  [ "$OMK_UN_FULL" = 1 ] && list="$list full/install-full.sh"
  for need in $list; do
    [ -f "$OMK_REPO/$need" ] || omk_die "$OMK_E_PAYLOAD" "this copy of omarkable has no $need." "Update your copy (git pull) and rerun."
  done
  omk_ok "ssh and the basic tools are here; this copy has the uninstallers"
}

# omk_un_back_to_remarkable: the tablet runs full mode; restart it into the reMarkable OS.
omk_un_back_to_remarkable() {
  omk_step "Back to the reMarkable OS"
  if [ "$OMK_UN_FULL" != 1 ]; then
    omk_die "$OMK_E_OTHER_SYSTEM" "the tablet runs omarkable full mode; light mode lives on the reMarkable side." \
      "Use --full or --all (they restart into the reMarkable OS first), or go back by hand:" \
      "Reboot into reMarkable in omarkable's power menu, then run --light again."
  fi
  omk_info "The tablet runs omarkable full mode. It restarts into the reMarkable OS (the other slot) first;"
  omk_info "omarkable stays on its slot until the next step puts the reMarkable OS back there."
  if [ "$OMK_DRY_RUN" = 1 ]; then
    omk_info "[dry-run] would run on the tablet: omarkable-reboot-to-remarkable --yes, then wait for the reMarkable OS"
    omk_info "[dry-run] the rest of the plan is read from the reMarkable side; run --dry-run again from there to see it"
    omk_say ""
    omk_say "Dry run finished. Nothing was changed."
    exit "$OMK_E_OK"
  fi
  if ! omk_typed reMarkable OMK_CONFIRM_REMARKABLE "Type reMarkable to restart into the reMarkable OS:"; then
    omk_die "$OMK_E_DECLINED" "stopped: reMarkable was not typed. Nothing was changed."
  fi
  omk_ssh_target full
  omk_info "running on the tablet: /usr/bin/omarkable-reboot-to-remarkable --yes"
  omk_ssh_key -T '/usr/bin/omarkable-reboot-to-remarkable --yes' </dev/null >"$OMK_TMP/back.out" 2>&1
  # Only its "Next start" line: its notice about the reMarkable's automatic updates is for leaving
  # omarkable for a while; this uninstall puts AutoUpdate back as it was (the full output on failure
  # or with --verbose).
  if [ "$OMK_VERBOSE" = 1 ] || ! grep -q 'next start: root_' "$OMK_TMP/back.out"; then
    sed 's/^/    /' "$OMK_TMP/back.out"
  else
    grep '^Next start:' "$OMK_TMP/back.out" | sed 's/^/    /'
  fi
  if ! grep -q 'next start: root_' "$OMK_TMP/back.out"; then
    omk_die "$OMK_E_UNINSTALL" "full mode did not switch to the reMarkable OS (its message is above)." \
      "Nothing was changed. On the tablet, Reboot into reMarkable in the power menu does the same."
  fi
  omk_info "waiting up to $OMK_BOOT_WAIT_SECS seconds for the reMarkable OS"
  if ! omk_wait_for_system stock "$OMK_BOOT_WAIT_SECS"; then
    omk_die "$OMK_E_FULL_BOOT" "the reMarkable OS did not answer after the restart." \
      "Wait a minute and run this again; if the tablet stays dark, see docs/recovery.md."
  fi
  omk_ok "the tablet runs the reMarkable OS again"
}

# omk_un_full_dry_plan: the dry run when the tablet lacks this copy's files (they are copied only by a real
# run): this copy's full/ goes to a temporary folder in the tablet's memory (/tmp), its uninstall plan runs
# there (no --execute: read-only, as in a dry run with the files current) and the folder is removed. Before,
# the dry run showed no plan and named RESTORE root_b whatever the real run would ask (freshuser2 F2).
# Returns 90 when the copy could not be made, else the plan's exit code.
omk_un_full_dry_plan() {
  local tmp="/tmp/omk-dry-run-$$" rc=0 keep=$OMK_FULL_SCRIPT
  omk_info "[dry-run] Running this copy's uninstall plan in read-only mode from a temporary folder in the tablet's memory ($tmp). The folder is removed afterward."
  omk_tar_flags
  (cd "$OMK_REPO" && COPYFILE_DISABLE=1 tar "${OMK_TAR_FLAGS[@]}" -cf - full) |
    omk_ssh_key -T "rm -rf $tmp && mkdir -m 700 $tmp && tar -xf - -C $tmp" >"$OMK_TMP/dryplan.err" 2>&1 || rc=90
  if [ "$rc" = 0 ]; then
    OMK_FULL_SCRIPT=$tmp/full/install-full.sh
    omk_full_run uninstall "$@" || rc=$?
    OMK_FULL_SCRIPT=$keep
  fi
  omk_ssh_key -T "rm -rf $tmp" </dev/null >/dev/null 2>&1 || true
  return "$rc"
}

# omk_un_full: on the reMarkable side, run install-full.sh uninstall (plan, typed phrase, execute).
omk_un_full() {
  omk_step "Full mode: the reMarkable OS back on its spare slot"
  # The uninstaller is install-full.sh from this copy: push the payload when the tablet's differs.
  omk_payload_dirs full
  omk_push_payload
  local from_args=() prc=0
  [ -n "$OMK_UN_FROM" ] && from_args=(--from "$OMK_UN_FROM")
  if [ "$OMK_DRY_RUN" = 1 ] && [ "$OMK_PAYLOAD_CURRENT" != 1 ]; then
    omk_un_full_dry_plan ${from_args[@]+"${from_args[@]}"} || prc=$?
    if [ "$prc" = 90 ]; then
      omk_info "[dry-run] Could not read the uninstall plan. A real run shows the plan here, then asks you to type RESTORE and the slot named in the plan."
      return 0
    fi
  else
    omk_full_run uninstall ${from_args[@]+"${from_args[@]}"} || prc=$?
  fi
  if [ "$prc" != 0 ]; then
    omk_die "$OMK_E_UNINSTALL" "the tablet refused the full-mode uninstall (the BLOCKED lines above say why). Nothing was changed."
  fi
  if grep -q '^NOTHING_TO_DO:' "$OMK_TMP/full.out"; then
    omk_ok "full mode is not installed (its slot holds the reMarkable OS, no full-mode files)"
    [ "$OMK_DRY_RUN" = 1 ] || omk_do "forget full mode's SSH identity in ~/.ssh/omarkable_known_hosts" omk_unpin_full_key_now || true
    omk_un_storage
    return 0
  fi
  local plan_id slot
  plan_id=$(omk_full_value PLAN_ID)
  slot=$(omk_full_slot)
  case $slot in a | b) ;; *) omk_die "$OMK_E_UNINSTALL" "the plan names no target slot; nothing was changed." ;; esac
  if [ "$OMK_DRY_RUN" = 1 ]; then
    omk_info "[dry-run] a real run asks you to type RESTORE root_$slot here, then performs the plan above"
    return 0
  fi
  omk_say ""
  omk_say "The plan above puts the reMarkable OS back on root_$slot and removes full mode's files."
  omk_say "omarkable full mode is gone after this (reinstall with ./install-omarchy-full.sh)."
  if ! omk_typed "RESTORE root_$slot" OMK_CONFIRM_RESTORE "Type RESTORE root_$slot to continue:"; then
    omk_die "$OMK_E_DECLINED" "stopped: RESTORE root_$slot was not typed. Nothing was changed."
  fi
  omk_keep_awake on
  omk_full_run uninstall ${from_args[@]+"${from_args[@]}"} --execute --plan-id "$plan_id" --confirm "RESTORE root_$slot" || true
  omk_keep_awake off
  if ! grep -q '^OMK_FULL_UNINSTALLED' "$OMK_TMP/full.out"; then
    omk_die "$OMK_E_UNINSTALL" "the full-mode uninstall did not finish (the message is above)." \
      "The reMarkable OS keeps running and its boot selection was not touched; full mode's backup is kept." \
      "Run this again to finish; docs/recovery.md explains each message."
  fi
  omk_do "forget full mode's SSH identity in ~/.ssh/omarkable_known_hosts" omk_unpin_full_key_now ||
    omk_warn "could not update $(omk_tilde "$OMK_KNOWN_HOSTS")"
  omk_ok "root_$slot holds the reMarkable OS again; full mode's files are removed"
  omk_un_storage
}

# omk_un_storage: full mode's own files on the data partition (/home/omarkable, docs/storage.md):
# kept unless the user types REMOVE DATA (--yes never does; Enter keeps them).
OMK_UN_DATA_KEPT=
omk_un_storage() {
  local plan_id
  omk_full_run storage remove >/dev/null 2>&1 || { omk_warn "could not check /home/omarkable on the tablet"; return 0; }
  grep -q '^NOTHING_TO_DO:' "$OMK_TMP/full.out" && return 0
  plan_id=$(omk_full_value PLAN_ID)
  [ -n "$plan_id" ] || return 0
  omk_say ""
  omk_say "Full mode's own files stay on the tablet in /home/omarkable (its home: the reMarkable sync's mirror and pairing,"
  omk_say "the browser profile, downloads; $(sed -n 's/^data_dir_content: //p' "$OMK_TMP/full.out")). They are kept unless you remove them now."
  if [ "$OMK_DRY_RUN" = 1 ]; then omk_info "[dry-run] a real run asks whether to keep /home/omarkable (the default) or remove it"; return 0; fi
  if omk_typed "REMOVE DATA" OMK_CONFIRM_REMOVE_DATA "Type REMOVE DATA to delete them, or press Enter to keep them:"; then
    if omk_full_run storage remove --execute --plan-id "$plan_id" --confirm "REMOVE DATA" && grep -q '^OMK_STORAGE_REMOVED' "$OMK_TMP/full.out"; then
      omk_ok "/home/omarkable is removed"
    else
      omk_warn "/home/omarkable could not be removed (the message is above); it stays"
      OMK_UN_DATA_KEPT=1
    fi
  else
    # The reMarkable-side install-full.sh is gone after --all (or --full without light mode), so the
    # hint names this computer's command, which pushes it again and asks REMOVE DATA (freshuser L1).
    omk_ok "kept: /home/omarkable on the tablet (remove it later with: ./uninstall-omarchy.sh --full, then type REMOVE DATA)"
    OMK_UN_DATA_KEPT=1
  fi
}

# omk_un_light: remove /home/root/omarkable (light mode; with --all also what is left of full mode).
omk_un_light() {
  omk_step "Light mode: removing /home/root/omarkable"
  omk_run_probe
  if [ "$OMK_DEV_DIR" != 1 ]; then
    omk_ok "omarkable is not on the reMarkable side (no $OMK_DEV_HOME); nothing to remove"
    return 0
  fi
  if [ "$OMK_UN_HAD_HOME" != 1 ] && [ "$OMK_DRY_RUN" != 1 ]; then
    # $OMK_DEV_HOME holds only the files this run copied for the full-mode step: no question.
    omk_run_device_script device/uninstall-light.sh OMK_UNINSTALL_ALL=1 >/dev/null ||
      omk_die "$OMK_E_UNINSTALL" "could not remove the files this run copied to $OMK_DEV_HOME."
    omk_ok "nothing to remove (only the files this run copied were there; removed them)"
    return 0
  fi
  if [ "$OMK_DEV_SESSION" = 1 ]; then
    omk_die "$OMK_E_UNINSTALL" "a light-mode session is running on the tablet." \
      "End it first: ssh root@$OMK_HOST $OMK_DEV_HOME/bin/omarkable stop   (or restart the tablet), then run this again."
  fi
  # The same payload as the full-mode step when there was one (no second copy).
  if [ "$OMK_UN_FULL" = 1 ]; then omk_payload_dirs full; else omk_payload_dirs light; fi
  omk_push_payload
  local extra=
  [ "$OMK_MODE" = all ] && extra=OMK_UNINSTALL_ALL=1
  if [ "$OMK_DRY_RUN" != 1 ]; then
    if [ "$OMK_MODE" = all ]; then
      omk_say "This removes everything in $OMK_DEV_HOME from the tablet."
    else
      omk_say "This removes light mode from $OMK_DEV_HOME (full mode's backup and state stay if full mode is installed)."
    fi
    if ! omk_typed REMOVE OMK_CONFIRM_REMOVE "Type REMOVE to continue:"; then
      omk_die "$OMK_E_DECLINED" "stopped: REMOVE was not typed. Nothing was removed."
    fi
  fi
  if ! omk_run_device_script device/uninstall-light.sh "$extra"; then
    omk_die "$OMK_E_UNINSTALL" "the light-mode uninstaller on the tablet reported a failure; omarkable may be only partly removed." \
      "Its message is above. The stock reMarkable OS is not affected; rerun to finish."
  fi
  [ "$OMK_DRY_RUN" = 1 ] || omk_ok "light mode removed"
}

# omk_un_result: read the tablet again and say what is left.
omk_un_result() {
  omk_step "Checking the result"
  omk_run_probe
  local au=${OMK_DEV_AUTO_UPDATE:-absent (factory default: on)} partial=0
  omk_info "reMarkable OS: $OMK_DEV_OS_NAME ($OMK_DEV_OS)"
  omk_info "reMarkable automatic updates: AutoUpdate=$au"
  if [ "$OMK_DEV_DIR" = 1 ]; then
    omk_info "$OMK_DEV_HOME: still there$( [ "$OMK_DEV_FULL_DIR" = 1 ] && echo " (with full-mode files)")"
    [ "$OMK_MODE" = all ] && partial=1
    [ "$OMK_UN_FULL" = 1 ] && [ "$OMK_DEV_FULL_DIR" = 1 ] && partial=1
    [ "$OMK_UN_LIGHT" = 1 ] && [ "$OMK_DEV_ROOT" = 1 ] && partial=1
  else
    omk_info "$OMK_DEV_HOME: gone"
  fi
  if [ "$partial" = 1 ]; then
    omk_die "$OMK_E_UNINSTALL" "omarkable is only partly removed (see above); run the uninstaller again to finish."
  fi
}

omk_main() {
  omk_parse_args "$@"
  OMK_TMP=$(mktemp -d "${TMPDIR:-/tmp}/omarkable.XXXXXX") || {
    echo "error: cannot create a temporary folder" >&2
    exit "$OMK_E_GENERIC"
  }
  trap omk_cleanup EXIT
  trap omk_interrupted INT TERM
  # --full and --all count the way back to the reMarkable OS as a step from the start (it is
  # skipped when the tablet already runs it), so the count never changes on the way.
  OMK_STEP_TOTAL=4
  [ "$OMK_UN_FULL" = 1 ] && OMK_STEP_TOTAL=$((OMK_STEP_TOTAL + 2))
  [ "$OMK_UN_LIGHT" = 1 ] && OMK_STEP_TOTAL=$((OMK_STEP_TOTAL + 1))
  omk_say "omarkable uninstaller: $OMK_MODE"
  if [ "$OMK_DRY_RUN" = 1 ]; then
    omk_say "DRY RUN: nothing will be changed on this computer or on the tablet."
  fi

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
  if [ "$OMK_TABLET_OS" = full ]; then
    omk_un_back_to_remarkable
  elif [ "$OMK_UN_FULL" = 1 ]; then
    omk_step "Back to the reMarkable OS"
    omk_ok "the tablet already runs the reMarkable OS"
  fi
  omk_run_probe
  omk_check_model
  OMK_UN_HAD_HOME=$OMK_DEV_DIR

  [ "$OMK_UN_FULL" = 1 ] && omk_un_full
  [ "$OMK_UN_LIGHT" = 1 ] && omk_un_light
  if [ "$OMK_UN_FULL" = 1 ] && [ "$OMK_UN_LIGHT" != 1 ] && [ "$OMK_DRY_RUN" != 1 ]; then
    # --full alone: when light mode is not installed, only the payload this run copied is left.
    omk_run_probe
    if [ "$OMK_DEV_DIR" = 1 ] && [ "$OMK_DEV_ROOT" != 1 ] && [ "$OMK_DEV_FULL_DIR" != 1 ]; then
      omk_run_device_script device/uninstall-light.sh OMK_UNINSTALL_ALL=1 >/dev/null ||
        omk_warn "could not remove the leftover $OMK_DEV_HOME"
    fi
  fi
  if [ "$OMK_DRY_RUN" = 1 ]; then
    omk_ssh_alias_remove "$OMK_MODE"
    omk_say ""
    omk_say "Dry run finished. Nothing was changed."
    exit "$OMK_E_OK"
  fi
  omk_un_result
  if [ "$OMK_MODE" = all ]; then
    omk_do "remove $(omk_tilde "$(omk_host_state_file)")" rm -f "$(omk_host_state_file)" || true
  fi
  # The `ssh omarkable` block in ~/.ssh/config goes with the mode it reaches (host/ssh.sh).
  omk_ssh_alias_remove "$OMK_MODE"
  omk_say ""
  case $OMK_MODE in
    light) omk_say "omarkable light mode is removed. The reMarkable OS was not changed." ;;
    full) omk_say "omarkable full mode is removed: the reMarkable OS is on both slots, AutoUpdate is back as it was." ;;
    all) omk_say "omarkable is removed from the tablet: the reMarkable OS is on both slots, AutoUpdate is back as it was, $OMK_DEV_HOME is gone." ;;
  esac
  [ -n "$OMK_UN_DATA_KEPT" ] && omk_say "Full mode's own files were kept on the tablet in /home/omarkable (./uninstall-omarchy.sh --full asks again; type REMOVE DATA there to delete them)."
  omk_say "Your SSH key stays in /home/root/.ssh/authorized_keys; this computer keeps $(omk_tilde "$OMK_KEY") and the"
  omk_say "reMarkable's pinned identity in ~/.ssh/omarkable_known_hosts (docs/recovery.md, section 2)."
  exit "$OMK_E_OK"
}

omk_main "$@"

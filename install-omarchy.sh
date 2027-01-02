#!/usr/bin/env bash
# omarkable host installer: puts the omarkable desktop on a reMarkable Paper Pro over USB-C.
# Runs on macOS (bash 3.2, BSD tools) and Linux (bash 4+, GNU tools). Needs ssh, curl, tar, coreutils.
# Usage and exit codes: ./install-omarchy.sh --help (details in docs/install.md).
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
# shellcheck source=host/image.sh
. "$OMK_REPO/host/image.sh" || omk_missing_lib image.sh
# shellcheck source=host/full.sh
. "$OMK_REPO/host/full.sh" || omk_missing_lib full.sh
# shellcheck source=host/keys.sh
. "$OMK_REPO/host/keys.sh" || omk_missing_lib keys.sh

OMK_MODE=
OMK_TMP=
OMK_KERNEL_GIVEN=0
OMK_METHOD_GIVEN=0
OMK_ADD_KEY_FILE=

usage() {
  cat <<'EOF'
Usage: ./install-omarchy.sh [MODE] [OPTIONS]

Installs omarkable on a reMarkable Paper Pro connected to this computer with a USB-C cable.
The tablet must be in Developer Mode. Without a MODE you are asked (light is the default).

Modes:
  --light              install beside the stock reMarkable OS; a reboot returns to it
  --full               install on the tablet's spare A/B system slot (installs light mode first
                       when needed); asks you to type FULL before a slot is written
  --uninstall          the same as ./uninstall-omarchy.sh --light (see ./uninstall-omarchy.sh --help)
  --download-only      only download and verify the Arch Linux ARM root tarball (no tablet needed)
  --add-key [FILE]     add your own SSH public key FILE (or, without FILE, offer the keys found in
                       ~/.ssh and ssh-agent, each only on a y) to root's logins on the tablet
  --update             send this copy's version to an installed tablet and install it there with the
                       tablet's own updater (tools/push-update.sh: finds the tablet over the cable,
                       the remembered Wi-Fi address or mDNS; --host, --key, --dry-run, --yes apply)

Options:
  --method image|tablet
                       full mode only: image downloads the latest signed base image for this tablet's
                       reMarkable OS from the image mirrors (host/image-mirrors.conf) and adds only
                       the tablet's own pieces on the tablet (the default when a mirror offers one);
                       tablet builds the system on the tablet from light mode's (the default
                       offline, or when no mirror is configured). Both show their estimated times
  --kernel stock|omarkable
                       full mode only: the kernel it starts. omarkable (the default) is omarkable's
                       kernel (full/kernel-pin.env), downloaded once from its GitHub release over
                       https, or from OMK_KERNEL_DIR; a start that fails falls back to the reMarkable
                       OS. stock is reMarkable's own kernel, byte for byte
  --bootloader-align yes|no|ask
                       full mode only: when full mode's bootloader differs from the reMarkable OS's
                       (after a reMarkable update), copy the reMarkable OS's own into full mode, so
                       your reMarkable passcode opens your files there (docs/bootloader-align.md).
                       ask (the default) asks once, default yes; a run with --yes copies only with
                       yes. Only a bootloader omarkable lists byte for byte (full/lib/imx-boot.sha256)
                       is copied. no is remembered on the tablet for later switches
  -n, --dry-run        show what would happen; change nothing here or on the tablet
                       (read-only checks of the tablet still run when key login works)
  -y, --yes            answer yes to confirmations (never to the typed ones: FULL, OFF/KEEP); leaves
                       ~/.ssh/config alone unless --ssh-alias is given too
  --ssh-alias          add "ssh omarkable" (a marked Host block at the top of ~/.ssh/config: the cable's
                       address, root, the tablet key and its pinned identity) without asking; without it
                       an install asks (default yes). With --add-key: for the system the tablet
                       runs now, without a reinstall. The uninstaller removes the block
  --host HOST          the tablet's address (default 10.11.99.1, the USB-C cable)
  --key FILE           SSH key to use (default ~/.ssh/omarkable_ed25519, created if missing). Keep it:
                       it is how you get root on the tablet, e.g. to reset a forgotten PIN
  --wait SECONDS       how long to wait for the tablet to appear (default 180; 0 = check once), and
                       in full mode for the restart (default 420)
  --allow-untested-os  answer yes to the untested reMarkable OS question (Enter or --yes do too)
  -v, --verbose        print more detail
  -h, --help           show this help

For scripts and tests without a terminal, the typed answers can come from the environment:
  OMK_CONFIRM_FULL=FULL  OMK_AUTO_UPDATE=off|keep   (never set them for someone else's tablet)
  OMK_BOOTLOADER_ALIGN=yes|no|ask   the same as --bootloader-align
  OMK_KERNEL_DIR=DIR     omarkable's kernel files from DIR instead of a download (checked the same way)

Exit codes:
  0  done (or nothing to do)        9  battery below 30% and not charging
  1  unexpected error              10  download or checksum failed
  2  wrong command-line option     11  copying files to the tablet failed
  3  a tool is missing here        12  the installer on the tablet failed
  4  tablet not reachable          13  you said no (or a confirmation had no answer)
  5  SSH login or key problem      14  this copy has no full mode
  6  not a reMarkable Paper Pro    15  uninstall failed or was partial
  7  unsupported reMarkable OS     16  the tablet has no internet connection
  8  not enough free space         17  full mode did not start (see docs/recovery.md)
                                   18  the tablet runs the other system for this command
                                   19  the SSH key file is not on this computer
                                   20  full mode is too large for its slot (remove packages)
                                  130  interrupted (Ctrl-C)
EOF
}

omk_usage_error() {
  printf 'error: %s\n' "$1" >&2
  printf 'Run ./install-omarchy.sh --help for the options.\n' >&2
  exit "$OMK_E_USAGE"
}

omk_set_mode() {
  if [ -n "$OMK_MODE" ] && [ "$OMK_MODE" != "$1" ]; then
    omk_usage_error "choose only one of --light, --full, --uninstall, --download-only, --add-key"
  fi
  OMK_MODE=$1
}

omk_parse_args() {
  local v
  while [ $# -gt 0 ]; do
    case $1 in
      --light) omk_set_mode light ;;
      --full) omk_set_mode full ;;
      --uninstall) omk_set_mode uninstall ;;
      --download-only) omk_set_mode download ;;
      --add-key)
        omk_set_mode addkey
        case ${2:-} in '' | -*) ;; *) OMK_ADD_KEY_FILE=$2; shift ;; esac
        ;;
      --add-key=*) omk_set_mode addkey; OMK_ADD_KEY_FILE=${1#*=} ;;
      -n | --dry-run) OMK_DRY_RUN=1 ;;
      -y | --yes) OMK_YES=1 ;;
      --ssh-alias) OMK_SSH_ALIAS_WANT=1 ;;
      -v | --verbose) OMK_VERBOSE=1 ;;
      --allow-untested-os) OMK_ALLOW_UNTESTED_OS=1 ;;
      -h | --help)
        usage
        exit 0
        ;;
      --kernel)
        [ $# -ge 2 ] || omk_usage_error "--kernel needs stock or omarkable"
        omk_set_kernel "$2"
        shift
        ;;
      --kernel=*) omk_set_kernel "${1#*=}" ;;
      --method)
        [ $# -ge 2 ] || omk_usage_error "--method needs image or tablet"
        omk_set_method "$2"
        shift
        ;;
      --method=*) omk_set_method "${1#*=}" ;;
      --bootloader-align)
        [ $# -ge 2 ] || omk_usage_error "--bootloader-align takes yes, no or ask"
        omk_set_bootloader_align "$2"
        shift
        ;;
      --bootloader-align=*) omk_set_bootloader_align "${1#*=}" ;;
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

omk_set_method() {
  case $1 in
    image | tablet) OMK_METHOD=$1 OMK_METHOD_GIVEN=1 ;;
    *) omk_usage_error "--method takes image or tablet" ;;
  esac
}

OMK_BA_GIVEN=0
omk_set_bootloader_align() {
  case $1 in
    yes | no | ask) OMK_BOOTLOADER_ALIGN=$1 OMK_BA_GIVEN=1 ;;
    *) omk_usage_error "--bootloader-align takes yes, no or ask" ;;
  esac
}

omk_set_kernel() {
  case $1 in
    stock | omarkable) OMK_KERNEL=$1 OMK_KERNEL_GIVEN=1 ;;
    *) omk_usage_error "--kernel takes stock or omarkable" ;;
  esac
}

omk_choose_mode() {
  [ -n "$OMK_MODE" ] && return 0
  if [ "$OMK_YES" = 1 ]; then
    OMK_MODE=light
    omk_say "No mode given; using light mode (--yes)."
    return 0
  fi
  omk_say "Which mode?"
  omk_say "  1) light: runs beside the stock reMarkable OS; a reboot returns to it (recommended)"
  omk_say "  2) full: replaces the tablet's spare system slot; the reMarkable OS stays on the other one"
  if ! omk_ask "Choose 1 or 2 [1]:"; then
    OMK_MODE=light
    return 0
  fi
  case $(omk_lower "$OMK_ANSWER") in
    '' | 1 | light) OMK_MODE=light ;;
    2 | full) OMK_MODE=full ;;
    *) omk_usage_error "unknown choice '$OMK_ANSWER' (type 1 or 2)" ;;
  esac
}

# shellcheck disable=SC2329
omk_cleanup() {
  OMK_SECRET=
  if [ -n "$OMK_TMP" ] && [ -d "$OMK_TMP" ]; then rm -rf "$OMK_TMP"; fi
}

# shellcheck disable=SC2329
omk_interrupted() {
  if [ -t 0 ]; then stty echo 2>/dev/null; fi
  printf '\n\nInterrupted. Nothing is half-enabled on the tablet; run the installer again to finish.\n' >&2
  exit "$OMK_E_INTERRUPTED"
}

# omk_check_host_tools: step 1.
omk_check_host_tools() {
  local t missing=""
  for t in ssh ssh-keygen curl tar awk sed grep find sort cut tr wc head tail cat cp mv rm mkdir chmod date dirname mktemp sleep; do
    omk_have "$t" || missing="$missing $t"
  done
  omk_have md5sum || omk_have md5 || missing="$missing md5sum-or-md5"
  omk_have sha256sum || omk_have shasum || missing="$missing sha256sum-or-shasum"
  if [ -n "$missing" ]; then
    omk_die "$OMK_E_HOSTDEPS" "this computer is missing:$missing" \
      "macOS ships all of them; on Debian or Ubuntu: sudo apt install openssh-client curl tar coreutils" \
      "on Fedora: sudo dnf install openssh-clients curl tar coreutils; on Arch: sudo pacman -S openssh curl tar coreutils"
  fi
  omk_ok "ssh, curl, tar and the basic tools are here"
}

omk_banner() {
  local what
  case $OMK_MODE in
    light) what="light mode install" ;;
    full) what="full mode install" ;;
    download) what="download only" ;;
    addkey) what="add your own SSH keys" ;;
  esac
  omk_say "omarkable installer: $what"
  omk_say "omarkable comes with no warranty. Back up your notebooks first. Read docs/disclaimer.md."
  if [ "$OMK_DRY_RUN" = 1 ]; then
    omk_say "DRY RUN: nothing will be changed on this computer or on the tablet."
  fi
}

omk_connect_and_check() {
  # Steps 2 to 4, shared by every mode that talks to the tablet. $1 = mode.
  omk_step "Connecting to the tablet"
  omk_ssh_setup
  omk_wait_for_tablet

  omk_step "Setting up the SSH key (asks for the tablet's password only the first time)"
  omk_ensure_ssh_key

  if [ "$OMK_TABLET_OS" = full ]; then
    [ "$1" = full ] && return 0
    omk_die "$OMK_E_OTHER_SYSTEM" "the tablet runs omarkable full mode; light mode installs from the reMarkable OS." \
      "Go back first: Reboot into reMarkable in omarkable's power menu (or omarkable-reboot-to-remarkable over SSH)," \
      "then run this again. Leaving full mode for good: ./uninstall-omarchy.sh --full"
  fi
  omk_step "Checking the tablet"
  if [ "$OMK_KEY_READY" != 1 ]; then
    omk_info "[dry-run] skipped: no key login yet"
    return 0
  fi
  omk_run_probe
  omk_check_model
  omk_check_devmode
  [ "$1" = uninstall ] && return 0
  omk_check_os
  case $1 in
    light)
      if [ "$OMK_DEV_ROOT" = 1 ]; then
        omk_check_space "$OMK_NEED_KB_UPDATE" "updating light mode"
      else
        omk_check_space "$OMK_NEED_KB_LIGHT" "light mode"
      fi
      ;;
    full) omk_check_space "$OMK_NEED_KB_FULL" "full mode" ;;
  esac
  omk_check_battery
  omk_check_network
}

omk_skip_without_key() {
  if [ "$OMK_KEY_READY" != 1 ]; then
    omk_info "[dry-run] skipped: no key login yet"
    return 0
  fi
  return 1
}

omk_main_light() {
  OMK_STEP_TOTAL=8
  omk_step "Checking this computer"
  omk_check_host_tools
  omk_check_payload_local light
  omk_connect_and_check light

  if [ "$OMK_DRY_RUN" != 1 ]; then
    omk_say ""
    omk_say "Ready to install omarkable light mode. It lives in /home/root/omarkable on the tablet and never"
    omk_say "changes the stock reMarkable system; a reboot (or 'omarkable stop') returns to the stock software."
    omk_confirm "Install now?" || omk_die "$OMK_E_DECLINED" "stopped at your request. Nothing was installed."
  fi

  omk_step "Downloading the Arch Linux ARM root (once; kept on this computer)"
  omk_download_tarball

  omk_step "Copying the root tarball to the tablet"
  omk_skip_without_key || omk_device_tarball

  omk_step "Copying the omarkable files to the tablet"
  omk_skip_without_key || omk_push_payload

  omk_step "Running the installer on the tablet"
  if omk_skip_without_key; then
    omk_say ""
    omk_say "Dry run finished."
    return 0
  fi
  omk_write_device_state
  omk_keys_step
  if ! omk_run_device_script device/install-light.sh; then
    omk_die "$OMK_E_DEVICE" "the installer on the tablet reported a failure (its message is above)." \
      "Nothing is left half-enabled: the stock reMarkable OS is unchanged." \
      "Fix what it reported and run this installer again."
  fi
  if [ "$OMK_DRY_RUN" = 1 ]; then
    omk_say ""
    omk_say "Dry run finished. Nothing was changed."
    return 0
  fi
  omk_write_host_state
  omk_say ""
  omk_say "omarkable light mode is installed."
  omk_say "Start it on the tablet with:"
  # With the `ssh omarkable` alias for light mode just added, the hint uses it: it checks the pinned
  # identity, which a stale ~/.ssh/known_hosts entry for the address cannot stop.
  if [ "$(omk_ssh_alias_mode)" = light ]; then
    omk_say "  ssh $OMK_SSH_ALIAS $OMK_DEV_HOME/bin/omarkable start"
  else
    omk_say "  ssh -i $(omk_tilde "$OMK_KEY") root@$OMK_HOST $OMK_DEV_HOME/bin/omarkable start"
  fi
  omk_say "A reboot, or '$OMK_DEV_HOME/bin/omarkable stop', returns to the stock reMarkable OS."
  omk_print_key_note
}

omk_main_download() {
  OMK_STEP_TOTAL=2
  omk_step "Checking this computer"
  omk_check_host_tools
  omk_step "Downloading the Arch Linux ARM root (once; kept on this computer)"
  omk_download_tarball
}

# --update: tools/push-update.sh with the matching options (--host is the tablet's address there).
omk_main_update() {
  local a args=() want=""
  for a in "$@"; do
    if [ -n "$want" ]; then args+=("$want" "$a"); want=""; continue; fi
    case $a in
      --update) ;;
      --host) want=--address ;;
      --key) want=--key ;;
      --host=*) args+=(--address "${a#*=}") ;;
      --key=*) args+=(--key "${a#*=}") ;;
      -n | --dry-run) args+=(--dry-run) ;;
      -y | --yes) args+=(--yes) ;;
      -v | --verbose) ;;
      -h | --help) exec "${BASH:-bash}" "$OMK_REPO/tools/push-update.sh" --help ;;
      *) omk_usage_error "--update takes only --host, --key, --dry-run and --yes (got $a)" ;;
    esac
  done
  [ -z "$want" ] || omk_usage_error "--host and --key need a value"
  exec "${BASH:-bash}" "$OMK_REPO/tools/push-update.sh" ${args[@]+"${args[@]}"}
}

omk_main() {
  local a rest=()
  for a in "$@"; do [ "$a" = --update ] && omk_main_update "$@"; done
  omk_parse_args "$@"
  if [ "$OMK_MODE" = uninstall ]; then
    # One uninstaller for every mode: --uninstall is ./uninstall-omarchy.sh --light.
    for a in "$@"; do [ "$a" = --uninstall ] || rest+=("$a"); done
    exec "${BASH:-bash}" "$OMK_REPO/uninstall-omarchy.sh" --light ${rest[@]+"${rest[@]}"}
  fi
  omk_choose_mode
  if [ "$OMK_KERNEL_GIVEN" = 1 ] && [ "$OMK_MODE" != full ]; then
    omk_usage_error "--kernel goes with --full (light mode always runs reMarkable's kernel)"
  fi
  if [ "$OMK_METHOD_GIVEN" = 1 ] && [ "$OMK_MODE" != full ]; then
    omk_usage_error "--method goes with --full"
  fi
  if [ "$OMK_BA_GIVEN" = 1 ] && [ "$OMK_MODE" != full ]; then
    omk_usage_error "--bootloader-align goes with --full"
  fi
  case ${OMK_BOOTLOADER_ALIGN:-ask} in
    yes | no | ask) ;;
    *) omk_usage_error "OMK_BOOTLOADER_ALIGN takes yes, no or ask" ;;
  esac
  OMK_TMP=$(mktemp -d "${TMPDIR:-/tmp}/omarkable.XXXXXX") || {
    echo "error: cannot create a temporary folder" >&2
    exit "$OMK_E_GENERIC"
  }
  trap omk_cleanup EXIT
  trap omk_interrupted INT TERM
  omk_banner
  case $OMK_MODE in
    light) omk_main_light ;;
    full) omk_main_full ;;
    download) omk_main_download ;;
    addkey) omk_main_addkey ;;
  esac
  exit "$OMK_E_OK"
}

omk_main "$@"

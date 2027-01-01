# shellcheck shell=bash
# Shared helpers for the omarkable host installer: exit codes, output, prompts, the dry-run wrapper,
# checksum tools. Sourced by install-omarchy.sh; bash 3.2 compatible (no associative arrays, no ${v,,}).

# Exit codes. Keep in sync with usage() in install-omarchy.sh and docs/install.md.
OMK_E_OK=0
OMK_E_GENERIC=1
OMK_E_USAGE=2
OMK_E_HOSTDEPS=3
OMK_E_UNREACHABLE=4
OMK_E_AUTH=5
OMK_E_MODEL=6
OMK_E_OSVERSION=7
OMK_E_SPACE=8
OMK_E_BATTERY=9
OMK_E_DOWNLOAD=10
OMK_E_PAYLOAD=11
OMK_E_DEVICE=12
OMK_E_DECLINED=13
OMK_E_FULL_NOT_READY=14
OMK_E_UNINSTALL=15
OMK_E_NETWORK=16
OMK_E_FULL_BOOT=17
OMK_E_OTHER_SYSTEM=18
OMK_E_NOKEY=19
OMK_E_TOOBIG=20
OMK_E_INTERRUPTED=130

OMK_DRY_RUN=${OMK_DRY_RUN:-0}
OMK_YES=${OMK_YES:-0}
OMK_VERBOSE=${OMK_VERBOSE:-0}
OMK_STEP_N=0
OMK_STEP_TOTAL=0

omk_say() { printf '%s\n' "$(omk_mask "$*")"; }
omk_info() { printf '  %s\n' "$(omk_mask "$*")"; }
omk_ok() { printf '  ok: %s\n' "$(omk_mask "$*")"; }
omk_warn() { printf '  warning: %s\n' "$(omk_mask "$*")"; }
omk_verbose() { if [ "$OMK_VERBOSE" = 1 ]; then printf '  (debug) %s\n' "$*"; fi; }

# omk_mask TEXT: TEXT without the addresses of the user's own network, unless --verbose. People paste
# installer output into issues: the tablet's Wi-Fi address and gateway (read by host/device.sh) and a
# --host address other than the USB one become WIFI-ADDRESS, WIFI-GATEWAY and HOST. Only addresses
# (digits, dots, colons) are replaced, never words: a host name such as "remarkable" would garble
# paths. The Wi-Fi name is never printed (host/device.sh says "name hidden"). The USB address
# 10.11.99.1 is the same on every tablet and stays.
omk_is_addr() { # an IPv4 or IPv6 address, not a name
  case $1 in
    '') return 1 ;;
    *:*) case $1 in *[!0-9A-Fa-f:.%]*) return 1 ;; esac ;;
    *[!0-9.]*) return 1 ;;
  esac
  return 0
}
omk_mask() {
  local s=$*
  if [ "$OMK_VERBOSE" != 1 ]; then
    if [ "${OMK_HOST:-}" != "${OMK_USB_HOST:-10.11.99.1}" ] && omk_is_addr "${OMK_HOST:-}"; then s=${s//"$OMK_HOST"/HOST}; fi
    if omk_is_addr "${OMK_NET_IP:-}"; then s=${s//"$OMK_NET_IP"/WIFI-ADDRESS}; fi
    if omk_is_addr "${OMK_NET_GW:-}"; then s=${s//"$OMK_NET_GW"/WIFI-GATEWAY}; fi
  fi
  printf '%s' "$s"
}

omk_step() {
  OMK_STEP_N=$((OMK_STEP_N + 1))
  printf '\n[%s/%s] %s\n' "$OMK_STEP_N" "$OMK_STEP_TOTAL" "$(omk_mask "$*")"
}

# omk_die CODE MESSAGE [HINT_LINE...]: print an error a non-expert can act on, then exit with CODE.
# Never call it inside $(...): it would only end the subshell.
omk_die() {
  local code=$1 line
  shift
  printf '\nerror: %s\n' "$(omk_mask "$1")" >&2
  shift
  for line in "$@"; do
    printf '  %s\n' "$(omk_mask "$line")" >&2
  done
  printf '  (exit code %s, explained in docs/install.md)\n' "$code" >&2
  exit "$code"
}

# omk_do DESCRIPTION COMMAND [ARGS...]: the ONE gate for every state-changing command, on this computer
# and on the tablet. Under --dry-run it only says what it would do.
omk_do() {
  local desc=$1
  shift
  if [ "$OMK_DRY_RUN" = 1 ]; then
    printf '  [dry-run] would %s\n' "$(omk_mask "$desc")"
    return 0
  fi
  omk_verbose "running: $desc"
  "$@"
}

omk_lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

# omk_confirm QUESTION: returns 0 for yes. --yes answers yes; end of input or anything else is no.
omk_confirm() {
  local q=$1 ans
  if [ "$OMK_YES" = 1 ]; then
    printf '  %s [y/N] yes (--yes)\n' "$q"
    return 0
  fi
  printf '  %s [y/N] ' "$q"
  if ! IFS= read -r ans; then
    printf '\n'
    return 1
  fi
  if [ ! -t 0 ]; then printf '%s\n' "$ans"; fi
  case $(omk_lower "$ans") in
    y | yes) return 0 ;;
  esac
  return 1
}

# omk_ask LINE: read one answer line into OMK_ANSWER (empty on end of input, then returns 1).
omk_ask() {
  OMK_ANSWER=
  printf '  %s ' "$1"
  if ! IFS= read -r OMK_ANSWER; then
    printf '\n'
    OMK_ANSWER=
    return 1
  fi
  if [ ! -t 0 ]; then printf '%s\n' "$OMK_ANSWER"; fi
  return 0
}

# omk_typed_answer VAR PROMPT: one typed answer into OMK_ANSWER, for the questions --yes never
# answers (FULL, OFF/KEEP, reMarkable, RESTORE root_b, REMOVE). A run without a terminal (a test, a
# script) may supply the answer in the environment variable VAR instead; the documented names are
# OMK_CONFIRM_FULL, OMK_AUTO_UPDATE, OMK_CONFIRM_REMARKABLE, OMK_CONFIRM_RESTORE, OMK_CONFIRM_REMOVE.
# Returns 1 when there is no answer at all.
omk_typed_answer() {
  local var=$1 prompt=$2 val
  val=${!var:-}
  if [ -n "$val" ]; then
    printf '  %s %s (from %s)\n' "$prompt" "$val" "$var"
    OMK_ANSWER=$val
    return 0
  fi
  omk_ask "$prompt"
}

# omk_typed WORD VAR PROMPT: true only when the answer is exactly WORD.
omk_typed() {
  local want=$1
  omk_typed_answer "$2" "$3" || return 1
  [ "$OMK_ANSWER" = "$want" ]
}

# omk_read_secret PROMPT: read one line without echo into OMK_SECRET. The value never goes to argv, a
# file or the output. Returns 1 on end of input.
omk_read_secret() {
  OMK_SECRET=
  printf '  %s' "$1"
  if [ -t 0 ]; then
    if ! IFS= read -r -s OMK_SECRET; then
      printf '\n'
      return 1
    fi
  else
    if ! IFS= read -r OMK_SECRET; then
      printf '\n'
      return 1
    fi
  fi
  printf '\n'
  return 0
}

omk_have() { command -v "$1" >/dev/null 2>&1; }

# omk_md5 FILE: print the MD5 hex of FILE (md5sum on Linux, md5 on macOS/BSD). Returns 1 on failure.
omk_md5() {
  local out
  if omk_have md5sum; then
    out=$(md5sum "$1" 2>/dev/null) || return 1
    out=${out%% *}
  elif omk_have md5; then
    out=$(md5 -q "$1" 2>/dev/null) || return 1
  else
    return 1
  fi
  omk_is_hex "$out" 32 || return 1
  printf '%s\n' "$out"
}

# omk_sha256_stdin: SHA-256 hex of standard input (sha256sum on Linux, shasum on macOS).
omk_sha256_stdin() {
  local out
  if omk_have sha256sum; then
    out=$(sha256sum) || return 1
  elif omk_have shasum; then
    out=$(shasum -a 256) || return 1
  else
    return 1
  fi
  out=${out%% *}
  omk_is_hex "$out" 64 || return 1
  printf '%s\n' "$out"
}

# omk_is_hex VALUE LENGTH: VALUE is exactly LENGTH lowercase hex digits.
omk_is_hex() {
  case $1 in
    '' | *[!0-9a-f]*) return 1 ;;
  esac
  [ "${#1}" -eq "$2" ]
}

# omk_human_kb KB: "12.3 GB" style text for a size in KiB.
omk_human_kb() {
  awk -v k="$1" 'BEGIN { if (k >= 1048576) printf "%.1f GB", k / 1048576; else printf "%d MB", k / 1024 }'
}

# omk_tilde PATH: show a path under $HOME as ~/... in messages.
omk_tilde() {
  # shellcheck disable=SC2088
  case $1 in
    "$HOME"/*) printf '~/%s' "${1#"$HOME"/}" ;;
    *) printf '%s' "$1" ;;
  esac
}

#!/usr/bin/env bash
# dev.sh: one entry point for working on omarkable from a checkout, on macOS or Linux. It checks this
# computer and wraps the scripts that do the work: tools/test-all.sh (every host test),
# tools/sim/sim.sh (the session simulator) and device/omk-sync.sh (the dev loop on a real tablet).
# It never installs system packages: it says what is missing and how to install it.
#
#   tools/dev.sh setup [--no-submodule]
#       check the tools this checkout needs on this OS, with an install hint for each missing one,
#       and fetch the upstream Omarchy submodule (a large download; --no-submodule skips it)
#   tools/dev.sh test [--list] [--keep-going] [PATTERN ...]
#       every host test, no tablet needed (tools/test-all.sh); ALL GREEN at the end when the whole
#       set passed. A PATTERN runs only the suites whose command contains it
#   tools/dev.sh sim [up|sync|shot NAME|down|status|...]
#       the session simulator (tools/sim/sim.sh with the same arguments; alone: its command list)
#   tools/dev.sh tablet [--host H] [--yes] [--dry-run] [other device/omk-sync.sh options]
#       the dev loop on a real tablet: device/omk-sync.sh --dry-run first, then the same sync once
#       you answer y (--yes: no question; --dry-run: stop after the dry run)
#   tools/dev.sh help
#
# Exit: 0 done, 1 failed (setup: something required is missing), 2 usage; sim and tablet return the
# wrapped script's status (3: the simulator is not up, or no tablet reachable).
set -u

REPO=$(cd "$(dirname "$0")/.." && pwd -P)
usage() { sed -n '2,21p' "$0" | sed 's/^# \{0,1\}//'; }
usage_err() { echo "dev.sh: $*" >&2; echo "dev.sh: 'tools/dev.sh help' lists the commands" >&2; exit 2; }

# ---------------------------------------------------------------------------------------- setup
# Test hooks (tools/tests/test-dev.sh): OMK_DEV_UNAME stands in for `uname -s`, OMK_DEV_PM for the
# package manager found, OMK_DEV_HIDE is a space-separated list of commands to treat as missing.
OS_=${OMK_DEV_UNAME:-$(uname -s)}
CLT=1
if [ "$OS_" = Darwin ]; then xcode-select -p >/dev/null 2>&1 || CLT=0; fi

have_() {
  case " ${OMK_DEV_HIDE:-} " in *" $1 "*) return 1 ;; esac
  local p
  p=$(command -v "$1" 2>/dev/null) || return 1
  # Without the Command Line Tools these are macOS stubs that open an installer window.
  if [ "$CLT" = 0 ]; then
    case $p in /usr/bin/git | /usr/bin/python3 | /usr/bin/cc | /usr/bin/clang | /usr/bin/make) return 1 ;; esac
  fi
  return 0
}

find_pm() {
  if [ -n "${OMK_DEV_PM:-}" ]; then echo "$OMK_DEV_PM"; return; fi
  if [ "$OS_" = Darwin ]; then
    if have_ brew; then echo brew; else echo none; fi
    return
  fi
  local pm
  for pm in apt-get pacman dnf zypper apk brew; do
    if have_ "$pm"; then echo "$pm"; return; fi
  done
  echo none
}

hint_() { # $1 = what is missing; prints how to install it with this computer's package manager
  local k=$1 n=""
  if [ "$OS_" = Darwin ]; then
    case $k in
      git | python3 | cc | zlib) [ "$CLT" = 0 ] && { echo "xcode-select --install"; return; } ;;
    esac
  fi
  case $k in
    pillow) echo "python3 -m pip install --user Pillow"; return ;;
    lima) echo "brew install lima"; return ;;
    zig) if [ "$PM" = brew ]; then echo "brew install zig (or Docker)"; else echo "zig from https://ziglang.org/download (or Docker)"; fi; return ;;
  esac
  case $PM in
    brew)
      case $k in python3) n=python ;; ssh | scp) n=openssh ;; rsvg-convert) n=librsvg ;; cc | zlib) echo "xcode-select --install"; return ;; *) n=$k ;; esac
      echo "brew install $n" ;;
    apt-get)
      case $k in node) n=nodejs ;; cc) n=build-essential ;; zlib) n=zlib1g-dev ;; rsvg-convert) n=librsvg2-bin ;; ssh | scp) n=openssh-client ;; *) n=$k ;; esac
      echo "sudo apt-get install $n" ;;
    pacman)
      case $k in python3) n=python ;; node) n=nodejs ;; cc) n=base-devel ;; rsvg-convert) n=librsvg ;; ssh | scp) n=openssh ;; *) n=$k ;; esac
      echo "sudo pacman -S $n" ;;
    dnf)
      case $k in node) n=nodejs ;; cc) n=gcc ;; zlib) n=zlib-devel ;; shellcheck) n=ShellCheck ;; rsvg-convert) n=librsvg2-tools ;; ssh | scp) n=openssh-clients ;; *) n=$k ;; esac
      echo "sudo dnf install $n" ;;
    zypper)
      case $k in node) n=nodejs ;; cc) n=gcc ;; zlib) n=zlib-devel ;; shellcheck) n=ShellCheck ;; ssh | scp) n=openssh-clients ;; *) n=$k ;; esac
      echo "sudo zypper install $n" ;;
    apk)
      case $k in node) n=nodejs ;; cc) n=build-base ;; zlib) n=zlib-dev ;; ssh | scp) n=openssh-client ;; *) n=$k ;; esac
      echo "sudo apk add $n" ;;
    *) echo "install $k with your system's package manager" ;;
  esac
}

MISSING=0
row_() { printf '  %-9s %-14s %s\n' "$1" "$2" "$3"; }
need_() { # $1 = name, $2 = what needs it; a required tool that is missing
  MISSING=$((MISSING + 1))
  row_ MISSING "$1" "$2; install: $(hint_ "$1")"
}
want_() { row_ optional "$1" "$2; install: $(hint_ "$1")"; }

os_line() {
  case $OS_ in
    Darwin)
      local v=""
      command -v sw_vers >/dev/null 2>&1 && v=$(sw_vers -productVersion 2>/dev/null)
      echo "macOS ${v:-?} $(uname -m)" ;;
    Linux)
      local v=""
      [ -r /etc/os-release ] && v=$(sed -n 's/^PRETTY_NAME="\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' /etc/os-release | head -n 1)
      echo "Linux${v:+ ($v)} $(uname -m)" ;;
    *) echo "$OS_ $(uname -m) (only macOS and Linux are tested)" ;;
  esac
}

check_sub() { # the upstream Omarchy submodule; $1 = 1 to fetch it when missing
  local fetch=$1 top main common
  top=$(git -C "$REPO/upstream/omarchy" rev-parse --show-toplevel 2>/dev/null || true)
  if [ "$top" = "$REPO/upstream/omarchy" ]; then
    row_ ok upstream "upstream/omarchy at $(git -C "$REPO/upstream/omarchy" describe --tags --always 2>/dev/null)"
    return
  fi
  common=$(git -C "$REPO" rev-parse --git-common-dir 2>/dev/null || true)
  main=""
  [ -n "$common" ] && main=$(cd "$REPO" && cd "$common/.." 2>/dev/null && pwd -P)
  if [ -n "$main" ] && [ "$main" != "$REPO" ] &&
    [ "$(git -C "$main/upstream/omarchy" rev-parse --show-toplevel 2>/dev/null || true)" = "$main/upstream/omarchy" ]; then
    row_ ok upstream "not in this worktree; the tests use the main checkout's copy (upstream/status.sh needs it here: git submodule update --init upstream/omarchy)"
    return
  fi
  if [ "$fetch" = 0 ]; then
    MISSING=$((MISSING + 1))
    row_ MISSING upstream "skipped (--no-submodule): device/tests/test-omarchy-profile.sh exits 3 without it; fetch: git submodule update --init upstream/omarchy"
    return
  fi
  echo "  ...       upstream       fetching upstream Omarchy into upstream/omarchy (a large download)"
  if git -C "$REPO" submodule update --init upstream/omarchy; then
    row_ ok upstream "upstream/omarchy at $(git -C "$REPO/upstream/omarchy" describe --tags --always 2>/dev/null)"
  else
    MISSING=$((MISSING + 1))
    row_ MISSING upstream "git submodule update --init upstream/omarchy failed (network?); run it again"
  fi
}

check_cc() { # the host C compiler and zlib: bridge/tests/run.sh builds its tests with them
  local cc=${CC:-cc} d
  if ! have_ "${cc%% *}"; then need_ cc "bridge/tests/run.sh builds the bridge's tests with it"; return; fi
  d=$(mktemp -d "${TMPDIR:-/tmp}/omk-dev-setup.XXXXXX") || { need_ cc "mktemp failed"; return; }
  printf '#include <zlib.h>\nint main(void) { return zlibVersion()[0] == 0; }\n' > "$d/z.c"
  # shellcheck disable=SC2086 # CC may hold a command with arguments, as make allows
  if $cc "$d/z.c" -lz -o "$d/z" >/dev/null 2>&1; then
    row_ ok cc "$cc builds against zlib"
  else
    need_ zlib "$cc could not build a program with zlib (bridge/tests/run.sh needs it)"
  fi
  rm -rf "$d"
}

check_sim() {
  local host=${OMK_SIM_VM_HOST:-} conf=${OMK_SIM_CONF:-$HOME/.config/omarkable/sim.env}
  [ -z "$host" ] && [ -f "$conf" ] && host=$(sed -n 's/^OMK_SIM_VM_HOST="\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' "$conf" | tail -n 1)
  if [ -n "$host" ]; then
    row_ ok simulator "the VM runs on $host over ssh (OMK_SIM_VM_HOST): Lima is needed there, not here"
    return
  fi
  case $OS_ in
    Darwin)
      if [ "$(uname -m)" != arm64 ] && [ -z "${OMK_DEV_UNAME:-}" ]; then
        row_ note simulator "needs an Apple silicon Mac (an arm64 VM under Apple's Virtualization framework); set OMK_SIM_VM_HOST to one you reach over ssh"
      elif have_ limactl; then
        row_ ok simulator "Lima $(limactl --version 2>/dev/null | sed 's/^limactl version //')"
      else
        want_ lima "the session simulator (tools/dev.sh sim)"
      fi ;;
    *)
      row_ note simulator "its VM runs under Lima with Apple's Virtualization framework, so on an Apple silicon Mac: set OMK_SIM_VM_HOST to one you reach over ssh (docs/simulator.md). Tests and the tablet dev loop work here as they are" ;;
  esac
}

cmd_setup() {
  local fetch=1
  while [ $# -gt 0 ]; do
    case $1 in
      --no-submodule) fetch=0 ;;
      -h | --help) usage; return 0 ;;
      *) usage_err "setup: unknown argument $1" ;;
    esac
    shift
  done
  PM=$(find_pm)
  echo "omarkable dev setup: $(os_line), package manager: $PM"
  echo "Needed for tools/dev.sh test:"
  row_ ok bash "$BASH_VERSION (host scripts support bash 3.2 and bash 4 or newer)"
  if have_ git; then row_ ok git "$(git --version 2>/dev/null | sed 's/^git version //')"; else need_ git "everything"; fi
  if have_ python3; then
    if python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 9) else 1)' 2>/dev/null; then
      row_ ok python3 "$(python3 -c 'import platform; print(platform.python_version())')"
    else
      need_ python3 "the Python tests need 3.9 or newer, found $(python3 -c 'import platform; print(platform.python_version())' 2>/dev/null)"
    fi
  else
    need_ python3 "the Python tests"
  fi
  if have_ node; then row_ ok node "$(node --version 2>/dev/null)"; else need_ node "device/tests/test-omarchy-profile.sh and the battery panel test run upstream's JavaScript"; fi
  check_cc
  if have_ git; then check_sub "$fetch"; fi
  echo "Needed for the tablet and the simulator:"
  if have_ ssh; then row_ ok ssh "$(command -v ssh)"; else need_ ssh "device/omk-sync.sh, tools/sim/sim.sh, the installer"; fi
  if have_ scp; then row_ ok scp "$(command -v scp)"; else need_ scp "the installer and tools/push-update.sh"; fi
  check_sim
  echo "Optional:"
  if have_ shellcheck; then row_ ok shellcheck "$(shellcheck --version 2>/dev/null | sed -n 's/^version: //p')"; else want_ shellcheck "lint for the shell scripts you change (shellcheck -S warning FILES)"; fi
  if have_ rsvg-convert; then row_ ok rsvg-convert "theme and branding renders"; else want_ rsvg-convert "the themes test's render cases (skipped without it) and branding/tools/build.py"; fi
  if have_ python3 && python3 -c 'import PIL' 2>/dev/null; then row_ ok pillow "Python imaging"; else want_ pillow "the themes test's background renders (skipped without it), the branding builds"; fi
  if have_ zig; then row_ ok zig "bridge/build.sh"; elif have_ docker; then row_ ok docker "bridge/build.sh (no zig: it builds in a container)"; else want_ zig "bridge/build.sh, only for changes in bridge/src/"; fi
  if [ "$MISSING" -gt 0 ]; then
    echo "setup: $MISSING required item(s) missing: install them (hints above), then run tools/dev.sh setup again"
    return 1
  fi
  echo "setup: ready. Next: tools/dev.sh test (every host test, about 10 minutes)"
}

# ----------------------------------------------------------------------------------------- test
cmd_test() {
  local whole=1 a
  for a in "$@"; do
    case $a in -k | --keep-going) ;; -h | --help) usage; return 0 ;; *) whole=0 ;; esac
  done
  "$REPO/tools/test-all.sh" "$@" || return $?
  if [ "$whole" = 1 ]; then echo "ALL GREEN"; fi
}

# ------------------------------------------------------------------------------------------ sim
cmd_sim() {
  [ $# -gt 0 ] || set -- help
  exec "$REPO/tools/sim/sim.sh" "$@"
}

# --------------------------------------------------------------------------------------- tablet
cmd_tablet() {
  local yes=0 dry=0 rc ans
  local -a args=()
  while [ $# -gt 0 ]; do
    case $1 in
      -y | --yes) yes=1 ;;
      --dry-run) dry=1 ;;
      --host | --restart)
        { [ $# -ge 2 ] && [ -n "$2" ]; } || usage_err "tablet: $1 needs a value"
        args+=("$1" "$2"); shift ;;
      -h | --help) usage; return 0 ;;
      *) args+=("$1") ;;
    esac
    shift
  done
  echo "dev.sh: dry run first: device/omk-sync.sh --dry-run ${args[*]+${args[*]}}"
  "$REPO/device/omk-sync.sh" --dry-run ${args[@]+"${args[@]}"}
  rc=$?
  if [ "$rc" != 0 ]; then echo "dev.sh: the dry run failed (exit $rc); nothing applied" >&2; return "$rc"; fi
  if [ "$dry" = 1 ]; then echo "dev.sh: dry run only; nothing applied"; return 0; fi
  if [ "$yes" = 0 ]; then
    printf 'dev.sh: apply this to the tablet? [y/N] '
    ans=""
    IFS= read -r ans || ans=""
    [ -t 0 ] || printf '%s\n' "$ans"
    case $ans in
      y | Y | yes | Yes | YES) ;;
      *) echo "dev.sh: nothing applied (tools/dev.sh tablet --yes applies without asking)"; return 0 ;;
    esac
  fi
  "$REPO/device/omk-sync.sh" ${args[@]+"${args[@]}"}
}

# ----------------------------------------------------------------------------------------- main
[ $# -gt 0 ] || { usage >&2; exit 2; }
CMD=$1
shift
case $CMD in
  setup) cmd_setup "$@" ;;
  test) cmd_test "$@" ;;
  sim) cmd_sim "$@" ;;
  tablet) cmd_tablet "$@" ;;
  help | -h | --help) usage ;;
  *) usage_err "unknown command: $CMD" ;;
esac

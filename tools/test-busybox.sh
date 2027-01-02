#!/usr/bin/env bash
# test-busybox.sh: run the reMarkable-side shell with the reMarkable OS's OWN tools, not the host's.
#
# install-full.sh (install, switch, uninstall, bootloader align), its libraries and the stock launcher
# run on the reMarkable OS, where head, dd, stat, sed, grep and most other tools are one BusyBox
# (/usr/bin/busybox.nosuid; /bin/sh is bash). The host tests run them with the Mac's or GNU tools, so
# an option those have and BusyBox lacks passes on the host and fails on every tablet (`head -c` did:
# bootcheck2 N1). This runs the same suites with each release's own binaries, taken from its unpacked
# root (tools/compat's ~/stock/<release>/root on the arm64 build host) and started through that root's
# own ld-linux, with nothing from the host on the code's PATH:
#   - full/tests/test-bootalign-images.sh: the bootloader library against reMarkable's real imx-boot
#     files (ivt, U-Boot version, source proof with the real u-boot.itb and pins, copy, way back);
#   - full/tests/test-install-full.sh and full/stock-launcher/tests/test-stock-launcher.sh with
#     OMK_TEST_DEVICE_TOOLS (the code under test gets the release's tools and shell; the harness keeps
#     the host's).
# Every BusyBox call goes through a wrapper that records any option BusyBox refuses ("invalid option",
# "unrecognized option", its usage text), and the release's shell records every command it cannot find
# (an applet or tool the release lacks: bash's command_not_found_handle), even when the caller hides
# stderr; one such call fails the run. A self-test proves both before the suites run.
#
#   tools/test-busybox.sh [--local] [--host HOST] [RELEASE ...]
#
#   RELEASE    reMarkable releases whose tools to use (default: 3.30.0.121 3.29.1.0 3.26.0.68)
#   --local    run here (an aarch64 Linux host with OMK_STOCK_DIR, default ~/stock); the default
#              when this host is one
#   --host H   otherwise the tree (tracked and new files, as they are now) is copied to H over ssh and
#              run there under nice -n 19 (default OMK_BUSYBOX_HOST, else omk-build-arm, docs/compat.md)
# OMK_BUSYBOX_SUITES (space-separated paths) runs only those suites, for a quick look at one failure.
# OMK_BUSYBOX=skip skips the run with a loud line (for a contributor without a build host; never for a
# merge into main). Exit: 0 all passed, 1 a failure or an option BusyBox refuses, 2 usage or no images.
set -u
REPO=$(cd "$(dirname "$0")/.." && pwd -P)
STOCK=${OMK_STOCK_DIR:-$HOME/stock}
HOST=${OMK_BUSYBOX_HOST:-omk-build-arm}
MODE=auto; RELEASES=()
while [ $# -gt 0 ]; do
  case $1 in
    --local) MODE=local ;;
    --host) [ $# -ge 2 ] || { echo "test-busybox: --host needs a name" >&2; exit 2; }; HOST=$2; MODE=remote; shift ;;
    -h | --help) sed -n '2,/^set -u/p' "$0" | sed -e '$d' -e 's/^# \{0,1\}//'; exit 0 ;;
    -*) echo "test-busybox: unknown option $1" >&2; exit 2 ;;
    *) RELEASES[${#RELEASES[@]}]=$1 ;;
  esac
  shift
done
[ ${#RELEASES[@]} -gt 0 ] || RELEASES=(3.30.0.121 3.29.1.0 3.26.0.68)

if [ "${OMK_BUSYBOX:-}" = skip ]; then
  echo "test-busybox: SKIPPED (OMK_BUSYBOX=skip): the reMarkable-side shell was NOT run under the reMarkable OS's BusyBox"
  exit 0
fi
if [ "$MODE" = auto ]; then
  if [ "$(uname -s)" = Linux ] && [ "$(uname -m)" = aarch64 ] && [ -d "$STOCK/${RELEASES[0]}/root" ]; then MODE=local; else MODE=remote; fi
fi

if [ "$MODE" = remote ]; then
  t0=$(date +%s)
  d=$(ssh -o BatchMode=yes -o ConnectTimeout=15 "$HOST" 'mktemp -d /tmp/omk-busybox.XXXXXX') \
    || { echo "test-busybox: cannot reach $HOST (OMK_BUSYBOX_HOST or --host names the arm64 build host with ~/stock; OMK_BUSYBOX=skip skips)" >&2; exit 2; }
  case $d in /tmp/omk-busybox.*) ;; *) echo "test-busybox: unexpected work dir '$d' on $HOST" >&2; exit 2 ;; esac
  tarx=(); if tar --version 2>/dev/null | grep -q bsdtar; then tarx=(--no-mac-metadata --no-xattrs); fi
  # shellcheck disable=SC2016
  ( cd "$REPO" && git ls-files -z --cached --others --exclude-standard \
      | while IFS= read -r -d '' f; do [ -e "$f" ] && printf '%s\0' "$f"; done \
      | COPYFILE_DISABLE=1 tar "${tarx[@]}" --null -T - -cf - ) \
    | ssh -o BatchMode=yes "$HOST" "tar -xf - -C '$d'" || { echo "test-busybox: copying the tree to $HOST failed" >&2; ssh -o BatchMode=yes "$HOST" "rm -rf '$d'"; exit 2; }
  ssh -o BatchMode=yes "$HOST" "cd '$d' && ${OMK_BUSYBOX_SUITES:+OMK_BUSYBOX_SUITES='$OMK_BUSYBOX_SUITES' }nice -n 19 bash tools/test-busybox.sh --local ${RELEASES[*]}; rc=\$?; cd / && rm -rf '$d'; exit \$rc"
  rc=$?
  echo "test-busybox: on $HOST in $(( $(date +%s) - t0 )) s, exit $rc"
  exit $rc
fi

# ---- local: one wrapper directory per release
work=$(mktemp -d "${TMPDIR:-/tmp}/omk-bb.XXXXXX") || exit 2
trap 'rm -rf "$work"' EXIT

# The release's PATH (/usr/local/bin:/usr/bin:/bin, then sbin) as wrappers: a BusyBox applet runs as
# itself (argv[0] = its name, as the symlink gives it) with stderr checked; any other ELF file runs
# through the root's ld-linux; sh is the root's /bin/sh (bash, started as sh).
mkwrap() {   # release dir optlog
  local r=$STOCK/$1/root w=$2 log=$3 sub f n t m ld libs
  ld=$r/lib/ld-linux-aarch64.so.1; libs=$r/lib:$r/usr/lib
  [ -x "$ld" ] || { echo "test-busybox: no $ld (unpack the release with tools/compat first)" >&2; return 1; }
  mkdir -p "$w" "$work/err-$1" || return 1; : > "$log"
  for sub in usr/local/bin usr/bin bin usr/sbin sbin; do
    [ -d "$r/$sub" ] && [ ! -L "$r/$sub" ] || continue
    for f in "$r/$sub"/*; do
      n=${f##*/}; [ -e "$w/$n" ] && continue
      t=$f
      if [ -L "$f" ]; then
        t=$(readlink "$f"); case $t in /*) t=$r$t ;; *) t=$(dirname "$f")/$t ;; esac
      fi
      [ -f "$t" ] || continue
      case ${t##*/} in
        busybox*)
          cat > "$w/$n" <<EOF
#!/bin/bash
e=$work/err-$1/\$\$
'$ld' --library-path '$libs' --argv0 '$n' '$t' "\$@" 2>"\$e"; rc=\$?
if [ -s "\$e" ]; then
  m=\$(<"\$e")
  case \$m in *"invalid option"* | *"unrecognized option"* | *"option requires an argument"* | *"multi-call binary"* | *"applet not found"*)
    a="\$*"; printf '%s %s  <-  %s\n' '$n' "\${a:0:60}" "\${m%%\$'\\n'*}" >> '$log' ;; esac
  while IFS= read -r l || [ -n "\$l" ]; do printf '%s\n' "\$l"; done < "\$e" >&2
fi
exit \$rc
EOF
          ;;
        *)
          { IFS= read -r -n 4 m < "$t"; } 2>/dev/null || m=
          [ "$m" = $'\x7fELF' ] || continue
          case $n in
            sh | bash)   # the release's shell, with a hook that records a command it cannot find (review bootcheck3 T2)
              cat > "$w/$n" <<EOF
#!/bin/bash
command_not_found_handle() { local c=\$1; shift; local a="\$*"; printf '%s %s  <-  command not found\\n' "\$c" "\${a:0:60}" >> '$log'; printf '%s: command not found\\n' "\$c" >&2; return 127; }
export -f command_not_found_handle
exec '$ld' --library-path '$libs' --argv0 '$n' '$t' "\$@"
EOF
              ;;
            *) printf '#!/bin/bash\nexec %q --library-path %q --argv0 %q %q "$@"\n' "$ld" "$libs" "$n" "$t" > "$w/$n" ;;
          esac ;;
      esac
      chmod +x "$w/$n"
    done
  done
  [ -x "$w/sh" ] && [ -x "$w/head" ] && [ -x "$w/dd" ] || { echo "test-busybox: $1's root gave no sh, head or dd" >&2; return 1; }
}
# The gate must see what a caller hides: a command the release lacks and an option BusyBox refuses, both
# with stderr thrown away and the failure ignored (bootcheck3's mutants C and D).
selftest() {   # release
  local w=$work/tools-$1 log=$work/optlog-$1
  PATH=$w "$w/sh" -c 'omk_no_such_applet -s 0 /dev/null >/dev/null 2>&1 || true; head -c 1 /dev/null >/dev/null 2>&1 || true' >/dev/null 2>&1
  if grep -q '^omk_no_such_applet -s 0 /dev/null  <-  command not found$' "$log" && grep -q '^head -c 1 /dev/null  <-  ' "$log"; then : > "$log"; return 0; fi
  echo "test-busybox: self-test on $1: the gate did not record a hidden missing command and a hidden refused option:" >&2
  sed 's/^/  /' "$log" >&2; return 1
}

fail=0; t0=$(date +%s)
SUITES=${OMK_BUSYBOX_SUITES:-full/tests/test-bootalign-images.sh full/tests/test-install-full.sh full/stock-launcher/tests/test-stock-launcher.sh}
summary() { grep -E '^(FAIL|     \||[0-9]+ passed, [0-9]+ failed)' "$1" | sed -n '1,60p' | sed 's/^/    /'; }
runone() {   # release suite: one suite with one release's tools (each pair runs in parallel)
  o=$work/out-$1-${2##*/}; ts=$(date +%s)
  ( cd "$REPO" && OMK_TEST_DEVICE_TOOLS=$work/tools-$1 OMK_STOCK_DIR=$STOCK OMK_TEST_RELEASE=$1 sh "$2" ) > "$o" 2>&1
  echo "$? $(( $(date +%s) - ts ))" > "$o.rc"
}
for v in "${RELEASES[@]}"; do
  r=$STOCK/$v/root
  [ -d "$r" ] && [ -f "$STOCK/$v/swu/imx-boot" ] || { echo "test-busybox: no $r or $STOCK/$v/swu/imx-boot" >&2; exit 2; }
  mkwrap "$v" "$work/tools-$v" "$work/optlog-$v" || exit 2
  selftest "$v" || exit 1
  for s in $SUITES; do runone "$v" "$s" & done
done
wait
for v in "${RELEASES[@]}"; do
  r=$STOCK/$v/root; W=$work/tools-$v; L=$work/optlog-$v
  bbv=$("$r/lib/ld-linux-aarch64.so.1" --library-path "$r/lib:$r/usr/lib" "$r/usr/bin/busybox.nosuid" 2>&1 | sed -n '1s/ (.*//p')
  echo "== reMarkable $v: $bbv, $(ls "$W" | wc -l | tr -d ' ') tools on PATH, sh = $(PATH=$W sh -c 'echo "bash $BASH_VERSION"')"
  for s in $SUITES; do
    o=$work/out-$v-${s##*/}; read -r rc secs < "$o.rc"
    echo "  $s: exit $rc in $secs s"; summary "$o"
    [ "$rc" = 0 ] || fail=1
  done
  if [ -s "$L" ]; then
    echo "  OPTIONS BusyBox $v REFUSES, OR COMMANDS $v LACKS (reMarkable-side code; count, call, error):"
    sort "$L" | uniq -c | sort -rn | sed 's/^/  /'; fail=1
  else
    echo "  no option refused by BusyBox, no command missing (self-test passed)"
  fi
done
echo "test-busybox: ${RELEASES[*]} in $(( $(date +%s) - t0 )) s: $([ $fail = 0 ] && echo ALL PASSED || echo FAILED)"
exit $fail

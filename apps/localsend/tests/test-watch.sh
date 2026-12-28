#!/usr/bin/env bash
# shellcheck disable=SC2059  # the inputs are printf formats on purpose (\r\n, %%)
# Offline test of omarkable-localsend's bar watcher: feeds it terminal output in the format of the
# LocalSend CLI 1.19.x (color escapes, CRLF line ends, progress redraws without a newline) and checks
# the state it writes. Runs on macOS (bash 3.2) and Linux. Usage: apps/localsend/tests/test-watch.sh
set -u
H=$(cd "$(dirname "$0")/.." && pwd)/bin/omarkable-localsend
T=$(mktemp -d "${TMPDIR:-/tmp}/omk-ls-watch.XXXXXX")
trap 'rm -rf "$T"' EXIT
E=$'\e'
fail=0
check() { # name, expected state line (without the time), input
  printf '%s' "$3" | OMK_LOCALSEND_RUN_DIR=$T/run OMK_LOCALSEND_BAR_SIGNAL='' bash "$H" _watch
  got=$(cut -f1,3 "$T/run/state")
  if [ "$got" = "$2" ]; then echo "ok   $1"; else echo "FAIL $1: got '$got', want '$2'"; fail=1; fi
}
req="${E}[32mR${E}[39m Pixel 9\r\n  \r\n  Files (2, 1.5 MB):\r\n    a.pdf (1.0 MB)\r\n    b.txt (0.5 MB)\r\n  \r\n  Accept? Y/N/P (P = accept and pair)\r\n"
check "request waits for an answer" "pending	Pixel 9 2 files 1.5 MB" "$(printf "$req")"
check "accepted" "receiving	Pixel 9" "$(printf "$req${E}[32mR${E}[39m Pixel 9: You accepted\r\n")"
check "received behind progress redraws" "received	+2 Pixel 9" "$(printf "$req${E}[32mR${E}[39m Pixel 9: You accepted\r\nR Pixel 9 [==  ] 40%%${E}[1G${E}[2KR Pixel 9 [====] 99%%${E}[1G${E}[2K${E}[32mR${E}[39m Pixel 9: Received 2 files (1.5 MB, took 3s)\r\n")"
check "declined" "ready	" "$(printf "$req${E}[32mR${E}[39m Pixel 9: You declined\r\n")"
check "one file" "pending	Laptop 1 file 3 KB" "$(printf "R Laptop\r\n  \r\n  Files (1, 3 KB):\r\n    x (3 KB)\r\n  \r\n  Accept? Y/N\r\n")"
check "text message" "message	Laptop" "$(printf "R Laptop: Message received\r\n  hello\r\n")"
check "sender cancelled" "ready	" "$(printf "$req""R Pixel 9: Aborted by sender\r\n")"
exit "$fail"

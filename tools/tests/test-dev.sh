#!/usr/bin/env bash
# tools/tests/test-dev.sh: tools/dev.sh and tools/test-all.sh, the developer entry points, against a
# scratch copy of the repository with fake wrapped scripts. Runs on the Mac and on Linux, no tablet,
# no network; every dev.sh case runs under each bash found (macOS /bin/bash 3.2 and a bash 4+):
#   1. tools/test-all.sh: --list, every suite from the repository root, a pattern subset, a pattern
#      that matches nothing, the stop at the first failure, --keep-going, usage errors
#   2. dev.sh test: ALL GREEN only when the whole set passed, the suite's failure passed on
#   3. dev.sh sim: arguments handed to tools/sim/sim.sh unchanged (spaces kept), its exit status
#   4. dev.sh tablet: the dry run always first, then the sync only after --yes or a typed y (EOF and
#      n apply nothing), --dry-run, a failed dry run stops, options passed both times, usage errors
#   5. dev.sh setup: missing tools with the package manager's install hint (brew, apt-get, pacman),
#      the exit status, the simulator note off macOS, the submodule (present, skipped, failed fetch)
#   6. the docs: every suite of tools/test-all.sh is a row of the AGENTS.md table, the all-in-one
#      block the merge gate extracts (sed from 'All of the table' to 'ALL GREEN') calls test-all.sh
#      and ends in echo ALL GREEN, and docs/testing.md, AGENTS.md and CONTRIBUTING.md name dev.sh
# Exit 0 when every check passed.
set -u
REPO=$(cd "$(dirname "$0")/../.." && pwd -P)
T=$(mktemp -d "${TMPDIR:-/tmp}/omk-dev-test.XXXXXX")
T=$(cd "$T" && pwd -P)
trap 'rm -rf "$T"' EXIT
pass=0 fail=0
ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; [ $# -gt 1 ] && printf '     %s\n' "$2"; }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got [$2], want [$3]"; fi; }
has() { if grep -q -F -- "$2" "$3" 2>/dev/null; then ok "$1"; else bad "$1" "no '$2' in output: $(tail -n 3 "$3" 2>/dev/null | tr '\n' '|')"; fi; }
hasnt() { if grep -q -F -- "$2" "$3" 2>/dev/null; then bad "$1" "'$2' in output"; else ok "$1"; fi; }
G() { git -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c init.defaultBranch=main "$@"; }

for f in tools/dev.sh tools/test-all.sh; do
  [ -f "$REPO/$f" ] || { bad "$f exists"; echo "$pass passed, $fail failed"; exit 1; }
done

# --- the scratch repository: the real dev.sh and test-all.sh, fake wrapped scripts ---
R=$T/repo
mkdir -p "$R/tools/sim" "$R/device" "$T/s"
cp "$REPO/tools/dev.sh" "$REPO/tools/test-all.sh" "$R/tools/"
LOG=$T/calls.log
cat > "$R/tools/sim/sim.sh" <<'EOF'
#!/bin/sh
{ printf 'sim.sh'; for a in "$@"; do printf '|%s' "$a"; done; echo; } >> "$OMK_FAKE_LOG"
exit "${OMK_FAKE_RC:-0}"
EOF
cat > "$R/device/omk-sync.sh" <<'EOF'
#!/bin/sh
{ printf 'omk-sync.sh'; for a in "$@"; do printf '|%s' "$a"; done; echo; } >> "$OMK_FAKE_LOG"
case " $* " in *" --dry-run "*) exit "${OMK_FAKE_DRY_RC:-0}" ;; esac
exit "${OMK_FAKE_RC:-0}"
EOF
for n in a b c; do printf 'echo suite-%s >> "%s"\n' "$n" "$LOG" > "$T/s/ok-$n.sh"; done
printf 'echo suite-fail >> "%s"\nexit 7\n' "$LOG" > "$T/s/fail.sh"
printf 'pwd > "%s"\n' "$T/pwd.out" > "$T/s/where.sh"
chmod 755 "$R/tools/dev.sh" "$R/tools/test-all.sh" "$R/tools/sim/sim.sh" "$R/device/omk-sync.sh"
printf 'sh %s\nsh %s\nsh %s\n' "$T/s/ok-a.sh" "$T/s/ok-b.sh" "$T/s/ok-c.sh" > "$T/suites-ok"
printf 'sh %s\nsh %s\nsh %s\n' "$T/s/ok-a.sh" "$T/s/fail.sh" "$T/s/ok-c.sh" > "$T/suites-fail"
printf 'sh %s\n' "$T/s/where.sh" > "$T/suites-where"
G -C "$R" init -q
export OMK_FAKE_LOG=$LOG
calls() { if [ -f "$LOG" ]; then tr '\n' ' ' < "$LOG" | sed 's/ $//'; fi; }
reset_() { rm -f "$LOG" "$T/out"; }

# --- 1. tools/test-all.sh ---
TA=$R/tools/test-all.sh
reset_; OMK_TEST_ALL_SUITES=$T/suites-ok "$TA" --list > "$T/out" 2>&1
eq "test-all --list numbers the suites" "$(wc -l < "$T/out" | tr -d ' ')" "3"
has "test-all --list shows the command" " 2  sh $T/s/ok-b.sh" "$T/out"
eq "test-all --list runs nothing" "$(calls)" ""
reset_; OMK_TEST_ALL_SUITES=$T/suites-ok "$TA" > "$T/out" 2>&1; rc=$?
eq "test-all: every suite passes, exit 0" "$rc" "0"
eq "test-all: every suite ran, in order" "$(calls)" "suite-a suite-b suite-c"
has "test-all: the summary counts all of them" "test-all: all 3 suites passed" "$T/out"
reset_; (cd "$T" && OMK_TEST_ALL_SUITES=$T/suites-where "$TA" > "$T/out" 2>&1)
eq "test-all runs each suite from the repository root" "$(cat "$T/pwd.out" 2>/dev/null)" "$R"
reset_; OMK_TEST_ALL_SUITES=$T/suites-ok "$TA" ok-b > "$T/out" 2>&1; rc=$?
eq "test-all PATTERN: exit 0" "$rc" "0"
eq "test-all PATTERN: only the matching suite ran" "$(calls)" "suite-b"
has "test-all PATTERN: the summary says a subset ran" "1 of 3 suites run, all passed" "$T/out"
reset_; OMK_TEST_ALL_SUITES=$T/suites-ok "$TA" ok-a ok-c > "$T/out" 2>&1
eq "test-all with two patterns runs both" "$(calls)" "suite-a suite-c"
reset_; OMK_TEST_ALL_SUITES=$T/suites-ok "$TA" no-such-suite > "$T/out" 2>&1; rc=$?
eq "test-all: a pattern that matches nothing is a failure" "$rc" "1"
has "test-all: and says so" "no suite matches" "$T/out"
reset_; OMK_TEST_ALL_SUITES=$T/suites-fail "$TA" > "$T/out" 2>&1; rc=$?
eq "test-all: a failing suite fails the run" "$rc" "1"
eq "test-all: stops at the first failure" "$(calls)" "suite-a suite-fail"
has "test-all: names the failed suite and its exit status" "FAILED (exit 7)" "$T/out"
reset_; OMK_TEST_ALL_SUITES=$T/suites-fail "$TA" --keep-going > "$T/out" 2>&1; rc=$?
eq "test-all --keep-going: still exit 1" "$rc" "1"
eq "test-all --keep-going: runs the rest" "$(calls)" "suite-a suite-fail suite-c"
has "test-all --keep-going: lists the failure at the end" "[2/3] sh $T/s/fail.sh (exit 7)" "$T/out"
reset_; OMK_TEST_ALL_SUITES=$T/suites-ok "$TA" --bogus > "$T/out" 2>&1; rc=$?
eq "test-all: an unknown option is a usage error" "$rc" "2"
eq "test-all: and runs nothing" "$(calls)" ""
"$TA" --help > "$T/out" 2>&1; rc=$?
eq "test-all --help: exit 0" "$rc" "0"
has "test-all --help shows the usage" "tools/test-all.sh [--keep-going] [PATTERN ...]" "$T/out"

# --- 2 to 5. tools/dev.sh, under each bash found ---
BASHES=/bin/bash
for b in /opt/homebrew/bin/bash /usr/local/bin/bash /usr/bin/bash "$(command -v bash 2>/dev/null)"; do
  [ -n "$b" ] && [ -x "$b" ] || continue
  case " $BASHES " in *" $b "*) continue ;; esac
  [ "$("$b" -c 'echo $BASH_VERSINFO')" != "$(/bin/bash -c 'echo $BASH_VERSINFO')" ] || continue
  BASHES="$BASHES $b"
  break
done
[ -x /bin/bash ] || BASHES=$(command -v bash)

for B in $BASHES; do
  V=$("$B" -c 'echo ${BASH_VERSINFO[0]}.${BASH_VERSINFO[1]}')
  D() { "$B" "$R/tools/dev.sh" "$@"; }
  echo "--- tools/dev.sh under bash $V ($B)"

  reset_; D > "$T/out" 2>&1; rc=$?
  eq "bash $V: no command is a usage error" "$rc" "2"
  has "bash $V: and prints the usage" "tools/dev.sh setup" "$T/out"
  for h in help -h --help; do
    reset_; D "$h" > "$T/out" 2>&1; rc=$?
    eq "bash $V: dev.sh $h exits 0" "$rc" "0"
  done
  has "bash $V: the usage lists tablet" "tools/dev.sh tablet [--host H]" "$T/out"
  reset_; D bogus > "$T/out" 2>&1; rc=$?
  eq "bash $V: an unknown command is a usage error" "$rc" "2"
  has "bash $V: and names it" "unknown command: bogus" "$T/out"

  # 2. test
  reset_; OMK_TEST_ALL_SUITES=$T/suites-ok D test > "$T/out" 2>&1; rc=$?
  eq "bash $V: dev.sh test, all pass: exit 0" "$rc" "0"
  eq "bash $V: dev.sh test runs every suite" "$(calls)" "suite-a suite-b suite-c"
  eq "bash $V: dev.sh test ends with ALL GREEN" "$(tail -n 1 "$T/out")" "ALL GREEN"
  reset_; OMK_TEST_ALL_SUITES=$T/suites-fail D test > "$T/out" 2>&1; rc=$?
  eq "bash $V: dev.sh test, a failure: exit 1" "$rc" "1"
  hasnt "bash $V: dev.sh test, a failure: no ALL GREEN" "ALL GREEN" "$T/out"
  reset_; OMK_TEST_ALL_SUITES=$T/suites-ok D test ok-b > "$T/out" 2>&1; rc=$?
  eq "bash $V: dev.sh test PATTERN: exit 0" "$rc" "0"
  eq "bash $V: dev.sh test PATTERN runs the subset" "$(calls)" "suite-b"
  hasnt "bash $V: dev.sh test PATTERN: no ALL GREEN for a subset" "ALL GREEN" "$T/out"
  reset_; OMK_TEST_ALL_SUITES=$T/suites-ok D test --list > "$T/out" 2>&1
  hasnt "bash $V: dev.sh test --list: no ALL GREEN" "ALL GREEN" "$T/out"
  eq "bash $V: dev.sh test --list runs nothing" "$(calls)" ""
  reset_; OMK_TEST_ALL_SUITES=$T/suites-ok D test --keep-going > "$T/out" 2>&1
  eq "bash $V: dev.sh test --keep-going, all pass: ALL GREEN" "$(tail -n 1 "$T/out")" "ALL GREEN"

  # 3. sim
  reset_; D sim up > "$T/out" 2>&1; rc=$?
  eq "bash $V: dev.sh sim up" "$rc $(calls)" "0 sim.sh|up"
  reset_; D sim shot home-screen --out "$T/shots" > "$T/out" 2>&1
  eq "bash $V: dev.sh sim shot NAME" "$(calls)" "sim.sh|shot|home-screen|--out|$T/shots"
  reset_; D sim > "$T/out" 2>&1
  eq "bash $V: dev.sh sim alone shows sim.sh's commands" "$(calls)" "sim.sh|help"
  reset_; D sim exec "echo a  b" > "$T/out" 2>&1
  eq "bash $V: dev.sh sim keeps an argument with spaces whole" "$(calls)" "sim.sh|exec|echo a  b"
  reset_; OMK_FAKE_RC=3 D sim sync > "$T/out" 2>&1; rc=$?
  eq "bash $V: dev.sh sim returns sim.sh's status (3: not up)" "$rc" "3"
  reset_; D sim down > "$T/out" 2>&1
  eq "bash $V: dev.sh sim down" "$(calls)" "sim.sh|down"

  # 4. tablet
  reset_; D tablet --host omk-full --yes > "$T/out" 2>&1; rc=$?
  eq "bash $V: tablet --yes: exit 0" "$rc" "0"
  eq "bash $V: tablet --yes: the dry run, then the sync" "$(calls)" "omk-sync.sh|--dry-run|--host|omk-full omk-sync.sh|--host|omk-full"
  reset_; D tablet --host omk-full < /dev/null > "$T/out" 2>&1; rc=$?
  eq "bash $V: tablet, no answer (EOF): exit 0" "$rc" "0"
  eq "bash $V: tablet, no answer (EOF): only the dry run" "$(calls)" "omk-sync.sh|--dry-run|--host|omk-full"
  has "bash $V: tablet, no answer: says nothing was applied" "nothing applied" "$T/out"
  reset_; printf 'y\n' | D tablet --host omk-full > "$T/out" 2>&1; rc=$?
  eq "bash $V: tablet, answer y: the sync runs" "$rc $(calls)" "0 omk-sync.sh|--dry-run|--host|omk-full omk-sync.sh|--host|omk-full"
  reset_; printf 'n\n' | D tablet > "$T/out" 2>&1
  eq "bash $V: tablet, answer n: only the dry run" "$(calls)" "omk-sync.sh|--dry-run"
  reset_; D tablet --dry-run --yes > "$T/out" 2>&1; rc=$?
  eq "bash $V: tablet --dry-run: the dry run only, even with --yes" "$rc $(calls)" "0 omk-sync.sh|--dry-run"
  reset_; OMK_FAKE_DRY_RC=3 D tablet --yes > "$T/out" 2>&1; rc=$?
  eq "bash $V: tablet, no tablet reachable: exit 3" "$rc" "3"
  eq "bash $V: tablet, a failed dry run: no sync" "$(calls)" "omk-sync.sh|--dry-run"
  reset_; OMK_FAKE_RC=1 D tablet --yes > "$T/out" 2>&1; rc=$?
  eq "bash $V: tablet, the sync fails: its status" "$rc" "1"
  reset_; D tablet --apps --restart none --host a,b --yes > "$T/out" 2>&1
  eq "bash $V: tablet passes omk-sync's options both times" "$(calls)" "omk-sync.sh|--dry-run|--apps|--restart|none|--host|a,b omk-sync.sh|--apps|--restart|none|--host|a,b"
  reset_; D tablet --host > "$T/out" 2>&1; rc=$?
  eq "bash $V: tablet --host without a value: usage error" "$rc $(calls)" "2 "
  reset_; D tablet --restart "" --yes > "$T/out" 2>&1; rc=$?
  eq "bash $V: tablet --restart with an empty value: usage error" "$rc $(calls)" "2 "

  # 5. setup
  reset_; D setup --bogus > "$T/out" 2>&1; rc=$?
  eq "bash $V: setup with an unknown argument: usage error" "$rc" "2"
  reset_; env -u OMK_SIM_VM_HOST OMK_SIM_CONF="$T/no-sim.env" OMK_DEV_UNAME=Linux OMK_DEV_PM=apt-get \
    OMK_DEV_HIDE="node shellcheck" "$B" "$R/tools/dev.sh" setup --no-submodule > "$T/out" 2>&1; rc=$?
  eq "bash $V: setup, node missing: exit 1" "$rc" "1"
  has "bash $V: setup names node with apt's package" "install: sudo apt-get install nodejs" "$T/out"
  has "bash $V: setup lists shellcheck as optional" "optional  shellcheck" "$T/out"
  has "bash $V: setup on Linux: the simulator needs an Apple silicon Mac" "on an Apple silicon Mac: set OMK_SIM_VM_HOST" "$T/out"
  has "bash $V: setup --no-submodule says what the skip costs" "skipped (--no-submodule)" "$T/out"
  has "bash $V: setup sums up what is missing" "required item(s) missing" "$T/out"
  reset_; env -u OMK_SIM_VM_HOST OMK_SIM_CONF="$T/no-sim.env" OMK_DEV_UNAME=Linux OMK_DEV_PM=pacman \
    OMK_DEV_HIDE="node" "$B" "$R/tools/dev.sh" setup --no-submodule > "$T/out" 2>&1
  has "bash $V: setup's hint with pacman" "install: sudo pacman -S nodejs" "$T/out"
  reset_; env -u OMK_SIM_VM_HOST OMK_SIM_CONF="$T/no-sim.env" OMK_DEV_UNAME=Darwin OMK_DEV_PM=brew \
    OMK_DEV_HIDE="node limactl" "$B" "$R/tools/dev.sh" setup --no-submodule > "$T/out" 2>&1
  has "bash $V: setup's hint with Homebrew" "install: brew install node" "$T/out"
  has "bash $V: setup on macOS offers Lima for the simulator" "install: brew install lima" "$T/out"
  reset_; OMK_SIM_VM_HOST=vmhost OMK_DEV_UNAME=Linux OMK_DEV_PM=apt-get "$B" "$R/tools/dev.sh" setup --no-submodule > "$T/out" 2>&1
  has "bash $V: setup with OMK_SIM_VM_HOST: Lima there, not here" "the VM runs on vmhost over ssh" "$T/out"
  reset_; OMK_DEV_UNAME=Linux OMK_DEV_PM=apt-get "$B" "$R/tools/dev.sh" setup > "$T/out" 2>&1; rc=$?
  eq "bash $V: setup, the submodule fetch fails: exit 1" "$rc" "1"
  has "bash $V: setup reports the failed fetch" "git submodule update --init upstream/omarchy failed" "$T/out"
done

# The submodule present (a repository of its own at upstream/omarchy): setup reports it and, with
# nothing else missing, exits 0. The status must agree with the MISSING rows on any computer.
mkdir -p "$R/upstream/omarchy"
G -C "$R/upstream/omarchy" init -q
echo x > "$R/upstream/omarchy/f"
G -C "$R/upstream/omarchy" add f
G -C "$R/upstream/omarchy" commit -q -m pin
G -C "$R/upstream/omarchy" tag v0.0.1
reset_; OMK_SIM_VM_HOST=vmhost "$R/tools/dev.sh" setup > "$T/out" 2>&1; rc=$?
has "setup: the submodule present" "upstream/omarchy at v0.0.1" "$T/out"
if grep -q '^  MISSING' "$T/out"; then want=1; else want=0; fi
eq "setup: the exit status matches the MISSING rows" "$rc" "$want"

# --- 6. the docs ---
"$REPO/tools/test-all.sh" --list | sed 's/^ *[0-9]*  //' > "$T/suites"
n=0 missing=""
while IFS= read -r s; do
  n=$((n + 1))
  grep -q -F -- "| \`$s\` |" "$REPO/AGENTS.md" || missing="$missing [$s]"
done < "$T/suites"
eq "every suite of test-all.sh ($n) is a row of the AGENTS.md table" "${missing:-none}" "none"
# device/tests/test-display.py runs as groups of its classes, each well under the 360 s a test-all
# chunk may take: test-all.sh runs every group once and never the whole file, and every TestCase
# class is in exactly one group (--check-groups), so a new class cannot be left out.
TD="python3 device/tests/test-display.py"
groups=$(cd "$REPO" && $TD --groups 2>/dev/null | tr '\n' ' ')
eq "test-display.py has more than one group" "$(echo "$groups" | wc -w | awk '{print ($1 > 1) ? "yes" : "no"}')" "yes"
missing=""
for g in $groups; do
  c=$(grep -c -x -F -- "$TD --group $g" "$T/suites")
  [ "$c" = 1 ] || missing="$missing [$g: $c]"
done
eq "test-all.sh runs every group of test-display.py once" "${missing:-none}" "none"
extra=""
for g in $(grep -F -- "$TD --group " "$T/suites" | sed 's/.* --group //'); do
  case " $groups " in *" $g "*) ;; *) extra="$extra [$g]" ;; esac
done
eq "test-all.sh names no group test-display.py lacks" "${extra:-none}" "none"
eq "test-all.sh never runs test-display.py whole" "$(grep -c -x -F -- "$TD" "$T/suites")" "0"
if (cd "$REPO" && $TD --check-groups > "$T/out" 2>&1); then
  ok "every TestCase class of test-display.py is in exactly one group"
else
  bad "every TestCase class of test-display.py is in exactly one group" "$(tail -n 5 "$T/out" | tr '\n' '|')"
fi
sed -n '/All of the table/,/ALL GREEN/p' "$REPO/AGENTS.md" | grep -v '^```' | grep -v 'All of the' > "$T/chain.sh"
has "the merge gate's extraction calls tools/test-all.sh" "tools/test-all.sh" "$T/chain.sh"
eq "the merge gate's extraction ends in echo ALL GREEN" "$(grep -v '^ *$' "$T/chain.sh" | tail -n 1 | sed 's/.*&& *//')" "echo ALL GREEN"
if bash -n "$T/chain.sh" 2>/dev/null; then ok "the merge gate's extraction parses"; else bad "the merge gate's extraction parses"; fi
has "docs/testing.md points to tools/dev.sh test" "tools/dev.sh test" "$REPO/docs/testing.md"
has "AGENTS.md's Setup starts with tools/dev.sh setup" "tools/dev.sh setup" "$REPO/AGENTS.md"
has "CONTRIBUTING.md's setup points to tools/dev.sh setup" "tools/dev.sh setup" "$REPO/CONTRIBUTING.md"

if command -v shellcheck >/dev/null 2>&1; then
  if out=$(shellcheck -S warning "$REPO/tools/dev.sh" "$REPO/tools/test-all.sh" "$REPO/tools/tests/test-dev.sh" 2>&1); then
    ok "shellcheck -S warning: dev.sh, test-all.sh, this test"
  else
    bad "shellcheck -S warning: dev.sh, test-all.sh, this test" "$(printf '%s' "$out" | head -n 5 | tr '\n' '|')"
  fi
else
  echo "skip shellcheck not installed"
fi

echo "$pass passed, $fail failed"
[ "$fail" = 0 ]

#!/usr/bin/env bash
# run.sh: the battery bench from the computer. Copies the runner and the plan to the tablet, starts it
# detached (systemd-run, so a dropped SSH session cannot stop it), polls rarely, fetches the raw data to
# ~/.local/state/omarkable/bench/battery/DATE-BUILD-PLAN/ and writes the summary (aggregates only) to
# tools/bench/battery/results/DATE-BUILD-PLAN.json. The method and the controls: docs/battery-tests.md.
#   run.sh --plan quick|full|sleep|FILE [--host HOST] [--wifi [IP]] [--ssh-config FILE] [--epub FILE] [--pdf FILE]
#          [--osk-shown] [--poll SECS] [--no-wait] [--dry-run]
#   run.sh --ab SWITCH --workload none|typing|epub|pdf --minutes N --cycles K [--profile P] [--light L]
#          [--period S] [...]    (--period: seconds between page turns, epub and pdf, default 10)
#          A/B: A B A B ... with a 30 s settle after each toggle, measured by the coulomb counter; SWITCH is a
#          developer switch (NAME: A off, B on), profile:X,Y, light:X,Y or display:KEY:X,Y; put back as found.
#          `battbench.py size --target-mw D` says how many cycles a precision needs.
#   run.sh --status ID | --fetch ID | --stop ID   [--host HOST] [--wifi [IP]]
# --wifi: SSH over Wi-Fi with the ssh config that holds the host's alias (--ssh-config FILE, else
# $OMK_SYNC_SSH_CONFIG, else `git config omarkable.sshConfig`, as device/omk-sync.sh) and the IP= line of
# ~/.config/omarkable/wake.conf (or IP).
# Books: --epub/--pdf, else bench.epub and bench.pdf in the state folder's books/; the epub defaults to the
# tablet's starter book. Only their hash and size reach the summary. --osk-shown: the on-screen keyboard is
# up; the runner hides it for the run and shows it again at the end.
# MIT License, part of omarkable (https://github.com/peconi/omarkable).
set -u
HERE=$(cd "$(dirname "$0")" && pwd -P)
REPO=$(cd "$HERE/../../.." && pwd -P)
STATE=${OMK_BENCH_STATE:-$HOME/.local/state/omarkable/bench/battery}
RESULTS=${OMK_BENCH_RESULTS:-$HERE/results}
SSH_CONFIG=${OMK_SYNC_SSH_CONFIG:-}
HOST=omk-full WIFI=0 IP="" PLAN="" EPUB="" PDF="" POLL=300 WAIT=1 DRY=0 ACTION=start ID="" OSKARG=""
AB="" WL=none MIN=5 CYC=15 PROF=balanced LIGHT=off PERIOD=""
die() { echo "run.sh: $*" >&2; exit 2; }
while [ $# -gt 0 ]; do
  case $1 in
    --plan) PLAN=${2:-}; shift ;;
    --host) HOST=${2:-}; shift ;;
    --wifi) WIFI=1; case ${2:-} in [0-9]*) IP=$2; shift ;; esac ;;
    --ssh-config) SSH_CONFIG=${2:-}; shift ;;
    --epub) EPUB=${2:-}; shift ;;
    --pdf) PDF=${2:-}; shift ;;
    --poll) POLL=${2:-}; shift ;;
    --no-wait) WAIT=0 ;;
    --osk-shown) OSKARG=--osk-shown ;;
    --ab) AB=${2:-}; shift ;;
    --workload) WL=${2:-}; shift ;;
    --minutes) MIN=${2:-}; shift ;;
    --cycles) CYC=${2:-}; shift ;;
    --profile) PROF=${2:-}; shift ;;
    --light) LIGHT=${2:-}; shift ;;
    --period) PERIOD=${2:-}; shift; case $PERIOD in ''|*[!0-9]*) die "--period SECS (a whole number)" ;; esac ;;
    --dry-run) DRY=1 ;;
    --status|--fetch|--stop) ACTION=${1#--}; ID=${2:-}; shift ;;
    -h|--help) sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown argument $1 (--help)" ;;
  esac
  shift
done
case $POLL in ''|*[!0-9]*) die "--poll SECS" ;; esac

SSH=(ssh -o ConnectTimeout=10 -o ServerAliveInterval=15)
SCP=(scp -q -o ConnectTimeout=10)
if [ "$WIFI" = 1 ]; then
  [ -n "$IP" ] || IP=$(sed -n 's/^IP=//p' "$HOME/.config/omarkable/wake.conf" 2>/dev/null | head -n 1)
  [ -n "$IP" ] || die "--wifi: no IP (give one, or IP= in ~/.config/omarkable/wake.conf)"
  [ -n "$SSH_CONFIG" ] || SSH_CONFIG=$(git -C "$REPO" config --type=path --get omarkable.sshConfig 2>/dev/null)
  [ -n "$SSH_CONFIG" ] && [ -r "$SSH_CONFIG" ] ||
    die "--wifi needs the ssh config with the $HOST alias: --ssh-config FILE, OMK_SYNC_SSH_CONFIG or git config omarkable.sshConfig"
  SSH+=(-F "$SSH_CONFIG" -o "HostName=$IP")
  SCP+=(-F "$SSH_CONFIG" -o "HostName=$IP")
fi
r() { if [ "$DRY" = 1 ]; then echo "${SSH[*]} $HOST $*"; else "${SSH[@]}" "$HOST" "$@"; fi; }
cpto() { if [ "$DRY" = 1 ]; then echo "${SCP[*]} $* $HOST:$RD/"; else "${SCP[@]}" "$@" "$HOST:$RD/"; fi; }
# one file under a fixed name on the tablet (a book: its own name never reaches the tablet or a remote shell)
cpas() { if [ "$DRY" = 1 ]; then echo "${SCP[*]} $1 $HOST:$RD/$2"; else "${SCP[@]}" "$1" "$HOST:$RD/$2"; fi; }

fetch() {
  local st tmp build day dest name
  st=$(r "cat $RD/out/state 2>/dev/null")
  case $st in *running*|*starting*) [ "$DRY" = 1 ] || die "$ID is still running: $st" ;; esac
  mkdir -p "$STATE"
  tmp="$STATE/.fetch-$ID"
  if [ "$DRY" = 1 ]; then echo "scp -r $HOST:$RD/out $tmp"; return 0; fi
  rm -rf "$tmp"
  "${SCP[@]}" -r "$HOST:$RD/out" "$tmp" || die "fetch failed"
  build=$(python3 -c 'import json,re,sys; m=json.load(open(sys.argv[1])); print(re.sub(r"[^A-Za-z0-9._+-]", "_", m.get("build") or "unknown"))' "$tmp/meta.json")
  day=$(python3 -c 'import json,sys; print((json.load(open(sys.argv[1])).get("date") or "")[:10])' "$tmp/meta.json")
  name="$day-$build-${ID##*-}"
  dest="$STATE/$name"
  [ -e "$dest" ] && dest="$dest-${ID%%-*}"
  mv "$tmp" "$dest"
  mkdir -p "$RESULTS"
  python3 "$HERE/battbench.py" analyze "$dest" --json "$dest/summary.json" || die "analyze failed (raw data in $dest)"
  cp "$dest/summary.json" "$RESULTS/$name.json"
  r "rm -rf $RD"
  echo "raw: $dest"
  echo "summary: $RESULTS/$name.json (commit it; compare: battbench.py compare BASELINE.json $RESULTS/$name.json)"
}

if [ "$ACTION" != start ]; then
  case $ID in ''|*[!A-Za-z0-9-]*) die "not a run ID: '$ID' (DATE-PLAN, as run.sh printed it)" ;; esac
  RD=/tmp/omk-battbench/$ID
  case $ACTION in
    status) r "cat $RD/out/state; tail -n 3 $RD/out/phases.txt" ;;
    stop) r "systemctl kill --signal=SIGTERM omk-battbench-$ID" ;;
    fetch) fetch ;;
  esac
  exit
fi

if [ -n "$AB" ]; then
  # every word reaches the tablet's root command line: lowercase words only, then the parser's own checks
  for w in "$AB" "$WL" "$MIN" "$CYC" "$PROF" "$LIGHT"; do
    case $w in ''|*[!a-z0-9:,_.-]*) die "--ab: not a word: '$w'" ;; esac
  done
  PERARG=(); [ -n "$PERIOD" ] && PERARG=(--period "$PERIOD")
  SCHED=$(python3 "$HERE/battbench.py" ab-plan "$AB" --workload "$WL" --minutes "$MIN" --cycles "$CYC" \
    --profile "$PROF" --light "$LIGHT" ${PERARG[@]+"${PERARG[@]}"}) || die "--ab $AB does not parse"
  printf '%s\n' "$SCHED"
  SUMMARY=$(printf '%s\n' "$SCHED" | tail -n 1)
  PNAME=ab-$(printf '%s' "$AB" | tr -c 'a-z0-9-' '-')
  PF=""
else
[ -n "$PLAN" ] || die "--plan quick|full|sleep|FILE (or --ab SWITCH)"
[ -z "$PERIOD" ] || die "--period is for --ab; a plan sets period=S on its phases"
case $PLAN in */*|*.plan) PF=$PLAN ;; *) PF="$HERE/plans/$PLAN.plan" ;; esac
[ -f "$PF" ] || die "no plan $PF"
python3 "$HERE/battbench.py" plan --check "$PF" >/dev/null || die "plan $PF does not parse"
PNAME=$(basename "$PF" .plan | tr -c 'A-Za-z0-9-\n' '-')
SUMMARY=$(python3 "$HERE/plan.py" "$PF" | tail -n 1)
fi
SHA=$(git -C "$REPO" rev-parse --short=12 HEAD 2>/dev/null)
[ -n "$(git -C "$REPO" status --porcelain 2>/dev/null)" ] && SHA="$SHA-dirty"
ID=$(date +%Y%m%d%H%M%S)-$PNAME
RD=/tmp/omk-battbench/$ID
if [ -n "$AB" ]; then
  ARGS=(run --ab "$AB" --workload "$WL" --minutes "$MIN" --cycles "$CYC" --profile "$PROF" --light "$LIGHT"
        ${PERARG[@]+"${PERARG[@]}"} --out "$RD/out" --sha "$SHA")
  FILES=("$HERE/runner.py" "$HERE/plan.py")
  need() { [ "$WL" = "$1" ]; }
else
  ARGS=(run "$RD/$PNAME.plan" --out "$RD/out" --sha "$SHA")
  FILES=("$HERE/runner.py" "$HERE/plan.py" "$PF")
  need() { grep -v '^ *#' "$PF" | awk '{print $4}' | grep -qx "$1"; }
fi
BOOKS=() KINDS=()
# The epub: the tablet's own starter book (Pride and Prejudice, Standard Ebooks) unless one is given.
for kind in epub pdf; do
  need "$kind" || continue
  f=$EPUB; [ "$kind" = pdf ] && f=$PDF
  [ -n "$f" ] || f="$STATE/books/bench.$kind"
  if [ ! -f "$f" ]; then
    [ "$kind" = epub ] && continue
    [ "$DRY" = 1 ] || die "the plan pages a pdf: --pdf FILE (or $STATE/books/bench.pdf)"
  fi
  BOOKS+=("$f")
  KINDS+=("$kind")
  ARGS+=(--"$kind" "$RD/bench.$kind")
done
r "mkdir -p $RD" || die "no SSH to $HOST"
cpto "${FILES[@]}" || die "copy failed"
i=0
while [ "$i" -lt "${#BOOKS[@]}" ]; do   # the books under a fixed name: no file name of his reaches the tablet's logs
  cpas "${BOOKS[$i]}" "bench.${KINDS[$i]}" || die "copy of the ${KINDS[$i]} failed"
  i=$((i + 1))
done
r "systemd-run --unit omk-battbench-$ID --collect --quiet python3 $RD/runner.py ${ARGS[*]} $OSKARG" || die "start failed"
echo "started $ID ($SUMMARY)"
[ "$WAIT" = 1 ] && [ "$DRY" = 0 ] || { echo "later: run.sh --status $ID, run.sh --fetch $ID"; exit 0; }
while sleep "$POLL"; do
  st=$(r "cat $RD/out/state 2>/dev/null")
  echo "$(date +%H:%M) $st"
  case $st in *done*|*aborted*|*refused*) break ;; esac
done
fetch

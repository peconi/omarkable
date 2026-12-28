#!/usr/bin/env bash
# tools/version.sh: the omarkable version of this checkout, vTRAIN.N-SHA7 (for example v1.0.612-3eae645):
#   TRAIN  the repo-root file TRAIN (one line, MAJOR.MINOR or MAJOR.MINOR.PATCH); it changes only on
#          the owner's word
#   N      `git rev-list --count HEAD` (plus the repo-root file NBASE if present), the only part
#          that grows with every commit
#   SHA7   `git rev-parse --short=7 HEAD`
#   -dirty after it while tracked files differ from HEAD (untracked files do not count)
# A copy without .git (a release download) reads the VERSION file at its root instead, which the
# release packer writes; a copy with neither has no version (exit 1). The host installer and the dev
# loop write this line into the payload's VERSION file, the one source every consumer on the tablet
# reads (docs/install.md "Versions").
#
#   tools/version.sh               v1.0.612-3eae645 (v1.0.612-3eae645-dirty with uncommitted changes)
#   tools/version.sh --train       1.0
#   tools/version.sh --n           612
#   tools/version.sh --sha         3eae645
#   tools/version.sh --id          1.0.612 (os-release VERSION_ID)
#   tools/version.sh --json        {"version":"v1.0.612-3eae645","train":"1.0","n":612,"sha":"3eae645","id":"1.0.612","dirty":false}
#   tools/version.sh --write FILE  write the version line to FILE (only when it differs), print it
#   --strict                       with any of the above: refuse a dirty tree (exit 1)
# Exit: 0 printed, 1 no version (or dirty with --strict), 2 usage.
set -u
REPO=$(cd "$(dirname "$0")/.." && pwd -P)
WHAT=version STRICT=0 OUT=
usage() { sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'; }
while [ $# -gt 0 ]; do
  case $1 in
    --train | --n | --sha | --id | --json) WHAT=${1#--} ;;
    --write) [ $# -ge 2 ] || { usage >&2; exit 2; }; WHAT=write OUT=$2; shift ;;
    --strict) STRICT=1 ;;
    -h | --help) usage; exit 0 ;;
    *) echo "version.sh: unknown argument $1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done
die() { echo "version.sh: $*" >&2; exit 1; }

train='' n='' sha='' dirty=0
if [ -e "$REPO/.git" ]; then
  # A checkout (or a worktree: .git is a file there). Never another repository's history: a copy
  # unpacked inside some other checkout has no .git of its own and takes the branch below.
  command -v git >/dev/null 2>&1 || die "$REPO is a git checkout but git is not installed"
  top=$(git -C "$REPO" rev-parse --show-toplevel 2>/dev/null) || die "git cannot read $REPO"
  [ "$(cd "$top" && pwd -P)" = "$REPO" ] || die "git's top level ($top) is not $REPO"
  train=$(tr -d ' \t\r\n' < "$REPO/TRAIN" 2>/dev/null)
  [[ $train =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || die "no MAJOR.MINOR train in $REPO/TRAIN ('$train')"
  n=$(git -C "$REPO" rev-list --count HEAD 2>/dev/null) || die "no commit in $REPO"
  # NBASE (optional, one integer): commits before this history began. A fresh-history export
  # (the public repos at launch) writes the old count there, so N keeps growing past the beta.
  if [ -f "$REPO/NBASE" ]; then
    base=$(tr -d ' \t\r\n' < "$REPO/NBASE")
    [[ $base =~ ^[0-9]+$ ]] || die "NBASE is not a whole number ('$base')"
    n=$((n + base))
  fi
  sha=$(git -C "$REPO" rev-parse --short=7 HEAD 2>/dev/null) || die "no commit in $REPO"
  [ "$(git -C "$REPO" rev-parse --is-shallow-repository 2>/dev/null)" = true ] &&
    echo "version.sh: warning: a shallow clone; N counts only the fetched commits (git fetch --unshallow)" >&2
  [ -n "$(git -C "$REPO" status --porcelain --untracked-files=no 2>/dev/null)" ] && dirty=1
else
  line=$(head -n 1 "$REPO/VERSION" 2>/dev/null) || line=
  [ -n "$line" ] || die "$REPO is not a git checkout and has no VERSION file"
  re='^v([0-9]+\.[0-9]+(\.[0-9]+)?)\.([0-9]+)-([0-9a-f]{7,40})(-dirty)?$'
  [[ $line =~ $re ]] || die "$REPO/VERSION is not a version: '$line'"
  train=${BASH_REMATCH[1]} n=${BASH_REMATCH[3]} sha=${BASH_REMATCH[4]}
  [ -n "${BASH_REMATCH[5]}" ] && dirty=1
fi
[ "$STRICT" = 1 ] && [ "$dirty" = 1 ] && die "the tree has uncommitted changes (v$train.$n-$sha-dirty); commit or stash them"

version="v$train.$n-$sha"
[ "$dirty" = 1 ] && version="$version-dirty"
case $WHAT in
  version) echo "$version" ;;
  train) echo "$train" ;;
  n) echo "$n" ;;
  sha) echo "$sha" ;;
  id) echo "$train.$n" ;;
  json)
    d=false; [ "$dirty" = 1 ] && d=true
    printf '{"version":"%s","train":"%s","n":%s,"sha":"%s","id":"%s","dirty":%s}\n' "$version" "$train" "$n" "$sha" "$train.$n" "$d" ;;
  write)
    if [ "$(cat "$OUT" 2>/dev/null)" != "$version" ]; then
      printf '%s\n' "$version" > "$OUT.omk-new" && mv -f "$OUT.omk-new" "$OUT" || die "cannot write $OUT"
    fi
    echo "$version" ;;
esac

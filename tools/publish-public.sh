#!/usr/bin/env bash
# tools/publish-public.sh: the maintainers' release push. omarkable is developed in a private repository
# and each release goes to the public repository as ONE new commit on top of the public main: its only
# parent is the public main (none for the very first one) and its tree is the development main's tree,
# plus NBASE (below). No commit of the development history is ever pushed. Dry run by default.
# docs/publishing.md has the whole workflow.
#
#   tools/publish-public.sh [publish] [options]   build the commit, scan and check it, print the push
#                                                 (pushes only with --execute)
#   tools/publish-public.sh incoming [options]    public commits since the last publish (merged pull
#                                                 requests) and the commands that bring each one back
#   tools/publish-public.sh image [options]       finish a release whose base image failed: bake, publish,
#                                                 attach and verify it (tools/image/release.sh all)
# Options:
#   --repo DIR        the development checkout (default: the repository this script is in)
#   --ref REF         what to publish (default: main; a gated main, every test green)
#   --remote NAME     the public remote in that checkout (default: public)
#   --branch NAME     the public branch (default: main)
#   --name NAME       the subject's name (default: the public repository's name from the remote URL)
#   --version VER     the release's version (default: v<TRAIN>.<N> when the tree has tools/version.sh,
#                     N the build number the published tree's tools/version.sh gives)
#   --tag TAG         the release tag (default: VER, so v1.0.870)
#   --title TITLE     the release title and the commit's subject (default: "<name> 1.0.870" for a
#                     v<TRAIN>.<N> version, "<name> VER" for any other, such as the kernel's v6.12.49-omkN)
#   --release         also create the GitHub release (the default for a v<TRAIN>.<N> version)
#   --no-release      push only (the default for a given --version, such as the kernel's)
#   --gh-repo O/R     the GitHub repository of the release (default $OMK_PUBLISH_GH_REPO, else from the
#                     public remote's URL); gh is $OMK_PUBLISH_GH, else gh
#   --changelog FILE  the commit body, a short changelog (default: the development commit subjects since
#                     the last publish, one "- " line each, shown in the dry run for review)
#   --scanner PATH    the maintainers' leak scanner, run over the candidate with every pass (history,
#                     blobs, identity, gitleaks); default $OMK_PUBLISH_SCANNER, else
#                     ../tools/leak-scan/scan.sh beside the checkout. Required: no scanner, no publish.
#   --scan-opts OPTS  extra options for the scanner (for example --no-ocr)
#   --initial         the public repository is empty: the first commit, without a parent
#   --execute         push the commit: git push REMOTE SHA:refs/heads/BRANCH, a plain fast-forward
#   --keep DIR        leave the scanned candidate clone in DIR (default: removed)
#   --docs-only       publish only the documentation (README.md and docs/) of REF on top of the public
#                     main: every other file stays the public main's, the build number stays the same
#                     (NBASE), no tag, no release; every check and the scan run as for a release
#   --no-image REASON a small release (a one-line fix, notes) without a new base image; the release
#                     notes and the image ledger record REASON. A documentation-only publish never builds one.
#
# The base image (docs/publishing.md): a release of a tree with tools/image/release.sh bakes, publishes,
# attaches and verifies the image of its version right after its GitHub release, from a fresh clone of
# the public commit ($OMK_PUBLISH_IMAGE, else tools/image/release.sh, `all --execute`); the dry run
# checks its setup (`release.sh check`). When that step fails the release is not finished: the checkout
# records it, every later publish refuses, and `tools/publish-public.sh image` finishes it. Every release
# adds a line to the image ledger beside the checkout's git data (publish-REMOTE-images.ledger): the image
# it shipped, or no-image and the reason.
#
# NBASE: tools/version.sh counts commits (N in vTRAIN.N), and the public history has far fewer than the
# development one. When the tree's tools/version.sh reads NBASE, the published tree gets an NBASE that
# makes the public N equal the development N of the same source, and never lower than the public main's.
# A release IS a build: its tag is v<TRAIN>.<N> (v1.0.870), N the build number every tablet shows
# (omarkable 1.0.870), and the tag must be above every numbered release tag of the public remote and
# GitHub's Latest in version order (v1.0.870 is above the beta's v1.0.7; v1.0.10 is above v1.0.9).
# With --execute the push comes first, then `gh release create TAG --target COMMIT --latest` with the
# changelog as its notes (the tag is made on GitHub; no second git push).
# Exit: 0 clean dry run or pushed; 1 refused (a scan finding or a failed check); 2 usage or setup error.
# MIT License, part of omarkable (https://github.com/peconi/omarkable).

set -u
export LC_ALL=C

die() { printf 'publish-public: %s\n' "$*" >&2; exit 2; }
say() { printf '%s\n' "$*"; }
okl() { printf '  ok    %s\n' "$*"; }
bad() { printf '  FAIL  %s\n' "$*"; FAILS=$((FAILS + 1)); }

here=$(cd "$(dirname "$0")" && pwd -P)
CMD=publish
case ${1:-} in publish | incoming | image) CMD=$1; shift ;; esac
REPO="" REF=main REMOTE=public BRANCH=main NAME="" VERSION="" CHANGELOG="" SCANNER=${OMK_PUBLISH_SCANNER:-}
SCAN_OPTS="" INITIAL=0 DOCS_ONLY=0 NO_IMAGE="" EXECUTE=0 KEEP="" TAG="" TITLE="" RELEASE="" GHREPO=${OMK_PUBLISH_GH_REPO:-} GH=${OMK_PUBLISH_GH:-gh}
while [ $# -gt 0 ]; do
  case $1 in
    --repo | --ref | --remote | --branch | --name | --version | --changelog | --scanner | --scan-opts | --keep | \
      --tag | --title | --gh-repo)
      [ $# -ge 2 ] || die "$1 needs a value"
      case $1 in
        --tag) TAG=$2 ;; --title) TITLE=$2 ;; --gh-repo) GHREPO=$2 ;;
        --repo) REPO=$2 ;; --ref) REF=$2 ;; --remote) REMOTE=$2 ;; --branch) BRANCH=$2 ;; --name) NAME=$2 ;;
        --version) VERSION=$2 ;; --changelog) CHANGELOG=$2 ;; --scanner) SCANNER=$2 ;; --scan-opts) SCAN_OPTS=$2 ;;
        --keep) KEEP=$2 ;;
      esac
      shift ;;
    --initial) INITIAL=1 ;;
    --docs-only) DOCS_ONLY=1 ;;
    --no-image)
      [ $# -ge 2 ] && [ -n "$(printf '%s' "$2" | tr -d ' \t')" ] || die "--no-image needs its reason (a one-line fix, notes): it goes into the release notes and the image ledger"
      case $2 in -*) die "--no-image needs its reason, not an option ($2)" ;; esac
      NO_IMAGE=$(printf '%s' "$2" | tr '\n\r' '  '); shift ;;
    --release) RELEASE=1 ;;
    --no-release) RELEASE=0 ;;
    --execute) EXECUTE=1 ;;
    -h | --help) sed -n '2,/^# MIT License/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown option: $1 (see --help)" ;;
  esac
  shift
done
[ -n "$REPO" ] || REPO=$(git -C "$here" rev-parse --show-toplevel 2>/dev/null) || die "not inside a git checkout (use --repo)"
REPO=$(cd "$REPO" 2>/dev/null && pwd -P) || die "no such folder: $REPO"
g() { git -C "$REPO" "$@"; }
g rev-parse --git-dir > /dev/null 2>&1 || die "$REPO is not a git checkout"
url=$(g remote get-url "$REMOTE" 2>/dev/null) || die "no remote '$REMOTE' in $REPO (git remote add $REMOTE <public URL>)"
[ "$(g remote get-url origin 2>/dev/null)" = "$url" ] && die "remote '$REMOTE' is the same URL as origin: the public remote must be its own repository"
[ -n "$NAME" ] || NAME=$(basename "${url%.git}")
IMG_TOOL=${OMK_PUBLISH_IMAGE:-$REPO/tools/image/release.sh}
# ledger TAG WHAT...: one line per release in the image ledger (never in the tree)
ledger() { printf '%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" >> "$(g rev-parse --absolute-git-dir)/publish-$REMOTE-images.ledger"; }

# run_image TAG SHA VERSION: the release's base image (bake, publish, attach, verify). On failure the
# release stays recorded as waiting for its image and every later publish refuses until `image` ran.
run_image() {
  local k
  g config "publish.$REMOTE.pendingImage" "$1"; g config "publish.$REMOTE.pendingImageSha" "$2"
  if [ -n "$3" ]; then g config "publish.$REMOTE.pendingImageVersion" "$3"; else g config --unset "publish.$REMOTE.pendingImageVersion" 2>/dev/null; fi
  local how=(all --execute --sha "$2" --tag "$1" ${3:+--version "$3"} --repo-url "$url")
  [ "$3" = carry ] && how=(carry --execute --tag "$1")
  say "base image: $IMG_TOOL ${how[*]}"
  if bash "$IMG_TOOL" "${how[@]}"; then
    for k in pendingImage pendingImageSha pendingImageVersion; do g config --unset "publish.$REMOTE.$k" 2>/dev/null; done
    g config "publish.$REMOTE.lastImage" "$1"
    [ "$3" = carry ] || ledger "$1" image "${3:-of $2}"
    say "base image: done; release $1 is complete"
    return 0
  fi
  say "REFUSED: release $1 is out, but its base image is not. Fix the cause above, then: $0 image"
  return 1
}
if [ "$CMD" = image ]; then
  ptag=$(g config --get "publish.$REMOTE.pendingImage" 2>/dev/null || true)
  [ -n "$ptag" ] || { say "no release is waiting for its base image"; exit 0; }
  [ -n "$(g ls-remote --tags "$REMOTE" "refs/tags/$ptag" 2>/dev/null)" ] || {
    say "the GitHub release $ptag does not exist yet: create it first (the command the failed run printed), then rerun"; exit 1; }
  run_image "$ptag" "$(g config --get "publish.$REMOTE.pendingImageSha")" "$(g config --get "publish.$REMOTE.pendingImageVersion" 2>/dev/null || true)" || exit 1
  exit 0
fi

# fetch the public branch into FETCH_HEAD; PUB is its commit, empty when the branch does not exist
fetch_public() {
  PUB=""
  if [ -n "$(g ls-remote --heads "$REMOTE" "refs/heads/$BRANCH" 2>/dev/null)" ]; then
    g fetch -q --no-tags "$REMOTE" "refs/heads/$BRANCH" || die "git fetch $REMOTE $BRANCH failed"
    PUB=$(g rev-parse --verify -q 'FETCH_HEAD^{commit}') || die "no commit in FETCH_HEAD"
  else
    g ls-remote "$REMOTE" > /dev/null 2>&1 || die "cannot reach the public remote '$REMOTE' ($url)"
  fi
}

if [ "$CMD" = incoming ]; then
  fetch_public
  [ -n "$PUB" ] || { say "the public $BRANCH does not exist yet: nothing incoming"; exit 0; }
  last=$(g config --get "publish.$REMOTE.lastPublic" 2>/dev/null || true)
  if [ -z "$last" ] || ! g cat-file -e "$last^{commit}" 2>/dev/null; then
    say "no recorded publish for '$REMOTE' in this checkout; listing the last 20 public commits"
    range=$PUB; lim="-n 20"
  else
    range="$last..$PUB"; lim=""
  fi
  # shellcheck disable=SC2086
  list=$(g log --first-parent $lim --format='%H %P' $range)
  [ -n "$list" ] || { say "nothing incoming: the public $BRANCH is the last publish ($(g rev-parse --short=7 "$PUB"))"; exit 0; }
  say "Public commits since the last publish (newest first). Bring each one back into the development"
  say "main, oldest first, then gate and publish as usual (the next publish builds on top of them):"
  printf '%s\n' "$list" | while read -r sha _ p2; do
    subj=$(g log -1 --format='%s (%an)' "$sha")
    if [ -n "${p2:-}" ]; then say "  git cherry-pick -x -m 1 $(g rev-parse --short=12 "$sha")   # merge: $subj"
    else say "  git cherry-pick -x $(g rev-parse --short=12 "$sha")   # $subj"; fi
  done
  say "Or as a patch: git format-patch -1 --stdout <sha> | git am -3 (for a merge: git diff <sha>^1 <sha> | git apply -3)."
  exit 0
fi

# ---------------- publish ----------------
FAILS=0
SRC=$(g rev-parse --verify -q "$REF^{commit}") || die "no commit '$REF' in $REPO"
TREE=$(g rev-parse "$SRC^{tree}")
if [ -z "$SCANNER" ]; then
  [ -x "$REPO/../tools/leak-scan/scan.sh" ] && SCANNER=$REPO/../tools/leak-scan/scan.sh
fi
[ -n "$SCANNER" ] && [ -x "$SCANNER" ] || die "no leak scanner (--scanner PATH or OMK_PUBLISH_SCANNER): nothing is published without the full scan"
fetch_public
pimg=$(g config --get "publish.$REMOTE.pendingImage" 2>/dev/null || true)
if [ -n "$pimg" ]; then
  say "release $pimg is waiting for its base image: finish it first with $0 image"
  exit 1
fi
if [ "$INITIAL" = 1 ]; then
  [ -z "$PUB" ] || die "--initial, but the public $BRANCH already exists ($(g rev-parse --short=7 "$PUB"))"
else
  [ -n "$PUB" ] || die "the public $BRANCH does not exist: the first publish takes --initial"
fi
# --docs-only: the public main's tree with the documentation paths (README.md, docs/) taken from REF.
# Nothing else of REF goes out (code merged since the last release stays private until its release).
DOCS_PATHS="README.md docs"
CODE=$SRC
if [ "$DOCS_ONLY" = 1 ]; then
  [ "$INITIAL" = 0 ] || die "--docs-only and --initial do not go together: the first publish is a release"
  [ "$RELEASE" != 1 ] || die "--docs-only publishes no release (drop --release)"
  [ -z "$VERSION$TAG" ] || die "--docs-only takes no --version or --tag: the build number stays the public main's"
  RELEASE=0 CODE=$PUB
  didx=$(mktemp "${TMPDIR:-/tmp}/publish-docs.XXXXXX") || die "mktemp failed"
  # shellcheck disable=SC2086  # the path list, split on purpose
  { GIT_INDEX_FILE=$didx g read-tree "$PUB^{tree}" &&
    GIT_INDEX_FILE=$didx g ls-files -z -- $DOCS_PATHS | GIT_INDEX_FILE=$didx g update-index -z --force-remove --stdin &&
    g ls-tree -r "$SRC" -- $DOCS_PATHS | GIT_INDEX_FILE=$didx g update-index --index-info &&
    TREE=$(GIT_INDEX_FILE=$didx g write-tree); } || { rm -f "$didx"; die "could not build the documentation tree"; }
  rm -f "$didx"
  if [ "$TREE" = "$(g rev-parse "$PUB^{tree}")" ]; then
    say "nothing to publish: the public $BRANCH ($(g rev-parse --short=7 "$PUB")) already has $REF's documentation"
    exit 0
  fi
  say "documentation only: README.md and docs/ from $REF ($(g rev-parse --short=7 "$SRC")), every other file the public $BRANCH's"
  g diff --stat "$PUB^{tree}" "$TREE" | sed 's/^/  | /'
fi
say "publish-public: $([ "$EXECUTE" = 1 ] && echo "PUBLISH" || echo "DRY RUN") $REPO $REF ($(g rev-parse --short=7 "$SRC")) to $url $BRANCH"

# never on top of development history: the public main must share no commit with it
if [ -n "$PUB" ]; then
  if [ -n "$(g merge-base "$PUB" "$SRC" 2>/dev/null)" ]; then
    bad "the public $BRANCH shares history with $REF (merge base $(g merge-base "$PUB" "$SRC" | cut -c1-7)): refusing"
    exit 1
  fi
  okl "the public $BRANCH ($(g rev-parse --short=7 "$PUB"), $(g rev-list --count "$PUB") commits) shares no commit with $REF"
  # The public commits since the last publish (pull requests merged there; GitHub's merge commits aside)
  # must be in REF already: the release replaces the public tree with REF's, so it would undo any other.
  # A commit is in REF when REF's history names it (cherry-pick -x) or holds the same change (git cherry).
  lastpub=$(g config --get "publish.$REMOTE.lastPublic" 2>/dev/null || true)
  if [ -n "$lastpub" ] && g cat-file -e "$lastpub^{commit}" 2>/dev/null; then
    inc=$(g rev-list --no-merges "$lastpub..$PUB")
    if [ -n "$inc" ]; then
      { g log --format=%B "$SRC" | sed -n 's/.*cherry picked from commit \([0-9a-f]\{40\}\).*/\1/p'
        g cherry "$SRC" "$PUB" "$lastpub" 2>/dev/null | sed -n 's/^- //p'; } | sort -u > "${TMPDIR:-/tmp}/publish-in.$$"
      # a merge brought back whole (incoming's cherry-pick -x -m 1) holds every commit it merged
      for c in $(g rev-list --merges "$lastpub..$PUB"); do
        grep -q -x "$c" "${TMPDIR:-/tmp}/publish-in.$$" && g rev-list --no-merges "$c^1..$c" >> "${TMPDIR:-/tmp}/publish-in.$$"
      done
      miss=""
      for c in $inc; do grep -q -x "$c" "${TMPDIR:-/tmp}/publish-in.$$" || miss="$miss $c"; done
      rm -f "${TMPDIR:-/tmp}/publish-in.$$"
      if [ -z "$miss" ]; then
        okl "the public commits since the last publish are in $REF ($(printf '%s\n' $inc | wc -l | tr -d ' ') commit(s) of merged pull requests)"
      else
        bad "the public $BRANCH has commits since the last publish that $REF does not hold, and the release would undo them; bring them back first ($0 incoming):"
        for c in $miss; do say "        $(g log -1 --format='%h %s (%an)' "$c")"; done
      fi
    fi
  else
    say "  note  no recorded publish for '$REMOTE' in this checkout: the public commits are not checked against $REF ($0 incoming)"
  fi
fi

# the published tree: the development tree, plus NBASE when tools/version.sh reads one
blob_of() { g rev-parse -q --verify "$1:$2" 2>/dev/null; }
num_in() { local b; b=$(blob_of "$1" "$2") || { echo 0; return; }; g cat-file blob "$b" | tr -d ' \t\r\n'; }
PTREE=$TREE NBASE_NEW="" PUBN=""
vs=$(blob_of "$CODE" tools/version.sh || true)
if [ -n "$vs" ] && g cat-file blob "$vs" | grep -q NBASE; then
  devn=$(( $(g rev-list --count "$SRC") + $(num_in "$SRC" NBASE) ))
  pubc=1 pubn=0
  if [ -n "$PUB" ]; then pubc=$(( $(g rev-list --count "$PUB") + 1 )); pubn=$(( $(g rev-list --count "$PUB") + $(num_in "$PUB" NBASE) )); fi
  target=$devn; [ "$target" -gt "$pubn" ] || target=$((pubn + 1))
  # documentation is not a build: the public N stays the public main's (the latest release's number)
  [ "$DOCS_ONLY" = 1 ] && target=$pubn
  NBASE_NEW=$((target - pubc)); PUBN=$target
  idx=$(mktemp "${TMPDIR:-/tmp}/publish-index.XXXXXX") || die "mktemp failed"
  nb=$(printf '%s\n' "$NBASE_NEW" | g hash-object -w --stdin)
  GIT_INDEX_FILE=$idx g read-tree "$TREE" && GIT_INDEX_FILE=$idx g update-index --add --cacheinfo "100644,$nb,NBASE" &&
    PTREE=$(GIT_INDEX_FILE=$idx g write-tree) || { rm -f "$idx"; die "could not build the published tree"; }
  rm -f "$idx"
  okl "NBASE=$NBASE_NEW: the public N is $PUBN (development N $devn, public main's N $pubn)"
fi
# the notes part of a by-hand release command: the changelog file given, else none (gh release edit adds them)
notes_hint() { if [ -n "$CHANGELOG" ] && [ -f "$CHANGELOG" ]; then printf -- '--notes-file %q' "$CHANGELOG"; else printf -- "--notes ''"; fi; }
# retry_cmd TAG TARGET TITLE NOTES: the by-hand release command, quoted to run as printed; NOTES is
# the notes file a failed run kept (its own temp folder is gone by then), else notes_hint
retry_cmd() {
  local notes title=""
  if [ -n "$4" ] && [ -f "$4" ]; then notes="--notes-file $(printf '%q' "$4")"; else notes=$(notes_hint); fi
  [ -z "$3" ] || title=" --title $(printf '%q' "$3")"
  printf '%q release create %q --target %q%s %s --latest%s\n' "$GH" "$1" "$2" "$title" "$notes" "${GHREPO:+ -R $(printf '%q' "$GHREPO")}"
}
# clear_pending: the release exists now: forget the failed run's record and its kept notes
clear_pending() {
  local n k
  n=$(g config --get "publish.$REMOTE.pendingNotes" 2>/dev/null || true)
  [ -z "$n" ] || rm -f "$n"
  for k in pendingRelease pendingTarget pendingTitle pendingNotes; do g config --unset "publish.$REMOTE.$k" 2>/dev/null || true; done
}
if [ -z "$GHREPO" ]; then
  case $url in *github.com[:/]*) GHREPO=${url#*github.com[:/]}; GHREPO=${GHREPO%.git} ;; esac
fi
if [ -n "$PUB" ] && [ "$PTREE" = "$(g rev-parse "$PUB^{tree}")" ]; then
  # an earlier run pushed this tree but its GitHub release failed: say so instead of "nothing to do"
  # until the tag exists (made by hand, as that run said), never silently
  ptag=$(g config --get "publish.$REMOTE.pendingRelease" 2>/dev/null || true)
  if [ -n "$ptag" ] && [ "$(g config --get "publish.$REMOTE.pendingTarget" 2>/dev/null)" = "$(g rev-parse "$PUB")" ]; then
    if [ -n "$(g ls-remote --tags "$REMOTE" "refs/tags/$ptag" 2>/dev/null)" ]; then
      clear_pending
      g config "publish.$REMOTE.lastTag" "$ptag"
    else
      say "the public $BRANCH ($(g rev-parse --short=7 "$PUB")) holds this tree, but its GitHub release $ptag was never created"
      say "create it by hand: $(retry_cmd "$ptag" "$(g rev-parse "$PUB")" "$(g config --get "publish.$REMOTE.pendingTitle" 2>/dev/null)" "$(g config --get "publish.$REMOTE.pendingNotes" 2>/dev/null)")"
      exit 1
    fi
  fi
  say "nothing to publish: the public $BRANCH ($(g rev-parse --short=7 "$PUB")) already holds this tree"
  exit 0
fi
AUTO=0
if [ -z "$VERSION" ] && [ -n "$PUBN" ]; then
  train=$(g cat-file blob "$(blob_of "$SRC" TRAIN || echo none)" 2>/dev/null | tr -d ' \t\r\n')
  [ -n "$train" ] && VERSION=v$train.$PUBN AUTO=1
fi
[ "$DOCS_ONLY" = 1 ] && VERSION=${VERSION:-docs}
[ -n "$VERSION" ] || die "no version (--version VER): the tree has no tools/version.sh with NBASE and TRAIN"
# The release: a product version (v<TRAIN>.<N>) is tagged as it is and shown without its v
# ("omarkable 1.0.870", what the tablet shows); any other given version keeps its name.
[ -n "$RELEASE" ] || RELEASE=$AUTO
[ -n "$TAG" ] || TAG=$VERSION
SHOWN=$VERSION
case ${VERSION#v} in [0-9]*.[0-9]*.[0-9]*) case ${VERSION#v} in *[!0-9.]*) ;; *) SHOWN=${VERSION#v} ;; esac ;; esac
[ -n "$TITLE" ] || [ "$DOCS_ONLY" = 0 ] || TITLE="Documentation for $NAME $SHOWN"
[ -n "$TITLE" ] || TITLE="$NAME $SHOWN"

# vkey TAG: a key that sorts numbered tags in version order as plain strings (v1.0.870 above v1.0.7,
# v1.0.10 above v1.0.9); exit 1 for a tag that is not v and up to four numbers.
vkey() {
  local t=${1#v} k="" p i
  case $t in '' | *[!0-9.]* | .* | *. | *..*) return 1 ;; esac
  local IFS=.
  # shellcheck disable=SC2206  # split on dots on purpose
  local parts=($t)
  [ ${#parts[@]} -ge 2 ] && [ ${#parts[@]} -le 4 ] || return 1
  for i in 0 1 2 3; do p=${parts[$i]:-0}; k="$k$(printf '%012d' "$((10#$p))")."; done
  printf '%s\n' "$k"
}

# the message: "<name> <version>", then the changelog
last=$(g config --get "publish.$REMOTE.lastSource" 2>/dev/null || true)
T=$(mktemp -d "${TMPDIR:-/tmp}/publish-public.XXXXXX") || die "mktemp failed"
CAND_REF=refs/publish-candidate/$$
cleanup() { g update-ref -d "$CAND_REF" 2> /dev/null; [ -n "$KEEP" ] || rm -rf "$T"; }
trap cleanup EXIT
if [ -n "$CHANGELOG" ]; then
  [ -f "$CHANGELOG" ] || die "no such changelog file: $CHANGELOG"
  cp "$CHANGELOG" "$T/body"
elif [ "$DOCS_ONLY" = 1 ] && [ -n "$last" ] && g merge-base --is-ancestor "$last" "$SRC" 2>/dev/null; then
  # shellcheck disable=SC2086  # the path list, split on purpose
  g log --no-merges --reverse --format='- %s' "$last..$SRC" -- $DOCS_PATHS > "$T/body"
elif [ -n "$last" ] && g merge-base --is-ancestor "$last" "$SRC" 2>/dev/null; then
  g log --no-merges --reverse --format='- %s' "$last..$SRC" > "$T/body"
else
  printf '%s\n' "- the first publish of this source (no earlier publish recorded in this checkout)" > "$T/body"
fi
# a release without its image says so in its notes, with the reason
IMAGE=0
[ "$RELEASE" = 1 ] && [ "$DOCS_ONLY" = 0 ] && [ -n "$(blob_of "$SRC" tools/image/release.sh)" ] && IMAGE=1
if [ "$IMAGE" = 1 ] && [ -n "$NO_IMAGE" ]; then
  IMAGE=carry
  printf -- '- No new base image for this release (small change: %s); image installs use the latest image and update themselves.\n' "$NO_IMAGE" >> "$T/body"
fi
{ printf '%s\n\n' "$TITLE"; cat "$T/body"; } > "$T/msg"
if grep -q -i -E 'co-authored|generated (with|by)|claude|anthropic|openai|codex|chatgpt|copilot|cerebras|hermes' "$T/msg"; then
  bad "the commit message carries an AI attribution or a tool name: edit the changelog (--changelog FILE)"
fi

# the release tag: numbered, and above every numbered release (the public remote's tags and GitHub's Latest)
if [ "$RELEASE" = 1 ]; then
  if ! newk=$(vkey "$TAG"); then
    bad "the release tag $TAG is not a numbered version (v<TRAIN>.<N>)"
  else
    best="" bestk="" from=""
    for t in $(g ls-remote --tags "$REMOTE" 2>/dev/null | awk '{ r = $2; sub("^refs/tags/", "", r); if (r !~ /[\^]/) print r }'); do
      k=$(vkey "$t") || continue
      if [[ $k > $bestk ]]; then best=$t bestk=$k from="a tag of $REMOTE"; fi
    done
    [ -n "$GHREPO" ] || bad "no GitHub repository for the release (--gh-repo OWNER/REPO)"
    if [ -n "$GHREPO" ]; then
      if ghl=$("$GH" api "repos/$GHREPO/releases/latest" --jq .tag_name 2> "$T/gh.err"); then
        ghl=$(printf '%s' "$ghl" | tr -d ' \r\n')
        if k=$(vkey "$ghl") && [[ $k > $bestk ]]; then best=$ghl bestk=$k from="GitHub's Latest release"; fi
      elif ! grep -q -E 'Not Found|404' "$T/gh.err"; then
        bad "cannot read GitHub's latest release of $GHREPO ($GH api): $(tr '\n' ' ' < "$T/gh.err" | cut -c1-200)"
      fi
    fi
    if [ -n "$best" ] && ! [[ $newk > $bestk ]]; then
      bad "the release tag $TAG is not above the latest release $best ($from): release numbers only go up"
    elif [ -n "$best" ]; then
      okl "the release tag $TAG is above the latest release $best ($from), in version order"
    else
      okl "the release tag $TAG is the first numbered release"
    fi
  fi
  say "release: tag $TAG, title \"$TITLE\" (GitHub $GHREPO, marked Latest, the changelog as its notes)"
fi
# the base image: every release of a tree that has tools/image/release.sh ships its own, unless --no-image
[ "$IMAGE" != carry ] || okl "base image: none for this release (--no-image: $NO_IMAGE); its GitHub release carries the newest image over"
if [ "$IMAGE" != 0 ]; then
  if [ ! -f "$IMG_TOOL" ]; then bad "no image tool $IMG_TOOL: a release ships its base image"
  elif bash "$IMG_TOOL" check $([ "$IMAGE" = carry ] && echo --carry) > "$T/img.out" 2>&1; then okl "base image: $(tail -n 1 "$T/img.out" | sed 's/^release-image: //')"
  else bad "base image: its setup is not ready, so the release could not ship its image:"; sed 's/^/        /' "$T/img.out"; fi
fi

# the commit: the publishing identity, the development commit's time (the same input gives the same id)
an=$(g config --get publish.name 2>/dev/null || g config --get user.name) || die "no user.name (or publish.name) in $REPO"
ae=$(g config --get publish.email 2>/dev/null || g config --get user.email) || die "no user.email (or publish.email) in $REPO"
case $ae in *@users.noreply.github.com) ;; *) bad "the publishing address $ae is not a GitHub no-reply address (git config publish.email)" ;; esac
ct=$(g log -1 --format=%ct "$SRC")
parent=""; [ -n "$PUB" ] && parent="-p $PUB"
# shellcheck disable=SC2086
NEW=$(GIT_AUTHOR_NAME=$an GIT_AUTHOR_EMAIL=$ae GIT_AUTHOR_DATE="$ct +0000" GIT_COMMITTER_NAME=$an \
  GIT_COMMITTER_EMAIL=$ae GIT_COMMITTER_DATE="$ct +0000" g commit-tree "$PTREE" $parent -F "$T/msg") || die "git commit-tree failed"

# the candidate: a fresh repository holding exactly what the public repository will hold
g update-ref "$CAND_REF" "$NEW" || die "could not record the candidate"
git init -q -b "$BRANCH" "$T/cand" && git -C "$T/cand" config core.hooksPath /dev/null &&
  git -C "$T/cand" fetch -q --no-tags --update-head-ok "$REPO" "$CAND_REF:refs/heads/$BRANCH" && git -C "$T/cand" reset -q --hard ||
  die "could not build the candidate clone"
g update-ref -d "$CAND_REF"
want=1; [ -n "$PUB" ] && want=$(( $(g rev-list --count "$PUB") + 1 ))
n=$(git -C "$T/cand" rev-list --count --all)
[ "$n" = "$want" ] && okl "the candidate holds $n commit(s): the public history and one new commit" || bad "the candidate holds $n commits, expected $want"
if [ "$DOCS_ONLY" = 1 ]; then
  [ "$(git -C "$T/cand" rev-parse 'HEAD^{tree}')" = "$PTREE" ] && okl "its tree is the public $BRANCH's with $REF's documentation$([ -n "$NBASE_NEW" ] && echo " plus NBASE")" || bad "its tree is not the documentation tree"
  other=$(git -C "$T/cand" diff --name-only HEAD^ HEAD | grep -v -E '^(README\.md|docs/.*|NBASE)$')
  [ -z "$other" ] && okl "it changes only README.md, docs/ and NBASE" || bad "--docs-only, but it changes other files: $(printf '%s\n' "$other" | tr '\n' ' ' | cut -c1-300)"
  if [ -n "$PUBN" ]; then
    cn=$(cd "$T/cand" && bash tools/version.sh --n 2>/dev/null)
    [ "$cn" = "$PUBN" ] && okl "the build number stays $PUBN" || bad "the build number would change: $cn, not $PUBN"
  fi
else
  [ "$(git -C "$T/cand" rev-parse 'HEAD^{tree}')" = "$PTREE" ] && okl "its tree is $REF's tree$([ -n "$NBASE_NEW" ] && echo " plus NBASE")" || bad "its tree is not $REF's"
fi
[ -z "$(g merge-base "$NEW" "$SRC" 2>/dev/null)" ] && okl "it shares no commit with $REF (no development history is pushed)" || bad "the new commit shares history with $REF"
[ "$(git -C "$T/cand" log -1 --format='%an <%ae>|%cn <%ce>')" = "$an <$ae>|$an <$ae>" ] && okl "author and committer: $an <$ae>" || bad "unexpected identity"
git -C "$T/cand" cat-file commit HEAD | grep -q '^gpgsig' && bad "the commit is signed"
for c in tools/check-no-keys.sh tools/check-no-vendor-files.sh; do
  [ -f "$T/cand/$c" ] || continue
  if (cd "$T/cand" && bash "$c") > "$T/chk.out" 2>&1; then okl "$c: $(tail -n 1 "$T/chk.out")"; else bad "$c: $(tr '\n' ' ' < "$T/chk.out" | cut -c1-300)"; fi
done
big=$(git -C "$T/cand" ls-tree -r -l HEAD | awk -F'\t' '{ split($1, m, " "); if (m[2] == "blob" && m[4] + 0 > 50 * 1024 * 1024) print $2 }')
[ -z "$big" ] && okl "no file over 50 MB" || bad "files over 50 MB: $big"
# shellcheck disable=SC2086
"$SCANNER" $SCAN_OPTS "$T/cand" > "$T/scan.out" 2>&1
rc=$?
summary=$(grep '^SUMMARY' "$T/scan.out" | head -n 1 | cut -f3-)
# An identity finding on a commit already on the public branch (a merged pull request's author, GitHub as
# the committer of its merge) is public already, not this release's: named, not refused. The release's
# own identity is never excused, and every other finding refuses.
: > "$T/pubids"
[ -z "$PUB" ] || g log --format='%an <%ae>%n%cn <%ce>' "$PUB" | sort -u > "$T/pubids"
awk -F'\t' -v me="$an <$ae>" -v ex="$T/scan.public" 'FILENAME == ARGV[1] { p[$0] = 1; next }
  /^FINDING/ { if ($3 == "identity" && $4 == "identity-not-allowed" && ($6 in p) && $6 != me) print > ex; else print }' \
  "$T/pubids" "$T/scan.out" > "$T/scan.rest"
[ "$rc" = 1 ] && [ -s "$T/scan.public" ] && [ ! -s "$T/scan.rest" ] && rc=public
case $rc in
  0) okl "leak scan: 0 findings (${summary:-no summary})" ;;
  public) okl "leak scan: none in what this release adds; $(wc -l < "$T/scan.public" | tr -d ' ') identity finding(s) only on commits already on the public $BRANCH (merged pull requests): $(cut -f5,6 "$T/scan.public" | tr '\t' ' ' | sort -u | tr '\n' ';' | sed 's/;$//; s/;/; /g')" ;;
  1) bad "leak scan: findings (${summary:-}):"; head -n 40 "$T/scan.rest" | sed 's/^/        /'
     [ ! -s "$T/scan.public" ] || say "        (and $(wc -l < "$T/scan.public" | tr -d ' ') identity finding(s) only on commits already on the public $BRANCH)" ;;
  *) bad "leak scan did not complete (exit $rc): $(tail -n 3 "$T/scan.out" | tr '\n' ' ')" ;;
esac

say ""
say "commit $NEW  $TITLE$([ -n "$PUB" ] && echo " (parent $(g rev-parse --short=7 "$PUB"))")"
sed 's/^/  | /' "$T/msg"
[ -n "$KEEP" ] && { mkdir -p "$KEEP" && cp -R "$T/cand" "$KEEP/" && say "candidate kept in $KEEP/cand"; }
if [ "$FAILS" != 0 ]; then say "REFUSED: $FAILS failed check(s); nothing was pushed"; exit 1; fi
if [ "$EXECUTE" != 1 ]; then
  say "Dry run: nothing was pushed. To publish: $0 --execute (same options)"
  exit 0
fi
g push -q "$REMOTE" "$NEW:refs/heads/$BRANCH" || { say "push refused (did the public $BRANCH move? run again)"; exit 1; }
# a documentation-only publish is no release: the next release's changelog still starts at the last release
if [ "$DOCS_ONLY" = 1 ]; then g config "publish.$REMOTE.lastDocs" "$SRC"; else g config "publish.$REMOTE.lastSource" "$SRC"; fi
g config "publish.$REMOTE.lastPublic" "$NEW"
g fetch -q --no-tags "$REMOTE" "refs/heads/$BRANCH" 2>/dev/null
say "published: $url $BRANCH is now $(g rev-parse --short=7 "$NEW") ($TITLE)"
[ "$RELEASE" = 1 ] || exit 0
IMGV=""; [ "$AUTO" = 1 ] && IMGV=$VERSION-$(printf '%s' "$NEW" | cut -c1-7)
[ "$IMAGE" = carry ] && IMGV=carry
# The tag and the GitHub release on the commit just pushed (the tag is made on GitHub: no second push).
if "$GH" release create "$TAG" --target "$NEW" --title "$TITLE" --notes-file "$T/body" --latest -R "$GHREPO" > "$T/gh.out" 2>&1; then
  g config "publish.$REMOTE.lastTag" "$TAG"
  clear_pending
  say "released: $TAG \"$TITLE\" $(tail -n 1 "$T/gh.out")"
  [ -z "$NO_IMAGE" ] || [ "$DOCS_ONLY" = 1 ] || [ -z "$(blob_of "$SRC" tools/image/release.sh)" ] || ledger "$TAG" no-image "$NO_IMAGE"
  [ "$IMAGE" != 0 ] || exit 0
  run_image "$TAG" "$NEW" "$IMGV" || exit 1
else
  # The notes live in this run's temp folder, which goes at exit: keep them beside the repository's
  # git data (never in the tree) for the by-hand command, until the release exists.
  clear_pending
  notes=$(g rev-parse --absolute-git-dir)/publish-$REMOTE-$TAG.notes
  cp "$T/body" "$notes" 2>/dev/null || notes=""
  g config "publish.$REMOTE.pendingRelease" "$TAG"; g config "publish.$REMOTE.pendingTarget" "$NEW"
  g config "publish.$REMOTE.pendingTitle" "$TITLE"
  [ -z "$notes" ] || g config "publish.$REMOTE.pendingNotes" "$notes"
  if [ "$IMAGE" != 0 ]; then
    g config "publish.$REMOTE.pendingImage" "$TAG"; g config "publish.$REMOTE.pendingImageSha" "$NEW"
    [ -z "$IMGV" ] || g config "publish.$REMOTE.pendingImageVersion" "$IMGV"
  fi
  say "the push is done, but the GitHub release failed: $(tail -n 3 "$T/gh.out" | tr '\n' ' ')"
  [ -z "$notes" ] || say "its notes are kept in $notes"
  say "create it by hand: $(retry_cmd "$TAG" "$NEW" "$TITLE" "$notes")"
  [ "$IMAGE" = 0 ] || say "then ship its base image: $0 image"
  exit 1
fi

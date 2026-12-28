#!/usr/bin/env bash
# upstream/status.sh: where omarkable's pin of upstream Omarchy stands.
#
#   upstream/status.sh              fetch upstream, then report
#   upstream/status.sh --offline    report from what is already fetched
#   upstream/status.sh --no-repo    skip the check of Omarchy's aarch64 pacman repository
#
# Reports: the pinned tag and sha (the gitlink this repository records for upstream/omarchy),
# upstream's latest release tag and its main branch sha, how far the pin is behind both, the
# omarchy version that pkgs.omarchy.org stable/aarch64 serves (the pin should match it), and
# the local patch queue in upstream/patches/ (applied in name order).
# Runs on macOS (bash 3.2, BSD tools) and Linux. Changes nothing but the submodule's
# remote-tracking refs (git fetch).
set -eu

offline=0
check_repo=1
for a in "$@"; do
  case "$a" in
    --offline) offline=1 ;;
    --no-repo) check_repo=0 ;;
    -h|--help) sed -n '2,14p' "$0"; exit 0 ;;
    *) echo "status.sh: unknown argument: $a" >&2; exit 2 ;;
  esac
done

here=$(cd "$(dirname "$0")" && pwd)
top=$(git -C "$here" rev-parse --show-toplevel)
path=upstream/omarchy
sub=$top/$path
branch=$(git -C "$top" config -f .gitmodules "submodule.$path.branch" 2>/dev/null || echo quattro)
url=$(git -C "$top" config -f .gitmodules "submodule.$path.url" 2>/dev/null || echo "?")
repo_url=https://pkgs.omarchy.org/stable/aarch64/omarchy.db

# The pin is what the superproject records (index), not whatever the submodule has checked out.
pin=$(git -C "$top" ls-files -s -- "$path" | awk '$1 == "160000" { print $2 }')
[ -n "$pin" ] || { echo "status.sh: $path is not a submodule in this checkout" >&2; exit 1; }
# An uninitialised submodule is an empty folder inside the superproject, so `git -C "$sub"` would
# silently run in the superproject (and fetch upstream's branch from our own origin): require the
# submodule's own top level, and initialise it once when online.
sub_top=$(git -C "$sub" rev-parse --show-toplevel 2>/dev/null || true)
if [ "$sub_top" != "$sub" ] && [ "$offline" = 0 ]; then
  git -C "$top" submodule update --init --depth 1 -- "$path" >/dev/null 2>&1 || true
  sub_top=$(git -C "$sub" rev-parse --show-toplevel 2>/dev/null || true)
fi
if [ "$sub_top" != "$sub" ]; then
  echo "status.sh: submodule not initialised; run: git submodule update --init $path" >&2
  exit 1
fi

if [ "$offline" = 0 ]; then
  git -C "$sub" fetch --quiet --tags origin "+refs/heads/$branch:refs/remotes/origin/$branch" ||
    echo "status.sh: warning: fetch failed; numbers below are from the last fetch" >&2
fi

git -C "$sub" cat-file -e "$pin^{commit}" 2>/dev/null ||
  { echo "status.sh: pinned commit $pin is not in the submodule; fetch it first" >&2; exit 1; }

pin_tag=$(git -C "$sub" tag --points-at "$pin" | grep -E '^v[0-9]' | head -n 1 || true)
head_sha=$(git -C "$sub" rev-parse HEAD)
main_sha=$(git -C "$sub" rev-parse --verify --quiet "refs/remotes/origin/$branch" || true)
# Latest release: the highest plain vX.Y.Z tag (release candidates excluded), by git's version sort.
latest=$(git -C "$sub" tag -l --sort=-v:refname 'v*' | grep -E '^v[0-9]+(\.[0-9]+)*$' | head -n 1 || true)
latest_sha=
[ -n "$latest" ] && latest_sha=$(git -C "$sub" rev-list -n 1 "$latest")

short() { printf '%s' "$1" | cut -c1-12; }
count() { git -C "$sub" rev-list --count "$1" 2>/dev/null || echo "?"; }

echo "upstream:            $url (branch $branch)"
echo "pinned:              ${pin_tag:-untagged} $(short "$pin")"
if [ "$head_sha" != "$pin" ]; then
  echo "  checked out:       $(short "$head_sha") (differs from the pin; git submodule update $path)"
fi
if [ -n "$latest" ]; then
  echo "latest release:      $latest $(short "$latest_sha")"
  echo "  behind release:    $(count "$pin..$latest_sha") commits"
fi
if [ -n "$main_sha" ]; then
  printf '%-21s%s\n' "upstream $branch:" "$(short "$main_sha")"
  echo "  behind $branch:    $(count "$pin..$main_sha") commits"
  # Releases are cut on their own branches (v4-6-3 ...): commits only the release line carries.
  echo "  release-only:      $(count "$main_sha..$pin") commits in the pin that $branch does not have"
fi

if [ "$check_repo" = 1 ] && [ "$offline" = 0 ]; then
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/omk-upstream-status.XXXXXX")
  trap 'rm -rf "$tmp"' EXIT
  repo_ver=unknown
  if curl -fsSL --max-time 60 -o "$tmp/omarchy.db" "$repo_url" 2>/dev/null; then
    # The db is a zstd tar of NAME-VERSION/desc entries; bsdtar reads zstd itself, GNU tar needs zstd.
    if tar -xf "$tmp/omarchy.db" -C "$tmp" 2>/dev/null; then
      d=$(ls -d "$tmp"/omarchy-[0-9]* 2>/dev/null | head -n 1 || true)
      [ -n "$d" ] && repo_ver=$(awk 'f { print; exit } $0 == "%VERSION%" { f = 1 }' "$d/desc")
    fi
  fi
  echo "pkgs.omarchy.org:    omarchy $repo_ver (stable/aarch64)"
  case "$repo_ver" in
    unknown) ;;
    *)
      want=v${repo_ver%-*}
      if [ "$want" = "${pin_tag:-}" ]; then
        echo "  pin matches the aarch64 repository"
      else
        echo "  pin differs: the aarch64 repository serves $want; see docs/upstream.md (bumping the pin)"
      fi
      ;;
  esac
fi

n=0
names=
for p in "$here"/patches/*.patch; do
  [ -f "$p" ] || continue
  n=$((n + 1))
  names="$names $(basename "$p")"
done
echo "local patches:       $n (upstream/patches/, applied in name order)"
for p in $names; do echo "  $p"; done

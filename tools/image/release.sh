#!/usr/bin/env bash
# tools/image/release.sh: the base image of a release, in one command (docs/publishing.md section "The
# base image of every release", docs/images.md). tools/publish-public.sh runs `all` after every release.
#
#   tools/image/release.sh all --sha SHA --tag TAG [--version V] [--tested-os V,...] [--min-os V] [--repo-url URL] [--execute]
#        bake, publish, github and verify, in that order; the first failure stops the run (the mirrors'
#        index changes only after the image is on every mirror). Without --execute: the plan only.
#   tools/image/release.sh bake --sha SHA [--version V] [--repo-url URL] [--out DIR]
#        on the builder (`builder HOST` in the publish config): a fresh clone of the PUBLIC repository at
#        SHA (never a private checkout), its tools/version.sh --strict (must be V when given), then
#        `sudo tools/image/build.sh all` with the leak scanner's private patterns (`audit_patterns`,
#        `audit_allow`: copied for the build, removed after), then tools/image/sources.sh fetch; the image,
#        its records and the sources folder come back into DIR (default ~/.cache/omarkable/release-images/V)
#   tools/image/release.sh publish --version V [--out DIR] [--tested-os V,...] [--min-os V]
#        SOURCES.txt, the image's .sha256 and the sources folder to every target (rsync, verified), then
#        tools/image/publish.sh --execute: the image on every mirror, verified, then the signed index.
#        Default --tested-os: the tested list of the newest stable image the mirrors' index names.
#        --min-os (default $OMK_IMAGE_MIN_OS, else the first tested release): the oldest reMarkable OS the
#        index offers the image to (min_remarkable_os); older capable releases then install from it too.
#   tools/image/release.sh github --version V --tag TAG
#        the mirrors' signed index.txt and index.txt.sig (checked) with the image and its .sha256 as
#        assets of GitHub release TAG (gh release upload --clobber): the installer's last resort
#   tools/image/release.sh verify --version V --tag TAG [--os OS] [--signers FILE]
#        as a user's computer sees it: every mirror of host/image-mirrors.conf and the GitHub release TAG
#        serve the same index with a good signature (host/image-signers of this checkout, or FILE), the
#        installer's pick for OS (default: the image's first tested OS) is V, and the image downloaded
#        from the first mirror and from GitHub has the index's sha256 and size (the other mirrors: size);
#        for an OS no image is tested on, the installer's pick after its Continue? prompt (an image whose
#        min_remarkable_os is not newer) must be V, and the line says "untested, offered after the prompt"
#   tools/image/release.sh add-tested-os OS [--image VERSION] [--execute]
#        a new reMarkable release passed the compat check (tools/compat/watch-stock.sh) and started once
#        on a tablet: OS joins the image's tested list (default: the newest stable image) in the mirrors'
#        index, signed again (tools/image/publish.sh --add-tested-os), the GitHub copy of the index
#        replaced on the release that carries that image, then checked like verify
#   tools/image/release.sh carry --tag TAG [--execute]
#        a small release without a new image (publish-public.sh --no-image): the mirrors' index, the
#        newest stable image (downloaded from the first mirror, checked against the index) and its
#        .sha256 go on release TAG too, so the installer's last resort, GitHub's Latest release, serves
#        an image after every release; then checked like verify
#   tools/image/release.sh check [--carry]   the setup a release needs: the publish config, its builder, key,
#        targets (--carry: a release without a new image, which needs no builder)
#   tools/image/release.sh keep-check ARCHIVE [KEEP]
#        the image holds what full mode's keep list (KEEP, default full/keep.txt) requires: every package
#        installed or named in the image's image-left-out.txt (software we may not pass on, installed
#        after the first start), every `path`; a `?` package that is neither is reported (a tablet's light
#        root that has it needs it in the image). bake runs it with the public commit's keep.txt.
#
# The publish config (OMK_PUBLISH_CONF, default ~/.config/omarkable/publish.conf; private, never in the
# repository) holds publish.sh's lines (target, ssh_config, rsync, sign_key) and these:
#   builder HOST            the native arm64 build host (an ssh alias; passwordless sudo for build.sh)
#   builder_work DIR        build.sh's --work there (default /var/tmp/omarkable-image; WORK/doom holds the
#                           pinned Chocolate Doom build, docs/images.md section 4c)
#   builder_dir DIR         the clone, logs and sources there (default /var/tmp/omk-release)
#   builder_jobs N          build.sh --jobs (default 8)
#   audit_patterns FILE     the leak scanner's private pattern file (and audit_allow FILE, its allow list)
#   github_repo OWNER/REPO  the GitHub repository (default: the github line of host/image-mirrors.conf)
# Environment for tests: OMK_RELEASE_SSH (ssh), OMK_PUBLISH_GH (gh), OMK_RELEASE_POLL (seconds between
# looks at the build, default 60), OMK_RELEASE_TIMEOUT (default 7200), OMK_IMAGE_CONF, OMK_IMAGE_MIRRORS,
# OMK_IMAGE_GITHUB_URL (as the installer reads them).
# Exit: 0 done; 1 a step failed (the message names it and what to rerun); 2 usage or setup error.
set -u -o pipefail
export LC_ALL=C
REPO=$(cd "$(dirname "$0")/../.." && pwd -P)
# shellcheck source=host/image.sh
. "$REPO/host/image.sh"
die() { printf 'release-image: %s\n' "$*" >&2; exit "${2:-1}"; }
say() { printf 'release-image: %s\n' "$*"; }

cmd=${1:-}; [ $# -gt 0 ] && shift
case $cmd in all | bake | publish | github | verify | add-tested-os | check | keep-check | carry) ;;
  -h | --help | '') sed -n '2,/^set -u/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
  *) die "unknown command $cmd (--help)" 2 ;; esac
MIN=${OMK_IMAGE_MIN_OS:-} SHA='' TAG='' VERSION='' TESTED='' URL='' OUT='' OS='' SIGNERS=${OMK_IMAGE_SIGNERS:-} IMGV='' EXECUTE=0 ADDOS=''
if [ "$cmd" = add-tested-os ]; then ADDOS=${1:-}; [ $# -gt 0 ] && shift; fi
CHECK=all; if [ "$cmd" = check ] && [ "${1:-}" = --carry ]; then CHECK=carry; shift; fi
KC_ARCHIVE='' KC_KEEP=''
if [ "$cmd" = keep-check ]; then KC_ARCHIVE=${1:-}; KC_KEEP=${2:-}; [ $# -gt 2 ] && die "keep-check ARCHIVE [KEEP]" 2; set --; fi
while [ $# -gt 0 ]; do
  case $1 in
    --sha | --tag | --version | --tested-os | --min-os | --repo-url | --out | --os | --signers | --image)
      [ $# -ge 2 ] || die "$1 needs a value" 2
      case $1 in --sha) SHA=$2 ;; --tag) TAG=$2 ;; --version) VERSION=$2 ;; --tested-os) TESTED=$2 ;; --min-os) MIN=$2 ;; --repo-url) URL=$2 ;;
        --out) OUT=$2 ;; --os) OS=$2 ;; --signers) SIGNERS=$2 ;; --image) IMGV=$2 ;; esac
      shift ;;
    --execute) EXECUTE=1 ;;
    *) die "unknown option $1 (--help)" 2 ;;
  esac
  shift
done
case $SHA in '' | [0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]*) ;; *) die "--sha takes a commit id" 2 ;; esac
case $SHA in *[!0-9a-f]*) die "--sha takes a commit id" 2 ;; esac
case $TAG in *[!A-Za-z0-9._-]* | .*) die "--tag: a release tag such as v1.0.1290" 2 ;; esac
case $VERSION in '' | v[0-9]*-[0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]) ;; *) die "--version: vTRAIN.N-SHA7" 2 ;; esac
case $TESTED in *[!0-9.,]*) die "--tested-os takes reMarkable OS versions such as 3.29.1.0, comma separated" 2 ;; esac
case $MIN in '' | [0-9]*.[0-9]*.[0-9]*.[0-9]*) case $MIN in *[!0-9.]*) die "--min-os (OMK_IMAGE_MIN_OS) takes a reMarkable OS version such as 3.26.0.68" 2 ;; esac ;;
  *) die "--min-os (OMK_IMAGE_MIN_OS) takes a reMarkable OS version such as 3.26.0.68" 2 ;; esac

CONF=${OMK_PUBLISH_CONF:-$HOME/.config/omarkable/publish.conf}
cval() { sed -n "s/^$1[[:space:]]\{1,\}//p" "$CONF" 2>/dev/null | head -n 1 | sed "s#^~#$HOME#"; }
IMCONF=${OMK_IMAGE_CONF:-$REPO/host/image-mirrors.conf}
BUILDER=$(cval builder) BWORK=$(cval builder_work) BDIR=$(cval builder_dir) JOBS=$(cval builder_jobs)
BWORK=${BWORK:-/var/tmp/omarkable-image} BDIR=${BDIR:-/var/tmp/omk-release} JOBS=${JOBS:-8}
PATTERNS=$(cval audit_patterns) ALLOW=$(cval audit_allow) GHREPO=$(cval github_repo) KEY=$(cval sign_key) SSHCFG=$(cval ssh_config)
[ -n "$GHREPO" ] || GHREPO=$(sed -n 's/^github[[:space:]]\{1,\}\([^[:space:]]*\).*/\1/p' "$IMCONF" 2>/dev/null | head -n 1)
[ -n "$URL" ] || URL=https://github.com/$GHREPO
GH=${OMK_PUBLISH_GH:-gh} SSH=${OMK_RELEASE_SSH:-ssh}
RSYNC=${OMK_PUBLISH_RSYNC:-$(cval rsync)}
if [ -z "$RSYNC" ]; then if [ -x /opt/homebrew/bin/rsync ]; then RSYNC=/opt/homebrew/bin/rsync; else RSYNC=rsync; fi; fi
sshc=("$SSH" -o BatchMode=yes); [ -z "$SSHCFG" ] || sshc+=(-F "$SSHCFG")
rs=("$RSYNC"); [ -z "$SSHCFG" ] || rs+=(-e "ssh -F $SSHCFG -o BatchMode=yes")
bsh() { "$SSH" -o BatchMode=yes "$BUILDER" "$@"; }   # the builder: the operator's own ssh setup
if command -v sha256sum >/dev/null 2>&1; then SHAC=(sha256sum); else SHAC=(shasum -a 256); fi
lsha() { "${SHAC[@]}" "$1" | cut -d' ' -f1; }
tdests=() turls=()
while read -r kw _ d rest; do
  [ "$kw" = target ] || continue
  u=''; for o in $rest; do case $o in url=*) u=${o#url=} ;; esac; done
  tdests+=("${d%/}") turls+=("${u%/}")
done < <(cat "$CONF" 2>/dev/null)
W=$(mktemp -d "${TMPDIR:-/tmp}/omk-release-image.XXXXXX") || exit 2
trap 'rm -rf "$W"' EXIT
imgname() { printf 'omarkable-base-%s-aarch64.tar.gz' "$1"; }
outdir() { printf '%s' "${OUT:-$(outdir_cache "$1")}"; }
outdir_cache() { printf '%s' "${XDG_CACHE_HOME:-$HOME/.cache}/omarkable/release-images/$1"; }

setup_check() {   # [all]: what the steps need (all: the builder and the audit patterns too); prints each problem, 1 when there is one
  local p=0 u
  [ -f "$CONF" ] || { say "no publish config at $CONF (private; docs/images.md section 5)"; return 1; }
  if [ "${1:-}" = all ]; then
  [ -n "$BUILDER" ] || { say "the publish config names no builder (builder HOST: the arm64 build host)"; p=1; }
  [ -n "$KEY" ] && [ -f "$KEY" ] || { say "the publish config names no sign_key file"; p=1; }
  [ ${#tdests[@]} -ge 1 ] || { say "the publish config lists no target"; p=1; }
  for u in "${turls[@]}"; do [ -n "$u" ] || { say "every target needs url= (the sources URL and the user-side check)"; p=1; break; }; done
  [ -n "$PATTERNS" ] && [ -s "$PATTERNS" ] || { say "the publish config names no audit_patterns file (the leak scanner's patterns; an image is audited with them)"; p=1; }
  [ -z "$ALLOW" ] || [ -f "$ALLOW" ] || { say "no audit_allow file $ALLOW"; p=1; }
  if [ -n "$BUILDER" ] && ! bsh true </dev/null >/dev/null 2>&1; then say "the builder $BUILDER does not answer (ssh $BUILDER true)"; p=1; fi
  fi
  case $GHREPO in */*) ;; *) say "no GitHub repository (github_repo OWNER/REPO, or the github line of $IMCONF)"; p=1 ;; esac
  command -v "$GH" >/dev/null 2>&1 || { say "no gh ($GH)"; p=1; }
  return $p
}

# ---- bake: on the builder, from a fresh clone of the public commit
remote_start() {   # sent to the builder: bash -s -- SHA URL BDIR BWORK JOBS EXPECTED; prints version=V
  cat <<'EOS'
set -eu
SHA=$1 URL=$2 B=$3 W=$4 J=$5 X=${6:-}
mkdir -p "$B"; rm -rf "$B/src" "$B/sources" "$B/build.log"
git clone -q "$URL" "$B/src"
cd "$B/src"; git checkout -q "$SHA"
[ "$(git rev-parse HEAD)" = "$SHA" ] || { echo "HEAD is not $SHA"; exit 1; }
[ "$(git rev-parse --is-shallow-repository)" = false ] || { echo "a shallow clone"; exit 1; }
V=$(bash tools/version.sh --strict); E=$(git log -1 --format=%ct)
[ -z "$X" ] || [ "$V" = "$X" ] || { echo "the public clone says $V, the release is $X"; exit 1; }
bash tools/image/doom.sh find "$W" >/dev/null || { echo "no pinned Chocolate Doom build in $W/doom (docs/images.md section 4c)"; exit 1; }
[ -s "$B/private/patterns.tsv" ] || { echo "no private patterns at $B/private"; exit 1; }
A=''; [ -s "$B/private/allow.tsv" ] && A="OMK_AUDIT_ALLOW=$B/private/allow.tsv"
cat > "$B/launch.sh" <<EOF
#!/usr/bin/env bash
set -u
{
  echo "start_utc=\$(date -u +%Y-%m-%dT%H:%M:%SZ) version=$V sha=$SHA"
  s=\$(date +%s)
  sudo -n env SOURCE_DATE_EPOCH=$E OMK_AUDIT_PATTERNS=$B/private/patterns.tsv $A bash $B/src/tools/image/build.sh all --work $W --version $V --jobs $J
  rc=\$?
  rm -rf $B/private
  echo "build_end_utc=\$(date -u +%Y-%m-%dT%H:%M:%SZ) rc=\$rc total_s=\$(( \$(date +%s) - s )) (private patterns removed)"
  if [ \$rc = 0 ]; then
    s=\$(date +%s)
    bash $B/src/tools/image/sources.sh fetch $W/out/sources-$V.txt $B/sources/$V
    echo "sources_fetch rc=\$? s=\$(( \$(date +%s) - s ))"
  fi
  echo "BAKE DONE rc=\$rc"
} > $B/build.log 2>&1
EOF
if command -v setsid >/dev/null 2>&1; then setsid nohup bash "$B/launch.sh" </dev/null >/dev/null 2>&1 &
else nohup bash "$B/launch.sh" </dev/null >/dev/null 2>&1 & fi
echo "version=$V"
EOS
}
do_bake() {
  local v s t0 st rc out
  [ -n "$SHA" ] || die "bake: --sha is required (the public commit of the release)" 2
  setup_check all >&2 || die "bake: fix the setup first" 2
  say "bake: $GHREPO at ${SHA:0:12} on $BUILDER ($URL; work $BWORK, clone $BDIR)"
  [ "$EXECUTE" = 1 ] || { say "would: clone, tools/image/build.sh all with the private audit patterns, sources.sh fetch, copy back"; return 0; }
  bsh "umask 077; rm -rf $BDIR/private; mkdir -p $BDIR/private" </dev/null || die "bake: cannot reach $BUILDER"
  bsh "umask 077; cat > $BDIR/private/patterns.tsv" <"$PATTERNS" || die "bake: could not copy the audit patterns"
  [ -z "$ALLOW" ] || bsh "umask 077; cat > $BDIR/private/allow.tsv" <"$ALLOW" || die "bake: could not copy the audit allow list"
  out=$(remote_start | bsh bash -s -- "$SHA" "$URL" "$BDIR" "$BWORK" "$JOBS" "$VERSION" 2>&1); rc=$?
  v=$(printf '%s\n' "$out" | sed -n 's/^version=//p' | tail -n 1)
  if [ $rc != 0 ] || [ -z "$v" ]; then bsh "rm -rf $BDIR/private" </dev/null; die "bake: the build did not start: $(printf '%s' "$out" | tail -n 3 | tr '\n' ' ')"; fi
  VERSION=$v
  say "bake: building $VERSION (about 15 minutes natively; log $BUILDER:$BDIR/build.log)"
  t0=$(date +%s)
  while :; do
    st=$(bsh "tail -n 1 $BDIR/build.log 2>/dev/null" </dev/null 2>/dev/null)
    case $st in 'BAKE DONE'*) break ;; esac
    [ $(( $(date +%s) - t0 )) -lt "${OMK_RELEASE_TIMEOUT:-7200}" ] || die "bake: no end after ${OMK_RELEASE_TIMEOUT:-7200} s (last: $st)"
    sleep "${OMK_RELEASE_POLL:-60}"
  done
  bsh "cat $BDIR/build.log" </dev/null >"$W/build.log" 2>&1
  grep '^build: phase \|^build_end\|^sources_fetch\|^sources:' "$W/build.log" | sed 's/^/  | /'
  grep -q '^BAKE DONE rc=0$' "$W/build.log" || die "bake: the build failed: $(grep -v '^BAKE' "$W/build.log" | tail -n 3 | tr '\n' ' ')"
  grep -q '^sources_fetch rc=0' "$W/build.log" || say "warning: the sources fetch missed something (fetch-report.txt in the sources folder; SOURCES.txt's written offer covers it)"
  s=$(outdir "$VERSION"); mkdir -p "$s" || die "bake: cannot make $s"
  local n; n=$(imgname "$VERSION")
  bsh "tar -C $BWORK/out -cf - $n $n.sha256 build-$VERSION.env audit-$VERSION.txt sources-$VERSION.txt owners-$VERSION.txt" </dev/null | tar -xf - -C "$s" \
    || die "bake: copying the image back failed"
  if bsh "test -d $BDIR/sources/$VERSION" </dev/null; then
    rm -rf "$s/sources"; mkdir -p "$s/sources"
    bsh "tar -C $BDIR/sources -cf - $VERSION" </dev/null | tar -xf - -C "$s/sources" || die "bake: copying the sources back failed"
  fi
  [ "$(lsha "$s/$n")" = "$(sed -n 's/^sha256=//p' "$s/build-$VERSION.env")" ] || die "bake: the copy of $n does not match its build record"
  grep -q '^AUDIT OK' "$s/audit-$VERSION.txt" || die "bake: the audit is not clean ($s/audit-$VERSION.txt)"
  bsh "cat $BDIR/src/full/keep.txt" </dev/null >"$W/keep.txt" 2>/dev/null && [ -s "$W/keep.txt" ] || die "bake: cannot read the public commit's full/keep.txt"
  keep_check "$s/$n" "$W/keep.txt" || die "bake: the image lacks what full mode's keep list requires; nothing was published"
  say "bake: $n in $s ($(wc -c <"$s/$n" | tr -d ' ') bytes, sha256 $(lsha "$s/$n"), AUDIT OK)"
}

# ---- keep-check: the image holds what full mode's keep list requires (a tablet checks the same at install)
keep_check() {   # ARCHIVE KEEP: prints each finding; 1 when a required package or path is missing
  local a=$1 k=$2 l n p bad=0 opt=''
  [ -f "$a" ] && [ -f "$k" ] || { say "keep-check: no archive $a or keep list $k"; return 1; }
  tar -tzf "$a" 2>/dev/null | sed 's#^\./##; s#/$##' >"$W/kc.list" || { say "keep-check: $a is not a readable archive"; return 1; }
  sed -n 's#^\(\./\)\{0,1\}var/lib/pacman/local/\([^/]*\)/desc$#\2#p' "$W/kc.list" | sed 's/-[^-]*-[^-]*$//' | sort -u >"$W/kc.pkgs"
  tar -xzf "$a" -O ./var/lib/omarkable/image-left-out.txt >"$W/kc.left" 2>/dev/null || tar -xzf "$a" -O var/lib/omarkable/image-left-out.txt >"$W/kc.left" 2>/dev/null || : >"$W/kc.left"
  sed 's/#.*//' "$W/kc.left" | awk '$1 == "package" { print $2 }' | sort -u >"$W/kc.out"
  while read -r l p; do
    case $l in
      '') continue ;;
      path) p=${p%/}; grep -qxF "${p#/}" "$W/kc.list" || { say "keep-check: keep.txt requires the path $p, the image does not have it"; bad=1; } ;;
      path\?) ;;
      \?*) n=${l#?}
        grep -qxF "$n" "$W/kc.pkgs" || grep -qxF "$n" "$W/kc.out" || opt="$opt $n" ;;
      *) grep -qxF "$l" "$W/kc.pkgs" || grep -qxF "$l" "$W/kc.out" || { say "keep-check: kept package $l is not in the image (nor in its image-left-out.txt)"; bad=1; } ;;
    esac
  done < <(sed 's/#.*//' "$k")
  [ -z "$opt" ] || say "keep-check: optional (?) packages not in this image:$opt (a tablet whose light root has one needs it here)"
  [ "$bad" = 0 ] && say "keep-check: every kept package is in the image or left out on purpose ($(grep -c . "$W/kc.out") left out: $(tr '\n' ' ' <"$W/kc.out"| sed 's/ $//')), every kept path is there"
  return $bad
}

# ---- publish: sources and .sha256, then publish.sh (image, then the signed index)
cur_index() {   # the index of the first target, into $W/cur.txt; 1 when there is none
  curl -q -fsSL -m 60 -o "$W/cur.txt" "${turls[0]}/index.txt" 2>/dev/null
}
newest() {   # INDEX: the stable image line with the highest version
  local l b='' bk=0 k
  while IFS= read -r l; do
    case $l in 'image '*) ;; *) continue ;; esac
    [ "$(omk_idx_field "$l" channel)" = stable ] || continue
    k=$(omk_idx_vnum "$(omk_idx_field "$l" version)")
    [ "$k" -gt "$bk" ] && b=$l bk=$k
  done <"$1"
  printf '%s\n' "$b"
}
sources_txt() {   # V DIR: the folder's SOURCES.txt (what it holds, then the written offer)
  local v=$1 d=$2 n e u
  n=$(imgname "$v") e=$d/build-$v.env
  {
    printf 'omarkable base image %s: source code and written offer\n\n' "$v"
    printf 'The image\n  %s\n  sha256 %s, %s bytes\n' "$n" "$(sed -n 's/^sha256=//p' "$e")" "$(sed -n 's/^size=//p' "$e")"
    printf '  Built with tools/image/build.sh from %s\n  commit %s (release %s), natively on arm64.\n' "$URL" "${SHA:-see the version}" "${TAG:-$v}"
    printf '  How it is built, audited and installed: docs/images.md in that repository.\n\nWhere this folder is\n'
    for u in "${turls[@]}"; do printf '  %s/sources/%s/\n' "$u" "$v"; done
    printf '\nWhat is in this folder\n  sources-%s.txt: one line per package of the image with its version, license and source URLs.\n' "$v"
    printf '  core/ extra/ omarchy/ omarkable/: the sources as tools/image/sources.sh fetch downloaded them\n'
    printf '  (SHA256SUMS; fetch-report.txt says ok or MISSING for each package base).\n\n'
    bash "$REPO/tools/image/sources.sh" offer "$v"
  } >"$d/sources/$v/SOURCES.txt"
}
do_publish() {
  local d n i out tl
  [ -n "$VERSION" ] || die "publish: --version is required" 2
  setup_check >&2 || die "publish: fix the setup first" 2
  d=$(outdir "$VERSION") n=$(imgname "$VERSION")
  [ -f "$d/$n" ] && [ -f "$d/$n.sha256" ] || die "publish: no $n with its .sha256 in $d (bake first)"
  tl=$TESTED
  if [ -z "$tl" ]; then
    cur_index || die "publish: the mirrors have no index to take the tested list from: give --tested-os"
    tl=$(omk_idx_field "$(newest "$W/cur.txt")" tested_remarkable_os)
    [ -n "$tl" ] || die "publish: no tested list in the mirrors' index: give --tested-os"
    say "publish: tested_remarkable_os=$tl, the newest image's list (tools/image/release.sh add-tested-os adds one after its device start)"
  fi
  [ -d "$d/sources/$VERSION" ] || die "publish: no sources folder $d/sources/$VERSION (the source offer goes up with every image)"
  cp -f "$d/sources-$VERSION.txt" "$d/sources/$VERSION/" 2>/dev/null
  sources_txt "$VERSION" "$d" || die "publish: could not write SOURCES.txt"
  for i in "${!tdests[@]}"; do
    if [ "$EXECUTE" != 1 ]; then say "would: ${tdests[$i]}: upload $n.sha256 and sources/$VERSION (rsync), verify"; continue; fi
    # the sources folder exactly (sources.sh's .cache stays here; a stale file there goes: --delete inside
    # sources/VERSION/ only, never at the root); symlinks in packaging trees are not served, so skipped
    "${rs[@]}" -rt --chmod=D755,F644 --partial-dir=.rsync-partial "$d/$n.sha256" "${tdests[$i]}/" || die "publish: ${tdests[$i]}: the .sha256 upload failed; no index changed"
    "${rs[@]}" -rt --mkpath --chmod=D755,F644 --partial-dir=.rsync-partial --exclude=.cache --delete --delete-excluded "$d/sources/$VERSION/" "${tdests[$i]}/sources/$VERSION/" 2>&1 \
      | grep -v '^skipping non-regular file' ; [ "${PIPESTATUS[0]}" = 0 ] || die "publish: ${tdests[$i]}: the sources upload failed; no index changed"
    out=$( { "${rs[@]}" -rtc -n -i "$d/$n.sha256" "${tdests[$i]}/" && "${rs[@]}" -rtc -n -i --exclude=.cache --delete --delete-excluded "$d/sources/$VERSION/" "${tdests[$i]}/sources/$VERSION/"; } 2>&1) \
      || die "publish: ${tdests[$i]}: the sources check failed: $(printf '%s' "$out" | grep -v '^skipping non-regular' | tail -n 2 | tr '\n' ' ')"
    out=$(printf '%s\n' "$out" | grep -v '^skipping non-regular file' | grep -v '^$')
    [ -z "$out" ] || die "publish: ${tdests[$i]}: the sources differ after the upload: $(printf '%s' "$out" | head -n 3 | tr '\n' ' ')"
    say "publish: ${tdests[$i]}: $n.sha256 and sources/$VERSION uploaded and verified"
  done
  local ex=(); [ "$EXECUTE" = 1 ] && ex=(--execute)
  [ -z "$MIN" ] || { ex+=(--min-os "$MIN"); say "publish: min_remarkable_os=$MIN (older capable releases get this image too)"; }
  OMK_PUBLISH_CONF=$CONF bash "$REPO/tools/image/publish.sh" ${ex[@]+"${ex[@]}"} --tested-os "$tl" --sources "${turls[0]}/sources/$VERSION/" "$d" "$VERSION" \
    || die "publish: tools/image/publish.sh failed (it changes no index before the image is on every mirror)"
}

# ---- github: the index the mirrors serve, with the image, on the release
do_github() {
  local d n
  [ -n "$VERSION" ] && [ -n "$TAG" ] || die "github: --version and --tag are required" 2
  d=$(outdir "$VERSION") n=$(imgname "$VERSION")
  [ "$EXECUTE" = 1 ] || { say "would: gh release upload $TAG -R $GHREPO --clobber index.txt index.txt.sig $n.sha256 $n"; return 0; }
  mkdir -p "$W/gh"
  curl -q -fsSL -m 60 -o "$W/gh/index.txt" "${turls[0]}/index.txt" && curl -q -fsSL -m 60 -o "$W/gh/index.txt.sig" "${turls[0]}/index.txt.sig" \
    || die "github: cannot read the index from ${turls[0]}"
  omk_idx_verify "$W/gh/index.txt" "$W/gh/index.txt.sig" "${SIGNERS:-$REPO/host/image-signers}" || die "github: the mirrors' index does not verify"
  grep -q "^image version=$VERSION " "$W/gh/index.txt" || die "github: the mirrors' index does not list $VERSION"
  local files=("$W/gh/index.txt" "$W/gh/index.txt.sig")
  [ -f "$d/$n" ] && files+=("$d/$n.sha256" "$d/$n")
  "$GH" release upload "$TAG" -R "$GHREPO" --clobber "${files[@]}" >"$W/gh.out" 2>&1 || die "github: gh release upload failed: $(tail -n 2 "$W/gh.out" | tr '\n' ' ')"
  say "github: $TAG carries $(for f in "${files[@]}"; do printf '%s ' "$(basename "$f")"; done)"
  [ -f "$d/$n" ] || return 0
  # the release notes name the image, its mirrors and its sources with the written offer (the GitHub copy
  # carries its own source offer); once per release
  "$GH" release view "$TAG" -R "$GHREPO" --json body -q .body >"$W/notes.md" 2>"$W/gh.out" || die "github: cannot read the notes of $TAG"
  grep -q '^## Base image' "$W/notes.md" && return 0
  local u line
  if [ "${NOTES:-}" = carry ]; then
    printf '\n## Base image\n\nNo new base image for this release: the assets carry %s, the newest image (its sources and written offer: %s/sources/%s/).\n' \
      "$n" "${turls[0]}" "$VERSION" >>"$W/notes.md"
    "$GH" release edit "$TAG" -R "$GHREPO" --notes-file "$W/notes.md" >"$W/gh.out" 2>&1 || die "github: gh release edit failed: $(tail -n 2 "$W/gh.out" | tr '\n' ' ')"
    return 0
  fi
  line=$(grep "^image version=$VERSION " "$W/gh/index.txt")
  {
    printf '\n## Base image\n\n`%s` (%s bytes, sha256 `%s`): the installer downloads it by default (`./install-omarchy-full.sh`), from the first mirror that answers, this release last.\n\n' \
      "$n" "$(omk_idx_field "$line" size)" "$(omk_idx_field "$line" sha256)"
    for u in "${turls[@]}"; do printf -- '- %s/%s\n' "$u" "$n"; done
    printf -- '- this release'"'"'s assets (with `index.txt`, its signature `index.txt.sig` and the `.sha256`)\n\nSource code of the software in the image: '
    for u in "${turls[@]}"; do printf '%s/sources/%s/ ' "$u" "$VERSION"; done
    printf '(`SOURCES.txt` there says what it holds).\n\n'
    bash "$REPO/tools/image/sources.sh" offer "$VERSION"
  } >>"$W/notes.md"
  "$GH" release edit "$TAG" -R "$GHREPO" --notes-file "$W/notes.md" >"$W/gh.out" 2>&1 || die "github: gh release edit failed: $(tail -n 2 "$W/gh.out" | tr '\n' ' ')"
  say "github: the notes of $TAG name the image, its mirrors and its sources with the written offer"
}

# ---- verify: what a user's computer sees
do_verify() {
  local srcs=() s i=0 line sha size os ref='' full got untested
  [ -n "$VERSION" ] || die "verify: --version is required" 2
  OMK_REPO=$REPO omk_image_config
  for s in $OMK_IMAGE_MIRRORS; do case $s in */releases/*) ;; *) srcs+=("${s%/}") ;; esac; done
  [ -z "$TAG" ] || srcs+=("${OMK_IMAGE_GITHUB_URL:-https://github.com}/$GHREPO/releases/download/$TAG")
  [ ${#srcs[@]} -ge 1 ] || die "verify: no source to check"
  [ "$EXECUTE" = 1 ] || [ "$cmd" = verify ] || { say "would: verify ${srcs[*]}"; return 0; }
  for s in "${srcs[@]}"; do
    i=$((i + 1)); mkdir -p "$W/v$i"
    curl -q -fsSL -m 60 -o "$W/v$i/index.txt" "$s/index.txt" && curl -q -fsSL -m 60 -o "$W/v$i/index.txt.sig" "$s/index.txt.sig" || die "verify: $s: no index"
    omk_idx_verify "$W/v$i/index.txt" "$W/v$i/index.txt.sig" "${SIGNERS:-$REPO/host/image-signers}" || die "verify: $s: the index signature does not verify"
    if [ -z "$ref" ]; then ref=$(lsha "$W/v$i/index.txt"); elif [ "$(lsha "$W/v$i/index.txt")" != "$ref" ]; then die "verify: $s serves another index than ${srcs[0]}"; fi
  done
  line=$(grep "^image version=$VERSION channel=stable " "$W/v1/index.txt") || die "verify: the index does not list $VERSION on stable"
  os=${OS:-$(omk_idx_field "$line" tested_remarkable_os | cut -d, -f1)}
  got=$(omk_idx_field "$(omk_idx_pick "$W/v1/index.txt" stable "$os" 0)" version)
  # No image is tested on OS: the installer offers one to an untested release at or above its
  # min_remarkable_os after its Continue? prompt (host/image.sh omk_image_probe, allow=1 for a capable
  # or --allow-untested-os release), so that pick counts, and says so.
  untested=
  if [ -z "$got" ]; then
    untested=" (untested, offered after the prompt)"
    got=$(omk_idx_field "$(omk_idx_pick "$W/v1/index.txt" stable "$os" 1)" version)
  fi
  [ "$got" = "$VERSION" ] || die "verify: the installer's pick for reMarkable OS $os$untested is '$got', not $VERSION"
  sha=$(omk_idx_field "$line" sha256) size=$(omk_idx_field "$line" size)
  say "verify: ${#srcs[@]} source(s) serve the same index, signature good; the pick for reMarkable OS $os$untested is $VERSION"
  i=0
  for s in "${srcs[@]}"; do
    i=$((i + 1)); full=0
    { [ $i = 1 ] || [ $i = ${#srcs[@]} ]; } && [ "${QUICK:-0}" = 0 ] && full=1
    if [ $full = 1 ]; then
      rm -f "$W/img"
      curl -q -fsSL -m 7200 -o "$W/img" "$s/$(omk_idx_field "$line" file)" || die "verify: $s: the image download failed"
      [ "$(lsha "$W/img")" = "$sha" ] && [ "$(wc -c <"$W/img" | tr -d ' ')" = "$size" ] || die "verify: $s: the image does not match the index"
      say "verify: $s: the image downloaded, sha256 $sha and $size bytes as the index says"
    else
      got=$(curl -q -fsSIL -m 60 "$s/$(omk_idx_field "$line" file)" 2>/dev/null | tr -d '\r' | awk 'tolower($1) == "content-length:" { n = $2 } END { print n }')
      [ "$got" = "$size" ] || die "verify: $s: the image is served with $got bytes, the index says $size"
      say "verify: $s: the image is served with $size bytes"
    fi
  done
  rm -f "$W/img"
}

# ---- add-tested-os: the compat watcher's new release, after its device start
do_add_tested() {
  local v ex=()
  case $ADDOS in [0-9]*.[0-9]*.[0-9]*.[0-9]*) ;; *) die "add-tested-os OS: a reMarkable OS version such as 3.30.0.121" 2 ;; esac
  [ -f "$CONF" ] || die "no publish config at $CONF" 2
  [ "$EXECUTE" = 1 ] && ex=(--execute)
  OMK_PUBLISH_CONF=$CONF bash "$REPO/tools/image/publish.sh" ${ex[@]+"${ex[@]}"} --add-tested-os "$ADDOS" ${IMGV:+--image "$IMGV"} || die "add-tested-os: tools/image/publish.sh failed"
  [ "$EXECUTE" = 1 ] || return 0
  cur_index || die "add-tested-os: cannot read the new index"
  if [ -n "$IMGV" ]; then v=$IMGV; else v=$(omk_idx_field "$(omk_idx_pick "$W/cur.txt" stable "$ADDOS" 0)" version); fi
  [ -n "$v" ] || die "add-tested-os: the new index offers no image for $ADDOS"
  VERSION=$v TAG=${v%-*} OS=$ADDOS
  OUT=$W/none do_github
  QUICK=1 do_verify
  # GitHub's Latest release carries a copy of the index too (a small release carries the image over)
  local lt; lt=$("$GH" release view -R "$GHREPO" --json tagName -q .tagName 2>/dev/null | tr -d ' \r\n')
  if [ -n "$lt" ] && [ "$lt" != "$TAG" ]; then TAG=$lt; OUT=$W/none do_github; QUICK=1 do_verify; fi
}

# ---- carry: a release without a new image still carries the newest one on GitHub
do_carry() {
  local line
  [ -n "$TAG" ] || die "carry: --tag is required" 2
  [ -f "$CONF" ] || die "no publish config at $CONF" 2
  [ ${#turls[@]} -ge 1 ] && [ -n "${turls[0]}" ] || die "carry: the publish config lists no target with url=" 2
  cur_index || die "carry: cannot read the mirrors' index"
  line=$(newest "$W/cur.txt"); VERSION=$(omk_idx_field "$line" version)
  [ -n "$VERSION" ] || die "carry: the mirrors' index names no stable image"
  OUT=$W/carry; local d=$OUT n; n=$(imgname "$VERSION"); mkdir -p "$d"
  [ "$EXECUTE" = 1 ] || { say "would: carry $n (the newest image) with the mirrors' index to $TAG"; return 0; }
  if [ -f "$(outdir_cache "$VERSION")/$n" ] && [ "$(lsha "$(outdir_cache "$VERSION")/$n")" = "$(omk_idx_field "$line" sha256)" ]; then
    ln -s "$(outdir_cache "$VERSION")/$n" "$d/$n"
  else
    curl -q -fsSL -m 7200 -o "$d/$n" "${turls[0]}/$n" || die "carry: cannot download $n from ${turls[0]}"
  fi
  [ "$(lsha "$d/$n")" = "$(omk_idx_field "$line" sha256)" ] || die "carry: $n does not match the signed index"
  printf '%s  %s\n' "$(omk_idx_field "$line" sha256)" "$n" >"$d/$n.sha256"
  NOTES=carry do_github
  QUICK=1 do_verify
}

case $cmd in
  keep-check) keep_check "$KC_ARCHIVE" "${KC_KEEP:-$REPO/full/keep.txt}" || exit 1 ;;
  check) setup_check "$CHECK" && say "check: the publish config, builder $BUILDER, $((${#tdests[@]})) target(s), the sign key, the audit patterns and gh ($GHREPO) are ready" || exit 2 ;;
  bake) do_bake ;;
  publish) do_publish ;;
  github) do_github ;;
  verify) EXECUTE=1; do_verify ;;
  add-tested-os) do_add_tested ;;
  carry) do_carry ;;
  all)
    [ -n "$SHA" ] && [ -n "$TAG" ] || die "all: --sha and --tag are required" 2
    if [ "$EXECUTE" != 1 ]; then
      setup_check all || die "all: fix the setup first" 2
      say "plan: bake ${VERSION:-the release} from ${SHA:0:12} on $BUILDER, publish to ${#tdests[@]} mirror(s) (the image, then the signed index), attach to $TAG ($GHREPO), verify as a user"
      exit 0
    fi
    do_bake; do_publish; do_github; do_verify
    say "done: $VERSION is on every mirror and on $TAG, verified" ;;
esac

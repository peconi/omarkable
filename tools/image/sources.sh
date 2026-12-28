#!/usr/bin/env bash
# tools/image/sources.sh: the source offer of a base image (docs/images.md section 4b). A base image
# carries GPL software in binary form, so every image gets a manifest of the matching sources next to
# it, and this script can download those sources into a folder for a mirror. It never uploads.
#
#   tools/image/sources.sh manifest TREE SYNC_DIR OUT [--image NAME]
#        OUT lists every package installed in TREE (its pacman database, TREE/var/lib/pacman/local):
#        name, version, package base, license, the repository it came from (the package databases
#        SYNC_DIR/*.db of the root it was built from: core, extra, alarm, omarchy) and its source URLs:
#          source=     the complete source package (Arch Linux's sources archive, with the upstream
#                      tarballs and patches) where one exists, else the packaging tree
#          packaging=  the PKGBUILD and patches the binary was built from (Arch Linux's packaging git at
#                      the version's tag; Arch Linux ARM's PKGBUILDs for its own packages and for the
#                      ones it changes, a pkgrel with a fraction such as 1.1; Omarchy's omarchy-pkgs)
#          upstream=   the project's own home (the package's URL field)
#        An app line (app name=... source=FILE sha256=...; tools/image/doom.sh) is a program omarkable
#        builds itself: its source tarball lies next to OUT.
#   tools/image/sources.sh fetch MANIFEST DEST [--only NAME[,NAME...]] [--allsource]
#        downloads the sources into DEST/<repo>/<base>-<version>/ (one folder per package base; an app
#        line's tarball, checked against its sha256, into DEST/omarkable/<name>-<version>/),
#        writes DEST/SHA256SUMS and DEST/fetch-report.txt (ok or MISSING per package base). Exit 0 when
#        every one was found, 1 when something is missing (the report names it). --allsource also runs
#        `makepkg --allsource` in each packaging tree that has no complete source package (an Arch
#        host, not as root), which downloads the upstream sources the PKGBUILD names.
#   tools/image/sources.sh offer VERSION [--date YYYY-MM-DD]
#        prints the written offer of image VERSION's sources folder (the section of its SOURCES.txt;
#        --date is the day the offer starts, today in UTC by default). Requests go to OFFER_CONTACT
#        below, the public repository's issues, as in the release notes' offer: the one place that
#        names the contact (omarkable has no mail address).
# Runs on Linux and macOS (bash 3.2 or newer; tar, curl).
set -u -o pipefail
export LC_ALL=C

die() { printf 'sources: %s\n' "$*" >&2; exit "${2:-1}"; }
ARCH_SRC=${OMK_SOURCES_ARCH_SRC:-https://sources.archlinux.org/sources/packages}
ARCH_GIT=${OMK_SOURCES_ARCH_GIT:-https://gitlab.archlinux.org/archlinux/packaging/packages}
ALARM_GIT=${OMK_SOURCES_ALARM_GIT:-https://github.com/archlinuxarm/PKGBUILDs}
OMARCHY_GIT=${OMK_SOURCES_OMARCHY_GIT:-https://github.com/omacom/omarchy-pkgs}
CODELOAD=${OMK_SOURCES_CODELOAD:-https://codeload.github.com}
OFFER_CONTACT=https://github.com/peconi/omarkable/issues

# desc FILE SECTION: the lines of one %SECTION% of a pacman desc file
desc() { awk -v s="%$2%" '$0 == s { on = 1; next } /^%.*%$/ { on = 0 } on && NF { print }' "$1"; }
urlenc() { printf '%s' "$1" | sed 's/:/%3A/g; s/+/%2B/g'; }

manifest() {
  local tree=$1 sync=$2 out=$3 image=$4 d n v b lic url repo alv tag src pkg alarm tmp
  [ -d "$tree/var/lib/pacman/local" ] || die "no pacman database in $tree" 2
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/omk-sources.XXXXXX") || exit 2
  # every repository's package folders (NAME-VERSION), in pacman.conf's order
  for db in core extra alarm aur omarchy; do
    [ -f "$sync/$db.db" ] || continue
    tar -tf "$sync/$db.db" 2>/dev/null | sed 's|^\./||' | sed -n 's|/.*||p' | grep -v '^\.\{0,1\}$' | sort -u | sed "s|^|$db |" >> "$tmp/repos"
  done
  [ -s "$tmp/repos" ] || { rm -rf "$tmp"; die "no package databases in $sync" 2; }
  {
    echo "format=1"
    echo "image=${image:-unknown}"
    echo "generated_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "# One line per installed package: its source for the GPL and LGPL offer (tools/image/sources.sh fetch)."
    for d in "$tree"/var/lib/pacman/local/*/; do
      [ -f "$d/desc" ] || continue
      n=$(desc "$d/desc" NAME); v=$(desc "$d/desc" VERSION); b=$(desc "$d/desc" BASE); b=${b:-$n}
      lic=$(desc "$d/desc" LICENSE | tr ' ' '_' | paste -sd, -); lic=${lic:-unknown}
      url=$(desc "$d/desc" URL | head -n 1 | tr -d ' '); url=${url:-none}
      repo=$(awk -v k="$n-$v" '$2 == k { print $1; exit }' "$tmp/repos")
      repo=${repo:-local}
      alv=${v%-*}-$(printf '%s' "${v##*-}" | cut -d. -f1)   # pkgrel 1.1 -> 1: Arch Linux's own build
      tag=$(printf '%s' "$alv" | tr ':' '-')
      alarm=''
      case $repo in
        core | extra)
          src="$ARCH_SRC/$(urlenc "$b-$alv").src.tar.gz"
          pkg="$ARCH_GIT/$b/-/archive/$tag/$b-$tag.tar.gz"
          [ "$alv" != "$v" ] && alarm="$ALARM_GIT/tree/master/$repo/$b" ;;
        alarm) pkg="$ALARM_GIT/tree/master/alarm/$b"; src=$pkg ;;
        aur) pkg="https://aur.archlinux.org/cgit/aur.git/snapshot/$b.tar.gz"; src=$pkg ;;
        omarchy) pkg="$OMARCHY_GIT/tree/master/pkgbuilds/$b"; src=$pkg ;;
        *) pkg=none; src=$url ;;
      esac
      printf 'package name=%s version=%s base=%s repo=%s license=%s upstream=%s source=%s packaging=%s%s\n' \
        "$n" "$v" "$b" "$repo" "$lic" "$url" "$src" "$pkg" "${alarm:+ alarm=$alarm}"
    done
  } > "$out.partial" || { rm -rf "$tmp"; die "could not write $out"; }
  rm -rf "$tmp"
  mv -f "$out.partial" "$out"
  echo "sources: $out lists $(grep -c '^package ' "$out") packages ($(grep '^package ' "$out" | sed 's/.* repo=\([^ ]*\).*/\1/' | sort | uniq -c | awk '{ printf "%s%s %s", s, $2, $1; s = ", " }'))"
}

field() { printf '%s\n' "$1" | tr ' ' '\n' | sed -n "s/^$2=//p" | head -n 1; }
get() { curl -q -fsSL --retry 2 --max-time "${OMK_SOURCES_TIMEOUT:-600}" -o "$2.part" "$1" 2>/dev/null && mv -f "$2.part" "$2" || { rm -f "$2.part"; return 1; }; }
# snapshot NAME OWNER/REPO: one download of a whole packaging repository, unpacked once into DEST/.cache
snapshot() {
  local c=$DEST/.cache/$1
  [ -d "$c/tree" ] && { echo "$c/tree"; return 0; }
  mkdir -p "$c" && get "$CODELOAD/$2/tar.gz/refs/heads/master" "$c/master.tar.gz" || return 1
  mkdir -p "$c/tree.partial" && tar -xzf "$c/master.tar.gz" -C "$c/tree.partial" --strip-components=1 && mv "$c/tree.partial" "$c/tree" || return 1
  date -u +%Y-%m-%dT%H:%M:%SZ > "$c/fetched_utc"
  echo "$c/tree"
}
copy_tree() {   # SNAPSHOT_TREE SUBDIR DIR
  [ -d "$1/$2" ] || return 1
  mkdir -p "$3/packaging" && (cd "$1/$2" && tar -cf - .) | (cd "$3/packaging" && tar -xf -)
}

fetch() {
  local man=$1 only=$2 allsrc=$3 line n v b repo src pkg alarm dir what st tree f missing=0 total=0
  [ -f "$man" ] || die "no manifest $man" 2
  mkdir -p "$DEST" || exit 2
  : > "$DEST/fetch-report.txt.partial"
  while IFS= read -r line; do
    case $line in 'package '*) ;; 'app '*) ;; *) continue ;; esac
    n=$(field "$line" name); v=$(field "$line" version); b=$(field "$line" base); repo=$(field "$line" repo)
    case $line in 'app '*) b=$n; repo=omarkable ;; esac
    src=$(field "$line" source); pkg=$(field "$line" packaging); alarm=$(field "$line" alarm)
    if [ -n "$only" ]; then case ",$only," in *",$n,"* | *",$b,"*) ;; *) continue ;; esac; fi
    dir=$DEST/$repo/$b-$(printf '%s' "$v" | tr ':' '_')
    [ -f "$dir/.done" ] && continue
    total=$((total + 1)); st=MISSING; what=''
    mkdir -p "$dir"
    case $repo in
      core | extra)
        if get "$src" "$dir/$b-${v}.src.tar.gz"; then st=ok; what="complete source package"
        elif get "$pkg" "$dir/packaging.tar.gz"; then st=ok; what="packaging tree (Arch Linux git)"; fi
        if [ -n "$alarm" ]; then
          if tree=$(snapshot alarm archlinuxarm/PKGBUILDs) && copy_tree "$tree" "$repo/$b" "$dir"; then what="$what + Arch Linux ARM's changes"
          elif [ -n "$tree" ]; then what="$what (Arch Linux ARM keeps no PKGBUILD of its own for it: a rebuild of Arch Linux's)"
          else st=MISSING; what="$what, Arch Linux ARM's PKGBUILDs could not be downloaded"; fi
        fi ;;
      alarm) tree=$(snapshot alarm archlinuxarm/PKGBUILDs) && copy_tree "$tree" "alarm/$b" "$dir" && { st=ok; what="Arch Linux ARM PKGBUILD"; } ;;
      omarchy) tree=$(snapshot omarchy omacom/omarchy-pkgs) && copy_tree "$tree" "pkgbuilds/$b" "$dir" && { st=ok; what="omarchy-pkgs PKGBUILD"; } ;;
      aur) get "$pkg" "$dir/$b.tar.gz" && { st=ok; what="AUR snapshot"; } ;;
      omarkable)   # an app's own build (doom.sh record): its source tarball lies next to the manifest
        f=$(dirname "$man")/$src
        if [ -f "$f" ] && [ "$( (sha256sum "$f" 2>/dev/null || shasum -a 256 "$f") | cut -d' ' -f1)" = "$(field "$line" sha256)" ]; then
          cp "$f" "$dir/$src" && { st=ok; what="omarkable's build: the source tarball next to the manifest"; }
        else what="the source tarball $src next to the manifest is missing or another file"; fi ;;
      *) what="not from a package repository (upstream: $(field "$line" upstream))" ;;
    esac
    if [ "$st" = ok ] && [ "$allsrc" = 1 ] && [ -f "$dir/packaging/PKGBUILD" ] && command -v makepkg >/dev/null; then
      (cd "$dir/packaging" && makepkg --allsource --skippgpcheck >/dev/null 2>&1) && what="$what + makepkg --allsource" || what="$what (makepkg --allsource failed)"
    fi
    [ "$st" = ok ] && : > "$dir/.done" || missing=$((missing + 1))
    printf '%s\t%s\t%s\t%s\t%s\n' "$st" "$repo" "$b" "$v" "$what" >> "$DEST/fetch-report.txt.partial"
  done < "$man"
  if [ -f "$DEST/fetch-report.txt" ]; then
    awk -F'\t' 'NR == FNR { seen[$3] = 1; print; next } !($3 in seen)' "$DEST/fetch-report.txt.partial" "$DEST/fetch-report.txt" > "$DEST/fetch-report.txt.new" \
      && mv -f "$DEST/fetch-report.txt.new" "$DEST/fetch-report.txt" && rm -f "$DEST/fetch-report.txt.partial"
  else mv -f "$DEST/fetch-report.txt.partial" "$DEST/fetch-report.txt"; fi
  (cd "$DEST" && find . -path ./.cache -prune -o -type f ! -name SHA256SUMS ! -name .done ! -name 'fetch-report.txt' -print | sort | sed 's|^\./||' \
    | while IFS= read -r f; do sha256sum "$f" 2>/dev/null || shasum -a 256 "$f"; done) > "$DEST/SHA256SUMS"
  echo "sources: fetched $((total - missing)) of $total package bases into $DEST ($missing missing; report: $DEST/fetch-report.txt)"
  [ "$missing" = 0 ]
}

# offer VERSION DAY: the written offer, its text indented by two spaces and wrapped at 98 columns
offer() {
  echo 'Written offer'
  printf '%s\n' "For at least three years from $2, and for as long as this image is offered, anyone who received this image may ask for the complete corresponding source code of any program in it that is under the GPL or LGPL, including the upstream source tarballs the packaging trees in this folder name. To ask, open an issue at $OFFER_CONTACT with the image version ($1) and the package names. We send it by download at no charge, or on a physical medium for no more than the cost of the medium and postage." \
    | awk '{ l = ""; for (i = 1; i <= NF; i++) { if (l != "" && length(l) + 1 + length($i) > 96) { print "  " l; l = $i } else l = (l == "" ? $i : l " " $i) } if (l != "") print "  " l }'
}

cmd=${1:-}; [ $# -gt 0 ] && shift
case $cmd in
  manifest)
    [ $# -ge 3 ] || die "manifest TREE SYNC_DIR OUT [--image NAME]" 2
    tree=$1 sync=$2 out=$3 image=''; shift 3
    [ "${1:-}" = --image ] && image=${2:-}
    manifest "$tree" "$sync" "$out" "$image" ;;
  fetch)
    [ $# -ge 2 ] || die "fetch MANIFEST DEST [--only NAME[,NAME...]] [--allsource]" 2
    man=$1 DEST=$2 only='' allsrc=0; shift 2
    while [ $# -gt 0 ]; do
      case $1 in --only) only=${2:-}; shift ;; --allsource) allsrc=1 ;; *) die "unknown option $1" 2 ;; esac
      shift
    done
    case $DEST in /*) ;; *) DEST=$(pwd)/$DEST ;; esac
    fetch "$man" "$only" "$allsrc" ;;
  offer)
    [ $# -ge 1 ] || die "offer VERSION [--date YYYY-MM-DD]" 2
    ver=$1 day=$(date -u +%Y-%m-%d); shift
    [ "${1:-}" = --date ] && day=${2:-}
    case $day in [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) ;; *) die "offer: --date wants YYYY-MM-DD, not '$day'" 2 ;; esac
    offer "$ver" "$day" ;;
  *) sed -n '2,/^set -u/p' "$0" | sed '$d; s/^# \{0,1\}//'; [ -z "$cmd" ] || [ "$cmd" = -h ] || [ "$cmd" = --help ] || exit 2 ;;
esac

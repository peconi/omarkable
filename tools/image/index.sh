#!/usr/bin/env bash
# tools/image/index.sh: the signed index of base images (docs/images.md; format in host/image.sh).
#
#   tools/image/index.sh add INDEX BUILD_ENV --tested-os V[,V...] [--min-os V] [--sources URL]
#        add (or replace, same version and channel) the image of a build record (build-VERSION.env)
#   tools/image/index.sh sign INDEX KEY       stamp signed_utc, then INDEX.sig with ssh-keygen -Y sign
#   tools/image/index.sh tested INDEX OS [--image VERSION] [--channel C]
#        add reMarkable OS OS to an image's tested_remarkable_os (default: the highest version on the
#        channel, stable by default); the signature is removed: sign again before publishing
#   tools/image/index.sh verify INDEX [SIGNERS]   check INDEX.sig (default signers: host/image-signers)
#   tools/image/index.sh pick INDEX CHANNEL OS [--allow-untested]   the line an installer would take
# Runs on macOS and Linux (bash 3.2 or newer, ssh-keygen); writes only INDEX and INDEX.sig.
set -u -o pipefail
REPO=$(cd "$(dirname "$0")/../.." && pwd -P)
# shellcheck source=host/image.sh
. "$REPO/host/image.sh"
die() { printf 'index: %s\n' "$*" >&2; exit "${2:-1}"; }

cmd=${1:-}; [ $# -gt 0 ] && shift
case $cmd in
  add)
    [ $# -ge 2 ] || die "add INDEX BUILD_ENV --tested-os V[,V...] [--min-os V] [--sources URL]" 2
    idx=$1 env=$2; shift 2
    tested='' min='' src=''
    while [ $# -gt 0 ]; do
      case $1 in
        --tested-os) tested=${2:-}; shift ;;
        --min-os) min=${2:-}; shift ;;
        --sources) src=${2:-}; shift ;;
        *) die "unknown option $1" 2 ;;
      esac
      shift
    done
    case $tested in '' | *[!0-9.,]*) die "--tested-os takes reMarkable OS versions such as 3.29.1.0, comma separated" 2 ;; esac
    min=${min:-${tested%%,*}}
    case $min in *[!0-9.]*) die "--min-os takes a version such as 3.29.1.0" 2 ;; esac
    case $src in *[[:space:]]*) die "--sources takes a URL without spaces" 2 ;; esac
    [ -f "$env" ] || die "no build record $env"
    g() { sed -n "s/^$1=//p" "$env" | head -n 1; }
    line="image version=$(g version) channel=$(g channel) file=$(g file) sha256=$(g sha256) size=$(g size) tree_kib=$(g tree_kib) created=$(g built_utc) min_remarkable_os=$min tested_remarkable_os=$tested sources=${src:-see-docs/images.md}"
    omk_idx_valid "$line" || die "the build record $env gives an incomplete index line: $line"
    tmp=$idx.new.$$
    {
      echo "format=1"
      echo "signed_utc=unsigned"
      if [ -f "$idx" ]; then
        while IFS= read -r l; do
          case $l in 'image '*) ;; *) continue ;; esac
          [ "$(omk_idx_field "$l" version)" = "$(g version)" ] && [ "$(omk_idx_field "$l" channel)" = "$(g channel)" ] && continue
          echo "$l"
        done <"$idx"
      fi
      echo "$line"
    } >"$tmp" && mv -f "$tmp" "$idx" || die "could not write $idx"
    rm -f "$idx.sig"
    echo "index: $idx now lists $(grep -c '^image ' "$idx") image(s); sign it before publishing"
    ;;
  tested)
    # add one reMarkable OS to an image's tested list (the compat watcher's release, after its device
    # start); the signature is removed (sign again). Default image: the highest version on the channel.
    [ $# -ge 2 ] || die "tested INDEX OS [--image VERSION] [--channel C]" 2
    idx=$1 os=$2; shift 2
    want='' ch=stable
    while [ $# -gt 0 ]; do
      case $1 in
        --image) want=${2:-}; shift ;;
        --channel) ch=${2:-}; shift ;;
        *) die "unknown option $1" 2 ;;
      esac
      shift
    done
    case $os in [0-9]*.[0-9]*.[0-9]*.[0-9]*) case $os in *[!0-9.]* | *..* | *.) die "tested: '$os' is not a reMarkable OS version such as 3.30.0.121" 2 ;; esac ;;
      *) die "tested: '$os' is not a reMarkable OS version such as 3.30.0.121" 2 ;; esac
    [ -f "$idx" ] || die "no index $idx"
    if [ -z "$want" ]; then
      best='' bk=''
      while IFS= read -r l; do
        case $l in 'image '*) ;; *) continue ;; esac
        [ "$(omk_idx_field "$l" channel)" = "$ch" ] || continue
        v=$(omk_idx_field "$l" version); k=$(omk_idx_vnum "$v")
        if [ -z "$bk" ] || [ "$k" -gt "$bk" ]; then best=$v bk=$k; fi
      done <"$idx"
      [ -n "$best" ] || die "tested: $idx has no $ch image"
      want=$best
    fi
    n=0 tmp=$idx.new.$$
    while IFS= read -r l; do
      case $l in
        'image '*)
          if [ "$(omk_idx_field "$l" version)" = "$want" ] && [ "$(omk_idx_field "$l" channel)" = "$ch" ]; then
            n=$((n + 1)); cur=$(omk_idx_field "$l" tested_remarkable_os)
            case ",$cur," in *",$os,"*) ;; *) l=$(printf '%s\n' "$l" | sed "s/ tested_remarkable_os=[^ ]*/ tested_remarkable_os=${cur:+$cur,}$os/") ;; esac
          fi ;;
        signed_utc=*) l=signed_utc=unsigned ;;
      esac
      printf '%s\n' "$l"
    done <"$idx" >"$tmp" || die "could not write $idx"
    [ "$n" = 1 ] || { rm -f "$tmp"; die "tested: $idx has no $ch image $want"; }
    mv -f "$tmp" "$idx" || die "could not write $idx"
    rm -f "$idx.sig"
    echo "index: $want now lists tested_remarkable_os=$(omk_idx_field "$(grep "^image version=$want channel=$ch " "$idx")" tested_remarkable_os); sign it before publishing"
    ;;
  sign)
    [ $# = 2 ] || die "sign INDEX KEY" 2
    idx=$1 key=$2
    [ -f "$idx" ] && [ -f "$key" ] || die "no index $idx or key $key"
    sed "s/^signed_utc=.*/signed_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)/" "$idx" >"$idx.new.$$" && mv -f "$idx.new.$$" "$idx" || die "could not stamp $idx"
    rm -f "$idx.sig"
    ssh-keygen -q -Y sign -f "$key" -n "$OMK_IMAGE_NAMESPACE" "$idx" </dev/null || die "ssh-keygen -Y sign failed"
    [ -s "$idx.sig" ] || die "no signature written"
    echo "index: signed $idx ($idx.sig)"
    ;;
  verify)
    [ $# -ge 1 ] || die "verify INDEX [SIGNERS]" 2
    if omk_idx_verify "$1" "$1.sig" "${2:-$REPO/host/image-signers}"; then echo "index: signature good"; else die "the signature of $1 does not verify"; fi
    ;;
  pick)
    [ $# -ge 3 ] || die "pick INDEX CHANNEL OS [--allow-untested]" 2
    a=0; [ "${4:-}" = --allow-untested ] && a=1
    omk_idx_pick "$1" "$2" "$3" "$a" || die "no $2 image for reMarkable OS $3"
    ;;
  *) sed -n '2,/^set -u/p' "$0" | sed '$d; s/^# \{0,1\}//'; [ -z "$cmd" ] || [ "$cmd" = -h ] || [ "$cmd" = --help ] || exit 2 ;;
esac

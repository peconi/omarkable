# shellcheck shell=bash
# Base images from this computer (docs/images.md): read the signed index on the image mirrors, pick
# the latest image for the tablet's reMarkable OS, download and check it, and hand it to the tablet.
# Sourced by install-omarchy.sh (after host/common.sh and host/ssh.sh) and by tools/image/index.sh
# (only the omk_idx_* functions, which need nothing else).
#
# The index (index.txt) is plain text, so a computer needs no JSON tool:
#   format=1
#   signed_utc=2026-12-27T22:00:00Z
#   image version=v1.0.605-eab0acd channel=stable file=omarkable-base-v1.0.605-eab0acd-aarch64.tar.gz sha256=<64 hex> size=<bytes> tree_kib=<KiB> created=<UTC> min_remarkable_os=3.29.1.0 tested_remarkable_os=3.29.1.0,3.30.0.0 sources=<URL>
# One `image` line per image (any version may have one); values have no spaces. index.txt.sig is
# its detached signature (ssh-keygen -Y sign, namespace omarkable-image), checked against the
# allowed signers file (host/image-signers in this repository; forks replace it with their own key).

OMK_IMAGE_NAMESPACE=omarkable-image
OMK_IMAGE_IDENTITY=omarkable-images

# omk_idx_field LINE KEY: the value of KEY on an index line.
omk_idx_field() { printf '%s\n' "$1" | tr ' ' '\n' | sed -n "s/^$2=//p" | head -n 1; }

# omk_idx_vnum VERSION: a sortable number for vTRAIN.N-SHA7 (train major, minor, N).
omk_idx_vnum() {
  printf '%s\n' "$1" | sed -n 's/^v\([0-9][0-9]*\)\.\([0-9][0-9]*\)\.\([0-9][0-9]*\).*/\1 \2 \3/p' |
    awk '{ printf "%d%04d%08d\n", $1, $2, $3 }'
}

# omk_idx_valid LINE: every field present and well formed (a file name without a slash, a sha256).
omk_idx_valid() {
  local v f s z
  v=$(omk_idx_field "$1" version) f=$(omk_idx_field "$1" file) s=$(omk_idx_field "$1" sha256) z=$(omk_idx_field "$1" size)
  [ -n "$(omk_idx_vnum "$v")" ] || return 1
  case $f in '' | */* | .* | *[!A-Za-z0-9._+-]*) return 1 ;; esac
  case $s in *[!0-9a-f]* | '') return 1 ;; esac
  [ ${#s} = 64 ] || return 1
  case $z in '' | *[!0-9]*) return 1 ;; esac
  return 0
}

# omk_idx_pick INDEX CHANNEL OS [ALLOW_UNTESTED]: the image line with the highest version on CHANNEL
# that was tested on reMarkable OS OS (or, with ALLOW_UNTESTED=1, whose min_remarkable_os is not newer).
omk_idx_pick() {
  local idx=$1 ch=$2 os=$3 allow=${4:-0} line best="" bestn=0 n tested min
  [ "$(sed -n 's/^format=//p' "$idx" | head -n 1)" = 1 ] || return 1
  while IFS= read -r line; do
    case $line in 'image '*) ;; *) continue ;; esac
    omk_idx_valid "$line" || continue
    [ "$(omk_idx_field "$line" channel)" = "$ch" ] || continue
    tested=$(omk_idx_field "$line" tested_remarkable_os)
    case ",$tested," in
      *",$os,"*) ;;
      *)
        [ "$allow" = 1 ] || continue
        min=$(omk_idx_field "$line" min_remarkable_os)
        [ -z "$min" ] || [ "$(printf '%s\n%s\n' "$min" "$os" | sort -t. -k1,1n -k2,2n -k3,3n -k4,4n | head -n 1)" = "$min" ] || continue
        ;;
    esac
    n=$(omk_idx_vnum "$(omk_idx_field "$line" version)")
    if [ "$n" -gt "$bestn" ]; then bestn=$n best=$line; fi
  done <"$idx"
  [ -n "$best" ] || return 1
  printf '%s\n' "$best"
}

# omk_idx_verify INDEX SIG SIGNERS: the detached signature is good for one of the allowed signers.
omk_idx_verify() {
  [ -s "$1" ] && [ -s "$2" ] && [ -s "$3" ] || return 1
  ssh-keygen -Y verify -f "$3" -I "$OMK_IMAGE_IDENTITY" -n "$OMK_IMAGE_NAMESPACE" -s "$2" <"$1" >/dev/null 2>&1
}

# ---- the installer side (needs host/common.sh and host/ssh.sh)

# omk_image_github CONF: the last-resort source from a `github OWNER/REPO TAG` line, the GitHub release
# that carries the same signed index and image: https://github.com/OWNER/REPO/releases/download/TAG,
# or https://github.com/OWNER/REPO/releases/latest/download for the tag `latest`
# (OMK_IMAGE_GITHUB_URL replaces https://github.com for tests). Nothing for a malformed line.
omk_image_github() {
  local line repo tag rest
  line=$(sed -n 's/^github[[:space:]]\{1,\}//p' "$1" 2>/dev/null | head -n 1)
  read -r repo tag rest <<EOF
$line
EOF
  [ -z "$rest" ] || return 0
  case $repo in */*/* | .* | */.* | */ | /* | *[!A-Za-z0-9._/-]*) return 0 ;; */*) ;; *) return 0 ;; esac
  case $tag in '' | .* | *[!A-Za-z0-9._-]*) return 0 ;; esac
  # latest: GitHub's Latest release (releases/latest/download/NAME redirects to its asset): every
  # release carries its own image (docs/publishing.md), so the line never changes between releases
  if [ "$tag" = latest ]; then printf '%s/%s/releases/latest/download\n' "${OMK_IMAGE_GITHUB_URL:-https://github.com}" "$repo"; return 0; fi
  printf '%s/%s/releases/download/%s\n' "${OMK_IMAGE_GITHUB_URL:-https://github.com}" "$repo" "$tag"
}

# Pull configuration: the sources (base URLs that hold index.txt), the channel and the signers file.
# Defaults come from host/image-mirrors.conf (OMK_IMAGE_CONF for tests): every `mirror` line in order,
# then the `github` release last. OMK_IMAGE_MIRRORS (space separated) replaces that whole list (an
# empty value: no source, the on-tablet install); OMK_IMAGE_CHANNEL and OMK_IMAGE_SIGNERS override the
# rest (forks and tests).
omk_image_config() {
  local conf=${OMK_IMAGE_CONF:-$OMK_REPO/host/image-mirrors.conf} gh
  OMK_IMAGE_CHANNEL=${OMK_IMAGE_CHANNEL:-$(sed -n 's/^channel[[:space:]]\{1,\}//p' "$conf" 2>/dev/null | head -n 1)}
  OMK_IMAGE_CHANNEL=${OMK_IMAGE_CHANNEL:-stable}
  if [ -z "${OMK_IMAGE_MIRRORS+x}" ]; then
    OMK_IMAGE_MIRRORS=$(sed -n 's/^mirror[[:space:]]\{1,\}\([^[:space:]]*\).*/\1/p' "$conf" 2>/dev/null | tr '\n' ' ')
    gh=$(omk_image_github "$conf")
    [ -z "$gh" ] || OMK_IMAGE_MIRRORS=$OMK_IMAGE_MIRRORS$gh
  fi
  OMK_IMAGE_SIGNERS=${OMK_IMAGE_SIGNERS:-$OMK_REPO/host/image-signers}
}

# omk_image_probe: find a mirror whose signed index offers an image for this tablet. Sets
# OMK_IMAGE_LINE (the index line) and OMK_IMAGE_BASE (that mirror's URL); returns 1 when no mirror
# answers with a good signature and a matching image (offline, no mirrors, nothing for this OS).
# shellcheck disable=SC2034  # OMK_IMAGE_WHY is read by host/full.sh
OMK_IMAGE_LINE='' OMK_IMAGE_BASE='' OMK_IMAGE_WHY=''
# shellcheck disable=SC2034
omk_image_probe() {
  local m d=$OMK_TMP/image-index allow
  omk_image_config
  OMK_IMAGE_LINE='' OMK_IMAGE_BASE='' OMK_IMAGE_WHY=''
  if [ -z "${OMK_IMAGE_MIRRORS// /}" ]; then OMK_IMAGE_WHY="no image mirrors are configured (host/image-mirrors.conf)"; return 1; fi
  if [ ! -s "$OMK_IMAGE_SIGNERS" ]; then OMK_IMAGE_WHY="no allowed signers file at $OMK_IMAGE_SIGNERS"; return 1; fi
  mkdir -p "$d" || return 1
  for m in $OMK_IMAGE_MIRRORS; do
    m=${m%/}
    rm -f "$d/index.txt" "$d/index.txt.sig"
    if ! curl -q -fsSL --connect-timeout 10 --max-time 60 -o "$d/index.txt" "$m/index.txt" 2>/dev/null ||
      ! curl -q -fsSL --connect-timeout 10 --max-time 60 -o "$d/index.txt.sig" "$m/index.txt.sig" 2>/dev/null; then
      OMK_IMAGE_WHY="$m: the index could not be downloaded"; omk_info "image mirror $m: no index (trying the next one)"; continue
    fi
    if ! omk_idx_verify "$d/index.txt" "$d/index.txt.sig" "$OMK_IMAGE_SIGNERS"; then
      OMK_IMAGE_WHY="$m: the index signature does not verify"; omk_warn "image mirror $m: the index signature does not verify; not used"; continue
    fi
    # an untested release with every capability (omk_check_os) takes an image not tested on it,
    # as --allow-untested-os does; min_remarkable_os still holds
    allow=${OMK_ALLOW_UNTESTED_OS:-0}; [ "${OMK_OS_CAPABLE:-0}" = 1 ] && allow=1
    if OMK_IMAGE_LINE=$(omk_idx_pick "$d/index.txt" "$OMK_IMAGE_CHANNEL" "${OMK_DEV_OS:-}" "$allow"); then
      OMK_IMAGE_BASE=$m
      cp "$d/index.txt" "$OMK_TMP/image-index.txt"
      return 0
    fi
    OMK_IMAGE_WHY="$m: no $OMK_IMAGE_CHANNEL image for reMarkable OS ${OMK_DEV_OS:-unknown}"
  done
  return 1
}

# omk_image_file_ok FILE: size and sha256 of the chosen index line.
omk_image_file_ok() {
  [ -f "$1" ] || return 1
  [ "$(wc -c <"$1" | tr -d ' ')" = "$(omk_idx_field "$OMK_IMAGE_LINE" size)" ] || return 1
  [ "$(omk_sha256_stdin <"$1")" = "$(omk_idx_field "$OMK_IMAGE_LINE" sha256)" ]
}

# omk_image_clock: seconds since the epoch (the download's timer; the tests replace it).
omk_image_clock() { date +%s; }

# omk_image_speed BYTES SECONDS: the download's size, time and rate for its ok line in OMK_IMAGE_SPEED
# ("1409 MB in 36 s, 39.1 MB/s"; MB are 10^6 bytes as everywhere in the installer, 0 s counts as 1).
# OMK_IMAGE_SPEED_SLOW=1 when a download big enough to judge (100 MB or more) ran under
# OMK_IMAGE_SLOW_MBPS (default 10): the mirrors deliver 30 to 45 MB/s on a home link, so that rate
# means the network was busy or failing (docs/install-speed.md section 9).
OMK_IMAGE_SPEED='' OMK_IMAGE_RATE='' OMK_IMAGE_SPEED_SLOW=0
omk_image_speed() {
  local b=${1:-0} s=${2:-0} r10 slow=${OMK_IMAGE_SLOW_MBPS:-10}
  case $b in '' | *[!0-9]*) b=0 ;; esac
  case $s in '' | *[!0-9]*) s=0 ;; esac
  case $slow in '' | *[!0-9]*) slow=10 ;; esac
  r10=$(((b * 10 + (s > 0 ? s : 1) * 500000) / ((s > 0 ? s : 1) * 1000000)))
  OMK_IMAGE_RATE="$((r10 / 10)).$((r10 % 10))"
  OMK_IMAGE_SPEED="$(((b + 500000) / 1000000)) MB in $s s, $OMK_IMAGE_RATE MB/s"
  OMK_IMAGE_SPEED_SLOW=0
  if [ "$b" -ge 100000000 ] && [ "$r10" -lt $((slow * 10)) ]; then OMK_IMAGE_SPEED_SLOW=1; fi
}

# omk_image_speed_warn: one plain warning after a slow download (omk_image_speed set it).
omk_image_speed_warn() {
  [ "$OMK_IMAGE_SPEED_SLOW" = 1 ] || return 0
  omk_warn "the download ran at $OMK_IMAGE_RATE MB/s, much slower than usual; check your network"
}

# omk_image_download: the chosen image into ~/.cache/omarkable/images (resumable), checked; on a
# failure the next mirror serves the same file (every mirror holds the same files, docs/images.md).
# The ok line carries the download's size, time and rate, and a slow download adds one warning.
omk_image_download() {
  local f m b0 t0 t1
  f=$(omk_idx_field "$OMK_IMAGE_LINE" file)
  omk_cache_setup
  OMK_IMAGE_FILE=$OMK_CACHE/images/$f
  if omk_image_file_ok "$OMK_IMAGE_FILE"; then omk_ok "base image $f: already here and checked"; return 0; fi
  [ "$OMK_DRY_RUN" = 1 ] && { omk_info "[dry-run] would download $f ($(omk_idx_field "$OMK_IMAGE_LINE" size) bytes) from $OMK_IMAGE_BASE"; return 0; }
  mkdir -p "$OMK_CACHE/images" || return 1
  for m in $OMK_IMAGE_BASE $OMK_IMAGE_MIRRORS; do
    m=${m%/}
    omk_info "downloading $f from $m"
    b0=0; [ -f "$OMK_IMAGE_FILE.part" ] && b0=$(wc -c <"$OMK_IMAGE_FILE.part" | tr -d ' ')
    t0=$(omk_image_clock)
    if curl -q -fL --connect-timeout 20 --retry 3 --retry-delay 5 -C - -o "$OMK_IMAGE_FILE.part" "$m/$f" 2>"$OMK_TMP/image-dl.err" || true; then :; fi
    t1=$(omk_image_clock)
    if omk_image_file_ok "$OMK_IMAGE_FILE.part"; then
      omk_image_speed $(($(omk_idx_field "$OMK_IMAGE_LINE" size) - b0)) $((t1 - t0))
      mv -f "$OMK_IMAGE_FILE.part" "$OMK_IMAGE_FILE" && {
        omk_ok "downloaded and checked $f ($OMK_IMAGE_SPEED; sha256 and size from the signed index)"
        omk_image_speed_warn; return 0
      }
    fi
    omk_warn "$m: $f is incomplete or does not match the signed index; trying the next mirror"
    rm -f "$OMK_IMAGE_FILE.part"
  done
  return 1
}

# omk_image_push: the image and its record to the tablet, renamed into place only when its sha256
# there matches. Sets OMK_IMAGE_REMOTE (the path install-full.sh prepare --from-image takes).
omk_image_push() {
  local f sha d=$OMK_DEV_HOME/full/image tested
  f=$(omk_idx_field "$OMK_IMAGE_LINE" file) sha=$(omk_idx_field "$OMK_IMAGE_LINE" sha256)
  OMK_IMAGE_REMOTE=$d/$f
  tested=$(omk_idx_field "$OMK_IMAGE_LINE" tested_remarkable_os | tr ',' ' ')
  {
    echo "version=$(omk_idx_field "$OMK_IMAGE_LINE" version)"
    echo "channel=$(omk_idx_field "$OMK_IMAGE_LINE" channel)"
    echo "sha256=$sha"
    echo "size=$(omk_idx_field "$OMK_IMAGE_LINE" size)"
    echo "tree_kib=$(omk_idx_field "$OMK_IMAGE_LINE" tree_kib)"
    echo "tested_remarkable_os=$tested"
    echo "allow_untested=${OMK_ALLOW_UNTESTED_OS:-0}"
    echo "mirror=$OMK_IMAGE_BASE"
  } >"$OMK_TMP/image.env"
  if [ "$OMK_DRY_RUN" = 1 ]; then omk_info "[dry-run] would copy $f to $d on the tablet"; return 0; fi
  omk_ssh_key -T "mkdir -p '$d' && cat > '$d/$f.env'" <"$OMK_TMP/image.env" || return 1
  if [ "$(omk_remote_ro "sha256sum '$OMK_IMAGE_REMOTE' 2>/dev/null || true" 2>/dev/null | awk 'length($1) == 64 { print $1; exit }')" = "$sha" ]; then
    omk_ok "the tablet already has $f (sha256 matches)"; return 0
  fi
  omk_ssh_key -T "cat > '$OMK_IMAGE_REMOTE.part' && [ \"\$(sha256sum '$OMK_IMAGE_REMOTE.part' | cut -d' ' -f1)\" = '$sha' ] && mv -f '$OMK_IMAGE_REMOTE.part' '$OMK_IMAGE_REMOTE' && echo omk-image-ok" \
    <"$OMK_IMAGE_FILE" >"$OMK_TMP/ipush.out" 2>"$OMK_TMP/ipush.err" && grep -q '^omk-image-ok' "$OMK_TMP/ipush.out"
}

# omk_image_minutes: the estimate shown before the choice, from the timed installs on the test tablet
# (2026-12-28, docs/install-speed.md section 8): the download at an assumed 10 MB/s (30 MB/s was
# measured there), the copy to the tablet at the measured 9 to 9.7 MB/s (written into the encrypted
# home and checked there), and the measured 10.5 minutes on the tablet, rounded up to 11 (image
# v1.0.736: unpack and the per-device steps 5.2, the write and read-back 2.4, the home and data apps
# 1.5, the launcher, the switch and the first start 1.1). Omarchy's update and the software the image
# leaves out come after that when the tablet is online (about 3 minutes, not in the estimate).
omk_image_minutes() {
  local mb
  mb=$(($(omk_idx_field "$OMK_IMAGE_LINE" size) / 1000000))
  echo $(((mb / 10 + mb / 9) / 60 + 11))
}

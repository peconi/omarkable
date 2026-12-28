#!/usr/bin/env bash
# tools/image/audit.sh: refuse a base image that holds per-device or personal data (docs/images.md).
#
#   tools/image/audit.sh [--patterns FILE] [--allow FILE] [--keep] ARCHIVE|DIR
#
# ARCHIVE is a base image (omarkable-base-*.tar.gz, unpacked into a scratch folder) or an unpacked
# tree. Fails (exit 1) on any of:
#   - a machine-id, SSH host keys, any SSH or PGP private key, a pacman keyring (secret or not; the
#     tablet makes its own), authorized_keys
#   - Wi-Fi networks (iwd, NetworkManager), Tailscale or other daemon state, omarkable settings
#   - log files, shell histories, caches with content
#   - reMarkable's files: /boot, kernel modules, firmware, waveforms, the display runtime
#   - personal app data in a home folder (reMarkable cloud, browser profiles, messengers, password
#     managers, ssh, gnupg, keyrings)
#   - a pattern of the leak scanner's pattern file (--patterns: TAB separated id, flags, ERE,
#     description; flags i = ignore case, w = whole word, F = fixed string), run over every file name
#     and over the text files of /etc, /root, /home, /var, /srv, /opt, /usr/local and /usr/lib/omarkable,
#     with the scanner's allow list (--allow: id or *, field value|loc|line, ERE, reason), leaving out
#     third-party package trees (site-packages, node_modules). The pattern
#     file is private and never in this repository; without one only the built-in checks run, and the
#     report says so.
# Exit: 0 clean, 1 findings, 2 usage or setup error. --keep leaves the scratch folder.
set -u -o pipefail
export LC_ALL=C

REPO=$(cd "$(dirname "$0")/../.." && pwd -P)
PATTERNS=${OMK_AUDIT_PATTERNS:-} ALLOW=${OMK_AUDIT_ALLOW:-} KEEP=0 SRC=
while [ $# -gt 0 ]; do
  case $1 in
    --patterns) PATTERNS=${2:-}; shift ;;
    --allow) ALLOW=${2:-}; shift ;;
    --keep) KEEP=1 ;;
    -h | --help) sed -n '2,/^set -u/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
    -*) echo "audit: unknown option $1" >&2; exit 2 ;;
    *) SRC=$1 ;;
  esac
  shift
done
[ -n "$SRC" ] || { echo "audit: give a base image archive or tree" >&2; exit 2; }
[ -z "$PATTERNS" ] || [ -f "$PATTERNS" ] || { echo "audit: no pattern file $PATTERNS" >&2; exit 2; }
[ -z "$ALLOW" ] || [ -f "$ALLOW" ] || { echo "audit: no allow file $ALLOW" >&2; exit 2; }

SCRATCH=
cleanup() { if [ -n "$SCRATCH" ] && [ "$KEEP" != 1 ]; then rm -rf "$SCRATCH"; fi; }
trap cleanup EXIT
if [ -d "$SRC" ]; then
  T=$(cd "$SRC" && pwd -P)
else
  [ -f "$SRC" ] || { echo "audit: no such file $SRC" >&2; exit 2; }
  SCRATCH=$(mktemp -d "${TMPDIR:-/tmp}/omk-audit.XXXXXX") || exit 2
  T=$SCRATCH/tree; mkdir -p "$T"
  tar -xzf "$SRC" -C "$T" --no-same-owner 2>"$SCRATCH/tar.err" || { echo "audit: cannot unpack $SRC: $(tail -n 2 "$SCRATCH/tar.err")" >&2; exit 2; }
fi
[ -d "$T/usr" ] && [ -d "$T/etc" ] || { echo "audit: $SRC does not look like a root tree" >&2; exit 2; }

n=0
finding() { n=$((n + 1)); printf 'FINDING\t%s\t%s\n' "$1" "$2"; }
exists_nonempty() { [ -n "$(ls -A "$T/$1" 2>/dev/null)" ]; }

# ---- per-device identity and secrets
[ -s "$T/etc/machine-id" ] && finding machine-id /etc/machine-id
for f in "$T"/etc/ssh/ssh_host_*; do [ -e "$f" ] && finding ssh-host-key "${f#"$T"}"; done
exists_nonempty etc/pacman.d/gnupg && finding pacman-keyring /etc/pacman.d/gnupg
while IFS= read -r f; do finding authorized-keys "${f#"$T"}"; done < <(find "$T" -xdev -name authorized_keys -type f 2>/dev/null)
while IFS= read -r f; do finding private-key-file "${f#"$T"}"; done < <(find "$T" -xdev \( -name 'id_rsa' -o -name 'id_ed25519' -o -name 'id_ecdsa' -o -name '*.pem' -path '*/private/*' -o -name 'secring.gpg' -o -path '*/private-keys-v1.d/*' \) -type f 2>/dev/null)
while IFS= read -r f; do finding private-key-block "${f#"$T"}"; done < <(grep -rIlE -- '-----BEGIN (OPENSSH|RSA|EC|DSA|PGP) PRIVATE KEY( BLOCK)?-----' "$T/etc" "$T/root" "$T/home" "$T/var" "$T/srv" "$T/opt" "$T/usr/local" 2>/dev/null)

# ---- networks and daemon state
exists_nonempty var/lib/iwd && finding wifi /var/lib/iwd
exists_nonempty etc/NetworkManager/system-connections && finding wifi /etc/NetworkManager/system-connections
while IFS= read -r f; do finding wifi "${f#"$T"}"; done < <(find "$T" -xdev \( -name '*.nmconnection' -o -name '*.psk' \) -type f 2>/dev/null)
for d in var/lib/tailscale var/lib/bluetooth var/lib/omarkable/state var/lib/systemd/random-seed var/lib/systemd/credential.secret; do
  exists_nonempty "$d" && finding daemon-state "/$d"
  [ -f "$T/$d" ] && finding daemon-state "/$d"
done

# ---- logs, histories, caches
while IFS= read -r f; do finding log "${f#"$T"}"; done < <(find "$T/var/log" -xdev -type f -size +0 2>/dev/null)
while IFS= read -r f; do finding history "${f#"$T"}"; done < <(find "$T/root" "$T/home" -xdev -type f \( -name '.*_history' -o -name '.lesshst' -o -name '.viminfo' -o -name '.python_history' -o -name '.wget-hsts' \) 2>/dev/null)
exists_nonempty var/cache/pacman/pkg && finding cache /var/cache/pacman/pkg

# ---- reMarkable's files (read from the user's own tablet at install, never redistributed)
for d in boot usr/lib/modules usr/lib/firmware usr/share/remarkable usr/lib/omarkable/vendor; do exists_nonempty "$d" && finding remarkable-file "/$d"; done
while IFS= read -r f; do finding remarkable-file "${f#"$T"}"; done < <(find "$T" -xdev -type f \( -name '*.eink' -o -name 'libqsgepaper*' -o -name 'cumulus_bridge.bit' -o -name 'fitImage*' \) 2>/dev/null)

# ---- personal app data in home folders
while IFS= read -r f; do finding personal-app-data "${f#"$T"}"; done < <(find "$T/root" "$T/home" -xdev -mindepth 2 \( \
  -path '*/.ssh/*' -o -path '*/.gnupg/*' -o -path '*/.config/remarkable/*' -o -path '*/.config/rmapi*' -o -name '.rmapi' \
  -o -path '*/.local/share/keyrings/*' -o -path '*/BraveSoftware/*/Cookies' -o -path '*/BraveSoftware/*/Login Data' \
  -o -path '*/.config/1Password/*' -o -path '*/.local/share/gurk/*' -o -path '*/.local/share/signal*' -o -path '*/.config/Signal/*' \
  -o -path '*/.local/share/omarkable/*' -o -path '*/.config/gh/hosts.yml' -o -name '.netrc' -o -name '.git-credentials' \) -type f 2>/dev/null)

# ---- the leak scanner's patterns (private file), over file names and text files
allowed() {   # id loc value line -> 0 when an allow rule covers it
  [ -n "$ALLOW" ] || return 1
  awk -F'\t' -v id="$1" -v loc="$2" -v val="$3" -v line="${4:-$3}" '
    /^#/ || NF < 3 { next }
    ($1 == id || $1 == "*") { s = ($2 == "loc") ? loc : ($2 == "line") ? line : val; if (s ~ $3) { ok = 1; exit } }
    END { exit ok ? 0 : 1 }' "$ALLOW"
}
if [ -n "$PATTERNS" ]; then
  (cd "$T" && find . -xdev | sed 's|^\.||') > "${SCRATCH:-${TMPDIR:-/tmp}}/omk-audit-names.$$"
  names=${SCRATCH:-${TMPDIR:-/tmp}}/omk-audit-names.$$
  dirs=()
  for d in etc root home var srv opt usr/local usr/lib/omarkable; do [ -d "$T/$d" ] && dirs+=("$T/$d"); done
  while IFS=$'\t' read -r id flags re _desc; do
    case $id in '' | '#'*) continue ;; esac
    [ -n "$re" ] || continue
    gopts=(-E)
    case $flags in *F*) gopts=(-F) ;; esac
    case $flags in *i*) gopts+=(-i) ;; esac
    case $flags in *w*) gopts+=(-w) ;; esac
    while IFS= read -r v; do
      allowed "$id" "$v" "$v" || finding "pattern:$id" "file name $(printf '%s' "$v" | cut -c1-120)"
    done < <(grep "${gopts[@]}" -e "$re" "$names" 2>/dev/null)
    # Third-party package trees (Python site-packages, node_modules) and certificate bundles (*.crt,
    # *.pem: their fingerprints look like MAC addresses) are left out like /usr/lib: they
    # come from the package indexes as they are, and their test data (certificate fingerprints,
    # example MAC addresses and home paths) would bury real findings.
    while IFS= read -r hit; do
      loc=${hit%%:*}; line=${hit#*:}; ln=${line%%:*}; line=${line#*:}
      val=$(printf '%s\n' "$line" | grep -o "${gopts[@]}" -e "$re" 2>/dev/null | head -n 1)
      allowed "$id" "${loc#"$T"}:$ln" "$val" "$line" && continue
      # omarkable's own payload is a copy of this repository's files: the scanner's rules for their
      # repository paths apply (apps/X, rootfs/X)
      rl=${loc#"$T"}
      rp=
      case $rl in
        /usr/local/share/omarkable/apps/*) rp=apps/${rl#/usr/local/share/omarkable/apps/} ;;
        /usr/local/share/omarkable/*) rp=rootfs/${rl#/usr/local/share/omarkable/} ;;
      esac
      if [ -n "$rp" ]; then
        allowed "$id" "$rp:$ln" "$val" "$line" && continue
        # byte-identical to the repository's own file, which the leak scanner checks in the repository
        cmp -s "$loc" "$REPO/$rp" && continue
      fi
      case $flags in *m*) val="$(printf '%s' "$val" | cut -c1-4)..." ;; esac
      finding "pattern:$id" "${loc#"$T"}: $val"
    done < <(grep -rIn "${gopts[@]}" --exclude-dir=site-packages --exclude-dir=dist-packages --exclude-dir=node_modules --exclude='*.crt' --exclude='*.pem' -e "$re" "${dirs[@]}" 2>/dev/null)
  done < "$PATTERNS"
  rm -f "$names"
  echo "patterns: $(grep -cv '^#' "$PATTERNS") from $(basename "$PATTERNS")"
else
  echo "patterns: none given (built-in checks only; pass the leak scanner's pattern file with --patterns)"
fi

echo "audited: $SRC ($(find "$T" -xdev | wc -l | tr -d ' ') entries)"
if [ "$n" -gt 0 ]; then echo "AUDIT FAILED: $n finding(s)"; exit 1; fi
echo "AUDIT OK: no per-device or personal data found"

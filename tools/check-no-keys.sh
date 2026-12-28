#!/usr/bin/env bash
# Fails when a file that could be committed holds a private key: the PEM and OpenSSH private key
# blocks (RSA, EC, DSA, OPENSSH, ENCRYPTED, PKCS#8, PuTTY's). The installer's key lives in ~/.ssh and
# never in the repository; .gitignore keeps the usual key file names out too (*_ed25519, id_*, *.key,
# *.pem, keys/). Checks tracked, staged and untracked-not-ignored files; an ignored key is only named.
# Saved tablet state from tools/dev/devstate.sh (Bluetooth link keys, Wi-Fi passphrases, the cloud
# token) fails it too, ignored or not: a path through a devstate/ folder or ending in .devstate, a
# set's manifest under any name, or an archive holding a tablet's pairings, networks or cloud pairing.
# Run before every commit (tools/test-all.sh runs it).
set -eu
cd "$(git rev-parse --show-toplevel)"
# Built in two parts, so this file itself is not a match.
begin='-----BEGIN' putty='PuTTY-User-Key'
pat="$begin ([A-Z0-9]+ )*PRIVATE KEY-----|$putty-File-"
bad=0
devstate_file() { # PATH: saved tablet state?
  case /$1 in */devstate/* | *.devstate | *.devstate/*) return 0 ;; esac
  [ "$(head -c 22 "$1" 2>/dev/null)" = omarkable-devstate-set ] && return 0
  case $1 in
    *.tgz | *.tar.gz)
      tar -tzf "$1" 2>/dev/null | grep -E '^(\./)?(var/lib/(bluetooth|iwd)/|home/omk/\.config/omarkable/rmsync/)' >/dev/null && return 0 ;;
  esac
  return 1
}
while IFS= read -r f; do
  [ -f "$f" ] || continue
  if devstate_file "$f"; then
    echo "saved tablet state in the tree: $f (remove it; devstate sets stay in ~/.config/omarkable/devstate)"
    bad=1
  fi
done < <(git ls-files --cached --others 2>/dev/null | grep -vE '^(upstream/|bridge/build|cache/|out/|vendor/)' || true)
while IFS= read -r f; do
  [ -f "$f" ] || continue
  if grep -IqE -- "$pat" "$f" 2>/dev/null; then
    echo "private key in the tree: $f (remove it; keys stay in ~/.ssh)"
    bad=1
  fi
done < <(git ls-files --cached --others --exclude-standard)
while IFS= read -r f; do
  [ -f "$f" ] || continue
  if grep -IqE -- "$pat" "$f" 2>/dev/null; then echo "note: an ignored private key sits in the tree (never committed): $f"; fi
done < <(git ls-files --others --ignored --exclude-standard 2>/dev/null | grep -vE '^(upstream/|bridge/build|cache/|out/|vendor/)' || true)
[ "$bad" -eq 0 ] && echo "check-no-keys: OK"
exit "$bad"

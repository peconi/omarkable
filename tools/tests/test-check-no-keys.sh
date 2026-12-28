#!/usr/bin/env bash
# test-check-no-keys.sh: tools/check-no-keys.sh in scratch repositories: a clean tree passes; an OpenSSH,
# RSA or PKCS#8 private key (tracked, staged or untracked) fails it; .gitignore keeps the usual key
# names out of git; this repository passes. Key fixtures are built at run time, never stored.
set -u
HERE=$(cd "$(dirname "$0")" && pwd -P)
REPO=$(cd "$HERE/../.." && pwd -P)
W=$(mktemp -d "${TMPDIR:-/tmp}/omk-nokeys.XXXXXX") || exit 1
trap 'rm -rf "$W"' EXIT
PASS=0 FAIL=0
eq() { if [ "$2" = "$3" ]; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)); echo "FAIL: $1: got [$2] want [$3]"; fi; }
mkrepo() {
  rm -rf "$W/r" && mkdir -p "$W/r/tools" && cp "$REPO/tools/check-no-keys.sh" "$REPO/.gitignore" "$W/r/" 2>/dev/null
  cp "$REPO/tools/check-no-keys.sh" "$W/r/tools/"
  (cd "$W/r" && git init -q && git add .gitignore tools/check-no-keys.sh && git -c user.name=t -c user.email=t@t commit -qm init)
}
key() { printf '%s\n' "-----BEGIN $1 KEY-----" "bm90IGEga2V5" "-----END $1 KEY-----"; }
run() { (cd "$W/r" && bash tools/check-no-keys.sh) >"$W/out" 2>&1; echo $?; }

mkrepo
eq "clean tree passes" "$(run)" 0
eq "clean tree says OK" "$(tail -n 1 "$W/out")" "check-no-keys: OK"
key "OPENSSH PRIVATE" >"$W/r/notes.txt"
eq "an untracked OpenSSH key fails" "$(run)" 1
grep -q 'private key in the tree: notes.txt' "$W/out"; eq "names the file" "$?" 0
rm "$W/r/notes.txt"; mkdir -p "$W/r/docs"; key "RSA PRIVATE" >"$W/r/docs/example.md"
(cd "$W/r" && git add docs/example.md)
eq "a staged RSA key fails" "$(run)" 1
(cd "$W/r" && git -c user.name=t -c user.email=t@t commit -qm k)
eq "a tracked RSA key fails" "$(run)" 1
(cd "$W/r" && git rm -q docs/example.md && git -c user.name=t -c user.email=t@t commit -qm rm)
key "ENCRYPTED PRIVATE" >"$W/r/pkcs8.txt"
eq "a PKCS#8 key fails" "$(run)" 1
rm "$W/r/pkcs8.txt"
echo "ssh-ed25519 AAAAC3NzaPUBLIC me@host" >"$W/r/README"
eq "a public key line is fine" "$(run)" 0
for n in omarkable_ed25519 id_ed25519 id_ecdsa.pub my_rsa deploy.key cert.pem keys/a; do
  mkdir -p "$W/r/$(dirname "$n")"; key "OPENSSH PRIVATE" >"$W/r/$n"
  (cd "$W/r" && git check-ignore -q "$n"); eq ".gitignore keeps $n out" "$?" 0
done
eq "ignored keys do not fail the check" "$(run)" 0
grep -q 'note: an ignored private key' "$W/out"; eq "but they are named" "$?" 0
# saved tablet state (tools/dev/devstate.sh) never belongs in a tree, ignored or not
(cd "$W/r" && git check-ignore -q devstate/2026-01-01/bluetooth.tgz); eq ".gitignore keeps devstate/ out" "$?" 0
(cd "$W/r" && git check-ignore -q my.devstate); eq ".gitignore keeps *.devstate out" "$?" 0
mkdir -p "$W/r/devstate/s1"; printf 'x\n' >"$W/r/devstate/s1/wifi.tgz"
eq "a set in an ignored devstate/ folder fails" "$(run)" 1
grep -q 'saved tablet state in the tree: devstate/s1/wifi.tgz' "$W/out"; eq "names the file" "$?" 0
rm -rf "$W/r/devstate"; printf 'x\n' >"$W/r/old.devstate"
eq "a *.devstate file fails" "$(run)" 1
rm -f "$W/r/old.devstate"; mkdir -p "$W/r/notes"; printf 'omarkable-devstate-set\nsaved now\n' >"$W/r/notes/manifest"
eq "a set's manifest under another name fails" "$(run)" 1
rm -rf "$W/r/notes"; mkdir -p "$W/r/t/var/lib/bluetooth/A" "$W/r/t/docs"; printf 'x\n' >"$W/r/t/var/lib/bluetooth/A/info"; printf 'x\n' >"$W/r/t/docs/a.md"
(cd "$W/r/t" && tar -czf ../backup.tgz var) && (cd "$W/r/t" && tar -czf ../docs.tgz docs) && rm -rf "$W/r/t"
eq "an archive of a tablet's pairings fails" "$(run)" 1
rm -f "$W/r/backup.tgz"
eq "another archive is fine" "$(run)" 0
rm -f "$W/r/docs.tgz"
eq "this repository passes" "$( (cd "$REPO" && bash tools/check-no-keys.sh) >/dev/null 2>&1; echo $?)" 0
echo "$PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]

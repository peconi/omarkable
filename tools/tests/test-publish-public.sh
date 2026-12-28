#!/usr/bin/env bash
# tools/tests/test-publish-public.sh: tools/publish-public.sh against a scratch development repository and
# a bare fake public remote (no network, no GitHub): the first publish, a dry run that pushes nothing,
# NBASE keeping the version, a second publish on top, no development commit ever reaching the public
# repository, the refusals (a leak-scan finding, a private key, a shared history, an AI attribution, no
# scanner) and a public pull request brought back with `incoming`. Runs under bash 3.2 and 4+.
set -u
export LC_ALL=C
REPO=$(cd "$(dirname "$0")/../.." && pwd -P)
P=$REPO/tools/publish-public.sh
T=$(mktemp -d "${TMPDIR:-/tmp}/test-publish.XXXXXX")
trap 'rm -rf "$T"' EXIT
pass=0 fail=0
ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; [ $# -gt 1 ] && printf '     %s\n' "$2"; }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got [$2], want [$3]"; fi; }
has() { if grep -q -- "$2" "$3" 2>/dev/null; then ok "$1"; else bad "$1" "no '$2' in output: $(tail -n 5 "$3" | tr '\n' ' ')"; fi; }

export GIT_CONFIG_NOSYSTEM=1 HOME=$T/home GIT_AUTHOR_NAME=x GIT_COMMITTER_NAME=x
mkdir -p "$HOME" && git config --global init.defaultBranch main && git config --global advice.detachedHead false
unset GIT_AUTHOR_NAME GIT_COMMITTER_NAME

# the fake scanner: records each call, a finding when the tree holds the word PLANTED
cat > "$T/scan.sh" <<'EOF'
#!/usr/bin/env bash
d=${!#}; echo "scan $*" >> "$(dirname "$0")/scan.calls"
if git -C "$d" grep -q PLANTED HEAD -- . 2>/dev/null || git -C "$d" log --all --format=%B | grep -q PLANTED; then
  printf 'FINDING\tx\ttree\tplanted\tfile\tPLAN...\n'; printf 'SUMMARY\tx\tfindings=1\n'; exit 1; fi
printf 'SUMMARY\tx\tfindings=0 locations=0\n'; exit 0
EOF
chmod +x "$T/scan.sh"

# the development repository: version.sh, TRAIN, the key and vendor checks, a few commits
D=$T/dev
mkdir -p "$D/tools" && git init -q "$D"
git -C "$D" config user.name peconi && git -C "$D" config user.email 59170+peconi@users.noreply.github.com
cp "$REPO/tools/version.sh" "$REPO/tools/check-no-keys.sh" "$D/tools/" && cp "$REPO/TRAIN" "$D/TRAIN"
cp "$P" "$D/tools/publish-public.sh"
commit() { printf '%s\n' "$2" > "$D/$1" && git -C "$D" add -A && git -C "$D" commit -q -m "$3"; }
commit a.txt one "first change"
commit b.txt two "second change"
commit c.txt three "third change"
git init -q --bare "$T/public.git"
git -C "$D" remote add origin "$T/private.git" && git init -q --bare "$T/private.git"
git -C "$D" remote add public "$T/public.git"
run() { (cd "$D" && OMK_PUBLISH_SCANNER=$T/scan.sh bash tools/publish-public.sh "$@") > "$T/out" 2>&1; echo $?; }
pub_count() { git -C "$T/public.git" rev-list --count main 2>/dev/null || echo 0; }
dev_ids() { git -C "$D" rev-list main; }

# 1 no scanner: refused before anything
rc=$( (cd "$D" && env -u OMK_PUBLISH_SCANNER bash tools/publish-public.sh --initial) > "$T/out" 2>&1; echo $?)
eq "no leak scanner: exit 2" "$rc" 2; has "no scanner named" "no leak scanner" "$T/out"

# 2 the first publish needs --initial; its dry run pushes nothing
rc=$(run); eq "an empty public repository without --initial: exit 2" "$rc" 2
rc=$(run --initial); eq "first dry run: exit 0" "$rc" 0
has "dry run says so" "Dry run: nothing was pushed" "$T/out"
eq "dry run pushed nothing" "$(git -C "$T/public.git" for-each-ref | wc -l | tr -d ' ')" 0
eq "the scanner ran on the candidate" "$(wc -l < "$T/scan.calls" | tr -d ' ')" 1
eq "no candidate ref left behind" "$(git -C "$D" for-each-ref refs/publish-candidate | wc -l | tr -d ' ')" 0
id1=$(sed -n 's/^commit \([0-9a-f]*\) .*/\1/p' "$T/out")
run --initial > /dev/null; id2=$(sed -n 's/^commit \([0-9a-f]*\) .*/\1/p' "$T/out")
eq "the same source gives the same commit id" "$id2" "$id1"

# 3 the first publish
rc=$(run --initial --execute); eq "first publish: exit 0" "$rc" 0
eq "public main is the predicted commit" "$(git -C "$T/public.git" rev-parse main)" "$id1"
eq "public history: one commit" "$(pub_count)" 1
eq "its subject is name and version" "$(git -C "$T/public.git" log -1 --format=%s main)" "public v$(cat "$REPO/TRAIN").3"
eq "identity" "$(git -C "$T/public.git" log -1 --format='%an <%ae>' main)" "peconi <59170+peconi@users.noreply.github.com>"
leaked=0; for c in $(dev_ids); do git -C "$T/public.git" cat-file -e "$c^{commit}" 2>/dev/null && leaked=1; done
eq "no development commit in the public repository" "$leaked" 0
git clone -q "$T/public.git" "$T/c1"
eq "NBASE in the public tree" "$(cat "$T/c1/NBASE")" 2
eq "the public version equals the development version" "$(cd "$T/c1" && bash tools/version.sh --n)" "$(cd "$D" && bash tools/version.sh --n)"
git -C "$T/c1" fetch -q "$D" main 2>/dev/null; eq "the public tree is the development tree plus NBASE" "$(git -C "$T/c1" diff --name-only FETCH_HEAD HEAD)" "NBASE"
eq "the source is recorded" "$(git -C "$D" config publish.public.lastSource)" "$(git -C "$D" rev-parse main)"
rc=$(run --initial); eq "--initial once the public main exists: exit 2" "$rc" 2
rc=$(run --execute); eq "an unchanged source: exit 0" "$rc" 0
has "an unchanged source has nothing to publish" "nothing to publish" "$T/out"
eq "an unchanged source pushes nothing" "$(pub_count)" 1

# 4 a second publish: one commit on top, the changelog from the development subjects
commit d.txt four "fourth change"
commit e.txt five "fifth change"
rc=$(run --execute); eq "second publish: exit 0" "$rc" 0
eq "public history: two commits" "$(pub_count)" 2
eq "its parent is the first publish" "$(git -C "$T/public.git" rev-parse main^)" "$id1"
git -C "$T/public.git" log -1 --format=%B main > "$T/msg"
has "changelog names the fourth change" "^- fourth change" "$T/msg"
has "changelog names the fifth change" "^- fifth change" "$T/msg"
git -C "$T/c1" pull -q --ff-only
eq "NBASE keeps the version equal" "$(cd "$T/c1" && bash tools/version.sh --n)" "$(cd "$D" && bash tools/version.sh --n)"
leaked=0; for c in $(dev_ids); do git -C "$T/public.git" cat-file -e "$c^{commit}" 2>/dev/null && leaked=1; done
eq "still no development commit in the public repository" "$leaked" 0

# 5 refusals: a scan finding, a private key, an AI attribution; nothing pushed
before=$(git -C "$T/public.git" rev-parse main)
commit leak.txt "PLANTED value" "add a file"
rc=$(run --execute); eq "a leak-scan finding: exit 1" "$rc" 1; has "the finding is shown" "FINDING" "$T/out"
eq "nothing pushed after the finding" "$(git -C "$T/public.git" rev-parse main)" "$before"
git -C "$D" rm -q leak.txt && git -C "$D" commit -q -m "remove it"
k='-----BEGIN'; commit key.pem "$k OPENSSH PRIVATE KEY-----" "add a key"
rc=$(run --execute); eq "a private key: exit 1" "$rc" 1; has "check-no-keys names it" "check-no-keys.sh" "$T/out"
git -C "$D" rm -q key.pem && git -C "$D" commit -q -m "remove the key"
printf -- '- Co-authored-by: a bot\n' > "$T/cl"
rc=$(run --execute --changelog "$T/cl"); eq "an attribution in the changelog: exit 1" "$rc" 1
eq "nothing pushed after the refusals" "$(git -C "$T/public.git" rev-parse main)" "$before"

# 6 a public pull request comes back with incoming, then the next publish builds on it
git clone -q "$T/public.git" "$T/contrib" && git -C "$T/contrib" config user.name someone && git -C "$T/contrib" config user.email someone@example.invalid
printf 'fix\n' > "$T/contrib/pr.txt" && git -C "$T/contrib" add pr.txt && git -C "$T/contrib" commit -q -m "a contributor's fix"
git -C "$T/contrib" push -q origin main
(cd "$D" && bash tools/publish-public.sh incoming) > "$T/out" 2>&1
has "incoming lists the pull request" "a contributor's fix" "$T/out"
pick=$(sed -n 's/^  \(git cherry-pick -x [0-9a-f]*\) .*/\1/p' "$T/out" | head -n 1)
(cd "$D" && $pick > /dev/null 2>&1); eq "the cherry-pick applies" "$(cat "$D/pr.txt" 2>/dev/null)" "fix"
rc=$(run --execute); eq "publish after the pull request: exit 0" "$rc" 0
eq "it builds on the pull request" "$(git -C "$T/public.git" log -1 --format=%s main^)" "a contributor's fix"
eq "public history: four commits" "$(pub_count)" 4
git -C "$T/c1" pull -q --ff-only
pubn=$(cd "$T/c1" && bash tools/version.sh --n); devn=$(cd "$D" && bash tools/version.sh --n)
eq "the version follows the development one" "$pubn" "$devn"

# 7 a public main that is part of the development history is refused
git init -q --bare "$T/bad.git" && git -C "$D" push -q "$T/bad.git" main && git -C "$D" remote add bad "$T/bad.git"
rc=$(run --remote bad); eq "shared history: exit 1" "$rc" 1; has "named" "shares history" "$T/out"
# 8 the push is a plain fast-forward: no force anywhere in the script
eq "one push in the script, a plain fast-forward" "$(grep -E '^([^#]*[^a-z])?g(it)? push ' "$P" | grep -v -c -E ' -f( |$)|--force|\+')" 1

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" = 0 ]

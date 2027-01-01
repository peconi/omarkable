#!/usr/bin/env bash
# tools/tests/test-publish-public.sh: tools/publish-public.sh against a scratch development repository and
# a bare fake public remote (no network, no GitHub): the first publish, a dry run that pushes nothing,
# NBASE keeping the version, a second publish on top, no development commit ever reaching the public
# repository, the refusals (a leak-scan finding, a private key, a shared history, an AI attribution, no
# scanner), a public pull request brought back with `incoming`, a documentation-only publish, and a pull
# request merged on GitHub right before the release on top of it (its identities, a public commit the release
# would undo). Runs under bash 3.2 and 4+.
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

# the fake scanner: records each call, a finding when the tree holds the word PLANTED; while scan.idents
# lists the allowed identities, the real scanner's identity pass too (its FINDING line format)
cat > "$T/scan.sh" <<'EOF'
#!/usr/bin/env bash
d=${!#}; h=$(dirname "$0"); echo "scan $*" >> "$h/scan.calls"
out=""
if git -C "$d" grep -q PLANTED HEAD -- . 2>/dev/null || git -C "$d" log --all --format=%B | grep -q PLANTED; then
  out=$(printf 'FINDING\tx\ttree\tplanted\tfile\tPLAN...'); fi
if [ -f "$h/scan.idents" ]; then
  ids=$(git -C "$d" log --all --format='%H%x09%an <%ae>%x09%cn <%ce>' | awk -F'\t' -v ok="$h/scan.idents" '
    BEGIN { while ((getline l < ok) > 0) a[l] = 1 }
    !($2 in a) { printf "FINDING\tx\tidentity\tidentity-not-allowed\tauthor\t%s\t%s\t1\n", $2, substr($1, 1, 12) }
    !($3 in a) { printf "FINDING\tx\tidentity\tidentity-not-allowed\tcommitter\t%s\t%s\t1\n", $3, substr($1, 1, 12) }')
  [ -z "$ids" ] || out=${out:+$out$'\n'}$ids
fi
if [ -n "$out" ]; then
  printf '%s\n' "$out"; printf 'SUMMARY\tx\tfindings=%s\n' "$(printf '%s\n' "$out" | wc -l | tr -d ' ')"; exit 1; fi
printf 'SUMMARY\tx\tfindings=0 locations=0\n'; exit 0
EOF
chmod +x "$T/scan.sh"

# the fake gh: records each call; `api .../releases/latest` prints gh.latest (else GitHub's 404 when
# there is no release), `release create TAG --target SHA` puts the tag into the public repository
cat > "$T/gh" <<'EOF'
#!/usr/bin/env bash
t=$(dirname "$0"); printf '%s\n' "$*" >> "$t/gh.calls"
case "$1 $2" in
  "api repos/"*)
    [ -s "$t/gh.latest" ] && { cat "$t/gh.latest"; exit 0; }
    echo 'gh: Not Found (HTTP 404)' >&2; exit 1 ;;
  "release create")
    [ -e "$t/gh.fail" ] && { echo 'gh: HTTP 502: Bad Gateway' >&2; exit 1; }
    tag=$3 target=""; shift 3
    while [ $# -gt 0 ]; do case $1 in --target) target=$2; shift ;; --title) printf '%s\n' "$2" > "$t/gh.title" ;; --notes-file) cp "$2" "$t/gh.notes" ;; esac; shift; done
    git -C "$t/public.git" tag "$tag" "$target" || exit 1
    echo "https://github.com/x/y/releases/tag/$tag" ;;
  *) echo "fake gh: unexpected $*" >&2; exit 1 ;;
esac
EOF
chmod +x "$T/gh"
export OMK_PUBLISH_GH=$T/gh OMK_PUBLISH_GH_REPO=testowner/public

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
grep -q '^release create' "$T/gh.calls" 2>/dev/null && bad "a dry run created a release" || ok "a dry run creates no release"
has "the dry run names the tag and title" "release: tag v$(cat "$REPO/TRAIN").3, title \"public $(cat "$REPO/TRAIN").3\"" "$T/out"
eq "the scanner ran on the candidate" "$(wc -l < "$T/scan.calls" | tr -d ' ')" 1
eq "no candidate ref left behind" "$(git -C "$D" for-each-ref refs/publish-candidate | wc -l | tr -d ' ')" 0
id1=$(sed -n 's/^commit \([0-9a-f]*\) .*/\1/p' "$T/out")
run --initial > /dev/null; id2=$(sed -n 's/^commit \([0-9a-f]*\) .*/\1/p' "$T/out")
eq "the same source gives the same commit id" "$id2" "$id1"

# 3 the first publish
rc=$(run --initial --execute); eq "first publish: exit 0" "$rc" 0
eq "public main is the predicted commit" "$(git -C "$T/public.git" rev-parse main)" "$id1"
eq "public history: one commit" "$(pub_count)" 1
eq "its subject is the release title, name and build number" "$(git -C "$T/public.git" log -1 --format=%s main)" "public $(cat "$REPO/TRAIN").3"
eq "the release is tagged v<train>.<build> on the published commit" "$(git -C "$T/public.git" rev-parse "v$(cat "$REPO/TRAIN").3^{commit}" 2>/dev/null)" "$id1"
eq "the release title is name and build number" "$(cat "$T/gh.title" 2>/dev/null)" "public $(cat "$REPO/TRAIN").3"
has "the GitHub release is marked Latest" "^release create v$(cat "$REPO/TRAIN").3 .*--latest" "$T/gh.calls"
has "the release notes are the changelog" "^release create v$(cat "$REPO/TRAIN").3 .*--notes-file" "$T/gh.calls"
eq "the tag is recorded" "$(git -C "$D" config publish.public.lastTag)" "v$(cat "$REPO/TRAIN").3"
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
# the beta's release names (v1.0, v1.0.9): a lexical sort puts v1.0.9 above v1.0.1x, the version order not
git -C "$T/public.git" tag v1.0 main^ && git -C "$T/public.git" tag v1.0.9 main^
n_next=$(( $(git -C "$D" rev-list --count main) ))
rc=$(run --execute); eq "publish after the pull request: exit 0" "$rc" 0
has "the new tag is checked against the old ones in version order" "above the latest release v1.0.9" "$T/out"
eq "the release after the beta names is v<train>.<build>" "$(git -C "$T/public.git" rev-parse "v$(cat "$REPO/TRAIN").$n_next^{commit}" 2>/dev/null)" "$(git -C "$T/public.git" rev-parse main)"
eq "it builds on the pull request" "$(git -C "$T/public.git" log -1 --format=%s main^)" "a contributor's fix"
eq "public history: four commits" "$(pub_count)" 4
git -C "$T/c1" pull -q --ff-only
pubn=$(cd "$T/c1" && bash tools/version.sh --n); devn=$(cd "$D" && bash tools/version.sh --n)
eq "the version follows the development one" "$pubn" "$devn"

# 7 a public main that is part of the development history is refused
git init -q --bare "$T/bad.git" && git -C "$D" push -q "$T/bad.git" main && git -C "$D" remote add bad "$T/bad.git"
rc=$(run --remote bad); eq "shared history: exit 1" "$rc" 1; has "named" "shares history" "$T/out"
# 7b a tag that is not above the latest release is refused (a git tag, or GitHub's Latest), nothing pushed
commit f.txt six "sixth change"
before=$(git -C "$T/public.git" rev-parse main)
git -C "$T/public.git" tag v1.0.900 main
rc=$(run --execute); eq "a tag below the latest git tag: exit 1" "$rc" 1
has "names the higher release" "not above the latest release v1.0.900" "$T/out"
eq "nothing pushed below the latest tag" "$(git -C "$T/public.git" rev-parse main)" "$before"
git -C "$T/public.git" tag -d v1.0.900 > /dev/null
echo v1.0.950 > "$T/gh.latest"
rc=$(run --execute); eq "a tag below GitHub's Latest release: exit 1" "$rc" 1
has "names GitHub's Latest" "not above the latest release v1.0.950" "$T/out"
eq "nothing pushed below GitHub's Latest" "$(git -C "$T/public.git" rev-parse main)" "$before"
: > "$T/gh.latest"
n6=$(git -C "$D" rev-list --count main)
git -C "$T/public.git" tag "v1.0.$n6" main
rc=$(run --execute); eq "a tag that already exists: exit 1" "$rc" 1
eq "nothing pushed over an existing tag" "$(git -C "$T/public.git" rev-parse main)" "$before"
git -C "$T/public.git" tag -d "v1.0.$n6" > /dev/null
# a given --version (the kernel repository, v6.12.49-omkN) keeps its name and makes no GitHub release
: > "$T/gh.calls"
rc=$(run --version v6.12.49-omk9); eq "a given --version: dry run exit 0" "$rc" 0
has "a given version keeps its v in the subject" "public v6.12.49-omk9" "$T/out"
grep -q '^release: tag' "$T/out" && bad "a given --version plans a release" || ok "a given --version plans no release"

# 7b a release that failed after its push is not forgotten: the next run says so until the tag exists
commit h.txt eight "eighth change"
nr=v$(cat "$REPO/TRAIN").$(git -C "$D" rev-list --count main)
: > "$T/gh.fail"
rc=$(run --execute); eq "the push done, the release failed: exit 1" "$rc" 1
# the notes survive the run (its temp folder is gone): the by-hand command names the kept file
cmd=$(sed -n 's/^.*create it by hand: //p' "$T/out" | tail -n 1)
nf=$(printf '%s\n' "$cmd" | sed -n 's/.*--notes-file \([^ ]*\).*/\1/p')
if [ -n "$nf" ] && grep -q -- '- eighth change' "$nf" 2>/dev/null; then ok "the failed release's notes are kept in $nf"; else bad "the failed release's notes are kept" "$cmd"; fi
rm -f "$T/gh.fail"
rc=$(run --execute); eq "the next run does not call it nothing to publish: exit 1" "$rc" 1
has "it names the release never created" "GitHub release $nr was never created" "$T/out"
has "it says how to create it" "release create $nr --target $(git -C "$T/public.git" rev-parse main)" "$T/out"
grep -q -- '--notes-file CHANGELOG' "$T/out" && bad "the by-hand command names a CHANGELOG file that is not there" || ok "the by-hand command names no missing notes file"
cmd=$(sed -n 's/^.*create it by hand: //p' "$T/out" | tail -n 1)
case $cmd in *"--notes-file $nf "*) ok "the next run names the same kept notes" ;; *) bad "the next run names the same kept notes" "$cmd" ;; esac
rm -f "$T/gh.notes" "$T/gh.title"
(eval "$cmd") > /dev/null 2>&1; eq "the by-hand command, run as printed, works (exit 0)" "$?" 0
eq "it creates the tag on the pushed commit" "$(git -C "$T/public.git" rev-parse -q --verify "refs/tags/$nr^{commit}" 2>/dev/null)" "$(git -C "$T/public.git" rev-parse main)"
eq "it carries the kept notes" "$(grep -c -- '- eighth change' "$T/gh.notes" 2>/dev/null)" 1
eq "it carries the release title" "$(cat "$T/gh.title" 2>/dev/null)" "$(git -C "$T/public.git" log -1 --format=%s main)"
rc=$(run --execute); eq "once the tag exists: nothing to publish, exit 0" "$rc" 0
[ -n "$nf" ] && [ ! -e "$nf" ] && ok "the kept notes are removed once the release exists" || bad "the kept notes are removed once the release exists" "$nf"
has "and says nothing to publish" "nothing to publish" "$T/out"
eq "the made tag is recorded" "$(git -C "$D" config publish.public.lastTag)" "$nr"

# 9 a documentation-only publish (--docs-only): README.md and docs/ of main on top of the public main, every
# other file the public main's (an unreleased code change stays private), the build number kept, no tag or
# release, every check and the scan as for a release; the next release still lists every change since the last
git -C "$T/c1" pull -q --ff-only
pubn0=$(cd "$T/c1" && bash tools/version.sh --n)
before=$(git -C "$T/public.git" rev-parse main)
last0=$(git -C "$D" config publish.public.lastSource)
tags0=$(git -C "$T/public.git" tag | wc -l | tr -d ' ')
commit g.txt seven "a code change, not released yet"
mkdir -p "$D/docs" && commit docs/guide.md "how to" "a guide"
commit README.md "readme" "the readme"
: > "$T/gh.calls"
rc=$(run --docs-only --release); eq "--docs-only with --release: exit 2" "$rc" 2
rc=$(run --docs-only --version v1.0.5000); eq "--docs-only with --version: exit 2" "$rc" 2
rc=$(run --docs-only); eq "a docs-only dry run: exit 0" "$rc" 0
has "the dry run says documentation only" "documentation only: README.md and docs/" "$T/out"
has "it keeps the build number" "the build number stays $pubn0" "$T/out"
has "it checks that only the documentation changes" "it changes only README.md, docs/ and NBASE" "$T/out"
has "the scan runs on it" "leak scan: 0 findings" "$T/out"
has "check-no-keys runs on it" "check-no-keys.sh" "$T/out"
eq "the dry run pushed nothing" "$(git -C "$T/public.git" rev-parse main)" "$before"
rc=$(run --docs-only --execute); eq "a docs-only publish: exit 0" "$rc" 0
eq "one commit on top of the public main" "$(git -C "$T/public.git" rev-parse main^)" "$before"
eq "the guide is public" "$(git -C "$T/public.git" show main:docs/guide.md 2>/dev/null)" "how to"
eq "the README is public" "$(git -C "$T/public.git" show main:README.md 2>/dev/null)" "readme"
git -C "$T/public.git" cat-file -e main:g.txt 2>/dev/null && bad "the unreleased code change went public" || ok "the unreleased code change stays private"
eq "only README.md, docs/ and NBASE changed" "$(git -C "$T/public.git" diff --name-only main^ main | tr '\n' ' ')" "NBASE README.md docs/guide.md "
eq "no tag" "$(git -C "$T/public.git" tag | wc -l | tr -d ' ')" "$tags0"
grep -q '^release create' "$T/gh.calls" 2>/dev/null && bad "a docs-only publish created a release" || ok "a docs-only publish creates no release"
eq "its subject says documentation" "$(git -C "$T/public.git" log -1 --format=%s main)" "Documentation for public $(cat "$REPO/TRAIN").$pubn0"
git -C "$T/c1" pull -q --ff-only
eq "a fresh clone keeps the build number" "$(cd "$T/c1" && bash tools/version.sh --n)" "$pubn0"
eq "the last release's source is kept for the next changelog" "$(git -C "$D" config publish.public.lastSource)" "$last0"
(cd "$D" && bash tools/publish-public.sh incoming) > "$T/out" 2>&1
has "incoming does not list it as a pull request" "nothing incoming" "$T/out"
rc=$(run --docs-only --execute); eq "the same documentation again: exit 0" "$rc" 0
has "says nothing to publish" "already has main's documentation" "$T/out"
before=$(git -C "$T/public.git" rev-parse main)
commit docs/leak.md "PLANTED" "a page with a leak"
rc=$(run --docs-only --execute); eq "a leak in the documentation: exit 1" "$rc" 1
eq "nothing pushed after the finding" "$(git -C "$T/public.git" rev-parse main)" "$before"
git -C "$D" rm -q docs/leak.md && git -C "$D" commit -q -m "drop the page"
rc=$(run --execute); eq "the next release after a docs-only publish: exit 0" "$rc" 0
git -C "$T/public.git" log -1 --format=%B main > "$T/msg"
has "its changelog lists the code change" "^- a code change, not released yet" "$T/msg"
eq "the code change is public with the release" "$(git -C "$T/public.git" show main:g.txt 2>/dev/null)" "seven"
git -C "$T/c1" pull -q --ff-only
eq "the version follows the development one again" "$(cd "$T/c1" && bash tools/version.sh --n)" "$(cd "$D" && bash tools/version.sh --n)"

# 10 the base image of every release: a tree with tools/image/release.sh ships its image right after its
# GitHub release (a fake release.sh records its calls); a failed image leaves the release unfinished until
# `publish-public.sh image`; --no-image REASON for a small release (the notes and the ledger say why); a
# documentation-only publish never builds one
mkdir -p "$D/tools/image"
cat > "$D/tools/image/release.sh" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$FAKE_IMG_DIR/img.calls"
case $1 in
  check) [ "${FAKE_IMG_CHECK:-0}" = 0 ] || { echo "release-image: the builder b does not answer"; exit 2; }; echo "release-image: check: ready" ;;
  all) [ -e "$FAKE_IMG_DIR/img.fail" ] && { echo "release-image: bake: the build failed"; exit 1; }; echo "release-image: done" ;;
esac
EOF
export FAKE_IMG_DIR=$T
git -C "$D" add -A && git -C "$D" commit -q -m "the image tool"
: > "$T/img.calls"
rc=$(run --no-image); eq "--no-image without a reason: exit 2" "$rc" 2; has "asks for the reason" "needs its reason" "$T/out"
rc=$(run --no-image --execute); eq "--no-image followed by an option: exit 2" "$rc" 2
rc=$(run); eq "a release dry run with the image tool: exit 0" "$rc" 0
has "the dry run checks the image setup" "ok    base image: check: ready" "$T/out"
eq "the dry run builds no image" "$(cat "$T/img.calls")" "check"
before=$(git -C "$T/public.git" rev-parse main)
rc=$(FAKE_IMG_CHECK=2 run --execute); eq "an image setup that is not ready: exit 1" "$rc" 1
has "names the image setup" "its setup is not ready" "$T/out"
eq "nothing pushed without a ready image setup" "$(git -C "$T/public.git" rev-parse main)" "$before"
touch "$T/img.fail"; : > "$T/img.calls"
rc=$(run --execute); eq "a release whose image fails: exit 1" "$rc" 1
new=$(git -C "$T/public.git" rev-parse main); ntag=v$(cat "$REPO/TRAIN").$(cd "$D" && bash tools/version.sh --n)
has "says the release is not finished" "REFUSED: release $ntag is out, but its base image is not" "$T/out"
eq "the image ran once for the pushed commit and its release" "$(grep '^all ' "$T/img.calls")" "all --execute --sha $new --tag $ntag --version $ntag-$(printf '%s' "$new" | cut -c1-7) --repo-url $T/public.git"
eq "the release exists" "$(git -C "$T/public.git" tag -l "$ntag")" "$ntag"
eq "the checkout records the release waiting for its image" "$(git -C "$D" config publish.public.pendingImage)" "$ntag"
commit img-a.txt nine "a change after the release"
before=$(git -C "$T/public.git" rev-parse main)
rc=$(run --execute); eq "the next publish while an image is missing: exit 1" "$rc" 1
has "names the command that finishes it" "release $ntag is waiting for its base image: finish it first with .* image" "$T/out"
eq "nothing pushed while the image is missing" "$(git -C "$T/public.git" rev-parse main)" "$before"
rc=$(run --docs-only); eq "a documentation publish waits for the image too: exit 1" "$rc" 1
rm -f "$T/img.fail"; : > "$T/img.calls"
rc=$( (cd "$D" && bash tools/publish-public.sh image) > "$T/out" 2>&1; echo $?); eq "publish-public.sh image: exit 0" "$rc" 0
has "the release is complete" "release $ntag is complete" "$T/out"
eq "it baked the waiting release" "$(cat "$T/img.calls")" "all --execute --sha $new --tag $ntag --version $ntag-$(printf '%s' "$new" | cut -c1-7) --repo-url $T/public.git"
eq "nothing waits any more" "$(git -C "$D" config publish.public.pendingImage || echo none)" "none"
: > "$T/img.calls"
rc=$(run --docs-only); eq "--docs-only: exit 0" "$rc" 0
eq "a documentation publish bakes nothing and checks no image setup" "$(cat "$T/img.calls")" ""
commit img-b.txt ten "another change"
rc=$(run --execute); eq "the next release with its image: exit 0" "$rc" 0
has "the release with its image is complete" "base image: done; release v.* is complete" "$T/out"
L=$D/.git/publish-public-images.ledger; t2=$(git -C "$T/public.git" describe --tags --abbrev=0 main)
has "the ledger records the waiting release's image" " $ntag image $ntag-" "$L"
has "the ledger records this release's image" " $t2 image $t2-" "$L"
commit img-c.txt eleven "a one-line fix"
: > "$T/img.calls"
rc=$(run --no-image "a one-line fix"); eq "a small release dry run with --no-image: exit 0" "$rc" 0
has "the dry run says no image" "base image: none for this release (--no-image: a one-line fix)" "$T/out"
eq "--no-image still checks the setup of carrying the newest image over" "$(cat "$T/img.calls")" "check --carry"
rc=$(run --no-image "a one-line fix" --execute); eq "a small release with --no-image: exit 0" "$rc" 0
t3=$(git -C "$T/public.git" describe --tags --abbrev=0 main)
eq "a small release bakes nothing and carries the newest image to its release" "$(grep -v '^check' "$T/img.calls")" "carry --execute --tag $t3"
has "its notes say why there is no new image" "^- No new base image for this release (small change: a one-line fix)" "$T/gh.notes"
has "the ledger says why" " $t3 no-image a one-line fix$" "$L"
eq "nothing waits for an image" "$(git -C "$D" config publish.public.pendingImage || echo none)" "none"

# 8 a pull request merged on GitHub right before the release that ships it (the contributor shows as
# merged): his commit was cherry-picked into development with -x earlier, its conflict resolved and a fix
# put on top; GitHub's merge commit (GitHub as its committer) lands on the public main, then the release
# goes on top of it. The scan's identity findings on commits already public are not this release's.
printf 'peconi <59170+peconi@users.noreply.github.com>\n' > "$T/scan.idents"
git -C "$T/contrib" fetch -q origin && git -C "$T/contrib" checkout -q -b pr2 origin/main
git -C "$T/contrib" config user.name "a contributor" && git -C "$T/contrib" config user.email contributor@example.invalid
printf 'pr2\n' > "$T/contrib/pr2.txt" && git -C "$T/contrib" add pr2.txt && git -C "$T/contrib" commit -q -m "a second contributor's fix"
prsha=$(git -C "$T/contrib" rev-parse HEAD)
git -C "$T/contrib" push -q origin "$prsha:refs/pull/2/head"
git -C "$D" fetch -q public refs/pull/2/head && (cd "$D" && git cherry-pick -x FETCH_HEAD > /dev/null 2>&1)
printf 'pr2 resolved\n' > "$D/pr2.txt" && git -C "$D" commit -q -a --amend --no-edit
commit pr2.txt "pr2 fixed" "our fix on top of his"
has "the development commit names his" "cherry picked from commit $prsha" <(git -C "$D" log -1 --format=%B main^)
git -C "$T/contrib" checkout -q main && git -C "$T/contrib" pull -q --ff-only origin main
(cd "$T/contrib" && GIT_AUTHOR_NAME=peconi GIT_AUTHOR_EMAIL=59170+peconi@users.noreply.github.com GIT_COMMITTER_NAME=GitHub \
  GIT_COMMITTER_EMAIL=noreply@github.com git merge -q --no-ff pr2 -m "Merge pull request #2 from contributor/pr2") &&
  git -C "$T/contrib" push -q origin main
merge=$(git -C "$T/public.git" rev-parse main)
rc=$(run); eq "a release on top of a pull request merged on GitHub, dry run: exit 0" "$rc" 0
has "the public commits' identities are named, not refused" "only on commits already on the public main" "$T/out"
has "the merged pull request is in the release" "the public commits since the last publish are in main" "$T/out"
rc=$(run --execute); eq "a release on top of a pull request merged on GitHub: exit 0" "$rc" 0
eq "the release's parent is GitHub's merge" "$(git -C "$T/public.git" rev-parse main^)" "$merge"
eq "his commit stays in the public history" "$(git -C "$T/public.git" merge-base --is-ancestor "$prsha" main && echo yes)" yes
eq "the release holds the fixed file" "$(git -C "$T/public.git" show main:pr2.txt)" "pr2 fixed"
# a public commit that never reached development: the release would undo it, so it refuses
git -C "$T/contrib" pull -q --ff-only origin main
printf 'pr3\n' > "$T/contrib/pr3.txt" && git -C "$T/contrib" add pr3.txt && git -C "$T/contrib" commit -q -m "a third fix, not brought back"
git -C "$T/contrib" push -q origin main
commit pr3-dev.txt four "a development change"
before=$(git -C "$T/public.git" rev-parse main)
rc=$(run --execute); eq "a public commit the release does not hold: exit 1" "$rc" 1
has "it names the commit the release would undo" "a third fix, not brought back" "$T/out"
eq "nothing pushed" "$(git -C "$T/public.git" rev-parse main)" "$before"
(cd "$D" && git fetch -q public main && git cherry-pick -x "$before" > /dev/null 2>&1)
# the release's own identity is never excused, even when earlier public commits carry it
: > "$T/scan.idents"
rc=$(run); eq "the publishing identity not allowed by the scanner: exit 1" "$rc" 1
has "its finding is shown" "identity-not-allowed.author.peconi" "$T/out"
printf 'peconi <59170+peconi@users.noreply.github.com>\n' > "$T/scan.idents"
rc=$(run --execute); eq "brought back with cherry-pick -x, it publishes: exit 0" "$rc" 0
# a two-commit pull request brought back as its merge (incoming's cherry-pick -x -m 1) is in the release
git -C "$T/contrib" fetch -q origin && git -C "$T/contrib" checkout -q -b pr4 origin/main
printf 'a\n' > "$T/contrib/pr4a.txt" && git -C "$T/contrib" add pr4a.txt && git -C "$T/contrib" commit -q -m "pr4 part one"
printf 'b\n' > "$T/contrib/pr4b.txt" && git -C "$T/contrib" add pr4b.txt && git -C "$T/contrib" commit -q -m "pr4 part two"
git -C "$T/contrib" checkout -q main && git -C "$T/contrib" pull -q --ff-only origin main
(cd "$T/contrib" && GIT_COMMITTER_NAME=GitHub GIT_COMMITTER_EMAIL=noreply@github.com git merge -q --no-ff pr4 -m "Merge pull request #4") &&
  git -C "$T/contrib" push -q origin main
(cd "$D" && git fetch -q public main && git cherry-pick -x -m 1 FETCH_HEAD > /dev/null 2>&1)
commit pr4-dev.txt five "another development change"
rc=$(run); eq "a two-commit pull request brought back as its merge: exit 0" "$rc" 0
has "both of its commits count" "are in main (2 commit(s)" "$T/out"
rm -f "$T/scan.idents"

# 9 the push is a plain fast-forward: no force anywhere in the script
eq "one push in the script, a plain fast-forward" "$(grep -E '^([^#]*[^a-z])?g(it)? push ' "$P" | grep -v -c -E ' -f( |$)|--force|\+')" 1

printf '\n%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" = 0 ]

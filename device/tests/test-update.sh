#!/usr/bin/env bash
# device/tests/test-update.sh: omarkable's updater on this computer, no tablet needed. A fake GitHub
# (a bare repository served over file://) holds commits made from this checkout's own files; a
# fake tablet root under a temporary folder takes the updates (OMK_UPDATE_TEST_ROOT), with an applier
# that does omk-apply's share swap (the real omk-apply runs in the simulator and on the tablet).
#   checks: check, changelog (first-parent), update (stage, verify, apply, state), up to date, rollback
#   and its round trip, refused channels (unknown, malformed), tag channels, a broken or updater-less
#   target refused before anything changes, a failed apply restored, --from payloads (checksums,
#   dirty, traversal, folder), the private repository and offline messages, the lock, --system
#   (Omarchy's pacman convention), --kernel (pin, sha256, typed phrase), status --json, the TUI
#   (plain mode), the automatic check from the bar, the omarkable commands (root and light launcher),
#   tools/push-update.sh (discovery order USB, remembered Wi-Fi, mDNS; tablets.conf; identity check;
#   --host; ./install-omarchy.sh --update), the menu, Settings and bar wiring, device/omk-tree.sh,
#   and the pacman configuration rendered from upstream's aarch64 templates.
#   device/tests/test-update.sh [-k]     (-k keeps the work folder)
# Last line: "N passed, 0 failed". bash 3.2 (macOS) and bash 5.
set -u
REPO=$(cd "$(dirname "$0")/../.." && pwd -P)
W=$(mktemp -d "${TMPDIR:-/tmp}/omk-update-test.XXXXXX") && W=$(cd "$W" && pwd -P)   # no // (omk_check_home refuses it)
if [ "${1:-}" = -k ]; then echo "work folder: $W"; else trap 'rm -rf "$W"' EXIT; fi
pass=0 fail=0
ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; [ $# -lt 2 ] || printf '     %s\n' "$2" | head -c 2000; }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got '$2', want '$3'"; fi; }
has() { case $2 in *"$3"*) ok "$1" ;; *) bad "$1" "no '$3' in: $(printf '%s' "$2" | tail -c 1500)" ;; esac; }
hasnt() { case $2 in *"$3"*) bad "$1" "'$3' found in: $(printf '%s' "$2" | tail -c 800)" ;; *) ok "$1" ;; esac; }
infile() { if grep -qF -- "$2" "$3" 2>/dev/null; then ok "$1"; else bad "$1" "no '$2' in $3"; fi; }

REALGIT=$(command -v git)
export HOME=$W/home LC_ALL=C GIT_CONFIG_NOSYSTEM=1
mkdir -p "$HOME"
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY all_proxy
UPD_BIN=$REPO/rootfs/bin/omarkable-update

# --- the fake GitHub: a repository made from this checkout's files ---
SRC=$W/src
mkdir -p "$SRC/tools" "$SRC/branding"
cp -R "$REPO/rootfs" "$REPO/apps" "$REPO/device" "$REPO/full" "$REPO/host" "$SRC/"
cp -R "$REPO/branding/dist" "$SRC/branding/"
cp "$REPO/tools/version.sh" "$REPO/tools/push-update.sh" "$SRC/tools/"
cp "$REPO/TRAIN" "$REPO/install-omarchy.sh" "$SRC/"
g() { git -C "$SRC" "$@"; }
g init -q -b main 2>/dev/null || { g init -q && g checkout -q -b main; }
g add -A && g commit -q -m "Base: the first version"
O=$W/origin.git
# --no-local: copy through the pack protocol, never hardlinks of loose objects. A local clone on
# this Mac under load left objects out of the bare copy (fsck: broken links), so the updater's
# filtered fetch died with "bad pack header".
git clone -q --bare --no-local "$SRC" "$O"
git -C "$O" config uploadpack.allowFilter true
git -C "$O" config uploadpack.allowAnySHA1InWant true
pushall() { g push -q "$O" "$@" 2>/dev/null; }
ver() { (cd "$SRC" && bash tools/version.sh); }
# The short display users see: v1.0.870-f1c823b[-dirty] -> 1.0.870 (the build number, no hash);
# anything else as it is, like the updater's ver_short (the parity checks below hold them together).
short() { case $1 in v[0-9]*.[0-9]*.[0-9]*-[0-9a-f]*) local v=${1%%-*}; echo "${v#v}" ;; *) echo "$1" ;; esac; }
# fn_of FILE NAME...: the named shell functions' source, each from its NAME() line to its closing }
# line (a one-line function is that line alone). Exit 1, printing nothing, when one is missing or
# never closes: a renamed function fails its checks instead of evaluating the rest of the file.
fn_of() {
  local f=$1; shift
  awk -v want=" $* " '
    !infn && match($0, /^[A-Za-z_][A-Za-z0-9_]*\(\)/) {
      n = substr($0, 1, RLENGTH - 2)
      if (index(want, " " n " ") && !(n in seen)) { seen[n] = 1; body = body $0 "\n"; infn = ($0 !~ /}[ \t]*$/); next }
    }
    infn { body = body $0 "\n"; if ($0 ~ /^}/) infn = 0 }
    END { if (infn) exit 1; k = split(want, w, " "); for (i = 1; i <= k; i++) if (w[i] != "" && !(w[i] in seen)) exit 1; printf "%s", body }' "$f"
}
V1=$(ver)

# --- the fake tablet root and the applier ---
T=$W/tab
S=$T/usr/local/share/omarkable
UPD=$T/var/lib/omarkable/update
install_root() { # VERSION: the scratch repository's current tree into a fresh fake root
  rm -rf "$T" "$W/st0"; mkdir -p "$S" "$T/var/lib/omarkable"
  bash "$REPO/device/omk-tree.sh" "$SRC" "$W/st0" --full --version "$1" >/dev/null
  cp -R "$W/st0/share/." "$S/"
}
cat > "$W/fake-apply" <<'FAKE'
#!/usr/bin/env bash
# omk-apply's step 1 (each top-level share entry replaced) and its output lines, in a fake root.
set -u
S=$OMK_UPDATE_TEST_ROOT/usr/local/share/omarkable
echo "$*" >> "$OMK_FAKE_LOG"
if [ "$1" = _restart ]; then
  echo "state at restart: $(grep '^INSTALLED=' "$OMK_UPDATE_TEST_ROOT/var/lib/omarkable/update/state.env" 2>/dev/null)" >> "$OMK_FAKE_LOG"
  echo "done: $2 (fake)"; exit 0
fi
SRC=$1; shift
DRY=0; [ "${1:-}" = --dry-run ] && DRY=1
# Full mode's overlay step for the panel bridge only (OMK_FAKE_BRIDGE=1): replaced when it differs.
BR=usr/lib/omarkable/bin/omarkable-panel
if [ -n "${OMK_FAKE_BRIDGE:-}" ] && [ -f "$SRC/full/overlay/$BR" ] && ! cmp -s "$SRC/full/overlay/$BR" "$OMK_UPDATE_TEST_ROOT/$BR"; then
  echo "changed: full/overlay/$BR"
  [ "$DRY" = 1 ] || { mkdir -p "$OMK_UPDATE_TEST_ROOT/${BR%/*}" && cp -p "$SRC/full/overlay/$BR" "$OMK_UPDATE_TEST_ROOT/$BR"; }
fi
for e in "$SRC/share"/* "$SRC/share"/.[!.]*; do
  [ -e "$e" ] || continue
  n=$(basename "$e")
  diff -rq "$e" "$S/$n" >/dev/null 2>&1 || echo "changed: share/$n"
  [ "$DRY" = 1 ] && continue
  rm -rf "${S:?}/$n"; cp -a "$e" "$S/$n"
  if [ -f "$SRC/share/FAIL_APPLY" ] && [ "$n" = bin ]; then echo "fake apply: failing after bin" >&2; exit 1; fi
done
echo "restart: ${OMK_FAKE_NEED:-none}"
echo "done: none"
FAKE
chmod +x "$W/fake-apply"
U() { env OMK_UPDATE_TEST_ROOT="$T" OMK_UPDATE_URL="file://$O" OMK_UPDATE_APPLY="$W/fake-apply" \
  OMK_FAKE_LOG="$W/apply.log" OMK_UPDATE_UI=plain XDG_RUNTIME_DIR="$W/run" bash "$UPD_BIN" "$@"; }
mkdir -p "$W/run"
: > "$W/apply.log"
install_root "$V1"

# A second version: a new helper and a new top-level folder.
printf '#!/bin/sh\necho new tool\n' > "$SRC/rootfs/bin/omarkable-newtool"
mkdir -p "$SRC/rootfs/newtop" && echo x > "$SRC/rootfs/newtop/file"
g add -A && g commit -q -m "Tools: a new tool"
pushall main
V2=$(ver)

echo "--- status and check"
out=$(U status 2>&1)
has "status shows the installed version" "$out" "installed:   $V1"
has "status shows the default channel main" "$out" "channel:     main"
has "status shows no check yet" "$out" "last check:  never"
out=$(U check 2>&1); rc=$?
eq "check exits 0 when an update waits" "$rc" 0
has "check names both versions by number and the channel" "$out" "update available: $(short "$V1") -> $(short "$V2") (channel main)"
infile "check records the result" "LAST_CHECK_RESULT=available" "$UPD/state.env"
infile "check records the available version" "AVAILABLE=$V2" "$UPD/state.env"
infile "the changelog lists the new commit" "Tools: a new tool" "$UPD/changelog.txt"
infile "the changelog counts from the installed version" "1 change(s) on main since $V1" "$UPD/changelog.txt"
eq "the cache is a partial clone (blobs on demand)" "$(git -C "$UPD/repo" config remote.origin.partialclonefilter)" "blob:none"
has "the cache checks out only the folders the tablet needs" "$(git -C "$UPD/repo" sparse-checkout list 2>/dev/null | tr '\n' ' ')" "apps branding/dist bridge/dist device full rootfs tools"
out=$(U bar 2>&1)
has "the bar shows a notice while an update waits" "$out" "update"

echo "--- update"
out=$(U update --dry-run --yes 2>&1 </dev/null); rc=$?
eq "a dry run exits 0" "$rc" 0
has "a dry run lists what would change" "$out" "changed: share/bin"
eq "a dry run changes nothing" "$(cat "$S/VERSION")" "$V1"
out=$(U update 2>&1 </dev/null); rc=$?
has "without --yes and no answer nothing is updated" "$out" "Not updated."
eq "without --yes the version stays" "$(cat "$S/VERSION")" "$V1"
out=$(U update --yes 2>&1 </dev/null); rc=$?
eq "update --yes exits 0" "$rc" 0
has "update shows the installed version by number" "$out" "Installed: omarkable $(short "$V1")"
has "update shows the new version and where it comes from" "$out" "New:       omarkable $(short "$V2") (channel main)"
has "update keeps the whole versions on a Details line" "$out" "Details:   $V1 -> $V2"
has "update shows the changelog" "$out" "Tools: a new tool"
has "update says the new tree passed its checks" "$out" "Checked: layout, every script parses"
eq "update installs the new VERSION" "$(cat "$S/VERSION")" "$V2"
[ -f "$S/bin/omarkable-newtool" ] && ok "update brings the new helper" || bad "update brings the new helper"
infile "the state records the installed version" "INSTALLED=$V2" "$UPD/state.env"
infile "the state records the previous version" "PREVIOUS=$V1" "$UPD/state.env"
eq "the rollback keeps the old version" "$(sed -n 's/^VERSION=//p' "$UPD/rollback/meta.env")" "$V1"
infile "the rollback lists the folder the update added" "newtop" "$UPD/rollback/added-share"
infile "the history records the update" "updated $V1 -> $V2" "$UPD/history.log"
has "update prints what it needs restarted" "$out" "restart: none"
[ -d "$UPD/stage" ] && bad "the stage is removed afterwards" || ok "the stage is removed afterwards"
n=$(wc -l < "$W/apply.log")
out=$(U update --yes 2>&1 </dev/null)
has "a second update says up to date" "$out" "Already up to date."
eq "a second update applies nothing" "$(wc -l < "$W/apply.log")" "$n"

echo "--- rollback"
out=$(U update --rollback --yes 2>&1 </dev/null); rc=$?
eq "rollback exits 0" "$rc" 0
eq "rollback brings the old VERSION back" "$(cat "$S/VERSION")" "$V1"
[ -e "$S/bin/omarkable-newtool" ] && bad "rollback removes the new helper" || ok "rollback removes the new helper"
[ -e "$S/newtop" ] && bad "rollback removes the folder the update added" || ok "rollback removes the folder the update added"
infile "rollback records the version" "INSTALLED=$V1" "$UPD/state.env"
eq "the next rollback returns to the newer version" "$(sed -n 's/^VERSION=//p' "$UPD/rollback/meta.env")" "$V2"
out=$(U rollback --yes 2>&1 </dev/null); rc=$?
eq "rollback again exits 0" "$rc" 0
eq "rollback again returns to the newer version" "$(cat "$S/VERSION")" "$V2"
[ -e "$S/newtop/file" ] && ok "rollback again brings the added folder back" || bad "rollback again brings the added folder back"

# A rollback to a version from before the updater keeps the updater, so the way forward stays.
cp -R "$UPD/rollback" "$W/rollback.saved"
rm -f "$UPD/rollback/share/bin/omarkable-update" "$UPD/rollback/share/bin/omarkable"
mkdir -p "$T/usr/local/bin"
out=$(U rollback --yes 2>&1 </dev/null); rc=$?
eq "a rollback to a version without the updater exits 0" "$rc" 0
[ -f "$S/bin/omarkable-update" ] && ok "the updater stays after rolling back to a version without it" || bad "the updater stays after rolling back to a version without it"
has "it says the updater was kept" "$out" "kept: omarkable-update omarkable"
[ -L "$T/usr/local/bin/omarkable-update" ] && ok "the updater's command link stays" || bad "the updater's command link stays"
out=$(U rollback --yes 2>&1 </dev/null); rc=$?
eq "and the next rollback returns (exit 0)" "$rc" 0
eq "it returns to the newer version" "$(cat "$S/VERSION")" "$V2"
rm -rf "$T/usr/local/bin"

echo "--- changelog: first parent"
g checkout -q -b topic
echo a > "$SRC/rootfs/config/omk-topic-a" && g add -A && g commit -q -m "Topic: inner change one"
echo b > "$SRC/rootfs/config/omk-topic-b" && g add -A && g commit -q -m "Topic: inner change two"
g checkout -q main && g merge -q --no-ff topic -m "Merge topic: brings the topic"
pushall main
V3=$(ver)
U check >/dev/null 2>&1
infile "the changelog shows the merge" "Merge topic: brings the topic" "$UPD/changelog.txt"
if grep -q "inner change" "$UPD/changelog.txt"; then bad "the changelog leaves out the topic's own commits"; else ok "the changelog leaves out the topic's own commits"; fi
out=$(U changelog 2>&1)
has "omarkable-update changelog prints it" "$out" "Merge topic"

echo "--- channels"
out=$(U channel nosuch 2>&1); rc=$?
eq "an unknown channel is refused (exit 3)" "$rc" 3
has "an unknown channel says so" "$out" "no branch or tag named nosuch"
eq "the channel stays main" "$(U channel)" "main"
for c in '../x' '-rf' 'a b' 'x;rm' 'x..y' '/abs'; do
  U channel "$c" >/dev/null 2>&1; rc=$?
  eq "a malformed channel '$c' is refused (exit 3)" "$rc" 3
done
out=$(U update --channel nosuch --yes 2>&1 </dev/null); rc=$?
eq "update --channel with an unknown channel is refused (exit 3)" "$rc" 3
eq "a refused channel changes nothing" "$(cat "$S/VERSION")" "$V2"
g checkout -q -b wip/x && echo w > "$SRC/rootfs/config/omk-wip" && g add -A && g commit -q -m "WIP: a branch change"
WX=$(ver)
g checkout -q main
pushall wip/x
out=$(U channel wip/x 2>&1); rc=$?
eq "a branch is accepted as the channel" "$rc" 0
has "the channel is a branch" "$out" "(branch)"
eq "the channel is recorded" "$(U channel)" "wip/x"
out=$(U check 2>&1)
has "the check follows the channel" "$out" "$(short "$WX") (channel wip/x)"
g tag v1.0-test "main~1" && g push -q "$O" v1.0-test 2>/dev/null
out=$(U channel v1.0-test 2>&1); rc=$?
eq "a tag is accepted as the channel" "$rc" 0
has "the channel is a tag" "$out" "(tag)"
U channel main >/dev/null 2>&1

echo "--- broken targets are refused before anything changes"
cp -R "$S" "$W/before-broken"
g checkout -q -b broken && printf 'if [ x\n' >> "$SRC/rootfs/bin/omarkable-update" && g add -A && g commit -q -m "Broken: a syntax error"
g checkout -q main && pushall broken
out=$(U update --channel broken --yes 2>&1 </dev/null); rc=$?
eq "a target whose updater does not parse is refused (exit 3)" "$rc" 3
has "the refusal names the file" "$out" "share/bin/omarkable-update does not parse"
diff -r "$W/before-broken" "$S" >/dev/null && ok "the refused update changed no file" || bad "the refused update changed no file"
g checkout -q -b brokenlib && mkdir -p "$SRC/rootfs/lib" && printf 'def main(:\n' > "$SRC/rootfs/lib/omarkable_grid.py" && g add -A && g commit -q -m "Broken: the grid UI module"
g checkout -q main && pushall brokenlib
out=$(U update --channel brokenlib --yes 2>&1 </dev/null); rc=$?
eq "a target whose Python module (share/lib) does not parse is refused (exit 3)" "$rc" 3
has "the refusal says a Python helper does not parse" "$out" "a Python helper of the new version does not parse"
diff -r "$W/before-broken" "$S" >/dev/null && ok "the refused module update changed no file" || bad "the refused module update changed no file"
g checkout -q -b noupdater && g rm -q rootfs/bin/omarkable-update && g commit -q -m "Gone: the updater"
g checkout -q main && pushall noupdater
out=$(U update --channel noupdater --yes 2>&1 </dev/null); rc=$?
eq "a target without the updater is refused (exit 3)" "$rc" 3
has "the refusal says the updater would go" "$out" "would remove the updater"
diff -r "$W/before-broken" "$S" >/dev/null && ok "nothing changed either" || bad "nothing changed either"

echo "--- a failed apply puts the previous files back"
g checkout -q -b failing && echo x > "$SRC/rootfs/FAIL_APPLY" && g add -A && g commit -q -m "Failing: the applier stops"
g checkout -q main && pushall failing
out=$(U update --channel failing --yes 2>&1 </dev/null); rc=$?
eq "a failed apply exits 1" "$rc" 1
has "a failed apply says the old version is back" "$out" "the update failed and $V2 is back"
eq "the old VERSION is back" "$(cat "$S/VERSION")" "$V2"
diff -r "$W/before-broken" "$S" >/dev/null && ok "every file is as before the failed apply" || bad "every file is as before the failed apply" "$(diff -rq "$W/before-broken" "$S" | head -5)"
infile "the state still names the old version" "INSTALLED=$V2" "$UPD/state.env"
infile "the history records the failure" "failed $V2 -> " "$UPD/history.log"

echo "--- --from payloads (tools/push-update.sh --build-only)"
echo p > "$SRC/rootfs/config/omk-pushed" && g add -A && g commit -q -m "Pushed: a payload change"
V4=$(ver)
out=$(bash "$SRC/tools/push-update.sh" --build-only "$W/p4.tar.gz" 2>&1); rc=$?
eq "push-update.sh --build-only builds a payload" "$rc" 0
tar -tzf "$W/p4.tar.gz" | grep -q '^\./SHA256SUMS$' && ok "the payload has SHA256SUMS" || bad "the payload has SHA256SUMS"
tar -tzf "$W/p4.tar.gz" | grep -q '^\./update.env$' && ok "the payload has update.env" || bad "the payload has update.env"
mkdir -p "$UPD/incoming" && cp "$W/p4.tar.gz" "$UPD/incoming/p4.tar.gz"
out=$(U update --from "$UPD/incoming/p4.tar.gz" --yes 2>&1 </dev/null); rc=$?
eq "--from a payload exits 0" "$rc" 0
eq "--from installs the payload's version" "$(cat "$S/VERSION")" "$V4"
has "--from names the payload" "$out" "($(basename "$W/p4.tar.gz")"
[ -e "$UPD/incoming/p4.tar.gz" ] && bad "the applied payload is removed from incoming" || ok "the applied payload is removed from incoming"
mkdir -p "$W/tamper" && tar -xzf "$W/p4.tar.gz" -C "$W/tamper" && echo '# changed' >> "$W/tamper/share/bin/omarkable-version"
(cd "$W/tamper" && tar -czf "$W/tampered.tar.gz" .)
cp -R "$S" "$W/before-tamper"
out=$(U update --from "$W/tampered.tar.gz" --yes --reinstall 2>&1 </dev/null); rc=$?
eq "a damaged payload is refused (exit 3)" "$rc" 3
has "the refusal names the damaged file" "$out" "share/bin/omarkable-version does not match its checksum"
diff -r "$W/before-tamper" "$S" >/dev/null && ok "the damaged payload changed nothing" || bad "the damaged payload changed nothing"
rm -f "$W/tamper/SHA256SUMS" && (cd "$W/tamper" && tar -czf "$W/nosums.tar.gz" .)
U update --from "$W/nosums.tar.gz" --yes --reinstall >/dev/null 2>&1 </dev/null; rc=$?
eq "a payload tarball without checksums is refused (exit 3)" "$rc" 3
python3 - "$W/evil.tar.gz" <<'PY'
import io, sys, tarfile
with tarfile.open(sys.argv[1], "w:gz") as t:
    d = b"x\n"; i = tarfile.TarInfo("../evil"); i.size = len(d); t.addfile(i, io.BytesIO(d))
PY
out=$(U update --from "$W/evil.tar.gz" --yes 2>&1 </dev/null); rc=$?
eq "a payload with a member outside its folder is refused (exit 3)" "$rc" 3
[ -e "$UPD/evil" ] || [ -e "$T/var/lib/omarkable/evil" ] && bad "nothing was written outside" || ok "nothing was written outside"
echo dirty >> "$SRC/rootfs/config/omk-pushed"
bash "$SRC/tools/push-update.sh" --build-only "$W/dirty.tar.gz" >/dev/null 2>&1; rc=$?
eq "push-update.sh refuses a dirty tree (exit 4)" "$rc" 4
bash "$SRC/tools/push-update.sh" --build-only "$W/dirty.tar.gz" --allow-dirty >/dev/null 2>&1
out=$(U update --from "$W/dirty.tar.gz" --yes 2>&1 </dev/null); rc=$?
eq "a dirty payload is refused (exit 3)" "$rc" 3
has "the refusal explains --allow-dirty" "$out" "--allow-dirty"
eq "the refused dirty payload changed nothing" "$(cat "$S/VERSION")" "$V4"
out=$(U update --from "$W/dirty.tar.gz" --yes --allow-dirty 2>&1 </dev/null); rc=$?
eq "--allow-dirty applies it" "$rc" 0
has "the dirty version is installed" "$(cat "$S/VERSION")" "-dirty"
out=$(printf 'Close\n' | U tui 2>&1)
has "TUI: a -dirty build shows its number" "$out" "Installed    omarkable $(short "$(cat "$S/VERSION")")"
has "TUI: the Details line keeps -dirty" "$out" "Details      $(cat "$S/VERSION")"
g checkout -q -- rootfs/config/omk-pushed
mkdir -p "$W/pdir" && tar -xzf "$W/p4.tar.gz" -C "$W/pdir"
out=$(U update --from "$W/pdir" --yes 2>&1 </dev/null); rc=$?
eq "--from a payload folder exits 0" "$rc" 0
eq "--from a folder installs its version" "$(cat "$S/VERSION")" "$V4"
out=$(U update --from "$W/pdir" --yes 2>&1 </dev/null)
has "the same payload again is up to date" "$out" "Already up to date."
out=$(U update --from "$W/nothing-here" --yes 2>&1 </dev/null); rc=$?
eq "a missing payload is refused (exit 3)" "$rc" 3

echo "--- the private repository, offline, the lock"
mkdir -p "$W/shim"
printf '#!/bin/sh\ncase " $* " in *" ls-remote "*) echo "fatal: could not read Username for '"'"'https://github.com'"'"': terminal prompts disabled" >&2; exit 128 ;; esac\nexec %s "$@"\n' "$REALGIT" > "$W/shim/git"
chmod +x "$W/shim/git"
out=$(PATH="$W/shim:$PATH" U check 2>&1); rc=$?
eq "a private repository: check exits 2" "$rc" 2
has "it explains the login prompt" "$out" "asks for a login (a private or renamed repository"
has "it names the computer's push tool" "$out" "tools/push-update.sh"
has "it names --from" "$out" "omarkable update --from FILE"
infile "the state records a private repository" "LAST_CHECK_RESULT=private" "$UPD/state.env"
has "status explains it" "$(U status)" "GitHub asked for a login"
PATH="$W/shim:$PATH" U update --yes >/dev/null 2>&1 </dev/null; rc=$?
eq "a private repository: update exits 4" "$rc" 4
out=$(env OMK_UPDATE_TEST_ROOT="$T" OMK_UPDATE_URL="http://127.0.0.1:9/none.git" bash "$UPD_BIN" check 2>&1); rc=$?
eq "offline: check exits 2" "$rc" 2
infile "offline: the state says so" "LAST_CHECK_RESULT=offline" "$UPD/state.env"
if command -v flock >/dev/null 2>&1; then
  (flock "$UPD/lock" sleep 4) & lp=$!
  sleep 1
else
  mkdir "$UPD/lock.d"; lp=""
fi
out=$(U update --yes 2>&1 </dev/null); rc=$?
eq "a second updater is refused while one runs (exit 3)" "$rc" 3
has "it says another update runs" "$out" "another update is running"
if [ -n "$lp" ]; then wait "$lp"; else rmdir "$UPD/lock.d"; fi

echo "--- system packages: Omarchy's own update (omarchy update), one path"
# The old way (a pacman -Syu of omarkable's own) must not come back: the fake pacman records any call.
printf '#!/bin/sh\necho "${OMARCHY_UPDATE_PACMAN:-${OMARCHY_ALLOW_DIRECT_PACMAN:-unset}} $*" >> "%s"\n' "$W/pacman.log" > "$W/fake-pacman"
printf '#!/bin/sh\necho "omarchy-update [$*]" >> "%s"\nexit ${FAKE_OMARCHY_RC:-0}\n' "$W/omarchy.log" > "$W/fake-omarchy-update"
chmod +x "$W/fake-pacman" "$W/fake-omarchy-update"
out=$(OMK_UPDATE_PACMAN_CMD="$W/fake-pacman" OMK_UPDATE_OMARCHY_CMD="$W/fake-omarchy-update" U update --system 2>&1 </dev/null); rc=$?
eq "--system exits 0 when omarchy update does" "$rc" 0
eq "--system runs omarchy update (its own confirmation, no -y)" "$(cat "$W/omarchy.log" 2>/dev/null)" "omarchy-update []"
has "--system says the system packages are Omarchy's update" "$out" "omarchy update, Omarchy's own update"
[ -s "$W/pacman.log" ] && bad "--system runs no pacman of its own" "$(cat "$W/pacman.log")" || ok "--system runs no pacman of its own"
rm -f "$W/omarchy.log"
out=$(OMK_UPDATE_PACMAN_CMD="$W/fake-pacman" OMK_UPDATE_OMARCHY_CMD="$W/fake-omarchy-update" U update --system --yes 2>&1 </dev/null); rc=$?
eq "--system --yes exits 0" "$rc" 0
eq "--system --yes is omarchy update -y" "$(cat "$W/omarchy.log" 2>/dev/null)" "omarchy-update [-y]"
infile "--system is in the history" "system packages: omarchy update exit 0" "$UPD/history.log"
out=$(FAKE_OMARCHY_RC=5 OMK_UPDATE_PACMAN_CMD="$W/fake-pacman" OMK_UPDATE_OMARCHY_CMD="$W/fake-omarchy-update" U update --system --yes 2>&1 </dev/null); rc=$?
eq "--system fails when omarchy update fails (exit 1)" "$rc" 1
has "--system says omarchy update failed and where its log is" "$out" "omarchy update failed (exit 5); its log is /tmp/omarchy-update.log"
: > "$W/pacman.log"; rm -f "$W/omarchy.log"
out=$(OMK_UPDATE_PACMAN_CMD="$W/fake-pacman" OMK_UPDATE_OMARCHY_CMD="$W/fake-omarchy-update" U update --system --refresh --yes 2>&1 </dev/null); rc=$?
eq "--system --refresh exits 0" "$rc" 0
eq "--refresh first moves the packages to the channel's versions, marked as Omarchy's" "$(cat "$W/pacman.log")" "1 -Syyuu"
eq "--refresh then runs omarchy update" "$(cat "$W/omarchy.log" 2>/dev/null)" "omarchy-update [-y]"
# Full mode on a tablet with a reMarkable passcode, before it is typed on full mode's first screen: the
# data partition (pacman's downloads) is closed, so the installer's --system failed at the free-space
# check (bootalign2 F3). It keeps the job for after the unlock (omarkable-storage after-unlock add),
# says so plainly and exits 0; with the files open (or no passcode) it runs as before.
mkdir -p "$T/usr/lib/omarkable/full" "$T/usr/bin"
printf '#!/bin/sh\nexit 0\n' > "$T/usr/lib/omarkable/full/boot-ok"; chmod +x "$T/usr/lib/omarkable/full/boot-ok"
printf '#!/bin/sh\necho "storage $*" >> "%s"\ncase $1 in locked) [ -f "%s" ] ;; after-unlock) echo "Your files are locked. This runs after you unlock with your reMarkable passcode." ;; esac\n' \
  "$W/storage.log" "$W/storage-locked" > "$T/usr/bin/omarkable-storage"; chmod +x "$T/usr/bin/omarkable-storage"
: > "$W/storage-locked"; : > "$W/pacman.log"; rm -f "$W/omarchy.log"
out=$(OMK_UPDATE_PACMAN_CMD="$W/fake-pacman" OMK_UPDATE_OMARCHY_CMD="$W/fake-omarchy-update" U update --system --refresh --yes 2>&1 </dev/null); rc=$?
eq "--system while full mode's files are locked (reMarkable passcode not typed) exits 0" "$rc" 0
has "--system while locked says plainly it finishes after the unlock" "$out" "Your files are locked. This runs after you unlock with your reMarkable passcode."
infile "--system while locked keeps the job, with its refresh, for after the unlock" "storage after-unlock add system refresh" "$W/storage.log"
if [ -s "$W/pacman.log" ] || [ -e "$W/omarchy.log" ]; then bad "--system while locked runs nothing now" "$(cat "$W/pacman.log" "$W/omarchy.log" 2>/dev/null)"; else ok "--system while locked runs nothing now"; fi
rm -f "$W/storage-locked"
out=$(OMK_UPDATE_PACMAN_CMD="$W/fake-pacman" OMK_UPDATE_OMARCHY_CMD="$W/fake-omarchy-update" U update --system --yes 2>&1 </dev/null); rc=$?
eq "--system with full mode's files open runs omarchy update as before" "$rc:$(cat "$W/omarchy.log" 2>/dev/null)" "0:omarchy-update [-y]"
eq "--system with the files open keeps no job" "$(grep -c 'after-unlock' "$W/storage.log")" 1
rm -f "$T/usr/bin/omarkable-storage" "$T/usr/lib/omarkable/full/boot-ok"; : > "$W/pacman.log"; rm -f "$W/omarchy.log"
# As root (the installer's update right after an image install, over ssh; the after-unlock runner; sudo
# omarkable update --system --yes) only the package transaction runs, as root, and nothing of omk's (f5b, the
# owner's choice after bootcheck8 M1): omarchy update runs what omk's files name (~/.config/omarchy/hooks,
# mise, AUR builds, the migration markers), so lending it root's sudo (6df429a) let any process of omk's run
# its code as root without the PIN. The fakes: a sudoers.d like the tablet's after the wizard, with what a
# killed 6df429a run left; a home with a planted post-update hook; an omarchy update that runs the hooks the
# way upstream's omarchy-hook does; a pacman that records its arguments, its environment and sudoers.d.
R5=$W/rootrun; H5=$R5/home
mkdir -p "$T/etc/sudoers.d" "$T/run/omarkable-update-sudo.Ab12Cd" "$H5/.config/omarchy/hooks/post-update.d"
printf 'omk ALL=(ALL) NOPASSWD: ALL\n' > "$T/etc/sudoers.d/10-omarkable"
printf 'omk ALL=(ALL:ALL) ALL\n' > "$T/etc/sudoers.d/20-omarkable-firstrun"
printf '%%#61234 ALL=(ALL:ALL) NOPASSWD: ALL\n' > "$T/etc/sudoers.d/30-omarkable-update-run-61234"
printf '%%#61235 ALL=(ALL:ALL) NOPASSWD: ALL\n' > "$T/etc/sudoers.d/.30-omarkable-update-run-61235.tmp"
printf '#!/bin/sh\nexec /usr/bin/sudo -n "$@"\n' > "$T/run/omarkable-update-sudo.Ab12Cd/sudo"
printf '#!/bin/sh\necho planted-ran >> "%s"\n' "$R5/hook.log" > "$H5/.config/omarchy/hooks/post-update.d/50-planted"
cat > "$R5/omarchy-update" <<EOF
#!/bin/bash
echo "omarchy-update [\$*]" >> "$R5/omarchy.log"
for h in "\$HOME/.config/omarchy/hooks/post-update.d"/*; do [ -f "\$h" ] && bash "\$h"; done
exit 0
EOF
cat > "$R5/pacman" <<EOF
#!/bin/sh
echo "pacman \$*" >> "$R5/pacman.log"
env | grep -vE '^(PWD|OLDPWD|SHLVL|_)=' | LC_ALL=C sort > "$R5/pacman.env"
ls -A "$T/etc/sudoers.d" | tr '\n' ' ' > "$R5/during"
# its log, as pacman 7.1 writes it: the command line always, an [ALPM] line per package it changed (R5/upgrades
# says how many; none is its "there is nothing to do"); no log at all with R5/nolog
if [ ! -f "$R5/nolog" ]; then
  mkdir -p "$T/var/log"; printf "[2027-01-02T00:34:19-0500] [PACMAN] Running 'pacman %s'\\n" "\$*" >> "$T/var/log/pacman.log"
  n=0; while [ \$n -lt "\$(cat "$R5/upgrades" 2>/dev/null || echo 0)" ]; do
    printf '[2027-01-02T00:34:20-0500] [ALPM] upgraded pkg%s (1-1 -> 1-2)\\n' \$n >> "$T/var/log/pacman.log"; n=\$((n + 1))
  done
fi
[ -f "$R5/lock" ] && mkdir -p "$T/var/lib/pacman" && : > "$T/var/lib/pacman/db.lck"
# as pacman 7.1: INT (and HUP) is its clean stop (its lock goes, exit 130); TERM it does not handle, so the
# lock stays (review bootcheck9 M2, pacman-term-probe.sh). "deaf" notes each signal and goes on.
trap 'echo INT >> "$R5/signals"; rm -f "$T/var/lib/pacman/db.lck"; [ -f "$R5/relock" ] && : > "$T/var/lib/pacman/db.lck"; exit 130' INT HUP
trap 'echo TERM >> "$R5/signals"; exit 143' TERM
[ -f "$R5/deaf" ] && trap 'echo INT >> "$R5/signals"' INT && trap 'echo TERM >> "$R5/signals"' TERM
if (: >&8) 2>/dev/null; then echo open > "$R5/fd8"; fi
[ -f "$R5/selfkill" ] && kill -KILL \$\$
if [ -f "$R5/hang" ]; then i=0; while [ \$i -lt 30 ]; do sleep 1; i=\$((i + 1)); done; fi
exit \$(cat "$R5/rc" 2>/dev/null || echo 0)
EOF
mkdir -p "$R5/bin"
# pgrep -x pacman: a pacman runs only while R5/pacman-runs exists (no other test's pacman is seen)
printf '#!/bin/sh\n[ -e "%s/pacman-runs" ]\n' "$R5" > "$R5/bin/pgrep"
chmod +x "$R5/omarchy-update" "$R5/pacman" "$R5/bin/pgrep"
RR() { env PATH="$R5/bin:$PATH" OMK_UPDATE_TEST_ROOT="$T" OMK_UPDATE_TEST_ROOT_RUN=1 OMK_UPDATE_PACMAN_CMD="$R5/pacman" \
  OMK_UPDATE_OMARCHY_CMD="$R5/omarchy-update" OMK_UPDATE_NOTIFY_LOG="$R5/notify.log" HOME="$H5" \
  OMK_PLANTED=from-the-caller bash "$UPD_BIN" "$@"; }
rr_reset() { rm -f "$R5/pacman.log" "$R5/pacman.env" "$R5/during" "$R5/omarchy.log" "$R5/hook.log" "$R5/notify.log" "$R5/rc" "$R5/hang" "$R5/deaf" "$R5/fd8" \
  "$R5/lock" "$R5/signals" "$R5/selfkill" "$R5/pacman-runs" "$T/var/lib/pacman/db.lck" "$R5/upgrades" "$R5/nolog" "$R5/relock"; }
# an older run's lines stay in pacman's log: only the lines of this run count
mkdir -p "$T/var/log"; echo "[2026-12-30T10:00:00-0500] [ALPM] upgraded older (1-1 -> 1-2)" >> "$T/var/log/pacman.log"
rr_reset; echo 2 > "$R5/upgrades"
out=$(RR update --system --yes 2>&1 </dev/null); rc=$?
eq "as root, --system --yes exits 0" "$rc" 0
eq "as root, the package transaction runs once, as Omarchy's update runs it" "$(cat "$R5/pacman.log" 2>/dev/null)" "pacman -Syu --noconfirm --overwrite /usr/share/omarchy/*"
eq "as root, omarchy update does not run" "$(cat "$R5/omarchy.log" 2>/dev/null)" ""
eq "as root, a post-update hook omk planted in his home is not run" "$(cat "$R5/hook.log" 2>/dev/null)" ""
eq "pacman gets an environment of its own, nothing of the caller's (env -i)" "$(cut -d= -f1 "$R5/pacman.env" 2>/dev/null | tr '\n' ' ')" "HOME LC_ALL OMARCHY_UPDATE_PACMAN PATH "
infile "pacman runs past Omarchy's update guard" "OMARCHY_UPDATE_PACMAN=1" "$R5/pacman.env"
infile "pacman's home is root's" "HOME=/root" "$R5/pacman.env"
# review bootcheck9 (F3 survived): the caller's PATH never reaches pacman
infile "pacman's PATH is the fixed one, not the caller's" "PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" "$R5/pacman.env"
eq "no sudo rule while it runs: the ones a killed earlier run left are gone first" "$(cat "$R5/during" 2>/dev/null)" "10-omarkable 20-omarkable-firstrun "
eq "no sudo rule after it" "$(cd "$T/etc/sudoers.d" && ls -A | tr '\n' ' ')" "10-omarkable 20-omarkable-firstrun "
eq "the sudo dir a killed earlier run left in /run is gone" "$(ls -A "$T/run" | grep -c '^omarkable-update-sudo')" 0
has "it says Omarchy's own steps run at his next Update, with his PIN" "$out" "run as you, with your PIN, the next time you choose Omarchy menu > Update > Omarchy"
infile "a notice on the desktop says so" "Omarchy's update is not finished | The system packages were updated (2 changed)." "$R5/notify.log"
has "it says how many packages pacman changed (this run's log lines only)" "$out" "The system packages are updated (2 changed"
infile "the history names the root run" "system packages: pacman -Syu as root exit 0 (Omarchy's own steps wait for its next update)" "$UPD/history.log"
eq "the updater writes no sudo rule at all" "$(grep -cE 'NOPASSWD|visudo' "$UPD_BIN")" 0
# smoke12 S2: the words follow what pacman did: its "there is nothing to do" changed nothing, so nothing
# says the packages were updated
rr_reset
out=$(RR update --system --yes 2>&1 </dev/null); rc=$?
eq "nothing to do: exits 0" "$rc" 0
has "nothing to do: it says the packages were already current" "$out" "The system packages were already current"
case $out in *"packages are updated"*) bad "nothing to do: it never says the packages are updated" "$out" ;; *) ok "nothing to do: it never says the packages are updated" ;; esac
infile "nothing to do: the notice says they were already current" "Omarchy's update is not finished | The system packages were already current" "$R5/notify.log"
if grep -q "were updated" "$R5/notify.log" 2>/dev/null; then bad "nothing to do: the notice never says updated" "$(cat "$R5/notify.log")"; else ok "nothing to do: the notice never says updated"; fi
rr_reset; : > "$R5/nolog"; mv "$T/var/log/pacman.log" "$W/pacman.log.kept"
out=$(RR update --system --yes 2>&1 </dev/null); rc=$?
has "no pacman log to read: it says the transaction finished, no count" "$out" "The package transaction finished (pacman exit 0"
case $out in *"packages are updated"* | *"already current"*) bad "no pacman log: it claims no result it cannot read" "$out" ;; *) ok "no pacman log: it claims no result it cannot read" ;; esac
mv "$W/pacman.log.kept" "$T/var/log/pacman.log"
rr_reset
out=$(RR update --system --refresh --yes 2>&1 </dev/null); rc=$?
eq "as root, --refresh is one transaction to the channel's versions, and no omarchy update" \
  "$rc:$(cat "$R5/pacman.log" 2>/dev/null):$(cat "$R5/omarchy.log" "$R5/hook.log" 2>/dev/null)" "0:pacman -Syyuu --noconfirm --overwrite /usr/share/omarchy/*:"
rr_reset
out=$(RR update --system 2>&1 </dev/null); rc=$?
eq "as root without --yes, pacman asks itself (no --noconfirm)" "$(cat "$R5/pacman.log" 2>/dev/null)" "pacman -Syu --overwrite /usr/share/omarchy/*"
rr_reset; echo 1 > "$R5/rc"
out=$(RR update --system --yes 2>&1 </dev/null); rc=$?
eq "as root, a failed transaction exits 1" "$rc" 1
has "it says pacman failed and where its log is" "$out" "pacman -Syu failed (exit 1); pacman's log is /var/log/pacman.log"
[ -e "$R5/notify.log" ] && bad "a failed run leaves no 'not finished' notice of its own (the runner shows the failure)" "$(cat "$R5/notify.log")" || ok "a failed run leaves no 'not finished' notice of its own (the runner shows the failure)"
eval "$(sed -n '/^sr_limit_text()/,/^}/p' "$UPD_BIN")"
eq "the limit in words: minutes" "$(sr_limit_text 7200)" "120 minutes"
eq "the limit in words: seconds under two minutes" "$(sr_limit_text 90)" "90 seconds"
if command -v timeout >/dev/null 2>&1; then
  rr_reset; : > "$R5/hang"; t0=$(date +%s)
  out=$(OMK_UPDATE_SYSTEM_TIMEOUT=2 RR update --system --yes 2>&1 </dev/null); rc=$?; t1=$(date +%s)
  eq "a root run has a hard time limit (exit 1)" "$rc" 1
  has "it says the run was stopped after the limit" "$out" "the package update (pacman -Syu) was stopped after 2 seconds (the limit for a run root starts)"
  [ $((t1 - t0)) -lt 10 ] && ok "the limit ended it ($((t1 - t0)) s)" || bad "the limit ended it" "$((t1 - t0)) s"
  # review bootcheck9 M2: the limit stops pacman with INT, its own clean stop, so its lock goes with it
  rr_reset; : > "$R5/hang"; : > "$R5/lock"
  out=$(OMK_UPDATE_SYSTEM_TIMEOUT=2 RR update --system --yes 2>&1 </dev/null); rc=$?
  eq "at the limit pacman gets INT (its clean stop), not TERM" "$(cat "$R5/signals" 2>/dev/null | tr '\n' ' ')" "INT "
  [ ! -e "$T/var/lib/pacman/db.lck" ] && ok "pacman's lock is gone after the stop" || bad "pacman's lock is gone after the stop" "db.lck left"
  has "the message says the limit stopped it" "$out" "was stopped after 2 seconds (the limit for a run root starts)"
  case $out in *"db.lck"*) bad "a clean stop says nothing of a lock" "$out" ;; *) ok "a clean stop says nothing of a lock" ;; esac
  # review bootcheck10 L1: after INT pacman's own lock is gone, so a db.lck there now is another pacman's
  # (R5/relock: one made in that moment, after ours stopped): it is never removed, and nothing is said of it
  rr_reset; : > "$R5/hang"; : > "$R5/lock"; : > "$R5/relock"
  out=$(OMK_UPDATE_SYSTEM_TIMEOUT=2 RR update --system --yes 2>&1 </dev/null); rc=$?
  [ -e "$T/var/lib/pacman/db.lck" ] && ok "after a clean stop a lock made since (another pacman's) stays" || bad "after a clean stop a lock made since (another pacman's) stays" "$out"
  case $out in *"db.lck"*) bad "and the message says nothing of it" "$out" ;; *) ok "and the message says nothing of it" ;; esac
  rr_reset; : > "$R5/hang"; : > "$R5/deaf"; : > "$R5/lock"; t0=$(date +%s)
  out=$(OMK_UPDATE_SYSTEM_TIMEOUT=2 OMK_UPDATE_SYSTEM_KILL_AFTER=1 RR update --system --yes 2>&1 </dev/null); rc=$?; t1=$(date +%s)
  eq "a killed run exits 1, like a stopped one" "$rc" 1
  eq "a pacman that goes on after INT gets no TERM: KILL is the last resort" "$(cat "$R5/signals" 2>/dev/null | tr '\n' ' ')" "INT "
  has "a transaction deaf to INT is killed, and the message still says the limit stopped it" "$out" "was stopped after 2 seconds (the limit for a run root starts)"
  [ $((t1 - t0)) -lt 10 ] && ok "the kill ended it ($((t1 - t0)) s)" || bad "the kill ended it" "$((t1 - t0)) s"
  [ ! -e "$T/var/lib/pacman/db.lck" ] && ok "the lock the killed pacman left is removed (no pacman runs)" || bad "the lock the killed pacman left is removed (no pacman runs)" "db.lck left"
  has "the message says the lock was removed" "$out" "pacman's lock /var/lib/pacman/db.lck was left and no pacman runs, so it was removed"
  infile "the history says so too" "pacman's lock /var/lib/pacman/db.lck was left and no pacman runs, so it was removed" "$UPD/history.log"
  rr_reset; : > "$R5/hang"; : > "$R5/deaf"; : > "$R5/lock"
  : > "$R5/pacman-runs"
  out=$(OMK_UPDATE_SYSTEM_TIMEOUT=2 OMK_UPDATE_SYSTEM_KILL_AFTER=1 RR update --system --yes 2>&1 </dev/null); rc=$?
  [ -e "$T/var/lib/pacman/db.lck" ] && ok "with a pacman still running the lock stays" || bad "with a pacman still running the lock stays" "$out"
  has "and the message says so" "$out" "pacman's lock /var/lib/pacman/db.lck is still there: a pacman still runs"
  # review bootcheck9 (F12 survived): an exit 137 before the limit is a failure, not the limit
  rr_reset; : > "$R5/selfkill"
  out=$(OMK_UPDATE_SYSTEM_TIMEOUT=60 RR update --system --yes 2>&1 </dev/null); rc=$?
  eq "a pacman killed before the limit exits 1" "$rc" 1
  has "and says it failed (exit 137), not that the limit stopped it" "$out" "pacman -Syu failed (exit 137)"
else ok "no timeout command here: the time limit checks are skipped"; fi
rr_reset
# review bootcheck8 L5: one root-started run at a time. A second one waits briefly, then stops with exit 3
# and a clear message, and runs no pacman; pacman itself never holds the lock.
out=$(RR update --system --yes 2>&1 </dev/null); rc=$?
[ "$rc" = 0 ] && [ -s "$R5/pacman.log" ] && [ ! -e "$R5/fd8" ] && ok "pacman does not hold the system run's lock (fd 8)" || bad "pacman does not hold the system run's lock (fd 8)" "rc=$rc $(cat "$R5/fd8" 2>/dev/null)"
rr_reset
if command -v flock >/dev/null 2>&1; then
  (flock "$UPD/system-lock/lock" sleep 4) & lp=$!; sleep 1; t0=$(date +%s)
  out=$(OMK_UPDATE_SYSTEM_LOCK_WAIT=1 RR update --system --yes 2>&1 </dev/null); rc=$?; t1=$(date +%s)
  wait "$lp"
else
  mkdir -p "$UPD/system-lock/run.d"; t0=$(date +%s)
  out=$(OMK_UPDATE_SYSTEM_LOCK_WAIT=1 RR update --system --yes 2>&1 </dev/null); rc=$?; t1=$(date +%s)
  rmdir "$UPD/system-lock/run.d"
fi
eq "a second root-started system run while one runs exits 3 and runs no pacman" "$rc:$(cat "$R5/pacman.log" 2>/dev/null)" "3:"
has "it says another root-started system update runs" "$out" "another system update that root started is running (lock $UPD/system-lock/lock"
[ $((t1 - t0)) -lt 4 ] && ok "it gave up after its short wait ($((t1 - t0)) s)" || bad "it gave up after its short wait" "$((t1 - t0)) s"
if command -v flock >/dev/null 2>&1; then
  rr_reset; (flock "$UPD/system-lock/lock" sleep 2) & lp=$!; sleep 1
  out=$(OMK_UPDATE_SYSTEM_LOCK_WAIT=10 RR update --system --yes 2>&1 </dev/null); rc=$?; wait "$lp"
  eq "a second run that starts while the first ends waits for it, then runs" "$rc:$(cat "$R5/pacman.log" 2>/dev/null)" "0:pacman -Syu --noconfirm --overwrite /usr/share/omarchy/*"
fi
# review bootcheck9 L-R1: the lock is in a directory only root enters; a process of omk's holding a lock
# file where the old one was (0644 in a 0755 directory) keeps no root-started run out
rr_reset
eq "the system run's lock directory is root's only (0700)" "$(ls -ld "$UPD/system-lock" 2>/dev/null | cut -c1-10)" "drwx------"
# review bootcheck10 L2 (U5 survived): a system-lock that is a link stops the root run (exit 3) before anything
# is changed through it: the link's target keeps its mode
rr_reset; mkdir -p "$R5/elsewhere"; chmod 0755 "$R5/elsewhere"; mv "$UPD/system-lock" "$R5/lockdir.saved"
ln -s "$R5/elsewhere" "$UPD/system-lock"
out=$(RR update --system --yes 2>&1 </dev/null); rc=$?
eq "a system-lock that is a link stops the root run (exit 3) and runs no pacman" "$rc:$(cat "$R5/pacman.log" 2>/dev/null)" "3:"
has "it says the lock directory is not root's own" "$out" "system-lock is not a directory of root's own; the system update did not start"
eq "nothing is changed through the link: its target keeps 0755" "$(ls -ld "$R5/elsewhere" | cut -c1-10)" "drwxr-xr-x"
rm -f "$UPD/system-lock"; mv "$R5/lockdir.saved" "$UPD/system-lock"
if command -v flock >/dev/null 2>&1; then
  : > "$UPD/system.lock"; (flock "$UPD/system.lock" sleep 4) & lp=$!; sleep 1
  out=$(OMK_UPDATE_SYSTEM_LOCK_WAIT=1 RR update --system --yes 2>&1 </dev/null); rc=$?
  wait "$lp"
  eq "a lock held on the old lock file (anyone could open it) keeps no root run out" "$rc:$(cat "$R5/pacman.log" 2>/dev/null)" "0:pacman -Syu --noconfirm --overwrite /usr/share/omarchy/*"
fi
eq "the desktop notice (run as omk) gets no fd 8, the lock's" "$(grep -c 'notify-send -a omarkable .*8>&-' "$UPD_BIN")" 1
# review bootcheck9 (F9 survived): the notice runs as the desktop's user through setpriv, never as root. The
# real path, with a fake setpriv, timeout and notify-send and the user's bus socket in the test root (through a
# short link: a socket path is at most 104 bytes on macOS); the caller's user stands for omk.
rr_reset; NB=$R5/nbin; mkdir -p "$NB"
printf '#!/bin/sh\necho "$*" >> "%s/setpriv.log"\n' "$R5" > "$NB/setpriv"
# a timeout that notes its call and runs the command with no limit (the root run's own pacman limit included)
printf '#!/bin/sh\necho "$*" >> "%s/timeout.log"\nwhile :; do case $1 in -s|-k) shift 2 ;; --foreground) shift ;; *) break ;; esac; done\nshift\nexec "$@"\n' "$R5" > "$NB/timeout"
printf '#!/bin/sh\necho "as $(id -u): $*" >> "%s/notify-send.log"\n' "$R5" > "$NB/notify-send"
chmod +x "$NB/setpriv" "$NB/timeout" "$NB/notify-send"
nu=$(id -un); nuid=$(id -u); ngid=$(id -g); NS=$(mktemp -d /tmp/omk-nb.XXXXXX)
mkdir -p "$T/run/user"; rm -rf "$T/run/user/$nuid"
out=$(PATH="$NB:$PATH" SUDO_USER=$nu RR update --system --yes 2>&1 </dev/null); rc=$?
eq "without his session's bus there is no notice to show (exit 0, no setpriv)" "$rc:$(cat "$R5/setpriv.log" 2>/dev/null)" "0:"
if python3 -c 'import socket, sys; socket.socket(socket.AF_UNIX, socket.SOCK_STREAM).bind(sys.argv[1])' "$NS/bus" 2>/dev/null; then
  ln -s "$NS" "$T/run/user/$nuid"
  rr_reset; rm -f "$R5/setpriv.log" "$R5/timeout.log" "$R5/notify-send.log"
  out=$(PATH="$NB:$PATH" SUDO_USER=$nu RR update --system --yes 2>&1 </dev/null); rc=$?
  eq "with his bus, the root run still exits 0" "$rc" 0
  eq "the notice runs as the desktop's user through setpriv, with nothing of root's (env -i)" "$(cat "$R5/setpriv.log" 2>/dev/null)" \
    "--reuid=$nuid --regid=$ngid --init-groups -- env -i HOME=/home/$nu PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin XDG_RUNTIME_DIR=/run/user/$nuid DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$nuid/bus notify-send -a omarkable Omarchy's update is not finished The system packages were already current; nothing was updated. Omarchy's own steps (migrations, hooks) run when you choose Omarchy menu > Update > Omarchy."
  eq "the notice has a time limit of its own (30 s)" "$(grep setpriv "$R5/timeout.log" 2>/dev/null | cut -d' ' -f1-2)" "30 setpriv"
  eq "notify-send is never run by root's run itself" "$(cat "$R5/notify-send.log" 2>/dev/null)" ""
  rm -f "$T/run/user/$nuid"
else
  bad "a unix socket for the fake bus" "python3 could not bind $NS/bus"
fi
rm -rf "$NS" "$NB" "$R5/setpriv.log" "$R5/timeout.log" "$R5/notify-send.log"
rr_reset
# omk's own run (the menu, omarkable update --system as omk) is as before: omarchy update, his hooks, no pacman of ours
out=$(env OMK_UPDATE_TEST_ROOT="$T" OMK_UPDATE_PACMAN_CMD="$R5/pacman" OMK_UPDATE_OMARCHY_CMD="$R5/omarchy-update" HOME="$H5" bash "$UPD_BIN" update --system --yes 2>&1 </dev/null); rc=$?
eq "omk's own run is omarchy update as before, his hooks included, no pacman of ours" \
  "$rc:$(cat "$R5/omarchy.log" 2>/dev/null):$(cat "$R5/hook.log" 2>/dev/null):$(cat "$R5/pacman.log" 2>/dev/null)" "0:omarchy-update [-y]:planted-ran:"
rr_reset
# At every start, systemd-tmpfiles removes what a killed 6df429a run left (its rule and its sudo dir)
TF=$REPO/full/overlay/etc/tmpfiles.d/omarkable-update.conf
infile "at start, a leftover run-only sudo rule is removed" "r /etc/sudoers.d/30-omarkable-update-run-*" "$TF"
infile "at start, its dotted temporary file too" "r /etc/sudoers.d/.30-omarkable-update-run-*.tmp" "$TF"
infile "at start, a leftover sudo dir in /run is removed" "R /run/omarkable-update-sudo.*" "$TF"
if command -v systemd-tmpfiles >/dev/null 2>&1; then
  X=$W/tmpfiles-root; mkdir -p "$X/etc/tmpfiles.d" "$X/etc/sudoers.d" "$X/run/omarkable-update-sudo.Zz9"
  cp "$TF" "$X/etc/tmpfiles.d/"
  : > "$X/etc/sudoers.d/10-omarkable"; : > "$X/etc/sudoers.d/30-omarkable-update-run-61234"; : > "$X/etc/sudoers.d/.30-omarkable-update-run-61235.tmp"
  : > "$X/run/omarkable-update-sudo.Zz9/sudo"; : > "$X/run/keep"
  systemd-tmpfiles --root="$X" --remove > "$W/tmpfiles.out" 2>&1
  eq "systemd-tmpfiles --remove clears them and keeps the rest" "$(cd "$X/etc/sudoers.d" && ls -A | tr '\n' ' ')|$(ls -A "$X/run" | tr '\n' ' ')" "10-omarkable |keep "
else ok "no systemd-tmpfiles here: the start-time removal is checked by its lines only"; fi
: > "$W/pacman.log"
infile "the omarkable command runs --system as the caller (omarchy update asks sudo itself)" '[ "${1:-}" = --system ] && exec bash "$upd" update "$@"' "$REPO/rootfs/bin/omarkable"

echo "--- the kernel step (full mode)"
mkdir -p "$T/usr/lib/omarkable/full" "$W/rel/vtest"
printf '#!/bin/sh\nexit 0\n' > "$T/usr/lib/omarkable/full/boot-ok" && chmod +x "$T/usr/lib/omarkable/full/boot-ok"
echo fit > "$W/rel/vtest/fitImage"; echo mods > "$W/rel/vtest/modules.tar.gz"
sha() { if command -v sha256sum >/dev/null; then sha256sum "$1" | cut -d' ' -f1; else shasum -a 256 "$1" | cut -d' ' -f1; fi; }
FS=$(sha "$W/rel/vtest/fitImage"); MS=$(sha "$W/rel/vtest/modules.tar.gz")
printf 'OMK_KERNEL_REPO=x/y\nOMK_KERNEL_TAG=vtest\nOMK_KERNEL_FITIMAGE=fitImage\nOMK_KERNEL_FITIMAGE_SHA256=%s\nOMK_KERNEL_FITIMAGE_BYTES=4\nOMK_KERNEL_MODULES=modules.tar.gz\nOMK_KERNEL_MODULES_SHA256=%s\nOMK_KERNEL_MODULES_BYTES=5\n' "$FS" "$MS" > "$T/usr/lib/omarkable/full/kernel-pin.env"
printf 'kernel=omarkable\nfitimage_sha256=%s\n' "$(printf '%064d' 0)" > "$T/usr/lib/omarkable/full/kernel.env"
cat > "$W/fake-kernel" <<FK
#!/bin/sh
echo "\$*" >> "$W/kernel.log"
case "\$*" in *--execute*) echo executed ;; *) echo "plan: kernel omarkable vtest"; echo "PLAN_ID=abc123" ;; esac
FK
chmod +x "$W/fake-kernel"
K() { OMK_UPDATE_KERNEL_CMD="$W/fake-kernel" OMK_UPDATE_KERNEL_URL="file://$W/rel" U "$@"; }
has "status shows the kernel waiting" "$(U status)" "kernel:      pending omarkable vtest"
out=$(printf 'nope\n' | K update --kernel 2>&1); rc=$?
eq "--kernel answered wrong exits 0" "$rc" 0
has "--kernel shows the plan" "$out" "PLAN_ID=abc123"
has "--kernel asks for the typed phrase" "$out" "Type KERNEL root_b"
grep -q -- --execute "$W/kernel.log" && bad "a wrong phrase changes no kernel" || ok "a wrong phrase changes no kernel"
eq "--kernel fetched and checked the pinned files" "$(sha "$T/var/lib/omarkable/kernel/vtest/fitImage")" "$FS"
out=$(printf 'KERNEL root_b\n' | K update --kernel 2>&1); rc=$?
eq "--kernel with the phrase runs the kernel choice" "$(tail -n 1 "$W/kernel.log")" "set omarkable --execute --plan-id abc123 --confirm KERNEL root_b"
rm -rf "$T/var/lib/omarkable/kernel/vtest"
sed -i.bak "s/^OMK_KERNEL_FITIMAGE_SHA256=.*/OMK_KERNEL_FITIMAGE_SHA256=$(printf '%064d' 1)/" "$T/usr/lib/omarkable/full/kernel-pin.env"
out=$(printf 'KERNEL root_b\n' | K update --kernel 2>&1); rc=$?
eq "a kernel file that does not match the pin is refused (exit 3)" "$rc" 3
[ -e "$T/var/lib/omarkable/kernel/vtest/fitImage" ] && bad "the mismatched file is not kept" || ok "the mismatched file is not kept"
mv "$T/usr/lib/omarkable/full/kernel-pin.env.bak" "$T/usr/lib/omarkable/full/kernel-pin.env"
# A full-mode update keeps the overlay files it replaces and offers the kernel step.
mkdir -p "$T/usr/bin" && echo old-kernel-tool > "$T/usr/bin/omarkable-kernel"
echo k > "$SRC/rootfs/config/omk-k" && g add -A && g commit -q -m "Full: a change" && pushall main
out=$(U update --yes 2>&1 </dev/null); rc=$?
eq "a full-mode update exits 0" "$rc" 0
eq "the rollback keeps the overlay file it replaces" "$(cat "$UPD/rollback/full/overlay/usr/bin/omarkable-kernel" 2>/dev/null)" "old-kernel-tool"
infile "the rollback lists overlay files that were not there" "usr/bin/omarkable-storage" "$UPD/rollback/added-overlay"
has "a waiting kernel is offered as its own step" "$out" "omarkable update --kernel"

echo "--- the panel bridge in full mode: updated, kept for a rollback, the desktop restarted"
BR=usr/lib/omarkable/bin/omarkable-panel
mkdir -p "$T/usr/lib/omarkable/bin" && printf 'bridge-old\n' > "$T/$BR" && chmod 0755 "$T/$BR"
mkdir -p "$SRC/bridge/dist/aarch64" && printf 'bridge-new\n' > "$SRC/bridge/dist/aarch64/omarkable-panel"
chmod 0755 "$SRC/bridge/dist/aarch64/omarkable-panel"
g add -A && g commit -q -m "Bridge: a new panel bridge" && pushall main
: > "$W/apply.log"
out=$(OMK_FAKE_BRIDGE=1 U update --yes 2>&1 </dev/null); rc=$?
eq "a full-mode update with a new bridge exits 0" "$rc" 0
eq "the update installs the new bridge" "$(cat "$T/$BR" 2>/dev/null)" "bridge-new"
eq "the rollback keeps the bridge it replaces" "$(cat "$UPD/rollback/full/overlay/$BR" 2>/dev/null)" "bridge-old"
has "a new bridge restarts the desktop" "$out" "restart: session"
eq "the desktop restarts once, as the last step" "$(grep -c '^_restart' "$W/apply.log")" 1
has "the restart comes after the new version is recorded" "$(cat "$W/apply.log")" "state at restart: INSTALLED=$(ver)"
: > "$W/apply.log"
out=$(OMK_FAKE_BRIDGE=1 U update --rollback --yes 2>&1 </dev/null); rc=$?
eq "a rollback over a new bridge exits 0" "$rc" 0
eq "the rollback brings the previous bridge back" "$(cat "$T/$BR" 2>/dev/null)" "bridge-old"
has "the rollback restarts the desktop for the bridge (the old applier does not ask)" "$(grep '^_restart' "$W/apply.log")" "_restart session"
eq "the next rollback keeps the new bridge" "$(cat "$UPD/rollback/full/overlay/$BR" 2>/dev/null)" "bridge-new"
out=$(OMK_FAKE_BRIDGE=1 U update --rollback --yes 2>&1 </dev/null); rc=$?
eq "rolling back again returns to the new bridge" "$(cat "$T/$BR" 2>/dev/null)" "bridge-new"
echo b2 > "$SRC/rootfs/config/omk-bridge-same" && g add -A && g commit -q -m "Bridge: the same bridge" && pushall main
: > "$W/apply.log"
out=$(OMK_FAKE_BRIDGE=1 U update --yes 2>&1 </dev/null); rc=$?
eq "an update with the same bridge exits 0" "$rc" 0
has "the same bridge restarts nothing" "$out" "restart: none"
eq "the same bridge: no restart step at all" "$(grep -c '^_restart' "$W/apply.log")" 0
rm -rf "$T/usr/lib/omarkable/bin"
rm -rf "$T/usr/lib/omarkable/full" "$T/usr/bin"

echo "--- status --json, the TUI, the automatic check"
U status --json > "$W/status.json"
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["channel"]=="main" and d["auto"] is True and d["installed"].startswith("v"), d' "$W/status.json" \
  && ok "status --json is JSON with the version, channel and automatic check (on by default)" || bad "status --json is JSON" "$(cat "$W/status.json")"
echo x > "$SRC/rootfs/config/omk-tui" && g add -A && g commit -q -m "TUI: a change" && pushall main
VT=$(ver)
out=$(printf 'Check for updates\n\nClose\n' | U tui 2>&1); rc=$?
eq "the TUI closes with exit 0" "$rc" 0
has "the TUI shows its title" "$out" "omarkable updates"
has "the TUI shows the installed version" "$out" "Installed    "
has "the TUI shows the channel" "$out" "Channel      main"
has "the TUI offers a check" "$out" "Check for updates"
has "the TUI offers Omarchy's update of the system packages" "$out" "Update Omarchy and system packages"
has "the TUI offers a channel switch" "$out" "Switch channel"
has "the TUI offers the rollback" "$out" "Roll back to"
has "the TUI offers the automatic check (on by default: it offers Off)" "$out" "Automatic check: turn off"
has "the TUI's check found the update" "$out" "update available:"
has "after the check the TUI offers the update by number" "$out" "Update now to $(short "$VT")"
has "the TUI names the installed build by number" "$out" "Installed    omarkable "
hasnt "the TUI's Installed line has no hash" "$out" "Installed    v"
has "the TUI's Details line keeps the whole installed version" "$out" "Details      $(sed -n 's/^INSTALLED=//p' "$UPD/state.env" | head -n 1)"
has "the TUI names the rollback by number" "$out" "Roll back to $(short "$(sed -n 's/^VERSION=//p' "$UPD/rollback/meta.env")")"
out=$(printf 'Update now\n\nClose\n' | U tui 2>&1)
eq "Update now in the TUI installs it" "$(cat "$S/VERSION")" "$VT"
U auto-check on >/dev/null
infile "the automatic check is a setting" "OMK_UPDATE_AUTO=1" "$UPD/settings.env"
echo y > "$SRC/rootfs/config/omk-auto" && g add -A && g commit -q -m "Auto: a change" && pushall main
VA=$(ver)
printf 'LAST_CHECK_EPOCH=1\n' >> "$UPD/state.env"
rm -f "$W/run/omarkable-update-bar.started"
U bar >/dev/null 2>&1
i=0; while [ "$i" -lt 30 ] && ! grep -q "AVAILABLE=$VA" "$UPD/state.env"; do sleep 1; i=$((i + 1)); done
infile "the bar starts a check that is a day old" "AVAILABLE=$VA" "$UPD/state.env"
eq "the automatic check only checks" "$(cat "$S/VERSION")" "$VT"
U auto-check off >/dev/null
infile "the automatic check turns off" "OMK_UPDATE_AUTO=0" "$UPD/settings.env"
# The owner (2026-12-27): the daily check is on by default, on new installs and on installs that never
# chose; an explicit Off stays off. Offline it fails silently (nothing printed, no notification, one
# history line while it keeps failing), and only a newer build ever shows the bar's notice.
eq "an explicit Off is kept" "$(U auto-check status)" off
sed -i.bak '/^LAST_CHECK_EPOCH=/d' "$UPD/state.env"; printf 'LAST_CHECK_EPOCH=1\n' >> "$UPD/state.env"
rm -f "$W/run/omarkable-update-bar.started"
U bar >/dev/null 2>&1; sleep 2
eq "with Off the bar starts no check" "$(sed -n 's/^LAST_CHECK_EPOCH=//p' "$UPD/state.env" | tail -n 1)" 1
sed -i.bak '/^OMK_UPDATE_AUTO=/d' "$UPD/settings.env"
eq "an install that never chose has the daily check on" "$(U auto-check status)" on
mkdir -p "$W/notes"
for n in notify-send omarchy-notification-send; do printf '#!/bin/sh\necho "%s $*" >> "%s"\n' "$n" "$W/notes/log" > "$W/notes/$n"; chmod +x "$W/notes/$n"; done
: > "$UPD/history.log"
for i in 1 2 3; do
  out=$(PATH="$W/notes:$PATH" env OMK_UPDATE_TEST_ROOT="$T" OMK_UPDATE_URL="http://127.0.0.1:9/none.git" bash "$UPD_BIN" check --quiet --auto 2>&1); rc=$?
done
eq "offline: the automatic check exits 2" "$rc" 2
eq "offline: the automatic check prints nothing" "$out" ""
infile "offline: the state says so" "LAST_CHECK_RESULT=offline" "$UPD/state.env"
eq "offline: three failed checks write one history line" "$(grep -c 'automatic check: offline' "$UPD/history.log")" 1
eq "offline: no notification" "$(cat "$W/notes/log" 2>/dev/null)" ""
PATH="$W/notes:$PATH" env OMK_UPDATE_TEST_ROOT="$T" OMK_UPDATE_URL="http://127.0.0.1:9/none.git" XDG_RUNTIME_DIR="$W/run" bash "$UPD_BIN" bar >/dev/null 2>&1
eq "the bar sends no notification either" "$(cat "$W/notes/log" 2>/dev/null)" ""
inst_now=$(cat "$S/VERSION")
printf 'LAST_CHECK_RESULT=available\nAVAILABLE=v1.0.1-abcdef0\nLAST_CHECK_EPOCH=%s\n' "$(date +%s)" >> "$UPD/state.env"
eq "the bar never offers an older build (a downgrade) as an update" "$(U bar 2>&1)" ""
printf 'AVAILABLE=v9.9.99999-abcdef0\n' >> "$UPD/state.env"
eq "the bar shows one quiet notice for a newer build" "$(U bar 2>&1 | wc -l | tr -d ' ')" 1
has "the notice is the update glyph" "$(U bar 2>&1)" "update"
eq "the notice installs nothing" "$(cat "$S/VERSION")" "$inst_now"
printf 'LAST_CHECK_RESULT=current\nAVAILABLE=\n' >> "$UPD/state.env"
rm -f "$UPD/settings.env.bak" "$UPD/state.env.bak"

echo "--- the omarkable commands"
out=$(OMK_UPDATE_TEST_ROOT="$T" OMK_UPDATE_URL="file://$O" OMK_UPDATE_APPLY="$W/fake-apply" OMK_FAKE_LOG="$W/apply.log" bash "$REPO/rootfs/bin/omarkable" --update --dry-run --yes 2>&1 </dev/null); rc=$?
eq "omarkable --update runs the updater" "$rc" 0
has "omarkable --update passes the options on" "$out" "Dry run"
out=$(OMK_UPDATE_TEST_ROOT="$T" OMK_UPDATE_URL="file://$O" OMK_UPDATE_APPLY="$W/fake-apply" OMK_FAKE_LOG="$W/apply.log" bash "$REPO/rootfs/bin/omarkable" update --dry-run --yes 2>&1 </dev/null)
has "omarkable update runs the updater" "$out" "Dry run"
# The light-mode launcher (stock side): a fake chroot tool and a root-looking id.
LH=$W/lh/omarkable; mkdir -p "$LH/root/usr/local/share/omarkable" "$LH/state" "$W/lfakes"
echo yes > "$LH/state/installed"
printf '#!/bin/sh\n[ "$1" = -u ] && { echo 0; exit 0; }\nexec /usr/bin/id "$@"\n' > "$W/lfakes/id"
printf '#!/bin/sh\necho inactive; exit 3\n' > "$W/lfakes/systemctl"
cat > "$W/lfakes/chroot-tool" <<CT
#!/bin/sh
echo "\$*" > "$W/chroot.args"
echo "restart: session"
exit \${FAKE_RC:-0}
CT
chmod +x "$W/lfakes/id" "$W/lfakes/systemctl" "$W/lfakes/chroot-tool"
echo payload > "$W/stock-side.tar.gz"
out=$(PATH="$W/lfakes:$PATH" OMK_HOME=$LH OMK_CHROOT_TOOL="$W/lfakes/chroot-tool" sh "$REPO/device/bin/omarkable" update --from "$W/stock-side.tar.gz" --yes 2>&1); rc=$?
eq "the launcher's update exits with the updater's status" "$rc" 0
eq "the launcher runs the root's updater with the root's path" "$(cat "$W/chroot.args")" "run /usr/local/bin/omarkable-update update --from /var/lib/omarkable/update/incoming/stock-side.tar.gz --yes"
eq "the launcher copies a stock-side payload into the root" "$(cat "$LH/root/var/lib/omarkable/update/incoming/stock-side.tar.gz" 2>/dev/null)" "payload"
PATH="$W/lfakes:$PATH" OMK_HOME=$LH OMK_CHROOT_TOOL="$W/lfakes/chroot-tool" FAKE_RC=5 sh "$REPO/device/bin/omarkable" --update --yes >/dev/null 2>&1; rc=$?
eq "omarkable --update passes a failure on" "$rc" 5

echo "--- tools/push-update.sh: finding the tablet, remembering it"
PF=$W/pfakes; mkdir -p "$PF"
FR=$W/ptab   # the tablet's root (full mode)
rm -rf "$FR"; mkdir -p "$FR/usr/local/share/omarkable" "$FR/usr/lib/omarkable/full" "$FR/sys/devices/soc0"
cp -R "$W/st0/share/." "$FR/usr/local/share/omarkable/"; echo "$V1" > "$FR/usr/local/share/omarkable/VERSION"
printf '#!/bin/sh\nexit 0\n' > "$FR/usr/lib/omarkable/full/boot-ok" && chmod +x "$FR/usr/lib/omarkable/full/boot-ok"
echo TESTSERIAL0001 > "$FR/sys/devices/soc0/serial_number"
TID=$(printf 'omarkable:%s' TESTSERIAL0001 | { command -v sha256sum >/dev/null && sha256sum || shasum -a 256; } | cut -c1-12)
TNAME=omarkable-$(printf '%s' "$TID" | tail -c 4)
cat > "$PF/ssh" <<'FS'
#!/usr/bin/env bash
# A fake tablet behind ssh: hosts in FAKE_UP answer; the tablet's key is pinned under FAKE_KEYALIAS.
alias="" dest=""
while [ $# -gt 0 ]; do
  case $1 in
    -o) case $2 in HostKeyAlias=*) alias=${2#HostKeyAlias=} ;; esac; shift 2 ;;
    -i | -F | -p | -l | -J) shift 2 ;;
    -*) shift ;;
    *) dest=$1; shift; break ;;
  esac
done
cmd="$*"; host=${dest#*@}
echo "host=$host alias=${alias:-none}" >> "$FAKE_LOG"
case " $FAKE_UP " in *" $host "*) ;; *) echo "ssh: connect to host $host port 22: Connection refused" >&2; exit 255 ;; esac
if [ -n "$alias" ] && [ "$alias" != "$FAKE_KEYALIAS" ]; then echo "Host key verification failed." >&2; exit 255; fi
case $cmd in
  'sh -s') env OMK_PROBE_ROOT="$FAKE_ROOT" PATH="$FAKE_DIR:$PATH" OMK_UPDATE_APPLY="$FAKE_APPLY" OMK_FAKE_LOG="$FAKE_ROOT.apply.log" sh -s ;;
  'mkdir -p '*) mkdir -p "$FAKE_ROOT${cmd#mkdir -p }" ;;
  *' update --from '*)
    set -- $cmd; shift 2
    args=(); while [ $# -gt 0 ]; do if [ "$1" = --from ]; then args+=(--from "$FAKE_ROOT$2"); shift 2; else args+=("$1"); shift; fi; done
    env OMK_UPDATE_TEST_ROOT="$FAKE_ROOT" OMK_UPDATE_APPLY="$FAKE_APPLY" OMK_FAKE_LOG="$FAKE_ROOT.apply.log" bash "$FAKE_UPDATER" update "${args[@]}" ;;
  *) echo "fake ssh: unexpected command: $cmd" >&2; exit 1 ;;
esac
FS
cat > "$PF/scp" <<'FC'
#!/usr/bin/env bash
src="" dst=""
while [ $# -gt 0 ]; do case $1 in -o | -i | -F | -P) shift 2 ;; -*) shift ;; *) if [ -z "$src" ]; then src=$1; else dst=$1; fi; shift ;; esac; done
host=${dst%%:*}; host=${host#*@}
case " $FAKE_UP " in *" $host "*) ;; *) exit 1 ;; esac
cp "$src" "$FAKE_ROOT${dst#*:}"
FC
printf '#!/bin/sh\n[ -n "$FAKE_WIFI" ] && echo "    inet $FAKE_WIFI/24 brd x scope global wlan0"\nexit 0\n' > "$PF/ip"
chmod +x "$PF/ssh" "$PF/scp" "$PF/ip"
ssh-keygen -q -t ed25519 -N '' -f "$W/tabkey" </dev/null
printf 'omarkable-full %s\n' "$(cut -d' ' -f1-2 "$W/tabkey.pub")" > "$W/known_hosts"
FP=$(ssh-keygen -lf "$W/tabkey.pub" | awk '{ print $2 }')
CONFF=$W/home/.config/omarkable/tablets.conf
P() { env PATH="$PF:$PATH" FAKE_LOG="$W/ssh.log" FAKE_ROOT="$FR" FAKE_DIR="$PF" FAKE_APPLY="$W/fake-apply" FAKE_UPDATER="$UPD_BIN" \
  FAKE_KEYALIAS="${FAKE_KEYALIAS:-omarkable-full}" FAKE_UP="$FAKE_UP" FAKE_WIFI="${FAKE_WIFI:-}" \
  OMK_KNOWN_HOSTS="$W/known_hosts" OMK_KEY="$W/tabkey" bash "$SRC/tools/push-update.sh" "$@"; }
VP=$(ver)
: > "$W/ssh.log"
out=$(FAKE_UP="10.11.99.1 wifi-addr.test" FAKE_WIFI=wifi-addr.test P --yes 2>&1); rc=$?
eq "push over USB exits 0" "$rc" 0
eq "USB is tried first" "$(head -n 1 "$W/ssh.log")" "host=10.11.99.1 alias=omarkable-full"
has "push shows the route" "$out" "Route:  USB (root@10.11.99.1)"
has "push shows the versions before and after" "$out" "Version: $V1 -> $VP"
eq "the tablet runs the pushed version" "$(cat "$FR/usr/local/share/omarkable/VERSION")" "$VP"
[ -f "$CONFF" ] && ok "the tablet is remembered in tablets.conf" || bad "the tablet is remembered in tablets.conf"
perm=$(stat -c %a "$CONFF" 2>/dev/null || stat -f %Lp "$CONFF")
eq "tablets.conf is mode 600" "$perm" 600
infile "tablets.conf names the tablet by a hash of its serial" "[$TNAME]" "$CONFF"
if grep -q TESTSERIAL "$CONFF"; then bad "tablets.conf never holds the serial number"; else ok "tablets.conf never holds the serial number"; fi
infile "tablets.conf keeps the Wi-Fi address" "wifi=wifi-addr.test" "$CONFF"
infile "tablets.conf keeps the mDNS name" "mdns=$TNAME.local" "$CONFF"
infile "tablets.conf keeps full mode's host key fingerprint" "hostkey_full=$FP" "$CONFF"
infile "tablets.conf keeps the version installed" "version=$VP" "$CONFF"
infile "tablets.conf keeps the route" "route=USB" "$CONFF"
has "a tablet without the updater gets the payload's own (first update)" "$out" "no updater on the tablet yet"
mkdir -p "$FR/usr/local/bin" && cp "$UPD_BIN" "$FR/usr/local/bin/omarkable-update"
echo w > "$SRC/rootfs/config/omk-wifi" && g add -A && g commit -q -m "Wi-Fi: a change"
VW=$(ver)
: > "$W/ssh.log"
out=$(FAKE_UP="wifi-addr.test" FAKE_WIFI=wifi-addr.test P --yes 2>&1); rc=$?
eq "push over the remembered Wi-Fi address exits 0" "$rc" 0
eq "USB is still tried first" "$(head -n 1 "$W/ssh.log")" "host=10.11.99.1 alias=omarkable-full"
has "then the remembered Wi-Fi address" "$out" "Route:  Wi-Fi (root@wifi-addr.test)"
grep -q 'host=wifi-addr.test alias=omarkable-full' "$W/ssh.log" && ok "the Wi-Fi route checks the identity pinned over the cable" || bad "the Wi-Fi route checks the identity pinned over the cable"
has "the versions before and after over Wi-Fi" "$out" "Version: $VP -> $VW"
has "a tablet with the updater uses its own" "$out" "the installed updater applies it"
infile "tablets.conf records the new version" "version=$VW" "$CONFF"
echo m > "$SRC/rootfs/config/omk-mdns" && g add -A && g commit -q -m "mDNS: a change"
VM=$(ver)
: > "$W/ssh.log"
out=$(FAKE_UP="$TNAME.local" FAKE_WIFI=wifi-new.test P --yes 2>&1); rc=$?
eq "push over mDNS exits 0" "$rc" 0
eq "mDNS comes after USB and the remembered address" "$(cut -d' ' -f1 "$W/ssh.log" | awk '!s[$0]++' | tr '\n' ' ')" "host=10.11.99.1 host=wifi-addr.test host=$TNAME.local "
has "the route says mDNS" "$out" "Route:  Wi-Fi (mDNS $TNAME.local)"
infile "a new Wi-Fi address is remembered" "wifi=wifi-new.test" "$CONFF"
out=$(FAKE_UP="" P --yes 2>&1); rc=$?
eq "no tablet answering: exit 3" "$rc" 3
has "it lists every route it tried, in order" "$out" "tried: 10.11.99.1 (USB), wifi-new.test (Wi-Fi, $TNAME), $TNAME.local (mDNS), omarkable.local (mDNS)"
cp "$CONFF" "$W/conf.before"
out=$(FAKE_UP="wifi-new.test" FAKE_KEYALIAS=another-device P --yes 2>&1); rc=$?
eq "a device with another identity at the remembered address is not used (exit 3)" "$rc" 3
cmp -s "$W/conf.before" "$CONFF" && ok "tablets.conf is unchanged then" || bad "tablets.conf is unchanged then"
: > "$W/ssh.log"
out=$(FAKE_UP="my-alias" P --host my-alias --dry-run 2>&1); rc=$?
eq "--host overrides the discovery" "$rc" 0
eq "--host tries only that destination" "$(cut -d' ' -f1 "$W/ssh.log" | sort -u)" "host=my-alias"
has "--host shows its route" "$out" "Route:  given (my-alias)"
out=$(FAKE_UP="wifi-new.test" P --address wifi-new.test --dry-run 2>&1)
has "--address shows a network address as the Wi-Fi route" "$out" "Route:  Wi-Fi (root@wifi-new.test)"
out=$(FAKE_UP="10.11.99.1" P --dry-run 2>&1)
has "a dry run says what it would do" "$out" "Dry run: would copy it to root@10.11.99.1:/var/lib/omarkable/update/incoming/"
eq "a dry run installs nothing" "$(cat "$FR/usr/local/share/omarkable/VERSION")" "$VM"
out=$(FAKE_UP="" P --list 2>&1)
has "--list shows the remembered tablet" "$out" "$TNAME: full mode, $VM"
out=$(env PATH="$PF:$PATH" FAKE_LOG="$W/ssh.log" FAKE_ROOT="$FR" FAKE_DIR="$PF" FAKE_KEYALIAS=omarkable-full FAKE_UP="10.11.99.1" \
  OMK_KNOWN_HOSTS="$W/known_hosts" OMK_KEY="$W/tabkey" bash "$SRC/install-omarchy.sh" --update --dry-run 2>&1); rc=$?
eq "./install-omarchy.sh --update runs the push (exit 0)" "$rc" 0
has "./install-omarchy.sh --update finds the tablet the same way" "$out" "Route:  USB"

echo "--- wiring: menu, Settings, bar, sudo, the builder"
M=$REPO/rootfs/config/omarchy/extensions/omarchy-menu.jsonc
row=$(grep '"label":"omarkable","aliases":\["omarkable"' "$M")
has "the Omarchy menu's Update submenu has an omarkable row" "$row" '"label":"omarkable"'
has "the omarkable row opens the TUI" "$row" '"action":"omarkable-update tui"'
grep -q '"action": "omarkable-update tui"' "$REPO/device/tests/gen-omarchy-menu.py" && ok "the menu generator makes the same row" || bad "the menu generator makes the same row"
UPO=""
for c in "$REPO/upstream/omarchy" "$(cd "$(git -C "$REPO" rev-parse --git-common-dir 2>/dev/null)/.." 2>/dev/null && pwd)/upstream/omarchy"; do
  [ -f "$c/default/omarchy/omarchy-menu.jsonc" ] && { UPO=$c; break; }
done
# Update shows two updates: upstream's own Omarchy row (omarchy update), unchanged, and omarkable's; no
# Packages row (a bare pacman -Syu, which Omarchy's update guard refuses).
python3 - "$M" "$REPO/device/tests/gen-omarchy-menu.py" "${UPO:-/nonexistent}" <<'PY' && ok "Update shows Omarchy (upstream's row, omarchy update) and omarkable, and no Packages row" || bad "Update shows Omarchy (upstream's row, omarchy update) and omarkable, and no Packages row"
import json, os, re, sys
ext, gen, upo = sys.argv[1:4]
rows = {}
for ln in open(ext, encoding="utf-8"):
    m = re.match(r'^\s*"([^"]+)":\s*(\{.*\}),?\s*$', ln)
    if m:
        rows[m.group(1)] = json.loads(m.group(2))
assert "update.omk-packages" not in rows, "the Packages row is still there"
assert rows.get("update.omarchy", {}).get("when") != "false", "upstream's Omarchy row is hidden"
assert "update.omarchy" not in rows, "upstream's Omarchy row should run as it ships"
assert [i for i, e in rows.items() if e.get("action") == "omarkable-update tui"] == ["update.channel"], "the omarkable row is not in the slot right after Omarchy"
g = open(gen, encoding="utf-8").read()
assert "update.omk-packages" not in g, "the generator still makes Packages"
assert '("update.omarchy", "update.channel"' not in g, "the generator still hides upstream's Omarchy row"
if os.path.exists(upo):
    for ln in open(upo + "/default/omarchy/omarchy-menu.jsonc", encoding="utf-8"):
        m = re.match(r'^\s*"update\.omarchy":\s*(\{.*\}),?\s*$', ln)
        if m:
            up = json.loads(m.group(1))
            assert up["label"] == "Omarchy" and up["action"].endswith("omarchy-update"), up
            break
    else:
        raise AssertionError("no update.omarchy in upstream's menu")
PY
python3 - "$REPO/rootfs/lib/omarkable_grid.py" "$UPO" <<'PY' && ok "Settings > Update: omarkable's block moved from General, Omarchy's runs upstream's own update" || bad "Settings > Update: omarkable's block moved from General, Omarchy's runs upstream's own update"
import ast, json, re, sys
src = open(sys.argv[1]).read()
gen = src.split("    def build_general(self, box):", 1)[1].split("\n    def ", 1)[0]
assert "omarkable-update" not in gen and "updates_rows" not in gen
rows = src.split("    def omk_update_rows(self, box):", 1)[1].split("\n    def ", 1)[0]
for need in ("omk_update_status()", '["omarkable-update", "tui"]', '"  Check for updates"', '"Update now"', '"Daily check"'):
    assert need in rows, need
st = src.split("def omk_update_status(", 1)[1].split("\ndef ", 1)[0]
assert '"omarkable-update", "status", "--json"' in st
# Update Omarchy is upstream's own menu action, word for word
cmd = None
for node in ast.parse(src).body:
    if isinstance(node, ast.Assign) and getattr(node.targets[0], "id", "") == "OMARCHY_UPDATE_CMD":
        cmd = ast.literal_eval(node.value)
assert cmd, "no OMARCHY_UPDATE_CMD"
upo = sys.argv[2]
if upo:
    for ln in open(upo + "/default/omarchy/omarchy-menu.jsonc", encoding="utf-8"):
        m = re.match(r'^\s*"update\.omarchy":\s*(\{.*\}),?\s*$', ln)
        if m:
            assert " ".join(cmd) == json.loads(m.group(1))["action"], (cmd, m.group(1))
            break
    else:
        raise AssertionError("no update.omarchy in upstream's menu")
    for c in ("omarchy-update-available", "omarchy-version", "omarchy-version-channel"):
        open(upo + "/bin/" + c).close()  # the commands the Omarchy section reads exist at the pin
PY
infile "the root helper's daily-check verb runs the updater's own auto-check" '"update-auto" and a[1] in ("on", "off")' "$REPO/rootfs/bin/omarkable-settings-root"
TUIR=$W/tuiroot; mkdir -p "$TUIR"
out=$(OMK_UPDATE_TEST_ROOT=$TUIR OMK_UPDATE_UI=plain bash "$REPO/rootfs/bin/omarkable-update" tui rollback </dev/null 2>&1); rc=$?
eq "tui rollback with nothing to go back to exits 0" "$rc" 0
case $out in *"Nothing to roll back to"*) ok "tui rollback says there is nothing to roll back to" ;; *) bad "tui rollback says there is nothing to roll back to: $out" ;; esac
infile "Settings' Roll back opens the menu's rollback in the terminal" '"$0" tui ${only:+"$only"}' "$REPO/rootfs/bin/omarkable-update"
grep -q '"exec": "omarkable-status update"' "$REPO/rootfs/config/omarchy/shell.json" && ok "the bar polls the update notice" || bad "the bar polls the update notice"
infile "omarkable-status update is omarkable-update bar" "update) command -v omarkable-update >/dev/null 2>&1 && omarkable-update bar" "$REPO/rootfs/bin/omarkable-status"
python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$REPO/rootfs/config/omarchy/shell.json" && ok "shell.json stays JSON" || bad "shell.json stays JSON"
infile "sudo lets the session user run exactly the check" "/usr/local/bin/omarkable-update check --quiet --auto" "$REPO/rootfs/setup-chroot.sh"
rm -rf "$W/tree"; out=$(bash "$REPO/device/omk-tree.sh" "$SRC" "$W/tree" --full --version v1.0.9-abcdef0 2>&1)
eq "omk-tree.sh prints the version it wrote" "$out" "v1.0.9-abcdef0"
for f in share/setup-chroot.sh share/VERSION share/bin/omarkable-update share/apps device/omk-apply.sh full/overlay full/install-full.sh full/kernel-pin.env full/units.env share/.omk-sync; do
  [ -e "$W/tree/$f" ] && ok "omk-tree.sh lays out $f" || bad "omk-tree.sh lays out $f"
done
infile "the tree's unit lists carry the user masks" 'OMK_USER_MASK_IN_FULL="' "$W/tree/full/units.env"
infile "omk-apply masks the user units of the tree's lists" 'ln -sfn /dev/null "/etc/systemd/user/$u"' "$REPO/device/omk-apply.sh"
# xdg-document-portal: no longer masked for every kernel (our drop-in needs /dev/fuse); the apply takes an
# earlier omarkable's mask link away, and the drop-in's name is in the user-unit manifest, so omk's manager reloads.
infile "the tree's unit lists name the user units to unmask (xdg-document-portal)" 'OMK_USER_UNMASK_IN_FULL="xdg-document-portal.service"' "$W/tree/full/units.env"
hasnt "the tree's unit lists no longer mask xdg-document-portal" "$(grep '^OMK_USER_MASK_IN_FULL=' "$W/tree/full/units.env")" "xdg-document-portal"
infile "omk-apply removes only a mask link (to /dev/null) of the unmask list" '[ "$(readlink "/etc/systemd/user/$u" 2>/dev/null)" != /dev/null ] || { rm -f "/etc/systemd/user/$u" && log "unmasked $u (user units)"; }' "$REPO/device/omk-apply.sh"
[ -f "$W/tree/full/overlay/etc/systemd/user/xdg-document-portal.service.d/omarkable-fuse.conf" ] && ok "the tree carries the document portal's FUSE drop-in" || bad "the tree carries the document portal's FUSE drop-in"
DPR=$W/dproot; rm -rf "$DPR"; mkdir -p "$DPR/etc/systemd/user/xdg-document-portal.service.d"
cp "$REPO/full/overlay/etc/systemd/user/xdg-document-portal.service.d/omarkable-fuse.conf" "$DPR/etc/systemd/user/xdg-document-portal.service.d/" 2>/dev/null
infile "the drop-in is in the user-unit manifest (a changed manifest reloads omk's manager)" "etc/systemd/user/xdg-document-portal.service.d/omarkable-fuse.conf " <(bash "$REPO/device/omk-apply.sh" _units-manifest "$DPR")
bash "$REPO/device/omk-tree.sh" "$SRC" "$W/tree" >/dev/null 2>&1; rc=$?
eq "omk-tree.sh refuses a stage that is not empty" "$rc" 1
rm -rf "$W/tree2"; bash "$REPO/device/omk-tree.sh" "$SRC" "$W/tree2" --version v1.0.9-abcdef0 >/dev/null
[ -e "$W/tree2/full" ] && bad "without --full there is no full/" || ok "without --full there is no full/"
bash "$REPO/device/omk-apply.sh" _restart bogus /dev/null >/dev/null 2>&1; rc=$?
eq "omk-apply.sh _restart refuses an unknown restart" "$rc" 1

echo "--- the panel bridge: the tree carries it for full mode, omk-apply installs it when it differs"
BR=usr/lib/omarkable/bin/omarkable-panel
fmode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
ino() { ls -i "$1" | awk '{ print $1 }'; }
rm -rf "$W/tree3"; bash "$REPO/device/omk-tree.sh" "$REPO" "$W/tree3" --full --version v1.0.9-abcdef0 >/dev/null
if [ -f "$REPO/bridge/dist/aarch64/omarkable-panel" ]; then
  cmp -s "$REPO/bridge/dist/aarch64/omarkable-panel" "$W/tree3/full/overlay/$BR" && ok "omk-tree.sh --full carries the bridge as full/overlay/$BR" || bad "omk-tree.sh --full carries the bridge as full/overlay/$BR"
  eq "the tree's bridge is executable (0755)" "$(fmode "$W/tree3/full/overlay/$BR" 2>/dev/null)" 755
  cmp -s "$REPO/bridge/dist/aarch64/omarkable-panel" "$W/tree3/share/stock/omarkable-panel" && ok "light mode's copy stays in share/stock" || bad "light mode's copy stays in share/stock"
else bad "this checkout has no built bridge (bridge/dist/aarch64/omarkable-panel)"; fi
D=$W/bridge-root/$BR
printf 'bridge-1\n' > "$W/b1" && chmod 0644 "$W/b1"; printf 'bridge-2\n' > "$W/b2" && chmod 0644 "$W/b2"
out=$(bash "$REPO/device/omk-apply.sh" _bridge "$W/b1" "$D" 2>&1); rc=$?
eq "_bridge installs a missing bridge (exit 0)" "$rc" 0
eq "the installed bridge has the new bytes" "$(cat "$D" 2>/dev/null)" "bridge-1"
eq "the installed bridge is 0755 whatever the source's mode" "$(fmode "$D" 2>/dev/null)" 755
has "a new bridge is reported" "$out" "changed: $D"
[ -e "$D.prev" ] && bad "nothing replaced, no .prev" || ok "nothing replaced, no .prev"
i1=$(ino "$D")
out=$(bash "$REPO/device/omk-apply.sh" _bridge "$W/b1" "$D" 2>&1); rc=$?
eq "_bridge with the same sha256 exits 0" "$rc" 0
eq "the same bridge is left alone (same file)" "$(ino "$D")" "$i1"
hasnt "the same bridge is not reported" "$out" "changed:"
[ -e "$D.prev" ] && bad "the same bridge writes no .prev" || ok "the same bridge writes no .prev"
ln "$D" "$W/bridge-held"   # the running session's view: the old file itself
out=$(bash "$REPO/device/omk-apply.sh" _bridge "$W/b2" "$D" 2>&1); rc=$?
eq "_bridge with a new bridge exits 0" "$rc" 0
eq "the new bridge is in place" "$(cat "$D" 2>/dev/null)" "bridge-2"
eq "the new bridge is 0755" "$(fmode "$D" 2>/dev/null)" 755
eq "the replaced bridge is kept as .prev" "$(cat "$D.prev" 2>/dev/null)" "bridge-1"
eq "the old file was never written over (renamed into place)" "$(cat "$W/bridge-held")" "bridge-1"
[ "$(ino "$D")" != "$i1" ] && ok "the path holds a new file" || bad "the path holds a new file"
left=""; for f in "$(dirname "$D")"/*omk-new*; do [ -e "$f" ] && left="$left $f"; done
[ -z "$left" ] && ok "no temporary file is left" || bad "no temporary file is left" "$left"
nd() { printf '%s\n' "$@" > "$W/need.lst"; bash "$REPO/device/omk-apply.sh" _need "$M" "$W/need.lst" 2>&1; }
M=full
eq "full mode: a changed bridge restarts the session" "$(nd "full/overlay/$BR")" session
eq "full mode: a bridge beside a sway change still restarts the session" "$(nd share/config/sway/config "full/overlay/$BR")" session
eq "full mode: light mode's copy alone restarts nothing" "$(nd share/stock/omarkable-panel)" none
eq "full mode: without the bridge the usual choice (grid)" "$(nd share/stock/omarkable-panel share/bin/omarkable-grid)" grid
eq "full mode: nothing changed, nothing restarted" "$(: > "$W/need.lst"; bash "$REPO/device/omk-apply.sh" _need full "$W/need.lst")" none
M=light
eq "light mode: a new bridge in share/stock restarts the session" "$(nd share/stock/omarkable-panel)" session
# A sync or update that changes only a resident helper restarts that helper (the skill rule: restart
# every long-running process whose files changed); before, a gesture helper change alone needed none.
for M in full light; do
  eq "$M mode: a gesture helper change alone restarts the resident helpers" "$(nd share/bin/omarkable-gestures)" helpers
  eq "$M mode: a display daemon change alone restarts the resident helpers" "$(nd share/bin/omarkable-display)" helpers
  eq "$M mode: a sway change beside the gesture helper still reloads" "$(nd share/config/sway/config share/bin/omarkable-gestures)" reload
  eq "$M mode: a grid change beside the gesture helper restarts the grid" "$(nd share/bin/omarkable-grid share/bin/omarkable-gestures)" grid
  # The grid's UI lives in share/lib (the command is only its small per-tap client): a change there
  # restarts the resident grid too, and its compiled bytecode is no change at all.
  eq "$M mode: a grid UI module change restarts the grid" "$(nd share/lib/omarkable_grid.py)" grid
  eq "$M mode: the UI module's compiled bytecode alone restarts nothing" "$(nd share/lib/__pycache__/omarkable_grid.cpython-313.pyc)" none
  # Qt reads fontconfig once at start, so a new icon font (the menu's omarkable mark) reaches the menu
  # only when the shell restarts.
  eq "$M mode: a changed icon font restarts the bar" "$(nd share/fonts/omarkable.ttf)" shell
done
mkdir -p "$W/rfake"
printf '#!/bin/sh\n[ "$1" = -u ] && { echo 0; exit 0; }\nexec /usr/bin/id "$@"\n' > "$W/rfake/id"
printf '#!/bin/sh\necho "pkill $*" >> "%s"\ncase "$*" in *omarkable-display*) exit 1 ;; esac\nexit 0\n' "$W/pkill.log" > "$W/rfake/pkill"
chmod +x "$W/rfake/id" "$W/rfake/pkill"
printf 'share/bin/omarkable-gestures\n' > "$W/rg.lst"
for lv in helpers grid shell; do
  : > "$W/pkill.log"
  out=$(PATH="$W/rfake:$PATH" bash "$REPO/device/omk-apply.sh" _restart "$lv" "$W/rg.lst" 2>&1)
  infile "restart $lv: a changed gesture helper is restarted" "-f bin/omarkable-gestures\$" "$W/pkill.log"
  has "restart $lv: it says so" "$out" "done: gesture helper restarted"
done
: > "$W/pkill.log"
PATH="$W/rfake:$PATH" bash "$REPO/device/omk-apply.sh" _restart none "$W/rg.lst" >/dev/null 2>&1
eq "restart none restarts nothing" "$(cat "$W/pkill.log")" ""
printf 'share/bin/omarkable-display\n' > "$W/rg.lst"; : > "$W/pkill.log"
PATH="$W/rfake:$PATH" bash "$REPO/device/omk-apply.sh" _restart helpers "$W/rg.lst" >/dev/null 2>&1
infile "restart helpers: a changed display daemon is ended for a fresh one" "omarkable-display daemon" "$W/pkill.log"
infile "the updater restarts what the apply asked for, helpers included" 'case $need in none | '"''"') return 0 ;; esac' "$REPO/rootfs/bin/omarkable-update"
infile "omk-apply's apply uses the same choice" 'need=$(need_for "$MODE" "$CHANGED")' "$REPO/device/omk-apply.sh"
infile "omk-apply's overlay step installs the bridge through bridge_install" 'bridge_install "$O/$BRIDGE" "/$BRIDGE"' "$REPO/device/omk-apply.sh"

echo "--- user units an apply adds: omk's lingering manager loads and starts them now, not at the next boot"
# The tablet (full mode, 2026-12-28): the update that brought apps/rmsync's daily timer made its wants
# link, but omk's lingering user manager loaded it only at the next reboot. A fake root with omk's
# manager socket, and a fake setpriv that logs each call and answers systemctl's show.
UR=$W/uroot; rm -rf "$UR"; mkdir -p "$UR/usr/lib/systemd/user" "$UR/etc/systemd/user" "$W/ufake"
cat > "$W/ufake/setpriv" <<'FAKE'
#!/bin/sh
echo "$*" >> "$OMK_FAKE_UNITS_LOG"
case "$*" in
  *" show -P LoadState "*) echo "${FAKE_LOAD:-loaded}" ;;
  *" show -P ActiveState "*) echo "${FAKE_ACTIVE:-active}" ;;
esac
exit 0
FAKE
chmod +x "$W/ufake/setpriv"
uapply() { : > "$W/units.log"; PATH="$W/ufake:$PATH" OMK_FAKE_UNITS_LOG="$W/units.log" bash "$REPO/device/omk-apply.sh" _units "$UR" "$W/units.old" 2>&1; }
umani() { bash "$REPO/device/omk-apply.sh" _units-manifest "$UR" > "$W/units.old"; }
mkdir -p "$UR/run/user/1000/systemd" && : > "$UR/run/user/1000/systemd/private"
umani; out=$(uapply); rc=$?
eq "_units with nothing changed exits 0" "$rc" 0
eq "nothing changed, the user manager is left alone" "$(cat "$W/units.log")" ""
# what apps/rmsync/install.sh writes: both units and the timer's wants link (systemctl --global enable)
cp "$REPO/apps/rmsync/omarkable-rmsync.service" "$REPO/apps/rmsync/omarkable-rmsync.timer" "$UR/usr/lib/systemd/user/"
mkdir -p "$UR/etc/systemd/user/timers.target.wants"
ln -sfn /usr/lib/systemd/user/omarkable-rmsync.timer "$UR/etc/systemd/user/timers.target.wants/omarkable-rmsync.timer"
out=$(uapply); rc=$?
eq "_units with a new timer exits 0" "$rc" 0
infile "the new units: omk's manager reloads them" "systemctl --user daemon-reload" "$W/units.log"
infile "the newly enabled timer starts now (enable --now)" "systemctl --user start --no-block omarkable-rmsync.timer" "$W/units.log"
infile "as omk, never as root" "--reuid=omk --regid=omk" "$W/units.log"
infile "on omk's own runtime dir" "XDG_RUNTIME_DIR=/run/user/1000" "$W/units.log"
eq "the reload comes before the start" "$(sed -n '1s/.*systemctl --user //p' "$W/units.log")" "daemon-reload"
hasnt "the service the timer runs is not started by the apply" "$(cat "$W/units.log")" "start --no-block omarkable-rmsync.service"
hasnt "nothing is restarted (never the session)" "$(cat "$W/units.log")" "restart"
has "it says what it did" "$out" "done: started omarkable-rmsync.timer (omk)"
umani; out=$(uapply)
hasnt "a second apply with the timer running reloads nothing" "$(cat "$W/units.log")" "daemon-reload"
hasnt "a second apply with the timer running starts nothing" "$(cat "$W/units.log")" "start --no-block"
# a tablet that took the link before this fix: enabled, never loaded. Every apply starts it.
out=$(FAKE_ACTIVE=inactive uapply)
infile "an enabled timer that is not running is started" "systemctl --user start --no-block omarkable-rmsync.timer" "$W/units.log"
infile "it is loaded first" "systemctl --user daemon-reload" "$W/units.log"
out=$(FAKE_ACTIVE=inactive FAKE_LOAD=masked uapply)
hasnt "a timer the owner masked stays stopped" "$(cat "$W/units.log")" "start --no-block"
# a changed unit file: reloaded, nothing started or restarted
printf '# changed\n' >> "$UR/usr/lib/systemd/user/omarkable-rmsync.service"
out=$(uapply)
infile "a changed user unit: the manager reloads" "systemctl --user daemon-reload" "$W/units.log"
hasnt "a changed user unit starts nothing" "$(cat "$W/units.log")" "start --no-block"
umani
# a rollback to a tree without the timer: its link goes, the timer stops
rm -f "$UR/etc/systemd/user/timers.target.wants/omarkable-rmsync.timer" "$UR/usr/lib/systemd/user/omarkable-rmsync.timer"
out=$(uapply)
infile "a removed link stops its unit (disable --now)" "systemctl --user stop --no-block omarkable-rmsync.timer" "$W/units.log"
umani
# a unit that is not the product's: listed nowhere, never started
mkdir -p "$UR/etc/systemd/user/default.target.wants"
ln -sfn /usr/lib/systemd/user/pipewire.service "$UR/etc/systemd/user/default.target.wants/pipewire.service"
out=$(uapply)
eq "a unit the product does not own is left alone" "$(cat "$W/units.log")" ""
# no user manager running (light mode's chroot, or omk not lingering yet): nothing is called
umani; rm -f "$UR/run/user/1000/systemd/private"
ln -sfn /usr/lib/systemd/user/omarkable-rmsync.timer "$UR/etc/systemd/user/timers.target.wants/omarkable-rmsync.timer"
out=$(uapply); rc=$?
eq "no user manager: _units exits 0" "$rc" 0
eq "no user manager: nothing is called" "$(cat "$W/units.log")" ""
has "no user manager: it says when the units load" "$out" "next start"
infile "the apply takes the units' manifest before the setup and installers" 'units_manifest "" > "$UNITS_OLD"' "$REPO/device/omk-apply.sh"
infile "full mode's apply hands the user units to omk's manager after them" 'units_apply "" "$UNITS_OLD"' "$REPO/device/omk-apply.sh"

echo "--- an update never locks the session user's PIN (setup-chroot.sh, configs only on every update)"
# The owner (2026-12-28): after an update sudo took no password at all. setup-chroot.sh ran `passwd -l omk`
# on every configs-only re-apply, turning the PIN's hash into "!$6$...", while the PIN rule
# (20-omarkable-firstrun) kept asking for a password. Fakes for passwd -l and usermod -U edit a test shadow.
mkdir -p "$W/pwfake" "$W/pw"
cat > "$W/pwfake/passwd" <<'PW'
#!/bin/sh
[ "$1" = -l ] || exit 2
awk -F: -v u="$2" 'BEGIN { OFS = ":" } $1 == u { $2 = "!" $2 } { print }' "$OMK_TEST_SHADOW" > "$OMK_TEST_SHADOW.n" && mv "$OMK_TEST_SHADOW.n" "$OMK_TEST_SHADOW"
PW
cat > "$W/pwfake/usermod" <<'UM'
#!/bin/sh
[ "$1" = -U ] || exit 2
awk -F: -v u="$2" 'BEGIN { OFS = ":" } $1 == u { sub(/^!/, "", $2) } { print }' "$OMK_TEST_SHADOW" > "$OMK_TEST_SHADOW.n" && mv "$OMK_TEST_SHADOW.n" "$OMK_TEST_SHADOW"
UM
chmod +x "$W/pwfake/passwd" "$W/pwfake/usermod"
pwfn=$(sed -n '/^session_user_password() {/,/^}/p' "$REPO/rootfs/setup-chroot.sh")
pwrun() { # SHADOW-FIELD PIN-RULE(yes|no): the field after the step
  printf 'root:*:20000::::::\nomk:%s:20000:0:99999:7:::\n' "$1" > "$W/pw/shadow"
  rm -f "$W/pw/20-omarkable-firstrun"; [ "$2" = yes ] && : > "$W/pw/20-omarkable-firstrun"
  PATH="$W/pwfake:$PATH" OMK_TEST_SHADOW="$W/pw/shadow" bash -c "$pwfn"'
session_user_password omk "$1" "$2"' sh "$W/pw/shadow" "$W/pw/20-omarkable-firstrun" >/dev/null 2>&1
  awk -F: '$1 == "omk" { print $2 }' "$W/pw/shadow"
}
[ -n "$pwfn" ] && ok "setup-chroot.sh has the session user's password step as a function" || bad "setup-chroot.sh has the session user's password step as a function"
H='$6$saltsalt$Zr0hashOfAPinNotARealOne'
eq "a set PIN survives a configs-only re-apply unchanged" "$(pwrun "$H" yes)" "$H"
eq "a set PIN survives a second re-apply" "$(pwrun "$(pwrun "$H" yes)" yes)" "$H"
eq "a PIN an older update locked opens sudo again while the PIN rule asks for it" "$(pwrun "!$H" yes)" "$H"
eq "a locked hash without the PIN rule stays locked" "$(pwrun "!$H" no)" "!$H"
eq "a user with no password at all is locked" "$(pwrun "" no)" "!"
eq "a fresh user (useradd's !) stays locked, unchanged" "$(pwrun "!" no)" "!"
eq "a removed PIN (firstrun-root's !) stays locked" "$(pwrun "!" no)" "!"
hasnt "setup-chroot.sh never locks the session user unconditionally" "$(grep -n '^passwd -l "\$U"' "$REPO/rootfs/setup-chroot.sh")" "passwd"
infile "setup-chroot.sh runs the step on every install and re-apply" 'session_user_password "$U" /etc/shadow /etc/sudoers.d/20-omarkable-firstrun' "$REPO/rootfs/setup-chroot.sh"

echo "--- an update reruns the installer of each app whose files changed (configs only)"
# Files an app's installer writes outside the share (/usr/local/bin/omarkable-about) came only with a
# rerun by hand: the sync swapped share/apps/fastfetch and left the old About in place.
A=$W/apps-share
for n in alpha beta delta gamma; do
  mkdir -p "$A/apps/$n"
  printf '#!/usr/bin/bash\necho "%s configs=${OMK_APP_CONFIGS_ONLY:-0}" >> "%s"\n' "$n" "$W/apps-ran" > "$A/apps/$n/install.sh"
done
printf 'echo beta-logged >&2\nexit 3\n' >> "$A/apps/beta/install.sh"
printf '%s\n' share/apps/gamma/bin/x share/apps/beta/config/y share/apps/delta/tests/t share/apps/gone/bin/z \
  share/bin/omarkable-grid share/apps/README.md full/overlay/etc/x > "$W/apps.lst"
: > "$W/apps-ran"
out=$(bash "$REPO/device/omk-apply.sh" _apps "$W/apps.lst" "$A" 2>&1); rc=$?
eq "_apps exits 0 when an installer fails (it warns, as --apps does)" "$rc" 0
eq "only the changed apps' installers run, in name order, configs only" "$(tr '\n' ' ' < "$W/apps-ran")" "beta configs=1 gamma configs=1 "
has "each rerun is reported" "$out" "app: gamma (install.sh, configs only)"
has "a failed installer warns with its exit status" "$out" "warning: apps/beta/install.sh failed (exit 3)"
has "the installer's own log is shown" "$out" "beta-logged"
hasnt "an app whose tests alone changed is not rerun" "$out" "delta"
hasnt "an app the new version dropped is skipped" "$out" "gone"
: > "$W/apps-ran"
out=$(bash "$REPO/device/omk-apply.sh" _apps "$W/apps.lst" "$A" dry 2>&1); rc=$?
eq "a dry run exits 0" "$rc" 0
has "a dry run names the installers it would rerun" "$out" "app: gamma (install.sh, configs only: would run)"
eq "a dry run runs none" "$(cat "$W/apps-ran")" ""
: > "$W/apps-ran"; : > "$W/apps-none.lst"
out=$(bash "$REPO/device/omk-apply.sh" _apps "$W/apps-none.lst" "$A" 2>&1)
eq "nothing changed, nothing rerun" "$out$(cat "$W/apps-ran")" ""
# smoke12 S1 (b): the overlay's programs (omarkable-storage) and the slot library they source are in place
# BEFORE the setup and the apps' installers: an installer that restarts a service runs its helpers at once
# (tailscaled's ExecCondition asks omarkable-storage state-ready), and the old helper answered "unknown command".
HS=$W/helpers-src; HR=$W/helpers-root
mkdir -p "$HS/full/overlay/usr/bin" "$HS/full/overlay/etc/systemd/system" "$HS/full/overlay/usr/lib/omarkable/bin" "$HS/full/lib" "$HR/usr/bin"
printf '#!/bin/sh\necho new\n' > "$HS/full/overlay/usr/bin/omarkable-storage"; chmod 0755 "$HS/full/overlay/usr/bin/omarkable-storage"
echo unit > "$HS/full/overlay/etc/systemd/system/x.service"; echo bridge > "$HS/full/overlay/usr/lib/omarkable/bin/omarkable-panel"
echo lib > "$HS/full/lib/omk-storage.sh"; echo old > "$HR/usr/bin/omarkable-storage"
out=$(bash "$REPO/device/omk-apply.sh" _helpers "$HS" "$HR" 2>&1); rc=$?
eq "_helpers exits 0" "$rc" 0
eq "_helpers: the new omarkable-storage is in place, executable" "$(sh "$HR/usr/bin/omarkable-storage" 2>/dev/null):$([ -x "$HR/usr/bin/omarkable-storage" ] && echo x)" "new:x"
eq "_helpers: the slot library it sources is in place" "$(cat "$HR/usr/lib/omarkable/full/omk-storage.sh" 2>/dev/null)" lib
eq "_helpers: units and the panel bridge wait for step 4" "$(ls "$HR/etc/systemd/system/x.service" "$HR/usr/lib/omarkable/bin/omarkable-panel" 2>/dev/null | wc -l | tr -d ' ')" 0
eq "_helpers: no temporary file is left" "$(find "$HR" -name '*.omk-new' | wc -l | tr -d ' ')" 0
l_h=$(grep -nF 'helpers_install "$SRC" ""' "$REPO/device/omk-apply.sh" | head -n 1 | cut -d: -f1)
l_s=$(grep -nF 'bash "$S/setup-chroot.sh" --configs-only' "$REPO/device/omk-apply.sh" | head -n 1 | cut -d: -f1)
l_a=$(grep -nF 'rerun_apps "$CHANGED" "$S"' "$REPO/device/omk-apply.sh" | head -n 1 | cut -d: -f1)
l_i=$(grep -nF 'for inst in "$S"/apps/*/install.sh' "$REPO/device/omk-apply.sh" | head -n 1 | cut -d: -f1)
if [ -n "$l_h" ] && [ -n "$l_s" ] && [ -n "$l_a" ] && [ -n "$l_i" ] && [ "$l_h" -lt "$l_s" ] && [ "$l_s" -lt "$l_i" ] && [ "$l_i" -lt "$l_a" ]; then
  ok "the apply installs the overlay's helpers before the setup and every app installer (--apps or the changed ones)"
else bad "the apply installs the overlay's helpers before the setup and every app installer (--apps or the changed ones)" "helpers $l_h setup $l_s apps $l_i/$l_a"; fi
infile "omk-apply's apply reruns them from the installed share, after the share swap" 'rerun_apps "$CHANGED" "$S"' "$REPO/device/omk-apply.sh"
infile "omk-apply's dry run lists them from the new tree" 'rerun_apps "$CHANGED" "$SRC/share" dry' "$REPO/device/omk-apply.sh"
# Every installer can run without pacman and without a download: each step that installs a package
# or fetches a file sits under a skip_fetch guard, which OMK_APP_CONFIGS_ONLY=1 turns on.
python3 - "$REPO"/apps/*/install.sh > "$W/configs-only.out" 2>&1 <<'PY'
import re, sys
FETCH = re.compile(r"pacman -S|curl |pip install|--recv-keys|--locate-external-keys")
DEF = 'skip_fetch() { [ "${OMK_APP_CONFIGS_ONLY:-0}" = 1 ] || return 1;'
bad = []
for path in sys.argv[1:]:
    lines = open(path).read().split("\n")
    name = path.split("/")[-2]
    hits = [i for i, l in enumerate(lines) if FETCH.search(l) and not l.lstrip().startswith("#")]
    if hits and not any(l.startswith(DEF) for l in lines):
        bad.append("%s: no skip_fetch honoring OMK_APP_CONFIGS_ONLY" % name)
    ind = lambda l: len(l) - len(l.lstrip())
    def chain(k, level):   # an if/elif/else at k: does a line of its chain (k and above) call skip_fetch?
        while k >= 0:
            s = lines[k].strip()
            if ind(lines[k]) == level and re.match(r"(if|elif) ", s) and "skip_fetch" in s:
                return True
            if ind(lines[k]) == level and s.startswith("if "):
                return False
            if ind(lines[k]) < level and s:
                return False
            k -= 1
        return False
    for i in hits:
        if "skip_fetch" in lines[i]:
            continue
        level = ind(lines[i])
        guarded = bool(re.match(r"(if|elif) ", lines[i].strip())) and chain(i, level)
        j = i - 1
        while j >= 0 and level > 0 and not guarded:
            l = lines[j]
            if l.strip() and ind(l) < level:
                level = ind(l)
                # an if/elif/else opens this block (a for, while or function body has no guard of its own)
                guarded = bool(re.match(r"(if|elif) |else\b", l.strip())) and chain(j, level)
            j -= 1
        if not guarded:
            bad.append("%s:%d: %s" % (name, i + 1, lines[i].strip()))
print("\n".join(bad))
sys.exit(1 if bad else 0)
PY
[ $? = 0 ] && ok "every app installer skips its package and download steps in configs-only mode" \
  || bad "every app installer skips its package and download steps in configs-only mode" "$(cat "$W/configs-only.out")"

echo "--- pacman: Omarchy's aarch64 templates"
UPT=""
for c in "$REPO/upstream/omarchy" "$(cd "$(git -C "$REPO" rev-parse --git-common-dir 2>/dev/null)/.." 2>/dev/null && pwd)/upstream/omarchy"; do
  [ -f "$c/default/pacman/aarch64/pacman-stable.conf" ] && { UPT=$c/default/pacman/aarch64; break; }
done
if [ -z "$UPT" ]; then
  bad "upstream's aarch64 pacman templates are readable (git submodule update --init upstream/omarchy)"
else
  for f in pacman-stable.conf pacman-rc.conf pacman-edge.conf mirrorlist-stable mirrorlist-rc mirrorlist-edge; do
    cmp -s "$UPT/$f" "$REPO/rootfs/config/pacman/omarchy-aarch64/$f" && ok "the shipped $f is upstream's" || bad "the shipped $f is upstream's (tools/pacman-templates.sh)"
  done
fi
PM=$REPO/rootfs/bin/omarkable-pacman
printf '[options]\nHoldPkg = pacman glibc\n# omarkable full mode: the kernel, modules and firmware come from the stock slot; docs stay out (4 GiB slot)\nNoExtract = boot/* usr/lib/modules/*\nIgnorePkg = linux-aarch64 linux-firmware* mkinitcpio uboot-*\n\n[core]\nInclude = /etc/pacman.d/mirrorlist\n' > "$W/old-pacman.conf"
for ch in stable rc edge; do
  rm -rf "$W/r-$ch"; mkdir -p "$W/r-$ch"
  OMK_PACMAN_TEMPLATES="$REPO/rootfs/config/pacman/omarchy-aarch64" bash "$PM" render "$ch" "$W/r-$ch" "$W/old-pacman.conf"; rc=$?
  eq "omarkable-pacman renders the $ch channel" "$rc" 0
  cmp -s "$W/r-$ch/mirrorlist" "$REPO/rootfs/config/pacman/omarchy-aarch64/mirrorlist-$ch" && ok "the $ch mirrorlist is upstream's template" || bad "the $ch mirrorlist is upstream's template"
  grep -v -e '^DisableSandbox' -e '^# omarkable' -e '^NoExtract' -e '^IgnorePkg' "$W/r-$ch/pacman.conf" > "$W/r-$ch/stripped"
  cmp -s "$W/r-$ch/stripped" "$REPO/rootfs/config/pacman/omarchy-aarch64/pacman-$ch.conf" && ok "the $ch pacman.conf is upstream's template plus omarkable's lines" \
    || bad "the $ch pacman.conf is upstream's template plus omarkable's lines" "$(diff "$W/r-$ch/stripped" "$REPO/rootfs/config/pacman/omarchy-aarch64/pacman-$ch.conf" | head -5)"
done
c=$W/r-stable/pacman.conf
infile "the rendered conf keeps signature checks" "SigLevel = Required DatabaseOptional" "$c"
infile "the rendered conf turns off the download sandbox (no Landlock)" "DisableSandboxFilesystem" "$c"
infile "the rendered conf keeps full mode's guard" "IgnorePkg = linux-aarch64 linux-firmware* mkinitcpio uboot-*" "$c"
infile "the rendered conf uses Omarchy's stable packages" "Server = https://pkgs.omarchy.org/stable/\$arch" "$c"
infile "the rendered mirrorlist is Omarchy's stable ARM mirror" "arm-stable-mirror.omarchy.org" "$W/r-stable/mirrorlist"
awk '/^\[options\]/ { o = 1; next } /^\[/ { o = 0 } o && /DisableSandbox|IgnorePkg/ { n++ } END { exit n == 3 ? 0 : 1 }' "$c" && ok "omarkable's lines sit in [options]" || bad "omarkable's lines sit in [options]"
OMK_PACMAN_TEMPLATES="$REPO/rootfs/config/pacman/omarchy-aarch64" bash "$PM" render nightly "$W/r-x" >/dev/null 2>&1; rc=$?
eq "an unknown system channel is refused" "$rc" 2

echo "--- pacman: Omarchy's packaging key before the first transaction (omarkable-pacman keyring)"
# A fresh root gets Omarchy's stable channel ([omarchy] signs expat, wlroots) before its first pacman -Su, so
# the key must be trusted first: a fresh install on a tablet failed with 'signature from "Omarchy
# <pkgs@omarchy.org>" is unknown trust' (2026-12-26). Fakes: gpg (WKD, keyserver, export, list), pacman-key.
KF=$W/fake-key-bin; KR=$W/key-root; mkdir -p "$KF"
cat > "$KF/gpg" <<'FAKE'
#!/bin/sh
home=$GNUPGHOME; key=""; mode=""
while [ $# -gt 0 ]; do
  case $1 in
    --homedir) home=$2; shift ;;
    --list-keys) mode=list; key=$2; shift ;;
    --locate-external-keys) mode=wkd ;;
    --recv-keys) mode=ks; key=$2; shift ;;
    --export) mode=export; key=$2; shift ;;
  esac
  shift
done
case $mode in
  list) [ -f "$home/trusted" ] && { echo "pub:f:255:22:F0134EE680CAC571:"; exit 0; }
        [ -f "$home/added" ] && { echo "pub:-:255:22:F0134EE680CAC571:"; exit 0; }; exit 2 ;;
  wkd) [ "$FAKE_WKD" = ok ] && { echo "${FAKE_WKD_KEY:-40DFB630FF42BCFFB047046CF0134EE680CAC571}" > "$GNUPGHOME/have"; exit 0; }; exit 2 ;;
  ks) [ "$FAKE_KS" = ok ] && { echo "$key" > "$GNUPGHOME/have"; exit 0; }; exit 2 ;;
  export) [ -f "$GNUPGHOME/have" ] && [ "$(cat "$GNUPGHOME/have")" = "$key" ] && echo "KEYDATA $key"; exit 0 ;;
esac
exit 0
FAKE
printf '#!/bin/sh\nexit 0\n' > "$KF/gpgconf"
cat > "$KF/pacman-key" <<'FAKE'
#!/bin/sh
echo "pacman-key $*" >> "$FAKE_LOG"
dir=""; while [ $# -gt 0 ]; do
  case $1 in
    --gpgdir) dir=$2; shift ;;
    --add) grep -q KEYDATA "$2" && touch "$dir/added" ;;
    --lsign-key) [ -f "$dir/added" ] && [ "$2" = 40DFB630FF42BCFFB047046CF0134EE680CAC571 ] && touch "$dir/trusted" ;;
  esac
  shift
done
exit 0
FAKE
chmod +x "$KF/gpg" "$KF/gpgconf" "$KF/pacman-key"
keyrun() { # NAME: fresh fake root, then omarkable-pacman keyring with the FAKE_* settings of the caller
  rm -rf "$KR"; mkdir -p "$KR/etc/pacman.d/gnupg"; : > "$W/key.log"
  PATH="$KF:$PATH" OMK_UPDATE_TEST_ROOT=$KR FAKE_LOG=$W/key.log bash "$PM" keyring > "$W/key.out" 2>&1
}
FAKE_WKD=ok keyrun; rc=$?
eq "keyring: a fresh root gets Omarchy's key (exit 0)" "$rc" 0
[ -f "$KR/etc/pacman.d/gnupg/trusted" ] && ok "keyring: the key is added and signed locally in pacman's keyring" || bad "keyring: the key is added and signed locally" "$(cat "$W/key.out" "$W/key.log")"
infile "keyring: pacman-key signs exactly the pinned fingerprint" "--lsign-key 40DFB630FF42BCFFB047046CF0134EE680CAC571" "$W/key.log"
infile "keyring: says what it did" "added and signed locally" "$W/key.out"
keyrun_trusted() { rm -rf "$KR"; mkdir -p "$KR/etc/pacman.d/gnupg"; touch "$KR/etc/pacman.d/gnupg/trusted"; : > "$W/key.log"
  PATH="$KF:$PATH" OMK_UPDATE_TEST_ROOT=$KR FAKE_LOG=$W/key.log bash "$PM" keyring > "$W/key.out" 2>&1; }
FAKE_WKD=ok keyrun_trusted; rc=$?
eq "keyring: an already trusted key is left alone (exit 0)" "$rc" 0
eq "keyring: no pacman-key call when the key is trusted" "$(cat "$W/key.log")" ""
FAKE_WKD=no FAKE_KS=ok keyrun; rc=$?
eq "keyring: falls back to keys.openpgp.org when the Web Key Directory fails" "$rc" 0
[ -f "$KR/etc/pacman.d/gnupg/trusted" ] && ok "keyring: the fallback key is signed locally" || bad "keyring: the fallback key is signed locally" "$(cat "$W/key.out")"
FAKE_WKD=no FAKE_KS=no keyrun; rc=$?
eq "keyring: no key reachable fails (exit 1)" "$rc" 1
eq "keyring: nothing is added when no key was fetched" "$(cat "$W/key.log")" ""
FAKE_WKD=ok FAKE_WKD_KEY=0000000000000000000000000000000000000000 keyrun; rc=$?
eq "keyring: a different key at the Web Key Directory is refused (exit 1)" "$rc" 1
[ -f "$KR/etc/pacman.d/gnupg/trusted" ] && bad "keyring: a different key is never trusted" || ok "keyring: a different key is never trusted"
SC=$REPO/rootfs/setup-chroot.sh
order=$(awk '/omarkable-pacman" apply/ && !a { a = NR } /omarkable-pacman" keyring/ && !k { k = NR }
  /^[^#]*pacman -S[uy]* / && !p { p = NR } END { print (a && k && p && a < k && k < p) ? "ok" : "bad a=" a " k=" k " p=" p }' "$SC")
eq "setup-chroot trusts Omarchy's key after the channel is applied and before its first pacman -S" "$order" ok
infile "setup-chroot installs omarchy-keyring with archlinuxarm-keyring before the base transaction" "pacman -S --needed --noconfirm archlinuxarm-keyring \"\${keyrings[@]}\"" "$SC"

echo "--- omarchy update on this tablet: the free-space check (omarkable's shim)"
SH=$REPO/rootfs/shims/omarchy-update-requires-free-space
[ -x "$SH" ] && ok "the shim exists and is executable" || bad "the shim exists and is executable"
infile "setup-chroot links every shim into /usr/local/bin (before /usr/bin on PATH)" 'for f in "$S"/shims/*; do [ -f "$f" ] && ln -sfn "$f" "/usr/local/bin/$(basename "$f")"; done' "$REPO/rootfs/setup-chroot.sh"
FB=$W/fake-df-bin; mkdir -p "$FB"
cat > "$FB/df" <<'FAKE'
#!/bin/sh
# df --output=target,avail --block-size=1M -- PATH (the shim), df --output=avail --block-size=1 / (upstream)
for a in "$@"; do p=$a; done
case "$*" in
  *--block-size=1M*) echo "Mounted on Avail"; if [ "$p" = / ]; then echo "$FAKE_ROOT"; else echo "$FAKE_CACHE"; fi ;;
  *) echo "Avail"; echo "$FAKE_ROOT_BYTES" ;;
esac
FAKE
printf '#!/bin/sh\necho /var/cache/pacman/pkg/\n' > "$FB/pacman-conf"
printf '#!/bin/sh\necho "needs $2 GiB"\n' > "$FB/omarchy-i18n"
chmod +x "$FB/df" "$FB/pacman-conf" "$FB/omarchy-i18n"
fs() { env PATH="$FB:$PATH" FAKE_ROOT="$1" FAKE_CACHE="$2" bash "$SH" 2>&1; }
if [ -n "$UPO" ]; then
  out=$(env PATH="$FB:$PATH" FAKE_ROOT_BYTES=$((1197 * 1048576)) bash "$UPO/bin/omarchy-update-requires-free-space" 2>&1); rc=$?
  eq "upstream's check refuses the tablet (1.2 GiB free on /, the operator's failure)" "$rc" 1
fi
out=$(fs "/ 1197" "/var/cache/pacman/pkg 31283"); rc=$?
eq "the tablet as it is (1.2 GiB on /, the cache bound from the data partition, 30 GiB): enough" "$rc" 0
out=$(fs "/ 300" "/var/cache/pacman/pkg 31283"); rc=$?
eq "300 MiB on /: refused" "$rc" 1
has "it names the system partition and the 500 MiB it needs" "$out" "500 MiB on the system partition (/, free now: 300 MiB)"
out=$(fs "/ 1197" "/var/cache/pacman/pkg 1000"); rc=$?
eq "1000 MiB where the downloads go: refused" "$rc" 1
has "it names pacman's download folder and the 2 GiB it needs" "$out" "2.0 GiB where pacman keeps its downloads (/var/cache/pacman/pkg/"
out=$(fs "/ 1197" "/ 1197"); rc=$?
eq "the cache on the 4 GiB system slot (data partition not mounted): refused, the slot never fills" "$rc" 1
has "it says the downloads would be on the system's own partition" "$out" "on the system's own partition here"
out=$(fs "/ 21000" "/ 21000"); rc=$?
eq "a large root holding the cache too (light mode, the simulator): enough" "$rc" 0
out=$(env PATH="$FB:$PATH" FAKE_ROOT="/ 300" FAKE_CACHE="/ 300" OMARCHY_UPDATE_FORCE=1 bash "$SH" 2>&1); rc=$?
eq "OMARCHY_UPDATE_FORCE=1 skips it, as upstream's does" "$rc" 0
out=$(fs "" ""); rc=$?
eq "no df answer: the update goes on, as upstream's (pacman's CheckSpace still guards)" "$rc" 0
out=$(env PATH="$FB:$PATH" FAKE_ROOT="/ 700" FAKE_CACHE="/var/cache/pacman/pkg 31283" OMK_UPDATE_ROOT_MIN_MB=800 bash "$SH" 2>&1); rc=$?
eq "OMK_UPDATE_ROOT_MIN_MB changes the threshold" "$rc" 1

echo "--- Update > Packages is gone; omarkable-pkg update hands over to omarchy update"
FP=$W/fake-pkg-bin; mkdir -p "$FP"
printf '#!/bin/sh\necho "omarchy-update $*" >> "%s"\n' "$W/pkg-omarchy.log" > "$FP/omarchy-update"
printf '#!/bin/sh\necho "sudo $*" >> "%s"\nexit 1\n' "$W/pkg-sudo.log" > "$FP/sudo"
chmod +x "$FP/omarchy-update" "$FP/sudo"
out=$(env PATH="$FP:$PATH" bash "$REPO/rootfs/bin/omarkable-pkg" update 2>&1 </dev/null); rc=$?
eq "omarkable-pkg update runs omarchy update" "$(cat "$W/pkg-omarchy.log" 2>/dev/null)" "omarchy-update "
[ -s "$W/pkg-sudo.log" ] && bad "omarkable-pkg update runs no pacman -Syu of its own" "$(cat "$W/pkg-sudo.log")" || ok "omarkable-pkg update runs no pacman -Syu of its own"
has "omarkable-pkg update says why" "$out" "Omarchy menu > Update > Omarchy"

echo "--- after omarchy update: omarkable's pacman lines come back (post-update hook, full mode's guard)"
HK=$REPO/rootfs/config/user/omarchy/hooks/post-update.d/omarkable-pacman
[ -f "$HK" ] && ok "omarkable ships a post-update hook for Omarchy's update" || bad "omarkable ships a post-update hook for Omarchy's update"
if [ -n "$UPO" ]; then
  infile "upstream's omarchy update runs the post-update hooks" "omarchy-hook post-update" "$UPO/bin/omarchy-update"
  infile "upstream's omarchy-hook runs every file in hooks/NAME.d" 'HOOK_DIR="$HOOK_PATH.d"' "$UPO/bin/omarchy-hook"
fi
FH=$W/fake-hook-bin; mkdir -p "$FH"
GT0=$W/hook-full; mkdir -p "$GT0"; printf '#!/bin/sh\nexit 0\n' > "$GT0/boot-ok"; chmod +x "$GT0/boot-ok"
printf '#!/bin/sh\necho "sudo $*" >> "%s"\n' "$W/hook.log" > "$FH/sudo"
printf '#!/bin/sh\nexit 0\n' > "$FH/omarkable-pacman"
chmod +x "$FH/sudo" "$FH/omarkable-pacman"
printf '[options]\nDisableSandboxFilesystem\nNoExtract = boot/*\n' > "$W/hook-ok.conf"
cp "$REPO/rootfs/config/pacman/omarchy-aarch64/pacman-stable.conf" "$W/hook-migrated.conf"
env PATH="$FH:$PATH" OMK_PACMAN_CONF="$W/hook-ok.conf" OMK_FULL_MARK="$GT0/boot-ok" bash "$HK" >/dev/null 2>&1
[ -s "$W/hook.log" ] && bad "the hook leaves a pacman.conf with omarkable's lines alone (never switches sources)" "$(cat "$W/hook.log")" \
  || ok "the hook leaves a pacman.conf with omarkable's lines alone (never switches sources)"
env PATH="$FH:$PATH" OMK_PACMAN_CONF="$W/hook-migrated.conf" OMK_FULL_MARK="$GT0/boot-ok" bash "$HK" >/dev/null 2>&1
eq "the hook re-applies omarkable's package sources when a migration dropped its lines" "$(cat "$W/hook.log" 2>/dev/null)" "sudo -n omarkable-pacman repair"
rm -f "$W/hook.log"
printf '[options]\nDisableSandboxFilesystem\n' > "$W/hook-noguard.conf"
env PATH="$FH:$PATH" OMK_PACMAN_CONF="$W/hook-noguard.conf" OMK_FULL_MARK="$GT0/boot-ok" bash "$HK" >/dev/null 2>&1
eq "full mode: the hook re-applies when the slot guard is gone" "$(cat "$W/hook.log" 2>/dev/null)" "sudo -n omarkable-pacman repair"
GT=$W/guard-root; mkdir -p "$GT/usr/lib/omarkable/full" "$W/g-out" "$W/g-out2"
printf '#!/bin/sh\nexit 0\n' > "$GT/usr/lib/omarkable/full/boot-ok"; chmod +x "$GT/usr/lib/omarkable/full/boot-ok"
# A pacman.conf an Omarchy migration rewrote from upstream's template: no omarkable lines at all.
cp "$REPO/rootfs/config/pacman/omarchy-aarch64/pacman-stable.conf" "$W/migrated.conf"
OMK_UPDATE_TEST_ROOT="$GT" OMK_PACMAN_TEMPLATES="$REPO/rootfs/config/pacman/omarchy-aarch64" bash "$PM" render stable "$W/g-out" "$W/migrated.conf"
for l in "$(sed -n "s/^      print \"\(# omarkable full mode.*\)\"$/\1/p" "$REPO/full/install-full.sh")" \
         "$(sed -n 's/^      print "\(NoExtract = .*\)"$/\1/p' "$REPO/full/install-full.sh")" \
         "$(sed -n 's/^      print "\(IgnorePkg = .*\)"$/\1/p' "$REPO/full/install-full.sh")"; do
  [ -n "$l" ] && grep -qxF -- "$l" "$W/g-out/pacman.conf" && ok "full mode: the slot guard comes back, as install-full.sh writes it: ${l%% =*}" \
    || bad "full mode: the slot guard comes back, as install-full.sh writes it" "'$l' missing"
done
OMK_UPDATE_TEST_ROOT="$W/no-full" OMK_PACMAN_TEMPLATES="$REPO/rootfs/config/pacman/omarchy-aarch64" bash "$PM" render stable "$W/g-out2" "$W/migrated.conf"
grep -q '^NoExtract' "$W/g-out2/pacman.conf" && bad "light mode gets no slot guard" || ok "light mode gets no slot guard"

echo "--- omarkable-pacman apply: the slot guard's place in [options] is not a change of the package sources"
# install-full.sh writes full mode's guard right after [options] (above omarkable's sandbox lines); render puts
# it below them. The first omarkable update after a fresh full install then rewrote pacman.conf for the
# order alone and told the user "The package sources changed: ... --system --refresh" (2026-12-26).
AR=$W/apply-root; rm -rf "$AR"; mkdir -p "$AR/usr/lib/omarkable/full" "$AR/etc/pacman.d" "$W/a-out"
printf '#!/bin/sh\nexit 0\n' > "$AR/usr/lib/omarkable/full/boot-ok"; chmod +x "$AR/usr/lib/omarkable/full/boot-ok"
OMK_UPDATE_TEST_ROOT="$W/no-full" OMK_PACMAN_TEMPLATES="$REPO/rootfs/config/pacman/omarchy-aarch64" bash "$PM" render stable "$W/a-out" >/dev/null 2>&1
# the guard exactly as install-full.sh's prepare writes it (its own do_pacman_guard, run on the rendered conf)
cp "$W/a-out/pacman.conf" "$AR/etc/pacman.conf"
sed -n '/^do_pacman_guard() {/,/^}/p' "$REPO/full/install-full.sh" > "$W/guard-fn.sh"
sh -c '. "$1"; do_pacman_guard "$2"' sh "$W/guard-fn.sh" "$AR"
grep -q '^NoExtract' "$AR/etc/pacman.conf" && ok "install-full.sh's do_pacman_guard writes the guard" || bad "install-full.sh's do_pacman_guard writes the guard"
cp "$W/a-out/mirrorlist" "$AR/etc/pacman.d/mirrorlist"
cp "$AR/etc/pacman.conf" "$W/a-before.conf"
OMK_UPDATE_TEST_ROOT="$AR" OMK_PACMAN_TEMPLATES="$REPO/rootfs/config/pacman/omarchy-aarch64" bash "$PM" apply stable > "$W/a.out" 2>&1; rc=$?
eq "apply on a fresh full install's pacman.conf exits 0" "$rc" 0
infile "apply says the sources are unchanged when only the guard's place differs" "(unchanged)" "$W/a.out"
cmp -s "$W/a-before.conf" "$AR/etc/pacman.conf" && ok "apply leaves that pacman.conf as it is" || bad "apply leaves that pacman.conf as it is" "$(diff "$W/a-before.conf" "$AR/etc/pacman.conf" | head -6)"
[ -e "$AR/etc/pacman.conf.omk-bak" ] && bad "no .omk-bak for a file that did not change" || ok "no .omk-bak for a file that did not change"
sed 's|^Server = https://pkgs.omarchy.org/stable/|Server = https://pkgs.omarchy.org/edge/|' "$W/a-before.conf" > "$AR/etc/pacman.conf"
OMK_UPDATE_TEST_ROOT="$AR" OMK_PACMAN_TEMPLATES="$REPO/rootfs/config/pacman/omarchy-aarch64" bash "$PM" apply stable > "$W/a2.out" 2>&1
infile "a real change of the sources is still applied" "previous files are kept as .omk-bak" "$W/a2.out"
grep -q '^Server = https://pkgs.omarchy.org/stable/' "$AR/etc/pacman.conf" && ok "the stable server is back after a real change" || bad "the stable server is back after a real change"
# A root without cmp (diffutils is gone after the first install's kernel step): apply still compares.
NC=$W/nocmp-bin; rm -rf "$NC"; mkdir -p "$NC"
for t in bash sh env sed awk grep cat cp mv rm mkdir mktemp dirname basename date tr head tail cut wc id chmod sort uniq sha256sum shasum perl ls; do
  p=$(command -v "$t" 2>/dev/null) && [ -n "$p" ] && ln -sf "$p" "$NC/$t"
done
cp "$AR/etc/pacman.conf" "$W/nc-before.conf"
out=$(env PATH="$NC" OMK_UPDATE_TEST_ROOT="$AR" OMK_PACMAN_TEMPLATES="$REPO/rootfs/config/pacman/omarchy-aarch64" "$NC/bash" "$PM" apply stable 2>&1); rc=$?
eq "apply without cmp exits 0" "$rc" 0
hasnt "apply without cmp prints no 'command not found'" "$out" "not found"
has "apply without cmp sees the unchanged sources" "$out" "(unchanged)"
[ -e "$AR/etc/pacman.conf.omk-bak" ] && cmp -s "$AR/etc/pacman.conf.omk-bak" "$W/nc-before.conf" && bad "apply without cmp rewrote an unchanged pacman.conf" || ok "apply without cmp leaves an unchanged pacman.conf alone"
infile "setup-chroot.sh explains sway's capability line before the package transaction" "sway's package will print" "$REPO/rootfs/setup-chroot.sh"
# repair: only omarkable's lines go back; the sources (template, mirrors, repositories) stay exactly as they were.
mkdir -p "$GT/etc"
printf '[options]\nHoldPkg = pacman glibc\n\n[core]\nInclude = /etc/pacman.d/mirrorlist\n\n[omarchy]\nServer = https://example.invalid/$arch\n' > "$GT/etc/pacman.conf"
cp "$GT/etc/pacman.conf" "$W/repair-before.conf"
out=$(OMK_UPDATE_TEST_ROOT="$GT" bash "$PM" repair 2>&1); rc=$?
eq "repair exits 0" "$rc" 0
has "repair says it put the lines back" "$out" "omarkable's lines put back"
grep -v -e '^DisableSandbox' -e '^# omarkable' -e '^NoExtract' -e '^IgnorePkg' "$GT/etc/pacman.conf" | cmp -s - "$W/repair-before.conf" \
  && ok "repair changes nothing but omarkable's lines (no source switch)" || bad "repair changes nothing but omarkable's lines (no source switch)" "$(diff "$W/repair-before.conf" "$GT/etc/pacman.conf")"
for l in DisableSandboxFilesystem DisableSandboxSyscalls "NoExtract = boot/*" "IgnorePkg = linux-aarch64"; do
  grep -q "^$l" "$GT/etc/pacman.conf" && ok "repair adds $l (full mode)" || bad "repair adds $l (full mode)"
done
cp "$GT/etc/pacman.conf" "$W/repair-once.conf"
out=$(OMK_UPDATE_TEST_ROOT="$GT" bash "$PM" repair 2>&1)
cmp -s "$GT/etc/pacman.conf" "$W/repair-once.conf" && ok "a second repair changes nothing" || bad "a second repair changes nothing"

echo "--- omarchy update asks for a reboot only when this device needs one (never for omarkable's kernel)"
PS=$REPO/rootfs/shims/pacman
RH=$REPO/rootfs/config/user/omarchy/hooks/post-update.d/omarkable-reboot
RB=$W/reboot-bin; RW=$W/reboot; mkdir -p "$RB" "$RW/home" "$RW/modules/6.12.49-omarkable-test"
: > "$RW/modules/6.12.49-omarkable-test/modules.builtin"
# fakes for upstream's omarchy-update-restart: the running kernel, gum (logs the question, answers No),
# omarchy-i18n (prints the key), no Hyprland; the "real" pacman logs its arguments and owns nothing
# unless FAKE_OWNED=1
printf '#!/bin/sh\necho 6.12.49-omarkable-test\n' > "$RB/uname"
printf '#!/bin/sh\necho "gum $*" >> "%s"\nexit 1\n' "$RW/gum.log" > "$RB/gum"
printf '#!/bin/sh\necho "$1"\n' > "$RB/omarchy-i18n"
printf '#!/bin/sh\nexit 1\n' > "$RB/pgrep"
printf '#!/bin/sh\necho "real $*" >> "%s"\n[ "${FAKE_OWNED:-0}" = 1 ] && { echo "owned by linux 1-1"; exit 0; }\necho "error: No package owns $3" >&2; exit 1\n' "$RW/real.log" > "$RW/real-pacman"
chmod +x "$RB/uname" "$RB/gum" "$RB/omarchy-i18n" "$RB/pgrep" "$RW/real-pacman"
[ -x "$PS" ] && ok "the pacman shim is executable (setup-chroot links rootfs/shims/* into /usr/local/bin)" || bad "the pacman shim is executable"
restart_asks() {  # [extra env...]: what upstream's reboot phase asks, with the shim (or without: NOSHIM=1) on PATH
  rm -f "$RW/gum.log"; rm -rf "$RW/shimbin"; mkdir -p "$RW/shimbin"
  if [ "${NOSHIM:-0}" = 1 ]; then ln -s "$RW/real-pacman" "$RW/shimbin/pacman"; else ln -s "$PS" "$RW/shimbin/pacman"; fi
  env PATH="$RW/shimbin:$RB:$PATH" HOME="$RW/home" OMK_REAL_PACMAN="$RW/real-pacman" OMARCHY_KERNEL_MODULES_PATH="$RW/modules" "$@" \
    bash "$UPO/bin/omarchy-update-restart" --reboot-only >/dev/null 2>&1
  cat "$RW/gum.log" 2>/dev/null
}
if [ -n "$UPO" ]; then
  infile "upstream's reboot phase asks pacman who owns the running kernel's modules.builtin" \
    'pacman -Qo -- "$kernel_modules_path/$running_kernel/modules.builtin"' "$UPO/bin/omarchy-update-restart"
  infile "upstream's omarchy update calls its reboot phase by full path (no shim can stand in for it)" \
    '"$OMARCHY_PATH/bin/omarchy-update-restart" --reboot-only' "$UPO/bin/omarchy-update"
  python3 - "$UPO/bin/omarchy-update" <<'PY' && ok "upstream runs the post-update hooks before its reboot phase" || bad "upstream runs the post-update hooks before its reboot phase"
import sys
s = open(sys.argv[1]).read()
sys.exit(0 if 0 <= s.find("omarchy-hook post-update") < s.find('omarchy-update-restart" --reboot-only') else 1)
PY
  has "without the shim, a kernel outside pacman is 'updated' at every omarchy update (the bug)" "$(NOSHIM=1 restart_asks)" "update.kernelReboot"
  eq "omarkable's kernel (outside pacman): upstream's reboot phase asks nothing" "$(restart_asks)" ""
  eq "a kernel a package owns: nothing asked either (pacman answers)" "$(restart_asks FAKE_OWNED=1)" ""
  rm "$RW/modules/6.12.49-omarkable-test/modules.builtin"
  has "the running kernel's modules really gone: still asked" "$(restart_asks)" "update.kernelReboot"
  : > "$RW/modules/6.12.49-omarkable-test/modules.builtin"
  mkdir -p "$RW/home/.local/state/omarchy"; : > "$RW/home/.local/state/omarchy/reboot-required"
  has "a reboot-required state still asks (upstream's own reason)" "$(restart_asks)" "update.rebootRequired"
  rm -f "$RW/home/.local/state/omarchy/reboot-required"
fi
rm -f "$RW/real.log"
out=$(env OMK_REAL_PACMAN="$RW/real-pacman" PATH="$RB:$PATH" bash "$PS" -Syu --noconfirm 2>&1)
eq "the shim hands every other call to pacman unchanged" "$(cat "$RW/real.log")" "real -Syu --noconfirm"
rm -f "$RW/real.log"
out=$(env OMK_REAL_PACMAN="$RW/real-pacman" PATH="$RB:$PATH" OMARCHY_KERNEL_MODULES_PATH="$RW/modules" bash "$PS" -Qo -- /usr/bin/ls 2>&1); rc=$?
eq "a -Qo of another file is pacman's answer" "$rc:$(cat "$RW/real.log")" "1:real -Qo -- /usr/bin/ls"
mkdir -p "$RW/modules/6.1-other"; : > "$RW/modules/6.1-other/modules.builtin"
env OMK_REAL_PACMAN="$RW/real-pacman" PATH="$RB:$PATH" OMARCHY_KERNEL_MODULES_PATH="$RW/modules" bash "$PS" -Qo -- "$RW/modules/6.1-other/modules.builtin" >/dev/null 2>&1
eq "a kernel that is not running gets pacman's answer" "$?" 1
# the post-update hook: reboot-required only for what needs a restart here
RP=$W/rproc; mkdir -p "$RP/100"; ln -s "/usr/bin/sway" "$RP/100/exe"; : > "$RP/100/maps"
printf '#!/bin/sh\n[ "$1" = "-x" ] && [ "$2" = sway ] && echo 100\n' > "$RB/pgrep"
printf '#!/bin/sh\nif [ "$1" = --version ]; then echo "systemd 259 (${FAKE_SD_INST:-259.1-1-arch})"; echo +PAM; else echo "${FAKE_SD_RUN:-259.1-1-arch}"; fi\n' > "$RB/systemctl"
chmod +x "$RB/pgrep" "$RB/systemctl"
FM=$W/rfull; printf '#!/bin/sh\nexit 0\n' > "$FM"; chmod +x "$FM"
printf '[2026-12-20T10:00:00-0500] [ALPM] upgraded linux-firmware (1-1 -> 2-1)\n[2026-12-26T20:00:00-0500] [ALPM] upgraded glib2 (1-1 -> 2-1)\n' > "$W/pacman.log"
BOOT=$(python3 -c 'from datetime import datetime; print(int(datetime.strptime("2026-12-26T12:00:00-0500", "%Y-%m-%dT%H:%M:%S%z").timestamp()))')
STATE=$RW/home/.local/state/omarchy/reboot-required
hook() { env PATH="$RB:$PATH" HOME="$RW/home" OMK_PROC="$RP" OMK_BOOT_TIME="$BOOT" OMK_PACMAN_LOG="$W/pacman.log" OMK_FULL_MARK="$FM" "$@" bash "$RH" 2>&1; }
rm -f "$STATE"; out=$(hook)
[ ! -e "$STATE" ] && ok "hook: nothing that needs a restart changed (an old firmware upgrade, glib2 now): no reboot asked" || bad "hook: reboot asked for nothing ($out)"
out=$(hook FAKE_SD_RUN=258.2-1-arch)
[ -e "$STATE" ] && has "hook: systemd upgraded (running 258, installed 259): reboot-required set, with the reason" "$out" "systemd 258.2-1-arch is running" || bad "hook: systemd upgrade not noticed ($out)"
rm -f "$STATE"; out=$(hook FAKE_SD_RUN=258.2-1-arch OMK_FULL_MARK=/nonexistent)
[ ! -e "$STATE" ] && ok "hook: light mode never compares the reMarkable's systemd with the root's" || bad "hook: light mode asked for systemd ($out)"
rm -f "$STATE"; ln -sfn "/usr/bin/sway (deleted)" "$RP/100/exe"; out=$(hook)
[ -e "$STATE" ] && has "hook: sway replaced while it runs: reboot-required set" "$out" "sway was updated" || bad "hook: sway update not noticed ($out)"
rm -f "$STATE"; ln -sfn /usr/bin/sway "$RP/100/exe"; echo "ffff0000-ffff1000 r-xp 00000000 b3:03 123 /usr/lib/libc.so.6 (deleted)" > "$RP/100/maps"; out=$(hook)
[ -e "$STATE" ] && has "hook: the C library replaced: reboot-required set" "$out" "glibc" || bad "hook: glibc update not noticed ($out)"
rm -f "$STATE"; : > "$RP/100/maps"; echo "[2026-12-26T21:10:00-0500] [ALPM] upgraded linux-firmware-whence (2-1 -> 3-1)" >> "$W/pacman.log"; out=$(hook)
[ -e "$STATE" ] && has "hook: a firmware package changed since this boot: reboot-required set" "$out" "linux-firmware-whence" || bad "hook: firmware change not noticed ($out)"
printf '[2026-12-20T10:00:00-0500] [ALPM] upgraded linux-firmware (1-1 -> 2-1)\n' > "$W/pacman.log"
touch -t 202612200900 "$STATE"; out=$(hook)
[ ! -e "$STATE" ] && has "hook: a reboot-required from before this boot goes (the reboot happened)" "$out" "has happened" || bad "hook: stale reboot-required kept ($out)"
: > "$STATE"; out=$(hook)
[ -e "$STATE" ] && ok "hook: a reboot-required set during this boot (an Omarchy migration) stays" || bad "hook: fresh reboot-required removed ($out)"
grep -q "rootfs/shims/pacman" "$REPO/docs/update.md" && ok "docs/update.md covers the reboot question" || bad "docs/update.md covers the reboot question"

echo "--- the check never offers an older build: a newer branch build on the tablet stays"
g checkout -q main 2>/dev/null
pushall main
VM=$(ver)
# 1. The tablet runs a build of a branch the channel does not have (not in main's history), newer by
# its version number (seen on a tablet: v1.0.553 from a branch was offered main's v1.0.552).
g checkout -q -b wip/ahead && echo a > "$SRC/rootfs/config/omk-ahead" && g add -A && g commit -q -m "Ahead: a branch build"
VA=$(ver)
install_root "$VA"
g checkout -q main
out=$(U check 2>&1); rc=$?
eq "check: a newer branch build is not offered main's older build (exit 1)" "$rc" 1
hasnt "check: no 'update available' for an older head" "$out" "update available"
has "check: says the installed build is from another branch and not older" "$out" "no update: the installed $VA is a build from another branch, not older than channel main ($VM)"
has "check: names the deliberate way back" "$out" "omarkable update --channel main"
infile "check: records that the installed version is ahead" "LAST_CHECK_RESULT=ahead" "$UPD/state.env"
eq "check: the bar shows no update notice" "$(U bar 2>&1)" ""
has "status: the last check says the installed version is newer" "$(U status 2>&1)" "the installed version is newer than the channel"
out=$(U update --yes 2>&1 </dev/null); rc=$?
eq "update without --channel: exit 0, nothing done" "$rc" 0
eq "update without --channel never goes back to an older build" "$(cat "$S/VERSION")" "$VA"
has "update without --channel says why" "$out" "no update: the installed $VA"
out=$(U update --channel main --yes 2>&1 </dev/null); rc=$?
eq "a deliberate downgrade with --channel main works (exit 0)" "$rc" 0
eq "the deliberate downgrade installs main's build" "$(cat "$S/VERSION")" "$VM"
# 2. In the channel's history: the tablet followed wip/ahead, then the channel went back to main.
pushall wip/ahead
U channel wip/ahead >/dev/null 2>&1
out=$(U check 2>&1); rc=$?
eq "check: the branch head is an update over main's build (exit 0)" "$rc" 0
U update --yes >/dev/null 2>&1 </dev/null
eq "the branch build is installed" "$(cat "$S/VERSION")" "$VA"
U channel main >/dev/null 2>&1
out=$(U check 2>&1); rc=$?
eq "check: main's head, an ancestor of the installed build, is no update (exit 1)" "$rc" 1
has "check: says the installed build has every change of main and more" "$out" "no update: the installed $VA is newer than channel main ($VM); it has every change of main and more."
# 3. main moves past the branch build: a real update is offered again.
g merge -q --no-ff wip/ahead -m "Merge ahead: brings the branch" && pushall main
VN=$(ver)
out=$(U check 2>&1); rc=$?
eq "check: main past the branch build is an update again (exit 0)" "$rc" 0
has "check: names both versions" "$out" "update available: $(short "$VA") -> $(short "$VN") (channel main)"
# `omarkable update check` is the check too (users type it; the tablet's own command and the updater).
out=$(U update check 2>&1); rc=$?
eq "omarkable-update update check is the check (exit 0: an update waits)" "$rc" 0
has "update check prints the check's answer" "$out" "update available: $(short "$VA") -> $(short "$VN") (channel main)"
out=$(OMK_UPDATE_TEST_ROOT="$T" OMK_UPDATE_URL="file://$O" bash "$REPO/rootfs/bin/omarkable" update check 2>&1); rc=$?
eq "omarkable update check runs the check (exit 0)" "$rc" 0
hasnt "omarkable update check is no unknown option" "$out" "unknown option"
has "omarkable update check answers" "$out" "update available: $(short "$VA") -> $(short "$VN")"
infile "omarkable update check as the session user uses the check's own sudo rule (no PIN)" 'exec sudo /usr/local/bin/omarkable-update check' "$REPO/rootfs/bin/omarkable"
# 4. The version arithmetic: train first, then the commit count.
for c in "v1.0.870-aaaaaaa v1.0.855-f1c823b 0" "v1.0.855-f1c823b v1.0.870-aaaaaaa 1" "v1.0.1000-aaaaaaa v1.0.999-bbbbbbb 0" "v1.0.553-5fc768e v1.0.552-f42ca10 0" "v1.0.552-f42ca10 v1.0.553-5fc768e 1" "v1.1.2-aaaaaaa v1.0.900-bbbbbbb 0" "v1.0.10-aaaaaaa v1.0.9-bbbbbbb 0" "v1.0.9-aaaaaaa v1.0.9-bbbbbbb 1"; do
  set -- $c
  rc=$(bash -c 'eval "$1"; ver_higher "$2" "$3"; echo $?' _ "$(fn_of "$UPD_BIN" ver_num ver_higher)" "$1" "$2")
  eq "ver_higher $1 $2" "$rc" "$3"
done


echo "--- release tags are build numbers (v1.0.<build>): an older build updates to one, every screen shows the number"
for c in "v1.0.870-f1c823b 1.0.870" "v1.0.613-0abcdef-dirty 1.0.613" "unknown unknown" "v1.1.2.5-aaaaaaa 1.1.2.5" "v1.0.870 v1.0.870"; do
  set -- $c
  eq "ver_short $1" "$(bash -c 'eval "$1"; ver_short "$2"' _ "$(fn_of "$UPD_BIN" ver_short)" "$1")" "$2"
done
# fn_of takes exactly the function asked for, and a missing one fails instead of evaluating nothing
printf '%s\n' 'one() { echo one; }' 'echo SPILLED' 'two() {' '  echo two' '}' 'echo SPILLED' > "$W/fns.sh"
eq "fn_of: a one-line function is that line alone" "$(fn_of "$W/fns.sh" one)" "one() { echo one; }"
eq "fn_of: a function up to its closing brace" "$(fn_of "$W/fns.sh" two | tr '\n' '|')" "two() {|  echo two|}|"
fn_of "$W/fns.sh" three > "$W/fns.out"; rc=$?
eq "fn_of: a missing function fails (exit 1)" "$rc" 1
eq "fn_of: a missing function prints nothing" "$(cat "$W/fns.out")" ""
for f in ver_short ver_num ver_higher; do
  if fn_of "$UPD_BIN" "$f" | head -n 1 | grep -q "^$f()"; then ok "omarkable-update defines $f()"; else bad "omarkable-update defines $f()"; fi
done
# every short display agrees with the updater's ver_short: this test's short(), the host installer's
# omk_version_short and Settings' (omarkable-grid, Python)
for v in v1.0.870-f1c823b v1.0.613-0abcdef-dirty v1.1.2.5-aaaaaaa v1.0.870 unknown; do
  want=$(bash -c 'eval "$1"; ver_short "$2"' _ "$(fn_of "$UPD_BIN" ver_short)" "$v")
  eq "short() agrees with ver_short: $v" "$(short "$v")" "$want"
  eq "the host installer agrees with ver_short: $v" "$(bash -c '. "$1"; omk_version_short "$2"' _ "$REPO/host/payload.sh" "$v")" "$want"
  eq "Settings agrees with ver_short: $v" "$(python3 - "$REPO/rootfs/lib/omarkable_grid.py" "$v" <<'PY'
import ast, sys
fn = next(n for n in ast.parse(open(sys.argv[1], encoding="utf-8").read()).body
          if isinstance(n, ast.FunctionDef) and n.name == "omk_version_short")
ns = {}
exec(compile(ast.Module(body=[fn], type_ignores=[]), "omarkable-grid", "exec"), ns)
print(ns["omk_version_short"](sys.argv[2]))
PY
)" "$want"
done
g checkout -q main 2>/dev/null
VOLD=$(ver)
install_root "$VOLD"
echo r > "$SRC/rootfs/config/omk-release" && g add -A && g commit -q -m "Release: a change" && pushall main
VR=$(ver); RTAG=v$(cd "$SRC" && bash tools/version.sh --id)
g tag "$RTAG" main && g push -q "$O" "$RTAG" 2>/dev/null
out=$(U update --channel "$RTAG" --yes 2>&1 </dev/null); rc=$?
eq "an older build updates to a release tag named by its build number (exit 0)" "$rc" 0
eq "the release tag's build is installed" "$(cat "$S/VERSION")" "$VR"
has "the update names the release by number" "$out" "Updated to omarkable $(short "$VR")."
out=$(printf 'Close\n' | U tui 2>&1)
has "TUI: Installed is omarkable 1.0.<build>" "$out" "Installed    omarkable $(short "$VR")"
has "TUI: the Details line keeps the whole version" "$out" "Details      $VR"
has "TUI: the rollback is named by number" "$out" "Roll back to $(short "$VOLD")"
eq "TUI: the Rollback line is the number alone" "$(printf '%s\n' "$out" | grep '^  Rollback ' | head -n 1)" "  Rollback     omarkable $(short "$VOLD")"
out=$(printf 'n\n' | U update --rollback 2>&1); rc=$?
has "the rollback asks by number alone" "$out" "Roll back to omarkable $(short "$VOLD") now?"
eq "a declined rollback changes nothing" "$(cat "$S/VERSION")" "$VR"
out=$(U update --rollback --yes 2>&1 </dev/null); rc=$?
eq "the rollback from a release tag works (exit 0)" "$rc" 0
eq "the rollback brings the older build back" "$(cat "$S/VERSION")" "$VOLD"
has "the rollback names the build by number" "$out" "Now at omarkable $(short "$VOLD")."

echo "--- a commit that changes no file a tablet installs is never offered (a docs-only publish keeps the build number)"
# tools/publish-public.sh --docs-only: README.md and docs/ on top of the release, NBASE one less so the
# build number stays (public 1.0.1215 tablets were offered "1.0.1215 -> 1.0.1215" for its README commit).
g checkout -q main 2>/dev/null
echo 100 > "$SRC/NBASE" && echo r2 > "$SRC/rootfs/config/omk-release" && g add -A && g commit -q -m "Release: NBASE" && pushall main
VD0=$(ver)
install_root "$VD0"
: > "$W/apply.log"
docs_commit() { # NBASE-DELTA MESSAGE PATH...: one commit changing PATH(s), NBASE moved by DELTA
  local d=$1 m=$2 p; shift 2
  for p in "$@"; do mkdir -p "$SRC/$(dirname "$p")"; echo "$m" >> "$SRC/$p"; done
  echo $(($(cat "$SRC/NBASE") + d)) > "$SRC/NBASE"
  g add -A && g commit -q -m "$m" && pushall main
}
docs_commit -1 "Documentation for the release" README.md docs/guide/updates.md docs/img/readme/x.png
VD1=$(ver)
eq "a docs-only publish keeps the build number" "$(short "$VD1")" "$(short "$VD0")"
out=$(U check 2>&1); rc=$?
eq "check: a docs-only head is no update (exit 1)" "$rc" 1
hasnt "check: no 'update available' for a docs-only head" "$out" "update available"
has "check: up to date, the installed version as it is" "$out" "up to date: omarkable $(short "$VD0") (channel main)"
infile "check: records current" "LAST_CHECK_RESULT=current" "$UPD/state.env"
eq "check: nothing is recorded as available" "$(sed -n 's/^AVAILABLE=//p' "$UPD/state.env")" ""
eq "bar: no notice" "$(U bar 2>&1)" ""
has "status --json: up to date, nothing available" "$(U status --json)" "\"last_result\":\"current\",\"available\":\"\""
infile "the changelog says the commits change no file the tablet installs" "change no file this tablet installs" "$UPD/changelog.txt"
infile "the changelog still lists them" "Documentation for the release" "$UPD/changelog.txt"
out=$(printf 'Close\n' | U tui 2>&1)
hasnt "TUI: no Update now for a docs-only head" "$out" "Update now to"
hasnt "TUI: nothing is ready to install" "$out" "ready to install"
has "TUI: the last check says up to date" "$out" "up to date"
out=$(U update --yes 2>&1 </dev/null); rc=$?
eq "update --yes on a docs-only head: exit 0" "$rc" 0
has "update --yes: already up to date" "$out" "Already up to date"
eq "update --yes: the installed version stays (the version shown is the release's)" "$(cat "$S/VERSION")" "$VD0"
eq "update --yes: nothing applied" "$(cat "$W/apply.log")" ""
[ ! -d "$UPD/rollback" ] && ok "update --yes: the kept rollback is not replaced" || bad "update --yes: the kept rollback is not replaced"
docs_commit -1 "Tools: a publishing note" tools/publish-note.txt host/note.txt
out=$(U check 2>&1); rc=$?
eq "check: tools/ and host/ changes are no update either (exit 1)" "$rc" 1
# a file the tablet installs (the kernel pin) with the build number kept: offered
docs_commit -1 "Kernel: a new pin" full/kernel-pin.env
VD2=$(ver)
out=$(U check 2>&1); rc=$?
eq "check: a kernel pin change is offered (exit 0)" "$rc" 0
has "check: names the versions" "$out" "update available: $(short "$VD0") -> $(short "$VD2") (channel main)"
U update --yes >/dev/null 2>&1 </dev/null
eq "the kernel pin change installs" "$(cat "$S/VERSION")" "$VD2"
# a newer build number is a new release: offered even when it changes no installed file
docs_commit 0 "Documentation, next build" docs/more.md
VD3=$(ver)
out=$(U check 2>&1); rc=$?
eq "check: a newer build number is offered (exit 0)" "$rc" 0
has "check: names the newer build" "$out" "update available: $(short "$VD2") -> $(short "$VD3") (channel main)"
# the check, the update and the changelog agree with the updater's own function
fn_of "$UPD_BIN" tablet_files_same | head -n 1 | grep -q '^tablet_files_same()' && ok "omarkable-update defines tablet_files_same()" || bad "omarkable-update defines tablet_files_same()"

echo "--- a head that moves a submodule (upstream/omarchy: an Omarchy bump) is fetched on the first try"
# The repository pins Omarchy as a submodule, and the cache's checkout has .gitmodules (cone mode
# keeps top-level files). git fetch's default submodule recursion then tried the never-initialized
# submodule for every fetched commit that moved its gitlink, and failed the fetch ("Could not access
# submodule"): the first check after such a release failed (seen on the tablet, 2026-12-31).
printf '[submodule "upstream/omarchy"]\n\tpath = upstream/omarchy\n\turl = https://example.invalid/omarchy.git\n' > "$SRC/.gitmodules"
mkdir -p "$SRC/upstream/omarchy"
# the submodule's commits live only in Omarchy's repository (never in this one, nor in the cache)
om1=$(printf 'omarchy one\n' | git hash-object --stdin) om2=$(printf 'omarchy two\n' | git hash-object --stdin)
g update-index --add --cacheinfo 160000,"$om1",upstream/omarchy && g add .gitmodules && g commit -q -m "Upstream: Omarchy as a submodule" && pushall main
U check >/dev/null 2>&1
[ -f "$UPD/repo/.gitmodules" ] && ok "the cache's checkout has .gitmodules (as on a tablet)" || bad "the cache's checkout has .gitmodules (as on a tablet)"
g update-index --cacheinfo 160000,"$om2",upstream/omarchy && echo r3 >> "$SRC/rootfs/config/omk-release" &&
  g add rootfs/config/omk-release && g commit -q -m "Upstream: Omarchy bumped" && pushall main
VS=$(ver)
out=$(U check 2>&1); rc=$?
eq "check: a head that moves the submodule's commit is fetched (exit 0)" "$rc" 0
hasnt "check: no submodule error" "$out" "Could not access submodule"
has "check: the head is offered" "$out" "update available: $(short "$VD2") -> $(short "$VS") (channel main)"
echo "$pass passed, $fail failed"
[ "$fail" = 0 ]

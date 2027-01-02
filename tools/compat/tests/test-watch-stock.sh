#!/bin/bash
# Tests of tools/compat/watch-stock.sh with a fake bucket listing, fetch, compatibility check, offline
# checks and linux-imx-rm listing (no network, no reMarkable file). Run: bash tools/compat/tests/test-watch-stock.sh
# WATCH_SCRIPT=<path> runs them against another copy of the watcher (a red run against an older one).
set -u
here=$(cd "$(dirname "$0")" && pwd -P)
WS=${WATCH_SCRIPT:-$here/../watch-stock.sh}
W0=$(mktemp -d "${TMPDIR:-/tmp}/omk-watch-test.XXXXXX") || exit 1
trap 'rm -rf "$W0"' EXIT
pass=0 fail=0
ok() { pass=$((pass + 1)); echo "ok   $1"; }
bad() { fail=$((fail + 1)); echo "FAIL $1"; [ -n "${2:-}" ] && sed 's/^/     | /' "$2"; }
S=$W0/stock; R=$W0/repo
mkdir -p "$S/3.29.1.0/root" "$R/full"
echo "3.29.1.0 6.12.49+git-x aaa bbb" > "$R/full/stock-bases.txt"
# the listing: key<TAB>etag<TAB>size (rm-releases.py --keys)
cat > "$W0/list" <<EOF
remarkable-production-image-3.29.1.0-ferrari-public.swu	e1	100
beta/remarkable-production-image-3.29.1.0-ferrari-public.swu	e1	100
beta/remarkable-production-image-3.30.0.111-chiappa-public.swu	x	1
remarkable-production-image-3.30.0.119-rm1-public.swu	x	1
beta/remarkable-production-image-3.28.0.172-ferrari-public.swu	e0	90
beta/remarkable-production-image-3.30.0.121-ferrari-public.swu	e121	200
beta/remarkable-production-image-3.30.0.117-ferrari-public.swu	e117	200
remarkable-ct-prototype-image-3.16.2.3-ferrari-public.swu	ect	80
EOF
# fake fetch: makes the release tree (a 6.18 kernel), logs its call; FAIL_FETCH=1 fails (network), =3 bad signature
cat > "$W0/fetch" <<'EOF'
#!/bin/bash
echo "fetch $*" >> "$OMK_STOCK_DIR/calls"
[ "${FAIL_FETCH:-0}" = 1 ] && { echo "curl: (22) The requested URL returned error: 503"; exit 1; }
[ "${FAIL_FETCH:-0}" = 3 ] && { echo "SIGNATURE FAILED: sw-description of $1 does not verify"; exit 3; }
mkdir -p "$OMK_STOCK_DIR/$1/root/lib/modules/6.18.37+git-imx8mm-ferrari-geeacdf30f024"
EOF
cat > "$W0/compat" <<'EOF'
#!/bin/bash
echo "compat $*" >> "$OMK_STOCK_DIR/calls"
if [ "${COMPAT_PASS:-0}" = 1 ]; then echo "COMPAT_RESULT=PASS"; exit 0; fi
echo "[work      ] kernel: a new kernel series"
echo "COMPAT_RESULT=GAPS 2: kernel=work, bootloader=device"; exit 1
EOF
cat > "$W0/checks" <<'EOF'
#!/bin/bash
echo "checks $*" >> "$OMK_STOCK_DIR/calls"
[ "${CHECKS_NONE:-0}" = 1 ] && exit 0
if [ "${CHECKS_FIND:-0}" = 1 ]; then echo "CHECK bootloader: FINDING a new imx-boot"; echo "CHECKS_RESULT=FINDINGS 1: bootloader"
else echo "CHECK busybox: OK"; echo "CHECKS_RESULT=PASS"; fi
EOF
printf '#!/bin/bash\nprintf "%%s\\trefs/heads/%%s\\n" 4e2d rmpp_6.12.49_v3.29.x ${KSRC:+5f3e $KSRC}\n' > "$W0/lsremote"
# a lister that fails the way the network (4) or a changed endpoint (5) does
printf '#!/bin/bash\necho "rm-releases: reMarkable'"'"'s update bucket could not be reached: timed out" >&2; exit ${LIST_RC:-4}\n' > "$W0/badlist"
chmod +x "$W0/fetch" "$W0/compat" "$W0/checks" "$W0/lsremote" "$W0/badlist"
run() { OMK_STOCK_DIR=$S OMK_WATCH_REPO=$R OMK_WATCH_LIST=$W0/list OMK_WATCH_FETCH=$W0/fetch OMK_WATCH_COMPAT=$W0/compat \
  OMK_WATCH_CHECKS=$W0/checks OMK_WATCH_LSREMOTE=$W0/lsremote bash "$WS" > "$W0/out" 2>&1; echo $? > "$W0/rc"; }
runbad() { OMK_WATCH_RELEASES=$W0/badlist run; }

# 1. the newest beta ferrari release: fetched as beta, checked against 3.29.1.0 (compat and the offline
#    checks), reported once; an older beta of the cycle, older releases, other devices and the old
#    ct-prototype line ignored
run
if [ "$(cat "$W0/rc")" = 0 ] && grep -q '^NEW reMarkable 3.30.0.121 (beta): FINDINGS; compat GAPS 2: kernel=work, bootloader=device; checks PASS; kernel source not published yet' "$W0/out" \
   && [ "$(wc -l < "$W0/out" | tr -d ' ')" = 1 ] && grep -qx 'fetch 3.30.0.121 beta' "$S/calls" && grep -q "compat --old $S/3.29.1.0 --new $S/3.30.0.121" "$S/calls" \
   && grep -qx 'checks 3.30.0.121 3.29.1.0' "$S/calls" \
   && ! grep -q '3.28.0.172\|chiappa\|3.30.0.119\|3.30.0.117\|3.16.2.3' "$S/calls" && grep -q 'not published yet' "$S/watch/report-3.30.0.121.txt" \
   && grep -qx 'RESULT=FINDINGS' "$S/watch/report-3.30.0.121.txt" && grep -qx result=OK "$S/watch/status.env"; then ok "a new beta ferrari release is fetched, checked (compat and offline checks) and reported in one line"
else bad "new release report" "$W0/out"; cat "$S/calls" 2>/dev/null; fi
# 2. the next run: quiet, nothing fetched again
: > "$S/calls"; run
if [ ! -s "$W0/out" ] && [ ! -s "$S/calls" ]; then ok "the next run is quiet"; else bad "second run not quiet" "$W0/out"; fi
# 3. the same version reaches production as the same file: said once, nothing fetched
printf 'remarkable-production-image-3.30.0.121-ferrari-public.swu\te121\t200\n' >> "$W0/list"
: > "$S/calls"; run; o1=$(cat "$W0/out"); run; o2=$(cat "$W0/out")
if printf '%s' "$o1" | grep -q '^NEW reMarkable 3.30.0.121 (production): FINDINGS; the same file as the beta release checked before' \
   && [ ! -s "$S/calls" ] && [ -z "$o2" ]; then ok "a checked beta promoted to production is said once, without a new download"
else bad "promotion" "$W0/out"; printf '%s\n--\n%s\n' "$o1" "$o2"; cat "$S/calls"; fi
# 3b. a promotion under another ETag: compared by sha256 (same: said with the earlier result; different: FINDINGS)
printf '#!/bin/bash\necho "samefile $*" >> "$OMK_STOCK_DIR/calls"; exit ${SAME_RC:-0}\n' > "$W0/samefile"; chmod +x "$W0/samefile"
printf 'beta/remarkable-production-image-3.30.0.130-ferrari-public.swu\te130\t200\n' >> "$W0/list"; run
printf 'remarkable-production-image-3.30.0.130-ferrari-public.swu\te130-other\t200\n' >> "$W0/list"
: > "$S/calls"; OMK_WATCH_SAMEFILE=$W0/samefile run; o1=$(cat "$W0/out"); c1=$(cat "$S/calls")
printf 'beta/remarkable-production-image-3.30.0.140-ferrari-public.swu\te140\t200\n' >> "$W0/list"; run
printf 'remarkable-production-image-3.30.0.140-ferrari-public.swu\te140-other\t201\n' >> "$W0/list"
SAME_RC=1 OMK_WATCH_SAMEFILE=$W0/samefile run; o2=$(cat "$W0/out")
if printf '%s' "$o1" | grep -q '^NEW reMarkable 3.30.0.130 (production): FINDINGS; the same file as the beta release checked before (the same sha256' \
   && [ "$c1" = 'samefile 3.30.0.130 remarkable-production-image-3.30.0.130-ferrari-public.swu' ] \
   && printf '%s' "$o2" | grep -q '^NEW reMarkable 3.30.0.140 (production): FINDINGS; the production file differs from the beta file'; then
  ok "a promotion under another ETag is compared by sha256"; else bad "promotion by sha256" "$W0/out"; printf '%s\n--\n%s\n' "$o1" "$o2"; cat "$S/calls"; fi
# 4. a newer production release that passes compat and every offline check, its kernel source published
printf 'remarkable-production-image-3.30.1.5-ferrari-public.swu\te305\t210\n' >> "$W0/list"
: > "$S/calls"; COMPAT_PASS=1 run
if grep -q '^NEW reMarkable 3.30.1.5 (production): PASS; every offline check passed' "$W0/out" && grep -qx 'fetch 3.30.1.5 production' "$S/calls"; then
  ok "a passing production release says PASS"; else bad "passing release" "$W0/out"; fi
if grep -q '^NEW reMarkable 3.30.1.5 (production): PASS; .*after one device start: add its stock-bases row and run tools/image/release.sh add-tested-os 3.30.1.5 --execute' "$W0/out"; then
  ok "a passing release names the one command that adds it to the image index's tested list"; else bad "PASS line without the add-tested-os command" "$W0/out"; fi
# 4b. compat passes but an offline check finds something: FINDINGS
printf 'beta/remarkable-production-image-3.30.2.1-ferrari-public.swu\te321\t210\n' >> "$W0/list"
COMPAT_PASS=1 CHECKS_FIND=1 run
if grep -q '^NEW reMarkable 3.30.2.1 (beta): FINDINGS; compat PASS; checks FINDINGS 1: bootloader' "$W0/out"; then
  ok "an offline check finding makes the release FINDINGS"; else bad "check finding" "$W0/out"; fi
# 4c. another channel (a new ct-prototype build, a new folder) is watched like the others
printf 'remarkable-ct-prototype-image-3.31.0.7-ferrari-public.swu\tect2\t80\nqa/remarkable-production-image-3.31.0.8-ferrari-public.swu\teqa\t80\n' >> "$W0/list"
: > "$S/calls"; COMPAT_PASS=1 run
if grep -q '^NEW reMarkable 3.31.0.7 (ct-prototype): PASS' "$W0/out" && grep -q '^NEW reMarkable 3.31.0.8 (qa/production): PASS' "$W0/out" \
   && grep -qx 'fetch 3.31.0.7 ct-prototype' "$S/calls" && grep -qx 'fetch 3.31.0.8 qa/production' "$S/calls"; then
  ok "every channel of the bucket is watched (ct-prototype, a new folder)"; else bad "other channels" "$W0/out"; cat "$S/calls"; fi
# 4d. a ferrari file of an unknown shape: one NOTE line, once
printf 'ferrari/manifest-3.32.json\tem\t5\n' >> "$W0/list"
run; o1=$(cat "$W0/out"); run; o2=$(cat "$W0/out")
if printf '%s' "$o1" | grep -q "^NOTE: reMarkable's update bucket has a Paper Pro file the watcher cannot read: ferrari/manifest-3.32.json" && [ -z "$o2" ]; then
  ok "a Paper Pro file of an unknown shape is noted once"; else bad "unknown shape" "$W0/out"; printf '%s\n--\n%s\n' "$o1" "$o2"; fi
# 5. a failed download (network): quiet on the first run, said on the second, quiet after; reported when it works
printf 'remarkable-production-image-3.31.1.2-ferrari-public.swu\te312\t220\n' >> "$W0/list"
FAIL_FETCH=1 run; o1=$(cat "$W0/out"); FAIL_FETCH=1 run; o2=$(cat "$W0/out"); FAIL_FETCH=1 run; o3=$(cat "$W0/out")
KSRC=rmpp_6.18.37_v3.31.x run; o4=$(cat "$W0/out")
if [ -z "$o1" ] && printf '%s' "$o2" | grep -q '^FAIL: fetching reMarkable 3.31.1.2 (production) failed: curl: (22)' && [ -z "$o3" ] \
   && printf '%s' "$o4" | grep -q '^NEW reMarkable 3.31.1.2 (production): FINDINGS; .*kernel source rmpp_6.18.37_v3.31.x published' \
   && printf '%s' "$o4" | grep -q '^RECOVERED: reMarkable 3.31.1.2 downloads again'; then
  ok "a failed download is said once from its 2nd run in a row, then the release when it works"
else bad "failed fetch once" "$W0/out"; printf '%s\n--\n%s\n--\n%s\n--\n%s\n' "$o1" "$o2" "$o3" "$o4"; fi
# 5a. a release that does not verify: said at once, once
printf 'remarkable-production-image-3.31.2.0-ferrari-public.swu\te320\t220\n' >> "$W0/list"
FAIL_FETCH=3 run; o1=$(cat "$W0/out"); FAIL_FETCH=3 run; o2=$(cat "$W0/out")
if printf '%s' "$o1" | grep -q '^FAIL: reMarkable 3.31.2.0 (production) did not verify' && [ -z "$o2" ]; then
  ok "a signature failure is said at once, once"; else bad "signature failure" "$W0/out"; printf '%s\n--\n%s\n' "$o1" "$o2"; fi
grep -v '3.31.2.0' "$W0/list" > "$W0/list.x"; mv "$W0/list.x" "$W0/list"; run
# 5b. a run that is just starting holds the lock before its pid is written: another run leaves it alone
printf 'remarkable-production-image-3.31.3.0-ferrari-public.swu\te330\t220\n' >> "$W0/list"
mkdir "$S/watch/lock"; : > "$S/calls"; run
if [ ! -s "$W0/out" ] && [ ! -s "$S/calls" ] && [ -d "$S/watch/lock" ]; then ok "a fresh lock without its pid yet is held"; else bad "fresh lock taken over" "$W0/out"; fi
rmdir "$S/watch/lock"; run
# 5c. the bucket unreachable: quiet once, said on the 2nd run, quiet on the 3rd, one RECOVERED line after
runbad; o1=$(cat "$W0/out"); runbad; o2=$(cat "$W0/out"); runbad; o3=$(cat "$W0/out"); run; o4=$(cat "$W0/out"); run; o5=$(cat "$W0/out")
if [ -z "$o1" ] && printf '%s' "$o2" | grep -q "^FAIL: the watcher could not list reMarkable's update bucket" && [ -z "$o3" ] \
   && printf '%s' "$o4" | grep -q "^RECOVERED: the watcher reads reMarkable's update bucket again" && [ -z "$o5" ] \
   && grep -qx result=OK "$S/watch/status.env"; then ok "an unreachable bucket is said once from its 2nd run, and its recovery once"
else bad "bucket unreachable" "$W0/out"; printf '%s\n--\n%s\n--\n%s\n--\n%s\n--\n%s\n' "$o1" "$o2" "$o3" "$o4" "$o5"; fi
# 5d. a changed endpoint: said at once, once; a blip that clears before its 2nd run says nothing
LIST_RC=5 runbad; o1=$(cat "$W0/out"); LIST_RC=5 runbad; o2=$(cat "$W0/out"); run
runbad; o3=$(cat "$W0/out"); run; o4=$(cat "$W0/out")
if printf '%s' "$o1" | grep -q "^FAIL: reMarkable's update bucket answered differently, the endpoint may have changed" && [ -z "$o2" ] \
   && [ -z "$o3" ] && [ -z "$o4" ]; then ok "a changed endpoint is said at once, once; a one-run blip stays quiet"
else bad "endpoint changed" "$W0/out"; printf '%s\n--\n%s\n--\n%s\n--\n%s\n' "$o1" "$o2" "$o3" "$o4"; fi
# 5e. a check that gives no result is a failure of the watch, said at once
printf 'beta/remarkable-production-image-3.32.0.1-ferrari-public.swu\te3201\t230\n' >> "$W0/list"
CHECKS_NONE=1 run
if grep -q '^FAIL: the offline checks of 3.32.0.1 gave no result' "$W0/out"; then ok "offline checks without a result are said"; else bad "checks without result" "$W0/out"; fi
# 5f. a run that stops early (the bucket unreachable) re-checked nothing: no RECOVERED for an open failure
runbad; o1=$(cat "$W0/out"); CHECKS_NONE=1 run; o2=$(cat "$W0/out")
if ! printf '%s' "$o1" | grep -q RECOVERED && [ -z "$o2" ]; then ok "an early stop says no recovery it did not check"
else bad "recovery on an early stop" "$W0/out"; printf '%s\n--\n%s\n' "$o1" "$o2"; fi
# 6. an older watcher's seen.txt (plain versions): the release it reported stays quiet
S2=$W0/stock2; mkdir -p "$S2/3.29.1.0/root" "$S2/watch"; echo 3.30.0.121 > "$S2/watch/seen.txt"
head -n 8 "$W0/list" > "$W0/list2"
OMK_STOCK_DIR=$S2 OMK_WATCH_REPO=$R OMK_WATCH_LIST=$W0/list2 OMK_WATCH_FETCH=$W0/fetch OMK_WATCH_COMPAT=$W0/compat \
  OMK_WATCH_CHECKS=$W0/checks OMK_WATCH_LSREMOTE=$W0/lsremote bash "$WS" > "$W0/out" 2>&1
if [ ! -s "$W0/out" ] && [ ! -s "$S2/calls" ] && grep -qx 'beta 3.30.0.121 -' "$S2/watch/seen.txt"; then
  ok "an older watcher's seen.txt keeps its release quiet"; else bad "legacy seen.txt" "$W0/out"; cat "$S2/watch/seen.txt"; fi
# 7. no extracted baseline: one FAIL line, exit 0
rm -rf "$S/3.29.1.0"; run
if [ "$(cat "$W0/rc")" = 0 ] && grep -q '^FAIL: the stock watcher has no extracted supported release 3.29.1.0' "$W0/out"; then ok "no baseline: one FAIL line, exit 0"
else bad "no baseline" "$W0/out"; fi
echo "$pass passed, $fail failed"
[ "$fail" = 0 ]

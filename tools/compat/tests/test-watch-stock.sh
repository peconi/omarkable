#!/bin/bash
# Tests of tools/compat/watch-stock.sh with a fake bucket listing, fetch, compatibility check and
# linux-imx-rm listing (no network, no reMarkable file). Run: bash tools/compat/tests/test-watch-stock.sh
set -u
here=$(cd "$(dirname "$0")" && pwd -P)
W0=$(mktemp -d "${TMPDIR:-/tmp}/omk-watch-test.XXXXXX") || exit 1
trap 'rm -rf "$W0"' EXIT
pass=0 fail=0
ok() { pass=$((pass + 1)); echo "ok   $1"; }
bad() { fail=$((fail + 1)); echo "FAIL $1"; [ -n "${2:-}" ] && sed 's/^/     | /' "$2"; }
S=$W0/stock; R=$W0/repo
mkdir -p "$S/3.29.1.0/root" "$R/full"
echo "3.29.1.0 6.12.49+git-x aaa bbb" > "$R/full/stock-bases.txt"
cat > "$W0/list" <<EOF
remarkable-production-image-3.29.1.0-ferrari-public.swu
beta/remarkable-production-image-3.29.1.0-ferrari-public.swu
beta/remarkable-production-image-3.30.0.111-chiappa-public.swu
remarkable-production-image-3.30.0.119-rm1-public.swu
beta/remarkable-production-image-3.28.0.172-ferrari-public.swu
beta/remarkable-production-image-3.30.0.121-ferrari-public.swu
beta/remarkable-production-image-3.30.0.117-ferrari-public.swu
EOF
# fake fetch: makes the release tree (a 6.18 kernel), logs its call; FAIL_FETCH=1 fails
cat > "$W0/fetch" <<'EOF'
#!/bin/bash
echo "fetch $*" >> "$OMK_STOCK_DIR/calls"
[ "${FAIL_FETCH:-0}" = 1 ] && { echo "curl: (22) The requested URL returned error: 403"; exit 1; }
mkdir -p "$OMK_STOCK_DIR/$1/root/lib/modules/6.18.37+git-imx8mm-ferrari-geeacdf30f024"
EOF
cat > "$W0/compat" <<'EOF'
#!/bin/bash
echo "compat $*" >> "$OMK_STOCK_DIR/calls"
if [ "${COMPAT_PASS:-0}" = 1 ]; then echo "COMPAT_RESULT=PASS"; exit 0; fi
echo "[work      ] kernel: a new kernel series"
echo "COMPAT_RESULT=GAPS 2: kernel=work, bootloader=device"; exit 1
EOF
printf '#!/bin/bash\nprintf "%%s\\trefs/heads/%%s\\n" 4e2d rmpp_6.12.49_v3.29.x ${KSRC:+5f3e $KSRC}\n' > "$W0/lsremote"
chmod +x "$W0/fetch" "$W0/compat" "$W0/lsremote"
run() { OMK_STOCK_DIR=$S OMK_WATCH_REPO=$R OMK_WATCH_LIST=$W0/list OMK_WATCH_FETCH=$W0/fetch OMK_WATCH_COMPAT=$W0/compat \
  OMK_WATCH_LSREMOTE=$W0/lsremote bash "$here/../watch-stock.sh" > "$W0/out" 2>&1; echo $? > "$W0/rc"; }

# 1. the newest beta ferrari release: fetched as beta, checked against 3.29.1.0, reported once with the kernel
#    source state; an older beta of the cycle (3.30.0.117), older (3.28) and other devices (chiappa, rm1) ignored
run
if [ "$(cat "$W0/rc")" = 0 ] && grep -q '^NEW reMarkable 3.30.0.121 (beta): GAPS 2: kernel=work, bootloader=device; kernel source not published yet' "$W0/out" \
   && [ "$(wc -l < "$W0/out" | tr -d ' ')" = 1 ] && grep -qx 'fetch 3.30.0.121 beta' "$S/calls" && grep -q "compat --old $S/3.29.1.0 --new $S/3.30.0.121" "$S/calls" \
   && ! grep -q '3.28.0.172\|chiappa\|3.30.0.119\|3.30.0.117' "$S/calls" && grep -q 'not published yet' "$S/watch/report-3.30.0.121.txt" \
   && grep -qx result=OK "$S/watch/status.env"; then ok "a new beta ferrari release is fetched, checked and reported in one line"
else bad "new release report" "$W0/out"; cat "$S/calls" 2>/dev/null; fi
# 2. the next run: quiet, nothing fetched again
: > "$S/calls"; run
if [ ! -s "$W0/out" ] && [ ! -s "$S/calls" ]; then ok "the next run is quiet"; else bad "second run not quiet" "$W0/out"; fi
# 3. the same version appears in production (and the kernel source is out): not reported again
echo "remarkable-production-image-3.30.0.121-ferrari-public.swu" >> "$W0/list"; run
if [ ! -s "$W0/out" ]; then ok "a seen version is not reported again when it reaches production"; else bad "seen version again" "$W0/out"; fi
# 4. a newer production release that passes, with its kernel source published
echo "remarkable-production-image-3.30.1.5-ferrari-public.swu" >> "$W0/list"
: > "$S/calls"; COMPAT_PASS=1 run
if grep -q '^NEW reMarkable 3.30.1.5 (production): PASS against 3.29.1.0, supported with no change' "$W0/out" && grep -qx 'fetch 3.30.1.5 production' "$S/calls"; then
  ok "a passing production release says PASS"; else bad "passing release" "$W0/out"; fi
if grep -q '^NEW reMarkable 3.30.1.5 (production): PASS .*after one device start: add its stock-bases row and run tools/image/release.sh add-tested-os 3.30.1.5 --execute' "$W0/out"; then
  ok "a passing release names the one command that adds it to the image index's tested list"; else bad "PASS line without the add-tested-os command" "$W0/out"; fi
# 5. a failed fetch: said once, retried each run, quiet while it fails the same way, reported when it works
echo "remarkable-production-image-3.31.0.2-ferrari-public.swu" >> "$W0/list"
FAIL_FETCH=1 run; o1=$(cat "$W0/out"); FAIL_FETCH=1 run; o2=$(cat "$W0/out")
KSRC=rmpp_6.18.37_v3.31.x run; o3=$(cat "$W0/out")
if printf '%s' "$o1" | grep -q '^FAIL: fetching reMarkable 3.31.0.2 (production) failed: curl: (22)' && [ -z "$o2" ] \
   && printf '%s' "$o3" | grep -q '^NEW reMarkable 3.31.0.2 (production): GAPS 2.*source rmpp_6.18.37_v3.31.x published'; then
  ok "a failed fetch is said once, then reported when it works (with the published kernel source)"
else bad "failed fetch once" "$W0/out"; printf '%s\n--\n%s\n--\n%s\n' "$o1" "$o2" "$o3"; fi
# 5b. a run that is just starting holds the lock before its pid is written: another run leaves it alone
echo "remarkable-production-image-3.31.1.0-ferrari-public.swu" >> "$W0/list"
mkdir "$S/watch/lock"; : > "$S/calls"; run
if [ ! -s "$W0/out" ] && [ ! -s "$S/calls" ] && [ -d "$S/watch/lock" ]; then ok "a fresh lock without its pid yet is held"; else bad "fresh lock taken over" "$W0/out"; fi
rmdir "$S/watch/lock"
# 5c. the same failure again is quiet; a second, new failure beside it is said
FAIL_FETCH=1 run; o1=$(cat "$W0/out")
FAIL_FETCH=1 run; o2=$(cat "$W0/out")
echo "remarkable-production-image-3.31.2.0-ferrari-public.swu" >> "$W0/list"
echo "beta/remarkable-production-image-3.32.0.1-ferrari-public.swu" >> "$W0/list"
FAIL_FETCH=1 run; o3=$(cat "$W0/out")
if printf '%s' "$o1" | grep -q '^FAIL: fetching reMarkable 3.31.1.0' && [ -z "$o2" ] && printf '%s' "$o3" | grep -q '3.32.0.1'; then
  ok "a repeated failure is quiet, a new one beside it is said"; else bad "failure dedupe" "$W0/out"; printf '%s\n--\n%s\n--\n%s\n' "$o1" "$o2" "$o3"; fi

# 6. no extracted baseline: one FAIL line, exit 0
rm -rf "$S/3.29.1.0"; run
if [ "$(cat "$W0/rc")" = 0 ] && grep -q '^FAIL: the stock watcher has no extracted supported release 3.29.1.0' "$W0/out"; then ok "no baseline: one FAIL line, exit 0"
else bad "no baseline" "$W0/out"; fi
echo "$pass passed, $fail failed"
[ "$fail" = 0 ]

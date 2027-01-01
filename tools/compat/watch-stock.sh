#!/bin/bash
# The daily watcher for new reMarkable Paper Pro (ferrari) releases (docs/compat.md, "The watcher").
# Runs on the arm64 build host (the FireFly) from a timer; quiet: prints nothing when nothing is new.
#
# For the newest ferrari release of each channel in reMarkable's public update bucket (production and
# beta), when it is newer than the newest release in full/stock-bases.txt and not reported before:
#   1. tools/compat/fetch-stock.sh downloads it, checks reMarkable's signature and extracts it;
#   2. tools/compat/stock-compat.py diffs every stock dependency against that supported release;
#   3. when the kernel changed: is reMarkable's source for it published (linux-imx-rm branch)? If
#      OMK_WATCH_KERNEL_HOOK names an executable, it runs with VERSION BRANCH (the candidate build);
#   4. writes $OMK_WATCH_DIR/report-VERSION.txt and one line to stdout:
#        NEW 3.30.0.121 (beta): PASS, supported with no change  |  GAPS n: kernel=work, ...
# State: $OMK_WATCH_DIR/seen.txt (one version per line), status.env (the last run: OK|FAIL, time).
# A failed step is reported once (FAIL line) and retried on the next run. Always exits 0.
#
# Test hooks: OMK_WATCH_LIST (a file with the bucket's keys, one per line, instead of the bucket),
# OMK_WATCH_FETCH, OMK_WATCH_COMPAT, OMK_WATCH_LSREMOTE (commands used instead of the real ones).
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
REPO=${OMK_WATCH_REPO:-$(cd "$here/../.." && pwd -P)}
STOCK=${OMK_STOCK_DIR:-$HOME/stock}
W=${OMK_WATCH_DIR:-$STOCK/watch}
BUCKET=${OMK_STOCK_BUCKET:-https://remarkable-software.s3.us-east-2.amazonaws.com}
FETCH=${OMK_WATCH_FETCH:-$here/fetch-stock.sh}
COMPAT=${OMK_WATCH_COMPAT:-python3 $here/stock-compat.py}
LSREMOTE=${OMK_WATCH_LSREMOTE:-git ls-remote --heads https://github.com/reMarkable/linux-imx-rm.git}
mkdir -p "$W" || exit 0
touch "$W/seen.txt"
now() { date -u +%Y-%m-%dT%H:%M:%SZ; }
status() { printf 'result=%s\ntime=%s\ndetail=%s\nfailkey=%s\n' "$1" "$(now)" "$2" "${3:-}" > "$W/status.env.part" && mv "$W/status.env.part" "$W/status.env"; }

# one run at a time; a lock whose owner is gone is taken over. A lock without its pid yet belongs to a
# run that is just starting (mkdir and the pid write are two steps): held, unless it is hours old.
if ! mkdir "$W/lock" 2>/dev/null; then
  p=$(cat "$W/lock/pid" 2>/dev/null || true)
  if [ -n "$p" ] && kill -0 "$p" 2>/dev/null; then exit 0; fi
  if [ -z "$p" ] && [ -z "$(find "$W/lock" -maxdepth 0 -mmin +360 2>/dev/null)" ]; then exit 0; fi
  rm -rf "$W/lock"; mkdir "$W/lock" 2>/dev/null || exit 0
fi
echo $$ > "$W/lock/pid"
trap 'rm -rf "$W/lock" || true' EXIT

vsort() { sort -t. -k1,1n -k2,2n -k3,3n -k4,4n; }
newer() { [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | vsort | tail -n 1)" = "$1" ]; }   # A newer than B

# the supported baseline: the newest release in stock-bases.txt whose extracted tree is here
base=$(awk '!/^#/ && NF >= 4 { print $1 }' "$REPO/full/stock-bases.txt" 2>/dev/null | vsort | tail -n 1)
if [ -z "$base" ] || [ ! -d "$STOCK/$base/root" ]; then
  status FAIL "no extracted supported release (stock-bases.txt names '${base:-none}'; run fetch-stock.sh $base production)"
  echo "FAIL: the stock watcher has no extracted supported release ${base:-?} in $STOCK"; exit 0
fi

# the bucket's ferrari releases: channel<TAB>version
list_keys() {
  if [ -n "${OMK_WATCH_LIST:-}" ]; then cat "$OMK_WATCH_LIST"; return; fi
  python3 - "$BUCKET" <<'PY'
import re, sys, urllib.parse, urllib.request
b, tok = sys.argv[1], None
for _ in range(50):
    q = {"list-type": "2", "max-keys": "1000"}
    if tok: q["continuation-token"] = tok
    x = urllib.request.urlopen(b + "/?" + urllib.parse.urlencode(q), timeout=60).read().decode()
    for k in re.findall(r"<Key>([^<]+)</Key>", x): print(k)
    m = re.search(r"<NextContinuationToken>([^<]+)</NextContinuationToken>", x)
    if not m: break
    tok = m.group(1)
PY
}
if ! keys=$(list_keys); then
  status FAIL "the bucket listing failed"; echo "FAIL: the stock watcher could not list reMarkable's update bucket"; exit 0
fi
rels=$(printf '%s\n' "$keys" | sed -n -E 's#^(beta/)?remarkable-production-image-([0-9.]+)-ferrari-public\.swu$#\1 \2#p' \
  | awk '{ if (NF == 2) print "beta", $2; else print "production", $1 }' | sort -u)

# only the newest release of each channel: older builds are superseded (a first run would otherwise
# fetch every beta of the cycle, about 230 MB each)
rels=$(for c in production beta; do
  nv=$(awk -v c="$c" '$1 == c { print $2 }' <<< "$rels" | vsort | tail -n 1)
  [ -n "$nv" ] && echo "$c $nv"
done)
out=""; fail=""
while read -r ch v; do
  [ -n "$v" ] || continue
  newer "$v" "$base" || continue
  grep -qx "$v" "$W/seen.txt" && continue
  # a release in both channels is reported once, as production when it is there
  if [ "$ch" = beta ] && grep -qx "production $v" <<< "$rels"; then continue; fi
  r=$W/report-$v.txt
  if ! $FETCH "$v" "$ch" > "$W/fetch-$v.log" 2>&1; then
    fail="${fail}FAIL: fetching reMarkable $v ($ch) failed: $(tail -n 1 "$W/fetch-$v.log")
"; continue
  fi
  $COMPAT --old "$STOCK/$base" --new "$STOCK/$v" --repo "$REPO" --json "$W/compat-$v.json" --bases-row > "$r" 2>&1
  verdict=$(sed -n 's/^COMPAT_RESULT=//p' "$r" | tail -n 1)
  [ -n "$verdict" ] || { fail="${fail}FAIL: the compatibility check of $v gave no result ($r)
"; continue; }
  # the kernel: reMarkable publishes its source per release as branch rmpp_<kernel>_v<major.minor>.x
  krel=$(ls "$STOCK/$v/root/lib/modules" 2>/dev/null | head -n 1); kv=${krel%%+*}
  mm=$(echo "$v" | cut -d. -f1-2)
  if grep -q '^\[work *\] kernel:' "$r"; then
    br=$($LSREMOTE 2>/dev/null | sed -n "s#.*refs/heads/\(rmpp_${kv}_v${mm}\.x\)\$#\1#p" | head -n 1)
    if [ -n "$br" ]; then
      echo "kernel source: published as linux-imx-rm branch $br" >> "$r"
      if [ -n "${OMK_WATCH_KERNEL_HOOK:-}" ] && [ -x "$OMK_WATCH_KERNEL_HOOK" ]; then
        "$OMK_WATCH_KERNEL_HOOK" "$v" "$br" >> "$r" 2>&1 && echo "kernel candidate: built (hook)" >> "$r" || echo "kernel candidate: the build hook failed (see above)" >> "$r"
      fi
      ksrc="source $br published"
    else
      echo "kernel source: not published yet (no linux-imx-rm branch rmpp_${kv}_v${mm}.x)" >> "$r"
      ksrc="kernel source not published yet"
    fi
  else
    ksrc="kernel unchanged"
  fi
  case $verdict in
    PASS) line="NEW reMarkable $v ($ch): PASS against $base, supported with no change; after one device start: add its stock-bases row and run tools/image/release.sh add-tested-os $v --execute ($r)" ;;
    *) line="NEW reMarkable $v ($ch): $verdict; $ksrc ($r)" ;;
  esac
  echo "$v" >> "$W/seen.txt"
  out="$out$line
"
done <<EOF
$rels
EOF
# a failure is said once: not again while the next runs fail the same way
prev=$(sed -n 's/^failkey=//p' "$W/status.env" 2>/dev/null || true)
if [ -n "$fail" ]; then
  first=$(printf '%s' "$fail" | head -n 1); key=$(printf '%s' "$fail" | cksum | cut -d' ' -f1)
  status FAIL "$first" "$key"
  [ "$key" = "$prev" ] && fail=""
else
  status OK "baseline $base"
fi
printf '%s%s' "$out" "$fail"
exit 0

#!/bin/bash
# The reMarkable release watcher for the Paper Pro (ferrari) (docs/compat.md, "The watcher").
# Runs on the arm64 build host (the FireFly) every 2 hours; quiet: prints nothing when nothing is new.
#
# tools/compat/rm-releases.py lists every ferrari release in reMarkable's public update bucket, per
# channel (production, beta, ct-prototype and any new folder or image line). For the newest release of
# each channel, when it is newer than the newest release in full/stock-bases.txt and that channel has not
# reported it before:
#   1. tools/compat/fetch-stock.sh downloads it, checks reMarkable's signature and every payload hash,
#      and extracts it;
#   2. tools/compat/stock-compat.py diffs every stock dependency against that supported release;
#   3. tools/compat/newrel-checks.sh runs the offline checks on the new root: the installer's capability
#      read (display engine ABI), install-full.sh's kernel choice, the bootloader area and the imx-boot
#      pins, the passcode / key store path, and tools/test-busybox.sh with the release's own BusyBox;
#   4. when the kernel changed: is reMarkable's source for it published (linux-imx-rm branch)? If
#      OMK_WATCH_KERNEL_HOOK names an executable, it runs with VERSION BRANCH (the candidate build);
#   5. writes $OMK_WATCH_DIR/report-VERSION.txt (its last line RESULT=PASS|FINDINGS) and one line:
#        NEW reMarkable 3.30.0.125 (beta): PASS; ...       every check passed, supported with no change
#        NEW reMarkable 3.30.0.125 (beta): FINDINGS; ...   what differs, for the device test
# A version already checked in one channel that appears in another (a beta promoted to production) is
# reported once more, without a new check, when it is the same file (the bucket's ETag and size, else a
# download compared by sha256 with the one checked); a different file under the same version is a FINDINGS line. A ferrari file of a shape the lister cannot
# read is a NOTE line, once.
# Failures of the watch itself are said once: a network failure (the bucket or a download unreachable)
# when it lasts 2 runs in a row, anything else (the endpoint changed, a signature or hash failure, a
# check with no result) at once; a RECOVERED line follows once when a failure that was said clears.
# State in $OMK_WATCH_DIR: seen.txt ("CHANNEL VERSION RESULT" per line; an older plain "VERSION" line is
# read as seen in the channels whose newest release it is), fails.txt (KEY STREAK SAID per failure),
# status.env (the last run: OK|FAIL, time, detail). Always exits 0.
#
# Test hooks: OMK_WATCH_LIST (a keys file for rm-releases.py --keys), OMK_WATCH_RELEASES (a command used
# instead of rm-releases.py), OMK_WATCH_SAMEFILE (instead of the sha256 comparison), OMK_WATCH_FETCH, OMK_WATCH_COMPAT, OMK_WATCH_CHECKS, OMK_WATCH_LSREMOTE
# (commands used instead of the real ones), OMK_WATCH_NOTE (text put after the result word of a NEW line:
# "[TEST ...]" marks a simulated release, which the Mac reader posts and files as a test).
set -uo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
REPO=${OMK_WATCH_REPO:-$(cd "$here/../.." && pwd -P)}
STOCK=${OMK_STOCK_DIR:-$HOME/stock}
W=${OMK_WATCH_DIR:-$STOCK/watch}
FETCH=${OMK_WATCH_FETCH:-$here/fetch-stock.sh}
COMPAT=${OMK_WATCH_COMPAT:-python3 $here/stock-compat.py}
CHECKS=${OMK_WATCH_CHECKS:-bash $here/newrel-checks.sh}
LSREMOTE=${OMK_WATCH_LSREMOTE:-git ls-remote --heads https://github.com/reMarkable/linux-imx-rm.git}
BUCKET=${OMK_STOCK_BUCKET:-https://remarkable-software.s3.us-east-2.amazonaws.com}
# same_file VERSION KEY: is the bucket's KEY byte for byte the file checked before for VERSION (the sha256
# fetch-stock.sh kept beside its download)? exit 0 same, 1 different, 2 could not download
same_file() {
  local ref t
  ref=$(cat "$STOCK"/dl/remarkable-*-image-"$1"-ferrari-public.swu.sha256 2>/dev/null | head -n 1 | cut -d' ' -f1)
  [ -n "$ref" ] || return 1
  t=$STOCK/dl/cmp-$1.part; mkdir -p "$STOCK/dl"
  curl -fsS --retry 3 -o "$t" "$BUCKET/$2" 2>> "$W/run-cmp.log" || { rm -f "$t"; return 2; }
  [ "$(sha256sum "$t" | cut -d' ' -f1)" = "$ref" ]; local rc=$?; rm -f "$t"; return $rc
}
SAMEFILE=${OMK_WATCH_SAMEFILE:-same_file}
if [ -n "${OMK_WATCH_RELEASES:-}" ]; then RELEASES=$OMK_WATCH_RELEASES
elif [ -n "${OMK_WATCH_LIST:-}" ]; then RELEASES="python3 $here/rm-releases.py --keys $OMK_WATCH_LIST"
else RELEASES="python3 $here/rm-releases.py"; fi
mkdir -p "$W" || exit 0
touch "$W/seen.txt" "$W/fails.txt"
now() { date -u +%Y-%m-%dT%H:%M:%SZ; }
status() { printf 'result=%s\ntime=%s\ndetail=%s\n' "$1" "$(now)" "$2" > "$W/status.env.part" && mv "$W/status.env.part" "$W/status.env"; }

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

# failures of this run: KEY<TAB>net|hard<TAB>message
fails=""
failed() { fails="$fails$1	$2	$3
"; }
out=""; now_checked=""

# the failure bookkeeping: say a failure once (net: from its 2nd run in a row), RECOVERED once when it clears
finish() {   # [early]: the run stopped before it re-checked the releases; open failures stay as they are
  local k kind msg n said okmsg new="" said_out="" first="" early=${1:-}
  while IFS='	' read -r k kind msg; do
    [ -n "$k" ] || continue
    n=$(awk -v k="$k" '$1 == k { print $2 }' "$W/fails.txt"); n=$(( ${n:-0} + 1 ))
    said=$(awk -v k="$k" '$1 == k { print $3 }' "$W/fails.txt"); said=${said:-0}
    if [ "$said" = 0 ] && { [ "$kind" = hard ] || [ "$n" -ge 2 ]; }; then
      said_out="${said_out}FAIL: $msg
"; said=1
    fi
    new="$new$k $n $said
"; [ -n "$first" ] || first=$msg
  done <<< "$fails"
  # cleared failures that were said get one RECOVERED line
  while read -r k n said; do
    [ -n "$k" ] || continue
    awk -F'\t' -v k="$k" '$1 == k { f = 1 } END { exit !f }' <<< "$fails" && continue
    if [ -n "$early" ]; then new="$new$k $n $said
"; continue; fi
    if [ "$said" = 1 ]; then
      case $k in
        list) okmsg="the watcher reads reMarkable's update bucket again" ;;
        fetch:*) okmsg="reMarkable ${k#fetch:} downloads again" ;;
        *) okmsg="the earlier failure ($k) cleared" ;;
      esac
      said_out="${said_out}RECOVERED: $okmsg
"
    fi
  done < "$W/fails.txt"
  printf '%s' "$new" > "$W/fails.txt.part" && mv "$W/fails.txt.part" "$W/fails.txt"
  if [ -n "$fails" ]; then status FAIL "$first"; else status OK "baseline ${base:-?}"; fi
  printf '%s%s' "$out" "$said_out"
}

# the supported baseline: the newest release in stock-bases.txt whose extracted tree is here
base=$(awk '!/^#/ && NF >= 4 { print $1 }' "$REPO/full/stock-bases.txt" 2>/dev/null | vsort | tail -n 1)
if [ -z "$base" ] || [ ! -d "$STOCK/$base/root" ]; then
  failed base hard "the stock watcher has no extracted supported release ${base:-?} in $STOCK (run fetch-stock.sh $base production)"
  finish early; exit 0
fi

lerr=$W/releases.err
rels=$($RELEASES 2> "$lerr"); lrc=$?
if [ "$lrc" != 0 ]; then
  why=$(tail -n 1 "$lerr" | sed 's/^rm-releases: //')
  if [ "$lrc" = 4 ]; then failed list net "the watcher could not list reMarkable's update bucket: ${why:-exit $lrc}"
  else failed list hard "reMarkable's update bucket answered differently, the endpoint may have changed: ${why:-exit $lrc}"; fi
  finish early; exit 0
fi

# a plain "VERSION" line from the older watcher: seen in the channels whose newest release it is
if grep -qE '^[0-9.]+$' "$W/seen.txt"; then
  {
    grep -vE '^[0-9.]+$' "$W/seen.txt"
    for v in $(grep -E '^[0-9.]+$' "$W/seen.txt"); do
      for ch in $(awk '$1 == "REL" { print $2 }' <<< "$rels" | sort -u); do
        nv=$(awk -v c="$ch" '$1 == "REL" && $2 == c { print $3 }' <<< "$rels" | vsort | tail -n 1)
        if [ "$nv" = "$v" ]; then echo "$ch $v -"; fi
      done
    done
  } > "$W/seen.txt.part" && mv "$W/seen.txt.part" "$W/seen.txt"
fi

# a ferrari file of a shape the lister cannot read: said once
while read -r tag key; do
  [ "$tag" = UNKNOWN ] || continue
  grep -qxF "key $key" "$W/seen.txt" && continue
  out="${out}NOTE: reMarkable's update bucket has a Paper Pro file the watcher cannot read: $key (a new channel or file type; not checked)
"
  echo "key $key" >> "$W/seen.txt"
done <<< "$rels"

result_of() {   # VERSION: PASS|FINDINGS of its earlier check (seen.txt, else its report)
  local r
  r=$(awk -v v="$1" '$2 == v && ($3 == "PASS" || $3 == "FINDINGS") { print $3 }' "$W/seen.txt" | tail -n 1)
  [ -n "$r" ] || r=$(sed -n 's/^RESULT=//p' "$W/report-$1.txt" 2>/dev/null | tail -n 1)
  [ -n "$r" ] || r=$(sed -n 's/^COMPAT_RESULT=//p' "$W/report-$1.txt" 2>/dev/null | tail -n 1 | sed 's/^GAPS.*/FINDINGS/')
  echo "${r:-FINDINGS}"
}

# the newest release of each channel; older builds are superseded (a first run would otherwise fetch
# every beta of the cycle, about 230 MB each). production first: a version in both is checked once.
chans=$(awk '$1 == "REL" { print $2 }' <<< "$rels" | sort -u | awk '$1 == "production" { print; next } { o = o $1 "\n" } END { printf "%s", o }')
for ch in $chans; do
  row=$(awk -v c="$ch" '$1 == "REL" && $2 == c' <<< "$rels" | tail -n 1)   # rm-releases.py sorts by version
  read -r _ _ v etag size key <<< "$row"
  [ -n "$v" ] || continue
  newer "$v" "$base" || continue
  awk -v c="$ch" -v v="$v" '$1 == c && $2 == v { f = 1 } END { exit !f }' "$W/seen.txt" && continue
  # checked before in another channel (or earlier in this run)
  prev=$(awk -v c="$ch" -v v="$v" '$1 != c && $1 != "key" && $2 == v { print $1 }' "$W/seen.txt" | head -n 1)
  if [ -n "$prev" ]; then
    pe=$(awk -v c="$prev" -v v="$v" '$1 == "REL" && $2 == c && $3 == v { print $4, $5 }' <<< "$rels")
    r=$W/report-$v.txt
    how=""
    if [ -n "$pe" ] && [ "$pe" = "$etag $size" ] && [ "$etag" != - ]; then how="ETag $etag, $size bytes"
    else
      $SAMEFILE "$v" "$key"; src=$?
      if [ "$src" = 2 ]; then failed "fetch:$v" net "downloading reMarkable $v ($ch) to compare it with the $prev file failed"; continue; fi
      [ "$src" = 0 ] && how="the same sha256 as the $prev download"
    fi
    if [ -n "$how" ]; then
      res=$(result_of "$v")
      # new in both channels in this run: checked once, said once (under the first channel)
      if grep -qxF "$prev $v" <<< "$now_checked"; then echo "$ch $v $res" >> "$W/seen.txt"; continue; fi
      line="NEW reMarkable $v ($ch): $res; the same file as the $prev release checked before ($how): nothing new to test; it now reaches every tablet on the $ch channel ($r)"
    else
      res=FINDINGS
      line="NEW reMarkable $v ($ch): FINDINGS; the $ch file differs from the $prev file of the same version checked before (sha256): check it by hand (fetch-stock.sh into another OMK_STOCK_DIR, then stock-compat.py) ($r)"
    fi
    echo "$ch $v $res" >> "$W/seen.txt"
    out="$out$line
"
    continue
  fi
  r=$W/report-$v.txt
  $FETCH "$v" "$ch" > "$W/fetch-$v.log" 2>&1; frc=$?
  if [ "$frc" != 0 ]; then
    if [ "$frc" = 3 ]; then failed "verify:$v" hard "reMarkable $v ($ch) did not verify (signature or payload hash): $(tail -n 1 "$W/fetch-$v.log")"
    else failed "fetch:$v" net "fetching reMarkable $v ($ch) failed: $(tail -n 1 "$W/fetch-$v.log")"; fi
    continue
  fi
  $COMPAT --old "$STOCK/$base" --new "$STOCK/$v" --repo "$REPO" --json "$W/compat-$v.json" --bases-row > "$r" 2>&1
  verdict=$(sed -n 's/^COMPAT_RESULT=//p' "$r" | tail -n 1)
  [ -n "$verdict" ] || { failed "compat:$v" hard "the compatibility check of $v gave no result ($r)"; continue; }
  { echo; echo "== offline checks (tools/compat/newrel-checks.sh $v $base)"; } >> "$r"
  OMK_STOCK_DIR=$STOCK OMK_WATCH_REPO=$REPO $CHECKS "$v" "$base" >> "$r" 2>&1
  cres=$(sed -n 's/^CHECKS_RESULT=//p' "$r" | tail -n 1)
  [ -n "$cres" ] || { failed "checks:$v" hard "the offline checks of $v gave no result ($r)"; continue; }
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
      ksrc="kernel source $br published"
    else
      echo "kernel source: not published yet (no linux-imx-rm branch rmpp_${kv}_v${mm}.x)" >> "$r"
      ksrc="kernel source not published yet"
    fi
  else
    ksrc="kernel unchanged"
  fi
  if [ "$verdict" = PASS ] && [ "$cres" = PASS ]; then res=PASS; else res=FINDINGS; fi
  echo "RESULT=$res" >> "$r"
  tn=${OMK_WATCH_NOTE:+$OMK_WATCH_NOTE; }
  case $res in
    PASS) line="NEW reMarkable $v ($ch): PASS; ${tn}every offline check passed against $base, supported with no change; after one device start: add its stock-bases row and run tools/image/release.sh add-tested-os $v --execute ($r)" ;;
    *) line="NEW reMarkable $v ($ch): FINDINGS; ${tn}compat $verdict; checks $cres; $ksrc ($r)" ;;
  esac
  echo "$ch $v $res" >> "$W/seen.txt"
  now_checked="$now_checked$ch $v
"
  out="$out$line
"
done
finish
exit 0

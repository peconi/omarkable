#!/usr/bin/env bash
# Offline test of KOReader's English dictionaries: the pinned list apps/pen/dicts.txt and the step
# apps/pen/dicts.sh, which downloads them into the user's KOReader dictionary folder. A fake curl plays
# the dictionaries' hosts with tiny StarDict archives. Runs on macOS (bash 3.2) and Linux.
# Usage: apps/pen/tests/test-dicts.sh
#   OMK_DICTS_ONLINE=1  also download the real list and check every pin and archive layout
set -u
P=$(cd "$(dirname "$0")/.." && pwd)
ROOT=$(cd "$P/../.." && pwd)
export ROOT
LIST=$P/dicts.txt
S=$P/dicts.sh
T=$(mktemp -d "${TMPDIR:-/tmp}/omk-dicts.XXXXXX")
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/srv"
if ! command -v sha256sum >/dev/null 2>&1; then printf '#!/bin/sh\nexec shasum -a 256 "$@"\n' > "$T/bin/sha256sum"; chmod +x "$T/bin/sha256sum"; fi
export PATH="$T/bin:$PATH" COPYFILE_DISABLE=1
fail=0
check() { # name, shell test, [file to show on failure]
  if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; [ -n "${3:-}" ] && [ -f "$3" ] && sed 's/^/     | /' "$3"; fi
}
entries() { grep -v -e '^[[:space:]]*#' -e '^[[:space:]]*$' "$LIST"; }

# --- 1. The list --------------------------------------------------------------------------------
check "list: apps/pen/dicts.txt exists" '[ -f "$LIST" ]'
[ -f "$LIST" ] || { echo "FAIL (no list, stopping)"; exit 1; }
check "list: two dictionaries" '[ "$(entries | wc -l | tr -d " ")" = 2 ]'
badlines() { entries | while read -r sha url name; do
  ok=1
  case $sha in *[!0-9a-f]*) ok=0 ;; esac
  [ ${#sha} = 64 ] || ok=0
  case $url in   # KOReader's own listed hosts, pinned to a commit (40 hex digits), never a branch
    https://raw.githubusercontent.com/Vuizur/Wiktionary-Dictionaries/*/*.tar.gz|https://gitlab.com/avsej/dicts-stardict-form-xdxf/raw/*/*.tar.gz)
      c=$(printf '%s' "$url" | sed -E 's#^https://(raw.githubusercontent.com/Vuizur/Wiktionary-Dictionaries|gitlab.com/avsej/dicts-stardict-form-xdxf/raw)/([^/]*)/.*#\2#')
      case $c in *[!0-9a-f]*) ok=0 ;; esac; [ ${#c} = 40 ] || ok=0 ;;
    *) ok=0 ;;
  esac
  case $name in ''|.*|*/*) ok=0 ;; esac
  [ $ok = 1 ] || echo "$sha $url $name"
done; }
badl=$(badlines)
check "list: every line is <sha256> <commit-pinned URL on KOReader's listed host> <folder>${badl:+ (bad: $badl)}" '[ -z "$badl" ]'
check "list: the English Wiktionary is in it" 'entries | grep -q "/Vuizur/Wiktionary-Dictionaries/[0-9a-f]*/English-English%20Wiktionary%20dictionary%20stardict.tar.gz English-English Wiktionary dictionary stardict$"'
check "list: WordNet is in it" 'entries | grep -q "/stardict-comn_dictd03_wn-2.4.2.tar.gz stardict-comn_dictd03_wn-2.4.2$"'
check "list: the header credits Wiktionary (CC BY-SA 3.0 and GFDL) and Princeton's WordNet notice" 'grep -q "^#.*CC BY-SA 3.0" "$LIST" && grep -q "^#.*GFDL" "$LIST" && grep -q "^#.*WordNet 1.7 Copyright 2001 by Princeton" "$LIST"'
check "NOTICE: credits both dictionaries and carries WordNet's license" 'grep -q "Wiktionary" "$ROOT/NOTICE" && grep -q "CC BY-SA 3.0" "$ROOT/NOTICE" && grep -q "WordNet 1.7 Copyright 2001 by Princeton University" "$ROOT/NOTICE" && grep -q "INFRINGE ANY THIRD PARTY PATENTS" "$ROOT/NOTICE"'
check "docs: app-integration.md names the dictionaries and their licenses" 'grep -q "dicts.sh" "$ROOT/docs/app-integration.md" && grep -q "CC BY-SA 3.0" "$ROOT/docs/app-integration.md"'
check "repo: no dictionary file is committed (downloaded at install)" '[ -z "$(git -C "$ROOT" ls-files "*.ifo" "*.dict.dz" "*.idx" "*.syn")" ]'

# --- 2. The wiring ------------------------------------------------------------------------------
check "step: apps/pen/dicts.sh exists" '[ -f "$S" ]'
check "install.sh: requires dicts.sh and dicts.txt and installs them into the share" 'grep -q "dicts.sh dicts.txt" "$P/install.sh" && grep -q "put \"\$HERE/dicts.sh\" \"\$SHARE/dicts.sh\"" "$P/install.sh" && grep -q "put \"\$HERE/dicts.txt\" \"\$SHARE/dicts.txt\"" "$P/install.sh"'
check "install.sh: runs dicts.sh, never failing on it, skipped in configs-only runs and with OMK_PEN_DICTS=0" 'grep -q "bash \"\$HERE/dicts.sh\" || " "$P/install.sh" && grep -B2 "bash \"\$HERE/dicts.sh\" ||" "$P/install.sh" | grep -q "OMK_PEN_DICTS:-1" && grep -B2 "bash \"\$HERE/dicts.sh\" ||" "$P/install.sh" | grep -q skip_fetch'
check "session start: omarkable-session-init runs dicts.sh --session in the background" 'grep -q "DICTS_SH=\${OMK_DICTS_SH:-/usr/local/share/omarkable/pen/dicts.sh}" "$ROOT/rootfs/bin/omarkable-session-init" && grep -q "bash \"\$DICTS_SH\" --session >> .* 2>&1 &" "$ROOT/rootfs/bin/omarkable-session-init"'
check "defaults: hold on a word looks it up (no seed turns single-word hold into the highlight menu)" '! grep -rq "highlight_action_on_single_word\|default_highlight_action" "$P/config/koreader"'
check "defaults: the lookup popup stays light (no night mode in the seed)" '! grep -rq "night_mode" "$P/config/koreader"'
[ -f "$S" ] || { echo "FAIL (no step, stopping)"; exit 1; }

# --- 3. The step against a fake host ------------------------------------------------------------
UW='https://raw.githubusercontent.com/Vuizur/Wiktionary-Dictionaries/296bb74c5bd1b51dcdfa59cd38d092edc741a50f/English-English%20Wiktionary%20dictionary%20stardict.tar.gz'
NW='English-English Wiktionary dictionary stardict'
UN='https://gitlab.com/avsej/dicts-stardict-form-xdxf/raw/d636cc5e8d4a47e22ac7466f4af6d435a8a3f650/001/stardict-comn_dictd03_wn-2.4.2.tar.gz'
NN='stardict-comn_dictd03_wn-2.4.2'
mkarch() { # archive-file top-folder [extra member path]
  local w=$T/mk.$$ ; rm -rf "$w"; mkdir -p "$w/$2"
  printf "StarDict's dict ifo file\nversion=3.0.0\nbookname=%s\nwordcount=1\nidxfilesize=1\n" "$2" > "$w/$2/d.ifo"
  printf 'x' > "$w/$2/d.idx"; printf 'definition' > "$w/$2/d.dict.dz"
  if [ -n "${3:-}" ]; then mkdir -p "$(dirname "$w/$3")"; echo evil > "$w/$3"; fi
  (cd "$w" && tar -czf "$1" *) ; rm -rf "$w"
}
mkarch "$T/srv/${UW##*/}" "$NW"
mkarch "$T/srv/${UN##*/}" "$NN"
sha() { sha256sum < "$1" | cut -c1-64; }
{ echo "# test list"; echo "$(sha "$T/srv/${UW##*/}") $UW $NW"; echo "$(sha "$T/srv/${UN##*/}") $UN $NN"; } > "$T/list"
cat > "$T/bin/fake-curl" <<'EOF'
#!/usr/bin/env bash
out="" url=""
while [ $# -gt 0 ]; do case $1 in -o) out=$2; shift ;; -A|--retry|--connect-timeout|--max-time) shift ;; -*) ;; *) url=$1 ;; esac; shift; done
echo "$url" >> "$FAKE_LOG"
[ "${FAKE_OFFLINE:-0}" = 1 ] && exit 7
f=$FAKE_SRV/${url##*/}
[ -f "$f" ] || exit 22
cp "$f" "$out"
# A second run (KOReader's own downloader, another dicts.sh) finishing the same folder meanwhile.
if [ -n "${FAKE_RACE_DIR:-}" ]; then mkdir -p "$FAKE_RACE_DIR"; echo other > "$FAKE_RACE_DIR/other.ifo"; fi
EOF
chmod +x "$T/bin/fake-curl"
export FAKE_SRV=$T/srv FAKE_LOG=$T/curl.log
run() { # home-dir [args...]: runs the step as this (non-root) user with test paths
  local h=$1; shift
  : > "$FAKE_LOG"
  OMK_DICTS_LIST=${LISTF:-$T/list} OMK_DICTS_DIR=$h/.config/koreader/data/dict OMK_DICTS_STATE=$h/.config/omarkable/koreader-dicts \
  OMK_DICTS_IMAGE_MARK=$T/no-image-mark OMK_DICTS_CURL=fake-curl OMK_DICTS_PAUSE=0 OMK_DICTS_MIN_FREE_KB=${MINFREE:-1} \
    bash "$S" "$@" > "$T/out" 2>&1
  echo $? > "$T/rc"
}
D=$T/h1/.config/koreader/data/dict
mkdir -p "$T/h1"
run "$T/h1" --session
check "fresh: exit 0" '[ "$(cat "$T/rc")" = 0 ]' "$T/out"
check "fresh: both dictionaries unpacked into data/dict/<folder> with their .ifo" '[ -f "$D/$NW/d.ifo" ] && [ -f "$D/$NN/d.ifo" ] && [ -f "$D/$NN/d.dict.dz" ]' "$T/out"
check "fresh: no temp file or folder left behind" '[ -z "$(find "$T/h1" -name "*.omk-*")" ]'
check "fresh: the record lists both" 'grep -qxF "$NW" "$T/h1/.config/omarkable/koreader-dicts" && grep -qxF "$NN" "$T/h1/.config/omarkable/koreader-dicts"'
check "fresh: files readable by KOReader (mode)" '[ -r "$D/$NN/d.ifo" ] && [ -x "$D/$NN" ]'
run "$T/h1" --session
check "again: no network request when both are there" '[ ! -s "$FAKE_LOG" ]' "$T/out"
rm -rf "${D:?}/$NN"
run "$T/h1" --session
check "deleted: a dictionary the user deleted is not downloaded again" '[ ! -e "$D/$NN" ] && [ ! -s "$FAKE_LOG" ] && [ "$(cat "$T/rc")" = 0 ]' "$T/out"
check "deleted: the other one stays" '[ -f "$D/$NW/d.ifo" ]'

# A wrong pin: refused, nothing unpacked.
mkdir -p "$T/h2"
sed "s/^[0-9a-f]\{64\} \(.*wn-2.4.2\)/0000000000000000000000000000000000000000000000000000000000000000 \1/" "$T/list" > "$T/list-bad"
LISTF=$T/list-bad run "$T/h2" --session
D2=$T/h2/.config/koreader/data/dict
check "mismatch: exit 0" '[ "$(cat "$T/rc")" = 0 ]' "$T/out"
check "mismatch: the archive whose SHA-256 does not match is refused and not unpacked" '[ ! -e "$D2/$NN" ] && grep -q "checksum mismatch" "$T/out"' "$T/out"
check "mismatch: not recorded (a fixed pin downloads it later)" '! grep -qxF "$NN" "$T/h2/.config/omarkable/koreader-dicts" 2>/dev/null'
check "mismatch: the good one still lands" '[ -f "$D2/$NW/d.ifo" ]'
check "mismatch: no temp file left" '[ -z "$(find "$T/h2" -name "*.omk-*")" ]'

# Archives that do not have exactly the listed top folder, or reach outside it: refused.
mkdir -p "$T/srv2" "$T/h3"
mkarch "$T/srv2/${UN##*/}" "other-folder"
mkarch "$T/srv2/${UW##*/}" "$NW" "second-top/x.ifo"
{ echo "$(sha "$T/srv2/${UW##*/}") $UW $NW"; echo "$(sha "$T/srv2/${UN##*/}") $UN $NN"; } > "$T/list-layout"
FAKE_SRV=$T/srv2 LISTF=$T/list-layout run "$T/h3" --session
D3=$T/h3/.config/koreader/data/dict
check "layout: an archive with a different or a second top folder is refused" '[ -z "$(ls -A "$D3" 2>/dev/null)" ] && [ "$(grep -c "unexpected archive layout" "$T/out")" = 2 ]' "$T/out"
check "layout: nothing written outside the dictionary folder" '[ -z "$(find "$T/h3" -name x.ifo -o -name "*.omk-*")" ] && [ ! -e "$T/h3/.config/koreader/data/second-top" ]'

# Archives with a link or without a .ifo: refused.
mkdir -p "$T/srv3" "$T/h7" "$T/w3/$NN" "$T/w3/$NW"
printf 'ifo' > "$T/w3/$NN/d.ifo"; ln -s /etc/passwd "$T/w3/$NN/d.dict.dz"
printf 'x' > "$T/w3/$NW/d.idx"
(cd "$T/w3" && tar -czf "$T/srv3/${UN##*/}" "$NN" && tar -czf "$T/srv3/${UW##*/}" "$NW")
{ echo "$(sha "$T/srv3/${UW##*/}") $UW $NW"; echo "$(sha "$T/srv3/${UN##*/}") $UN $NN"; } > "$T/list-files"
FAKE_SRV=$T/srv3 LISTF=$T/list-files run "$T/h7" --session
check "files: an archive holding a link, or no .ifo, is refused" '[ -z "$(ls -A "$T/h7/.config/koreader/data/dict" 2>/dev/null)" ] && [ "$(grep -c "regular files and a .ifo" "$T/out")" = 2 ]' "$T/out"

# One run at a time: a live run's lock is respected, a dead one's is taken over.
mkdir -p "$T/h8/.config/koreader/data/dict/.omk-dicts.lock"; echo $$ > "$T/h8/.config/koreader/data/dict/.omk-dicts.lock/pid"
run "$T/h8" --session
check "lock: while another run holds the lock, nothing is downloaded" '[ ! -s "$FAKE_LOG" ] && grep -q "another run" "$T/out" && [ "$(cat "$T/rc")" = 0 ] && [ -d "$T/h8/.config/koreader/data/dict/.omk-dicts.lock" ]' "$T/out"
sleep 2 & dead=$!; wait $dead; echo $dead > "$T/h8/.config/koreader/data/dict/.omk-dicts.lock/pid"
run "$T/h8" --session
check "lock: a lock left by a run that is gone is taken over, and released after" '[ -f "$T/h8/.config/koreader/data/dict/$NN/d.ifo" ] && [ ! -e "$T/h8/.config/koreader/data/dict/.omk-dicts.lock" ]' "$T/out"
# A lock older than any run can take (2 hours) whose pid now names another live process (pid reuse
# after the holder was killed) is taken over too, or the dictionaries would never come.
mkdir -p "$T/h10/.config/koreader/data/dict/.omk-dicts.lock"; echo $$ > "$T/h10/.config/koreader/data/dict/.omk-dicts.lock/pid"
touch -t 200001010000 "$T/h10/.config/koreader/data/dict/.omk-dicts.lock"
: > "$FAKE_LOG"; run "$T/h10" --session
check "lock: a lock 2 hours old whose pid was reused by a live process is taken over" '[ -f "$T/h10/.config/koreader/data/dict/$NN/d.ifo" ] && [ ! -e "$T/h10/.config/koreader/data/dict/.omk-dicts.lock" ]' "$T/out"

# The folder appears while the archive downloads: kept as it is, never a nested copy.
mkdir -p "$T/h9"
grep "wn-2.4.2$" "$T/list" > "$T/list-nn"
FAKE_RACE_DIR=$T/h9/.config/koreader/data/dict/$NN LISTF=$T/list-nn run "$T/h9" --session
check "race: a folder that appeared meanwhile is kept, no nested copy, no temp left" '[ "$(cat "$T/h9/.config/koreader/data/dict/$NN/other.ifo")" = other ] && [ ! -e "$T/h9/.config/koreader/data/dict/$NN/$NN" ] && [ -z "$(find "$T/h9" -name "*.omk-*")" ]' "$T/out"

# A folder KOReader's own downloader already made under the same name: kept, recorded, no download.
mkdir -p "$T/h4/.config/koreader/data/dict/$NW"; echo mine > "$T/h4/.config/koreader/data/dict/$NW/mine.ifo"
run "$T/h4" --session
check "existing: the user's own copy is left alone and not downloaded again" '[ "$(cat "$T/h4/.config/koreader/data/dict/$NW/mine.ifo")" = mine ] && ! grep -q Vuizur "$FAKE_LOG" && grep -qxF "$NW" "$T/h4/.config/omarkable/koreader-dicts"' "$T/out"

# Offline: one log line, exit 0, nothing recorded, the next run fetches.
mkdir -p "$T/h5"
FAKE_OFFLINE=1 run "$T/h5" --session
check "offline: exit 0 with a log line, nothing recorded" '[ "$(cat "$T/rc")" = 0 ] && grep -q "offline" "$T/out" && [ ! -s "$T/h5/.config/omarkable/koreader-dicts" ] && [ "$(wc -l < "$FAKE_LOG" | tr -d " ")" = 1 ]' "$T/out"
run "$T/h5" --session
check "offline: the next run online downloads both" '[ -f "$T/h5/.config/koreader/data/dict/$NW/d.ifo" ] && [ -f "$T/h5/.config/koreader/data/dict/$NN/d.ifo" ]' "$T/out"

# Dry run, a base image build and a full disk: nothing changes.
mkdir -p "$T/h6"
OMK_DRY_RUN=1 run "$T/h6" --session
check "dry run: nothing downloaded or written" '[ ! -s "$FAKE_LOG" ] && [ ! -e "$T/h6/.config" ] && grep -q "would download" "$T/out"' "$T/out"
touch "$T/image-mark"
: > "$FAKE_LOG"; OMK_DICTS_LIST=$T/list OMK_DICTS_DIR=$T/h6/d OMK_DICTS_STATE=$T/h6/s OMK_DICTS_IMAGE_MARK=$T/image-mark OMK_DICTS_CURL=fake-curl bash "$S" > "$T/out" 2>&1
check "image build: skipped (the first session start downloads)" '[ $? = 0 ] && [ ! -s "$FAKE_LOG" ] && [ ! -e "$T/h6/d" ]' "$T/out"
MINFREE=999999999999 run "$T/h6" --session
check "disk: too little free space: skipped with a log line" '[ ! -s "$FAKE_LOG" ] && grep -q "free" "$T/out" && [ -z "$(ls -A "$T/h6/.config/koreader/data/dict" 2>/dev/null)" ]' "$T/out"

# --- 4. Online pins (optional) -----------------------------------------------------------------
if [ "${OMK_DICTS_ONLINE:-0}" = 1 ]; then
  mkdir -p "$T/on"; entries > "$T/on/list"
  while read -r s u n; do
    if ! curl -fsSL -o "$T/on/a" "$u" </dev/null; then echo "FAIL online: $n: download"; fail=1; continue; fi
    g=$(sha "$T/on/a")
    if [ "$g" = "$s" ]; then echo "ok   online: $n matches its pin"; else echo "FAIL online: $n: got $g"; fail=1; fi
    bad=$(tar -tzf "$T/on/a" | grep -v -e "^$n/" -e "^$n\$" | head -3)
    if [ -z "$bad" ]; then echo "ok   online: $n holds only its folder"; else echo "FAIL online: $n: other entries: $bad"; fail=1; fi
  done < "$T/on/list"
fi

if [ $fail = 0 ]; then echo "test-dicts: OK"; else echo "test-dicts: FAIL"; exit 1; fi

#!/usr/bin/env bash
# Offline test of KOReader's starter library: the pinned list apps/pen/books.txt and the install step
# apps/pen/books.sh. A fake curl plays Standard Ebooks: a download link answers with a thank-you page
# whose meta refresh carries a short-lived token link, and the token link answers with the EPUB.
# Runs on macOS (bash 3.2) and Linux. Usage: apps/pen/tests/test-books.sh
#   OMK_BOOKS_ONLINE=1  also download the real list from standardebooks.org into a temp folder and
#                       check every pin (prints the hash of any book whose pin no longer matches)
set -u
P=$(cd "$(dirname "$0")/.." && pwd)
ROOT=$(cd "$P/../.." && pwd)
export ROOT   # used inside the check strings
LIST=$P/books.txt
T=$(mktemp -d "${TMPDIR:-/tmp}/omk-books.XXXXXX")
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/srv"
if ! command -v sha256sum >/dev/null 2>&1; then printf '#!/bin/sh\nexec shasum -a 256 "$@"\n' > "$T/bin/sha256sum"; chmod +x "$T/bin/sha256sum"; fi
export PATH="$T/bin:$PATH"
fail=0
check() { # name, shell test, [file to show on failure]
  if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; [ -n "${3:-}" ] && [ -f "$3" ] && sed 's/^/     | /' "$3"; fi
}
entries() { grep -v -e '^[[:space:]]*#' -e '^[[:space:]]*$' "$LIST"; }

# --- 1. The list --------------------------------------------------------------------------------
check "list: apps/pen/books.txt exists" '[ -f "$LIST" ]'
[ -f "$LIST" ] || { echo "FAIL (no list, stopping)"; exit 1; }
cnt=$(entries | wc -l | tr -d ' ')
check "list: 6 to 9 books (has $cnt)" '[ "$cnt" -ge 6 ] && [ "$cnt" -le 9 ]'
badlines() { entries | while read -r sha url name; do
  ok=1
  case $sha in *[!0-9a-f]*) ok=0 ;; esac
  [ ${#sha} = 64 ] || ok=0
  case $url in
    https://standardebooks.org/ebooks/*/downloads/*.epub)
      # Standard Ebooks names the compatible EPUB after the book path: /ebooks/a/b[/c]/downloads/a_b[_c].epub
      path=${url#https://standardebooks.org/ebooks/}; path=${path%/downloads/*}
      [ "${url##*/}" = "$(printf '%s' "$path" | tr '/' '_').epub" ] || ok=0 ;;
    https://ebible.org/epub/*.epub) case ${url#https://ebible.org/epub/} in */*) ok=0 ;; esac ;;   # the Bible (Standard Ebooks has none)
    *) ok=0 ;;
  esac
  case $name in ''|.*|*/*) ok=0 ;; *.epub) ;; *) ok=0 ;; esac
  [ $ok = 1 ] || echo "$sha $url $name"
done; }
badl=$(badlines)
check "list: every line is <sha256> <Standard Ebooks compatible-EPUB URL> <name>.epub${badl:+ (bad: $badl)}" '[ -z "$badl" ]'
check "list: Walden (Thoreau) is in it" 'entries | grep -q " https://standardebooks.org/ebooks/henry-david-thoreau/walden/downloads/henry-david-thoreau_walden.epub Walden"'
check "list: Pride and Prejudice (Austen) is in it" 'entries | grep -q " https://standardebooks.org/ebooks/jane-austen/pride-and-prejudice/downloads/jane-austen_pride-and-prejudice.epub Pride and Prejudice"'
check "list: names and hashes are unique" '[ "$(entries | cut -d" " -f3- | sort -u | wc -l)" = "$(entries | wc -l)" ] && [ "$(entries | cut -d" " -f1 | sort -u | wc -l)" = "$(entries | wc -l)" ]'
check "list: the King James Bible (eBible.org's King James Version, public domain) is in it" 'entries | grep -q " https://ebible.org/epub/eng-kjv2006.epub The King James Bible.epub$"'
check "list: Standard Ebooks and the eBible.org Bible only, no Project Gutenberg files" '! grep -qi gutenberg "$LIST" && [ "$(entries | grep -c -v -e " https://standardebooks.org/ebooks/" -e " https://ebible.org/epub/eng-kjv2006.epub ")" = 0 ]'
check "list: the header names the Bible's source and its public-domain status" 'grep -q "^#.*ebible.org" "$LIST" && grep -qi "^#.*King James.*public domain" "$LIST"'
check "list: the header names the CC0 dedication" 'grep -q "^#.*CC0" "$LIST"'
check "repo: no EPUB is committed (they are downloaded at install)" '[ -z "$(git -C "$ROOT" ls-files "*.epub" "*.EPUB")" ]'
check "repo: check-no-vendor-files.sh refuses committed EPUBs" 'grep -q "\*\.epub" "$ROOT/tools/check-no-vendor-files.sh"'
check "repo: nothing ships omk-pagetest into the user's library" '[ -z "$(git -C "$ROOT" grep -l -i "omk-pagetest" -- apps device rootfs full ":!apps/pen/tests/test-books.sh" 2>/dev/null)" ]'

check "seed: KOReader starts in the books folder (home_dir and lastdir are ~/Documents/Books)" 'grep -q "\"home_dir\"\] = \"@HOME@/Documents/Books\"" "$P/config/koreader/settings.reader.lua" && grep -q "\"lastdir\"\] = \"@HOME@/Documents/Books\"" "$P/config/koreader/settings.reader.lua"'
check "seed: KOReader's catalog downloads land in the books folder (download_dir)" 'grep -q "\"download_dir\"\] = \"@HOME@/Documents/Books\"" "$P/config/koreader/settings.reader.lua"'
check "seed: books.sh fills that same folder" 'grep -q "DIR=\${OMK_BOOKS_DIR:-\$H/Documents/Books}" "$P/books.sh"'

# --- 2. The install step ------------------------------------------------------------------------
B=$P/books.sh
check "step: apps/pen/books.sh exists" '[ -f "$B" ]'
check "install.sh: requires books.sh and books.txt" 'grep -q "books.sh" "$P/install.sh" && grep -q "books.txt" "$P/install.sh"'
check "install.sh: runs books.sh, never failing on it" 'grep -Eq "bash \"\\\$HERE/books.sh\" \|\| " "$P/install.sh"'
check "install.sh: books are a download (skipped in configs-only runs and with KOReader off)" 'grep -E "books.sh|skip_fetch .*books" "$P/install.sh" | grep -q skip_fetch && grep -B3 "books.sh\" ||" "$P/install.sh" | grep -q OMK_PEN_KOREADER'

# Fixtures: three tiny "EPUBs" (zip magic first) behind the same URLs as the real list.
U1=https://standardebooks.org/ebooks/henry-david-thoreau/walden/downloads/henry-david-thoreau_walden.epub
U2=https://standardebooks.org/ebooks/jane-austen/pride-and-prejudice/downloads/jane-austen_pride-and-prejudice.epub
U3=https://standardebooks.org/ebooks/lewis-carroll/alices-adventures-in-wonderland/john-tenniel/downloads/lewis-carroll_alices-adventures-in-wonderland_john-tenniel.epub
N1="Walden - Henry David Thoreau.epub"; N2="Pride and Prejudice - Jane Austen.epub"; N3="Alice's Adventures in Wonderland - Lewis Carroll.epub"
for u in "$U1" "$U2" "$U3"; do printf 'PK\003\004 fake epub %s\n' "${u##*/}" > "$T/srv/${u##*/}"; done
sha() { sha256sum < "$1" | cut -c1-64; }
{ echo "# test list"; echo "$(sha "$T/srv/${U1##*/}") $U1 $N1"; echo "$(sha "$T/srv/${U2##*/}") $U2 $N2"; echo "$(sha "$T/srv/${U3##*/}") $U3 $N3"; } > "$T/list"
cat > "$T/bin/fake-curl" <<'EOF'
#!/usr/bin/env bash
out="" url=""
while [ $# -gt 0 ]; do case $1 in -o) out=$2; shift ;; -A|--retry|--connect-timeout|--max-time) shift ;; -*) ;; *) url=$1 ;; esac; shift; done
echo "$url" >> "$FAKE_LOG"
case ${FAKE_MODE:-token} in offline) exit 6 ;; esac
f=${url%%\?*}; f=$FAKE_SRV/${f##*/}
[ -f "$f" ] || exit 22
case ${FAKE_MODE:-token} in
  direct) cp "$f" "$out" ;;
  nolink) printf '<!DOCTYPE html>\n<html><head><title>Thank you</title></head><body>hi</body></html>\n' > "$out" ;;
  token)
    case $url in
      *download-token=*|https://ebible.org/*) cp "$f" "$out" ;;   # eBible.org answers with the file
      *) p=${url#https://standardebooks.org}
         printf '<!DOCTYPE html>\n<html><head>\n<meta http-equiv="refresh" content="0; url=%s?download-token=17983.abc123" />\n</head><body>Thank you</body></html>\n' "$p" > "$out" ;;
    esac ;;
esac
EOF
chmod +x "$T/bin/fake-curl"
export FAKE_SRV=$T/srv FAKE_LOG=$T/curl.log
H=$T/home D=$T/home/Documents/Books S=$T/home/.config/omarkable/starter-books SD=$T/home/seed
run() { # [VAR=value ...]: books.sh against the fake, output in $T/out, exit status in $rc
  : > "$FAKE_LOG"
  env OMK_BOOKS_LIST="$T/list" OMK_BOOKS_DIR="$D" OMK_BOOKS_STATE="$S" OMK_BOOKS_SEED="$SD" OMK_BOOKS_IMAGE_MARK="$T/no-mark" \
    OMK_BOOKS_CURL="$T/bin/fake-curl" OMK_BOOKS_PAUSE=0 "$@" bash "$B" ${BOOKS_ARGS:-} > "$T/out" 2>&1
  rc=$?
}
calls() { grep -c . "$FAKE_LOG" | tr -d ' '; }
parts() { find "$D" -name '*.omk-part' 2>/dev/null | wc -l | tr -d ' '; }

run
check "fetch: the thank-you page's token link is followed, all three land" '[ $rc = 0 ] && cmp -s "$D/$N1" "$T/srv/${U1##*/}" && cmp -s "$D/$N2" "$T/srv/${U2##*/}" && cmp -s "$D/$N3" "$T/srv/${U3##*/}"' "$T/out"
check "fetch: two requests per book, the second with the token" '[ "$(calls)" = 6 ] && [ "$(grep -c "download-token=" "$FAKE_LOG")" = 3 ]' "$FAKE_LOG"
check "fetch: no temp file is left in the folder" '[ "$(parts)" = 0 ]'
check "fetch: the delivered books are recorded" '[ "$(grep -c . "$S")" = 3 ] && grep -qxF "$N1" "$S"' "$S"
run
check "again: nothing is downloaded a second time" '[ $rc = 0 ] && [ "$(calls)" = 0 ]' "$T/out"
rm -f "$D/$N2"
run
check "deleted: a book the user deleted is not brought back" '[ $rc = 0 ] && [ ! -e "$D/$N2" ] && [ "$(calls)" = 0 ]' "$T/out"

rm -rf "$H"; mkdir -p "$D"; echo mine > "$D/$N1"
run
check "existing: a file already there is left alone (the seed still gets the real book)" '[ $rc = 0 ] && [ "$(cat "$D/$N1")" = mine ] && [ -f "$D/$N2" ] && [ "$(calls)" = 6 ] && cmp -s "$SD/$N1" "$T/srv/${U1##*/}"' "$T/out"

rm -rf "$H"
run FAKE_MODE=offline
check "offline: exit 0, logged, nothing in the folder" '[ $rc = 0 ] && grep -qi "offline" "$T/out" && [ -z "$(ls -A "$D" 2>/dev/null)" ]' "$T/out"
check "offline: stops after the first failed request" '[ "$(calls)" = 1 ]' "$FAKE_LOG"
check "offline: nothing is recorded as delivered" '[ ! -s "$S" ]'
run
check "offline, then online: the books arrive" '[ $rc = 0 ] && [ -f "$D/$N1" ] && [ -f "$D/$N3" ]' "$T/out"

rm -rf "$H"
sed "s/^[0-9a-f]\{64\} \(https.*walden.epub\)/$(printf '%064d' 0) \1/" "$T/list" > "$T/list.bad"; cp "$T/list" "$T/list.good"; cp "$T/list.bad" "$T/list"
run
check "checksum: a mismatch is refused and logged, the others land" '[ $rc = 0 ] && [ ! -e "$D/$N1" ] && [ -f "$D/$N2" ] && grep -qi "checksum" "$T/out" && [ "$(parts)" = 0 ] && ! grep -qxF "$N1" "$S"' "$T/out"
cp "$T/list.good" "$T/list"

rm -rf "$H"
run OMK_DRY_RUN=1
check "dry run: no request, no file, says what it would do" '[ $rc = 0 ] && [ "$(calls)" = 0 ] && [ -z "$(ls -A "$D" 2>/dev/null)" ] && grep -q "would download" "$T/out"' "$T/out"
run FAKE_MODE=nolink
check "no token link in the page: exit 0, logged, nothing kept" '[ $rc = 0 ] && [ -z "$(ls -A "$D" 2>/dev/null)" ] && [ "$(parts)" = 0 ] && [ -s "$T/out" ]' "$T/out"
run FAKE_MODE=direct
check "direct EPUB answer: one request per book" '[ $rc = 0 ] && [ "$(calls)" = 3 ] && [ -f "$D/$N3" ]' "$T/out"
rm -rf "$H"
run OMK_BOOKS_LIST="$T/missing"
check "no list: exit 0" '[ $rc = 0 ]' "$T/out"
env OMK_USER=omk-no-such-user OMK_BOOKS_LIST="$T/list" OMK_BOOKS_SEED="$T/seed-nouser" OMK_BOOKS_IMAGE_MARK="$T/no-mark" OMK_BOOKS_CURL="$T/bin/fake-curl" bash "$B" > "$T/out" 2>&1; rc=$?
check "no such user: exit 0, skipped" '[ $rc = 0 ] && grep -q "skipped" "$T/out"' "$T/out"

# The seed: the system's read-only copy in /usr/local/share/omarkable/books (the base image carries it);
# the user's folder is filled from it, and a download happens only for a seed file missing or wrong.
rm -rf "$H"
run
check "seed: the first run downloads into the seed and copies into the folder" '[ $rc = 0 ] && cmp -s "$SD/$N1" "$T/srv/${U1##*/}" && cmp -s "$SD/$N3" "$T/srv/${U3##*/}" && cmp -s "$D/$N2" "$SD/$N2"' "$T/out"
rm -rf "$D" "$S"
run
check "seed present: a new user gets every book with no network request" '[ $rc = 0 ] && [ "$(calls)" = 0 ] && [ -f "$D/$N1" ] && [ -f "$D/$N2" ] && [ -f "$D/$N3" ]' "$T/out"
rm -f "$D/$N2"
run
check "seed present, deleted by the user: not copied again" '[ $rc = 0 ] && [ ! -e "$D/$N2" ] && [ "$(calls)" = 0 ]' "$T/out"
rm -rf "$D" "$S"; echo broken > "$SD/$N3"
run
check "seed file with a wrong sha256 (an older image): only that one is downloaded" '[ $rc = 0 ] && [ "$(calls)" = 2 ] && grep -q "${U3##*/}" "$FAKE_LOG" && cmp -s "$SD/$N3" "$T/srv/${U3##*/}" && cmp -s "$D/$N3" "$T/srv/${U3##*/}"' "$T/out"
rm -rf "$D" "$S"; rm -f "$SD/$N1"
BOOKS_ARGS=--deliver run
check "--deliver (session start): from the seed only, never a request; a book not in the seed waits" '[ $rc = 0 ] && [ "$(calls)" = 0 ] && [ ! -e "$D/$N1" ] && [ -f "$D/$N2" ] && ! grep -qxF "$N1" "$S"' "$T/out"
rm -rf "$H"; mkdir -p "$D"; cp "$T/srv/${U1##*/}" "$D/$N1"
run
check "seed missing: the user's matching copy fills it, no download for that book" '[ $rc = 0 ] && cmp -s "$SD/$N1" "$T/srv/${U1##*/}" && ! grep -q "${U1##*/}" "$FAKE_LOG"' "$T/out"
rm -rf "$H"; : > "$T/mark"
run OMK_BOOKS_IMAGE_MARK="$T/mark"
check "base image build: the seed is filled, nothing goes into a home" '[ $rc = 0 ] && [ -f "$SD/$N1" ] && [ -f "$SD/$N3" ] && [ ! -e "$D" ]' "$T/out"
check "the seed is in the system tree updates keep (/usr/local/share/omarkable/books)" 'grep -q "SEED=\${OMK_BOOKS_SEED:-/usr/local/share/omarkable/books}" "$B"'
check "install.sh puts books.sh and books.txt in the system tree for the session's delivery" 'grep -q "put \"\$HERE/books.sh\" \"\$SHARE/books.sh\"" "$P/install.sh" && grep -q "put \"\$HERE/books.txt\" \"\$SHARE/books.txt\"" "$P/install.sh"'
check "session start delivers from the seed (omarkable-session-init runs books.sh --deliver)" 'grep -q "pen/books.sh" "$ROOT/rootfs/bin/omarkable-session-init" && grep -q -- "--deliver" "$ROOT/rootfs/bin/omarkable-session-init"'

# The Bible comes from eBible.org, which answers with the EPUB itself; books.sh accepts that host
# and nothing else beside Standard Ebooks.
U4=https://ebible.org/epub/eng-kjv2006.epub N4="The King James Bible.epub"
printf 'PK\003\004 fake bible\n' > "$T/srv/${U4##*/}"
cp "$T/list.good" "$T/list.se"
{ echo "# bible"; echo "$(sha "$T/srv/${U4##*/}") $U4 $N4"; echo "$(sha "$T/srv/${U4##*/}") https://example.org/epub/eng-kjv2006.epub Elsewhere.epub"; } > "$T/list"
rm -rf "$H"
run
check "bible: eBible.org's EPUB lands with one request, under its own name" '[ $rc = 0 ] && cmp -s "$D/$N4" "$T/srv/${U4##*/}" && [ "$(grep -c "eng-kjv2006" "$FAKE_LOG")" = 1 ] && grep -qxF "$N4" "$S"' "$T/out"
check "bible: any other host is refused as a bad line" '[ ! -e "$D/Elsewhere.epub" ] && ! grep -q example.org "$FAKE_LOG" && grep -q "bad line" "$T/out"' "$T/out"
rm -f "$D/$N4"
run
check "bible: deleted, it is not brought back" '[ ! -e "$D/$N4" ] && [ "$(calls)" = 0 ]' "$T/out"
cp "$T/list.se" "$T/list"

# --- 3. The catalog: Standard Ebooks in KOReader's OPDS list, downloads into the books folder ---------
# omarkable-defaults.lua merges into the user's own KOReader settings (run with KOReader's luajit by
# omarkable-pen before each start); the user patch lets KOReader's catalog download from Standard
# Ebooks, whose download links answer with a thank-you page that carries a token link.
MERGE=$P/config/koreader/omarkable-defaults.lua
PATCHF=$P/config/koreader/patches/2-omarkable-standardebooks.lua
check "catalog: the merge script and the KOReader patch exist" '[ -f "$MERGE" ] && [ -f "$PATCHF" ]'
check "catalog: omarkable-pen runs the merge with KOReader's luajit and installs the patch" 'grep -q "lib/koreader/luajit\" \"\$SHARE/koreader/omarkable-defaults.lua\"" "$P/bin/omarkable-pen" && grep -q "patches/2-omarkable-standardebooks.lua" "$P/bin/omarkable-pen"'
check "catalog: omarkable-pen leaves a running KOReader's settings alone" 'grep -q "pgrep .*luajit reader.lua" "$P/bin/omarkable-pen"'
check "catalog: install.sh installs both files" 'grep -q "config/koreader/omarkable-defaults.lua" "$P/install.sh" && grep -q "patches/2-omarkable-standardebooks.lua" "$P/install.sh"'
SEARCHF=$P/config/koreader/patches/2-omarkable-opds-search.lua
check "catalog: the search patch exists and omarkable-pen and install.sh install it" '[ -f "$SEARCHF" ] && grep -q "2-omarkable-opds-search.lua" "$P/bin/omarkable-pen" && grep -q "patches/2-omarkable-opds-search.lua" "$P/install.sh"'
ALLF=$P/config/koreader/patches/2-omarkable-searchall.lua
check "catalog: the search-all patch exists and omarkable-pen and install.sh install it" '[ -f "$ALLF" ] && grep -q "patches/2-omarkable-searchall.lua" "$P/bin/omarkable-pen" && grep -q "patches/2-omarkable-searchall.lua" "$P/install.sh"'
check "catalog: the search-all patch changes no KOReader file and keeps KOReader's own InputDialog" '! grep -q "io.open\|os.remove\|os.rename" "$ALLF" && grep -q "ui/widget/inputdialog" "$ALLF"'
# "Search all catalogs" with KOReader's own luajit, OPDS browser and parser against recorded searches
# (tests/searchall.lua; fixtures/searchall). Needs an unpacked KOReader for this machine's CPU
# (koreader-linux-arm64 on the FireFly or the tablet): OMK_KOREADER_DIR=<its lib/koreader>.
if [ -n "${OMK_KOREADER_DIR:-}" ] && [ -x "$OMK_KOREADER_DIR/luajit" ]; then
  (cd "$OMK_KOREADER_DIR" && ./luajit "$P/tests/searchall.lua" "$P/config/koreader/patches" "$P/tests/fixtures/searchall") > "$T/searchall.out" 2>&1
  check "search all: KOReader's own luajit and OPDS browser pass tests/searchall.lua" 'grep -q "^searchall: OK" "$T/searchall.out"' "$T/searchall.out"
else
  echo "skip search-all cases with KOReader's luajit (set OMK_KOREADER_DIR to an unpacked KOReader's lib/koreader)"
fi
LUA=$(command -v luajit || command -v lua || true)
if [ -z "$LUA" ] || [ ! -f "$MERGE" ]; then
  echo "skip catalog merge and patch cases (no luajit or lua on this computer, or no merge script)"
  [ -f "$MERGE" ] || fail=1
else
  K=$T/ko HH=$T/kohome ST=$T/kohome/.config/omarkable/koreader-defaults
  merge() { mkdir -p "$K/settings" "$(dirname "$ST")"; "$LUA" "$MERGE" "$K" "$HH" "$ST" > "$T/merge.out" 2>&1; rc=$?; }
  luaget() { # file, Lua expression on the table t: prints its value
    "$LUA" -e "local t = dofile('$1'); local v = $2; io.write(tostring(v))" 2>&1
  }
  rm -rf "$K" "$HH"; mkdir -p "$HH"
  merge
  C=' CCEL (Christian Classics Ethereal Library)=https://ccel.org/index/format/epub'
  # shellcheck disable=SC2016  # expanded by luaget
  urls='(function() local u = {} for i, s in ipairs(t.servers) do u[i] = s.title .. "=" .. s.url end return table.concat(u, " ") end)()'
  check "merge: no opds.lua yet: KOReader's own catalogs at addresses that answer, Standard Ebooks among them, CCEL last" '[ $rc = 0 ] && [ "$(luaget "$K/settings/opds.lua" "$urls")" = "Project Gutenberg=https://www.gutenberg.org/ebooks.opds/ Standard Ebooks=https://standardebooks.org/feeds/opds ManyBooks=http://manybooks.net/opds/index.php Internet Archive=https://archive.org/services/opds textos.info (Spanish)=https://www.textos.info/catalogo.atom Gallica (French)=https://gallica.bnf.fr/opds CCEL (Christian Classics Ethereal Library)=https://ccel.org/index/format/epub" ]' "$T/merge.out"
  # KOReader v2026.07.1's own list as KOReader writes it, plus a catalog of the user's own and one he
  # renamed: moved catalogs get their new address, his own and the rest stay as they are and in order.
  cat > "$K/settings/opds.lua" <<'EOF'
return {
    ["servers"] = {
        [1] = { ["title"] = "Project Gutenberg", ["url"] = "https://m.gutenberg.org/ebooks.opds/?format=opds" },
        [2] = { ["title"] = "Standard Ebooks", ["url"] = "https://standardebooks.org/feeds/opds" },
        [3] = { ["title"] = "ManyBooks", ["url"] = "http://manybooks.net/opds/index.php" },
        [4] = { ["title"] = "My library", ["url"] = "https://books.example.org/opds", ["username"] = "me" },
        [5] = { ["title"] = "Internet Archive", ["url"] = "https://bookserver.archive.org/" },
        [6] = { ["title"] = "textos.info (Spanish)", ["url"] = "https://www.textos.info/catalogo.atom" },
        [7] = { ["title"] = "Gallica (French)", ["url"] = "https://gallica.bnf.fr/opds" },
        [8] = { ["title"] = "Project Gutenberg - Search results", ["url"] = "https://m.gutenberg.org/ebooks.opds/?format=opds" },
    },
    ["downloads"] = { [1] = { ["file"] = "/home/omk/Documents/Books/A.epub", ["url"] = "https://www.gutenberg.org/a.epub" } },
}
EOF
  rm -f "$ST"
  merge
  check "merge: KOReader's moved catalogs in a user's list get their new address once; his own catalogs (one at an old address) and the rest stay in order; CCEL is added at the end" '[ $rc = 0 ] && [ "$(luaget "$K/settings/opds.lua" "$urls")" = "Project Gutenberg=https://www.gutenberg.org/ebooks.opds/ Standard Ebooks=https://standardebooks.org/feeds/opds ManyBooks=http://manybooks.net/opds/index.php My library=https://books.example.org/opds Internet Archive=https://archive.org/services/opds textos.info (Spanish)=https://www.textos.info/catalogo.atom Gallica (French)=https://gallica.bnf.fr/opds Project Gutenberg - Search results=https://m.gutenberg.org/ebooks.opds/?format=opds CCEL (Christian Classics Ethereal Library)=https://ccel.org/index/format/epub" ] && [ "$(luaget "$K/settings/opds.lua" "t.servers[4].username .. t.downloads[1].file")" = "me/home/omk/Documents/Books/A.epub" ]' "$T/merge.out"
  "$LUA" -e "local t = dofile('$K/settings/opds.lua'); t.servers[#t.servers + 1] = { title = 'Internet Archive', url = 'https://bookserver.archive.org/' }; local f = io.open('$K/settings/opds.lua', 'w'); local o = {} for i, s in ipairs(t.servers) do o[i] = string.format('{ title = %q, url = %q }', s.title, s.url) end f:write('return { servers = { ' .. table.concat(o, ', ') .. ' } }'); f:close()"
  merge
  check "merge: an old address the user adds back later is left as he has it" '[ $rc = 0 ] && grep -q bookserver.archive.org "$K/settings/opds.lua"' "$T/merge.out"
  rm -f "$ST"; printf 'return { servers = { [1] = { title = "A", url = "https://bookserver.archive.org/" }, [3] = { title = "B", url = "https://b.example.org/opds" }, [4] = { title = "SE", url = "https://standardebooks.org/feeds/opds" } } }' > "$K/settings/opds.lua"; cp "$K/settings/opds.lua" "$T/opds.holes"
  merge
  check "merge: a catalog list that is not a plain list is left byte for byte" '[ $rc = 0 ] && cmp -s "$K/settings/opds.lua" "$T/opds.holes"' "$T/merge.out"
  rm -f "$ST" "$K/settings/opds.lua"
  cat > "$K/settings/opds.lua" <<'EOF'
-- ./settings/opds.lua
return {
    ["downloads"] = {
        [1] = {
            ["file"] = "/home/omk/Documents/Books/Mine.epub",
            ["url"] = "https://books.example.org/mine.epub",
        },
    },
    ["servers"] = {
        [1] = {
            ["password"] = "s3cret",
            ["title"] = "My library",
            ["url"] = "https://books.example.org/opds",
            ["username"] = "me",
        },
    },
    ["settings"] = {
        ["filename_template"] = "%T",
    },
}
EOF
  rm -f "$ST"
  merge
  check "merge: a user's own list keeps its catalogs first and gains Standard Ebooks and CCEL" '[ $rc = 0 ] && [ "$(luaget "$K/settings/opds.lua" "t.servers[1].title .. t.servers[1].username .. t.servers[1].password")" = "My librarymes3cret" ] && [ "$(luaget "$K/settings/opds.lua" "t.servers[2].url .. \" \" .. t.servers[3].url")" = "https://standardebooks.org/feeds/opds https://ccel.org/index/format/epub" ] && [ "$(luaget "$K/settings/opds.lua" "#t.servers")" = 3 ]' "$T/merge.out"
  check "merge: the rest of opds.lua is kept (downloads, settings)" '[ "$(luaget "$K/settings/opds.lua" "t.downloads[1].file .. t.settings.filename_template")" = "/home/omk/Documents/Books/Mine.epub%T" ]'
  cp "$K/settings/opds.lua" "$T/opds.after"
  merge
  check "merge: a second run changes nothing" '[ $rc = 0 ] && cmp -s "$K/settings/opds.lua" "$T/opds.after"' "$T/merge.out"
  "$LUA" -e "local t = dofile('$K/settings/opds.lua'); t.servers[2] = nil; local f = io.open('$K/settings/opds.lua', 'w'); f:write(string.format('return { servers = { { title = %q, url = %q } } }', t.servers[1].title, t.servers[1].url)); f:close()"
  merge
  check "merge: Standard Ebooks and CCEL removed by the user are not added again" '[ $rc = 0 ] && [ "$(luaget "$K/settings/opds.lua" "#t.servers")" = 1 ] && ! grep -q -e standardebooks -e ccel.org "$K/settings/opds.lua"' "$T/merge.out"
  rm -f "$ST"; printf 'return { servers = { { title = "SE", url = "https://standardebooks.org/feeds/opds/" }, { title = "Mine", url = "http://www.ccel.org/index/format/epub" } } }' > "$K/settings/opds.lua"; cp "$K/settings/opds.lua" "$T/opds.had"
  merge
  check "merge: a list that already has Standard Ebooks and CCEL is left byte for byte" '[ $rc = 0 ] && cmp -s "$K/settings/opds.lua" "$T/opds.had"' "$T/merge.out"
  # The owner's case: a list already merged before CCEL existed (Standard Ebooks recorded) gains CCEL once.
  rm -f "$ST"; printf 'opds-standard-ebooks\nopds-moved-catalogs-2026-12\n' > "$ST"; printf 'return { servers = { { title = "Project Gutenberg", url = "https://www.gutenberg.org/ebooks.opds/" }, { title = "Internet Archive", url = "https://archive.org/services/opds" } } }' > "$K/settings/opds.lua"
  merge
  check "merge: a list merged before CCEL gains CCEL at the end, once; Standard Ebooks (recorded) is not added" '[ $rc = 0 ] && [ "$(luaget "$K/settings/opds.lua" "$urls")" = "Project Gutenberg=https://www.gutenberg.org/ebooks.opds/ Internet Archive=https://archive.org/services/opds'"$C"'" ] && grep -qx opds-ccel "$ST"' "$T/merge.out"
  cp "$K/settings/opds.lua" "$T/opds.ccel"; merge
  check "merge: CCEL is not added twice" '[ $rc = 0 ] && cmp -s "$K/settings/opds.lua" "$T/opds.ccel"' "$T/merge.out"
  rm -f "$ST"; printf 'return { servers = { {' > "$K/settings/opds.lua"; cp "$K/settings/opds.lua" "$T/opds.bad"
  merge
  check "merge: an unreadable opds.lua is left alone" '[ $rc = 0 ] && cmp -s "$K/settings/opds.lua" "$T/opds.bad"' "$T/merge.out"
  rm -f "$ST" "$K/settings/opds.lua"
  printf 'return {\n    ["lastdir"] = "/x",\n    ["n"] = 0.1,\n    ["big"] = 1234567890123,\n    ["s"] = "a\\"b\\nc",\n    ["flag"] = false,\n    ["list"] = { "a", "b" },\n}\n' > "$K/settings.reader.lua"
  merge
  check "merge: settings.reader.lua without a download folder gets ~/Documents/Books" '[ $rc = 0 ] && [ "$(luaget "$K/settings.reader.lua" "t.download_dir")" = "$HH/Documents/Books" ]' "$T/merge.out"
  check "merge: every other reader setting survives the rewrite" '[ "$(luaget "$K/settings.reader.lua" "t.lastdir .. t.n .. t.big .. t.s .. tostring(t.flag) .. t.list[2]")" = "$(printf "/x0.11234567890123a\"b\ncfalseb")" ]'
  rm -rf "$HH/.config"; printf 'return { }' > "$K/settings.reader.lua"; rm -f "$K/settings/opds.lua"
  mkdir -p "$K/settings"; "$LUA" "$MERGE" "$K" "$HH" "$ST" > "$T/merge.out" 2>&1; rc=$?
  check "merge: no record possible (no state folder): nothing is changed" '[ $rc = 0 ] && [ ! -e "$K/settings/opds.lua" ] && [ "$(cat "$K/settings.reader.lua")" = "return { }" ] && grep -q "nothing changed" "$T/merge.out"' "$T/merge.out"
  printf 'return { ["download_dir"] = "/mine" }' > "$K/settings.reader.lua"; rm -f "$ST"
  merge
  check "merge: a user's own download folder is kept" '[ "$(luaget "$K/settings.reader.lua" "t.download_dir")" = /mine ]' "$T/merge.out"

  # KOReader's global document defaults (the owner, 2026-12-29: "default in the app the Render mode
  # to book not web, and set L/R margins default to 20 (top and bottom can stay as 15)"): the keys
  # KOReader's own "Set as default" writes (copt_ + the option's name in creoptions.lua), only where
  # the user has no global value of his own; per-book settings (the .sdr sidecars) are never read.
  # KOReader v2026.07.1: Render mode is block_rendering_mode 0 legacy, 1 flat, 2 book, 3 web
  # (readertypeset.lua falls back to 3 for a new book when no global value is set).
  docdef() { luaget "$K/settings.reader.lua" "tostring(t.copt_block_rendering_mode) .. ' ' .. tostring(t.copt_h_page_margins and t.copt_h_page_margins[1]) .. ',' .. tostring(t.copt_h_page_margins and t.copt_h_page_margins[2]) .. ' ' .. tostring(t.copt_t_page_margin) .. ' ' .. tostring(t.copt_b_page_margin)"; }
  printf 'return {\n    ["download_dir"] = "/mine",\n    ["lastdir"] = "/x",\n}\n' > "$K/settings.reader.lua"; rm -f "$ST"
  mkdir -p "$HH/Books/A.sdr"; printf 'return {\n    ["copt_block_rendering_mode"] = 3,\n    ["copt_h_page_margins"] = { 10, 10 },\n}\n' > "$HH/Books/A.sdr/metadata.epub.lua"
  cp "$HH/Books/A.sdr/metadata.epub.lua" "$T/sidecar.before"
  merge
  check "docdefaults: no global values: Render mode book (2), L/R margins 20, top and bottom 15" '[ $rc = 0 ] && [ "$(docdef)" = "2 20,20 15 15" ]' "$T/merge.out"
  check "docdefaults: the other reader settings stay" '[ "$(luaget "$K/settings.reader.lua" "t.download_dir .. t.lastdir")" = "/mine/x" ]'
  check "docdefaults: a book's own settings (its sidecar) are untouched" 'cmp -s "$HH/Books/A.sdr/metadata.epub.lua" "$T/sidecar.before"'
  cp "$K/settings.reader.lua" "$T/reader.after"; merge
  check "docdefaults: a second run changes nothing" '[ $rc = 0 ] && cmp -s "$K/settings.reader.lua" "$T/reader.after"' "$T/merge.out"
  printf 'return {\n    ["copt_block_rendering_mode"] = 3,\n    ["copt_h_page_margins"] = { 12, 14 },\n    ["copt_t_page_margin"] = 5,\n}\n' > "$K/settings.reader.lua"; rm -f "$ST"
  merge
  check "docdefaults: the user's own global values stay (web, 12/14, top 5); only the unset bottom gets 15" '[ $rc = 0 ] && [ "$(docdef)" = "3 12,14 5 15" ]' "$T/merge.out"
  printf 'return { }\n' > "$K/settings.reader.lua"
  merge
  check "docdefaults: once applied, a value the user later cleared is not written again" '[ $rc = 0 ] && [ "$(docdef)" = "nil nil,nil nil nil" ]' "$T/merge.out"
  check "docdefaults: the seed for new installs carries the same values" 'grep -q "\"copt_block_rendering_mode\"\] = 2," "$P/config/koreader/settings.reader.lua" && grep -q "\"copt_h_page_margins\"\] = { 20, 20 }," "$P/config/koreader/settings.reader.lua" && grep -q "\"copt_t_page_margin\"\] = 15," "$P/config/koreader/settings.reader.lua" && grep -q "\"copt_b_page_margin\"\] = 15," "$P/config/koreader/settings.reader.lua"'

  # The patch, with KOReader's modules stood in: the original downloadFile records the URL it gets.
  printf '<?xml version="1.0"?>\n<html><head><meta http-equiv="refresh" content="0; url=/ebooks/a/b/downloads/a_b.epub?download-token=1.ab&amp;x=1" /></head></html>\n' > "$T/thanks.html"
  cat > "$T/harness.lua" <<'EOF'
local page, user, url = os.getenv("PAGE"), os.getenv("USER_NAME"), os.getenv("URL")
local got
package.preload["opdsbrowser"] = function() return { downloadFile = function(self, p, u) got = u; return true end } end
package.preload["socket.http"] = function() return { request = function(req)
  if page == "down" then return nil, "timeout" end
  local f = io.open(page, "rb"); req.sink(f:read("*a")); f:close(); return 1, 200, {}, "HTTP/1.1 200 OK" end } end
package.preload["ltn12"] = function() return { sink = { table = function(t) return function(c) if c then t[#t + 1] = c end return 1 end end } } end
package.preload["socket"] = function() return { skip = function(n, ...) return select(n + 1, ...) end } end
package.preload["socketutil"] = function() return { set_timeout = function() end, reset_timeout = function() end } end
package.preload["logger"] = function() return { dbg = function() end, info = function() end, warn = function() end } end
dofile(arg[1])
require("opdsbrowser").downloadFile({}, "/tmp/x.epub", url, user ~= "" and user or nil, nil)
io.write(tostring(got))
EOF
  # shellcheck disable=SC2034  # read inside the check strings
  SEU=https://standardebooks.org/ebooks/a/b/downloads/a_b.epub
  pr() { env PAGE="$1" URL="$2" USER_NAME="${3:-}" "$LUA" "$T/harness.lua" "$PATCHF" 2>&1; }
  check "patch: a Standard Ebooks download follows the thank-you page's token link" '[ "$(pr "$T/thanks.html" "$SEU")" = "https://standardebooks.org/ebooks/a/b/downloads/a_b.epub?download-token=1.ab&x=1" ]'
  check "patch: other catalogs' downloads are untouched" '[ "$(pr "$T/thanks.html" https://books.example.org/a.epub)" = https://books.example.org/a.epub ]'
  check "patch: a patron's login (a username) downloads directly" '[ "$(pr "$T/thanks.html" "$SEU" patron@example.org)" = "$SEU" ]'
  check "patch: no page or no token link: the original link, as KOReader does" '[ "$(pr down "$SEU")" = "$SEU" ] && [ "$(pr "$T/merge.out" "$SEU")" = "$SEU" ]'

  # What KOReader saves: the stood-in original writes the thank-you page for a link without a token
  # (or for every link with ALWAYS=1) and a ZIP for the token link, then calls the callback, as
  # KOReader does after a 200. Prints: links fetched | return value | first bytes left | callback.
  cat > "$T/harness2.lua" <<'EOF'
local page, url, lp, thanks, always = os.getenv("PAGE"), os.getenv("URL"), os.getenv("LP"), os.getenv("THANKS"), os.getenv("ALWAYS")
local calls, cb = {}, "none"
package.preload["opdsbrowser"] = function() return { downloadFile = function(self, p, u, user, pw, callback)
  calls[#calls + 1] = u
  local f = io.open(p, "wb")
  if u:match("download%-token=") and always ~= "1" then f:write("PK\3\4book") else local g = io.open(thanks, "rb"); f:write(g:read("*a")); g:close() end
  f:close()
  if callback then callback(p) end
  return true end } end
package.preload["socket.http"] = function() return { request = function(req)
  if page == "down" then return nil, "timeout" end
  local f = io.open(page, "rb"); req.sink(f:read("*a")); f:close(); return 1, 200, {}, "HTTP/1.1 200 OK" end } end
package.preload["ltn12"] = function() return { sink = { table = function(t) return function(c) if c then t[#t + 1] = c end return 1 end end } } end
package.preload["socket"] = function() return { skip = function(n, ...) return select(n + 1, ...) end } end
package.preload["socketutil"] = function() return { set_timeout = function() end, reset_timeout = function() end } end
package.preload["logger"] = function() return { dbg = function() end, info = function() end, warn = function() end } end
dofile(arg[1])
local ret = require("opdsbrowser").downloadFile({}, lp, url, nil, nil, function(p) cb = p end)
local f = io.open(lp, "rb"); local head = f and f:read(2) or "gone"; if f then f:close() end
io.write(table.concat(calls, " "), "|", tostring(ret), "|", head, "|", cb)
EOF
  # shellcheck disable=SC2034  # read inside the check strings
  SET=$SEU'?download-token=1.ab&x=1'
  pr2() { rm -f "$T/book.epub"; env PAGE="$1" URL="$SEU" LP="$T/book.epub" THANKS="$T/thanks.html" ALWAYS="${2:-0}" "$LUA" "$T/harness2.lua" "$PATCHF" 2>&1; }
  check "patch: the token request failing, KOReader's saved thank-you page is followed to the book (never kept as the EPUB)" '[ "$(pr2 down)" = "$SEU $SET|true|PK|$T/book.epub" ]'
  check "patch: Standard Ebooks sending a page even for the token link: the page is deleted, no 'open it?' callback, false returned" '[ "$(pr2 "$T/thanks.html" 1)" = "$SET|false|gone|none" ] && [ "$(pr2 down 1)" = "$SEU $SET|false|gone|none" ]'
  check "patch: the token link answering with the book: one download, callback, true" '[ "$(pr2 "$T/thanks.html")" = "$SET|true|PK|$T/book.epub" ]'

  # The search patch, with KOReader's modules stood in. KOReader's own getSearchTemplate shows a
  # message (the "Catalog not found." of a missing description); a stood-in genItemTableFromCatalog
  # sets search_url as KOReader v2026.07.1 does with no template (the catalog's own address).
  # Prints: template from getSearchTemplate | messages shown | search_url after a catalog without a
  # template | the same with the catalog's own {searchTerms} link.
  printf '<?xml version="1.0"?>\n<OpenSearchDescription xmlns="http://a9.com/-/spec/opensearch/1.1/"><Url type="application/atom+xml;profile=opds-catalog" template="https://books.example.org/search?q={searchTerms}"/></OpenSearchDescription>\n' > "$T/osd.xml"
  cat > "$T/harness3.lua" <<'EOF'
local page, osd = os.getenv("PAGE"), os.getenv("OSD")
local shown = 0
package.preload["opdsbrowser"] = function() return {
  search_template_type = "application/atom%+xml",
  getSearchTemplate = function(self, u) shown = shown + 1 end,
  genItemTableFromCatalog = function(self, catalog, item_url) self.search_url = item_url; return {} end,
} end
package.preload["socket.http"] = function() return { request = function(req)
  if page == "down" then return nil, "timeout" end
  if page == "404" then req.sink("<html>404</html>"); return 1, 404, {}, "HTTP/1.1 404 Not Found" end
  local f = io.open(page, "rb"); req.sink(f:read("*a")); f:close(); return 1, 200, {}, "HTTP/1.1 200 OK" end } end
package.preload["socket.url"] = function() return { absolute = function(b, r) return r:match("^https?:") and r or b:match("^(https?://[^/]+)") .. r end } end
package.preload["ltn12"] = function() return { sink = { table = function(t) return function(c) if c then t[#t + 1] = c end return 1 end end } } end
package.preload["socket"] = function() return { skip = function(n, ...) return select(n + 1, ...) end } end
package.preload["socketutil"] = function() return { set_timeout = function() end, reset_timeout = function() end } end
package.preload["logger"] = function() return { dbg = function() end, info = function() end, warn = function() end } end
package.preload["opdsparser"] = function() return { parse = function(self, x)
  local tpl, ty = x:match('<Url type="([^"]+)" template="([^"]+)"')
  if not tpl then return {} end
  return { OpenSearchDescription = { Url = { { type = tpl, template = ty } } } } end } end
dofile(arg[1])
local B = require("opdsbrowser")
local t = B.getSearchTemplate(B, osd)
B:genItemTableFromCatalog({ feed = { link = {} } }, "https://books.example.org/opds")
local plain = tostring(B.search_url)
B:genItemTableFromCatalog({ feed = { link = { { type = "application/atom+xml", rel = "search", href = "/opds/search?q={searchTerms}" } } } }, "https://books.example.org/opds")
io.write(tostring(t), "|", shown, "|", plain, "|", tostring(B.search_url))
EOF
  pr3() { env PAGE="$1" OSD="$2" "$LUA" "$T/harness3.lua" "$SEARCHF" 2>&1; }
  # shellcheck disable=SC2034  # read inside the check strings
  PGOSD=https://www.gutenberg.org/catalog/osd-books.xml
  check "search: Project Gutenberg's description missing (404): its search address, and no 'Catalog not found.' message" '[ "$(pr3 404 "$PGOSD")" = "https://www.gutenberg.org/ebooks/search.opds/?query=%s|0|nil|https://books.example.org/opds/search?q=%s" ]'
  check "search: Project Gutenberg unreachable: the same search address, no message" '[ "$(pr3 down "$PGOSD" | cut -d"|" -f1,2)" = "https://www.gutenberg.org/ebooks/search.opds/?query=%s|0" ]'
  check "search: a description that answers is used as it is (also for Project Gutenberg)" '[ "$(pr3 "$T/osd.xml" https://books.example.org/osd.xml | cut -d"|" -f1,2)" = "https://books.example.org/search?q=%s|0" ] && [ "$(pr3 "$T/osd.xml" "$PGOSD" | cut -d"|" -f1)" = "https://books.example.org/search?q=%s" ]'
  check "search: another catalog's missing description: no search address, no message, no Search entry that only reloads the catalog" '[ "$(pr3 404 https://books.example.org/osd.xml | cut -d"|" -f1,2,3)" = "nil|0|nil" ]'

  # The catalogs patch: CCEL read from its ePub page (fixture: the real page trimmed to 5 works),
  # Internet Archive downloads tried again on a server error, and the download buttons (fixture: the
  # real Internet Archive OPDS entry of the Athanasius book the owner tried, recorded 2026-12-30).
  CATF=$P/config/koreader/patches/2-omarkable-opds-catalogs.lua
  FIX=$P/tests/fixtures
  cat > "$T/harness4.lua" <<'EOF'
local mode, fix = os.getenv("MODE"), os.getenv("FIX")
local requests, sleeps, ko, shown, got = 0, 0, 0, nil, nil
local codes = {}
for c in (os.getenv("CODES") or ""):gmatch("[^,]+") do codes[#codes + 1] = c end
package.preload["opdsbrowser"] = function() return {
  parseFeed = function(self, u) return "orig" end,
  downloadFile = function(self, p, u, user, pw, cb) ko = ko + 1; return "ko" end,
  showDownloads = function(self, item) shown = item.acquisitions end,
} end
package.preload["socket.http"] = function() return { request = function(req)
  requests = requests + 1
  if mode == "ccel" or mode == "down" then
    if mode == "down" then return nil, "timeout" end
    local f = io.open(fix .. "/ccel-epub-list.html", "rb"); req.sink(f:read("*a")); f:close(); return 1, 200, {}, "HTTP/1.1 200 OK"
  end
  local c = codes[requests] or "500"
  if c == "none" then return nil, "timeout" end
  req.sink(c == "200" and "%PDF-1.5 book" or "<html>error</html>"); req.sink(nil)
  return 1, tonumber(c), {}, "HTTP/1.1 " .. c
end } end
package.preload["ltn12"] = function() return { sink = {
  table = function(t) return function(c) if c then t[#t + 1] = c end return 1 end end,
  file = function(f) return function(c) if c then f:write(c) else f:close() end return 1 end end } } end
package.preload["socket"] = function() return { skip = function(n, ...) return select(n + 1, ...) end, sleep = function() sleeps = sleeps + 1 end } end
package.preload["socketutil"] = function() return { set_timeout = function() end, reset_timeout = function() end } end
package.preload["logger"] = function() return { dbg = function() end, info = function() end, warn = function() end } end
dofile(arg[1])
local B = require("opdsbrowser")
local LIST = "https://ccel.org/index/format/epub"
if mode == "ccel" then
  local f = B:parseFeed(LIST)
  local out = { tostring(f.is_opds2), #f.publications, f.links[1].rel .. " " .. f.links[1].href }
  for _, p in ipairs(f.publications) do
    local l = p.links[1]
    out[#out + 1] = p.metadata.title .. " / " .. tostring(p.metadata.author and p.metadata.author.name) .. " / " .. l.href .. " " .. l.type .. " " .. l.rel
  end
  local s = B:parseFeed(LIST .. "?query=St.%20Athanasius+incarnation")
  out[#out + 1] = "search " .. #s.publications .. " " .. (s.publications[1] and s.publications[1].metadata.title or "-") .. " requests " .. requests
  out[#out + 1] = "other " .. tostring(B:parseFeed("https://books.example.org/opds"))
  io.write(table.concat(out, "\n"))
elseif mode == "down" then
  local okp, err = pcall(B.parseFeed, B, LIST)
  io.write(tostring(okp), " ", tostring(err):match("CCEL: [^\n]*") or tostring(err))
elseif mode == "ia" then
  local lp = os.getenv("LP")
  local cb = "none"
  local r = B:downloadFile(lp, os.getenv("URL"), nil, nil, function(p) cb = p end)
  local f = io.open(lp, "rb"); local head = f and f:read(4); if f then f:close() end
  io.write(tostring(r), "|", requests, "|", ko, "|", cb == lp and "cb" or cb, "|", sleeps, "|", tostring(head))
elseif mode == "show" then
  -- The entry's acquisitions as KOReader v2026.07.1 builds them (getItemFromPublication): every link
  -- whose rel starts with http://opds-spec.org/acquisition, in order, with its type, title and href.
  local f = io.open(fix .. "/ia-athanasius-publication.json", "rb"); local j = f:read("*a"); f:close()
  local acq = {}
  for href, ty, rel, rest in j:gmatch('{"href": "(.-)", "type": "(.-)", "rel": "(.-)"(.-)}') do
    if rel:match("^http://opds%-spec%.org/acquisition") then acq[#acq + 1] = { href = href, type = ty, title = rest:match('"title": "(.-)"') } end
  end
  if os.getenv("EXTRA") == "epub" then acq[#acq + 1] = { href = "https://books.example.org/a.epub", type = "application/epub+zip", title = "EPUB" } end
  local before = {}
  for _, a in ipairs(acq) do before[#before + 1] = a.type .. ":" .. tostring(a.title) end
  B:showDownloads({ acquisitions = acq })
  local after = {}
  for _, a in ipairs(shown) do after[#after + 1] = a.type .. ":" .. tostring(a.title) end
  io.write(table.concat(before, ","), " => ", table.concat(after, ","))
end
EOF
  pr4() { env MODE="$1" FIX="$FIX" CODES="${2:-}" URL="${3:-}" EXTRA="${4:-}" LP="$T/dl.pdf" "$LUA" "$T/harness4.lua" "$CATF" 2>&1; }
  check "catalogs: the patch exists and omarkable-pen and install.sh install it" '[ -f "$CATF" ] && grep -q "2-omarkable-opds-catalogs.lua" "$P/bin/omarkable-pen" && grep -q "patches/2-omarkable-opds-catalogs.lua" "$P/install.sh"'
  ccel=$(pr4 ccel)
  check "ccel: the ePub page becomes an OPDS 2 catalog with a search link, one book per work" '[ "$(printf "%s\n" "$ccel" | sed -n 1,3p | tr "\n" "|")" = "true|5|search https://ccel.org/index/format/epub{?query}|" ]' "$T/merge.out"
  check "ccel: each book has its ePub link (author folder by first letter), title and author cleaned" 'printf "%s\n" "$ccel" | grep -qxF "On the Incarnation of the Word / St. Athanasius / https://ccel.org/ccel/a/athanasius/incarnation/cache/incarnation.epub application/epub+zip http://opds-spec.org/acquisition/open-access" && printf "%s\n" "$ccel" | grep -qxF "St. Anselm'"'"'s Book of Meditations and Prayers. / St. Anselm / https://ccel.org/ccel/a/anselm/meditations/cache/meditations.epub application/epub+zip http://opds-spec.org/acquisition/open-access" && printf "%s\n" "$ccel" | grep -qxF "1677/89 London Baptist Confession of Faith / nil / https://ccel.org/ccel/a/anonymous/bcf/cache/bcf.epub application/epub+zip http://opds-spec.org/acquisition/open-access"'
  check "ccel: Search finds the work by title and author words, with no second request" 'printf "%s\n" "$ccel" | grep -qxF "search 1 On the Incarnation of the Word requests 1"'
  check "ccel: other catalogs are read by KOReader as before" 'printf "%s\n" "$ccel" | grep -qxF "other orig"'
  check "ccel: an unreachable page is an error (KOReader shows its Cannot get catalog info)" '[ "$(pr4 down)" = "false CCEL: HTTP timeout" ]'
  IAU=$(sed -n 's/.*"href": "\([^"]*glob_pattern=[^"]*\)".*/\1/p' "$FIX/ia-athanasius-publication.json")
  check "ia: the fixture's download link is the archive.org PDF link KOReader requested" '[ "$IAU" = "https://archive.org/services/opds/book/athanasiusdeinca0000atha?glob_pattern=*.pdf" ]'
  check "ia: a 500 from the data server is tried again quietly; the book lands, callback once, KOReader not asked" '[ "$(pr4 ia 500,200 "$IAU")" = "true|2|0|cb|1|%PDF" ]'
  check "ia: no answer, then the book: lands on the second try" '[ "$(pr4 ia none,200 "$IAU")" = "true|2|0|cb|1|%PDF" ]'
  check "ia: two quiet failures: KOReader's own try (and its message) comes third" '[ "$(pr4 ia 500,500 "$IAU")" = "ko|2|1|none|2|nil" ]'
  check "ia: a 404 is not tried again quietly: KOReader's own try right away" '[ "$(pr4 ia 404 "$IAU")" = "ko|1|1|none|0|nil" ]'
  check "ia: other catalogs' downloads go to KOReader untouched" '[ "$(pr4 ia 500,200 https://books.example.org/a.pdf)" = "ko|0|1|none|0|nil" ]'
  check "buttons: Internet Archive's web reader page is left out and its PDF button says PDF (fixture entry)" '[ "$(pr4 show)" = "text/html:nil,application/pdf:Internet Archive => application/pdf:nil" ]'
  check "buttons: a book with EPUB and PDF shows the EPUB first" '[ "$(pr4 show "" "" epub)" = "text/html:nil,application/pdf:Internet Archive,application/epub+zip:EPUB => application/epub+zip:EPUB,application/pdf:nil" ]'
fi

# --- 4. Optional: the real pins against standardebooks.org ---------------------------------------
if [ "${OMK_BOOKS_ONLINE:-0}" = 1 ]; then
  O=$T/online
  env OMK_BOOKS_DIR="$O" OMK_BOOKS_STATE="$T/online.state" OMK_BOOKS_SEED="$T/online-seed" OMK_BOOKS_IMAGE_MARK="$T/no-mark" bash "$B" > "$T/out" 2>&1; rc=$?
  sed 's/^/     | /' "$T/out"
  # shellcheck disable=SC2034  # rc is read inside the check string
  orc=$rc
  check "online: every pinned book downloads and matches ($cnt)" '[ $orc = 0 ] && [ "$(ls "$O" | grep -c "\.epub$")" = "$cnt" ]' "$T/out"
fi

[ $fail = 0 ] && echo "test-books: OK"
exit $fail

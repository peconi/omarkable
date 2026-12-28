#!/usr/bin/env bash
# apps/rmsync/tests/e2e-rmedit.sh: end-to-end run of omarkable-rmsync's in-place writes against a
# self-hosted rmfakecloud (never reMarkable's cloud). Run as the session user, already paired with
# that cloud (tests/e2e-rmfakecloud.sh pairs):
#   apps/rmsync/tests/e2e-rmedit.sh
# Every write goes to notebooks this script makes itself. Prints every command and its output;
# exits non-zero at the first failed check.
set -euo pipefail
CLI=${OMK_RMSYNC_CLI:-omarkable-rmsync}
CONF=${XDG_CONFIG_HOME:-$HOME/.config}/omarkable/rmsync
HOST=$(cat "$CONF/host" 2>/dev/null || true)
case $HOST in
  "" | *remarkable.com* | *remarkable.engineering*) echo "refusing: pair with a self-hosted cloud first (host: ${HOST:-none})" >&2; exit 2 ;;
esac
PY=${OMK_RMSYNC_PY:-/usr/local/lib/omarkable/rmsync/venv/bin/python3}
RMAPI=${OMK_RMSYNC_RMAPI:-/usr/local/lib/omarkable/rmsync/rmapi}
BACKUPS=${XDG_DATA_HOME:-$HOME/.local/share}/omarkable/rmsync/backups
export OMK_RMSYNC_PAUSE=0
W=$(mktemp -d "${TMPDIR:-/tmp}/omk-rmedit-e2e.XXXXXX")
trap 'rm -rf "$W"' EXIT
run() { printf '\n$ %s\n' "$*"; "$@"; }
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; exit 1; fi; }
# rmapi as a second, independent client (the "other device" of the conflict tests)
other() { env RMAPI_CONFIG="$CONF/rmapi.conf" XDG_CACHE_HOME="$W/other-cache" RMAPI_HOST="$HOST" "$RMAPI" -ni "$@"; }
latest_backup() { ls -td "$BACKUPS"/*/* | head -1; }
N="omarkable edit test $$"
F="omk-e2e-folder-$$"

cat > "$W/strokes.json" <<'EOF'
{"strokes": [
  {"tool": "fineliner", "points": [[-500, 300], [500, 300], [500, 900], [-500, 900], [-500, 300]]},
  {"tool": "fineliner", "points": [[-500, 300], [500, 900]]},
  {"tool": "ballpoint", "points": [[-500, 1100], [-300, 1000], [-100, 1200], [100, 1000], [300, 1200]]},
  {"tool": "marker", "width": 6, "points": [[-400, 1500], [0, 1400], [400, 1500]]}
]}
EOF
cat > "$W/layer.json" <<'EOF'
{"strokes": [
  {"tool": "fineliner", "color": "blue", "width": 3, "points": [[-600, 200], [600, 200]]},
  {"tool": "fineliner", "color": "red", "width": 3, "points": [[-600, 1700], [0, 1800], [600, 1700]]}
]}
EOF
# Reads a downloaded .rmdoc and prints: pages, then per page the layers as name:lines.
cat > "$W/layers.py" <<'EOF'
import io, json, sys, zipfile
from rmscene import read_tree, scene_items as si
z = zipfile.ZipFile(sys.argv[1])
cn = next(n for n in z.namelist() if n.endswith(".content") and "/" not in n)
doc = cn[:-8]
c = json.loads(z.read(cn))
pages = [p for p in c["cPages"]["pages"] if not (p.get("deleted") or {}).get("value")]
pages.sort(key=lambda p: (p["idx"]["value"], p["id"]))
out = [f"pages={len(pages)}"]
for n, p in enumerate(pages, 1):
    name = f"{doc}/{p['id']}.rm"
    if name not in z.namelist():
        out.append(f"p{n}=empty")
        continue
    t = read_tree(io.BytesIO(z.read(name)))
    out.append(f"p{n}=" + ",".join(f"{g.label.value}:{sum(1 for x in g.children.values() if isinstance(x, si.Line))}"
                                  for g in t.root.children.values()))
print(" ".join(out))
EOF
inspect() { rm -rf "$W/get"; mkdir -p "$W/get"; (cd "$W/get" && other get --id "$1" >/dev/null) && "$PY" "$W/layers.py" "$W"/get/*.rmdoc; }
docid() { "$CLI" ls "${1%/*}/" | awk -F'\t' -v n="${1##*/}" '$1 == n {print $3}'; }

run "$CLI" new "$N" --strokes "$W/strokes.json"
ID=$(docid "/$N")
check "the new notebook has an id" '[ -n "$ID" ]'
check "starts as one page, one layer, 4 lines" '[ "$(inspect "$ID")" = "pages=1 p1=Layer 1:4" ]'

run "$CLI" append-page "/$N"
run "$CLI" add-layer "/$N" --page 1 --strokes "$W/layer.json"
got=$(inspect "$ID"); echo "rmapi's download, read by rmscene: $got"
check "page appended, layer added, the 4 old lines untouched" '[ "$got" = "pages=2 p1=Layer 1:4,omarkable:2 p2=Layer 1:0" ]'
run "$CLI" get "/$N" --svg --out "$W/drawn"
check "both pages drawn" '[ -s "$W/drawn/$N.svg/page-002.svg" ] && [ "$(head -c 5 "$W/drawn/$N.pdf")" = "%PDF-" ]'
lines=$(grep -c '<polyline\|<path' "$W/drawn/$N.svg/page-001.svg" || true)
check "page 1 draws at least the 6 lines ($lines)" '[ "$lines" -ge 6 ]'
run "$RMAPI" version >/dev/null
check "rmapi geta (ddvk's own v6 reader) draws the edited notebook" '(cd "$W" && other geta "/$N" >/dev/null 2>&1) && ls "$W"/*.pdf >/dev/null'

# The pen-app round trip without the GUI: prepare page 2, add a stroke the way Xournal++ saves one.
run "$CLI" edit "/$N" --page 2 --no-wait
S=$(ls -td "${XDG_DATA_HOME:-$HOME/.local/share}"/omarkable/rmsync/edits/* | head -1)
"$PY" - "$S/page.xopp" <<'EOF'
import gzip, sys
p = sys.argv[1]
x = gzip.decompress(open(p, "rb").read()).decode()
x = x.replace("<layer>\n</layer>", '<layer>\n<stroke tool="pen" ts="0" fn="" color="#3333ccff" width="2.26 2.0 1.5 1.0">'
              "40 40 200 120 300 300 400 500</stroke>\n</layer>")
open(p, "wb").write(gzip.compress(x.encode()))
EOF
run "$CLI" write-back "$S" --yes
got=$(inspect "$ID"); echo "after write-back: $got"
check "the pen-app stroke is a new layer on page 2" '[ "$got" = "pages=2 p1=Layer 1:4,omarkable:2 p2=Layer 1:0,omarkable:1" ]'
out=$("$CLI" write-back "$S" --yes); echo "$out"
check "a second write-back of the same save writes nothing" 'grep -q "already written back" <<< "$out"'

run "$CLI" rename "/$N" "$N renamed"
run "$CLI" mkdir "/$F"
run "$CLI" move "/$N renamed" "/$F"
check "renamed and moved" '"$CLI" ls "/$F" | grep -q "^$N renamed"'

n0=$(ls -d "$BACKUPS"/*/* | wc -l)
if OMK_RMSYNC_EDIT_ALLOW="some other notebook" "$CLI" rename "/$F/$N renamed" "x" 2> "$W/err"; then echo "FAIL allowlist"; exit 1; fi
cat "$W/err"
check "outside the allowlist: refused, no backup taken" 'grep -q "not in OMK_RMSYNC_EDIT_ALLOW" "$W/err" && [ "$(ls -d "$BACKUPS"/*/* | wc -l)" = "$n0" ]'

# Conflict: another client renames the same notebook while our write waits before its root swap.
echo; echo '$ (rename, paused before the swap) + another client renames the same notebook'
OMK_RMSYNC_TEST_PAUSE_BEFORE_SWAP=8 "$CLI" rename "/$F/$N renamed" "ours" > "$W/ours.out" 2> "$W/ours.err" &
pid=$!
sleep 3
other mv "/$F/$N renamed" "/$F/theirs"
rc=0; wait "$pid" || rc=$?
cat "$W/ours.out" "$W/ours.err"
check "our write stopped (exit 1) and overwrote nothing" '[ "$rc" = 1 ] && grep -q "nothing was overwritten" "$W/ours.err"'
check "the other client's rename stands" '"$CLI" ls "/$F" | grep -q "^theirs"'
B=$(latest_backup)
check "both versions are kept: the backup (before) and our edit" 'grep -q "\"result\": \"conflict\"" "$B/backup.json" && grep -q "\"visibleName\": \"ours\"" "$B"/edited/files/*.metadata && grep -q "renamed" "$B"/files/*.metadata'

# A change to ANOTHER document meanwhile: our write re-bases onto it and goes through.
echo; echo '$ (append-page, paused before the swap) + another client uploads a different document'
printf '%%PDF-1.4\n%%omk\n' > "$W/other-$$.pdf"
OMK_RMSYNC_TEST_PAUSE_BEFORE_SWAP=8 "$CLI" append-page "/$F/theirs" > "$W/ours.out" 2>&1 &
pid=$!
sleep 3
other put "$W/other-$$.pdf" >/dev/null
rc=0; wait "$pid" || rc=$?
cat "$W/ours.out"
check "our write went through after the other upload" '[ "$rc" = 0 ] && "$CLI" ls / | grep -q "^other-$$"'
check "page 3 is there" '[ "$(inspect "$ID" | cut -d" " -f1)" = "pages=3" ]'

# Restore: the last write can be undone; an older backup is refused unless --force.
B=$(latest_backup)
run "$CLI" restore "$B"
check "restored to two pages" '[ "$(inspect "$ID" | cut -d" " -f1)" = "pages=2" ]'
OLD=$(ls -td "$BACKUPS/$ID"/* | tail -1)
if "$CLI" restore "$OLD" 2> "$W/err"; then echo "FAIL old restore"; exit 1; fi
cat "$W/err"
check "an older backup is refused while later changes exist" 'grep -q -- "--force" "$W/err"'
run "$CLI" backups "$ID"

run "$CLI" sync --force
check "the mirror has the edited notebook" '[ -s "${OMK_RMSYNC_DIR:-$HOME/reMarkable}/$F/theirs.pdf" ]'
echo "e2e-rmedit: all checks passed"

#!/usr/bin/env bash
# apps/rmsync/tests/e2e-rmfakecloud.sh: end-to-end run of omarkable-rmsync against a self-hosted
# rmfakecloud (never reMarkable's cloud). Run as the session user, after apps/rmsync/install.sh:
#   OMK_E2E_HOST=http://127.0.0.1:3189 OMK_E2E_CODE=abcdefgh apps/rmsync/tests/e2e-rmfakecloud.sh
# OMK_E2E_CODE is a one-time code from the rmfakecloud web UI (or its /ui/api/newcode).
# Prints every command and its output; exits non-zero at the first failed check.
set -euo pipefail
HOST=${OMK_E2E_HOST:?set OMK_E2E_HOST to the rmfakecloud URL}
CODE=${OMK_E2E_CODE:?set OMK_E2E_CODE to a one-time code}
case $HOST in *remarkable.com*|*remarkable.engineering*) echo "refusing: this test is for a self-hosted cloud" >&2; exit 2 ;; esac
CLI=${OMK_RMSYNC_CLI:-omarkable-rmsync}
export OMK_RMSYNC_PAUSE=0
W=$(mktemp -d "${TMPDIR:-/tmp}/omk-rmsync-e2e.XXXXXX")
trap 'rm -rf "$W"' EXIT
run() { printf '\n$ %s\n' "$*"; "$@"; }
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; exit 1; fi; }

run "$CLI" status
run "$CLI" pair --host "$HOST" --code "$CODE" --no-sync   # this script runs its own syncs
conf=${XDG_CONFIG_HOME:-$HOME/.config}/omarkable/rmsync/rmapi.conf
run stat -c '%a %n' "$(dirname "$conf")" "$conf"
check "token file is 0600" '[ "$(stat -c %a "$conf")" = 600 ]'

# A two-page PDF made here (rsvg-convert), uploaded as a new document.
for n in 1 2; do
  printf '<svg xmlns="http://www.w3.org/2000/svg" width="595" height="842"><text x="60" y="120" font-size="40">omarkable test page %s</text></svg>\n' "$n" > "$W/p$n.svg"
done
rsvg-convert -f pdf -o "$W/omarkable-test.pdf" "$W/p1.svg" "$W/p2.svg"
run "$CLI" put "$W/omarkable-test.pdf"
run "$CLI" ls /
check "the PDF is in the cloud" '"$CLI" ls / | grep -q "^omarkable-test"'

# A new notebook whose page is written here in the v6 format (rmscene), then read back from the cloud.
cat > "$W/strokes.json" <<'EOF'
{"strokes": [
  {"tool": "fineliner", "points": [[-500, 300], [500, 300], [500, 900], [-500, 900], [-500, 300]]},
  {"tool": "fineliner", "points": [[-500, 300], [500, 900]]},
  {"tool": "ballpoint", "color": "black", "points": [[-500, 1100], [-300, 1000], [-100, 1200], [100, 1000], [300, 1200], [500, 1100]]},
  {"tool": "marker", "width": 6, "points": [[-400, 1500], [0, 1400], [400, 1500]]}
]}
EOF
run "$CLI" new "omarkable pen test" --strokes "$W/strokes.json" --out "$W/pen-test.rmdoc"
run "$CLI" get "/omarkable pen test" --svg --out "$W/got"
check "the notebook rendered to PDF" '[ "$(head -c 5 "$W/got/omarkable pen test.pdf")" = "%PDF-" ]'
strokes=$(grep -c '<polyline\|<path' "$W/got/omarkable pen test.svg/page-001.svg" || true)
echo "strokes drawn on page 1: $strokes"
check "all 4 strokes came back" '[ "$strokes" -ge 4 ]'

# Mirror, then a rerun that transfers nothing.
run "$CLI" sync --force
mirror=${OMK_RMSYNC_DIR:-$HOME/reMarkable}
run ls -la "$mirror"
check "mirror has the PDF" '[ -s "$mirror/omarkable-test.pdf" ]'
check "mirror has the notebook" '[ -s "$mirror/omarkable pen test.pdf" ]'
out=$("$CLI" sync --force)
printf '\n$ %s sync --force\n%s\n' "$CLI" "$out"
check "a rerun transfers nothing" 'grep -q "nothing to transfer" <<< "$out"'
run "$CLI" sync
run "$CLI" status
echo "e2e: all checks passed"

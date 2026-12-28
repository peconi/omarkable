#!/usr/bin/env bash
# apps/whatsapp/tests/test-whatsapp.sh: apps/whatsapp/install.sh against a fake upstream share, no
# tablet needed (bash 3.2 or later, Mac or Linux).
#   1. the tile is upstream's launcher (omarchy-launch-webapp, icon) plus Brave's window class,
#      keywords and omarkable's marker; one StartupWMClass only
#   2. a rerun changes nothing; a dry run writes nothing
#   3. an upstream entry that no longer opens WhatsApp Web with omarchy-launch-webapp is refused
#   4. without upstream's entry the same lines are written
# Exit 0 when every check passed.
set -u
HERE=$(cd "$(dirname "$0")/.." && pwd)
INST=${OMK_WHATSAPP_INSTALL:-$HERE/install.sh}
T=$(mktemp -d "${TMPDIR:-/tmp}/omk-whatsapp-test.XXXXXX")
trap 'rm -rf "$T"' EXIT
pass=0 fail=0
ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; [ $# -gt 1 ] && printf '     %s\n' "$2"; }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "got [$2], want [$3]"; fi; }
line() { if grep -qx -- "$3" "$2" 2>/dev/null; then ok "$1"; else bad "$1" "no line [$3] in $2"; fi; }

mkdir -p "$T/omarchy/applications" "$T/apps"
cat > "$T/omarchy/applications/WhatsApp.desktop" <<'EOF'
[Desktop Entry]
Version=1.0
Name=WhatsApp
Exec=omarchy-launch-webapp https://web.whatsapp.com/
StartupWMClass=chrome-web.whatsapp.com__-Default
Terminal=false
Type=Application
Icon=whatsapp
StartupNotify=true
EOF
export OMARCHY_PATH=$T/omarchy OMK_APPS_DIR=$T/apps
E=$T/apps/WhatsApp.desktop

# 1.
bash "$INST" 2>/dev/null; eq "install exits 0" "$?" 0
line "upstream's launcher" "$E" "Exec=omarchy-launch-webapp https://web.whatsapp.com/"
line "upstream's icon" "$E" "Icon=whatsapp"
line "Brave's window class" "$E" "StartupWMClass=brave-web.whatsapp.com__-Default"
eq "one window class line" "$(grep -c '^StartupWMClass=' "$E")" 1
line "omarkable's marker" "$E" "X-omarkable-app=whatsapp"
grep -q '^Keywords=.*whatsapp' "$E" && ok "keywords" || bad "keywords"
# 2.
before=$(cat "$E")
msg=$(bash "$INST" 2>&1)
eq "rerun: same file" "$(cat "$E")" "$before"
case $msg in *"up to date"*) ok "rerun: says up to date";; *) bad "rerun message" "$msg";; esac
rm -f "$E"
OMK_DRY_RUN=1 bash "$INST" 2>/dev/null
[ ! -e "$E" ] && ok "dry run writes nothing" || bad "dry run wrote $E"
# 3.
sed -i.bak 's|^Exec=.*|Exec=omarchy-launch-webapp https://example.com/|' "$T/omarchy/applications/WhatsApp.desktop"
bash "$INST" 2>/dev/null; eq "changed upstream Exec: refused" "$?" 1
[ ! -e "$E" ] && ok "changed upstream Exec: nothing written" || bad "changed upstream Exec: wrote $E"
# 4.
rm -f "$T/omarchy/applications/WhatsApp.desktop"
bash "$INST" 2>/dev/null; eq "no upstream entry: exits 0" "$?" 0
line "no upstream entry: same launcher" "$E" "Exec=omarchy-launch-webapp https://web.whatsapp.com/"

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" = 0 ]

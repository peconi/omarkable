#!/usr/bin/env bash
# omarchy-menu-audit.sh: what the Omarchy menu really shows on the tablet, and which of its rows
# run commands this device lacks. Host side (needs node and ssh); read-only on the tablet.
#
#   device/tests/omarchy-menu-audit.sh [--host omk-full] [--all] [--json FILE]
#
# 1. Copies the tablet's own menu files (upstream's default/omarchy/omarchy-menu.jsonc and
#    shell/plugins/menu/MenuModel.js under /usr/share/omarchy, the session user's
#    ~/.config/omarchy/extensions/omarchy-menu.jsonc) to a scratch folder.
# 2. Merges them with upstream's own MenuModel.js (node) and builds upstream's own guard script
#    (guardScript: every when, checked and disabled condition in one bash run).
# 3. Runs that script on the tablet as the session user in the running session's environment
#    (WAYLAND_DISPLAY, SWAYSOCK, XDG_RUNTIME_DIR, PATH with /usr/local/bin first), read-only.
# 4. Prints every row the menu shows (or, with --all, every row) with its path, kind and, for an
#    action, the commands it starts and whether each exists on the tablet (MISSING otherwise).
# Exit 0 always (an audit, not a gate); MISSING and the HYPR/AUDIO/GPU hints mark candidates to fix
# or hide in rootfs/config/omarchy/extensions/omarchy-menu.jsonc.
set -u
HOST=omk-full
ALL=0
JSON=""
while [ $# -gt 0 ]; do
  case $1 in
    --host) HOST=$2; shift 2 ;;
    --all) ALL=1; shift ;;
    --json) JSON=$2; shift 2 ;;
    *) sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
  esac
done
command -v node >/dev/null || { echo "needs node" >&2; exit 2; }
W=$(mktemp -d "${TMPDIR:-/tmp}/omk-menu-audit.XXXXXX") || exit 1
trap 'rm -rf "$W"' EXIT

ssh "$HOST" 'cat /usr/share/omarchy/default/omarchy/omarchy-menu.jsonc' > "$W/default.jsonc" &&
  ssh "$HOST" 'cat /usr/share/omarchy/shell/plugins/menu/MenuModel.js' > "$W/MenuModel.js" &&
  ssh "$HOST" 'cat /home/omk/.config/omarchy/extensions/omarchy-menu.jsonc 2>/dev/null || echo "{}"' > "$W/user.jsonc" ||
  { echo "could not read the menu files from $HOST" >&2; exit 1; }

node - "$W" <<'JS' || exit 1
const fs = require('fs'), path = require('path')
const w = process.argv[2]
const m = require(path.join(w, 'MenuModel.js'))
const d = m.parseMenuJsonc(fs.readFileSync(path.join(w, 'default.jsonc'), 'utf8'))
const u = m.parseMenuJsonc(fs.readFileSync(path.join(w, 'user.jsonc'), 'utf8')) || []
const r = m.mergeMenuSources(d, u)
fs.writeFileSync(path.join(w, 'guards.sh'), m.guardScript(r.items))
fs.writeFileSync(path.join(w, 'merged.json'), JSON.stringify({ order: r.itemOrder, items: r.items }))
JS

# The running session's environment, then upstream's guard script as the session user.
ssh "$HOST" 'p=$(pgrep -u omk -x quickshell | head -1); [ -n "$p" ] || p=$(pgrep -u omk -x sway | head -1)
  tr "\0" "\n" < /proc/$p/environ | grep -E "^(WAYLAND_DISPLAY|SWAYSOCK|XDG_RUNTIME_DIR|DBUS_SESSION_BUS_ADDRESS|OMARCHY_PATH|LANG|HOME)=" ' > "$W/env" || true
{ cat "$W/env" | sed 's/^/export /; s/=\(.*\)$/="\1"/'; echo 'export PATH=/usr/local/bin:/usr/bin:/usr/share/omarchy/bin'; cat "$W/guards.sh"; } > "$W/run.sh"
ssh "$HOST" 'cat > /tmp/omk-menu-guards.sh && chmod 644 /tmp/omk-menu-guards.sh && su -s /bin/bash omk -c "cd ~ && bash /tmp/omk-menu-guards.sh" 2>/dev/null; rm -f /tmp/omk-menu-guards.sh' < "$W/run.sh" > "$W/results" || true

# Commands each visible action starts, and whether they exist there.
node - "$W" "$ALL" <<'JS' > "$W/rows.tsv"
const fs = require('fs'), path = require('path')
const [w, all] = process.argv.slice(2)
const m = require(path.join(w, 'MenuModel.js'))
const { order, items } = JSON.parse(fs.readFileSync(path.join(w, 'merged.json'), 'utf8'))
const when = {}, dis = {}
for (const ln of fs.readFileSync(path.join(w, 'results'), 'utf8').split('\n')) {
  const mm = /^(.*):([wcd]):([01])$/.exec(ln); if (!mm) continue
  if (mm[2] === 'w') when[mm[1]] = mm[3] === '1'
  if (mm[2] === 'd') dis[mm[1]] = mm[3] === '1'
}
const skip = new Set(['if','then','else','fi','do','done','for','in','while','case','esac','echo','true','false','exec','setsid','sudo','bash','sh','-c','-lc','[[',']]','!','&&','||','{','}','local','printf','read','elif','pkill','test'])
for (const id of order) {
  const e = items[id]
  const vis = m.isVisible(items, order, when, e, 0)
  if (!vis && all !== '1') continue
  let cmds = []
  if (e.action) {
    // Drop shell variable assignments (icons=$(...)): the name before '=' is not a command.
    const words = e.action.replace(/'[^']*'|"[^"]*"/g, ' ').replace(/(^|[\s;|&(])[A-Za-z_][A-Za-z0-9_]*=/g, '$1 ').split(/[\s;|&()$=]+/)
    for (let i = 0; i < words.length; i++) {
      const wd = words[i]
      if (/^[a-z][a-z0-9_+-]*$/.test(wd) && !skip.has(wd) && (i === 0 || /[;|&(]$/.test(e.action.split(wd)[0].trim().slice(-1)) || /^omarchy|^uwsm|^xdg|^hypr|^systemctl|^gtk|^wl-|^grim|^slurp|^satty|^notify/.test(wd))) cmds.push(wd)
    }
    // the command a floating terminal or install wrapper runs
    const inner = /omarchy-launch-floating-terminal-with-presentation\s+'?([a-z][a-z0-9-]+)/.exec(e.action)
    if (inner) cmds.push(inner[1])
  }
  cmds = [...new Set(cmds)]
  console.log([id, e.label, e.kind || (e.action ? 'action' : 'menu'), vis ? 'shown' : 'hidden', dis[id] ? 'disabled' : '', cmds.join(' '), e.action || e.provider || ''].join('\t'))
}
JS

# Presence of every command on the tablet, as the session user's PATH sees it.
cut -f6 "$W/rows.tsv" | tr ' ' '\n' | sort -u | grep . > "$W/cmds"
ssh "$HOST" 'while read -r c; do PATH=/usr/local/bin:/usr/bin command -v "$c" >/dev/null 2>&1 && echo "$c 1" || echo "$c 0"; done' < "$W/cmds" > "$W/present"
awk -F'\t' -v OFS='\t' 'NR == FNR { split($0, a, " "); have[a[1]] = a[2]; next }
  {
    n = split($6, c, " "); miss = ""; hint = ""
    for (i = 1; i <= n; i++) if (have[c[i]] == "0") miss = miss " " c[i]
    if ($7 ~ /hypr|Hyprland|hyprland/) hint = hint " HYPR"
    if ($7 ~ /audio|microphone|screenrecord|dictation/) hint = hint " AUDIO"
    if ($7 ~ /gpu|GPU|steam|gaming/) hint = hint " GPU"
    printf "%-48s %-28s %-7s %-6s%s%s%s\n", $1, substr($2, 1, 28), $3, $4, ($5 ? " disabled" : ""), (miss ? " MISSING:" miss : ""), hint
  }' "$W/present" "$W/rows.tsv"
[ -n "$JSON" ] && cp "$W/rows.tsv" "$JSON"
exit 0

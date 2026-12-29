#!/usr/bin/env bash
# test-omarchy-profile.sh: off-device checks of the Omarchy Shell tablet profile against upstream's own
# code at the pinned submodule (upstream/omarchy), with node for upstream's JavaScript models.
# Runs on the host (macOS or Linux); needs node and an initialised submodule
# (git submodule update --init upstream/omarchy). Exit 0 = all checks passed; 3 = skipped (no submodule
# or no node), which counts as a failure unless OMK_ALLOW_SKIP=1.
#
#   1. The menu extension merged with upstream's menu by upstream's MenuModel.js: System shows exactly
#      About, Lock, Reboot, Go to reMarkable, Power off; each power row is a confirmation submenu
#      with a Yes row running omarkable-power and a Cancel row; Apps keeps its label, icon and provider;
#      Setup gains Tablet Settings and Change PIN; Style > Theme is a submenu of exactly the e-ink
#      themes in rootfs/themes, each running omarkable-theme set.
#   2. shell.json: valid JSON, version 1, unique widget ids, custom QML modules resolve (BarModel.js) to
#      files this repo ships, every disabled plugin is a real upstream plugin id, every command module
#      runs an omarkable-status field that exists.
#   3. The hyprctl shim's answer, read the way shell/Commons/Style.qml reads it: animations off,
#      rounding 0; other calls fail.
#   4. omarkable-shell-profile with a fake home: installs the three files, a second run changes nothing,
#      a newer shipped file replaces an unedited copy, a user's edit stays, upstream's shipped default
#      counts as unedited, skel files are copied without overwriting; upstream's per-app configs from skel
#      (tmux, starship, git, ...) seeded whole and once, never into a folder the user has, Hyprland's and
#      the autostart entries left out; ~/.bashrc becomes upstream's only while it is Arch's stock file.
#   5. LazyVim's plugins fetched once (omarkable-shell-profile --nvim-presync, and in the background from
#      a normal run): with fake nvim, getent, timeout and flock; nothing without a LazyVim config or
#      with the plugins already there, nvim --headless '+Lazy! sync' +qa then a settle pass, a marker,
#      no second fetch, the time limit, no network, one run at a time, OMK_NVIM_PRESYNC=0.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
UP=${OMK_UPSTREAM:-$REPO/upstream/omarchy}
[ -f "$UP/shell/plugins/menu/MenuModel.js" ] || UP=$(cd "$REPO" && git rev-parse --path-format=absolute --git-common-dir 2>/dev/null | sed 's|/.git$||')/upstream/omarchy
# A skipped run checked nothing, so it fails unless OMK_ALLOW_SKIP=1 says a skip is acceptable.
skip() {
  echo "SKIP: $*" >&2
  [ "${OMK_ALLOW_SKIP:-0}" = 1 ] && exit 0
  echo "test-omarchy-profile: nothing was checked (set OMK_ALLOW_SKIP=1 to accept a skip)" >&2
  exit 3
}
[ -f "$UP/shell/plugins/menu/MenuModel.js" ] || skip "upstream submodule not initialised"
command -v node >/dev/null || skip "node not installed"
P=$REPO/rootfs/config/omarchy
fail=0
ok() { echo "ok   $*"; }
bad() { echo "FAIL $*"; fail=1; }

T=$(mktemp -d "${TMPDIR:-/tmp}/omk-profile-test.XXXXXX")
trap 'rm -rf "$T"' EXIT

# --- 1 + 2: upstream's JavaScript models ---
OMK_T=$T node - "$UP" "$P" "$REPO" <<'JS' || fail=1
const fs = require('fs'), path = require('path')
const [up, p, repo] = process.argv.slice(2)
let failed = 0
const ok = m => console.log('ok   ' + m)
const bad = m => { console.log('FAIL ' + m); failed = 1 }
const m = require(path.join(up, 'shell/plugins/menu/MenuModel.js'))
const d = m.parseMenuJsonc(fs.readFileSync(path.join(up, 'default/omarchy/omarchy-menu.jsonc'), 'utf8'))
const ext = fs.readFileSync(path.join(p, 'extensions/omarchy-menu.jsonc'), 'utf8')
const u = m.parseMenuJsonc(ext)
if (!u || !u.length) bad('menu extension parses (upstream drops every user row of a file that fails)')
else ok('menu extension parses: ' + u.length + ' rows')
const r = m.mergeMenuSources(d, u || [])
// Guards: only the literal "false" is decided here; every other guard counts as passing.
const when = {}
for (const id of r.itemOrder) { const e = r.items[id]; if (e.when) when[id] = e.when.trim() !== 'false' }
const kids = parent => r.itemOrder.map(id => r.items[id]).filter(e => e.parent === parent && m.isVisible(r.items, r.itemOrder, when, e, 0))
const sys = kids('system').map(e => e.label)
const want = ['About', 'Lock', 'Reboot', 'Go to reMarkable', 'Power off']
JSON.stringify(sys) === JSON.stringify(want) ? ok('System menu: ' + sys.join(', ')) : bad('System menu is ' + JSON.stringify(sys))
for (const [id, act] of [['omk-lock', 'lock'], ['omk-reboot', 'reboot'], ['omk-remarkable', 'remarkable'], ['omk-poweroff', 'poweroff']]) {
  const e = r.items['system.' + id]
  const rows = kids('system.' + id)
  const yes = rows.find(x => x.id.endsWith('.yes')), cancel = rows.find(x => x.id.endsWith('.cancel'))
  if (e && e.kind === 'menu' && e.title.endsWith('?') && rows.length === 2 && yes && yes.action === 'omarkable-power ' + act &&
      cancel && cancel.action === 'true') ok('confirmation for ' + act + ': "' + e.title + '" -> ' + yes.label + ' / Cancel')
  else bad('confirmation submenu for ' + act)
}
const apps = r.items.apps
apps && apps.label === 'Apps' && apps.icon && apps.provider === 'apps' && apps.action === 'omarkable-grid apps'
  ? ok('Apps row keeps label, icon and the apps provider; runs omarkable-grid apps') : bad('Apps row: ' + JSON.stringify(apps))
const setup = kids('setup').map(e => e.label)
setup.includes('Tablet Settings') && setup.includes('Change PIN') ? ok('Setup has Tablet Settings and Change PIN') : bad('Setup rows')
r.items['setup.omk-pin'] && r.items['setup.omk-pin'].action === 'omarkable-firstrun --pin' ? ok('Change PIN runs omarkable-firstrun --pin (the PIN alone)') : bad('Change PIN action')
// Trigger > Speed Test: Omarchy's helpers in omarkable's light window, not upstream's dark-scrim panels;
// each row keeps upstream's label and icon, and the command exists in rootfs/bin.
const speed = kids('trigger.tests')
const st = mode => r.items['trigger.tests.' + mode + '-speedtest']
speed.length === 2 && ['network', 'disk'].every(k => st(k) && st(k).action === 'omarkable-speedtest ' + k && st(k).label &&
    st(k).icon === d.find(x => x.id === 'trigger.tests.' + k + '-speedtest').icon) &&
  fs.existsSync(path.join(repo, 'rootfs/bin/omarkable-speedtest'))
  ? ok('Speed Test rows run omarkable-speedtest network|disk with upstream labels and icons') : bad('Speed Test rows: ' + JSON.stringify(speed))
// Update: upstream's Omarchy row first, exactly as it ships, and omarkable's own update directly below it
// at the top (the owner, 2026-12-29: not at the end), drawn with omarkable's mark from omarkable's own
// icon font the way upstream's row draws Omarchy's logo (iconFont; the font is checked in section 1b).
const upd = kids('update')
const upOmarchy = d.find(x => x.id === 'update.omarchy')
const omkUpd = upd[1]
upd.length > 2 && upd[0].id === 'update.omarchy' && JSON.stringify(Object.assign({}, upd[0], { order: 0 })) === JSON.stringify(Object.assign({}, upOmarchy, { order: 0 }))
  ? ok('Update starts with upstream\'s Omarchy row, unchanged') : bad('Update starts with ' + JSON.stringify(upd[0] && upd[0].label) + ' (rows: ' + upd.map(e => e.label).join(', ') + ')')
const cp = omkUpd ? omkUpd.icon.codePointAt(0) : 0
omkUpd && omkUpd.label === 'omarkable' && omkUpd.action === 'omarkable-update tui' && omkUpd.important && omkUpd.aliases.includes('omarkable')
  ? ok('omarkable\'s update row is second, directly below Omarchy (Update: ' + upd.map(e => e.label).join(', ') + ')') : bad('second Update row is ' + JSON.stringify(omkUpd && omkUpd.label) + ' (rows: ' + upd.map(e => e.label).join(', ') + ')')
omkUpd && omkUpd.iconFont === 'omarkable' && [...omkUpd.icon].length === 1 && cp >= 0x100000 && cp <= 0x10FFFD
  ? ok('omarkable\'s row draws U+' + cp.toString(16).toUpperCase() + ' from the omarkable icon font') : bad('omarkable row icon ' + JSON.stringify(omkUpd && [omkUpd.icon, omkUpd.iconFont]))
fs.writeFileSync(path.join(process.env.OMK_T, 'omk-update-glyph'), String(cp))
// Style > Theme: a submenu of exactly omarkable's e-ink themes (rootfs/themes/*.toml, in their order),
// not upstream's picker of every Omarchy theme; each row switches with omarkable-theme.
const th = r.items['appearance.theme']
th && th.kind === 'menu' && !th.action ? ok('Style > Theme is a submenu (no upstream picker action)') : bad('appearance.theme: ' + JSON.stringify(th))
const defs = fs.readdirSync(path.join(repo, 'rootfs/themes')).filter(f => f.endsWith('.toml')).map(f => {
  const t = fs.readFileSync(path.join(repo, 'rootfs/themes', f), 'utf8')
  return { id: f.slice(0, -5), name: /^name = "(.*)"$/m.exec(t)[1], order: Number((/^order = (\d+)$/m.exec(t) || [0, 50])[1]) }
}).sort((a, b) => a.order - b.order || (a.id < b.id ? -1 : 1))
const trows = kids('appearance.theme')
JSON.stringify(trows.map(e => e.label)) === JSON.stringify(defs.map(x => x.name)) ? ok('Theme rows: ' + trows.map(e => e.label).join(', ')) : bad('Theme rows are ' + JSON.stringify(trows.map(e => e.label)))
trows.every((e, i) => e.action === 'omarkable-theme set ' + defs[i].id && e.checked && e.when) ? ok('each Theme row runs omarkable-theme set ID, with a check mark and an installed guard') : bad('Theme row actions')

// shell.json
let cfg
try { cfg = JSON.parse(fs.readFileSync(path.join(p, 'shell.json'), 'utf8')); ok('shell.json parses') } catch (e) { bad('shell.json: ' + e.message); process.exit(1) }
cfg.version === 1 ? ok('shell.json version 1') : bad('version')
cfg.idle && cfg.idle.screensaver === 0 && cfg.idle.lock === 0 ? ok('idle screensaver and lock off') : bad('idle')
cfg.bar.background === 'none' ? ok('bar background none (floats on white)') : bad('bar background')
const bm = require(path.join(up, 'shell/plugins/bar/BarModel.js'))
const ids = []
const status = fs.readFileSync(path.join(repo, 'rootfs/bin/omarkable-status'), 'utf8')
for (const sec of Object.keys(cfg.bar.layout)) for (const w of cfg.bar.layout[sec]) {
  ids.push(w.id)
  if (w.type === 'qml') {
    const src = bm.customModulePath(w, '/home/omk', '/home/omk/.config/omarchy')
    const local = src.replace('/usr/local/share/omarkable/', path.join(repo, 'rootfs') + '/')
    fs.existsSync(local) ? ok('QML module ' + w.id + ' -> ' + src) : bad('QML module ' + w.id + ' resolves to ' + src)
  }
  if (w.type === 'command') {
    const mm = /^omarkable-status (\w+)(?: (\w+))?$/.exec(w.exec)
    if (!mm) { bad('command module ' + w.id + ' runs ' + w.exec); continue }
    const field = mm[1] === 'glyph' ? mm[2] + ')' : mm[1] + ')'
    status.includes('  ' + field) || status.includes(' ' + field) ? ok('command module ' + w.id + ': omarkable-status ' + mm.slice(1).filter(Boolean).join(' ')) : bad('omarkable-status has no ' + w.exec)
  }
}
new Set(ids).size === ids.length ? ok('widget ids unique') : bad('duplicate widget ids')
const known = new Set()
const walk = dir => { for (const f of fs.readdirSync(dir, { withFileTypes: true })) {
  const fp = path.join(dir, f.name)
  if (f.isDirectory()) walk(fp)
  else if (f.name.endsWith('manifest.json')) { try { known.add(JSON.parse(fs.readFileSync(fp, 'utf8')).id) } catch (e) {} }
} }
walk(path.join(up, 'shell/plugins'))
const unknown = (cfg.disabledPlugins || []).filter(x => !known.has(x))
unknown.length === 0 ? ok('disabled plugins are upstream ids: ' + cfg.disabledPlugins.join(' ')) : bad('unknown plugin ids: ' + unknown)
for (const w of ['omarchy.menu', 'omarchy.clock', 'omarchy.weather', 'omarchy.tray']) known.has(w) ? ok('upstream widget ' + w + ' exists') : bad('no upstream widget ' + w)
process.exit(failed)
JS

# --- 1b: omarkable's icon font (rootfs/fonts/omarkable.ttf), read with the standard library: the glyph
# the Update row names is there, in a font named omarkable, drawn in the same em box with the same
# vertical metrics as upstream's Omarchy logo (default/fonts/omarchy/omarchy.ttf, U+E900), so the two
# marks share size and baseline in the menu; the image and every update install it for fontconfig.
python3 - "$REPO" "$UP" "$(cat "$T/omk-update-glyph" 2>/dev/null || echo 0)" <<'PY' || fail=1
import os, struct, subprocess, sys
repo, up, cp = sys.argv[1], sys.argv[2], int(sys.argv[3])
failed = 0
def ok(m): print("ok   " + m)
def bad(m):
    global failed
    print("FAIL " + m); failed = 1
def tables(b):
    n = struct.unpack(">H", b[4:6])[0]
    return {b[12 + 16 * i:16 + 16 * i].decode("latin-1"): struct.unpack(">II", b[20 + 16 * i:28 + 16 * i]) for i in range(n)}
def font(path):
    b = open(path, "rb").read(); t = tables(b)
    tb = lambda k: b[t[k][0]:t[k][0] + t[k][1]]
    head, hhea, os2, name, cmap = tb("head"), tb("hhea"), tb("OS/2"), tb("name"), tb("cmap")
    upem = struct.unpack(">H", head[18:20])[0]; locfmt = struct.unpack(">h", head[50:52])[0]
    asc, desc, gap = struct.unpack(">hhh", hhea[4:10]); nhm = struct.unpack(">H", hhea[34:36])[0]
    typo = struct.unpack(">hhh", os2[68:74]); win = struct.unpack(">HH", os2[74:78])
    cnt, so = struct.unpack(">HH", name[2:6]); fam = set()
    for i in range(cnt):
        pid, eid, lid, nid, ln, off = struct.unpack(">HHHHHH", name[6 + 12 * i:18 + 12 * i])
        if nid == 1:
            raw = name[so + off:so + off + ln]
            fam.add(raw.decode("utf-16-be") if pid in (0, 3) else raw.decode("latin-1"))
    cm = {}
    for i in range(struct.unpack(">H", cmap[2:4])[0]):
        off = struct.unpack(">I", cmap[8 + 8 * i:12 + 8 * i])[0]
        if struct.unpack(">H", cmap[off:off + 2])[0] == 12:
            for g in range(struct.unpack(">I", cmap[off + 12:off + 16])[0]):
                a, z, gid = struct.unpack(">III", cmap[off + 16 + 12 * g:off + 28 + 12 * g])
                for c in range(a, z + 1): cm[c] = gid + c - a
    loca = tb("loca"); glyf = tb("glyf")
    def glyph(gid):
        if locfmt: s, e = struct.unpack(">II", loca[4 * gid:4 * gid + 8])
        else: s, e = (2 * x for x in struct.unpack(">HH", loca[2 * gid:2 * gid + 4]))
        if e <= s: return None
        return struct.unpack(">hhhhh", glyf[s:s + 10])
    hm = tb("hmtx")
    adv = lambda gid: struct.unpack(">H", hm[4 * min(gid, nhm - 1):4 * min(gid, nhm - 1) + 2])[0]
    return dict(upem=upem, vert=(asc, desc, gap, typo, win), fam=fam, cmap=cm, glyph=glyph, adv=adv)
mine_p = os.path.join(repo, "rootfs/fonts/omarkable.ttf")
theirs_p = os.path.join(up, "default/fonts/omarchy/omarchy.ttf")
if not os.path.exists(mine_p):
    bad("no rootfs/fonts/omarkable.ttf"); sys.exit(1)
mine, theirs = font(mine_p), font(theirs_p)
ok("icon font family omarkable") if "omarkable" in mine["fam"] else bad("icon font family is %s" % mine["fam"])
g = mine["glyph"](mine["cmap"][cp]) if cp in mine["cmap"] else None
ok("U+%X maps to a drawn glyph (%d contours)" % (cp, g[0])) if g and g[0] > 0 else bad("U+%X has no glyph in omarkable.ttf" % cp)
og = theirs["glyph"](theirs["cmap"][0xE900]); ogid = theirs["cmap"][0xE900]
same = mine["upem"] == theirs["upem"] and mine["vert"] == theirs["vert"]
ok("same em (%d) and vertical metrics as omarchy.ttf %s" % (mine["upem"], mine["vert"])) if same else bad("metrics %s %s vs omarchy.ttf %s %s" % (mine["upem"], mine["vert"], theirs["upem"], theirs["vert"]))
if g:
    ok("the mark fills the Omarchy logo's box %s, advance %d" % (og[1:], theirs["adv"](ogid))) if g[1:] == og[1:] and mine["adv"](mine["cmap"][cp]) == theirs["adv"](ogid) else bad("mark box %s adv %d vs Omarchy logo %s adv %d" % (g[1:], mine["adv"](mine["cmap"][cp]), og[1:], theirs["adv"](ogid)))
setup = open(os.path.join(repo, "rootfs/setup-chroot.sh")).read()
ok("setup-chroot.sh installs it to /usr/share/fonts/omarkable/ and refreshes fontconfig") if '"$S/fonts/omarkable.ttf" /usr/share/fonts/omarkable/omarkable.ttf' in setup and "fc-cache" in setup else bad("setup-chroot.sh does not install the icon font")
gen = os.path.join(repo, "tools/make-icon-font.py")
if not os.path.exists(gen):
    bad("no tools/make-icon-font.py")
else:
    out = os.path.join(os.environ.get("TMPDIR", "/tmp"), "omk-icon-font-%d.ttf" % os.getpid())
    # The generator needs fonttools; OMK_FONTTOOLS_PYTHON names a python that has it (exit 3: it is missing).
    r = subprocess.run([os.environ.get("OMK_FONTTOOLS_PYTHON", sys.executable), gen, out], capture_output=True, text=True)
    if r.returncode == 3: ok("tools/make-icon-font.py present (fonttools not installed here: byte check skipped)")
    elif r.returncode == 0 and open(out, "rb").read() == open(mine_p, "rb").read(): ok("tools/make-icon-font.py rebuilds rootfs/fonts/omarkable.ttf byte for byte")
    else: bad("tools/make-icon-font.py output differs from rootfs/fonts/omarkable.ttf (rc %d) %s" % (r.returncode, r.stderr[-300:]))
    if os.path.exists(out): os.remove(out)
sys.exit(failed)
PY

# --- 3: the hyprctl shim, read like Style.qml's applyBatchOptionsJson ---
out=$(SWAYSOCK=/x HYPRLAND_INSTANCE_SIGNATURE='' bash "$REPO/rootfs/shims/hyprctl" -j --batch "getoption decoration:rounding ; getoption general:gaps_out ; getoption animations:enabled")
printf '%s' "$out" | node -e '
let raw = require("fs").readFileSync(0, "utf8"), reduce = null, radius = null
for (const c of raw.trim().split(/\n\s*\n/)) { const j = JSON.parse(c)
  if (j.option === "animations:enabled") reduce = j.bool === false
  if (j.option === "decoration:rounding") radius = Number(j.int) }
process.exit(reduce === true && radius === 0 ? 0 : 1)' && ok "hyprctl shim: animations off (reduceMotion), rounding 0" || bad "hyprctl shim answer: $out"
if SWAYSOCK=/x HYPRLAND_INSTANCE_SIGNATURE='' bash "$REPO/rootfs/shims/hyprctl" monitors >/dev/null 2>&1; then bad "hyprctl shim answered monitors"; else ok "hyprctl shim fails other calls"; fi

# --- 4: omarkable-shell-profile with a fake home ---
mkdir -p "$T/home" "$T/src/extensions" "$T/up/config/omarchy/extensions" "$T/skel/.config/omarchy/branding" "$T/skel/.config/omarchy/extensions"
cp "$P/shell.json" "$P/shell-fallbacks.json" "$P/shell.toml" "$T/src/"; cp "$P/extensions/omarchy-menu.jsonc" "$T/src/extensions/"
cp "$UP/config/omarchy/shell.json" "$T/up/config/omarchy/shell.json"
cp "$UP/config/omarchy/extensions/omarchy-menu.jsonc" "$T/up/config/omarchy/extensions/"
echo "about" > "$T/skel/.config/omarchy/branding/about.txt"
echo '{"skel": true}' > "$T/skel/.config/omarchy/shell.json"
# Full mode with every upstream panel's service (UPower, NetworkManager, BlueZ) and Radio Atlas in use: the shipped shell.json as it is.
prof() { HOME=$T/home OMARCHY_PATH=$T/up OMK_SHELL_PROFILE_SRC=$T/src OMK_SKEL=$T/skel OMK_BAR_SERVICES=upower,networkmanager,bluez,pipewire,radio,radio-in-use OMK_NVIM_PRESYNC=0 PATH=/usr/bin:/bin:/usr/sbin:/sbin bash "$REPO/rootfs/bin/omarkable-shell-profile"; }
C=$T/home/.config/omarchy
prof > "$T/run1.log"
cmp -s "$C/shell.json" "$P/shell.json" && cmp -s "$C/shell.toml" "$P/shell.toml" && cmp -s "$C/extensions/omarchy-menu.jsonc" "$P/extensions/omarchy-menu.jsonc" &&
  ok "profile: first run installs shell.json, shell.toml, the menu extension" || bad "profile: first run ($(cat "$T/run1.log"))"
[ -f "$C/branding/about.txt" ] && ok "profile: missing skel files copied" || bad "profile: skel copy"
# Upstream's per-app user configs (/etc/skel from omarchy-settings: tmux, starship, git, ...), which a user
# made before Omarchy was installed never got (docs/app-integration.md): each app's config copied whole
# when the user has none, never into an existing one, Hyprland's and the autostart entries left out, a
# config the user deleted afterwards not brought back. ~/.bashrc becomes upstream's (Omarchy's bash
# defaults: starship, zoxide, eza, fzf) only while it is Arch's untouched stock file.
mkdir -p "$T/skel/.config/tmux" "$T/skel/.config/hypr" "$T/skel/.config/autostart" "$T/skel/.config/git" "$T/home/.config/git"
echo 'set -g prefix C-Space' > "$T/skel/.config/tmux/tmux.conf"
echo 'add_newline = true' > "$T/skel/.config/starship.toml"
echo 'source = hyprland' > "$T/skel/.config/hypr/hyprland.lua"
echo '[Desktop Entry]' > "$T/skel/.config/autostart/x.desktop"
echo '[alias] co = checkout' > "$T/skel/.config/git/config"
echo '[user] mine = 1' > "$T/home/.config/git/mine"
printf '# Omarchy\nsource "$OMARCHY_PATH/default/bash/rc"\n' > "$T/skel/.bashrc"
# Arch Linux's stock ~/.bashrc (the bash package's /etc/skel/.bashrc), byte for byte.
printf '#\n# ~/.bashrc\n#\n\n# If not running interactively, don'"'"'t do anything\n[[ $- != *i* ]] && return\n\nalias ls='"'"'ls --color=auto'"'"'\nalias grep='"'"'grep --color=auto'"'"'\nPS1='"'"'[\\u@\\h \\W]\\$ '"'"'\n' > "$T/home/.bashrc"
cp "$T/home/.bashrc" "$T/arch-bashrc"
prof > "$T/run-skel.log"
cmp -s "$T/home/.config/tmux/tmux.conf" "$T/skel/.config/tmux/tmux.conf" && cmp -s "$T/home/.config/starship.toml" "$T/skel/.config/starship.toml" &&
  ok "profile: upstream's per-app configs (tmux, starship) seeded from skel" || bad "profile: per-app skel configs not seeded ($(cat "$T/run-skel.log"))"
[ ! -e "$T/home/.config/hypr" ] && [ ! -e "$T/home/.config/autostart" ] &&
  ok "profile: Hyprland's configs and autostart entries left out" || bad "profile: hypr or autostart seeded"
[ ! -e "$T/home/.config/git/config" ] && [ -f "$T/home/.config/git/mine" ] &&
  ok "profile: an app folder the user already has is not merged into" || bad "profile: skel merged into the user's own git folder"
grep -q 'default/bash/rc' "$T/home/.bashrc" && cmp -s "$T/home/.bashrc.omk-arch" "$T/arch-bashrc" &&
  ok "profile: Arch's stock ~/.bashrc replaced by upstream's (old copy kept)" || bad "profile: ~/.bashrc not upstream's ($(head -c 200 "$T/home/.bashrc"))"
rm -f "$T/home/.config/starship.toml"
[ -z "$(prof)" ] && [ ! -e "$T/home/.config/starship.toml" ] &&
  ok "profile: a seeded config the user deleted stays deleted" || bad "profile: deleted starship.toml brought back"
printf '# my own\nalias x=y\n' > "$T/home/.bashrc"
prof >/dev/null; grep -q 'my own' "$T/home/.bashrc" && ok "profile: the user's own ~/.bashrc stays" || bad "profile: the user's ~/.bashrc replaced"
[ -z "$(prof)" ] && ok "profile: second run changes nothing" || bad "profile: second run not quiet"
echo '{"version": 1, "newer": true}' > "$T/src/shell.json"
prof >/dev/null; grep -q newer "$C/shell.json" && ok "profile: a newer shipped shell.json replaces the unedited copy" || bad "profile: update"
echo '{"version": 1, "mine": true}' > "$C/shell.json"
echo '{"version": 1, "newest": true}' > "$T/src/shell.json"
prof >/dev/null; grep -q mine "$C/shell.json" && ok "profile: the user's edited shell.json stays" || bad "profile: user edit overwritten"
# Omarchy Shell writes shell.json itself (PluginRegistry.qml ensureConfigShape: every bar section,
# "tray": [] among them, and "plugins": [], in its own formatting). Only a change of the content is an
# edit: the shell's rewrite of the copy installed last must not freeze the bar layout for good.
shell_rewrite() {  # FILE [EDIT]: the file as Omarchy Shell writes it back; EDIT=drop-right-first also moves a widget
  python3 - "$1" "${2:-}" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
lay = d["bar"]["layout"]
for s in ("left", "centerBegin", "center", "centerEnd", "right", "tray"):
    lay.setdefault(s, [])
d.setdefault("plugins", [])
if sys.argv[2] == "drop-right-first":
    lay["right"] = lay["right"][1:]
out = {k: d[k] for k in reversed(list(d))}
open(sys.argv[1], "w").write(json.dumps(out, indent=4, sort_keys=False))
PY
}
cp "$P/shell.json" "$T/src/shell.json"
rm -f "$C/shell.json" "$T/home/.local/state/omarkable/managed/.config_omarchy_shell.json."*
prof >/dev/null; cmp -s "$C/shell.json" "$P/shell.json" || bad "profile: shipped shell.json not installed for the rewrite cases"
shell_rewrite "$C/shell.json"; cp "$C/shell.json" "$T/shell-rewritten"
out=$(prof)
case $out in *keeping*shell.json*) bad "profile: the shell's own rewrite of the unchanged shipped shell.json counted as an edit ($out)" ;;
  *) cmp -s "$C/shell.json" "$T/shell-rewritten" && ok "profile: the shell's own rewrite of the shipped shell.json is no edit and is left as it is" ||
       bad "profile: the shell's rewrite replaced although nothing shipped changed" ;; esac
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); d["omkNewer"]=1; json.dump(d, open(sys.argv[2],"w"), indent=2)' "$P/shell.json" "$T/src/shell.json"
out=$(prof)
cmp -s "$C/shell.json" "$T/src/shell.json" &&
  ok "profile: a newer shipped shell.json replaces the shell's reformatted copy (tray: [] added)" || bad "profile: shell's rewrite froze shell.json ($out)"
shell_rewrite "$C/shell.json" drop-right-first
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); d["omkNewest"]=1; json.dump(d, open(sys.argv[2],"w"), indent=2)' "$P/shell.json" "$T/src/shell.json"
out=$(prof)
case $out in *keeping*shell.json*) grep -q omkNewer "$C/shell.json" && ! grep -q omkNewest "$C/shell.json" &&
    ok "profile: a real edit inside the shell's rewrite (a widget moved off the bar) keeps the user's shell.json" || bad "profile: edited shell.json changed" ;;
  *) bad "profile: a real edit of shell.json was overwritten ($out)" ;; esac
echo '{"version": 1, "mine": true}' > "$C/shell.json"
cp "$T/up/config/omarchy/extensions/omarchy-menu.jsonc" "$C/extensions/omarchy-menu.jsonc"
rm -f "$T/home/.local/state/omarkable/managed/.config_omarchy_extensions_omarchy-menu.jsonc.sha256"
prof >/dev/null; cmp -s "$C/extensions/omarchy-menu.jsonc" "$P/extensions/omarchy-menu.jsonc" &&
  ok "profile: upstream's comments-only sample counts as unedited and is replaced" || bad "profile: upstream sample kept"
# App defaults (config/user/<app>/<file> -> ~/.config/<app>/<file>): installed, btop's own dark default
# moved aside once, a user's edit kept, btop's current theme linked to the Omarchy theme's btop.theme.
mkdir -p "$T/user/btop" "$T/home/.config/btop"
cp "$REPO/rootfs/config/user/btop/btop.conf" "$T/user/btop/btop.conf"
printf 'color_theme = "Default"\ntheme_background = true\n' > "$T/home/.config/btop/btop.conf"
prof() { HOME=$T/home OMARCHY_PATH=$T/up OMK_SHELL_PROFILE_SRC=$T/src OMK_USER_CONFIG_SRC=$T/user OMK_SKEL=$T/skel OMK_BAR_SERVICES=upower,networkmanager,bluez,pipewire,radio,radio-in-use OMK_NVIM_PRESYNC=0 PATH=/usr/bin:/bin:/usr/sbin:/sbin bash "$REPO/rootfs/bin/omarkable-shell-profile"; }
prof >/dev/null
cmp -s "$T/home/.config/btop/btop.conf" "$REPO/rootfs/config/user/btop/btop.conf" && grep -q '^theme_background = false' "$T/home/.config/btop/btop.conf" &&
  [ -f "$T/home/.config/btop/btop.conf.omk-old" ] && ok "profile: btop's own dark default replaced by the light btop.conf (old copy kept)" || bad "profile: btop.conf not installed"
[ "$(readlink "$T/home/.config/btop/themes/current.theme")" = "$T/home/.local/state/omarchy/current/theme/btop.theme" ] &&
  ok "profile: btop's current theme links the Omarchy theme's btop.theme" || bad "profile: btop current.theme link"
out=$(prof); case $out in *btop*) bad "profile: second run touched btop again ($out)" ;; *) ok "profile: second run leaves the app defaults alone" ;; esac
sed -i.bak 's/^update_ms = 5000/update_ms = 1000/' "$T/home/.config/btop/btop.conf"
prof >/dev/null; grep -q '^update_ms = 1000' "$T/home/.config/btop/btop.conf" && ok "profile: the user's edited btop.conf stays" || bad "profile: btop.conf edit overwritten"
# Upstream's default keyring (install/user/default-keyring.sh, run by upstream's installer for its user):
# without it gnome-keyring answers no Secret Service call (it waits on a new-keyring password prompt), so
# discordo's login and Brave's safe storage hang. Upstream's own script runs once; a user's keyring stays.
mkdir -p "$T/up/install/user" && cp "$UP/install/user/default-keyring.sh" "$T/up/install/user/"
K=$T/home/.local/share/keyrings
prof >/dev/null
[ "$(cat "$K/default" 2>/dev/null)" = Default_keyring ] && grep -q '^lock-on-idle=false' "$K/Default_keyring.keyring" 2>/dev/null &&
  ok "profile: upstream's default keyring created (passwordless, no prompt)" || bad "profile: no default keyring"
out=$(prof); case $out in *keyring*) bad "profile: second run touched the keyring again ($out)" ;; *) ok "profile: second run leaves the keyring alone" ;; esac
echo login > "$K/default"
prof >/dev/null; [ "$(cat "$K/default")" = login ] && ok "profile: a user's own default keyring stays" || bad "profile: default keyring replaced"
# btop rewrites its whole btop.conf when it quits (its own header and comments, every setting it knows, in
# its own order) whenever the first line does not name the running btop's version, which the shipped
# file's never does (tablet, 2026-12-26: any btop quit made the profile keep the file as "edited" for
# good). Such a rewrite is an edit only when a setting differs from the copy installed last, or a
# setting that copy does not name differs from btop's own default (a stand-in btop --default-config).
BB=$T/btopbin; mkdir -p "$BB"
{ grep -E '^[a-z_0-9]+ = ' "$REPO/rootfs/config/user/btop/btop.conf" | sed 's/^update_ms = .*/update_ms = 2000/'
  echo 'new_box_option = 7'; } > "$T/btop-defaults"
printf '#!/bin/sh\n[ "$1" = --default-config ] || exit 1\necho "#? Config file for btop v.9.9.9"\ncat "%s"\n' "$T/btop-defaults" > "$BB/btop"
chmod +x "$BB/btop"
B=$T/home/.config/btop/btop.conf
bset() { sed "s/^update_ms = .*/update_ms = $1/" "$T/user/btop/btop.conf" > "$T/bset.tmp" && mv "$T/bset.tmp" "$T/user/btop/btop.conf"; }  # a newer shipped file
btop_rewrite() { # SRC [LINE...]: SRC's settings as btop writes them when it quits, LINEs replacing settings
  local l k
  { echo "#? Config file for btop v.9.9.9"
    { grep -E '^[a-z_0-9]+ = ' "$1"; echo 'new_box_option = 7'; } | sed '1!G;h;$!d' | while IFS= read -r l; do
      k=${l%% =*}
      for r in "${@:2}"; do [ "${r%% =*}" = "$k" ] && l=$r; done
      printf '\n#* What %s does.\n%s\n' "$k" "$l"
    done; } > "$B.new"
  mv "$B.new" "$B"
}
bprof() { HOME=$T/home OMARCHY_PATH=$T/up OMK_SHELL_PROFILE_SRC=$T/src OMK_USER_CONFIG_SRC=$T/user OMK_SKEL=$T/skel OMK_BAR_SERVICES=upower,networkmanager,bluez,pipewire,radio,radio-in-use OMK_NVIM_PRESYNC=0 PATH=${BPATH:-$BB}:/usr/bin:/bin:/usr/sbin:/sbin bash "$REPO/rootfs/bin/omarkable-shell-profile"; }
rm -f "$B" "$T/home/.local/state/omarkable/managed/.config_btop_btop.conf."*
bprof >/dev/null
btop_rewrite "$T/user/btop/btop.conf"; cp "$B" "$T/btop-rewrite"
out=$(bprof)
case $out in *keeping*btop*) bad "profile: btop's own rewrite of the shipped btop.conf counted as an edit ($out)" ;;
  *) cmp -s "$B" "$T/btop-rewrite" && ok "profile: btop's own rewrite of the shipped btop.conf is no edit and is left as it is" || bad "profile: btop's rewrite replaced although the settings are the shipped ones" ;; esac
bset 4000
bprof >/dev/null
grep -q '^update_ms = 4000' "$B" && head -n 1 "$B" | grep -q '^# omarkable' &&
  ok "profile: a newer shipped btop.conf replaces btop's rewrite of the old one" || bad "profile: newer btop.conf not installed over btop's rewrite ($(grep '^update_ms' "$B"))"
btop_rewrite "$T/user/btop/btop.conf" 'update_ms = 3000'
bset 4500
out=$(bprof); grep -q '^update_ms = 3000' "$B" && case $out in *keeping*btop*) true ;; *) false ;; esac &&
  ok "profile: a setting changed in btop's options (its rewrite) stays through an update" || bad "profile: the user's btop setting overwritten ($out)"
rm -f "$B" "$T/home/.local/state/omarkable/managed/.config_btop_btop.conf."*; bprof >/dev/null
btop_rewrite "$T/user/btop/btop.conf" 'new_box_option = 9'
bset 4600
bprof >/dev/null; grep -q '^new_box_option = 9' "$B" &&
  ok "profile: a newer btop's setting changed from btop's default stays" || bad "profile: a non-default btop setting outside the shipped file overwritten"
rm -f "$B" "$T/home/.local/state/omarkable/managed/.config_btop_btop.conf."*; bprof >/dev/null
btop_rewrite "$T/user/btop/btop.conf"
bset 4700
BPATH=$T/nobtop bprof >/dev/null; grep -q '^new_box_option = 7' "$B" &&
  ok "profile: without a btop to ask, a setting the shipped file does not name counts as an edit" || bad "profile: btop.conf replaced without btop's defaults"

# --- 5: LazyVim's plugins fetched once (--nvim-presync; a normal run starts it in the background) ---
FB=$T/fb
mkdir -p "$FB"
# nvim: logs each call's arguments, sleeps FAKE_NVIM_SLEEP, then (unless FAKE_NVIM_FAIL) leaves the
# plugins LazyVim's sync would fetch.
cat > "$FB/nvim" <<'SH'
#!/bin/sh
echo "$*" >> "$HOME/nvim.calls"
[ -n "${FAKE_NVIM_SLEEP:-}" ] && sleep "$FAKE_NVIM_SLEEP"
[ -n "${FAKE_NVIM_FAIL:-}" ] && exit 1
mkdir -p "$HOME/.local/share/nvim/lazy/lazy.nvim" "$HOME/.local/share/nvim/lazy/LazyVim"
exit 0
SH
# getent: the network answers when $HOME/net-up exists.
printf '#!/bin/sh\n[ -e "$HOME/net-up" ]\n' > "$FB/getent"
# timeout [-k K] N CMD...: the real thing's behavior, in Python (macOS has none in /usr/bin).
cat > "$FB/timeout" <<'PY'
#!/usr/bin/env python3
import os, signal, subprocess, sys
a = sys.argv[1:]
k = 5
if a[0] == "-k":
    k, a = float(a[1]), a[2:]
n, cmd = float(a[0]), a[1:]
p = subprocess.Popen(cmd, start_new_session=True)
try:
    sys.exit(p.wait(timeout=n))
except subprocess.TimeoutExpired:
    os.killpg(p.pid, signal.SIGTERM)
    try:
        p.wait(timeout=k)
    except subprocess.TimeoutExpired:
        os.killpg(p.pid, signal.SIGKILL)
    sys.exit(124)
PY
# flock -n FD: an exclusive lock on the shell's open file (as util-linux flock does).
cat > "$FB/flock" <<'PY'
#!/usr/bin/env python3
import fcntl, sys
try:
    fcntl.flock(int(sys.argv[-1]), fcntl.LOCK_EX | fcntl.LOCK_NB)
except OSError:
    sys.exit(1)
PY
chmod +x "$FB/nvim" "$FB/getent" "$FB/timeout" "$FB/flock"
nvhome() { # a fresh home with LazyVim's config (omarchy-nvim-setup's files) and no plugins
  rm -rf "$T/nv"; mkdir -p "$T/nv/.config/nvim/lua/plugins"; echo 'require("config.lazy")' > "$T/nv/.config/nvim/init.lua"
  touch "$T/nv/net-up"
}
# The caller's XDG_* would point the profile at the caller's own nvim config: left out.
NVENV=(-u XDG_CONFIG_HOME -u XDG_DATA_HOME -u XDG_STATE_HOME -u XDG_RUNTIME_DIR "HOME=$T/nv" "OMARCHY_PATH=$T/up"
  "OMK_SHELL_PROFILE_SRC=$T/src" "OMK_USER_CONFIG_SRC=$T/user" "OMK_SKEL=$T/skel" OMK_NVIM_PRESYNC_NET_WAIT=0
  "OMK_BAR_SERVICES=upower,networkmanager,bluez,pipewire,radio" "OMK_FULL_MARK=$T/not-full-mode"
  "PATH=$FB:/usr/bin:/bin:/usr/sbin:/sbin")
presync() { env "${NVENV[@]}" bash "$REPO/rootfs/bin/omarkable-shell-profile" --nvim-presync; }
calls() { if [ -f "$T/nv/nvim.calls" ]; then wc -l < "$T/nv/nvim.calls" | tr -d ' '; else echo 0; fi; }
MARK=.local/state/omarkable/nvim-presynced

nvhome; rm -rf "$T/nv/.config/nvim"
presync >/dev/null 2>&1; [ "$(calls)" = 0 ] && ok "presync: no LazyVim config, no nvim call" || bad "presync: ran nvim without a LazyVim config"
nvhome
presync > "$T/ps1.log" 2>&1; rc=$?
first=$(sed -n 1p "$T/nv/nvim.calls" 2>/dev/null)
second=$(sed -n 2p "$T/nv/nvim.calls" 2>/dev/null)
[ "$rc" = 0 ] && [ "$first" = "--headless +Lazy! sync +qa" ] && ok "presync: nvim --headless '+Lazy! sync' +qa" ||
  bad "presync: first nvim call was '$first' (status $rc: $(cat "$T/ps1.log"))"
case $second in --headless*.md*+lua*) ok "presync: then a settle pass on a note (parsers, language servers)" ;;
  *) bad "presync: no settle pass after the sync ('$second')" ;; esac
[ -f "$T/nv/$MARK" ] && ok "presync: marker written after a good fetch" || bad "presync: no marker after a good fetch"
presync >/dev/null 2>&1; [ "$(calls)" = 2 ] && ok "presync: a second run fetches nothing" || bad "presync: second run called nvim again ($(calls) calls)"

nvhome; mkdir -p "$T/nv/.local/share/nvim/lazy/lazy.nvim" "$T/nv/.local/share/nvim/lazy/LazyVim" "$T/nv/.local/state/omarkable"
echo 0.2 > "$T/nv/.local/state/omarkable/nvim-prewarmed"
presync >/dev/null 2>&1; [ "$(calls)" = 0 ] && ok "presync: plugins prewarmed at setup (light mode) are left alone" || bad "presync: re-synced prewarmed plugins"
# Full mode's home is a copy of light mode's, prewarm marker included, while the plugins stayed out
# (full/slim-paths.txt): there the marker alone means nothing, and plugins found without our own
# marker (a first nvim that was cut off) are fetched and settled once.
touch "$T/boot-ok"
env "${NVENV[@]}" "OMK_FULL_MARK=$T/boot-ok" bash "$REPO/rootfs/bin/omarkable-shell-profile" --nvim-presync >/dev/null 2>&1
[ "$(calls)" = 2 ] && [ -f "$T/nv/$MARK" ] && ok "presync: in full mode light mode's copied prewarm marker does not count" ||
  bad "presync: full mode trusted light mode's prewarm marker ($(calls) nvim calls)"

nvhome; t0=$(date +%s)
presync_rc=0; env "${NVENV[@]}" FAKE_NVIM_SLEEP=30 OMK_NVIM_PRESYNC_TIMEOUT=2 bash "$REPO/rootfs/bin/omarkable-shell-profile" --nvim-presync >/dev/null 2>&1 || presync_rc=$?
el=$(( $(date +%s) - t0 ))
[ "$el" -lt 20 ] && [ "$presync_rc" != 0 ] && [ ! -f "$T/nv/$MARK" ] && ok "presync: the time limit stops a hung nvim (${el}s, status $presync_rc, no marker)" ||
  bad "presync: time limit (${el}s, status $presync_rc, marker $([ -f "$T/nv/$MARK" ] && echo yes || echo no))"

nvhome; rm -f "$T/nv/net-up"
presync >/dev/null 2>&1; rc=$?
[ "$(calls)" = 0 ] && [ "$rc" != 0 ] && [ ! -f "$T/nv/$MARK" ] && ok "presync: no network, no nvim call, no marker" || bad "presync: no network (status $rc, $(calls) calls)"

nvhome; env "${NVENV[@]}" FAKE_NVIM_FAIL=1 bash "$REPO/rootfs/bin/omarkable-shell-profile" --nvim-presync >/dev/null 2>&1
[ ! -f "$T/nv/$MARK" ] && ok "presync: a failed fetch leaves no marker (the next session tries again)" || bad "presync: marker after a failed fetch"

nvhome; env "${NVENV[@]}" FAKE_NVIM_SLEEP=3 bash "$REPO/rootfs/bin/omarkable-shell-profile" --nvim-presync >/dev/null 2>&1 &
bgp=$!; sleep 1
presync >/dev/null 2>&1; rc=$?; wait "$bgp"
# The first run's second nvim call can land a little after it returns on a loaded computer: give it
# up to 45 s, and check that the count never goes past 2 (the second run must add nothing).
n=0; while [ "$(calls)" -lt 2 ] && [ $n -lt 90 ]; do sleep 0.5; n=$((n + 1)); done; sleep 1
[ "$rc" = 0 ] && [ "$(calls)" = 2 ] && ok "presync: a second run while one fetches does nothing" || bad "presync: concurrent runs ($(calls) nvim calls, status $rc)"

# A normal run (the bar's, at every shell start) starts the fetch in the background and returns at once.
nvhome; t0=$(date +%s)
out=$(env "${NVENV[@]}" FAKE_NVIM_SLEEP=3 bash "$REPO/rootfs/bin/omarkable-shell-profile" --quiet 2>&1); el=$(( $(date +%s) - t0 ))
i=0; while [ "$i" -lt 90 ] && [ ! -f "$T/nv/$MARK" ]; do sleep 0.5; i=$((i + 1)); done   # 45 s: slow at load 30+
[ "$el" -lt 3 ] && [ -f "$T/nv/$MARK" ] && [ -z "$out" ] && ok "profile: starts the LazyVim fetch in the background (returned in ${el}s, marker after)" ||
  bad "profile: background fetch (returned in ${el}s, marker $([ -f "$T/nv/$MARK" ] && echo yes || echo no), output '$out')"
nvhome; env "${NVENV[@]}" OMK_NVIM_PRESYNC=0 bash "$REPO/rootfs/bin/omarkable-shell-profile" --quiet >/dev/null 2>&1
env "${NVENV[@]}" OMK_NVIM_PRESYNC=0 bash "$REPO/rootfs/bin/omarkable-shell-profile" --nvim-presync >/dev/null 2>&1
sleep 1; [ "$(calls)" = 0 ] && ok "profile: OMK_NVIM_PRESYNC=0 fetches nothing" || bad "profile: OMK_NVIM_PRESYNC=0 still ran nvim"

[ "$fail" = 0 ] && echo "all checks passed" || echo "SOME CHECKS FAILED"
exit "$fail"

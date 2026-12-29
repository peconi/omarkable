#!/usr/bin/env python3
"""Generate rootfs/config/omarchy/extensions/omarchy-menu.jsonc from upstream's menu (the tablet's
installed copy) plus omarkable's decisions, so every restated row carries upstream's exact fields.

  device/tests/gen-omarchy-menu.py UPSTREAM_MENU_JSONC CURRENT_EXTENSION OUT
UPSTREAM_MENU_JSONC: /usr/share/omarchy/default/omarchy/omarchy-menu.jsonc copied from the tablet;
CURRENT_EXTENSION: rootfs/config/omarchy/extensions/omarchy-menu.jsonc (its system.omk-* and
setup.omk-* rows are kept as they are)."""
import json
import re
import sys

up_path, cur_path, out_path = sys.argv[1:4]
up = {}
for ln in open(up_path, encoding="utf-8"):
    m = re.match(r'^\s*"([^"]+)":\s*(\{.*\}),?\s*$', ln)
    if m:
        up[m.group(1)] = json.loads(m.group(2))
cur = {}
for ln in open(cur_path, encoding="utf-8"):
    m = re.match(r'^\s*"([^"]+)":\s*(\{.*\}),?\s*$', ln)
    if m:
        cur[m.group(1)] = json.loads(m.group(2))


def row(i, **change):
    e = dict(up[i])
    for k, v in change.items():
        if v is None:
            e.pop(k, None)
        else:
            e[k] = v
    return e


HIDE = "false"
sections = []


def sec(title, items):
    sections.append((title, items))


sec("Apps opens omarkable's touch app grid (the dock and its grid are off on the tablet).", [
    ("apps", row("apps", action="omarkable-grid apps")),
])
sec("System: the power menu. Lock, Reboot, Go to reMarkable and Power off, each behind a confirmation\n"
    "  // row (a submenu whose title asks, with Yes and Cancel), all through omarkable-power. About is the\n"
    "  // tablet's own (fastfetch with the reMarkable's hardware, apps/fastfetch).", [
    ("system.about", row("system.about", action="omarkable-about")),
] + [(i, {"when": HIDE}) for i in ("system.screensaver", "system.lock", "system.suspend", "system.hibernate",
                                    "system.logout", "system.snapshots", "system.reboot", "system.firmware",
                                    "system.shutdown")] + [
    (i, cur[i]) for i in cur if i.startswith("system.omk-")
])
sec("Learn: Keybindings is the Super+K screen; the tablet tour; Hyprland's wiki and Herdr do not apply.", [
    ("learn.keybindings", row("learn.keybindings", action="omarkable-keybindings")),
    ("learn.omk-tour", {"icon": up["learn.keybindings"]["icon"], "label": "Tablet Tour", "action": "omarkable-firstrun --tour"}),
    ("learn.hyprland", {"when": HIDE}),
    ("learn.herdr-keybindings", {"when": HIDE}),
])
sec("Appearance (Style): Hyprland window looks, layouts and animations, Omarchy's dock and background\n"
    "  // renderer (off on the tablet: swaybg draws the style's wallpaper) and the UPower battery item are\n"
    "  // hidden; Tablet Style opens Settings (branding style, front light, refresh); Background steps to\n"
    "  // the theme's next wallpaper (omarkable-theme background next, Super+Ctrl+W).", [
    ("appearance.omk-style", {"icon": up["appearance"]["icon"], "label": "Tablet Style", "action": "omarkable-grid settings"}),
    # Style > Theme: omarkable's e-ink themes only (rows from `omarkable-theme menu-rows`, kept as they are).
    ("//", "Style > Theme lists exactly omarkable's e-ink themes (rootfs/themes, omarkable-theme): a submenu\n"
           "  // instead of upstream's picker of every Omarchy theme; each row switches live, the current one has\n"
           "  // a check mark, and a theme whose Omarchy palette is missing hides its row. Rows: omarkable-theme menu-rows."),
    ("appearance.theme", {"icon": up["appearance.theme"]["icon"], "label": up["appearance.theme"]["label"],
                          "aliases": up["appearance.theme"].get("aliases", [])}),
] + [(i, cur[i]) for i in cur if i.startswith("appearance.theme.omk-")] + [
    # Style > Background steps to the theme's next wallpaper (omarkable-theme background next, Omarchy's
    # bg-next for swaybg; Super+Ctrl+W as upstream binds it) instead of upstream's image picker.
    ("appearance.background", row("appearance.background", action="omarkable-theme background next")),
] + [(i, {"when": HIDE}) for i in ("appearance.dock", "appearance.windows",
                                    "appearance.workspace-layout", "appearance.animations-on", "appearance.animations-off",
                                    "appearance.top-bar.indicators.battery-percentage-on",
                                    "appearance.top-bar.indicators.battery-percentage-off")])
sec("Trigger: idle lock, night light, screensaver and crash capture need Hypridle, hyprsunset or a systemd\n"
    "  // user session; screen recording needs a GPU encoder and audio; text, QR and color capture need\n"
    "  // slurp, zbar or hyprpicker; transcode needs ffmpeg; Share sends with the LocalSend desktop app;\n"
    "  // Hardware toggles Hyprland monitors. Screenshot and Receive run omarkable's own. The speed tests\n"
    "  // run Omarchy's own helpers in a light window (omarkable-speedtest): upstream's panels draw white\n"
    "  // dials on a dark full-screen scrim, a dark page that ghosts on e-ink (docs/app-audit.md).", [
    ("trigger.capture.screenshot", row("trigger.capture.screenshot", action="omarkable-screenshot")),
    ("trigger.tests.network-speedtest", row("trigger.tests.network-speedtest", action="omarkable-speedtest network")),
    ("trigger.tests.disk-speedtest", row("trigger.tests.disk-speedtest", action="omarkable-speedtest disk")),
    ("trigger.share.receive", row("trigger.share.receive", action="omarkable-localsend open")),
] + [(i, {"when": HIDE}) for i in (
    "trigger.toggle.idle-lock-on", "trigger.toggle.idle-lock-off", "trigger.toggle.nightlight-on",
    "trigger.toggle.nightlight-off", "trigger.toggle.screensaver-on", "trigger.toggle.screensaver-off",
    "trigger.toggle.crash-capture-on", "trigger.toggle.crash-capture-off", "trigger.clipboard-history",
    "trigger.reminder", "trigger.capture.screenrecord", "trigger.capture.screenrecord.stop",
    "trigger.capture.text", "trigger.capture.qr", "trigger.capture.color", "trigger.transcode",
    "trigger.share.clipboard", "trigger.share.file", "trigger.share.folder", "trigger.hardware")])
sec("Setup: GPU terminals and editors, x86-only browsers, dictation (no audio), Security (SSHD setup\n"
    "  // touches the only way in over USB; passwordless sudo and login undo the PIN), Hyprland configs,\n"
    "  // keyboard (Tablet Settings has it), languages and formats (one locale in the slot) and region\n"
    "  // editions (they rewrite the mirrors) are hidden. Timezone is omarkable's picker; DNS and Hostname\n"
    "  // need systemd (full mode).", [
    ("setup.region.timezone", row("setup.region.timezone", action="omarkable-firstrun --timezone")),
    ("setup.network.dns", row("setup.network.dns", when="systemctl is-active -q systemd-resolved")),
    ("setup.network.hostname", row("setup.network.hostname", when="[[ -d /run/systemd/system ]]")),
] + [(i, {"when": HIDE}) for i in (
    "setup.default.dictation", "setup.default.terminal.alacritty", "setup.default.terminal.ghostty",
    "setup.default.terminal.kitty", "setup.default.editor.plain", "setup.default.editor.vscode",
    "setup.default.editor.cursor", "setup.default.editor.zed", "setup.default.editor.sublime",
    "setup.default.browser.chrome", "setup.default.browser.brave-origin", "setup.default.browser.edge",
    "setup.default.browser.zen", "setup.default.browser.ladybird", "setup.security", "setup.config",
    "setup.keyboard", "setup.region.language", "setup.region.formats", "setup.region.edition")] + [
    (i, cur[i]) for i in cur if i.startswith("setup.omk-")
])
sec("Install: Package refreshes the package lists first (omarkable-pkg); AUR needs yay and a compiler\n"
    "  // (not in the slot); AI desktop apps, gaming, GPU terminals and editors, x86-only browsers and\n"
    "  // desktop services are hidden; Development shows once a compiler is installed.", [
    ("install.package", row("install.package", action="xdg-terminal-exec --app-id=org.omarchy.terminal omarkable-pkg install")),
    ("install.development", row("install.development", when="command -v gcc && command -v make")),
] + [(i, {"when": HIDE}) for i in (
    "install.aur", "install.ai.desktop", "install.service.1password", "install.service.bitwarden",
    "install.service.dropbox", "install.service.dingtalk", "install.service.microsoft", "install.service.nordvpn",
    "install.service.notion", "install.service.once", "install.service.signal", "install.service.slack",
    "install.service.wechat", "install.editor.vscode", "install.editor.cursor", "install.editor.zed",
    "install.editor.sublime", "install.style.background", "install.gaming", "install.browser.chrome",
    "install.browser.brave-origin", "install.browser.zen", "install.browser.ladybird",
    "install.terminal.alacritty", "install.terminal.ghostty", "install.terminal.kitty")])
sec("Remove: Package lists with pacman (upstream uses yay) and never offers the desktop's own packages;\n"
    "  // removing Omarchy's preinstalls, SSHD or the SSH agent would break the tablet's setup.", [
    ("remove.package", row("remove.package", action="xdg-terminal-exec --app-id=org.omarchy.terminal omarkable-pkg remove")),
] + [(i, {"when": HIDE}) for i in ("remove.preinstalls", "remove.security.sshd", "remove.security.fido2",
                                    "remove.service.ssh-agent", "remove.dictation")])
sec("Update: two updates, each with its own row (docs/update.md). Omarchy is upstream's own row, unchanged:\n"
    "  // omarchy update, the supported way to update Omarchy and every system package (Arch Linux ARM and\n"
    "  // Omarchy's packages from Omarchy's aarch64 mirrors). omarkable, right below it, opens omarkable's update menu\n"
    "  // (omarkable-update tui: check, changelog, update, channel, rollback) for omarkable's own files. No\n"
    "  // Packages row: a bare pacman -Syu is refused by Omarchy's update guard. Release channels rewrite\n"
    "  // pacman.conf (omarkable's menu picks the channel); firmware is reMarkable's; the drive password is\n"
    "  // Omarchy's disk encryption. Shell and Wi-Fi restart omarkable's bar and open the Network tab of Settings\n"
    "  // (Omarchy's uses NetworkManager); Time and Bluetooth need their services. The omarkable row takes the\n"
    "  // id of Channel, the hidden row right after Omarchy, so it sits second (an extension's new ids come last).", [
    # omarkable's own update, directly below upstream's Omarchy row at the top (the owner, 2026-12-29:
    # "not at the end with a small weird icon"), with omarkable's mark from omarkable's icon font the way
    # Omarchy's row shows Omarchy's logo (rootfs/fonts/omarkable.ttf, made by tools/make-icon-font.py).
    # A new id would land at the end: upstream's MenuModel.js lists a submenu in the order ids first
    # appear, upstream's file before the extension. So the row reuses the slot of Channel, the row right
    # after Omarchy that the tablet hides (omarkable's own menu is where the channel is picked; Omarchy's
    # Channel rows rewrite pacman.conf). Above Omarchy would take over upstream's update.omarchy itself.
    ("update.channel", {"icon": "\U00100000", "iconFont": "omarkable", "label": "omarkable",
                        "aliases": ["omarkable", "update omarkable"], "important": True,
                        "action": "omarkable-update tui"}),
    ("update.time", row("update.time", when="systemctl is-enabled -q systemd-timesyncd")),
    ("update.process.shell", row("update.process.shell", action="omarkable-bar restart")),
    ("update.hardware.wifi", row("update.hardware.wifi", action="omarkable-grid wifi")),
    ("update.hardware.bluetooth", row("update.hardware.bluetooth", when="systemctl cat bluetooth.service")),
] + [(i, {"when": HIDE}) for i in ("update.channel.stable", "update.channel.rc", "update.channel.edge",
                                    "update.channel.dev", "update.firmware", "update.password",
                                    "update.process.hyprsunset", "update.config.hyprland",
                                    "update.config.hyprsunset", "update.config.dock", "update.hardware.audio",
                                    "update.hardware.trackpad")])

sec("Window: the Super+key window bindings for pen and finger (a two-finger tap opens this menu,\n"
    "  // omarkable-gestures; docs/pen.md \"Gestures\"). Each row acts on the window that had focus.",
    [(i, cur[i]) for i in cur if i == "window" or i.startswith("window.")])

# Upstream's isVisible does not look at a row's parents, so the menu's search would still list the
# rows under a hidden submenu: hide every descendant too.
named = {i for _, items in sections for i, _ in items if i != "//"}
for _, items in sections:
    for i, e in list(items):
        if e == {"when": HIDE}:
            for d in up:
                if d.startswith(i + ".") and d not in named:
                    items.append((d, {"when": HIDE}))
                    named.add(d)

missing = [i for _, items in sections for i, e in items if i != "//" and e.get("when") == HIDE and i not in up and not i.startswith("system.omk")]
if missing:
    sys.exit("not in upstream's menu: %s" % missing)
head = '''{
  // omarkable: the tablet profile's Omarchy menu extension (~/.config/omarchy/extensions/omarchy-menu.jsonc).
  // Merged over upstream's default/omarchy/omarchy-menu.jsonc per id. A reused id replaces the whole
  // entry (MenuModel.js mergeMenuSources copies every normalized field, empty ones included, although
  // docs/menu.md says only the declared fields), so an overridden row restates all of upstream's fields.
  // Managed by omarkable-shell-profile: replaced on updates until you edit it.
  //
  // Every row was checked on the tablet (docs/rootfs.md, "The Omarchy menu on the tablet", and
  // device/tests/omarchy-menu-audit.sh). Rows not named here are upstream's, unchanged. Hidden rows
  // get a guard that always fails ("when":"false").
'''
out = [head]
for title, items in sections:
    out.append("\n  // " + title + "\n")
    for i, e in items:
        if i == "//":
            out.append("  // " + e + "\n")
            continue
        out.append("  %s: %s,\n" % (json.dumps(i), json.dumps(e, ensure_ascii=False, separators=(",", ":"))))
out.append("}\n")
open(out_path, "w", encoding="utf-8").write("".join(out))
print("rows:", sum(len(x) for _, x in sections))

#!/usr/bin/env python3
"""Omarchy 3's Wi-Fi and Bluetooth TUIs beside omarkable's Settings and the bar (apps/nettui), off the tablet:

- impala and bluetui in the default set; apps/nettui/install.sh into scratch folders: a dry run writes
  nothing; omarkable-nettui and the two launcher entries (through omarkable-nettui, TryExec the TUI);
  a rerun changes nothing;
- omarkable-nettui against fakes: with the daemon running it hands the TUI to upstream's
  omarchy-launch-or-focus-tui (as upstream's v3.8.4 launchers did); without it (light mode) or without the
  package it opens a note instead and never starts the TUI; a bad argument exits 2; with the radio off (rfkill,
  or iwd's device powered off) a note in the TUI's own window, o turns the radio on and starts the TUI;
  PipeWire counts as running when only its socket is active;
- the Omarchy menu's Setup > Wi-Fi and Setup > Bluetooth rows (guards on the TUI and its daemon);
  Settings > Network and Settings > Bluetooth rows (full mode only, Not installed); the floating window
  rule at upstream's v3 size; the grid's glyphs.
Each check was seen red before apps/nettui existed.
"""
import ast
import json
import os
import re
import shutil
import subprocess
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
APP = os.path.dirname(HERE)
REPO = os.path.dirname(os.path.dirname(APP))
INSTALL = os.path.join(APP, "install.sh")
NETTUI = os.path.join(APP, "bin", "omarkable-nettui")


def read(rel):
    with open(os.path.join(REPO, rel), encoding="utf-8") as f:
        return f.read()


def write_exe(path, text):
    with open(path, "w") as f:
        f.write(text)
    os.chmod(path, 0o755)


class Installer(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="omk-nettui-")
        self.apps = os.path.join(self.tmp, "apps")
        self.bin = os.path.join(self.tmp, "bin")

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def run_install(self, **env):
        e = dict(os.environ, OMK_APPS_DIR=self.apps, OMK_BIN_DIR=self.bin, **env)
        return subprocess.run(["bash", INSTALL], env=e, capture_output=True, text=True, timeout=30)

    def test_packages(self):
        default = [ln.split("#", 1)[0].strip() for ln in read("apps/defaults/default.txt").splitlines()]
        self.assertIn("impala", default)
        self.assertIn("bluetui", default)
        self.assertIn("wiremix", default)
        optional = [ln.split("#", 1)[0].strip() for ln in read("packages/optional.txt").splitlines()]
        self.assertNotIn("impala", optional)
        self.assertNotIn("bluetui", optional)

    def test_dry_run_writes_nothing(self):
        r = self.run_install(OMK_DRY_RUN="1")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertFalse(os.path.exists(self.apps) or os.path.exists(self.bin))

    def test_install_and_rerun(self):
        r = self.run_install()
        self.assertEqual(r.returncode, 0, r.stderr)
        cmd = os.path.join(self.bin, "omarkable-nettui")
        self.assertTrue(os.access(cmd, os.X_OK))
        with open(cmd) as a, open(NETTUI) as b:
            self.assertEqual(a.read(), b.read())
        for kind, tui in (("wifi", "impala"), ("bluetooth", "bluetui"), ("audio", "wiremix")):
            with open(os.path.join(self.apps, tui + ".desktop")) as f:
                lines = f.read().splitlines()
            self.assertEqual(lines[0], "[Desktop Entry]")
            self.assertIn("Exec=omarkable-nettui " + kind, lines)
            self.assertIn("TryExec=" + tui, lines)
            self.assertIn("Terminal=false", lines)
        before = {n: os.stat(os.path.join(self.apps, n)).st_mtime_ns for n in os.listdir(self.apps)}
        r = self.run_install()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertNotIn("wrote", r.stderr)
        self.assertEqual(before, {n: os.stat(os.path.join(self.apps, n)).st_mtime_ns for n in os.listdir(self.apps)})


class Launcher(unittest.TestCase):
    """omarkable-nettui against a fake systemctl, TUI, launcher, foot, sudo (the Wi-Fi helper), omarkable-bt,
    rfkill and a fake sysfs with the radios' rfkill switches."""

    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="omk-nettui-")
        self.fb = os.path.join(self.tmp, "bin")
        os.makedirs(self.fb)
        self.log = os.path.join(self.tmp, "log")
        self.sys = os.path.join(self.tmp, "sys")
        self.wifi = os.path.join(self.tmp, "wifi-enabled")
        for name in ("omarchy-launch-or-focus-tui", "foot"):
            write_exe(os.path.join(self.fb, name), '#!/bin/sh\necho "%s $*" >> "$OMK_T_LOG"\n' % name)
        # systemctl is-active: 0 when any unit named is in OMK_T_ACTIVE (a bare name means NAME.service)
        write_exe(os.path.join(self.fb, "systemctl"),
                  '#!/bin/sh\necho "systemctl $*" >> "$OMK_T_LOG"\nfor u in "$@"; do for a in $OMK_T_ACTIVE; do\n'
                  '  if [ "$u" = "$a" ] || [ "$u" = "$a.service" ]; then exit 0; fi\ndone; done\nexit 3\n')
        # the bar's Wi-Fi helper through sudo: status from a file, on writes it
        write_exe(os.path.join(self.fb, "sudo"),
                  '#!/bin/sh\necho "sudo $*" >> "$OMK_T_LOG"\ncase "$*" in\n'
                  '  *" wifi status") printf \'{"enabled": %s, "state": "x"}\\n\' "$(cat "$OMK_T_WIFI")" ;;\n'
                  '  *" wifi on") echo true > "$OMK_T_WIFI" ;;\n  *) exit 1 ;;\nesac\n')
        write_exe(os.path.join(self.fb, "omarkable-bt"),
                  '#!/bin/sh\necho "omarkable-bt $*" >> "$OMK_T_LOG"\n'
                  '[ "$1" = on ] && [ -z "$OMK_T_BT_FAILS" ] && echo 0 > "$OMK_T_SYS/class/rfkill/rfkill1/soft"\nexit 0\n')
        write_exe(os.path.join(self.fb, "rfkill"),
                  '#!/bin/sh\necho "rfkill $*" >> "$OMK_T_LOG"\n'
                  '[ "$1 $2" = "unblock wlan" ] && echo 0 > "$OMK_T_SYS/class/rfkill/rfkill0/soft"\nexit 0\n')

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def radios(self, wlan="0", bluetooth="0", wifi_enabled="true"):
        for n, (t, soft) in enumerate((("wlan", wlan), ("bluetooth", bluetooth))):
            d = os.path.join(self.sys, "class", "rfkill", "rfkill%d" % n)
            os.makedirs(d, exist_ok=True)
            for f, v in (("type", t), ("soft", soft), ("hard", "0")):
                with open(os.path.join(d, f), "w") as fh:
                    fh.write(v + "\n")
        with open(self.wifi, "w") as fh:
            fh.write(wifi_enabled + "\n")

    def run_nettui(self, *args, active="", tuis=("impala", "bluetui", "wiremix"), keys="", radios=None, **extra):
        for t in ("impala", "bluetui", "wiremix"):
            p = os.path.join(self.fb, t)
            if t in tuis:
                write_exe(p, '#!/bin/sh\necho "TUI %s $*" >> "$OMK_T_LOG"\nexit 0\n' % t)
            elif os.path.exists(p):
                os.remove(p)
        self.radios(**(radios or {}))
        env = {"PATH": self.fb + ":/usr/bin:/bin", "OMK_T_LOG": self.log, "OMK_T_ACTIVE": active or "none",
               "OMK_SYSFS": self.sys, "OMK_T_SYS": self.sys, "OMK_T_WIFI": self.wifi, "OMK_NETTUI_WAIT": "1",
               "OMK_NETTUI_SETTLE": "0"}
        env.update(extra)
        r = subprocess.run(["bash", NETTUI] + list(args), env=env, capture_output=True, text=True, timeout=30,
                           input=keys)
        try:
            with open(self.log) as f:
                log = f.read()
            os.remove(self.log)
        except OSError:
            log = ""
        return r, log

    def test_full_mode_starts_the_tui_upstreams_way(self):
        r, log = self.run_nettui("wifi", active="iwd")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("omarchy-launch-or-focus-tui impala", log)
        self.assertNotIn("foot", log)
        r, log = self.run_nettui("bluetooth", active="bluetooth")
        self.assertIn("omarchy-launch-or-focus-tui bluetui", log)
        r, log = self.run_nettui("audio", active="pipewire")
        self.assertIn("omarchy-launch-or-focus-tui wiremix", log)
        self.assertIn("systemctl --user is-active --quiet pipewire.service", log)  # the session user's PipeWire

    def test_radio_off_opens_a_note_in_the_tuis_window(self):
        """bluetui and impala quit at once with their radio off, so the window flashed shut: a note in the
        same org.omarchy.<tui> window instead (it floats centered like the TUI)."""
        r, log = self.run_nettui("bluetooth", active="bluetooth", radios={"bluetooth": "1"})
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("omarchy-launch-or-focus-tui --app-id=org.omarchy.bluetui omarkable-nettui --off bluetooth", log)
        self.assertNotIn("omarchy-launch-or-focus-tui bluetui", log)
        r, log = self.run_nettui("wifi", active="iwd", radios={"wifi_enabled": "false"})  # Settings' switch: iwd off
        self.assertIn("omarchy-launch-or-focus-tui --app-id=org.omarchy.impala omarkable-nettui --off wifi", log)
        r, log = self.run_nettui("wifi", active="iwd", radios={"wlan": "1"})  # rfkill
        self.assertIn("omarkable-nettui --off wifi", log)
        r, log = self.run_nettui("bluetooth", active="bluetooth")
        self.assertIn("omarchy-launch-or-focus-tui bluetui", log)
        self.assertNotIn("--off", log)

    def test_off_note_turns_the_radio_on_with_o(self):
        r, log = self.run_nettui("--off", "bluetooth", active="bluetooth", radios={"bluetooth": "1"}, keys="o")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("Bluetooth is off: turn it on in the bar or Settings > Bluetooth.", r.stdout)
        self.assertIn("omarkable-bt on", log)
        self.assertIn("TUI bluetui", log)
        r, log = self.run_nettui("--off", "wifi", active="iwd", radios={"wlan": "1", "wifi_enabled": "false"}, keys="o")
        self.assertIn("Wi-Fi is off: turn it on in the bar or Settings > Network.", r.stdout)
        self.assertIn("rfkill unblock wlan", log)
        self.assertIn("wifi on", log)
        self.assertIn("TUI impala", log)

    def test_off_note_any_other_key_closes(self):
        r, log = self.run_nettui("--off", "bluetooth", active="bluetooth", radios={"bluetooth": "1"}, keys="q")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertNotIn("omarkable-bt", log)
        self.assertNotIn("TUI", log)

    def test_off_note_when_the_radio_stays_off(self):
        r, log = self.run_nettui("--off", "bluetooth", active="bluetooth", radios={"bluetooth": "1"}, keys="o\n",
                                 OMK_T_BT_FAILS="1")
        self.assertEqual(r.returncode, 1)
        self.assertIn("Bluetooth did not come on", r.stdout)
        self.assertNotIn("TUI", log)

    def test_audio_socket_activated_pipewire(self):
        """PipeWire's service is socket-activated (disabled, pipewire.socket enabled): its socket is enough."""
        r, log = self.run_nettui("audio", active="pipewire.socket")
        self.assertIn("omarchy-launch-or-focus-tui wiremix", log)
        self.assertNotIn("foot", log)

    def test_light_mode_opens_a_note(self):
        r, log = self.run_nettui("wifi", active="")
        self.assertNotIn("omarchy-launch-or-focus-tui", log)
        self.assertIn("foot --app-id omarkable-float", log)
        self.assertIn("needs full mode", r.stderr)
        r, log = self.run_nettui("bluetooth", active="iwd")  # the wrong daemon running is no help
        self.assertNotIn("omarchy-launch-or-focus-tui", log)

    def test_not_installed(self):
        r, log = self.run_nettui("wifi", active="iwd", tuis=())
        self.assertNotIn("omarchy-launch-or-focus-tui", log)
        self.assertIn("impala is not installed", r.stderr)

    def test_bad_argument(self):
        r, log = self.run_nettui("nfc")
        self.assertEqual(r.returncode, 2)
        self.assertEqual(log, "")


def jsonc_rows(text):
    body = "\n".join(ln for ln in text.splitlines() if not ln.strip().startswith("//"))
    return json.loads(re.sub(r",(\s*[}\]])", r"\1", body))  # JSONC allows a trailing comma


class Wiring(unittest.TestCase):
    def test_menu_rows(self):
        rows = jsonc_rows(read("rootfs/config/omarchy/extensions/omarchy-menu.jsonc"))
        for rid, kind, tui, svc in (("setup.omk-wifi", "wifi", "impala", "iwd"),
                                    ("setup.omk-bluetooth", "bluetooth", "bluetui", "bluetooth"),
                                    ("setup.omk-audio", "audio", "wiremix", "pipewire")):
            row = rows[rid]
            self.assertEqual(row["action"], "omarkable-nettui " + kind)
            self.assertIn("command -v %s" % tui, row["when"])
            self.assertRegex(row["when"], r"systemctl (--user )?is-active -q %s" % svc)
            self.assertIn(tui, row["aliases"])

    def grid_ns(self, *names):
        tree = ast.parse(read("rootfs/lib/omarkable_grid.py"))
        literal = (ast.Constant, ast.BinOp, ast.List, ast.Tuple, ast.UnaryOp)
        body = [n for n in tree.body if isinstance(n, ast.Assign) and all(
            isinstance(t, ast.Name) and t.id.isupper() for t in n.targets) and (
            isinstance(n.value, literal) or any(t.id == "NETTUI" for t in n.targets))]
        body += [n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name in names]
        ns = {}
        exec(compile(ast.Module(body=body, type_ignores=[]), "omarkable-grid", "exec"), ns)
        return ns

    def test_settings_rows(self):
        ns = self.grid_ns("nettui_state")
        st = ns["nettui_state"]
        self.assertEqual(st(False, True), (False, "Needs full mode"))
        self.assertEqual(st(True, False), (False, "Not installed"))
        self.assertTrue(st(True, True)[0])
        self.assertEqual(ns["NETTUI"], {"wifi": ("impala", "Wi-Fi TUI"), "bluetooth": ("bluetui", "Bluetooth TUI")})
        src = read("rootfs/lib/omarkable_grid.py")
        grid = src.split("\nclass Grid:", 1)[1].split("\ndef ", 1)[0]
        method = lambda name: grid.split("    def %s(self" % name, 1)[1].split("\n    def ", 1)[0]
        net = method("build_network")
        self.assertLess(net.index("self.printers_row(box)"), net.index('self.nettui_row(box, "wifi")'))
        self.assertLess(net.index('self.nettui_row(box, "wifi")'), net.index('"Networks"'))
        self.assertIn('self.nettui_row(box, "bluetooth")', method("build_bluetooth"))
        row = method("nettui_row")
        self.assertIn('"Open in terminal"', row)
        self.assertIn("nettui_state(full_mode(), shutil.which(tui)", row)
        self.assertIn('spawn(["omarkable-nettui", kind])', method("open_nettui"))

    def test_window_rule_and_glyphs(self):
        sway = read("rootfs/config/sway/config")
        self.assertIn('for_window [app_id="^org\\.omarchy\\.(impala|bluetui|wiremix)$"] floating enable, resize set 875 600, '
                      'move position center', sway)
        grid = read("rootfs/lib/omarkable_grid.py")
        self.assertIn('("impala", "wifi_tui")', grid)
        self.assertIn('("bluetui", "bluetooth")', grid)
        self.assertRegex(grid, r'"wifi_tui": g\(0x[0-9A-F]+\)')


    def test_keys(self):
        """Omarchy 3's letters (Super+Ctrl+W, B, A at v3.8.4) with Shift, M for audio: free in omarkable's
        sway config and upstream's bindings at the pin, and on the Super+K screen."""
        sway = read("rootfs/config/sway/config")
        keys = {"$mod+Ctrl+Shift+w": "wifi", "$mod+Ctrl+Shift+b": "bluetooth", "$mod+Ctrl+Shift+m": "audio"}
        binds = re.findall(r"(?m)^bindsym\s+(?:--\S+\s+)*(\S+)\s+(.+)$", sway)
        norm = lambda k: "+".join(sorted(k.lower().split("+")))
        seen = {}
        for k, cmd in binds:
            self.assertNotIn(norm(k), seen, "two sway bindings for " + k)
            seen[norm(k)] = cmd
        for k, kind in keys.items():
            self.assertEqual(seen.get(norm(k)), "exec omarkable-nettui " + kind)
        kb = read("rootfs/bin/omarkable-keybindings")
        self.assertIn('("S+Ctrl+Shift+W", "Wi-Fi TUI; B BT, M sound", "$mod+Ctrl+Shift+w")', kb)
        up = None
        for base in (REPO, os.path.join(os.path.dirname(REPO), "repo")):
            d = os.path.join(base, "upstream", "omarchy", "default", "hypr", "bindings")
            if os.path.isdir(d):
                up = d
                break
        if up is None:
            self.skipTest("upstream submodule missing")
        taken = set()
        for name in os.listdir(up):
            if name.endswith(".lua"):
                with open(os.path.join(up, name)) as f:
                    taken |= {norm(m.replace(" ", "").replace("SUPER", "$mod")) for m in re.findall(r'o\.bind\("([^"]+)"', f.read())}
        self.assertIn(norm("$mod+Ctrl+b"), taken)  # the check reads upstream's keys at all
        for k in keys:
            self.assertNotIn(norm(k), taken, k)

    def test_wifi_dropdown_row(self):
        qml = read("rootfs/config/omarchy/plugins/omarkable.wifi/Panel.qml")
        self.assertIn('Quickshell.execDetached(["omarkable-nettui", "wifi"])', qml)
        self.assertIn('"command -v impala >/dev/null && systemctl is-active -q iwd"', qml)
        self.assertIn("visible: root.tuiReady", qml)
        self.assertIn("tuiProc.running = true", qml)

if __name__ == "__main__":
    unittest.main()

#!/usr/bin/python3
"""test-light-parity.py: off-device checks of what light mode needs that full mode does not, and of
two fixes found while checking light mode against full mode.

  python3 device/tests/test-light-parity.py      -> "OK"

- the light-mode session library (device/lib/omk-light.sh), against a fake /sys and fake udevadm
  and iw: palm rejection's runtime udev rule on the stock side (added at session start for the two
  Elan devices only, removed again at the end, nothing persistent), and the stock OS's power state
  (CPU governor and limits, Bluetooth's rfkill block, Wi-Fi power save) saved before the session
  and put back after it, so a power profile chosen in light mode never outlives the session;
- the launcher (device/bin/omarkable) calls both at the right places;
- Settings > Network shows Wake on LAN disabled ("Needs full mode"), and Settings > Display & power
  leaves out the rows light mode cannot do (Auto-sleep: the reMarkable
  OS owns sleep and the session holds a wake lock; Graphics acceleration: reMarkable's kernel has no
  GPU driver) instead of showing them dead (rootfs/lib/omarkable_grid.py display_rows);
- KOReader gets SDL_PEN_TOUCH_EVENTS=0 (apps/pen/bin/omarkable-pen): SDL3 also sends every pen
  contact as a synthetic touch, KOReader's SDL3 input handles both, and one pen tap turned two
  pages;
- the shell's overlay zone (rootfs/config/omarchy/bar/ShellOverlay.qml) is as wide as upstream's
  widest menu card, so the wide submenus get color across their whole width at the level "bar";
- every update path refreshes light mode's reMarkable-side files (launcher, omk-chroot, libraries,
  panel bridge) from the light tree's share/stock/ (device/omk-light-refresh.sh), and the dev loop's
  light-mode session restart reads the launcher's real status line.
"""
import ast
import os
import re
import shutil
import stat
import subprocess
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
LIB = os.path.join(REPO, "device", "lib", "omk-light.sh")
LAUNCHER = os.path.join(REPO, "device", "bin", "omarkable")
GRID = os.path.join(REPO, "rootfs", "lib", "omarkable_grid.py")
PEN = os.path.join(REPO, "apps", "pen", "bin", "omarkable-pen")
OVERLAY = os.path.join(REPO, "rootfs", "config", "omarchy", "bar", "ShellOverlay.qml")
RULE = os.path.join(REPO, "rootfs", "config", "udev", "91-omarkable-pen-touch.rules")


def upstream_menu_qml():
    """upstream Omarchy's Menu.qml at the pin: this checkout's submodule, else (a git worktree
    without it) the main checkout's, as test-omarchy-profile.sh does."""
    rel = os.path.join("upstream", "omarchy", "shell", "plugins", "menu", "Menu.qml")
    cands = [os.path.join(REPO, rel)]
    try:
        common = subprocess.run(["git", "-C", REPO, "rev-parse", "--path-format=absolute", "--git-common-dir"],
                                capture_output=True, text=True, timeout=10).stdout.strip()
        if common:
            cands.append(os.path.join(os.path.dirname(common), rel))
    except (OSError, subprocess.SubprocessError):
        pass
    for c in cands:
        if os.path.isfile(c):
            return c
    return None


def write(path, text, mode=0o644):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        f.write(text)
    os.chmod(path, mode)


class Sandbox:
    """A fake stock side: /sys with the two digitizers, a CPU policy and rfkill; udevadm and iw
    that log their arguments; a state dir."""

    def __init__(self):
        self.d = tempfile.mkdtemp(prefix="omk-light-")
        self.sys = os.path.join(self.d, "sys")
        self.rules = os.path.join(self.d, "run-udev-rules.d")
        self.state = os.path.join(self.d, "state")
        self.bin = os.path.join(self.d, "bin")
        self.log = os.path.join(self.d, "calls.log")
        os.makedirs(self.state)
        for ev, name in (("event1", "gpio-keys"), ("event2", "Elan marker input"), ("event3", "Elan touch input")):
            write(os.path.join(self.sys, "class", "input", ev, "device", "name"), name + "\n")
        pol = os.path.join(self.sys, "devices", "system", "cpu", "cpufreq", "policy0")
        for k, v in (("scaling_governor", "schedutil"), ("scaling_min_freq", "600000"),
                     ("scaling_max_freq", "1800000"), ("cpuinfo_min_freq", "400000")):
            write(os.path.join(pol, k), v + "\n")
        write(os.path.join(self.sys, "class", "rfkill", "rfkill0", "type"), "bluetooth\n")
        write(os.path.join(self.sys, "class", "rfkill", "rfkill0", "soft"), "0\n")
        write(os.path.join(self.sys, "class", "rfkill", "rfkill1", "type"), "wlan\n")
        write(os.path.join(self.sys, "class", "rfkill", "rfkill1", "soft"), "0\n")
        write(os.path.join(self.sys, "class", "net", "wlan0", "wireless", "x"), "")
        write(os.path.join(self.d, "wifi-ps"), "on\n")
        write(os.path.join(self.bin, "udevadm"), "#!/bin/sh\necho \"udevadm $*\" >> \"%s\"\n" % self.log, 0o755)
        # iw: "dev wlan0 get power_save" prints the state kept in a file; "set power_save X" writes it
        write(os.path.join(self.bin, "iw"), """#!/bin/sh
echo "iw $*" >> "%s"
case "$*" in
  "dev wlan0 get power_save") echo "Power save: $(cat "%s")" ;;
  "dev wlan0 set power_save "*) echo "$5" > "%s" ;;
esac
""" % (self.log, os.path.join(self.d, "wifi-ps"), os.path.join(self.d, "wifi-ps")), 0o755)

    def sh(self, script):
        env = dict(os.environ, OMK_SYS=self.sys, OMK_UDEV_RUN_RULES=self.rules, OMK_STATE=self.state,
                   OMK_PALM_RULE_SRC=RULE, OMK_IW=os.path.join(self.bin, "iw"),
                   PATH=self.bin + os.pathsep + os.environ.get("PATH", ""))
        return subprocess.run(["sh", "-c", ". \"$0\"; " + script, LIB], capture_output=True, text=True,
                              env=env, timeout=30)

    def read(self, *p):
        with open(os.path.join(self.sys, *p)) as f:
            return f.read().strip()

    def calls(self):
        try:
            with open(self.log) as f:
                return f.read().splitlines()
        except OSError:
            return []

    def close(self):
        shutil.rmtree(self.d, ignore_errors=True)


class LightSessionLib(unittest.TestCase):
    def setUp(self):
        self.assertTrue(os.path.isfile(LIB), "device/lib/omk-light.sh is missing")
        self.s = Sandbox()

    def tearDown(self):
        self.s.close()

    def test_palm_rule_on_and_off(self):
        r = self.s.sh("omk_palm_rule_on")
        self.assertEqual(r.returncode, 0, r.stderr)
        rule = os.path.join(self.s.rules, "91-omarkable-pen-touch.rules")
        with open(rule) as f, open(RULE) as g:
            self.assertEqual(f.read(), g.read())
        calls = self.s.calls()
        self.assertIn("udevadm control --reload", calls)
        trig = [c for c in calls if c.startswith("udevadm trigger")]
        # only the two digitizers, as a change: the stock OS's other input devices are left alone
        self.assertEqual(len(trig), 1, calls)
        self.assertIn("--action=change", trig[0])
        self.assertIn(os.path.join(self.s.sys, "class", "input", "event2"), trig[0])
        self.assertIn(os.path.join(self.s.sys, "class", "input", "event3"), trig[0])
        self.assertNotIn("event1", trig[0])
        open(self.s.log, "w").close()
        r = self.s.sh("omk_palm_rule_off")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertFalse(os.path.exists(rule))
        calls = self.s.calls()
        self.assertIn("udevadm control --reload", calls)
        self.assertEqual(len([c for c in calls if c.startswith("udevadm trigger --action=change")]), 1, calls)

    def test_palm_rule_off_without_rule_does_nothing(self):
        r = self.s.sh("omk_palm_rule_off")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.s.calls(), [])

    def test_session_groups_add_the_stock_input_gid(self):
        # The evdev nodes belong to the stock OS's input group (gid 19 on the Paper Pro), which the
        # root's own input group (another gid) does not match; the gesture helper reads them.
        dev = os.path.join(self.s.d, "dev")
        write(os.path.join(dev, "input", "event0"), "")
        gid = os.stat(os.path.join(dev, "input", "event0")).st_gid
        env = "OMK_DEV=%s " % dev
        r = self.s.sh(env + "omk_session_groups '998 992 1000'")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(r.stdout.strip(), "998,992,1000,%d" % gid)
        # already a member: listed once
        r = self.s.sh(env + "omk_session_groups '998 %d 1000'" % gid)
        self.assertEqual(r.stdout.strip(), "998,%d,1000" % gid)
        # no input node: the root's groups as they are
        r = self.s.sh("OMK_DEV=%s/none omk_session_groups '998 992'" % self.s.d)
        self.assertEqual(r.stdout.strip(), "998,992")

    def test_power_saved_and_restored(self):
        r = self.s.sh("omk_power_save")
        self.assertEqual(r.returncode, 0, r.stderr)
        # what a saver profile in the session does
        pol = os.path.join(self.s.sys, "devices", "system", "cpu", "cpufreq", "policy0")
        write(os.path.join(pol, "scaling_max_freq"), "1200000\n")
        write(os.path.join(pol, "scaling_governor"), "powersave\n")
        write(os.path.join(self.s.sys, "class", "rfkill", "rfkill0", "soft"), "1\n")
        write(os.path.join(self.s.d, "wifi-ps"), "off\n")
        r = self.s.sh("omk_power_restore")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.s.read("devices", "system", "cpu", "cpufreq", "policy0", "scaling_max_freq"), "1800000")
        self.assertEqual(self.s.read("devices", "system", "cpu", "cpufreq", "policy0", "scaling_min_freq"), "600000")
        self.assertEqual(self.s.read("devices", "system", "cpu", "cpufreq", "policy0", "scaling_governor"), "schedutil")
        self.assertEqual(self.s.read("class", "rfkill", "rfkill0", "soft"), "0")
        self.assertEqual(self.s.read("class", "rfkill", "rfkill1", "soft"), "0")  # Wi-Fi's block never touched
        with open(os.path.join(self.s.d, "wifi-ps")) as f:
            self.assertEqual(f.read().strip(), "on")
        # restored once: the record is gone, a second restore changes nothing
        self.assertFalse(os.path.exists(os.path.join(self.s.state, "stock-power.env")))
        self.assertEqual(self.s.sh("omk_power_restore").returncode, 0)

    def test_power_save_keeps_the_first_record(self):
        # A session that died without its poststop must not let the next start record the
        # session's own settings as the stock ones.
        self.s.sh("omk_power_save")
        pol = os.path.join(self.s.sys, "devices", "system", "cpu", "cpufreq", "policy0")
        write(os.path.join(pol, "scaling_max_freq"), "1200000\n")
        self.s.sh("omk_power_save")
        self.s.sh("omk_power_restore")
        self.assertEqual(self.s.read("devices", "system", "cpu", "cpufreq", "policy0", "scaling_max_freq"), "1800000")

    def test_record_is_plain_values(self):
        # The record is sourced by root on the stock side: values only, no shell from the session.
        write(os.path.join(self.s.sys, "devices", "system", "cpu", "cpufreq", "policy0", "scaling_governor"),
              "x$(touch /tmp/omk-pwned)\n")
        self.s.sh("omk_power_save")
        with open(os.path.join(self.s.state, "stock-power.env")) as f:
            body = f.read()
        self.assertNotIn("$(", body)


class Launcher(unittest.TestCase):
    def setUp(self):
        with open(LAUNCHER) as f:
            self.src = f.read()

    def body(self, fn):
        m = re.search(r"^%s\(\) \{\n(.*?)^\}" % re.escape(fn), self.src, re.S | re.M)
        self.assertIsNotNone(m, fn)
        return m.group(1)

    def test_sources_the_library(self):
        self.assertRegex(self.src, r'\. "\$_dir/\.\./lib/omk-light\.sh"')

    def test_installer_puts_every_sourced_library_beside_the_launcher(self):
        # The launcher runs as $OMK_HOME/bin/omarkable and sources ../lib/*.sh from there.
        with open(os.path.join(REPO, "device", "install-light.sh")) as f:
            inst = f.read()
        for lib in re.findall(r'\. "\$_dir/\.\./lib/([\w.-]+)"', self.src):
            self.assertRegex(inst, r'omk_install_file "\$_dir/lib/%s" "\$OMK_HOME/lib/%s"' % (
                re.escape(lib), re.escape(lib)), lib)

    def test_session_start_saves_power_and_adds_the_rule_before_sway(self):
        run = self.body("cmd_run")
        for call in ("omk_power_save", "omk_palm_rule_on"):
            self.assertIn(call, run)
            self.assertLess(run.index(call), run.index("start_sway headless,libinput"), call)

    def test_session_end_restores(self):
        back = self.body("give_ui_back")
        for call in ("omk_palm_rule_off", "omk_power_restore"):
            self.assertIn(call, back)
            # before xochitl starts again
            self.assertLess(back.index(call), back.index("systemctl --no-block start xochitl"), call)

    def test_session_end_releases_the_bridges_wake_lock(self):
        # The bridge takes "omarkable-panel" and drops it only at a normal exit; its "engine shutdown
        # took too long" path (_exit) and the SIGKILL here skip that, and on the tablet (2026-12-26,
        # bridge 0.4.1) the lock outlived `omarkable stop`, so the reMarkable OS could no longer sleep.
        back = self.body("give_ui_back")
        self.assertIn("echo omarkable-panel > /sys/power/wake_unlock", back)
        self.assertLess(back.index("kill -KILL"), back.index("echo omarkable-panel > /sys/power/wake_unlock"))
        self.assertLess(back.index("echo omarkable-panel > /sys/power/wake_unlock"),
                        back.index("systemctl --no-block start xochitl"))

    def test_sway_runs_with_the_stock_input_gid(self):
        sway = self.body("start_sway")
        self.assertIn("omk_session_groups", sway)
        self.assertIn('_gopt="--groups=$(omk_session_groups "$_rg")"', sway)
        self.assertRegex(sway, r'setpriv --reuid="\$OMK_USER" --regid="\$OMK_USER" "\$_gopt"')


def load_function(path, name):
    with open(path) as f:
        tree = ast.parse(f.read())
    for node in tree.body:
        if isinstance(node, ast.FunctionDef) and node.name == name:
            ns = {}
            exec(compile(ast.Module(body=[node], type_ignores=[]), path, "exec"), ns)
            return ns[name]
    raise AssertionError("%s has no function %s" % (path, name))


class SettingsRows(unittest.TestCase):
    def test_light_mode_leaves_out_what_it_cannot_do(self):
        rows = load_function(GRID, "display_rows")
        light, full = rows(False), rows(True)
        for r in ("refresh", "color", "rotation", "folio", "profile", "frontlight"):
            self.assertIn(r, light)
            self.assertIn(r, full)
        self.assertNotIn("autosleep", light)
        self.assertNotIn("gpu", light)
        self.assertIn("autosleep", full)
        self.assertIn("gpu", full)

    def test_wake_on_lan_needs_full_mode(self):
        # Settings > Network > Wake on LAN arms Wi-Fi wake around omarkable's own sleep, which light
        # mode does not have (the reMarkable OS sleeps there): the row is shown disabled, saying why.
        row = load_function(GRID, "wake_lan_row")
        self.assertEqual(row(False, {"wake_net": "on"}, {"OMK_WAKE_NET": "on"}), (False, "off", "Needs full mode"))
        self.assertEqual(row(True, {}, {}), (True, "off", ""))


class KOReaderPen(unittest.TestCase):
    def test_no_synthetic_touch_from_the_pen(self):
        d = tempfile.mkdtemp(prefix="omk-pen-")
        try:
            ko = os.path.join(d, "ko")
            write(os.path.join(ko, "bin", "koreader"), "#!/bin/sh\nenv > \"$OMK_TEST_ENV\"\n", 0o755)
            home = os.path.join(d, "home")
            write(os.path.join(home, ".config", "koreader", "settings.reader.lua"), "return {}\n")
            out = os.path.join(d, "env")
            env = dict(os.environ, HOME=home, XDG_CONFIG_HOME=os.path.join(home, ".config"),
                       OMK_KOREADER_DIR=ko, OMK_TEST_ENV=out)
            env.pop("SDL_PEN_TOUCH_EVENTS", None)
            r = subprocess.run(["bash", PEN, "koreader"], capture_output=True, text=True, env=env, timeout=30)
            self.assertEqual(r.returncode, 0, r.stderr)
            with open(out) as f:
                got = dict(line.split("=", 1) for line in f.read().splitlines() if "=" in line)
            self.assertEqual(got.get("SDL_PEN_TOUCH_EVENTS"), "0")
            self.assertEqual(got.get("SDL_VIDEODRIVER"), "wayland")
        finally:
            shutil.rmtree(d, ignore_errors=True)


def load_display():
    import importlib.machinery
    import importlib.util
    import sys
    sys.dont_write_bytecode = True
    src = os.path.join(REPO, "rootfs", "bin", "omarkable-display")
    loader = importlib.machinery.SourceFileLoader("omkdisplay_lp", src)
    spec = importlib.util.spec_from_loader("omkdisplay_lp", loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


class MenuOverlay(unittest.TestCase):
    """The menu's overlay zone is on exactly while a layer surface holds the keyboard (sway's seat
    focus is 0 then: the Omarchy menu, the app grid), at the levels where it matters. The first
    version followed Qt.application.state in the shell, which turns Active at the first menu and
    never back, so the column stayed a color zone for the rest of the session."""
    ZONE = "40,8,2080,1604"

    def setUp(self):
        self.D = load_display()

    def seats(self, focus):
        return [{"name": "seat0", "focus": focus}]

    def test_on_while_a_layer_surface_has_the_keyboard(self):
        for level in ("bar", "wallpaper"):
            self.assertEqual(self.D.menu_overlay(level, self.seats(0), self.ZONE), self.ZONE)
            self.assertEqual(self.D.menu_overlay(level, self.seats(13), self.ZONE), "none")

    def test_off_where_it_changes_nothing(self):
        for level in ("off", "all"):
            self.assertEqual(self.D.menu_overlay(level, self.seats(0), self.ZONE), "none")

    def test_bad_or_missing_zone(self):
        for z in ("", None, "1,2,3", "a,b,c,d", "0,0,0,10", "1,2,3,4;reboot"):
            self.assertEqual(self.D.menu_overlay("bar", self.seats(0), z), "none")
        self.assertEqual(self.D.menu_overlay("bar", [], self.ZONE), "none")
        self.assertEqual(self.D.menu_overlay("bar", None, self.ZONE), "none")

    def test_the_shell_module_reports_the_column_and_nothing_else(self):
        with open(OVERLAY) as f:
            qml = f.read()
        code = "\n".join(line for line in qml.splitlines() if not line.lstrip().startswith("//"))
        self.assertNotIn("Qt.application.state", code)
        self.assertNotIn("omarkable-panel.ctl", code)
        self.assertIn("omarkable-menu.zone", code)
        self.assertEqual(os.path.basename(self.D.MENU_ZONE), "omarkable-menu.zone")


class PackageUpdate(unittest.TestCase):
    """setup-chroot.sh's package list on an update: a listed package that another installed one
    provides (Omarchy's ttf-jetbrains-mono-nerd-basic for ttf-jetbrains-mono-nerd) is not asked for
    again; asking made pacman want to remove the installed one, --noconfirm said no, and every
    light-mode update failed (seen on the tablet, install exit 12)."""

    def test_provided_packages_are_left_alone(self):
        with open(os.path.join(REPO, "rootfs", "setup-chroot.sh")) as f:
            src = f.read()
        # sort_wanted (one repo listing instead of a pacman -Si per name) and its call
        start = src.index("sort_wanted() {")
        end = src.index("\nsort_wanted\n", start) + len("\nsort_wanted\n")
        loop = src[start:end]
        d = tempfile.mkdtemp(prefix="omk-pkg-")
        try:
            write(os.path.join(d, "pacman"), """#!/bin/bash
# -Slq: the repos' package names; -Si/-Sg: in the repos; -Q: installed; -T: satisfied by an installed package (provides)
repo=" foot sway ttf-jetbrains-mono-nerd socat "
inst=" foot ttf-jetbrains-mono-nerd-basic "
prov=" foot ttf-jetbrains-mono-nerd-basic ttf-jetbrains-mono-nerd "
case "$1" in
  -Slq) printf '%s\n' $repo ;;
  -Si) [[ $repo == *" $2 "* ]] ;;
  -Sg) exit 1 ;;
  # like pacman 7: -Q NAME also finds an installed package that provides NAME, and prints that one
  -Q) if [[ $inst == *" $2 "* ]]; then echo "$2 1-1"
      elif [ "$2" = ttf-jetbrains-mono-nerd ]; then echo "ttf-jetbrains-mono-nerd-basic 3.5.1-2"
      else exit 1; fi ;;
  -T) [[ $prov == *" $2 "* ]] ;;
  *) exit 2 ;;
esac
""", 0o755)
            script = "want=(foot sway ttf-jetbrains-mono-nerd socat nosuchpkg)\n" + loop + \
                'echo "avail=${avail[*]}"\necho "missing=${missing[*]}"\n'
            r = subprocess.run(["bash", "-c", script], capture_output=True, text=True, timeout=30,
                               env=dict(os.environ, PATH=d + os.pathsep + os.environ.get("PATH", "")))
            self.assertEqual(r.returncode, 0, r.stderr)
            out = dict(line.split("=", 1) for line in r.stdout.splitlines() if "=" in line)
            self.assertEqual(out["avail"].split(), ["foot", "sway", "socat"])
            self.assertEqual(out["missing"].split(), ["nosuchpkg"])
        finally:
            shutil.rmtree(d, ignore_errors=True)


class WifiGlyph(unittest.TestCase):
    """The bar's Wi-Fi glyph (rootfs/bin/omarkable-status wifi): reMarkable's kernel on 3.29.1.0 has no
    /proc/net/wireless either, and light mode has no iwd, so a connected tablet showed Wi-Fi off in
    light mode. The signal now also comes from iw (nl80211, no root needed)."""

    def run_status(self, operstate, iw_out, proc=None):
        d = tempfile.mkdtemp(prefix="omk-wifi-")
        try:
            write(os.path.join(d, "net", "wlan0", "operstate"), operstate + "\n")
            write(os.path.join(d, "bin", "iw"), "#!/bin/sh\n[ \"$*\" = \"dev wlan0 link\" ] && printf '%s'\n" % iw_out, 0o755)
            pw = os.path.join(d, "wireless")
            if proc is not None:
                write(pw, proc)
            env = dict(os.environ, OMK_SYS_NET=os.path.join(d, "net"), OMK_PROC_WIRELESS=pw,
                       PATH=os.path.join(d, "bin") + os.pathsep + "/usr/bin:/bin")
            r = subprocess.run(["bash", os.path.join(REPO, "rootfs", "bin", "omarkable-status"), "wifi"],
                               capture_output=True, text=True, env=env, timeout=20)
            return r.stdout.strip()
        finally:
            shutil.rmtree(d, ignore_errors=True)

    def test_signal_from_iw(self):
        off = "\U000F092D"
        strong = self.run_status("up", "Connected to 00:00:00:00:00:00 (on wlan0)\\n\\tsignal: -52 dBm\\n")
        weak = self.run_status("up", "Connected to 00:00:00:00:00:00 (on wlan0)\\n\\tsignal: -80 dBm\\n")
        self.assertNotEqual(strong, off)
        self.assertNotEqual(weak, off)
        self.assertNotEqual(strong, weak)
        self.assertEqual(self.run_status("up", "Not connected.\\n"), off)
        self.assertEqual(self.run_status("down", "Connected to 00:00:00:00:00:00 (on wlan0)\\n\\tsignal: -52 dBm\\n"), off)


class OverlayWidth(unittest.TestCase):
    def test_overlay_is_as_wide_as_the_widest_menu_card(self):
        with open(OVERLAY) as f:
            qml = f.read()
        m = re.search(r"widestCard:\s*(\d+)", qml)
        self.assertIsNotNone(m, "ShellOverlay.qml names no widestCard")
        self.assertIn("Style.space(root.widestCard)", qml)
        menu = upstream_menu_qml()
        if menu is None:
            want = 520  # upstream 4.6.3's wide card; the submodule is not checked out
        else:
            with open(menu) as f:
                src = f.read()
            w = re.search(r"wideMenus\[root\.activeMenu\] === true \? Style\.space\((\d+)\) : Style\.space\((\d+)\)", src)
            self.assertIsNotNone(w, "upstream Menu.qml's card width rule changed: check ShellOverlay.qml")
            want = max(int(w.group(1)), int(w.group(2)))
        self.assertEqual(int(m.group(1)), want)


REFRESH = os.path.join(REPO, "device", "omk-light-refresh.sh")
TREE = os.path.join(REPO, "device", "omk-tree.sh")
# The reMarkable-side files of light mode: the root's copy (share/stock/NAME) -> where the light
# install keeps it (under OMK_HOME), and its mode.
STOCK_FILES = (
    ("omarkable", "bin/omarkable", 0o755, os.path.join("device", "bin", "omarkable")),
    ("omk-chroot.sh", "bin/omk-chroot", 0o755, os.path.join("device", "omk-chroot.sh")),
    ("omk-common.sh", "lib/omk-common.sh", 0o644, os.path.join("device", "lib", "omk-common.sh")),
    ("omk-light.sh", "lib/omk-light.sh", 0o644, os.path.join("device", "lib", "omk-light.sh")),
    ("omarkable-panel", "payload/bridge/dist/aarch64/omarkable-panel", 0o755,
     os.path.join("bridge", "dist", "aarch64", "omarkable-panel")),
)


class StockSideRefresh(unittest.TestCase):
    """Light mode's launcher, chroot tool, libraries and panel bridge live on the reMarkable side
    (OMK_HOME), outside the root every update path writes (omarkable update, tools/push-update.sh,
    device/omk-sync.sh). Seen on the tablet 2026-12-26: after updating light mode to v1.0.423 the
    launcher was still the one installed on 12-25 (no `omarkable update`, no --version) and the
    session ran the old bridge. The light tree carries them (share/stock/) and
    device/omk-light-refresh.sh puts them in place."""

    def setUp(self):
        self.d = tempfile.mkdtemp(prefix="omk-refresh-")
        self.home = os.path.join(self.d, "omarkable")
        self.src = os.path.join(self.home, "root", "usr", "local", "share", "omarkable", "stock")
        for name, dst, mode, _ in STOCK_FILES:
            write(os.path.join(self.home, dst), "old %s\n" % name, mode)
            write(os.path.join(self.src, name), "new %s\n" % name, 0o644)
        if os.path.isfile(REFRESH):
            shutil.copy(REFRESH, os.path.join(self.src, "omk-light-refresh.sh"))

    def tearDown(self):
        shutil.rmtree(self.d, ignore_errors=True)

    def refresh(self, *extra):
        self.assertTrue(os.path.isfile(REFRESH), "device/omk-light-refresh.sh is missing")
        return subprocess.run(["sh", REFRESH] + list(extra) + [self.src, self.home], capture_output=True,
                              text=True, timeout=30)

    def content(self, rel):
        with open(os.path.join(self.home, rel)) as f:
            return f.read()

    def test_refresh_replaces_what_differs_and_then_nothing(self):
        r = self.refresh()
        self.assertEqual(r.returncode, 0, r.stderr)
        for name, dst, mode, _ in STOCK_FILES:
            self.assertEqual(self.content(dst), "new %s\n" % name, dst)
            self.assertEqual(stat.S_IMODE(os.stat(os.path.join(self.home, dst)).st_mode), mode, dst)
            self.assertIn("refreshed: %s" % os.path.join(self.home, dst), r.stdout)
        self.assertEqual([f for f in os.listdir(os.path.join(self.home, "bin")) if f.endswith(".omk-new")], [])
        again = self.refresh()
        self.assertEqual((again.returncode, again.stdout), (0, ""), again.stderr)

    def test_dry_run_writes_nothing(self):
        r = self.refresh("--dry-run")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("would refresh: %s" % os.path.join(self.home, "bin/omarkable"), r.stdout)
        for name, dst, _, _ in STOCK_FILES:
            self.assertEqual(self.content(dst), "old %s\n" % name, dst)

    def test_nothing_without_a_light_install_or_a_source(self):
        os.remove(os.path.join(self.home, "bin", "omarkable"))
        r = self.refresh()
        self.assertEqual((r.returncode, r.stdout), (0, ""), r.stderr)
        self.assertFalse(os.path.exists(os.path.join(self.home, "bin", "omarkable")))
        self.assertEqual(self.content("lib/omk-light.sh"), "old omk-light.sh\n")
        shutil.rmtree(self.src)
        r = subprocess.run(["sh", REFRESH, self.src, self.home], capture_output=True, text=True, timeout=30)
        self.assertEqual((r.returncode, r.stdout), (0, ""), r.stderr)

    def test_every_tree_carries_the_stock_side_files(self):
        # Update payloads are always built with --full (tools/push-update.sh, omarkable-update: one
        # payload, omk-apply picks by mode), and the dev loop builds light trees without it. A first
        # version carried them in light trees only, so a push never reached the launcher (tablet).
        for full in (False, True):
            stage = os.path.join(self.d, "stage-full" if full else "stage-light")
            cmd = ["bash", TREE, REPO, stage, "--version", "v1.0.1-abc1234"] + (["--full"] if full else [])
            r = subprocess.run(cmd, capture_output=True, text=True, timeout=120)
            self.assertEqual(r.returncode, 0, r.stderr)
            stock = os.path.join(stage, "share", "stock")
            for name, _, _, rel in STOCK_FILES + (("omk-light-refresh.sh", None, None,
                                                    os.path.join("device", "omk-light-refresh.sh")),):
                with open(os.path.join(REPO, rel), "rb") as a, open(os.path.join(stock, name), "rb") as b:
                    self.assertEqual(a.read(), b.read(), name)

    def test_launcher_update_refreshes_after_the_updater(self):
        fakes = os.path.join(self.d, "fakes")
        write(os.path.join(self.home, "state", "installed"), "yes\n")
        write(os.path.join(fakes, "id"), '#!/bin/sh\n[ "$1" = -u ] && { echo 0; exit 0; }\nexec /usr/bin/id "$@"\n', 0o755)
        write(os.path.join(fakes, "systemctl"), "#!/bin/sh\necho inactive; exit 3\n", 0o755)
        write(os.path.join(fakes, "chroot-tool"), "#!/bin/sh\nexit 0\n", 0o755)
        env = dict(os.environ, OMK_HOME=self.home, OMK_CHROOT_TOOL=os.path.join(fakes, "chroot-tool"),
                   PATH=fakes + os.pathsep + os.environ.get("PATH", ""))
        r = subprocess.run(["sh", LAUNCHER, "update", "--yes"], capture_output=True, text=True, env=env, timeout=60)
        self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
        self.assertEqual(self.content("bin/omk-chroot"), "new omk-chroot.sh\n")
        self.assertEqual(self.content("payload/bridge/dist/aarch64/omarkable-panel"), "new omarkable-panel\n")

    def test_launcher_update_keeps_its_exit_marker_out_of_the_output(self):
        # The launcher read the updater's exit status from an "omk-update-exit: N" line it added to the
        # output, so the user saw it printed after the updater's own last line (2026-12-26).
        fakes = os.path.join(self.d, "fakes")
        write(os.path.join(self.home, "state", "installed"), "yes\n")
        write(os.path.join(fakes, "id"), '#!/bin/sh\n[ "$1" = -u ] && { echo 0; exit 0; }\nexec /usr/bin/id "$@"\n', 0o755)
        write(os.path.join(fakes, "systemctl"), "#!/bin/sh\necho inactive; exit 3\n", 0o755)
        env = dict(os.environ, OMK_HOME=self.home, OMK_CHROOT_TOOL=os.path.join(fakes, "chroot-tool"),
                   PATH=fakes + os.pathsep + os.environ.get("PATH", ""))
        for rc in (3, 0):  # the failure first: it must leave the reMarkable side's old files
            write(os.path.join(fakes, "chroot-tool"), "#!/bin/sh\necho 'updater says hi'\nexit %d\n" % rc, 0o755)
            r = subprocess.run(["sh", LAUNCHER, "update", "--yes"], capture_output=True, text=True, env=env,
                               timeout=60)
            self.assertEqual(r.returncode, rc, r.stdout + r.stderr)       # the updater's status, as before
            self.assertIn("updater says hi", r.stdout)
            self.assertNotIn("omk-update-exit", r.stdout + r.stderr)
            for root, _, files in os.walk(self.home):
                for name in files:
                    if name == "update.out":
                        with open(os.path.join(root, name)) as f:
                            self.assertNotIn("omk-update-exit", f.read())
            # a failed update leaves the reMarkable side as it was (no refresh after a failure)
            self.assertEqual(self.content("bin/omk-chroot"), "old omk-chroot.sh\n" if rc else "new omk-chroot.sh\n")

    def test_session_start_refreshes_before_the_session_runs(self):
        with open(LAUNCHER) as f:
            src = f.read()
        m = re.search(r"^cmd_start\(\) \{\n(.*?)^\}", src, re.S | re.M)
        self.assertIsNotNone(m)
        self.assertIn("refresh_stock_side", m.group(1))
        self.assertLess(m.group(1).index("refresh_stock_side"), m.group(1).index("systemd-run"))

    def test_host_paths_refresh_in_light_mode(self):
        with open(os.path.join(REPO, "device", "omk-sync.sh")) as f:
            sync = f.read()
        self.assertRegex(sync, r'MODE" = light.*\n(.*\n){0,6}.*omk-light-refresh\.sh')
        self.assertIn("--dry-run", sync[sync.index("omk-light-refresh.sh") - 400:sync.index("omk-light-refresh.sh") + 200])
        # The launcher's status says "session: active"; omk-sync looked for "running", so a light-mode
        # session never restarted after a sync that needed it.
        self.assertIn("grep -q '^session: active'", sync)
        self.assertNotIn("grep -q 'running'", sync)
        with open(os.path.join(REPO, "tools", "push-update.sh")) as f:
            push = f.read()
        self.assertIn("omk-light-refresh.sh", push)
        self.assertLess(push.index("omk-light-refresh.sh"), push.index("Restarting the light-mode session"))
        with open(os.path.join(REPO, "rootfs", "bin", "omarkable-update")) as f:
            upd = f.read()
        self.assertRegex(upd, r'SPARSE="[^"]*\bbridge/dist\b')

    def test_a_new_bridge_restarts_the_session_in_light_mode_only(self):
        # Full mode runs its own bridge (/usr/lib/omarkable/bin/omarkable-panel, carried in the tree's
        # overlay), so the copy in share/stock/ must not restart its session. omk-apply's own choice
        # (its _need hook), not a reading of its text.
        import subprocess
        import tempfile
        with tempfile.TemporaryDirectory() as d:
            lst = os.path.join(d, "changed")
            with open(lst, "w") as f:
                f.write("share/stock/omarkable-panel\n")

            def need(mode):
                return subprocess.run(["bash", os.path.join(REPO, "device", "omk-apply.sh"), "_need", mode, lst],
                                      capture_output=True, text=True, timeout=30).stdout.strip()
            self.assertEqual(need("light"), "session")
            self.assertEqual(need("full"), "none")


if __name__ == "__main__":
    unittest.main(verbosity=1)

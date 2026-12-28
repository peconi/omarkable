#!/usr/bin/env python3
"""Bluetooth audio the Omarchy way (apps/audio, full mode), off the tablet:

- apps/audio/install.sh into a scratch root (OMK_ROOT, a fake systemctl and pacman): a dry run writes
  nothing; the first run installs WirePlumber's drop-in (Bluetooth monitor without logind seat
  monitoring) and enables PipeWire's user units for every user; a rerun changes nothing; light mode's
  chroot gets the drop-in only, never packages; configs only never runs pacman; a booted root restarts
  the session user's WirePlumber only when something changed;
- the package set is upstream's (wireplumber and pamixer from omarchy-base.packages, PipeWire's audio
  set an Omarchy install gets) and full mode's slot build adds the same set;
- the bar: upstream's audio panel (omarchy.audio) beside upstream's Bluetooth panel once PipeWire's
  Bluetooth plugin is there, none without (omarkable-shell-profile, shell-fallbacks.json);
- upstream's panels at the pin still read what this provides: the Bluetooth panel shows a device's
  battery (BlueZ's Battery1, through quickshell) and moves the sound to a headset that connects
  (omarchy-audio-output-set-default: wpctl from wireplumber, pactl from libpulse via pipewire-pulse).
Each check was seen red: before apps/audio existed, and on mutants of the installer and the profile.
"""
import hashlib
import json
import os
import re
import shutil
import socket
import stat
import subprocess
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
APP = os.path.dirname(HERE)
REPO = os.path.dirname(os.path.dirname(APP))
INSTALL = os.path.join(APP, "install.sh")
DROPIN_SRC = os.path.join(APP, "config", "50-omarkable-bluez-seat.conf")
DROPIN = "etc/wireplumber/wireplumber.conf.d/50-omarkable-bluez-seat.conf"
UNITS = ["pipewire.socket", "pipewire-pulse.socket", "wireplumber.service"]
PKGS = ["pipewire", "wireplumber", "pipewire-audio", "pipewire-pulse", "pipewire-alsa", "pamixer"]


def upstream_dir():
    for base in (REPO, os.path.join(os.path.dirname(REPO), "repo")):
        d = os.path.join(base, "upstream", "omarchy")
        if os.path.isfile(os.path.join(d, "install", "omarchy-base.packages")):
            return d
    # a worktree without its own submodule: the main checkout's copy
    try:
        common = subprocess.run(["git", "-C", REPO, "rev-parse", "--path-format=absolute", "--git-common-dir"],
                                capture_output=True, text=True, timeout=10).stdout.strip()
    except OSError:
        return None
    d = os.path.join(os.path.dirname(common), "upstream", "omarchy")
    return d if os.path.isfile(os.path.join(d, "install", "omarchy-base.packages")) else None


FAKE_SYSTEMCTL = r"""#!/bin/sh
echo "$*" >> "$FAKE_SD/log"
root=; scope=
while [ $# -gt 0 ]; do
  case $1 in
    --root=*) root=${1#--root=}; shift ;;
    --global) scope=global; shift ;;
    --user) scope=user; shift ;;
    --machine=*|--quiet) shift ;;
    *) break ;;
  esac
done
cmd=$1; shift
[ "$1" = --quiet ] && shift
case $cmd in
  enable) for u in "$@"; do grep -qx "$scope:$u" "$FAKE_SD/enabled" 2>/dev/null || echo "$scope:$u" >> "$FAKE_SD/enabled"; done ;;
  is-enabled) grep -qx "$scope:$1" "$FAKE_SD/enabled" 2>/dev/null ;;
  restart|start) ;;
  *) echo "fake systemctl: unknown $cmd" >&2; exit 1 ;;
esac
"""

FAKE_PACMAN = r"""#!/bin/sh
echo "$*" >> "$FAKE_SD/pacman"
case $1 in
  -Q) grep -qx "$2" "$FAKE_SD/installed" 2>/dev/null ;;
  -S|-Syu) shift; for p in "$@"; do case $p in -*) ;; *) echo "$p" >> "$FAKE_SD/installed" ;; esac; done ;;
esac
"""


class Installer(unittest.TestCase):
    def setUp(self):
        self.d = tempfile.mkdtemp(prefix="omk-audio-")
        self.r = os.path.join(self.d, "root")
        self.bin = os.path.join(self.d, "bin")
        self.sd = os.path.join(self.d, "sd")
        for p in (self.r, self.bin, self.sd):
            os.makedirs(p)
        for name, body in (("systemctl", FAKE_SYSTEMCTL), ("pacman", FAKE_PACMAN)):
            p = os.path.join(self.bin, name)
            with open(p, "w") as f:
                f.write(body)
            os.chmod(p, 0o755)
        # upstream's base set is there already (quickshell needs libpipewire; wireplumber is base)
        with open(os.path.join(self.sd, "installed"), "w") as f:
            f.write("pipewire\nwireplumber\n")

    def tearDown(self):
        shutil.rmtree(self.d, ignore_errors=True)

    def run_install(self, **env):
        e = dict(os.environ, OMK_ROOT=self.r, OMK_USER="tabletuser", FAKE_SD=self.sd,
                 PATH=self.bin + os.pathsep + os.environ["PATH"])
        e.update(env)
        return subprocess.run(["bash", INSTALL], env=e, capture_output=True, text=True, timeout=60)

    def tree(self):
        out = {}
        for top, _dirs, files in os.walk(self.r):
            for fn in files:
                p = os.path.join(top, fn)
                st = os.lstat(p)
                if stat.S_ISSOCK(st.st_mode):
                    continue
                with open(p, "rb") as f:
                    out[os.path.relpath(p, self.r)] = (hashlib.sha256(f.read()).hexdigest(), stat.S_IMODE(st.st_mode), st.st_mtime_ns)
        return out

    def lines(self, name):
        try:
            with open(os.path.join(self.sd, name)) as f:
                return f.read().splitlines()
        except OSError:
            return []

    def user_bus(self, uid="1000"):
        d = os.path.join(self.r, "run", "user", uid)
        os.makedirs(d)
        s = socket.socket(socket.AF_UNIX)
        self.addCleanup(s.close)
        s.bind(os.path.join(d, "bus"))

    def test_dry_run_writes_nothing(self):
        p = self.run_install(OMK_DRY_RUN="1")
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(self.tree(), {})
        self.assertIn("dry run: would install /" + DROPIN, p.stderr)
        self.assertEqual([l for l in self.lines("log") if " enable " in " %s " % l], [])

    def test_first_run_installs_the_dropin_and_enables_the_user_units(self):
        p = self.run_install()
        self.assertEqual(p.returncode, 0, p.stderr)
        with open(os.path.join(self.r, DROPIN)) as f, open(DROPIN_SRC) as g:
            self.assertEqual(f.read(), g.read())
        self.assertEqual(stat.S_IMODE(os.stat(os.path.join(self.r, DROPIN)).st_mode), 0o644)
        self.assertEqual(sorted(self.lines("enabled")), sorted("global:" + u for u in UNITS))
        for l in self.lines("log"):
            if " enable " in " %s " % l:
                self.assertIn("--root=" + self.r, l)   # never the computer's own units
                self.assertIn("--global", l)
        self.assertEqual(self.lines("pacman"), [])      # OMK_ROOT: no pacman

    def test_rerun_changes_nothing(self):
        self.run_install()
        before, log_before = self.tree(), self.lines("log")
        p = self.run_install()
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(self.tree(), before)
        self.assertFalse([l for l in self.lines("log")[len(log_before):] if " enable " in " %s " % l])

    def test_light_mode_gets_the_dropin_and_no_packages(self):
        p = self.run_install(OMK_AUDIO_TEST_LIGHT="1", OMK_AUDIO_TEST_PACMAN="1")
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(list(self.tree()), [DROPIN])
        self.assertIn("light mode", p.stderr)
        self.assertEqual(self.lines("pacman"), [])
        self.assertEqual(self.lines("enabled"), [])

    def test_packages_are_the_missing_ones_of_the_set(self):
        p = self.run_install(OMK_AUDIO_TEST_PACMAN="1")
        self.assertEqual(p.returncode, 0, p.stderr)
        installs = [l for l in self.lines("pacman") if l.startswith("-S")]
        self.assertEqual(len(installs), 1, installs)
        self.assertEqual(installs[0].split()[:3], ["-S", "--needed", "--noconfirm"])
        self.assertEqual(installs[0].split()[3:], ["pipewire-audio", "pipewire-pulse", "pipewire-alsa", "pamixer"])
        n = len(self.lines("pacman"))
        self.run_install(OMK_AUDIO_TEST_PACMAN="1")
        self.assertFalse([l for l in self.lines("pacman")[n:] if l.startswith("-S")])   # all there: no pacman -S

    def test_configs_only_never_runs_pacman(self):
        p = self.run_install(OMK_AUDIO_TEST_PACMAN="1", OMK_APP_CONFIGS_ONLY="1")
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertFalse([l for l in self.lines("pacman") if l.startswith("-S")])
        self.assertIn("configs only: skipped installing", p.stderr)
        self.assertTrue(os.path.isfile(os.path.join(self.r, DROPIN)))   # files as always

    def test_booted_root_restarts_wireplumber_only_after_a_change(self):
        self.user_bus()
        p = self.run_install(OMK_AUDIO_TEST_BOOTED="1", OMK_AUDIO_TEST_UID="1000")
        self.assertEqual(p.returncode, 0, p.stderr)
        user = [l for l in self.lines("log") if "--user" in l]
        self.assertIn("--user --machine=tabletuser@ restart wireplumber.service", user)
        self.assertIn("--user --machine=tabletuser@ start pipewire-pulse.socket", user)
        n = len(self.lines("log"))
        self.run_install(OMK_AUDIO_TEST_BOOTED="1", OMK_AUDIO_TEST_UID="1000")
        self.assertFalse([l for l in self.lines("log")[n:] if "--user" in l])

    def test_no_restart_without_the_users_manager(self):
        p = self.run_install(OMK_AUDIO_TEST_BOOTED="1", OMK_AUDIO_TEST_UID="1000")
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertFalse([l for l in self.lines("log") if "--user" in l])

    def test_refuses_a_user_name_with_odd_characters(self):
        p = self.run_install(OMK_USER="a b")
        self.assertNotEqual(p.returncode, 0)
        self.assertEqual(self.tree(), {})


class Dropin(unittest.TestCase):
    def test_turns_off_seat_monitoring_and_nothing_else(self):
        with open(DROPIN_SRC) as f:
            body = "\n".join(l.split("#", 1)[0] for l in f.read().splitlines())
        flat = " ".join(body.split())
        self.assertEqual(flat, "wireplumber.profiles = { main = { monitor.bluez.seat-monitoring = disabled } }")


class PackageSet(unittest.TestCase):
    def installer_set(self):
        with open(INSTALL) as f:
            return re.search(r'^OMK_AUDIO_PKGS="([^"]+)"', f.read(), re.M).group(1).split()

    def test_installer_set(self):
        self.assertEqual(self.installer_set(), PKGS)

    def test_full_mode_slot_adds_the_same_set(self):
        with open(os.path.join(REPO, "full", "install-full.sh")) as f:
            full = re.search(r'^OMK_FULL_PKGS="([^"]+)"', f.read(), re.M).group(1).split()
        for p in self.installer_set():
            self.assertIn(p, full)

    def test_upstream_base_names_wireplumber_and_pamixer(self):
        up = upstream_dir()
        if not up:
            self.skipTest("upstream submodule not checked out")
        with open(os.path.join(up, "install", "omarchy-base.packages")) as f:
            base = {l.split("#", 1)[0].strip() for l in f}
        for p in ("wireplumber", "pamixer", "bluez", "bluez-utils"):
            self.assertIn(p, base)


class UpstreamPanels(unittest.TestCase):
    """What upstream's panels at the pin read, so a pin bump that changes it shows up here."""

    def setUp(self):
        self.up = upstream_dir()
        if not self.up:
            self.skipTest("upstream submodule not checked out")

    def read(self, rel):
        with open(os.path.join(self.up, rel)) as f:
            return f.read()

    def test_bluetooth_panel_shows_battery_and_moves_sound_to_the_headset(self):
        panel = self.read("shell/plugins/panels/bluetooth/Panel.qml")
        self.assertIn("dev.batteryAvailable", panel)
        self.assertIn("Math.round(dev.battery * 100)", panel)
        self.assertIn("scheduleAudioOutputSwitch(found)", panel)
        self.assertIn('"omarchy-audio-output-set-default"', panel)
        model = self.read("shell/plugins/panels/bluetooth/Model.js")
        self.assertIn("batteryAvailable: !!d.batteryAvailable", model)

    def test_output_switch_needs_wpctl_and_pactl(self):
        sw = self.read("bin/omarchy-audio-output-set-default")
        self.assertIn("wpctl set-default", sw)       # wireplumber
        self.assertIn("pactl set-default-sink", sw)  # libpulse, talking to pipewire-pulse
        self.assertIn("pactl move-sink-input", sw)

    def test_audio_panel_is_upstreams_bar_widget(self):
        m = json.loads(self.read("shell/plugins/panels/audio/manifest.json"))
        self.assertEqual(m["id"], "omarchy.audio")
        self.assertIn("bar-widget", m["kinds"])
        right = [e["id"] for e in json.loads(self.read("config/omarchy/shell.json"))["bar"]["layout"]["right"]]
        # upstream's own order: Bluetooth, then audio, then the network
        self.assertLess(right.index("omarchy.bluetooth"), right.index("omarchy.audio"))
        self.assertLess(right.index("omarchy.audio"), right.index("omarchy.network"))


class Bar(unittest.TestCase):
    CFG = os.path.join(REPO, "rootfs", "config", "omarchy")

    def run_profile(self, services):
        d = tempfile.mkdtemp(prefix="omk-audio-bar-")
        self.addCleanup(shutil.rmtree, d, True)
        home = os.path.join(d, "home")
        os.makedirs(os.path.join(home, ".config", "omarchy"))
        cf = os.path.join(d, "session.conf")
        open(cf, "w").close()
        env = {"HOME": home, "PATH": "/usr/bin:/bin", "TMPDIR": d, "OMK_STATE_CONF": cf,
               "OMK_SHELL_PROFILE_SRC": self.CFG, "OMARCHY_PATH": os.path.join(d, "op"),
               "OMK_SKEL": os.path.join(d, "skel"), "OMK_BAR_SERVICES": services}
        p = subprocess.run(["bash", os.path.join(REPO, "rootfs", "bin", "omarkable-shell-profile"), "--quiet"],
                           capture_output=True, text=True, env=env, timeout=60)
        self.assertEqual(p.returncode, 0, p.stderr)
        with open(os.path.join(home, ".config", "omarchy", "shell.json")) as f:
            return [e["id"] for e in json.load(f)["bar"]["layout"]["right"]]

    def test_audio_panel_beside_bluetooth_with_pipewire(self):
        right = self.run_profile("upower,iwd,bluez,pipewire")
        self.assertIn("omarchy.audio", right)
        self.assertEqual(right.index("omarchy.audio"), right.index("omarchy.bluetooth") + 1)
        self.assertLess(right.index("omarchy.audio"), right.index("omarkable.wifi"))

    def test_no_audio_panel_without_pipewire(self):
        for services in ("upower,iwd,bluez", ""):
            self.assertNotIn("omarchy.audio", self.run_profile(services))

    def test_profile_detects_pipewires_bluetooth_plugin(self):
        with open(os.path.join(REPO, "rootfs", "bin", "omarkable-shell-profile")) as f:
            src = f.read()
        self.assertRegex(src, r"/usr/lib/spa-0\.2/bluez5.*have\+=\(pipewire\)")
        with open(os.path.join(self.CFG, "shell-fallbacks.json")) as f:
            fb = json.load(f)
        self.assertEqual(fb["omarchy.audio"], {"needs": "pipewire"})


if __name__ == "__main__":
    unittest.main()

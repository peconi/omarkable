#!/usr/bin/python3
"""test_barpanels.py: off-device checks of apps/barpanels (what upstream Omarchy's bar panels read in
full mode).

  python3 apps/barpanels/tests/test_barpanels.py      -> "OK"

- omarkable-powerprofiles: power-profiles-daemon's names for session.conf's OMK_POWER_PROFILE, the
  three profiles, the command a D-Bus set runs (omarkable-display as the session user), the D-Bus
  interface (both of power-profiles-daemon's names, the properties Quickshell reads);
- omarkable-iwd-netconfig: iwd's own addresses off exactly while NetworkManager is enabled, on
  otherwise, in every shape of main.conf, and a second run changes nothing;
- install.sh into a scratch root: every file in place with the session user's name, the power
  profiles service enabled, NetworkManager only with OMK_BARPANELS_NM=1 (off by default), a rerun
  changes nothing, OMK_BARPANELS_NM=0 takes NetworkManager's files away, no polkit means
  auth-polkit=false; in a booted root (a fake systemctl) NetworkManager stops before iwd restarts,
  and iwd restarts only when its address setting changes;
- NetworkManager's configuration: iwd as the backend, the USB cable's network never touched;
- the battery panel through upstream's omarchy-battery-status (needs the submodule): the gauge's real
  size and time left (bin/upower), and no time that is no estimate (bin/omarchy-battery-status): at
  98 % or more on a charger it reads Fully charged with the rate as a dash and the state fully-charged,
  under 0.5 W or over 24 hours no time, real estimates unchanged, the one-line status the same way; a
  real charge limit's holding state passes through;
- the battery panel's header and rows (upstream's Model.js in node, needs node): at 98 % on the charger
  with no charge limit they read Omarchy's full state through bar/PowerFull.js, not THRESHOLD and
  Holding; upstream's Panel.qml at the pin still binds them as PowerFull.js repeats; TouchBar.qml uses it.
"""
import importlib.machinery
import importlib.util
import json
import os
import pwd
import shutil
import subprocess
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET

HERE = os.path.dirname(os.path.abspath(__file__))
APP = os.path.dirname(HERE)
sys.dont_write_bytecode = True
loader = importlib.machinery.SourceFileLoader("omkppd", os.path.join(APP, "bin", "omarkable-powerprofiles"))
spec = importlib.util.spec_from_loader("omkppd", loader)
assert spec is not None
P = importlib.util.module_from_spec(spec)
loader.exec_module(P)


def scratch(test):
    d = tempfile.mkdtemp(prefix="omk-barpanels-test-")
    test.addCleanup(shutil.rmtree, d, True)
    return d


class PowerProfiles(unittest.TestCase):
    def conf(self, text):
        d = scratch(self)
        p = os.path.join(d, "session.conf")
        with open(p, "w") as f:
            f.write(text)
        return p

    def test_session_conf_to_ppd_names(self):
        for text, want in (("OMK_POWER_PROFILE=saver\n", "power-saver"), ("OMK_POWER_PROFILE='performance'\n", "performance"),
                           ('OMK_POWER_PROFILE="balanced"\n', "balanced"), ("", "balanced"), ("OMK_POWER_PROFILE=turbo\n", "balanced"),
                           ("OMK_POWER_PROFILE=saver\nOMK_POWER_PROFILE=performance\n", "performance"),
                           ("OMK_SCALE=1.75\n  OMK_POWER_PROFILE=saver\n", "power-saver")):
            self.assertEqual(P.read_profile(self.conf(text)), want, text)
        self.assertEqual(P.read_profile("/nonexistent/session.conf"), "balanced")

    def test_three_profiles_in_ppd_order(self):
        self.assertEqual([p["Profile"] for p in P.profiles()], ["power-saver", "balanced", "performance"])
        for p in P.profiles():
            self.assertEqual(p["Driver"], "omarkable")

    def test_a_dbus_set_runs_omarkable_display_as_the_session_user(self):
        me = pwd.getpwuid(os.getuid())
        cmd = P.set_command("power-saver", me.pw_name)
        self.assertEqual(cmd, ["runuser", "-u", me.pw_name, "--", "env", "XDG_RUNTIME_DIR=/run/user/%d" % me.pw_uid,
                               "omarkable-display", "profile", "saver"])
        self.assertEqual(P.set_command("performance", me.pw_name)[-1], "performance")
        self.assertIsNone(P.set_command("turbo", me.pw_name))
        self.assertIsNone(P.set_command("balanced", "no-such-user-omk"))

    def test_interface_has_what_quickshell_and_upstream_read(self):
        self.assertEqual([n for n, _p in P.NAMES], ["org.freedesktop.UPower.PowerProfiles", "net.hadess.PowerProfiles"])
        self.assertEqual(dict(P.NAMES)["net.hadess.PowerProfiles"], "/net/hadess/PowerProfiles")  # upstream's busctl read
        node = ET.fromstring(P.XML % "net.hadess.PowerProfiles")
        props = {p.get("name"): (p.get("type"), p.get("access")) for p in node.iter("property")}
        self.assertEqual(props["ActiveProfile"], ("s", "readwrite"))
        self.assertEqual(props["Profiles"], ("aa{sv}", "read"))
        for name in ("PerformanceDegraded", "ActiveProfileHolds", "Version"):
            self.assertIn(name, props)
        self.assertEqual({m.get("name") for m in node.iter("method")}, {"HoldProfile", "ReleaseProfile"})

    def test_get_prints_the_profile(self):
        c = self.conf("OMK_POWER_PROFILE=saver\n")
        out = subprocess.run([sys.executable, os.path.join(APP, "bin", "omarkable-powerprofiles"), "--get"],
                             capture_output=True, text=True, env=dict(os.environ, OMK_STATE_CONF=c), timeout=30)
        self.assertEqual(out.stdout, "power-saver\n", out.stderr)


class IwdNetconfig(unittest.TestCase):
    def run_it(self, text, nm_enabled):
        d = scratch(self)
        b = os.path.join(d, "bin")
        os.makedirs(b)
        with open(os.path.join(b, "systemctl"), "w") as f:
            f.write("#!/bin/sh\nexit %d\n" % (0 if nm_enabled else 1))
        os.chmod(os.path.join(b, "systemctl"), 0o755)
        conf = os.path.join(d, "main.conf")
        if text is not None:
            with open(conf, "w") as f:
                f.write(text)
        env = {"PATH": "%s:/usr/bin:/bin" % b, "OMK_IWD_CONF": conf}
        script = os.path.join(APP, "bin", "omarkable-iwd-netconfig")
        p = subprocess.run(["bash", script], capture_output=True, text=True, env=env, timeout=30)
        self.assertEqual(p.returncode, 0, p.stderr)
        with open(conf) as f:
            first = f.read()
        p2 = subprocess.run(["bash", script], capture_output=True, text=True, env=env, timeout=30)
        with open(conf) as f:
            self.assertEqual(f.read(), first)       # a second run changes nothing
        self.assertEqual(p2.stdout, "")
        return first

    OVERLAY = ("[General]\nEnableNetworkConfiguration=true\n\n[Network]\nNameResolvingService=systemd\n\n"
               "[DriverQuirks]\nDefaultInterface=*\n")

    def test_networkmanager_enabled_turns_iwds_addresses_off(self):
        got = self.run_it(self.OVERLAY, True)
        self.assertEqual(got, self.OVERLAY.replace("EnableNetworkConfiguration=true", "EnableNetworkConfiguration=false"))

    def test_without_networkmanager_iwd_does_addresses(self):
        got = self.run_it(self.OVERLAY.replace("=true", "=false"), False)
        self.assertEqual(got, self.OVERLAY)

    def test_missing_key_or_section_or_file(self):
        self.assertEqual(self.run_it("[General]\n\n[Network]\nX=1\n", True),
                         "[General]\nEnableNetworkConfiguration=false\n\n[Network]\nX=1\n")
        self.assertEqual(self.run_it("[Network]\nX=1\n", False), "[Network]\nX=1\n\n[General]\nEnableNetworkConfiguration=true\n")
        self.assertEqual(self.run_it(None, True), "[General]\nEnableNetworkConfiguration=false\n")

    def test_iwd_runs_it_before_each_start(self):
        with open(os.path.join(APP, "config", "iwd-omarkable.conf")) as f:
            drop = f.read()
        self.assertIn("ExecStartPre=-/usr/local/lib/omarkable/barpanels/omarkable-iwd-netconfig", drop)


class Install(unittest.TestCase):
    def install(self, root, **env):
        e = {"PATH": "/usr/bin:/bin", "OMK_ROOT": root, "OMK_USER": "tabletuser", "TMPDIR": root}
        e.update(env)
        p = subprocess.run(["bash", os.path.join(APP, "install.sh")], capture_output=True, text=True, env=e, timeout=60)
        self.assertEqual(p.returncode, 0, p.stderr)
        return p.stderr

    def read(self, root, rel):
        with open(os.path.join(root, rel.lstrip("/"))) as f:
            return f.read()

    def test_default_leaves_networkmanager_out(self):
        r = scratch(self)
        os.makedirs(os.path.join(r, "usr/share/polkit-1"))
        self.install(r)
        self.assertFalse(os.path.exists(os.path.join(r, "etc/NetworkManager/conf.d/50-omarkable.conf")))
        self.assertEqual(os.listdir(os.path.join(r, "etc/systemd/system/multi-user.target.wants")), ["omarkable-powerprofiles.service"])
        self.assertTrue(os.path.isfile(os.path.join(r, "etc/systemd/system/iwd.service.d/omarkable-netconfig.conf")))

    def booted(self, root, nm_active, iwd_conf, **env):
        """install.sh's booted steps against a fake systemctl; returns the systemctl calls in order."""
        b = os.path.join(root, "fakebin")
        os.makedirs(b)
        calls = os.path.join(root, "calls")
        with open(os.path.join(b, "systemctl"), "w") as f:
            f.write('#!/bin/sh\necho "$*" >> "%s"\n' % calls
                    + 'case "$*" in\n'
                    + '  "is-active --quiet NetworkManager.service") [ -f "%s/nm-active" ] ;;\n' % root
                    + '  "is-enabled --quiet NetworkManager.service") [ -L "%s/etc/systemd/system/multi-user.target.wants/NetworkManager.service" ] ;;\n' % root
                    + '  "stop NetworkManager.service") rm -f "%s/nm-active" ;;\n' % root
                    + '  "start NetworkManager.service") : > "%s/nm-active" ;;\n' % root
                    + '  *) exit 0 ;;\nesac\n')
        os.chmod(os.path.join(b, "systemctl"), 0o755)
        if nm_active:
            open(os.path.join(root, "nm-active"), "w").close()
        os.makedirs(os.path.join(root, "etc/iwd"), exist_ok=True)
        with open(os.path.join(root, "etc/iwd/main.conf"), "w") as f:
            f.write("[General]\nEnableNetworkConfiguration=%s\n" % iwd_conf)
        self.install(root, PATH=b + ":/usr/bin:/bin", OMK_BARPANELS_TEST_BOOTED="1", **env)
        with open(calls) as f:
            return [ln.strip() for ln in f]

    def test_booted_networkmanager_stops_before_iwd_restarts(self):
        # NetworkManager ran (iwd's addresses off); the default takes it out: it must stop before iwd goes away
        r = scratch(self)
        c = self.booted(r, True, "false")
        self.assertIn("stop NetworkManager.service", c)
        self.assertIn("try-restart iwd.service", c)
        self.assertLess(c.index("stop NetworkManager.service"), c.index("try-restart iwd.service"), c)
        self.assertNotIn("start NetworkManager.service", c)

    def test_booted_rerun_keeps_wifi_up(self):
        # nothing to change: neither iwd nor NetworkManager is touched, the power profiles still restart
        r = scratch(self)
        c = self.booted(r, False, "true")
        self.assertFalse([x for x in c if "iwd" in x or x.startswith(("stop ", "start ")) and "NetworkManager" in x], c)
        self.assertIn("restart omarkable-powerprofiles.service", c)
        r2 = scratch(self)
        os.makedirs(os.path.join(r2, "etc/systemd/system/multi-user.target.wants"))
        os.symlink("/etc/systemd/system/NetworkManager.service", os.path.join(r2, "etc/systemd/system/multi-user.target.wants/NetworkManager.service"))
        c = self.booted(r2, True, "false", OMK_BARPANELS_NM="1")
        self.assertFalse([x for x in c if "iwd" in x or x.startswith(("stop ", "start ")) and "NetworkManager" in x], c)

    def test_files_in_place_and_a_rerun_changes_nothing(self):
        r = scratch(self)
        os.makedirs(os.path.join(r, "usr/share/polkit-1"))
        self.install(r, OMK_BARPANELS_NM="1")
        lib = "usr/local/lib/omarkable/barpanels/"
        for rel in (lib + "omarkable-powerprofiles", lib + "omarkable-iwd-netconfig"):
            self.assertTrue(os.access(os.path.join(r, rel), os.X_OK), rel)
        self.assertIn("Environment=OMK_USER=tabletuser", self.read(r, "etc/systemd/system/omarkable-powerprofiles.service"))
        self.assertIn('subject.user === "tabletuser"', self.read(r, "etc/polkit-1/rules.d/50-omarkable-networkmanager.rules"))
        self.assertIn("wifi.backend=iwd", self.read(r, "etc/NetworkManager/conf.d/50-omarkable.conf"))
        self.assertTrue(os.path.isfile(os.path.join(r, "etc/dbus-1/system.d/omarkable-powerprofiles.conf")))
        self.assertTrue(os.path.isfile(os.path.join(r, "etc/systemd/system/iwd.service.d/omarkable-netconfig.conf")))
        wants = os.path.join(r, "etc/systemd/system/multi-user.target.wants")
        self.assertEqual(sorted(os.listdir(wants)), ["NetworkManager.service", "omarkable-powerprofiles.service"])
        self.assertFalse(os.path.exists(os.path.join(r, "etc/NetworkManager/conf.d/51-omarkable-no-polkit.conf")))
        again = self.install(r, OMK_BARPANELS_NM="1")
        self.assertNotIn(": install ", again)       # nothing copied the second time
        dry = self.install(r, OMK_DRY_RUN="1", OMK_BARPANELS_NM="1")
        self.assertNotIn("would install", dry)

    def test_without_polkit_networkmanager_allows_the_session_user(self):
        r = scratch(self)
        self.install(r, OMK_BARPANELS_NM="1")
        self.assertIn("auth-polkit=false", self.read(r, "etc/NetworkManager/conf.d/51-omarkable-no-polkit.conf"))
        self.assertFalse(os.path.exists(os.path.join(r, "etc/polkit-1/rules.d/50-omarkable-networkmanager.rules")))

    def test_without_networkmanager(self):
        r = scratch(self)
        os.makedirs(os.path.join(r, "usr/share/polkit-1"))
        self.install(r, OMK_BARPANELS_NM="1")
        self.install(r, OMK_BARPANELS_NM="0")
        for rel in ("etc/NetworkManager/conf.d/50-omarkable.conf", "etc/polkit-1/rules.d/50-omarkable-networkmanager.rules"):
            self.assertFalse(os.path.exists(os.path.join(r, rel)), rel)
        # iwd's switch stays: it turns iwd's own addresses back on once NetworkManager is off
        self.assertTrue(os.path.isfile(os.path.join(r, "etc/systemd/system/iwd.service.d/omarkable-netconfig.conf")))

    def test_dry_run_writes_nothing(self):
        r = scratch(self)
        out = self.install(r, OMK_DRY_RUN="1", OMK_BARPANELS_NM="1")
        self.assertIn("would install /etc/NetworkManager/conf.d/50-omarkable.conf", out)
        self.assertEqual([n for n in os.listdir(r) if not n.startswith("omk-barpanels.")], [])


class Configs(unittest.TestCase):
    def test_networkmanager_leaves_the_usb_network_alone(self):
        with open(os.path.join(APP, "config", "NetworkManager-omarkable.conf")) as f:
            conf = f.read()
        self.assertIn("unmanaged-devices=interface-name:usb0;interface-name:usb1", conf)
        self.assertIn("dns=systemd-resolved", conf)
        self.assertIn("iwd-config-path=auto", conf)

    def test_unit_and_policy(self):
        with open(os.path.join(APP, "config", "omarkable-powerprofiles.service")) as f:
            unit = f.read()
        for line in ("Type=dbus", "BusName=org.freedesktop.UPower.PowerProfiles", "Restart=always",
                     "ExecStart=/usr/local/lib/omarkable/barpanels/omarkable-powerprofiles", "Conflicts=power-profiles-daemon.service"):
            self.assertIn(line, unit)
        pol = ET.parse(os.path.join(APP, "config", "omarkable-powerprofiles.conf")).getroot()
        owns = {a.get("own") for a in pol.iter("allow") if a.get("own")}
        self.assertEqual(owns, {n for n, _p in P.NAMES})

    def test_packages_are_the_two_services(self):
        with open(os.path.join(APP, "packages.txt")) as f:
            pk = [ln.split("#")[0].strip() for ln in f if ln.split("#")[0].strip()]
        self.assertEqual(pk, ["upower", "networkmanager"])


# --- the Wi-Fi panel's root helper (rootfs/bin/omarkable-settings-root wifi ...) against fake_iwd ---
REPO = os.path.dirname(os.path.dirname(APP))
sys.path.insert(0, HERE)
import fake_iwd  # noqa: E402

_rl = importlib.machinery.SourceFileLoader("omksettingsroot", os.path.join(REPO, "rootfs", "bin", "omarkable-settings-root"))
_rs = importlib.util.spec_from_loader("omksettingsroot", _rl)
assert _rs is not None
R = importlib.util.module_from_spec(_rs)
_rl.exec_module(R)


class WifiHelper(unittest.TestCase):
    """What the bar's Wi-Fi panel (and Settings > Network) asks iwd through the root helper."""

    def setUp(self):
        self.store = scratch(self)
        self.fake = fake_iwd.FakeIwd(self.store)

    def save(self, name, text, kind="psk"):
        p = os.path.join(self.store, "%s.%s" % (fake_iwd.file_name(name), kind))
        with open(p, "w") as f:
            f.write(text)
        os.chmod(p, 0o600)
        return p

    def helper(self, *args, stdin=""):
        import contextlib
        import io
        import json
        from unittest import mock
        out, err = io.StringIO(), io.StringIO()
        code = 0
        with mock.patch.object(R, "Bus", lambda: fake_iwd.FakeBus(self.fake)), \
                mock.patch.object(R, "IWD_DIR", self.store, create=True), \
                mock.patch.object(R.time, "sleep", lambda _s: None), \
                mock.patch.object(sys, "stdin", io.StringIO(stdin)), \
                contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            try:
                R.wifi(list(args))
            except SystemExit as e:
                code = e.code if isinstance(e.code, int) else 1
        o = out.getvalue().strip()
        return code, (json.loads(o) if o else None), err.getvalue()

    def methods(self):
        return [m for _p, _i, m, _a in self.fake.calls]

    def test_list_no_scan_answers_at_once(self):
        code, nets, err = self.helper("list", "--no-scan")
        self.assertEqual(code, 0, err)
        self.assertEqual([n["ssid"] for n in nets], ["omk-sim-home", "omk-sim-cafe", "omk-sim-neighbour", "omk-sim-office"])
        self.assertNotIn("Scan", self.methods())
        self.assertEqual(nets[1]["security"], "open")
        self.assertFalse(nets[1]["secured"])
        code, _nets, _err = self.helper("list")
        self.assertIn("Scan", self.methods())     # the plain list still scans first (Settings > Network)

    def test_status_has_the_signal_security_and_address(self):
        self.save("omk-sim-home", "[Security]\nPassphrase=correct horse battery\n")
        self.fake.connected = "omk-sim-home"
        code, st, err = self.helper("status")
        self.assertEqual(code, 0, err)
        self.assertEqual((st["enabled"], st["state"], st["ssid"], st["security"], st["iface"]),
                         (True, "connected", "omk-sim-home", "psk", "wlan0"))
        self.assertEqual(st["rssi"], -45)
        self.assertEqual(st["strength"], 100)
        for k in ("ip", "gateway"):
            self.assertIn(k, st)

    def test_join_with_a_password_saves_it_for_iwd(self):
        code, res, err = self.helper("connect", "omk-sim-home", stdin="correct horse battery\n")
        self.assertEqual((code, res), (0, {"connected": True, "ip": ""}), err)
        p = os.path.join(self.store, "omk-sim-home.psk")
        with open(p) as f:
            self.assertEqual(f.read(), "[Security]\nPassphrase=correct horse battery\n")
        self.assertEqual(os.stat(p).st_mode & 0o777, 0o600)
        self.assertEqual(self.fake.connected, "omk-sim-home")

    def test_a_wrong_password_is_not_kept(self):
        code, _res, err = self.helper("connect", "omk-sim-home", stdin="wrong password\n")
        self.assertEqual(code, 5, err)
        self.assertIn("wrong password?", err)
        self.assertEqual(os.listdir(self.store), [])
        self.assertIsNone(self.fake.connected)

    def test_a_wrong_password_puts_the_saved_one_back(self):
        # someone retypes the saved network's password wrongly: the one that works stays
        p = self.save("omk-sim-home", "[Security]\nPassphrase=correct horse battery\n\n[Settings]\nAutoConnect=true\n")
        with open(p, "rb") as f:
            before = f.read()
        code, _res, err = self.helper("connect", "omk-sim-home", stdin="wrong password\n")
        self.assertEqual(code, 5, err)
        with open(p, "rb") as f:
            self.assertEqual(f.read(), before)
        code, res, err = self.helper("connect", "omk-sim-home")   # and it still connects without one
        self.assertEqual(code, 0, err)

    def test_open_network_and_saved_network_need_no_password(self):
        code, _res, err = self.helper("connect", "omk-sim-cafe")
        self.assertEqual(code, 0, err)
        self.assertTrue(os.path.exists(os.path.join(self.store, "omk-sim-cafe.open")))
        self.save("omk-sim-neighbour", "[Security]\nPassphrase=not yours either\n")
        code, _res, err = self.helper("connect", "omk-sim-neighbour")
        self.assertEqual((code, self.fake.connected), (0, "omk-sim-neighbour"), err)

    def test_a_new_secured_network_asks_for_a_password(self):
        code, _res, err = self.helper("connect", "omk-sim-home")
        self.assertEqual(code, 4, err)
        self.assertIn("needs a password", err)
        code, _res, err = self.helper("connect", "omk-sim-office")
        self.assertEqual(code, 3, err)
        self.assertIn("enterprise", err)
        code, _res, err = self.helper("connect", "omk-sim-faraway")
        self.assertEqual(code, 3, err)
        self.assertIn("not in range", err)

    def test_forget(self):
        self.save("omk-sim-home", "[Security]\nPassphrase=correct horse battery\n")
        self.fake.connected = "omk-sim-home"
        code, _res, err = self.helper("forget", "omk-sim-home")
        self.assertEqual(code, 0, err)
        self.assertEqual(os.listdir(self.store), [])
        self.assertIsNone(self.fake.connected)       # iwd leaves a network it forgets
        code, _res, err = self.helper("forget", "omk-sim-home")
        self.assertEqual(code, 3, err)
        self.assertIn("not a saved network", err)

    def test_known_lists_saved_networks_out_of_range_too(self):
        self.save("omk-sim-home", "[Security]\nPassphrase=correct horse battery\n")
        self.save("omk-sim-old caf\u00e9", "", kind="open")              # a name iwd stores in hex
        self.assertTrue(os.path.exists(os.path.join(self.store, "=" + "omk-sim-old caf\u00e9".encode().hex() + ".open")))
        code, known, err = self.helper("known")
        self.assertEqual(code, 0, err)
        got = {k["ssid"]: k["in_range"] for k in known}
        self.assertEqual(got, {"omk-sim-home": True, "omk-sim-old caf\u00e9": False})
        code, _res, err = self.helper("forget", "omk-sim-old caf\u00e9")
        self.assertEqual(code, 0, err)
        self.assertEqual(sorted(os.listdir(self.store)), ["omk-sim-home.psk"])

    def test_off_and_on(self):
        self.fake.connected = "omk-sim-cafe"
        self.assertEqual(self.helper("off")[0], 0)
        code, st, err = self.helper("status")
        self.assertEqual((st["enabled"], st["state"], st["ssid"]), (False, "off", ""), err)
        self.assertEqual(self.helper("list", "--no-scan")[1], [])
        self.assertEqual(self.helper("disconnect")[0], 0)            # nothing to leave: no error
        code, _res, err = self.helper("connect", "omk-sim-cafe")
        self.assertEqual(code, 3, err)
        self.assertIn("Wi-Fi is off", err)
        self.assertEqual(self.helper("on")[0], 0)
        self.assertTrue(self.helper("status")[1]["enabled"])

    def test_disconnect_and_usage(self):
        self.fake.connected = "omk-sim-cafe"
        self.assertEqual(self.helper("disconnect")[0], 0)
        self.assertIsNone(self.fake.connected)
        for bad in (["list", "--scan-twice"], ["forget"], ["status", "x"], ["connect"]):
            self.assertEqual(self.helper(*bad)[0], 2, bad)
        self.assertEqual(self.helper("connect", "x" * 33)[0], 2)
        self.assertEqual(self.helper("connect", "omk-sim-home", stdin="short\n")[0], 2)


# --- the battery panel's size and time left (bin/upower, bin/omarchy-battery-status) ---
def upstream_bin(name):
    """upstream Omarchy's script at the pin: this checkout's submodule, else the main checkout's."""
    rel = os.path.join("upstream", "omarchy", "bin", name)
    cands = [os.path.join(REPO, rel)]
    try:
        common = subprocess.run(["git", "-C", REPO, "rev-parse", "--path-format=absolute", "--git-common-dir"],
                                capture_output=True, text=True, timeout=10).stdout.strip()
        if common:
            cands.append(os.path.join(os.path.dirname(common), rel))
    except (OSError, subprocess.SubprocessError):
        pass
    return next((c for c in cands if os.path.isfile(c)), None)


# `upower -i` for the Paper Pro's fuel gauge as UPower 1.91.6 reports it (charge units times the
# 6 V voltage_min_design): learned charge_full 5.685 Ah (1S-equivalent), design 5.23 Ah, at 80 %,
# drawing 0.15 A from the pack at 8 V.
GAUGE = """  native-path:          max1726x_battery
  power supply:         yes
  updated:              Fri 25 Dec 2026 07:00:00 PM EST (5 seconds ago)
  has history:          yes
  has statistics:       yes
  battery
    present:             yes
    rechargeable:        yes
    state:               discharging
    warning-level:       none
    energy:              27.288 Wh
    energy-empty:        0 Wh
    energy-full:         34.11 Wh
    energy-full-design:  31.38 Wh
    voltage-min-design:  6 V
    energy-rate:         0.9 W
    voltage:             8 V
    charge-cycles:       N/A
    time to empty:       30.3 hours
    percentage:          80%
    capacity:            100%
    technology:          lithium-ion
    icon-name:          'battery-good-symbolic'
"""
OTHER = GAUGE.replace("max1726x_battery", "some_other_battery")


class BatterySize(unittest.TestCase):
    def fake_upower(self, d, rc=0):
        b = os.path.join(d, "real")
        os.makedirs(b, exist_ok=True)
        with open(os.path.join(d, "gauge.txt"), "w") as f:
            f.write(GAUGE)
        with open(os.path.join(d, "other.txt"), "w") as f:
            f.write(OTHER)
        p = os.path.join(b, "upower")
        with open(p, "w") as f:
            f.write('#!/bin/sh\n[ %d = 0 ] || { echo "upower: failed" >&2; exit %d; }\n' % (rc, rc)
                    + 'case "$1 $2" in\n'
                    + '  "-e ") printf "%s\\n" /org/freedesktop/UPower/devices/battery_max1726x_battery /org/freedesktop/UPower/devices/DisplayDevice ;;\n'
                    + '  "-i /org/freedesktop/UPower/devices/battery_max1726x_battery") cat "%s/gauge.txt" ;;\n' % d
                    + '  "-i /org/freedesktop/UPower/devices/other") cat "%s/other.txt" ;;\n' % d
                    + '  *) exit 1 ;;\nesac\n')
        os.chmod(p, 0o755)
        return p

    def fix(self, *args, rc=0):
        d = scratch(self)
        real = self.fake_upower(d, rc)
        p = subprocess.run(["bash", os.path.join(APP, "bin", "upower"), *args], capture_output=True, text=True,
                           env={"PATH": "/usr/bin:/bin", "OMK_UPOWER_REAL": real}, timeout=30)
        return p

    def line(self, out, key):
        for ln in out.splitlines():
            if ln.strip().startswith(key + ":"):
                return ln.split(":", 1)[1].strip()
        return None

    def test_gauge_energy_adds_up(self):
        p = self.fix("-i", "/org/freedesktop/UPower/devices/battery_max1726x_battery")
        self.assertEqual(p.returncode, 0, p.stderr)
        o = p.stdout
        self.assertEqual(self.line(o, "energy-full"), "21.603 Wh")          # 5.685 Ah x 3.8 V
        self.assertEqual(self.line(o, "energy"), "17.2824 Wh")
        self.assertEqual(self.line(o, "energy-full-design"), "19.874 Wh")
        self.assertEqual(self.line(o, "energy-empty"), "0 Wh")
        self.assertEqual(self.line(o, "energy-rate"), "1.2 W")              # 0.15 A x 8 V, not x 6 V
        self.assertEqual(self.line(o, "time to empty"), "14.4 hours")       # 17.28 Wh / 1.2 W
        for key in ("voltage", "voltage-min-design", "percentage", "capacity", "state", "native-path", "icon-name"):
            self.assertEqual(self.line(o, key), self.line(GAUGE, key), key)
        self.assertEqual(len(o.splitlines()), len(GAUGE.splitlines()))
        self.assertIn("    energy-full:         21.603 Wh", o)              # upower's own layout kept

    def test_other_devices_and_commands_pass_through(self):
        p = self.fix("-i", "/org/freedesktop/UPower/devices/other")
        self.assertEqual(p.stdout, OTHER)
        p = self.fix("-e")
        self.assertEqual(p.stdout.split(), ["/org/freedesktop/UPower/devices/battery_max1726x_battery",
                                            "/org/freedesktop/UPower/devices/DisplayDevice"])
        p = self.fix("-e", rc=3)
        self.assertEqual((p.returncode, p.stdout, p.stderr.strip()), (3, "", "upower: failed"))

    def panel(self, wrapped):
        """upstream's omarchy-battery-status --shell, as the battery panel runs it, on that gauge."""
        script = upstream_bin("omarchy-battery-status")
        if not script:
            self.skipTest("upstream submodule not checked out")
        d = scratch(self)
        real = self.fake_upower(d)
        fb = os.path.join(d, "bin")
        os.makedirs(fb)
        os.symlink(real, os.path.join(fb, "upower"))
        with open(os.path.join(fb, "omarchy-i18n"), "w") as f:
            f.write('#!/bin/sh\nshift\necho "$*"\n')
        os.chmod(os.path.join(fb, "omarchy-i18n"), 0o755)
        ps = os.path.join(d, "ps", "max1726x_battery")
        os.makedirs(ps)
        with open(os.path.join(ps, "power_now"), "w") as f:
            f.write("-1200000\n")
        fixdir = os.path.join(d, "fix")
        os.makedirs(fixdir)
        with open(os.path.join(fixdir, "upower"), "w") as f:   # the shipped shebang is the root's /usr/bin/bash
            f.write('#!/bin/sh\nexec bash "%s" "$@"\n' % os.path.join(APP, "bin", "upower"))
        os.chmod(os.path.join(fixdir, "upower"), 0o755)
        env = {"PATH": fb + ":/usr/bin:/bin", "HOME": d, "OMARCHY_POWER_SUPPLY_PATH": os.path.join(d, "ps"),
               "OMK_UPOWER_REAL": real, "OMK_UPOWER_FIX_DIR": fixdir, "OMK_BATTERY_STATUS_REAL": script}
        cmd = ["bash", os.path.join(APP, "bin", "omarchy-battery-status"), "--shell"] if wrapped else ["bash", script, "--shell"]
        p = subprocess.run(cmd, capture_output=True, text=True, env=env, timeout=60)
        self.assertEqual(p.returncode, 0, p.stderr)
        return dict(ln.split("\t", 1) for ln in p.stdout.splitlines() if "\t" in ln)

    def test_battery_panel_shows_the_real_size_and_time(self):
        raw = self.panel(False)
        self.assertEqual((raw["size"], raw["time"]), ("34Wh", "22 44"))    # UPower's numbers as they were
        got = self.panel(True)
        self.assertEqual(got["size"], "21Wh")                               # the 21.6 Wh pack
        self.assertEqual(got["time"], "14 24")                              # 17.28 Wh at 1.2 W
        for k in ("percentage", "rate", "state", "health"):
            self.assertEqual(got.get(k), raw.get(k), k)

    def test_installed_ahead_of_upstreams_script(self):
        with open(os.path.join(APP, "install.sh")) as f:
            inst = f.read()
        self.assertIn('put "$HERE/bin/upower" "$LIB/battery/upower" 0755', inst)
        self.assertIn('BATT=$R/usr/local/bin/omarchy-battery-status', inst)
        with open(os.path.join(APP, "bin", "omarchy-battery-status")) as f:
            w = f.read()
        self.assertIn("/usr/local/lib/omarkable/barpanels/battery", w)
        self.assertIn("/usr/bin/omarchy-battery-status", w)
        r = scratch(self)
        p = subprocess.run(["bash", os.path.join(APP, "install.sh")], capture_output=True, text=True, timeout=60,
                           env={"PATH": "/usr/bin:/bin", "OMK_ROOT": r, "OMK_USER": "tabletuser", "TMPDIR": r})
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertTrue(os.access(os.path.join(r, "usr/local/lib/omarkable/barpanels/battery/upower"), os.X_OK))
        self.assertTrue(os.access(os.path.join(r, "usr/local/bin/omarchy-battery-status"), os.X_OK))


# --- the battery panel's time to full and time left (bin/omarchy-battery-status) ---
# omarchy-i18n with upstream's English battery strings (default/i18n/en/cli.json; checked below).
I18N_EN = {"battery.durationHours": "%1h", "battery.durationHoursMinutes": "%1h %2m",
           "battery.durationMinutes": "%1m", "battery.fullyCharged": "Fully charged",
           "battery.toFull": "%1 to full", "battery.timeLeft": "%1 left", "battery.statusLabel": "Battery %1%"}
I18N_SH = """#!/bin/sh
k=$1; shift
case $k in
  --number) echo "$1" ;;
  battery.durationHours) echo "${1}h" ;;
  battery.durationHoursMinutes) echo "${1}h ${2}m" ;;
  battery.durationMinutes) echo "${1}m" ;;
  battery.fullyCharged) echo "Fully charged" ;;
  battery.toFull) echo "$1 to full" ;;
  battery.timeLeft) echo "$1 left" ;;
  battery.statusLabel) echo "Battery $1%" ;;
  *) echo "$k" ;;
esac
"""


def gauge(state, pct, energy, timeline):
    """`upower -i` for the fuel gauge as UPower reports it (energies in its 6 V units; 34.35 Wh full)."""
    return ("  native-path:          max1726x_battery\n  power supply:         yes\n  battery\n"
            "    present:             yes\n    rechargeable:        yes\n"
            "    state:               %s\n    warning-level:       none\n"
            "    energy:              %s Wh\n    energy-empty:        0 Wh\n"
            "    energy-full:         34.35 Wh\n    energy-full-design:  31.38 Wh\n"
            "    voltage-min-design:  6 V\n    energy-rate:         0.1 W\n    voltage:             8.775 V\n"
            "%s    percentage:          %s%%\n    icon-name:          'battery-full-symbolic'\n"
            % (state, energy, timeline, pct))


class BatteryEstimate(unittest.TestCase):
    """No time to full or time left that is no estimate: a full battery's trickle charge on the charger
    (at 98 % or more it reads Fully charged, as upstream shows a full battery), anything under 0.5 W,
    or a time over 24 hours. Upstream's script showed \"time to full 22h\" beside \"0.1W\" at 100 %."""

    def run_status(self, info, power_uw, charger, *args, wrapped=True, limit=None):
        """The status for that gauge; wrapped=False runs upstream's script with omarkable's upower
        first on its PATH, as this wrapper did before it took the guesses out. limit: a charge limit
        in the gauge's charge_control_end_threshold (the Paper Pro has none), with a Mains supply
        online (upstream counts only Mains for its holding state; the Paper Pro's charger is USB)."""
        script = upstream_bin("omarchy-battery-status")
        if not script:
            self.skipTest("upstream submodule not checked out")
        d = scratch(self)
        with open(os.path.join(d, "gauge.txt"), "w") as f:
            f.write(info)
        real = os.path.join(d, "upower.real")
        with open(real, "w") as f:
            f.write('#!/bin/sh\ncase "$1 $2" in\n'
                    '  "-e ") echo /org/freedesktop/UPower/devices/battery_max1726x_battery ;;\n'
                    '  "-i /org/freedesktop/UPower/devices/battery_max1726x_battery") cat "%s/gauge.txt" ;;\n'
                    '  *) exit 1 ;;\nesac\n' % d)
        os.chmod(real, 0o755)
        fb = os.path.join(d, "bin")
        os.makedirs(fb)
        os.symlink(real, os.path.join(fb, "upower"))
        with open(os.path.join(fb, "omarchy-i18n"), "w") as f:
            f.write(I18N_SH)
        os.chmod(os.path.join(fb, "omarchy-i18n"), 0o755)
        ps = os.path.join(d, "ps")
        supplies = {"max1726x_battery": ("Battery", None), "nfc-marker-battery": ("Wireless", "1"),
                    "max77963-charger": ("USB", "1" if charger else "0")}
        for name, (typ, online) in supplies.items():
            os.makedirs(os.path.join(ps, name))
            with open(os.path.join(ps, name, "type"), "w") as f:
                f.write(typ + "\n")
            if online is not None:
                with open(os.path.join(ps, name, "online"), "w") as f:
                    f.write(online + "\n")
        with open(os.path.join(ps, "max1726x_battery", "power_now"), "w") as f:
            f.write("%d\n" % power_uw)
        if limit is not None:
            with open(os.path.join(ps, "max1726x_battery", "charge_control_end_threshold"), "w") as f:
                f.write("%d\n" % limit)
            os.makedirs(os.path.join(ps, "AC"))
            for name, value in (("type", "Mains"), ("online", "1")):
                with open(os.path.join(ps, "AC", name), "w") as f:
                    f.write(value + "\n")
        fixdir = os.path.join(d, "fix")
        os.makedirs(fixdir)
        with open(os.path.join(fixdir, "upower"), "w") as f:
            f.write('#!/bin/sh\nexec bash "%s" "$@"\n' % os.path.join(APP, "bin", "upower"))
        os.chmod(os.path.join(fixdir, "upower"), 0o755)
        env = {"PATH": (fb if wrapped else fixdir + ":" + fb) + ":/usr/bin:/bin", "HOME": d,
               "OMARCHY_POWER_SUPPLY_PATH": ps, "OMK_UPOWER_REAL": real, "OMK_UPOWER_FIX_DIR": fixdir,
               "OMK_BATTERY_STATUS_REAL": script}
        cmd = ["bash", os.path.join(APP, "bin", "omarchy-battery-status") if wrapped else script, *args]
        p = subprocess.run(cmd, capture_output=True, text=True, env=env, timeout=60)
        self.assertEqual(p.returncode, 0, p.stderr)
        return p.stdout.strip()

    def shell(self, info, power_uw, charger, wrapped=True, limit=None, keep_charger=False):
        out = self.run_status(info, power_uw, charger, "--shell", wrapped=wrapped, limit=limit)
        got = dict(ln.split("\t", 1) for ln in out.splitlines() if "\t" in ln)
        if not keep_charger:
            got.pop("charger", None)      # omarkable's own line (test_shell_names_the_charger_state)
        return got

    def test_shell_names_the_charger_state(self):
        # UPower takes the Marker holder's supply (Wireless, online 1) for line power, so its OnBattery
        # stays false off the charger; the battery panel reads this line instead (bar/PowerFull.js)
        info = gauge("discharging", 98, 33.66, "")
        self.assertEqual(self.shell(info, -2352000, False, keep_charger=True)["charger"], "offline")
        self.assertEqual(self.shell(self.HELD["fully-charged"], 0, True, keep_charger=True)["charger"], "online")
        self.assertNotIn("charger", self.shell(info, -2352000, False, wrapped=False, keep_charger=True))

    # the tablet at 100 % on its charger: trickle-charging at 0.1 W, UPower guessing 50.8 hours
    TRICKLE = gauge("charging", 100, 34.29, "    time to full:        50.8 hours\n")
    # the same a minute later: \"discharging\" at a few hundredths of a watt, UPower guessing 101.6 days
    FLAP = gauge("discharging", 100, 34.29, "    time to empty:       101.6 days\n")

    def test_full_on_the_charger_reads_fully_charged(self):
        raw = self.shell(self.TRICKLE, 100000, True, wrapped=False)
        self.assertEqual((raw["time"], raw["rate"]), ("22h", "0.1W"))      # what the panel showed
        for info, uw in ((self.TRICKLE, 100000), (self.FLAP, -24000),
                         (gauge("charging", 99, 33.9, ""), 3000000)):        # 98 % or more, even at 3 W
            got = self.shell(info, uw, True)
            self.assertEqual((got["time"], got["rate"], got["state"]), ("Fully charged", "-", "fully-charged"), info)
            raw = self.shell(info, uw, True, wrapped=False)
            self.assertEqual({k: v for k, v in got.items() if k not in ("time", "rate", "state")},
                             {k: v for k, v in raw.items() if k not in ("time", "rate", "state")})

    # the tablet at 98 % on its charger, as the gauge leaves it: charging done at 98 % (UPower's
    # fully-charged), or \"not charging\" (pending-charge), or a trickle at 0.1 W
    HELD = {"fully-charged": gauge("fully-charged", 98, 33.66, ""),
            "pending-charge": gauge("pending-charge", 98, 33.66, ""),
            "charging": gauge("charging", 98, 33.66, "    time to full:        6.9 hours\n")}

    def test_held_at_98_reads_fully_charged(self):
        # upstream's panel takes fully-charged or pending-charge under 99 % for a charge limit holding
        # the battery (THRESHOLD, Battery state Holding); with no charge limit the wrapper says
        # fully-charged, which the bar's battery panel follows (bar/PowerFull.js)
        for raw_state, info in self.HELD.items():
            raw = self.shell(info, 100000, True, wrapped=False)
            self.assertEqual((raw["state"], raw["limit_supported"]), (raw_state, "0"), raw_state)
            self.assertNotIn("threshold", raw)
            got = self.shell(info, 100000, True)
            self.assertEqual((got["state"], got["time"], got["rate"]), ("fully-charged", "Fully charged", "-"), raw_state)
            self.assertEqual({k: v for k, v in got.items() if k not in ("time", "rate", "state")},
                             {k: v for k, v in raw.items() if k not in ("time", "rate", "state")})
            self.assertEqual(self.run_status(info, 100000, True), "Battery 98%  ·  Fully charged  ·  21Wh", raw_state)
        # off the charger the same gauge is untouched: discharging, its own time left
        info = gauge("discharging", 98, 33.66, "")
        self.assertEqual(self.shell(info, -1200000, False), self.shell(info, -1200000, False, wrapped=False))
        self.assertEqual(self.shell(info, -1200000, False)["state"], "discharging")

    def test_a_charge_limit_still_holds(self):
        # a battery with a real charge limit (80 %): upstream's holding state and limit pass through
        info = gauge("fully-charged", 80, 27.48, "")
        raw = self.shell(info, 0, True, wrapped=False, limit=80)
        self.assertEqual((raw["state"], raw["threshold"], raw["limit_supported"]), ("holding", "80%", "1"))
        self.assertEqual(self.shell(info, 0, True, limit=80), raw)
        # even at 98 % on the charger: a limit at 98 % holding the battery still reads holding
        raw = self.shell(self.HELD["fully-charged"], 0, True, wrapped=False, limit=98)
        self.assertEqual((raw["state"], raw["threshold"]), ("holding", "98%"))
        self.assertEqual(self.shell(self.HELD["fully-charged"], 0, True, limit=98), raw)

    def test_under_half_a_watt_no_time(self):
        info = gauge("charging", 90, 30.9, "")                              # 2.2 Wh to go at 0.4 W
        self.assertEqual(self.shell(info, 400000, True, wrapped=False)["time"], "5h 28m")
        got = self.shell(info, 400000, True)
        self.assertEqual((got["time"], got["rate"], got["state"]), ("", "0.4W", "charging"))
        # on battery at 99 % idling at 0.3 W, the Marker in its holder (a Wireless supply online): no
        # time, and never Fully charged
        got = self.shell(gauge("discharging", 99, 33.97, ""), -300000, False)
        self.assertEqual((got["time"], got["rate"]), ("", "0.3W"))

    def test_over_a_day_no_time(self):
        info = gauge("discharging", 80, 27.288, "")                         # 17.28 Wh at 0.6 W: 28.8 h
        self.assertEqual(self.shell(info, -600000, False, wrapped=False)["time"], "28h 48m")
        got = self.shell(info, -600000, False)
        self.assertEqual((got["time"], got["rate"]), ("", "0.6W"))
        raw = self.run_status(info, -600000, False, wrapped=False)
        self.assertIn("Battery 80%  ·  28h 48m left  ·  ", raw)
        self.assertEqual(self.run_status(info, -600000, False), raw.replace("  ·  28h 48m left", ""))

    def test_real_estimates_stay(self):
        cases = ((gauge("discharging", 99, 33.97, ""), -1200000, False, "17h 56m"),  # on battery at 99 %
                 (gauge("discharging", 100, 34.29, ""), -1500000, True, "14h 29m"),  # a load bigger than the charger
                 (gauge("charging", 50, 17.2, ""), 4000000, True, "2h 43m"))         # charging at 4 W
        for info, uw, charger, want in cases:
            raw = self.shell(info, uw, charger, wrapped=False)
            got = self.shell(info, uw, charger)
            self.assertEqual(got, raw, info)
            self.assertEqual(got["time"], want, info)

    def test_one_line_status(self):
        self.assertEqual(self.run_status(self.TRICKLE, 100000, True, wrapped=False),
                         "Battery 100%  ·  22h to full  ·  21Wh")
        self.assertEqual(self.run_status(self.TRICKLE, 100000, True), "Battery 100%  ·  Fully charged  ·  21Wh")
        self.assertEqual(self.run_status(self.FLAP, -24000, True), "Battery 100%  ·  Fully charged  ·  21Wh")

    def test_i18n_stand_in_matches_upstream(self):
        script = upstream_bin("omarchy-battery-status")
        if not script:
            self.skipTest("upstream submodule not checked out")
        import json
        with open(os.path.join(os.path.dirname(os.path.dirname(script)), "default", "i18n", "en", "cli.json")) as f:
            cat = json.load(f)
        for k, v in I18N_EN.items():
            self.assertEqual(cat.get(k), v, k)


def upstream_file(rel):
    """A file of upstream Omarchy at the pin (shell/..., default/...), found like upstream_bin."""
    script = upstream_bin("omarchy-battery-status")
    return os.path.join(os.path.dirname(os.path.dirname(script)), rel) if script else None


BAR = os.path.join(REPO, "rootfs", "config", "omarchy", "bar")

# Runs upstream's power panel logic (Model.js at the pin) on a --shell answer and a UPower device,
# the way upstream's Panel.qml computes its header and its two right-hand rows, then the same rows
# as omarkable's TouchBar.qml binds them through bar/PowerFull.js. Prints JSON.
PANEL_JS = r"""
const [model, helper, catalog, raw, devJson] = process.argv.slice(1)
const M = require(model), H = require(helper), cat = require(catalog)
const t = k => cat[k] === undefined ? k : cat[k]
const S = {Charging: 1, Discharging: 2, FullyCharged: 4, PendingCharge: 5}
const d = JSON.parse(devJson); d.state = S[d.state]; d.isPresent = true
const info = M.parseKeyValue(raw)
const discharging = !!d.onBattery
const upIcon = M.batteryIcon(d, discharging, S, true, info.limit_state || "")
const cta = M.chargeThresholdActive(d, discharging, S, true, info.limit_state || "")
const fullyCharged = d.state === S.FullyCharged && !cta
const batteryFull = fullyCharged || (!discharging && M.batteryFraction(d) >= 1)
const reading = r => M.localizeReading(r, (v, n) => n === undefined ? String(v) : Number(v).toFixed(n))
const p = {batteryInfo: info, discharging, chargeThresholdActive: cta, batteryFull, reading,
  batteryFraction: M.batteryFraction(d),
  batteryFlowIdle: batteryFull || cta,
  heroStatusText: cta && info.threshold ? t("power.holdingAt").replace("%1", reading(info.threshold))
    : fullyCharged ? t("power.fullyCharged") : M.modeLabel(d, discharging, S, t, true, info.limit_state || "")}
console.log(JSON.stringify({upstream: {hero: p.heroStatusText.toUpperCase(),
    flow: [cta ? t("power.chargeLimit") : (discharging ? t("power.timeLeft") : t("power.timeToFull")),
           cta ? (reading(info.threshold) || "-") : (p.batteryFlowIdle ? "-" : (info.time || "\u2014"))],
    rate: [cta ? t("power.batteryState") : (discharging ? t("power.discharging") : t("power.charging")),
           cta ? t("power.holding") : (batteryFull ? "-" : reading(info.rate))]},
  omarkable: {hero: H.heroText(p, t), flow: [H.flowLabel(p, t), H.flowValue(p)],
              rate: [H.rateLabel(p, t), H.rateValue(p, t)]},
  icons: [upIcon, H.batteryIcon(p, upIcon)]}))
"""


class PanelHeldFull(unittest.TestCase):
    """The bar's battery panel at 98 % on the charger. Upstream's panel reads UPower over D-Bus and
    takes fully-charged or pending-charge under 99 % (or a charge at 0.2 W or less under 99 %) for a
    charge limit holding the battery: header THRESHOLD, \"Charge limit -\", \"Battery state Holding\",
    though the Paper Pro has no charge limit. omarkable's TouchBar.qml binds that header and those
    rows through bar/PowerFull.js, which reads Omarchy's normal full state (FULLY CHARGED, Time to
    full -, Charging -) when omarchy-battery-status says fully-charged and there is no charge limit."""

    run_status = BatteryEstimate.run_status
    shell_raw = lambda self, *a, **k: self.run_status(*a[:3], "--shell", **k)  # noqa: E731

    def panel(self, info, power_uw, charger, device, limit=None):
        node = shutil.which("node")
        model = upstream_file("shell/plugins/panels/power/Model.js")
        if not node or not model:
            self.skipTest("node or the upstream submodule missing")
        import json
        raw = self.shell_raw(info, power_uw, charger, limit=limit)
        catalog = upstream_file("default/i18n/en/shell.json")
        assert catalog
        with open(catalog) as f:
            flat = {}
            def walk(prefix, v):
                if isinstance(v, dict):
                    for k, w in v.items():
                        walk(prefix + "." + k if prefix else k, w)
                else:
                    flat[prefix] = v
            walk("", json.load(f))
        d = scratch(self)
        cat = os.path.join(d, "en.json")
        with open(cat, "w") as f:
            json.dump(flat, f)
        p = subprocess.run([node, "-e", PANEL_JS, model, os.path.join(BAR, "PowerFull.js"), cat, raw,
                            json.dumps(device)], capture_output=True, text=True, timeout=60)
        self.assertEqual(p.returncode, 0, p.stderr)
        return json.loads(p.stdout)

    FULL = {"hero": "FULLY CHARGED", "flow": ["Time to full", "-"], "rate": ["Charging", "-"]}

    def test_held_at_98_reads_like_a_full_battery(self):
        for state, rate in (("FullyCharged", 0), ("PendingCharge", 0), ("Charging", 0.1)):
            info = BatteryEstimate.HELD[{"FullyCharged": "fully-charged", "PendingCharge": "pending-charge",
                                         "Charging": "charging"}[state]]
            got = self.panel(info, 100000, True, {"percentage": 0.98, "state": state, "changeRate": rate})
            # what the tablet showed (bar-battery-1440.png)
            self.assertEqual(got["upstream"], {"hero": "THRESHOLD", "flow": ["Charge limit", "-"],
                                               "rate": ["Battery state", "Holding"]}, state)
            self.assertEqual(got["omarkable"], self.FULL, state)
        # upstream's own full state (100 %) is the one omarkable copies
        got = self.panel(BatteryEstimate.TRICKLE, 100000, True, {"percentage": 1, "state": "FullyCharged"})
        self.assertEqual(got["upstream"], self.FULL)
        self.assertEqual(got["omarkable"], self.FULL)

    def test_charging_at_98_on_the_charger_reads_fully_charged(self):
        # 98 % on the charger while UPower still says charging at more than 0.2 W: upstream sees no
        # charge limit and its header shows one of its charging phrases (HOARDING JOULES on the
        # tablet) above "Time to full Fully charged". omarchy-battery-status says fully-charged (98 %
        # or more, charger online, not draining 0.5 W or more), so the header reads FULLY CHARGED;
        # the rows stay upstream's, which already read the wrapper's Fully charged
        for pct, uw, raw_time in ((98, 1700000, "    time to full:        18.0 minutes\n"),
                                  (99, 3000000, "")):
            info = gauge("charging", pct, 33.66, raw_time)
            got = self.panel(info, uw, True, {"percentage": pct / 100, "state": "Charging",
                                              "changeRate": uw / 1e6})
            self.assertNotEqual(got["upstream"]["hero"], "FULLY CHARGED", pct)
            self.assertEqual(got["upstream"]["flow"], ["Time to full", "Fully charged"], pct)
            self.assertEqual(got["omarkable"], dict(got["upstream"], hero="FULLY CHARGED"), pct)
        # under 98 % it is upstream's charging header, phrase and all
        info = gauge("charging", 90, 30.9, "    time to full:        30.0 minutes\n")
        got = self.panel(info, 4000000, True, {"percentage": 0.9, "state": "Charging", "changeRate": 4})
        self.assertEqual(got["omarkable"], got["upstream"])
        self.assertNotEqual(got["omarkable"]["hero"], "FULLY CHARGED")

    def test_on_battery_although_upower_counts_the_marker_holder(self):
        # unplugged, UPower's OnBattery is false (the holder's Wireless supply reads as line power
        # online) and upstream's panel said CHARGING; with the wrapper's "charger offline" the panel
        # reads exactly what upstream shows when UPower is right
        info = gauge("discharging", 98, 33.66, "    time to empty:       8.3 hours\n")
        dev = {"percentage": 0.98, "state": "Discharging"}
        wrong = self.panel(info, -2352000, False, dict(dev, onBattery=False))
        right = self.panel(info, -2352000, False, dict(dev, onBattery=True))
        self.assertEqual(wrong["upstream"]["rate"][0], "Charging")       # what the tablet showed
        self.assertEqual(right["upstream"]["rate"][0], "Discharging")
        self.assertEqual(wrong["omarkable"], right["upstream"])
        self.assertNotEqual(wrong["icons"][0], right["icons"][0])         # a charging glyph unplugged
        self.assertEqual(wrong["icons"][1], right["icons"][0])
        for pct in (5, 35, 100):                                           # every tenth's glyph
            g = gauge("discharging", pct, 34.29 * pct / 100, "")
            d = {"percentage": pct / 100, "state": "Discharging"}
            self.assertEqual(self.panel(g, -1000000, False, dict(d, onBattery=False))["icons"][1],
                             self.panel(g, -1000000, False, dict(d, onBattery=True))["icons"][0], pct)
        # on the charger UPower is right and nothing changes
        got = self.panel(gauge("charging", 60, 20.6, "    time to full:        1.2 hours\n"), 4000000, True,
                         {"percentage": 0.6, "state": "Charging", "changeRate": 4})
        self.assertEqual(got["omarkable"], got["upstream"])
        self.assertEqual(got["icons"][0], got["icons"][1])

    def test_real_limits_charging_and_discharging_untouched(self):
        cases = ((gauge("fully-charged", 80, 27.48, ""), 0, True, {"percentage": 0.8, "state": "FullyCharged"}, 80),
                 (BatteryEstimate.HELD["fully-charged"], 0, True, {"percentage": 0.98, "state": "FullyCharged"}, 98),
                 (gauge("charging", 50, 17.2, ""), 4000000, True,
                  {"percentage": 0.5, "state": "Charging", "changeRate": 4}, None),
                 (gauge("discharging", 98, 33.66, ""), -1200000, False,
                  {"percentage": 0.98, "state": "Discharging", "onBattery": True}, None))
        for info, uw, charger, dev, limit in cases:
            got = self.panel(info, uw, charger, dev, limit=limit)
            self.assertEqual(got["omarkable"], got["upstream"], dev)
        got = self.panel(*cases[0][:4], limit=80)
        self.assertEqual(got["omarkable"]["rate"], ["Battery state", "Holding"])
        self.assertEqual(got["omarkable"]["hero"], "HOLDING AT 80%")

    def test_upstream_panel_still_binds_what_powerfull_mirrors(self):
        # PowerFull.js falls back to upstream's own expressions (root. -> p., Commons.I18n.t -> t);
        # a pin whose Panel.qml binds these rows otherwise turns this red
        qml = upstream_file("shell/plugins/panels/power/Panel.qml")
        if not qml:
            self.skipTest("upstream submodule not checked out")
        with open(qml) as f:
            up = f.read()
        with open(os.path.join(BAR, "PowerFull.js")) as f:
            js = f.read()
        self.assertIn("text: root.heroStatusText.toUpperCase()", up)
        model = upstream_file("shell/plugins/panels/power/Model.js")
        assert model
        with open(model) as f:
            self.assertIn("if (d.state === s.FullyCharged && fraction < 0.99) return true", f.read())
        import re
        exprs = re.findall(r"^\s*(?:label|value): (root\.chargeThresholdActive \?.*)$", up, re.M)
        self.assertEqual(len(exprs), 4, exprs)
        for e in exprs:
            mine = e.replace("Commons.I18n.t", "t").replace("root.", "p.")
            self.assertIn(mine, js.replace("\\u2014", "\u2014"))

    def test_touchbar_binds_the_panel_through_powerfull(self):
        with open(os.path.join(BAR, "TouchBar.qml")) as f:
            qml = f.read()
        self.assertIn('import "PowerFull.js" as PowerFull', qml)
        for fn in ("heroText", "flowLabel", "flowValue", "rateLabel", "rateValue", "batteryIcon"):
            self.assertIn("PowerFull.%s(" % fn, qml)
        self.assertIn("holdPanel(", qml)


# What the bar's battery and front light items show (bar/PowerFull.js barGlyph/barLabel,
# plugins/omarkable.frontlight/Light.js), run in node. Prints JSON.
STATUS_JS = r"""
const P = require(process.argv[1]), L = require(process.argv[2]);
const cp = s => s ? s.codePointAt(0).toString(16) : "";
const out = {bat: {}, chg: {}, lbl: {}, light: {}};
for (const f of [0, 0.03, 0.049, 0.05, 0.12, 0.47, 0.5, 0.91, 0.95, 1]) {
  out.bat[f] = cp(P.barGlyph(f, "discharging"));
  out.chg[f] = cp(P.barGlyph(f, "charging"));
  out.lbl[f] = [P.barLabel(f, true), P.barLabel(f, false)];
}
out.full = cp(P.barGlyph(0.98, "fully-charged")); out.pending = cp(P.barGlyph(0.98, "pending-charge"));
out.unknown = cp(P.barGlyph(0.5, "unknown"));
out.show = [P.showPercent({}, "bar_battery_pct", true), P.showPercent({bar_battery_pct: "off"}, "bar_battery_pct", true),
            P.showPercent({}, "bar_light_pct", false), P.showPercent({bar_light_pct: "on"}, "bar_light_pct", false)];
for (const l of [-1, 0, 1, 20, 50, 99, 100])
  out.light[l] = [L.fill(l), cp(L.glyph(l)), L.disc(l), L.label(l, true), L.label(l, false)];
process.stdout.write(JSON.stringify(out));
"""


class BarStatus(unittest.TestCase):
    """The bar's battery and front light items (the owner, 2026-12-29): icons that say the state
    without a percent (the battery filled in tenths with a bolt beside it on a charger, the front light
    a solid sun when off, half filled in between and hollow at full), a percent only when the panel's
    "Show % in status bar" is on (battery on, front light off by default), the battery's always under
    5 %, and LocalSend off shown by its dimmed icon alone."""

    BAR = os.path.join(os.path.dirname(os.path.dirname(APP)), "rootfs", "config", "omarchy", "bar")
    PLUG = os.path.join(os.path.dirname(os.path.dirname(APP)), "rootfs", "config", "omarchy", "plugins")

    def run_js(self):
        node = shutil.which("node")
        if not node:
            self.skipTest("node is not installed")
        p = subprocess.run([node, "-e", STATUS_JS, os.path.join(self.BAR, "PowerFull.js"),
                            os.path.join(self.PLUG, "omarkable.frontlight", "Light.js")],
                           capture_output=True, text=True, timeout=60)
        self.assertEqual(p.returncode, 0, p.stderr)
        return json.loads(p.stdout)

    def read(self, *parts):
        with open(os.path.join(*parts), encoding="utf-8") as f:
            return f.read()

    def test_battery_fill_by_tenths_and_a_bolt_on_the_charger(self):
        o = self.run_js()
        bat, chg = o["bat"], o["chg"]
        # upstream's own MDI battery glyphs: empty, 10 ... 90, full; the charging set has the bolt beside
        self.assertEqual([bat[k] for k in ("0", "0.03", "0.05", "0.12", "0.47", "0.5", "0.91", "0.95", "1")],
                         ["f008e", "f008e", "f007a", "f007a", "f007e", "f007e", "f0082", "f0079", "f0079"])
        self.assertEqual([chg[k] for k in ("0", "0.05", "0.47", "0.91", "1")],
                         ["f089f", "f089c", "f089d", "f008b", "f0085"])
        self.assertEqual(len(set(bat.values()) & set(chg.values())), 0)       # every charging glyph has the bolt
        self.assertEqual((o["full"], o["pending"]), ("f0085", "f0085"))        # full on the cable: bolt too
        self.assertEqual(o["unknown"], "f007e")

    def test_battery_percent_as_chosen_and_always_under_5(self):
        o = self.run_js()
        lbl = o["lbl"]
        self.assertEqual(lbl["0.47"], ["47%", ""])
        self.assertEqual(lbl["0.03"], ["3%", "3%"])
        self.assertEqual(lbl["0.049"], ["5%", "5%"])     # 4.9 % is under 5 %: shown (rounded)
        self.assertEqual(lbl["0.05"], ["5%", ""])
        self.assertEqual(o["show"], [True, False, False, True])   # defaults: battery on, light off

    def test_front_light_icon_says_off_half_full(self):
        light = self.run_js()["light"]
        self.assertEqual(light["0"][:3], ["full", "f00de", True])       # off: hollow sun + solid disc
        for l in ("1", "20", "50", "99"):
            self.assertEqual(light[l][:3], ["half", "f00df", False])    # on below full: half filled
        self.assertEqual(light["100"][:3], ["none", "f00de", False])    # full: hollow
        self.assertEqual(light["-1"][3:], ["", ""])                      # no front light: no label
        self.assertEqual(light["0"][3:], ["0%", ""])
        self.assertEqual(light["50"][3:], ["50%", ""])

    def test_bar_items_use_them(self):
        tb = self.read(self.BAR, "TouchBar.qml")
        self.assertIn("PowerFull.barGlyph(w.fraction, w.state)", tb)
        self.assertIn("PowerFull.barLabel(w.fraction, root.showBatteryPct, Commons.I18n.formatNumber)", tb)
        self.assertIn('Qt.resolvedUrl("BarPercentRow.qml")', tb)
        self.assertIn('"omarkable-display", "bar-battery-pct"', tb)
        self.assertIn("root.pctPanel(root.powerPanels[i])", tb)
        bw = self.read(self.BAR, "BatteryWatch.qml")
        self.assertIn("UPower.displayDevice", bw)
        self.assertNotIn("onBattery", bw.split("import QtQuick", 1)[1].replace("on-battery", ""))
        row = self.read(self.BAR, "BarPercentRow.qml")
        self.assertIn('text: "Show % in status bar"', row)
        self.assertIn("readonly property bool omkPctRow: true", row)
        fl = self.read(self.PLUG, "omarkable.frontlight", "Panel.qml")
        self.assertIn('import "Light.js" as Light', fl)
        self.assertIn("text: Light.glyph(root.level)", fl)
        self.assertIn("Light.label(root.level, root.showPct, Commons.I18n.formatNumber)", fl)
        self.assertIn('"omarkable-display", "bar-light-pct"', fl)
        # the toggle is the panel's last row, under Steps
        self.assertLess(fl.index('text: "Steps"'), fl.index('text: "Show % in status bar"'))
        self.assertLess(fl.index("model: root.steps"), fl.index('text: "Show % in status bar"'))

    def test_front_light_level_is_taken_when_the_load_finished(self):
        # on the tablet the icon lagged one poll: read() took cur.text() right after cur.reload()
        fl = self.read(self.PLUG, "omarkable.frontlight", "Panel.qml")
        body = fl.split("function read() {", 1)[1].split("}", 1)[0]
        self.assertNotIn("text()", body)
        self.assertIn('path: root.light + "/actual_brightness"; printErrors: false; onLoaded: root.take()', fl)
        self.assertNotIn("blockLoading", fl)

    def test_upstream_bar_button_has_what_the_disc_reads(self):
        # the off disc sits on the glyph's painted middle as upstream's BarIconButton reports it
        up = os.path.join(os.path.dirname(os.path.dirname(APP)), "upstream", "omarchy", "shell", "Ui", "BarIconButton.qml")
        if not os.path.isfile(up):
            self.skipTest("upstream submodule not checked out")
        src = self.read(up)
        for prop in ("readonly property real opticalCenterErrorX:", "readonly property real opticalCenterErrorY:",
                     "readonly property real glyphPaintedWidth:", "readonly property real labelExtent:"):
            self.assertIn(prop, src)

    def test_localsend_off_is_the_dimmed_icon_alone(self):
        ls = self.read(self.PLUG, "omarkable.localsend", "Panel.qml")
        self.assertNotIn('"off"', ls.split("BarIconButton {", 1)[1].split("KeyboardPanel {", 1)[0])
        self.assertIn("dimmed: root.off", ls)


class Activation(unittest.TestCase):
    def test_power_profiles_can_be_started_by_the_bus(self):
        # Quickshell's PowerProfiles starts the service through the bus when the shell is up first;
        # without an activation file it never attached and missed every profile change from Settings
        for name in ("org.freedesktop.UPower.PowerProfiles", "net.hadess.PowerProfiles"):
            with open(os.path.join(APP, "config", "dbus-%s.service" % name)) as f:
                s = f.read()
            self.assertEqual(s.splitlines()[0], "[D-BUS Service]")
            self.assertIn("Name=%s\n" % name, s)
            self.assertIn("SystemdService=omarkable-powerprofiles.service\n", s)
            self.assertIn("User=root\n", s)
        r = scratch(self)
        e = {"PATH": "/usr/bin:/bin", "OMK_ROOT": r, "OMK_USER": "tabletuser", "TMPDIR": r}
        p = subprocess.run(["bash", os.path.join(APP, "install.sh")], capture_output=True, text=True, env=e, timeout=60)
        self.assertEqual(p.returncode, 0, p.stderr)
        for name in ("org.freedesktop.UPower.PowerProfiles", "net.hadess.PowerProfiles"):
            self.assertTrue(os.path.isfile(os.path.join(r, "usr/share/dbus-1/system-services/%s.service" % name)))


# The bar's battery figure over three hours of a fake power supply (bar/BatteryGauge.js, run in node):
# the gauge's capacity falls from 70 % to 50 % (one percent every 9 minutes, at odd seconds) and its
# status turns Charging at the end, while UPower's DisplayDevice stays at 79 % Discharging, as the
# battery study saw on 2026-12-30. Each bar refresh happens where BatteryWatch.qml makes one: on the
# minute boundary the bar clock ticks on (upstream's Model.msUntilNextTick), plus an UPower change.
FOLLOW_JS = r"""
const G = require(process.argv[1]), P = require(process.argv[2]);
const gaugeFollowed = process.argv[3] === "1";
const t0 = Date.UTC(2026, 11, 30, 15, 0, 17);                  // 15:00:17, mid-minute
const cap = t => t < 0 ? 79 : Math.max(50, 70 - Math.floor(t / 540000));   // ms since t0 -> percent
const status = t => t >= 3 * 3600000 - 90000 ? "Charging" : "Discharging";
const up = {fraction: 0.79, state: "discharging"};               // UPower: frozen
const out = {lags: [], labels: [], states: [], ticks: [], clock: []};
let shown = null, now = t0, end = t0 + 3 * 3600000;
const read = t => {
  shown = gaugeFollowed ? G.reading(String(cap(t - t0)) + "\n", status(t - t0) + "\n", up.fraction, up.state)
                        : {gauge: false, fraction: up.fraction, state: up.state};
};
read(now);                                                      // Component.onCompleted
let next = now + G.msToNextTick(now, G.STEP_MS);
let lastChange = {pct: cap(0), at: t0};
for (let t = t0; t <= end; t += 1000) {                          // one second at a time
  const pct = cap(t - t0);
  if (pct !== lastChange.pct) lastChange = {pct: pct, at: t};
  if (t >= next) { read(t); out.ticks.push(t % 60000); next = t + G.msToNextTick(t, G.STEP_MS); }
  const label = P.barLabel(shown.fraction, true);
  if (label !== pct + "%") out.lags.push([t - lastChange.at, label, pct]);
  if ((t - t0) % 1800000 === 0) out.labels.push(label);
}
out.states = [shown.state, P.barGlyph(shown.fraction, shown.state).codePointAt(0).toString(16)];
for (const ms of [0, 1, 59999, 60000, 1798647690740, 1798647712345]) out.clock.push(G.msToNextTick(ms, 60000));
out.fallback = [G.reading("", "", 0.42, "charging"), G.reading("garbage", "Unknown", 0.42, "discharging"),
                G.reading("101", "Full", 0.9, "discharging"), G.reading("0", "Not charging", 0.9, "discharging")];
process.stdout.write(JSON.stringify(out));
"""


# One hour on the charger as on the tablet (nightbugs, 2026-12-30): the gauge's whole percent rises one
# step every 78 s (46 %/h), UPower polls every 30 s (7 s past an odd half minute) and reports a figure with
# decimals, so its percentage changes at every poll; at 40:13 the charger is unplugged (a uevent: UPower's
# state changes at once). argv: BatteryGauge.js, PowerFull.js, read on a percentage change (1/0), read on
# a state change (1/0), as BatteryWatch.qml is wired. Prints the times the bar's label changed.
UPOLL_JS = r"""
const G = require(process.argv[1]), P = require(process.argv[2]);
const onPct = process.argv[3] === "1", onState = process.argv[4] === "1";
const t0 = Date.UTC(2026, 11, 30, 20, 0, 17), end = t0 + 3600000, unplug = t0 + 40 * 60000 - 4000;
const exact = t => 40 + (t - t0) / 78000;                          // the pack's charge, percent
const status = t => t >= unplug ? "Discharging" : "Charging";
let shown = null, label = null, state = null;
const out = {changes: [], lags: [], unplugged_shown_after_ms: null};
const read = t => {
  shown = G.reading(String(Math.floor(exact(t))) + "\n", status(t) + "\n", exact(t) / 100, "charging");
  const l = P.barLabel(shown.fraction, true);
  if (label !== null && l !== label) out.changes.push([t % 60000, l]);
  label = l;
  if (shown.state !== state && state !== null && shown.state === "discharging")
    out.unplugged_shown_after_ms = t - unplug;
  state = shown.state;
};
read(t0);
let next = t0 + G.msToNextTick(t0, G.STEP_MS), lastPoll = null, behind = 0;
for (let t = t0 + 1000; t <= end; t += 1000) {
  const poll = (t - t0) % 30000 === 7000;
  if (onPct && poll && lastPoll !== null && exact(t).toFixed(1) !== exact(lastPoll).toFixed(1)) read(t);
  if (poll) lastPoll = t;
  if (onState && t === unplug) read(t);
  if (t >= next) { read(t); next = t + G.msToNextTick(t, G.STEP_MS); }
  // how long the label has trailed the gauge's whole percent (ms), at each second
  const whole = Math.floor(exact(t)) + "%";
  behind = label !== whole ? behind + 1000 : 0;
  if (behind) out.lags.push(behind);
}
process.stdout.write(JSON.stringify(out));
"""


class BarBatteryFollowsGauge(unittest.TestCase):
    """The bar's battery text follows the battery within a minute, with no wakeup of its own (the
    battery study, 2026-12-30: the bar read 79 % at 15:00, 15:07, 15:54 and 16:19 while the gauge and
    omarkable-status battery read 70 down to 50 %)."""

    BAR = os.path.join(os.path.dirname(os.path.dirname(APP)), "rootfs", "config", "omarchy", "bar")
    UPCLOCK = os.path.join(os.path.dirname(os.path.dirname(APP)), "upstream", "omarchy", "shell", "plugins",
                           "panels", "clock", "Model.js")

    def read(self, name):
        with open(os.path.join(self.BAR, name), encoding="utf-8") as f:
            return f.read()

    def watch_reads_the_gauge(self):
        """Whether BatteryWatch.qml takes the bar's figure from the gauge's files, re-read on the
        minute tick and on UPower's change signals (the wiring the node run below models)."""
        bw = self.read("BatteryWatch.qml")
        need = ('import "BatteryGauge.js" as Gauge', 'root.supply + "/capacity"', 'root.supply + "/status"',
                "Gauge.msToNextTick(Date.now(), Gauge.STEP_MS)",
                "function onStateChanged() { root.read() }", "onTriggered: root.read()",
                "Component.onCompleted: read()", "Gauge.reading(String(root.capFile.text()",
                "onLoaded: root.take(); onLoadFailed: root.take()",
                "readonly property real fraction: gauge.gauge ? gauge.fraction : upFraction")
        missing = [n for n in need if n not in bw]
        if bw.count("onLoaded: root.take()") != 2:
            missing.append("both files taken when their load finished")
        # the front light's lesson: text() right after reload() is the previous load, one refresh behind
        if "text()" in bw.split("function read() {", 1)[-1].split("}", 1)[0]:
            missing.append("read() takes text() right after reload()")
        return missing

    def run_js(self):
        node = shutil.which("node")
        if not node:
            self.skipTest("node is not installed")
        gauge = os.path.join(self.BAR, "BatteryGauge.js")
        self.assertTrue(os.path.isfile(gauge), "bar/BatteryGauge.js: the bar reads no fuel gauge")
        missing = self.watch_reads_the_gauge()
        p = subprocess.run([node, "-e", FOLLOW_JS, gauge, os.path.join(self.BAR, "PowerFull.js"),
                            "0" if missing else "1"], capture_output=True, text=True, timeout=120)
        self.assertEqual(p.returncode, 0, p.stderr)
        return json.loads(p.stdout), missing

    def test_bar_follows_a_falling_battery_within_a_minute(self):
        o, missing = self.run_js()
        self.assertEqual(missing, [], "BatteryWatch.qml does not read the gauge")
        # every half hour: 17 s after a tick, so a change of the last 17 s is still to come (61 for 60)
        self.assertEqual(o["labels"], ["70%", "67%", "64%", "61%", "57%", "54%", "51%"])
        late = [x for x in o["lags"] if x[0] >= 60000]
        self.assertEqual(late, [], "the bar lagged the battery by a minute or more: %s" % late[:3])
        # on the charger at the end: the bolt, from the gauge's own status (UPower still says discharging)
        self.assertEqual(o["states"][0], "charging")

    def test_refresh_shares_the_clocks_minute(self):
        o, _missing = self.run_js()
        self.assertEqual(set(o["ticks"]), {0})            # every refresh on a minute boundary
        self.assertEqual(len(o["ticks"]), 180)            # once a minute, nothing more
        self.assertEqual(o["clock"], [60000, 59999, 1, 60000, 29260, 7655])
        if os.path.isfile(self.UPCLOCK):                  # the same boundary as upstream's bar clock
            with open(self.UPCLOCK) as f:
                self.assertIn("return step - nowMs % step", f.read())

    def test_unreadable_gauge_falls_back_to_upower(self):
        o, _missing = self.run_js()
        fb = o["fallback"]
        self.assertEqual((fb[0]["gauge"], fb[0]["fraction"], fb[0]["state"]), (False, 0.42, "charging"))
        self.assertEqual((fb[1]["gauge"], fb[1]["fraction"], fb[1]["state"]), (False, 0.42, "discharging"))
        self.assertEqual((fb[2]["gauge"], fb[2]["state"]), (False, "fully-charged"))   # no 101 %
        self.assertEqual((fb[3]["gauge"], fb[3]["fraction"], fb[3]["state"]), (True, 0, "pending-charge"))

    def wiring(self):
        """What BatteryWatch.qml reads on: UPower's percentage change, its state change (each 1/0)."""
        bw = self.read("BatteryWatch.qml")
        conn = bw.split("property Connections upower", 1)[-1].split("property Timer", 1)[0]
        def reads(sig):
            body = conn.split("function %s()" % sig, 1)
            return 1 if len(body) == 2 and "root.read()" in body[1].split("}", 1)[0] else 0
        return reads("onPercentageChanged"), reads("onStateChanged")

    def test_percent_changes_are_drawn_on_the_clocks_minute(self):
        # nightbugs 2026-12-30: the idle desktop on the charger drove 572 LCDIF frames a minute. Every bar
        # change is a panel update with a burst of about 300 frames (waveform plus the engine's tail), the
        # clock's minute one of them; UPower's percentage has decimals and changes at every poll (30 s), so
        # a read on it drew the battery percent off the minute, a second burst each time the whole percent
        # moved (every 78 s at 46 %/h). The percent waits for the minute; the charger's state still shows
        # at once.
        node = shutil.which("node")
        if not node:
            self.skipTest("node is not installed")
        on_pct, on_state = self.wiring()
        p = subprocess.run([node, "-e", UPOLL_JS, os.path.join(self.BAR, "BatteryGauge.js"),
                            os.path.join(self.BAR, "PowerFull.js"), str(on_pct), str(on_state)],
                           capture_output=True, text=True, timeout=120)
        self.assertEqual(p.returncode, 0, p.stderr)
        o = json.loads(p.stdout)
        self.assertGreater(len(o["changes"]), 30)                   # the percent did move (charging)
        off = [c for c in o["changes"] if c[0] % 60000]
        self.assertEqual(off, [], "the bar's percent changed off the clock's minute (a burst of its own): %s"
                         % off[:3])
        late = [x for x in o["lags"] if x >= 60000]
        self.assertEqual(late, [], "the percent lagged the gauge by a minute or more")
        self.assertEqual(o["unplugged_shown_after_ms"], 0)           # the bolt goes at once

    def test_bar_binds_the_watch(self):
        tb = self.read("TouchBar.qml")
        self.assertIn('Qt.resolvedUrl("BatteryWatch.qml")', tb)
        self.assertIn("PowerFull.barGlyph(w.fraction, w.state)", tb)


if __name__ == "__main__":
    unittest.main()

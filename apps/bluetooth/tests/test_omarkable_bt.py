#!/usr/bin/env python3
"""Offline tests for omarkable-bt (no radio, no D-Bus): python3 apps/bluetooth/tests/test_omarkable_bt.py"""
import importlib.machinery
import importlib.util
import io
import json
import os
import shutil
import sys
import tempfile
import unittest
from contextlib import redirect_stdout

HERE = os.path.dirname(os.path.abspath(__file__))
CLI = os.path.join(HERE, "..", "bin", "omarkable-bt")


def load(sysfs):
    os.environ["OMK_BT_SYSFS"] = sysfs
    loader = importlib.machinery.SourceFileLoader("omarkable_bt", CLI)
    spec = importlib.util.spec_from_loader("omarkable_bt", loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


def add_input(sysfs, n, name, uniq, bus="0005", rel="0", key="0"):
    d = os.path.join(sysfs, "class", "input", "input%d" % n)
    os.makedirs(os.path.join(d, "id"))
    os.makedirs(os.path.join(d, "capabilities"))
    for f, v in (("name", name), ("uniq", uniq), ("id/bustype", bus), ("capabilities/rel", rel),
                 ("capabilities/key", key)):
        with open(os.path.join(d, f), "w") as fh:
            fh.write(v + "\n")


# A keyboard's key bitmap (KEY_A=30 .. KEY_Z=44 set) as sysfs prints it, a mouse's rel bitmap.
KBD_KEYS = "%x" % ((1 << 30) | (1 << 44) | (1 << 1))
CONSUMER_KEYS = "%x 0 0 0" % (1 << 50)   # media keys only: not a keyboard
MOUSE_REL = "%x" % 0x103                   # REL_X, REL_Y, REL_WHEEL
REMOTE_KEYS = "%x" % ((1 << 1) | (1 << 116))  # KEY_ESC and KEY_POWER, no letters: not a keyboard


class Bar(unittest.TestCase):
    def setUp(self):
        self.sys = tempfile.mkdtemp()
        os.makedirs(os.path.join(self.sys, "class", "input"))
        self.m = load(self.sys)

    def tearDown(self):
        shutil.rmtree(self.sys)

    def test_off_without_hci0(self):
        self.assertEqual(self.m.bar_state()["class"], "off")

    def test_on_and_connected(self):
        os.makedirs(os.path.join(self.sys, "class", "bluetooth", "hci0"))
        self.assertEqual(self.m.bar_state()["class"], "on")
        add_input(self.sys, 1, "K380 Keyboard", "aa:bb:cc:dd:ee:01", key=KBD_KEYS)
        add_input(self.sys, 2, "K380 Keyboard Consumer Control", "aa:bb:cc:dd:ee:01", key=CONSUMER_KEYS,
                  rel="40")  # REL_HWHEEL only: not a pointer
        add_input(self.sys, 3, "MX Mouse", "aa:bb:cc:dd:ee:02", rel=MOUSE_REL)
        add_input(self.sys, 4, "Type Folio", "", bus="0019", key=KBD_KEYS)   # not Bluetooth
        add_input(self.sys, 5, "Media Remote", "aa:bb:cc:dd:ee:03", key=REMOTE_KEYS)
        devs = self.m.bt_input_devices()
        self.assertEqual([(d["name"], d["kinds"]) for d in devs],
                         [("K380 Keyboard", ["keyboard"]), ("MX Mouse", ["pointer"]), ("Media Remote", ["other"])])
        st = self.m.bar_state()
        self.assertEqual((st["class"], st["text"]), ("connected", "3 devices"))
        buf = io.StringIO()
        with redirect_stdout(buf):
            self.m.cmd_bar(["--text"])
        self.assertEqual(buf.getvalue().strip(), "BT 3 devices")
        buf = io.StringIO()
        with redirect_stdout(buf):
            self.m.cmd_bar([])
        self.assertEqual(json.loads(buf.getvalue())["alt"], "connected")


class Helpers(unittest.TestCase):
    def setUp(self):
        self.m = load("/nonexistent")

    def test_bits(self):
        self.assertEqual(self.m.bits("3"), 3)
        self.assertEqual(self.m.bits("1 0"), 1 << 64)
        self.assertEqual(self.m.bits(""), 0)
        self.assertEqual(self.m.bits("zz"), 0)

    def test_kind(self):
        k = self.m.kind_of
        self.assertEqual(k({"Icon": "input-keyboard"}), "keyboard")
        self.assertEqual(k({"Appearance": 0x3C2}), "mouse")
        self.assertEqual(k({"Class": 0x002540}), "keyboard")   # peripheral, keyboard
        self.assertEqual(k({"Class": 0x002580}), "mouse")      # peripheral, pointing
        self.assertEqual(k({"Class": 0x240404}), "audio")      # audio/video headset
        self.assertEqual(k({"Class": 0x5A020C}), "phone")
        self.assertEqual(k({}), "other")

    def test_device_info_hides_address_alias(self):
        d = self.m.device_info("/org/bluez/hci0/dev_X", {"Address": "AA:BB:CC:DD:EE:FF", "Alias": "AA-BB-CC-DD-EE-FF"})
        self.assertEqual(d["name"], "")

    def test_bad_address_is_usage_error(self):
        with self.assertRaises(SystemExit) as cm:
            with redirect_stdout(io.StringIO()):
                self.m.need_addr(["AA:BB:CC:DD:EE"])
        self.assertEqual(cm.exception.code, 2)
        self.assertEqual(self.m.need_addr(["aa:bb:cc:dd:ee:ff"]), "AA:BB:CC:DD:EE:FF")

    def test_usage(self):
        with redirect_stdout(io.StringIO()):
            self.assertEqual(self.m.main([]), 2)
            self.assertEqual(self.m.main(["--help"]), 0)


REPO = os.path.abspath(os.path.join(HERE, "..", "..", ".."))


class BootedRoot(unittest.TestCase):
    """Full mode (a booted root with its own BlueZ): the radio is on from boot and its on/off state is
    the rfkill soft block, through upstream's omarchy-bluetooth-power (the bar's panel toggles the same
    switch), never a module unload; light mode keeps loading and unloading the stock driver."""

    def setUp(self):
        self.sys = tempfile.mkdtemp()
        self.state = tempfile.mkdtemp()
        os.environ["OMK_STATE_DIR"] = self.state
        self.m = load(self.sys)
        self.calls = []
        self.m.helper = lambda *a, **k: self.calls.append(("helper",) + a)
        self.m.run_power = lambda arg: self.calls.append(("power", arg)) or 0
        self.m.ensure_up = lambda bz=None: (None, "/org/bluez/hci0")
        self.m.session_active = lambda: True

    def tearDown(self):
        shutil.rmtree(self.sys)
        shutil.rmtree(self.state)
        os.environ.pop("OMK_STATE_DIR", None)

    def rfkill(self, soft):
        d = os.path.join(self.sys, "class", "rfkill", "rfkill3")
        os.makedirs(d, exist_ok=True)
        for f, v in (("type", "bluetooth"), ("name", "hci0"), ("soft", str(soft))):
            with open(os.path.join(d, f), "w") as fh:
                fh.write(v + "\n")

    def run_cmd(self, fn, args=()):
        with redirect_stdout(io.StringIO()):
            fn(list(args))

    def test_booted_on_off_use_upstreams_rfkill_switch(self):
        self.m.booted = lambda: True
        os.makedirs(os.path.join(self.sys, "class", "bluetooth", "hci0"))
        self.run_cmd(self.m.cmd_on)
        self.run_cmd(self.m.cmd_off)
        self.assertEqual(self.calls, [("power", "on"), ("power", "off")])

    def test_booted_autostart_leaves_it_to_the_system(self):
        self.m.booted = lambda: True
        self.m.set_state(True)
        self.run_cmd(self.m.cmd_autostart)
        self.assertEqual(self.calls, [])

    def test_light_mode_still_loads_the_stock_driver(self):
        self.m.booted = lambda: False
        self.run_cmd(self.m.cmd_on)
        self.assertEqual(self.calls, [("helper", "up", "--session")])
        os.makedirs(os.path.join(self.sys, "class", "bluetooth", "hci0"))
        self.run_cmd(self.m.cmd_off)
        self.assertEqual(self.calls[-1], ("helper", "down"))
        self.assertNotIn(("power", "on"), self.calls)

    def test_enabled_reads_the_soft_block_in_a_booted_root(self):
        self.m.booted = lambda: True
        self.assertFalse(self.m.enabled())   # no radio registered
        self.rfkill(1)
        self.assertFalse(self.m.enabled())
        self.rfkill(0)
        self.assertTrue(self.m.enabled())
        self.m.booted = lambda: False        # light mode: the session's own record
        self.assertFalse(self.m.enabled())
        self.m.set_state(True)
        self.assertTrue(self.m.enabled())


def load_settings_root():
    path = os.path.join(REPO, "rootfs", "bin", "omarkable-settings-root")
    loader = importlib.machinery.SourceFileLoader("omk_settings_root", path)
    spec = importlib.util.spec_from_loader("omk_settings_root", loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


class PowerProfiles(unittest.TestCase):
    """The power profiles' Bluetooth part (omarkable-settings-root profile, run at every session start):
    balanced switched the radio off whenever nothing was CONNECTED, so a paired keyboard, which
    reconnects a few seconds after the start, never could; and performance switched on a radio the user
    had turned off."""

    def setUp(self):
        self.r = load_settings_root()

    def test_policy(self):
        act = self.r.bluetooth_profile_action
        self.assertEqual(act("off", paired=True, connected=False), "block")     # saver, chosen
        self.assertEqual(act("unused-off", paired=False, connected=False), "block")
        self.assertIsNone(act("unused-off", paired=True, connected=False))     # a keyboard to reconnect
        self.assertIsNone(act("unused-off", paired=False, connected=True))
        self.assertIsNone(act("keep", paired=False, connected=False))          # the user's own on or off
        self.assertEqual(self.r.PROFILES["balanced"]["bluetooth"], "unused-off")
        self.assertEqual(self.r.PROFILES["saver"]["bluetooth"], "off")
        self.assertEqual(self.r.PROFILES["performance"]["bluetooth"], "keep")

    # The owner (2026-12-30 19:35): Saver blocked the radio at every session start (boot, session restart,
    # deploy) and every profile change, even with a keyboard or headset connected or after he had turned
    # Bluetooth on himself. Now Saver never blocks a connected device, a session start keeps the radio state
    # systemd-rfkill restored, and only an explicit switch into Saver with nothing connected turns it off.
    def test_saver_never_blocks_a_connected_device(self):
        act = self.r.bluetooth_profile_action
        self.assertIsNone(act("off", paired=True, connected=True))
        self.assertIsNone(act("off", paired=False, connected=True))
        self.assertEqual(act("off", paired=False, connected=False), "block")

    def test_a_session_start_keeps_the_radio_he_left(self):
        act = self.r.bluetooth_profile_action
        for pol in ("off", "unused-off", "keep"):
            self.assertIsNone(act(pol, paired=False, connected=False, start=True), pol)

    def rfkill(self, soft):
        d = tempfile.mkdtemp()
        os.makedirs(os.path.join(d, "rfkill3"))
        for name, v in (("type", "bluetooth"), ("soft", soft)):
            with open(os.path.join(d, "rfkill3", name), "w") as f:
                f.write(v + "\n")
        self.addCleanup(shutil.rmtree, d)
        return d

    def soft(self, d):
        with open(os.path.join(d, "rfkill3", "soft")) as f:
            return f.read().strip()

    def test_start_path_and_switch_on_a_fake_rfkill(self):
        from unittest import mock
        d = self.rfkill("0")                                   # he turned it on (systemd-rfkill restored it)
        with mock.patch.object(self.r, "bluetooth_paired", return_value=False), \
                mock.patch.object(self.r, "bluetooth_in_use", return_value=False):
            self.assertEqual(self.r.profile_bluetooth("off", start=True, rfkill=d), "kept on")
            self.assertEqual(self.soft(d), "0")
            self.assertEqual(self.r.profile_bluetooth("off", start=False, rfkill=d), "blocked")   # switch into Saver
            self.assertEqual(self.soft(d), "1")
        d = self.rfkill("0")
        with mock.patch.object(self.r, "bluetooth_paired", return_value=True), \
                mock.patch.object(self.r, "bluetooth_in_use", return_value=True):
            self.assertEqual(self.r.profile_bluetooth("off", start=False, rfkill=d), "kept on")   # a keyboard connected
            self.assertEqual(self.soft(d), "0")
        self.assertEqual(self.r.profile_bluetooth("off", start=False, rfkill=tempfile.gettempdir() + "/omk-none-rf"),
                         "no bluetooth radio registered")

    def test_the_start_and_a_reapply_pass_start(self):
        from unittest import mock
        with mock.patch.object(self.r.os, "geteuid", return_value=0), \
                mock.patch.object(self.r, "cmd_profile") as cp, \
                mock.patch.object(self.r.sys, "argv", ["omarkable-settings-root", "profile", "saver", "--start"]):
            self.r.main()
        cp.assert_called_once_with("saver", start=True)
        with mock.patch.object(self.r.os, "geteuid", return_value=0), \
                mock.patch.object(self.r, "cmd_profile") as cp, \
                mock.patch.object(self.r.sys, "argv", ["omarkable-settings-root", "profile", "saver"]):
            self.r.main()
        cp.assert_called_once_with("saver", start=False)
        src = open(os.path.join(REPO, "rootfs", "bin", "omarkable-display")).read()
        self.assertIn('ROOT_HELPER + ["profile", self.conf["OMK_POWER_PROFILE"], "--start"]', src)
        body = src.split("    def apply_profile(self, name):", 1)[1].split("\n    def ", 1)[0]
        self.assertIn('["--start"] if name == self.conf.get("OMK_POWER_PROFILE")', body)

    def test_paired_from_bluez_storage(self):
        d = tempfile.mkdtemp()
        try:
            self.assertFalse(self.r.bluetooth_paired([d]))
            os.makedirs(os.path.join(d, "00:11:22:33:44:55", "cache"))        # an adapter, a cache only
            self.assertFalse(self.r.bluetooth_paired([d]))
            os.makedirs(os.path.join(d, "00:11:22:33:44:55", "aa:bb:cc:dd:ee:01"))
            with open(os.path.join(d, "00:11:22:33:44:55", "aa:bb:cc:dd:ee:01", "info"), "w") as f:
                f.write("[General]\nName=x\n[LinkKey]\nKey=00\n")
            self.assertTrue(self.r.bluetooth_paired(["/nonexistent", d]))
        finally:
            shutil.rmtree(d)

    def test_profile_never_unblocks(self):
        src = open(os.path.join(REPO, "rootfs", "bin", "omarkable-settings-root")).read()
        body = src.split("def cmd_profile(", 1)[1].split("\ndef ", 1)[0]
        self.assertIn("profile_bluetooth(", body)
        body = src.split("def profile_bluetooth(", 1)[1].split("\ndef ", 1)[0]
        self.assertIn("bluetooth_profile_action(", body)
        self.assertNotIn('"1" if block else "0"', body)   # the old write that also unblocked
        self.assertNotIn('"0")', body)


class FullModeWiring(unittest.TestCase):
    """Full mode brings the IW612's Bluetooth up at boot with upstream's BlueZ: the packages go into the
    slot, the stock driver is loaded by name (reMarkable's blacklist file is a copied vendor file under
    the slot's integrity manifest, so it stays, and systemd-modules-load would honour it), bluetoothd
    and that unit are enabled, and the session user may move the rfkill switch the bar's panel uses."""

    def setUp(self):
        with open(os.path.join(REPO, "full", "install-full.sh")) as f:
            self.inst = f.read()

    def var(self, name):
        import re
        m = re.search(r'^%s="([^"]*)"' % name, self.inst, re.M)
        self.assertIsNotNone(m, name)
        return m.group(1).split()

    def test_packages_and_units(self):
        for p in ("bluez", "bluez-utils"):
            self.assertIn(p, self.var("OMK_FULL_PKGS"))
        for u in ("omarkable-bluetooth-hw.service", "bluetooth.service"):
            self.assertIn(u, self.var("OMK_ENABLE_IN_FULL"))

    def test_hardware_unit_loads_the_driver_by_name(self):
        path = os.path.join(REPO, "full", "overlay", "etc", "systemd", "system", "omarkable-bluetooth-hw.service")
        with open(path) as f:
            unit = f.read()
        self.assertIn("ExecStart=/usr/bin/modprobe btnxpuart", unit)
        self.assertIn("Before=bluetooth.service", unit)
        self.assertIn("WantedBy=multi-user.target", unit)
        self.assertNotIn("modprobe -b", unit)
        self.assertFalse(os.path.exists(os.path.join(REPO, "full", "overlay", "etc", "modules-load.d")))

    def test_session_user_may_move_the_rfkill_switch(self):
        with open(os.path.join(REPO, "rootfs", "setup-chroot.sh")) as f:
            setup = f.read()
        self.assertIn('getent group rfkill >/dev/null && usermod -aG rfkill "$U"', setup)

    def test_upstreams_key_opens_upstreams_panel(self):
        with open(os.path.join(REPO, "rootfs", "config", "sway", "config")) as f:
            sway = f.read()
        self.assertIn("bindsym $mod+Ctrl+b exec omarchy-shell shell toggle omarchy.bluetooth", sway)

    def test_installer_installs_bluez_in_a_booted_root(self):
        with open(os.path.join(REPO, "apps", "bluetooth", "install.sh")) as f:
            inst = f.read()
        self.assertIn("pacman -S --needed --noconfirm bluez bluez-utils", inst)
        self.assertIn('WITH_BLUEZ=${OMK_BT_WITH_BLUEZ:-$(booted_root && echo 1 || echo 0)}', inst)



# ------------------------------------------------------------------ pairing window (full mode)

GUARD = os.path.join(HERE, "..", "bin", "omarkable-bt-pairwindow")
AD = "/org/bluez/hci0"


def load_guard():
    loader = importlib.machinery.SourceFileLoader("omk_bt_pairwindow", GUARD)
    spec = importlib.util.spec_from_loader("omk_bt_pairwindow", loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


class FakeBluez:
    """A stand-in for bluetoothd, with the BlueZ and kernel rules the guard depends on: a default agent
    registering makes the adapter pairable (src/adapter.c adapter_set_io_capability, AlwaysPairable
    false), PairableTimeout switches it off that many seconds after it went on, and a device bonds only
    while the adapter is pairable (otherwise the link drops: the operator's 'connects then disconnects').
    Property changes are queued as PropertiesChanged signals and delivered by pump(), as the bus does.
    The device addresses are made up."""

    def __init__(self, clock, pairable=False, present=True):
        self.clock, self.present = clock, present
        self.ad = {"Powered": True, "Pairable": pairable, "PairableTimeout": 0, "Discovering": False}
        self.devs, self.queue, self.removed, self.fail_set = {}, [], [], False
        self.pairable_since = clock.t if pairable else None

    # what the guard calls (GioBluez's methods)
    def adapter(self):
        self._bluez_timeout()
        return (AD, dict(self.ad)) if self.present else None

    def set_adapter(self, path, name, value):
        assert path == AD
        if self.fail_set:
            raise self.err("org.bluez.Error.Failed")
        self._set(name, value)

    def devices(self):
        return {p: dict(d) for p, d in self.devs.items()}

    def device(self, path):
        return dict(self.devs[path]) if path in self.devs else None

    def set_trusted(self, path):
        self._dev(path, Trusted=True)

    def remove(self, ap, path):
        del self.devs[path]
        self.removed.append(path)

    # the world
    def _set(self, name, value):
        if self.ad.get(name) != value:
            self.ad[name] = value
            if name == "Pairable":
                self.pairable_since = self.clock.t if value else None
            self.queue.append(("adapter", AD, {name: value}))

    def _dev(self, path, **ch):
        self.devs[path].update(ch)
        self.queue.append(("device", path, ch))

    def _bluez_timeout(self):
        t = self.ad["PairableTimeout"]
        if self.ad["Pairable"] and t and self.pairable_since is not None and self.clock.t - self.pairable_since >= t:
            self._set("Pairable", False)

    def register_agent(self):
        self._set("Pairable", True)

    def discover(self, on):
        self._set("Discovering", on)

    def power(self, on):
        self._set("Powered", on)
        if not on:
            self._set("Discovering", False)

    def add(self, n, **props):
        path = "%s/dev_02_00_00_00_00_%02X" % (AD, n)
        d = {"Paired": False, "Bonded": False, "Trusted": False, "Connected": False, "Blocked": False}
        d.update(props)
        self.devs[path] = d
        return path

    def bond(self, path):
        """A pairing (started by either side): True when it bonds."""
        self._bluez_timeout()
        if not self.ad["Pairable"]:
            return False
        self._dev(path, Paired=True, Bonded=True)
        return True


class FakeAgent:
    """bt-agent.service: starting it registers the default agent (BlueZ then makes the adapter pairable),
    stopping it unregisters (BlueZ makes it unpairable)."""

    def __init__(self, fake):
        self.fake, self.calls = fake, []
        fake.agent = False

    def start(self):
        self.calls.append("start")
        self._up()

    def restart(self):
        self.calls.append("restart")
        self._up()

    def stop(self):
        self.calls.append("stop")
        self.fake.agent = False
        self.fake._set("Pairable", False)

    def _up(self):
        self.fake.agent = True
        self.fake.register_agent()


class Clock:
    def __init__(self):
        self.t = 1000.0


def pump(w, fake):
    while fake.queue:
        kind, path, ch = fake.queue.pop(0)
        if kind == "adapter":
            w.adapter_changed(ch)
        else:
            w.device_changed(path, ch)


class PairingWindow(unittest.TestCase):
    """omarkable-bt-pairwindow: upstream's bt-agent (NoInputNoOutput) makes BlueZ pairable for good;
    the guard keeps it pairable only while someone looks for devices, plus a grace period."""

    def setUp(self):
        self.g = load_guard()
        self.clock = Clock()
        self.tmp = tempfile.mkdtemp()
        self.marker = os.path.join(self.tmp, "bt-pairable-until")
        self.logs = []

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def guard(self, fake, grace=120, timeout=300):
        self.g.BluezError = BluezErr
        fake.err = BluezErr
        self.agent = FakeAgent(fake)
        return self.g.PairWindow(fake, clock=lambda: self.clock.t, wall=lambda: 1.7e9 + self.clock.t,
                                 grace=grace, timeout=timeout, marker=self.marker, say=self.logs.append,
                                 agent=self.agent)

    def test_start_closes_what_the_agent_opened_and_sets_the_backstop(self):
        f = FakeBluez(self.clock, pairable=True)       # bt-agent registered first
        w = self.guard(f)
        w.start()
        pump(w, f)
        self.assertFalse(f.ad["Pairable"])
        self.assertEqual(f.ad["PairableTimeout"], 300)

    def test_an_agent_registering_later_is_closed_again(self):
        f = FakeBluez(self.clock)
        w = self.guard(f)
        w.start()
        pump(w, f)
        f.register_agent()                              # bt-agent starts or restarts
        pump(w, f)
        self.assertFalse(f.ad["Pairable"])
        stranger = f.add(1)
        self.assertFalse(f.bond(stranger))              # nobody looking: a nearby device cannot bond
        pump(w, f)
        self.assertFalse(f.devs[stranger]["Trusted"])

    def test_discovery_opens_the_window_and_a_headset_bonds_and_is_trusted(self):
        f = FakeBluez(self.clock, pairable=True)
        w = self.guard(f)
        w.start()
        pump(w, f)
        headset = f.add(2, Class=0x240404)
        self.assertFalse(f.bond(headset))               # the bug: no window, the link drops
        f.discover(True)                                # the bar's Bluetooth panel opens and scans
        pump(w, f)
        self.assertTrue(f.ad["Pairable"])
        self.assertTrue(f.bond(headset))
        pump(w, f)
        self.assertTrue(f.devs[headset]["Trusted"])     # reconnects by itself later

    def test_grace_after_discovery_then_closed_and_stale_devices_pruned(self):
        f = FakeBluez(self.clock)
        w = self.guard(f)
        w.start()
        keep = {"paired": f.add(3, Paired=True, Bonded=True), "trusted": f.add(4, Trusted=True),
                "connected": f.add(5, Connected=True), "blocked": f.add(6, Blocked=True)}
        stale = f.add(7)
        f.discover(True)
        pump(w, f)
        f.discover(False)                               # the panel closed
        pump(w, f)
        self.assertTrue(f.ad["Pairable"])               # a headset may still be finishing
        self.assertAlmostEqual(w.next_wake(), 120, delta=1)
        self.clock.t += 60
        w.tick()
        pump(w, f)
        self.assertTrue(f.ad["Pairable"])
        late = f.add(8)
        self.assertTrue(f.bond(late))                   # within the grace period
        pump(w, f)
        self.assertTrue(f.devs[late]["Trusted"])
        self.clock.t += 61
        w.tick()
        pump(w, f)
        self.assertFalse(f.ad["Pairable"])
        self.assertIsNone(w.next_wake())
        self.assertEqual(f.removed, [stale])
        for p in keep.values():
            self.assertIn(p, f.devs)

    def test_a_pairing_outside_the_window_is_not_trusted(self):
        f = FakeBluez(self.clock)
        w = self.guard(f)
        w.start()
        pump(w, f)
        d = f.add(9)
        f.ad["Pairable"] = True                         # someone forced it on and bonded at once
        f.bond(d)
        f.queue = [q for q in f.queue if q[0] == "device"]
        pump(w, f)
        self.assertFalse(f.devs[d]["Trusted"])
        self.assertTrue(any("outside the pairing window" in m for m in self.logs))

    def test_bluez_timeout_while_scanning_is_reopened(self):
        f = FakeBluez(self.clock)
        w = self.guard(f)
        w.start()
        f.discover(True)
        pump(w, f)
        self.clock.t += 301                             # the panel open longer than PairableTimeout
        w.sync()
        pump(w, f)
        self.assertTrue(f.ad["Pairable"])

    def test_omarkable_bt_pair_marker_keeps_it_open_only_while_valid(self):
        f = FakeBluez(self.clock)
        w = self.guard(f)
        w.start()
        pump(w, f)
        with open(self.marker, "w") as m:
            m.write("%d\n" % (1.7e9 + self.clock.t + 150))
        f._set("Pairable", True)                        # omarkable-bt pair opens it for its pairing
        pump(w, f)
        self.assertTrue(f.ad["Pairable"])
        self.assertAlmostEqual(w.next_wake(), 150, delta=1)
        self.clock.t += 151
        w.tick()
        pump(w, f)
        self.assertFalse(f.ad["Pairable"])
        for bad in ("%d\n" % (1.7e9 + self.clock.t + 3600), "soon\n", ""):   # too far ahead, junk, empty
            with open(self.marker, "w") as m:
                m.write(bad)
            f._set("Pairable", True)
            pump(w, f)
            self.assertFalse(f.ad["Pairable"], bad)

    def test_no_adapter_and_bluez_errors_are_survived(self):
        f = FakeBluez(self.clock, present=False)
        w = self.guard(f)
        w.start()
        f.present = True
        f.ad["Pairable"] = True
        f.fail_set = True
        w.adapter_added()                               # bluetoothd back, but refusing
        self.assertTrue(any("could not set" in m for m in self.logs))
        f.fail_set = False
        w.adapter_added()
        self.assertFalse(f.ad["Pairable"])

    # The operator's ruling (2026-12-27): the pairing agent runs whenever Bluetooth is on, however it
    # was switched on (the bar, Settings, omarchy-bluetooth-power, rfkill, at boot), and stops when off.

    def test_agent_started_when_bluetooth_is_on_at_start(self):
        f = FakeBluez(self.clock)
        w = self.guard(f)
        w.start()
        pump(w, f)
        self.assertEqual(self.agent.calls, ["start"])
        self.assertTrue(f.agent)
        self.assertFalse(f.ad["Pairable"])              # registered, but no window: closed again
        w.sync()
        w.adapter_changed({"Pairable": False})
        self.assertEqual(self.agent.calls, ["start"])   # once, not on every change

    def test_agent_off_with_bluetooth_and_back_on(self):
        f = FakeBluez(self.clock)
        w = self.guard(f)
        w.start()
        pump(w, f)
        f.power(False)                                  # the bar's switch, rfkill block, Saver
        pump(w, f)
        # Off: the agent idles (bt-agent ignores SIGTERM, so a stop hangs until systemd kills it and
        # leaves the unit failed, seen on the tablet); nothing can pair while the radio is off.
        self.assertEqual(self.agent.calls, ["start"])
        f.agent = False                                 # it died meanwhile (or was stopped by hand)
        f.power(True)                                   # on again from anywhere
        pump(w, f)
        self.assertEqual(self.agent.calls, ["start", "start"])
        self.assertTrue(f.agent)
        self.assertFalse(f.ad["Pairable"])
        f.discover(True)                                # and the window still works
        pump(w, f)
        headset = f.add(10)
        self.assertTrue(f.bond(headset))

    def test_no_agent_while_off_at_start(self):
        f = FakeBluez(self.clock)
        f.ad["Powered"] = False
        w = self.guard(f)
        w.start()
        pump(w, f)
        self.assertEqual(self.agent.calls, [])
        f.power(True)
        pump(w, f)
        self.assertEqual(self.agent.calls, ["start"])

    def test_bluetoothd_restart_restarts_the_agent(self):
        f = FakeBluez(self.clock)
        w = self.guard(f)
        w.start()
        pump(w, f)
        f.present, f.agent = False, False                # bluetoothd stopped: its agents are gone
        w.bluez_gone()
        f.present = True
        w.adapter_added()                               # back: register again
        pump(w, f)
        self.assertEqual(self.agent.calls[-1], "restart")
        self.assertTrue(f.agent)
        self.assertFalse(f.ad["Pairable"])

    def test_log_masks_addresses(self):
        self.assertEqual(self.g.short(AD + "/dev_02_00_00_00_00_AB"), "device ..AB")


class BluezErr(Exception):
    pass


class PairingWiring(unittest.TestCase):
    """Upstream Omarchy's way: its own agent (bluez-tools' bt-agent through upstream's user unit
    bt-agent.service), which omarkable's session never started and whose package was missing; plus
    the guard's unit, both started with the session in full mode."""

    def read(self, *parts):
        with open(os.path.join(REPO, *parts)) as f:
            return f.read()

    def test_bluez_tools_in_the_slot_and_the_installer(self):
        import re
        full = re.search(r'^OMK_FULL_PKGS="([^"]*)"', self.read("full", "install-full.sh"), re.M).group(1).split()
        self.assertIn("bluez-tools", full)
        self.assertIn("pacman -S --needed --noconfirm bluez bluez-utils bluez-tools", self.read("apps", "bluetooth", "install.sh"))

    def test_upstream_ships_the_agent_unit_this_relies_on(self):
        up = os.path.join(REPO, "upstream", "omarchy")
        if not os.path.isdir(os.path.join(up, "default")):
            up = os.path.join(subprocess_common_dir(), "upstream", "omarchy")
        unit = os.path.join(up, "default", "systemd", "user", "bt-agent.service")
        if not os.path.exists(unit):
            self.skipTest("upstream submodule missing")
        with open(unit) as f:
            u = f.read()
        self.assertIn("ExecStart=/usr/bin/bt-agent -c NoInputNoOutput", u)
        with open(os.path.join(up, "install", "omarchy-base.packages")) as f:
            self.assertIn("bluez-tools", f.read().split())

    def test_session_starts_upstreams_agent_and_the_guard(self):
        snip = self.read("apps", "bluetooth", "agent-autostart.conf")
        self.assertIn("exec systemctl --user start omarkable-bt-pairwindow.service", snip)
        self.assertNotIn("bt-agent.service omarkable", snip)   # the guard starts the agent with the power
        inst = self.read("apps", "bluetooth", "install.sh")
        self.assertIn('put "$HERE/agent-autostart.conf" "$AGENT_AUTOSTART" 0644', inst)
        self.assertIn("AGENT_AUTOSTART=$AUTOSTART_DIR/61-bluetooth-agent.conf", inst)
        self.assertIn('put "$HERE/config/omarkable-bt-pairwindow.service" "$GUARD_UNIT" 0644', inst)
        self.assertIn("GUARD_UNIT=/etc/systemd/user/omarkable-bt-pairwindow.service", inst)

    def test_guard_unit(self):
        u = self.read("apps", "bluetooth", "config", "omarkable-bt-pairwindow.service")
        self.assertIn("ExecStart=/usr/local/bin/omarkable-bt-pairwindow", u)
        self.assertNotIn("ExecCondition", u)            # it waits for bluetoothd instead of skipping
        self.assertIn("ConditionPathIsDirectory=/sys/class/bluetooth", u)
        self.assertIn("Restart=on-failure", u)

    def test_pair_opens_and_closes_the_marker(self):
        d = tempfile.mkdtemp()
        try:
            os.environ["OMK_BT_PAIR_MARKER"] = os.path.join(d, "run", "bt-pairable-until")
            m = load(d)
            m.open_pair_window(100)
            with open(m.PAIR_MARKER) as f:
                until = int(f.read())
            import time as _t
            self.assertTrue(_t.time() + 90 < until <= _t.time() + 101)
            m.close_pair_window()
            self.assertFalse(os.path.exists(m.PAIR_MARKER))
            body = open(CLI).read().split("def cmd_pair(", 1)[1].split("\ndef ", 1)[0]
            self.assertLess(body.index("open_pair_window()"), body.index('"Pairable", G.Variant("b", True)'))
            self.assertIn("close_pair_window()", body.split("finally:", 1)[1])
        finally:
            os.environ.pop("OMK_BT_PAIR_MARKER", None)
            shutil.rmtree(d)


def subprocess_common_dir():
    import subprocess
    out = subprocess.run(["git", "-C", REPO, "rev-parse", "--git-common-dir"], capture_output=True, text=True).stdout.strip()
    return os.path.dirname(os.path.abspath(os.path.join(REPO, out)))


if __name__ == "__main__":
    unittest.main(verbosity=1)

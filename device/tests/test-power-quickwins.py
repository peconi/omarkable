#!/usr/bin/env python3
"""Host tests of the stock-study power quick wins (research/stock-remarkable-tuning-2026-12-30, POWER.md):
R3 the sleep screen's panel hold ends before its last update (root helper panel-hold, the display daemon's
order, the suspend wait with no power-down delay, a model of the G2194 driver); R5 every profile keeps the
CPU's whole range; R4 the Wi-Fi and Bluetooth drivers out for a deep sleep only with Wake on LAN off, in
reMarkable's order, and back after it; R6 the session supervisor waits on its children instead of polling.
No tablet; fake sysfs, fake commands on PATH and a virtual clock."""
import contextlib
import importlib.machinery
import importlib.util
import io
import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
ROOT_SRC = os.path.join(REPO, "rootfs", "bin", "omarkable-settings-root")
BOOTED = os.path.join(REPO, "rootfs", "libexec", "omarkable-session-booted")


def load_root(env):
    """omarkable-settings-root as a module, its environment-driven paths set from env."""
    with mock.patch.dict(os.environ, env):
        loader = importlib.machinery.SourceFileLoader("omkroot_qw_%d" % time.monotonic_ns(), ROOT_SRC)
        m = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
        loader.exec_module(m)
    return m


def put(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        f.write(text)


def get(path):
    with open(path) as f:
        return f.read().strip()


class PanelHoldRoot(unittest.TestCase):
    """panel-hold off saves the engine's vpdd_length once and writes 0; restore puts it back once."""

    def setUp(self):
        self.d = tempfile.mkdtemp(prefix="omk-qw-hold-")
        self.sys = os.path.join(self.d, "sys")
        self.vpdd = os.path.join(self.sys, "bus", "i2c", "devices", "1-0048", "vpdd_length")
        put(self.vpdd, "30000\n")
        self.state = os.path.join(self.d, "run", "panel-hold.json")
        self.m = load_root({"OMK_SYSFS": self.sys, "OMK_PANEL_HOLD_STATE": self.state})

    def tearDown(self):
        shutil.rmtree(self.d, ignore_errors=True)

    def hold(self, what):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.m.cmd_panel_hold(what)
        return json.loads(out.getvalue())

    def test_off_then_restore(self):
        self.assertEqual(self.hold("off"), {"vpdd_length": 0, "saved": 30000})
        self.assertEqual(get(self.vpdd), "0")
        # a second off (a dark wake's page) keeps the engine's value, never the 0
        self.assertEqual(self.hold("off")["saved"], 30000)
        self.assertEqual(self.hold("restore"), {"vpdd_length": 30000, "saved": None})
        self.assertFalse(os.path.exists(self.state))

    def test_restore_with_nothing_saved_changes_nothing(self):
        put(self.vpdd, "6000\n")
        self.assertEqual(self.hold("restore")["vpdd_length"], 6000)
        self.assertEqual(get(self.vpdd), "6000")

    def test_a_saved_zero_restores_the_engines_value(self):
        put(self.state, json.dumps({"vpdd_length": 0}))
        put(self.vpdd, "0\n")
        self.hold("restore")
        self.assertEqual(get(self.vpdd), "30000")

    def test_no_power_ic_is_a_quiet_no(self):
        shutil.rmtree(os.path.join(self.sys, "bus"))
        self.assertEqual(self.hold("off"), {"vpdd_length": None, "saved": None})


class G2194:
    """reMarkable's g2194-regulator on a virtual clock (drivers/regulator/g2194-regulator.c, 3.29.1.0):
    vcom_enable deletes a pending power-down timer and takes the wakeup source; vcom_disable starts the
    timer for vpdd_length ms, or with 0 powers down and releases the source at once; vpdd_timeout_ms reads
    vpdd_length while the PMIC is on, else the timer's time left; suspend is refused while on or pending."""

    def __init__(self, length_ms=30000):
        self.length, self.on, self.expires, self.ws_active = length_ms, False, None, False

    def enable(self, t):
        self.expires = None
        self.on = self.ws_active = True

    def disable(self, t):
        self.on = False
        if self.length:
            self.expires = t + self.length / 1000.0
        else:
            self.ws_active = False

    def tick(self, t):
        if self.expires is not None and t >= self.expires:
            self.expires, self.ws_active = None, False

    def timeout_ms(self, t):
        self.tick(t)
        if self.on:
            return self.length
        return max(0, int(round((self.expires - t) * 1000))) if self.expires is not None else 0

    def refuses(self, t):
        self.tick(t)
        return self.on or self.expires is not None


class SuspendWaitWithNoHold(unittest.TestCase):
    """The suspend helper's wait against the G2194 model: with vpdd_length 0 an update in flight reads 0, so
    the wait follows the PMIC's wakeup source to the update's end instead of giving up after 2.5 s."""

    def setUp(self):
        self.d = tempfile.mkdtemp(prefix="omk-qw-wait-")
        self.sys = os.path.join(self.d, "sys")
        self.dev = os.path.join(self.sys, "bus", "i2c", "devices", "1-0048")
        os.makedirs(self.dev)

    def tearDown(self):
        shutil.rmtree(self.d, ignore_errors=True)

    def wait(self, pmic, updates):
        """epd_pmic_wait from t=0 with `updates` [(start, seconds)] driven on the model; returns (waited, t at
        the end, whether a suspend written then would be refused)."""
        m = load_root({"OMK_SYSFS": self.sys})
        clk = [0.0]
        tmo, ws = os.path.join(self.dev, "vpdd_timeout_ms"), os.path.join(self.d, "ws_active_time_ms")
        put(os.path.join(self.dev, "vpdd_length"), "%d\n" % pmic.length)
        real_read = m.read

        ended = set()

        def drive():
            for i, (start, dur) in enumerate(updates):
                if i in ended:
                    continue
                if start <= clk[0] < start + dur and not pmic.on:
                    pmic.enable(start)
                elif clk[0] >= start + dur:
                    if not pmic.on:
                        pmic.enable(start)
                    pmic.disable(start + dur)
                    ended.add(i)

        def fake_read(path, default=""):
            drive()
            if path == tmo:
                return str(pmic.timeout_ms(clk[0]))
            if path == ws:
                pmic.tick(clk[0])
                return "1500" if pmic.ws_active else "0"
            return real_read(path, default)

        def fake_sleep(s):
            clk[0] += max(0.0, s)

        m.read = fake_read
        m.pmic_timer = lambda: tmo
        m.pmic_wakeup_source = lambda timer: ws
        with mock.patch.object(m.time, "sleep", fake_sleep), \
                mock.patch.object(m.time, "monotonic", lambda: clk[0]):
            drive()
            waited = m.epd_pmic_wait(60)
        drive()
        return waited, round(clk[0], 2), pmic.refuses(clk[0])

    def test_an_update_in_flight_with_no_hold_is_waited_out(self):
        pmic = G2194(length_ms=0)
        waited, t, refused = self.wait(pmic, [(0.0, 4.0)])   # a 4 s full refresh, started at 0
        self.assertGreaterEqual(t, 4.0, "the wait gave up while the update still ran")
        self.assertLess(t, 4.5)
        self.assertFalse(refused)

    def test_the_engines_hold_is_still_followed(self):
        pmic = G2194(length_ms=30000)
        waited, t, refused = self.wait(pmic, [(0.0, 2.0)])
        self.assertGreaterEqual(t, 32.0)
        self.assertFalse(refused)

    def test_no_hold_before_the_last_update_ends_the_wait_with_it(self):
        # The sleep's order: the lock and sleep page drawn with the engine's 30 s hold (timer pending), the
        # hold set to 0, then the last update (the full refresh): its start deletes the timer, and the
        # suspend may start as it ends, 2 s later instead of 32 s.
        pmic = G2194(length_ms=30000)
        pmic.enable(0.0)
        pmic.disable(0.5)                # the sleep page's partial update: 30 s timer pending
        pmic.length = 0                  # panel-hold off
        waited, t, refused = self.wait(pmic, [(0.0, 2.0)])
        self.assertLess(t, 3.0)
        self.assertFalse(refused)


class ProfilesUseTheWholeRange(unittest.TestCase):
    """Power R5: Saver may use 1.8 GHz (race to idle) and Performance has no 1.2 GHz floor, as stock."""

    def setUp(self):
        self.d = tempfile.mkdtemp(prefix="omk-qw-prof-")
        self.pol = os.path.join(self.d, "cpufreq", "policy0")
        for name, val in (("scaling_available_governors", "schedutil performance"), ("scaling_governor", "schedutil"),
                          ("cpuinfo_min_freq", "600000"), ("cpuinfo_max_freq", "1800000"),
                          ("scaling_min_freq", "600000"), ("scaling_max_freq", "1800000")):
            put(os.path.join(self.pol, name), val + "\n")
        self.m = load_root({"OMK_CPUFREQ_DIR": os.path.dirname(self.pol)})

    def tearDown(self):
        shutil.rmtree(self.d, ignore_errors=True)

    def test_the_table(self):
        for name in ("saver", "balanced", "performance"):
            self.assertEqual((self.m.PROFILES[name]["min"], self.m.PROFILES[name]["max"]), (600000, 1800000), name)
        # the other savings stay
        self.assertEqual(self.m.PROFILES["saver"]["wifi_powersave"], "on")
        self.assertEqual(self.m.PROFILES["saver"]["bluetooth"], "off")
        self.assertEqual(self.m.PROFILES["performance"]["wifi_powersave"], "off")

    def test_applied(self):
        isdir, listdir = os.path.isdir, os.listdir
        with mock.patch.object(self.m.os.path, "isdir", lambda p: False if p == "/sys/class/rfkill" else isdir(p)), \
                mock.patch.object(self.m.os, "listdir", lambda p: [] if p == "/sys/class/net" else listdir(p)), \
                contextlib.redirect_stdout(io.StringIO()):
            for name in ("saver", "performance"):
                self.m.cmd_profile(name)
                self.assertEqual(get(os.path.join(self.pol, "scaling_max_freq")), "1800000", name)
                self.assertEqual(get(os.path.join(self.pol, "scaling_min_freq")), "600000", name)


FAKE_CMDS = r'''#!/bin/sh
# a fake of %(name)s: logs the call; rmmod and modprobe edit the fake /proc/modules and sysfs
echo "%(name)s $*" >> "$QW_LOG"
case "%(name)s $1" in
  "rmmod iw61x_sdw61x") grep -v '^iw61x_sdw61x ' "$OMK_PROC/modules" > "$OMK_PROC/m.new"; mv "$OMK_PROC/m.new" "$OMK_PROC/modules"
                        rm -rf "$OMK_SYSFS/class/net/wlan0" "$OMK_SYSFS/class/ieee80211/mwiphy0" ;;
  "rmmod btnxpuart") grep -v '^btnxpuart ' "$OMK_PROC/modules" > "$OMK_PROC/m.new"; mv "$OMK_PROC/m.new" "$OMK_PROC/modules"
                     rm -rf "$OMK_SYSFS/class/rfkill/rfkill1" ;;
  "modprobe iw61x_sdw61x") echo "iw61x_sdw61x 1 0 - Live" >> "$OMK_PROC/modules"
                           mkdir -p "$OMK_SYSFS/class/net/wlan0/wireless" "$OMK_SYSFS/class/ieee80211/mwiphy0"
                           echo 0x1003 > "$OMK_SYSFS/class/net/wlan0/flags" ;;
  "modprobe btnxpuart") echo "btnxpuart 1 0 - Live" >> "$OMK_PROC/modules"; mkdir -p "$OMK_SYSFS/class/rfkill/rfkill1"
                        echo bluetooth > "$OMK_SYSFS/class/rfkill/rfkill1/type"; echo 0 > "$OMK_SYSFS/class/rfkill/rfkill1/soft" ;;
  "iw phy") cat "$QW_WOWLAN" ;;
  "iw dev") case "$3 $4" in
              "set power_save") echo "$5" > "$QW_LOG.ps" ;;
              "get power_save") echo "Power save: $(cat "$QW_LOG.ps" 2>/dev/null || echo on)" ;;
            esac ;;
  "systemd-run "*) exit 1 ;;
  "btmgmt --index") echo "hci0 Set Powered complete, settings: $([ "$3 $4" = "power on" ] && echo 'powered ')bondable ssp" ;;
esac
exit 0
'''


# cmd_suspend in a process of its own, the sleep faked, stopped by SIGTERM during the wait before the suspend (a
# session restart or a deploy stops the display daemon's cgroup, its helper with it): argv ROOT_SRC LOG
STOPPED_HELPER = r'''import importlib.machinery, importlib.util, os, signal, sys, time
loader = importlib.machinery.SourceFileLoader("omkroot_stopped", sys.argv[1])
m = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
loader.exec_module(m)
m.RADIOS_WAIT_S = 1
log = sys.argv[2]


def note(what):
    with open(log, "a") as f:
        f.write(what + "\n")


real_read = m.read
fixed = {"/sys/power/state": "freeze mem", "/sys/power/wake_lock": ""}
m.read = lambda p, d="": fixed[p] if p in fixed else real_read(p, d)
m.wake_guard = lambda *a, **k: [("wakeup", "enabled")]
m.wake_restore = lambda g: note("RESTORE")
m.marker_lock = lambda s: None
m.marker_unlock = lambda lk: None
m.pen_charger_guard = lambda *a: None


def stopped(wake_after, guard):
    note("SUSPEND")
    os.kill(os.getpid(), signal.SIGTERM)
    time.sleep(10)
    note("NOT STOPPED")
    return {}


m.suspend_loop = stopped
m.cmd_suspend(["--owner"])
'''


class RadiosAroundTheSleep(unittest.TestCase):
    """Power R4: with Wake on LAN off, btnxpuart out, then wlan0 down and iw61x_sdw61x out before the sleep
    (reMarkable's sleep-wifi.sh), both back after it (Wi-Fi first) with the profile's Wi-Fi power save and a
    Bluetooth soft block put back; with Wake on LAN armed nothing is touched."""

    def setUp(self):
        self.d = tempfile.mkdtemp(prefix="omk-qw-radio-")
        self.sys, self.proc = os.path.join(self.d, "sys"), os.path.join(self.d, "proc")
        self.log, self.wowlan = os.path.join(self.d, "calls.log"), os.path.join(self.d, "wowlan")
        put(os.path.join(self.proc, "modules"), "iw61x_sdw61x 1 0 - Live\niw61x_mlan 1 1 - Live\nbtnxpuart 1 0 - Live\n")
        os.makedirs(os.path.join(self.sys, "class", "net", "wlan0", "wireless"))
        put(os.path.join(self.sys, "class", "net", "wlan0", "flags"), "0x1003\n")
        os.makedirs(os.path.join(self.sys, "class", "ieee80211", "mwiphy0"))
        put(os.path.join(self.sys, "class", "rfkill", "rfkill1", "type"), "bluetooth\n")
        put(os.path.join(self.sys, "class", "rfkill", "rfkill1", "soft"), "1\n")
        put(self.wowlan, "WoWLAN is disabled.\n")
        put(os.path.join(self.d, "state", "session.conf"), "OMK_POWER_PROFILE=performance\n")
        self.bin = os.path.join(self.d, "bin")
        for name in ("rmmod", "modprobe", "ip", "iw", "systemd-run", "btmgmt"):
            put(os.path.join(self.bin, name), FAKE_CMDS % {"name": name})
            os.chmod(os.path.join(self.bin, name), 0o755)
        self.env = {"OMK_SYSFS": self.sys, "OMK_PROC": self.proc, "OMK_RADIOS_STATE": os.path.join(self.d, "radios.json"),
                    "OMK_STATE_DIR": os.path.join(self.d, "state"), "QW_LOG": self.log,
                    "QW_WOWLAN": self.wowlan, "PATH": self.bin + os.pathsep + os.environ.get("PATH", ""),
                    "OMK_WIFI_PS_LOCK": os.path.join(self.d, "omarchy-wifi-powersave.lock"),
                    "OMK_WIFI_PS_SLEEP": os.path.join(self.d, "run", "wifi-ps-sleep.json"),
                    "OMK_WIFI_PS_DEV": os.path.join(self.d, "run", "dev-wifi-ps-sleep"),
                    "OMK_BT_SLEEP_DEV": os.path.join(self.d, "run", "dev-bt-sleep")}
        self.ps("off")   # Performance's value (setUp's profile)
        self.patch = mock.patch.dict(os.environ, self.env)
        self.patch.start()
        self.m = load_root(self.env)
        self.m.RADIOS_WAIT_S = 1

    def tearDown(self):
        self.patch.stop()
        shutil.rmtree(self.d, ignore_errors=True)

    def calls(self):
        try:
            with open(self.log) as f:
                return [ln.strip() for ln in f if not ln.startswith("iw phy") and " get power_save" not in ln]
        except OSError:
            return []

    def ps(self, value=None):
        """The fake radio's power save: set VALUE (another writer, such as upstream's charger rule), or read it."""
        if value is not None:
            put(self.log + ".ps", value + "\n")
        return get(self.log + ".ps")

    def profile(self, name):
        put(os.path.join(self.d, "state", "session.conf"), "OMK_POWER_PROFILE=%s\n" % name)

    def suspend(self, at_suspend=None):
        """cmd_suspend with the sleep itself faked: the log gets SUSPEND where the kernel would sleep (and
        AT_SUSPEND, a function, runs there)."""
        m = self.m
        real_read = m.read
        fixed = {"/sys/power/state": "freeze mem", "/sys/power/wake_lock": ""}
        m.read = lambda p, d="": fixed[p] if p in fixed else real_read(p, d)
        m.wake_guard = lambda *a, **k: []
        m.wake_restore = lambda g: None
        m.marker_lock = lambda s: None
        m.marker_unlock = lambda lk: None
        m.pen_charger_guard = lambda *a: None

        def fake_loop(wake_after, guard):
            with open(self.log, "a") as f:
                f.write("SUSPEND\n")
            if at_suspend:
                at_suspend()
            return {}
        m.suspend_loop = fake_loop
        out = io.StringIO()
        with mock.patch.dict(os.environ, {"OMK_SUSPEND_ANY": "1"}), contextlib.redirect_stdout(out):
            m.cmd_suspend(["--owner"])
        return json.loads(out.getvalue())

    def test_wake_on_lan_off_unloads_in_stocks_order_and_reloads_after(self):
        res = self.suspend()
        calls = self.calls()
        self.assertEqual(calls[:4], ["rmmod btnxpuart", "ip link set wlan0 down", "rmmod iw61x_sdw61x", "SUSPEND"], calls)
        # the reload in the background as reMarkable does (systemd-run); this fake refuses it, so it runs here
        self.assertTrue(calls[4].startswith("systemd-run --no-block --collect --quiet --unit omarkable-radios-reload-")
                        and calls[4].endswith(" radios-reload"), calls)
        self.assertEqual(calls[5:], ["modprobe iw61x_sdw61x", "iw dev wlan0 set power_save off", "modprobe btnxpuart"])
        self.assertEqual(res["radios"]["unloaded"], ["btnxpuart", "iw61x_sdw61x"])
        # Bluetooth was off (soft blocked) before the sleep: it is off again after the reload
        self.assertEqual(get(os.path.join(self.sys, "class", "rfkill", "rfkill1", "soft")), "1")
        self.assertIn("iw61x_mlan", get(os.path.join(self.proc, "modules")))   # its wake filters stay
        self.assertFalse(os.path.exists(self.env["OMK_RADIOS_STATE"]))

    def test_a_driver_that_does_not_load_again_is_kept_for_the_next_wake(self):
        fake = os.path.join(self.bin, "modprobe")
        with open(fake) as f:
            body = f.read()
        put(fake, body.replace('echo "modprobe $*" >> "$QW_LOG"',
                               'echo "modprobe $*" >> "$QW_LOG"; [ "$1" = btnxpuart ] && [ -e "$QW_LOG.btfail" ] && exit 1'))
        os.chmod(fake, 0o755)
        put(self.log + ".btfail", "")
        with mock.patch.object(self.m.time, "sleep", lambda s: None):
            self.suspend()
        self.assertEqual(self.calls().count("modprobe btnxpuart"), 2)   # tried twice
        with open(self.env["OMK_RADIOS_STATE"]) as f:
            self.assertEqual(json.load(f)["unloaded"], ["btnxpuart"])
        os.unlink(self.log + ".btfail")
        os.unlink(self.log)
        self.suspend()   # the next sleep's wake loads it
        self.assertIn("modprobe btnxpuart", self.calls())
        self.assertIn("btnxpuart", get(os.path.join(self.proc, "modules")))
        self.assertFalse(os.path.exists(self.env["OMK_RADIOS_STATE"]))

    def test_wake_on_lan_armed_keeps_both(self):
        """Both drivers stay, and Wi-Fi power save is on for the sleep whatever the profile (Performance: off)
        or upstream's charger rule left; the profile's value is back at the wake."""
        put(self.wowlan, "WoWLAN is enabled:\n * wake up on magic packet\n")
        res = self.suspend()
        self.assertEqual(self.calls(), ["iw dev wlan0 set power_save on", "SUSPEND", "iw dev wlan0 set power_save off"])
        self.assertEqual(res["radios"]["unloaded"], [])
        self.assertEqual(res["wifi_ps"], {"want": "on", "before": {"wlan0": "off"}, "sleep": {"wlan0": "on"},
                                          "resets": 0, "wake": {"wlan0": "off"}})
        self.assertFalse(os.path.exists(self.env["OMK_WIFI_PS_SLEEP"]))

    def test_last_nights_sleep_balanced_after_upstreams_charger_rule(self):
        """2026-12-30: Balanced (power save on), then the charger went in and upstream's rule turned it off; the
        8.6 h Wake-on-LAN sleep ran with it off (0.49 W asleep against 89 mW). Now the sleep has it on."""
        put(self.wowlan, "WoWLAN is enabled:\n * wake up on magic packet\n")
        self.profile("balanced")
        self.ps("off")   # upstream's omarchy-network-wifi-powersave auto at the plug-in
        res = self.suspend()
        self.assertEqual(self.calls(), ["iw dev wlan0 set power_save on", "SUSPEND"])
        self.assertEqual(res["wifi_ps"]["sleep"], {"wlan0": "on"})
        self.assertEqual(self.ps(), "on")

    def test_wake_on_lan_off_sets_no_power_save_for_the_sleep(self):
        self.profile("balanced")
        res = self.suspend()
        calls = self.calls()
        self.assertNotIn("iw dev wlan0 set power_save on", calls[:calls.index("SUSPEND")])   # the driver is out
        self.assertIsNone(res["wifi_ps"])

    def test_the_benchs_developer_value_is_used_for_the_sleep(self):
        """tools/bench/battery's A/B (wifi_ps=off) writes the developer file: that sleep runs with it off."""
        put(self.wowlan, "WoWLAN is enabled:\n * wake up on magic packet\n")
        self.profile("balanced")
        self.ps("on")
        put(self.env["OMK_WIFI_PS_DEV"], "off\n")
        self.suspend()
        self.assertEqual(self.calls(), ["iw dev wlan0 set power_save off", "SUSPEND", "iw dev wlan0 set power_save on"])

    # --- the sleep gap bench's Bluetooth hook (lane sleepgap2): /run/omarkable/dev-bt-sleep product|up ---
    def bt_soft(self):
        return get(os.path.join(self.sys, "class", "rfkill", "rfkill1", "soft"))

    def bt_hook(self, word):
        put(self.env["OMK_BT_SLEEP_DEV"], word + "\n")
        self.m.DEV_HOOK_UIDS = (0, os.getuid())   # the test's own files count as root's

    def test_no_bt_hook_is_todays_sleep(self):
        """Without the file (or with product) a Wake-on-LAN sleep is today's: no Bluetooth command, no new key."""
        put(self.wowlan, "WoWLAN is enabled:\n * wake up on magic packet\n")
        for word in (None, "product"):
            if word:
                self.bt_hook(word)
            os.path.exists(self.log) and os.unlink(self.log)
            res = self.suspend()
            self.assertEqual(self.calls(), ["iw dev wlan0 set power_save on", "SUSPEND", "iw dev wlan0 set power_save off"])
            self.assertNotIn("bt_sleep", res)
            self.assertEqual(self.bt_soft(), "1")

    def test_bt_hook_up_powers_the_controller_for_the_sleep_and_blocks_it_again(self):
        """up: with Wake on LAN armed and Bluetooth soft-blocked, unblocked and powered on right before the
        sleep, so btnxpuart's own suspend step can sleep the core; blocked again at the wake."""
        put(self.wowlan, "WoWLAN is enabled:\n * wake up on magic packet\n")
        self.bt_hook("up")
        seen = []
        res = self.suspend(at_suspend=lambda: seen.append(self.bt_soft()))
        self.assertEqual(seen, ["0"])
        self.assertEqual(self.calls(), ["iw dev wlan0 set power_save on", "btmgmt --index 0 power on", "SUSPEND",
                                        "iw dev wlan0 set power_save off"])
        self.assertEqual(self.bt_soft(), "1")
        self.assertEqual(res["bt_sleep"]["done"], "powered on")
        self.assertEqual(res["bt_sleep"]["back"], {"rfkill1": "1"})
        self.assertEqual(res["radios"]["unloaded"], [])

    def test_bt_hook_is_put_back_when_the_sleep_fails(self):
        put(self.wowlan, "WoWLAN is enabled:\n * wake up on magic packet\n")
        self.bt_hook("up")

        def boom():
            raise SystemExit(1)
        with self.assertRaises(SystemExit):
            self.suspend(at_suspend=boom)
        self.assertEqual(self.bt_soft(), "1")

    def test_bt_hook_leaves_bluetooth_he_has_on_alone(self):
        put(self.wowlan, "WoWLAN is enabled:\n * wake up on magic packet\n")
        put(os.path.join(self.sys, "class", "rfkill", "rfkill1", "soft"), "0\n")
        self.bt_hook("up")
        res = self.suspend()
        self.assertNotIn("btmgmt --index 0 power on", self.calls())
        self.assertEqual(self.bt_soft(), "0")
        self.assertEqual(res["bt_sleep"]["done"], "skipped: bluetooth already on")

    def test_bt_hook_with_wake_on_lan_off_is_stocks_unload_only(self):
        self.bt_hook("up")
        res = self.suspend()
        calls = self.calls()
        self.assertEqual(calls[:4], ["rmmod btnxpuart", "ip link set wlan0 down", "rmmod iw61x_sdw61x", "SUSPEND"])
        self.assertFalse([c for c in calls if c.startswith("btmgmt")], calls)
        self.assertTrue(res["bt_sleep"]["done"].startswith("skipped"))

    def test_bt_hook_must_be_roots_and_a_known_word(self):
        put(self.wowlan, "WoWLAN is enabled:\n * wake up on magic packet\n")
        self.bt_hook("on")   # not a word of the hook
        self.assertNotIn("bt_sleep", self.suspend())
        if os.getuid() != 0:
            self.bt_hook("up")
            self.m.DEV_HOOK_UIDS = (0,)   # the file is the test user's, not root's
            os.unlink(self.log)
            self.assertNotIn("bt_sleep", self.suspend())
            self.assertNotIn("btmgmt --index 0 power on", self.calls())
        self.assertEqual(self.bt_soft(), "1")

    def test_upstreams_rule_during_the_sleep_is_undone_right_before_the_suspend(self):
        """A charger change during the panel's wait (or a dark wake for the Marker or the battery care) runs
        upstream's rule again: power save is set on again right before the write to /sys/power/state."""
        m = self.m
        m._WIFI_PS.update(want="on", before={"wlan0": "on"}, sleep={"wlan0": "on"}, resets=0)
        seen = []

        def pmic_wait(*a, **k):
            self.ps("off")   # upstream's run during the wait
            return 0.0
        real_read = m.read
        m.read = lambda p, d="": "" if p == "/sys/power/wake_lock" else real_read(p, d)
        m.epd_pmic_wait = pmic_wait
        m.usb_sleep_ready = lambda s: None
        m.wake_counts = lambda s: {}
        m.abort_wait = lambda s: None
        m.write_once = lambda path, value: seen.append((path, value, self.ps())) or True
        m.suspend_guarded(0, [])
        self.assertEqual(seen, [("/sys/power/state", "mem", "on")])
        self.assertEqual(m._WIFI_PS["resets"], 1)

    def reapply(self, passes=(0,)):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.m.cmd_wifi_ps_reapply(passes)
        return json.loads(out.getvalue())

    def test_a_charger_change_puts_the_profiles_value_back(self):
        """99-omarkable-wifi-powersave.rules runs wifi-ps-reapply after upstream's rule turned it off."""
        for prof, want in (("balanced", "on"), ("saver", "on"), ("performance", "off")):
            self.profile(prof)
            self.ps("off")
            res = self.reapply((0, 0))
            self.assertEqual(self.ps(), want, prof)
            self.assertEqual(res["wifi_powersave"][-1], {"want": want, "wifi": {"wlan0": want}}, prof)

    def test_the_reapply_waits_for_upstreams_run(self):
        """Upstream's script holds its lock for its whole run: the re-apply goes after it, never before."""
        import fcntl
        import threading
        self.profile("balanced")
        self.ps("on")
        fd = os.open(self.env["OMK_WIFI_PS_LOCK"], os.O_WRONLY | os.O_CREAT)
        fcntl.flock(fd, fcntl.LOCK_EX)

        def upstream():
            time.sleep(0.5)
            self.ps("off")
            os.close(fd)
        th = threading.Thread(target=upstream)
        th.start()
        self.reapply((0.1,))
        th.join()
        self.assertEqual(self.ps(), "on")

    def test_a_reapply_during_a_wake_on_lan_sleep_keeps_it_on(self):
        self.profile("performance")
        self.ps("off")
        put(self.env["OMK_WIFI_PS_SLEEP"], json.dumps({"pid": os.getppid(), "start": None}))
        self.reapply()
        self.assertEqual(self.ps(), "on")
        p = subprocess.Popen(["true"])
        p.wait()   # a helper that has ended: its record no longer counts
        put(self.env["OMK_WIFI_PS_SLEEP"], json.dumps({"pid": p.pid, "start": None}))
        self.reapply()
        self.assertEqual(self.ps(), "off")

    def test_the_udev_rule_runs_after_upstreams(self):
        rules = os.path.join(REPO, "full", "overlay", "etc", "udev", "rules.d")
        name = "99-omarkable-wifi-powersave.rules"
        with open(os.path.join(rules, name)) as f:
            rule = " ".join(ln.strip().rstrip("\\") for ln in f if not ln.startswith("#"))
        self.assertEqual(sorted(["99-omarchy-wifi-powersave.rules", name])[-1], name)   # udev's order: after it
        for key in ('ACTION=="change"', 'SUBSYSTEM=="power_supply"', 'ATTR{type}=="Mains|USB*"'):
            self.assertIn(key, rule)
        self.assertIn('RUN+="/usr/bin/systemd-run --no-block --collect --quiet '
                      '/usr/local/bin/omarkable-settings-root wifi-ps-reapply"', rule)
        up = os.path.join(REPO, "upstream", "omarchy", "etc", "udev", "rules.d", "99-omarchy-wifi-powersave.rules")
        if os.path.exists(up):   # the same events as upstream's rule (the submodule checked out)
            with open(up) as f:
                self.assertIn('ATTR{type}=="Mains|USB*"', f.read())

    def test_a_stop_signal_after_the_unload_still_loads_them_again(self):
        """A session restart or a deploy stops the display daemon's cgroup while its helper waits for the
        suspend (the panel's power IC, up to a minute): the helper gets SIGTERM with both drivers out. Its way
        out still loads them again and puts the wake sources back. Before, SIGTERM's default action ended it
        there: the tablet stayed awake with no Wi-Fi and no Bluetooth, and the next sleep could not arm Wake
        on LAN (no Wi-Fi interface) until another sleep and wake."""
        drv = os.path.join(self.d, "stopped.py")
        put(drv, STOPPED_HELPER)
        p = subprocess.run([sys.executable, drv, ROOT_SRC, self.log], capture_output=True, text=True, timeout=60,
                           env=dict(os.environ, OMK_SUSPEND_ANY="1"))
        calls = self.calls()
        self.assertEqual(calls[:4], ["rmmod btnxpuart", "ip link set wlan0 down", "rmmod iw61x_sdw61x", "SUSPEND"],
                         (calls, p.returncode, p.stderr[-400:]))
        self.assertEqual(p.returncode, 128 + signal.SIGTERM, (p.returncode, p.stderr[-400:]))
        self.assertIn("RESTORE", calls)
        self.assertEqual(calls[-3:], ["modprobe iw61x_sdw61x", "iw dev wlan0 set power_save off", "modprobe btnxpuart"],
                         calls)
        self.assertIn("iw61x_sdw61x", get(os.path.join(self.proc, "modules")))
        self.assertIn("btnxpuart", get(os.path.join(self.proc, "modules")))
        self.assertFalse(os.path.exists(self.env["OMK_RADIOS_STATE"]))

    def test_a_stop_signal_with_wake_on_lan_armed_unloads_no_driver_and_puts_power_save_back(self):
        put(self.wowlan, "WoWLAN is enabled:\n * wake up on magic packet\n")
        drv = os.path.join(self.d, "stopped.py")
        put(drv, STOPPED_HELPER)
        p = subprocess.run([sys.executable, drv, ROOT_SRC, self.log], capture_output=True, text=True, timeout=60,
                           env=dict(os.environ, OMK_SUSPEND_ANY="1"))
        self.assertEqual(p.returncode, 128 + signal.SIGTERM, (p.returncode, p.stderr[-400:]))
        self.assertEqual(self.calls(), ["iw dev wlan0 set power_save on", "SUSPEND", "RESTORE",
                                        "iw dev wlan0 set power_save off"])
        self.assertFalse(os.path.exists(self.env["OMK_WIFI_PS_SLEEP"]))

    def test_wifi_switched_off_by_its_owner_stays_loaded(self):
        put(os.path.join(self.sys, "class", "net", "wlan0", "flags"), "0x1002\n")
        res = self.suspend()
        self.assertNotIn("rmmod iw61x_sdw61x", self.calls())
        self.assertEqual(res["radios"]["unloaded"], ["btnxpuart"])

    def test_bluetooth_not_loaded_is_left_alone(self):
        put(os.path.join(self.proc, "modules"), "iw61x_sdw61x 1 0 - Live\n")
        self.suspend()
        self.assertNotIn("rmmod btnxpuart", self.calls())
        self.assertNotIn("modprobe btnxpuart", self.calls())


def modern_bash():
    for b in ("/opt/homebrew/bin/bash", "/usr/local/bin/bash", "/usr/bin/bash", "/bin/bash"):
        if os.path.exists(b):
            v = subprocess.run([b, "-c", "echo ${BASH_VERSINFO[0]}${BASH_VERSINFO[1]}"], capture_output=True,
                               text=True).stdout.strip()
            if v.isdigit() and int(v) >= 51:
                return b
    return None


class SupervisorWaits(unittest.TestCase):
    """Power R6: the session supervisor (omarkable-session-booted) waits on sway, the bridge and seatd
    instead of waking every second for a `sleep 1` and three kill -0; it still reacts to each one's end."""

    def setUp(self):
        self.bash = modern_bash()
        if not self.bash:
            self.skipTest("no bash 5.1 or newer")
        self.d = tempfile.mkdtemp(prefix="omk-qw-sup-")
        with open(BOOTED) as f:
            lines = f.read().splitlines()
        start = max(i for i, ln in enumerate(lines) if ln.startswith("while :; do"))
        end = next(i for i in range(start, len(lines)) if lines[i] == "done")
        self.loop = "\n".join(lines[start:end + 1])
        bindir = os.path.join(self.d, "bin")
        put(os.path.join(bindir, "sleep"), '#!/bin/sh\necho "sleep $*" >> "%s/sleeps"\nexec /bin/sleep "$@"\n' % self.d)
        os.chmod(os.path.join(bindir, "sleep"), 0o755)
        self.out = os.path.join(self.d, "out")
        child = "python3 -c 'import sys, time; time.sleep(30); sys.exit(int(sys.argv[1]))'"
        self.script = os.path.join(self.d, "sup.sh")
        put(self.script, "\n".join([
            "set -u", 'log() { echo "LOG $*" >> "%s"; }' % self.out, "trap 'exit 143' INT TERM",
            'PATH="%s:$PATH"' % bindir, "pids=()",
            "%s 0 & pids+=($!); echo $! > %s/seatd" % (child, self.d),
            "%s 0 & sway_pid=$!; echo $! > %s/sway" % (child, self.d),
            "%s 0 & panel_pid=$!; echo $! > %s/panel" % (child, self.d),
            self.loop, ""]))
        self.kids = []

    def tearDown(self):
        for n in ("seatd", "sway", "panel"):
            try:
                os.kill(int(get(os.path.join(self.d, n))), signal.SIGKILL)
            except (OSError, ValueError):
                pass
        shutil.rmtree(self.d, ignore_errors=True)

    def run_until(self, victim, sig=signal.SIGKILL):
        p = subprocess.Popen([self.bash, self.script])
        for _ in range(100):
            if all(os.path.exists(os.path.join(self.d, n)) for n in ("seatd", "sway", "panel")):
                break
            time.sleep(0.05)
        time.sleep(2.5)
        t0 = time.monotonic()
        os.kill(int(get(os.path.join(self.d, victim))), sig)
        rc = p.wait(timeout=5)
        return rc, time.monotonic() - t0

    def test_the_bridges_end_is_seen_at_once_with_no_poll(self):
        rc, took = self.run_until("panel")
        self.assertEqual(rc, 1)
        self.assertIn("LOG panel bridge exited", get(self.out))
        self.assertLess(took, 0.5)
        self.assertFalse(os.path.exists(os.path.join(self.d, "sleeps")),
                         "the supervisor polled with sleep: %s" % (os.path.exists(os.path.join(self.d, "sleeps")) and
                                                                   get(os.path.join(self.d, "sleeps"))))

    def test_seatd_and_sway(self):
        rc, _ = self.run_until("seatd")
        self.assertEqual(rc, 1)
        self.assertIn("LOG seatd exited", get(self.out))
        os.unlink(self.out)
        rc, _ = self.run_until("sway", signal.SIGTERM)
        self.assertEqual(rc, 1)
        self.assertIn("LOG sway exited", get(self.out))

    def test_a_clean_sway_exit_ends_the_session_cleanly(self):
        with open(self.script) as f:
            body = f.read()
        put(self.script, body.replace("time.sleep(30); sys.exit(int(sys.argv[1]))' 0 & sway_pid",
                                      "time.sleep(1); sys.exit(int(sys.argv[1]))' 0 & sway_pid"))
        rc = subprocess.run([self.bash, self.script], timeout=10).returncode
        self.assertEqual(rc, 0)
        self.assertIn("LOG sway exited (0)", get(self.out))


FULL_SESSION = os.path.join(REPO, "full", "overlay", "usr", "lib", "omarkable", "full", "session")


class FullSessionSupervisorWaits(unittest.TestCase):
    """Power R6 for full mode (tablet session 2026-12-30): the full-mode supervisor is
    full/overlay/usr/lib/omarkable/full/session's watch_desktop, not omarkable-session-booted, and it still
    woke every 2 s for three kill -0 and a forked `sleep 2`. It now waits on the bridge, sway and seatd
    (wait -n) with the same logs and exit codes. Runs the real functions as /bin/sh does on the tablet
    (bash in POSIX mode)."""

    def setUp(self):
        self.bash = modern_bash()
        if not self.bash:
            self.skipTest("no bash 5.1 or newer")
        self.d = tempfile.mkdtemp(prefix="omk-fix4-sup-")
        with open(FULL_SESSION) as f:
            lines = f.read().splitlines()
        start = next(i for i, ln in enumerate(lines) if ln.startswith("power_request() {"))
        end = max(i for i, ln in enumerate(lines) if ln == "watch_desktop")
        body = "\n".join(lines[start:end + 1])
        bindir = os.path.join(self.d, "bin")
        for name, text in (("sleep", 'echo "sleep $*" >> "%s/sleeps"\nexec /bin/sleep "$@"\n' % self.d),
                           ("systemctl", 'echo "systemctl $*" >> "%s/calls"\n' % self.d),
                           ("sync", ":\n")):
            put(os.path.join(bindir, name), "#!/bin/sh\n" + text)
            os.chmod(os.path.join(bindir, name), 0o755)
        os.makedirs(os.path.join(self.d, "state", "requests"))
        self.out = os.path.join(self.d, "out")
        child = "python3 -c 'import sys, time; time.sleep(float(sys.argv[2])); sys.exit(int(sys.argv[1]))'"
        self.script = os.path.join(self.d, "sup.sh")
        put(self.script, "\n".join([
            "set -u", 'log() { echo "LOG $*" >> "%s"; }' % self.out, 'die() { log "error: $*"; exit 1; }',
            "trap 'exit 143' INT TERM HUP", 'PATH="%s:$PATH"' % bindir, 'STATE="%s/state"' % self.d,
            "%s 0 30 & SEATD_PID=$!; echo $! > %s/seatd" % (child, self.d),
            "%s 0 30 & SWAY_PID=$!; echo $! > %s/sway" % (child, self.d),
            "%s 0 30 & PANEL_PID=$!; echo $! > %s/panel" % (child, self.d),
            # an unrelated child (the boot cache warm-up) ends on its own: the watch goes on
            "%s 0 0.3 & WARM_PID=$!" % child,
            body, ""]))

    def tearDown(self):
        for n in ("seatd", "sway", "panel"):
            try:
                os.kill(int(get(os.path.join(self.d, n))), signal.SIGKILL)
            except (OSError, ValueError):
                pass
        shutil.rmtree(self.d, ignore_errors=True)

    def run_until(self, victim, sig=signal.SIGKILL, before=None):
        p = subprocess.Popen([self.bash, "--posix", self.script])
        for _ in range(100):
            if all(os.path.exists(os.path.join(self.d, n)) for n in ("seatd", "sway", "panel")):
                break
            time.sleep(0.05)
        time.sleep(2.5)
        if before:
            before()
        t0 = time.monotonic()
        os.kill(int(get(os.path.join(self.d, victim))), sig)
        rc = p.wait(timeout=5)
        took = time.monotonic() - t0
        for n in ("seatd", "sway", "panel"):
            try:
                os.kill(int(get(os.path.join(self.d, n))), signal.SIGKILL)
            except (OSError, ValueError):
                pass
        return rc, took

    def no_poll(self):
        sleeps = os.path.join(self.d, "sleeps")
        self.assertFalse(os.path.exists(sleeps), "the supervisor polled: %s" % (os.path.exists(sleeps) and get(sleeps)))

    def test_the_bridges_end_is_seen_at_once_with_no_poll(self):
        rc, took = self.run_until("panel")
        self.assertEqual(rc, 1)
        self.assertIn("LOG error: panel bridge exited (137)", get(self.out))
        self.assertLess(took, 0.5)
        self.no_poll()

    def test_sway_and_seatd_keep_their_logs_and_codes(self):
        rc, took = self.run_until("sway", signal.SIGTERM)
        self.assertEqual(rc, 1)
        self.assertIn("LOG sway exited (143)", get(self.out))
        self.assertLess(took, 0.5)
        os.unlink(self.out)
        rc, took = self.run_until("seatd")
        self.assertEqual(rc, 1)
        self.assertIn("LOG error: seatd exited", get(self.out))
        self.assertLess(took, 0.5)
        self.no_poll()

    def test_a_power_request_is_still_done(self):
        rc, _ = self.run_until("sway", before=lambda: put(os.path.join(self.d, "state", "requests", "poweroff"), ""))
        self.assertEqual(rc, 0)
        self.assertIn("LOG poweroff requested in the session", get(self.out))
        self.assertIn("systemctl --no-block poweroff", get(os.path.join(self.d, "calls")))
        self.assertFalse(os.path.exists(os.path.join(self.d, "state", "requests", "poweroff")))


def load_display_tests():
    loader = importlib.machinery.SourceFileLoader("omk_test_display_qw", os.path.join(HERE, "test-display.py"))
    m = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
    loader.exec_module(m)
    return m


TD = load_display_tests()


class SleepEndsThePanelHold(unittest.TestCase):
    """Power R3, the display daemon's order: panel-hold off right before the sleep screen's full refresh (its
    last update), the bridge held after it, the suspend, then panel-hold restore at the wake before the wake
    draws anything (omarkable-grid wake, the bridge's release)."""
    setUp = TD.SleepLocksAndDimsTheLight.setUp
    tearDown = TD.SleepLocksAndDimsTheLight.tearDown
    light = TD.SleepLocksAndDimsTheLight.light
    daemon = TD.SleepLocksAndDimsTheLight.daemon
    calls = TD.SleepLocksAndDimsTheLight.calls

    def test_off_before_the_last_update_and_restore_before_the_wake_draws(self):
        bindir = os.path.join(self.d, "bin")
        put(os.path.join(bindir, "settings-root"),
            "#!/bin/sh\ncase \"$1\" in suspend) echo suspend >> %s; echo '{\"slept_s\": 1}';;"
            " panel-hold) echo \"panel-hold $2\" >> %s; echo '{}';; esac\n" % (self.log, self.log))
        os.chmod(os.path.join(bindir, "settings-root"), 0o755)
        dm = self.daemon()
        log = self.log

        def ctl(cmd, *a, **k):
            with open(log, "a") as f:
                f.write("ctl %s\n" % cmd)
        dm.ctl = ctl
        self.assertIsNone(dm.command("power-key"))
        calls = [c for c in self.calls(wait_for="swayidle") if c.startswith(("panel-hold", "ctl", "suspend", "grid"))]
        want = ["grid sleep", "panel-hold off", "ctl full", "ctl hold 900", "suspend", "panel-hold restore",
                "grid wake", "ctl release"]
        got = [c.split(" light=")[0] for c in calls]
        self.assertEqual([c for c in got if c in want][:len(want)], want, calls)


class Clock:
    """A virtual clock for the settings root's time module (monotonic, time, sleep); the rest is the real one."""

    def __init__(self, on_sleep=None):
        self.now, self.on_sleep = 1000.0, on_sleep

    def monotonic(self):
        return self.now

    def time(self):
        return 1798679411.0 + self.now

    def sleep(self, s):
        self.now += s
        if self.on_sleep:
            self.on_sleep()

    def __getattr__(self, name):
        return getattr(time, name)


class UsbChargeKernel:
    """The kernel's USB charging path on a virtual clock (omk7 6.12.49: chipidea udc.c and core.c, composite.c,
    usb/phy/phy.c, usbmisc_imx.c, fusb303b.c; checked against that source by the csverify review):
      - a gadget leaving the bus (soft_connect disconnect awake, or udc_suspend at the suspend while it is still
        connected) asks the PHY for 0 mA (composite_disconnect -> usb_gadget_vbus_draw(0)); the PHY notifies only
        with a BC1.2 charger type (SDP, DCP, CDP, ACA) and only when its stored maximum changes
        (usb_phy_set_charger_current), so a charger whose DCD timed out (type unknown) hears nothing;
      - every notice runs fusb303b's entry work ENTRY_S later: its safe 50 mA into the charger's input limit at
        once, a pending port read cancelled, a new read READ_S later (BC_LVL: `full` reads back);
      - at the suspend the notices already queued still run before the freeze; the port read never runs asleep
        (fusb303b_suspend cancels it; with read_survives, fusb303b suspended first, its timer fires that much
        later after the wake);
      - a power-lost resume notifies twice: the charger absent in the device resume phase, before userspace
        thaws (udc_resume; the PHY's stored maximum back to its default), and present again D_S after the thaw
        (ci_power_lost_work plus the BC1.2 detection, about 0.1 to 0.25 s for a DCP).
    `writes` is every soft_connect write with its time, `asleep` the limit each sleep ran at, `suspend_at` when."""
    SAFE, FULL, READ_S, DEFAULT_MA = 50000, 3075000, 1.0, 1500

    def __init__(self, sysfs, clock, d_s=0.2, power_lost=True, chg_type="DCP", entry_s=0.01, read_survives=False):
        self.limit_f = os.path.join(sysfs, "class", "power_supply", "max77963-charger", "current_max")
        self.clock, self.d_s, self.power_lost, self.chg_type = clock, d_s, power_lost, chg_type
        self.entry_s, self.read_survives, self.full = entry_s, read_survives, self.FULL
        self.on_bus, self.stored = True, self.DEFAULT_MA
        self.entries, self.read_at, self.asleep, self.writes, self.suspend_at = [], None, [], [], []

    def limit(self):
        return int(get(self.limit_f))

    def notice(self, at):
        self.entries.append(at)
        self.entries.sort()

    def vbus_draw(self, ma, at):
        if self.chg_type in ("SDP", "DCP", "CDP", "ACA") and self.stored != ma:
            self.stored = ma
            self.notice(at)

    def tick(self, horizon=None):
        now = self.clock.now if horizon is None else horizon
        while True:
            ev = []
            if self.entries and self.entries[0] <= now:
                ev.append((self.entries[0], 0))
            if self.read_at is not None and self.read_at <= now:
                ev.append((self.read_at, 1))
            if not ev:
                return
            t, kind = min(ev)
            if kind == 0:
                self.entries.pop(0)
                put(self.limit_f, "%d\n" % self.SAFE)
                self.read_at = t + self.READ_S
            else:
                put(self.limit_f, "%d\n" % self.full)
                self.read_at = None

    def soft_connect(self, what):
        self.writes.append((what, round(self.clock.now, 2)))
        if what == "disconnect" and self.on_bus:
            self.on_bus = False
            self.vbus_draw(0, self.clock.now + self.entry_s)
        elif what == "connect":
            self.on_bus = True

    def suspend(self):
        self.tick()
        self.suspend_at.append(self.clock.now)
        if self.on_bus:   # udc_suspend pulls a connected gadget
            self.vbus_draw(0, self.clock.now)
        self.tick(self.clock.now + 0.1)
        if self.entries:   # queued notices still run before the freeze
            put(self.limit_f, "%d\n" % self.SAFE)
            self.read_at, self.entries = self.entries[-1] + self.READ_S, []
        pending = None if self.read_at is None else max(0.0, self.read_at - self.clock.now)
        self.read_at = None
        self.asleep.append(self.limit())
        self.clock.now += 1200
        if self.read_survives and pending is not None:
            self.read_at = self.clock.now + pending
        if self.power_lost:
            self.notice(self.clock.now - 0.05)
            self.stored = self.DEFAULT_MA
            self.tick()
            self.notice(self.clock.now + self.d_s)
        return self.asleep[-1]


class TestDeadline(BaseException):
    """A test of the sleep path ran past its deadline of real time (a wait with no cap): it fails, the suite
    goes on. A BaseException, so the helper's own `except Exception` (never a reason not to sleep) lets it by."""


class Killed(BaseException):
    """A stop signal with no handler of the helper's own: the process would end there (the test's stand-in)."""


class ChargerLimitThroughTheSleep(unittest.TestCase):
    """chargesleep: asleep on a charger the tablet kept charging at fusb303b's safe 50 mA (night1: 9 mA into
    the pack against 1299 mA awake). The helper takes the gadget off the bus right before the suspend (after
    the panel's power IC is off) and waits for the port's renegotiation, so the sleep starts at the full limit;
    after the wake, an abort or a stop signal the gadget is back and the port read again. The real suspend path
    (cmd_suspend, suspend_loop, suspend_guarded) runs on the virtual clock against UsbChargeKernel."""
    DEADLINE_S = 20

    def setUp(self):
        self.d = tempfile.mkdtemp(prefix="omk-qw-usb-")
        self.sys = os.path.join(self.d, "sys")
        ps = os.path.join(self.sys, "class", "power_supply", "max77963-charger")
        put(os.path.join(ps, "type"), "USB\n")
        put(os.path.join(ps, "online"), "1\n")
        put(os.path.join(ps, "current_max"), "3075000\n")
        self.udc = os.path.join(self.sys, "class", "udc", "ci_hdrc.0")
        put(os.path.join(self.udc, "state"), "powered\n")
        self.queue = os.path.join(self.sys, "bus", "i2c", "drivers", "fusb303b", "4-0021", "queue_charging_negotiation")
        put(self.queue, "")
        self.state = os.path.join(self.d, "run", "usb-sleep.json")
        self.env = {"OMK_SYSFS": self.sys, "OMK_USB_SLEEP_STATE": self.state,
                    "OMK_RADIOS_STATE": os.path.join(self.d, "radios.json"),
                    "OMK_STATE_DIR": os.path.join(self.d, "state")}
        self.patch = mock.patch.dict(os.environ, self.env)
        self.patch.start()
        self.m = load_root(self.env)
        self.clock = Clock()
        self.k = UsbChargeKernel(self.sys, self.clock)
        self.clock.on_sleep = self.k.tick
        self.signals = {s: signal.getsignal(s) for s in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP)}

        def killed(*a):
            raise Killed()
        self.killed = killed
        signal.signal(signal.SIGTERM, killed)

        def deadline(*a):
            raise TestDeadline("past %d s" % self.DEADLINE_S)
        self.alarm = signal.signal(signal.SIGALRM, deadline)
        signal.setitimer(signal.ITIMER_REAL, self.DEADLINE_S)

    def tearDown(self):
        signal.setitimer(signal.ITIMER_REAL, 0)
        signal.signal(signal.SIGALRM, self.alarm)
        for s, h in self.signals.items():
            signal.signal(s, h if h is not None else signal.SIG_DFL)
        self.patch.stop()
        shutil.rmtree(self.d, ignore_errors=True)

    def fake(self, pmic=0.0, mem=None, kinds=None):
        """PMIC: the panel power IC's wait in seconds, or a callable(test) giving them (it may raise
        SuspendAborted); MEM: the suspend writes' answers in order (True: the kernel sleeps; more writes: True);
        KINDS: what pen_wake says after each wake (a Marker dark wake, or None: an ordinary wake)."""
        m, k = self.m, self.k
        m.time = self.clock
        real_read, real_write, real_once = m.read, m.write, m.write_once
        fixed = {"/sys/power/state": "freeze mem", "/sys/power/wake_lock": ""}
        self.unreadable = None
        limit_f = k.limit_f

        def read(p, d=""):
            if p in fixed:
                return fixed[p]
            if p == limit_f and self.unreadable and self.unreadable[0] <= self.clock.now < self.unreadable[1]:
                return d   # the driver's read failed (an I2C error): read() gives its default
            return real_read(p, d)
        m.read = read

        def write(p, v):
            ok = real_write(p, v)
            if ok and p.endswith("/soft_connect"):
                k.soft_connect(str(v))
            return ok
        m.write = write
        self.mem, self.pmic_bus = list(mem or []), []

        def once(p, v):
            if p != "/sys/power/state":
                return real_once(p, v)
            ok = self.mem.pop(0) if self.mem else True
            if ok:
                k.suspend()
            return ok
        m.write_once = once

        def pmic_wait(*a, **kw):
            self.pmic_bus.append(k.on_bus)
            s = pmic(self) if callable(pmic) else pmic
            self.clock.now += s
            k.tick()
            return s
        m.epd_pmic_wait = pmic_wait
        m.wake_counts = lambda sysfs: {}
        m.wake_guard = lambda *a, **kw: []
        m.wake_restore = lambda g: None
        m.marker_lock = lambda s: -1   # no lock file: the sleep decides anyway (marker_lock's -1)
        m.marker_unlock = lambda lk: None
        m.pen_charger_guard = lambda *a: None
        m.radios_down = lambda: {}
        m.radios_up = lambda r: None
        m.rtc_wake = lambda *a: None
        m.hall_switches = lambda: {}
        m.wakeup_irq = lambda: ""
        it = iter(kinds or [])
        m.pen_wake = lambda *a: next(it, None)
        m.pen_dark_wake = lambda *a: {"kind": "dock"}

    def suspend(self):
        out = io.StringIO()
        with mock.patch.dict(os.environ, {"OMK_SUSPEND_ANY": "1"}), contextlib.redirect_stdout(out), \
                mock.patch.object(self.m.subprocess, "run"):
            self.m.cmd_suspend(["--owner"])
        return json.loads(out.getvalue())

    def writes(self):
        return [w for w, _t in self.k.writes]

    def unplug(self):
        put(os.path.join(self.sys, "class", "power_supply", "max77963-charger", "online"), "0\n")

    @contextlib.contextmanager
    def other_helper(self):
        """A second suspend helper that still runs (its pid is a live process of its own)."""
        p = subprocess.Popen(["sleep", "60"])
        try:
            yield p.pid
        finally:
            p.kill()
            p.wait()

    # the sleep itself

    def test_the_sleep_starts_at_the_full_limit_and_the_gadget_comes_back(self):
        self.fake()
        res = self.suspend()
        self.assertEqual(self.k.asleep, [3075000])          # main: 50000, the safe current all night
        self.assertEqual(get(os.path.join(self.udc, "soft_connect")), "connect")
        self.assertTrue(self.k.on_bus)
        self.assertEqual(get(self.queue), "1")                # the port read again after the wake
        self.assertFalse(os.path.exists(self.state))
        self.assertEqual(res["usb"]["udcs"], ["ci_hdrc.0"])
        self.assertEqual(res["usb"]["limit_before"], 3075000)
        self.assertEqual(res["usb"]["limit_at_sleep"], 3075000)
        self.assertGreaterEqual(res["usb"]["settle_s"], 1.5)   # fusb303b's 1 s read plus room, not less
        self.assertLessEqual(res["usb"]["settle_s"], 1.7)      # the limit back: no wait for the 4 s cap

    def test_a_failing_radios_step_never_stops_the_sleep(self):
        """radios_down raising (a /proc or /sys read failing, a malformed state file) is logged and the
        sleep goes on, the radios step put back with nothing to load (review of 80478ff, medium)."""
        self.fake()
        back = []

        def boom():
            raise RuntimeError("radios boom")
        self.m.radios_down = boom
        self.m.radios_up = lambda r: back.append(r)
        err = io.StringIO()
        with contextlib.redirect_stderr(err):
            res = self.suspend()
        self.assertEqual(self.k.asleep, [3075000])          # it slept
        self.assertEqual(back, [{}])                         # radios_up ran with nothing to load
        self.assertIn("radios boom", err.getvalue())
        self.assertIsInstance(res, dict)

    def test_the_model_shows_the_bug_without_the_step(self):
        """The kernel model gives the 50 mA sleep when the gadget stays on the bus (else it proves nothing)."""
        self.fake()
        self.m.usb_sleep_disconnect = lambda sysfs: None
        self.suspend()
        self.assertEqual(self.k.asleep, [50000])

    def test_on_battery_nothing_is_touched(self):
        self.unplug()
        self.fake()
        res = self.suspend()
        self.assertIsNone(res["usb"])
        self.assertFalse(os.path.exists(os.path.join(self.udc, "soft_connect")))
        self.assertEqual(get(self.queue), "")
        self.assertIs(signal.getsignal(signal.SIGTERM), self.killed)

    def test_no_vbus_session_is_left_alone(self):
        put(os.path.join(self.udc, "state"), "not attached\n")
        self.fake()
        self.assertIsNone(self.suspend()["usb"])
        self.assertFalse(os.path.exists(os.path.join(self.udc, "soft_connect")))

    def test_a_charger_without_a_bc12_type_hears_nothing_and_waits_only_the_minimum(self):
        self.k.chg_type = "UNKNOWN"   # DCD timed out: "VBUS is coming from a dedicated power supply"
        self.fake()
        res = self.suspend()
        self.assertEqual(self.k.asleep, [3075000])
        self.assertLessEqual(res["usb"]["settle_s"], 1.7)

    def test_a_port_that_stays_low_sleeps_with_what_it_gives_after_the_cap(self):
        self.k.full = 50000   # a computer's port without a gadget on it: the renegotiation ends at 50 mA
        self.fake()
        res = self.suspend()
        self.assertEqual(res["usb"]["limit_at_sleep"], 50000)
        self.assertGreaterEqual(res["usb"]["settle_s"], 3.9)
        self.assertLessEqual(res["usb"]["settle_s"], self.m.USB_SETTLE_MAX_S + 0.2)
        self.assertEqual(get(os.path.join(self.udc, "soft_connect")), "connect")

    def test_a_slow_port_read_is_waited_for(self):
        self.k.READ_S = 2.5   # a port that answers late, well inside the 4 s cap
        self.fake()
        res = self.suspend()
        self.assertEqual(self.k.asleep, [3075000])
        self.assertLessEqual(res["usb"]["settle_s"], 2.8)

    def test_a_late_notice_is_waited_for(self):
        self.k.entry_s = 1.2   # the notifier's work runs late (a busy CPU): the limit still reads full at 1 s
        self.fake()
        self.suspend()
        self.assertEqual(self.k.asleep, [3075000])

    def test_an_unreadable_limit_during_the_settle_is_waited_through(self):
        real = self.k.soft_connect

        def sc(what):
            real(what)
            if what == "disconnect":   # current_max fails for half a second right after the disconnect
                self.unreadable = (self.clock.now, self.clock.now + 0.5)
        self.k.soft_connect = sc
        self.fake()
        res = self.suspend()
        self.assertEqual(self.k.asleep, [3075000])
        self.assertEqual(res["usb"]["limit_at_sleep"], 3075000)

    def test_an_unplug_during_the_settle_does_not_wait_the_whole_cap(self):
        real = self.k.soft_connect

        def sc(what):
            real(what)
            if what == "disconnect":
                self.unplug()
                self.k.full = 50000   # detached: the port read ends at 50 mA
        self.k.soft_connect = sc
        self.fake()
        res = self.suspend()
        self.assertLessEqual(res["usb"]["settle_s"], 1.7, res["usb"])

    # F1: off the bus only right before the suspend, back on every abort

    def test_the_gadget_is_off_the_bus_awake_only_for_the_settle(self):
        self.fake(pmic=45.0)   # the panel's power-IC wait (46 to 61 s measured), awake
        self.suspend()
        t_off = [t for w, t in self.k.writes if w == "disconnect"][0]
        awake_off = self.k.suspend_at[0] - t_off
        self.assertLessEqual(awake_off, self.m.USB_SETTLE_MAX_S + 0.5, "gadget off the bus awake %.1f s" % awake_off)
        self.assertEqual(self.pmic_bus, [True])
        self.assertEqual(self.k.asleep, [3075000])

    def test_a_sleep_aborted_during_the_panel_wait_never_drops_the_hosts_link(self):
        def aborted(t):
            t.clock.now += 45.0
            raise t.m.SuspendAborted()   # the owner's power key while the Sleeping page waits
        self.fake(pmic=aborted)
        with self.assertRaises(SystemExit):
            self.suspend()
        self.assertEqual(self.k.writes, [], "an aborted sleep took the gadget off the bus and back")
        self.assertFalse(os.path.exists(self.state))

    def test_a_sleep_aborted_during_the_settle_puts_the_gadget_back(self):
        r, w = os.pipe()
        self.addCleanup(os.close, r)
        self.addCleanup(os.close, w)
        self.m._ABORT["fd"] = r
        real = self.k.soft_connect

        def sc(what):
            real(what)
            if what == "disconnect":
                os.write(w, b"abort\n")   # the power key right after the gadget left the bus
        self.k.soft_connect = sc
        self.fake()
        with self.assertRaises(SystemExit) as cm:
            self.suspend()
        self.assertEqual(cm.exception.code, 5)
        self.assertEqual(self.writes(), ["disconnect", "connect"])
        self.assertEqual(self.k.asleep, [])
        self.assertFalse(os.path.exists(self.state))

    def test_a_refused_suspend_write_puts_the_gadget_back_for_the_retrys_wait(self):
        self.fake(mem=[False, True])   # another device refused (or the panel's timer re-armed): wait again
        res = self.suspend()
        self.assertEqual(self.pmic_bus, [True, True])   # on the bus for both waits
        self.assertEqual(self.writes(), ["disconnect", "connect", "disconnect", "connect"])
        self.assertEqual(self.k.asleep, [3075000])
        self.assertEqual(res["usb"]["limit_at_sleep"], 3075000)
        self.assertFalse(os.path.exists(self.state))

    def test_a_wake_lock_that_appears_puts_the_gadget_back(self):
        self.fake(mem=[False])
        real = self.m.blocking_locks
        calls = []

        def locks(*a, **kw):
            calls.append(1)
            return {"app"} if len(calls) > 2 else real(*a, **kw)
        self.m.blocking_locks = locks
        with self.assertRaises(SystemExit) as cm:
            self.suspend()
        self.assertEqual(cm.exception.code, 4)
        self.assertEqual(self.writes(), ["disconnect", "connect"])
        self.assertTrue(self.k.on_bus)

    # F2: a stop signal puts the gadget back

    def test_a_stop_signal_during_the_settle_puts_the_gadget_back(self):
        sent = []

        def on_sleep():
            self.k.tick()
            if not self.k.on_bus and not sent:
                sent.append(1)
                os.kill(os.getpid(), signal.SIGTERM)   # a session restart or a deploy stops the helper
        self.clock.on_sleep = on_sleep
        self.fake()
        with self.assertRaises(SystemExit) as cm:
            self.suspend()
        self.assertEqual(cm.exception.code, 128 + signal.SIGTERM)
        self.assertEqual(self.writes(), ["disconnect", "connect"])
        self.assertEqual(get(self.queue), "1")
        self.assertFalse(os.path.exists(self.state))
        self.assertIs(signal.getsignal(signal.SIGTERM), self.killed)   # its own handler only for the sleep

    def test_a_stop_signal_during_the_sleep_puts_the_gadget_back(self):
        real = self.k.suspend

        def suspend():
            r = real()
            os.kill(os.getpid(), signal.SIGHUP)   # pending across the sleep: runs once the write returns
            return r
        self.k.suspend = suspend
        signal.signal(signal.SIGHUP, self.killed)
        self.fake(kinds=["dock", None])   # a Marker dark wake: the helper would sleep again
        with self.assertRaises(SystemExit) as cm:
            self.suspend()
        self.assertEqual(cm.exception.code, 128 + signal.SIGHUP)
        self.assertEqual(len(self.k.asleep), 1)
        self.assertEqual(self.writes(), ["disconnect", "connect"])
        self.assertFalse(os.path.exists(self.state))

    def test_a_stop_signal_on_the_way_out_waits_for_the_gadget(self):
        self.fake()
        self.m.wake_restore = lambda g: os.kill(os.getpid(), signal.SIGTERM)
        with self.assertRaises(SystemExit) as cm:
            self.suspend()
        self.assertEqual(cm.exception.code, 128 + signal.SIGTERM)
        self.assertEqual(self.writes(), ["disconnect", "connect"])
        self.assertFalse(os.path.exists(self.state))

    def test_a_dead_helpers_gadget_is_put_back_by_usb_leftover(self):
        """The display daemon's start runs `omarkable-settings-root usb-leftover` (a SIGKILLed helper left the
        gadget off the bus; a replug does not bring it back: the UDC has no driver after soft_connect)."""
        p = subprocess.Popen(["true"])
        p.wait()
        put(self.state, json.dumps({"udcs": ["ci_hdrc.0"], "limit_before": 3075000, "pid": p.pid}))
        self.fake()
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.m.cmd_usb_leftover()
        self.assertEqual(json.loads(out.getvalue()), {"usb_leftover": "back"})
        self.assertEqual(get(os.path.join(self.udc, "soft_connect")), "connect")
        self.assertEqual(get(self.queue), "1")
        self.assertFalse(os.path.exists(self.state))

    def test_a_record_a_killed_helper_left_is_put_back_at_the_next_sleep(self):
        put(self.state, json.dumps({"udcs": ["ci_hdrc.0", "../../etc"], "limit_before": 3075000}))
        self.unplug()
        self.fake()
        self.suspend()
        self.assertEqual(get(os.path.join(self.udc, "soft_connect")), "connect")
        self.assertFalse(os.path.exists(os.path.join(self.sys, "etc")))   # sys/class/udc/../../etc
        self.assertFalse(os.path.exists(self.state))

    def test_a_helper_killed_at_the_disconnect_leaves_its_record_first(self):
        class Gone(BaseException):
            pass
        self.fake()
        real = self.m.write

        def dies(p, v):
            ok = real(p, v)
            if p.endswith("/soft_connect"):
                raise Gone()   # SIGKILL right after the UDC left the bus: no finally, no later line
            return ok
        self.m.write = dies
        with self.assertRaises(Gone):
            self.m.usb_sleep_disconnect(self.sys)
        with open(self.state) as f:
            rec = json.load(f)
        self.assertEqual(rec["udcs"], ["ci_hdrc.0"])
        self.assertEqual(rec["pid"], os.getpid())

    # F3: helpers past the Marker lock's timeout keep their hands off each other's gadget

    def test_a_running_helpers_record_is_not_a_leftover(self):
        self.fake()
        with self.other_helper() as pid:
            with mock.patch.object(self.m.os, "getpid", return_value=pid):
                a = self.m.usb_sleep_disconnect(self.sys)   # helper A, on its way to its suspend
            self.m.usb_sleep_settle(self.sys, a)
            self.assertEqual(self.m.usb_sleep_leftover(self.sys), "busy")   # helper B, or the daemon's start
            self.assertFalse(self.k.on_bus, "B reconnected A's gadget while A is on its way to suspend")
            with open(self.state) as f:
                self.assertEqual(json.load(f)["pid"], pid)

    def test_a_helper_without_the_marker_lock_leaves_the_gadget_to_the_one_with_it(self):
        self.fake()
        with self.other_helper() as pid:
            with mock.patch.object(self.m.os, "getpid", return_value=pid):
                self.m.usb_sleep_disconnect(self.sys)   # helper A holds the Marker lock and the gadget
            self.m.marker_lock = lambda s: None   # helper B: the lock stayed taken for MARKER_LOCK_WAIT_S
            res = self.suspend()
            self.assertIsNone(res["usb"])
            self.assertEqual(self.writes(), ["disconnect"])   # A's only
            self.assertFalse(self.k.on_bus)
            with open(self.state) as f:
                self.assertEqual(json.load(f)["pid"], pid)   # B's way out left A's record alone

    def test_a_helper_without_the_marker_lock_takes_no_gadget_off_the_bus(self):
        self.fake()
        self.m.marker_lock = lambda s: None   # the lock holder may be on its way to its own suspend
        res = self.suspend()
        self.assertIsNone(res["usb"])
        self.assertEqual(self.k.writes, [])
        self.assertFalse(os.path.exists(self.state))

    def test_a_helper_without_the_marker_lock_leaves_even_a_dead_helpers_record(self):
        put(self.state, json.dumps({"udcs": ["ci_hdrc.0"], "limit_before": 3075000}))
        self.k.on_bus = False
        self.fake()
        self.m.marker_lock = lambda s: None   # the lock holder's leftover step, or the daemon's start, has it
        self.suspend()
        self.assertEqual(self.k.writes, [])
        self.assertTrue(os.path.exists(self.state))

    def test_the_lock_holder_takes_no_gadget_off_over_a_running_helpers_record(self):
        self.fake()
        with self.other_helper() as pid:   # a helper without a lock file (marker_lock's -1) holds the gadget
            with mock.patch.object(self.m.os, "getpid", return_value=pid):
                self.m.usb_sleep_disconnect(self.sys)
            res = self.suspend()
            self.assertIsNone(res["usb"])
            self.assertEqual(self.writes(), ["disconnect"])
            with open(self.state) as f:
                self.assertEqual(json.load(f)["pid"], pid)

    def test_a_reconnect_leaves_another_helpers_record(self):
        self.fake()
        mine = self.m.usb_sleep_disconnect(self.sys)
        with self.other_helper() as pid:
            put(self.state, json.dumps({"udcs": ["ci_hdrc.0"], "limit_before": 3075000, "pid": pid}))
            self.assertEqual(self.m.usb_sleep_reconnect(self.sys, mine), [])
            with open(self.state) as f:
                self.assertEqual(json.load(f)["pid"], pid)

    def test_a_reconnect_refused_before_a_retry_is_tried_again_on_the_way_out(self):
        self.fake(mem=[False, True])
        w = self.m.write
        refused = []

        def write(p, v):
            if p.endswith("/soft_connect") and v == "connect" and not refused:
                refused.append(1)
                return False
            return w(p, v)
        self.m.write = write
        self.suspend()
        self.assertTrue(self.k.on_bus)
        self.assertEqual(self.k.asleep, [3075000])
        self.assertFalse(os.path.exists(self.state))

    def test_the_gadget_is_back_before_the_marker_lock_goes(self):
        self.fake()
        seen = []
        self.m.marker_lock = lambda s: "lk"
        self.m.marker_unlock = lambda lk: seen.append((os.path.exists(self.state), self.k.on_bus))
        self.suspend()
        self.assertEqual(seen, [(False, True)])   # the next sleep (under that lock) finds no stale record

    def test_no_record_no_disconnect(self):
        put(os.path.join(self.d, "blocker"), "")   # the record's folder cannot be made: a file is in the way
        self.m = load_root(dict(self.env, OMK_USB_SLEEP_STATE=os.path.join(self.d, "blocker", "usb.json")))
        self.fake()
        self.assertIsNone(self.suspend()["usb"])
        self.assertFalse(os.path.exists(os.path.join(self.udc, "soft_connect")))
        self.assertTrue(self.k.on_bus)

    def test_a_udc_that_refuses_the_disconnect_is_left_as_it_was(self):
        self.fake()
        w = self.m.write
        self.m.write = lambda p, v: False if p.endswith("/soft_connect") else w(p, v)
        res = self.suspend()
        self.assertIsNone(res["usb"])
        self.assertFalse(os.path.exists(self.state))

    def test_a_gadget_that_does_not_come_back_stays_on_the_record(self):
        self.fake()
        w = self.m.write
        self.m.write = lambda p, v: False if (p.endswith("/soft_connect") and v == "connect") else w(p, v)
        self.suspend()
        with open(self.state) as f:
            self.assertEqual(json.load(f)["udcs"], ["ci_hdrc.0"])   # the next sleep tries it again
        self.m.write = w
        self.unplug()
        self.suspend()
        self.assertEqual(get(os.path.join(self.udc, "soft_connect")), "connect")
        self.assertFalse(os.path.exists(self.state))

    # F4: a Marker dark wake waits for the wake's second notice

    def test_a_failed_settle_after_a_dark_wake_still_sleeps_and_answers(self):
        m = self.m
        self.fake(kinds=["dock", None])
        calls = []

        def broken(sysfs, rec):
            calls.append(1)
            if len(calls) > 1:
                raise OSError("current_max went away")
            rec.pop("t", None)
        m.usb_sleep_settle = broken
        with contextlib.redirect_stderr(io.StringIO()):
            res = self.suspend()
        self.assertEqual(len(self.k.asleep), 2)
        self.assertEqual(res["usb"]["udcs"], ["ci_hdrc.0"])
        self.assertEqual(get(os.path.join(self.udc, "soft_connect")), "connect")

    def test_a_dark_wake_waits_for_the_ports_read_before_sleeping_again(self):
        self.fake(kinds=["dock", None])
        self.suspend()
        self.assertEqual(self.k.asleep, [3075000, 3075000])   # without the settle: the second sleep at 50000
        self.assertEqual(self.writes(), ["disconnect", "connect"])   # off the bus through the whole chain

    def test_a_late_second_resume_notice_is_waited_for(self):
        self.k.d_s = 1.6   # ci_power_lost_work's notice after the first read already put the limit back
        self.fake(kinds=["dock", None])
        self.suspend()
        self.assertEqual(self.k.asleep, [3075000, 3075000])

    def test_a_dark_wake_without_power_loss_waits_only_the_minimum(self):
        self.k.power_lost = False   # no notice at the wake: the limit never left
        self.fake(kinds=["dock", None])
        self.suspend()
        self.assertEqual(self.k.asleep, [3075000, 3075000])
        self.assertLessEqual(self.k.suspend_at[1] - (self.k.suspend_at[0] + 1200), 1.7)

    def test_the_wait_for_a_second_notice_is_bounded(self):
        self.k.d_s = 30.0   # a notice that does not come within the cap
        self.fake(kinds=["dock", None])
        self.suspend()
        self.assertEqual(len(self.k.asleep), 2)
        self.assertLessEqual(self.k.suspend_at[1] - (self.k.suspend_at[0] + 1200), self.m.USB_SETTLE_MAX_S + 0.2)

    def test_a_port_read_that_survives_the_suspend_is_waited_for(self):
        self.k.read_survives = True   # fusb303b suspended before ci_hdrc.0: its read fires after the wake
        self.fake(kinds=["dock", None])
        self.suspend()
        self.assertEqual(self.k.asleep, [3075000, 3075000])


# chargepolicy (the owner, 2026-12-30 22:50 and 22:58). (A) On a wall charger the tablet sleeps as before; on a
# computer's USB port with the link configured it stays awake in the dark (the Sleeping page, the light off, a
# kernel wake lock), as the reMarkable OS does, until the cable or the host goes. (B) Settings > Display & power,
# Charging: Full (the default, today's behavior: the charger is never touched) or Limit, to 80 % or 90 % (stop
# there, charge again 5 points below); under Full an Overnight switch (off by default): from 00:00 to 07:00 in the tablet's own
# time zone, on a wall charger, it holds at 80 % and finishes to 100 % by 07:00. The charger driver's own control
# does it: max77963-charger's charger_mode, Charger or Off.

H = 3600


class BatteryCareRule(unittest.TestCase):
    """charge_rule is pure: hours of it on a fake clock and a fake gauge (night1: 0.77 %/min on a 3 A charger up
    to about 90 %, slower in constant voltage; held, the pack loses what the tablet uses)."""

    def setUp(self):
        self.m = load_root({})

    def sim(self, policy, night, start, pct, hours, host=False, wall=lambda t: True, step=60):
        st, mode, out, writes = {}, "Charger", [], []
        for t in range(0, int(hours * H), step):
            sod = (start + t) % 86400
            w = wall(t)
            want, st, _why, nxt = self.m.charge_rule(st, {"wall": w, "host": host, "pct": int(pct)}, sod, policy, night)
            if nxt is not None:
                self.assertGreaterEqual(nxt, self.m.CHARGE_CHECK_MIN_S)   # never a check more often asleep
            if want and want != mode:
                writes.append((t, want))
                mode = want
            if w and mode == "Charger":
                pct = min(100.0, pct + (0.77 if pct < 90 else 0.25) * step / 60.0)
            else:
                pct = max(0.0, pct - 0.02 * step / 60.0)
            out.append((t, sod, pct, mode))
        return out, writes

    def test_full_never_touches_the_charger(self):
        out, writes = self.sim(None, False, 0, 20.0, 24)
        self.assertEqual(writes, [])
        self.assertEqual(out[-1][2], 100.0)

    def test_full_never_touches_it_across_plugs_either(self):
        _out, writes = self.sim(None, False, 0, 20.0, 24, wall=lambda t: (t // H) % 3 != 2)
        self.assertEqual(writes, [])

    def test_limit_holds_between_75_and_80(self):
        out, writes = self.sim(80, False, 9 * H, 30.0, 24)
        first = next(i for i, o in enumerate(out) if o[3] == "Off")
        later = [o[2] for o in out[first:]]
        self.assertLess(max(o[2] for o in out), 81.5)
        self.assertGreaterEqual(min(later), 74.0)
        self.assertLessEqual(len(writes), 16)   # a few switches a day, not a flutter

    def test_limit_90_holds_between_85_and_90(self):
        out, _w = self.sim(90, False, 9 * H, 30.0, 24)
        first = next(i for i, o in enumerate(out) if o[3] == "Off")
        self.assertLess(max(o[2] for o in out), 91.5)
        self.assertGreaterEqual(min(o[2] for o in out[first:]), 84.0)
        self.assertGreater(max(o[2] for o in out), 89.0)

    def test_overnight_is_ignored_under_the_limit(self):
        out, _w = self.sim(80, True, 0, 30.0, 8)
        self.assertLess(out[-1][2], 81.5)        # 08:00: still the limit, never 100 %

    def test_overnight_holds_at_80_and_is_full_by_seven(self):
        out, writes = self.sim(None, True, 1800, 30.0, 6.5)   # plugged in at 00:30
        night = [o for o in out if o[1] < 5 * H]
        self.assertLess(max(o[2] for o in night), 81.5)          # never above 80 % before 05:00
        self.assertTrue(74.0 <= dict((o[1], o[2]) for o in out)[4 * H] < 81.5)   # 04:00: held at 80 %
        self.assertEqual(dict((o[1], o[3]) for o in out)[4 * H], "Off")
        self.assertTrue(all(o[3] == "Charger" for o in out if o[1] >= 5 * H))    # from 05:00 it finishes
        self.assertGreaterEqual(out[-1][2], 99.5)                 # 06:59: full
        self.assertEqual(writes[0][1], "Off")
        self.assertEqual(writes[-1][1], "Charger")

    def test_overnight_off_charges_straight_to_full(self):
        out, writes = self.sim(None, False, 1800, 30.0, 6.5)
        self.assertEqual(writes, [])
        self.assertTrue(any(o[2] >= 99.5 for o in out if o[1] < 3 * H))

    def test_overnight_on_a_computer_port_charges_as_full(self):
        _out, writes = self.sim(None, True, 1800, 30.0, 6.5, host=True)
        self.assertEqual(writes, [])

    def test_overnight_outside_its_window_charges_to_full(self):
        out, writes = self.sim(None, True, 12 * H, 30.0, 6)
        self.assertEqual(writes, [])
        self.assertEqual(out[-1][2], 100.0)

    def asleep(self, limit, night, start, pct, hours):
        """Asleep the rule runs only at its own checks (the dark RTC wakes): the gauge moves in between."""
        st, mode, t, top, switched = {}, "Charger", 0, pct, []
        while t < hours * H:
            want, st, _why, nxt = self.m.charge_rule(st, {"wall": True, "host": False, "pct": int(pct)},
                                                     (start + t) % 86400, limit, night)
            if want and want != mode:
                mode = want
                switched.append(((start + t) % 86400, want))
            dt = nxt or H
            pct = min(100.0, pct + 0.77 * dt / 60.0) if mode == "Charger" else pct - 0.007 * dt / 60.0
            top = max(top, pct) if limit or (start + t) % 86400 < 5 * H else top
            t += dt
        return top, switched

    def test_asleep_the_limit_is_not_overshot_much(self):
        # review round 4: a 300 s floor let a sleeping tablet run about 4 points past the limit
        top, _s = self.asleep(80, False, 9 * H, 30.0, 10)
        self.assertLess(top, 82.0)
        top, _s = self.asleep(90, False, 9 * H, 30.0, 10)
        self.assertLess(top, 92.0)

    def test_asleep_the_finish_starts_at_05_00(self):
        _top, switched = self.asleep(None, True, 1800, 30.0, 6)
        last = [sod for sod, want in switched if want == "Charger"][-1]
        self.assertTrue(5 * H <= last <= 5 * H + 150, last)

    def test_unplugged_while_held_the_charger_comes_back(self):
        want, st, _why, nxt = self.m.charge_rule({"held": True}, {"wall": False, "host": False, "pct": 79}, 0, 80, False)
        self.assertEqual(want, "Charger")
        self.assertFalse(st["held"])
        self.assertIsNone(nxt)

    def test_unknown_charge_never_holds(self):
        want, st, _why, _n = self.m.charge_rule({"held": True}, {"wall": True, "host": False, "pct": None}, 0, 80, False)
        self.assertEqual(want, "Charger")
        self.assertFalse(st["held"])

    def test_checks_asleep(self):
        r = {"wall": True, "host": False, "pct": 79}
        self.assertEqual(self.m.charge_rule({}, r, 9 * H, 80, False)[3], self.m.CHARGE_CHECK_MIN_S)
        r["pct"] = 30   # 50 % to go: the check comes before it can be there, at most CHARGE_CHECK_MAX_S
        self.assertEqual(self.m.charge_rule({}, r, 9 * H, 80, False)[3], self.m.CHARGE_CHECK_MAX_S)
        r["pct"] = 80
        self.assertEqual(self.m.charge_rule({}, r, 9 * H, 80, False)[3], self.m.CHARGE_HOLD_CHECK_S)
        self.assertEqual(self.m.charge_rule({}, r, 4 * H, None, True)[3], H)          # held until 05:00
        self.assertIsNone(self.m.charge_rule({}, r, 9 * H, None, False)[3])           # Full: no checks at all
        self.assertEqual(self.m.charge_rule({}, r, 22 * H, None, True)[3], 2 * H)     # the window's start

    def test_settings(self):
        self.assertEqual(self.m.charge_settings({}), (None, False))
        self.assertEqual(self.m.charge_settings({"OMK_CHARGE": "x", "OMK_CHARGE_OVERNIGHT": "y"}), (None, False))
        self.assertEqual(self.m.charge_settings({"OMK_CHARGE_OVERNIGHT": "on"}), (None, True))
        self.assertEqual(self.m.charge_settings({"OMK_CHARGE": "limit", "OMK_CHARGE_OVERNIGHT": "on"}), (80, False))
        self.assertEqual(self.m.charge_settings({"OMK_CHARGE": "limit", "OMK_CHARGE_LIMIT": "90"}), (90, False))
        self.assertEqual(self.m.charge_settings({"OMK_CHARGE": "limit", "OMK_CHARGE_LIMIT": "70"}), (80, False))
        self.assertEqual(self.m.charge_settings({"OMK_CHARGE_LIMIT": "90"}), (None, False))   # Full: no limit
        ok = self.m.allowed()
        self.assertEqual(ok["OMK_CHARGE"], ["full", "limit"])
        self.assertEqual(ok["OMK_CHARGE_LIMIT"], ["80", "90"])
        self.assertEqual(ok["OMK_CHARGE_OVERNIGHT"], ["off", "on"])


class BatteryCareUpdate(unittest.TestCase):
    """charge_update on a fake sysfs: it writes the charger driver's charger_mode only between Charger and Off,
    only when the rule wants a change, never over the kernel's OTG Supply (the tablet powering a USB device)."""

    def setUp(self):
        self.d = tempfile.mkdtemp(prefix="omk-qw-care-")
        self.sys = os.path.join(self.d, "sys")
        ps = os.path.join(self.sys, "class", "power_supply")
        self.mode = os.path.join(ps, "max77963-charger", "charger_mode")
        put(os.path.join(ps, "max77963-charger", "type"), "USB\n")
        put(os.path.join(ps, "max77963-charger", "online"), "1\n")
        put(self.mode, "Charger\n")
        self.cap = os.path.join(ps, "max1726x_battery", "capacity")
        put(os.path.join(ps, "max1726x_battery", "type"), "Battery\n")
        put(self.cap, "85\n")
        put(os.path.join(self.sys, "class", "udc", "ci_hdrc.0", "state"), "powered\n")
        self.m = load_root({"OMK_SYSFS": self.sys, "OMK_MARKER_RUN": os.path.join(self.d, "run")})

    def tearDown(self):
        shutil.rmtree(self.d, ignore_errors=True)

    def up(self, conf, sod=10 * H):
        return self.m.charge_update(self.sys, conf=conf, sod=sod)

    def test_the_limit_writes_off_at_80_and_charger_at_75(self):
        e = self.up({"OMK_CHARGE": "limit"})
        self.assertEqual(get(self.mode), "Off")
        self.assertTrue(e["held"])
        put(self.cap, "76\n")
        self.up({"OMK_CHARGE": "limit"})
        self.assertEqual(get(self.mode), "Off")
        put(self.cap, "75\n")
        self.up({"OMK_CHARGE": "limit"})
        self.assertEqual(get(self.mode), "Charger")

    def test_full_gives_an_off_charger_back(self):
        # review: a lost charge.json (its save failed) must not leave the charger off under Full; nothing but
        # this rule writes Off, and the reMarkable OS itself writes Charger before every sleep
        put(self.mode, "Off\n")
        e = self.up({})
        self.assertEqual(get(self.mode), "Charger")
        self.assertTrue(e["wrote"])

    def test_full_writes_nothing_on_a_charger_that_charges(self):
        e = self.up({})
        self.assertEqual(get(self.mode), "Charger")
        self.assertFalse(e["wrote"])

    def test_a_failed_state_save_is_said(self):
        self.m.MARKER_RUN = os.path.join(self.d, "file")
        put(self.m.MARKER_RUN, "")   # a file where the directory should be
        err = io.StringIO()
        with contextlib.redirect_stderr(err):
            self.up({"OMK_CHARGE": "limit"})
        self.assertIn("charge: state not saved", err.getvalue())

    def test_never_over_otg_supply(self):
        put(self.mode, "OTG Supply\n")
        e = self.up({"OMK_CHARGE": "limit"})
        self.assertEqual(get(self.mode), "OTG Supply")
        self.assertFalse(e["held"])

    def test_back_to_full_gives_the_charger_back(self):
        self.up({"OMK_CHARGE": "limit"})
        self.assertEqual(get(self.mode), "Off")
        self.up({})
        self.assertEqual(get(self.mode), "Charger")

    def test_release_gives_the_charger_back(self):
        self.up({"OMK_CHARGE": "limit"})
        self.m.charge_release(self.sys)
        self.assertEqual(get(self.mode), "Charger")
        self.assertFalse(self.m.charge_state().get("held"))

    def test_a_computer_link_counts_as_a_host(self):
        put(os.path.join(self.sys, "class", "udc", "ci_hdrc.0", "state"), "configured\n")
        self.up({"OMK_CHARGE_OVERNIGHT": "on"}, sod=1 * H)
        self.assertEqual(get(self.mode), "Charger")   # Overnight is for a wall charger
        put(os.path.join(self.sys, "class", "udc", "ci_hdrc.0", "state"), "powered\n")
        self.up({"OMK_CHARGE_OVERNIGHT": "on"}, sod=1 * H)
        self.assertEqual(get(self.mode), "Off")


class BatteryCareBuck(unittest.TestCase):
    """omk8's charger driver (kernel patches/0011) offers charge_behaviour inhibit-charge, the MAX77963's MODE 0x4:
    the charger runs the tablet while the battery care holds and the battery rests (neither charged nor drained).
    The fake is that driver: one MODE register behind both files; charge_behaviour shows every value with the
    current one in brackets and has no data in OTG; charger_mode has no data at MODE 0x4 (no file here)."""
    BEH = {5: "auto", 4: "inhibit-charge", 0: "force-discharge"}
    MODES = {5: "Charger", 0: "Off", 0xA: "OTG Supply"}

    def setUp(self):
        BatteryCareUpdate.setUp(self)
        self.beh = os.path.join(self.sys, "class", "power_supply", "max77963-charger", "charge_behaviour")
        self.reg, self.over_otg = 5, []
        self.render()

    tearDown = BatteryCareUpdate.tearDown

    @staticmethod
    def peek(path):
        try:
            return get(path)
        except OSError:
            return None

    def render(self):
        for path, names in ((self.mode, self.MODES), (self.beh, self.BEH)):
            name = names.get(self.reg)
            if name is None:
                if os.path.exists(path):
                    os.remove(path)
            elif names is self.BEH:
                put(path, " ".join("[%s]" % b if b == name else b for b in
                                   ("auto", "inhibit-charge", "force-discharge")) + "\n")
            else:
                put(path, name + "\n")
        self.shown = (self.peek(self.mode), self.peek(self.beh))

    def absorb(self):
        """What the code under test wrote, as the driver takes it."""
        m, b = self.peek(self.mode), self.peek(self.beh)
        if b != self.shown[1] and b is not None:
            if self.reg == 0xA:
                self.over_otg.append(b)   # the driver refuses it (EBUSY)
            else:
                self.reg = {v: k for k, v in self.BEH.items()}[b]
        elif m != self.shown[0] and m is not None:
            self.reg = {v: k for k, v in self.MODES.items()}[m]
        self.render()

    def up(self, conf, sod=10 * H):
        e = self.m.charge_update(self.sys, conf=conf, sod=sod)
        self.absorb()
        return e

    def test_the_limit_holds_on_the_buck_and_charges_again_at_75(self):
        e = self.up({"OMK_CHARGE": "limit"})
        self.assertEqual(self.reg, 4)   # inhibit-charge, not Off: the battery is not drained
        self.assertTrue(e["held"])
        self.assertEqual(e["mode"], "inhibit-charge")
        put(self.cap, "76\n")
        self.up({"OMK_CHARGE": "limit"})
        self.assertEqual(self.reg, 4)
        put(self.cap, "75\n")
        e = self.up({"OMK_CHARGE": "limit"})
        self.assertEqual(self.reg, 5)
        self.assertFalse(e["held"])

    def test_release_and_full_give_auto_back(self):
        self.up({"OMK_CHARGE": "limit"})
        self.assertEqual(self.reg, 4)
        self.m.charge_release(self.sys)
        self.absorb()
        self.assertEqual(self.reg, 5)
        self.assertFalse(self.m.charge_state().get("held"))
        self.up({"OMK_CHARGE": "limit"})
        self.up({})
        self.assertEqual(self.reg, 5)

    def test_full_heals_a_buck_left_without_a_record(self):
        self.reg = 4
        self.render()
        e = self.up({})
        self.assertEqual(self.reg, 5)
        self.assertTrue(e["wrote"])

    def test_an_off_hold_from_omk7_becomes_the_buck(self):
        self.m.charge_state_save({"held": True})   # held with Off before the kernel switch
        self.reg = 0
        self.render()
        e = self.up({"OMK_CHARGE": "limit"})
        self.assertEqual(self.reg, 4)
        self.assertTrue(e["held"])

    def test_never_over_otg_supply(self):
        self.reg = 0xA
        self.render()
        e = self.up({"OMK_CHARGE": "limit"})
        self.assertEqual(self.reg, 0xA)
        self.assertEqual(self.over_otg, [])
        self.assertFalse(e["held"])

    def test_a_driver_without_inhibit_charge_uses_off(self):
        put(self.beh, "[auto] force-discharge\n")
        self.m.charge_update(self.sys, conf={"OMK_CHARGE": "limit"}, sod=10 * H)
        self.assertEqual(get(self.mode), "Off")
        self.assertEqual(get(self.beh), "[auto] force-discharge")

    def test_asleep_the_dark_check_holds_on_the_buck(self):
        self.m.conf_values = lambda path=None: {"OMK_CHARGE": "limit"}
        e = self.m.charge_dark_wake(self.sys)
        self.absorb()
        self.assertEqual(self.reg, 4)
        self.assertEqual(e["mode"], "inhibit-charge")

    def test_the_daemon_holds_on_the_buck_and_logs_it(self):
        self.m.conf_values = lambda path=None: {"OMK_CHARGE": "limit"}
        r, w = os.pipe()
        self.addCleanup(os.close, r)
        self.addCleanup(os.close, w)
        os.set_blocking(r, False)
        out = io.StringIO()
        self.m.marker_daemon(self.sys, None, r, rounds=1, out=out)
        self.absorb()
        self.assertEqual(self.reg, 4)
        self.assertIn("charge: holding at 80 % (charger inhibit-charge", out.getvalue())
        self.m.charge_release(self.sys)
        self.absorb()
        self.assertEqual(self.reg, 5)


class BatteryCareAwake(unittest.TestCase):
    """Awake, omarkable-marker.service's loop applies the battery care too, under the Marker's lock, and logs a
    change; a stop gives a held charger back (cmd_marker's finally)."""
    setUp = BatteryCareUpdate.setUp
    tearDown = BatteryCareUpdate.tearDown

    def test_the_daemon_holds_and_logs(self):
        self.m.conf_values = lambda path=None: {"OMK_CHARGE": "limit", "OMK_CHARGE_LIMIT": "90"}
        put(self.cap, "91\n")
        r, w = os.pipe()
        self.addCleanup(os.close, r)
        self.addCleanup(os.close, w)
        os.set_blocking(r, False)
        out = io.StringIO()
        self.m.marker_daemon(self.sys, None, r, rounds=3, out=out)
        self.assertEqual(get(self.mode), "Off")
        self.assertIn("charge: holding at 90 %", out.getvalue())
        self.m.charge_release(self.sys)
        self.assertEqual(get(self.mode), "Charger")

    def test_full_by_default_the_daemon_writes_nothing(self):
        self.m.conf_values = lambda path=None: {}
        out = io.StringIO()
        r, w = os.pipe()
        self.addCleanup(os.close, r)
        self.addCleanup(os.close, w)
        os.set_blocking(r, False)
        self.m.marker_daemon(self.sys, None, r, rounds=3, out=out)
        self.assertEqual(get(self.mode), "Charger")
        self.assertNotIn("charge:", out.getvalue())

    def test_without_events_to_watch_the_charge_look_is_not_late(self):
        # review: with neither the pen holder's switch nor uevents the loop slept 60 s, past the 30 s look
        self.m.conf_values = lambda path=None: {}
        slept = []

        class Stop(BaseException):
            pass

        class T:
            def __getattr__(self, name):
                return getattr(time, name)

            def sleep(self, s):
                slept.append(s)
                raise Stop()
        self.m.time = T()
        with self.assertRaises(Stop):
            self.m.marker_daemon(self.sys, None, None, out=io.StringIO())
        self.assertLessEqual(slept[0], self.m.CHARGE_AWAKE_S)


class HostLinkKeepsItAwake(unittest.TestCase):
    """(A) the hybrid decision table on the real cmd_suspend (the harness of ChargerLimitThroughTheSleep)."""
    DEADLINE_S = 20
    setUp = ChargerLimitThroughTheSleep.setUp
    tearDown = ChargerLimitThroughTheSleep.tearDown
    fake = ChargerLimitThroughTheSleep.fake
    unplug = ChargerLimitThroughTheSleep.unplug

    def run_suspend(self, args=("--owner",)):
        out = io.StringIO()
        with mock.patch.dict(os.environ, {"OMK_SUSPEND_ANY": "1"}), contextlib.redirect_stdout(out), \
                mock.patch.object(self.m.subprocess, "run"):
            self.m.cmd_suspend(list(args))
        return json.loads(out.getvalue())

    def at(self, events):
        """EVENTS: [(seconds after the start, callable)] run as the virtual clock passes them."""
        start, todo = self.clock.now, sorted(events, key=lambda e: e[0])

        def hook():
            self.k.tick()
            while todo and self.clock.now - start >= todo[0][0]:
                todo.pop(0)[1]()
        self.clock.on_sleep = hook
        return start

    def udcset(self, state):
        return lambda: put(os.path.join(self.udc_dir, "state"), state + "\n")

    def setup(self, state):
        self.udc_dir = os.path.join(self.sys, "class", "udc", "ci_hdrc.0")
        put(os.path.join(self.udc_dir, "state"), state + "\n")
        self.lock = os.path.join(self.sys, "power", "wake_lock")
        self.unlock = os.path.join(self.sys, "power", "wake_unlock")
        put(self.lock, "")
        put(self.unlock, "")
        self.fake()

    def gone(self):
        self.unplug()
        self.udcset("not attached")()

    def test_a_wall_charger_sleeps_as_before(self):
        self.setup("powered")
        start = self.at([])
        res = self.run_suspend()
        self.assertEqual(len(self.k.asleep), 1)
        self.assertLess(self.k.suspend_at[0] - start, 3)
        self.assertIsNone(res["host_idle"])

    def test_a_computer_link_stays_awake_until_unplugged(self):
        self.setup("configured")
        start = self.at([(3600, self.gone)])
        res = self.run_suspend()
        self.assertEqual(len(self.k.asleep), 1)
        self.assertGreaterEqual(self.k.suspend_at[0] - start, 3600)    # main: at once
        self.assertLess(self.k.suspend_at[0] - start, 3600 + 3)
        self.assertEqual(res["host_idle"]["end"], "unplugged")
        self.assertEqual(self.k.writes, [])                             # the gadget stayed on the bus
        self.assertTrue(get(self.lock).startswith("omarkable-usb-host "))
        self.assertEqual(get(self.unlock), "omarkable-usb-host")

    def test_the_host_going_away_ends_it(self):
        self.setup("configured")
        start = self.at([(600, self.udcset("suspended"))])   # the computer slept (a USB bus suspend)
        res = self.run_suspend()
        self.assertGreaterEqual(self.k.suspend_at[0] - start, 600 + self.m.HOST_GONE_S)
        self.assertLess(self.k.suspend_at[0] - start, 600 + self.m.HOST_GONE_S + 3)
        self.assertIn("host", res["host_idle"]["end"])
        self.assertEqual(self.k.asleep, [3075000])        # still on its charger: the chargesleep step ran

    def test_a_short_reenumeration_does_not_end_it(self):
        self.setup("configured")
        start = self.at([(100, self.udcset("default")), (102, self.udcset("configured")), (1000, self.gone)])
        self.run_suspend()
        self.assertGreaterEqual(self.k.suspend_at[0] - start, 1000)

    def test_a_host_that_never_configures_sleeps(self):
        self.setup("addressed")   # a Mac that was not allowed to use the accessory
        start = self.at([])
        res = self.run_suspend()
        self.assertLess(self.k.suspend_at[0] - start, self.m.HOST_ENUM_WAIT_S + 3)
        self.assertIsNone(res["host_idle"])

    def test_a_host_still_enumerating_gets_its_seconds(self):
        self.setup("default")   # just plugged in (a charger wake onto a computer's port, then this sleep)
        start = self.at([(2, self.udcset("configured")), (500, self.gone)])
        self.run_suspend()
        self.assertGreaterEqual(self.k.suspend_at[0] - start, 500)

    def test_the_power_key_during_it_wakes_it(self):
        self.setup("configured")
        real = self.m.abort_wait
        start = self.clock.now

        def abort_wait(s):
            if self.clock.now - start > 300:
                raise self.m.SuspendAborted()
            real(s)
        self.m.abort_wait = abort_wait
        with self.assertRaises(SystemExit) as cm:
            self.run_suspend()
        self.assertEqual(cm.exception.code, 5)
        self.assertEqual(self.k.asleep, [])
        self.assertEqual(get(self.unlock), "omarkable-usb-host")

    def test_no_wake_lock_no_idle(self):
        # review: a wake lock the kernel refuses would leave slumber free to sleep it mid-idle: sleep instead
        self.setup("configured")
        os.remove(self.lock)
        os.makedirs(self.lock)   # the write fails
        start = self.at([])
        res = self.run_suspend()
        self.assertLess(self.k.suspend_at[0] - start, 3)
        self.assertIsNone(res["host_idle"])

    def test_a_wake_lock_that_stops_refreshing_ends_it_before_it_expires(self):
        # review round 3: the kernel's lock lapses HOST_LOCK_S after the last good write
        self.setup("configured")

        def broken():
            os.remove(self.lock)
            os.makedirs(self.lock)
        start = self.at([(100, broken)])
        res = self.run_suspend()
        self.assertLess(self.k.suspend_at[0] - start, 100 + self.m.HOST_LOCK_S)
        self.assertIn("wake lock", res["host_idle"]["end"])

    def test_an_agent_test_sleep_is_a_real_sleep(self):
        self.setup("configured")
        start = self.at([])
        self.run_suspend(["--owner", "--wake-after", "60"])
        self.assertLess(self.k.suspend_at[0] - start, 3)


class BatteryCareAsleep(unittest.TestCase):
    """(B) asleep: the sleep applies the rule at its start and wakes in the dark for its checks (never more often
    than every CHARGE_CHECK_MIN_S); Full (the default) arms nothing."""
    DEADLINE_S = 20
    setUp = ChargerLimitThroughTheSleep.setUp
    tearDown = ChargerLimitThroughTheSleep.tearDown
    fake = ChargerLimitThroughTheSleep.fake
    run_suspend = HostLinkKeepsItAwake.run_suspend

    def prepare(self, conf, pct):
        ps = os.path.join(self.sys, "class", "power_supply")
        self.mode = os.path.join(ps, "max77963-charger", "charger_mode")
        put(self.mode, "Charger\n")
        self.cap = os.path.join(ps, "max1726x_battery", "capacity")
        put(os.path.join(ps, "max1726x_battery", "type"), "Battery\n")
        put(self.cap, "%d\n" % pct)
        put(os.path.join(self.env["OMK_STATE_DIR"], "session.conf"), conf)
        self.m.MARKER_RUN = os.path.join(self.d, "run")
        self.alarms = []
        real = self.m.suspend_guarded

        def guarded(alarm, guard):
            self.alarms.append(alarm)
            put(self.cap, "81\n")   # it charged while asleep
            return real(alarm, guard)
        self.m.suspend_guarded = guarded
        self.m.rtc_wake = lambda *a: None

    def test_the_limit_checks_in_the_dark_and_holds(self):
        self.fake(kinds=["check", None])
        self.prepare("OMK_CHARGE=limit\n", 78)
        res = self.run_suspend()
        self.assertEqual(self.alarms[0], self.m.CHARGE_CHECK_MIN_S)   # main: 0, no check at all
        self.assertEqual(get(self.mode), "Off")                        # held at the dark check
        self.assertEqual(self.alarms[1], self.m.CHARGE_HOLD_CHECK_S)
        self.assertEqual([w.get("kind") for w in res["pen_wakes"]], ["charge"])

    def test_without_the_lock_the_sleep_leaves_the_charger_to_its_holder(self):
        # review: past MARKER_LOCK_WAIT_S without the lock, the awake daemon (or another helper) decides it
        self.fake(kinds=[None])
        self.m.marker_lock = lambda s: None
        self.prepare("OMK_CHARGE=limit\n", 85)
        res = self.run_suspend()
        self.assertEqual(get(self.mode), "Charger")
        self.assertEqual(self.alarms, [0])
        self.assertIsNone(res["charge"])

    def test_full_arms_nothing(self):
        self.fake(kinds=[None])
        self.prepare("", 78)
        self.run_suspend()
        self.assertEqual(self.alarms, [0])
        self.assertEqual(get(self.mode), "Charger")


if __name__ == "__main__":
    unittest.main()

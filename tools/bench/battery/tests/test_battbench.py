#!/usr/bin/env python3
"""Host tests for tools/bench/battery (no tablet): plans, the analyzer on the drain and battery2 lanes' real
raw data (their reported numbers within 1 %), the compare marks, and the runner's restore-as-found against
a fake sysfs and fake commands.   python3 tools/bench/battery/tests/test_battbench.py"""
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
TOOL = os.path.dirname(HERE)
sys.path.insert(0, TOOL)
import battbench  # noqa: E402
import plan as planmod  # noqa: E402
import runner  # noqa: E402

DATA = os.path.join(HERE, "data")


def close(a, b, rel=0.01):
    return abs(a - b) <= rel * abs(b)


class PlanParse(unittest.TestCase):
    def test_line(self):
        p = planmod.parse("idle-saver-medium saver medium none 30 180\n", "t")["phases"][0]
        self.assertEqual((p["profile"], p["light"], p["workload"], p["settle"], p["measure"]),
                         ("saver", 1023, "none", 30, 180))

    def test_light_steps(self):
        for word, v in (("0", 0), ("off", 0), ("409", 409), ("low", 409), ("2047", 2047), ("full", 2047)):
            self.assertEqual(planmod.parse("x saver %s none 30 180" % word)["phases"][0]["light"], v)

    def test_errors(self):
        bad = ["x turbo off none 30 180", "x saver 500 none 30 180", "x saver off video 30 180",
               "x saver off none 30 20", "x saver off none 30", "x saver off none 30 180 pen=on",
               "x saver off sleep 0 auto", "x saver medium sleep 0 600", "X saver off none 30 180",
               "x saver off none 900 180", "x saver off none 30 180 colour=red"]
        for line in bad:
            with self.assertRaises(planmod.PlanError, msg=line):
                planmod.parse(line)

    def test_duplicate_name(self):
        with self.assertRaises(planmod.PlanError):
            planmod.parse("a saver off none 30 180\na saver low none 30 180\n")

    def test_workload_after_sleep(self):
        with self.assertRaises(planmod.PlanError) as e:
            planmod.parse("s saver off sleep 0 600\nt saver off typing 30 180\n")
        self.assertIn("PIN lock", str(e.exception))
        planmod.parse("s saver off sleep 0 600\ni saver off none 30 180\n")   # idle after a sleep is fine

    def test_nfc_option(self):
        ph = planmod.parse_line("a balanced off none 25 90 max=150 nfc=on", 1)
        self.assertEqual(ph["nfc"], "on")
        self.assertNotIn("nfc", planmod.parse_line("a balanced off none 25 90", 1))
        for bad in ("a balanced off none 25 90 nfc=maybe", "s saver off sleep 0 600 nfc=off"):
            with self.assertRaises(planmod.PlanError):
                planmod.parse_line(bad, 1)

    def test_auto_sleep_length(self):
        p = planmod.parse("s saver off sleep 0 auto expect_mw=40\n")["phases"][0]
        self.assertGreaterEqual(planmod.expected_steps(40, p["measure"]), 10)
        self.assertLess(planmod.expected_steps(40, p["measure"] - 120), 10)


class Plans(unittest.TestCase):
    def load(self, n):
        return planmod.load(os.path.join(TOOL, "plans", n + ".plan"))

    def test_quick(self):
        pl = self.load("quick")
        mins = planmod.estimate(pl) / 60
        self.assertTrue(40 <= mins <= 55, mins)   # 45 min, plus the NFC pair (penstock lane)
        idle = {(p["profile"], p["light"]) for p in pl["phases"] if p["workload"] == "none"}
        for prof in planmod.PROFILES:
            self.assertIn((prof, 0), idle)
            self.assertIn((prof, 1023), idle)
        for w in ("typing", "epub", "pdf"):
            ws = [p for p in pl["phases"] if p["workload"] == w]
            self.assertEqual([(p["profile"], p["light"]) for p in ws], [("balanced", 1023)])
        self.assertEqual(pl["phases"][-1]["workload"], "sleep")
        self.assertLessEqual(planmod.changes(pl)["profile"], 3)
        self.nfc_pair(pl)

    def nfc_pair(self, pl):
        """The NFC chip's awake cost (penstock lane): Balanced, light Off, idle, blocked then unblocked."""
        nfc = [(p["name"], p["profile"], p["light"], p["workload"], p["nfc"]) for p in pl["phases"] if p.get("nfc")]
        self.assertEqual(nfc, [("idle-balanced-off-nfc-off", "balanced", 0, "none", "off"),
                               ("idle-balanced-off-nfc-on", "balanced", 0, "none", "on")])

    def test_full_is_the_battery2_matrix(self):
        pl = self.load("full")
        got = {(p["workload"], p["profile"], p["light"]) for p in pl["phases"]}
        for prof in planmod.PROFILES:
            for light in (0, 409, 1023, 2047):
                self.assertIn(("none", prof, light), got)
            for w in ("typing", "epub", "pdf"):
                for light in (0, 1023):
                    self.assertIn((w, prof, light), got)
        for p in pl["phases"]:   # the battery2 lane's names, so runs compare with its baseline
            if not p["name"].endswith("-again"):
                self.assertEqual(p["name"], "%s-%s-%s%s" % ("idle" if p["workload"] == "none" else p["workload"],
                                                            p["profile"], planmod.LIGHT_NAMES[p["light"]],
                                                            "-nfc-" + p["nfc"] if p.get("nfc") else ""))
        self.nfc_pair(pl)
        c = planmod.changes(pl)
        self.assertLessEqual(c["profile"], 8)    # profile by profile per block: 12 or more changes
        self.assertLessEqual(planmod.estimate(pl) / 3600, 2.5)

    def test_wifips(self):
        """The Wi-Fi power save A/B through a Wake-on-LAN sleep (lane psfix): two equal sleeps, on then off."""
        pl = self.load("wifips")
        sleeps = [p for p in pl["phases"] if p["workload"] == "sleep"]
        self.assertEqual([(p["wifi_ps"], p["measure"], p["profile"], p["pen"]) for p in sleeps],
                         [("on", 2400, "balanced", "off"), ("off", 2400, "balanced", "off")])
        self.assertLessEqual(planmod.estimate(pl) / 3600, 1.6)
        for bad in ("x saver off sleep 0 600 wifi_ps=maybe", "x saver off none 30 90 wifi_ps=on"):
            with self.assertRaises(planmod.PlanError):
                planmod.parse_line(bad, 1)

    def test_btclosed(self):
        """The closed Bluetooth core asleep or awake (lane btclosed): omk9's btnxpuart omk_sleep_closed 0, 1, 0, 1
        for 40 min sleeps each, Saver (Bluetooth blocked as the owner has it), the Marker off its charger."""
        pl = self.load("btclosed")
        sleeps = [p for p in pl["phases"] if p["workload"] == "sleep"]
        self.assertEqual([(p["name"], p["btclosed"]) for p in sleeps],
                         [("sleep-btclosed0-1", "0"), ("sleep-btclosed1-1", "1"), ("sleep-btclosed0-2", "0"),
                          ("sleep-btclosed1-2", "1")])
        for p in sleeps:
            self.assertEqual((p["profile"], p["measure"], p["pen"], p["bt"], p["wakenet"]),
                             ("saver", 2400, "off", "product", "product"))
        self.assertLessEqual(planmod.estimate(pl) / 3600, 3.2)
        self.assertIn("btclosed=1", planmod.describe(pl))
        # an awake phase takes it too (the blocked core's awake cost); no option = the kernel's value untouched
        self.assertEqual(planmod.parse_line("i saver off none 25 600 btclosed=1", 1)["btclosed"], "1")
        self.assertNotIn("btclosed", planmod.parse_line("i saver off none 25 600", 1))
        self.assertNotIn("btclosed", planmod.parse_line("s saver off sleep 0 600", 1))
        for bad in ("x saver off sleep 0 600 btclosed=2", "x saver off none 30 90 btclosed=yes",
                    "x saver off sleep 0 600 btclosed="):
            with self.assertRaises(planmod.PlanError, msg=bad):
                planmod.parse_line(bad, 1)

    def test_sleepgap(self):
        """The sleep gap bench (lane sleepgap2, SLEEPGAP.md): as found, Bluetooth up, Wake on LAN skipped, the key
        light 0, as found, Bluetooth up; 40 min each, Saver, the Marker off its charger."""
        pl = self.load("sleepgap")
        sleeps = [p for p in pl["phases"] if p["workload"] == "sleep"]
        self.assertEqual([(p["name"], p["bt"], p["wakenet"], p["kblight"]) for p in sleeps],
                         [("sleep-asfound-1", "product", "product", "product"),
                          ("sleep-btup-1", "up", "product", "product"),
                          ("sleep-wolskip-1", "product", "off", "product"),
                          ("sleep-kblight0-1", "product", "product", "0"),
                          ("sleep-asfound-2", "product", "product", "product"),
                          ("sleep-btup-2", "up", "product", "product")])
        for p in sleeps:
            self.assertEqual((p["profile"], p["measure"], p["pen"], p["wifi_ps"]), ("saver", 2400, "off", "product"))
        self.assertLessEqual(planmod.estimate(pl) / 3600, 5.0)
        self.assertIn("bt=up", planmod.describe(pl))
        for bad in ("x saver off sleep 0 600 bt=on", "x saver off sleep 0 600 wakenet=on",
                    "x saver off sleep 0 600 kblight=5", "x saver off none 30 90 bt=up",
                    "x saver off none 30 90 wakenet=off", "x saver off none 30 90 kblight=0"):
            with self.assertRaises(planmod.PlanError, msg=bad):
                planmod.parse_line(bad, 1)
        ph = planmod.parse_line("x saver off sleep 0 600", 1)   # no option: the product's own sleep
        self.assertEqual((ph["bt"], ph["wakenet"], ph["kblight"]), ("product", "product", "product"))

    def test_sleep(self):
        pl = self.load("sleep")
        sleeps = [p for p in pl["phases"] if p["workload"] == "sleep"]
        self.assertEqual(sorted(p["pen"] for p in sleeps), ["off", "on"])
        for p in sleeps:
            self.assertGreaterEqual(planmod.expected_steps(p["expect_mw"], p["measure"]), 10)
        self.assertGreaterEqual(planmod.estimate(pl) / 3600, 6)


# The drain lane's reported awake table (awake-results.jsonl, 2026-12-30) and sleep (sleep-result-1.json).
DRAIN = {"saver@0": (1613, 51, 13.4), "saver@409": (1570, 42, 13.8), "saver@1023": (1541, 38, 14.0),
         "saver@2047": (1816, 29, 11.9), "cpu-saver": (1683, 51, 12.8), "balanced": (1440, 47, 15.0),
         "cpu-balanced": (1748, 75, 12.4), "performance": (1713, 39, 12.6), "cpu-performance": (2103, 48, 10.3),
         "saver-again": (1246, 53, 17.3)}
DRAIN_SLEEP = (1798650046.287299, 1798653499.192522, 547.2, 559.6, 0.959)


class AnalyzeDrain(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.s = battbench.analyze_dir(os.path.join(DATA, "drain"), pack_wh=21.6)
        cls.by = {r["phase"]: r for r in cls.s["phases"]}

    def test_awake_phases_within_1pct(self):
        self.assertEqual(set(self.by), set(DRAIN))
        for name, (mw, se, hours) in DRAIN.items():
            r = self.by[name]
            self.assertTrue(close(r["mW"], mw), (name, r["mW"], mw))
            self.assertLessEqual(abs(r["se_mW"] - se), 1, name)
            self.assertTrue(close(r["hours_from_full"], hours), (name, r["hours_from_full"], hours))
            self.assertGreaterEqual(r["ci95_mW"], 1.9 * r["se_mW"])   # batch means: never narrower

    def test_cpu_energy_per_job(self):
        r = self.by["cpu-saver"]
        self.assertEqual(r["events"], 80)
        self.assertTrue(close(r["mJ_per_event"], 1901), r)      # the lane's mJ_per_job

    def test_drift(self):
        self.assertIsNone(self.s["drift"])     # its repeat is saver-again of 'saver': names differ

    def test_sleep_within_1pct(self):
        rows = battbench.load_gauge(os.path.join(DATA, "drain", "log-final.txt"))
        entry, exit_, q_mw, soc_mw, h = DRAIN_SLEEP
        r = battbench.sleep_calc(rows, [(entry, exit_)], full_1s=5525000, pack_wh=21.6)
        self.assertTrue(close(r["charge_now"]["mW"], q_mw), r)
        self.assertTrue(close(r["capacity_hires"]["mW"], soc_mw), r)
        self.assertAlmostEqual(r["asleep_h"], h, places=3)
        self.assertEqual(r["charge_now_steps"], 26)
        self.assertNotIn("few-gauge-steps", r["flags"])

    def test_few_steps_flagged_with_an_upper_bound(self):
        rows = [dict(t=float(t), q=4000000, cc=9000000, soc=70.0, i=-150000, v=8100000) for t in range(0, 20, 2)]
        rows += [dict(t=3620.0 + t, q=3990000, cc=8990000, soc=69.9, i=-150000, v=8100000) for t in range(0, 20, 2)]
        r = battbench.sleep_calc(rows, [(20.0, 3620.0)])
        self.assertEqual(r["charge_now_steps"], 2)
        self.assertIn("few-gauge-steps", r["flags"])
        self.assertTrue(close(r["upper_bound_mW"], 3 * 2.5 * 8.1, 0.02), r)

    def test_suspend_markers(self):
        marks = [{"t": 1.0, "kind": "suspend", "name": "s", "kv": {"at": "entry", "t": "100.5"}},
                 {"t": 2.0, "kind": "suspend", "name": "s", "kv": {"at": "exit", "t": "200.5"}},
                 {"t": 3.0, "kind": "suspend", "name": "s", "kv": {"at": "entry", "t": "210"}},
                 {"t": 4.0, "kind": "suspend", "name": "s", "kv": {"at": "exit", "t": "300"}}]
        self.assertEqual(battbench.suspends(marks), {"s": [(100.5, 200.5), (210.0, 300.0)]})


class AnalyzeBattery2(unittest.TestCase):
    """The battery2 lane's run (2026-12-30), imported as the first baseline: its reported numbers."""
    REPORTED = os.path.join(DATA, "battery2", "reported.json")

    @unittest.skipUnless(os.path.exists(os.path.join(DATA, "battery2", "reported.json")), "no battery2 data")
    def test_within_1pct(self):
        with open(self.REPORTED) as f:
            rep = json.load(f)
        s = battbench.analyze_dir(os.path.join(DATA, "battery2"), pack_wh=rep.get("pack_wh"))
        by = {r["phase"]: r for r in s["phases"]}
        self.assertGreaterEqual(len(rep["phases"]), 4)
        for name, want in rep["phases"].items():
            self.assertIn(name, by)
            r = by[name]
            for k, v in want.items():
                got = {"ci_iid": lambda: 1.96 * r["se_mW"], "lat_first_ms": lambda: r["latency"]["first_ms_median"],
                       "lat_busy_ms": lambda: r["latency"]["busy_ms_median"]}.get(k, lambda: r.get(k))()
                self.assertTrue(close(got, v) or abs(got - v) <= 2, (name, k, got, v))


def summary(phases, drift=None, sleeps=()):
    return {"run": {"id": "x"}, "phases": [dict(phase=n, mW=m, ci95_mW=c) for n, m, c in phases],
            "sleeps": list(sleeps), "drift": drift}


class Compare(unittest.TestCase):
    def test_marks(self):
        a = summary([("p1", 1500, 50), ("p2", 1500, 50), ("p3", 1500, 50)])
        b = summary([("p1", 1300, 50), ("p2", 1700, 50), ("p3", 1550, 50)])
        m = {r["phase"]: r for r in battbench.compare(a, b)["rows"]}
        self.assertEqual(m["p1"]["mark"], "better")
        self.assertEqual(m["p2"]["mark"], "worse")
        self.assertEqual(m["p3"]["mark"], "same")       # 50 < sqrt(50^2 + 50^2)
        self.assertEqual(m["p1"]["delta_mW"], -200)
        self.assertAlmostEqual(m["p1"]["delta_pct"], -13.3)

    def test_drift_is_a_noise_floor(self):
        a = summary([("p1", 1500, 20)], drift={"phase": "p1", "delta_mW": -250})
        b = summary([("p1", 1300, 20)])
        self.assertEqual(battbench.compare(a, b)["rows"][0]["mark"], "same")

    def test_sleep_with_few_steps_is_unsure(self):
        sa = {"phase": "s", "mW": 550, "ci95_mW": 20, "asleep_h": 1, "flags": []}
        sb = {"phase": "s", "mW": 30, "ci95_mW": 25, "asleep_h": 0.1, "flags": ["few-gauge-steps"]}
        r = battbench.compare(summary([], sleeps=[sa]), summary([], sleeps=[sb]))["rows"][0]
        self.assertEqual(r["mark"], "better?")

    def test_gaps_flagged(self):
        rows = [dict(t=float(t), i=-180000, v=8100000, q=1, soc=1.0, light=0) for t in range(0, 400, 2)]
        rows = [x for x in rows if not 250 <= x["t"] < 320]        # the logger stalled 70 s in phase b
        ents = [dict(name=n, t0=t0, t1=t0 + 120, profile="saver", light=0, workload="none") for n, t0 in
                (("a", 10), ("b", 210))]
        s = battbench.analyze(rows, ents)
        flags = {r["phase"]: r["flags"] for r in s["phases"]}
        self.assertNotIn("gaps", flags["a"])
        self.assertIn("gaps", flags["b"])

    def test_only_common_phases(self):
        r = battbench.compare(summary([("a", 1, 1)]), summary([("b", 1, 1)]))
        self.assertEqual(r["rows"], [])


# ---- the runner against a fake tablet ------------------------------------------------------------------
def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        f.write(text)


class FakeTablet(runner.Tablet):
    """Kernel wake lock files that behave like the kernel's: wake_lock adds a name, wake_unlock drops it."""

    def wr(self, rel, value):
        if rel == "power/wake_lock":
            names = self.rd(rel, "").split()
            value = " ".join(names + [str(value).split()[0]])
        elif rel == "power/wake_unlock":
            names = [n for n in self.rd("power/wake_lock", "").split() if n != str(value)]
            return runner.Tablet.wr(self, "power/wake_lock", " ".join(names))
        elif rel == "power/state":
            n = int(self.rd("power/suspend_stats/success", "0")) + 1
            return runner.Tablet.wr(self, "power/suspend_stats/success", str(n))
        runner.Tablet.wr(self, rel, value)


class FakeCmd:
    def __init__(self, root, profile="saver"):
        self.root, self.profile, self.ws, self.calls = root, profile, "2", []
        self.windows = [{"id": 11, "app_id": "koreader", "focused": True}]   # his own reader, left alone
        self.next_id, self.lock_after_taps, self.taps = 100, None, 0

    def is_locked(self):
        return self.lock_after_taps is not None and self.taps >= self.lock_after_taps

    def __call__(self, argv, user, timeout):
        self.calls.append(argv)
        fl = os.path.join(self.root, "sys/class/backlight/rm_frontlight")
        a = argv
        if a[:2] == ["omarkable-display", "status"]:
            return 0, json.dumps({"profile": self.profile, "wake_net": "on", "autosleep": "15", "level": "calm"}), ""
        if a[:2] == ["omarkable-display", "profile"]:
            self.profile = a[2]
            return 0, "", ""
        if a[:2] == ["omarkable-status", "light-set"]:
            v = int(a[2]) * 2047 // 100
            write(os.path.join(fl, "brightness"), str(v))
            write(os.path.join(self.root, "run/omarkable-light-user"), "%d\n" % v)
            return 0, "", ""
        if a[0] == "swaymsg":
            if a[1:3] == ["-t", "get_tree"]:
                return 0, json.dumps({"nodes": [{"nodes": [dict(w) for w in self.windows]}]}), ""
            if a[1:3] == ["-t", "get_workspaces"]:
                return 0, json.dumps([{"name": self.ws, "focused": True}]), ""
            if a[1:3] == ["-t", "get_binding_state"]:
                return 0, json.dumps({"name": "omarkable-locked" if self.is_locked() else "default"}), ""
            cmd = a[1]
            if cmd.startswith("workspace "):
                self.ws = cmd.split(" ", 1)[1]
            elif cmd.startswith("exec "):
                self.next_id += 1
                self.windows.append({"id": self.next_id, "app_id": "omawrite" if "omawrite" in cmd else "koreader"})
            elif cmd.endswith(" kill"):
                wid = int(cmd.split("=")[1].split("]")[0])
                self.windows = [w for w in self.windows if w["id"] != wid]
            return 0, "", ""
        if a[:2] == ["iw", "dev"] and "link" in a:
            if getattr(self, "not_connected", 0) > 0:     # a radio still re-associating after its driver's reload
                self.not_connected -= 1
                return 0, "Not connected.\n", ""
            return 0, "Connected to 00:11:22:33:44:55 (on wlan0)\n\tSSID: HisHomeNetwork\n", ""
        if a[:2] == ["omarkable-display", "sleep"]:
            # the product's sleep: the pen charger guard blocks the nfc switch, the e-paper power-down wait,
            # the suspend, and the guard puts the switch back after the wake
            # (the guard blocks a switch it finds on and puts back only what it changed)
            soft = os.path.join(self.root, "sys/class/rfkill/rfkill2/soft")
            with open(soft) as f:
                was = f.read().strip()
            if was == "0":
                write(soft, "1")
            time.sleep(0.3)
            with open(soft) as f:
                self.charger_on_asleep = f.read().strip() == "0"
            self.t_sleep = time.time()
            par = os.path.join(self.root, "sys/module/btnxpuart/parameters/omk_sleep_closed")
            self.bt_param_asleep = open(par).read().strip() if os.path.exists(par) else None
            self.hooks_asleep = {}
            for k, p in sorted(runner.DEV_SLEEP_HOOKS.items()):
                if os.path.exists(p):
                    with open(p) as f:
                        self.hooks_asleep[k] = f.read()
            succ = os.path.join(self.root, "sys/power/suspend_stats/success")
            with open(succ) as f:
                n = int(f.read())
            write(succ, str(n + 1))
            if was == "0":
                write(soft, "0")
            return 0, "", ""
        if a[0] == "btmgmt":
            # the kernel's management interface: powers the controller only while its switch is unblocked
            soft = os.path.join(self.root, "sys/class/rfkill/rfkill1/soft")
            with open(soft) as f:
                blocked = f.read().strip() == "1"
            self.btmgmt = getattr(self, "btmgmt", []) + [(a[1:], blocked)]
            if blocked:
                return 1, "", "Set Powered for hci0 failed with status 0x12 (Blocked through rfkill)"
            self.bt_ps_lines = getattr(self, "bt_ps_lines", []) + ["hci0: Entering ps_state = 0x00 (open)"]
            par = os.path.join(self.root, "sys/module/btnxpuart/parameters/omk_sleep_closed")
            if os.path.exists(par) and open(par).read().strip() == "Y":
                self.bt_ps_lines.append("hci0: Entering ps_state = 0x01 (closed)")
            return 0, "hci0 Set Powered complete, settings: powered bondable ssp br/edr le secure-conn\n", ""
        if a[0] == "journalctl":
            t0 = getattr(self, "t_sleep", time.time())
            ps = "".join("%.6f omarkable kernel: Bluetooth: %s\n" % (t0 - 1, x) for x in getattr(self, "bt_ps_lines", []))
            if ps and not hasattr(self, "t_sleep"):
                return 0, ps, ""
            return 0, ("%.6f omarkable kernel: PM: suspend entry (deep)\n%.6f omarkable kernel: PM: Triggering "
                       "wakeup from IRQ 5 (rtc)\n%.6f omarkable kernel: PM: suspend exit\n") % (t0, t0 + 0.1, t0 + 0.2), ""
        if a[0] == "systemctl" and a[-1] == runner.MARKER_UNIT:
            self.marker = getattr(self, "marker", "active")
            if a[1] == "is-active":
                return (0 if self.marker == "active" else 3), self.marker, ""
            if a[1] in ("stop", "start"):
                self.marker = "inactive" if a[1] == "stop" else "active"
                self.marker_calls = getattr(self, "marker_calls", []) + [a[1]]
            return 0, "", ""
        if a[0] == "omarkable-version":
            return 0, "9.9.9-test\n", ""
        return 0, "", ""


class FakeKbd:
    log = []
    cmd = None

    def __init__(self, *a):
        FakeKbd.log = []

    def tap(self, name, hold=0):
        FakeKbd.log.append((name, FakeKbd.cmd.is_locked()))
        FakeKbd.cmd.taps += 1
        if FakeKbd.cmd.is_locked():      # omarkable-lock's guard file, as the real lock writes it
            write(os.path.join(FakeKbd.cmd.root, "run/omarkable-locked"), "4242\n")

    def chord(self, *names):
        FakeKbd.log.append(("+".join(names), FakeKbd.cmd.is_locked()))

    def close(self):
        pass


def fake_tablet(tmp, online="0", light="2047", light_user="2047\n", profile="saver", bt_param=None):
    s = os.path.join(tmp, "sys")
    if bt_param is not None:   # omk9's btnxpuart parameter (None: a kernel without it, omk8)
        write(os.path.join(s, "module/btnxpuart/parameters/omk_sleep_closed"), bt_param + "\n")
        write(os.path.join(s, "class/bluetooth/hci0/type"), "Primary")
    bat = {"status": "Discharging", "capacity": "70", "capacity_hires": "70.512", "charge_now": "4000000",
           "charge_full": "5525000", "charge_counter": "9000000", "voltage_now": "8100000",
           "current_now": "-180000", "current_avg": "-181000", "power_now": "-1458000", "power_avg": "-1460000",
           "temp": "251", "cycle_count": "3"}
    for k, v in bat.items():
        write(os.path.join(s, "class/power_supply/max1726x_battery", k), v)
    write(os.path.join(s, "class/power_supply/max77963-charger/type"), "USB")
    write(os.path.join(s, "class/power_supply/max77963-charger/online"), online)
    for k, v in {"type": "Wireless", "online": "1", "status": "Charging", "capacity": "100"}.items():
        write(os.path.join(s, "class/power_supply/nfc-marker-battery", k), v)
    for k, v in {"brightness": light, "actual_brightness": light, "max_brightness": "2047"}.items():
        write(os.path.join(s, "class/backlight/rm_frontlight", k), v)
    write(os.path.join(s, "class/backlight/rm_keyboard_backlight/brightness"), "2")
    for i, (typ, soft) in enumerate((("wlan", "0"), ("bluetooth", "1"), ("nfc", "0"))):
        write(os.path.join(s, "class/rfkill/rfkill%d/type" % i), typ)
        write(os.path.join(s, "class/rfkill/rfkill%d/soft" % i), soft)
        write(os.path.join(s, "class/rfkill/rfkill%d/hard" % i), "0")
    write(os.path.join(s, "power/wake_lock"), "omarkable-panel")
    write(os.path.join(s, "power/wake_unlock"), "")
    write(os.path.join(s, "power/suspend_stats/success"), "5")
    write(os.path.join(s, "class/rtc/rtc0/wakealarm"), "")
    if light_user is not None:
        write(os.path.join(tmp, "run/omarkable-light-user"), light_user)
    write(os.path.join(tmp, "run/omarkable-panel.status"), "updates_full=3 lcdif_frames=10")
    write(os.path.join(tmp, "proc/uptime"), "100.0 50.0")
    write(os.path.join(tmp, "proc/interrupts"), " 200: 1 2 3 4 GIC lcdif\n")
    cmd = FakeCmd(tmp, profile)
    return FakeTablet(s, os.path.join(tmp, "run"), os.path.join(tmp, "proc"), cmd), cmd


class FastTime:
    """runner's time with short sleeps, so a phase of 1 s and the app waits pass quickly."""
    def __getattr__(self, k):
        return getattr(time, k)

    @staticmethod
    def sleep(s):
        time.sleep(min(s, 0.01))


class Restore(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.tmp)
        self.saved = (runner.Kbd, runner.time, signal.getsignal(signal.SIGTERM), signal.getsignal(signal.SIGINT),
                      signal.getsignal(signal.SIGHUP))

    def tearDown(self):
        runner.Kbd, runner.time = self.saved[0], self.saved[1]
        for sig, h in zip((signal.SIGTERM, signal.SIGINT, signal.SIGHUP), self.saved[2:]):
            signal.signal(sig, h)

    def test_restore_puts_back_what_it_found(self):
        t, cmd = fake_tablet(self.tmp)
        found = runner.capture(t)
        self.assertEqual((found["profile"], found["light"], found["light_user"], found["workspace"]),
                         ("saver", 2047, "2047\n", "2"))
        runner.set_profile(t, "balanced")
        runner.set_light(t, 1023)
        runner.take_lock(t, 60)
        cmd(["swaymsg", "workspace 9"], True, 1)
        self.assertEqual(t.rd(runner.FL + "/brightness"), "1023")
        self.assertIn(runner.LOCK, t.rd("power/wake_lock"))
        back = runner.restore(t, found, {"windows": [], "scratch": []})
        self.assertTrue(all(v == "ok" for k, v in back), back)
        self.assertEqual(cmd.profile, "saver")
        self.assertEqual(t.rd(runner.FL + "/brightness"), "2047")
        with open(os.path.join(self.tmp, "run/omarkable-light-user")) as f:
            self.assertEqual(f.read(), "2047\n")
        self.assertEqual(t.rd("power/wake_lock"), "omarkable-panel")
        self.assertEqual(cmd.ws, "2")

    def test_restore_exact_raw_level_and_no_saved_level(self):
        t, cmd = fake_tablet(self.tmp, light="777", light_user=None)
        found = runner.capture(t)
        runner.set_light(t, 2047)
        runner.restore(t, found, {"windows": [], "scratch": []})
        self.assertEqual(t.rd(runner.FL + "/brightness"), "777")      # not 15 % of 2047 (307)
        self.assertFalse(os.path.exists(os.path.join(self.tmp, "run/omarkable-light-user")))

    def test_refuses_on_a_charger(self):
        t, cmd = fake_tablet(self.tmp, online="1")
        pl = planmod.parse("idle-saver-off saver off none 30 180", "t")
        out = os.path.join(self.tmp, "out")
        self.assertEqual(runner.Run(t, pl, out).go(), 3)
        with open(os.path.join(out, "state")) as f:
            self.assertIn("refused: plugged in", f.read())
        changed = [c for c in cmd.calls if c[:2] in (["omarkable-display", "profile"], ["omarkable-status", "light-set"])]
        self.assertEqual(changed, [])

    def run_plan(self, t, cmd, text):
        runner.Kbd, runner.time = FakeKbd, FastTime()
        FakeKbd.cmd = cmd
        pl = planmod.parse(text, "t")
        for p in pl["phases"]:
            p["settle"], p["measure"], p["max"] = 0, 1, 1
        out = os.path.join(os.path.dirname(t.sysfs), "out")
        runner.SAMPLE_S = 0.05
        try:
            rc = runner.Run(t, pl, out, "abc123", {"epub": None, "pdf": None}).go()
        finally:
            runner.SAMPLE_S = 2.0
        with open(os.path.join(out, "meta.json")) as f:
            meta = json.load(f)
        with open(os.path.join(out, "state")) as f:
            state = f.read()
        return rc, meta, state, out

    def test_pin_lock_during_typing_aborts_and_restores(self):
        t, cmd = fake_tablet(self.tmp)
        cmd.lock_after_taps = 5
        rc, meta, state, out = self.run_plan(t, cmd, "idle-balanced-medium balanced medium none 30 180\n"
                                                     "typing-balanced-medium balanced medium typing 30 180\n")
        self.assertEqual(rc, 4)
        self.assertIn("aborted: the PIN lock came up", state)
        self.assertEqual(cmd.profile, "saver")
        self.assertEqual(t.rd(runner.FL + "/brightness"), "2047")
        self.assertEqual([w["id"] for w in cmd.windows], [11])        # ours closed, his reader kept
        self.assertEqual(t.rd("power/wake_lock"), "omarkable-panel")
        self.assertEqual([k for k, lk in FakeKbd.log if lk], [])       # not one key into the lock
        self.assertFalse(os.path.exists(os.path.join(out, "scratch")))
        self.assertTrue(meta["left_locked"])
        self.assertEqual(meta["found"]["profile"], "saver")

    def test_a_run_records_metadata_without_private_names(self):
        t, cmd = fake_tablet(self.tmp)
        rc, meta, state, out = self.run_plan(t, cmd, "idle-saver-off saver off none 30 180\n"
                                                     "idle-balanced-off balanced off none 30 180\n")
        self.assertEqual(rc, 0, state)
        self.assertIn("done", state)
        for k in ("build", "kernel", "git", "found", "start", "end", "plan"):
            self.assertIn(k, meta)
        self.assertEqual(meta["build"], "9.9.9-test")
        self.assertEqual(meta["start"]["battery"]["temp_c"], 25.1)
        self.assertTrue(meta["start"]["wifi"]["connected"])
        self.assertEqual(meta["start"]["pen"]["status"], "Charging")
        with open(os.path.join(out, "meta.json")) as f:
            raw = f.read()
        self.assertNotIn("HisHomeNetwork", raw)
        s = battbench.analyze_dir(out)
        self.assertNotIn("HisHomeNetwork", json.dumps(s))
        self.assertEqual(cmd.profile, "saver")
        with open(os.path.join(out, "phases.jsonl")) as f:
            recs = [json.loads(l) for l in f]
        self.assertEqual([r["name"] for r in recs], ["idle-saver-off", "idle-balanced-off"])
        self.assertEqual(cmd.ws, "2")                  # idle ran on workspace 9, focus back where it was
        self.assertEqual([x["phase"] for x in s["phases"]], ["idle-saver-off", "idle-balanced-off"])

    def test_a_run_records_the_bridges_own_switches(self):
        # meta.json's features (session.conf, runner.features) and features_bridge (the bridge's status line),
        # both public in the summary, whose first line names the switches that were on.
        t, cmd = fake_tablet(self.tmp)
        conf = os.path.join(self.tmp, "state", "session.conf")
        write(conf, "OMK_REFRESH_LEVEL=calm\nOMK_FEAT_DRAW_ONCE=on\nOMK_FEAT_FLASH_ON_VIEW=off\n")
        write(os.path.join(t.run, "omarkable-panel.status"),
              "version=0.6.1\nupdates_fast=3\nfeatures=draw-once=1 flash-on-view=0 color-ink-final=0\n")
        old = os.environ.get("OMK_STATE_CONF")
        os.environ["OMK_STATE_CONF"] = conf
        try:
            rc, meta, state, out = self.run_plan(t, cmd, "idle-saver-off saver off none 30 180\n")
        finally:
            if old is None:
                os.environ.pop("OMK_STATE_CONF", None)
            else:
                os.environ["OMK_STATE_CONF"] = old
        self.assertEqual(rc, 0, state)
        self.assertEqual(meta["features"], {"OMK_FEAT_DRAW_ONCE": "on", "OMK_FEAT_FLASH_ON_VIEW": "off"})
        self.assertEqual(meta["features_bridge"], {"DRAW_ONCE": 1, "FLASH_ON_VIEW": 0, "COLOR_INK_FINAL": 0})
        s = battbench.analyze_dir(out)
        self.assertEqual(s["run"]["features_bridge"]["DRAW_ONCE"], 1)
        self.assertIn("switches on: DRAW_ONCE", battbench.show_summary(s).splitlines()[0])

    def test_the_counters_keep_color_ink_and_direct_ink_apart(self):
        # bridge 0.6.3: color-ink-final's updates_color_ink and direct ink's updates_ink are two keys, so each
        # phase records both (0.6.2 printed updates_ink twice and the last line won)
        t, _ = fake_tablet(self.tmp)
        write(os.path.join(t.run, "omarkable-panel.status"),
              "updates_fast=3\nupdates_color_ink=7\nupdates_ink=2\nlcdif_frames=10\n")
        self.assertEqual(runner.panel_counters(t), {"fast": 3, "color_ink": 7, "ink": 2, "lcdif_frames": 10})

    def test_a_run_records_the_developer_switches(self):
        # OMK_FEAT_<NAME> in session.conf (omarkable-display feature): each switch is measured on its own,
        # so meta.json says which were on; an absent switch is off and not listed.
        conf = os.path.join(self.tmp, "session.conf")
        with open(conf, "w") as f:
            f.write("OMK_SCALE=1.75\nOMK_FEAT_DIRECT_INK=on\nOMK_FEAT_OTHER=off\n")
        old = os.environ.get("OMK_STATE_CONF")
        os.environ["OMK_STATE_CONF"] = conf
        try:
            t, cmd = fake_tablet(tempfile.mkdtemp(dir=self.tmp))
            rc, meta, state, out = self.run_plan(t, cmd, "idle-saver-off saver off none 30 180\n")
        finally:
            if old is None:
                os.environ.pop("OMK_STATE_CONF", None)
            else:
                os.environ["OMK_STATE_CONF"] = old
        self.assertEqual(rc, 0, state)
        self.assertEqual(meta["features"], {"OMK_FEAT_DIRECT_INK": "on", "OMK_FEAT_OTHER": "off"})

    def test_a_switch_without_a_line_is_recorded_as_the_daemon_reports_it(self):
        # defaultson (2026-12-31): draw-once, direct ink and the new keyboard are on while session.conf has no
        # line for them, so a run records every switch the display daemon's status lists (its built-in
        # defaults), with session.conf's own lines on top
        conf = os.path.join(self.tmp, "session.conf")
        write(conf, "OMK_SCALE=1.75\nOMK_FEAT_OSK_DARK=off\n")

        class T:
            def user(self, *argv, **kw):
                return 0, json.dumps({"features": {"OMK_FEAT_DRAW_ONCE": "on", "OMK_FEAT_OSK_DARK": "on",
                                                   "OMK_FEAT_SLUMBER": "off"}}), ""
        old = os.environ.get("OMK_STATE_CONF")
        os.environ["OMK_STATE_CONF"] = conf
        try:
            got = runner.features(T())
        finally:
            if old is None:
                os.environ.pop("OMK_STATE_CONF", None)
            else:
                os.environ["OMK_STATE_CONF"] = old
        self.assertEqual(got, {"OMK_FEAT_DRAW_ONCE": "on", "OMK_FEAT_OSK_DARK": "off", "OMK_FEAT_SLUMBER": "off"})

    def test_a_switch_without_a_line_and_no_daemon_reads_its_default(self):
        # review low (defaultson): with the daemon down and no line, a default-on switch read "off", so putting
        # back a found "on" wrote a line for nothing; the bench keeps omarkable-display's DEFAULT_ON
        conf = os.path.join(self.tmp, "session.conf")
        write(conf, "OMK_SCALE=1.75\n")

        class T:
            def user(self, *argv, **kw):
                return 1, "", "omarkable-display: no daemon"
        old = os.environ.get("OMK_STATE_CONF")
        os.environ["OMK_STATE_CONF"] = conf
        try:
            self.assertEqual(runner.switch_value(T(), {"kind": "feature", "key": "draw-once"}), "on")
            self.assertEqual(runner.switch_value(T(), {"kind": "feature", "key": "osk-overlay"}), "on")
            self.assertEqual(runner.switch_value(T(), {"kind": "feature", "key": "slumber"}), "off")
        finally:
            if old is None:
                os.environ.pop("OMK_STATE_CONF", None)
            else:
                os.environ["OMK_STATE_CONF"] = old
        src = os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(
            os.path.abspath(__file__)))))), "rootfs", "bin", "omarkable-display")
        with open(src) as f:
            m = re.search(r"DEFAULT_ON = frozenset\(FEATURES\[n\]\[0\] for n in \(([^)]*)\)\)", f.read())
        self.assertIsNotNone(m, "omarkable-display's DEFAULT_ON")
        names = re.findall(r'"([a-z-]+)"', m.group(1))
        self.assertEqual(sorted(runner.feature_conf_key(n) for n in names), sorted(runner.FEATURE_DEFAULT_ON))

    def test_sleep_pen_on_keeps_the_charger_switch_on(self):
        for pen, want in (("on", True), ("off", False), ("product", False)):
            t, cmd = fake_tablet(tempfile.mkdtemp(dir=self.tmp))
            rc, meta, state, out = self.run_plan(t, cmd, "s saver off sleep 0 600 pen=%s\n" % pen)
            self.assertEqual(rc, 0, state)
            with open(os.path.join(out, "phases.jsonl")) as f:
                rec = json.loads(f.readline())
            self.assertEqual(cmd.charger_on_asleep, want, pen)
            self.assertEqual(rec["pen_switch_rewrites"] > 0, want)
            self.assertEqual(rec["pen"], pen)
            self.assertEqual(len(rec["suspends"]), 1)
            self.assertEqual(t.rd("class/rfkill/rfkill2/soft"), "0")       # the guard put it back
            self.assertEqual(t.rd("power/wake_lock"), "omarkable-panel")

    def hook_paths(self):
        saved = dict(runner.DEV_SLEEP_HOOKS)
        self.addCleanup(lambda: runner.DEV_SLEEP_HOOKS.update(saved))
        d = os.path.join(self.tmp, "hooks")
        for k in runner.DEV_SLEEP_HOOKS:
            runner.DEV_SLEEP_HOOKS[k] = os.path.join(d, "dev-%s-sleep" % k)
        return runner.DEV_SLEEP_HOOKS

    def test_sleep_hooks_are_written_for_the_sleep_and_removed_after(self):
        """bt=, wakenet=, kblight= (lane sleepgap2): each writes its developer file for its sleep only."""
        paths = self.hook_paths()
        for opts, want in (("bt=up wakenet=off kblight=0", {"bt": "up\n", "kblight": "0\n", "wakenet": "off\n"}),
                           ("bt=up", {"bt": "up\n"}), ("kblight=0", {"kblight": "0\n"}), ("", {})):
            t, cmd = fake_tablet(tempfile.mkdtemp(dir=self.tmp))
            rc, meta, state, out = self.run_plan(t, cmd, "s saver off sleep 0 600 pen=off %s\n" % opts)
            self.assertEqual(rc, 0, state)
            self.assertEqual(cmd.hooks_asleep, want, opts)
            self.assertEqual([k for k, p in paths.items() if os.path.exists(p)], [], opts)
            with open(os.path.join(out, "phases.jsonl")) as f:
                rec = json.loads(f.readline())
            self.assertEqual({k: rec[k] for k in ("bt", "wakenet", "kblight")},
                             {k: want.get(k, "product\n").strip() for k in ("bt", "wakenet", "kblight")})

    def test_restore_removes_a_left_sleep_hook(self):
        paths = self.hook_paths()
        for p in paths.values():
            write(p, "up\n")
        t, cmd = fake_tablet(self.tmp)
        found = runner.capture(t)
        back = runner.restore(t, found, {"windows": [], "scratch": []})
        self.assertTrue(all(v == "ok" for k, v in back), back)
        self.assertEqual([p for p in paths.values() if os.path.exists(p)], [])

    def test_btclosed_sets_the_kernel_switch_for_its_phase_and_cycles_a_blocked_radio(self):
        """btclosed= (lane btclosed): the runner writes omk_sleep_closed for the phase, powers the blocked
        controller on and off once so its state follows, blocks it again, and puts the value found back."""
        for found, opts, want in (("N", "btclosed=1", "Y"), ("Y", "btclosed=0", "N"), ("N", "btclosed=0", "N")):
            t, cmd = fake_tablet(tempfile.mkdtemp(dir=self.tmp), bt_param=found)
            rc, meta, state, out = self.run_plan(t, cmd, "s saver off sleep 0 600 pen=off %s\n" % opts)
            self.assertEqual(rc, 0, state)
            self.assertEqual(cmd.bt_param_asleep, want, opts)
            self.assertEqual(t.rd("module/btnxpuart/parameters/omk_sleep_closed"), found, opts)   # as found
            self.assertEqual(t.rd("class/rfkill/rfkill1/soft"), "1", opts)                       # blocked again
            self.assertEqual([(x[0], x[1]) for x in cmd.btmgmt], [(["--index", "0", "power", "on"], False)], opts)
            with open(os.path.join(out, "phases.jsonl")) as f:
                rec = json.loads(f.readline())
            self.assertEqual(rec["btclosed"], opts.split("=")[1])
            self.assertEqual(rec["bt_closed"]["cycle"], "powered on")
            self.assertEqual(rec["bt_closed"]["back"], "1")
            self.assertEqual(rec["bt_closed"]["now"], want)
            self.assertIn("hci0: Entering ps_state = 0x00 (open)", rec["bt_closed"]["ps"])
            self.assertEqual("hci0: Entering ps_state = 0x01 (closed)" in rec["bt_closed"]["ps"], want == "Y", opts)
        # an awake phase too, and a phase without the option leaves the kernel's value alone
        t, cmd = fake_tablet(tempfile.mkdtemp(dir=self.tmp), bt_param="N")
        rc, meta, state, out = self.run_plan(t, cmd, "a saver off none 25 90 btclosed=1\nb saver off none 25 90\n")
        self.assertEqual(rc, 0, state)
        with open(os.path.join(out, "phases.jsonl")) as f:
            recs = [json.loads(l) for l in f]
        self.assertEqual([r.get("btclosed") for r in recs], ["1", None])
        self.assertEqual(len(cmd.btmgmt), 1)
        self.assertEqual(t.rd("module/btnxpuart/parameters/omk_sleep_closed"), "N")

    def test_btclosed_leaves_bluetooth_he_has_on_alone(self):
        t, cmd = fake_tablet(self.tmp, bt_param="N")
        t.wr("class/rfkill/rfkill1/soft", "0")
        rc, meta, state, out = self.run_plan(t, cmd, "s saver off sleep 0 600 pen=off btclosed=1\n")
        self.assertEqual(rc, 0, state)
        self.assertEqual(getattr(cmd, "btmgmt", []), [])
        self.assertEqual(t.rd("class/rfkill/rfkill1/soft"), "0")
        self.assertEqual(cmd.bt_param_asleep, "Y")       # the parameter is written all the same
        self.assertEqual(t.rd("module/btnxpuart/parameters/omk_sleep_closed"), "N")
        with open(os.path.join(out, "phases.jsonl")) as f:
            self.assertTrue(json.loads(f.readline())["bt_closed"]["cycle"].startswith("skipped"))

    def test_btclosed_refused_on_a_kernel_without_the_parameter(self):
        t, cmd = fake_tablet(self.tmp)      # omk8: no omk_sleep_closed
        pl = planmod.parse("s saver off sleep 0 600 pen=off btclosed=1\n", "t")
        out = os.path.join(self.tmp, "out")
        self.assertEqual(runner.Run(t, pl, out).go(), 3)
        with open(os.path.join(out, "state")) as f:
            self.assertIn("omk_sleep_closed", f.read())
        self.assertEqual([c for c in cmd.calls if c[:2] == ["omarkable-display", "sleep"] or c[0] == "btmgmt"], [])

    def test_restore_puts_the_bluetooth_switch_back(self):
        # review (quick, low): a cycle cut short (a failed re-block, a signal) must not leave Bluetooth on
        t, cmd = fake_tablet(self.tmp, bt_param="N")
        found = runner.capture(t)
        t.wr("class/rfkill/rfkill1/soft", "0")
        back = runner.restore(t, found, {"windows": [], "scratch": []})
        self.assertTrue(all(v == "ok" for k, v in back), back)
        self.assertEqual(t.rd("class/rfkill/rfkill1/soft"), "1")

    def test_a_failed_reblock_is_retried_and_reported(self):
        t, cmd = fake_tablet(self.tmp, bt_param="N")
        real = t.wr
        fails = []

        def wr(rel, value):
            if rel == "class/rfkill/rfkill1/soft" and value == "1" and not fails:
                fails.append(rel)
                raise OSError(5, "Input/output error")
            return real(rel, value)
        t.wr = wr
        rec = runner.bt_closed_set(t, "1")
        self.assertEqual(fails, ["class/rfkill/rfkill1/soft"])
        self.assertEqual(t.rd("class/rfkill/rfkill1/soft"), "1")
        self.assertEqual(rec["back"], "1")

    def test_restore_puts_the_kernel_switch_back(self):
        t, cmd = fake_tablet(self.tmp, bt_param="N")
        found = runner.capture(t)
        self.assertEqual(found["bt_closed"], "N")
        t.wr("module/btnxpuart/parameters/omk_sleep_closed", "Y")
        back = runner.restore(t, found, {"windows": [], "scratch": []})
        self.assertTrue(all(v == "ok" for k, v in back), back)
        self.assertEqual(t.rd("module/btnxpuart/parameters/omk_sleep_closed"), "N")
        t2, cmd2 = fake_tablet(tempfile.mkdtemp(dir=self.tmp))
        self.assertIsNone(runner.capture(t2)["bt_closed"])
        self.assertTrue(all(v == "ok" for k, v in runner.restore(t2, runner.capture(t2), {"windows": [], "scratch": []})))

    def test_nfc_phases_hold_the_switch_and_put_back_what_they_found(self):
        # the penstock lane: the NFC chip's awake cost, blocked then unblocked; the Marker rule's daemon
        # (omarkable-marker.service) stopped meanwhile, the switch and the daemon as found afterwards
        for found_soft in ("1", "0"):
            t, cmd = fake_tablet(tempfile.mkdtemp(dir=self.tmp))
            t.wr("class/rfkill/rfkill2/soft", found_soft)
            rc, meta, state, out = self.run_plan(t, cmd, "a balanced off none 30 180 nfc=off\n"
                                                         "b balanced off none 30 180 nfc=on\n"
                                                         "c balanced off none 30 180\n")
            self.assertEqual(rc, 0, state)
            with open(os.path.join(out, "phases.jsonl")) as f:
                recs = [json.loads(l) for l in f]
            self.assertEqual([r.get("nfc", {}).get("soft_end") for r in recs], ["1", "0", None])
            self.assertEqual(recs[1]["nfc"]["pen"]["status"], "Charging")
            self.assertEqual(cmd.marker_calls, ["stop", "start", "stop", "start"])   # back on between phases
            self.assertEqual((t.rd("class/rfkill/rfkill2/soft"), cmd.marker), (found_soft, "active"))
            self.assertEqual((meta["found"]["pen_switch"], meta["found"]["marker_active"]), (found_soft, True))
        # a daemon found stopped stays stopped
        t, cmd = fake_tablet(tempfile.mkdtemp(dir=self.tmp))
        cmd.marker = "inactive"
        rc, meta, state, out = self.run_plan(t, cmd, "a balanced off none 30 180 nfc=on\n")
        self.assertEqual((rc, cmd.marker, cmd.marker_calls, t.rd("class/rfkill/rfkill2/soft")),
                         (0, "inactive", ["stop"], "0"))

    def test_an_nfc_phase_refuses_when_the_rule_cannot_be_stopped(self):
        # review (low): a daemon that keeps running would move the switch during the measurement
        t, cmd = fake_tablet(self.tmp)
        real = cmd.__call__

        def stuck(argv, user, timeout):
            if argv[:2] == ["systemctl", "stop"]:
                cmd.calls.append(argv)
                return 1, "", "Failed to stop"
            return real(argv, user, timeout)
        t.cmd = stuck
        rc, meta, state, out = self.run_plan(t, cmd, "a balanced off none 30 180 nfc=off\n")
        self.assertEqual(rc, 4)
        self.assertIn("could not stop omarkable-marker.service", state)
        self.assertEqual(t.rd("class/rfkill/rfkill2/soft"), "0")      # never moved

    def test_typing_stops_at_the_lock_before_the_next_key(self):
        import threading
        t, cmd = fake_tablet(self.tmp)
        runner.time = FastTime()
        FakeKbd.cmd = cmd
        cmd.lock_after_taps = 5
        r = runner.Run(t, planmod.parse("x saver off none 30 180", "t"), os.path.join(self.tmp, "o"))
        r.kbd = FakeKbd()
        stop = threading.Event()
        threading.Timer(1.0, stop.set).start()
        r.typing(stop, {"n": 0, "lat": []})
        self.assertTrue(r.locked.is_set())
        self.assertEqual(len(FakeKbd.log), 5)
        self.assertEqual([k for k, lk in FakeKbd.log if lk], [])

    def test_app_command_quotes_paths(self):
        t, cmd = fake_tablet(self.tmp)
        runner.time = FastTime()
        book = os.path.join(self.tmp, "it's a book.pdf")
        write(book, "%PDF-1.4\n")
        r = runner.Run(t, planmod.parse("x saver off none 30 180", "t"), os.path.join(self.tmp, "o"), books={"pdf": book})
        os.makedirs(r.out)
        r.ensure_app("pdf")
        execs = [c[1] for c in cmd.calls if c[0] == "swaymsg" and c[1].startswith("exec ")]
        import shlex
        self.assertEqual(execs, ["exec env XDG_CONFIG_HOME=%s koreader %s" % (
            shlex.quote(os.path.join(r.out, "scratch", "xdg")), shlex.quote(book))])

    def test_signal_restores(self):
        t, cmd = fake_tablet(self.tmp)
        runner.Kbd, runner.time = FakeKbd, FastTime()
        FakeKbd.cmd = cmd
        pl = planmod.parse("idle-performance-full performance full none 30 180\n", "t")
        pl["phases"][0]["settle"], pl["phases"][0]["measure"] = 0, 30
        r = runner.Run(t, pl, os.path.join(self.tmp, "out"))
        signal.signal(signal.SIGALRM, lambda *a: os.kill(os.getpid(), signal.SIGTERM))
        signal.setitimer(signal.ITIMER_REAL, 0.5)
        try:
            rc = r.go()
        finally:
            signal.setitimer(signal.ITIMER_REAL, 0)
            signal.signal(signal.SIGALRM, signal.SIG_DFL)
        self.assertEqual(rc, 4)
        self.assertEqual((cmd.profile, t.rd(runner.FL + "/brightness")), ("saver", "2047"))


class Driver(unittest.TestCase):
    def test_dry_run_over_wifi(self):
        tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, tmp)
        write(os.path.join(tmp, ".config/omarkable/wake.conf"), "IP=10.9.8.7\n")
        write(os.path.join(tmp, "ssh.conf"), "Host omk-full\n")
        env = dict(os.environ, HOME=tmp, OMK_BENCH_STATE=os.path.join(tmp, "state"),
                   OMK_SYNC_SSH_CONFIG=os.path.join(tmp, "ssh.conf"))
        p = subprocess.run(["bash", os.path.join(TOOL, "run.sh"), "--plan", "quick", "--wifi", "--dry-run"],
                           capture_output=True, text=True, env=env)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("HostName=10.9.8.7", p.stdout)
        self.assertIn("-F %s" % os.path.join(tmp, "ssh.conf"), p.stdout)
        self.assertIn("systemd-run --unit omk-battbench-", p.stdout)
        self.assertIn("--pdf /tmp/omk-battbench/", p.stdout)
        self.assertNotIn("--epub", p.stdout)          # the tablet's starter book

    def test_run_id_checked(self):
        for action in ("--fetch", "--status", "--stop"):
            p = subprocess.run(["bash", os.path.join(TOOL, "run.sh"), action, "x; touch /tmp/omk-pwned", "--dry-run"],
                               capture_output=True, text=True)
            self.assertEqual(p.returncode, 2, (action, p.stdout))
            self.assertIn("not a run ID", p.stderr)
            self.assertNotIn("touch", p.stdout)

    def test_missing_book_refused(self):
        tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, tmp)
        env = dict(os.environ, HOME=tmp, OMK_BENCH_STATE=os.path.join(tmp, "state"))
        p = subprocess.run(["bash", os.path.join(TOOL, "run.sh"), "--plan", "quick", "--host", "nohost.invalid"],
                           capture_output=True, text=True, env=env)
        self.assertEqual(p.returncode, 2)
        self.assertIn("--pdf FILE", p.stderr)


# ---- benchv2: the coulomb counter (QH:QL), the A/B mode and its paired statistics -------------------------
def counter_run(tmp, mw_list, secs, v=7.8, noise_mw=600.0, start_raw=(1 << 32) - 3000000, seed=1, ab=None):
    """A synthetic raw run: phases of SECS s at the draws MW_LIST; the 2 s current_now samples carry NOISE_MW
    of sampling noise (sd), the counter (QH:QL, 32 bits, crossing its wrap) integrates the true draw."""
    import random
    rnd = random.Random(seed)
    lsb = planmod.COUNTER_LSB_UAH
    t, raw = 1798660000.0, start_raw
    gauge = ["# epoch charge_now charge_counter capacity_hires capacity current_now current_avg voltage_now "
             "power_now power_avg temp light charger_online qhql"]
    recs, acc = [], 0.0
    for k, mw in enumerate(mw_list):
        t0, raw0 = t, raw
        for _ in range(int(secs / 2)):
            ua = mw / v * 1000
            i_now = -int((mw + rnd.gauss(0, noise_mw)) / v * 1000)
            gauge.append("%.3f 3000000 9000000 60.0 60 %d %d %d 0 0 250 0 0 %d" % (
                t, i_now, -int(ua), int(v * 1e6), raw))
            acc += ua * 2.0 / 3600 / lsb       # LSBs drained in these 2 s
            whole = int(acc)
            acc -= whole
            raw = (raw - whole) % (1 << 32)
            t += 2.0
        rec = {"name": "ph%02d" % k, "profile": "balanced", "light_value": 0, "workload": "none", "settle": 0,
               "min": secs, "max": secs, "t_settle": t0, "t_start": t0, "t_end": t, "measure_s": secs,
               "actions": 0, "latency": [], "panel": {}, "qhql": [[t0, raw0], [t, raw]]}
        if ab:
            rec["name"] = "ab-%02d-%s" % (k // 2 + 1, "ab"[k % 2])
            rec["ab"] = {"arm": "ab"[k % 2], "cycle": k // 2 + 1, "value": ("off", "on")[k % 2]}
        recs.append(rec)
    gauge.append("%.3f 3000000 9000000 60.0 60 -150000 -150000 %d 0 0 250 0 0 %d" % (t, int(v * 1e6), raw))
    write(os.path.join(tmp, "gauge.log"), "\n".join(gauge) + "\n")
    write(os.path.join(tmp, "phases.jsonl"), "".join(json.dumps(r) + "\n" for r in recs))
    meta = {"id": "synthetic", "plan_name": "t", "battery": {"charge_full": "5525000"}}
    if ab:
        meta["ab"] = ab
    write(os.path.join(tmp, "meta.json"), json.dumps(meta))
    return tmp


class Counter(unittest.TestCase):
    def test_delta_and_wrap(self):
        d = battbench.counter_delta
        self.assertEqual(d(1000, 400), -600)
        self.assertEqual(d(0x00000100, 0xFFFFFF00), -512)      # draining through zero: the 32 bits wrap
        self.assertEqual(d(0xFFFFFF00, 0x00000100), 512)       # charging through the top
        self.assertEqual(d(5, 5), 0)

    def test_mw(self):
        # battery2's idle trace: 40.51 uAh of the pack in 1.019 s at 7.85 V = 143 mA = 1123 mW
        lsb = planmod.COUNTER_LSB_UAH
        raw0 = 1523 * 65536 + 63594
        raw1 = raw0 - int(round(40.51 / lsb))
        self.assertAlmostEqual(battbench.counter_mw(raw0, raw1, 1.019, 7.85), 1123.4, delta=1.0)
        self.assertAlmostEqual(planmod.COUNTER_LSB_UAH, 2500 / 65536.0)

    def test_noise_constant_from_battery2s_idle_trace(self):
        # 416 s of QH:QL at 1 s (idle Saver Off, 2026-12-30): sd of 60 s window means about 62 mW and
        # K = sd^2 x T about 230,000 mW^2 s (the battery2 lane's figures)
        pts = []
        with battbench.opener(os.path.join(DATA, "qhql", "idle-saver-off.txt")) as f:
            for line in f:
                w = line.split()
                pts.append((float(w[0]), int(w[1]) * 65536 + int(w[2])))
        k, sd = battbench.k_estimate(pts, 7.6, 60)
        self.assertTrue(35 <= sd <= 95, sd)
        self.assertTrue(120000 <= k <= 400000, k)

    def test_phase_measured_by_the_counter_not_the_samples(self):
        tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, tmp)
        s = battbench.analyze_dir(counter_run(tmp, [1200, 1500], 150))
        a, b = s["phases"]
        self.assertEqual(a["method"], "qhql")
        self.assertAlmostEqual(a["mW"], 1200, delta=2)        # the counter's integral, no sampling noise
        self.assertAlmostEqual(b["mW"], 1500, delta=2)
        self.assertIn("mW_samples", a)                        # the 2 s current_now mean kept as a trace
        self.assertGreater(abs(a["mW_samples"] - 1200) + abs(b["mW_samples"] - 1500), 4)

    def test_without_the_counter_the_samples_stay_the_measure(self):
        tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, tmp)
        counter_run(tmp, [1200], 150)
        with open(os.path.join(tmp, "phases.jsonl")) as f:
            r = json.loads(f.read())
        r.pop("qhql")
        write(os.path.join(tmp, "phases.jsonl"), json.dumps(r) + "\n")
        with open(os.path.join(tmp, "gauge.log")) as f:
            g = [" ".join(l.split()[:-1]) for l in f]
        write(os.path.join(tmp, "gauge.log"), "\n".join(g) + "\n")
        a = battbench.analyze_dir(tmp)["phases"][0]
        self.assertEqual(a["method"], "samples")

    def test_sleep_by_the_counter_with_the_offset_floor(self):
        rows, t, raw = [], 1798660000.0, 5000000
        lsb = planmod.COUNTER_LSB_UAH
        for k in range(10):          # awake at 150 mA before the sleep
            rows.append({"t": t, "i": -150000, "v": 7600000, "q": 2460000, "soc": 50.0, "qhql": raw})
            t += 2
            raw -= int(150000 * 2 / 3600 / lsb)
        entry, exit_ = t - 1, t - 1 + 3600         # one hour asleep at 11.7 mA
        raw -= int(11700 * 3600 / 3600 / lsb)
        t = exit_ + 1
        for k in range(10):
            rows.append({"t": t, "i": -150000, "v": 7600000, "q": 2440000, "soc": 49.8, "qhql": raw})
            t += 2
            raw -= int(150000 * 2 / 3600 / lsb)
        r = battbench.sleep_calc(rows, [(entry, exit_)])
        self.assertEqual(r["method"], "qhql")
        self.assertAlmostEqual(r["mW"], 11.7 * 7.6, delta=1.5)     # 88.9 mW, battery2's S1
        self.assertAlmostEqual(r["floor_mW"], 0.78125 * 7.6, delta=0.1)
        self.assertNotIn("few-gauge-steps", r["flags"])            # charge_now's 4 steps are only the check
        self.assertIn("charge_now", r)


class ABPlan(unittest.TestCase):
    def test_switch_specs(self):
        sw = planmod.parse_switch("draw-once")
        self.assertEqual((sw["kind"], sw["key"], sw["a"], sw["b"]), ("feature", "draw-once", "off", "on"))
        self.assertEqual(planmod.parse_switch("feature:flash-on-view")["key"], "flash-on-view")
        sw = planmod.parse_switch("profile:saver,performance")
        self.assertEqual((sw["kind"], sw["a"], sw["b"]), ("profile", "saver", "performance"))
        self.assertEqual(planmod.parse_switch("light:off,medium")["b"], "medium")
        sw = planmod.parse_switch("display:wake-net:on,off")
        self.assertEqual((sw["kind"], sw["key"], sw["a"], sw["b"]), ("display", "wake-net", "on", "off"))
        for bad in ("", "x;reboot", "profile:saver", "profile:saver,saver", "profile:saver,turbo",
                    "light:off,9", "display:wake-net", "nosuch:a,b", "draw once", "display:a$b:on,off",
                    "display:profile:saver,balanced"):
            self.assertRaises(planmod.PlanError, planmod.parse_switch, bad)

    def test_schedule_interleaves_a_and_b(self):
        self.assertEqual(planmod.ab_schedule(3), [("a", 1), ("b", 1), ("a", 2), ("b", 2), ("a", 3), ("b", 3)])
        pl = planmod.ab_plan("draw-once", "typing", 5, 15)
        ph = pl["phases"]
        self.assertEqual(len(ph), 30)
        self.assertEqual([p["ab"]["arm"] for p in ph[:4]], ["a", "b", "a", "b"])
        self.assertTrue(all(p["settle"] == 30 and p["measure"] == 300 and p["workload"] == "typing" for p in ph))
        self.assertEqual(ph[1]["name"], "ab-01-b")
        self.assertEqual(pl["ab"]["kind"], "feature")
        pl = planmod.ab_plan("profile:saver,performance", "none", 3, 2)
        self.assertEqual([p["profile"] for p in pl["phases"]], ["saver", "performance"] * 2)
        pl = planmod.ab_plan("light:off,full", "none", 3, 1)
        self.assertEqual([p["light"] for p in pl["phases"]], [0, 2047])
        self.assertRaises(planmod.PlanError, planmod.ab_plan, "draw-once", "sleep", 5, 3)
        self.assertRaises(planmod.PlanError, planmod.ab_plan, "draw-once", "none", 0, 3)
        self.assertRaises(planmod.PlanError, planmod.ab_plan, "draw-once", "none", 5, 0)

    def test_sizing_matches_the_battery2_study(self):
        # K = 230,000 mW^2 s: +-20 mW on a difference needs about 74 min per arm (15 cycles of 5 + 5 min),
        # +-50 mW about 12 min per arm (z); with Student's t for the few pairs a few cycles more
        s = planmod.ab_size(20, 230000, 5)
        self.assertEqual(s["z_cycles"], 15)
        self.assertAlmostEqual(s["z_arm_min"], 74, delta=1.5)
        self.assertGreaterEqual(s["cycles"], s["z_cycles"])
        s = planmod.ab_size(50, 230000, 4)
        self.assertAlmostEqual(s["z_arm_min"], 12, delta=1)
        self.assertLessEqual(s["cycles"], 6)


class ABSizeGuard(unittest.TestCase):
    def test_a_target_of_zero_is_an_error_not_a_traceback(self):
        # review (low): size --target-mw 0 divided by zero
        for bad in (0, -5):
            self.assertRaises(planmod.PlanError, planmod.ab_size, bad)
        p = subprocess.run([sys.executable, os.path.join(TOOL, "battbench.py"), "size", "--target-mw", "0"],
                           capture_output=True, text=True)
        self.assertEqual(p.returncode, 2, p.stderr)
        self.assertNotIn("Traceback", p.stderr)


class Paired(unittest.TestCase):
    def synth(self, diff, cycles=15, minutes=5, k=230000.0, seed=7, drift=0.0):
        import random
        rnd = random.Random(seed)
        sd = (k / (minutes * 60)) ** 0.5
        a = [1250 + drift * i + rnd.gauss(0, sd) for i in range(cycles)]
        b = [1250 + diff + drift * (i + 0.5) + rnd.gauss(0, sd) for i in range(cycles)]
        return a, b

    def test_known_difference_found(self):
        a, b = self.synth(+60)
        r = battbench.paired(a, b)
        self.assertEqual(r["verdict"], "worse")
        self.assertLess(abs(r["mean_mW"] - 60), r["ci95_mW"])
        self.assertTrue(10 <= r["ci95_mW"] <= 35, r)        # about +-20 mW at 15 cycles of 5 min
        r = battbench.paired(*self.synth(-60, seed=3))
        self.assertEqual(r["verdict"], "better")

    def test_interval_is_calibrated(self):
        # 400 synthetic runs each: with no difference about 95 % read "same within noise"; the interval holds
        # a known difference about 95 % of the time; +60 mW at 15 cycles of 5 min is found nearly always
        same = sum(battbench.paired(*self.synth(0, seed=s))["verdict"] == "same within noise" for s in range(400))
        self.assertTrue(0.92 * 400 <= same <= 0.98 * 400, same)
        cover = found = 0
        for sd in range(400):
            r = battbench.paired(*self.synth(+60, seed=1000 + sd))
            cover += abs(r["mean_mW"] - 60) <= r["ci95_mW"]
            found += r["verdict"] == "worse"
        self.assertTrue(0.92 * 400 <= cover <= 0.98 * 400, cover)
        self.assertGreaterEqual(found, 0.97 * 400)

    def test_one_cycle_has_no_interval(self):
        r = battbench.paired([1200], [1300])
        self.assertIsNone(r["ci95_mW"])
        self.assertEqual(r["verdict"], "unknown (one cycle)")

    def test_analyze_an_ab_run(self):
        # 6 cycles of 150 s, B draws 150 mW more, noisy current_now; the counter crosses its wrap
        tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, tmp)
        import random
        rnd = random.Random(5)
        mws = []
        for c in range(6):
            mws += [1250 + rnd.gauss(0, 39), 1400 + rnd.gauss(0, 39)]
        ab = {"kind": "feature", "key": "draw-once", "a": "off", "b": "on", "workload": "none", "minutes": 2.5,
              "cycles": 6, "settle": 30}
        s = battbench.analyze_dir(counter_run(tmp, mws, 150, start_raw=40000, ab=ab))
        r = s["ab"]
        self.assertEqual(r["pairs"], 6)
        self.assertEqual(r["verdict"], "worse")
        # the pairs are the counter's own per-arm draws: their mean difference to the mW
        true_d = sum(mws[2 * c + 1] - mws[2 * c] for c in range(6)) / 6
        self.assertAlmostEqual(r["mean_mW"], true_d, delta=1.5)
        self.assertLess(abs(r["mean_mW"] - 150), 2.6 * r["ci95_mW"])
        self.assertIn("k_mW2s", r)
        self.assertIn("draw-once", battbench.show_summary(s))


class ABFakeCmd(FakeCmd):
    """FakeCmd with the developer switches (omarkable-display feature on|off NAME into session.conf) and a
    display setting (wake-net) whose value omarkable-display status reports."""

    def __init__(self, root, conf, found="off", wake_net="on"):
        FakeCmd.__init__(self, root)
        self.conf, self.wake_net, self.switch_calls = conf, wake_net, []
        if found is not None:
            write(conf, "OMK_SCALE=1.75\nOMK_FEAT_DRAW_ONCE=%s\n" % found)
        else:
            write(conf, "OMK_SCALE=1.75\n")

    def __call__(self, argv, user, timeout):
        a = argv
        if a[:2] == ["omarkable-display", "status"]:
            self.calls.append(argv)
            return 0, json.dumps({"profile": self.profile, "wake_net": self.wake_net, "autosleep": "15",
                                  "level": "calm"}), ""
        if a[:2] == ["omarkable-display", "feature"]:
            self.calls.append(argv)
            self.switch_calls.append(a[2])
            key = runner.feature_conf_key(a[3])
            with open(self.conf) as f:
                lines = [l for l in f.read().splitlines() if not l.startswith(key + "=")]
            write(self.conf, "\n".join(lines + ["%s=%s" % (key, a[2])]) + "\n")
            return 0, "", ""
        if a[:2] == ["omarkable-display", "wake-net"]:
            self.calls.append(argv)
            self.switch_calls.append(a[2])
            self.wake_net = a[2]
            return 0, "", ""
        return FakeCmd.__call__(self, argv, user, timeout)


class ABRunner(unittest.TestCase):
    setUp, tearDown = Restore.setUp, Restore.tearDown

    def run_ab(self, spec, found="off", cycles=2, lock_after=None, wake_net="on", on_counter=None):
        conf = os.path.join(self.tmp, "session.conf")
        old = os.environ.get("OMK_STATE_CONF")
        os.environ["OMK_STATE_CONF"] = conf
        self.addCleanup(lambda: os.environ.pop("OMK_STATE_CONF", None) if old is None
                        else os.environ.__setitem__("OMK_STATE_CONF", old))
        t, cmd0 = fake_tablet(tempfile.mkdtemp(dir=self.tmp))
        cmd = ABFakeCmd(cmd0.root, conf, found, wake_net)
        t.cmd = cmd
        state = {"raw": 7000}

        def counter():
            state["raw"] = (state["raw"] - 900) % (1 << 32)
            if on_counter:
                on_counter(t)
            return state["raw"]
        t.counter = counter
        runner.Kbd, runner.time = FakeKbd, FastTime()
        FakeKbd.cmd = cmd
        pl = planmod.ab_plan(spec, "none", 1, cycles)
        for p in pl["phases"]:
            p["settle"], p["measure"], p["max"] = 0, 1, 1
        out = os.path.join(os.path.dirname(t.sysfs), "out")
        runner.SAMPLE_S = 0.05
        try:
            rc = runner.Run(t, pl, out, "abc123", {"epub": None, "pdf": None}).go()
        finally:
            runner.SAMPLE_S = 2.0
        with open(os.path.join(out, "meta.json")) as f:
            meta = json.load(f)
        with open(os.path.join(out, "state")) as f:
            st = f.read()
        with open(conf) as f:
            conf_after = f.read()
        recs = [json.loads(l) for l in open(os.path.join(out, "phases.jsonl"))] if os.path.exists(
            os.path.join(out, "phases.jsonl")) else []
        return rc, meta, st, cmd, conf_after, recs

    def test_feature_ab_interleaves_and_restores_as_found(self):
        rc, meta, st, cmd, conf, recs = self.run_ab("draw-once", found="off")
        self.assertEqual(rc, 0, st)
        self.assertEqual(cmd.switch_calls, ["on", "off", "on", "off"])   # A off is as found: B on, A, B, back
        self.assertIn("OMK_FEAT_DRAW_ONCE=off", conf)
        self.assertEqual([r["ab"]["arm"] for r in recs], ["a", "b", "a", "b"])
        for r in recs:
            (t0, c0), (t1, c1) = r["qhql"]
            self.assertLess(t0, t1)
            self.assertNotEqual(c0, c1)
        self.assertEqual(meta["ab"]["key"], "draw-once")
        self.assertEqual(meta["ab"]["found"], "off")
        self.assertTrue(any(n.startswith("switch draw-once") and s == "ok" for n, s in meta["restored"]))
        self.assertEqual(meta["counter"], "qhql")

    def test_feature_found_on_is_put_back_on(self):
        rc, meta, st, cmd, conf, recs = self.run_ab("draw-once", found="on")
        self.assertEqual(rc, 0, st)
        self.assertEqual(cmd.switch_calls, ["off", "on", "off", "on"])
        self.assertIn("OMK_FEAT_DRAW_ONCE=on", conf)

    def test_display_setting_restored_after_an_abort(self):
        # the PIN lock comes up: the run stops and wake-net is put back to what it was
        rc, meta, st, cmd, conf, recs = self.run_ab("display:wake-net:off,on", wake_net="on", cycles=3)
        self.assertEqual(rc, 0, st)
        self.assertEqual(cmd.wake_net, "on")
        orig = runner.Run.phase

        def boom(self_, ph):
            if ph["name"] == "ab-01-b":
                raise runner.Abort("test stop")
            return orig(self_, ph)
        runner.Run.phase = boom
        try:
            rc, meta, st, cmd, conf, recs = self.run_ab("display:wake-net:off,on", wake_net="on", cycles=3)
        finally:
            runner.Run.phase = orig
        self.assertEqual(rc, 4)
        self.assertIn("aborted: test stop", st)
        self.assertEqual(cmd.wake_net, "on")
        self.assertEqual(cmd.switch_calls, ["off", "on"])

    def test_display_setting_without_a_status_value_is_refused(self):
        rc, meta, st, cmd, conf, recs = self.run_ab("display:no-such-key:a,b")
        self.assertEqual(rc, 4)
        self.assertIn("as found", st)
        self.assertEqual(cmd.switch_calls, [])


class ABDriver(unittest.TestCase):
    def test_dry_run_ab(self):
        tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, tmp)
        env = dict(os.environ, HOME=tmp, OMK_BENCH_STATE=os.path.join(tmp, "state"))
        p = subprocess.run(["bash", os.path.join(TOOL, "run.sh"), "--ab", "draw-once", "--workload", "typing",
                            "--minutes", "5", "--cycles", "15", "--dry-run"], capture_output=True, text=True, env=env)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("systemd-run --unit omk-battbench-", p.stdout)
        self.assertIn("--ab draw-once --workload typing --minutes 5 --cycles 15", p.stdout)
        self.assertIn("ab-01-a", p.stdout)        # the schedule printed before the start

    def test_bad_switch_refused(self):
        for bad in ("x;touch /tmp/omk-pwned", "profile:saver"):
            p = subprocess.run(["bash", os.path.join(TOOL, "run.sh"), "--ab", bad, "--workload", "none",
                                "--minutes", "5", "--cycles", "3", "--dry-run"], capture_output=True, text=True)
            self.assertEqual(p.returncode, 2, (bad, p.stdout))
            self.assertNotIn("touch", p.stdout)


class BookNames(unittest.TestCase):
    def test_a_book_name_never_reaches_a_remote_shell(self):
        # review (low): a quote in the book's name broke the remote mv; the book is now copied to its fixed
        # name, so no remote command holds the name at all
        tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, tmp)
        book = os.path.join(tmp, "it's a book.pdf")
        write(book, "%PDF-1.4\n")
        env = dict(os.environ, HOME=tmp, OMK_BENCH_STATE=os.path.join(tmp, "state"))
        p = subprocess.run(["bash", os.path.join(TOOL, "run.sh"), "--plan", "quick", "--pdf", book, "--dry-run"],
                           capture_output=True, text=True, env=env)
        self.assertEqual(p.returncode, 0, p.stderr)
        for line in p.stdout.splitlines():
            if line.startswith("ssh "):
                self.assertNotIn("book", line)
        self.assertTrue(any(l.startswith("scp ") and l.endswith("/bench.pdf") and book in l
                            for l in p.stdout.splitlines()), p.stdout)


class CounterRead(unittest.TestCase):
    """runner.read_counter against a fake i2c-dev: SMBus word reads (read_write 1, size 3 =
    I2C_SMBUS_WORD_DATA in include/uapi/linux/i2c.h; battery2's gauge-regs.py read the counter live with the
    same call) of QH, QL, QH, retried when QH moved in between."""

    def fake(self, words):
        calls = []
        seq = list(words)

        def ioctl(fd, req, arg):
            if req == runner.I2C_SLAVE_FORCE:
                calls.append(("addr", arg))
                return 0
            calls.append((arg.read_write, arg.command, arg.size))
            arg.data.contents.word = seq.pop(0)
            return 0
        saved = (runner.os.open, runner.os.close, runner.fcntl.ioctl)
        runner.os.open, runner.os.close, runner.fcntl.ioctl = (lambda *a: 99), (lambda fd: None), ioctl
        self.addCleanup(lambda: setattr(runner.fcntl, "ioctl", saved[2]))
        self.addCleanup(lambda: setattr(runner.os, "close", saved[1]))
        self.addCleanup(lambda: setattr(runner.os, "open", saved[0]))
        return calls

    def test_word_reads_and_the_retry(self):
        calls = self.fake([0x05F3, 0x1234, 0x05F3])
        self.assertEqual(runner.read_counter(), (0x05F3 << 16) | 0x1234)
        self.assertEqual(calls, [("addr", 0x36), (1, 0x4D, 3), (1, 0x4E, 3), (1, 0x4D, 3)])
        calls = self.fake([0x05F3, 0x0001, 0x05F2, 0x05F2, 0xFFF0, 0x05F2])   # QH moved: read again
        self.assertEqual(runner.read_counter(), (0x05F2 << 16) | 0xFFF0)

    def test_no_device_is_none(self):
        self.assertIsNone(runner.read_counter("/nonexistent/i2c-1"))


class FakeClock:
    """CLOCK_BOOTTIME as the alarm timer reads it: moved by the fake epoll (and by a test)."""
    def __init__(self, t=5000.0):
        self.t = t

    def __call__(self):
        return self.t


class FakeLibc:
    """timerfd_create and timerfd_settime as the kernel takes them; the timer's fd is a pipe's read end."""
    def __init__(self):
        self.created, self.armed, self.pipes = [], [], {}

    def timerfd_create(self, clockid, flags):
        r, w = os.pipe()
        self.pipes[r] = w
        self.created.append((clockid, flags))
        return r

    def timerfd_settime(self, fd, flags, its, old):
        v = its._obj.it_value
        self.armed.append((fd, flags, round(v.tv_sec + v.tv_nsec / 1e9, 3)))
        return 0


class FakeEpoll:
    """epoll on a fake timerfd: a poll with the timer armed and not fired jumps the clock to its time (the
    tablet suspended until the alarm resumed it) and returns the fd ready; otherwise the timeout passes."""
    def __init__(self, libc, clock):
        self.libc, self.clock, self.fired, self.fd, self.mask = libc, clock, set(), None, None

    def register(self, fd, mask):
        self.fd, self.mask = fd, mask

    def poll(self, timeout):
        armed = [a for a in self.libc.armed if a[0] == self.fd]
        if armed and len(armed) not in self.fired:
            self.fired.add(len(armed))
            self.clock.t = max(self.clock.t, armed[-1][2])
            os.write(self.libc.pipes[self.fd], b"\x01\0\0\0\0\0\0\0")
            return [(self.fd, runner.EPOLLIN)]
        time.sleep(0.005)
        self.clock.t += timeout
        return []

    def close(self):
        pass


REAL_ALARM = getattr(runner, "AlarmTimer", None)      # the tests patch runner.AlarmTimer with a factory


def fake_alarm(libc, clock):
    return lambda: REAL_ALARM(libc=libc, clock=clock, epoll=lambda: FakeEpoll(libc, clock))


class Slumber(unittest.TestCase):
    """benchfix3: the bench can measure slumber. Slumber's guard counts any omk-agent wake lock as a blocker,
    so the runner releases its own lock in the arm that should sleep (and holds it otherwise), times that
    arm's end and every page turn with a CLOCK_BOOTTIME_ALARM timer (it resumes a suspended tablet), and turns
    a page every `period` s (10 by default, 60 for reading)."""
    setUp, tearDown = Restore.setUp, Restore.tearDown

    def test_ab_plan_releases_the_lock_in_the_slumber_arm_only(self):
        pl = planmod.ab_plan("slumber", "epub", 3, 2, "saver", "off", period=60)
        self.assertEqual([p.get("lock", "on") for p in pl["phases"]], ["on", "off", "on", "off"])
        self.assertEqual({p["period"] for p in pl["phases"]}, {60})
        self.assertEqual(pl["ab"]["period"], 60)
        self.assertIn("lock off", planmod.describe(pl))
        self.assertIn("page every 60 s", planmod.describe(pl))
        pl = planmod.ab_plan("draw-once", "epub", 3, 2)
        self.assertEqual({p.get("lock", "on") for p in pl["phases"]}, {"on"})
        self.assertEqual({p.get("period", runner.PAGE_PERIOD_S) for p in pl["phases"]}, {10})
        self.assertEqual(runner.PAGE_PERIOD_S, 10)
        for bad in (0, 1, 601, "x"):
            self.assertRaises(planmod.PlanError, planmod.ab_plan, "slumber", "epub", 3, 2, period=bad)
        self.assertRaises(planmod.PlanError, planmod.ab_plan, "slumber", "typing", 3, 2, period=60)

    def test_plan_line_period_and_lock(self):
        ph = planmod.parse_line("read saver off epub 30 300 period=60 lock=off")
        self.assertEqual((ph["period"], ph["lock"]), (60, "off"))
        self.assertNotIn("period", planmod.parse_line("read saver off epub 30 300"))
        self.assertEqual(planmod.parse_line("idle saver off none 30 300 lock=off")["lock"], "off")
        for bad in ("t saver off typing 30 300 period=60", "r saver off epub 30 300 period=1",
                    "r saver off epub 30 300 period=601", "s saver 0 sleep 0 600 lock=off",
                    "r saver off epub 30 300 lock=maybe", "r saver off epub 30 300 lock=off max=600"):
            self.assertRaises(planmod.PlanError, planmod.parse_line, bad)

    def test_lock_released_in_the_slumber_arm_and_held_otherwise(self):
        seen = []

        def on_counter(t):
            if threading.current_thread() is threading.main_thread():
                seen.append(runner.LOCK in t.rd("power/wake_lock", "").split())
        libc, clock = FakeLibc(), FakeClock()
        orig = runner.AlarmTimer
        runner.AlarmTimer = lambda: fake_alarm(libc, clock)()
        try:
            rc, meta, st, cmd, conf, recs = ABRunner.run_ab(self, "slumber", on_counter=on_counter)
        finally:
            runner.AlarmTimer = orig
        self.assertEqual(rc, 0, st)
        self.assertEqual(cmd.switch_calls, ["on", "off", "on", "off"])
        # each arm's counter reads (start, end): A held, B (slumber on) released
        self.assertEqual(seen[-8:], [True, True, False, False, True, True, False, False])
        self.assertEqual([r.get("wake_lock") for r in recs], ["held", "released", "held", "released"])
        # the B arms' waits are on CLOCK_BOOTTIME_ALARM timers, absolute: the tablet wakes to end the arm
        self.assertEqual(libc.created, [(runner.CLOCK_BOOTTIME_ALARM, runner.TFD_CLOEXEC)] * 2)
        self.assertTrue(libc.armed and all(f == runner.TFD_TIMER_ABSTIME for _fd, f, _at in libc.armed))
        self.assertIn("OMK_FEAT_SLUMBER=off", conf)

    def test_page_turns_on_a_boottime_alarm_every_period(self):
        tmp = tempfile.mkdtemp(dir=self.tmp)
        t, cmd = fake_tablet(tmp)
        libc, clock = FakeLibc(), FakeClock(5000.0)
        r = runner.Run(t, {"name": "x", "phases": []}, os.path.join(tmp, "out"))
        stop, taps = threading.Event(), []

        class Kbd:
            def tap(self, name, hold=0):
                taps.append((name, clock.t))
                if len(taps) == 2:
                    clock.t += 150          # a turn that took long: the missed slots are skipped
                if len(taps) == 4:
                    stop.set()
        r.kbd = Kbd()
        orig = runner.AlarmTimer, runner.wait_quiet, runner.burst
        runner.AlarmTimer = lambda: fake_alarm(libc, clock)()
        runner.wait_quiet = lambda *a, **k: True
        runner.burst = lambda *a, **k: []
        try:
            st = {"n": 0, "lat": [], "period": 60}
            r.pages(stop, st)
        finally:
            runner.AlarmTimer, runner.wait_quiet, runner.burst = orig
        self.assertEqual(libc.created, [(runner.CLOCK_BOOTTIME_ALARM, runner.TFD_CLOEXEC)])
        self.assertEqual(runner.CLOCK_BOOTTIME_ALARM, 9)
        self.assertEqual([a[2] for a in libc.armed], [5000.0, 5060.0, 5240.0, 5300.0])
        self.assertEqual({a[1] for a in libc.armed}, {runner.TFD_TIMER_ABSTIME})
        self.assertEqual([at for _k, at in taps], [5000.0, 5060.0, 5240.0, 5300.0])
        self.assertEqual(st["n"], 4)
        self.assertEqual([x["late_s"] for x in st["lat"]], [0.0] * 4)

    def test_alarm_timer_registers_with_epollwakeup(self):
        libc, clock = FakeLibc(), FakeClock(100.0)
        eps = []

        def ep():
            eps.append(FakeEpoll(libc, clock))
            return eps[-1]
        at = runner.AlarmTimer(libc=libc, clock=clock, epoll=ep)
        self.assertEqual(eps[0].mask, runner.EPOLLIN | runner.EPOLLWAKEUP)
        self.assertEqual(runner.EPOLLWAKEUP, 1 << 29)
        at.arm(160.25)
        self.assertEqual(libc.armed[-1][1:], (runner.TFD_TIMER_ABSTIME, 160.25))
        self.assertTrue(at.wait(1.0))
        self.assertEqual(clock.t, 160.25)
        self.assertFalse(at.wait(1.0))
        at.close()

    def test_runner_and_run_sh_take_a_period(self):
        tmp = tempfile.mkdtemp(dir=self.tmp)
        env = dict(os.environ, HOME=tmp, OMK_BENCH_STATE=os.path.join(tmp, "state"))
        p = subprocess.run(["bash", os.path.join(TOOL, "run.sh"), "--ab", "slumber", "--workload", "epub",
                            "--minutes", "3", "--cycles", "2", "--profile", "saver", "--period", "60",
                            "--no-wait", "--dry-run"], capture_output=True, text=True, env=env)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("--period 60", p.stdout)
        self.assertIn("lock off", p.stdout)
        p = subprocess.run(["bash", os.path.join(TOOL, "run.sh"), "--ab", "slumber", "--workload", "epub",
                            "--minutes", "3", "--cycles", "2", "--period", "6;0", "--dry-run"],
                           capture_output=True, text=True, env=env)
        self.assertEqual(p.returncode, 2)
        p = subprocess.run([sys.executable, os.path.join(TOOL, "battbench.py"), "ab-plan", "slumber", "--workload",
                            "epub", "--minutes", "3", "--cycles", "1", "--period", "60"], capture_output=True,
                           text=True)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("page every 60 s", p.stdout)


# ---- the overnight plan (lane overnightplan): one unplugged night, dark, with its own floor and pairs ---------
class OvernightPlanParse(unittest.TestCase):
    def test_the_overnight_plan(self):
        """btclosed 1 0 1 0 first (the core as found after it), then Wake on LAN on/off, the key light 0/as found,
        as found at the start and the end; 30 min sleeps, Saver, light 0, the Marker's charger off; under 7.5 h."""
        pl = planmod.load(os.path.join(TOOL, "plans", "overnight.plan"))
        got = [(p["name"], p.get("btclosed"), p["wakenet"], p["kblight"], p["bt"]) for p in pl["phases"]]
        self.assertEqual(got, [
            ("sleep-asfound-start", None, "product", "product", "product"),
            ("sleep-btclosed1-1", "1", "product", "product", "product"),
            ("sleep-btclosed0-1", "0", "product", "product", "product"),
            ("sleep-btclosed1-2", "1", "product", "product", "product"),
            ("sleep-btclosed0-2", "0", "product", "product", "product"),
            ("sleep-wakenet-on-1", None, "product", "product", "product"),
            ("sleep-wakenet-off-1", None, "off", "product", "product"),
            ("sleep-wakenet-on-2", None, "product", "product", "product"),
            ("sleep-wakenet-off-2", None, "off", "product", "product"),
            ("sleep-kblight0-1", None, "product", "0", "product"),
            ("sleep-kblight-asfound-1", None, "product", "product", "product"),
            ("sleep-kblight0-2", None, "product", "0", "product"),
            ("sleep-asfound-end", None, "product", "product", "product")])
        for p in pl["phases"]:
            self.assertEqual((p["workload"], p["profile"], p["light"], p["pen"], p["wifi_ps"]),
                             ("sleep", "saver", 0, "off", "product"), p["name"])
            self.assertGreaterEqual(p["measure"], 1200, p["name"])     # the counter's 20 min (docs, Precision)
        self.assertLess(planmod.estimate(pl), 7.5 * 3600)
        self.assertLessEqual(planmod.estimate(pl), 7.0 * 3600)       # half an hour of margin for the overheads
        self.assertEqual((pl["min_battery"], pl["dark"], pl["max_hours"]), (20, True, 7.5))
        self.assertLess(planmod.estimate(pl) + len(pl["phases"]) * runner.PHASE_OVERHEAD_S / 2, 7.5 * 3600)
        self.assertEqual([x["label"] for x in pl["pairs"]], ["btclosed", "wakenet", "kblight", "baseline"])
        order = [p["name"] for p in pl["phases"]]
        for pr in pl["pairs"]:
            # interleaved: in the night's order the two arms alternate (A B A B or B A B A)
            seq = sorted([(order.index(n), "a") for n in pr["a"]] + [(order.index(n), "b") for n in pr["b"]])
            arms = [x[1] for x in seq]
            self.assertTrue(all(x != y for x, y in zip(arms, arms[1:])), (pr["label"], arms))
        # the comparisons in the order of their value: each one done before the next starts
        last = [max(order.index(n) for n in pr["a"] + pr["b"]) for pr in pl["pairs"][:3]]
        self.assertEqual(last, sorted(last))
        self.assertIn("pair btclosed", planmod.describe(pl))
        self.assertIn("battery floor 20 %", planmod.describe(pl))

    def test_directives(self):
        base = "a saver off sleep 0 600\nb saver off sleep 0 600\n"
        pl = planmod.parse("@min_battery 25\n@dark on\n@pair x a b\n" + base, "t")
        self.assertEqual((pl["min_battery"], pl["dark"], pl["pairs"]), (25, True, [{"label": "x", "a": ["a"], "b": ["b"]}]))
        pl = planmod.parse(base, "t")
        self.assertEqual((pl.get("min_battery"), pl.get("dark", False), pl.get("pairs", [])), (None, False, []))
        for bad in ("@min_battery 0\n", "@min_battery 95\n", "@min_battery x\n", "@dark maybe\n", "@foo 1\n",
                    "@pair x a c\n", "@pair x a,b b\n", "@pair x a\n", "@pair X a b\n", "@pair x a b\n@pair x a b\n",
                    "@dark on\ni saver low none 30 90\n", "@max_hours 0\n", "@max_hours 15\n", "@max_hours x\n"):
            with self.assertRaises(planmod.PlanError, msg=bad):
                planmod.parse(bad + base, "t")


class OvernightRun(unittest.TestCase):
    """The overnight plan on the fake tablet: every sleep 1 s, the sleeps' order, the light at each wake, the
    aborts (charger, battery floor, a signal) and the end state."""
    setUp = Restore.setUp
    tearDown = Restore.tearDown
    run_plan = Restore.run_plan
    hook_paths = Restore.hook_paths

    def night(self, spy=None, answer=None, **kw):
        kw.setdefault("bt_param", "N")
        kw.setdefault("light", "0")
        kw.setdefault("light_user", "1500\n")
        t, cmd = fake_tablet(tempfile.mkdtemp(dir=self.tmp), profile="balanced", **kw)
        paths = self.hook_paths()
        real = t.cmd
        seen = []

        def wrapped(argv, user, timeout):
            if argv[:2] == ["omarkable-display", "sleep"]:
                st = {"hooks": sorted(k for k, p in paths.items() if os.path.exists(p)),
                      "param": t.rd("module/btnxpuart/parameters/omk_sleep_closed"),
                      "bt": t.rd("class/rfkill/rfkill1/soft"), "light": t.rd(runner.FL + "/brightness")}
                seen.append(st)
                res = real(argv, user, timeout)
                if spy:
                    spy(len(seen), t, cmd)
                if answer:     # the display daemon's answer to the test sleep (its state, one JSON line)
                    res = (res[0], answer(len(seen)), res[2])
                return res
            return real(argv, user, timeout)
        t.cmd = wrapped
        with open(os.path.join(TOOL, "plans", "overnight.plan")) as f:
            text = f.read()
        rc, meta, state, out = self.run_plan(t, cmd, text)
        self.out = out
        recs = []
        if os.path.exists(os.path.join(out, "phases.jsonl")):
            with open(os.path.join(out, "phases.jsonl")) as f:
                recs = [json.loads(l) for l in f]
        return rc, meta, state, recs, seen, t, cmd, paths

    def assert_put_back(self, t, cmd, paths, meta):
        self.assertEqual(t.rd(runner.FL + "/brightness"), "0")                     # dark to the end
        with open(os.path.join(os.path.dirname(t.sysfs), "run/omarkable-light-user")) as f:
            self.assertEqual(f.read(), "1500\n")                                   # his level for his wake
        self.assertEqual([c for c in cmd.calls if c[:2] == ["omarkable-status", "light-set"]], [])
        self.assertEqual(t.rd("module/btnxpuart/parameters/omk_sleep_closed"), "N")
        self.assertEqual(t.rd("class/rfkill/rfkill1/soft"), "1")
        self.assertEqual([k for k, p in paths.items() if os.path.exists(p)], [])
        self.assertEqual(t.rd("power/wake_lock"), "omarkable-panel")
        self.assertEqual(cmd.profile, "balanced")
        end = meta["end_check"]
        self.assertEqual((end["light"], end["hooks"], end["bt_closed"], end["bt_switches"], end["agent_locks"]),
                         ("0", [], "N", {"rfkill1": "1"}, []))
        self.assertEqual(end["wake_net"], "on")

    def test_the_night_runs_dark_in_order_and_puts_everything_back(self):
        def lit(n, t, cmd):     # the 4th wake comes back lit (a product path that missed the test alarm)
            if n == 4:
                t.wr(runner.FL + "/brightness", "1500")
        rc, meta, state, recs, seen, t, cmd, paths = self.night(lit)
        self.assertEqual(rc, 0, state)
        self.assertEqual(len(recs), 13)
        self.assertEqual([(s["hooks"], s["param"]) for s in seen], [
            ([], "N"), ([], "Y"), ([], "N"), ([], "Y"), ([], "N"), ([], "N"), (["wakenet"], "N"), ([], "N"),
            (["wakenet"], "N"), (["kblight"], "N"), ([], "N"), (["kblight"], "N"), ([], "N")])
        self.assertEqual({s["light"] for s in seen}, {"0"})       # every sleep starts dark, the 5th too
        self.assertEqual({s["bt"] for s in seen}, {"1"})
        self.assertEqual([r.get("light_at_wake") for r in recs], ["0"] * 3 + ["1500"] + ["0"] * 9)
        self.assertEqual([c for c in cmd.calls if c[0] == "swaymsg" and c[1].startswith("workspace")], [])
        self.assert_put_back(t, cmd, paths, meta)
        # the summary: every segment, the four comparisons, the lit wake flagged, the end state
        s = battbench.analyze_dir(self.out)
        self.assertEqual([r["phase"] for r in s["sleeps"]], [r["name"] for r in recs])
        self.assertEqual([(p["label"], p["pairs"]) for p in s["pairs"]],
                         [("btclosed", 2), ("wakenet", 2), ("kblight", 2), ("baseline", 1)])
        self.assertIn("lit-at-wake", s["sleeps"][3]["flags"])
        self.assertEqual(s["run"]["end_check"]["light"], "0")
        self.assertIn("btclosed: B - A", battbench.show_summary(s))

    def test_each_timed_wake_keeps_the_sleeping_page_and_a_lock_is_flagged(self):
        # benchsleeppage 2026-12-31: the product's test alarm wake is dark (the Sleeping page stays, no lock is
        # drawn); the daemon's answer says so (last_sleep.page). The record keeps the page each wake left up, and
        # a wake that drew the lock (an older daemon, or the owner's wake) is flagged lock-at-wake.
        def answer(n):
            ls = {"rc": 0, "rtc_wake": True}
            if n != 5:
                ls["page"] = "sleeping"
            return json.dumps({"daemon": True, "last_sleep": ls}) + "\n"
        rc, meta, state, recs, seen, t, cmd, paths = self.night(answer=answer)
        self.assertEqual(rc, 0, state)
        self.assertEqual([r.get("page_at_wake") for r in recs], ["sleeping"] * 4 + ["lock"] + ["sleeping"] * 8)
        s = battbench.analyze_dir(self.out)
        self.assertEqual([i for i, x in enumerate(s["sleeps"]) if "lock-at-wake" in x["flags"]], [4])
        self.assertEqual(runner.wake_page(""), None)              # no answer: unknown, no flag
        self.assertEqual(runner.wake_page('{"last_sleep": {}}'), None)
        self.assertEqual(runner.wake_page("noise\n" + answer(1)), "sleeping")

    def test_a_charger_plugged_in_stops_the_night_and_puts_everything_back(self):
        def plug(n, t, cmd):
            if n == 3:
                t.wr("class/power_supply/max77963-charger/online", "1")
        rc, meta, state, recs, seen, t, cmd, paths = self.night(plug)
        self.assertEqual(rc, 4)
        self.assertIn("aborted: plugged in", state)
        self.assertEqual(len(seen), 3)
        self.assert_put_back(t, cmd, paths, meta)

    def test_the_battery_floor_stops_the_night_and_puts_everything_back(self):
        def drain(n, t, cmd):
            if n == 2:
                t.wr(runner.BAT + "/capacity", "19")
        rc, meta, state, recs, seen, t, cmd, paths = self.night(drain)
        self.assertEqual(rc, 4)
        self.assertIn("aborted: battery 19 % is under the plan's floor of 20 %", state)
        self.assertEqual(len(seen), 2)
        self.assert_put_back(t, cmd, paths, meta)

    def test_no_sleep_starts_that_would_end_after_the_time_limit(self):
        saved = runner.PHASE_OVERHEAD_S
        self.addCleanup(setattr, runner, "PHASE_OVERHEAD_S", saved)
        runner.PHASE_OVERHEAD_S = 0
        real = planmod.parse

        def short(text, name="plan"):     # the plan's 7.5 h as 3.6 s: a few of the 1 s test sleeps fit
            return real(text.replace("@max_hours 7.5", "@max_hours 0.001"), name)
        planmod.parse = short
        self.addCleanup(setattr, planmod, "parse", real)
        during = []

        def peek(n, t, cmd):            # review (quick, medium): meta.json has the deadline while the run goes on
            if n == 1:
                with open(os.path.join(os.path.dirname(t.sysfs), "out", "meta.json")) as f:
                    during.append(json.load(f).get("deadline"))
        rc, meta, state, recs, seen, t, cmd, paths = self.night(peek)
        self.assertEqual(len(during), 1)
        self.assertRegex(during[0] or "", r"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d")
        self.assertEqual(rc, 4, state)
        self.assertIn("would end after the plan's 0.001 h (@max_hours): stopped before it", state)
        self.assertTrue(1 <= len(seen) < 13, len(seen))
        self.assert_put_back(t, cmd, paths, meta)

    def test_a_night_under_the_floor_is_refused(self):
        t, cmd = fake_tablet(self.tmp, bt_param="N", light="0")
        t.wr(runner.BAT + "/capacity", "15")
        pl = planmod.load(os.path.join(TOOL, "plans", "overnight.plan"))
        out = os.path.join(self.tmp, "out")
        self.assertEqual(runner.Run(t, pl, out).go(), 3)
        with open(os.path.join(out, "state")) as f:
            self.assertIn("refused: battery 15 % is under the plan's floor of 20 %", f.read())
        self.assertEqual([c for c in cmd.calls if c[:2] == ["omarkable-display", "sleep"]], [])

    def test_a_signal_during_a_sleep_puts_everything_back(self):
        def term(n, t, cmd):
            if n == 2:          # in the first btclosed=1 sleep: its parameter is Y and Bluetooth was cycled
                os.kill(os.getpid(), signal.SIGTERM)
        rc, meta, state, recs, seen, t, cmd, paths = self.night(term)
        self.assertEqual(rc, 4)
        self.assertIn("aborted: signal 15", state)
        self.assert_put_back(t, cmd, paths, meta)

    def test_bluetooth_is_put_back_as_found_between_segments(self):
        def leave_open(n, t, cmd):      # a sleep that left Bluetooth unblocked (a wake path that missed it)
            if n == 6:
                t.wr("class/rfkill/rfkill1/soft", "0")
        rc, meta, state, recs, seen, t, cmd, paths = self.night(leave_open)
        self.assertEqual(rc, 0, state)
        self.assertEqual({s["bt"] for s in seen}, {"1"})

    def test_a_wake_on_lan_sleep_waits_for_the_wifi_link(self):
        def drop(n, t, cmd):            # after a wakenet=off sleep the radio's driver comes back and re-associates
            if n == 7:
                cmd.not_connected = 3
        real_links = []
        rc, meta, state, recs, seen, t, cmd, paths = self.night(drop)
        self.assertEqual(rc, 0, state)
        self.assertEqual(recs[7]["wifi_link"]["connected"], True)
        self.assertGreaterEqual(recs[7]["wifi_link"]["tries"], 4)
        self.assertEqual(recs[6].get("wifi_link"), None)         # not armed: nothing to wait for
        self.assertEqual(recs[5]["wifi_link"]["tries"], 1)

    def test_restore_in_a_dark_run_leaves_the_light_off(self):
        t, cmd = fake_tablet(self.tmp, light="2047", light_user="2047\n")
        found = runner.capture(t)
        back = runner.restore(t, found, {"windows": [], "scratch": [], "dark": True})
        self.assertTrue(all(v == "ok" for k, v in back), back)
        self.assertEqual(t.rd(runner.FL + "/brightness"), "0")
        with open(os.path.join(self.tmp, "run/omarkable-light-user")) as f:
            self.assertEqual(f.read(), "2047\n")


class OvernightPairs(unittest.TestCase):
    def test_pairs_give_each_delta_with_its_interval(self):
        sleeps = [{"phase": n, "mW": v} for n, v in (("a1", 90.0), ("b1", 62.0), ("a2", 92.0), ("b2", 60.0),
                                                     ("s", 88.0), ("e", 91.0))]
        pairs = [{"label": "bt", "a": ["a1", "a2"], "b": ["b1", "b2"]}, {"label": "base", "a": ["s"], "b": ["e"]},
                 {"label": "cut", "a": ["a1", "zz"], "b": ["b1", "yy"]}]
        res = battbench.plan_pairs(sleeps, [], pairs)
        bt = res[0]
        self.assertEqual((bt["label"], bt["pairs"], bt["mean_mW"], bt["diffs_mW"], bt["a_mW"], bt["b_mW"]),
                         ("bt", 2, -30.0, [-28.0, -32.0], 91.0, 61.0))
        self.assertAlmostEqual(bt["ci95_mW"], 12.71 * 2.828 / 1.414, delta=0.2)
        self.assertEqual(bt["verdict"], "better")
        self.assertEqual((res[1]["mean_mW"], res[1]["ci95_mW"]), (3.0, None))
        self.assertEqual((res[2]["pairs"], res[2]["missing"]), (1, ["zz", "yy"]))
        self.assertIn("bt: B - A = -30.0 mW +- 25.4 (95 %, 2 pairs: -28.0, -32.0)", battbench.show_pairs(res))


if __name__ == "__main__":
    unittest.main()

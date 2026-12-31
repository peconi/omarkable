#!/usr/bin/env python3
"""Host tests of slumber (rootfs/bin/omarkable-slumber, docs/slumber.md): the engage and blocker decision table
with fakes for the apps, wake locks, traffic, SSH, Bluetooth, audio, printing, the profile and the power supply;
the guard against a fake sysfs (the switch off writes nothing, ever; arm, release, hold and disarm undo each
other; Wi-Fi kept with the filter forced to any; the RTC poll; the deep sleep handed over); the switch registry
(omarkable-display feature), the root helper's key and its autosleep off before a deep sleep, Wake-on-WLAN's
forced filter, the unit and its enable and restart, and the battery bench's record of the switches.

    python3 device/tests/test-slumber.py
"""
import importlib.machinery
import importlib.util
import json
import re
import os
import shutil
import sys
import tempfile
import time
import unittest

REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))


def load(rel, name):
    loader = importlib.machinery.SourceFileLoader(name, os.path.join(REPO, rel))
    spec = importlib.util.spec_from_loader(name, loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


def repo_text(rel):
    with open(os.path.join(REPO, rel), encoding="utf-8") as f:
        return f.read()


S = load("rootfs/bin/omarkable-slumber", "omk_slumber")


def facts(**kw):
    """A still KOReader page on battery in Balanced, nothing else going on: slumber may engage."""
    f = {"switch": True, "full": True, "external_power": False, "profile": "balanced", "sleep_mark": False,
         "agent_hold": "", "app_locks": [], "ssh": 0, "busy": [], "net_bps": 0.0, "audio": False,
         "since_resume_s": None, "poll_wake": False, "idle_s": 120.0, "still_s": 120.0, "locked": False,
         "app": "koreader", "bluetooth": False, "printing": False, "inhibited": False, "deep_due_s": 1800}
    f.update(kw)
    return f


class DecisionTable(unittest.TestCase):
    def test_reading_koreader_on_a_still_page_on_battery_engages(self):
        d = S.decide(facts())
        self.assertTrue(d["arm"] and d["engage"], d)
        self.assertEqual(d["why"], [])

    def test_switch_off_never_arms(self):
        d = S.decide(facts(switch=False))
        self.assertEqual((d["arm"], d["engage"], d["why"]), (False, False, ["switch off"]))

    def test_performance_charging_light_mode_and_a_deep_sleep_never_arm(self):
        for kw, word in ((dict(profile="performance"), "profile performance"), (dict(external_power=True), "charging"),
                         (dict(full=False), "not full mode"), (dict(sleep_mark=True), "deep sleep in progress")):
            d = S.decide(facts(**kw))
            self.assertFalse(d["arm"] or d["engage"], kw)
            self.assertIn(word, d["why"])

    def test_saver_after_30_s_balanced_after_60_s(self):
        self.assertTrue(S.decide(facts(profile="saver", idle_s=45, still_s=45))["engage"])
        d = S.decide(facts(profile="balanced", idle_s=45, still_s=45))
        self.assertFalse(d["engage"])
        self.assertTrue(any(w.startswith("input") for w in d["why"]))
        self.assertEqual(d["still_s"], 60)

    def test_a_panel_update_keeps_it_awake(self):
        d = S.decide(facts(still_s=10))
        self.assertFalse(d["engage"])
        self.assertTrue(any(w.startswith("panel updated") for w in d["why"]), d)

    def test_every_blocker_keeps_it_awake(self):
        cases = (("agent_hold", "omk-agent-x", "agent hold"), ("app_locks", ["download"], "wake lock"),
                 ("ssh", 1, "ssh session"), ("busy", ["pacman"], "busy"), ("net_bps", 5000.0, "network"),
                 ("audio", True, "audio playing"), ("since_resume_s", 2.0, "resumed"),
                 ("bluetooth", True, "bluetooth connected"), ("printing", True, "print job"),
                 ("inhibited", True, "sleep inhibitor"))
        for key, value, word in cases:
            d = S.decide(facts(**{key: value}))
            self.assertTrue(d["arm"], key)
            self.assertFalse(d["engage"], key)
            self.assertTrue(any(w.startswith(word) for w in d["why"]), (key, d["why"]))

    def test_a_trickle_of_traffic_does_not_block(self):
        self.assertTrue(S.decide(facts(net_bps=500.0))["engage"])

    def test_a_poll_wake_stays_awake_for_its_window(self):
        self.assertFalse(S.decide(facts(since_resume_s=10.0, poll_wake=True))["engage"])
        self.assertTrue(S.decide(facts(since_resume_s=10.0, poll_wake=False))["engage"])

    def test_only_reading_apps_and_the_lock(self):
        for app in ("foot", "brave-browser", "com.github.xournalpp.xournalpp", "rnote", ""):
            d = S.decide(facts(app=app))
            self.assertFalse(d["engage"], app)
            self.assertTrue(d["why"][0].startswith("app"), d)
        for app in ("koreader", "KOReader", "org.pwmt.zathura", "zathura", "papers", "mupdf"):
            self.assertTrue(S.decide(facts(app=app))["engage"], app)
        self.assertTrue(S.decide(facts(app="foot", locked=True, deep_due_s=None))["engage"])

    def test_lazy_facts_are_not_read_while_a_cheap_blocker_holds(self):
        called = []
        lazy = {k: (lambda k=k: called.append(k) or False) for k in ("app", "bluetooth", "printing", "inhibited")}
        S.decide(facts(ssh=1, **lazy))
        self.assertEqual(called, [])
        lazy["app"] = lambda: called.append("app") or "koreader"
        self.assertTrue(S.decide(facts(**lazy))["engage"])
        self.assertEqual(called, ["app", "bluetooth", "printing", "inhibited"])

    def test_the_deep_sleep_is_handed_over_when_due(self):
        d = S.decide(facts(idle_s=1900, still_s=1900, deep_due_s=1800))
        self.assertTrue(d["handover"])
        self.assertFalse(d["engage"])
        self.assertTrue(S.decide(facts(idle_s=1900, still_s=1900, deep_due_s=None))["engage"])

    def test_deep_due_follows_auto_sleep_and_the_lock(self):
        self.assertEqual(S.deep_due_s({}, False), 1800)
        self.assertEqual(S.deep_due_s({"OMK_AUTOSLEEP": "5"}, False), 300)
        self.assertEqual(S.deep_due_s({"OMK_AUTOSLEEP": "10"}, False), 900)
        self.assertIsNone(S.deep_due_s({"OMK_AUTOSLEEP": "off"}, False))
        self.assertEqual(S.deep_due_s({"OMK_AUTOSLEEP": "off"}, True), 30)


class Tree(unittest.TestCase):
    def setUp(self):
        self.d = tempfile.mkdtemp(prefix="omk-slumber-")

    def tearDown(self):
        shutil.rmtree(self.d, ignore_errors=True)

    def put(self, rel, text):
        p = os.path.join(self.d, rel)
        os.makedirs(os.path.dirname(p), exist_ok=True)
        with open(p, "w") as f:
            f.write(text)
        return p


class Facts(Tree):
    def test_wake_locks_own_agent_and_app(self):
        names = ["omarkable-panel", "omarkable", "omarkable-slumber", "omk-agent-slumber", "dl"]
        self.assertEqual(S.app_locks(names), ["dl"])
        self.assertEqual(S.agent_hold(names), "omk-agent-slumber")
        sa = self.put("stay-awake", "%d\n" % (time.time() + 600))
        self.assertEqual(S.agent_hold([], stay_awake=sa), "stay-awake")
        self.put("stay-awake", "%d\n" % (time.time() - 600))
        self.assertEqual(S.agent_hold([], stay_awake=sa), "")

    def test_external_power(self):
        self.put("class/power_supply/max1726x_battery/type", "Battery")
        self.put("class/power_supply/max1726x_battery/online", "1")
        self.put("class/power_supply/max77963-charger/type", "USB")
        self.put("class/power_supply/max77963-charger/online", "0")
        self.assertFalse(S.external_power(self.d))
        self.put("class/power_supply/max77963-charger/online", "1")
        self.assertTrue(S.external_power(self.d))

    def test_ssh_busy_audio_network_and_panel_from_proc(self):
        self.put("10/cmdline", "sshd-session: omk@pts/0\0")
        self.put("11/cmdline", "sshd: /usr/bin/sshd -D [listener]\0")
        self.put("12/comm", "pacman\n")
        self.put("13/comm", "koreader\n")
        self.put("asound/card0/pcm0p/sub0/status", "closed\n")
        self.assertEqual(S.ssh_sessions(self.d), 1)
        self.assertEqual(S.busy_procs(self.d), ["pacman"])
        self.assertFalse(S.audio_playing(self.d))
        self.put("asound/card0/pcm0p/sub0/status", "state: RUNNING\n")
        self.assertTrue(S.audio_playing(self.d))
        self.put("net/dev", "Inter-|   Receive\n face |bytes packets\n    lo: 900 1 0 0 0 0 0 0 900 1 0 0 0 0 0 0\n"
                 " wlan0: 1000 5 0 0 0 0 0 0 234 3 0 0 0 0 0 0\n")
        self.assertEqual(S.net_bytes(self.d), 1234)
        self.put("interrupts", "           CPU0 CPU1\n 45:  10  5  GICv3  37 Level  32e00000.lcdif\n 46: 3 4 GICv3 x mmc1\n")
        self.assertEqual(S.panel_frames(self.d), 15)

    def test_focused_app_in_a_sway_tree(self):
        tree = {"type": "root", "nodes": [{"type": "workspace", "nodes": [
            {"type": "con", "app_id": "foot", "pid": 5, "focused": False},
            {"type": "con", "app_id": "koreader", "pid": 6, "focused": True}], "floating_nodes": []}]}
        self.assertEqual(S.focused_app(tree), "koreader")
        tree["nodes"][0]["nodes"][1]["focused"] = False
        tree["nodes"][0]["focused"] = True
        self.assertEqual(S.focused_app(tree), "")


class Recorder:
    def __init__(self):
        self.writes, self.wakenet, self.sent = [], [], []
        self.rc = 0

    def write(self, path, value):
        self.writes.append((path, str(value)))
        try:
            with open(path, "w") as f:
                f.write(str(value))
            return True
        except OSError:
            return False

    def wn(self, what, env):
        self.wakenet.append((what, env.get("OMK_WAKE_FILTER_FORCE"), os.path.basename(env.get("OMK_WAKENET_STATE", ""))))
        return self.rc


class GuardBase(Tree):
    def setUp(self):
        super().setUp()
        for f, v in (("power/autosleep", "off"), ("power/wake_lock", ""), ("power/wake_unlock", ""),
                     ("class/rtc/rtc0/wakealarm", ""), ("power/suspend_stats/success", "0")):
            self.put(f, v)
        for dev, drv in (("touch", "elants_spi"), ("accel", "st_lis2dw12_i2c")):
            self.put("devices/%s/power/wakeup" % dev, "disabled")
            os.makedirs(os.path.join(self.d, "drivers", drv), exist_ok=True)
            os.symlink(os.path.join(self.d, "drivers", drv), os.path.join(self.d, "devices", dev, "driver"))
            w = os.path.join(self.d, "class", "wakeup", "wakeup_" + dev)
            os.makedirs(w, exist_ok=True)
            os.symlink(os.path.join(self.d, "devices", dev), os.path.join(w, "device"))
        self.rec = Recorder()
        self._write = S.write
        S.write = self.rec.write
        self.g = S.Guard(sysfs=self.d, run=self.d, session_run=self.d, wakenet=self.rec.wn, sender=self.rec.sent.append)

    def tearDown(self):
        S.write = self._write
        super().tearDown()

    def f(self, rel):
        with open(os.path.join(self.d, rel)) as fh:
            return fh.read()


class GuardTests(GuardBase):
    def test_switch_off_writes_nothing_ever(self):
        class NoWatcher:
            def __init__(self):
                raise AssertionError("the switch off must read nothing")
        saved = []
        for _ in range(20):
            w, wait = S.tick(self.g, None, {"OMK_FEAT_SLUMBER": "off"}, watcher=NoWatcher, save=saved.append)
            self.assertEqual((w, wait), (None, S.OFF_TICK_S))
        for _ in range(5):
            self.g.apply(S.decide(facts(switch=False)))
        for conf in ({}, {"OMK_FEAT_SLUMBER": "off"}, {"OMK_FEAT_SLUMBER": "1"}):
            self.assertFalse(S.switch_on(conf), conf)
        self.assertTrue(S.switch_on({"OMK_FEAT_SLUMBER": "on"}))
        self.assertEqual(self.rec.writes, [])
        self.assertEqual((self.rec.wakenet, self.rec.sent, saved), ([], [], []))
        self.assertEqual(self.f("power/autosleep"), "off")

    def test_engage_arms_autosleep_keeps_wifi_sets_the_poll_and_releases_its_lock(self):
        self.g.apply(S.decide(facts()), idle_s=120, deep_due=1800, now=1000.0)
        self.assertEqual(self.f("power/autosleep"), "mem")
        self.assertEqual(self.f("devices/touch/power/wakeup"), "enabled")
        self.assertEqual(self.f("devices/accel/power/wakeup"), "disabled")
        self.assertEqual(self.rec.wakenet, [("arm", "any", "wakenet-slumber.json")])
        self.assertIn((os.path.join(self.d, "class/rtc/rtc0/wakealarm"), "+300"), self.rec.writes)
        locks = [v for p, v in self.rec.writes if p.endswith("wake_lock")]
        self.assertEqual(locks, ["omarkable-slumber"])   # taken while arming, before autosleep
        self.assertEqual(self.f("power/wake_unlock"), "omarkable-slumber")
        order = [p.rsplit("/", 1)[-1] for p, v in self.rec.writes]
        self.assertLess(order.index("wake_lock"), order.index("autosleep"))
        self.assertFalse(self.g.held)

    def test_the_bridges_lock_is_borrowed_and_given_back(self):
        names = S.wake_lock_names
        S.wake_lock_names = lambda sysfs=None: ["omarkable-panel"]
        try:
            self.g.apply(S.decide(facts()), idle_s=120, deep_due=1800, now=1000.0)
        finally:
            S.wake_lock_names = names
        self.assertIn((os.path.join(self.d, "power/wake_unlock"), "omarkable-panel"), self.rec.writes)
        self.assertTrue(self.g.borrowed)
        self.g.apply(S.decide(facts(ssh=1)))
        self.assertEqual([v for p, v in self.rec.writes if p.endswith("wake_lock")][-1], "omarkable-panel")
        self.assertFalse(self.g.borrowed)

    def test_a_blocker_takes_the_lock_and_drops_the_slumber_wifi_filter(self):
        self.g.apply(S.decide(facts()), idle_s=120, deep_due=1800, now=1000.0)
        self.g.apply(S.decide(facts(ssh=1)))
        self.assertTrue(self.g.held)
        self.assertEqual(self.f("power/wake_lock"), "omarkable-slumber")
        self.assertEqual([w[0] for w in self.rec.wakenet], ["arm", "disarm"])
        self.assertEqual(self.f("power/autosleep"), "mem")   # still armed: the lock alone keeps it awake

    def test_a_failed_wifi_arm_keeps_it_awake(self):
        self.rec.rc = 1
        d = S.decide(facts())
        self.g.apply(d, idle_s=120, deep_due=1800, now=1000.0)
        self.assertFalse(d["engage"])
        self.assertTrue(d["why"][0].startswith("wifi arm failed"))
        self.assertTrue(self.g.held)
        self.assertNotIn((os.path.join(self.d, "power/wake_unlock"), "omarkable-slumber"), self.rec.writes)

    def test_wifi_off_still_slumbers(self):
        self.rec.rc = 3
        self.g.apply(S.decide(facts()), idle_s=120, deep_due=1800, now=1000.0)
        self.assertFalse(self.g.held)
        self.assertFalse(self.g.wifi)

    def test_switch_off_after_on_puts_everything_back(self):
        self.g.apply(S.decide(facts()), idle_s=120, deep_due=1800, now=1000.0)
        self.g.apply(S.decide(facts(switch=False)))
        self.assertEqual(self.f("power/autosleep"), "off")
        self.assertEqual(self.f("devices/touch/power/wakeup"), "disabled")
        self.assertEqual(self.f("class/rtc/rtc0/wakealarm"), "0")
        self.assertEqual(self.rec.wakenet[-1][0], "disarm")
        self.assertEqual(self.f("power/wake_unlock"), "omarkable-slumber")
        self.assertFalse(self.g.armed)

    def test_a_deep_sleep_disarms_and_autosleep_comes_back_after_it(self):
        self.g.apply(S.decide(facts()), idle_s=120, deep_due=1800, now=1000.0)
        self.g.apply(S.decide(facts(sleep_mark=True)))
        self.assertEqual(self.f("power/autosleep"), "off")
        self.assertFalse(self.g.armed)
        self.g.apply(S.decide(facts()), idle_s=120, deep_due=1800, now=2000.0)
        self.assertEqual(self.f("power/autosleep"), "mem")
        self.put("power/autosleep", "off")   # settings-root suspend turned it off; the mark is already gone
        self.g.apply(S.decide(facts(ssh=1)))
        self.assertEqual(self.f("power/autosleep"), "mem")

    def test_the_deep_sleep_is_handed_to_the_display_daemon_once_a_minute(self):
        d = S.decide(facts(idle_s=1900, still_s=1900))
        self.g.apply(d, idle_s=1900, deep_due=1800, now=1000.0)
        self.g.apply(d, idle_s=1910, deep_due=1800, now=1010.0)
        self.assertEqual(self.rec.sent, ["sleep"])
        self.assertTrue(self.g.held)
        self.g.apply(S.decide(facts(profile="saver", locked=True, idle_s=40, still_s=40, deep_due_s=30)), idle_s=40,
                     deep_due=30, locked=True, now=1100.0)
        self.assertEqual(self.rec.sent, ["sleep", "lock-idle"])

    def test_the_poll_alarm_ends_at_the_deep_sleep_and_a_pending_alarm_stays(self):
        self.g.apply(S.decide(facts(idle_s=1700, still_s=1700)), idle_s=1700, deep_due=1800, now=1000.0)
        self.assertIn((os.path.join(self.d, "class/rtc/rtc0/wakealarm"), "+100"), self.rec.writes)
        g = S.Guard(sysfs=self.d, run=self.d, session_run=self.d, wakenet=self.rec.wn, sender=self.rec.sent.append)
        self.put("class/rtc/rtc0/wakealarm", str(int(time.time()) + 200))
        n = len(self.rec.writes)
        g.apply(S.decide(facts()), idle_s=120, deep_due=1800)
        self.assertNotIn("wakealarm", " ".join(p for p, v in self.rec.writes[n:]))

    def test_a_stop_undoes_everything(self):
        self.g.apply(S.decide(facts()), idle_s=120, deep_due=1800, now=1000.0)
        loop, save = S.loop, S.save_status

        def boom(_g):
            raise SystemExit(0)
        S.loop, S.save_status = boom, lambda *_a: None
        try:
            with self.assertRaises(SystemExit):
                S.daemon(self.g)
        finally:
            S.loop, S.save_status = loop, save
        self.assertEqual(self.f("power/autosleep"), "off")
        self.assertFalse(self.g.armed)


class ReviewFixes(GuardBase):
    def test_a_borrowed_bridge_lock_comes_back_after_a_restart(self):
        names = S.wake_lock_names
        S.wake_lock_names = lambda sysfs=None: ["omarkable-panel"]
        try:
            self.g.apply(S.decide(facts()), idle_s=120, deep_due=1800, now=1000.0)
        finally:
            S.wake_lock_names = names
        self.assertTrue(os.path.exists(os.path.join(self.d, "slumber-panel-borrowed")))
        g2 = S.Guard(sysfs=self.d, run=self.d, session_run=self.d, wakenet=self.rec.wn, sender=self.rec.sent.append)
        g2.hold()   # a new daemon (the old one was killed) gives the bridge's lock back at its first hold
        self.assertEqual([v for p, v in self.rec.writes if p.endswith("wake_lock")][-1], "omarkable-panel")
        self.assertFalse(os.path.exists(os.path.join(self.d, "slumber-panel-borrowed")))

    def test_the_status_file_is_written_whatever_chmod_and_the_locale_say(self):
        path = os.path.join(self.d, "st", "slumber.json")
        chmod = S.os.chmod

        def refuse(*_a, **_k):
            raise OSError("read-only")
        S.os.chmod = refuse
        try:
            S.save_status({"why": ["app caf\u00e9"]}, path)
        finally:
            S.os.chmod = chmod
        with open(path, encoding="utf-8") as fh:
            self.assertEqual(json.load(fh)["why"], ["app caf\u00e9"])
        self.assertIn('encoding="utf-8"', repo_text("rootfs/bin/omarkable-slumber").split("def save_status")[1][:400])

    def test_the_sway_tree_comes_over_its_ipc_socket(self):
        import socket
        import struct
        import threading
        tree = {"type": "root", "nodes": [{"type": "con", "app_id": "koreader", "pid": 7, "focused": True}]}
        path = os.path.join(self.d, "sway-ipc.1000.1.sock")
        srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        srv.bind(path)
        srv.listen(1)
        got = []

        def serve():
            c, _a = srv.accept()
            head = c.recv(14)
            got.append(head)
            body = json.dumps(tree).encode()
            c.sendall(b"i3-ipc" + struct.pack("<II", len(body), 4) + body)
            c.close()
        th = threading.Thread(target=serve)
        th.start()
        try:
            self.assertEqual(S.focused_app(S.sway_tree(self.d)), "koreader")
        finally:
            th.join(5)
            srv.close()
        self.assertEqual(got, [b"i3-ipc" + struct.pack("<II", 0, 4)])   # GET_TREE: no payload, type 4


class WatcherTests(Tree):
    def test_resume_poll_frames_and_traffic(self):
        self.put("power/suspend_stats/success", "3")
        self.put("interrupts", " 45: 10 GICv3 lcdif\n")
        self.put("net/dev", "h\nh\n wlan0: 1000 0 0 0 0 0 0 0 0 0\n")
        clock = [100.0]
        w = S.Watcher(sysfs=self.d, proc=self.d, input_dir=self.d, clock=lambda: clock[0])
        clock[0] = 102.0
        self.put("net/dev", "h\nh\n wlan0: 11000 0 0 0 0 0 0 0 0 0\n")
        self.put("interrupts", " 45: 30 GICv3 lcdif\n")
        self.assertEqual(w.sample(), "")
        self.assertEqual(w.bps, 5000.0)
        self.assertEqual(w.last_frames_at, 102.0)
        self.put("power/suspend_stats/success", "4")
        clock[0] = 400.0
        self.assertEqual(w.sample(alarm_due=1000.0, wall=1001.0), "poll")
        self.put("power/suspend_stats/success", "5")
        self.assertEqual(w.sample(alarm_due=None), "resume")
        self.assertEqual(w.resumed_at, 400.0)


class Integration(Tree):
    def test_the_root_helper_takes_the_switch_and_turns_autosleep_off_before_a_deep_sleep(self):
        R = load("rootfs/bin/omarkable-settings-root", "omk_settings_root_slumber")
        self.assertTrue(re.fullmatch(R.FEATURE_KEY, "OMK_FEAT_SLUMBER"))   # cmd_set takes it with on or off
        self.put("power/autosleep", "mem")
        self.assertEqual(R.autosleep_off(self.d), "mem")
        with open(os.path.join(self.d, "power/autosleep")) as fh:
            self.assertEqual(fh.read(), "off")
        writes = []
        w = R.write
        R.write = lambda p, v: writes.append((p, v)) or True
        try:
            self.assertEqual(R.autosleep_off(self.d), "off")
        finally:
            R.write = w
        self.assertEqual(writes, [])   # the switch off: never written
        src = repo_text("rootfs/bin/omarkable-settings-root")
        body = src[src.index("def cmd_suspend"):src.index("def suspend_loop")]
        self.assertLess(body.index("autosleep_off()"), body.index("suspend_loop("))

    def test_wake_on_wlan_takes_slumbers_forced_filter(self):
        N = load("rootfs/bin/omarkable-wakenet", "omk_wakenet_slumber")
        N.CONF = self.put("session.conf", "OMK_WAKE_NET_FILTER=magic\n")
        N.WAKE_D = os.path.join(self.d, "none")
        os.environ.pop("OMK_WAKE_FILTER_FORCE", None)
        self.assertEqual(N.wanted_filters(), "magic")
        os.environ["OMK_WAKE_FILTER_FORCE"] = "any"
        try:
            self.assertEqual(N.wanted_filters(), "magic,tcp-any")
        finally:
            os.environ.pop("OMK_WAKE_FILTER_FORCE", None)

    def test_the_switch_registry(self):
        D = load("rootfs/bin/omarkable-display", "omk_display_slumber")
        self.assertEqual(D.FEATURES["slumber"][0], S.SWITCH)
        self.assertNotIn("slumber", D.BRIDGE_FEATURES)   # its own guard reads it, not the bridge
        for w in ("slumber", "SLUMBER", "OMK_FEAT_SLUMBER"):
            self.assertEqual(D.feature_key(w), "OMK_FEAT_SLUMBER")
        self.assertTrue(D.feature_on({"OMK_FEAT_SLUMBER": "on"}, "OMK_FEAT_SLUMBER"))
        self.assertTrue(any(x.startswith("slumber") and " off " in x for x in D.feature_lines({})))
        self.assertTrue(S.switch_on({D.feature_key("slumber"): "on"}))

    def test_the_unit_is_enabled_and_restarted_and_its_stop_writes_only_when_armed(self):
        unit = repo_text("full/overlay/etc/systemd/system/omarkable-slumber.service")
        self.assertIn("omarkable-slumber daemon", unit)
        self.assertIn('[ "$(cat /sys/power/autosleep)" = off ] ||', unit)
        inst = repo_text("full/install-full.sh")
        line = [x for x in inst.splitlines() if x.startswith("OMK_ENABLE_IN_FULL=")][0]
        self.assertIn("omarkable-slumber.service", line)
        apply_ = repo_text("device/omk-apply.sh")
        self.assertIn("systemctl restart omarkable-slumber.service", apply_)

    def test_the_battery_bench_records_the_switches(self):
        sys.path.insert(0, os.path.join(REPO, "tools", "bench", "battery"))
        try:
            B = load("tools/bench/battery/runner.py", "omk_runner_slumber")
        finally:
            sys.path.pop(0)
        self.put("state/session.conf", "OMK_POWER_PROFILE=saver\nOMK_FEAT_SLUMBER=on\n")
        t = B.Tablet(sysfs=self.d, run=self.d, proc=self.d, state=os.path.join(self.d, "state"))
        old = os.environ.get("OMK_STATE_CONF")
        os.environ["OMK_STATE_CONF"] = os.path.join(self.d, "state", "session.conf")
        try:
            self.assertEqual(B.features(t).get("OMK_FEAT_SLUMBER"), "on")
        finally:
            if old is None:
                os.environ.pop("OMK_STATE_CONF", None)
            else:
                os.environ["OMK_STATE_CONF"] = old

if __name__ == "__main__":
    unittest.main(verbosity=1)

#!/usr/bin/env python3
"""omarkable-radio (apps/radio/bin): Radio Atlas's globe on the bar only while Radio Atlas is in use.
The watcher against a fake swaymsg (a window event stream from a FIFO, a tree from a file) and a fake
omarkable-shell-profile that logs each run: the globe comes when the window opens, stays while a
station plays with the window closed, goes when the station stops; focus events and repeats change
nothing; a paused station with the window closed takes the globe off; light mode and a missing
plugin watch nothing. Run by test-radio.sh (Linux: inotify)."""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from importlib.machinery import SourceFileLoader

HERE = os.path.dirname(os.path.abspath(__file__))
TOOL = os.path.join(HERE, "..", "bin", "omarkable-radio")
R = SourceFileLoader("omkradio", TOOL).load_module()


def tree(open_):
    win = {"type": "floating_con", "name": "Radio Atlas", "pid": 42, "nodes": [], "floating_nodes": []}
    ws = {"type": "workspace", "name": "1", "nodes": [{"type": "con", "name": "foot", "pid": 7, "nodes": []}],
          "floating_nodes": [win] if open_ else []}
    return {"type": "root", "nodes": [{"type": "output", "nodes": [ws], "floating_nodes": []}], "floating_nodes": []}


class Pure(unittest.TestCase):
    def test_playing(self):
        self.assertTrue(R.playing('{"running": true, "paused": false, "stopped": false}'))
        self.assertFalse(R.playing('{"running": true, "paused": true}'))         # paused: not in use
        self.assertFalse(R.playing('{"running": true, "stopped": true}'))
        self.assertFalse(R.playing('{"running": false}'))
        self.assertFalse(R.playing(""))
        self.assertFalse(R.playing("not json"))
        self.assertFalse(R.playing("[1]"))

    def test_window_open(self):
        self.assertTrue(R.window_open(tree(True)))
        self.assertFalse(R.window_open(tree(False)))
        t = tree(False)
        t["nodes"][0]["nodes"][0]["nodes"][0]["name"] = "Radio Atlas"   # tiled
        self.assertTrue(R.window_open(t))
        ws = {"type": "workspace", "name": "Radio Atlas", "nodes": []}    # a workspace of that name is no window
        self.assertFalse(R.window_open({"type": "root", "nodes": [ws]}))
        self.assertFalse(R.window_open(None))


@unittest.skipUnless(sys.platform.startswith("linux"), "the watcher uses inotify (Linux)")
class Watcher(unittest.TestCase):
    def setUp(self):
        self.d = tempfile.mkdtemp(prefix="omk-radio-")
        self.addCleanup(shutil.rmtree, self.d, True)
        self.run_dir = os.path.join(self.d, "run")
        self.home = os.path.join(self.d, "home")
        man = os.path.join(self.home, ".config", "omarchy", "plugins", "akshar.radio-atlas")
        os.makedirs(man)
        os.makedirs(self.run_dir)
        with open(os.path.join(man, "manifest.json"), "w") as f:
            f.write('{"id": "akshar.radio-atlas"}')
        self.fifo = os.path.join(self.d, "events")
        os.mkfifo(self.fifo)
        self.tree = os.path.join(self.d, "tree.json")
        self.set_tree(False)
        self.log = os.path.join(self.d, "profile.log")
        sway = os.path.join(self.d, "swaymsg")
        with open(sway, "w") as f:
            f.write('#!/bin/sh\ncase "$*" in *subscribe*) exec cat "%s";; *get_tree*) cat "%s";; esac\n' % (self.fifo, self.tree))
        prof = os.path.join(self.d, "profile")
        with open(prof, "w") as f:
            f.write('#!/bin/sh\nif [ -e "%s/omarkable-radio-in-use" ]; then s=on; else s=off; fi\necho "$* $s" >> "%s"\n'
                    % (self.run_dir, self.log))
        os.chmod(sway, 0o755)
        os.chmod(prof, 0o755)
        self.env = dict(os.environ, HOME=self.home, XDG_RUNTIME_DIR=self.run_dir, OMK_RADIO_BOOTED=self.d,
                        OMK_RADIO_SWAYMSG=sway, OMK_RADIO_PROFILE=prof)

    def set_tree(self, open_):
        with open(self.tree + ".new", "w") as f:
            json.dump(tree(open_), f)
        os.replace(self.tree + ".new", self.tree)

    def set_status(self, st):
        sd = os.path.join(self.run_dir, "omarchy-radio-atlas")
        os.makedirs(sd, exist_ok=True)
        with open(os.path.join(sd, ".status.new"), "w") as f:
            json.dump(st, f)
        os.replace(os.path.join(sd, ".status.new"), os.path.join(sd, "status.json"))   # as the plugin writes it

    def runs(self, n, wait=5.0):
        end = time.time() + wait
        while time.time() < end:
            lines = open(self.log).read().splitlines() if os.path.exists(self.log) else []
            if len(lines) >= n:
                time.sleep(0.3)
                return open(self.log).read().splitlines()
            time.sleep(0.05)
        return open(self.log).read().splitlines() if os.path.exists(self.log) else []

    def test_globe_follows_use(self):
        p = subprocess.Popen([sys.executable, TOOL, "watch"], env=self.env, stderr=subprocess.PIPE, text=True)
        self.addCleanup(p.kill)
        ev = open(self.fifo, "w")
        self.addCleanup(ev.close)

        def send(change):
            ev.write(json.dumps({"change": change, "container": {"name": "x"}}) + "\n")
            ev.flush()
        time.sleep(0.5)
        self.assertEqual(self.runs(1, 1.0), [])               # not in use at the start: the bar as it is
        self.set_tree(True)
        send("new")                                          # Radio Atlas opened
        self.assertEqual(self.runs(1), ["--quiet --bar on"])
        send("focus")
        self.set_status({"running": True, "paused": False, "stopped": False})
        self.set_tree(False)
        send("close")                                        # window closed, the station plays on
        self.assertEqual(self.runs(2, 1.5), ["--quiet --bar on"])
        self.set_status({"running": True, "paused": True})   # paused with the window closed: the globe goes
        self.assertEqual(self.runs(2), ["--quiet --bar on", "--quiet --bar off"])
        self.set_status({"running": True, "paused": False})  # resumed (a headset's play key, MPRIS)
        self.assertEqual(self.runs(3), ["--quiet --bar on", "--quiet --bar off", "--quiet --bar on"])
        self.set_status({"running": True, "stopped": True})  # stopped from MPRIS or a headset
        self.assertEqual(self.runs(4)[-1], "--quiet --bar off")
        self.assertFalse(os.path.exists(os.path.join(self.run_dir, "omarkable-radio-in-use")))
        self.set_status({"running": False})
        send("title")
        self.assertEqual(len(self.runs(5, 1.0)), 4)          # no change, no bar run

    def test_stale_mark_cleared_at_start(self):
        open(os.path.join(self.run_dir, "omarkable-radio-in-use"), "w").close()
        p = subprocess.Popen([sys.executable, TOOL, "watch"], env=self.env, stderr=subprocess.DEVNULL)
        self.addCleanup(p.kill)
        ev = open(self.fifo, "w")
        self.addCleanup(ev.close)
        self.assertEqual(self.runs(1), ["--quiet --bar off"])

    def test_light_mode_and_no_plugin_watch_nothing(self):
        env = dict(self.env, OMK_RADIO_BOOTED=os.path.join(self.d, "absent"))
        p = subprocess.run([sys.executable, TOOL, "watch"], env=env, capture_output=True, text=True, timeout=10)
        self.assertEqual(p.returncode, 0)
        self.assertIn("light mode", p.stderr)
        os.unlink(os.path.join(self.home, ".config", "omarchy", "plugins", "akshar.radio-atlas", "manifest.json"))
        p = subprocess.run([sys.executable, TOOL, "watch"], env=self.env, capture_output=True, text=True, timeout=10)
        self.assertEqual(p.returncode, 0)
        self.assertFalse(os.path.exists(self.log))


class Wiring(unittest.TestCase):
    REPO = os.path.abspath(os.path.join(HERE, "..", "..", ".."))

    def read(self, *p):
        with open(os.path.join(self.REPO, *p), encoding="utf-8") as f:
            return f.read()

    def test_tile_menu_and_autostart(self):
        desk = self.read("apps", "radio", "org.omarkable.radio.desktop")
        self.assertIn("Exec=omarkable-radio open", desk)
        self.assertIn("Name=Radio Atlas", desk)
        self.assertIn("exec omarkable-radio watch", self.read("apps", "radio", "autostart.conf"))
        menu = self.read("rootfs", "config", "omarchy", "extensions", "omarchy-menu.jsonc")
        row = [ln for ln in menu.splitlines() if ln.strip().startswith('"trigger.radio"')]
        self.assertEqual(len(row), 1)
        self.assertIn('"action":"omarkable-radio open"', row[0])
        self.assertIn("akshar.radio-atlas/manifest.json", row[0])         # shown only where it is installed
        grid = self.read("rootfs", "lib", "omarkable_grid.py")
        self.assertIn('("radio", "radio")', grid)                          # the tile's glyph
        inst = self.read("apps", "radio", "install.sh")
        for f in ("bin/omarkable-radio", "org.omarkable.radio.desktop", "autostart.conf"):
            self.assertIn(f, inst)


if __name__ == "__main__":
    unittest.main()

#!/usr/bin/env python3
"""Host tests of the session simulator (tools/sim, docs/simulator.md); no VM, no tablet.

  python3 tools/sim/tests/test_sim.py        -> OK

- the simulated input devices carry the tablet's names, axes, ranges and keys (docs/pen.md, docs/hardware.md),
  and the injector aims output pixels exactly as device/tests/omk-touchtap.py does, in every rotation
- omk-touchtap.py's finger frames name MT_TOOL_FINGER before their tracking id (docs/pen.md, written touches)
- key chords and typed text map to the Type Folio's key codes
- the VM script's unit lists stay in step with full mode's: every unit full mode enables is either started,
  masked as hardware-only, or known to be harmless in the simulator (so a new full-mode unit is classified
  here before it can surprise the simulator), and every masked omarkable unit exists in full/overlay
- the Lima VM stays inside the operator's cap (4 CPUs, 4 GiB, vz, no shared folders)
- sim.sh: usage and exit codes, the ssh config it writes, and its two-layer remote quoting (base64 over ssh,
  then limactl) against fake ssh and limactl programs
"""
import importlib.util
import os
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SIM = os.path.dirname(HERE)
REPO = os.path.dirname(os.path.dirname(SIM))


def rd(path):
    with open(path) as f:
        return f.read()


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


inp = load("omk_sim_input", os.path.join(SIM, "vm", "omk-sim-input.py"))
tap = load("omk_touchtap", os.path.join(REPO, "device", "tests", "omk-touchtap.py"))


class Devices(unittest.TestCase):
    def test_names_match_the_tablet(self):
        self.assertEqual(inp.TOUCH, "Elan touch input")
        self.assertEqual(inp.PEN, "Elan marker input")
        self.assertEqual(inp.KEYBOARD, "rM_Keyboard")
        self.assertEqual(inp.HALL, "Hall effect sensors")
        self.assertIn("snvs-powerkey", inp.POWER)
        # the names the session's own files look for
        for name, path in ((inp.PEN, "rootfs/config/udev/91-omarkable-pen-touch.rules"),
                           (inp.TOUCH, "rootfs/config/udev/91-omarkable-pen-touch.rules"),
                           (inp.KEYBOARD, "rootfs/bin/omarkable-display")):
            with open(os.path.join(REPO, path)) as f:
                self.assertIn(name, f.read(), path)

    def test_ranges_match_docs_pen(self):
        with open(os.path.join(REPO, "docs", "pen.md")) as f:
            doc = f.read()
        self.assertIn("X 0..11180, Y 0..15340, pressure 0..4096", doc)
        self.assertIn("MT X 0..2064, MT Y 0..2832, 10 slots", doc)
        self.assertEqual(inp.PEN_MAX, (11180, 15340))
        self.assertEqual(inp.TOUCH_MAX, (2064, 2832))

    def test_keyboard_ids_and_keys(self):
        with open(os.path.join(REPO, "docs", "hardware.md")) as f:
            self.assertIn("vendor 0x2edd", f.read())
        src = rd(os.path.join(SIM, "vm", "omk-sim-input.py"))
        self.assertIn("0x2EDD, 0x0001", src)
        # the Type Folio's Super is the reMarkable key (KEY_RIGHTMETA), no F keys
        self.assertEqual(inp.KEYS["super"], 126)
        self.assertNotIn(59, inp.KEYBOARD_KEYS)
        self.assertEqual(inp.parse_chord("super+Return"), [126, 28])
        self.assertEqual(inp.parse_chord("ctrl+alt+t"), [29, 56, 20])

    def test_aim_matches_omk_touchtap_in_every_rotation(self):
        for rot in (0, 90, 180, 270):
            w, h = (2160, 1620) if rot in (90, 270) else (1620, 2160)
            for x, y in ((0, 0), (100, 100), (w - 1, h - 1), (w / 2, h / 3), (17, h - 5)):
                for mx, my in (inp.TOUCH_MAX, inp.PEN_MAX):
                    u, v = tap.to_unit(x, y, w, h, rot)
                    self.assertEqual(inp.to_raw(x, y, (w, h, rot), mx, my), (round(u * mx), round(v * my)),
                                     (rot, x, y))

    def test_type_covers_ascii(self):
        sent = []
        orig_press, orig_find, orig_open, orig_close = inp.press, inp.find, os.open, os.close
        try:
            inp.press = lambda fd, codes: sent.append(tuple(codes))
            inp.find = lambda name, required=True: "/dev/null"
            os.open = lambda *a, **k: -1
            os.close = lambda fd: None
            inp.cmd_type("Hello, World! ~/a_b")
        finally:
            inp.press, inp.find, os.open, os.close = orig_press, orig_find, orig_open, orig_close
        self.assertEqual(sent[0], (42, 35))   # H = shift+h
        self.assertIn((42, 2), sent)          # !
        self.assertIn((42, 41), sent)         # ~
        self.assertIn((42, 12), sent)         # _
        self.assertEqual(len(sent), len("Hello, World! ~/a_b"))


def shell_list(text, var):
    m = re.search(r'^%s="([^"]*)"' % var, text, re.M)
    return m.group(1).split() if m else []


class TouchtapFinger(unittest.TestCase):
    """omk-touchtap.py writes into the REAL touch node, whose kernel state keeps each slot's last ABS_MT_TOOL_TYPE.
    The Paper Pro reports a resting hand as MT_TOOL_PALM (2), and libinput drops a new touch whose slot still reads
    palm (evdev-fallback.c, ABS_MT_TRACKING_ID: PALM_WAS_PALM, nothing sent). So every finger frame must say
    MT_TOOL_FINGER itself, before its tracking id, or a tap after the owner's palm reaches no client."""

    def frames(self, run):
        sent = []
        saved = (tap.emit, tap.find, tap.absmax, os.open, os.close, tap.time.sleep)
        try:
            tap.emit = lambda fd, events: sent.append(list(events))
            tap.find = lambda name: "/dev/null"
            tap.absmax = lambda fd, code: {0x35: 2064, 0x36: 2832, 0x00: 11180, 0x01: 15340}[code]
            os.open = lambda *a, **k: -1
            os.close = lambda fd: None
            tap.time.sleep = lambda s: None
            run()
        finally:
            tap.emit, tap.find, tap.absmax, os.open, os.close, tap.time.sleep = saved
        return sent

    def main(self, *args):
        argv = sys.argv
        try:
            sys.argv = ["omk-touchtap.py"] + [str(a) for a in args]
            tap.main()
        finally:
            sys.argv = argv

    def check_fingers(self, sent, n_down):
        downs = [f for f in sent if any(e[:2] == (3, 0x39) and e[2] >= 0 for e in f)]
        self.assertEqual(len(downs), n_down, sent)
        for f in downs:
            codes = [e[:2] for e in f]
            self.assertIn((3, 0x37, 0), f, "no MT_TOOL_FINGER in the touch-down frame %r" % (f,))
            self.assertLess(codes.index((3, 0x37)), codes.index((3, 0x39)), f)
            self.assertEqual(f[-1], (0, 0, 0), f)

    def test_taps_say_finger(self):
        self.check_fingers(self.frames(lambda: self.main("touch", 100, 200, 1500, 900)), 2)
        self.check_fingers(self.frames(lambda: self.main("rawtouch", 1000, 1400)), 1)

    def test_swipe_says_finger(self):
        sent = self.frames(lambda: self.main("swipe", 100, 200, 900, 800))
        self.check_fingers(sent, 1)
        self.assertEqual(sum(1 for f in sent if (3, 0x39, -1) in f), 1)

    def test_pen_has_no_touch_slots(self):
        for args in (("pen", 300, 300), ("penswipe", 100, 100, 400, 400)):
            for f in self.frames(lambda: self.main(*args)):
                self.assertFalse([e for e in f if e[0] == 3 and e[1] >= 0x2F], (args, f))


class Units(unittest.TestCase):
    def setUp(self):
        with open(os.path.join(SIM, "vm", "omk-sim-vm.sh")) as f:
            self.vm = f.read()
        with open(os.path.join(REPO, "full", "install-full.sh")) as f:
            self.full = f.read()

    def test_every_full_mode_unit_is_classified(self):
        mask, enable = shell_list(self.vm, "SIM_SKIP"), shell_list(self.vm, "SIM_ENABLE")
        harmless = {"systemd-resolved.service"}  # DNS stub; the container gets the VM's resolv.conf
        for u in shell_list(self.full, "OMK_ENABLE_IN_FULL"):
            self.assertTrue(u in mask or u in enable or u in harmless,
                            "%s: full mode enables it; start it in the simulator, skip it there "
                            "(needs the tablet) or list it as harmless here" % u)
        self.assertNotIn("omarkable-session.service", mask)
        self.assertIn("omarkable-session.service", enable)
        self.assertIn("sshd.service", enable)

    def test_skipped_units_use_a_condition_not_a_mask(self):
        # the dev loop copies full/overlay's unit files into /etc/systemd/system and enables them, which
        # would undo a /dev/null mask (seen on the first sync); a drop-in condition survives it
        self.assertIn("ConditionVirtualization=!container", self.vm)
        self.assertNotIn('ln -sfn /dev/null "$R/etc/systemd/system/$u"', self.vm)

    def test_masked_omarkable_units_exist(self):
        for u in shell_list(self.vm, "SIM_SKIP"):
            if u.startswith("omarkable-"):
                self.assertTrue(os.path.exists(os.path.join(REPO, "full/overlay/etc/systemd/system", u)), u)

    def test_session_script_paths_are_provided(self):
        with open(os.path.join(REPO, "full/overlay/usr/lib/omarkable/full/session")) as f:
            session = f.read()
        # the session script's fixed paths, and what configure puts there in the simulator
        self.assertIn("PANEL=/usr/lib/omarkable/bin/omarkable-panel", session)
        self.assertIn("V=/usr/lib/omarkable/vendor", session)
        self.assertIn("/usr/lib/omarkable/bin/omarkable-panel", self.vm)
        self.assertIn("/usr/lib/omarkable/vendor/lib/ld-linux-aarch64.so.1", self.vm)
        self.assertIn('install -d "$R/usr/share/remarkable"', self.vm)
        self.assertIn("lcdif", session)  # panel-ready counts LCDIF interrupts: the simulated engine writes them
        self.assertIn("mount --bind -o ro /var/lib/omarkable/sim/interrupts /proc/interrupts", self.vm)
        with open(os.path.join(SIM, "vm", "omk-sim-root.service")) as f:
            self.assertIn("--bind=/var/lib/omk-sim/out:/var/lib/omarkable/sim", f.read())

    def test_nothing_of_remarkable_in_the_simulator(self):
        # the simulator links the root's own loader and never copies the stock runtime
        self.assertNotIn("collect-vendor", self.vm)
        self.assertNotIn("libqsgepaper", self.vm)
        self.assertIn("ln -sfn /usr/lib/ld-linux-aarch64.so.1", self.vm)


class SimBridge(unittest.TestCase):
    """`sim.sh sync` runs device/omk-apply.sh in the simulator's root, which installs the overlay's panel
    bridge when its sha256 differs. In the simulator that would put the tablet's real bridge over the
    simulated one (bridge/src/engine-sim.c) and break the session, so omk-apply keeps the bridge of a
    root whose /etc/omarkable/sim.env says OMK_SIM=1 (written by omk-sim-vm.sh configure)."""

    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="omk-sim-bridge.")
        self.new = os.path.join(self.tmp, "real-bridge")
        self.dest = os.path.join(self.tmp, "usr-lib-omarkable-bin", "omarkable-panel")
        os.makedirs(os.path.dirname(self.dest))
        with open(self.new, "w") as f:
            f.write("the tablet's bridge\n")
        with open(self.dest, "w") as f:
            f.write("the simulated bridge\n")
        self.env_file = os.path.join(self.tmp, "sim.env")

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def apply_bridge(self, sim_env_text):
        if sim_env_text is None:
            env_file = os.path.join(self.tmp, "absent.env")
        else:
            env_file = self.env_file
            with open(env_file, "w") as f:
                f.write(sim_env_text)
        env = dict(os.environ, OMK_SIM_ENV=env_file)
        return subprocess.run(["bash", os.path.join(REPO, "device", "omk-apply.sh"), "_bridge", self.new, self.dest],
                              env=env, capture_output=True, text=True, timeout=60)

    def dest_text(self):
        with open(self.dest) as f:
            return f.read()

    def test_simulator_keeps_its_simulated_bridge(self):
        r = self.apply_bridge("OMK_SIM=1\nOMK_SIM_SSH_PORT=46622\n")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(self.dest_text(), "the simulated bridge\n")
        self.assertNotIn("changed:", r.stdout)
        self.assertIn("simulated panel bridge", r.stdout + r.stderr)
        self.assertFalse(os.path.exists(self.dest + ".prev"))

    def test_a_tablet_gets_the_new_bridge(self):
        # positive controls: no sim.env (a tablet), and a sim.env that does not say OMK_SIM=1
        for text in (None, "OMK_SIM=0\n", "# OMK_SIM=1\n"):
            with open(self.dest, "w") as f:
                f.write("the simulated bridge\n")
            r = self.apply_bridge(text)
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertEqual(self.dest_text(), "the tablet's bridge\n", text)
            self.assertIn("changed: " + self.dest, r.stdout)

    def test_full_mode_step_installs_through_the_guarded_function(self):
        with open(os.path.join(REPO, "device", "omk-apply.sh")) as f:
            apply = f.read()
        self.assertIn('bridge_install "$O/$BRIDGE" "/$BRIDGE"', apply)
        self.assertIn("OMK_SIM_ENV:-/etc/omarkable/sim.env", apply)
        with open(os.path.join(SIM, "vm", "omk-sim-vm.sh")) as f:
            vm = f.read()
        self.assertIn("printf 'OMK_SIM=1\\n", vm)
        self.assertIn('"$R/etc/omarkable/sim.env"', vm)


class Lima(unittest.TestCase):
    def test_vm_inside_the_cap(self):
        with open(os.path.join(SIM, "lima", "omk-sim.yaml")) as f:
            y = f.read()
        self.assertRegex(y, r"(?m)^vmType: vz$")
        self.assertRegex(y, r"(?m)^mounts: \[\]$")
        cpus = int(re.search(r"(?m)^cpus: (\d+)$", y).group(1))
        mem = int(re.search(r"(?m)^memory: (\d+)GiB$", y).group(1))
        self.assertLessEqual(cpus, 4)
        self.assertLessEqual(mem, 4)
        self.assertIn("debian-13-generic-arm64", y)  # not genericcloud: its kernel has no uinput


class SimSh(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="omk-sim-test.")
        self.home = os.path.join(self.tmp, "home")
        self.bin = os.path.join(self.tmp, "bin")
        os.makedirs(self.home)
        os.makedirs(self.bin)
        self.log = os.path.join(self.tmp, "calls.log")
        # fake ssh: runs the remote command locally (as a remote shell would), logs its arguments
        self.fake("ssh", '''#!/bin/bash
printf 'ssh' >> "%s"; for a in "$@"; do printf ' [%%s]' "$a" >> "%s"; done; echo >> "%s"
while [ $# -gt 1 ]; do case $1 in -o|-F) shift 2 ;; -*) shift ;; *) break ;; esac; done
shift
exec bash -c "$*"
''' % (self.log, self.log, self.log))
        # fake limactl: prints the command it would run in the VM, one argument per line
        self.fake("limactl", '''#!/bin/bash
echo "LIMA_HOME=$LIMA_HOME" >> "%s"
[ "$1" = list ] && { echo Running; exit 0; }
if [ "$1" = shell ]; then shift 4; for a in "$@"; do printf '<%%s>\\n' "$a"; done; exit 0; fi
exit 0
''' % self.log)

    def tearDown(self):
        shutil.rmtree(self.tmp)

    def fake(self, name, body):
        p = os.path.join(self.bin, name)
        with open(p, "w") as f:
            f.write(body)
        os.chmod(p, 0o755)

    def run_sim(self, *args, env_extra=None):
        env = {"HOME": self.home, "PATH": self.bin + ":/usr/bin:/bin", "OMK_SIM_CONF": "/nonexistent",
               "OMK_SIM_HOST_PATH": self.bin}
        env.update(env_extra or {})
        return subprocess.run(["bash", os.path.join(SIM, "sim.sh")] + list(args), env=env,
                              capture_output=True, text=True, timeout=60)

    def test_usage(self):
        self.assertEqual(self.run_sim("--help").returncode, 0)
        self.assertEqual(self.run_sim("bogus").returncode, 2)
        self.assertEqual(self.run_sim("shot").returncode, 2)
        self.assertIn("tools/sim/sim.sh up", self.run_sim("--help").stdout)

    def test_ssh_config(self):
        r = self.run_sim("ssh-config", env_extra={"OMK_SIM_VM_HOST": "macmini"})
        self.assertEqual(r.returncode, 0, r.stderr)
        cfg = rd(os.path.join(self.home, ".config/omarkable/sim/ssh_config"))
        self.assertIn("Host sim omk-sim", cfg)
        self.assertIn("ProxyJump macmini", cfg)
        self.assertIn("Port 46622", cfg)
        self.assertIn("StrictHostKeyChecking yes", cfg)
        self.assertNotIn("accept-new", cfg)
        alone = rd(os.path.join(self.home, ".config/omarkable/sim/ssh_config.standalone"))
        # the user's config comes after a Match all: inside the Host block it would apply to sim only,
        # and ProxyJump's own ssh would not find the jump host
        self.assertTrue(alone.rstrip().endswith("Match all\nInclude ~/.ssh/config"), alone)
        r = self.run_sim("ssh-config")
        self.assertNotIn("ProxyJump", rd(os.path.join(self.home, ".config/omarkable/sim/ssh_config")))

    def test_remote_quoting_survives_both_layers(self):
        # status -> vm "$VMB/.../omk-sim-vm.sh status" -> host_sh (base64 over ssh) -> limactl shell ... sudo ...
        r = self.run_sim("status", env_extra={"OMK_SIM_VM_HOST": "macmini", "OMK_SIM_LIMA_HOME": "/Volumes/x y/lima"})
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(r.stdout.splitlines(), ["<sudo>", "</var/lib/omk-sim/src/tools/sim/vm/omk-sim-vm.sh>", "<status>"])
        calls = rd(self.log)
        self.assertIn("ssh [-o] [BatchMode=yes] [macmini]", calls)
        self.assertIn("LIMA_HOME=/Volumes/x y/lima", calls)


    def test_injected_text_stays_one_argument(self):
        # ssh joins its arguments into one remote command line; "type 'x; touch MARK'" once ran the
        # second half as a command in the simulated tablet (an apostrophe or && in typed text did too)
        mark = os.path.join(self.tmp, "MARK")
        self.run_sim("type", "x; touch %s" % mark)
        self.assertFalse(os.path.exists(mark), "typed text ran as a command")
        self.assertIn("touch\\ ", rd(self.log))  # printf %q quoted it for the remote shell


if __name__ == "__main__":
    unittest.main(verbosity=1)

#!/usr/bin/env python3
"""apps/printing: network printing the Omarchy way, checked on the host without a tablet.

- The package list: the Printing section of apps/defaults/default.txt is upstream Omarchy's printing
  set (omarchy-base.packages: avahi, nss-mdns, cups, cups-filters, ghostscript, cups-pk-helper,
  system-config-printer), without the two packages upstream removed (cups-browsed, cups-pdf), and
  full/keep.txt keeps each in the full-mode slot.
- apps/printing/install.sh into a scratch root (OMK_ROOT, a fake systemctl): a dry run writes
  nothing; the first run writes the polkit rule for the session user, upstream's hardened CUPS
  policy (once cups owns the file), the mdns_minimal hosts line and enables cups.socket, cups.path and
  avahi-daemon; a rerun changes nothing and enables nothing; a booted root also starts them.
- Settings > Network > Printers in rootfs/lib/omarkable_grid.py: the row's states, the printer count from
  `lpstat -e`, and its place between Wake on LAN and the network list.

Run: python3 apps/printing/tests/test_printing.py   (expected last line: OK)
"""
import ast
import hashlib
import os
import shutil
import stat
import subprocess
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
APP = os.path.dirname(HERE)
REPO = os.path.dirname(os.path.dirname(APP))
INSTALL = os.path.join(APP, "install.sh")
DEFAULTS = os.path.join(REPO, "apps", "defaults", "default.txt")
KEEP = os.path.join(REPO, "full", "keep.txt")
GRID = os.path.join(REPO, "rootfs", "lib", "omarkable_grid.py")
PRINTING_SET = ["avahi", "nss-mdns", "cups", "cups-filters", "ghostscript", "cups-pk-helper", "system-config-printer"]
UPSTREAM_HOSTS = "hosts: mymachines mdns_minimal [NOTFOUND=return] resolve [!UNAVAIL=return] files myhostname dns"
ARCH_HOSTS = "hosts: mymachines resolve [!UNAVAIL=return] files myhostname dns"


def upstream_file(rel):
    """A file of the upstream Omarchy submodule at the pin: this checkout's, else the main checkout's
    (a git worktree has no submodule checkout of its own). None when neither has it."""
    cands = [os.path.join(REPO, "upstream", "omarchy", rel)]
    try:
        common = subprocess.run(["git", "-C", REPO, "rev-parse", "--git-common-dir"], capture_output=True,
                                text=True, check=True).stdout.strip()
        cands.append(os.path.join(os.path.dirname(os.path.abspath(os.path.join(REPO, common))), "upstream", "omarchy", rel))
    except (OSError, subprocess.CalledProcessError):
        pass
    return next((c for c in cands if os.path.isfile(c)), None)


def section(path, title):
    """The package names under '# --- <title>' up to the next '# ---' header."""
    names, on = [], False
    with open(path) as f:
        for ln in f:
            if ln.startswith("# ---"):
                on = ln.startswith("# --- " + title)
                continue
            n = ln.split("#", 1)[0].split()
            if on and n:
                names.append(n[0])
    return names


class PackageList(unittest.TestCase):
    def test_printing_section_is_upstreams_set(self):
        self.assertEqual(sorted(section(DEFAULTS, "Printing")), sorted(PRINTING_SET))

    def test_every_name_is_in_upstreams_base(self):
        base = upstream_file("install/omarchy-base.packages")
        if base is None:
            self.skipTest("upstream/omarchy submodule not checked out")
        with open(base) as f:
            upstream = {ln.strip() for ln in f if ln.strip() and not ln.startswith("#")}
        for n in PRINTING_SET:
            self.assertIn(n, upstream, n)

    def test_upstreams_removed_packages_stay_out(self):
        # Upstream removed cups-browsed (automatic queues) and cups-pdf (a root backend that runs a
        # job-controlled command): migrations 1788009111 and 1787815267.
        with open(DEFAULTS) as f:
            names = {ln.split("#", 1)[0].strip() for ln in f}
        self.assertNotIn("cups-browsed", names)
        self.assertNotIn("cups-pdf", names)

    def test_full_mode_keeps_them(self):
        with open(KEEP) as f:
            keep = {ln.split("#", 1)[0].strip() for ln in f}
        for n in PRINTING_SET:
            self.assertIn("?" + n, keep, n)


FAKE_SYSTEMCTL = r"""#!/bin/sh
# Test double: records every call; keeps enabled and active units in files under $FAKE_SD.
echo "$*" >> "$FAKE_SD/log"
args=""
for a in "$@"; do case $a in --root=*|--quiet|-q|--now|--no-reload) ;; *) args="$args $a" ;; esac; done
set -- $args
cmd=$1; shift
case $cmd in
  enable) for u in "$@"; do grep -qx "$u" "$FAKE_SD/enabled" 2>/dev/null || echo "$u" >> "$FAKE_SD/enabled"; done ;;
  is-enabled) grep -qx "$1" "$FAKE_SD/enabled" 2>/dev/null ;;
  is-active) grep -qx "$1" "$FAKE_SD/active" 2>/dev/null ;;
  start|restart) for u in "$@"; do grep -qx "$u" "$FAKE_SD/active" 2>/dev/null || echo "$u" >> "$FAKE_SD/active"; done ;;
  try-restart|daemon-reload|stop) ;;
  *) echo "fake systemctl: unknown $cmd" >&2; exit 1 ;;
esac
"""


class Installer(unittest.TestCase):
    def setUp(self):
        self.d = tempfile.mkdtemp(prefix="omk-printing-")
        self.r = os.path.join(self.d, "root")
        self.bin = os.path.join(self.d, "bin")
        self.sd = os.path.join(self.d, "sd")
        os.makedirs(self.bin)
        os.makedirs(self.sd)
        p = os.path.join(self.bin, "systemctl")
        with open(p, "w") as f:
            f.write(FAKE_SYSTEMCTL)
        os.chmod(p, 0o755)
        # A root as the tablet's: polkit, cups installed (its policy file), Arch's nsswitch.conf.
        self.write("etc/nsswitch.conf", "passwd: files systemd\ngroup: files [SUCCESS=merge] systemd\n\n%s\nnetworks: files\n" % ARCH_HOSTS)
        self.write("etc/cups/cups-files.conf", "# cups' own file\nSystemGroup sys root wheel\n")
        os.makedirs(os.path.join(self.r, "usr/share/polkit-1"))

    def tearDown(self):
        shutil.rmtree(self.d, ignore_errors=True)

    def write(self, rel, text):
        p = os.path.join(self.r, rel)
        os.makedirs(os.path.dirname(p), exist_ok=True)
        with open(p, "w") as f:
            f.write(text)

    def read(self, rel):
        with open(os.path.join(self.r, rel)) as f:
            return f.read()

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
                with open(p, "rb") as f:
                    out[os.path.relpath(p, self.r)] = (hashlib.sha256(f.read()).hexdigest(), stat.S_IMODE(st.st_mode), st.st_mtime_ns)
        return out

    def calls(self):
        try:
            with open(os.path.join(self.sd, "log")) as f:
                return f.read().splitlines()
        except OSError:
            return []

    def add_upstream_overrides(self):
        self.write("usr/share/omarchy/etc-overrides/nsswitch.conf", "# Omarchy's\npasswd: files systemd\n%s\n" % UPSTREAM_HOSTS)
        self.write("usr/share/omarchy/etc-overrides/cups-cups-files.conf", "# Omarchy's\nSystemGroup cups-browsed sys root\nPeerCred on\n")

    def test_dry_run_writes_nothing(self):
        before = self.tree()
        p = self.run_install(OMK_DRY_RUN="1")
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(self.tree(), before)
        self.assertIn("dry run", p.stderr)
        self.assertEqual([c for c in self.calls() if "is-enabled" not in c and "is-active" not in c], [])

    def test_first_run_then_rerun_changes_nothing(self):
        self.add_upstream_overrides()
        p = self.run_install()
        self.assertEqual(p.returncode, 0, p.stderr)
        rules = self.read("etc/polkit-1/rules.d/50-omarkable-printing.rules")
        self.assertIn('subject.user === "tabletuser"', rules)
        self.assertIn('"org.opensuse.cupspkhelper.mechanism."', rules)
        self.assertNotIn('"omk"', rules)
        # upstream's hardened CUPS policy and nsswitch.conf, byte for byte
        self.assertEqual(self.read("etc/cups/cups-files.conf"), self.read("usr/share/omarchy/etc-overrides/cups-cups-files.conf"))
        self.assertEqual(self.read("etc/nsswitch.conf"), self.read("usr/share/omarchy/etc-overrides/nsswitch.conf"))
        enabled = open(os.path.join(self.sd, "enabled")).read().split()
        self.assertEqual(sorted(enabled), ["avahi-daemon.service", "cups.path", "cups.socket"])
        self.assertNotIn("cups.service", enabled)   # socket-activated, as upstream
        # rerun: same bytes, modes and times; nothing enabled again
        before, n = self.tree(), len(self.calls())
        p2 = self.run_install()
        self.assertEqual(p2.returncode, 0, p2.stderr)
        self.assertEqual(self.tree(), before)
        self.assertFalse([c for c in self.calls()[n:] if " enable " in " %s " % c])
        self.assertNotIn("install ", p2.stderr)

    def test_nsswitch_without_upstreams_file(self):
        p = self.run_install()
        self.assertEqual(p.returncode, 0, p.stderr)
        hosts = [ln for ln in self.read("etc/nsswitch.conf").splitlines() if ln.startswith("hosts:")]
        self.assertEqual(hosts, [UPSTREAM_HOSTS])
        self.assertIn("passwd: files systemd", self.read("etc/nsswitch.conf"))   # the rest stays
        before = self.read("etc/nsswitch.conf")
        self.run_install()
        self.assertEqual(self.read("etc/nsswitch.conf"), before)

    def test_nsswitch_hosts_line_variants(self):
        for line, want in (("hosts: files dns", "hosts: files mdns_minimal [NOTFOUND=return] dns"),
                           ("hosts:\tfiles myhostname dns", "hosts: files myhostname mdns_minimal [NOTFOUND=return] dns"),
                           ("hosts: files mdns_minimal [NOTFOUND=return] dns", "hosts: files mdns_minimal [NOTFOUND=return] dns")):
            self.write("etc/nsswitch.conf", "passwd: files\n%s\n" % line)
            p = self.run_install()
            self.assertEqual(p.returncode, 0, p.stderr)
            self.assertIn(want + "\n", self.read("etc/nsswitch.conf"), line)

    def test_cups_policy_waits_for_cups(self):
        # As omarchy-settings: upstream's policy goes in only once the cups package owns the file.
        self.add_upstream_overrides()
        os.remove(os.path.join(self.r, "etc/cups/cups-files.conf"))
        p = self.run_install()
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertFalse(os.path.exists(os.path.join(self.r, "etc/cups/cups-files.conf")))

    def test_without_omarchy_settings_cups_keeps_its_policy(self):
        p = self.run_install()
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(self.read("etc/cups/cups-files.conf"), "# cups' own file\nSystemGroup sys root wheel\n")

    def test_no_polkit_no_rule(self):
        shutil.rmtree(os.path.join(self.r, "usr/share/polkit-1"))
        p = self.run_install()
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertFalse(os.path.exists(os.path.join(self.r, "etc/polkit-1/rules.d/50-omarkable-printing.rules")))
        self.assertIn("polkit", p.stderr)

    def test_booted_root_starts_the_services(self):
        self.add_upstream_overrides()
        p = self.run_install(OMK_PRINTING_TEST_BOOTED="1")
        self.assertEqual(p.returncode, 0, p.stderr)
        active = open(os.path.join(self.sd, "active")).read().split()
        for u in ("avahi-daemon.service", "cups.socket", "cups.path"):
            self.assertIn(u, active)
        self.assertIn("try-restart cups.service", " ".join(self.calls()))   # the new policy reaches a running cupsd
        n = len(self.calls())
        self.run_install(OMK_PRINTING_TEST_BOOTED="1")
        self.assertNotIn("try-restart cups.service", " ".join(self.calls()[n:]))   # nothing changed: no restart

    def test_bad_user_refused(self):
        p = self.run_install(OMK_USER="a b")
        self.assertNotEqual(p.returncode, 0)


def grid_source():
    with open(GRID) as f:
        return f.read()


def grid_ns(*names):
    """omarkable-grid's literal constants and the named functions, without GTK."""
    tree = ast.parse(grid_source())
    literal = (ast.Constant, ast.BinOp, ast.List, ast.Tuple, ast.UnaryOp)
    body = [n for n in tree.body if isinstance(n, ast.Assign) and isinstance(n.value, literal) and all(
        isinstance(t, ast.Name) and t.id.isupper() for t in n.targets)]
    body += [n for n in tree.body if isinstance(n, ast.FunctionDef) and n.name in names]
    ns = {}
    exec(compile(ast.Module(body=body, type_ignores=[]), "omarkable-grid", "exec"), ns)
    for n in names:
        assert n in ns, "omarkable-grid has no function %s" % n
    return ns


def grid_method(src, name):
    grid = src.split("\nclass Grid:", 1)[1].split("\ndef ", 1)[0]
    return grid.split("    def %s(self" % name, 1)[1].split("\n    def ", 1)[0]


class SettingsRow(unittest.TestCase):
    def test_states(self):
        st = grid_ns("printers_state")["printers_state"]
        self.assertEqual(st(False, True), (False, "Needs full mode"))
        self.assertEqual(st(True, False), (False, "Not installed"))
        self.assertEqual(st(True, True), (True, "Looking for printers..."))

    def test_count_from_lpstat(self):
        found = grid_ns("printers_found")["printers_found"]
        self.assertEqual(found(0, "Office_Laser\nomarkable_test\n"), "2 printers found")
        self.assertEqual(found(0, "Office_Laser\n"), "1 printer found")
        self.assertEqual(found(1, ""), "No printers found")      # lpstat: No destinations added.
        self.assertEqual(found(0, "\n"), "No printers found")

    def test_row_in_network_tab(self):
        src = grid_source()
        net = grid_method(src, "build_network")
        self.assertIn("self.printers_row(box)", net)
        # between Wake on LAN and the network list
        self.assertLess(net.index("WAKE_LAN_NOTE"), net.index("self.printers_row(box)"))
        self.assertLess(net.index("self.printers_row(box)"), net.index('"Networks"'))
        row = grid_method(src, "printers_row")
        self.assertIn('"Printers"', row)
        self.assertIn('["lpstat", "-e"]', row)
        self.assertIn("printers_state(full_mode()", row)
        opener = grid_method(src, "open_printers")
        self.assertIn("spawn([PRINTERS_UI])", opener)
        self.assertEqual(grid_ns("printers_found")["PRINTERS_UI"], "/usr/bin/system-config-printer")
        self.assertNotIn("printers", grid_method(src, "build_general"))


class PrintDialog(unittest.TestCase):
    def test_gtk3_dialog_lists_cups_and_file_only(self):
        # GTK 3's Print dialog: CUPS's printers (the network's driverless ones included) and Print to
        # File. Its LPR backend added "Print to LPR" (a command line), preselected in the simulator.
        with open(os.path.join(REPO, "rootfs", "config", "gtk-3.0", "settings.ini")) as f:
            lines = [ln.strip() for ln in f if not ln.startswith("#")]
        self.assertIn("gtk-print-backends=file,cups", lines)


class DeviceTest(unittest.TestCase):
    def test_device_script_parses_and_prints_only_to_its_own_queue(self):
        dev = os.path.join(HERE, "printing-device-test.sh")
        p = subprocess.run(["bash", "-n", dev], capture_output=True, text=True)
        self.assertEqual(p.returncode, 0, p.stderr)
        with open(dev) as f:
            src = f.read()
        # the only print job goes to the test printer the script starts itself (ippeveprinter), never to
        # a printer found on the network
        import re
        jobs = [ln for ln in src.splitlines() if re.search(r"(?<![\w-])lp\s", ln) and not ln.lstrip().startswith("#")]
        self.assertTrue(jobs)
        for ln in jobs:
            self.assertIn('lp -d "$TESTQ"', ln, ln)


if __name__ == "__main__":
    unittest.main()

#!/usr/bin/env python3
"""test-app-defaults.py: the apps' tablet defaults from the app audit (docs/app-audit.md), off the device.

  - Files is Omarchy's own file manager: the app grid's Files tile takes folio.desktop first (yazi.desktop
    when Folio is missing), and omarkable-launch files (Super+Shift+F) runs folio when it is installed,
    else yazi in foot.
  - yazi's theme is black on white (the hovered row solid black, folders bold, no colored file types).
  - btop's shipped config is upstream's with the e-ink changes: the terminal's white page, the current
    Omarchy theme, 5 s updates, block graphs, no gradient.
  - btop fits a tiled window (rootfs/shims/btop, with a fake btop): the user's own boxes when they fit,
    cpu + proc at half width, proc at a third, from a copy of the user's btop.conf with the theme kept
    and the user's file untouched; started again with the fitting boxes after SIGWINCH; any argument
    goes to the real btop unchanged.
Host only (python3, bash). Exit 0 when every check passed.
  python3 device/tests/test-app-defaults.py
"""
import ast
import os
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.realpath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
ROOTFS = os.path.join(REPO, "rootfs")
UPSTREAM = os.path.join(REPO, "upstream", "omarchy")
if not os.path.isfile(os.path.join(UPSTREAM, "config", "btop", "btop.conf")):
    # a git worktree without the submodule: the main checkout's copy
    common = subprocess.run(["git", "-C", REPO, "rev-parse", "--git-common-dir"], capture_output=True, text=True).stdout.strip()
    if common:
        UPSTREAM = os.path.join(os.path.dirname(os.path.abspath(os.path.join(REPO, common))), "upstream", "omarchy")


def conf(path):
    out = {}
    with open(path, encoding="utf-8") as f:
        for ln in f:
            m = re.match(r"^([a-z_]+) = (.*)$", ln.strip())
            if m:
                out[m.group(1)] = m.group(2)
    return out


class Files(unittest.TestCase):
    def test_grid_files_tile_prefers_folio(self):
        tree = ast.parse(open(os.path.join(ROOTFS, "lib", "omarkable_grid.py"), encoding="utf-8").read())
        tiles = None
        for node in ast.walk(tree):
            if isinstance(node, ast.Tuple) and node.elts and isinstance(node.elts[0], ast.Constant) and node.elts[0].value == "files" \
                    and len(node.elts) == 5 and isinstance(node.elts[1], ast.List):
                tiles = ast.literal_eval(node.elts[1])
        self.assertEqual(tiles, ["folio.desktop", "yazi.desktop"])

    def launch(self, have_folio):
        d = tempfile.mkdtemp(prefix="omk-launch-test.")
        try:
            for name in ["foot", "yazi"] + (["folio"] if have_folio else []):
                p = os.path.join(d, name)
                with open(p, "w") as f:
                    f.write('#!/bin/sh\necho "%s $*" > "%s/ran"\n' % (name, d))
                os.chmod(p, 0o755)
            env = {"PATH": d + ":/usr/bin:/bin", "HOME": d}
            p = subprocess.run(["bash", os.path.join(ROOTFS, "bin", "omarkable-launch"), "files"], env=env,
                               capture_output=True, text=True, timeout=30)
            return p.returncode, open(os.path.join(d, "ran")).read().strip()
        finally:
            shutil.rmtree(d, ignore_errors=True)

    def test_super_shift_f_runs_folio_when_installed(self):
        self.assertEqual(self.launch(True), (0, "folio"))

    def test_super_shift_f_falls_back_to_yazi(self):
        self.assertEqual(self.launch(False), (0, "foot -e yazi"))


class Btop(unittest.TestCase):
    def test_eink_changes_over_upstream(self):
        ours = conf(os.path.join(ROOTFS, "config", "user", "btop", "btop.conf"))
        self.assertEqual(ours["theme_background"], "false")
        self.assertEqual(ours["color_theme"], '"current"')
        self.assertEqual(ours["update_ms"], "5000")
        self.assertEqual(ours["graph_symbol"], '"block"')
        self.assertEqual(ours["proc_gradient"], "false")
        up_path = os.path.join(UPSTREAM, "config", "btop", "btop.conf")
        if not os.path.isfile(up_path):
            self.skipTest("upstream submodule missing")
        up = conf(up_path)
        changed = sorted(k for k in up if up[k] != ours.get(k))
        self.assertEqual(changed, ["background_update", "graph_symbol", "proc_gradient", "rounded_corners",
                                   "theme_background", "update_ms"])
        self.assertEqual(sorted(set(ours) - set(up)), [])


SHIM = os.path.join(ROOTFS, "shims", "btop")
FAKE_BTOP = r"""#!/usr/bin/env bash
d=${XDG_CONFIG_HOME:-$HOME/.config}/btop
own=own; [ -n "${XDG_CONFIG_HOME:-}" ] && own=copy
theme=no; [ -f "$d/themes/current.theme" ] && theme=yes
boxes=$(sed -n 's/^shown_boxes = "\(.*\)"$/\1/p' "$d/btop.conf")
upd=$(sed -n 's/^update_ms = //p' "$d/btop.conf")
echo "start|$own|$boxes|theme=$theme|update_ms=$upd|args=$*" >> "$LOG"
echo "tty=$(tty 2>/dev/null || echo none)" >> "$LOG"
if [ -n "${STOP:-}" ]; then
  trap 'echo term >> "$LOG"; exit 0' TERM
  while [ ! -e "$STOP" ]; do sleep 0.1; done
  echo stop >> "$LOG"
fi
exit 0
"""


class BtopShim(unittest.TestCase):
    """btop in a tiled window: btop needs 80 x 24 cells for its four boxes and otherwise shows only its
    'Terminal size too small' screen (white labels on the white page: two numbers). On the tablet at
    Medium a half-width window has 69 x 43 cells and a third 45 x 43."""

    def setUp(self):
        self.d = tempfile.mkdtemp(prefix="omk-btop.")
        self.home = os.path.join(self.d, "home")
        cfg = os.path.join(self.home, ".config", "btop")
        os.makedirs(os.path.join(cfg, "themes"))
        open(os.path.join(cfg, "themes", "current.theme"), "w").write("theme[main_bg]=\"\"\n")
        self.user_conf = os.path.join(cfg, "btop.conf")
        self.write_user('"cpu mem net proc"')
        self.fake = os.path.join(self.d, "btop-real")
        open(self.fake, "w").write(FAKE_BTOP)
        os.chmod(self.fake, 0o755)
        self.log = os.path.join(self.d, "log")
        self.size = os.path.join(self.d, "size")
        self.run_dir = os.path.join(self.d, "run")
        os.makedirs(self.run_dir)

    def tearDown(self):
        shutil.rmtree(self.d, ignore_errors=True)

    def write_user(self, boxes):
        open(self.user_conf, "w").write('color_theme = "current"\nshown_boxes = %s\nupdate_ms = 1000\n' % boxes)

    def env(self, stop=None):
        e = {"PATH": "/usr/bin:/bin", "HOME": self.home, "XDG_RUNTIME_DIR": self.run_dir, "LOG": self.log,
             "OMK_BTOP_REAL": self.fake, "OMK_BTOP_SIZE_FILE": self.size}
        if stop:
            e["STOP"] = stop
        return e

    def starts(self):
        if not os.path.exists(self.log):
            return []
        return [ln.strip() for ln in open(self.log) if ln.startswith("start")]

    def run_at(self, rows, cols, *args):
        open(self.size, "w").write("%d %d\n" % (rows, cols))
        before = open(self.user_conf).read()
        p = subprocess.run(["bash", SHIM] + list(args), env=self.env(), capture_output=True, text=True, timeout=30)
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertEqual(open(self.user_conf).read(), before, "the user's btop.conf changed")
        self.assertEqual(os.listdir(self.run_dir), [], "the shim left its copy behind")
        return self.starts()[-1]

    def test_third_width_shows_the_process_list(self):
        self.assertEqual(self.run_at(43, 45), "start|copy|proc|theme=yes|update_ms=1000|args=")

    def test_half_width_shows_cpu_and_processes(self):
        self.assertEqual(self.run_at(43, 69), "start|copy|cpu proc|theme=yes|update_ms=1000|args=")

    def test_alone_runs_the_users_own_config(self):
        self.assertEqual(self.run_at(43, 123), "start|own|cpu mem net proc|theme=yes|update_ms=1000|args=")

    def test_exactly_btops_minimum_fits(self):
        self.assertEqual(self.run_at(24, 80).split("|")[1], "own")
        self.assertEqual(self.run_at(24, 79).split("|")[2], "cpu proc")
        self.assertEqual(self.run_at(23, 80).split("|")[2], "proc")
        self.assertEqual(self.run_at(16, 44).split("|")[2], "proc")

    def test_nothing_fits_keeps_the_users_boxes(self):
        self.assertEqual(self.run_at(43, 30).split("|")[:3], ["start", "own", "cpu mem net proc"])

    def test_users_own_small_set_is_kept(self):
        self.write_user('"proc"')
        self.assertEqual(self.run_at(43, 45).split("|")[:3], ["start", "own", "proc"])

    def test_arguments_go_to_the_real_btop(self):
        self.assertEqual(self.run_at(43, 45, "-p", "1"), "start|own|cpu mem net proc|theme=yes|update_ms=1000|args=-p 1")

    def test_btop_gets_the_terminal_itself(self):
        """btop takes the Linux console's 16-color TTY theme when its stdin's name starts with /dev/tty
        (bright white titles: invisible), so the shim hands it the terminal it was given, not /dev/tty."""
        import pty
        master, slave = pty.openpty()
        try:
            open(self.size, "w").write("43 45\n")
            p = subprocess.run(["bash", SHIM], env=self.env(), stdin=slave, capture_output=True, text=True, timeout=30)
            self.assertEqual(p.returncode, 0, p.stderr)
            ttys = [ln.strip() for ln in open(self.log) if ln.startswith("tty=")]
            self.assertEqual(ttys, ["tty=" + os.ttyname(slave)])
        finally:
            os.close(master)
            os.close(slave)

    def wait_for(self, n, secs=10):
        import time
        t = time.time() + secs
        while time.time() < t:
            if len(self.starts()) >= n:
                return True
            time.sleep(0.05)
        return False

    def test_resize_starts_btop_again_with_the_fitting_boxes(self):
        import signal
        import time
        stop = os.path.join(self.d, "stop")
        open(self.size, "w").write("43 123\n")
        p = subprocess.Popen(["bash", SHIM], env=self.env(stop), stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        try:
            self.assertTrue(self.wait_for(1), "btop did not start")
            open(self.size, "w").write("43 45\n")      # a third: another window tiled beside it
            p.send_signal(signal.SIGWINCH)
            self.assertTrue(self.wait_for(2), "no new btop after the resize")
            self.assertEqual(self.starts()[1].split("|")[1:3], ["copy", "proc"])
            log = open(self.log).read().split("\n")
            self.assertLess(log.index("term"), [i for i, ln in enumerate(log) if ln.startswith("start")][1],
                            "the old btop was not stopped before the new one started")
            p.send_signal(signal.SIGWINCH)              # same size class: nothing restarts
            time.sleep(1.0)
            self.assertEqual(len(self.starts()), 2)
            open(self.size, "w").write("43 123\n")     # alone again: the user's own config
            p.send_signal(signal.SIGWINCH)
            self.assertTrue(self.wait_for(3), "no new btop after the window grew")
            self.assertEqual(self.starts()[2].split("|")[1:3], ["own", "cpu mem net proc"])
            open(stop, "w").close()                     # q in btop: the shim ends with it
            self.assertEqual(p.wait(timeout=10), 0)
            self.assertEqual(os.listdir(self.run_dir), [], "the shim left its copy behind")
        finally:
            if p.poll() is None:
                p.kill()


class Gtk(unittest.TestCase):
    def test_tablet_font_size(self):
        """GTK apps (Xournal++, file choosers) use 13 pt, about 2.5 mm capitals at Medium; light only."""
        t = open(os.path.join(ROOTFS, "config", "gtk-3.0", "settings.ini"), encoding="utf-8").read()
        m = re.search(r"^gtk-font-name=.* (\d+)$", t, re.M)
        self.assertIsNotNone(m)
        self.assertGreaterEqual(int(m.group(1)), 13)
        self.assertIn("gtk-application-prefer-dark-theme=false", t)


class Yazi(unittest.TestCase):
    def test_black_on_white(self):
        """The hovered row is solid black with white text (yazi reverses the file type's color by default,
        and blue folders made a blue bar); no file rule sets a light color."""
        t = open(os.path.join(ROOTFS, "config", "user", "yazi", "theme.toml"), encoding="utf-8").read()
        cur = re.search(r"^\[indicator\]\n(?:.*\n)*?current = (\{[^}]*\})", t, re.M)
        self.assertIsNotNone(cur)
        self.assertIn('fg = "#ffffff"', cur.group(1))
        self.assertIn('bg = "#000000"', cur.group(1))
        rules = t.split("[filetype]", 1)[1]
        self.assertRegex(rules, r'\{ url = "\*/", bold = true \}')
        self.assertNotRegex(rules, r'fg = "(blue|cyan|yellow|green|magenta|light\w+)"')


class OmarchyChoices(unittest.TestCase):
    """The default set ships Omarchy's own tools, not other Linux alternatives (operator's rule; app audit):
    Folio as the file manager, Papers as the document viewer (GNOME's, GTK 4), Omarchy's `tldr` client.
    KOReader stays the e-ink reader beside them."""

    DEF = os.path.join(REPO, "apps", "defaults")

    def names(self, f, tier=None):
        out = []
        with open(os.path.join(self.DEF, f), encoding="utf-8") as fh:
            for ln in fh:
                w = ln.split("#")[0].split()
                if w and (tier is None or (len(w) > 1 and w[1] == tier)):
                    out.append(w[0])
        return out

    def upstream(self):
        with open(os.path.join(UPSTREAM, "install", "omarchy-base.packages"), encoding="utf-8") as fh:
            return {ln.split("#")[0].strip() for ln in fh if ln.split("#")[0].strip()}

    def test_folio_papers_and_tldr_are_defaults(self):
        self.assertIn("folio", self.names("omarchy-repo.txt", "default"))
        self.assertIn("papers", self.names("default.txt"))
        self.assertIn("tldr", self.names("default.txt"))

    def test_they_are_upstream_omarchys_choices(self):
        up = self.upstream()
        for n in ("folio", "papers", "tldr"):
            self.assertIn(n, up)

    def test_the_alternatives_are_gone(self):
        names = self.names("default.txt") + self.names("omarchy-repo.txt", "default")
        for n in ("zathura", "zathura-pdf-mupdf", "tealdeer"):
            self.assertNotIn(n, names)

    def test_papers_draws_on_the_cpu(self):
        with open(os.path.join(self.DEF, "bin", "papers"), encoding="utf-8") as fh:
            w = fh.read()
        self.assertIn("GSK_RENDERER=${GSK_RENDERER:-cairo}", w)
        self.assertIn("exec /usr/bin/papers", w)
        with open(os.path.join(self.DEF, "install.sh"), encoding="utf-8") as fh:
            self.assertRegex(fh.read(), r"for w in [^;]*\bpapers\b")


class TextFonts(unittest.TestCase):
    """Omarchy's fontconfig (50-omarchy.conf) makes every sans-serif and serif request Liberation Sans and
    Liberation Serif. Without them installed fontconfig fell through to JetBrains Mono, so Papers drew
    a PDF's Helvetica (not embedded) in a monospace face at Helvetica's widths, letters bunched and
    gapped on the panel; Liberation Sans has Helvetica's and Arial's metrics."""

    def test_omarchys_sans_and_serif_families_are_in_the_default_set(self):
        path = os.path.join(UPSTREAM, "default", "fontconfig", "conf.avail", "50-omarchy.conf")
        if not os.path.isfile(path):
            self.skipTest("upstream submodule not checked out")
        with open(path, encoding="utf-8") as fh:
            conf = fh.read()
        fams = dict(re.findall(r'<test name="family" qual="any">\s*<string>(sans-serif|serif)</string>\s*</test>\s*'
                               r'<edit name="family" mode="assign" binding="strong">\s*<string>([^<]+)</string>', conf))
        self.assertEqual(fams, {"sans-serif": "Liberation Sans", "serif": "Liberation Serif"})
        for f in ("default.txt",):
            self.assertIn("ttf-liberation", OmarchyChoices.names(OmarchyChoices(), f))
        with open(os.path.join(REPO, "packages", "default.txt"), encoding="utf-8") as fh:
            self.assertIn("ttf-liberation", [ln.split("#")[0].strip() for ln in fh])


class Zathura(unittest.TestCase):
    """zathura (out of the default set, kept on roots that have it) draws the page on a near-black
    surround by default; a system zathurarc makes it white, with black text in its bars."""

    def test_system_zathurarc_is_black_on_white(self):
        path = os.path.join(ROOTFS, "config", "zathura", "zathurarc")
        self.assertTrue(os.path.isfile(path))
        with open(path, encoding="utf-8") as fh:
            rc = dict(re.findall(r'^set (\S+) "([^"]+)"', fh.read(), re.M))
        for k in ("default-bg", "statusbar-bg", "inputbar-bg", "notification-bg", "completion-bg", "index-bg"):
            self.assertEqual(rc.get(k), "#ffffff", k)
        for k in ("default-fg", "statusbar-fg", "inputbar-fg", "notification-fg", "completion-fg", "index-fg"):
            self.assertEqual(rc.get(k), "#000000", k)
        with open(os.path.join(ROOTFS, "setup-chroot.sh"), encoding="utf-8") as fh:
            self.assertIn('install -D -m 0644 "$S/config/zathura/zathurarc" /etc/zathurarc', fh.read())


class BraveOnly(unittest.TestCase):
    """Brave is the one browser; omarkable ships no Firefox (operator, 2026-12-26: "I do not want to
    ship Firefox with this, just Brave"): not in the default lists, no install switch, no prefs file,
    no grid tile or launcher fallback, nothing bound from the data partition or kept in full mode's
    slot, and the launcher's browser is Brave."""

    def test_no_firefox_anywhere_the_apps_are_chosen(self):
        files = ["apps/defaults/default.txt", "apps/defaults/omarchy-repo.txt", "apps/defaults/install.sh",
                 "full/keep.txt", "full/slim-packages.txt", "full/lib/data-apps.txt",
                 "full/overlay/etc/pacman.d/hooks/00-omarkable-data-apps.hook",
                 "full/overlay/etc/pacman.d/hooks/zz-omarkable-data-apps.hook",
                 "rootfs/bin/omarkable-grid", "rootfs/lib/omarkable_grid.py", "rootfs/bin/omarkable-launch"]
        for f in files:
            with open(os.path.join(REPO, f), encoding="utf-8") as fh:
                code = "\n".join(ln for ln in fh.read().splitlines()
                                 if not ln.lstrip().startswith("#") and "ships no Firefox" not in ln
                                 and "FFPREF" not in ln)
            self.assertNotIn("firefox", code.lower(), f)
        self.assertFalse(os.path.exists(os.path.join(REPO, "apps", "defaults", "config", "firefox-omarkable.js")))
        self.assertNotIn("OMK_APPS_FIREFOX", open(os.path.join(REPO, "apps", "defaults", "install.sh")).read())

    def test_the_launchers_browser_is_brave(self):
        with open(os.path.join(ROOTFS, "bin", "omarkable-launch"), encoding="utf-8") as f:
            line = [ln for ln in f if ln.strip().startswith("browser)")][0]
        self.assertIn("brave chromium", line)
        self.assertIn("brave-bin", OmarchyChoices().names("omarchy-repo.txt", "default"))

    def test_an_old_prefs_file_of_ours_is_removed(self):
        with open(os.path.join(REPO, "apps", "defaults", "install.sh"), encoding="utf-8") as f:
            s = f.read()
        self.assertIn("FFPREF=/usr/lib/firefox/browser/defaults/preferences/omarkable.js", s)
        self.assertIn("grep -q '^// omarkable:' \"$FFPREF\"", s)


class BraveIntegration(unittest.TestCase):
    """Brave is Omarchy's own brave-bin, installed from the default list, so upstream's
    `omarchy-install-browser brave` never ran on a tablet (no /etc/brave/policies/managed, no
    ~/.config/brave-flags.conf). apps/defaults/brave-setup.sh runs that installer's Brave steps through
    upstream's own helpers and commands, without the package add, and adds omarkable's GPU-less flags
    (operator, 2026-12-26: "brave we use Omarchy own version right? With full integration and all").
    The theme switch keeps Brave's color on the theme: omarchy-theme-set runs omarchy-theme-set-browser,
    and every e-ink theme gives a white color."""
    SETUP = os.path.join(REPO, "apps", "defaults", "brave-setup.sh")
    OMK_FLAGS = ["--disable-gpu", "--renderer-process-limit=2", "--disable-smooth-scrolling",
                 "--wm-window-animations-disabled"]
    SEED = '{"browser":{"custom_chrome_frame":false}}'

    def upstream(self, *p):
        return open(os.path.join(UPSTREAM, *p), encoding="utf-8").read()

    def test_upstreams_brave_steps_are_the_ones_mirrored(self):
        """Goes red when upstream changes its Brave install: read the new steps into brave-setup.sh."""
        src = self.upstream("bin", "omarchy-install-browser")
        branch = re.search(r"^brave\)\n(.*?)^  ;;", src, re.S | re.M).group(1)
        steps = [ln.strip() for ln in branch.splitlines() if ln.strip()]
        self.assertEqual(steps, [
            'echo "Installing Brave..."', "omarchy-pkg-aur-add brave-bin || exit 1",
            "setup_chromium_policy_directory /etc/brave/policies/managed",
            "copy_chromium_flags ~/.config/brave-flags.conf", "seed_system_title_bar BraveSoftware/Brave-Browser",
            "link_widevine_cdm brave-bin", "omarchy-theme-set-browser", "omarchy-lifecycle-dispatch post-install brave",
            'announce_browser_installed "Brave"'])
        copy = re.search(r"^copy_chromium_flags\(\) \{\n(.*?)^\}", src, re.S | re.M).group(1)
        cmds = [ln.strip() for ln in copy.splitlines() if ln.strip()]
        self.assertEqual(cmds, ["mkdir -p ~/.config", 'cp -f "$OMARCHY_PATH/config/chromium-flags.conf" "$1"',
                                "omarchy-install-chromium-copy-url", "omarchy-install-chromium-ytdlp",
                                "omarchy-install-video-decode", "omarchy-install-camera"])
        self.assertIn("printf '%s\\n' >\"$preferences\"" % self.SEED, src)
        self.assertIn('local cdm="$opt_path/WidevineCdm/chromium"', src)
        self.assertIn("browser_policy_setup_dir \"$1\"", src)

    def test_upstreams_helpers_get_omarchy_path(self):
        """browser-policy.sh reads $OMARCHY_PATH under set -u (its default policy files), and install.sh runs
        this without the session's environment: on the tablet the first run died with 'OMARCHY_PATH:
        unbound variable' after creating /etc/brave/policies/managed empty."""
        with open(self.SETUP, encoding="utf-8") as f:
            s = f.read()
        self.assertRegex(s, r'(?m)^export OMARCHY_PATH="\$OP"$')
        self.assertLess(s.index('export OMARCHY_PATH="$OP"'), s.index('source "$BP"'))

    def test_install_runs_the_setup_after_the_theme_step(self):
        with open(os.path.join(REPO, "apps", "defaults", "install.sh"), encoding="utf-8") as f:
            s = f.read()
        self.assertIn('bash "$HERE/brave-setup.sh"', s)
        self.assertLess(s.index("omarkable-theme/eink/$f"), s.index('bash "$HERE/brave-setup.sh"'))
        # the e-ink theme a new profile starts on carries upstream's chromium.theme (its white page)
        self.assertRegex(s, r"for f in colors\.toml neovim\.lua chromium\.theme; do put")
        cfg = os.path.join(REPO, "apps", "defaults", "config", "omarchy-theme")
        bg = conf(os.path.join(cfg, "colors.toml"))["background"].strip('"')
        rgb = ",".join(str(int(bg[i:i + 2], 16)) for i in (1, 3, 5))
        self.assertEqual(open(os.path.join(cfg, "chromium.theme")).read().strip(), rgb)

    def fake(self, root, prefs=None, conf_text=None, cdm=False):
        """A root with upstream's real browser-policy.sh (its setup_dir stubbed: it writes /etc as root),
        the real chromium-flags.conf, logging stand-ins for upstream's commands, and the user's home."""
        op, bin_, home, opt = (os.path.join(root, d) for d in ("omarchy", "bin", "home", "opt"))
        log = os.path.join(root, "log")
        os.makedirs(os.path.join(op, "install", "helpers"))
        os.makedirs(os.path.join(op, "config"))
        for p in (("install", "helpers", "browser-policy.sh"), ("install", "helpers", "as-root.sh"),
                  ("config", "chromium-flags.conf")):
            shutil.copy(os.path.join(UPSTREAM, *p), os.path.join(op, *p))
        with open(os.path.join(op, "install", "helpers", "browser-policy.sh"), "a") as f:
            f.write('\nbrowser_policy_setup_dir() { echo "setup_dir $*" >> "%s"; }\n' % log)
        os.makedirs(bin_)
        for c in ("omarchy-install-chromium-copy-url", "omarchy-install-chromium-ytdlp", "omarchy-install-video-decode",
                  "omarchy-install-camera", "omarchy-theme-set-browser-policy", "omarchy-lifecycle-dispatch"):
            with open(os.path.join(bin_, c), "w") as f:
                f.write('#!/bin/sh\necho "%s $* HOME=$HOME" >> "%s"\n' % (c, log))
            os.chmod(os.path.join(bin_, c), 0o755)
        os.makedirs(os.path.join(home, ".local", "state", "omarchy", "current", "theme"))
        with open(os.path.join(home, ".local", "state", "omarchy", "current", "theme", "chromium.theme"), "w") as f:
            f.write("255,255,255\n")
        if prefs is not None:
            os.makedirs(os.path.join(home, ".config", "BraveSoftware", "Brave-Browser", "Default"))
            with open(os.path.join(home, ".config", "BraveSoftware", "Brave-Browser", "Default", "Preferences"), "w") as f:
                f.write(prefs)
        if conf_text is not None:
            os.makedirs(os.path.join(home, ".config"), exist_ok=True)
            with open(os.path.join(home, ".config", "brave-flags.conf"), "w") as f:
                f.write(conf_text)
        os.makedirs(os.path.join(opt, "brave-bin"))
        if cdm:
            os.makedirs(os.path.join(opt, "WidevineCdm", "chromium"))
        env = dict(os.environ, OMARCHY_PATH=op, OMARCHY_OPT_PATH=opt, HOME=home, OMK_BRAVE_AS_CALLER="1",
                   PATH=bin_ + os.pathsep + os.environ["PATH"])
        return env, home, opt, log

    def run_setup(self, env):
        return subprocess.run(["bash", self.SETUP], env=env, capture_output=True, text=True, timeout=60)

    def read(self, p):
        try:
            return open(p).read()
        except OSError:
            return None

    def test_runs_upstreams_steps_in_order_with_omarkables_flags(self):
        with tempfile.TemporaryDirectory(prefix="omk-brave-test.") as root:
            env, home, opt, log = self.fake(root)
            p = self.run_setup(env)
            self.assertEqual(p.returncode, 0, p.stderr)
            calls = [ln.split(" HOME=")[0].strip() for ln in self.read(log).splitlines()]
            self.assertEqual(calls, [
                "setup_dir /etc/brave/policies/managed", "omarchy-install-chromium-copy-url",
                "omarchy-install-chromium-ytdlp", "omarchy-install-video-decode", "omarchy-install-camera",
                "omarchy-theme-set-browser-policy ffffff", "omarchy-lifecycle-dispatch post-install brave"])
            self.assertTrue(all(ln.endswith("HOME=" + home) for ln in self.read(log).splitlines()
                                if not ln.startswith(("setup_dir", "omarchy-theme-set-browser-policy"))))
            flags = self.read(os.path.join(home, ".config", "brave-flags.conf"))
            up = self.upstream("config", "chromium-flags.conf")
            self.assertTrue(flags.startswith(up), "upstream's flags file first, as copy_chromium_flags copies it")
            lines = flags[len(up):].splitlines()
            self.assertTrue(lines[0].startswith("# omarkable:"), lines)
            self.assertEqual(lines[1:], self.OMK_FLAGS)
            prefs = os.path.join(home, ".config", "BraveSoftware", "Brave-Browser", "Default", "Preferences")
            self.assertEqual(self.read(prefs), self.SEED + "\n")
            self.assertFalse(os.path.lexists(os.path.join(opt, "brave-bin", "WidevineCdm")))
            self.assertIn("no Widevine CDM", p.stderr)
            # a second run changes no file
            p = self.run_setup(env)
            self.assertEqual(p.returncode, 0, p.stderr)
            self.assertEqual(self.read(os.path.join(home, ".config", "brave-flags.conf")), flags)

    def test_the_users_own_files_stay(self):
        with tempfile.TemporaryDirectory(prefix="omk-brave-test.") as root:
            mine = '{"browser":{"custom_chrome_frame":true},"profile":{"name":"x"}}'
            env, home, opt, log = self.fake(root, prefs=mine, conf_text="--my-flag\n--disable-gpu")
            p = self.run_setup(env)
            self.assertEqual(p.returncode, 0, p.stderr)
            self.assertEqual(self.read(os.path.join(home, ".config", "BraveSoftware", "Brave-Browser", "Default",
                                                    "Preferences")), mine)
            lines = self.read(os.path.join(home, ".config", "brave-flags.conf")).splitlines()
            self.assertEqual(lines[:2], ["--my-flag", "--disable-gpu"])
            self.assertTrue(lines[2].startswith("# omarkable:"))
            self.assertEqual(lines[3:], self.OMK_FLAGS[1:])

    def test_widevine_is_linked_only_when_a_cdm_is_installed(self):
        with tempfile.TemporaryDirectory(prefix="omk-brave-test.") as root:
            env, home, opt, log = self.fake(root, cdm=True)
            p = self.run_setup(env)
            self.assertEqual(p.returncode, 0, p.stderr)
            self.assertEqual(os.readlink(os.path.join(opt, "brave-bin", "WidevineCdm")),
                             os.path.join(opt, "WidevineCdm", "chromium"))

    def test_dry_run_and_no_brave_change_nothing(self):
        with tempfile.TemporaryDirectory(prefix="omk-brave-test.") as root:
            env, home, opt, log = self.fake(root)
            p = subprocess.run(["bash", self.SETUP], env=dict(env, OMK_DRY_RUN="1"), capture_output=True, text=True)
            self.assertEqual(p.returncode, 0, p.stderr)
            self.assertIn("dry run", p.stderr)
            os.rmdir(os.path.join(opt, "brave-bin"))
            p = self.run_setup(env)
            self.assertEqual(p.returncode, 0, p.stderr)
            self.assertIsNone(self.read(log))
            self.assertFalse(os.path.exists(os.path.join(home, ".config")))

    def test_theme_switch_runs_upstreams_browser_hook(self):
        with open(os.path.join(ROOTFS, "bin", "omarkable-theme"), encoding="utf-8") as f:
            self.assertIn('subprocess.run(["omarchy-theme-set", d["folder"]]', f.read())
        self.assertRegex(self.upstream("bin", "omarchy-theme-set"), r"(?m)^\s+omarchy-theme-set-browser$")
        # the menu has no terminal: the color write is passwordless for wheel, and the session user is in wheel
        self.assertIn("NOPASSWD: /usr/bin/omarchy-theme-set-browser-policy",
                      self.upstream("etc", "sudoers.d", "omarchy-theme-browser"))
        with open(os.path.join(ROOTFS, "setup-chroot.sh"), encoding="utf-8") as f:
            self.assertRegex(f.read(), r'usermod -aG wheel[^\n]*"\$U"')

    def test_every_eink_theme_gives_brave_a_white_color(self):
        """chromium.theme is upstream's template {{ background_rgb }}; upstream's own helper turns it into
        the policy color. Every theme in both variants must give white (a gray or dark tab strip turns
        into dither on the panel)."""
        theme = os.path.join(ROOTFS, "bin", "omarkable-theme")
        ids = [ln.split("\t")[0] for ln in subprocess.run(
            [sys.executable, theme, "list"], capture_output=True, text=True, env=dict(os.environ, OMARCHY_PATH=UPSTREAM),
            check=True).stdout.splitlines()]
        self.assertTrue({"omarkable", "nord", "catppuccin-latte"} <= set(ids), ids)
        helper = os.path.join(UPSTREAM, "install", "helpers", "browser-policy.sh")
        for i in ids:
            for variant in ("paper", "color"):
                out = subprocess.run([sys.executable, theme, "palette", i, variant], capture_output=True, text=True,
                                     env=dict(os.environ, OMARCHY_PATH=UPSTREAM), check=True).stdout
                bg = re.search(r'(?m)^background = "(#[0-9a-fA-F]{6})"', out).group(1)
                rgb = ",".join(str(int(bg[k:k + 2], 16)) for k in (1, 3, 5))
                hexc = subprocess.run(["bash", "-c", 'source "$1"; browser_policy_theme_hex "$2"', "x", helper, rgb],
                                      capture_output=True, text=True, check=True).stdout
                self.assertEqual(hexc, "#ffffff", "%s %s" % (i, variant))


class BraveOnePasswordExtension(unittest.TestCase):
    """The 1Password extension is in Brave the first time it opens (owner, 2026-12-29: "it takes quite a
    long time to download and install it manually (this is a slow tablet)"). brave-setup.sh step 7 downloads
    the CRX from the Chrome Web Store's update service at install time (never shipped), checks it as Chromium
    does (apps/defaults/crx3-verify.py) and names it in an external-extensions file in
    /usr/share/chromium/extensions, which Brave installs from at its start (the tablet, 2026-12-29: unpacked
    and its service worker running 7.0 s after a fresh-profile start; a Web Store download at start had not
    finished after 280 s). A user who already has it keeps his Brave untouched."""
    ID = "aeblfdkhhhdcdjpifhhbdiojplfjncoa"
    VERIFY = os.path.join(REPO, "apps", "defaults", "crx3-verify.py")

    # --- a CRX3 of our own, built and signed with fresh keys (protobuf and signing as crx3.proto says) ---
    @staticmethod
    def pb(num, data):
        def varint(n):
            out = b""
            while True:
                b = n & 0x7F
                n >>= 7
                out += bytes([b | (0x80 if n else 0)])
                if not n:
                    return out
        return varint(num << 3 | 2) + varint(len(data)) + data

    def keys(self, d):
        if hasattr(self, "_keys"):
            return self._keys
        out = {}
        for name, alg in (("dev", ["-algorithm", "RSA", "-pkeyopt", "rsa_keygen_bits:2048"]),
                          ("pub", ["-algorithm", "EC", "-pkeyopt", "ec_paramgen_curve:P-256"])):
            k = os.path.join(d, name + ".pem")
            subprocess.run(["openssl", "genpkey", *alg, "-out", k], check=True, capture_output=True)
            der = subprocess.run(["openssl", "pkey", "-in", k, "-pubout", "-outform", "DER"], check=True,
                                 capture_output=True).stdout
            out[name] = (k, der)
        self._keys = out
        return out

    def sign(self, key, msg, d):
        m = os.path.join(d, "msg")
        with open(m, "wb") as f:
            f.write(msg)
        return subprocess.run(["openssl", "dgst", "-sha256", "-sign", key, m], check=True, capture_output=True).stdout

    def make_crx(self, d, path, version="8.12.51.2", publisher=True, flip_archive=False, bad_pub_sig=False):
        import hashlib, io, struct, zipfile
        ks = self.keys(d)
        dev_id = "".join("abcdefghijklmnop"[int(c, 16)] for c in hashlib.sha256(ks["dev"][1]).hexdigest()[:32])
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, "w") as z:
            z.writestr("manifest.json", '{"manifest_version": 3, "name": "t", "version": "%s"}' % version)
            z.writestr("background.js", "// test\n")
        archive = buf.getvalue()
        signed = self.pb(1, hashlib.sha256(ks["dev"][1]).digest()[:16])
        msg = b"CRX3 SignedData\x00" + struct.pack("<I", len(signed)) + signed + archive
        header = self.pb(2, self.pb(1, ks["dev"][1]) + self.pb(2, self.sign(ks["dev"][0], msg, d)))
        if publisher:
            sig = self.sign(ks["pub"][0], msg + (b"x" if bad_pub_sig else b""), d)
            header += self.pb(3, self.pb(1, ks["pub"][1]) + self.pb(2, sig))
        header += self.pb(10000, signed)
        if flip_archive:
            archive = archive[:-30] + bytes([archive[-30] ^ 1]) + archive[-29:]
        with open(path, "wb") as f:
            f.write(b"Cr24" + struct.pack("<II", 3, len(header)) + header + archive)
        return dev_id, hashlib.sha256(ks["pub"][1]).hexdigest()

    def verify(self, path, ident, pub_hex):
        return subprocess.run([sys.executable, self.VERIFY, path, ident], capture_output=True, text=True,
                              env=dict(os.environ, OMK_CRX_PUBLISHER_SHA256=pub_hex))

    def test_the_verifier_takes_a_good_crx_and_refuses_every_bad_one(self):
        with tempfile.TemporaryDirectory(prefix="omk-crx-test.") as d:
            good = os.path.join(d, "good.crx")
            ident, pub = self.make_crx(d, good)
            p = self.verify(good, ident, pub)
            self.assertEqual((p.returncode, p.stdout.strip()), (0, ident + " 8.12.51.2"), p.stderr)
            # the real Web Store publisher hash is pinned, so the test publisher is refused without the hook
            p = subprocess.run([sys.executable, self.VERIFY, good, ident], capture_output=True, text=True,
                               env={k: v for k, v in os.environ.items() if k != "OMK_CRX_PUBLISHER_SHA256"})
            self.assertEqual(p.returncode, 1)
            self.assertIn("no Chrome Web Store publisher proof", p.stderr)
            with open(self.VERIFY) as f:
                self.assertIn("61f7f2a6bfcf74cd0bc1fe2497cc9b04254c658f79f2145392867ea8366367cf", f.read())
            p = self.verify(good, self.ID, pub)
            self.assertEqual(p.returncode, 1)
            self.assertIn("not " + self.ID, p.stderr)
            for name, kw, why in (("flip", {"flip_archive": True}, "signature does not verify"),
                                  ("nopub", {"publisher": False}, "no Chrome Web Store publisher proof"),
                                  ("badpub", {"bad_pub_sig": True}, "ECDSA signature does not verify")):
                bad = os.path.join(d, name + ".crx")
                self.make_crx(d, bad, **kw)
                p = self.verify(bad, ident, pub)
                self.assertEqual(p.returncode, 1, name)
                self.assertIn(why, p.stderr, name)
            with open(os.path.join(d, "zip.crx"), "wb") as f:
                f.write(b"PK\x03\x04not a crx")
            self.assertIn("no Cr24 magic", self.verify(os.path.join(d, "zip.crx"), ident, pub).stderr)

    # --- brave-setup.sh step 7, in a scratch root, with a stand-in curl that serves a CRX ---
    def setup_env(self, root, serve=None):
        env, home, opt, log = BraveIntegration.fake(self, root)
        xr = os.path.join(root, "xr")
        os.makedirs(xr)
        bin_ = os.path.join(root, "bin")
        with open(os.path.join(bin_, "curl"), "w") as f:
            f.write('#!/bin/sh\necho "curl $*" >> "%s"\nout=\nwhile [ $# -gt 0 ]; do [ "$1" = -o ] && out=$2; shift; done\n'
                    '[ -n "%s" ] || exit 6\ncp "%s" "$out"\n' % (log, serve or "", serve or ""))
        os.chmod(os.path.join(bin_, "curl"), 0o755)
        env.update(OMK_BRAVE_EXT_ROOT=xr)
        return env, home, xr, log

    def paths(self, xr):
        return (os.path.join(xr, "usr", "share", "chromium", "extensions", self.ID + ".json"),
                os.path.join(xr, "usr", "local", "lib", "omarkable", "brave-extensions", self.ID + ".crx"))

    def curls(self, log):
        return [ln for ln in (BraveIntegration.read(self, log) or "").splitlines() if ln.startswith("curl ")]

    def served(self, root, **kw):
        """A CRX that claims 1Password's id is impossible to sign here, so the stand-in serves one signed with
        test keys and the run expects its own id: brave-setup.sh's EXT_ID is swapped in a copy of the script."""
        crx = os.path.join(root, "served.crx")
        ident, pub = self.make_crx(root, crx, **kw)
        return crx, ident, pub

    def run_step(self, env, ident=None, **extra):
        setup = BraveIntegration.SETUP
        if ident:
            src = open(setup).read().replace("EXT_ID=" + self.ID, "EXT_ID=" + ident)
            setup = os.path.join(env["HOME"], "..", "brave-setup.sh")
            with open(setup, "w") as f:
                f.write(src)
            shutil.copy(self.VERIFY, os.path.join(os.path.dirname(setup), "crx3-verify.py"))
        return subprocess.run(["bash", setup], env=dict(env, **extra), capture_output=True, text=True, timeout=120)

    def test_a_fresh_install_offers_brave_the_verified_crx(self):
        with tempfile.TemporaryDirectory(prefix="omk-brave-test.") as root:
            crx, ident, pub = self.served(root)
            env, home, xr, log = self.setup_env(root, serve=crx)
            p = self.run_step(env, ident, OMK_CRX_PUBLISHER_SHA256=pub)
            self.assertEqual(p.returncode, 0, p.stderr)
            js = os.path.join(xr, "usr", "share", "chromium", "extensions", ident + ".json")
            dst = os.path.join(xr, "usr", "local", "lib", "omarkable", "brave-extensions", ident + ".crx")
            import json
            self.assertEqual(json.load(open(js)), {"external_crx": "/usr/local/lib/omarkable/brave-extensions/%s.crx" % ident,
                                                   "external_version": "8.12.51.2"}, p.stderr)
            self.assertEqual(open(dst, "rb").read(), open(crx, "rb").read())
            self.assertEqual(oct(os.stat(dst).st_mode & 0o777), "0o644")
            self.assertEqual(oct(os.stat(js).st_mode & 0o777), "0o644")
            (url,) = [c for c in self.curls(log)]
            self.assertIn("https://clients2.google.com/service/update2/crx?response=redirect", url)
            self.assertIn("x=id%3D" + ident, url)
            self.assertFalse(os.path.exists(os.path.join(home, ".config", "BraveSoftware", "Brave-Browser", "Default", "Extensions")),
                             "the extension reaches the profile only through Brave's own install")
            # a second run keeps the file and downloads nothing
            p = self.run_step(env, ident, OMK_CRX_PUBLISHER_SHA256=pub)
            self.assertEqual((p.returncode, len(self.curls(log))), (0, 1), p.stderr)

    def test_a_run_stopped_mid_download_leaves_no_partial_file(self):
        """Review 2026-12-29: a killed install left the partial download (up to 18 MB) in
        /usr/local/lib/omarkable/brave-extensions until the next full run."""
        import signal
        import time
        with tempfile.TemporaryDirectory(prefix="omk-brave-test.") as root:
            env, home, xr, log = self.setup_env(root, serve=None)
            started = os.path.join(root, "curl-started")
            with open(os.path.join(root, "bin", "curl"), "w") as f:
                f.write('#!/bin/sh\nout=\nwhile [ $# -gt 0 ]; do [ "$1" = -o ] && out=$2; shift; done\n'
                        'printf partial > "$out"\n: > "%s"\nexec sleep 30\n' % started)
            p = subprocess.Popen(["bash", BraveIntegration.SETUP], env=env, stdout=subprocess.PIPE,
                                 stderr=subprocess.PIPE, start_new_session=True)
            try:
                end = time.monotonic() + 60
                while not os.path.exists(started) and p.poll() is None and time.monotonic() < end:
                    time.sleep(0.05)
                self.assertTrue(os.path.exists(started), "the download never started")
                os.killpg(p.pid, signal.SIGTERM)
                p.communicate(timeout=30)
            finally:
                if p.poll() is None:
                    os.killpg(p.pid, signal.SIGKILL)
                    p.wait()
            d = os.path.dirname(self.paths(xr)[1])
            self.assertEqual(sorted(os.listdir(d)) if os.path.isdir(d) else [], [])
            self.assertNotEqual(p.returncode, 0)

    def test_a_crx_that_fails_its_check_is_never_used(self):
        with tempfile.TemporaryDirectory(prefix="omk-brave-test.") as root:
            crx, ident, pub = self.served(root, flip_archive=True)
            env, home, xr, log = self.setup_env(root, serve=crx)
            p = self.run_step(env, ident, OMK_CRX_PUBLISHER_SHA256=pub)
            self.assertEqual(p.returncode, 0, p.stderr)
            self.assertIn("failed its check", p.stderr)
            js = os.path.join(xr, "usr", "share", "chromium", "extensions", ident + ".json")
            d = os.path.join(xr, "usr", "local", "lib", "omarkable", "brave-extensions")
            self.assertEqual(os.listdir(d), [])
            self.assertNotIn("external_crx", open(js).read())
            self.assertIn('"external_update_url": "https://clients2.google.com/service/update2/crx"', open(js).read())

    def test_configs_only_and_the_images_leave_out_download_nothing(self):
        import json
        for extra in ({"OMK_APP_CONFIGS_ONLY": "1"}, {"OMK_LEAVE_OUT": "claude-code %s.crx 1password" % self.ID}):
            with tempfile.TemporaryDirectory(prefix="omk-brave-test.") as root:
                env, home, xr, log = self.setup_env(root, serve=None)
                p = self.run_step(env, **extra)
                self.assertEqual(p.returncode, 0, p.stderr)
                js, crx = self.paths(xr)
                self.assertEqual(self.curls(log), [], extra)
                self.assertFalse(os.path.exists(crx), extra)
                self.assertEqual(json.load(open(js)), {"external_update_url": "https://clients2.google.com/service/update2/crx"})

    def test_an_update_puts_the_local_crx_in_place_of_the_url_and_never_removes_the_file(self):
        import json
        with tempfile.TemporaryDirectory(prefix="omk-brave-test.") as root:
            crx, ident, pub = self.served(root)
            env, home, xr, log = self.setup_env(root, serve=crx)
            js = os.path.join(xr, "usr", "share", "chromium", "extensions", ident + ".json")
            p = self.run_step(env, ident, OMK_APP_CONFIGS_ONLY="1")
            self.assertEqual(p.returncode, 0, p.stderr)
            self.assertIn("external_update_url", open(js).read())
            # Brave installed it from the URL meanwhile: the profile has it, and the file stays ours
            os.makedirs(os.path.join(home, ".config", "BraveSoftware", "Brave-Browser", "Default", "Extensions", ident, "1_0"))
            p = self.run_step(env, ident, OMK_CRX_PUBLISHER_SHA256=pub)
            self.assertEqual(p.returncode, 0, p.stderr)
            self.assertEqual(json.load(open(js))["external_version"], "8.12.51.2")
            # offline later: the file keeps naming the CRX
            env2 = dict(env, PATH=env["PATH"])
            os.remove(os.path.join(root, "served.crx"))
            p = self.run_step(env2, ident, OMK_CRX_PUBLISHER_SHA256=pub)
            self.assertEqual(p.returncode, 0, p.stderr)
            self.assertIn("external_crx", open(js).read())
            self.assertTrue(os.path.isfile(os.path.join(xr, "usr", "local", "lib", "omarkable", "brave-extensions", ident + ".crx")))

    def test_a_user_who_already_has_it_keeps_his_brave_as_it_is(self):
        with tempfile.TemporaryDirectory(prefix="omk-brave-test.") as root:
            crx, ident, pub = self.served(root)
            env, home, xr, log = self.setup_env(root, serve=crx)
            mine = os.path.join(home, ".config", "BraveSoftware", "Brave-Browser", "Profile 1", "Extensions", ident, "8.12.51.2_0")
            os.makedirs(mine)
            p = self.run_step(env, ident, OMK_CRX_PUBLISHER_SHA256=pub)
            self.assertEqual(p.returncode, 0, p.stderr)
            self.assertIn("already has it", p.stderr)
            self.assertEqual(self.curls(log), [])
            self.assertFalse(os.path.exists(os.path.join(xr, "usr", "share", "chromium")))
            self.assertEqual(os.listdir(os.path.dirname(mine)), ["8.12.51.2_0"])

    def test_the_test_mode_never_writes_system_paths(self):
        with tempfile.TemporaryDirectory(prefix="omk-brave-test.") as root:
            env, home, xr, log = self.setup_env(root)
            del env["OMK_BRAVE_EXT_ROOT"]
            p = self.run_step(env)
            self.assertEqual(p.returncode, 0, p.stderr)
            self.assertIn("test mode without OMK_BRAVE_EXT_ROOT: skipped", p.stderr)
            self.assertEqual(self.curls(log), [])

    def test_the_crx_is_proprietary_and_left_out_of_images(self):
        rows = [ln.split() for ln in open(os.path.join(REPO, "packages", "proprietary.txt")).read().splitlines()
                if ln.strip() and not ln.startswith("#")]
        self.assertIn(["file", self.ID + ".crx", "defaults", "LicenseRef-1Password-Proprietary"], [r[:4] for r in rows])
        s = open(BraveIntegration.SETUP).read()
        self.assertIn('[ "$n" = "$EXT_ID.crx" ] && leave=1', s)
        self.assertIn("EXT_ID=" + self.ID, s)
        # nothing of the extension is in the repo: no CRX, no pinned hash of it
        tracked = subprocess.run(["git", "-C", REPO, "ls-files"], capture_output=True, text=True).stdout.split()
        self.assertFalse([t for t in tracked if t.endswith(".crx") and "1password" in t.lower() or self.ID + ".crx" == os.path.basename(t)])


class OnePassword(unittest.TestCase):
    """The 1Password app and CLI are default apps (operator, 2026-12-26: "we are missing 1Password"):
    both from upstream Omarchy's own aarch64 repository, the app's 614 MiB on full mode's data partition,
    a tile in the app grid and a launcher entry that starts it through the CPU-renderer wrapper."""

    def test_app_and_cli_are_defaults_from_omarchys_repository(self):
        d = OmarchyChoices().names("omarchy-repo.txt", "default")
        self.assertIn("1password", d)
        self.assertIn("1password-cli", d)
        self.assertIn("gnome-keyring", OmarchyChoices().names("default.txt"))

    def test_full_mode_keeps_it_and_binds_it_from_the_data_partition(self):
        rows = [ln.split("#")[0].split() for ln in open(os.path.join(REPO, "full", "lib", "data-apps.txt"))]
        self.assertIn(["/opt/1Password", "1password"], rows)
        keep = [ln.split("#")[0].strip() for ln in open(os.path.join(REPO, "full", "keep.txt"))]
        self.assertIn("?1password", keep)
        slim = [ln.split("#")[0].strip().lstrip("?") for ln in open(os.path.join(REPO, "full", "slim-packages.txt"))]
        self.assertNotIn("1password", slim)

    def test_grid_tile(self):
        tree = ast.parse(open(os.path.join(ROOTFS, "lib", "omarkable_grid.py"), encoding="utf-8").read())
        tile = None
        for node in ast.walk(tree):
            if isinstance(node, ast.Tuple) and len(node.elts) == 5 and isinstance(node.elts[0], ast.Constant) \
                    and node.elts[0].value == "1password":
                tile = ast.literal_eval(node)
        self.assertEqual(tile, ("1password", ["1password.desktop"], "1Password", "password", None))

    def test_launcher_entry_runs_the_wrapper(self):
        """install.sh's step rewrites the package's entry: run that step on a fake package entry."""
        with open(os.path.join(REPO, "apps", "defaults", "install.sh"), encoding="utf-8") as f:
            s = f.read()
        m = re.search(r"sed -E '([^']+)' /usr/share/applications/1password.desktop", s)
        self.assertIsNotNone(m)
        pkg = ("[Desktop Entry]\nName=1Password\nExec=/opt/1Password/1password %U\nIcon=1password\n"
               "[Desktop Action new]\nExec=/opt/1Password/1password --quick-access\n")
        out = subprocess.run(["sed", "-E", m.group(1)], input=pkg, capture_output=True, text=True).stdout
        self.assertIn("Exec=/usr/local/bin/1password %U\n", out)
        self.assertIn("Exec=/usr/local/bin/1password --quick-access\n", out)
        self.assertNotIn("/opt/1Password/1password", out)
        self.assertIn("OPD=/usr/local/share/applications/1password.desktop", s)
        w = open(os.path.join(REPO, "apps", "defaults", "bin", "1password")).read()
        self.assertIn("--ozone-platform=wayland --disable-gpu", w)


class KeyBindingsScreen(unittest.TestCase):
    """The Super+K screen (omarkable-keybindings) shows every description whole: on the panel at Medium
    in landscape it cut them to 16 characters ("Focus another w", "Hide or show th") in three columns of
    which only two were filled, half the page left empty."""

    def load(self, style):
        import importlib.machinery
        import importlib.util
        st = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, st, True)
        with open(os.path.join(st, "session.conf"), "w") as f:
            f.write("OMK_CMD_STYLE=%s\n" % style)
        old = os.environ.get("OMK_STATE_DIR")
        os.environ["OMK_STATE_DIR"] = st
        try:
            path = os.path.join(ROOTFS, "bin", "omarkable-keybindings")
            loader = importlib.machinery.SourceFileLoader("omk_keybindings_%s" % style, path)
            mod = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
            loader.exec_module(mod)
        finally:
            if old is None:
                os.environ.pop("OMK_STATE_DIR", None)
            else:
                os.environ["OMK_STATE_DIR"] = old
        mod.STATE = st
        return mod

    @staticmethod
    def screen(mod, rows, cols, page=0):
        text = mod.draw(page, rows, cols)[0]
        grid = [[" "] * cols for _ in range(rows)]
        for r, c, t in re.findall(r"\x1b\[(\d+);(\d+)H(?:\x1b\[[0-9;]*m)*([^\x1b]*)", text):
            r, c = int(r) - 1, int(c) - 1
            for i, ch in enumerate(t):
                if 0 <= r < rows and 0 <= c + i < cols:
                    grid[r][c + i] = ch
        return ["".join(ln) for ln in grid], text

    def check_whole(self, style, rows, cols):
        mod = self.load(style)
        _, text = self.screen(mod, rows, cols)
        npages = len(mod.layout(mod.groups(), rows, cols, 4)[0])
        shown = "\n".join("\n".join(self.screen(mod, rows, cols, p)[0]) for p in range(npages))
        for g, items in mod.groups():
            for k, d in items:
                self.assertIn(d, shown, (style, rows, cols, k))
        return npages

    def test_landscape_medium_shows_every_description_on_one_page(self):
        # the panel at Medium in landscape: foot's 104 x 34 cells (2160 x 1620 at scale 1.75)
        for style in ("mac", "pc"):
            self.assertEqual(self.check_whole(style, 34, 104), 1, style)

    def test_narrow_screens_turn_pages_instead_of_cutting(self):
        # portrait at Medium (77 x 46) and landscape at Large (90 x 30)
        for rows, cols in ((46, 77), (30, 90)):
            self.check_whole("pc", rows, cols)



class ReopenAfterRestart(unittest.TestCase):
    """A session restart (a deploy, an update) brings KOReader back on the book it had open, not its
    library (rootfs/bin/omarkable-reopen, run by device/omk-apply.sh around the restart)."""
    REOPEN = os.path.join(REPO, "rootfs", "bin", "omarkable-reopen")

    def setUp(self):
        self.d = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.d, True)
        d = self.d
        self.ko = os.path.join(d, "cfg", "koreader")
        self.books = os.path.join(d, "Books")
        self.run_dir = os.path.join(d, "run")
        for x in (self.ko, self.books, self.run_dir, os.path.join(d, "bin"), os.path.join(d, "proc", "77", "fd")):
            os.makedirs(x)
        self.reading = os.path.join(self.books, "Moby Dick; or, the \"Whale\".epub")
        self.older = os.path.join(self.books, "Older.pdf")
        for b in (self.reading, self.older):
            open(b, "w").write("book")
        # KOReader holds its fonts, its caches and the book open
        os.symlink(os.path.join(d, "NotoSans.ttf"), os.path.join(d, "proc", "77", "fd", "3"))
        os.symlink(os.path.join(self.ko, "settings", "bookinfo_cache.sqlite3"), os.path.join(d, "proc", "77", "fd", "4"))
        os.symlink(self.reading, os.path.join(d, "proc", "77", "fd", "9"))
        self.write_bin("swaymsg", 'echo "$*" >> "%s/sway"\nif [ "$2" = get_tree ]; then cat "%s/tree"; fi\nexit 0'
                       % (d, d))
        self.write_bin("koreader", 'for a in "$@"; do echo "$a"; done > "%s/koreader"' % d)

    def write_bin(self, name, body):
        f = os.path.join(self.d, "bin", name)
        open(f, "w").write("#!/bin/bash\n" + body + "\n")
        os.chmod(f, 0o755)

    def tree(self, title="Moby Dick", pid=77):
        t = {"type": "root", "nodes": [{"type": "output", "nodes": [
            {"type": "workspace", "name": "3", "nodes": [
                {"type": "con", "app_id": "rocks.koreader.KOReader", "pid": pid, "name": title, "nodes": []}]},
            {"type": "workspace", "name": "1", "nodes": [
                {"type": "con", "app_id": "foot", "pid": 12, "name": "foot", "focused": True, "nodes": []}]}]}]}
        open(os.path.join(self.d, "tree"), "w").write(__import__("json").dumps(t))

    def reopen(self, *args, stdin=None):
        env = dict(os.environ, PATH=os.path.join(self.d, "bin") + os.pathsep + "/usr/bin:/bin",
                   XDG_CONFIG_HOME=os.path.join(self.d, "cfg"), XDG_RUNTIME_DIR=self.run_dir,
                   OMK_PROC=os.path.join(self.d, "proc"), OMK_SHARE=os.path.join(REPO, "rootfs"))
        return subprocess.run([sys.executable, self.REOPEN] + list(args), env=env, input=stdin,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, timeout=30)

    def history(self, entries):
        body = "".join('    [%d] = {\n        ["file"] = "%s",\n        ["time"] = %d,\n    },\n'
                       % (i + 1, f.replace("\\", "\\\\").replace('"', '\\"'), t) for i, (f, t) in enumerate(entries))
        open(os.path.join(self.ko, "history.lua"), "w").write("return {\n" + body + "}\n")

    def round_trip(self):
        """save, then restore, then what sway's exec would run: KOReader's arguments."""
        saved = self.reopen("save")
        self.assertEqual(saved.returncode, 0, saved.stderr)
        r = self.reopen("restore", stdin=saved.stdout)
        self.assertEqual(r.returncode, 0, r.stderr)
        cmds = open(os.path.join(self.d, "sway")).read().splitlines()
        exe = [c.split("; ", 1)[1] for c in cmds if c.startswith('workspace "3" ; ')]
        self.assertEqual(len(exe), 1, cmds)
        self.assertEqual(cmds[-1], 'workspace "1"')            # focus back where it was
        words = exe[0].split()
        self.assertEqual(words[0], "exec")
        if words[1:] == ["koreader"]:                          # its library: no book to hand over
            subprocess.run(["bash", "-c", "koreader"], env=dict(os.environ, PATH=os.path.join(self.d, "bin") + ":/usr/bin:/bin"))
        else:
            self.assertEqual(words[1:3], [self.REOPEN, "open"])
            self.assertNotIn(self.books, exe[0])               # the path never enters a sway command
            self.reopen(*words[2:])
            self.assertFalse(os.path.exists(words[3]))          # its hand-over file is gone
        return open(os.path.join(self.d, "koreader")).read().splitlines()

    def test_the_book_it_holds_open_comes_back(self):
        self.tree()
        self.history([(self.older, 2000), (self.reading, 1000)])  # the history does not decide here
        self.assertEqual(self.round_trip(), [self.reading])

    def test_history_when_no_book_file_is_held_open(self):
        self.tree(pid=78)                                           # no fd list: the newest history entry
        self.history([(self.reading, 1000), (self.older, 3000)])
        self.assertEqual(self.round_trip(), [self.older])
        os.unlink(os.path.join(self.ko, "history.lua"))             # no history: KOReader's lastfile
        open(os.path.join(self.ko, "settings.reader.lua"), "w").write(
            'return {\n    ["lastfile"] = "%s",\n}\n' % self.reading.replace('"', '\\"'))
        os.unlink(os.path.join(self.d, "sway"))
        self.assertEqual(self.round_trip(), [self.reading])

    def test_library_stays_library(self):
        self.tree(title="KOReader", pid=78)                         # never opened a book this run
        self.history([(self.reading, 1000)])
        self.assertEqual(self.round_trip(), [])

    def test_nothing_to_reopen_without_koreader(self):
        open(os.path.join(self.d, "tree"), "w").write('{"type": "root", "nodes": []}')
        saved = self.reopen("save")
        r = self.reopen("restore", stdin=saved.stdout)
        self.assertEqual(r.returncode, 0)
        self.assertNotIn("exec", open(os.path.join(self.d, "sway")).read())

    def test_koreader_files_only_read(self):
        self.tree(pid=78)
        self.history([(self.reading, 1000)])
        before = {f: open(os.path.join(self.ko, f), "rb").read() for f in os.listdir(self.ko)}
        self.round_trip()
        self.assertEqual({f: open(os.path.join(self.ko, f), "rb").read() for f in os.listdir(self.ko)}, before)

    def test_apply_saves_before_and_restores_after_the_session_restart(self):
        src = open(os.path.join(REPO, "device", "omk-apply.sh")).read()
        branch = src.split("do_restart() {", 1)[1].split("    reload)", 1)[0]
        save, restart, restore = (branch.find('omarkable-reopen" save'), branch.find("systemctl restart omarkable-session"),
                                  branch.find('omarkable-reopen" restore'))
        self.assertTrue(0 <= save < restart < restore, branch)


if __name__ == "__main__":
    r = unittest.main(exit=False, verbosity=1).result
    print("OK" if r.wasSuccessful() else "FAILED")
    sys.exit(0 if r.wasSuccessful() else 1)

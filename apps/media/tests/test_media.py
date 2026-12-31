#!/usr/bin/env python3
"""Pictures and music (apps/media), off the tablet:

- the package lists: omaview and cliamp from [omarchy] as defaults, both in upstream's
  omarchy-base.packages at the pin; kimageformats and libheif (omaview's HEIC plugin) and chafa from
  Arch Linux ARM;
- upstream's own mimeapps.list at the pin opens pictures, HEIC included, and videos in omaview, so
  pictures need nothing of ours; apps/media/install.sh into a scratch folder: a dry run writes nothing;
  cliamp's entry is the package's own with upstream's launcher and the files (%F); the list sends exactly
  upstream's audio types to cliamp and no picture or video type; a rerun changes nothing; nothing at all
  without cliamp;
- cliamp's e-ink config carries every setting of upstream's config/cliamp/config.toml at the pin, with no
  visualizer and the slow screen; sway binds upstream's Music TUI key to cliamp through upstream's
  launcher; omaview floats as upstream's window rule has it; the app grid's Music tile and glyphs.
Each check was seen red before apps/media existed.
"""
import io
import contextlib
import os
import re
import shutil
import subprocess
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
APP = os.path.dirname(HERE)
REPO = os.path.dirname(os.path.dirname(APP))
INSTALL = os.path.join(APP, "install.sh")


def upstream_dir():
    for base in (REPO, os.path.join(os.path.dirname(REPO), "repo")):
        d = os.path.join(base, "upstream", "omarchy")
        if os.path.isfile(os.path.join(d, "install", "omarchy-base.packages")):
            return d
    try:
        common = subprocess.run(["git", "-C", REPO, "rev-parse", "--path-format=absolute", "--git-common-dir"],
                                capture_output=True, text=True, timeout=10).stdout.strip()
    except OSError:
        return None
    d = os.path.join(os.path.dirname(common), "upstream", "omarchy")
    return d if os.path.isfile(os.path.join(d, "install", "omarchy-base.packages")) else None


def read(rel):
    with open(os.path.join(REPO, rel), encoding="utf-8") as f:
        return f.read()


def names(rel):
    return [ln.split("#", 1)[0].split() for ln in read(rel).splitlines() if ln.split("#", 1)[0].strip()]


# The cliamp package's entry (cliamp 3.1.0, its repository's cliamp.desktop).
CLIAMP_DESKTOP = """[Desktop Entry]
Name=cliamp
GenericName=Music Player
Comment=A retro terminal music player inspired by Winamp 2.x
Exec=cliamp
Icon=cliamp
Terminal=true
Type=Application
Categories=Audio;Music;Player;AudioVideo;ConsoleOnly;
Keywords=music;audio;player;terminal;tui;winamp;radio;podcast;
StartupNotify=false
"""


class Packages(unittest.TestCase):
    def test_lists(self):
        default = [r[0] for r in names("apps/defaults/default.txt")]
        for n in ("kimageformats", "libheif", "chafa"):
            self.assertIn(n, default)
        repo = {r[0]: r[1] for r in names("apps/defaults/omarchy-repo.txt")}
        self.assertEqual(repo.get("omaview"), "default")
        self.assertEqual(repo.get("cliamp"), "default")
        optional = [r[0] for r in names("packages/optional.txt")]
        self.assertNotIn("chafa", optional)  # moved to the default set, listed once

    def test_upstreams_choices(self):
        up = upstream_dir()
        if up is None:
            self.skipTest("upstream submodule missing")
        with open(os.path.join(up, "install", "omarchy-base.packages")) as f:
            base = [ln.strip() for ln in f]
        self.assertIn("omaview", base)
        self.assertIn("cliamp", base)
        with open(os.path.join(up, "default", "applications", "mimeapps.list")) as f:
            mime = f.read()
        for t in ("image/heic", "image/heif", "image/jpeg", "image/png", "video/mp4"):
            self.assertIn("%s=omaview.desktop" % t, mime)
        self.assertRegex(mime, r"(?m)^audio/mpeg=omaview\.desktop$")  # what apps/media changes


class Installer(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="omk-media-")
        self.apps = os.path.join(self.tmp, "local")
        self.pkg = os.path.join(self.tmp, "share")
        os.makedirs(self.pkg)
        up = upstream_dir()
        src = os.path.join(up, "default", "applications", "mimeapps.list") if up else None
        if src and os.path.isfile(src):
            shutil.copy(src, os.path.join(self.pkg, "mimeapps.list"))
        with open(os.path.join(self.pkg, "cliamp.desktop"), "w") as f:
            f.write(CLIAMP_DESKTOP)

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def run_install(self, **env):
        e = dict(os.environ, OMK_APPS_DIR=self.apps, OMK_PKG_APPS_DIR=self.pkg,
                 OMARCHY_PATH=os.path.join(self.tmp, "nope"), **env)
        return subprocess.run(["bash", INSTALL], env=e, capture_output=True, text=True, timeout=30)

    def test_dry_run_writes_nothing(self):
        r = self.run_install(OMK_DRY_RUN="1")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertFalse(os.path.exists(self.apps))
        self.assertIn("dry run: would write", r.stderr)

    def test_entry_and_list(self):
        r = self.run_install()
        self.assertEqual(r.returncode, 0, r.stderr)
        with open(os.path.join(self.apps, "cliamp.desktop")) as f:
            entry = f.read()
        lines = entry.splitlines()
        self.assertIn("Exec=omarchy-launch-tui cliamp %F", lines)
        self.assertIn("Terminal=false", lines)
        self.assertIn("TryExec=cliamp", lines)
        for keep in ("Name=cliamp", "Icon=cliamp", "Type=Application", "GenericName=Music Player"):
            self.assertIn(keep, lines)
        self.assertEqual([ln for ln in lines if ln.startswith("Exec=")], ["Exec=omarchy-launch-tui cliamp %F"])
        with open(os.path.join(self.pkg, "mimeapps.list")) as f:
            up_audio = re.findall(r"(?m)^(audio/[^=]+)=", f.read())
        self.assertGreaterEqual(len(up_audio), 8)
        # The launcher's entry opens cliamp without playing; songs go to a hidden entry that plays them at once
        # (--auto-play: cliamp only queues a file it is given; auto_play in its config would also make a
        # launcher start play its welcome track from the internet, seen on the tablet).
        self.assertFalse([ln for ln in lines if ln.startswith("MimeType=")])
        with open(os.path.join(self.apps, "omarkable-cliamp-play.desktop")) as f:
            play = f.read().splitlines()
        self.assertEqual([ln for ln in play if ln.startswith("Exec=")], ["Exec=omarchy-launch-tui cliamp --auto-play %F"])
        for want in ("[Desktop Entry]", "Type=Application", "Name=cliamp", "NoDisplay=true", "Terminal=false",
                     "TryExec=cliamp", "Icon=cliamp"):
            self.assertIn(want, play)
        mime = [ln for ln in play if ln.startswith("MimeType=")][0][len("MimeType="):].rstrip(";").split(";")
        self.assertEqual(mime, up_audio)
        with open(os.path.join(self.apps, "mimeapps.list")) as f:
            lst = f.read()
        self.assertIn("[Default Applications]", lst)
        pairs = re.findall(r"(?m)^([a-z]+/[^=]+)=(.+)$", lst)
        self.assertEqual(pairs, [(t, "omarkable-cliamp-play.desktop") for t in up_audio])
        self.assertFalse([t for t, _ in pairs if not t.startswith("audio/")])  # pictures and videos: upstream's

    def test_rerun_changes_nothing(self):
        self.assertEqual(self.run_install().returncode, 0)
        before = {n: os.stat(os.path.join(self.apps, n)).st_mtime_ns for n in os.listdir(self.apps)}
        r = self.run_install()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertNotIn("wrote", r.stderr)
        self.assertEqual(before, {n: os.stat(os.path.join(self.apps, n)).st_mtime_ns for n in os.listdir(self.apps)})

    def test_fallback_types_without_upstreams_list(self):
        os.remove(os.path.join(self.pkg, "mimeapps.list"))
        self.assertEqual(self.run_install().returncode, 0)
        with open(os.path.join(self.apps, "mimeapps.list")) as f:
            self.assertIn("audio/flac=omarkable-cliamp-play.desktop", f.read())

    def test_without_cliamp_nothing(self):
        os.remove(os.path.join(self.pkg, "cliamp.desktop"))
        r = self.run_install()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertFalse(os.path.exists(self.apps))


class Session(unittest.TestCase):
    def test_cliamp_config_is_upstreams_plus_eink(self):
        ours = read("rootfs/config/user/cliamp/config.toml")
        settings = lambda s: [ln.strip() for ln in s.splitlines() if ln.strip() and not ln.strip().startswith("#")]
        self.assertIn('visualizer = "None"', settings(ours))
        self.assertIn("low_power = true", settings(ours))
        # not auto_play: a launcher start would play cliamp's welcome track; songs play through --auto-play
        self.assertFalse([ln for ln in settings(ours) if ln.startswith("auto_play")])
        # a copy still as upstream ships it (an Omarchy migration makes one) counts as unchanged
        prof = read("rootfs/bin/omarkable-shell-profile")
        self.assertIn('up=$OP/config/$rel', prof)
        self.assertIn('managed "$f" "$HOME/.config/$rel" "$up"', prof)
        self.assertFalse([s for s in settings(ours) if s.startswith("theme")])  # the terminal's colors
        up = upstream_dir()
        if up is None:
            self.skipTest("upstream submodule missing")
        with open(os.path.join(up, "config", "cliamp", "config.toml")) as f:
            for s in settings(f.read()):
                self.assertIn(s, settings(ours))

    def test_music_key_and_window_rules(self):
        sway = read("rootfs/config/sway/config")
        self.assertIn("bindsym $mod+Shift+Alt+m exec omarchy-launch-or-focus-tui cliamp", sway)
        self.assertIn('for_window [app_id="^omaview$"] floating enable', sway)
        up = upstream_dir()
        if up is None:
            self.skipTest("upstream submodule missing")
        with open(os.path.join(up, "default", "hypr", "bindings", "applications.lua")) as f:
            self.assertIn('o.bind("SUPER + SHIFT + ALT + M", "Music TUI", { tui = "cliamp", focus = true })', f.read())
        with open(os.path.join(up, "default", "hypr", "apps", "system.lua")) as f:
            self.assertIn('o.window("omaview", { float = true })', f.read())

    def test_grid_tile_and_glyphs(self):
        grid = read("rootfs/lib/omarkable_grid.py")
        self.assertIn('("music", ["cliamp.desktop"], "Music", "music", None)', grid)
        for word, glyph in (("omaview", "image"), ("cliamp", "music")):
            self.assertIn('("%s", "%s")' % (word, glyph), grid)
        for key in ("image", "music"):
            self.assertRegex(grid, r'"%s": g\(0x[0-9A-F]+\)' % key)


SHIM = os.path.join(REPO, "rootfs", "shims", "omaview")


class ChooserFirst(unittest.TestCase):
    """rootfs/shims/omaview: Media Viewer started with no file (the app grid's tile, `omaview open` with
    an empty %F) shows the file chooser first and then the player with what was picked, never omaview's
    empty black window (the owner saw a small black square, then the chooser behind it, 2026-12-29)."""

    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.log = os.path.join(self.tmp, "log")
        self.real = os.path.join(self.tmp, "omaview-real")
        with open(self.real, "w") as f:
            f.write('#!/bin/sh\necho "real $*" >> "%s"\n' % self.log)
        self.picker = os.path.join(self.tmp, "picker")
        with open(self.picker, "w") as f:
            f.write('#!/bin/sh\necho pick >> "%s"\nprintf "%%s" "$FAKE_PICKED"\nexit "${FAKE_CODE:-0}"\n' % self.log)
        os.chmod(self.real, 0o755)
        os.chmod(self.picker, 0o755)

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def run_shim(self, *args, picked="", code=0):
        env = dict(os.environ, OMK_OMAVIEW_REAL=self.real, OMK_OMAVIEW_PICKER=self.picker,
                   FAKE_PICKED=picked, FAKE_CODE=str(code), HOME=self.tmp)
        r = subprocess.run([SHIM, *args], env=env, capture_output=True, text=True, timeout=30)
        log = open(self.log).read().splitlines() if os.path.exists(self.log) else []
        return r, log

    def test_shim_is_executable(self):
        self.assertTrue(os.access(SHIM, os.X_OK), SHIM)

    def test_no_file_opens_the_chooser_then_the_player(self):
        for args in ((), ("open",)):
            if os.path.exists(self.log):
                os.unlink(self.log)
            r, log = self.run_shim(*args, picked="/tmp/a b.jpg\n/tmp/c.mp4\n")
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertEqual(log, ["pick", "real open /tmp/a b.jpg /tmp/c.mp4"], args)

    def test_cancel_opens_nothing(self):
        r, log = self.run_shim("open", code=1)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(log, ["pick"])

    def test_a_chooser_that_fails_falls_back_to_omaview(self):
        r, log = self.run_shim("open", code=2)
        self.assertEqual(log, ["pick", "real open"])

    def test_files_go_straight_to_omaview(self):
        for args in (("open", "/tmp/x.png"), ("/tmp/x.png",), ("--help",)):
            if os.path.exists(self.log):
                os.unlink(self.log)
            r, log = self.run_shim(*args)
            self.assertEqual(log, ["real " + " ".join(args)], args)

    def test_portal_request_as_omaviews_own(self):
        """The chooser asks what omaview's own Ctrl+O asks (src/portalfilepicker.cpp at 0.1.2): several
        files, an Open button, pictures, videos and music first, All files second, starting in Pictures,
        else Videos, else home."""
        from importlib.machinery import SourceFileLoader
        mod = SourceFileLoader("omaview_shim", SHIM).load_module()
        home = self.tmp
        o = mod.portal_options(home)
        self.assertTrue(o["multiple"])
        self.assertTrue(o["modal"])
        self.assertEqual(o["accept_label"], "Open")
        self.assertEqual(o["current_folder"], home)
        os.makedirs(os.path.join(home, "Videos"))
        self.assertEqual(mod.portal_options(home)["current_folder"], os.path.join(home, "Videos"))
        os.makedirs(os.path.join(home, "Pictures"))
        self.assertEqual(mod.portal_options(home)["current_folder"], os.path.join(home, "Pictures"))
        first, everything = o["filters"]
        self.assertEqual([r for _, r in first[1]], ["image/*", "video/*", "audio/*"])
        self.assertTrue(all(kind == 1 for kind, _ in first[1]))   # 1: a MIME type
        self.assertEqual(everything, ("All files", [(0, "*")]))
        self.assertEqual(o["current_filter"], first)

    def test_a_uri_that_is_not_a_local_file_is_skipped_not_a_failure(self):
        """Review 2026-12-29: one picked URI that is not a file:// path made the whole pick fail (the
        empty player came up instead of the other files picked)."""
        from importlib.machinery import SourceFileLoader
        mod = SourceFileLoader("omaview_shim2", SHIM).load_module()
        err = io.StringIO()
        with contextlib.redirect_stderr(err):
            got = mod.paths_from_uris(["file:///home/omk/Pictures/a%20b.png", "https://example.org/c.png",
                                       "file://localhost/home/omk/Videos/d.mp4", "smb://nas/e.jpg"])
        self.assertEqual(got, ["/home/omk/Pictures/a b.png", "/home/omk/Videos/d.mp4"])
        self.assertIn("not a local file, skipped: https://example.org/c.png", err.getvalue())
        self.assertEqual(mod.paths_from_uris([]), [])

    def test_the_portal_call_has_its_own_time_limit(self):
        from importlib.machinery import SourceFileLoader
        mod = SourceFileLoader("omaview_shim3", SHIM).load_module()
        self.assertTrue(0 < mod.CALL_TIMEOUT_MSEC <= 120000)
        with open(SHIM, encoding="utf-8") as f:
            src = f.read()
        self.assertIn("Gio.DBusCallFlags.NONE, CALL_TIMEOUT_MSEC, None)", src)
        self.assertNotIn("filename_from_uri", src)


if __name__ == "__main__":
    unittest.main()

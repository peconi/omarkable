#!/usr/bin/python3
"""test-themes.py: off-device checks of the e-ink themes (rootfs/bin/omarkable-theme, rootfs/themes).

  python3 device/tests/test-themes.py      -> "OK"

Palettes are derived from upstream's colors.toml at the pinned submodule (upstream/omarchy):
- paper variant: white page, black text and accent, every terminal text color dark enough to stay a
  solid stroke in the panel's fast black-and-white mode (contrast on white at least 9:1);
- color variant: the same page and text, an accent the bridge sees as color (channel spread above
  24) with at least 3:1 on white, terminal colors at least 4.5:1, omarkable's accent the brand green;
- the shell sections: no translucent fills, the menu's current row underlined (black on paper, the
  accent in color);
- the Omarchy menu extension lists exactly the themes (omarkable-theme menu-rows);
- upstream's theme templates (default/themed/*.tpl, rendered by omarchy-theme-set for btop, Neovim, gum,
  Claude Code, the browser, GTK, Qt, ...): every value they read resolves through upstream's own
  omarchy-theme-color (needs a bash 4 or newer), the mode is light, page fills flat white or black,
  text colors readable on white (docs/app-integration.md);
- sway's window borders: a thin line between tiled windows, none at the edges or around a lone
  window, the focused one black, the others still visible on white, no theme overriding them;
- the brand art: the matrix filters split the branding's black, white and brand green into ink and
  accent coverage, and (with rsvg-convert) a recolored wallpaper renders;
- the backgrounds: the upstream themes take Omarchy's own stills from the installed
  omarchy-themes-backgrounds package (a fake pacman database: upstream's name order, intros left
  out, every file checked against the package's sha256 whether it comes from disk, pacman's cache or
  upstream's repository at the installed version's tag), credited "from Omarchy" with the package's
  license; no downloaded art is left, no picture is kept in the repository, made files that no theme
  lists are pruned, the brand wallpapers exist in every variant and orientation, the paper and color
  filters are valid SVG, and (with rsvg-convert and Pillow) a background renders at the panel's size
  in both variants and orientations, paper dithered to the panel's four grays (with ffmpeg), cached,
  and cycles in order.
"""
import importlib.machinery
import json
import importlib.util
import os
import re
import shutil
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
UP = os.path.join(REPO, "upstream", "omarchy")
if not os.path.isfile(os.path.join(UP, "themes", "kanagawa", "colors.toml")):
    # A worktree without the submodule: the main checkout's copy.
    import subprocess
    common = subprocess.run(["git", "-C", REPO, "rev-parse", "--path-format=absolute", "--git-common-dir"],
                            capture_output=True, text=True).stdout.strip()
    UP = os.path.join(os.path.dirname(common), "upstream", "omarchy")
os.environ["OMARCHY_PATH"] = UP
os.environ["OMK_THEMES_SRC"] = os.path.join(REPO, "rootfs", "themes")
os.environ["OMK_BRANDING_DIR"] = os.path.join(REPO, "branding", "dist")
os.environ["OMK_STATE_CONF"] = "/nonexistent"
sys.dont_write_bytecode = True
loader = importlib.machinery.SourceFileLoader("omktheme", os.path.join(REPO, "rootfs", "bin", "omarkable-theme"))
spec = importlib.util.spec_from_loader("omktheme", loader)
assert spec is not None
T = importlib.util.module_from_spec(spec)
loader.exec_module(T)
T.QUIET = True

TEXT_KEYS = [p + k for k in T.ANSI for p in ("", "bright_")]


class Palettes(unittest.TestCase):
    def setUp(self):
        if not os.path.isfile(os.path.join(UP, "themes", "kanagawa", "colors.toml")):
            self.skipTest("upstream submodule not initialised")
        self.defs = T.definitions()

    def test_every_theme_has_a_source(self):
        self.assertGreaterEqual(len(self.defs), 8)
        for d in self.defs:
            self.assertIsNotNone(T.source_colors(d), d["id"])
        self.assertEqual(self.defs[0]["id"], "omarkable")

    def test_paper_is_grayscale_safe(self):
        for d in self.defs:
            p = T.palette(d, "paper")
            self.assertEqual((p["background"], p["foreground"], p["accent"]), ("#ffffff", "#000000", "#000000"), d["id"])
            self.assertEqual((p["selection_background"], p["selection_foreground"]), ("#000000", "#ffffff"))
            for k in TEXT_KEYS:
                self.assertGreaterEqual(T.contrast(p[k], "#ffffff"), 9.0, "%s paper %s %s" % (d["id"], k, p[k]))
            self.assertGreaterEqual(T.contrast(p["muted"], "#ffffff"), 6.0)
            for c in T.ansi16(p)[1:15]:
                self.assertGreaterEqual(T.contrast(c, "#ffffff"), 6.0, "%s paper terminal %s" % (d["id"], c))

    def test_color_reads_and_is_color(self):
        for d in self.defs:
            p = T.palette(d, "color")
            self.assertEqual((p["background"], p["foreground"]), ("#ffffff", "#000000"), d["id"])
            self.assertGreater(T.spread(p["accent"]), 24, "%s accent %s is gray to the bridge" % (d["id"], p["accent"]))
            self.assertGreaterEqual(T.contrast(p["accent"], "#ffffff"), 3.0, d["id"])
            for k in TEXT_KEYS:
                self.assertGreaterEqual(T.contrast(p[k], "#ffffff"), 4.5, "%s color %s %s" % (d["id"], k, p[k]))
        self.assertEqual(T.palette(T.find_def("omarkable"), "color")["accent"], "#678549")

    def test_colors_toml_is_valid(self):
        for d in self.defs:
            for v in ("paper", "color"):
                text = T.colors_toml(d, v, T.palette(d, v))
                path = os.path.join(tempfile.mkdtemp(), "colors.toml")
                with open(path, "w") as f:
                    f.write(text)
                parsed = T.read_toml(path)
                shutil.rmtree(os.path.dirname(path))
                self.assertEqual(parsed["mode"], "light")
                for k in ("accent", "background", "foreground", "red", "bright_cyan"):
                    self.assertRegex(parsed[k], r"^#[0-9a-f]{6}$")

    def test_shell_sections(self):
        d = T.find_def("kanagawa")
        for v in ("paper", "color"):
            p = T.palette(d, v)
            s = T.shell_sections(p, v)
            mark = "#000000" if v == "paper" else p["accent"]
            self.assertIn('selected-border = "%s"' % mark, s["menu"])
            self.assertIn('selected-border-width = "0 0 4 0"', s["menu"])
            self.assertIn("selected-background-alpha = 0", s["menu"])
            self.assertIn("scrim-alpha = 0", s["menu"])
            self.assertNotIn("size-horizontal", s["bar"])   # the bar's size is the tablet profile's
            for body in s.values():
                for m in re.finditer(r"^(?!selection)[a-z-]*fill-alpha = ([0-9.]+)", body, re.M):
                    self.assertEqual(float(m.group(1)), 0.0, m.group(0))
            self.assertIn("selection-fill-alpha = 1.0", s["controls"])   # selected text: solid, not a tint


class Menu(unittest.TestCase):
    def test_extension_rows_match_definitions(self):
        with open(os.path.join(REPO, "rootfs", "config", "omarchy", "extensions", "omarchy-menu.jsonc"), encoding="utf-8") as f:
            ext = f.read()
        rows = [ln for ln in ext.splitlines() if ln.startswith('  "appearance.theme.omk-')]
        self.assertEqual(rows, T.menu_rows().splitlines(), "run `omarkable-theme menu-rows` into the extension")

    def test_background_next_in_the_menu_and_on_super_ctrl_w(self):
        """Style > Background and Super+Ctrl+W (upstream's background switcher key) step to the theme's
        next wallpaper, not upstream's image picker (which draws through Hyprland's background renderer)."""
        with open(os.path.join(REPO, "rootfs", "config", "omarchy", "extensions", "omarchy-menu.jsonc"), encoding="utf-8") as f:
            row = [ln for ln in f.read().splitlines() if ln.startswith('  "appearance.background":')]
        self.assertEqual(len(row), 1)
        e = json.loads(row[0].split(":", 1)[1].strip().rstrip(","))
        self.assertEqual((e.get("label"), e.get("action")), ("Background", "omarkable-theme background next"))
        self.assertNotIn("when", e)
        with open(os.path.join(REPO, "rootfs", "config", "sway", "config"), encoding="utf-8") as f:
            binds = [ln.split() for ln in f if ln.startswith("bindsym ")]
        self.assertIn(["bindsym", "$mod+Ctrl+w", "exec", "omarkable-theme", "background", "next"], binds)
        self.assertEqual(sum(1 for b in binds if b[1].lower() == "$mod+ctrl+w"), 1)
        with open(os.path.join(REPO, "rootfs", "bin", "omarkable-theme"), encoding="utf-8") as f:
            self.assertIn("background next", f.read())


class Art(unittest.TestCase):
    def test_matrix_filters_split_ink_and_accent(self):
        f = T.matrix_filters("#4c68a0")
        ink, acc = re.findall(r'values="([^"]+)"', f)
        ink = [float(x) for x in ink.split()]
        acc = [float(x) for x in acc.split()]

        def alpha(row, rgb):
            r, g, b = rgb
            return row[15] * r + row[16] * g + row[17] * b + row[19]
        for rgb, want_ink, want_acc in (((0, 0, 0), 1, 0), ((1, 1, 1), 0, 0), (T.hex_rgb(T.BRAND_ACCENT), 0, 1)):
            self.assertAlmostEqual(alpha(ink, rgb), want_ink, places=2)
            self.assertAlmostEqual(alpha(acc, rgb), want_acc, places=2)
        self.assertAlmostEqual(acc[4], T.hex_rgb("#4c68a0")[0], places=3)

    @unittest.skipUnless(shutil.which("rsvg-convert"), "rsvg-convert not installed")
    def test_brand_art_renders(self):
        home = tempfile.mkdtemp()
        try:
            T.USER_THEMES = os.path.join(home, "themes")
            d = T.find_def("kanagawa")
            out = T.draw_art(d, "color", "wallpaper-landscape")
            self.assertTrue(out and out.startswith(home), out)
            with open(out, "rb") as f:
                head = f.read(24)
            self.assertEqual(head[:8], b"\x89PNG\r\n\x1a\n")
            self.assertEqual((int.from_bytes(head[16:20], "big"), int.from_bytes(head[20:24], "big")), T.LAND)
            # The cached file comes back without drawing again.
            self.assertEqual(T.draw_art(d, "color", "wallpaper-landscape"), out)
            # omarkable's own theme draws nothing: the branding's files.
            self.assertTrue(T.draw_art(T.find_def("omarkable"), "paper", "wallpaper-landscape").endswith("wallpaper-2160x1620.png"))
        finally:
            shutil.rmtree(home)


class BrandRoles(unittest.TestCase):
    """brand_role and brand_style give what running omarkable-brand gives (`file ROLE` with
    OMK_BRAND_PLAIN=1, `style`), without starting it: every session start's `install` asked it five
    times, about 0.2 s of Python start each on the tablet while the lock screen comes up."""
    BRAND = os.path.join(REPO, "rootfs", "bin", "omarkable-brand")

    def ask(self, conf, *args, plain=False):
        import subprocess
        env = dict(os.environ, OMK_STATE_CONF=conf, OMK_BRANDING_DIR=T.BRAND)
        env.pop("OMK_BRAND_PLAIN", None)
        if plain:
            env["OMK_BRAND_PLAIN"] = "1"
        return subprocess.run([sys.executable, self.BRAND] + list(args), capture_output=True, text=True, env=env)

    def test_same_answers_and_no_process(self):
        from unittest import mock
        with open(os.path.join(T.BRAND, "styles.json"), encoding="utf-8") as f:
            styles = json.load(f)["styles"]
        roles = sorted({r for s in styles for r in s["files"]}) + ["wallpaper_portrait", "no_such_role"]
        real = T.subprocess.run
        calls = []

        def spy(argv, *a, **k):
            if any("omarkable-brand" in str(x) for x in argv):
                calls.append(list(argv))
            return real(argv, *a, **k)
        d = tempfile.mkdtemp()
        old = os.environ.get("OMK_STATE_CONF")
        try:
            for sid in [s["id"] for s in styles] + ["no-such-style"]:
                conf = os.path.join(d, "session.conf")
                with open(conf, "w") as f:
                    f.write("OMK_BRAND_STYLE=%s\n" % sid)
                os.environ["OMK_STATE_CONF"] = conf
                for cache in ("_ROLES", "_STYLE", "_BRAND"):
                    c = getattr(T, cache, None)
                    if c is not None:
                        c.clear()
                with mock.patch.object(T.subprocess, "run", spy):
                    got = {r: T.brand_role(r) for r in roles}
                    got_style = T.brand_style()
                for r in roles:
                    p = self.ask(conf, "file", r, plain=True)
                    want = p.stdout.strip() if p.returncode == 0 and os.path.isfile(p.stdout.strip()) else None
                    self.assertEqual(got[r], want, (sid, r))
                want_style = re.sub(r"[^a-z0-9_-]", "", self.ask(conf, "style").stdout.strip()) or "default"
                self.assertEqual(got_style, want_style, sid)
            self.assertTrue(any(v for v in got.values()), "no role resolved: the check would pass on nothing")
        finally:
            if old is None:
                os.environ.pop("OMK_STATE_CONF", None)
            else:
                os.environ["OMK_STATE_CONF"] = old
            shutil.rmtree(d)
            for cache in ("_ROLES", "_STYLE", "_BRAND"):
                c = getattr(T, cache, None)
                if c is not None:
                    c.clear()
        self.assertEqual(calls, [], "omarkable-brand was started as a process")


class SwayBorders(unittest.TestCase):
    """Tiled windows show a thin line between them on every theme (rootfs/config/sway/config)."""

    def setUp(self):
        self.path = os.path.join(REPO, "rootfs", "config", "sway", "config")
        self.lines = [l.strip() for l in open(self.path, encoding="utf-8")]
        self.lines = [l for l in self.lines if l and not l.startswith("#")]

    def value(self, key):
        found = [l[len(key):].split() for l in self.lines if l.split()[0] == key]
        self.assertTrue(found, "%s missing in the sway config" % key)
        return found[-1]

    @staticmethod
    def contrast_on_white(hex_color):
        c = [int(hex_color[i:i + 2], 16) / 255 for i in (1, 3, 5)]
        c = [x / 12.92 if x <= 0.03928 else ((x + 0.055) / 1.055) ** 2.4 for x in c]
        lum = 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2]
        return 1.05 / (lum + 0.05)

    def test_tiled_windows_have_a_thin_border(self):
        b = self.value("default_border")
        self.assertEqual(b[0], "pixel", "tiled windows need a border line (not none/normal)")
        self.assertTrue(1 <= int(b[1]) <= 3, "a thin line: 1 to 3 logical pixels")

    def test_no_border_at_screen_edges_or_around_a_lone_window(self):
        self.assertIn(self.value("hide_edge_borders")[-1], ("both", "smart"))
        if self.value("hide_edge_borders")[-1] == "both":
            self.assertEqual(self.value("smart_borders"), ["on"])

    def test_no_gaps(self):
        # a gap shows the wallpaper and its logo between windows
        self.assertEqual(self.value("gaps")[-1], "0")
        for l in self.lines:
            if l.startswith("gaps "):
                self.assertTrue(l.endswith(" 0"), l)

    def test_focused_marked_more_strongly_and_all_visible_on_white(self):
        child = {}
        for name in ("client.focused", "client.unfocused", "client.focused_inactive"):
            child[name] = self.value(name)[4]
        self.assertEqual(child["client.focused"].lower(), "#000000")
        for name in ("client.unfocused", "client.focused_inactive"):
            c = self.contrast_on_white(child[name])
            self.assertGreaterEqual(c, 3.0, "%s border %s vanishes on the white page" % (name, child[name]))
            self.assertLess(c, self.contrast_on_white(child["client.focused"]), name)

    def test_themes_do_not_override_window_borders(self):
        # The theme switcher and session snippets leave sway's border look alone.
        files = [os.path.join(REPO, "rootfs", "bin", "omarkable-theme")]
        auto = os.path.join(REPO, "rootfs", "config", "sway", "autostart.d")
        if os.path.isdir(auto):
            files += [os.path.join(auto, f) for f in sorted(os.listdir(auto))]
        files += [os.path.join(REPO, "rootfs", "themes", f) for f in sorted(os.listdir(os.path.join(REPO, "rootfs", "themes")))]
        for f in files:
            text = open(f, encoding="utf-8").read()
            for pat in (r"\bclient\.(focused|unfocused)", r"\bdefault_border\b", r"\bhide_edge_borders\b"):
                self.assertIsNone(re.search(pat, text), "%s sets %s" % (f, pat))


KNOWN = {"name", "title", "license", "brand", "brandart",
         "fit", "focus", "zoom", "crop", "frame_margin", "frame_wash", "paper_mix"} | {
    p + k for p in ("paper_", "color_") for k in ("local", "sharpen", "contrast", "gamma", "black", "white")} | {"color_saturation"}

PKG_VER = "2026.12.21-1"


def fake_package(root, files, version=PKG_VER):
    """A pacman database with omarchy-themes-backgrounds installed: desc and a gzipped mtree listing
    files ({path under usr/share/omarchy/themes: bytes}) with their sha256, as pacman writes them."""
    import gzip
    import hashlib
    d = os.path.join(root, "local", "omarchy-themes-backgrounds-%s" % version)
    os.makedirs(d)
    with open(os.path.join(d, "desc"), "w") as f:
        f.write("%%NAME%%\nomarchy-themes-backgrounds\n\n%%VERSION%%\n%s\n\n"
                "%%URL%%\nhttps://github.com/omacom/omarchy-themes-backgrounds\n\n%%LICENSE%%\nMIT\n\n" % version)
    lines = ["#mtree", "/set type=file uid=0 gid=0 mode=644", "./.PKGINFO time=1 size=10 sha256digest=" + "0" * 64,
             "./usr/share/omarchy/themes time=1 mode=755 type=dir"]
    for rel, data in files.items():
        lines.append("./usr/share/omarchy/themes/%s time=1 size=%d sha256digest=%s"
                     % (rel, len(data), hashlib.sha256(data).hexdigest()))
    with gzip.open(os.path.join(d, "mtree"), "wt") as f:
        f.write("\n".join(lines) + "\n")
    with open(os.path.join(d, "files"), "w") as f:
        f.write("%FILES%\n" + "".join("usr/share/omarchy/themes/%s\n" % rel for rel in files) + "\n")
    return d


class OmarchyPackage(unittest.TestCase):
    """The upstream themes' backgrounds are Omarchy's own stills: the installed
    omarchy-themes-backgrounds package's files for the theme, in upstream's order (name order, as
    omarchy-theme-bg-next cycles them), checked against the sha256 pacman recorded for each."""

    FILES = {"kanagawa/backgrounds/1-kanagawa.jpg": b"wave",
             "kanagawa/backgrounds/omarchy.webp": b"mark",
             "kanagawa/backgrounds/intros/1-kanagawa.mp4": b"video",       # an intro, not a still
             "tokyo-night/backgrounds/1-winding-road.webp": b"road",
             "tokyo-night/backgrounds/0-liftoff.webp": b"liftoff",
             "tokyo-night/backgrounds/omarchy.webp": b"mark2",
             "rose-pine/backgrounds/1-funky-shapes.webp": b"shapes"}

    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.keep = (T.PACMAN_DB, T.PACMAN_CACHE, T.PACKAGED, T.BG_SRC, T.BG_HOME, T.OFFLINE, T.OMARCHY_BG_SOURCE)
        T.PACMAN_DB = os.path.join(self.tmp, "db")
        T.PACMAN_CACHE = os.path.join(self.tmp, "pkgcache")
        T.PACKAGED = os.path.join(self.tmp, "themes")
        T.BG_SRC = os.path.join(self.tmp, "src")
        T.BG_HOME = os.path.join(self.tmp, "bg")
        T.OFFLINE = True
        os.makedirs(T.PACMAN_CACHE)
        os.makedirs(T.PACKAGED)
        fake_package(T.PACMAN_DB, self.FILES)
        T._omarchy_pkg_cache.clear()
        self.defs = {d["id"]: d for d in T.definitions()}

    def tearDown(self):
        (T.PACMAN_DB, T.PACMAN_CACHE, T.PACKAGED, T.BG_SRC, T.BG_HOME, T.OFFLINE, T.OMARCHY_BG_SOURCE) = self.keep
        T._omarchy_pkg_cache.clear()
        shutil.rmtree(self.tmp)

    def test_upstream_order_from_the_installed_package(self):
        k = T.backgrounds(self.defs["kanagawa"])
        self.assertEqual([b["stem"] for b in k], ["1-kanagawa", "omarchy", "omarkable"])
        self.assertEqual(k[0]["omarchy"], "kanagawa/1-kanagawa.jpg")
        import hashlib
        self.assertEqual(k[0]["sha256"], hashlib.sha256(b"wave").hexdigest())
        self.assertTrue(k[-1].get("brandart"))
        t = T.backgrounds(self.defs["tokyo-night"])
        self.assertEqual([b["stem"] for b in t], ["0-liftoff", "1-winding-road", "omarchy", "omarkable"])
        # Rose Pine Dawn follows upstream's rose-pine folder.
        self.assertEqual([b["stem"] for b in T.backgrounds(self.defs["rose-pine-dawn"])], ["1-funky-shapes", "omarkable"])
        # A theme the package has nothing for keeps only the branding's wallpaper in its accent.
        self.assertEqual([b["stem"] for b in T.backgrounds(self.defs["nord"])], ["omarkable"])

    def test_credited_as_from_omarchy_with_its_license(self):
        for b in T.backgrounds(self.defs["kanagawa"])[:2]:
            self.assertEqual(b["credit"], "from Omarchy")
            self.assertIn("MIT", b["license"])
            self.assertIn("omarchy-themes-backgrounds " + PKG_VER, b["license"])
        import contextlib
        import io
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            T.backgrounds_cmd(["credits"], list(self.defs.values()))
        text = out.getvalue()
        self.assertIn("kanagawa\t1-kanagawa\t", text)
        self.assertIn("from Omarchy", text)
        for gone in ("public domain", "Art Institute", "Hokusai", "Hiroshige"):
            self.assertNotIn(gone, text)

    def test_without_the_package_the_files_on_disk_in_name_order(self):
        T.PACMAN_DB = os.path.join(self.tmp, "nodb")
        T._omarchy_pkg_cache.clear()
        bgdir = os.path.join(T.PACKAGED, "kanagawa", "backgrounds")
        os.makedirs(os.path.join(bgdir, "intros"))
        for n in ("omarchy.webp", "1-kanagawa.jpg", "notes.txt"):
            with open(os.path.join(bgdir, n), "wb") as f:
                f.write(b"x")
        self.assertEqual([b["stem"] for b in T.backgrounds(self.defs["kanagawa"])], ["1-kanagawa", "omarchy", "omarkable"])
        shutil.rmtree(T.PACKAGED)
        self.assertEqual([b["stem"] for b in T.backgrounds(self.defs["kanagawa"])], ["omarkable"])

    def test_source_on_disk_is_checked_against_the_package(self):
        bg = T.backgrounds(self.defs["kanagawa"])[0]
        bgdir = os.path.join(T.PACKAGED, "kanagawa", "backgrounds")
        os.makedirs(bgdir)
        path = os.path.join(bgdir, "1-kanagawa.jpg")
        with open(path, "wb") as f:
            f.write(b"wave")
        self.assertEqual(T.bg_source(bg), path)
        with open(path, "wb") as f:
            f.write(b"changed")
        self.assertIsNone(T.bg_source(bg))          # not the package's file, and offline

    def test_source_from_the_package_in_pacmans_cache(self):
        import io
        import tarfile
        bg = T.backgrounds(self.defs["kanagawa"])[0]
        pkg = os.path.join(T.PACMAN_CACHE, "omarchy-themes-backgrounds-%s-any.pkg.tar" % PKG_VER)

        def make(data):
            with tarfile.open(pkg, "w") as t:
                ti = tarfile.TarInfo("usr/share/omarchy/themes/kanagawa/backgrounds/1-kanagawa.jpg")
                ti.size = len(data)
                t.addfile(ti, io.BytesIO(data))
        make(b"tampered")
        self.assertIsNone(T.bg_source(bg))
        self.assertEqual(os.listdir(T.BG_SRC) if os.path.isdir(T.BG_SRC) else [], [])
        make(b"wave")
        got = T.bg_source(bg)
        self.assertTrue(got and got.startswith(T.BG_SRC), got)
        with open(got, "rb") as f:
            self.assertEqual(f.read(), b"wave")

    def test_source_from_upstream_at_the_installed_version(self):
        bg = T.backgrounds(self.defs["kanagawa"])[0]
        up = os.path.join(self.tmp, "upstream")
        T.OMARCHY_BG_SOURCE = "file://" + up + "/v%s/%s/%s"
        T.OFFLINE = False
        os.makedirs(os.path.join(up, "v2026.12.21", "kanagawa"))
        with open(os.path.join(up, "v2026.12.21", "kanagawa", "1-kanagawa.jpg"), "wb") as f:
            f.write(b"not the package's")
        self.assertIsNone(T.bg_source(bg))
        with open(os.path.join(up, "v2026.12.21", "kanagawa", "1-kanagawa.jpg"), "wb") as f:
            f.write(b"wave")
        got = T.bg_source(bg)
        self.assertTrue(got and got.startswith(T.BG_SRC), got)

    def test_prune_removes_what_no_theme_lists(self):
        d = self.defs["kanagawa"]
        keep_src = os.path.join(T.BG_SRC, T.backgrounds(d)[0]["sha256"][:16] + ".jpg")
        old_src = os.path.join(T.BG_SRC, "0123456789abcdef.jpg")
        cur = T.bg_file(d, T.backgrounds(d)[0], "paper")
        old = os.path.join(T.BG_HOME, "kanagawa", "color", "2-shower-below-the-summit.jpg")
        gone_theme = os.path.join(T.BG_HOME, "tokyo-night-ink", "paper", "1-x.jpg")
        mine = os.path.join(T.BG_HOME, "kanagawa", "paper", "notes.txt")
        for p in (keep_src, old_src, cur, cur + ".key", old, old + ".key", gone_theme, mine):
            os.makedirs(os.path.dirname(p), exist_ok=True)
            with open(p, "w") as f:
                f.write("x")
        T.bg_prune(list(self.defs.values()))
        for p in (keep_src, cur, cur + ".key", mine):
            self.assertTrue(os.path.exists(p), p)
        for p in (old_src, old, old + ".key", gone_theme):
            self.assertFalse(os.path.exists(p), p)


class Backgrounds(unittest.TestCase):
    def test_upstream_themes_take_omarchys_own_backgrounds(self):
        # The operator, 2026-12-26: "I need the original backgrounds shipping with omarchy back"; the
        # downloaded public-domain art (Hiroshige, Monet, ...) and its credits are gone.
        for d in T.definitions():
            text = open(d["_src"], encoding="utf-8").read()
            for gone in ("aic", "artic.edu", "public domain", "sha256", "Hiroshige", "Hokusai"):
                self.assertNotIn(gone, text, d["id"])
            bgs = d.get("background") or []
            if d["id"] == "omarkable":
                self.assertGreaterEqual(len(bgs), 5)
                self.assertFalse(d.get("omarchy_backgrounds"))
            else:
                self.assertTrue(d.get("upstream"), d["id"])
                self.assertIs(d.get("omarchy_backgrounds"), True, d["id"])
                self.assertEqual(bgs, [], d["id"])
        self.assertNotIn("artic.edu", open(os.path.join(REPO, "rootfs", "bin", "omarkable-theme"), encoding="utf-8").read())

    def test_brand_backgrounds_are_licensed_and_tuned(self):
        for d in T.definitions():
            bgs = d.get("background") or []
            names = [b["name"] for b in bgs]
            self.assertEqual(len(names), len(set(names)), d["id"])
            if d.get("default_background"):
                self.assertIn(d["default_background"], names, d["id"])
            for b in bgs:
                where = "%s/%s" % (d["id"], b.get("name"))
                self.assertRegex(b.get("name", ""), r"^[a-z0-9-]+$", where)
                self.assertFalse(set(b) - KNOWN, "%s: unknown keys %s" % (where, set(b) - KNOWN))
                kinds = [k for k in ("brand", "brandart") if b.get(k)]
                self.assertEqual(len(kinds), 1, where)
                self.assertTrue(b.get("title") and b.get("license"), where)
                if kinds[0] == "brand":
                    for v in ("paper", "color"):
                        for suf in ("", "-portrait"):
                            f = os.path.join(REPO, "branding", "dist", "%s-%s%s.png" % (b["brand"], v, suf))
                            self.assertTrue(os.path.isfile(f), f)

    def test_omarkable_starts_on_the_branding_styles_wallpaper(self):
        # The operator, 2026-12-26: "the grid does not look good"; the theme starts on the branding
        # style's own wallpaper (paper-wink: the mark over the style's lettering) and the grid
        # wallpaper ("blueprint") is gone from the cycle, its files and its generator.
        d = next(x for x in T.definitions() if x["id"] == "omarkable")
        names = [b["name"] for b in d["background"]]
        self.assertEqual(d.get("default_background"), "paper-wink")
        self.assertEqual(names[0], "paper-wink")
        self.assertTrue(d["background"][0].get("brandart"))
        self.assertEqual(T.backgrounds(d)[0]["stem"], "1-paper-wink")
        self.assertNotIn("blueprint", names)
        self.assertEqual([f for f in os.listdir(os.path.join(REPO, "branding", "dist")) if "blueprint" in f], [])
        with open(os.path.join(REPO, "branding", "tools", "wallpapers.py"), encoding="utf-8") as f:
            self.assertNotIn("blueprint", f.read())

    def test_a_choice_survives_a_renumbered_list(self):
        # Choices are kept as stems ("7-paper-wink"); when the list is reordered or shortened the
        # same picture keeps being the choice at its new number, and a removed one falls back to
        # the default.
        tmp = tempfile.mkdtemp()
        keep = T.STATE
        try:
            T.STATE = tmp
            d = {"id": "test", "folder": "test-ink", "name": "Test", "default_background": "two",
                 "background": [{"name": "one", "brand": "bg-mark"}, {"name": "two", "brand": "bg-field"},
                                {"name": "three", "brand": "bg-tiles"}]}
            T.bg_remember(d, "7-three")
            self.assertEqual(T.bg_chosen_stem(d), "3-three")
            self.assertEqual(T.bg_wanted(d)["stem"], "3-three")
            T.bg_remember(d, "1-blueprint")
            self.assertEqual(T.bg_wanted(d)["stem"], "2-two")
            T.bg_remember(d, "1-one")
            self.assertEqual(T.bg_wanted(d)["stem"], "1-one")
        finally:
            T.STATE = keep
            shutil.rmtree(tmp)

    def test_no_picture_is_kept_in_the_repository(self):
        for root, _dirs, files in os.walk(os.path.join(REPO, "rootfs")):
            for f in files:
                self.assertFalse(f.lower().endswith((".jpg", ".jpeg", ".webp")), os.path.join(root, f))

    def test_old_toml_reader_reads_arrays_of_tables(self):
        keep = T.tomllib
        try:
            T.tomllib = None
            d = T.read_toml(os.path.join(REPO, "rootfs", "themes", "omarkable.toml"))
            k = T.read_toml(os.path.join(REPO, "rootfs", "themes", "kanagawa.toml"))
        finally:
            T.tomllib = keep
        self.assertGreaterEqual(len(d["background"]), 5)
        self.assertEqual(d["background"][0]["name"], "paper-wink")
        self.assertIs(k["omarchy_backgrounds"], True)

    def test_tone_table(self):
        for args in ((1.0, 1.0), (1.3, 0.8), (1.5, 1.2, 0.05, 0.9)):
            v = [float(x) for x in T.tone_table(*args).split()]
            self.assertEqual(v, sorted(v))
            self.assertEqual((v[0], v[-1]), (0.0, 1.0))
        self.assertEqual(T.tone_table(1.0, 1.0, n=3), "0.0000 0.5000 1.0000")

    def test_filters_are_valid_svg(self):
        bg = {"name": "x", "paper_mix": [0.5, 0.4, 0.1], "fit": "frame"}
        for v in ("paper", "color"):
            for frame in (None, ((900, 1300), (630, 160))):
                ET.fromstring(T.bg_svg(bg, v, 2160, 1620, frame))
        paper = T.bg_filter(bg, "paper")
        rows = re.search(r'type="matrix" values="([^"]+)"', paper).group(1).split()
        self.assertEqual(rows[0:5], rows[5:10])
        self.assertEqual(rows[0:5], rows[10:15])     # one gray value in every channel
        color = T.bg_filter(bg, "color")
        # Raised for the panel's small gamut: saturation 1.5 or more by default.
        self.assertGreaterEqual(float(re.search(r'type="saturate" values="([0-9.]+)"', color).group(1)), 1.5)

    def test_paper_dither_palette_is_the_panels_four_grays(self):
        self.assertEqual(T.PAPER_GRAYS, (0, 85, 170, 255))
        ppm = T.palette_ppm(T.PAPER_GRAYS)
        self.assertTrue(ppm.startswith(b"P6\n16 16\n255\n"))
        body = ppm[len(b"P6\n16 16\n255\n"):]
        self.assertEqual(len(body), 256 * 3)
        self.assertEqual(sorted(set(body)), [0, 85, 170, 255])


def _pil():
    try:
        from PIL import Image
        return Image
    except ImportError:
        return None


@unittest.skipUnless(shutil.which("rsvg-convert") and _pil(), "rsvg-convert or Pillow missing")
class Render(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.keep = (T.BG_HOME, T.BG_SRC, T.OFFLINE, T.USER_THEMES, T.STATE, T.HOME, T.OMARCHY_CURRENT)
        T.BG_HOME, T.BG_SRC, T.OFFLINE = os.path.join(self.tmp, "bg"), os.path.join(self.tmp, "src"), True
        T.HOME = os.path.join(self.tmp, "home")
        T.USER_THEMES = os.path.join(T.HOME, "themes")
        T.STATE = os.path.join(T.HOME, "state")
        T.OMARCHY_CURRENT = os.path.join(T.HOME, "current")
        Image = _pil()
        os.makedirs(T.BG_SRC)
        im = Image.new("RGB", (1200, 800), (236, 224, 196))          # a print's warm paper
        for i in range(800):
            im.paste((20 + i // 8, 60 + i // 10, 140 + i // 10), (0, i, 600, i + 1))   # a blue gradient
        im.paste((190, 40, 30), (700, 200, 1000, 500))                 # a red block
        src = os.path.join(self.tmp, "pic.png")
        im.save(src)
        sha = T._sha256(src)
        shutil.copy(src, os.path.join(T.BG_SRC, sha[:16] + ".png"))
        self.d = {"id": "test", "folder": "test-ink", "name": "Test", "background": [
            {"name": "one", "omarchy": "test/1-one.png", "sha256": sha, "paper_mix": [0.5, 0.4, 0.1]},
            {"name": "two", "omarchy": "test/2-two.png", "sha256": sha, "fit": "frame"},
            {"name": "gone", "omarchy": "test/3-gone.png", "sha256": "f" * 64}]}

    def tearDown(self):
        (T.BG_HOME, T.BG_SRC, T.OFFLINE, T.USER_THEMES, T.STATE, T.HOME, T.OMARCHY_CURRENT) = self.keep
        shutil.rmtree(self.tmp)

    def test_render_both_variants_and_orientations(self):
        Image = _pil()
        from PIL import ImageChops
        bgs = T.backgrounds(self.d)
        for bg in bgs[:2]:
            for v in ("paper", "color"):
                for orient, size in (("landscape", T.LAND), ("portrait", T.PORT)):
                    out = T.bg_render(self.d, bg, v, orient)
                    self.assertTrue(out and os.path.isfile(out), (bg["stem"], v, orient))
                    self.assertTrue(out.endswith(".png" if v == "paper" else ".jpg"), out)
                    im = Image.open(out).convert("RGB")
                    self.assertEqual(im.size, size)
                    self.assertTrue(os.path.isfile(out + ".bar"), out)   # measured for the bar as it is made
                    r, g, b = im.resize((216, 162)).split()
                    spread = max(ImageChops.difference(r, g).getextrema()[1], ImageChops.difference(g, b).getextrema()[1])
                    if v == "paper":
                        self.assertLessEqual(spread, 6, out)   # gray
                    else:
                        self.assertGreater(spread, 60, out)    # the color stays
        # Cached: the same file without rendering again; a changed recipe renders anew.
        out = T.bg_ready(self.d, bgs[0], "paper")
        self.assertEqual(T.bg_render(self.d, bgs[0], "paper"), out)
        changed = dict(bgs[0], paper_contrast=1.3)
        self.assertIsNone(T.bg_ready(self.d, changed, "paper"))
        # A picture that cannot be had (offline, not cached) is left out, not faked.
        self.assertIsNone(T.bg_render(self.d, bgs[2], "paper"))

    @unittest.skipUnless(shutil.which("ffmpeg"), "ffmpeg missing")
    def test_paper_is_dithered_to_the_panels_grays(self):
        # Error diffusion to the four gray states the panel shows (0, 85, 170, 255): each pixel
        # lands on a state, so the engine's own 8x8 ordered dither has nothing left to cross-hatch.
        Image = _pil()
        out = T.bg_render(self.d, T.backgrounds(self.d)[0], "paper")
        im = Image.open(out).convert("L")
        levels = {v for v, n in enumerate(im.histogram()) if n}
        self.assertTrue(levels <= {0, 85, 170, 255}, levels)
        self.assertGreaterEqual(len(levels), 3, levels)

    def _color_of(self, name, pixels, recipe=None):
        """Render a synthetic picture (a list of (color, share) bands) through the color recipe;
        returns the result's hue histogram as fractions: {'green': .., 'coolviolet': .., ...}."""
        import colorsys
        Image = _pil()
        im = Image.new("RGB", (1200, 800))
        y = 0
        for color, share in pixels:
            h = int(round(800 * share))
            im.paste(color, (0, y, 1200, y + h))
            y += h
        src = os.path.join(self.tmp, name + ".png")
        im.save(src)
        sha = T._sha256(src)
        shutil.copy(src, os.path.join(T.BG_SRC, sha[:16] + ".png"))
        bg = dict(recipe or {})
        bg.update({"name": name, "stem": name, "omarchy": "test/%s.png" % name, "sha256": sha})
        out = T.bg_render(self.d, bg, "color")
        self.assertTrue(out, name)
        hist = {"green": 0, "coolviolet": 0, "other": 0}
        px = list(Image.open(out).convert("RGB").resize((120, 90)).getdata())
        for r, g, b in px:
            hh, s, _v = colorsys.rgb_to_hsv(r / 255, g / 255, b / 255)
            hh *= 360
            if s < 0.04:
                continue
            k = "green" if 60 <= hh < 160 else "coolviolet" if 165 <= hh < 330 else "other"
            hist[k] += 1
        return {k: v / len(px) for k, v in hist.items()}, out

    def test_color_conversion_keeps_the_hue(self):
        # The owner saw Everforest purple, the complement of green: no step of the conversion
        # (decode, crop and scale, the SVG filter, the JPEG) may negate or swap channels.
        import colorsys
        Image = _pil()
        for name, rgb in (("green", (40, 160, 60)), ("red", (190, 40, 30)), ("blue", (30, 60, 180))):
            _hist, out = self._color_of("pure-" + name, [(rgb, 1.0)])
            r, g, b = Image.open(out).convert("RGB").resize((1, 1), Image.BOX).getpixel((0, 0))
            want = colorsys.rgb_to_hsv(*(c / 255 for c in rgb))[0] * 360
            got = colorsys.rgb_to_hsv(r / 255, g / 255, b / 255)[0] * 360
            self.assertLess(min(abs(got - want), 360 - abs(got - want)), 12, (name, rgb, (r, g, b)))

    def test_everforest_comes_out_green(self):
        # Upstream's Everforest still at the pin (1-tree-tops): cyan-gray fog over gray-green
        # treetops, and the theme's dark blue-gray in its omarchy mark. The panel has no cyan
        # state and draws such tones with its violet-leaning blue (the owner: "why is everforest
        # bg purple? It should be green?"), so the theme's color versions must land on green.
        ev = T.read_toml(os.path.join(REPO, "rootfs", "themes", "everforest.toml"))
        ev["id"] = "everforest"
        keep = T.omarchy_backgrounds
        try:
            T.omarchy_backgrounds = lambda theme: [("1-tree-tops.webp", "c" * 64)] if theme == "everforest" else []
            still = T.backgrounds(ev)[0]           # the theme's own path: its file, then its stills
        finally:
            T.omarchy_backgrounds = keep
        recipe = {k: v for k, v in still.items() if k not in ("name", "stem", "omarchy", "sha256", "title", "credit", "license")}
        tones = [((89, 100, 100), 0.45), ((70, 82, 86), 0.15), ((140, 148, 141), 0.25), ((45, 53, 59), 0.15)]
        hist, _out = self._color_of("everforest-fog", tones, recipe)
        self.assertGreater(hist["green"], 0.6, hist)
        self.assertLess(hist["coolviolet"], 0.1, hist)
        # Without the grade the same tones stay cyan-blue: the recipe is what turns them.
        plain, _out = self._color_of("everforest-plain", tones)
        self.assertGreater(plain["coolviolet"], 0.5, plain)

    def test_background_recipe_reaches_every_upstream_still_only(self):
        keep = T.omarchy_backgrounds
        try:
            T.omarchy_backgrounds = lambda theme: [("1-a.webp", "a" * 64), ("omarchy.webp", "b" * 64)]
            d = {"id": "t", "upstream": "t", "omarchy_backgrounds": True,
                 "background_recipe": {"color_hue": -60, "color_saturation": 1.9, "stem": "x",
                                       "color_bad": "high", "paper_flag": True}}
            ups = [b for b in T.backgrounds(d) if b.get("omarchy")]
            self.assertEqual(len(ups), 2)
            for b in ups:
                self.assertEqual((b["color_hue"], b["color_saturation"]), (-60.0, 1.9))
                self.assertNotIn("color_bad", b)
                self.assertNotIn("paper_flag", b)
                self.assertNotEqual(b["stem"], "x")
            self.assertIn('type="hueRotate" values="-60.0"', T.bg_filter(ups[0], "color"))
            self.assertNotIn("hueRotate", T.bg_filter(ups[0], "paper"))
            # A theme without the table keeps its stills' recipe, and so its made files' keys.
            plain = [b for b in T.backgrounds(dict(d, background_recipe=None)) if b.get("omarchy")]
            self.assertNotIn("color_hue", plain[0])
            self.assertNotIn("hueRotate", T.bg_filter(plain[0], "color"))
        finally:
            T.omarchy_backgrounds = keep

    def _light_still(self, name, im, **recipe):
        """A still made from a PIL image, as an upstream theme's (cached original, sha256)."""
        src = os.path.join(self.tmp, name + ".png")
        im.save(src)
        sha = T._sha256(src)
        shutil.copy(src, os.path.join(T.BG_SRC, sha[:16] + ".png"))
        bg = {"name": name, "stem": name, "omarchy": "test/%s.png" % name, "sha256": sha}
        bg.update(recipe)
        return bg

    @staticmethod
    def _lab(rgb):
        """(L*, hue in degrees, chroma) of an sRGB pixel (0..255)."""
        import math
        def lin(v):
            v /= 255.0
            return v / 12.92 if v <= 0.04045 else ((v + 0.055) / 1.055) ** 2.4
        r, g, b = (lin(v) for v in rgb)
        x = (0.4124 * r + 0.3576 * g + 0.1805 * b) / 0.95047
        y = 0.2126 * r + 0.7152 * g + 0.0722 * b
        z = (0.0193 * r + 0.1192 * g + 0.9505 * b) / 1.08883
        f = lambda t: t ** (1 / 3.0) if t > 0.008856 else 7.787 * t + 16 / 116.0
        L, a, bb = 116 * f(y) - 16, 500 * (f(x) - f(y)), 200 * (f(y) - f(z))
        return L, math.degrees(math.atan2(bb, a)) % 360, math.hypot(a, bb)

    def _mean(self, path, box=None):
        Image = _pil()
        im = Image.open(path).convert("RGB")
        if box:
            w, h = im.size
            im = im.crop((int(box[0] * w), int(box[1] * h), int(box[2] * w), int(box[3] * h)))
        return im.resize((1, 1), Image.BOX).getpixel((0, 0))

    LATTE = {"light_ink": "#4c4f69", "light_mid": "#8839ef", "light_paper": "#eff1f5"}

    def _dark_graphic(self):
        """Upstream's kind of dark art (Catppuccin Mocha's Totoro, waves): a flat navy field with a
        light peach figure in the middle."""
        Image = _pil()
        im = Image.new("RGB", (1200, 800), (30, 32, 72))
        im.paste((250, 196, 150), (450, 250, 750, 550))
        return im

    def test_light_treatment_makes_a_dark_graphic_light_keeping_its_hue(self):
        # The owner, 2026-12-27: "if any theme has 'something' that is mostly dark, let's replace it
        # with a light version": lightness inverted with the hue kept, then tinted toward the theme.
        def hue_gap(a, b):
            return min(abs(a - b), 360 - abs(a - b))
        im = self._dark_graphic()
        bg = self._light_still("dark-art", im, light="auto", **self.LATTE)
        self.assertIs(T.bg_light_on(bg), None)                # not looked at yet
        out = T.bg_render(self.d, bg, "color")
        self.assertTrue(out)
        self.assertIs(T.bg_light_on(bg), True)                # auto: a flat, mostly dark graphic
        field_in, fig_in = self._lab((30, 32, 72)), self._lab((250, 196, 150))
        field, fig = self._lab(self._mean(out, (0, 0, 0.25, 0.25))), self._lab(self._mean(out, (0.42, 0.37, 0.58, 0.63)))
        self.assertGreater(self._lab(self._mean(out))[0], 65)      # the whole picture is light now
        self.assertGreater(field[0], 75, field)                      # the dark field became paper
        self.assertLess(fig[0], field[0] - 25, (fig, field))         # the light figure became the dark outline
        self.assertLess(hue_gap(field[1], field_in[1]), 45, (field, field_in))   # blue stays blue, not yellow
        self.assertLess(hue_gap(fig[1], fig_in[1]), 90, (fig, fig_in))           # peach never turns blue
        # Paper: the same light version, in grays.
        out = T.bg_render(self.d, bg, "paper")
        self.assertGreater(self._lab(self._mean(out))[0], 60)
        # Off, the same picture stays dark.
        plain = self._light_still("dark-art", im, light="off", **self.LATTE)
        self.assertIs(T.bg_light_on(plain), False)
        self.assertLess(self._lab(self._mean(T.bg_render(self.d, plain, "color")))[0], 40)

    def test_light_treatment_leaves_photos_and_light_pictures_alone(self):
        import random
        Image = _pil()
        rnd = random.Random(7)
        # A night photo: dark, but grain and detail everywhere (Kanagawa's and Everforest's stills
        # are photos and paintings; they stay as they are).
        photo = Image.new("RGB", (400, 300))
        photo.putdata([tuple(max(0, min(255, int(c + rnd.gauss(0, 22)))) for c in (40 + (i % 400) // 8, 45, 60))
                       for i in range(400 * 300)])
        bg = self._light_still("night-photo", photo, light="auto", **self.LATTE)
        out = T.bg_render(self.d, bg, "color")
        self.assertIs(T.bg_light_on(bg), False)
        bare = {k: v for k, v in bg.items() if not k.startswith("light")}
        # The same made file and key as before light versions existed: nothing is made anew.
        self.assertEqual(T.bg_key(bg, "color", "landscape"), T.bg_key(bare, "color", "landscape"))
        self.assertLess(self._lab(self._mean(out))[0], 40)
        # A flat graphic that is light already stays as it is too.
        Image = _pil()
        light = Image.new("RGB", (1200, 800), (239, 241, 245))
        light.paste((136, 57, 239), (450, 250, 750, 550))
        lbg = self._light_still("latte-art", light, light="auto", **self.LATTE)
        T.bg_render(self.d, lbg, "color")
        self.assertIs(T.bg_light_on(lbg), False)
        # "on" forces it for any picture, the photo included.
        forced = dict(bg, light="on")
        self.assertIs(T.bg_light_on(forced), True)
        self.assertNotEqual(T.bg_key(forced, "color", "landscape"), T.bg_key(bare, "color", "landscape"))

    def test_light_gray_version_has_no_hue(self):
        # light_gray: the light version in neutral grays (Catppuccin's Totoro), in color too.
        from PIL import ImageChops
        Image = _pil()
        gray = {"light_ink": "#3a3a3a", "light_mid": "#9a9a9a", "light_paper": "#f0f0f0", "light_tint": 1.0}
        bg = self._light_still("dark-art-gray", self._dark_graphic(), light="on", **gray)
        out = T.bg_render(self.d, bg, "color")
        im = Image.open(out).convert("RGB").resize((216, 162))
        r, g, b = im.split()
        spread = max(ImageChops.difference(r, g).getextrema()[1], ImageChops.difference(g, b).getextrema()[1])
        self.assertLessEqual(spread, 8, spread)
        self.assertGreater(self._lab(self._mean(out))[0], 65)
        keep = T.omarchy_backgrounds
        try:
            T.omarchy_backgrounds = lambda theme: [("1-a.webp", "a" * 64), ("2-b.jpg", "b" * 64)]
            d = {"id": "t", "upstream": "t", "omarchy_backgrounds": True, "background_original": ["t/1-a"],
                 "background_recipe": {"light_gray": ["t/1-a"]}}
            bgs = [b for b in T.backgrounds(d) if b.get("omarchy")]
            # background_original: upstream's still first under its own name, its light version after it
            self.assertEqual([(b["stem"], b["title"], b.get("light")) for b in bgs],
                             [("1-a", "A", None), ("1-a-light", "A light", "on"), ("2-b", "B", "auto")])
            self.assertEqual({bgs[1][k] for k in ("light_ink", "light_mid", "light_paper")} & {bgs[2].get("light_paper")}, set())
            # without a light version (light off for the file) the still is listed once
            d["background_recipe"] = {"light_off": ["t/1-a"]}
            self.assertEqual([b["stem"] for b in T.backgrounds(d) if b.get("omarchy")], ["1-a", "2-b"])
        finally:
            T.omarchy_backgrounds = keep

    def test_light_setting_per_theme_and_per_upstream_file(self):
        keep = T.omarchy_backgrounds
        try:
            T.omarchy_backgrounds = lambda theme: [("1-a.webp", "a" * 64), ("2-b.jpg", "b" * 64), ("omarchy.webp", "c" * 64)]
            d = {"id": "t", "upstream": "t", "omarchy_backgrounds": True,
                 "background_recipe": {"light": "auto", "light_on": ["t/2-b"], "light_off": ["t/omarchy"]}}
            got = {b["stem"]: b.get("light", "off") for b in T.backgrounds(d) if b.get("omarchy")}
            self.assertEqual(got, {"1-a": "auto", "2-b": "on", "omarchy": "off"})
            # The theme's palette rides along for the tint (light ink, mid tone and paper).
            b = next(b for b in T.backgrounds(d) if b["stem"] == "1-a")
            for k in ("light_ink", "light_mid", "light_paper"):
                self.assertRegex(b.get(k, ""), r"^#[0-9a-f]{6}$", k)
            self.assertGreater(T.luminance(b["light_paper"]), 0.6)
            self.assertLess(T.luminance(b["light_ink"]), 0.2)
            # Off for the whole theme: no still carries the setting, so its files keep their keys.
            d["background_recipe"] = {"light": "off"}
            self.assertFalse(any("light" in b for b in T.backgrounds(d)))
            # A bad value is read as off, never as on.
            d["background_recipe"] = {"light": "maybe"}
            self.assertFalse(any("light" in b for b in T.backgrounds(d)))
        finally:
            T.omarchy_backgrounds = keep

    def test_links_and_cycling(self):
        bgs = T.backgrounds(self.d)
        for bg in bgs[:2]:
            T.bg_render(self.d, bg, "paper")
        links = T.link_backgrounds(self.d, "paper")
        # The picture that cannot be had is left out; the branding's wallpaper ends the list.
        self.assertEqual(sorted(links), ["1-one.png", "2-two.png", "omarkable.png"])
        folder = os.path.join(T.USER_THEMES, "test-ink", "backgrounds")
        self.assertEqual(sorted(os.listdir(folder)), sorted(links))
        self.assertTrue(all(os.path.isabs(os.readlink(os.path.join(folder, f))) for f in os.listdir(folder)))
        self.assertEqual(T.bg_current(self.d, "paper")[2], "1-one")
        self.d["default_background"] = "two"
        self.assertEqual(T.bg_current(self.d, "paper")[2], "2-two")
        T.bg_remember(self.d, "1-one")
        self.assertEqual(T.bg_current(self.d, "paper")[2], "1-one")
        self.assertEqual([k for k, _ in T.bg_cycle(self.d, "paper")], ["1-one", "2-two", "omarkable"])
        # The user's own pictures come first, as in Omarchy.
        mine = os.path.join(T.HOME, ".config", "omarchy", "backgrounds", "test-ink")
        os.makedirs(mine)
        shutil.copy(T.bg_ready(self.d, bgs[0], "paper"), os.path.join(mine, "a.png"))
        self.assertEqual(T.bg_cycle(self.d, "paper")[0][0], os.path.join(mine, "a.png"))


@unittest.skipUnless(_pil(), "Pillow missing")
class BarContrast(unittest.TestCase):
    """The owner, 2026-12-27: with the status bar Transparent, a dark wallpaper behind it (Tokyo
    Night's rocket in space) takes white icons and text, a light one black. The made file's top
    strip is measured once and cached next to it (<file>.bar); upstream's own hook for a clear
    bar, omarchy-bar-text-color, answers from that number (rootfs/shims)."""
    SHIM = os.path.join(REPO, "rootfs", "shims", "omarchy-bar-text-color")

    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.keep = (T.RUN,)
        T.RUN = self.tmp

    def tearDown(self):
        (T.RUN,) = self.keep
        shutil.rmtree(self.tmp)

    def picture(self, name, top, rest=(245, 245, 245), top_rows=120, size=T.LAND, speckle=0):
        """A made-size picture: `top` over the first top_rows rows (a color, or "half": black on
        the left, white on the right), `rest` below; speckle puts every n-th pixel of the top white
        (stars in a night sky)."""
        Image = _pil()
        im = Image.new("RGB", size, rest)
        if top == "half":
            im.paste((0, 0, 0), (0, 0, size[0] // 2, top_rows))
            im.paste((255, 255, 255), (size[0] // 2, 0, size[0], top_rows))
        else:
            im.paste(top, (0, 0, size[0], top_rows))
        if speckle:
            px = im.load()
            for y in range(0, top_rows, 3):
                for x in range((y * 7) % speckle, size[0], speckle):
                    px[x, y] = (255, 255, 255)
        path = os.path.join(self.tmp, name)
        im.save(path)
        return path

    def strip(self, path, bar=44, screen=(1234, 925)):
        return T.bar_strip(T.bar_profile(path), screen[0], screen[1], bar)

    def test_classifier_dark_light_and_mixed_strips(self):
        dark = self.strip(self.picture("dark.png", (14, 16, 30)))
        light = self.strip(self.picture("light.png", (236, 230, 214)))
        stars = self.strip(self.picture("stars.png", (8, 8, 20), speckle=5))
        mixed = self.strip(self.picture("mixed.png", "half"))
        self.assertLess(dark[0], 0.1)
        self.assertGreater(dark[1], 0.95)
        self.assertGreater(light[0], 0.85)
        self.assertLess(light[1], 0.05)
        self.assertEqual(T.bar_tone(*dark), "dark")
        self.assertEqual(T.bar_tone(*light), "light")
        self.assertEqual(T.bar_tone(*stars), "dark")          # mostly dark with bright specks
        # Half black, half white: in the band between, the last answer holds (hysteresis).
        self.assertAlmostEqual(mixed[1], 0.5, delta=0.02)
        self.assertEqual(T.bar_tone(*mixed, prev="light"), "light")
        self.assertEqual(T.bar_tone(*mixed, prev="dark"), "dark")
        self.assertIn(T.bar_tone(*mixed), ("dark", "light"))
        # Clear cases do not depend on the last answer.
        self.assertEqual(T.bar_tone(*dark, prev="light"), "dark")
        self.assertEqual(T.bar_tone(*light, prev="dark"), "light")
        # The thresholds themselves: a gray strip just darker than the middle stays with what it
        # had; a clearly dark one turns white, a clearly light one black.
        self.assertEqual(T.bar_tone(0.42, 0.50, prev="light"), "light")
        self.assertEqual(T.bar_tone(0.42, 0.50, prev="dark"), "dark")
        self.assertEqual(T.bar_tone(0.30, 0.50, prev="light"), "dark")
        self.assertEqual(T.bar_tone(0.60, 0.30, prev="dark"), "light")

    def test_only_the_strip_behind_the_bar_counts(self):
        # Dark sky over a light page: white; light sky over a dark page: black.
        sky = self.picture("sky.png", (10, 10, 24), rest=(250, 250, 250), top_rows=100)
        page = self.picture("page.png", (250, 250, 250), rest=(10, 10, 24), top_rows=100)
        self.assertEqual(T.bar_tone(*self.strip(sky)), "dark")
        self.assertEqual(T.bar_tone(*self.strip(page)), "light")
        # The strip is the bar's height at the output's scale: 44 logical pixels at 1.75 are 77
        # panel rows; a dark band of 30 rows under a light rest is not most of it.
        band = self.picture("band.png", (0, 0, 0), rest=(250, 250, 250), top_rows=30)
        m, dk = self.strip(band)
        self.assertAlmostEqual(dk, 30 / 77.0, delta=0.08)
        self.assertEqual(T.bar_tone(m, dk), "light")

    def test_profile_is_cached_next_to_the_file(self):
        path = self.picture("dark.png", (14, 16, 30))
        first = T.bar_profile(path)
        self.assertTrue(os.path.isfile(path + ".bar"))
        real = T._img_open
        T._img_open = lambda *a: (_ for _ in ()).throw(AssertionError("decoded again"))
        try:
            self.assertEqual(T.bar_profile(path), first)            # a switch only reads the number
        finally:
            T._img_open = real
        # A new picture under the same name is measured again.
        os.utime(path, ns=(1, 1))
        self.picture("dark.png", (236, 230, 214))
        self.assertEqual(T.bar_tone(*self.strip(path)), "light")

    def run_shim(self, *args):
        import site
        import subprocess
        # HOME moves to the scratch folder; Pillow installed per user stays importable.
        env = dict(os.environ, XDG_RUNTIME_DIR=self.tmp, HOME=os.path.join(self.tmp, "home"),
                   PYTHONUSERBASE=site.getuserbase())
        r = subprocess.run([self.SHIM] + list(args), capture_output=True, text=True, env=env, timeout=60)
        self.assertEqual(r.returncode, 0, r.stderr)
        return r.stdout.strip()

    def test_upstream_hook_answers_white_or_black(self):
        # Upstream's bar runs omarchy-bar-text-color POSITION BAR_SIZE TEXT BACKGROUND [--spans ...]
        # on a clear bar; /usr/local/bin (our shims) is first on the shell's PATH.
        self.assertTrue(os.access(self.SHIM, os.X_OK))
        dark = self.picture("dark.jpg", (14, 16, 30))
        light = self.picture("light.jpg", (236, 230, 214))
        common = ["--screen", "1234x925", "--spans", "0-0.2,0.8-1"]
        self.assertEqual(self.run_shim("top", "44", "#1a1b26", "#ffffff", "--background", dark, *common), "#ffffff")
        self.assertEqual(self.run_shim("top", "44", "#1a1b26", "#ffffff", "--background", light, *common), "#000000")
        # Without a picture, or asked something it does not measure: upstream's own fallback, the
        # theme's text color.
        gone = os.path.join(self.tmp, "gone.jpg")
        self.assertEqual(self.run_shim("top", "44", "#1a1b26", "#ffffff", "--background", gone, *common), "#1a1b26")
        self.assertEqual(self.run_shim("left", "44", "#1a1b26", "#ffffff", "--background", dark, *common), "#1a1b26")
        self.assertEqual(self.run_shim("top", "x", "#1a1b26", "#ffffff", "--background", dark, *common), "#1a1b26")
        # The background it reads by default is the one shown: Omarchy's current/background link.
        cur = os.path.join(self.tmp, "home", ".local", "state", "omarchy", "current")
        os.makedirs(cur)
        os.symlink(dark, os.path.join(cur, "background"))
        self.assertEqual(self.run_shim("top", "44", "#000000", "#ffffff", *common), "#ffffff")

    def test_workspace_marks_follow_the_bars_foreground(self):
        # The workspace marks are omarkable's own module: they take the bar's foreground of the
        # moment (barForeground: white over a dark strip), not the theme's text color.
        qml = open(os.path.join(REPO, "rootfs", "config", "omarchy", "bar", "SwayWorkspaces.qml"), encoding="utf-8").read()
        self.assertRegex(qml, r"property color fg: bar \? bar\.barForeground")

    def test_logo_turns_white_with_the_bar(self):
        # The logo button is a black brand picture. Qt's software renderer on the tablet
        # (QT_QUICK_BACKEND=software) draws no shader effects, so a MultiEffect tint drew nothing:
        # over a dark strip the button shows a white copy of the mark instead, made once.
        Image = _pil()
        src = os.path.join(self.tmp, "mark.png")
        im = Image.new("RGBA", (64, 64), (0, 0, 0, 0))
        im.paste((0, 0, 0, 255), (10, 10, 54, 20))
        im.save(src)
        out = T.bar_mark(src)
        w = Image.open(out).convert("RGBA")
        self.assertEqual(w.getpixel((20, 15)), (255, 255, 255, 255))
        self.assertEqual(w.getpixel((5, 5))[3], 0)
        self.assertEqual(T.bar_mark(src), out)
        qml = open(os.path.join(REPO, "rootfs", "config", "omarchy", "bar", "OmarkableMenu.qml"), encoding="utf-8").read()
        self.assertIn('"omarkable-theme", "bar-mark"', qml)
        self.assertRegex(qml, r"bar\.barForeground")
        self.assertRegex(qml, r"source: root\.lightGlyphs && root\.markWhite \? root\.markWhite : root\.mark")
        self.assertNotIn("MultiEffect {", qml)


class UpstreamEnvironment(unittest.TestCase):
    def test_upstream_commands_get_omarchy_path(self):
        """omarchy-theme-set and its helpers read $OMARCHY_PATH (the templates in default/themed, the browser
        policy) and fail without it (theme-set.log: 'OMARCHY_PATH: unbound variable'), which left
        current/theme without btop.theme, foot.ini and shell.toml after a switch run from an agent's or a
        tool's shell. omarkable-theme exports its default for the commands it starts."""
        import subprocess
        env = {k: v for k, v in os.environ.items() if k != "OMARCHY_PATH"}
        code = ("import importlib.machinery, importlib.util, os, sys; sys.dont_write_bytecode = True; "
                "l = importlib.machinery.SourceFileLoader('t', sys.argv[1]); "
                "m = importlib.util.module_from_spec(importlib.util.spec_from_loader('t', l)); l.exec_module(m); "
                "print(os.environ.get('OMARCHY_PATH'))")
        r = subprocess.run([sys.executable, "-c", code, os.path.join(REPO, "rootfs", "bin", "omarkable-theme")],
                           env=env, capture_output=True, text=True, timeout=60)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(r.stdout.strip(), "/usr/share/omarchy")
        env["OMARCHY_PATH"] = "/opt/omarchy"
        r = subprocess.run([sys.executable, "-c", code, os.path.join(REPO, "rootfs", "bin", "omarkable-theme")],
                           env=env, capture_output=True, text=True, timeout=60)
        self.assertEqual(r.stdout.strip(), "/opt/omarchy", "a set OMARCHY_PATH must stay")


def bash4():
    """A bash of version 4 or newer (upstream's scripts use associative arrays; macOS's /bin/bash is 3.2)."""
    import subprocess
    for b in (os.environ.get("OMK_BASH"), "/opt/homebrew/bin/bash", "/usr/local/bin/bash", shutil.which("bash"), "/bin/bash"):
        if b and os.access(b, os.X_OK):
            r = subprocess.run([b, "-c", "echo ${BASH_VERSINFO[0]}"], capture_output=True, text=True)
            if r.returncode == 0 and r.stdout.strip().isdigit() and int(r.stdout) >= 4:
                return b
    return None


class UpstreamTemplates(unittest.TestCase):
    """Every app upstream themes gets a light, readable file from our palettes: omarchy-theme-set renders
    $OMARCHY_PATH/default/themed/*.tpl (btop, Neovim, gum, tmux's colors, Claude Code, the browser policy,
    GTK's light/dark choice, Qt's palette, ...) from the theme's colors.toml through omarchy-theme-color,
    so every value a template reads must resolve, the mode must be light (GTK prefer-light, Claude Code's
    and VS Code's light base), page fills flat white or black, and every text color readable on white
    (docs/app-integration.md)."""
    TOKEN = re.compile(r"\{\{\s*([^}]+?)\s*\}\}")
    FILLS = ("background", "bg", "selection", "selection_background", "color0")

    def setUp(self):
        if not os.path.isfile(os.path.join(UP, "bin", "omarchy-theme-color")):
            self.skipTest("upstream submodule not initialised")
        self.bash = bash4()
        if not self.bash:
            self.skipTest("no bash 4 or newer for upstream's omarchy-theme-color")

    def resolved(self, d, variant):
        import subprocess
        path = os.path.join(tempfile.mkdtemp(), "colors.toml")
        with open(path, "w") as f:
            f.write(T.colors_toml(d, variant, T.palette(d, variant)))
        r = subprocess.run([str(self.bash), os.path.join(UP, "bin", "omarchy-theme-color"), "--file", path, "--all"],
                           capture_output=True, text=True, env=dict(os.environ, OMARCHY_PATH=UP))
        self.assertEqual(r.returncode, 0, r.stderr)
        return dict(ln.split("\t", 1) for ln in r.stdout.splitlines() if "\t" in ln)

    def template_keys(self):
        keys = {}
        for p in sorted(glob_tpl()):
            want = set()
            with open(p) as f:
                text = f.read()
            for m in self.TOKEN.finditer(text):
                t = m.group(1).split()
                if t[0] in ("mix", "mix_strip", "mix_rgb"):
                    want.update(t[1:3])
                elif t[0] not in ("hypr_gradient", "gradient_start", "shell_gradient"):
                    want.add(re.sub(r"_(strip|rgb)$", "", t[0]))
            keys[os.path.basename(p)] = want
        return keys

    def test_every_template_value_resolves_light_and_readable(self):
        keys = self.template_keys()
        self.assertGreaterEqual(len(keys), 20, "upstream's themed templates not found")
        for tpl in ("btop.theme.tpl", "neovim.lua.tpl", "gum_env.lua.tpl", "chromium.theme.tpl", "claude.json.tpl"):
            self.assertIn(tpl, keys)
        for d in T.definitions():
            for v in ("paper", "color"):
                c = self.resolved(d, v)
                where = "%s %s" % (d["id"], v)
                self.assertEqual((c.get("mode"), c.get("theme_type")), ("light", "light"), where)
                self.assertEqual((c.get("background"), c.get("foreground")), ("#ffffff", "#000000"), where)
                for tpl, want in keys.items():
                    missing = sorted(k for k in want if k not in c)
                    self.assertEqual(missing, [], "%s: %s reads values our colors.toml does not give" % (where, tpl))
                for k, val in c.items():
                    if not re.fullmatch(r"#[0-9a-f]{6}", val):
                        continue
                    if k == "selection_foreground":   # text on the selection's black fill
                        self.assertEqual(val, "#ffffff", where)
                    elif k in self.FILLS or "background" in k or k.endswith("_bg"):
                        self.assertIn(val, ("#ffffff", "#000000"), "%s: %s %s is a tinted fill" % (where, k, val))
                    else:
                        floor = 3.0 if k == "accent" else 4.5
                        self.assertGreaterEqual(T.contrast(val, "#ffffff"), floor, "%s: text color %s %s" % (where, k, val))


class TmuxOnPaper(unittest.TestCase):
    """tmux's status line, session label, window list, messages and copy-mode selection: the theme's
    black on white with the accent for the current window, sourced after upstream's tmux.conf through
    /etc/tmux.conf's hooks (rootfs/config/tmux/tmux.conf)."""

    STYLE = re.compile(r"(?:fg|bg)=(#[0-9a-f]{6}|[a-z]+)")

    def setUp(self):
        if not os.path.isfile(os.path.join(UP, "themes", "kanagawa", "colors.toml")):
            self.skipTest("upstream submodule not initialised")

    def lines(self, d, v):
        return T.tmux_conf(T.palette(d, v), d, v)

    def test_every_theme_is_black_on_white_with_the_accent(self):
        for d in T.definitions():
            for v in ("paper", "color"):
                p = T.palette(d, v)
                text = self.lines(d, v)
                where = "%s %s" % (d["id"], v)
                self.assertIn('set -g status-style "bg=#ffffff,fg=#000000"', text, where)
                self.assertIn('set -g status-left "#[fg=#000000,bg=#ffffff,bold] [#S] #[nobold]"', text, where)
                self.assertIn('set -g window-status-format "#[fg=#000000,bg=#ffffff] #I:#W "', text, where)
                self.assertIn('set -g window-status-current-format "#[fg=%s,bg=#ffffff,bold,underscore] #I:#W "' % p["accent"], text, where)
                self.assertIn('set -g mode-style "bg=#000000,fg=#ffffff"', text, where)
                self.assertIn('set -g message-style "bg=#ffffff,fg=#000000,bold"', text, where)
                # No ANSI color names (upstream's blue and bright black are dark or gray on this palette).
                for line in text.splitlines()[1:]:
                    for c in self.STYLE.findall(line):
                        self.assertRegex(c, r"^#[0-9a-f]{6}$", "%s: %s" % (where, line))
                        floor = 3.0 if c == p["accent"] else (4.5 if c != "#ffffff" else 0)
                        if floor:
                            self.assertGreaterEqual(T.contrast(c, "#ffffff"), floor, "%s: %s" % (where, line))

    def test_etc_tmux_conf_sources_it_after_the_users_file(self):
        with open(os.path.join(REPO, "rootfs", "config", "tmux", "tmux.conf")) as f:
            conf = f.read()
        hooks = re.findall(r"^set-hook -g (\S+) 'source-file -q ~/.local/state/omarkable/theme/tmux.conf'$", conf, re.M)
        self.assertEqual(hooks, ["session-created", "client-attached"])
        with open(os.path.join(REPO, "rootfs", "setup-chroot.sh")) as f:
            self.assertIn('install -D -m 0644 "$S/config/tmux/tmux.conf" /etc/tmux.conf', f.read())

    def test_real_tmux_over_upstreams_config(self):
        """Upstream's tmux.conf at the pin in a private tmux server: the label and the selection are
        ours after a new session, after attaching and after prefix q; upstream's keys stay."""
        import subprocess
        tmux = shutil.which("tmux")
        upstream_conf = os.path.join(UP, "config", "tmux", "tmux.conf")
        if not tmux or not os.path.isfile(upstream_conf):
            self.skipTest("needs tmux and the upstream submodule")
        home = tempfile.mkdtemp(prefix="omk-tmux-")
        self.addCleanup(shutil.rmtree, home, True)
        os.makedirs(os.path.join(home, ".config", "tmux"))
        shutil.copy(upstream_conf, os.path.join(home, ".config", "tmux", "tmux.conf"))
        state = os.path.join(home, ".local", "state", "omarkable", "theme")
        os.makedirs(state)
        d = T.find_def("omarkable")
        old_state = T.STATE
        T.STATE = state
        try:
            text = self.lines(d, "color")
        finally:
            T.STATE = old_state
        with open(os.path.join(state, "tmux.conf"), "w") as f:
            f.write(text)
        env = dict(os.environ, HOME=home, TMUX_TMPDIR=home)
        env.pop("TMUX", None)
        sock = "omk-test-%d" % os.getpid()

        def t(*a):
            return subprocess.run([tmux, "-L", sock] + list(a), env=env, capture_output=True, text=True, timeout=10)

        self.addCleanup(t, "kill-server")
        etc = os.path.join(REPO, "rootfs", "config", "tmux", "tmux.conf")
        r = t("-f", etc, "-f", os.path.join(home, ".config", "tmux", "tmux.conf"), "new-session", "-d", "-s", "main", "sleep 60")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(t("show", "-gv", "status-left").stdout.strip(), "#[fg=#000000,bg=#ffffff,bold] [#S] #[nobold]")
        self.assertEqual(t("show", "-gv", "mode-style").stdout.strip(), "bg=#000000,fg=#ffffff")
        self.assertEqual(t("show", "-gv", "prefix").stdout.strip(), "C-Space")   # upstream's keys stay
        # prefix q: upstream's file again, then ours (the binding the theme file sets).
        self.assertIn("source-file -q", t("list-keys", "-T", "prefix", "q").stdout)
        t("source-file", os.path.join(home, ".config", "tmux", "tmux.conf"))
        self.assertEqual(t("show", "-gv", "status-left").stdout.strip(), "#[fg=black,bg=blue,bold] #S #[bg=default]")
        t("source-file", "-q", os.path.join(state, "tmux.conf"))
        self.assertEqual(t("show", "-gv", "status-left").stdout.strip(), "#[fg=#000000,bg=#ffffff,bold] [#S] #[nobold]")

    def test_sync_writes_the_file(self):
        self.assertIn('write(tmux_file, tmux_conf(p, d, variant or "paper"))', open(T.__file__).read())


class ThemeWalls(unittest.TestCase):
    """The operator, 2026-12-27: every theme shows Omarchy's own backgrounds in upstream's order with
    the theme's own picture first (Catppuccin's creature and Tokyo Night's included), one themed
    omarkable logo wallpaper last, short names ("omarkable 1", "Liftoff"), and a theme switch that
    puts the new background on the panel within seconds: everything is converted ahead of time
    (`backgrounds prebuild`, kicked at session start and by a pacman hook), a switch only points
    swaybg at a ready file, and a missing file shows the theme's paper color, never another picture."""

    FILES = {"catppuccin-latte/backgrounds/1-color-fade.webp": b"fade",
             "catppuccin-latte/backgrounds/omarchy.webp": b"latte-mark",
             "catppuccin/backgrounds/1-totoro.webp": b"totoro",
             "catppuccin/backgrounds/2-waves.webp": b"waves",
             "catppuccin/backgrounds/3-blue-eye.webp": b"eye",
             "catppuccin/backgrounds/omarchy.webp": b"mocha-mark",
             "tokyo-night/backgrounds/0-liftoff.webp": b"liftoff",
             "tokyo-night/backgrounds/1-winding-road.webp": b"road",
             "tokyo-night/backgrounds/6-oma-cityscape.jpg": b"city",
             "tokyo-night/backgrounds/omarchy.webp": b"tn-mark",
             "kanagawa/backgrounds/1-kanagawa.jpg": b"wave",
             "kanagawa/backgrounds/omarchy.webp": b"k-mark"}

    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.keep = (T.PACMAN_DB, T.PACMAN_CACHE, T.PACKAGED, T.BG_SRC, T.BG_HOME, T.OFFLINE, T.STATE, T.HOME,
                     T.USER_THEMES, T.OMARCHY_CURRENT, T.RUN)
        T.PACMAN_DB = os.path.join(self.tmp, "db")
        T.PACMAN_CACHE = os.path.join(self.tmp, "pkgcache")
        T.PACKAGED = os.path.join(self.tmp, "themes")
        T.BG_SRC = os.path.join(self.tmp, "src")
        T.BG_HOME = os.path.join(self.tmp, "bg")
        T.OFFLINE = True
        T.HOME = os.path.join(self.tmp, "home")
        T.STATE = os.path.join(T.HOME, "state")
        T.USER_THEMES = os.path.join(T.HOME, "themes")
        T.OMARCHY_CURRENT = os.path.join(T.HOME, "current")
        T.RUN = os.path.join(self.tmp, "run")
        for p in (T.PACMAN_CACHE, T.PACKAGED, T.RUN):
            os.makedirs(p)
        fake_package(T.PACMAN_DB, self.FILES)
        T._omarchy_pkg_cache.clear()
        self.defs = {d["id"]: d for d in T.definitions()}

    def tearDown(self):
        (T.PACMAN_DB, T.PACMAN_CACHE, T.PACKAGED, T.BG_SRC, T.BG_HOME, T.OFFLINE, T.STATE, T.HOME,
         T.USER_THEMES, T.OMARCHY_CURRENT, T.RUN) = self.keep
        T._omarchy_pkg_cache.clear()
        shutil.rmtree(self.tmp)

    def test_catppuccin_takes_upstream_latte_and_mocha_sets(self):
        # Ours is the only Catppuccin, so it shows upstream's catppuccin (Mocha) stills too: the
        # circle with the creature (1-totoro), which the theme starts on (the owner, 2026-12-27:
        # "on catpuccin, totoro should be default when that theme is selected, not color fade").
        # Upstream's still as it is comes first and is the default (dark purple field), then his light
        # version in plain gray (the owner, 2026-12-27: "make its default purple one main, second
        # would be gray version we create, former will look good once you implement white system bar
        # icons"), then Latte's own pictures, the rest of the Mocha set, the logo last.
        c = T.backgrounds(self.defs["catppuccin-latte"])
        self.assertEqual([b["stem"] for b in c], ["catppuccin-1-totoro", "catppuccin-1-totoro-light", "1-color-fade",
                                                  "omarchy", "catppuccin-2-waves", "catppuccin-3-blue-eye",
                                                  "catppuccin-omarchy", "omarkable"])
        self.assertEqual(c[0]["omarchy"], "catppuccin/1-totoro.webp")
        self.assertEqual(c[1]["omarchy"], "catppuccin/1-totoro.webp")
        import hashlib
        self.assertEqual(c[0]["sha256"], hashlib.sha256(b"totoro").hexdigest())
        self.assertEqual([b["title"] for b in c], ["Totoro", "Totoro light", "Color fade", "Omarchy", "Waves", "Blue eye",
                                                   "Omarchy 2", "omarkable"])
        self.assertFalse([k for k in c[0] if k.startswith("light")])  # the original as upstream made it
        self.assertEqual(c[1]["light"], "on")
        self.assertEqual(c[1]["light_tint"], 1.0)
        for k in ("light_ink", "light_mid", "light_paper"):
            r, g, b = T.hex_rgb(c[1][k])
            self.assertTrue(r == g == b, (k, c[1][k]))              # neutral gray, no hue
        self.assertEqual(c[4]["light"], "auto")                      # the waves keep the theme's tint
        self.assertEqual(T.bg_wanted(self.defs["catppuccin-latte"])["stem"], "catppuccin-1-totoro")
        self.assertTrue(c[-1].get("brandart"))
        # The cache prune keeps the extra set's originals and made files.
        cur = T.bg_file(self.defs["catppuccin-latte"], c[0], "color")
        os.makedirs(os.path.dirname(cur))
        for p in (cur, cur + ".key"):
            with open(p, "w") as f:
                f.write("x")
        T.bg_prune(list(self.defs.values()))
        self.assertTrue(os.path.exists(cur))

    def test_short_names(self):
        t = T.backgrounds(self.defs["tokyo-night"])
        self.assertEqual([b["title"] for b in t], ["Liftoff", "Winding road", "Oma cityscape", "Omarchy", "omarkable"])
        o = T.backgrounds(self.defs["omarkable"])
        self.assertEqual([b["title"] for b in o], ["omarkable %d" % (i + 1) for i in range(len(o))])
        self.assertEqual(o[0]["stem"], "1-paper-wink")
        for d in self.defs.values():
            for b in T.backgrounds(d):
                self.assertNotIn("brand", b["title"].lower(), (d["id"], b["title"]))
                self.assertLessEqual(len(b["title"]), 20, (d["id"], b["title"]))

    def test_every_theme_starts_on_its_own_picture_and_ends_with_the_logo(self):
        for tid, first in (("tokyo-night", "0-liftoff"), ("kanagawa", "1-kanagawa"),
                           ("catppuccin-latte", "catppuccin-1-totoro")):
            bgs = T.backgrounds(self.defs[tid])
            self.assertEqual(bgs[0]["stem"], first)
            self.assertEqual(T.bg_wanted(self.defs[tid])["stem"], first)
        for d in self.defs.values():
            bgs = T.backgrounds(d)
            if d["id"] == "omarkable":
                self.assertEqual(bgs[0]["stem"], "1-paper-wink")
                continue
            self.assertTrue(bgs[-1].get("brandart"), d["id"])
            self.assertEqual(sum(1 for b in bgs if T.bg_kind(b) in ("brand", "brandart")), 1, d["id"])

    def test_prune_keeps_made_files_while_the_package_list_cannot_be_read(self):
        # Mid-upgrade pacman's database entry is briefly gone: the list then falls back to the files
        # on disk, which full mode's slot leaves out, and the prune used to delete every made file.
        d = self.defs["kanagawa"]
        made = T.bg_file(d, T.backgrounds(d)[0], "paper")
        orig = os.path.join(T.BG_SRC, T.backgrounds(d)[0]["sha256"][:16] + ".jpg")
        for p in (made, made + ".key", orig):
            os.makedirs(os.path.dirname(p), exist_ok=True)
            with open(p, "w") as f:
                f.write("x")
        T.PACMAN_DB = os.path.join(self.tmp, "nodb")
        T._omarchy_pkg_cache.clear()
        T.bg_prune(list(self.defs.values()))
        for p in (made, made + ".key", orig):
            self.assertTrue(os.path.exists(p), p)

    def test_a_missing_chosen_file_shows_the_papers_color_not_another_picture(self):
        d = self.defs["kanagawa"]
        bgs = T.backgrounds(d)
        two = T.bg_file(d, bgs[1], "color")
        os.makedirs(os.path.dirname(two))
        with open(two, "w") as f:
            f.write("x")
        with open(two + ".key", "w") as f:
            f.write(T.bg_key(bgs[1], "color", "landscape") + "\n")
        self.assertEqual(T.bg_current(d, "color"), (None, None, None))
        self.assertEqual(T.bg_current(d, "color", fallback=True)[2], "omarchy")
        p = T.palette(d, "color")
        self.assertEqual(T.wallpaper_cmd(d, p, {}, True), "output * bg %s solid_color" % p["background"])
        self.assertEqual(T.wallpaper_cmd(d, p, {"wallpaper": two}, True), "output * bg %s fill #ffffff" % two)

    def test_switch_job_shows_the_chosen_background_before_anything_else(self):
        # The 1 to 2 minutes: the job after a switch drew the lock screens, waited for any other
        # background build, made the theme's whole set and only then showed the chosen picture.
        d = self.defs["tokyo-night"]
        calls = []
        keep = (T.bg_render, T.bg_ready, T.swap_in, T.draw_art, T.kick_prebuild, T.current_name, T.bg_lock, T.sync,
                T.link_backgrounds)
        try:
            T.bg_ready = lambda dd, bg, v, o="landscape": None
            T.bg_render = lambda dd, bg, v, o="landscape", fetch=True, wait=True: calls.append(("render", bg["stem"], v, o)) or "/x"
            T.swap_in = lambda dd, v, fallback=False: calls.append(("swap", v)) or True
            T.draw_art = lambda dd, v, name, p=None, src=None: calls.append(("art", name))
            T.kick_prebuild = lambda: calls.append(("kick",))
            T.current_name = lambda: d["folder"]
            T.bg_lock = None              # never waits for another build
            T.sync = lambda *a, **k: calls.append(("sync",))
            T.link_backgrounds = lambda *a: {}
            T.switch_job(d, "color")
        finally:
            (T.bg_render, T.bg_ready, T.swap_in, T.draw_art, T.kick_prebuild, T.current_name, T.bg_lock, T.sync,
             T.link_backgrounds) = keep
        self.assertEqual(calls[0], ("render", "0-liftoff", "color", "landscape"))
        self.assertEqual(calls[1], ("swap", "color"))
        self.assertEqual(sum(1 for c in calls if c[0] == "render"), 2, calls)   # the chosen one's two files only
        self.assertEqual(calls[-1], ("kick",))

    def test_prebuild_order_current_theme_and_chosen_pictures_first(self):
        os.makedirs(T.OMARCHY_CURRENT)
        with open(os.path.join(T.OMARCHY_CURRENT, "theme.name"), "w") as f:
            f.write("kanagawa-ink\n")
        defs = [self.defs[x] for x in ("omarkable", "catppuccin-latte", "kanagawa", "tokyo-night")]
        todo = [(d["id"], b["stem"], v, o) for d, b, v, o in T.bg_missing(defs, current_variant="color")]
        self.assertEqual(todo[0], ("kanagawa", "1-kanagawa", "color", "landscape"))
        firsts = [t for t in todo[:3]]
        self.assertIn(("catppuccin-latte", "catppuccin-1-totoro", "color", "landscape"), firsts)
        self.assertIn(("tokyo-night", "0-liftoff", "color", "landscape"), firsts)
        self.assertIn(("tokyo-night", "1-winding-road", "paper", "landscape"), todo)
        self.assertIn(("catppuccin-latte", "1-color-fade", "paper", "landscape"), todo)
        self.assertIn(("kanagawa", "1-kanagawa", "paper", "portrait"), todo)
        self.assertNotIn(("tokyo-night", "1-winding-road", "color", "portrait"), todo)
        self.assertEqual(len(todo), len(set(todo)))
        # omarkable's shipped brand wallpapers are never "missing" work.
        self.assertFalse([t for t in todo if t[0] == "omarkable" and t[1] != "1-paper-wink"])

    def test_kick_as_root_runs_the_prebuild_as_the_session_user(self):
        import pwd
        seen = {}

        class P:
            def __init__(self, argv, **kw):
                seen["argv"], seen["kw"] = argv, kw
        home = os.path.join(self.tmp, "omk")
        os.makedirs(home)
        run = os.path.join(self.tmp, "run1000")
        os.makedirs(run)
        keep = (T.subprocess.Popen, T.os.geteuid, T.pwd_entry, T.SESSION_RUN)
        try:
            T.subprocess.Popen = P
            T.os.geteuid = lambda: 0
            T.pwd_entry = lambda: pwd.struct_passwd(("omk", "x", 1000, 1000, "", home, "/bin/bash"))
            T.SESSION_RUN = run
            self.assertTrue(T.kick_prebuild())
        finally:
            (T.subprocess.Popen, T.os.geteuid, T.pwd_entry, T.SESSION_RUN) = keep
        self.assertEqual(seen["argv"][-2:], ["backgrounds", "prebuild"])
        env = seen["kw"]["env"]
        self.assertEqual((env["HOME"], env["USER"], env["XDG_RUNTIME_DIR"]), (home, "omk", run))
        self.assertTrue(seen["kw"].get("start_new_session"))
        self.assertTrue(callable(seen["kw"].get("preexec_fn")))

    def test_pacman_hook_converts_after_a_package_change(self):
        with open(os.path.join(REPO, "rootfs", "config", "pacman", "zz-omarkable-backgrounds.hook"), encoding="utf-8") as f:
            hook = f.read()
        for want in ("Operation = Install", "Operation = Upgrade", "Target = omarchy-themes-backgrounds",
                     "When = PostTransaction", "omarkable-theme backgrounds kick"):
            self.assertIn(want, hook)
        with open(os.path.join(REPO, "rootfs", "setup-chroot.sh"), encoding="utf-8") as f:
            self.assertIn('zz-omarkable-backgrounds.hook" /etc/pacman.d/hooks/zz-omarkable-backgrounds.hook', f.read())

    def test_session_start_kicks_the_prebuild_only_when_something_is_missing(self):
        kicked = []
        keep = (T.kick_prebuild, T.bg_missing)
        try:
            T.kick_prebuild = lambda: kicked.append(1) or True
            T.bg_missing = lambda defs, current_variant=None: []
            self.assertFalse(T.bg_kick_if_missing(list(self.defs.values())))
            T.bg_missing = lambda defs, current_variant=None: [("x",)]
            self.assertTrue(T.bg_kick_if_missing(list(self.defs.values())))
        finally:
            (T.kick_prebuild, T.bg_missing) = keep
        self.assertEqual(kicked, [1])
        with open(T.__file__, encoding="utf-8") as f:
            src = f.read()
        self.assertIn("bg_kick_if_missing(defs)", src.split("def install(", 1)[1].split("\ndef ", 1)[0])

    @unittest.skipUnless(shutil.which("rsvg-convert"), "rsvg-convert not installed")
    def test_prebuild_makes_every_file_and_resumes(self):
        Image = _pil()
        os.makedirs(T.BG_SRC)
        im = Image.new("RGB", (900, 600), (200, 180, 150))
        im.paste((30, 60, 160), (0, 0, 400, 600))
        src = os.path.join(self.tmp, "pic.png")
        im.save(src)
        sha = T._sha256(src)
        shutil.copy(src, os.path.join(T.BG_SRC, sha[:16] + ".png"))
        d = {"id": "test", "folder": "test-ink", "name": "Test", "upstream": "kanagawa", "background": [
            {"name": "one", "omarchy": "test/1-one.png", "sha256": sha},
            {"name": "two", "omarchy": "test/2-two.png", "sha256": sha}]}
        keep = (T.swap_in, T.source_colors)
        try:
            T.swap_in = lambda dd, v, fallback=False: False
            T.source_colors = lambda dd: keep[1](self.defs["kanagawa"])
            self.assertEqual(T.prebuild([d], jobs=1), 0)
            self.assertEqual(T.bg_missing([d], current_variant="color"), [])
            for v in ("paper", "color"):
                for bg in T.backgrounds(d)[:2]:
                    self.assertTrue(T.bg_ready(d, bg, v), (bg["stem"], v))
            t0 = os.path.getmtime(T.bg_ready(d, T.backgrounds(d)[1], "paper"))
            self.assertEqual(T.prebuild([d], jobs=1), 0)      # resumable: nothing made twice
            self.assertEqual(os.path.getmtime(T.bg_ready(d, T.backgrounds(d)[1], "paper")), t0)
        finally:
            (T.swap_in, T.source_colors) = keep


def glob_tpl():
    import glob
    return glob.glob(os.path.join(UP, "default", "themed", "*.tpl"))


if __name__ == "__main__":
    unittest.main(verbosity=1)

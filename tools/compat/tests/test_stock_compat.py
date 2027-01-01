#!/usr/bin/env python3
"""Tests of tools/compat/stock-compat.py and of the one list of engine entry points.

Run: python3 -m unittest tools.compat.tests.test_stock_compat   (from the repository root)

The release trees are synthetic (no reMarkable file is used): each test builds an old and a new
release folder and puts fake nm, readelf, dumpimage, dtc and dumpe2fs first on PATH, which answer
from small sidecar files the fixture writes, so the checks run the same on a Mac and on Linux.
"""
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import unittest

REPO = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", ".."))
TOOL = os.path.join(REPO, "tools", "compat", "stock-compat.py")

SYM_I = "_ZN13EPFramebuffer8instanceEv"
SYM_S3 = "_ZN13EPFramebuffer11swapBuffersE5QRect12EPScreenMode6QFlagsINS_10UpdateFlagEE"
SYM_S4 = "_ZN13EPFramebuffer11swapBuffersE5QRect13EPContentType12EPScreenMode6QFlagsINS_10UpdateFlagEE"
QT = ["_ZN6QImageC1EPhiixNS_6FormatEPFvPvES2_@@Qt_6", "_ZN6QImageC2EPhiixNS_6FormatEPFvPvES2_@@Qt_6",
      "_ZN16QCoreApplicationC1ERiPPci@@Qt_6",
      "_ZN16QCoreApplication13processEventsE6QFlagsIN10QEventLoop17ProcessEventsFlagEEi@@Qt_6", "qVersion@@Qt_6"]
FEATURES = ("has_journal ext_attr resize_inode dir_index filetype extent 64bit flex_bg sparse_super large_file "
            "huge_file dir_nlink extra_isize metadata_csum")

FAKES = {
    "nm": r'''#!/usr/bin/env python3
import sys
f = sys.argv[-1]
for s in open(f + ".syms").read().split():
    print("0000000000001000 T " + s)
''',
    "readelf": r'''#!/usr/bin/env python3
import sys, os
f = sys.argv[-1]
p = f + ".needed"
for n in (open(p).read().split() if os.path.exists(p) else []):
    print(" 0x0000000000000001 (NEEDED)             Shared library: [%s]" % n)
''',
    "dumpimage": r'''#!/usr/bin/env python3
import sys, json
a = sys.argv[1:]
fit = a[-1]
d = json.load(open(fit + ".json"))
if a[0] == "-l":
    for i, im in enumerate(d["images"]):
        print(" Image %d (%s)" % (i, im["name"]))
        print("  Type:         " + im["type"])
        print("  Compression:  uncompressed")
    sys.exit(0)
p = int(a[a.index("-p") + 1]); o = a[a.index("-o") + 1]
open(o, "w").write(d["images"][p]["data"])
''',
    "dtc": r'''#!/usr/bin/env python3
import sys
print(open(sys.argv[-1]).read())
''',
    "dumpe2fs": r'''#!/usr/bin/env python3
import sys
print("Filesystem features:      " + open(sys.argv[-1]).read().strip())
''',
}


def write(path, text, mode=0o644):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w") as f:
        f.write(text)
    os.chmod(path, mode)


def release(d, version="3.29.1.0", krel="6.12.49+git-imx8mm-ferrari-geadc2c7b4701", engine=(SYM_I, SYM_S3),
            engine_bytes="engine v1", kernel_text="Linux version 6.12.49", swupdate_args=None, model="reMarkable Ferrari"):
    r = os.path.join(d, "root")
    write(f"{r}/etc/os-release", f'NAME="Codex Linux"\nVERSION_ID=6.0.112\nIMG_VERSION="{version}"\n')
    write(f"{r}/lib/modules/{krel}/kernel/drivers/x.ko", "module x " + krel)
    write(f"{r}/lib/firmware/nxp/sd_w61x_v1.bin.se", "wifi fw")
    write(f"{r}/lib/firmware/tee.bin", "tee")
    fit = f"{r}/boot/fitImage"
    write(fit, "fit " + kernel_text)
    write(fit + ".json", json.dumps({"images": [
        {"name": "kernel-1", "type": "AArch64 Linux Kernel Image (uncompressed)", "data": kernel_text + " (gcc)\n"},
        {"name": "fdt-freescale_ferrari-rev-c.dtb", "type": "AArch64 Flat Device Tree",
         "data": f'/ {{\n\tmodel = "{model}";\n}};\n'}]}))
    write(f"{r}/boot/SRK_1_2_3_4_fuse.bin", "srk")
    lib = f"{r}/usr/lib/plugins/scenegraph/libqsgepaper.so"
    write(lib, engine_bytes)
    write(lib + ".syms", "\n".join(engine))
    write(lib + ".needed", "libQt6Core.so.6 libQt6Gui.so.6 libc.so.6")
    for q in ("libQt6Core.so.6.10.3", "libQt6Gui.so.6.10.3"):
        write(f"{r}/usr/lib/{q}", q)
        write(f"{r}/usr/lib/{q}.syms", "\n".join(QT))
    os.symlink("libQt6Core.so.6.10.3", f"{r}/usr/lib/libQt6Core.so.6")
    os.symlink("libQt6Gui.so.6.10.3", f"{r}/usr/lib/libQt6Gui.so.6")
    write(f"{r}/lib/systemd/system/xochitl.service", "[Service]\nExecStart=/usr/bin/xochitl\n")
    write(f"{r}/lib/systemd/system/swupdate.service", "[Service]\nExecStart=/usr/bin/swupdate.sh\n")
    write(f"{r}/usr/lib/swupdate/conf.d/09-swupdate-args", swupdate_args or
          'if [ "$rootfs" == root_a ]; then\n    selection="-e stable,copy2"\nelse\n    selection="-e stable,copy1"\nfi\n'
          'cat /sys/devices/platform/lpgpr/root_part\n')
    write(f"{r}/usr/bin/xochitl", "binary AutoUpdate BetaEnrolled")
    write(f"{r}/usr/share/remarkable/GAL3_x_TC.eink", "waveform")
    write(f"{r}/usr/sbin/homekey", "homekey")
    for t in ("mmc", "sha256sum", "dd", "mount", "umount", "systemctl", "sync", "chroot", "stat", "tar", "gunzip", "gzip",
              "mke2fs", "e2fsck", "dumpe2fs", "du", "df", "fuser", "swupdate", "strings"):
        write(f"{r}/usr/bin/{t}", "#!/bin/sh\n", 0o755)
    s = os.path.join(d, "swu")
    write(f"{s}/sw-description", 'device = "/dev/disk/by-partlabel/root_a";\ndevice = "/dev/disk/by-partlabel/root_b";\n')
    for n in ("preinstall.sh", "postinstall.sh", "update-bootloader.sh"):
        write(f"{s}/{n}", f"# {n}\n")
    write(f"{s}/imx-boot", "U-Boot 2025.04-gcaca3f2591c5 (Oct 27 2026)\n")
    write(os.path.join(d, "rootfs.ext4.verity"), FEATURES)


class StockCompat(unittest.TestCase):
    def setUp(self):
        self.t = tempfile.mkdtemp(prefix="omk-compat-test-")
        self.bin = os.path.join(self.t, "bin")
        for n, body in FAKES.items():
            write(os.path.join(self.bin, n), body.replace("/usr/bin/env python3", sys.executable), 0o755)
        self.old, self.new = os.path.join(self.t, "old"), os.path.join(self.t, "new")
        release(self.old)

    def tearDown(self):
        shutil.rmtree(self.t, ignore_errors=True)

    def run_tool(self, path_extra=True, hide=()):
        env = {k: v for k, v in os.environ.items() if k not in ("PYTHONPATH", "PYTHONHOME", "VIRTUAL_ENV")}
        b = self.bin
        if hide:
            b = os.path.join(self.t, "bin-partial")
            os.makedirs(b, exist_ok=True)
            for n in FAKES:
                if n not in hide and not os.path.exists(os.path.join(b, n)):
                    os.symlink(os.path.join(self.bin, n), os.path.join(b, n))
        # only the fakes and the basics: a real nm or dumpimage on the host must not answer
        env["PATH"] = b + os.pathsep + "/usr/bin:/bin"
        for real in ("nm", "readelf", "dumpimage", "dtc", "dumpe2fs"):
            if real in hide:
                env["PATH"] = b + os.pathsep + self.t  # nothing else: the tool must report unknown
        j = os.path.join(self.t, "out.json")
        p = subprocess.run([sys.executable, TOOL, "--old", self.old, "--new", self.new, "--repo", REPO, "--json", j],
                           capture_output=True, text=True, env=env)
        checks = {}
        if os.path.exists(j):
            with open(j) as f:
                checks = {c["name"]: c["verdict"] for c in json.load(f)["checks"]}
        return p.returncode, p.stdout + p.stderr, checks

    def test_same_release_passes(self):
        release(self.new)
        rc, out, v = self.run_tool()
        self.assertEqual(rc, 0, out)
        self.assertIn("COMPAT_RESULT=PASS", out)
        self.assertTrue(all(x == "same" for x in v.values()), v)

    def test_rebuilt_engine_with_the_same_entry_points_is_compatible(self):
        release(self.new, engine_bytes="engine v2")
        rc, out, v = self.run_tool()
        self.assertEqual(v["display-engine"], "compatible", out)
        self.assertEqual(rc, 0, out)

    def test_engine_with_the_older_overload_reads_as_abi_4(self):
        release(self.new, engine=(SYM_I, SYM_S4), engine_bytes="engine v2")
        rc, out, v = self.run_tool()
        self.assertIn("swapBuffers ABI: 3 -> 4", out)
        self.assertEqual(v["display-engine"], "device", out)
        self.assertEqual(rc, 1)

    def test_engine_without_swapbuffers_is_work(self):
        release(self.new, engine=(SYM_I,), engine_bytes="engine v3")
        rc, out, v = self.run_tool()
        self.assertEqual(v["display-engine"], "work", out)
        self.assertIn("COMPAT_RESULT=GAPS", out)
        self.assertEqual(rc, 1)

    def test_new_kernel_is_work_and_named(self):
        release(self.new, version="3.30.0.121", krel="6.18.37+git-imx8mm-ferrari-geeacdf30f024",
                kernel_text="Linux version 6.18.37")
        rc, out, v = self.run_tool()
        self.assertEqual(v["kernel"], "work", out)
        self.assertIn("a new kernel series", out)
        self.assertEqual(v["modules"], "compatible", out)
        self.assertEqual(rc, 1)

    def test_changed_ab_selection_is_work(self):
        release(self.new, swupdate_args='selection="-e stable,rootfs"\n')
        rc, out, v = self.run_tool()
        self.assertEqual(v["update-flow"], "work", out)

    def test_device_tree_without_the_model_is_work(self):
        release(self.new, model="Some Other Board")
        rc, out, v = self.run_tool()
        self.assertEqual(v["device-tree"], "work", out)

    def test_missing_tool_is_unknown_never_pass(self):
        release(self.new)
        rc, out, v = self.run_tool(hide=("dumpimage",))
        self.assertEqual(v["device-tree"], "unknown", out)
        self.assertEqual(rc, 1, out)

    def test_old_release_without_a_fitimage_is_reported_not_a_crash(self):
        release(self.new, version="3.30.0.121", krel="6.18.37+git-imx8mm-ferrari-geeacdf30f024",
                kernel_text="Linux version 6.18.37")
        os.remove(os.path.join(self.old, "root", "boot", "fitImage"))
        rc, out, v = self.run_tool()
        self.assertNotIn("Traceback", out)
        self.assertEqual(v.get("kernel"), "work", out)
        self.assertEqual(rc, 1, out)

    def test_bases_row_of_a_broken_extraction_is_not_a_crash(self):
        release(self.new)
        os.remove(os.path.join(self.new, "root", "usr", "lib", "plugins", "scenegraph", "libqsgepaper.so"))
        env = {k: v for k, v in os.environ.items() if k not in ("PYTHONPATH", "PYTHONHOME", "VIRTUAL_ENV")}
        env["PATH"] = self.bin + os.pathsep + "/usr/bin:/bin"
        p = subprocess.run([sys.executable, TOOL, "--old", self.old, "--new", self.new, "--repo", REPO, "--bases-row"],
                           capture_output=True, text=True, env=env)
        self.assertNotIn("Traceback", p.stdout + p.stderr)
        self.assertIn("stock-bases row: 3.29.1.0 6.12.49+git-imx8mm-ferrari-geadc2c7b4701 ", p.stdout)

    def test_not_a_release_folder_is_usage(self):
        p = subprocess.run([sys.executable, TOOL, "--old", self.old, "--new", os.path.join(self.t, "nothing")],
                           capture_output=True, text=True)
        self.assertEqual(p.returncode, 2)


class OneListOfEntryPoints(unittest.TestCase):
    """The bridge, the tablet-side installer and the host probe name the same engine entry points."""

    def test_installer_and_probe_use_the_bridge_symbols(self):
        src = open(os.path.join(REPO, "bridge", "src", "engine.c")).read()
        syms = dict(re.findall(r'#define (SYM_[A-Z0-9_]+) "([^"]+)"', src))
        inst = open(os.path.join(REPO, "full", "install-full.sh")).read()
        probe = open(os.path.join(REPO, "host", "remote", "probe.sh")).read()
        for key, var in (("SYM_INSTANCE", "OMK_SYM_INSTANCE"), ("SYM_SWAP3", "OMK_SYM_SWAP3"), ("SYM_SWAP4", "OMK_SYM_SWAP4")):
            m = re.search(rf"^{var}=(\S+)$", inst, re.M)
            self.assertIsNotNone(m, f"{var} missing in full/install-full.sh")
            self.assertEqual(m.group(1), syms[key], var)
            self.assertIn(syms[key], probe, f"host/remote/probe.sh lacks {key}")


if __name__ == "__main__":
    unittest.main()

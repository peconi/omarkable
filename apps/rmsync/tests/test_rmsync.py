#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Offline tests of omarkable-rmsync (apps/rmsync). No network, no tablet; rmapi is replaced by
tests/fake-rmapi and a fake cloud in a temporary folder.

  python3 apps/rmsync/tests/test_rmsync.py            (rendering and page tests skip without
                                                      rmscene/rmc; run them with the venv's python)
  OMK_RMSYNC_VENV=/path/to/venv python3 apps/rmsync/tests/test_rmsync.py
"""
import contextlib
import functools
import importlib.machinery
import importlib.util
import io
import json
import os
import shutil
import stat
import subprocess
import sys
import tempfile
import time
import unittest
import zipfile
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path

HERE = Path(__file__).resolve().parent
CLI = HERE.parent / "bin" / "omarkable-rmsync"
FAKE = HERE / "fake-rmapi"

try:
    import rmscene  # noqa: F401
    import rmc.exporters.svg  # noqa: F401
    HAVE_PAGES = True
except ImportError:
    HAVE_PAGES = False
HAVE_RSVG = shutil.which("rsvg-convert") is not None


def load(env: dict):
    """Import the CLI as a module with HOME and the XDG paths pointing into a temp folder."""
    saved = {k: os.environ.get(k) for k in env}
    os.environ.update(env)
    try:
        name = f"omk_rmsync_{abs(hash(tuple(sorted(env.items()))))}_{time.monotonic_ns()}"
        loader = importlib.machinery.SourceFileLoader(name, str(CLI))
        spec = importlib.util.spec_from_loader(name, loader)
        mod = importlib.util.module_from_spec(spec)
        loader.exec_module(mod)
        return mod
    finally:
        for k, v in saved.items():
            if v is None:
                os.environ.pop(k, None)
            else:
                os.environ[k] = v


def node(i, name, parent="", folder=False, modified="2026-12-24T10:00:00Z", version=1):
    return {"id": i, "name": name, "type": "CollectionType" if folder else "DocumentType",
            "version": version, "modifiedClient": modified, "currentPage": 0, "starred": False,
            "parent": parent, "tags": None}


ID = ["%08x-0000-4000-8000-%012x" % (n, n) for n in range(1, 20)]


class Base(unittest.TestCase):
    def setUp(self):
        self.t = Path(tempfile.mkdtemp(prefix="omk-rmsync-test-"))
        self.cloud = self.t / "cloud"
        (self.cloud / "docs").mkdir(parents=True)
        self.home = self.t / "home"
        self.home.mkdir()
        self.env = {"HOME": str(self.home), "XDG_CONFIG_HOME": str(self.home / ".config"),
                    "XDG_CACHE_HOME": str(self.home / ".cache"), "XDG_STATE_HOME": str(self.home / ".local/state"),
                    "OMK_RMSYNC_DIR": str(self.home / "reMarkable"), "OMK_RMSYNC_RMAPI": str(FAKE),
                    "OMK_FAKE_CLOUD": str(self.cloud), "OMK_RMSYNC_PAUSE": "0", "OMK_RMSYNC_HOST": "",
                    # no first sync started behind a test's back, no renice of the test runner
                    "OMK_RMSYNC_AUTOSYNC": "0", "OMK_RMSYNC_NICE": "0", "OMK_RMSYNC_SESSION_DELAY": "0"}
        self.m = load(self.env)
        self._old = {k: os.environ.get(k) for k in self.env}
        os.environ.update(self.env)

    def tearDown(self):
        for k, v in self._old.items():
            if v is None:
                os.environ.pop(k, None)
            else:
                os.environ[k] = v
        shutil.rmtree(self.t, ignore_errors=True)

    def run_cli(self, *argv, stdin=""):
        out, err = io.StringIO(), io.StringIO()
        old_stdin = sys.stdin
        sys.stdin = io.StringIO(stdin)
        try:
            with redirect_stdout(out), redirect_stderr(err):
                rc = self.m.main(list(argv))
        finally:
            sys.stdin = old_stdin
        return rc, out.getvalue(), err.getvalue()

    def calls(self):
        p = self.cloud / "calls.log"
        return p.read_text().splitlines() if p.exists() else []

    def pair(self):
        rc, out, err = self.run_cli("pair", "--code", "abcdefgh")
        self.assertEqual(rc, 0, err)

    def set_nodes(self, nodes):
        (self.cloud / "nodes.json").write_text(json.dumps(nodes))

    def add_notebook(self, i, strokes=1):
        if HAVE_PAGES:
            pages = [self.m.page_bytes([{"points": [[0, 100 * k], [100, 100 * k + 50]]} for k in range(strokes)])]
        else:
            pages = [b"not a real page"]
        docid, data = self.m.notebook_rmdoc("x", pages)
        data = data.replace(docid.encode(), i.encode())  # the fake cloud's id
        (self.cloud / "docs" / f"{i}.rmdoc").write_bytes(data)

    def add_pdf(self, i, ink=False):
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, "w") as z:
            z.writestr(f"{i}.content", json.dumps({"fileType": "pdf", "formatVersion": 2, "cPages": {"pages": [
                {"id": "p1", "idx": {"timestamp": "1:2", "value": "ba"}}]}}))
            z.writestr(f"{i}.metadata", json.dumps({"visibleName": "x", "type": "DocumentType"}))
            z.writestr(f"{i}.pdf", b"%PDF-1.4 fake\n")
            if ink and HAVE_PAGES:
                z.writestr(f"{i}/p1.rm", self.m.page_bytes([{"points": [[0, 0], [50, 50]]}]))
        (self.cloud / "docs" / f"{i}.rmdoc").write_bytes(buf.getvalue())


class TreeTests(Base):
    def test_paths_folders_duplicates_and_names(self):
        t = self.m.build_tree([
            node(ID[0], "Work", folder=True), node(ID[1], "Notes", ID[0]), node(ID[2], "Notes", ID[0]),
            node(ID[3], "a/b", ""), node(ID[4], ".hidden", ""), node(ID[5], "orphan", "gone-parent"),
            node(ID[6], "Deep", ID[0], folder=True), node(ID[7], "Page", ID[6])])
        self.assertEqual(t[ID[1]]["rel"], "Work/Notes")
        self.assertEqual(t[ID[2]]["rel"], f"Work/Notes ({ID[2][:8]})")
        self.assertEqual(t[ID[3]]["rel"], "a_b")
        self.assertEqual(t[ID[4]]["rel"], "_hidden")
        self.assertEqual(t[ID[5]]["rel"], "orphan")
        self.assertEqual(t[ID[7]]["rel"], "Work/Deep/Page")
        self.assertEqual(t[ID[7]]["path"], "/Work/Deep/Page")

    def test_page_order(self):
        c = {"cPages": {"pages": [
            {"id": "c", "idx": {"value": "bc"}}, {"id": "a", "idx": {"value": "ba"}},
            {"id": "gone", "idx": {"value": "bb"}, "deleted": {"timestamp": "1:9", "value": 1}},
            {"id": "b", "idx": {"value": "bb"}}]}}
        self.assertEqual(self.m.page_order(c, []), ["a", "b", "c"])
        self.assertEqual(self.m.page_order({"pages": ["x", "y"]}, []), ["x", "y"])
        self.assertEqual(self.m.page_order({}, ["q", "p"]), ["p", "q"])

    def test_idx_keys_sort_in_page_order(self):
        keys = [self.m._idx(n) for n in range(80)]
        self.assertEqual(keys, sorted(keys))
        self.assertEqual(len(set(keys)), 80)
        self.assertEqual(keys[:2], ["ba", "bb"])

    def test_redact(self):
        import base64
        part = lambda d: base64.urlsafe_b64encode(json.dumps(d).encode()).decode().rstrip("=")  # noqa: E731
        fake = f"{part({'alg': 'none'})}.{part({'sub': 'x' * 8})}.c2ln"  # built here, never a literal
        self.assertEqual(self.m.redact(f"user token {fake} and more"), "user token <token> and more")


def old_page(version, strokes):
    """A page as firmware before 3.0 wrote it (.lines version 3 or 5): strokes = [(pen, color, [(x, y), ...])]."""
    import struct
    out = f"reMarkable .lines file, version={version}".encode().ljust(43, b" ")
    out += struct.pack("<ii", 1, len(strokes))
    for pen, color, pts in strokes:
        out += struct.pack("<iiif", pen, color, 0, 2.0) + (struct.pack("<i", 0) if version == 5 else b"")
        out += struct.pack("<i", len(pts))
        for x, y in pts:
            out += struct.pack("<6f", x, y, 1.0, 0.0, 2.5, 0.5)
    return out


class OldPageTests(Base):
    """Pages from firmware before 3.0 (versions 3 and 5): a real account had 30 of them in 5
    documents, and every one of those documents failed to sync before this reader existed."""

    def test_version_5_and_3_pages_are_drawn(self):
        for v in (5, 3):
            svg = self.m.page_svg(old_page(v, [(2, 0, [(0, 0), (1404, 1872)]), (6, 0, [(5, 5)]),
                                               (5, 3, [(100, 100), (200, 100)]), (4, 0, [(700, 900)])]))
            self.assertEqual(svg.count("<polyline"), 3, v)          # the eraser stroke is not drawn
            self.assertIn('points="0.00,0.00 447.29,596.39"', svg)   # page corners map to the SVG corners
            self.assertIn('stroke-opacity="0.35"', svg)             # the highlighter
            self.assertIn('points="223.01,286.73 223.01,286.73"', svg)  # a single dot

    def test_truncated_old_page_fails_cleanly(self):
        data = old_page(5, [(2, 0, [(0, 0), (10, 10)])])
        with self.assertRaises(self.m.Fail):
            self.m.page_svg(data[:-7])

    def test_old_notebook_renders(self):
        docid, data = self.m.notebook_rmdoc("x", [old_page(5, [(2, 0, [(10, 10), (300, 400)])])])
        p = self.t / "old.rmdoc"
        p.write_bytes(data)
        files = self.m.render(p, self.t / "out" / "Old", keep_svg=True)
        self.assertIn("page-001.svg", [f.name for f in files])
        if HAVE_RSVG:
            self.assertTrue((self.t / "out" / "Old.pdf").read_bytes().startswith(b"%PDF"))


class PairTests(Base):
    def test_pair_stores_token_0600_and_never_prints_it(self):
        rc, out, err = self.run_cli("pair", "--code", "ABCDefgh")
        self.assertEqual(rc, 0, err)
        f = self.home / ".config/omarkable/rmsync/rmapi.conf"
        self.assertEqual(stat.S_IMODE(f.stat().st_mode), 0o600)
        self.assertEqual(stat.S_IMODE(f.parent.stat().st_mode), 0o700)
        token = f.read_text().split("devicetoken: ")[1].split()[0]
        self.assertNotIn(token, out + err)
        self.assertIn("my.remarkable.com/device/desktop/connect", out)
        self.assertTrue(self.m.paired())

    def test_bad_code_never_reaches_rmapi(self):
        rc, out, err = self.run_cli("pair", "--code", "abc123")
        self.assertEqual(rc, 1)
        self.assertIn("8 letters", err)
        self.assertEqual(self.calls(), [])

    def test_rejected_code(self):
        rc, out, err = self.run_cli("pair", "--code", "zzzzzzzz")
        self.assertEqual(rc, 1)
        self.assertFalse(self.m.paired())

    def test_host_is_remembered_and_shown(self):
        os.environ.pop("OMK_RMSYNC_HOST", None)
        rc, out, err = self.run_cli("pair", "--code", "abcdefgh", "--host", "http://127.0.0.1:3189/")
        self.assertEqual(rc, 0, err)
        self.assertEqual((self.home / ".config/omarkable/rmsync/host").read_text().strip(), "http://127.0.0.1:3189")
        self.assertIn("127.0.0.1:3189", out)

    def test_leaked_token_is_redacted(self):
        self.pair()
        os.environ["OMK_FAKE_LEAK"] = "1"
        self.set_nodes([node(ID[0], "Bad")])
        try:
            p = self.m.rmapi(["find", "/"])
        finally:
            os.environ.pop("OMK_FAKE_LEAK")
        self.assertIn("<token>", p.stderr)
        self.assertNotIn("eyJ", p.stderr)

    def test_not_paired(self):
        rc, out, err = self.run_cli("ls")
        self.assertEqual(rc, 1)
        self.assertIn("not paired", err)

    def test_slow_first_index_still_pairs(self):
        # Real account, first run: rmapi stores the token at once, then downloads the whole index
        # (169 s for 98 documents in 39 folders on a Paper Pro) before it prints anything. That is a pairing.
        # Margins sized for a loaded host: the fake rmapi needs up to a second just to start.
        os.environ["OMK_FAKE_SLOW"] = "12"
        self.m.COLD_TIMEOUT = 3
        t0 = time.monotonic()
        try:
            rc, out, err = self.run_cli("pair", "--code", "abcdefgh")
        finally:
            os.environ.pop("OMK_FAKE_SLOW")
        self.assertEqual(rc, 0, err)
        self.assertLess(time.monotonic() - t0, 10)
        self.assertIn("registered this device", out)
        self.assertIn("did not finish in 3 s", out)
        self.assertTrue(self.m.paired())

    def test_reasked_code_is_stopped(self):
        os.environ["OMK_FAKE_REASK"] = "1"
        self.m.PAIR_REGISTER_LIMIT = 3
        t0 = time.monotonic()
        try:
            rc, out, err = self.run_cli("pair", "--code", "abcdefgh")
        finally:
            os.environ.pop("OMK_FAKE_REASK")
        self.assertEqual(rc, 1)
        self.assertIn("asked for a code again", err)
        self.assertLess(time.monotonic() - t0, 10)
        self.assertFalse(self.m.paired())

    def test_cold_runs_get_the_long_limit(self):
        self.assertEqual(self.m.rmapi_limit(None), self.m.COLD_TIMEOUT)
        self.assertEqual(self.m.rmapi_limit(1800), max(1800, self.m.COLD_TIMEOUT))
        self.m.tree_cache().parent.mkdir(parents=True)
        self.m.tree_cache().write_text("{}")
        self.assertEqual(self.m.rmapi_limit(None), self.m.TIMEOUT)
        self.assertEqual(self.m.rmapi_limit(1800), 1800)


@unittest.skipUnless(HAVE_PAGES, "rmscene/rmc not importable (run with the venv's python)")
class PageTests(Base):
    def test_page_round_trip_and_notebook_archive(self):
        strokes = self.m.DEMO_STROKES["strokes"]
        data = self.m.page_bytes(strokes)
        self.assertTrue(data.startswith(b"reMarkable .lines file, version=6"))
        docid, z = self.m.notebook_rmdoc("My note", [data, data])
        p = self.t / "n.rmdoc"
        p.write_bytes(z)
        d = self.m.read_rmdoc(p)
        self.assertEqual(d["id"], docid)
        self.assertEqual(d["type"], "notebook")
        self.assertEqual(d["content"]["formatVersion"], 2)
        self.assertEqual(len(d["pages"]), 2)
        self.assertEqual(d["metadata"]["visibleName"], "My note")
        svg = self.m.page_svg(data)
        self.assertGreaterEqual(svg.count("<polyline") + svg.count("<path"), len(strokes))

    def test_bad_stroke_is_refused(self):
        with self.assertRaises(self.m.Fail):
            self.m.page_bytes([{"tool": "crayon", "points": [[0, 0], [1, 1]]}])
        with self.assertRaises(self.m.Fail):
            self.m.page_bytes([{"points": [[0, 0]]}])

    def test_render_notebook_and_pdf(self):
        self.add_notebook(ID[0], strokes=3)
        self.add_pdf(ID[1], ink=True)
        out = self.t / "out"
        files = self.m.render(self.cloud / "docs" / f"{ID[0]}.rmdoc", out / "Note", keep_svg=True)
        names = sorted(f.name for f in files)
        if HAVE_RSVG:
            self.assertIn("Note.pdf", names)
            self.assertTrue((out / "Note.pdf").read_bytes().startswith(b"%PDF"))
        self.assertIn("page-001.svg", names)
        files = self.m.render(self.cloud / "docs" / f"{ID[1]}.rmdoc", out / "Paper")
        names = sorted(f.name for f in files)
        self.assertIn("Paper.pdf", names)
        self.assertEqual((out / "Paper.pdf").read_bytes(), b"%PDF-1.4 fake\n")
        if HAVE_RSVG:
            self.assertIn("Paper.ink.pdf", names)

    def test_new_uploads_a_fresh_notebook(self):
        self.pair()
        rc, out, err = self.run_cli("new", "Hello pen", "--out", str(self.t / "keep.rmdoc"))
        self.assertEqual(rc, 0, err)
        puts = (self.cloud / "puts.log").read_text().splitlines()
        self.assertEqual(len(puts), 1)
        self.assertTrue(puts[0].endswith("Hello pen.rmdoc"))
        up = self.cloud / "put-Hello pen.rmdoc"
        d = self.m.read_rmdoc(up)
        self.assertEqual(len(d["rm"]), 1)
        self.assertEqual(d["metadata"]["visibleName"], "Hello pen")
        self.assertTrue((self.t / "keep.rmdoc").exists())


class SyncTests(Base):
    def setUp(self):
        super().setUp()
        self.pair()
        self.set_nodes([node(ID[0], "Work", folder=True), node(ID[1], "Note", ID[0]), node(ID[2], "Paper")])
        if HAVE_PAGES:
            self.add_notebook(ID[1])
        else:   # without rmscene a notebook cannot be drawn; a PDF needs no drawing
            self.add_pdf(ID[1])
        self.add_pdf(ID[2])
        self.mirror = self.home / "reMarkable"

    def gets(self):
        return [c for c in self.calls() if " get " in f" {c} "]

    def test_incremental_moves_removals_and_rate_limit(self):
        rc, out, err = self.run_cli("sync")
        self.assertEqual(rc, 0, out + err)
        self.assertEqual(len(self.gets()), 2)
        self.assertTrue((self.mirror / "Paper.pdf").exists())
        if HAVE_PAGES and HAVE_RSVG:
            self.assertTrue((self.mirror / "Work/Note.pdf").exists())
        # Within the minimum interval a plain sync asks the cloud nothing.
        n = len(self.calls())
        rc, out, err = self.run_cli("sync")
        self.assertEqual(rc, 0)
        self.assertIn("next sync allowed", out)
        self.assertEqual(len(self.calls()), n)
        # A forced rerun lists the cloud once and downloads nothing.
        rc, out, err = self.run_cli("sync", "--force")
        self.assertEqual(rc, 0, err)
        self.assertIn("nothing to transfer", out)
        self.assertEqual(len(self.calls()), n + 1)
        self.assertEqual(len(self.gets()), 2)
        # A changed document is downloaded again; a renamed one is moved without a download.
        self.set_nodes([node(ID[0], "Work", folder=True), node(ID[1], "Note", ID[0], modified="2026-12-25T09:00:00Z", version=2),
                        node(ID[2], "Paper 2")])
        rc, out, err = self.run_cli("sync", "--force")
        self.assertEqual(rc, 0, err)
        self.assertEqual(len(self.gets()), 3)
        self.assertIn("moved   /Paper 2", out)
        self.assertTrue((self.mirror / "Paper 2.pdf").exists())
        self.assertFalse((self.mirror / "Paper.pdf").exists())
        # Removed in the cloud: our unchanged file goes; a file the user edited is kept aside.
        (self.mirror / "Paper 2.pdf").write_bytes(b"my edits")
        self.set_nodes([node(ID[0], "Work", folder=True), node(ID[1], "Note", ID[0], modified="2026-12-25T09:00:00Z", version=2)])
        rc, out, err = self.run_cli("sync", "--force")
        self.assertEqual(rc, 0, err)
        self.assertFalse((self.mirror / "Paper 2.pdf").exists())
        self.assertEqual((self.mirror / ".rmsync-removed/Paper 2.pdf").read_bytes(), b"my edits")
        st = json.loads((self.home / ".local/state/omarkable/rmsync/state.json").read_text())
        self.assertEqual(sorted(st["docs"]), [ID[1]])

    def test_dry_run_writes_nothing(self):
        rc, out, err = self.run_cli("sync", "--dry-run")
        self.assertEqual(rc, 0, err)
        self.assertIn("would new: /Work/Note", out)
        self.assertEqual(self.gets(), [])
        self.assertFalse(self.mirror.exists())

    def test_put_refuses_other_files_and_never_forces(self):
        f = self.t / "notes.txt"
        f.write_text("x")
        rc, out, err = self.run_cli("put", str(f))
        self.assertEqual(rc, 1)
        pdf = self.t / "paper.pdf"
        pdf.write_bytes(b"%PDF-1.4\n")
        rc, out, err = self.run_cli("put", str(pdf), "Work")
        self.assertEqual(rc, 0, err)
        last = [c for c in self.calls() if " put " in f" {c} "][-1]
        self.assertNotIn("--force", last)
        self.assertTrue(last.endswith("paper.pdf Work"))

    def test_ls_and_get_by_path(self):
        rc, out, err = self.run_cli("ls", "/")
        self.assertEqual(rc, 0, err)
        self.assertIn("Work/", out)
        rc, out, err = self.run_cli("get", "/Paper", "--out", str(self.t / "got"))
        self.assertEqual(rc, 0, err)
        self.assertTrue((self.t / "got" / "Paper.pdf").exists())
        rc, out, err = self.run_cli("get", "/Nope")
        self.assertEqual(rc, 1)


    def test_tui_opens_the_picked_file_and_syncs(self):
        rc, out, err = self.run_cli("sync")
        self.assertEqual(rc, 0, err)
        script = self.t / "fzf-script"
        script.write_text("enter\nesc\n")
        opener = self.t / "opener"
        opener.write_text("#!/bin/sh\necho \"$1\" >> \"$0.log\"\n")
        opener.chmod(0o755)
        os.environ.update(OMK_RMSYNC_FZF=str(HERE / "fake-fzf"), OMK_FAKE_FZF_SCRIPT=str(script),
                          OMK_RMSYNC_OPENER=str(opener))
        try:
            rc, out, err = self.run_cli("tui")
            for _ in range(50):   # the opener runs detached
                if Path(str(opener) + ".log").exists():
                    break
                time.sleep(0.1)
        finally:
            for k in ("OMK_RMSYNC_FZF", "OMK_FAKE_FZF_SCRIPT", "OMK_RMSYNC_OPENER"):
                os.environ.pop(k, None)
        self.assertEqual(rc, 0, err)
        shown = Path(str(script) + ".rows").read_text()
        self.assertIn("/Paper", shown)
        self.assertIn("/Work/Note", shown)
        opened = Path(str(opener) + ".log").read_text().strip()
        self.assertTrue(opened.startswith(str(self.mirror)), opened)


# ---------------------------------------------------------------------------------------------
# in-place writes, against a fake sync 1.5 server (blobs, root pointer with generation check)

class FakeSync:
    """The sync 1.5 subset an in-place write uses, strict where the real cloud may be: uploads
    must carry a correct crc32c header, file blobs must match their hash, the root swap answers
    412 when the generation moved. on_put (after a blob upload) and on_swap (before a root swap)
    let a test act as another device at exactly that moment."""

    def __init__(self, m):
        from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
        import base64
        import threading
        self.m, self.blobs, self.root, self.log = m, {}, ("", 0), []
        self.on_put = self.on_swap = None
        fake = self

        class H(BaseHTTPRequestHandler):
            def log_message(self, *args):
                pass

            def send(self, code, body=b"", ctype="application/json"):
                self.send_response(code)
                self.send_header("Content-Type", ctype)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def body(self):
                return self.rfile.read(int(self.headers.get("Content-Length") or 0))

            def do_POST(self):
                self.body()
                if self.path == "/token/json/2/user/new":
                    part = lambda d: base64.urlsafe_b64encode(json.dumps(d).encode()).decode().rstrip("=")  # noqa: E731
                    return self.send(200, f"{part({'alg': 'none'})}.{part({'exp': int(time.time()) + 3600})}.c2ln".encode(),
                                     "text/plain")
                self.send(404)

            def do_GET(self):
                fake.log.append(("GET", self.path, self.headers.get("rm-filename")))
                if not self.headers.get("Authorization", "").startswith("Bearer "):
                    return self.send(401)
                if self.path == "/sync/v4/root":
                    return self.send(200, json.dumps({"hash": fake.root[0], "generation": fake.root[1],
                                                      "schemaVersion": 4}).encode())
                h = self.path.rsplit("/", 1)[-1]
                if self.path.startswith("/sync/v3/files/") and h in fake.blobs:
                    return self.send(200, fake.blobs[h], "application/octet-stream")
                self.send(404)

            def do_PUT(self):
                data = self.body()
                name = self.headers.get("rm-filename", "")
                fake.log.append(("PUT", self.path, name))
                if not self.headers.get("Authorization", "").startswith("Bearer "):
                    return self.send(401)
                crc = base64.b64encode(fake.m.crc32c(data).to_bytes(4, "big")).decode()
                if self.headers.get("x-goog-hash") != "crc32c=" + crc:
                    return self.send(400)
                if self.path == "/sync/v3/root":
                    j = json.loads(data)
                    if fake.on_swap:
                        hook, fake.on_swap = fake.on_swap, None
                        hook()
                    if j["generation"] != fake.root[1]:
                        return self.send(412)
                    if j["hash"] not in fake.blobs:
                        return self.send(400)
                    fake.root = (j["hash"], fake.root[1] + 1)
                    return self.send(200, json.dumps({"hash": j["hash"], "generation": fake.root[1]}).encode())
                h = self.path.rsplit("/", 1)[-1]
                if not self.path.startswith("/sync/v3/files/"):
                    return self.send(404)
                if (not name.endswith(".docSchema") or name == "root.docSchema") and fake.m.sha256(data) != h:
                    return self.send(400)
                fake.blobs[h] = data
                if fake.on_put:
                    hook, fake.on_put = fake.on_put, None
                    hook(name)
                self.send(200)

        self.httpd = ThreadingHTTPServer(("127.0.0.1", 0), H)
        self.url = f"http://127.0.0.1:{self.httpd.server_address[1]}"
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()

    def close(self):
        self.httpd.shutdown()
        self.httpd.server_close()

    def set_docs(self, docs):
        """Replace the cloud's state the way a device's sync does: blobs, indexes, a new root."""
        entries = []
        for docid, files in docs.items():
            for data in files.values():
                self.blobs[self.m.sha256(data)] = data
            idx, h, size = self.m.doc_index(files)
            self.blobs[h] = idx
            entries.append(self.m.IdxEntry(h, "0", docid, len(files), size))
        data, rh = self.m.root_index(entries)
        self.blobs[rh] = data
        self.root = (rh, self.root[1] + 1)

    def docs(self):
        out = {}
        for e in self.m.parse_index(self.blobs[self.root[0]])[1]:
            files = self.m.parse_index(self.blobs[e.hash])[1]
            out[e.id] = {f.id: self.blobs[f.hash] for f in files}
        return out

    def doc_hash(self, docid):
        return next(e.hash for e in self.m.parse_index(self.blobs[self.root[0]])[1] if e.id == docid)

    def puts(self):
        return [x for x in self.log if x[0] == "PUT"]


def plain_doc(i, name, parent=""):
    """A document without pages (metadata, content, pagedata): enough for names and folders."""
    return {f"{i}.metadata": json.dumps({"createdTime": "1", "lastModified": "1766000000000", "parent": parent,
                                         "pinned": False, "type": "DocumentType", "visibleName": name}, indent=4).encode(),
            f"{i}.content": json.dumps({"fileType": "notebook", "formatVersion": 2, "cPages": {"pages": []},
                                        "pages": []}, indent=4).encode(),
            f"{i}.pagedata": b""}


def folder_doc(i, name):
    return {f"{i}.metadata": json.dumps({"parent": "", "type": "CollectionType", "visibleName": name}).encode(),
            f"{i}.content": b"{}"}


class WriteTests(Base):
    """append-page, add-layer, rename, move, restore and write-back against FakeSync."""

    def setUp(self):
        super().setUp()
        self.fake = FakeSync(self.m)
        self.addCleanup(self.fake.close)
        os.environ["OMK_RMSYNC_HOST"] = self.fake.url
        self.pair()
        self.doc, self.other, self.folder = ID[0], ID[1], ID[2]
        self.fake.set_docs({self.doc: self.notebook(self.doc, "omarkable test"),
                            self.other: plain_doc(self.other, "someone else"),
                            self.folder: folder_doc(self.folder, "Work")})
        self.set_nodes([node(self.doc, "omarkable test"), node(self.other, "someone else"),
                        node(self.folder, "Work", folder=True)])

    def notebook(self, i, name):
        if HAVE_PAGES:
            docid, z = self.m.notebook_rmdoc(name, [self.m.page_bytes(self.m.DEMO_STROKES["strokes"])])
        else:
            return plain_doc(i, name)
        with zipfile.ZipFile(io.BytesIO(z)) as zf:
            return {n.replace(docid, i): zf.read(n) for n in zf.namelist()}

    def meta(self, i):
        return json.loads(self.fake.docs()[i][f"{i}.metadata"])

    def backups(self):
        return sorted((self.home / ".local/share/omarkable/rmsync/backups").glob("*/*/backup.json"))

    def test_crc32c_and_indexes(self):
        self.assertEqual(self.m.crc32c(b"123456789"), 0xE3069283)   # the CRC-32C check value
        files = {"b.metadata": b"x", "a.content": b"yy"}
        idx, h, size = self.m.doc_index(files)
        schema, ents = self.m.parse_index(idx)
        self.assertEqual((schema, [e.id for e in ents], size), ("3", ["a.content", "b.metadata"], 3))
        self.assertEqual(self.m.index_hash(schema, idx, ents), h)
        data, rh = self.m.root_index([self.m.IdxEntry("ab" * 32, "0", "z", 1, 5), self.m.IdxEntry("cd" * 32, "0", "a", 2, 7)])
        self.assertEqual(data.decode().splitlines()[:3], ["4", "0:.:2:12", "cd" * 32 + ":0:a:2:7"])
        self.assertEqual(self.m.index_hash("4", data, []), rh)

    def test_rename_backup_restore(self):
        before = self.fake.docs()[self.doc]
        h0, g0 = self.fake.doc_hash(self.doc), self.fake.root[1]
        rc, out, err = self.run_cli("rename", "/omarkable test", "omarkable test 2")
        self.assertEqual(rc, 0, err)
        self.assertEqual(self.meta(self.doc)["visibleName"], "omarkable test 2")
        self.assertEqual(self.fake.root[1], g0 + 1)
        self.assertIn("byte for byte", out)
        self.assertEqual(self.meta(self.other)["visibleName"], "someone else")
        (b,) = self.backups()
        info = json.loads(b.read_text())
        self.assertEqual(info["result"], "written")
        self.assertEqual(self.m._read_tree(b.parent / "files"), before)        # every file, as it was
        self.assertEqual(stat.S_IMODE(b.parent.stat().st_mode), 0o700)
        rc, out, err = self.run_cli("restore", str(b.parent))
        self.assertEqual(rc, 0, err)
        self.assertEqual(self.fake.docs()[self.doc], before)
        self.assertEqual(self.fake.doc_hash(self.doc), h0)

    def test_concurrent_change_to_the_same_document_aborts_and_keeps_both(self):
        before = self.fake.docs()

        def tablet(name):   # the tablet syncs its own rename while our upload is under way
            docs = self.fake.docs()
            meta = json.loads(docs[self.doc][f"{self.doc}.metadata"])
            meta["visibleName"] = "renamed on the tablet"
            docs[self.doc][f"{self.doc}.metadata"] = json.dumps(meta).encode()
            self.fake.set_docs(docs)
        self.fake.on_put = tablet
        rc, out, err = self.run_cli("rename", self.doc, "ours")
        self.assertEqual(rc, 1, out)
        self.assertIn("nothing was overwritten", err)
        self.assertEqual(self.meta(self.doc)["visibleName"], "renamed on the tablet")   # the tablet's version stays
        self.assertEqual([x for x in self.fake.puts() if x[1] == "/sync/v3/root"], [])     # no swap was even tried
        (b,) = self.backups()
        self.assertEqual(json.loads(b.read_text())["result"], "conflict")
        self.assertEqual(self.m._read_tree(b.parent / "files"), before[self.doc])           # the version before
        edited = json.loads(self.m._read_tree(b.parent / "edited/files")[f"{self.doc}.metadata"])
        self.assertEqual(edited["visibleName"], "ours")                                      # and our edit

    def test_change_to_another_document_is_rebased(self):
        def tablet(name):
            docs = self.fake.docs()
            docs[self.other][f"{self.other}.pagedata"] = b"Blank\n"
            self.fake.set_docs(docs)
        self.fake.on_put = tablet
        rc, out, err = self.run_cli("rename", self.doc, "ours")
        self.assertEqual(rc, 0, err)
        docs = self.fake.docs()
        self.assertEqual(self.meta(self.doc)["visibleName"], "ours")
        self.assertEqual(docs[self.other][f"{self.other}.pagedata"], b"Blank\n")   # the other change survives

    def test_root_moved_at_the_swap_is_retried(self):
        def tablet():
            docs = self.fake.docs()
            docs[self.other][f"{self.other}.pagedata"] = b"Blank\n"
            self.fake.set_docs(docs)
        self.fake.on_swap = tablet
        rc, out, err = self.run_cli("rename", self.doc, "ours")
        self.assertEqual(rc, 0, err)
        self.assertEqual(len([x for x in self.fake.puts() if x[1] == "/sync/v3/root"]), 2)   # 412, then the swap
        self.assertEqual(self.meta(self.doc)["visibleName"], "ours")
        self.assertEqual(self.fake.docs()[self.other][f"{self.other}.pagedata"], b"Blank\n")

    def test_allowlist_refuses_every_other_document(self):
        os.environ["OMK_RMSYNC_EDIT_ALLOW"] = "omarkable test"
        try:
            g0 = self.fake.root[1]
            rc, out, err = self.run_cli("rename", "/someone else", "x")
            self.assertEqual(rc, 1)
            self.assertIn("not in OMK_RMSYNC_EDIT_ALLOW", err)
            self.assertNotIn("someone else", out + err)          # never the other document's title
            rc, out, err = self.run_cli("move", "/omarkable test", "/Work")
            self.assertEqual(rc, 0, err)                         # the allowed one still works
            self.assertEqual(self.meta(self.doc)["parent"], self.folder)
            self.assertEqual(self.fake.root[1], g0 + 1)
            self.assertEqual(len(self.backups()), 1)
        finally:
            os.environ.pop("OMK_RMSYNC_EDIT_ALLOW")

    def test_folders_are_never_edited(self):
        rc, out, err = self.run_cli("rename", self.folder, "x")
        self.assertEqual(rc, 1)
        self.assertEqual(self.fake.puts(), [])

    @unittest.skipUnless(HAVE_PAGES, "rmscene not importable")
    def test_append_page_and_add_layer(self):
        old = self.fake.docs()[self.doc]
        (page1,) = [n for n in old if n.endswith(".rm")]
        s = self.t / "s.json"
        s.write_text(json.dumps({"strokes": [{"tool": "ballpoint", "color": "blue", "points": [[0, 0], [300, 400]]}]}))
        rc, out, err = self.run_cli("append-page", "/omarkable test")
        self.assertEqual(rc, 0, err)
        rc, out, err = self.run_cli("add-layer", "/omarkable test", "--page", "1", "--strokes", str(s))
        self.assertEqual(rc, 0, err)
        new = self.fake.docs()[self.doc]
        content = json.loads(new[f"{self.doc}.content"])
        self.assertEqual(len(self.m.page_order(content, [])), 2)
        self.assertEqual(content["pageCount"], 2)
        self.assertEqual(new[f"{self.doc}.pagedata"], b"Blank\nBlank\n")
        self.assertEqual(content["pages"], self.m.page_order(content, []))
        self.assertIn(self.m.author_id(), [u["first"] for u in content["cPages"]["uuids"]])
        # every block of the original page is still there, byte for byte and in order
        o, n = old[page1], new[page1]
        oblocks = [o[s:e] for s, e, t in self.m.rm_blocks(o) if t != 0x09]
        nblocks = [n[s:e] for s, e, t in self.m.rm_blocks(n)]
        it = iter(nblocks)
        self.assertTrue(all(any(b == x for x in it) for b in oblocks))
        from rmscene import read_tree
        groups = list(read_tree(io.BytesIO(n)).root.children.values())
        self.assertEqual([g.label.value for g in groups], ["Layer 1", "omarkable"])
        self.assertEqual([len(list(g.children.values())) for g in groups], [4, 1])
        self.assertEqual(len(self.backups()), 2)

    @unittest.skipUnless(HAVE_PAGES, "rmscene not importable")
    def test_add_layer_to_a_page_with_text_and_twice(self):
        from rmscene import read_tree, simple_text_document
        from rmscene.scene_stream import write_blocks
        buf = io.BytesIO()
        write_blocks(buf, list(simple_text_document("typed on the tablet")), options={"version": "3.1"})
        page = buf.getvalue()
        me = self.m.author_id()
        one = self.m.add_layer(page, [{"points": [[0, 0], [10, 10]]}], me)
        two = self.m.add_layer(one, [{"points": [[5, 5], [9, 9]]}, {"points": [[1, 1], [2, 2]]}], me)
        tree = read_tree(io.BytesIO(two))
        self.assertIn("typed on the tablet", "".join(str(v) for v in tree.root_text.items.values()))
        self.assertEqual([g.label.value for g in tree.root.children.values()][-2:], ["omarkable", "omarkable"])
        self.assertTrue(two.startswith(one[:40]))
        with self.assertRaises(self.m.Fail):
            self.m.add_layer(old_page(5, [(2, 0, [(0, 0), (1, 1)])]), [{"points": [[0, 0], [1, 1]]}], me)

    @unittest.skipUnless(HAVE_PAGES, "rmscene not importable")
    def test_tui_write_mode_lists_notebooks_and_opens_the_pen_app(self):
        st = self.home / ".local/state/omarkable/rmsync/state.json"
        st.parent.mkdir(parents=True, exist_ok=True)
        st.write_text(json.dumps({"version": 1, "host": self.fake.url, "last_sync": 0, "last_attempt": 0, "docs": {
            self.doc: {"path": "/omarkable test", "type": "notebook", "files": {"omarkable test.pdf": "x"}},
            self.other: {"path": "/a paper", "type": "pdf", "files": {"a paper.pdf": "y"}}}}))
        script, app = self.t / "fzf-script", self.t / "pen-app"
        script.write_text("enter\nesc\n")
        app.write_text(f"#!{sys.executable}\nimport gzip, sys\np = sys.argv[1]\nopen(p + '.seen', 'w').write(p)\n"
                       "x = gzip.decompress(open(p, 'rb').read()).decode().replace('<layer>\\n</layer>', "
                       "'<layer><stroke tool=\"pen\" color=\"#000000ff\" width=\"1.41\">1 1 50 50</stroke></layer>')\n"
                       "open(p, 'wb').write(gzip.compress(x.encode()))\n")
        app.chmod(0o755)
        os.environ.update(OMK_RMSYNC_FZF=str(HERE / "fake-fzf"), OMK_FAKE_FZF_SCRIPT=str(script), OMK_RMSYNC_PEN_APP=str(app))
        try:
            rc, out, err = self.run_cli("tui", "--write", stdin="1\n\n")
        finally:
            for k in ("OMK_RMSYNC_FZF", "OMK_FAKE_FZF_SCRIPT", "OMK_RMSYNC_PEN_APP"):
                os.environ.pop(k, None)
        self.assertEqual(rc, 0, err)
        shown = Path(str(script) + ".rows").read_text()
        self.assertIn("/omarkable test", shown)
        self.assertNotIn("/a paper", shown)                      # notebooks only
        (d,) = (self.home / ".local/share/omarkable/rmsync/edits").iterdir()
        self.assertTrue((d / "page.xopp.seen").exists())        # the pen app got the page
        self.assertIn("1 stroke for page 1", out)
        self.assertIn("add --yes", err)                          # no terminal here, so nothing was written

    def _tui_state(self, docs):
        st = self.home / ".local/state/omarkable/rmsync/state.json"
        st.parent.mkdir(parents=True, exist_ok=True)
        st.write_text(json.dumps({"version": 1, "host": self.fake.url, "last_sync": 0, "last_attempt": 0,
                                  "docs": docs}))

    def _tui(self, steps, stdin, **env):
        script = self.t / "fzf-script"
        script.write_text(steps)
        env = dict(OMK_RMSYNC_FZF=str(HERE / "fake-fzf"), OMK_FAKE_FZF_SCRIPT=str(script), **env)
        os.environ.update(env)
        try:
            return self.run_cli("tui", stdin=stdin)
        finally:
            for k in env:
                os.environ.pop(k, None)

    @unittest.skipUnless(HAVE_PAGES, "rmscene not importable")
    def test_ctrl_e_writes_without_an_rmapi_listing(self):
        # The TUI knows the notebook's id, so ctrl-e needs only the sync API: no rmapi run (on
        # 2026-12-29 its `rmapi -json find /` was what failed off the home network, and ctrl-e with it)
        self._tui_state({self.doc: {"path": "/omarkable test", "type": "notebook", "files": {"omarkable test.pdf": "x"}}})
        app = self.t / "pen-app"
        app.write_text(f"#!{sys.executable}\nimport gzip, sys\np = sys.argv[1]\nopen(p + '.seen', 'w').write(p)\n"
                       "x = gzip.decompress(open(p, 'rb').read()).decode().replace('<layer>\\n</layer>', "
                       "'<layer><stroke tool=\"pen\" color=\"#000000ff\" width=\"1.41\">1 1 50 50</stroke></layer>')\n"
                       "open(p, 'wb').write(gzip.compress(x.encode()))\n")
        app.chmod(0o755)
        before = len(self.calls())
        rc, out, err = self._tui("ctrl-e\nesc\n", "1\n\n", OMK_RMSYNC_PEN_APP=str(app), OMK_FAKE_NETFAIL="99")
        self.assertEqual(rc, 0, err)
        self.assertEqual(self.calls()[before:], [])               # rmapi never ran
        (d,) = (self.home / ".local/share/omarkable/rmsync/edits").iterdir()
        self.assertTrue((d / "page.xopp.seen").exists())        # the pen app got the page
        self.assertIn("1 stroke for page 1", out)
        self.assertNotIn("failed", err)

    def test_a_dead_address_costs_seconds_not_the_request_timeout(self):
        # A hotspot whose IPv6 swallows packets: the cloud's first address takes the SYN and never
        # answers. A listener with a full accept queue stands for it (Linux and BSD drop the SYN).
        import socket
        from unittest import mock
        dead = socket.socket()
        dead.bind(("127.0.0.1", 0))
        dead.listen(0)
        self.addCleanup(dead.close)
        for _ in range(8):
            c = socket.socket()
            c.setblocking(False)
            with contextlib.suppress(OSError):
                c.connect(dead.getsockname())
            self.addCleanup(c.close)
        time.sleep(0.3)
        probe = socket.socket()
        probe.settimeout(1.5)
        try:
            probe.connect(dead.getsockname())
            hangs = False
        except socket.timeout:
            hangs = True
        except OSError:
            hangs = False
        probe.close()
        if not hangs:
            self.skipTest("this kernel refuses a full listener instead of dropping the SYN")
        live = ("127.0.0.1", self.fake.httpd.server_address[1])
        real = socket.getaddrinfo

        def gai(host, port, *a, **k):
            if host == "cloud.test":
                return [(socket.AF_INET, socket.SOCK_STREAM, 6, "", dead.getsockname()),
                        (socket.AF_INET, socket.SOCK_STREAM, 6, "", live)]
            return real(host, port, *a, **k)
        os.environ["OMK_RMSYNC_HOST"] = f"http://cloud.test:{live[1]}"
        self.m.HTTP_TIMEOUT, self.m.CONNECT_TIMEOUT = 12, 2
        t0 = time.monotonic()
        with mock.patch("socket.getaddrinfo", gai):
            c = self.m.Cloud()
            c._http = functools.partial(type(c)._http, c)     # no retry pauses hide the time
            self.assertEqual(c.root()[0], self.fake.root[0])     # a token, then the root: 2 connections
            c.get(self.fake.root[0], "root.docSchema")           # a third, straight to the good address
        self.assertLess(time.monotonic() - t0, 8)

    def test_ctrl_e_on_a_pdf_says_notebooks_only_at_once(self):
        self._tui_state({self.other: {"path": "/a paper", "type": "pdf", "files": {"a paper.pdf": "y"}}})
        before = len(self.calls())
        rc, out, err = self._tui("ctrl-e\nesc\n", "\n\n")
        self.assertEqual(rc, 0, err)
        self.assertIn("notebooks only", err)
        self.assertNotIn("page to write on", out)                # no question first
        self.assertEqual((self.calls()[before:], self.fake.log), ([], []))   # and nothing asked of the cloud


    def test_xopp_conversion(self):
        frame = self.m.FRAME
        w, h = frame[2] * self.m.PT, frame[3] * self.m.PT
        xml = (f'<?xml version="1.0" standalone="no"?><xournal creator="Xournal++ 1.2.3" fileversion="4">'
               f'<page width="{w}" height="{h}"><background type="solid" color="#ffffffff" style="plain"/><layer>'
               f'<stroke tool="pen" ts="0" fn="" color="#000000ff" width="1.41">0 0 {w} {h}</stroke>'
               f'<stroke tool="pen" color="#3333ccff" width="2.26 2.26 1.13">10 10 20 20 30 30</stroke>'
               f'<stroke tool="highlighter" color="#ffff0080" width="8.5">5 5</stroke>'
               f'<text font="Sans" size="12" x="1" y="1" color="#000000ff">typed</text>'
               f'</layer><layer><stroke tool="pen" color="red" width="1">1 1 2 2</stroke></layer></page></xournal>')
        import gzip
        pages = self.m.read_xopp(gzip.compress(xml.encode()))
        self.assertEqual((len(pages), pages[0]["skipped"], len(pages[0]["strokes"])), (1, 1, 4))
        st = self.m.xopp_strokes(pages[0], frame)
        self.assertEqual(st[0]["points"][0][:2], [-702.0, 0.0])                 # page corners map to the frame
        self.assertEqual(st[0]["points"][1][:2], [702.0, 1872.0])
        self.assertEqual([s["color"] for s in st], ["black", "blue", "yellow", "red"])
        self.assertEqual([s["tool"] for s in st], ["fineliner", "fineliner", "highlighter", "fineliner"])
        self.assertEqual(st[1]["points"][2][2], 128)                            # pressure from per-point widths
        self.assertEqual(len(st[2]["points"]), 2)                               # a dot becomes a short line
        made = self.m.read_xopp(self.m.make_xopp([(w, h, self.t / "bg & co.pdf")]))
        self.assertEqual((made[0]["width"], made[0]["strokes"]), (round(w, 4), []))

    @unittest.skipUnless(HAVE_PAGES, "rmscene not importable")
    def test_edit_then_write_back(self):
        rc, out, err = self.run_cli("edit", "/omarkable test", "--page", "1", "--no-wait")
        self.assertEqual(rc, 0, err)
        (d,) = (self.home / ".local/share/omarkable/rmsync/edits").iterdir()
        s = json.loads((d / "session.json").read_text())
        self.assertEqual((s["page"], s["doc_hash"]), (1, self.fake.doc_hash(self.doc)))
        if HAVE_RSVG:
            self.assertTrue((d / "page.pdf").read_bytes().startswith(b"%PDF"))
        import gzip
        xml = gzip.decompress((d / "page.xopp").read_bytes()).decode()
        w = float(xml.split('<page width="')[1].split('"')[0])
        xml = xml.replace("<layer>\n</layer>", f'<layer><stroke tool="pen" color="#000000ff" width="1.41">10 10 {w - 10} 300</stroke></layer>')
        xml = xml.replace("</xournal>", f'<page width="{w}" height="500"><background type="solid" color="#ffffffff" style="plain"/>'
                                        f'<layer><stroke tool="pen" color="#000000ff" width="1.41">5 5 50 50</stroke></layer></page></xournal>')
        (d / "page.xopp").write_bytes(gzip.compress(xml.encode()))
        rc, out, err = self.run_cli("write-back", str(d))
        self.assertEqual(rc, 1)                                   # asks first; no terminal here
        rc, out, err = self.run_cli("write-back", str(d), "--yes")
        self.assertEqual(rc, 0, err)
        self.assertIn("1 stroke for page 1", out)
        new = self.fake.docs()[self.doc]
        content = json.loads(new[f"{self.doc}.content"])
        order = self.m.page_order(content, [])
        self.assertEqual(len(order), 2)
        from rmscene import read_tree
        p1 = read_tree(io.BytesIO(new[f"{self.doc}/{order[0]}.rm"]))
        self.assertEqual([g.label.value for g in p1.root.children.values()], ["Layer 1", "omarkable"])
        rc, out, err = self.run_cli("write-back", str(d), "--yes")
        self.assertEqual(rc, 0, err)
        self.assertIn("already written back", out)

    @unittest.skipUnless(HAVE_PAGES, "rmscene not importable")
    def test_write_back_stops_when_the_notebook_changed_since_it_was_opened(self):
        rc, out, err = self.run_cli("edit", "/omarkable test", "--no-wait")
        self.assertEqual(rc, 0, err)
        (d,) = (self.home / ".local/share/omarkable/rmsync/edits").iterdir()
        import gzip
        xml = gzip.decompress((d / "page.xopp").read_bytes()).decode()
        (d / "page.xopp").write_bytes(gzip.compress(xml.replace(
            "<layer>\n</layer>", '<layer><stroke tool="pen" color="#000000ff" width="1.41">1 1 90 90</stroke></layer>').encode()))
        docs = self.fake.docs()        # meanwhile the tablet writes to the notebook
        docs[self.doc][f"{self.doc}.pagedata"] = b"Blank\n\n"
        self.fake.set_docs(docs)
        g = self.fake.root[1]
        rc, out, err = self.run_cli("write-back", str(d), "--yes")
        self.assertEqual(rc, 1)
        self.assertIn("--rebase", err)
        self.assertEqual(self.fake.root[1], g)
        self.assertEqual(self.fake.docs()[self.doc][f"{self.doc}.pagedata"], b"Blank\n\n")
        rc, out, err = self.run_cli("write-back", str(d), "--yes", "--rebase")
        self.assertEqual(rc, 0, err)
        self.assertEqual(self.fake.root[1], g + 1)


class NetTests(Base):
    """Off the home network (2026-12-29): rmapi's name lookup or connection timed out while the
    tablet had internet. A run that fails before any request reached the cloud is retried with
    a pause, and one that keeps failing says in plain words what does not work."""

    def setUp(self):
        super().setUp()
        self.pair()
        self.set_nodes([node(ID[0], "a paper")])
        self.add_pdf(ID[0])
        self.slept = []
        real_sleep = time.sleep
        # the module shares the time module: no real retry pauses. Short sleeps stay real: subprocess's
        # own wait for rmapi polls with them, and counting those made the pause count depend on load.
        time.sleep = lambda s: self.slept.append(s) if float(s) >= 1 else real_sleep(s)
        self.addCleanup(setattr, time, "sleep", real_sleep)
        self.m.net_diagnose = lambda hosts=None: "TEST DIAGNOSIS"

    def tearDown(self):
        os.environ.pop("OMK_FAKE_NETFAIL", None)
        super().tearDown()

    def finds(self):
        return [c for c in self.calls() if " find " in f" {c} "]

    def test_a_dial_timeout_is_retried_with_growing_pauses(self):
        os.environ["OMK_FAKE_NETFAIL"] = "2"
        rc, out, err = self.run_cli("sync", "--force")
        self.assertEqual(rc, 0, err)
        self.assertEqual(len(self.finds()), 3)
        self.assertEqual(len(self.slept), 2)
        self.assertLess(self.slept[0], self.slept[1])
        self.assertIn("trying again", err)
        self.assertTrue((self.home / "reMarkable" / "a paper.pdf").exists())

    def test_a_network_that_stays_down_is_explained_in_plain_words(self):
        os.environ["OMK_FAKE_NETFAIL"] = "99"
        rc, out, err = self.run_cli("sync", "--force")
        self.assertEqual(rc, 1)
        self.assertEqual(len(self.finds()), 4)                   # the first try and 3 more
        self.assertIn("cannot reach reMarkable's cloud", err)
        self.assertIn("tried 4 times", err)
        self.assertIn("TEST DIAGNOSIS", err)
        self.assertIn("check the tablet's connection", err)
        self.assertNotIn("auth.go", err)                         # no log prefixes from rmapi
        self.assertNotIn("Traceback", err)

    def test_the_pause_said_is_the_wait_whatever_the_name_server_does(self):
        # Review 2026-12-29: warm_dns ran before the pause and waited for each lookup, so "trying again
        # in 5 s" could mean 45 s with a name server that takes the query and never answers.
        import socket
        import threading
        from unittest import mock
        gate = threading.Event()
        self.addCleanup(gate.set)

        def slow(*a, **k):
            gate.wait(1.0)
            raise socket.gaierror(-3, "Temporary failure in name resolution")
        os.environ["OMK_FAKE_NETFAIL"] = "1"
        t0 = time.monotonic()
        with mock.patch("socket.getaddrinfo", slow):
            rc, out, err = self.run_cli("sync", "--force")
        self.assertEqual(rc, 0, err)
        self.assertEqual(len(self.slept), 1)
        self.assertLess(time.monotonic() - t0, 1.5)              # the lookups ran during the pause

    def test_a_bad_retry_setting_gives_the_default_not_a_traceback(self):
        m = load(dict(self.env, OMK_RMSYNC_NET_RETRY="5,soon,30"))
        self.assertEqual(m.NET_RETRY, [5.0, 15.0, 30.0])
        self.assertEqual(load(dict(self.env, OMK_RMSYNC_NET_RETRY="1,2")).NET_RETRY, [1.0, 2.0])
        m = load(dict(self.env, OMK_RMSYNC_CONNECT_TIMEOUT="soon", OMK_RMSYNC_RESOLVE_TIMEOUT="x"))
        self.assertEqual((m.CONNECT_TIMEOUT, m.RESOLVE_TIMEOUT), (10.0, 20.0))
        m = load(dict(self.env, OMK_RMSYNC_CONNECT_TIMEOUT="3", OMK_RMSYNC_RESOLVE_TIMEOUT="-1"))
        self.assertEqual((m.CONNECT_TIMEOUT, m.RESOLVE_TIMEOUT), (3.0, 20.0))

    def test_a_name_server_that_never_answers_costs_the_lookup_limit_not_forever(self):
        # Review 2026-12-29 (medium): connect_any's getaddrinfo had no time limit of its own.
        import socket
        import threading
        from unittest import mock
        gate = threading.Event()
        self.addCleanup(gate.set)

        def hangs(*a, **k):
            gate.wait(4.0)
            return []
        self.m.RESOLVE_TIMEOUT = 0.5
        t0 = time.monotonic()
        with mock.patch("socket.getaddrinfo", hangs):
            with self.assertRaises(OSError) as cm:
                self.m.connect_any(("cloud.test", 443), timeout=30)
        self.assertLess(time.monotonic() - t0, 2.0)
        self.assertIn("did not answer for cloud.test", str(cm.exception))
        with mock.patch("socket.getaddrinfo", side_effect=socket.gaierror(-2, "Name or service not known")):
            with self.assertRaises(socket.gaierror):                # its own errors come through as they are
                self.m.connect_any(("cloud.test", 443), timeout=30)

    def test_other_rmapi_errors_are_not_retried(self):
        (self.home / ".config/omarkable/rmsync/rmapi.conf").write_text("devicetoken: \"\"\n")
        rc, out, err = self.run_cli("sync", "--force")
        self.assertEqual((rc, self.slept), (1, []))

    def test_the_diagnosis_names_what_failed(self):
        import socket
        from unittest import mock
        m = load(self.env)                                       # the real net_diagnose
        url = "https://webapp-prod.cloud.remarkable.engineering"
        with mock.patch.object(m, "default_route", lambda: False):
            self.assertIn("no network connection", m.net_diagnose([url]))
        with mock.patch.object(m, "default_route", lambda: True), \
                mock.patch("socket.getaddrinfo", side_effect=socket.gaierror(-3, "Temporary failure")):
            text = m.net_diagnose([url])
        self.assertIn("did not answer for webapp-prod.cloud.remarkable.engineering", text)
        self.assertIn("sign-in page", text)
        # names resolve, but nothing accepts a connection: a closed local port stands for the cloud
        s = socket.socket()
        s.bind(("127.0.0.1", 0))
        port = s.getsockname()[1]
        s.close()
        fake = [(socket.AF_INET, socket.SOCK_STREAM, 6, "", ("127.0.0.1", port))]
        with mock.patch.object(m, "default_route", lambda: True), \
                mock.patch("socket.getaddrinfo", lambda *a, **k: fake if k.get("family", a[2] if len(a) > 2 else 0)
                           != socket.AF_INET6 else []):
            text = m.net_diagnose([f"https://cloud.test:{port}"])
        self.assertIn("did not accept a connection", text)


class TuiLookTests(Base):
    """The TUI is black on white like the rest of the desktop, whatever the terminal's own colors."""
    LIGHT = "\033]10;#000000\033\\\033]11;#ffffff\033\\"
    RESET = "\033]110\033\\\033]111\033\\"

    def run_on_tty(self, *argv, stdin="", env=None):
        """Run the CLI as a program with its output on a pseudo-terminal; returns (rc, what it drew)."""
        import pty
        import select
        master, slave = pty.openpty()
        script = self.t / "fzf-script"
        script.write_text("esc\n")
        e = dict(os.environ, OMK_RMSYNC_VENV="/nonexistent", OMK_RMSYNC_FZF=str(HERE / "fake-fzf"),
                 OMK_FAKE_FZF_SCRIPT=str(script), **(env or {}))
        p = subprocess.Popen([sys.executable, str(CLI)] + list(argv), stdin=subprocess.PIPE, stdout=slave,
                             stderr=slave, env=e)
        os.close(slave)
        p.stdin.write(stdin.encode())
        p.stdin.close()
        out = b""
        deadline = time.monotonic() + 30
        while time.monotonic() < deadline:
            r, _, _ = select.select([master], [], [], 0.2)
            if r:
                try:
                    chunk = os.read(master, 65536)
                except OSError:   # Linux: EIO once the program has exited and closed the terminal
                    break
                if not chunk:
                    break
                out += chunk
            elif p.poll() is not None:
                break
        os.close(master)
        return p.wait(timeout=10), out.decode("utf-8", "replace")

    def test_tui_paints_black_on_white_and_restores_the_terminal(self):
        self.pair()
        rc, drawn = self.run_on_tty("tui")
        self.assertEqual(rc, 0, drawn)
        self.assertTrue(drawn.startswith(self.LIGHT), repr(drawn[:80]))
        self.assertTrue(drawn.rstrip("\r\n").endswith(self.RESET), repr(drawn[-80:]))

    def test_pairing_screen_is_black_on_white_too(self):
        rc, drawn = self.run_on_tty("tui", stdin="\n\n")
        self.assertIn("not paired", drawn)
        self.assertTrue(drawn.startswith(self.LIGHT), repr(drawn[:80]))
        self.assertLess(drawn.index(self.LIGHT), drawn.index("not paired"))
        self.assertIn(self.RESET, drawn)

    def test_fzf_keeps_the_terminal_colors(self):
        """fzf draws with the (now black-on-white) terminal colors only: no scheme of its own."""
        self.pair()
        self.run_on_tty("tui")
        args = Path(str(self.t / "fzf-script") + ".args").read_text()
        self.assertIn("--color=bw", args)

    def test_no_escape_codes_off_a_terminal_or_when_turned_off(self):
        self.pair()
        script = self.t / "fzf-script"
        script.write_text("esc\n")
        os.environ.update(OMK_RMSYNC_FZF=str(HERE / "fake-fzf"), OMK_FAKE_FZF_SCRIPT=str(script))
        try:
            rc, out, err = self.run_cli("tui")
        finally:
            for k in ("OMK_RMSYNC_FZF", "OMK_FAKE_FZF_SCRIPT"):
                os.environ.pop(k, None)
        self.assertEqual(rc, 0, err)
        self.assertNotIn("\033]", out + err)
        rc, drawn = self.run_on_tty("tui", env={"OMK_RMSYNC_LIGHT": "0"})
        self.assertEqual(rc, 0, drawn)
        self.assertNotIn("\033]1", drawn)



# ---------------------------------------------------------------------------------------------
# the library without anybody asking: the first sync after a pairing (or a pairing a reinstall
# restored), the quiet daily sync and its Settings toggle, the light sync window

ROUTE_UP = ("Iface\tDestination\tGateway \tFlags\tRefCnt\tUse\tMetric\tMask\t\tMTU\tWindow\tIRTT\n"
            "wlan0\t00000000\t0101A8C0\t0003\t0\t0\t600\t00000000\t0\t0\t0\n")
ROUTE_USB_ONLY = ("Iface\tDestination\tGateway \tFlags\tRefCnt\tUse\tMetric\tMask\t\tMTU\tWindow\tIRTT\n"
                  "usb0\t00630B0A\t00000000\t0001\t0\t0\t0\t00FFFFFF\t0\t0\t0\n")


class AutoSyncTests(Base):
    def setUp(self):
        super().setUp()
        self.mirror = self.home / "reMarkable"
        self.set_nodes([node(ID[0], "Work", folder=True), node(ID[2], "Paper"), node(ID[3], "Book", ID[0])])
        self.add_pdf(ID[2])
        self.add_pdf(ID[3])
        self.route = self.t / "route"
        self.route.write_text(ROUTE_UP)
        self.power = self.t / "power"
        self.battery(80, "Discharging")
        self.notes = self.t / "notify.log"
        notify = self.t / "notify"
        notify.write_text("#!/bin/sh\nprintf '%s|' \"$@\" >> \"$0.log\"; echo >> \"$0.log\"\n")
        notify.chmod(0o755)
        self.extra = {"OMK_RMSYNC_ROUTE": str(self.route), "OMK_RMSYNC_POWER_DIR": str(self.power),
                      "OMK_RMSYNC_NOTIFY": str(notify)}
        os.environ.update(self.extra)

    def tearDown(self):
        for k in list(self.extra) + ["OMK_RMSYNC_AUTOSYNC"]:
            os.environ.pop(k, None)
        os.environ["OMK_RMSYNC_AUTOSYNC"] = "0"
        super().tearDown()

    def battery(self, cap, status):
        b = self.power / "battery"
        b.mkdir(parents=True, exist_ok=True)
        (b / "type").write_text("Battery\n")
        (b / "capacity").write_text(f"{cap}\n")
        (b / "status").write_text(f"{status}\n")
        ac = self.power / "ac"
        ac.mkdir(exist_ok=True)
        (ac / "type").write_text("Mains\n")

    def gets(self):
        return [c for c in self.calls() if " get " in f" {c} "]

    def bglog(self):
        p = self.home / ".local/state/omarkable/rmsync/background.log"
        return p.read_text() if p.exists() else ""

    def status(self):
        rc, out, err = self.run_cli("status", "--json")
        self.assertEqual(rc, 0, err)
        return json.loads(out)

    def test_status_json_says_whether_the_library_is_here(self):
        s = self.status()
        self.assertEqual((s["paired"], s["last_sync"], s["mirror_ready"], s["auto"], s["documents"]),
                         (False, 0, False, "daily", 0))
        self.pair()
        rc, out, err = self.run_cli("status")
        self.assertIn("not on this tablet yet", out)
        self.assertIn("omarkable-rmsync sync", out)
        rc, out, err = self.run_cli("sync")
        self.assertEqual(rc, 0, err)
        n = len(self.calls())
        s = self.status()
        self.assertTrue(s["paired"] and s["mirror_ready"] and s["last_sync"] > 0, s)
        self.assertEqual(s["documents"], 2)
        self.assertEqual(len(self.calls()), n)   # status --json runs no rmapi at all

    def test_auto_on_off_and_status(self):
        rc, out, err = self.run_cli("auto")
        self.assertEqual(rc, 0, err)
        self.assertIn("daily", out)
        rc, out, err = self.run_cli("auto", "off")
        self.assertEqual((rc, self.status()["auto"]), (0, "off"))
        self.assertIn("off", out)
        f = self.home / ".config/omarkable/rmsync/auto"
        self.assertEqual(f.read_text().strip(), "off")
        rc, out, err = self.run_cli("auto", "on")
        self.assertEqual((rc, self.status()["auto"]), (0, "daily"))
        with self.assertRaises(SystemExit):
            with redirect_stderr(io.StringIO()):
                self.m.main(["auto", "sometimes"])

    def test_a_restored_state_without_the_mirror_downloads_again(self):
        # A reinstall that brings back the pairing and the sync state but not ~/reMarkable: the next
        # sync must fetch every document again, not call them unchanged.
        self.pair()
        rc, out, err = self.run_cli("sync")
        self.assertEqual(rc, 0, err)
        self.assertEqual(len(self.gets()), 2)
        shutil.rmtree(self.mirror)
        rc, out, err = self.run_cli("sync", "--force")
        self.assertEqual(rc, 0, err)
        self.assertEqual(len(self.gets()), 4, out)
        self.assertTrue((self.mirror / "Paper.pdf").exists())
        self.assertTrue((self.mirror / "Work/Book.pdf").exists())
        self.assertIn("[2/2]", out)   # progress: which document of how many

    def test_first_sync_in_the_background_is_quiet_and_logged(self):
        self.pair()
        rc, out, err = self.run_cli("background", "--first")
        self.assertEqual((rc, out, err), (0, "", ""))
        self.assertTrue((self.mirror / "Paper.pdf").exists())
        self.assertIn("sync: 2 downloaded", self.bglog())
        self.assertFalse(self.notes.exists())
        # Once the library is here, a second first sync does nothing.
        n = len(self.calls())
        rc, out, err = self.run_cli("background", "--first")
        self.assertEqual((rc, len(self.calls())), (0, n))
        self.assertIn("already on this tablet", self.bglog())

    def test_session_start_syncs_a_restored_pairing_and_respects_off(self):
        self.pair()
        self.run_cli("auto", "off")
        rc, out, err = self.run_cli("background", "--session")
        self.assertEqual((rc, self.gets()), (0, []))
        self.assertIn("off", self.bglog())
        self.run_cli("auto", "on")
        rc, out, err = self.run_cli("background", "--session")
        self.assertEqual((rc, out, err), (0, "", ""))
        self.assertTrue((self.mirror / "Paper.pdf").exists())

    def test_daily_sync_skips_offline_low_battery_recent_and_off(self):
        self.pair()
        self.route.write_text(ROUTE_USB_ONLY)          # only the cable's network: offline
        rc, out, err = self.run_cli("background", "--daily")
        self.assertEqual((rc, out, err, self.gets()), (0, "", "", []))
        self.assertIn("offline", self.bglog())
        self.route.write_text(ROUTE_UP)
        self.battery(15, "Discharging")
        rc, out, err = self.run_cli("background", "--daily")
        self.assertEqual((rc, self.gets()), (0, []))
        self.assertIn("battery at 15 percent", self.bglog())
        self.battery(15, "Charging")                    # low but charging: fine
        rc, out, err = self.run_cli("background", "--daily")
        self.assertEqual(rc, 0, self.bglog())
        self.assertEqual(len(self.gets()), 2)
        # Synced less than a day ago: the daily run (and the session start) leave the cloud alone.
        n = len(self.calls())
        rc, out, err = self.run_cli("background", "--daily")
        self.assertEqual((rc, len(self.calls())), (0, n))
        self.assertIn("synced 0 h ago", self.bglog())
        # Older than a day: it syncs again, quietly.
        st = self.home / ".local/state/omarkable/rmsync/state.json"
        d = json.loads(st.read_text())
        d["last_sync"] = d["last_attempt"] = time.time() - 25 * 3600
        st.write_text(json.dumps(d))
        rc, out, err = self.run_cli("background", "--daily")
        self.assertEqual(rc, 0, self.bglog())
        self.assertEqual(len(self.calls()), n + 1)       # one listing, nothing changed
        self.run_cli("auto", "off")
        d["last_sync"] = d["last_attempt"] = time.time() - 25 * 3600
        st.write_text(json.dumps(d))
        rc, out, err = self.run_cli("background", "--daily")
        self.assertEqual((rc, len(self.calls())), (0, n + 1))
        self.assertFalse(self.notes.exists())

    def test_a_failed_background_sync_notifies_once_and_unpaired_stays_silent(self):
        rc, out, err = self.run_cli("background", "--daily")     # not paired: nothing at all
        self.assertEqual((rc, self.calls()), (0, []))
        self.assertFalse(self.notes.exists())
        self.pair()
        (self.cloud / "docs" / f"{ID[2]}.rmdoc").unlink()        # one document cannot be downloaded
        rc, out, err = self.run_cli("background", "--first")
        self.assertEqual((rc, out, err), (1, "", ""))
        sent = self.notes.read_text()
        self.assertIn("reMarkable", sent)
        self.assertIn("sync", sent.lower())
        self.assertEqual(len(sent.splitlines()), 1)

    def test_pairing_starts_the_first_sync_in_the_background(self):
        os.environ["OMK_RMSYNC_AUTOSYNC"] = "1"
        rc, out, err = self.run_cli("pair", "--code", "abcdefgh")
        self.assertEqual(rc, 0, err)
        self.assertIn("first sync", out)
        for _ in range(150):
            if (self.mirror / "Paper.pdf").exists() and "sync: 2 downloaded" in self.bglog():
                break
            time.sleep(0.1)
        self.assertTrue((self.mirror / "Paper.pdf").exists(), self.bglog())
        self.assertTrue((self.mirror / "Work/Book.pdf").exists(), self.bglog())

    def test_sync_and_background_never_write_to_the_cloud(self):
        # v1.0 reads the cloud only on these paths: rmapi find (the listing) and get (a download).
        self.pair()
        before = len(self.calls())
        self.run_cli("sync")
        self.run_cli("background", "--first")
        shutil.rmtree(self.mirror)
        self.run_cli("background", "--session")
        verbs = {[a for a in c.split() if not a.startswith("-")][0] for c in self.calls()[before:]}
        self.assertTrue(verbs <= {"find", "get"}, verbs)
        self.assertFalse((self.cloud / "puts.log").exists())
        import inspect
        for fn in (self.m.cmd_sync, self.m.cmd_background, self.m.background_run):
            src = inspect.getsource(fn)
            for w in ("Cloud(", "write_doc", "swap_root", "cmd_put", '"put"', '"mv"', '"rm"', '"mkdir"'):
                self.assertNotIn(w, src, f"{fn.__name__} uses {w}")

    def test_the_sync_window_is_the_tui_with_a_sync_first(self):
        self.assertEqual(self.m.open_argv(sync=True)[-2:], ["tui", "--sync"])
        self.assertIn("--app-id=org.omarkable.rmsync", self.m.open_argv(sync=True))
        self.pair()
        script = self.t / "fzf-script"
        script.write_text("esc\n")
        os.environ.update(OMK_RMSYNC_FZF=str(HERE / "fake-fzf"), OMK_FAKE_FZF_SCRIPT=str(script))
        try:
            rc, out, err = self.run_cli("tui", "--sync")
        finally:
            for k in ("OMK_RMSYNC_FZF", "OMK_FAKE_FZF_SCRIPT"):
                os.environ.pop(k, None)
        self.assertEqual(rc, 0, err)
        self.assertEqual(len(self.gets()), 2)
        self.assertIn("/Paper", Path(str(script) + ".rows").read_text())

    def test_units_and_autostart(self):
        app = HERE.parent
        timer = (app / "omarkable-rmsync.timer").read_text()
        for line in ("OnCalendar=daily", "Persistent=true", "WantedBy=timers.target"):
            self.assertIn(line, timer)
        svc = (app / "omarkable-rmsync.service").read_text()
        for line in ("Type=oneshot", "ExecStart=/usr/local/bin/omarkable-rmsync background --daily",
                     "Nice=19", "IOSchedulingClass=idle"):
            self.assertIn(line, svc)
        self.assertEqual((app / "autostart.conf").read_text().strip().splitlines()[-1],
                         "exec omarkable-rmsync background --session")
        inst = (app / "install.sh").read_text()
        for want in ("omarkable-rmsync.timer", "omarkable-rmsync.service", "timers.target.wants",
                     "autostart.d/60-rmsync.conf"):
            self.assertIn(want, inst)


class ScriptTests(unittest.TestCase):
    def test_cli_runs_as_a_program(self):
        p = subprocess.run([sys.executable, str(CLI), "--version"], capture_output=True, text=True,
                           env=dict(os.environ, OMK_RMSYNC_VENV="/nonexistent"))
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertTrue(p.stdout.startswith("omarkable-rmsync "))

    def test_closed_output_pipe_is_quiet(self):
        r, w = os.pipe()
        os.close(r)   # nobody reads: the first write fails with EPIPE
        try:
            p = subprocess.run([sys.executable, str(CLI), "--help"], stdout=w, stderr=subprocess.PIPE, text=True,
                               env=dict(os.environ, OMK_RMSYNC_VENV="/nonexistent"))
        finally:
            os.close(w)
        self.assertNotIn("Traceback", p.stderr)
        self.assertEqual(p.returncode, 141)

    def test_session_start_waits_before_loading(self):
        """background --session (the session's start) waits OMK_RMSYNC_SESSION_DELAY seconds before it
        loads its modules (urllib.request among them) and the venv's Python: about 2 s of CPU that came
        at the session's busiest moment, while the lock screen comes up. It still waits once, logs and
        skips as before."""
        t = Path(tempfile.mkdtemp(prefix="omk-rmsync-test-"))
        try:
            env = dict(os.environ, HOME=str(t), XDG_CONFIG_HOME=str(t / ".config"), XDG_CACHE_HOME=str(t / ".cache"),
                       XDG_STATE_HOME=str(t / ".local/state"), XDG_DATA_HOME=str(t / ".local/share"),
                       OMK_RMSYNC_DIR=str(t / "reMarkable"), OMK_RMSYNC_VENV="/nonexistent", OMK_RMSYNC_NICE="0",
                       OMK_RMSYNC_AUTOSYNC="0", OMK_RMSYNC_SESSION_DELAY="3")
            env.pop("OMK_RMSYNC_IN_VENV", None)
            t0 = time.monotonic()
            p = subprocess.Popen([sys.executable, "-X", "importtime", str(CLI), "background", "--session"],
                                 stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=env)
            first = None
            for line in p.stderr:
                if first is None and "urllib.request" in line:
                    first = time.monotonic() - t0
            out = p.stdout.read()
            rc = p.wait(timeout=60)
            total = time.monotonic() - t0
            self.assertEqual((rc, out), (0, ""))
            self.assertIsNotNone(first, "no import of urllib.request seen: the check would pass on nothing")
            self.assertGreaterEqual(first, 2.7, "the modules were loaded before the wait")
            self.assertLess(total, 5.5, "waited twice")
            log = (t / ".local/state/omarkable/rmsync/background.log").read_text()
            self.assertIn("background --session", log)
            self.assertIn("skipped: not paired", log)
        finally:
            shutil.rmtree(t, ignore_errors=True)

    def test_desktop_entry(self):
        text = (HERE.parent / "org.omarkable.rmsync.desktop").read_text()
        self.assertIn("Exec=omarkable-rmsync open", text)
        self.assertIn("Name=reMarkable", text)
        self.assertIn("Actions=write;", text)
        self.assertIn("[Desktop Action write]\nName=Write on a notebook\nExec=omarkable-rmsync open --write", text)


if __name__ == "__main__":
    unittest.main(verbosity=1)

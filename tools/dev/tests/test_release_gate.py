#!/usr/bin/env python3
"""Tests for tools/dev/release-gate.py, the release lanes' load-gated gate runner.

The gate used to carry a hand list of the host installer cases, so two new cases (t_bootalign_nooffer,
t_bootalign_bc6) were missing until a release lane added them by hand, and it ran full/tests/test-storage.sh on
the Mac, whose BSD stat has no -c (two false failures per release; the suite is green on the arm64 build host).
Now the host cases come from tests/host/run.sh itself, each one run by exactly one chunk, and test-storage runs
on the arm64 build host.
Run: python3 tools/dev/tests/test_release_gate.py
"""
import contextlib
import importlib.machinery
import importlib.util
import io
import json
import os
import re
import shutil
import sys
import tempfile
import unittest
from unittest import mock

REPO = os.path.realpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", ".."))
GATE = os.path.join(REPO, "tools", "dev", "release-gate.py")
RUN_SH = os.path.join(REPO, "tests", "host", "run.sh")


def load_gate():
    loader = importlib.machinery.SourceFileLoader("omk_release_gate", GATE)
    mod = importlib.util.module_from_spec(importlib.util.spec_from_loader(loader.name, loader))
    loader.exec_module(mod)
    return mod


def run_sh_cases(path):
    """The cases run.sh runs, read here on its own: its CASES list and its `want NAME && NAME` lines."""
    with open(path, encoding="utf-8") as f:
        src = f.read()
    cases = re.search(r'^CASES="([^"]*)"', src, re.M).group(1).split()
    return cases + re.findall(r"^want (t_\w+) && \1$", src, re.M)


def host_filters(chunks):
    """The FILTER of every chunk that runs `tests/host/run.sh FILTER`, wherever it runs."""
    out = []
    for _name, cmd in chunks:
        line = " ".join(cmd)
        m = re.search(r"tests/host/run\.sh (\S+)", line)
        if m:
            out.append(m.group(1))
    return out


class HostCases(unittest.TestCase):
    def test_every_host_case_runs_in_exactly_one_chunk(self):
        gate = load_gate()
        filters = host_filters(gate.CHUNKS)
        for case in run_sh_cases(RUN_SH):
            # run.sh's want(): a case runs when the filter is any part of its name
            hits = [f for f in filters if f in case]
            self.assertEqual(len(hits), 1, "%s runs in %d host chunks: %s" % (case, len(hits), hits))

    def test_every_case_run_sh_defines_is_run(self):
        with open(RUN_SH, encoding="utf-8") as f:
            defined = re.findall(r"^(t_\w+)\(\) \{", f.read(), re.M)
        self.assertEqual(sorted(defined), sorted(run_sh_cases(RUN_SH)))

    def test_a_new_case_joins_the_gate_by_itself(self):
        d = tempfile.mkdtemp(prefix="omk-gate-test-")
        try:
            os.makedirs(os.path.join(d, "tests", "host"))
            with open(RUN_SH, encoding="utf-8") as f:
                src = f.read()
            src = re.sub(r'^CASES="', 'CASES="t_zz_new ', src, count=1, flags=re.M)
            src = src.replace("want t_omk_sync && t_omk_sync\n",
                              "want t_omk_sync && t_omk_sync\nwant t_zz_tablet && t_zz_tablet\n", 1)
            with open(os.path.join(d, "tests", "host", "run.sh"), "w", encoding="utf-8") as f:
                f.write(src)
            filters = host_filters(load_gate().build_chunks(d))
            for case in ("t_zz_new", "t_zz_tablet", "t_bootalign_nooffer", "t_bootalign_bc6"):
                self.assertEqual(len([x for x in filters if x in case]), 1, (case, filters))
        finally:
            shutil.rmtree(d)


class StorageOnTheArmHost(unittest.TestCase):
    def test_test_storage_runs_on_the_arm_build_host_only(self):
        gate = load_gate()
        runs = [(n, " ".join(c)) for n, c in gate.CHUNKS if "test-storage" in " ".join(c)]
        self.assertEqual(len(runs), 1, runs)
        name, line = runs[0]
        self.assertIn("ssh", line, name)
        self.assertIn("omk-build-arm", line, name)
        self.assertIn("nice -n 19", line, name)
        self.assertIn("full/tests/test-storage.sh", line, name)
        # a test-all chunk on the Mac whose patterns would still take test-storage along
        for n, pats in gate.PAT:
            self.assertFalse(any(p in "sh full/tests/test-storage.sh" for p in pats), (n, pats))

    def test_the_arm_host_can_be_named(self):
        os.environ["OMK_GATE_ARM_HOST"] = "other-arm"
        try:
            gate = load_gate()
        finally:
            del os.environ["OMK_GATE_ARM_HOST"]
        line = " ".join(" ".join(c) for n, c in gate.CHUNKS if "test-storage" in " ".join(c))
        self.assertIn("other-arm", line)
        self.assertNotIn("omk-build-arm", line)


class StateFile(unittest.TestCase):
    """The state file (gate-state.json) keeps its old content when a write stops midway (it was written in
    place), and a broken one starts the gate fresh with a warning (it crashed the gate): the Cerebras deep review
    of rel13fix, L3 and L4. main() runs one chunk (`true`) with the load gate and HEAD faked."""

    def setUp(self):
        self.d = tempfile.mkdtemp(prefix="omk-gate-state-")
        g = self.gate = load_gate()
        g.STATE = os.path.join(self.d, "gate-state.json")
        g.LOGD = os.path.join(self.d, "gate-logs")
        g.CHUNKS = [("t-one", ["true"])]
        g.load1 = lambda: 0.0
        g.head = lambda: "abc1234"
        self.argv = sys.argv
        sys.argv = ["release-gate.py", "1000"]

    def tearDown(self):
        sys.argv = self.argv
        shutil.rmtree(self.d)

    def run_main(self):
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            self.gate.main()
        return out.getvalue()

    def state(self):
        with open(self.gate.STATE, encoding="utf-8") as f:
            return json.load(f)

    def test_a_broken_state_file_starts_fresh_with_a_warning(self):
        for broken in (b'{"c01-tools": {"rc": 0, "se', b"[]", b"\xff\xfe"):
            with open(self.gate.STATE, "wb") as f:
                f.write(broken)
            out = self.run_main()
            self.assertIn("starting fresh", out, broken)
            st = self.state()
            self.assertEqual(sorted(st), ["t-one"], broken)
            self.assertEqual(st["t-one"]["rc"], 0, broken)

    def test_a_write_stopped_midway_keeps_the_old_state(self):
        old = {"c01-tools": {"rc": 0, "secs": 1.0, "head": "0ld0000"}}
        with open(self.gate.STATE, "w", encoding="utf-8") as f:
            json.dump(old, f)

        def half(obj, f, **kw):       # a disk that fills up halfway through the write
            f.write('{"t-one": {"rc"')
            raise OSError(28, "No space left on device")
        with mock.patch.object(self.gate.json, "dump", half):
            with self.assertRaises(OSError):
                self.run_main()
        self.assertEqual(self.state(), old)
        self.assertFalse(os.path.exists(self.gate.STATE + ".tmp"))


class Check(unittest.TestCase):
    def test_every_test_all_suite_is_in_exactly_one_chunk(self):
        self.assertEqual(load_gate().problems(), [])

    def test_no_private_paths(self):
        with open(GATE, encoding="utf-8") as f:
            src = f.read()
        self.assertNotIn("/Users/", src)
        self.assertNotIn("/home/", src)


if __name__ == "__main__":
    unittest.main()

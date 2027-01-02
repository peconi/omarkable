#!/usr/bin/env python3
"""Tests of tools/compat/rm-releases.py (the bucket listing parser; no network).
Run: python3 tools/compat/tests/test_rm_releases.py"""
import importlib.util
import os
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "..", "rm-releases.py")
spec = importlib.util.spec_from_file_location("rm_releases", SCRIPT)
rr = importlib.util.module_from_spec(spec)
spec.loader.exec_module(rr)

KEYS = [
    ("remarkable-production-image-3.29.1.0-ferrari-public.swu", "e1-15", "240000000"),
    ("beta/remarkable-production-image-3.29.1.0-ferrari-public.swu", "e1-15", "240000000"),
    ("beta/remarkable-production-image-3.30.0.121-ferrari-public.swu", "e2-15", "250000000"),
    ("beta/remarkable-production-image-3.30.0.117-ferrari-public.swu", "e3-15", "250000000"),
    ("beta/remarkable-production-image-3.30.0.9-ferrari-public.swu", "e9-15", "250000000"),
    ("remarkable-ct-prototype-image-3.16.2.3-ferrari-public.swu", "e4-15", "200000000"),
    ("remarkable-production-image-3.30.0.119-rm1-public.swu", "x", "1"),
    ("beta/remarkable-production-image-3.30.0.111-chiappa-public.swu", "x", "1"),
    ("remarkable-production-memfault-image-3.22.0.64-rm2-public.swu", "x", "1"),
    ("omaha/images.json", "x", "1"),
    ("qa/remarkable-production-image-3.31.0.1-ferrari-public.swu", "e5", "3"),
    ("nightly/remarkable-dev-image-3.31.0.2-ferrari-public.swu", "e6", "4"),
    ("remarkable-production-image-3.31.0.3-ferrari-public.swu.sig", "e7", "5"),
    ("ferrari/manifest-3.31.json", "e8", "6"),
]


class Parse(unittest.TestCase):
    def setUp(self):
        self.rels, self.unknown = rr.parse(KEYS)
        self.by = {(r[0], r[1]): r for r in self.rels}

    def test_channels(self):
        self.assertEqual(sorted({r[0] for r in self.rels}),
                         ["beta", "ct-prototype", "nightly/dev", "production", "qa/production"])

    def test_only_ferrari(self):
        self.assertFalse([r for r in self.rels if "rm1" in r[4] or "chiappa" in r[4] or "rm2" in r[4]])

    def test_fields(self):
        self.assertEqual(self.by[("beta", "3.30.0.121")],
                         ("beta", "3.30.0.121", "e2-15", "250000000",
                          "beta/remarkable-production-image-3.30.0.121-ferrari-public.swu"))

    def test_unknown_shapes_are_kept(self):
        self.assertEqual(self.unknown, ["ferrari/manifest-3.31.json",
                                        "remarkable-production-image-3.31.0.3-ferrari-public.swu.sig"])

    def test_newest_is_numeric(self):
        n = rr.newest(self.rels)
        self.assertEqual(n["beta"][0], "3.30.0.121")   # not 3.30.0.9 (string order)
        self.assertEqual(n["production"][0], "3.29.1.0")
        self.assertEqual(n["ct-prototype"][0], "3.16.2.3")


class Cli(unittest.TestCase):
    def run_keys(self, lines):
        d = tempfile.mkdtemp()
        p = os.path.join(d, "keys")
        with open(p, "w") as f:
            f.write("".join(l + "\n" for l in lines))
        return subprocess.run([sys.executable, SCRIPT, "--keys", p], capture_output=True, text=True)

    def test_lines(self):
        r = self.run_keys(["\t".join(k) for k in KEYS[:4]] + ["ferrari-notes.txt"])
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("REL beta 3.30.0.121 e2-15 250000000 beta/remarkable-production-image-3.30.0.121-"
                      "ferrari-public.swu", r.stdout)
        self.assertIn("UNKNOWN ferrari-notes.txt", r.stdout)

    def test_plain_keys_file(self):
        r = self.run_keys(["remarkable-production-image-3.29.1.0-ferrari-public.swu"])
        self.assertEqual(r.stdout.strip(),
                         "REL production 3.29.1.0 - - remarkable-production-image-3.29.1.0-ferrari-public.swu")

    def test_no_production_means_endpoint_changed(self):
        r = self.run_keys(["beta/remarkable-production-image-3.30.0.121-ferrari-public.swu",
                           "remarkable-production-image-3.30.0.119-rm1-public.swu"])
        self.assertEqual(r.returncode, 5)
        self.assertIn("no Paper Pro production release", r.stderr)


class Bucket(unittest.TestCase):
    def test_http_4xx_is_endpoint_change(self):
        def boom(url, timeout):
            raise rr.urllib.error.HTTPError(url, 403, "Forbidden", {}, None)
        old = rr.urllib.request.urlopen
        rr.urllib.request.urlopen = boom
        try:
            with self.assertRaises(rr.EndpointChanged):
                rr.list_bucket("https://example.invalid", pause=0)
        finally:
            rr.urllib.request.urlopen = old

    def test_network_error_retries_then_neterror(self):
        calls = []

        def boom(url, timeout):
            calls.append(url)
            raise rr.urllib.error.URLError("timed out")
        old = rr.urllib.request.urlopen
        rr.urllib.request.urlopen = boom
        try:
            with self.assertRaises(rr.NetError):
                rr.list_bucket("https://example.invalid", pause=0)
        finally:
            rr.urllib.request.urlopen = old
        self.assertEqual(len(calls), 3)

    def test_not_a_listing(self):
        class R:
            def __init__(self, b):
                self.b = b

            def read(self):
                return self.b

            def __enter__(self):
                return self

            def __exit__(self, *a):
                return False
        old = rr.urllib.request.urlopen
        rr.urllib.request.urlopen = lambda url, timeout: R(b"<html>moved</html>")
        try:
            with self.assertRaises(rr.EndpointChanged):
                rr.list_bucket("https://example.invalid", pause=0)
        finally:
            rr.urllib.request.urlopen = old

    def test_listing_with_etags(self):
        x = (b'<?xml version="1.0"?><ListBucketResult><Contents><Key>beta/remarkable-production-image-'
             b'3.30.0.121-ferrari-public.swu</Key><ETag>&quot;abc-15&quot;</ETag><Size>42</Size></Contents>'
             b'</ListBucketResult>')

        class R:
            def read(self):
                return x

            def __enter__(self):
                return self

            def __exit__(self, *a):
                return False
        old = rr.urllib.request.urlopen
        rr.urllib.request.urlopen = lambda url, timeout: R()
        try:
            got = rr.list_bucket("https://example.invalid", pause=0)
        finally:
            rr.urllib.request.urlopen = old
        self.assertEqual(got, [("beta/remarkable-production-image-3.30.0.121-ferrari-public.swu", "abc-15", "42")])


if __name__ == "__main__":
    unittest.main(verbosity=1)

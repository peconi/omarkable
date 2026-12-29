#!/usr/bin/env python3
"""tools/dev/tests/test_review_diff.py: tools/dev/review-diff.py, the diff-only review of a change on Cerebras.

A fake chat API on loopback answers (REVIEW_API_URL, REVIEW_RETRY_SLEEP=0) and a scratch git repository holds the
change; HOME is a scratch folder with its own .hermes/.env and .hermes/config.yaml, so the real key, the real model
setting and the real ledger are never touched. Checks: the ledger line (the API's own tokens and USD, the model,
the default path under ~/.local/state/omarkable), the part splitting (no hunk cut, every changed line sent once),
the scope note when a line is cut, the deep review for risky paths (an extensionless root helper included), a
pathspec unit, the key never printed, and the exit codes (0 ran, 1 failed, 2 usage, 3 out of credit).

    python3 tools/dev/tests/test_review_diff.py

REVIEW_DIFF_TOOL=PATH runs the tests against another copy (a red run on the tool before its port).
MIT License, part of omarkable (https://github.com/peconi/omarkable).
"""
import http.server
import importlib.util
import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import unittest
import warnings

warnings.simplefilter("ignore", ResourceWarning)

HERE = os.path.dirname(os.path.abspath(__file__))
TOOL = os.environ.get("REVIEW_DIFF_TOOL") or os.path.join(os.path.dirname(HERE), "review-diff.py")
spec = importlib.util.spec_from_file_location("review_diff", TOOL)
assert spec and spec.loader
rd = importlib.util.module_from_spec(spec)
spec.loader.exec_module(rd)

FAKE_KEY = "fake-key-never-printed-7f3a"
CONFIG = """model:
  default: some-other-model
providers:
  openai:
    default_model: not-this-one
  cerebras:
    api: https://api.cerebras.ai/v1
    key_env: CEREBRAS_API_KEY
    default_model: brain-model-7
fallback_providers:
  - provider: x
"""


class FakeAPI:
    """The chat endpoint: records every request; answers from a queue, or by the system prompt. `status` is a list
    of HTTP codes to answer first (402 out of credit, 503 busy)."""

    def __init__(self):
        self.requests, self.queue, self.status = [], [], []
        api = self

        class H(http.server.BaseHTTPRequestHandler):
            def do_POST(self):
                body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
                api.requests.append({"body": body, "auth": self.headers.get("Authorization")})
                if api.status:
                    code = api.status.pop(0)
                    out = json.dumps({"message": "fake error %d" % code}).encode()
                    self.send_response(code)
                else:
                    deep = "DEEP reviewer" in body["messages"][0]["content"]
                    text = api.queue.pop(0) if api.queue else (
                        "VERDICT: FINDINGS\n1. (medium) a.sh:3 - x - y - z" if deep else "VERDICT: CLEAN")
                    out = json.dumps({"choices": [{"message": {"content": text}}],
                                      "usage": {"prompt_tokens": 12345 if deep else 2000,
                                                "completion_tokens": 6789 if deep else 300,
                                                "completion_tokens_details": {"reasoning_tokens": 5000}}}).encode()
                    self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(out)))
                self.end_headers()
                self.wfile.write(out)
                self.close_connection = True

            def log_message(self, format, *args):
                pass

        self.srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
        threading.Thread(target=self.srv.serve_forever, daemon=True).start()
        self.url = "http://127.0.0.1:%d/v1/chat/completions" % self.srv.server_port

    def deep_calls(self):
        return [r for r in self.requests if "DEEP reviewer" in r["body"]["messages"][0]["content"]]

    def quick_calls(self):
        return [r for r in self.requests if "DEEP reviewer" not in r["body"]["messages"][0]["content"]]

    def close(self):
        self.srv.shutdown()


class Repo:
    def __init__(self):
        self.dir = tempfile.mkdtemp(prefix="review-diff-test-")
        self.git("init", "-q", "-b", "main")
        self.git("config", "user.email", "t@example.com")
        self.git("config", "user.name", "t")

    def git(self, *a):
        return subprocess.run(["git", *a], cwd=self.dir, check=True, capture_output=True, text=True).stdout

    def write(self, path, text):
        p = os.path.join(self.dir, path)
        os.makedirs(os.path.dirname(p), exist_ok=True)
        with open(p, "w") as f:
            f.write(text)

    def commit(self, msg):
        self.git("add", "-A")
        self.git("commit", "-q", "-m", msg)
        return self.git("rev-parse", "HEAD").strip()


def lock_script(body):
    """An extensionless shell root helper: a long function whose head is far above the change."""
    pad = "\n".join("  : step %d" % i for i in range(120))
    return ("#!/bin/bash\n# omarkable-lock: the lock screen\nset -u\n\ncheck_pin() {\n  local first=\"FIRST LINE OF CHECK\"\n"
            "%s\n%s\n  local last=\"LAST LINE OF CHECK\"\n}\n\n%s\n\ncheck_pin \"$@\"\n") % (
        pad, body, "\n".join("# unchanged filler %d" % i for i in range(150)))


class Base(unittest.TestCase):
    def setUp(self):
        self.api = FakeAPI()
        self.repo = Repo()
        self.tmp = tempfile.mkdtemp(prefix="review-diff-out-")
        self.home = os.path.join(self.tmp, "home")
        os.makedirs(os.path.join(self.home, ".hermes"))
        with open(os.path.join(self.home, ".hermes", ".env"), "w") as f:
            f.write("OTHER=1\nexport CEREBRAS_API_KEY=\"%s\"\n" % FAKE_KEY)
        with open(os.path.join(self.home, ".hermes", "config.yaml"), "w") as f:
            f.write(CONFIG)
        self.ledger = os.path.join(self.home, ".local", "state", "omarkable", "review-ledger.jsonl")
        self.brief = os.path.join(self.tmp, "brief.md")
        with open(self.brief, "w") as f:
            f.write("BRIEF: the lock never shows the desktop before the PIN.\n")
        r = self.repo
        r.write("rootfs/bin/omarkable-lock", lock_script("  local pin_ok=\"PIN CHECK OLD\""))
        r.write("docs/notes.md", "notes\n")
        r.write("docs/other.md", "other\n")
        self.base = r.commit("base")

    def tearDown(self):
        self.api.close()
        shutil.rmtree(self.repo.dir, ignore_errors=True)
        shutil.rmtree(self.tmp, ignore_errors=True)

    def env(self):
        e = {k: v for k, v in os.environ.items()
             if k not in ("CEREBRAS_API_KEY", "REVIEW_LEDGER", "REVIEW_MODEL", "REVIEW_DEEP_EFFORT")}
        e.update(HOME=self.home, REVIEW_API_URL=self.api.url, REVIEW_RETRY_SLEEP="0", TMPDIR=self.tmp)
        return e

    def run_tool(self, *args, rc=0, out=True):
        extra = ["--out", os.path.join(self.tmp, "r.md")] if out else []
        # the options before a `-- PATHSPEC` list: everything after `--` is a path
        p = subprocess.run([sys.executable, TOOL, *args[:1], *extra, *args[1:]], cwd=self.repo.dir, env=self.env(),
                           capture_output=True, text=True, timeout=120)
        self.assertEqual(p.returncode, rc, (p.stderr + p.stdout)[-1500:])
        self.assertNotIn(FAKE_KEY, p.stdout + p.stderr)
        return p.stdout + p.stderr

    def rows(self):
        with open(self.ledger) as f:
            return [json.loads(x) for x in f]

    def report(self):
        with open(os.path.join(self.tmp, "r.md")) as f:
            return f.read()


class Ledger(Base):
    def test_one_ledger_line_with_the_apis_own_numbers_the_model_and_the_default_path(self):
        self.repo.write("docs/notes.md", "notes, more\n")
        sha = self.repo.commit("docs")
        self.run_tool(self.brief, sha)
        self.assertTrue(os.path.exists(self.ledger), "the ledger is ~/.local/state/omarkable/review-ledger.jsonl")
        rows = self.rows()
        self.assertEqual(len(rows), 1)
        r = rows[0]
        self.assertEqual(r["range"], sha + "^!")
        self.assertEqual((r["files"], r["calls"], r["tin"], r["tout"], r["quick"]), (1, 1, 2000, 300, "CLEAN"))
        self.assertAlmostEqual(r["usd"], round((2000 * 0.99 + 300 * 1.49) / 1e6, 4))
        self.assertEqual(r["model"], "brain-model-7")
        self.assertNotIn("deep", r)
        self.assertEqual(self.api.requests[0]["body"]["model"], "brain-model-7",
                         "the model is the brain's providers.cerebras.default_model")
        self.assertEqual(self.api.requests[0]["auth"], "Bearer " + FAKE_KEY, "the key from ~/.hermes/.env")
        with open(self.ledger) as f:
            self.assertNotIn(FAKE_KEY, f.read())
        self.assertNotIn(FAKE_KEY, self.report())

    def test_every_20th_review_is_a_deep_audit(self):
        os.makedirs(os.path.dirname(self.ledger))
        with open(self.ledger, "w") as f:
            f.write("".join(json.dumps({"at": "2026-12-29T00:00:%02d" % i, "range": "x"}) + "\n" for i in range(19)))
        self.repo.write("docs/notes.md", "notes, more\n")
        self.run_tool(self.brief, self.repo.commit("docs"))
        self.assertEqual(len(self.api.deep_calls()), 2)
        r = self.rows()[-1]
        self.assertTrue(r["audit"])
        self.assertTrue(r["miss"], "deep FINDINGS where the quick one said CLEAN is an AUDIT MISS")

    def test_a_torn_ledger_line_is_skipped(self):
        """A line cut short (a run killed while it wrote) never stops the next run or the summary, and
        the next line never lands on the torn one."""
        os.makedirs(os.path.dirname(self.ledger))
        with open(self.ledger, "w") as f:
            f.write(json.dumps({"at": "2000-01-01T00:00:00", "range": "x"}) + "\n" + '{"at": "2026-12-29T0')
        self.repo.write("docs/notes.md", "notes, more\n")
        self.run_tool(self.brief, self.repo.commit("docs"))
        with open(self.ledger) as f:
            good = []
            for x in f:
                try:
                    good.append(json.loads(x))
                except ValueError:
                    pass
        self.assertEqual(len(good), 2, "the old line and this run's")
        p = subprocess.run([sys.executable, TOOL, "--ledger"], env=self.env(), capture_output=True, text=True)
        self.assertEqual(p.returncode, 0, p.stderr[-800:])
        self.assertEqual(p.stdout.count("reviews "), 2, p.stdout)

    def test_ledger_summary(self):
        self.repo.write("docs/notes.md", "notes, more\n")
        self.run_tool(self.brief, self.repo.commit("docs"))
        p = subprocess.run([sys.executable, TOOL, "--ledger"], env=self.env(), capture_output=True, text=True)
        self.assertEqual(p.returncode, 0)
        self.assertIn("reviews   1", p.stdout)


class Parts(Base):
    def test_a_big_diff_goes_in_parts_and_no_hunk_is_cut(self):
        for n in range(3):                              # three files of ~25k characters of change each
            self.repo.write("docs/f%d.md" % n, "".join("doc %d line %05d %s\n" % (n, i, "x" * 40) for i in range(400)))
        # one hunk of ~190k characters: bigger than three parts
        self.repo.write("docs/huge.md", "".join("huge line %05d %s\n" % (i, "y" * 50) for i in range(3000)))
        self.run_tool(self.brief, self.repo.commit("big"))
        sent = [r["body"]["messages"][1]["content"] for r in self.api.quick_calls()]
        self.assertGreaterEqual(len(sent), 5, "a ~265k-character diff needs at least 5 parts of 60k")
        for s in sent:
            diff = s.split("):\n", 1)[1]
            self.assertLessEqual(len(diff), rd.CHUNK + 400, "no part over the chunk size")
        joined = "\n".join(sent)
        for i in (0, 1500, 2999):                        # every line of the huge hunk was sent, exactly once
            self.assertEqual(joined.count("+huge line %05d " % i), 1, i)
        self.assertEqual(joined.count("+doc 2 line 00399 "), 1)
        self.assertIn("part 1 of %d" % len(sent), sent[0])
        r = self.rows()[-1]
        self.assertEqual(r["parts"], len(sent))
        self.assertEqual(r.get("cut_lines", 0), 0)
        self.assertIn("SCOPE: the whole diff", self.report())

    def test_the_scope_note_when_a_line_is_cut(self):
        self.repo.write("docs/notes.md", "notes\n" + "z" * 10000 + "\n")
        out = self.run_tool(self.brief, self.repo.commit("long line"))
        rep = self.report()
        self.assertIn("SCOPE:", rep)
        self.assertIn("1 line(s) cut to 400 characters", rep)
        self.assertIn("SCOPE:", out)
        self.assertEqual(self.rows()[-1]["cut_lines"], 1)

    def test_a_long_md_line_is_kept_a_long_code_line_cut(self):
        """Docs are written one paragraph per line (AGENTS.md): a .md line keeps up to LINE_MD
        characters; any other file's line is still cut at LINE."""
        para = "w" * 1500
        self.repo.write("docs/notes.md", "notes\n" + para + "\n")
        self.repo.write("tools/x.sh", "#!/bin/sh\necho " + "q" * 1500 + "\n")
        self.run_tool(self.brief, self.repo.commit("long lines"))
        sent = "\n".join(r["body"]["messages"][1]["content"] for r in self.api.quick_calls())
        self.assertIn("+" + para, sent)
        self.assertNotIn("q" * 1000, sent)
        self.assertEqual(self.rows()[-1]["cut_lines"], 1, "only the .sh line is cut")

    def test_a_pathspec_reviews_one_unit_of_a_range(self):
        self.repo.write("docs/notes.md", "notes, NOTES CHANGE\n")
        self.repo.write("docs/other.md", "other, OTHER CHANGE\n")
        head = self.repo.commit("two areas")
        self.run_tool(self.brief, "%s..%s" % (self.base, head), "--", "docs/notes.md")
        sent = self.api.requests[0]["body"]["messages"][1]["content"]
        self.assertIn("NOTES CHANGE", sent)
        self.assertNotIn("OTHER CHANGE", sent)
        self.assertEqual(self.rows()[-1]["files"], 1)
        self.assertEqual(self.rows()[-1]["paths"], ["docs/notes.md"])


class Deep(Base):
    def test_a_root_helper_change_gets_the_deep_review_with_its_whole_shell_function(self):
        self.repo.write("rootfs/bin/omarkable-lock", lock_script("  local pin_ok=\"PIN CHECK NEW\""))
        out = self.run_tool(self.brief, self.repo.commit("lock"))
        deep = self.api.deep_calls()
        self.assertEqual(len(self.api.requests), 1 + len(rd.DEEP_LENSES))
        self.assertEqual(len(deep), 2)
        user = deep[0]["body"]["messages"][1]["content"]
        self.assertEqual(user, deep[1]["body"]["messages"][1]["content"], "both lenses read the same context")
        self.assertIn('local first="FIRST LINE OF CHECK"', user, "the whole changed function of an extensionless script")
        self.assertIn('local last="LAST LINE OF CHECK"', user)
        self.assertRegex(user, r'\d+ \+   local pin_ok="PIN CHECK NEW"')
        self.assertIn('      -   local pin_ok="PIN CHECK OLD"', user)
        self.assertNotIn("unchanged filler 140", user)
        r = self.rows()[-1]
        self.assertEqual(r["risk"], ["rootfs/bin/omarkable-lock"])
        self.assertEqual((r["deep"], r["deep_calls"], r["deep_tin"], r["deep_tout"]), ("FINDINGS", 2, 24690, 13578))
        self.assertAlmostEqual(r["deep_usd"], round(2 * (12345 * 0.99 + 6789 * 1.49) / 1e6, 4))
        self.assertIn("AUDIT MISS", out)

    def test_deep_only_skips_the_quick_call(self):
        self.repo.write("docs/notes.md", "notes, more\n")
        self.run_tool(self.brief, self.repo.commit("docs"), "--deep-only")
        self.assertEqual(len(self.api.requests), 2)
        self.assertEqual(self.rows()[-1]["quick"], "SKIPPED")

    def test_a_verdictless_answer_is_no_verdict_never_clean(self):
        self.repo.write("docs/notes.md", "notes, more\n")
        self.api.queue = ["I could not decide."]
        out = self.run_tool(self.brief, self.repo.commit("docs"))
        self.assertEqual(self.rows()[-1]["quick"], "UNKNOWN")
        self.assertIn("NO VERDICT from the quick review", out)


class ExitCodes(Base):
    def test_findings_still_exit_0(self):
        self.repo.write("docs/notes.md", "notes, more\n")
        self.api.queue = ["VERDICT: FINDINGS\n1. (high) docs/notes.md:1 - x - y - z"]
        out = self.run_tool(self.brief, self.repo.commit("docs"))
        self.assertIn("quick FINDINGS", out)

    def test_usage_is_2(self):
        self.run_tool(rc=2, out=False)
        self.run_tool(os.path.join(self.tmp, "no-such-brief.md"), rc=2, out=False)

    def test_no_reviewable_change_is_1(self):
        self.repo.write("branding/a.png", "not really a png\n")
        self.run_tool(self.brief, self.repo.commit("image only"), rc=1)
        self.assertEqual(self.api.requests, [])

    def test_out_of_credit_is_3_and_says_so(self):
        self.repo.write("docs/notes.md", "notes, more\n")
        self.api.status = [402]
        out = self.run_tool(self.brief, self.repo.commit("docs"), rc=3)
        self.assertIn("Cerebras is out of credit", out)
        self.assertEqual(len(self.api.requests), 1, "a 402 is not retried")
        self.assertFalse(os.path.exists(self.ledger), "no ledger line for a review that never ran")

    def test_a_busy_api_is_retried(self):
        self.repo.write("docs/notes.md", "notes, more\n")
        self.api.status = [503, 429]
        self.run_tool(self.brief, self.repo.commit("docs"))
        self.assertEqual(len(self.api.requests), 3)
        self.assertEqual(self.rows()[-1]["quick"], "CLEAN")

    def test_a_refused_key_is_1(self):
        self.repo.write("docs/notes.md", "notes, more\n")
        self.api.status = [401]
        out = self.run_tool(self.brief, self.repo.commit("docs"), rc=1)
        self.assertIn("HTTP 401", out)

    def test_a_missing_key_is_1_and_names_the_file_only(self):
        os.remove(os.path.join(self.home, ".hermes", ".env"))
        self.repo.write("docs/notes.md", "notes, more\n")
        out = self.run_tool(self.brief, self.repo.commit("docs"), rc=1)
        self.assertIn("CEREBRAS_API_KEY missing", out)


class Context(unittest.TestCase):
    def test_parse_u0_takes_a_removed_double_dash_line_as_content(self):
        d = ("diff --git a/x.sql b/x.sql\nindex 1..2 100644\n--- a/x.sql\n+++ b/x.sql\n@@ -3,2 +3 @@\n"
             "--- a SQL comment\n-old\n+new\n")
        f = rd.parse_u0(d)[0]
        self.assertEqual(f["path"], "x.sql")
        self.assertEqual(f["hunks"][0]["minus"], ["-- a SQL comment", "old"])
        self.assertEqual(f["hunks"][0]["plus"], ["new"])

    def test_deep_pack_splits_only_at_file_boundaries(self):
        parts = rd.deep_pack(["a" * 120, "b" * 120, "c" * 50], limit=200)
        self.assertEqual(len(parts), 2)
        self.assertEqual(parts[1].replace("\n", ""), "b" * 120 + "c" * 50)

    def test_risk_paths(self):
        risky = ["rootfs/bin/omarkable-lock", "rootfs/bin/omarkable-settings-root", "rootfs/bin/omarkable-firstrun-root",
                 "rootfs/bin/omarkable-update", "tools/dev/devstate_all.py", "tools/dev/devstate.sh",
                 "full/kernel-pin.env", "install-omarchy-full.sh", "uninstall-omarchy.sh", "reMarkable-clean-wipe.sh",
                 "tools/push-update.sh", "rootfs/libexec/omarkable-boot-ok"]
        plain = ["rootfs/bin/omarkable-bar", "rootfs/bin/omarkable-clock", "docs/full-mode.md",
                 "tests/host/test-devstate-all.sh", "device/tests/test-firstrun-root.sh", "rootfs/themes/x/spinner.css"]
        for p in risky:
            self.assertTrue(rd.is_risky(p), p)
        for p in plain:
            self.assertFalse(rd.is_risky(p), p)


if __name__ == "__main__":
    unittest.main()

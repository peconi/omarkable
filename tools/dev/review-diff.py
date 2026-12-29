#!/usr/bin/env python3
"""tools/dev/review-diff.py: the review of a CHANGE, never of the tree: the brief and the change's diff go to
Cerebras in direct API calls (cents a run), so every merge into main is reviewed without an agent re-reading files.

    tools/dev/review-diff.py BRIEF_FILE [RANGE] [--out REPORT] [--no-audit] [--quick-only] [--deep] [--deep-only]
                             [-- PATHSPEC ...]
    tools/dev/review-diff.py --ledger

BRIEF_FILE: what the change was for and what can break (tools/dev/review-brief.md is omarkable's).
RANGE: a commit range (default origin/main...HEAD, from the merge base; with nothing committed yet, the working tree
against HEAD), a single commit sha (its own change), or --staged. `-- PATHSPEC ...` limits the review to those paths
(one area of a big range per run; relative to the current folder).

QUICK (every change): the brief and the unified diff (20 lines of context; images, binaries and bench data left out)
in ONE call per ~60k characters: a file bigger than that is split at its hunks and a hunk at its lines, never cut.
DEEP (a change touching RISK paths, every 20th review as an AUDIT sample, or --deep): per changed file the new version
with line numbers (the whole changed functions, ~80 lines around every change, removed lines where they were), then
OUTSIDE THE CHANGE the call sites of the changed functions and the uses of removed strings in files the change did not
touch; two lenses (the rules site by site at their boundaries; the failure classes), one call each, split only above
~200k characters. RISK: root helpers (*-root), the lock and PIN, update/apply, the A/B slot, kernel and boot, the tablet
state save/restore (devstate), the installers and the wipe (is_risky() below). When the deep review finds issues the
quick one called clean, the run ends with "AUDIT MISS".

Every report starts with a SCOPE line (how much of the diff was sent, in how many parts, what was left out or cut):
a verdict covers only what was sent. Every run appends one line to ~/.local/state/omarkable/review-ledger.jsonl
(REVIEW_LEDGER overrides): time, range, paths, files, parts, the model, tokens and USD of both reviews FROM THE API's
own usage numbers, verdicts, audit, miss. `--ledger` prints the summary per day.

The key is CEREBRAS_API_KEY from the environment or ~/.hermes/.env, read inside this process only and never printed;
the model is providers.cerebras.default_model of ~/.hermes/config.yaml (REVIEW_MODEL overrides; qwen-3.8-27b when
neither names one). HTTP 429/5xx and network errors are retried 5 times (REVIEW_RETRY_SLEEP seconds, growing).
Exit: 0 the review ran (whatever its verdict: read the VERDICT line and the report); 1 it could not run (no
reviewable change, git failed, no key, the API refused or stayed unreachable); 2 usage; 3 Cerebras is out of credit
(HTTP 402).
Tests: python3 tools/dev/tests/test_review_diff.py (a fake API on loopback through REVIEW_API_URL).
MIT License, part of omarkable (https://github.com/peconi/omarkable).
"""
import collections
import datetime
import json
import os
import re
import subprocess
import sys
import time
import urllib.error
import urllib.request

URL = os.environ.get("REVIEW_API_URL", "https://api.cerebras.ai/v1/chat/completions")
MODEL_FALLBACK = "qwen-3.8-27b"  # only when neither REVIEW_MODEL nor the Hermes config names a model
ENV_FILE = os.path.expanduser("~/.hermes/.env")
CONFIG = os.path.expanduser("~/.hermes/config.yaml")
PRICE = (0.99, 1.49)            # USD per million tokens in / out (Cerebras' public model list, 2026-11-26)
CHUNK = 60_000                  # characters of diff per quick call (~35k tokens): at ~100k tokens in, qwen spent its
                                # whole output budget on reasoning and answered nothing
DEEP_CHUNK = 200_000            # characters of context per deep call; split above it at file boundaries
DEEP_CTX = 80                   # lines shown around every change in a code file
DEEP_DOC_CTX = 10               # ... in a doc, data or config file
DEEP_FN_MAX = 300               # a changed function longer than this shows only its windows
DEEP_TYPE_MAX = 250             # a change at type level shows the whole type up to this size
DEEP_FILE_MAX = 60_000          # characters of one file's context; above it the file falls back to 20 lines of context
DEEP_OUTSIDE_MAX = 25_000       # characters of call sites and removed-string uses outside the change
DEEP_EFFORT = os.environ.get("REVIEW_DEEP_EFFORT")   # overrides both lenses' reasoning effort (DEEP_LENSES)
AUDIT_EVERY = 20
LINE = 400                      # characters kept of one line (a data line made qwen reason through its whole budget)
LINE_MD = 4000                  # of one line of a .md file (docs are written one paragraph per line)
RETRY_SLEEP = float(os.environ.get("REVIEW_RETRY_SLEEP", "30"))
LEDGER = os.environ.get("REVIEW_LEDGER") or os.path.expanduser("~/.local/state/omarkable/review-ledger.jsonl")
# RISK (the deep review besides the quick one), matched on the file name: root helpers (*-root), the lock and PIN,
# sudo/polkit/PAM, update/apply, the A/B slot, kernel and boot, devstate save/restore, installers, the wipe, crypt.
# Tests and docs never count (the code they cover does).
RISK = re.compile(r"(^|[._-])(lock|pin|sudo|polkit|pam|update|apply|slot|kernel|boot|devstate|install|uninstall|"
                  r"clean-wipe|restore|crypt|firstrun)|(^|[._-])root($|[._-])", re.I)
TESTPATH = re.compile(r"(^|/)(tests?|\w*Tests)/|(^|/)test[-_]|[-_]test\.|Tests?\.swift$")
DOCPATH = re.compile(r"\.(md|txt|html|css|svg|png|jpe?g|json|tsv|csv)$", re.I)
SKIP = re.compile(r"\.(png|jpe?g|webp|gif|mov|mp4|pdf|zip|gz|xz|zst|img|bin|eink|ttf|otf|woff2?)$|^tools/bench/results/"
                  r"|package-lock\.json$")
CODE = re.compile(r"\.(py|swift|js|mjs|cjs|ts|tsx|jsx|sh|bash|go|kt|java|m|mm|h|c)$")


def is_risky(path):
    return bool(RISK.search(os.path.basename(path))) and not TESTPATH.search(path) and not DOCPATH.search(path)


def lang_of(path, lines=None):
    """The path, or for an extensionless script (most of rootfs/bin) the path with its shebang's language as a suffix
    (`omarkable-lock` -> `omarkable-lock.sh`), so its functions are found and it gets a code file's context."""
    if "." in os.path.basename(path) or not lines or not lines[0].startswith("#!"):
        return path
    if "python" in lines[0]:
        return path + ".py"
    return path + ".sh" if re.search(r"\b(ba|da|z|k)?sh\b", lines[0]) else path


def brain_model():
    """providers.cerebras.default_model of the Hermes config, by a plain walk of its indentation (no YAML module)."""
    if os.environ.get("REVIEW_MODEL"):
        return os.environ["REVIEW_MODEL"]
    try:
        with open(CONFIG, errors="replace") as f:
            text = f.read()
    except OSError:
        return MODEL_FALLBACK
    path = []
    for raw in text.split("\n"):
        body = raw.strip()
        if not body or body.startswith("#"):
            continue
        ind = len(raw) - len(raw.lstrip(" "))
        while path and path[-1][0] >= ind:
            path.pop()
        m = re.match(r"([A-Za-z0-9_.-]+):(?:\s+(.*?))?\s*$", body)
        if not m:
            continue
        k, v = m.group(1), re.sub(r"\s+#.*$", "", m.group(2) or "").strip().strip("\"'")
        if [p[1] for p in path] == ["providers", "cerebras"] and k == "default_model" and v:
            return v
        path.append((ind, k))
    return MODEL_FALLBACK


MODEL = brain_model()


def fail(code, msg):
    print(msg, file=sys.stderr, flush=True)
    sys.exit(code)


SYSTEM = """You review ONE change to omarkable: an Omarchy (Arch Linux ARM, sway) desktop on the
reMarkable Paper Pro color e-ink tablet, in two modes (light: a chroot beside the stock reMarkable OS; full: its own
system in the tablet's spare A/B root slot, the stock OS kept as the fallback). It is shell and Python helpers (some
run as root through sudo or polkit), configuration and shims over vanilla upstream Omarchy, scripts that run on the
stock OS side under BusyBox, host tools on the developer's computer, and tests. You get the brief
the developer worked from (with this product's failure classes) and the unified diff (20 lines of context). You cannot
open other files: when correctness depends on code outside the diff, say exactly what to check (file, function)
instead of assuming.
Report only real problems: bugs, regressions of existing behavior, security issues (a widened privilege, a secret on
argv or in a log, injection through shell quoting or shell=True), loss or overwrite of the user's data or settings,
races between writers of the same file, a broken fallback or rollback, e-ink regressions, missed requirements of the
brief, tests that cannot fail or test the wrong thing. No style remarks, no praise, no restating the diff.
Format exactly:
VERDICT: CLEAN            (or VERDICT: FINDINGS)
then, for FINDINGS, a numbered list: (critical|high|medium|low) path:line - the problem (the concrete input or order
of events) - why it matters - the exact fix.
Then CHECKED AND FINE: one line per risk of the brief that this diff touches and that you found sound, with path:line.
"""

DEEP_HEAD = """You are a DEEP reviewer of ONE change to omarkable: an Omarchy (Arch Linux ARM, sway) desktop on the
reMarkable Paper Pro color e-ink tablet, in two modes (light: a chroot beside the stock reMarkable OS; full: its own
system in the tablet's spare A/B root slot, the stock OS kept as the fallback). It is shell and Python helpers (some
run as root through sudo or polkit), configuration and shims over vanilla upstream Omarchy, scripts that run on the
stock OS side under BusyBox, host tools on the developer's computer, and tests.
This review runs for risky code (root helpers, the lock and PIN, update/apply, the A/B slot and kernel pin, the
tablet state save/restore, the installers) and as an audit of a quick diff-only review: find what a quick read of the
diff misses. A second reviewer reads the same change with another lens; stay on yours.

You get, in one message:
- BRIEF: what the change was for, and this product's rules and failure classes.
- THE CHANGE: per changed file, the NEW version with line numbers: the whole changed functions plus ~80 lines around
  every change. "  123 + text" is an added line, "  123   text" unchanged context, "      - text" a removed line
  (shown where it was), "  ..." skipped lines.
- OUTSIDE THE CHANGE: call sites of the changed functions, and uses of string literals the change removed, in files
  the change did not touch.
You cannot open files. When a verdict depends on code you cannot see, name exactly what to check (file, function)
instead of assuming either way.

Never talk yourself out of a deviation you noticed: when something does not hold and you find a reason it might not
matter ("local work", "effectively impossible", "in practice", "by design"), first check that reason against the code
shown (the real value, what the step really does, what the rule's own wording covers); then report it anyway, rated
low if it is unlikely, with your reason, and let the developer decide. A deviation you noticed and left out of the
findings is the costliest miss of this review.
"""

DEEP_RULES = """YOUR LENS: the rules, at their boundaries, site by site.
1. Rules: every goal and rule the BRIEF states and every guarantee the change's own comments, usage text and doc
   lines claim ("never", "every", "only when", "byte for byte", "restores", "atomic", "works in light and full mode").
2. Sites: for each rule, every place it applies: each changed function it governs, each caller and sibling helper
   (OUTSIDE THE CHANGE lists callers), each mode, side and machine the brief names (light, full, the stock OS under
   BusyBox, the host).
3. Boundaries: at each site, check what runs just before the guarded region begins and just after it ends (a slow step
   outside it: a subprocess, a sleep, a wait on a lock, the network, the disk, a reboot), the equal value (>= against
   >, the same second), the first and the last item, an empty or missing value (an unset variable under set -u, an
   empty file, a missing tool). A rule broken only at a boundary is BROKEN (rate it low or medium).
4. Tests: can each new or changed test fail when the behavior breaks; does it test what the brief asks; does it rely
   on anything that does not hold on every machine it will run on (macOS and Linux hosts, BSD and GNU tools).
   Completeness: a test, doc or usage text still on the old behavior, a removed string still asserted elsewhere.
WRITE THE WORK DOWN: start your answer with RULES AND SITES: each rule on one line, then one line per site under it:
"  file:line - HOLDS|BROKEN - the boundary you checked (what runs just before/after, which value)". Then the VERDICT
and the findings: every BROKEN site is a finding.
"""

DEEP_RISKS = """YOUR LENS: the classic failure classes. Work through each for EVERY changed function, in concrete
inputs, orders and interleavings, not general worries:
1. Concurrency: two helpers, a timer, a udev rule, a hook or a second session writing the same file or setting
   without the same lock (flock); check-then-act on a file another writer changes; a kill, crash or reboot between
   two steps; a lock or temp file left behind on an error path; a background job against what follows it.
2. Security and privileges: who can run this (sudoers, polkit, a root helper's arguments): every argument and file a
   root helper takes from the user validated before use; no new privilege (a wider sudoers or polkit rule, a
   user-writable path that root executes, sources or follows as a symlink); a PIN, passphrase or key never on argv,
   in an environment a child logs, in a log, journal line or report; secrets compared timing-safe; injection through
   an unquoted expansion, eval, a file name starting with '-'; Python subprocess with shell=True or a joined string.
3. Data loss: the user's files and settings on a daily-driven tablet: a delete, an overwrite, an rm -rf of a variable
   that can be empty, an apply step that replaces a value the user set, a restore that writes over newer data with no
   copy kept, a write without a temp file and rename, a restore path no test exercises.
4. Boot, update and display safety: the A/B slot (never write the running slot or the stock OS's; armed at 2 before a
   test boot; every failure ends in the fallback), the kernel pin (sha256 checked before use), the update/apply path
   (staged then renamed, rolled back when a step fails, safe to rerun), the e-ink panel (no dark window, partial vs
   full refresh, no timer that redraws, a frame lost on resume).
5. Backward compatibility: tablets on older versions and the files they wrote; a renamed setting, path or unit; the
   stock OS's BusyBox (no GNU-only options: sed -i, readlink -f, date -d, grep -P, stat -c) for scripts on the vendor
   side; vanilla Omarchy (a shim or override, never an edit of upstream's files).
6. Error paths: set -e that skips a cleanup or exits on a test (a && b as the last command, a grep with no match, an
   arithmetic (( )) that is 0, `local x=$(cmd)` hiding the status), set -u on an optional variable, a status lost in a
   pipe; a timeout, a missing tool, a full disk, an unreachable tablet: what the user ends up with; fail-closed where
   it matters (the lock, the PIN, privileges).
"""

DEEP_TAIL = """
Report only real problems (bugs, regressions, security issues, data loss, races, missed requirements, tests that
cannot fail), real low ones included; no style remarks, no praise, no summary of the change.
Format exactly (after the RULES AND SITES list, for the rules lens):
VERDICT: CLEAN            (or VERDICT: FINDINGS)
then, for FINDINGS, a numbered list: (critical|high|medium|low) path:line - the problem (the concrete input or
interleaving) - why it matters - the exact fix.
Then CHECKED AND FINE: one line per item of your lens saying what you checked, where, and that it holds.
"""

# Two lenses on the SAME context, one call each (no resent transcript): a single call that had to cover both noticed
# the misses it was replayed on and talked itself out of them; the rules lens writes its site-by-site work down.
# Medium effort: at high the rules lens ran into Cerebras' 40,960 output-token cap and its retry answered at low.
# (name, system prompt, reasoning effort, output tokens)
DEEP_LENSES = [("rules", DEEP_HEAD + "\n" + DEEP_RULES + DEEP_TAIL, "medium", 40000),
               ("risks", DEEP_HEAD + "\n" + DEEP_RISKS + DEEP_TAIL, "medium", 40000)]


def git(*a):
    return subprocess.run(["git", "-c", "core.quotePath=false", *a], capture_output=True, text=True,
                          errors="replace", check=True).stdout


def cut(x, limit=LINE):
    return x if len(x) <= limit else x[:limit] + " ...[%d characters cut]" % (len(x) - limit)


def diff_for(rng, paths=()):
    """(git diff args, changed names, reviewed names, the diff text, lines cut to LINE characters)."""
    if rng == "--staged":
        args = ["--cached"]
    elif rng and ".." not in rng:
        # one commit: a bare sha or the same sha already written as <sha>^!
        args = [(rng[:-2] if rng.endswith("^!") else rng) + "^!"]
    else:
        # three dots: from the merge base, so a branch BEHIND origin/main never reviews the reverse of newer commits
        args = [rng or "origin/main...HEAD"]
    names = [n for n in git("diff", "--name-only", *args, "--", *paths).split("\n") if n]
    if not names and not rng:                       # nothing committed yet: the working tree
        args = ["HEAD"]
        names = [n for n in git("diff", "--name-only", *args, "--", *paths).split("\n") if n]
    keep = [n for n in names if not SKIP.search(n)]
    text = git("diff", "-U20", *args, "--", *keep) if keep else ""
    res, cut_lines, limit = [], 0, LINE
    for x in text.split("\n"):
        if x.startswith("diff --git "):           # each file's lines get its own cap: LINE_MD in .md
            limit = LINE_MD if x.rstrip('"').endswith(".md") else LINE
        cut_lines += len(x) > limit
        res.append(cut(x, limit))
    return args, names, keep, "\n".join(res), cut_lines


def split_hunk(h, limit):
    """A hunk bigger than limit in pieces at its lines; every piece after the first repeats the @@ line, marked
    continued. Nothing is dropped (the old h[:CHUNK] lost the tail of a big hunk without a word)."""
    if len(h) <= limit:
        return [h]
    lines = h.splitlines(keepends=True)
    again = lines[0].rstrip("\n") + " (hunk continued)\n"
    out, cur = [], lines[0]
    for ln in lines[1:]:
        if len(cur) + len(ln) > limit and cur not in (lines[0], again):
            out.append(cur)
            cur = again
        cur += ln
    out.append(cur)
    return out


def pack(text):
    """The diff in parts of at most CHUNK characters, cut at file boundaries (a file bigger than CHUNK at its hunks, a
    hunk bigger than CHUNK at its lines, each piece with the file's header), so no part starts without its header and
    no line is left out."""
    blocks = re.split(r"(?m)^(?=diff --git )", text)
    pieces = []
    for b in blocks:
        if len(b) <= CHUNK:
            pieces.append(b)
            continue
        head, *hunks = re.split(r"(?m)^(?=@@ )", b)
        cur = head
        for h in hunks:
            for sub in split_hunk(h, CHUNK - len(head) - 64):
                if len(cur) + len(sub) > CHUNK and cur != head:
                    pieces.append(cur)
                    cur = head
                cur += sub
        pieces.append(cur)
    parts, cur = [], ""
    for x in pieces:
        if cur and len(cur) + len(x) > CHUNK:
            parts.append(cur)
            cur = ""
        cur += x
    if cur.strip():
        parts.append(cur)
    return parts


# ---------- the deep review's context ----------

def end_ref(args):
    """Where the change's NEW version lives: a commit, ':' (the index) or None (the working tree)."""
    a = args[0]
    if a == "--cached":
        return ":"
    if a.endswith("^!"):
        return a[:-2]
    for sep in ("...", ".."):
        if sep in a:
            return a.split(sep, 1)[1] or "HEAD"
    return None                                      # ["HEAD"]: the working tree against HEAD


def file_at(ref, path):
    try:
        if ref is None:
            with open(path, errors="replace") as f:
                return f.read()
        return git("show", ("%s%s" if ref == ":" else "%s:%s") % (ref, path))
    except (OSError, subprocess.CalledProcessError):
        return None


def parse_u0(text):
    """`git diff -U0` -> [{path, old, status, hunks: [{os, on, ns, nn, minus, plus}]}], parsed by the hunk counts (a
    removed line that starts with '--' is never taken for a header)."""
    files, cur, lines, i = [], None, text.split("\n"), 0
    while i < len(lines):
        ln = lines[i]
        i += 1
        if ln.startswith("diff --git "):
            cur = {"path": None, "old": None, "status": "modified", "hunks": [], "binary": False}
            m = re.match(r"diff --git a/(.*) b/(.*)$", ln)
            if m:
                cur["old"], cur["path"] = m.group(1), m.group(2)
            files.append(cur)
        elif cur is None:
            continue
        elif ln.startswith("new file mode"):
            cur["status"] = "new"
        elif ln.startswith("deleted file mode"):
            cur["status"] = "deleted"
        elif ln.startswith("rename from "):
            cur["old"], cur["status"] = ln[len("rename from "):], "renamed"
        elif ln.startswith("rename to "):
            cur["path"] = ln[len("rename to "):]
        elif ln.startswith("Binary files"):
            cur["binary"] = True
        elif ln.startswith("+++ ") and ln[4:] != "/dev/null":
            cur["path"] = ln[6:] if ln[4:6] == "b/" else ln[4:]
        elif ln.startswith("--- ") and ln[4:] != "/dev/null" and cur["status"] == "deleted":
            cur["path"] = ln[6:] if ln[4:6] == "a/" else ln[4:]
        elif ln.startswith("@@"):
            m = re.match(r"@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@", ln)
            if not m:
                continue
            h = {"os": int(m.group(1)), "on": int(m.group(2) or 1), "ns": int(m.group(3)),
                 "nn": int(m.group(4) or 1), "minus": [], "plus": []}
            need_m, need_p = h["on"], h["nn"]
            while (need_m or need_p) and i < len(lines):
                x = lines[i]
                i += 1
                if x.startswith("\\"):
                    continue
                if x.startswith("-") and need_m:
                    h["minus"].append(x[1:])
                    need_m -= 1
                elif x.startswith("+") and need_p:
                    h["plus"].append(x[1:])
                    need_p -= 1
                else:
                    i -= 1
                    break
            cur["hunks"].append(h)
    return files


def _strip_code(s):
    s = re.sub(r'"(?:\\.|[^"\\])*"', '""', s)
    s = re.sub(r"'(?:\\.|[^'\\])*'", "''", s)
    s = re.sub(r"`(?:\\.|[^`\\])*`", "``", s)
    return re.sub(r"(//|#).*$", "", s) if not s.lstrip().startswith("#if") else ""


TYPE_RE = re.compile(r"\b(class|struct|enum|extension|actor|protocol)\s+[A-Za-z_]")
FUNC_RE = re.compile(r"\b(func|fun|init[?!]?|deinit|subscript|function)\b|=>\s*\{\s*$|\b(get|set|didSet|willSet)\s*\{"
                     r"|\bvar\s+\w+\s*:[^=]*\{\s*$")
METHOD_RE = re.compile(r"^\s*(?:async\s+|static\s+|get\s+|set\s+)*(?!(?:if|for|while|switch|catch|with|return|else)\b)"
                       r"[A-Za-z_$][\w$-]*\s*\([^;]*\)\s*\{\s*$")


def _head(lines, open_line, py=False):
    """First line of a declaration whose block opens at open_line: its attributes, doc comment and wrapped parameters."""
    j = open_line
    while j > 1 and open_line - j < 12:
        prev, here = lines[j - 2].strip(), lines[j - 1].lstrip()
        if py:
            ok = prev.startswith(("@", "#"))
        else:
            ok = (prev.startswith(("@", "///", "/**", "* ", "*/", "//")) or prev.endswith((",", "("))
                  or here.startswith((")", "->", "throws", "async", "where")))
        if not ok or not prev:
            break
        j -= 1
    return j


def blocks_of(lines, path):
    """[(head, open, end, kind)] for every block; kind 'func' | 'type' | ''."""
    out = []
    if path.endswith(".py"):
        for i, ln in enumerate(lines, 1):
            m = re.match(r"^(\s*)(async\s+def|def|class)\s+\w", ln)
            if not m:
                continue
            ind, end = len(m.group(1).expandtabs()), i
            for j in range(i + 1, len(lines) + 1):
                t = lines[j - 1]
                if not t.strip():
                    continue
                if len(t) - len(t.lstrip()) <= ind and not t.lstrip().startswith((")", "]", "}")):
                    break
                end = j
            out.append((_head(lines, i, py=True), i, end, "type" if m.group(2) == "class" else "func"))
        return out
    stack = []
    js = re.search(r"\.(js|mjs|cjs|ts|tsx|jsx|sh|bash)$", path)
    for i, ln in enumerate(lines, 1):
        for ch in _strip_code(ln):
            if ch == "{":
                stack.append(i)
            elif ch == "}" and stack:
                o = stack.pop()
                h = _head(lines, o)
                text = " ".join(lines[k - 1] for k in range(h, o + 1))
                last = lines[o - 1]
                kind = ("type" if TYPE_RE.search(text) and not FUNC_RE.search(last) else
                        "func" if FUNC_RE.search(text) or (js and METHOD_RE.search(last)) else "")
                out.append((h, o, i, kind))
    return out


def windows_for(lines, path, hunks, ctx):
    n = len(lines)
    blocks = blocks_of(lines, path) if CODE.search(path) else []
    wins = []
    for h in hunks:
        a = h["ns"] if h["nn"] else h["ns"] + 1           # a deletion sits before line ns + 1
        b = h["ns"] + h["nn"] - 1 if h["nn"] else a
        wins.append((max(1, a - ctx), min(n, b + ctx)))
        for L in sorted({a, b}):
            chain = sorted((x for x in blocks if x[1] <= L <= x[2] or x[0] <= L <= x[1]), key=lambda x: x[0])
            funcs = [x for x in chain if x[3] == "func"]
            pick = next((x for x in funcs if x[2] - x[0] + 1 <= DEEP_FN_MAX), None)
            if pick is None and not funcs:
                pick = next((x for x in reversed(chain) if x[3] == "type" and x[2] - x[0] + 1 <= DEEP_TYPE_MAX), None)
            if pick:
                wins.append((pick[0], pick[2]))
            for x in chain:                               # the enclosing types' declaration lines
                if x[3] == "type":
                    wins.append((x[0], x[1]))
    wins = sorted((max(1, a), min(n, b)) for a, b in wins if a <= n)
    merged = []
    for a, b in wins:
        if merged and a <= merged[-1][1] + 2:
            merged[-1] = (merged[-1][0], max(merged[-1][1], b))
        else:
            merged.append((a, b))
    return merged


def render(path, lines, hunks, wins):
    plus, before = set(), collections.defaultdict(list)
    for h in hunks:
        plus.update(range(h["ns"], h["ns"] + h["nn"]))
        before[h["ns"] if h["nn"] else h["ns"] + 1].extend(h["minus"])
    out, n = [], len(lines)
    for a, b in wins:
        if out:
            out.append("  ...")
        for k in range(a, b + 1):
            out.extend("      - " + cut(m) for m in before.get(k, []))
            out.append("%5d %s %s" % (k, "+" if k in plus else " ", cut(lines[k - 1])))
        if b == n:
            out.extend("      - " + cut(m) for m in before.get(n + 1, []))
    if not wins:                                      # an emptied file
        out.extend("      - " + cut(m) for k in sorted(before) for m in before[k])
    return "\n".join(out)


def file_context(ref, f):
    path = f["path"]
    hunks = f["hunks"]
    if f["status"] == "deleted":
        removed = [m for h in hunks for m in h["minus"]]
        body = "\n".join("      - " + cut(m) for m in removed[:300])
        more = "\n  ... (%d more removed lines)" % (len(removed) - 300) if len(removed) > 300 else ""
        return "=== %s (DELETED, %d lines)\n%s%s\n" % (path, len(removed), body, more)
    text = file_at(ref, path)
    if text is None:
        return "=== %s (could not read the new version)\n" % path
    lines = text.split("\n")
    if lines and lines[-1] == "":
        lines.pop()
    vpath = lang_of(path, lines)
    code = bool(CODE.search(vpath))
    ctx = DEEP_CTX if code else DEEP_DOC_CTX
    wins = windows_for(lines, vpath, hunks, ctx)
    body = render(path, lines, hunks, wins)
    if len(body) > DEEP_FILE_MAX and f["status"] != "new":      # a huge file: plain windows of 20 lines
        wins = windows_for(lines, path + ".txt", hunks, 20)
        body = render(path, lines, hunks, wins)
    what = {"new": "NEW FILE", "renamed": "renamed from %s" % f["old"]}.get(f["status"], "changed")
    return "=== %s (%s, %d lines; shown %s)\n%s\n" % (
        path, what, len(lines), ", ".join("%d-%d" % w for w in wins), body)


DECL = [re.compile(r"\bfunc\s+([A-Za-z_]\w*)"), re.compile(r"\bdef\s+([A-Za-z_]\w*)"),
        re.compile(r"^\s*(?:function\s+)?([A-Za-z_][\w-]*)\s*\(\)\s*\{"),              # a shell function
        re.compile(r"\bfunction\s+([A-Za-z_$][\w$]*)"),
        re.compile(r"\b(?:const|let|var)\s+([A-Za-z_$][\w$]*)\s*=\s*(?:async\s*)?(?:function\b|\([^)]*\)\s*=>)")]
STOP = {"init", "body", "main", "setUp", "tearDown", "setup", "teardown", "__init__", "deinit", "description"}
STR = [re.compile(r'"([^"\\\n]{12,160})"'), re.compile(r"'([^'\\\n]{12,160})'"),   # quoted literals, both quotes
       re.compile(r">([^<>\n]*[A-Za-z][^<>\n]{10,158})<")]                        # an HTML text node (page copy)


def _literals(line):
    """The literals of a line that another file may assert or look up: quoted strings and HTML text."""
    return {m.group(1).strip() for rx in STR for m in rx.finditer(line) if len(m.group(1).strip()) >= 12}


LANG = [(re.compile(r"\.swift$"), ["*.swift"]), (re.compile(r"\.py$"), ["*.py"]),
        (re.compile(r"\.(js|mjs|cjs|ts|tsx|jsx)$"), ["*.js", "*.mjs", "*.cjs", "*.ts", "*.tsx", "*.jsx", "*.html"]),
        (re.compile(r"\.(sh|bash)$"), ["*.sh", "*.bash"])]


def _grep(ref, pattern, exclude, fixed=False, ctx=0, where=None):
    """git grep (POSIX ERE: git's -E has no \\b or \\s) in the change's new tree, minus the changed files."""
    args = ["grep", "-n", "-I", "--no-color"] + (["-F"] if fixed else ["-E"]) + (["-C%d" % ctx] if ctx else [])
    args += ["-e", pattern]
    if ref == ":":
        args.insert(1, "--cached")
    elif ref:
        args.append(ref)
    globs = next((g for rx, g in LANG if where and rx.search(where)), ["."])
    args += ["--"] + globs + [":(exclude)%s" % p for p in exclude] + [":(exclude)tools/bench/results"]
    try:
        out = subprocess.run(["git", *args], capture_output=True, text=True, errors="replace").stdout
    except OSError:
        return []
    pre = (ref + ":") if ref and ref != ":" else ""
    return [x[len(pre):] if pre and x.startswith(pre) else x for x in out.split("\n") if x]


TYPE_NAME = re.compile(r"\b(?:class|struct|enum|extension|actor|protocol)\s+([A-Za-z_]\w*)")


def _owner(lines, blocks, line):
    """Name of the innermost type around a new-file line (None at top level)."""
    best = None
    for h, o, e, kind in blocks:
        if kind == "type" and h <= line <= e and (best is None or h >= best[0]):
            m = TYPE_NAME.search(" ".join(lines[k - 1] for k in range(h, o + 1)))
            if m:
                best = (h, m.group(1))
    return best[1] if best else None


def _fname(head):
    """A function's name from its declaration text."""
    for rx in DECL:
        m = rx.search(head)
        if m:
            return m.group(1)
    m = re.search(r"(?:^|\s)(?:async\s+|static\s+)*([A-Za-z_$][\w$]*)\s*\([^;]*\)\s*\{\s*$", head)
    return m.group(1) if m and m.group(1) not in ("if", "for", "while", "switch", "catch", "function") else None


def outside(ref, files, texts=None):
    """Call sites of functions the change declares or re-signs, and uses of string literals it removed, in files the
    change did not touch: the agent review's one real edge (it opened callers) without opening whole files. A common
    name (`changed`, `done`) is narrowed to calls through its own type (`Push.shared.changed(`)."""
    texts = texts or {}
    changed = [f["path"] for f in files] + [f["old"] for f in files if f.get("old")]
    names, removed, added = collections.OrderedDict(), collections.OrderedDict(), set()
    for f in files:
        lines = texts.get(f["path"])
        vpath = lang_of(f["path"], lines)
        blk = blocks_of(lines, vpath) if lines else []
        for h in f["hunks"]:
            for side in ("plus", "minus"):
                for k, ln in enumerate(h[side]):
                    if CODE.search(vpath):
                        for rx in DECL:
                            for m in rx.finditer(ln):
                                nm = m.group(1)
                                if len(nm) < 4 or nm in STOP or nm.startswith("test"):
                                    continue
                                own = _owner(lines, blk, h["ns"] + k) if side == "plus" and lines else None
                                if (nm, own) not in names:
                                    names[(nm, own)] = f["path"]
                    for lit in _literals(ln):
                        (removed.setdefault(lit, f["path"]) if side == "minus" else added.add(lit))
    for f in files:                                       # then the functions whose bodies changed: their callers
        lines = texts.get(f["path"])
        if not lines:
            continue
        blk = blocks_of(lines, lang_of(f["path"], lines))
        for h in f["hunks"]:
            L = h["ns"] if h["nn"] else h["ns"] + 1
            inner = [x for x in blk if x[3] == "func" and x[0] <= L <= x[2]]
            if not inner:
                continue
            x = max(inner, key=lambda b: b[0])
            nm = _fname(" ".join(lines[k - 1] for k in range(x[0], x[1] + 1)))
            if nm and len(nm) >= 4 and nm not in STOP and not nm.startswith("test"):
                own = _owner(lines, blk, x[0])
                if (nm, own) not in names:
                    names[(nm, own)] = f["path"]
    # removed strings first (a test or page still asserting the old copy fails outright), then the call sites
    size, sblocks = 0, []
    test = re.compile(r"(^|/)(tests?|\w*Tests)/|(^|/)test_|_test\.|Tests?\.swift$")
    gone = sorted((x for x in removed if x not in added), key=lambda x: bool(test.search(removed[x])))
    for lit in gone[:40]:                                 # copy removed from pages and code first, tests' own last
        hits = _grep(ref, lit, changed, fixed=True)
        if hits:
            b = '--- "%s"  [removed in %s]: still in %d place(s)\n%s' % (
                lit, removed[lit], len(hits), "\n".join(cut(x)[:240] for x in hits[:6]))
            if size + len(b) > DEEP_OUTSIDE_MAX // 2:
                break
            sblocks.append(b)
            size += len(b)
    out = []
    typed = {nm for nm, own in names if own}
    for (nm, own), where in [x for x in names.items() if x[0][1] or x[0][0] not in typed][:30]:
        rx = r"(^|[^A-Za-z0-9_$])%s[[:space:]]*\(" % re.escape(nm)
        hits = _grep(ref, rx, changed, where=where)
        label = "%s%s(" % (own + "." if own else "", nm)
        if own:                                          # prefer calls through its own type (`Push.shared.changed(`)
            rx2 = r"(^|[^A-Za-z0-9_])%s[A-Za-z0-9_.]*\.%s[[:space:]]*\(" % (re.escape(own), re.escape(nm))
            narrow = _grep(ref, rx2, changed, where=where)
            if narrow:
                rx, hits = rx2, narrow
            elif len(hits) > 25:
                continue
        if not hits:
            continue
        if len(hits) > 25:
            block = "--- %s  [declared in %s]: %d uses outside the change (too many to list)" % (label, where, len(hits))
        else:
            near = _grep(ref, rx, changed, ctx=2, where=where)
            block = "--- %s  [declared in %s]: %d uses outside the change\n%s" % (
                label, where, len(hits), "\n".join(cut(x)[:240] for x in near[:60]))
        if size + len(block) > DEEP_OUTSIDE_MAX:
            break
        out.append(block)
        size += len(block)
    text = ""
    if out:
        text += ("=== OUTSIDE THE CHANGE: call sites of functions the change declares or re-signs (files it did "
                 "not touch)\n" + "\n".join(out) + "\n")
    if sblocks:
        text += ("=== OUTSIDE THE CHANGE: string literals the change removed that files it did not touch still "
                 "contain\n" + "\n".join(sblocks) + "\n")
    return text


def deep_context(args, keep):
    """(header, [file sections], outside text) for the deep review."""
    ref = end_ref(args)
    files = [f for f in parse_u0(git("diff", "-U0", "-M", *args, "--", *keep)) if f["path"] and not f["binary"]]
    stat = git("diff", "--numstat", "-M", *args, "--", *keep).strip().split("\n")
    header = "FILES CHANGED (%d): %s" % (len(files), "; ".join(
        "%s (+%s -%s)" % (x.split("\t")[2], x.split("\t")[0], x.split("\t")[1]) for x in stat if x.count("\t") >= 2))
    texts = {}
    for f in files:
        if f["status"] != "deleted" and (CODE.search(f["path"]) or "." not in os.path.basename(f["path"])):
            t = file_at(ref, f["path"])
            if t is not None and CODE.search(lang_of(f["path"], t.split("\n", 1))):
                texts[f["path"]] = t.split("\n")

    def is_code(f):
        return f["path"] in texts or bool(CODE.search(f["path"]))
    # the risky code first, then other code, tests, docs: a split keeps the core of the change in one part
    files.sort(key=lambda f: (0 if is_risky(f["path"]) else
                              1 if is_code(f) and not TESTPATH.search(f["path"]) else
                              2 if is_code(f) else 3))
    return header, [file_context(ref, f) for f in files], outside(ref, files, texts)


def deep_pack(sections, limit=DEEP_CHUNK):
    parts, cur = [], ""
    for s in sections:
        if cur and len(cur) + len(s) > limit:
            parts.append(cur)
            cur = ""
        cur += s + "\n"
    if cur.strip():
        parts.append(cur)
    return parts


# ---------- the API ----------

def key():
    if os.environ.get("CEREBRAS_API_KEY"):
        return os.environ["CEREBRAS_API_KEY"]
    try:
        with open(ENV_FILE) as f:
            lines = f.read().split("\n")
    except OSError:
        lines = []
    for line in lines:
        m = re.match(r"^(?:export\s+)?CEREBRAS_API_KEY=(.*)$", line.strip())
        if m and m.group(1).strip().strip('"').strip("'"):
            return m.group(1).strip().strip('"').strip("'")
    fail(1, "review-diff: CEREBRAS_API_KEY missing from the environment and %s" % ENV_FILE)


def add_usage(a, b):
    return {k: a.get(k, 0) + b.get(k, 0) for k in set(a) | set(b)}


def call(system, user, effort="medium", max_out=40000):
    """One chat call: (answer, usage) with usage = the API's own numbers {in, out, cached, reasoning, calls}.
    qwen reasons first: at 12k tokens it spent them all thinking and answered nothing (2026-11-16); medium effort
    on a 40k-token diff thought ~20k tokens and answered in 18 s (~$0.07). An empty answer is retried once at low."""
    body = {"model": MODEL, "max_completion_tokens": max_out, "temperature": 0.2, "reasoning_effort": effort,
            "messages": [{"role": "system", "content": system}, {"role": "user", "content": user}]}
    req = urllib.request.Request(URL, data=json.dumps(body).encode(), method="POST", headers={
        "Authorization": "Bearer " + key(), "Content-Type": "application/json", "User-Agent": "curl/8.7.1"})
    for attempt in range(5):
        try:
            with urllib.request.urlopen(req, timeout=600) as r:
                d = json.load(r)
            u = d.get("usage") or {}
            usage = {"in": u.get("prompt_tokens", 0), "out": u.get("completion_tokens", 0), "calls": 1,
                     "cached": (u.get("prompt_tokens_details") or {}).get("cached_tokens") or 0,
                     "reasoning": (u.get("completion_tokens_details") or {}).get("reasoning_tokens") or 0}
            text = (d["choices"][0].get("message") or {}).get("content") or ""
            if not text.strip() and effort != "low":     # out of tokens while reasoning: once more, thinking less
                print("review-diff: an empty answer at %s effort (finish_reason %s, %d output tokens): once more at low"
                      % (effort, d["choices"][0].get("finish_reason"), usage["out"]), file=sys.stderr, flush=True)
                t2, u2 = call(system, user, "low", max_out)
                return t2, add_usage(usage, u2)
            return text, usage
        except urllib.error.HTTPError as e:
            if e.code == 402:
                fail(3, "review-diff: Cerebras is out of credit (HTTP 402): no review ran; top up the account and run "
                        "it again")
            if e.code in (429, 500, 502, 503, 504) and attempt < 4:
                time.sleep(RETRY_SLEEP * (attempt + 1))
                continue
            fail(1, "review-diff: Cerebras HTTP %d: %s" % (e.code, e.read()[:300].decode("utf-8", "replace")))
        except (urllib.error.URLError, TimeoutError, ConnectionError) as e:   # a network timeout or reset: retry
            if attempt < 4:
                time.sleep(RETRY_SLEEP * (attempt + 1))
                continue
            fail(1, "review-diff: Cerebras unreachable after 5 tries: %s" % e)
    fail(1, "review-diff: Cerebras gave no answer after 5 tries")


def usd_of(u):
    return (u.get("in", 0) * PRICE[0] + u.get("out", 0) * PRICE[1]) / 1e6


def verdict(text):
    m = re.search(r"VERDICT:\s*\**\s*(CLEAN|FINDINGS)", text)
    return m.group(1) if m else "UNKNOWN"


def overall(reports):
    v = [verdict(r) for r in reports]
    return "FINDINGS" if "FINDINGS" in v else "CLEAN" if v and all(x == "CLEAN" for x in v) else "UNKNOWN"


def deep_review(brief, args, keep, out, scope=""):
    header, sections, outside_text = deep_context(args, keep)
    parts = deep_pack(sections, DEEP_CHUNK - len(outside_text))
    reports, usage = [], {}
    for n, p in enumerate(parts, 1):
        user = "BRIEF:\n%s\n\nTHE CHANGE (%s; part %d of %d)\n%s\n\n%s\n%s" % (
            brief, " ".join(args), n, len(parts), header, p, outside_text)
        for lens, system, effort, max_out in DEEP_LENSES:
            r, u = call(system, user, DEEP_EFFORT or effort, max_out)
            reports.append("## Lens: %s (part %d of %d)\n\n%s" % (lens, n, len(parts), r.strip()))
            usage = add_usage(usage, u)
    v = overall(reports)
    usd = usd_of(usage)
    chars = sum(len(p) for p in parts) + len(outside_text) * len(parts)
    with open(out, "w") as f:
        f.write("# Deep review (%s, %d files, %s, %d call(s), %d in / %d out tokens (API usage), $%.3f)\n\n"
                "VERDICT: %s\n\n%s; deep context in %d part(s)\n\n"
                % (" ".join(args), len(sections), MODEL, usage.get("calls", 0), usage.get("in", 0),
                   usage.get("out", 0), usd, v, scope or "SCOPE: the change", len(parts)))
        f.write("\n\n---\n\n".join(reports) + "\n")
    return {"deep": v, "deep_report": out, "deep_calls": usage.get("calls", 0), "deep_parts": len(parts),
            "deep_chars": chars, "deep_tin": usage.get("in", 0), "deep_tout": usage.get("out", 0),
            "deep_cached": usage.get("cached", 0), "deep_reasoning": usage.get("reasoning", 0),
            "deep_usd": round(usd, 4)}


# ---------- the ledger ----------

def ledger_lines():
    """Every whole line of the ledger; a torn one (a run killed while it wrote) is skipped."""
    rows = []
    try:
        with open(LEDGER) as f:
            for x in f:
                try:
                    r = json.loads(x) if x.strip() else None
                except ValueError:
                    continue
                if isinstance(r, dict):
                    rows.append(r)
    except FileNotFoundError:
        pass
    return rows


def summary():
    rows = ledger_lines()
    days = {}
    for r in rows:
        d = days.setdefault(r["at"][:10], collections.Counter())
        d["n"] += 1
        d["usd"] += r.get("usd", 0) + r.get("deep_usd", 0) + r.get("full_usd_est", 0)
        d["qf"] += r.get("quick") == "FINDINGS"
        if r.get("deep"):
            d["deep"] += 1
            d["df"] += r["deep"] == "FINDINGS"
            d["dusd"] += r.get("deep_usd", 0)
        if r.get("full"):
            d["full"] += 1
            d["ff"] += r["full"] == "FINDINGS"
        d["miss"] += bool(r.get("miss"))
    for day, d in sorted(days.items()):
        line = "%s  reviews %3d  $%6.2f  quick FINDINGS %3d  deep %2d (FINDINGS %2d, $%.2f)" % (
            day, d["n"], d["usd"], d["qf"], d["deep"], d["df"], d["dusd"])
        if d["full"]:
            line += "  old full agent %2d (FINDINGS %2d, ~$3.8 each est.)" % (d["full"], d["ff"])
        print(line + "  AUDIT MISSES %d" % d["miss"])
    for r in rows[-200:]:
        if r.get("miss"):
            print("MISS", r["at"], r["range"], r.get("deep_report") or r.get("full_report", ""))


def main():
    a = sys.argv[1:]
    if a[:1] == ["--ledger"]:
        return summary()
    if not a or not os.path.isfile(a[0]):
        fail(2, __doc__.strip())
    with open(a[0]) as f:
        brief = f.read()
    rng, out, audit_ok, quick_only, force_deep, deep_only, paths = None, None, True, False, False, False, []
    i = 1
    while i < len(a):
        if a[i] == "--":
            paths = a[i + 1:]
            break
        if a[i] == "--out" and i + 1 < len(a):
            out, i = os.path.abspath(a[i + 1]), i + 2
            continue
        if a[i] == "--no-audit":
            audit_ok = False
        elif a[i] == "--quick-only":      # a re-run of the quick part alone (the deep one already ran)
            audit_ok, quick_only = False, True
        elif a[i] == "--deep":            # the deep review too, whatever the paths (an explicit request)
            force_deep = True
        elif a[i] == "--deep-only":       # the deep review alone (a replay, or a re-run of the deep part)
            force_deep = deep_only = True
        elif a[i].startswith("-") and a[i] != "--staged":
            fail(2, "review-diff: unknown option %s\n\n%s" % (a[i], __doc__.strip()))
        else:
            rng = a[i]
        i += 1
    cwd = os.getcwd()
    try:
        top = git("rev-parse", "--show-toplevel").strip()
        os.chdir(top)                     # diff names are root-relative; pathspecs given here are made so too
        paths = [os.path.relpath(os.path.join(cwd, p), top) for p in paths]
        args, names, keep, text, cut_lines = diff_for(rng, paths)
    except subprocess.CalledProcessError as e:
        fail(1, "review-diff: git failed: %s" % (e.stderr or "").strip()[:300])
    if not text:
        fail(1, "review-diff: no reviewable change in %s%s" % (" ".join(args), " -- " + " ".join(paths) if paths else ""))
    out = out or os.path.join(os.environ.get("TMPDIR", "/tmp"), "review-diff-%d.md" % int(time.time()))
    parts = pack(text)
    left_out = [n for n in names if n not in keep]
    scope = "SCOPE: the whole diff (%d characters, %d file(s)%s) in %d part(s)" % (
        len(text), len(keep), "; paths " + " ".join(paths) if paths else "", len(parts))
    if left_out:
        scope += "; left out (images, binaries, bench data): %s" % ", ".join(left_out[:12]) + (
            " and %d more" % (len(left_out) - 12) if len(left_out) > 12 else "")
    if cut_lines:
        scope += ("; %d line(s) cut to %d characters (%d in .md files; their tails were not reviewed: read them by hand)"
                  % (cut_lines, LINE, LINE_MD))
    quick, qu = "SKIPPED", {}
    if not deep_only:
        reports = []
        for n, p in enumerate(parts, 1):
            r, u = call(SYSTEM, "BRIEF:\n%s\n\nDIFF (part %d of %d):\n%s" % (brief, n, len(parts), p))
            reports.append(r.strip())
            qu = add_usage(qu, u)
        quick = overall(reports)
        with open(out, "w") as f:
            f.write("# Quick review (%s, %d files, %s, %d call(s), %d in / %d out tokens, $%.3f)\n\nVERDICT: %s\n\n%s\n\n"
                    % (" ".join(args), len(keep), MODEL, qu.get("calls", 0), qu.get("in", 0), qu.get("out", 0),
                       usd_of(qu), quick, scope))
            f.write("\n\n---\n\n".join(("## Part %d of %d\n\n" % (n, len(parts)) if len(parts) > 1 else "") + r
                                        for n, r in enumerate(reports, 1)) + "\n")
    risky = sorted(n for n in names if is_risky(n))
    n_before = len(ledger_lines())
    audit = audit_ok and not deep_only and (n_before + 1) % AUDIT_EVERY == 0
    rec = {"at": datetime.datetime.now().isoformat(timespec="seconds"), "cwd": cwd, "range": " ".join(args),
           "paths": paths, "files": len(keep), "parts": len(parts), "cut_lines": cut_lines, "model": MODEL,
           "calls": qu.get("calls", 0), "tin": qu.get("in", 0), "tout": qu.get("out", 0),
           "usd": round(usd_of(qu), 4), "quick": quick, "risk": risky[:10], "audit": audit,
           "report": None if deep_only else out}
    if (risky or audit or force_deep) and not quick_only:
        why = ("requested" if force_deep else "RISK (%s)" % ", ".join(risky[:4]) if risky
               else "AUDIT sample (every %d)" % AUDIT_EVERY)
        print("review-diff: %s: running the deep review ..." % why, flush=True)
        rec.update(deep_review(brief, args, keep, out if deep_only else re.sub(r"(\.md)?$", "-deep.md", out, 1), scope))
        if rec["deep"] == "FINDINGS" and quick == "CLEAN":
            rec["miss"] = True
    os.makedirs(os.path.dirname(LEDGER) or ".", exist_ok=True)
    with open(LEDGER, "a+b") as f:
        f.seek(0, os.SEEK_END)
        torn = False
        if f.tell():                              # a torn last line: this line starts on a line of its own
            f.seek(-1, os.SEEK_END)
            torn = f.read(1) != b"\n"
        f.write(("\n" if torn else "").encode() + (json.dumps(rec) + "\n").encode())
    if cut_lines or left_out:
        print("review-diff: " + scope)
    for kind, v in (("quick", quick), ("deep", rec.get("deep"))):
        if v == "UNKNOWN":
            print("review-diff: NO VERDICT from the %s review (an empty or unparsable answer): it does not count as "
                  "clean; run it again on a smaller RANGE (one commit, or one area with -- PATHSPEC)." % kind)
    print("review-diff: quick %s ($%.3f, %d in / %d out, %d part(s)), report %s%s" % (
        quick, rec["usd"], rec["tin"], rec["tout"], len(parts), rec["report"],
        "; deep %s ($%.3f, %d call(s), %d in / %d out), report %s" % (
            rec["deep"], rec["deep_usd"], rec["deep_calls"], rec["deep_tin"], rec["deep_tout"], rec["deep_report"])
        if rec.get("deep") else ""))
    if rec.get("miss"):
        print("review-diff: AUDIT MISS: the deep review found issues the quick review called clean: fix them and say "
              "so in the report.")


if __name__ == "__main__":
    main()

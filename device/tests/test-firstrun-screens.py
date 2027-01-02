#!/usr/bin/env python3
"""test-firstrun-screens.py: render every first-run screen off the device and check the layout.

Loads rootfs/bin/omarkable-firstrun-ui as a module (no terminal, no root helper), draws each step
for both writing hands at the panel's terminal size (34 rows x 102 columns: foot 13 pt full screen
on the 2160x1620 scale-2 output, measured on the tablet) and a smaller one, and checks:
  - no two tap targets overlap (the welcome screen's whole-screen target excepted), all inside the screen
  - the PIN screen offers "No PIN for now" at the first run and when none is set, never once a PIN exists
  - the reMarkable's settings preselect Mac style and the layout (state/remarkable.env)
  - the time zone grid starts with the system's zone, search finds cities, UTC reads "UTC"
  - five tour pages, each with Next (Done on the last) and a Skip link on all but the last
  - Back and Next as real buttons (9 mm or more) in the bottom row of every step, Next going on with
    the screen's choice; Done ends the last screen; Finnish is not in the layout grid's last corner
  - Settings > PIN (modes pin and pin-remove, a fake root helper): only the PIN screens, the current
    PIN first, no secret drawn; the root helper's pin command itself (crypt stubbed)
  - the lock screen's Forgot PIN? button and its two lines; a PIN reset by root (omarkable pin reset):
    the lock asks for a new PIN at once and that is the unlock; the root helper's reset and restore
  - the lock logo's cache: an update that installs the same artwork anew (new mtime) keeps it, new
    artwork is decoded again
  - the lock screen's sun: a 12 mm target in the top right corner, kept off the edges (ink 6 to 9 mm from the top
    and the right), a tap sets the front light's next step
    (Off, Low, Medium, Full) through omarkable-status light-set without the PIN, a partial update
Host only (python3 3.9+ with zoneinfo and a tz database). Exit 0 when every check passed.
  device/tests/test-firstrun-screens.py [--show STEP]   (--show prints that screen as text)
"""
import atexit
import importlib.machinery
import importlib.util
import os
import shutil
import sys
import tempfile

HERE = os.path.dirname(os.path.realpath(__file__))
UI = os.environ.get("OMK_FIRSTRUN_UI") or os.path.join(HERE, "..", "..", "rootfs", "bin", "omarkable-firstrun-ui")
failed = 0


def ok(m):
    print("ok   " + m)


def bad(m):
    global failed
    failed = 1
    print("FAIL " + m)


state = tempfile.mkdtemp(prefix="omk-fr-state.")
atexit.register(shutil.rmtree, state, True)
os.environ["OMK_STATE_DIR"] = state
with open(os.path.join(state, "session.conf"), "w") as f:
    f.write("# test\nOMK_TIMEZONE=America/New_York\n")
with open(os.path.join(state, "remarkable.env"), "w") as f:
    f.write("RM_INPUT_FLAVOR=Apple\nRM_INPUT_LOCALE=de_DE\n")

loader = importlib.machinery.SourceFileLoader("fui", UI)
spec = importlib.util.spec_from_loader("fui", loader)
assert spec is not None
fui = importlib.util.module_from_spec(spec)
loader.exec_module(fui)
fui.logo_path = lambda **_: None  # no branding here: the screens draw without the logo


def render(app, rows=34, cols=102):
    cv = fui.Canvas(rows, cols)
    app.draw(cv)
    return cv


def text(cv):
    return "\n".join("".join(ch for ch, _ in row).rstrip() for row in cv.cells)


def overlaps(cv):
    hs = [h for h in cv.hits if not (h[0] == 0 and h[1] == 0 and h[2] >= cv.rows and h[3] >= cv.cols)]
    out = []
    for i, a in enumerate(hs):
        if a[0] < 0 or a[1] < 0 or a[2] > cv.rows + 1 or a[3] > cv.cols + 3:
            out.append(("outside", a))
        for b in hs[i + 1:]:
            if a[0] < b[2] and b[0] < a[2] and a[1] < b[3] and b[1] < a[3]:
                out.append((a, b))
    return out


def app(mode="wizard", hand="right"):
    a = fui.App(mode)
    a.hand = a.ans["hand"] = hand
    return a


show = sys.argv[sys.argv.index("--show") + 1] if "--show" in sys.argv else None
steps = ["welcome", "pin", "pin2", "style", "mod", "layout", "hand", "tz", "tzsearch", "done", "saving"]
for size in ((34, 102), (28, 90)):
    for hand in ("right", "left"):
        for st in steps:
            a = app(hand=hand)
            a.go(st)
            if st == "tzsearch":
                a.query = "new"
            cv = render(a, *size)
            if show == st and size == (34, 102) and hand == "right":
                print(text(cv))
            ov = overlaps(cv)
            if ov:
                bad("%s %s %dx%d: overlapping or outside targets %s" % (st, hand, size[0], size[1], ov[:2]))
        for t in range(fui.TOUR_PAGES):
            a = app(hand=hand)
            a.go("tour")
            a.tour = t
            cv = render(a, *size)
            if show == "tour%d" % (t + 1) and size == (34, 102):
                print(text(cv))
            acts = [h[4][0] for h in cv.hits]
            last = t == fui.TOUR_PAGES - 1
            if overlaps(cv) or "next" not in acts or (("finish" in acts) == last):
                bad("tour page %d (%s, %dx%d): targets %s" % (t + 1, hand, size[0], size[1], acts))
ok("every screen and tour page: tap targets inside the screen, none overlapping (2 sizes, both hands)")

a = app()
a.go("pin")
acts = [h[4][0] for h in render(a).hits]
ok("first run offers No PIN for now") if "nopin" in acts else bad("no nopin link at the first run: %s" % acts)
a = app("reconfigure")
a.has_pin, a.old = True, "123456"
a.go("pin")
acts = [h[4][0] for h in render(a).hits]
ok("a set PIN cannot be dropped in reconfigure") if "nopin" not in acts else bad("nopin offered with a PIN set")
a = app("reconfigure")
a.go("pin")
acts = [h[4][0] for h in render(a).hits]
ok("reconfigure without a PIN still offers No PIN for now") if "nopin" in acts else bad("reconfigure without PIN: %s" % acts)

a = app()
if a.ans["cmd"] == "mac" and a.from_rm["cmd"] and a.ans["layout"] == "de" and a.from_rm["layout"]:
    ok("reMarkable settings preselect Mac style and the German layout")
else:
    bad("preselection: %s %s" % (a.ans, a.from_rm))
a.go("style")
if a.options()[a.sel][0] == "mac" and "reMarkable" in text(render(a)):
    ok("style screen: Mac focused, says it came from the reMarkable")
else:
    bad("style screen preselection")
a.go("tz")
opts = a.options()
if opts[0][0] == "America/New_York" and opts[-1][0] == "@search" and dict((o[0], o[1]) for o in opts).get("UTC") == "UTC":
    ok("time zones: system zone first, Search last, UTC reads UTC")
else:
    bad("time zone options %s" % (opts[:2],))
a.query = "oslo"
a.go("tzsearch")
a.query = "oslo"
res = a.options()
ok("search 'oslo' finds Europe/Oslo") if res and res[0][0] == "Europe/Oslo" else bad("search oslo: %s" % (res[:3],))
a.query = "new york"
res = a.options()
ok("search 'new york' finds America/New_York") if res and res[0][0] == "America/New_York" else bad("search new york: %s" % (res[:3],))
a.query = "par"
res = a.options()
ok("search 'par': Paris first") if res and res[0][0] == "Europe/Paris" else bad("search par: %s" % (res[:3],))

# flow: style mac skips the Super key question; hand leads to tz; nopin leads to style
a = app()
a.go("pin")
a.action(("nopin",))
s1 = a.step
a.choose(1 if a.options()[1][0] == "mac" else 0)
s2 = a.step
a.go("hand")
a.choose(0)
s3 = a.step
if (s1, s2, s3) == ("style", "layout", "tz") and a.secret_kind == "none":
    ok("flow: No PIN -> style -> (Mac) layout ... hand -> time zone")
else:
    bad("flow %s %s %s %s" % (s1, s2, s3, a.secret_kind))

# Back and Next on every step (the operator, 2026-12-26: \"do not make the < Back so small. Make it a
# proper button, and next to it add Next >\"): real buttons in the bottom row, Back on the left and
# Next on the right, each at least 9 mm both ways at the panel's cell size (2160 x 1620 px at 229 ppi
# over 34 x 102 cells), Next going on with what the screen shows; Done on the last screen.
MM = 25.4 / 229
BACK, NEXT, DONE = "\u2039 Back", "Next \u203a", "Done"  # the operator's words


def label(cv, h):
    row = cv.cells[min(cv.rows - 1, (h[0] + h[2] - 1) // 2)]
    return "".join(ch for ch, _ in row[h[1]:h[3]]).strip(" \u2502\u2503")


def nav_hits(cv):
    return {h[4][0]: h for h in cv.hits if h[4][0] in ("back", "fwd", "next", "finish")}


cell = (2160 / 102, 1620 / 34)
nav_bad = []
for size in ((34, 102), (28, 90)):
    for hand in ("right", "left"):
        for st in ("pin", "pin2", "style", "mod", "layout", "hand", "tz", "tzsearch"):
            a = app(hand=hand)
            a.go(st)
            cv = render(a, *size)
            n = nav_hits(cv)
            bk, fw = n.get("back"), n.get("fwd")
            where = "%s %s %dx%d" % (st, hand, size[0], size[1])
            if not (bk and fw):
                nav_bad.append("%s: no Back or Next (%s)" % (where, sorted(n)))
                continue
            if label(cv, bk) != BACK or label(cv, fw) != NEXT:
                nav_bad.append("%s: labels %r %r" % (where, label(cv, bk), label(cv, fw)))
            if bk[0] != fw[0] or bk[3] > fw[1] or fw[2] < size[0] - 2:
                nav_bad.append("%s: not one bottom row, Back left of Next: %s %s" % (where, bk[:4], fw[:4]))
            if size == (34, 102):
                for h in (bk, fw):
                    mm_h, mm_w = (h[2] - h[0]) * cell[1] * MM, (h[3] - h[1]) * cell[0] * MM
                    if mm_h < 9 or mm_w < 9:
                        nav_bad.append("%s: %s is %.1f x %.1f mm" % (where, h[4][0], mm_w, mm_h))
        a = app(hand=hand)
        a.secret_kind = "none"
        a.go("done")
        cv = render(a, *size)
        n = nav_hits(cv)
        if "back" in n or "finish" not in n or label(cv, n["finish"]) != DONE:
            nav_bad.append("done %s %s: %s" % (hand, size, sorted(n)))
        a = app(hand=hand)
        a.go("tour")
        a.tour = fui.TOUR_PAGES - 1
        cv = render(a, *size)
        n = nav_hits(cv)
        if "next" not in n or label(cv, n["next"]) != DONE or "back" not in n:
            nav_bad.append("last tour page %s %s: %s" % (hand, size, sorted(n)))
ok("Back and Next buttons on every step (9 mm or more), Done on the last screen and tour page") if not nav_bad \
    else bad("navigation buttons: %s" % nav_bad[:4])

# Next takes what the screen shows: the typed PIN, the focused (preselected) choice, the search result.
a = app()
a.go("pin")
for d in "135790":
    a.entry += d
a.action(("fwd",))
s1 = a.step
a.entry = "135790"
a.action(("fwd",))
s2 = a.step
a.go("layout")
pre = a.options()[a.sel][0]
a.action(("fwd",))
s3, lay = a.step, a.ans["layout"]
a.save = lambda: None  # no root helper here
a.go("tzsearch")
a.query = "oslo"
a.action(("fwd",))
saved = []
a2 = app()
a2.save = lambda: saved.append(a2.ans["tz"])
a2.go("tz")
first = a2.options()[a2.sel][0]
a2.action(("fwd",))
a3 = app()
a3.go("pin")
a3.action(("fwd",))
if (s1, s2, s3, lay) == ("pin2", "style", "hand", "de") and pre == "de" and a.ans["tz"] == "Europe/Oslo" \
        and saved == [first] and a3.step == "pin" and "6 digits" in a3.msg:
    ok("Next: PIN entered -> again -> style; preselected layout kept; search result taken; time zone saves")
else:
    bad("Next: %s %s %s %s pre=%s tz=%s saved=%s empty-pin=%s %r" % (s1, s2, s3, lay, pre, a.ans["tz"], saved,
                                                                   a3.step, a3.msg))

# Finnish no longer sits in the grid's bottom right corner, where people look for a way on.
a = app()
a.ans["layout"] = "us"
a.go("layout")
names = [o[1] for o in a.options()]
if names[-2:] == ["Finnish", "Danish"]:
    ok("layout grid: Finnish then Danish (Danish in the bottom right corner)")
else:
    bad("layout order %s" % names)

# Settings > General > PIN (the operator, 2026-12-26: "When I went to set up my pin, it went through the
# whole setup. We should have just a pin/password change option"): the pin modes open only the PIN
# screens, ask the current PIN before a change or removal, save through the root helper's pin
# command (secrets on its stdin only) and never draw a secret.
class FakeRoot:
    def __init__(self, kind, current="111111"):
        self.kind, self.current, self.calls = kind, current, []

    def __call__(self, cmd, data=""):
        self.calls.append((cmd, data))
        kv = dict(ln.split("=", 1) for ln in data.splitlines() if "=" in ln)
        if cmd == "status":
            return 0, {"kind": self.kind, "wait": "0"}, ""
        if cmd == "verify":
            return (0, {"result": "ok"}, "") if data.strip() == self.current else (1, {"result": "wrong", "wait": "0"}, "")
        if cmd == "pin":
            if self.kind != "none" and kv.get("old") != self.current:
                return 1, {"result": "wrong", "wait": "0"}, ""
            if self.kind == "none" and kv.get("kind") == "none":
                return 2, {"result": "none"}, ""
            return 0, {"result": "ok"}, ""
        return 2, {}, "unexpected command " + cmd


def pin_app(mode, kind):
    fake = FakeRoot(kind)
    fui.root_helper = fake
    a = fui.App(mode)
    a.render = lambda *_a, **_k: None
    a.start()
    return a, fake


def type_pin(a, digits):
    for d in digits:
        a.action(("digit", d))


seen, pin_bad = [], []


def look(a):
    for size in ((34, 102), (28, 90)):
        for hand in ("right", "left"):
            a.hand = hand
            cv = render(a, *size)
            seen.append(text(cv))
            if overlaps(cv):
                pin_bad.append("%s %s %s %s: overlapping targets" % (a.mode, a.step, hand, size))
            acts = [h[4][0] for h in cv.hits]
            if "nopin" in acts:
                pin_bad.append("%s %s: No PIN for now offered" % (a.mode, a.step))
    a.hand = "right"


real_helper = fui.root_helper
real_boottime = getattr(fui, "boottime", None)
# Change: current PIN, new one twice, saved alone; no other step on the way
a, fake = pin_app("pin", "pin")
steps = [a.step]
look(a)
type_pin(a, "111111")
steps.append(a.step)
look(a)
type_pin(a, "222222")
steps.append(a.step)
type_pin(a, "222222")
steps.append(a.step)
look(a)
saves = [c for c in fake.calls if c[0] in ("pin", "apply")]
if steps == ["current", "pin", "pin2", "pindone"] and len(saves) == 1 and saves[0][0] == "pin" \
        and "kind=pin\nsecret=222222\n" in saves[0][1] and "old=111111" in saves[0][1] and "mod=" not in saves[0][1] \
        and a.note[0] == "PIN changed":
    ok("Change PIN: current PIN, new PIN twice, saved with the pin command alone, then PIN changed and Done")
else:
    bad("Change PIN flow %s, saves %s, note %s" % (steps, [c[0] for c in saves], getattr(a, "note", None)))
cv = render(a)
n = nav_hits(cv)
ok("the PIN's last screen ends in Done") if "finish" in n and label(cv, n["finish"]) == DONE and "back" not in n \
    else bad("pindone targets %s" % sorted(n))
# Set: no current PIN asked when none is set
a, fake = pin_app("pin", "none")
s0 = a.step
look(a)
type_pin(a, "333333")
type_pin(a, "333333")
saves = [c for c in fake.calls if c[0] in ("pin", "apply")]
if s0 == "pin" and a.step == "pindone" and len(saves) == 1 and "old=" not in saves[0][1] and a.note[0] == "PIN set":
    ok("Set PIN with none set: straight to Choose a PIN, saved without an old one")
else:
    bad("Set PIN: first step %s, now %s, saves %s, note %s" % (s0, a.step, saves, getattr(a, "note", None)))
# Remove: a wrong PIN is refused, the right one removes it
a, fake = pin_app("pin-remove", "pin")
s0 = a.step
type_pin(a, "999999")
wrong = (a.step, a.msg)
type_pin(a, "111111")
pins = [c[1] for c in fake.calls if c[0] == "pin"]
if s0 == "current" and wrong[0] == "current" and wrong[1].startswith("Wrong PIN") and a.step == "pindone" \
        and a.note[0] == "PIN removed" and pins == ["kind=none\nold=999999\n", "kind=none\nold=111111\n"]:
    ok("Remove PIN: the current PIN first (a wrong one refused), then removed through the pin command")
else:
    bad("Remove PIN: %s %s %s %s %s" % (s0, wrong, a.step, getattr(a, "note", None), pins))
a, fake = pin_app("pin-remove", "none")
ok("Remove PIN with none set: says so, nothing sent") if a.step == "pindone" and a.note[0] == "No PIN is set" \
    and not [c for c in fake.calls if c[0] == "pin"] else bad("remove without PIN: %s %s" % (a.step, fake.calls))
# Back on the first screen closes with nothing changed
a, fake = pin_app("pin", "pin")
a.action(("back",))
ok("Back on Enter your current PIN closes, nothing saved") if a.finished and a.rc == 0 and \
    [c[0] for c in fake.calls] == ["status"] else bad("back from current: %s %s" % (a.finished, fake.calls))
leaks = [t for t in seen if any(x in t for x in ("111111", "222222", "333333"))]
ok("no PIN screen draws a typed PIN; no target overlaps; No PIN for now never offered") if not leaks and not pin_bad \
    else bad("pin screens: %d with a PIN drawn, %s" % (len(leaks), pin_bad[:3]))
fui.root_helper = real_helper

# The lock screen's Forgot PIN? (the owner, 2026-12-27): only a button at the bottom by default, a
# proper touch target like Back and Next; a tap, a pen tap or Tab shows two lines (where to run what,
# then the exact ssh command with the installer's key from state/install.env and the Wi-Fi addresses),
# a second tap hides them. The owner again (2026-12-27, seen on the panel): only the button until it is
# tapped, and the tap REPLACES the button with the two lines (a tap on them or any key hides them):
# "SSH as root to this tablet. Known addresses: ..." with only the addresses there now (the cable's
# 10.11.99.1 only while it is up), then the command with "root@<one of known IPs>" (the owner's words), never the
# cable's address as if it were the only one.
fui.wifi_addresses = lambda: ["192.0.2.7", "198.51.100.9", "omarkable.local"]
fui.usb_up = lambda: True
with open(os.path.join(state, "install.env"), "w") as f:
    f.write("OMK_SSH_KEY_HINT=~/.ssh/agents_key\nOMK_SSH_KEY_FINGERPRINT=SHA256:abc\n")
hint_bad = []
for full in (True, False):
    fui.FULL_MODE = full
    for size in ((34, 102), (28, 90)):
        for hand in ("right", "left"):
            a, fake = pin_app("lock", "pin")
            a.hand = hand
            where = "%s %s %dx%d" % ("full" if full else "light", hand, size[0], size[1])
            cv = render(a, *size)
            hb = [h for h in cv.hits if h[4][0] == "hint"]
            if a.step != "lock" or len(hb) != 1 or "ssh -i" in text(cv) or overlaps(cv):
                hint_bad.append("%s: hidden state %s %s %s" % (where, a.step, hb, overlaps(cv)[:1]))
                continue
            h = hb[0]
            if label(cv, h) != "Forgot PIN?" or h[2] < size[0] - 1 or \
                    (size == (34, 102) and ((h[2] - h[0]) * cell[1] * MM < 9 or (h[3] - h[1]) * cell[0] * MM < 9)):
                hint_bad.append("%s: button %s %r" % (where, h[:4], label(cv, h)))
            a.action(("hint",))
            cv = render(a, *size)
            t = text(cv)
            lines = [ln.strip() for ln in t.splitlines() if "SSH as root" in ln or "ssh -i" in ln]
            cmd = "omarkable pin reset" if full else "omarkable/bin/omarkable pin reset"
            want2 = next(w2 for w2 in ("ssh -i ~/.ssh/agents_key root@%s %s" % (ph, cmd)
                                       for ph in ("<one of known IPs>", "<IP>"))
                         if len(w2) <= size[1] - 4)
            hb = [h for h in cv.hits if h[4][0] == "hint"]
            if len(lines) != 2 or lines[1] != want2 or any(len(ln) > size[1] - 4 for ln in lines) or overlaps(cv):
                hint_bad.append("%s: shown %r %s" % (where, lines, overlaps(cv)[:1]))
            elif not lines[0].startswith("SSH as root to this tablet. Known addresses: 10.11.99.1, 192.0.2.7"):
                hint_bad.append("%s: line 1 %r" % (where, lines[0]))
            elif size == (34, 102) and lines[0] != ("SSH as root to this tablet. Known addresses: 10.11.99.1, "
                                                     "192.0.2.7, 198.51.100.9, omarkable.local"):
                hint_bad.append("%s: not every known address: %r" % (where, lines[0]))
            elif "Forgot PIN?" in t or len(hb) != 1 or hb[0][2] < size[0] - 1:
                hint_bad.append("%s: the button stays beside the lines (%s)" % (where, hb))
            a.action(("hint",))
            t2 = text(render(a, *size))
            if "ssh -i" in t2 or "Forgot PIN?" not in t2:
                hint_bad.append("%s: a second tap did not bring the button back" % where)
            a.key(("tab",))
            k1 = a.hint
            a.key(("char", "?"))
            if not k1 or a.hint:
                hint_bad.append("%s: Tab and ? do not toggle (%s %s)" % (where, k1, a.hint))
            a.key(("tab",))
            a.key(("char", "5"))
            if a.hint or not a.entry.endswith("5"):
                hint_bad.append("%s: a key did not hide the lines (or was lost): %s %r" % (where, a.hint, a.entry))
            a.entry = ""
            if [c[0] for c in fake.calls] != ["status"]:
                hint_bad.append("%s: the help called the helper: %s" % (where, fake.calls))
fui.FULL_MODE = True
l1, l2 = fui.hint_lines(98, [], usb=True)
n1, n2 = fui.hint_lines(98, ["192.0.2.7"], usb=False)
ok("lock screen: Forgot PIN? alone by default (9 mm or more), tap/Tab/? replaces it with the two lines "
   "(the addresses there now, the recorded key, the command), a tap or any key hides them; both modes, sizes, hands") \
    if not hint_bad and l1 == "SSH as root to this tablet. Known addresses: 10.11.99.1" and \
    n1 == "SSH as root to this tablet. Known addresses: 192.0.2.7" and "10.11.99" not in l2 + n2 \
    else bad("Forgot PIN? %s %r %r" % (hint_bad[:3], l1, n1))
os.unlink(os.path.join(state, "install.env"))
ok("no install record: the help names ~/.ssh/omarkable_ed25519") \
    if fui.hint_lines(98, [], usb=True)[1] == "ssh -i ~/.ssh/omarkable_ed25519 root@<one of known IPs> omarkable pin reset" \
    else bad("default key hint %r" % (fui.hint_lines(98, [], usb=True),))

# The `ssh omarkable` alias (v1.0.1): a plain `ssh root@10.11.99.1` fails with "REMOTE HOST IDENTIFICATION
# HAS CHANGED" for anyone whose ~/.ssh/known_hosts holds the reMarkable OS's key for that address.
# When the record says the installing computer has the alias for this mode, the second line is
# `ssh omarkable CMD` (with only Wi-Fi up: `ssh -o HostName=<IP> omarkable CMD`); for the other mode, a
# bad alias name or with the owner's own key recorded (`--add-key FILE`), the long form, naming that key.
al_bad = []
rec_full = {"OMK_SSH_KEY_HINT": "~/.ssh/omarkable_ed25519", "OMK_SSH_ALIAS": "omarkable", "OMK_SSH_ALIAS_MODE": "full"}
rec_light = dict(rec_full, OMK_SSH_ALIAS_MODE="light")
rec_owner = dict(rec_full, OMK_SSH_OWNER_KEY_HINT="~/.ssh/id_ed25519")
for want, args in (
        ("ssh omarkable omarkable pin reset", dict(full=True, usb=True, rec=rec_full)),
        ("ssh omarkable omarkable pin reset", dict(full=True, usb=False, rec=rec_full)),
        ("ssh -o HostName=<one of known IPs> omarkable omarkable pin reset",
         dict(addrs=["192.0.2.7"], full=True, usb=False, rec=rec_full)),
        ("ssh omarkable omarkable/bin/omarkable pin reset", dict(full=False, usb=True, rec=rec_light)),
        ("ssh -i ~/.ssh/omarkable_ed25519 root@<one of known IPs> omarkable/bin/omarkable pin reset",
         dict(full=False, usb=True, rec=rec_full)),
        ("ssh -i ~/.ssh/omarkable_ed25519 root@<one of known IPs> omarkable pin reset",
         dict(full=True, usb=True, rec=dict(rec_full, OMK_SSH_ALIAS="bad;rm"))),
        ("ssh -i ~/.ssh/id_ed25519 root@<one of known IPs> omarkable pin reset", dict(full=True, usb=True, rec=rec_owner)),
        ("ssh -i ~/.ssh/id_ed25519 root@<one of known IPs> omarkable pin reset",
         dict(full=True, usb=True, rec={"OMK_SSH_KEY_HINT": "~/.ssh/omarkable_ed25519", "OMK_SSH_OWNER_KEY_HINT": "~/.ssh/id_ed25519"}))):
    try:
        got = fui.hint_lines(98, **args)[1]
    except TypeError as e:
        got = "TypeError: %s" % e
    if got != want:
        al_bad.append("%r: %r" % (want, got))
with open(os.path.join(state, "install.env"), "w") as f:
    f.write("OMK_SSH_KEY_HINT=~/.ssh/omarkable_ed25519\nOMK_SSH_KEY_FINGERPRINT=SHA256:abc\n"
            "OMK_SSH_ALIAS=omarkable\nOMK_SSH_ALIAS_MODE=full\nOMK_SSH_OWNER_KEY_FINGERPRINT=SHA256:def\n")
fui.FULL_MODE = True
got = fui.hint_lines(98, [], usb=True)[1]
if got != "ssh omarkable omarkable pin reset":
    al_bad.append("from install.env: %r" % got)
with open(os.path.join(state, "install.env"), "a") as f:
    f.write("OMK_SSH_OWNER_KEY_HINT=~/.ssh/id_work\n")
got = fui.hint_lines(98, [], usb=True)[1]
if got != "ssh -i ~/.ssh/id_work root@<one of known IPs> omarkable pin reset":
    al_bad.append("owner's key from install.env: %r" % got)
os.unlink(os.path.join(state, "install.env"))
ok("Forgot PIN?: `ssh omarkable ...` when the record names the alias for this mode (HostName=<IP> on Wi-Fi), "
   "the long form for the other mode or a bad alias, the owner's recorded key named over both") \
    if not al_bad else bad("ssh alias lines: %s" % al_bad)


# `omarkable pin reset` (root over SSH): the lock screen asks for a new PIN on the tablet at once,
# without a session restart, and that new PIN is the unlock; no Back, no way past it without one.
class ResetRoot(FakeRoot):
    def __call__(self, cmd, data=""):
        if cmd == "pin" and self.kind == "reset":
            self.calls.append((cmd, data))
            return 0, {"result": "ok"}, ""
        if cmd == "verify" and self.kind == "reset":
            self.calls.append((cmd, data))
            return 5, {"result": "reset"}, ""
        return FakeRoot.__call__(self, cmd, data)


# The lock screen's first window takes omarkable-lock's own status (OMK_LOCK_STATUS: kind, wait, the uptime it
# came at) instead of a second helper call before its first frame (tablet 2026-12-29: about a second of every
# lock screen at the session's start). The wait stays exact: aged by the time since the lock asked, never
# shorter. Right after the first frame the UI asks the helper once (a reset by root, the exact wait); anything
# but a fresh pin or passphrase answer makes it ask at the start, as before.
class WaitRoot(FakeRoot):
    def __init__(self, kind, wait="0"):
        FakeRoot.__init__(self, kind)
        self.wait = wait

    def __call__(self, cmd, data=""):
        if cmd == "status":
            self.calls.append((cmd, data))
            return 0, {"kind": self.kind, "wait": self.wait}, ""
        return FakeRoot.__call__(self, cmd, data)


def passed_app(status, kind="pin", wait="0", now=100.0):
    fake = WaitRoot(kind, wait)
    fui.root_helper = fake
    fui.boottime = lambda: now
    if status is None:
        os.environ.pop("OMK_LOCK_STATUS", None)
    else:
        os.environ["OMK_LOCK_STATUS"] = status
    a = fui.App("lock")
    a.render = lambda *_a, **_k: None
    a.start()
    return a, fake


ps_bad = []
a, fake = passed_app("kind=pin wait=0 at=99.0")
if fake.calls or a.step != "lock" or a.kind != "pin" or a.wait_until or "OMK_LOCK_STATUS" in os.environ:
    ps_bad.append("fresh pin status: calls %s step %s kind %s wait %s" % (fake.calls, a.step, a.kind, a.wait_until))
a, fake = passed_app("kind=passphrase wait=30 at=95.0")
left = a.wait_until - fui.time.monotonic() if a.wait_until else 0
if fake.calls or a.kind != "passphrase" or not 24.5 <= left <= 25.5:
    ps_bad.append("wait 30 asked 5 s ago: calls %s kind %s left %.1f (want 25)" % (fake.calls, a.kind, left))
a, fake = passed_app("kind=pin wait=30 at=99.4")
left = a.wait_until - fui.time.monotonic() if a.wait_until else 0
if not 29.5 <= left <= 30.5:
    ps_bad.append("wait 30 asked 0.6 s ago: left %.1f (want 30: rounded up, never shorter)" % left)
for st in (None, "", "kind=pin wait=0 at=60.0", "kind=pin wait=0 at=101.0", "kind=pin wait=x at=99.0",
           "kind=pin at=99.0", "kind=pin wait=0", "kind=reset wait=0 at=99.0", "kind=none wait=0 at=99.0",
           "kind=error wait=0 at=99.0", "kind=pin wait=-3 at=99.0"):
    a, fake = passed_app(st, wait="12")
    left = a.wait_until - fui.time.monotonic() if a.wait_until else 0
    if [c[0] for c in fake.calls] != ["status"] or not 11.5 <= left <= 12.5:
        ps_bad.append("%r: calls %s left %.1f (want the helper's status at the start, wait 12)" % (st, fake.calls, left))
# after the first frame: one status call, which takes a reset by root and the exact wait
a, fake = passed_app("kind=pin wait=0 at=99.0", kind="reset")
a.poll()
if [c[0] for c in fake.calls] != ["status"] or not a.reset or a.step != "pin":
    ps_bad.append("reset after the lock asked: calls %s reset %s step %s" % (fake.calls, a.reset, a.step))
a, fake = passed_app("kind=pin wait=0 at=99.0", wait="40")
a.poll()
left = a.wait_until - fui.time.monotonic() if a.wait_until else 0
if [c[0] for c in fake.calls] != ["status"] or not 39.5 <= left <= 40.5:
    ps_bad.append("exact wait after the first frame: calls %s left %.1f (want 40)" % (fake.calls, left))
a, fake = passed_app("kind=pin wait=5 at=99.0", wait="0")
a.poll()
if a.wait_until or a.msg:
    ps_bad.append("wait over by the recheck: wait_until %s msg %r" % (a.wait_until, a.msg))
a.poll()
if len(fake.calls) != 1:
    ps_bad.append("the recheck runs once: %d status calls" % len(fake.calls))
os.environ.pop("OMK_LOCK_STATUS", None)
fui.boottime = real_boottime
if ps_bad:
    bad("lock's first window and the lock's own status: " + "; ".join(ps_bad))
else:
    ok("lock: the first window takes the lock's status (aged wait, never shorter), asks once after its first frame")


def reset_app(kind):
    fake = ResetRoot(kind)
    fui.root_helper = fake
    a = fui.App("lock")
    a.render = lambda *_a, **_k: None
    a.start()
    return a, fake


rs_bad = []
a, fake = reset_app("reset")
cv = render(a)
n = nav_hits(cv)
title_ok = any(ln.strip() == "Set a new PIN" for ln in text(cv).splitlines()) and "Your PIN was reset" in text(cv)
if a.step != "pin" or not title_ok or "back" in n or "nopin" in [h[4][0] for h in cv.hits] or overlaps(cv):
    rs_bad.append("start: %s back=%s" % (a.step, "back" in n))
a.action(("back",))
a.key(("esc",))
if a.finished:
    rs_bad.append("Back or Esc ended the lock without a new PIN")
type_pin(a, "424242")
type_pin(a, "424242")
saves = [c for c in fake.calls if c[0] == "pin"]
if not (a.finished and a.rc == 0 and len(saves) == 1 and saves[0][1] == "kind=pin\nsecret=424242\n"):
    rs_bad.append("new PIN: finished %s rc %s saves %s" % (a.finished, a.rc, saves))
# a reset while the lock screen waits: its next check (or a typed PIN) switches to Set a new PIN
a, fake = reset_app("pin")
fake.kind = "reset"
with open(fui.RESET_MARK, "w") as f:
    f.write("reset pin\n")
a.poll_at = 0.0
a.poll()
s1 = a.step
os.unlink(fui.RESET_MARK)
fake.kind = "pin"
a.poll_at = 0.0
a.poll()
s2 = a.step
a2, fake2 = reset_app("pin")
fake2.kind = "reset"
type_pin(a2, "111111")
if (s1, s2, a2.step, a2.finished) != ("pin", "lock", "pin", False):
    rs_bad.append("live switch: %s %s, typed PIN after a reset %s finished %s" % (s1, s2, a2.step, a2.finished))
ok("PIN reset: the lock screen asks for a new PIN at once (its watch, or the next PIN typed), no Back, "
   "the new PIN saved without the old one is the unlock; an undo returns to Enter your PIN") \
    if not rs_bad else bad("reset flow: %s" % rs_bad)
fui.root_helper = real_helper

# The root helper's pin command (host: the sha512-crypt and the file owner stubbed, OMK_FIRSTRUN_SYSTEM=0
# except for the removal's order check): only the PIN changes, the current PIN is needed whenever one
# is set, and a removal takes the PIN sudoers rule away before it locks the password.
import contextlib  # noqa: E402
import hashlib  # noqa: E402
import io  # noqa: E402
rstate = tempfile.mkdtemp(prefix="omk-fr-root.")
atexit.register(shutil.rmtree, rstate, True)
os.environ["OMK_STATE_DIR"], os.environ["OMK_FIRSTRUN_SYSTEM"] = rstate, "0"
ROOT = os.path.join(HERE, "..", "..", "rootfs", "bin", "omarkable-firstrun-root")
rl = importlib.machinery.SourceFileLoader("frr", ROOT)
frr = importlib.util.module_from_spec(importlib.util.spec_from_loader("frr", rl))
rl.exec_module(frr)
frr.crypt6 = lambda secret, salt: "$6$%s$%s" % (salt, hashlib.sha512((salt + secret).encode()).hexdigest())
real_fchown = os.fchown
os.fchown = lambda *_a: None
CONF_TEXT = "# test\nOMK_CMD_STYLE=mac\n"
with open(os.path.join(rstate, "session.conf"), "w") as f:
    f.write(CONF_TEXT)


def helper(cmd, data):
    out = io.StringIO()
    sys.stdin = io.StringIO(data)
    code = 0
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(io.StringIO()):
        try:
            getattr(frr, "cmd_" + cmd)()
        except SystemExit as e:
            code = e.code
    sys.stdin = sys.__stdin__
    return code, out.getvalue()


HASHF = os.path.join(rstate, "pin.hash")
res = [helper("pin", "kind=none\n")]
res.append(helper("pin", "kind=pin\nsecret=246810\n"))
mode = oct(os.stat(HASHF).st_mode & 0o777) if os.path.exists(HASHF) else None
h1 = open(HASHF).read() if os.path.exists(HASHF) else ""
res.append(helper("pin", "kind=pin\nsecret=135791\n"))
res.append(helper("pin", "kind=pin\nsecret=135791\nold=000000\n"))
same = os.path.exists(HASHF) and open(HASHF).read() == h1
res.append(helper("pin", "kind=passphrase\nsecret=correct horse\nold=246810\n"))
res.append(helper("verify", "correct horse\n"))
res.append(helper("pin", "kind=none\nold=correct horse\n"))
gone = not os.path.exists(HASHF)
codes = [(c, o.split("\n")[0]) for c, o in res]
want = [(2, "result=none"), (0, "result=ok"), (4, "result=needold"), (1, "result=wrong"), (0, "result=ok"),
        (0, "result=ok"), (0, "result=ok")]
untouched = open(os.path.join(rstate, "session.conf")).read() == CONF_TEXT and \
    not os.path.exists(os.path.join(rstate, "firstrun.done"))
if codes == want and mode == "0o600" and same and gone and untouched:
    ok("pin command: set without an old PIN, needs the current one, wrong refused, change, remove; "
       "session.conf and firstrun.done untouched")
else:
    bad("pin command: %s (mode %s, kept after wrong %s, gone %s, untouched %s)" % (codes, mode, same, gone, untouched))
# removal with the system step: the sudoers rule first, then the password; a rule that cannot go stops it
order = []
frr.SYSTEM = True
frr.SUDOERS_DST = os.path.join(rstate, "20-omarkable-firstrun")
# the helper imports subprocess where it runs a command (status loads none of it), so the stub goes on
# the shared module, which those imports return
import subprocess  # noqa: E402
real_unlink, real_run = os.unlink, subprocess.run


def fake_unlink(path, *a, **k):
    if path == frr.SUDOERS_DST:
        order.append("sudoers")
    return real_unlink(path, *a, **k)


class Done:
    returncode, stdout, stderr = 0, "", ""


def fake_run(argv, **k):
    order.append(" ".join(argv) + " " + k.get("input", "").strip())
    return Done()


os.unlink, subprocess.run = fake_unlink, fake_run
try:
    helper("pin", "kind=pin\nsecret=112233\n")  # installs the rule (visudo stubbed)
    installed = os.path.exists(frr.SUDOERS_DST)
    order.clear()
    r1 = helper("pin", "kind=none\nold=112233\n")
    o1 = list(order)
    helper("pin", "kind=pin\nsecret=445566\n")
    os.mkdir(frr.SUDOERS_DST + ".d")
    frr.SUDOERS_DST += ".d"  # a directory: unlink fails
    r2 = helper("pin", "kind=none\nold=445566\n")
    kept = os.path.exists(HASHF)
finally:
    os.unlink, subprocess.run, os.fchown = real_unlink, real_run, real_fchown
if installed and r1[1].startswith("result=ok") and o1 == ["sudoers", "chpasswd -e omk:!"] and \
        r2[1].startswith("result=failed") and kept:
    ok("removal: the PIN sudoers rule goes before the password is locked; when it cannot go, the PIN stays")
else:
    bad("removal order %s %s, refused %s, PIN kept %s" % (r1, o1, r2, kept))

# The root helper's reset and restore (`omarkable pin reset` / `restore`): root only, never through the
# session user's sudo; pin.hash moves to pin.hash.undo (0600) and pin.reset (0644) makes status say
# reset and verify answer reset (never none, which would unlock); a new PIN without the old one ends
# it and drops the undo copy; restore brings the old hash back while no new PIN is set; logged, no secrets.
os.fchown = lambda *_a: None
frr.SYSTEM = False
for f in ("pin.hash", "pin.reset", "pin.hash.undo"):
    if os.path.exists(os.path.join(rstate, f)):
        os.unlink(os.path.join(rstate, f))
RESETF, UNDOF = os.path.join(rstate, "pin.reset"), os.path.join(rstate, "pin.hash.undo")
LOGF = os.path.join(rstate, "logs", "pin.log")
r = [helper("reset", "")]
helper("pin", "kind=pin\nsecret=111111\n")
before = open(HASHF).read()
os.environ["SUDO_UID"] = "1000"
r.append(helper("reset", ""))
r.append(helper("restore", ""))
kept = os.path.exists(HASHF)
del os.environ["SUDO_UID"]
os.environ["SSH_CONNECTION"] = "192.0.2.50 51000 10.11.99.1 22"
r.append(helper("reset", ""))
modes = tuple(oct(os.stat(f).st_mode & 0o777) if os.path.exists(f) else None for f in (UNDOF, RESETF))
r.append(helper("status", ""))
r.append(helper("verify", "111111\n"))
r.append(helper("reset", ""))
r.append(helper("restore", ""))
back = os.path.exists(HASHF) and open(HASHF).read() == before and not os.path.exists(RESETF) \
    and not os.path.exists(UNDOF)
r.append(helper("verify", "111111\n"))
r.append(helper("reset", ""))
r.append(helper("pin", "kind=pin\nsecret=525252\n"))
done = not os.path.exists(RESETF) and not os.path.exists(UNDOF)
r.append(helper("restore", ""))
r.append(helper("verify", "525252\n"))
log = open(LOGF).read() if os.path.exists(LOGF) else ""
got = [(c, o.split("\n")[0]) for c, o in r]
want = [(2, "result=none"), (5, "result=refused"), (5, "result=refused"), (0, "result=ok"),
        (0, "kind=reset"), (5, "result=reset"), (0, "result=pending"), (0, "result=ok"),
        (0, "result=ok"), (0, "result=ok"), (0, "result=ok"), (4, "result=haspin"), (0, "result=ok")]
secret_in_log = any(x in log for x in ("111111", "525252", "$6$")) or before.split()[1] in log
if got == want and kept and modes == ("0o600", "0o644") and back and done and not secret_in_log \
        and log.count("reset;") == 2 and "192.0.2.50" in log and "reset undone" in log and "after a reset" in log:
    ok("reset/restore: root only (sudo refused), undo copy 0600 and marker 0644, status reset, verify never "
       "none, a new PIN ends it, restore while none is set; logged without secrets")
else:
    bad("reset/restore %s (kept %s modes %s back %s done %s log %r)" % (got, kept, modes, back, done, log))
del os.environ["SSH_CONNECTION"]
os.fchown = real_fchown

# The last tour page says where the tour waits in Settings: the tab and the row that hold Settings'
# Tour button (omarkable-grid), not a row of another name (it said "Settings, Tools, Tour" while the
# button sits in General's Help row).
import re  # noqa: E402
grid = open(os.path.join(HERE, "..", "..", "rootfs", "lib", "omarkable_grid.py"), encoding="utf-8").read()
i = grid.find('self.button("Tour"')
rows_before = re.findall(r'self\.row\(box, "([^"]+)"', grid[:i]) if i >= 0 else []
gen = grid.split("def build_general", 1)[1].split("\n    def ", 1)[0] if "def build_general" in grid else ""
a = app()
a.go("tour")
a.tour = fui.TOUR_PAGES - 1
last = " ".join(text(render(a)).split())
row = rows_before[-1] if rows_before else None
if row and 'button("Tour"' in gen and ("Settings, General, %s, Tour" % row) in last:
    ok("the last tour page names Settings, General, %s, Tour (where the button is)" % row)
else:
    bad("the last tour page's way back to the tour: row %r, in General: %s, page text %r" % (row, 'button("Tour"' in gen, last[-160:]))

# The lock screen's logo cache outlives an update that leaves the artwork as it was. Every update
# (omk-apply, omarkable update, omk-sync) installs the branding anew, so the PNG gets a new mtime and
# inode with the same bytes; a cache keyed on the mtime decoded the logo again at the first lock
# after every update, about 2.6 s on the tablet before the lock screen's first frame (2026-12-29).
# New bytes still decode again. ink_rows is stubbed (no libpng needed here) and counts the decodes.
lt = tempfile.mkdtemp(prefix="omk-fr-logo.")
atexit.register(shutil.rmtree, lt, True)
png = os.path.join(lt, "branding", "lockscreen-2160x1620.png")
os.makedirs(os.path.dirname(png))
decodes = []


def fake_ink(path, accent=False):
    with open(path, "rb") as f:
        decodes.append(f.read())
    return [b"\x01\x00" * 8, b"\x00\x01" * 8] * 8


def install(data, mtime):  # as an update installs it: a new file renamed over the old one
    with open(png + ".new", "wb") as f:
        f.write(data)
    os.utime(png + ".new", (mtime, mtime))
    os.rename(png + ".new", png)


def fit_logo():
    lg = fui.Logo()
    lg.cache = os.path.join(lt, "cache")
    return lg.fit(64, 32)


logo_saved = (fui.logo_path, fui.theme_accent, fui.ink_rows)
fui.logo_path, fui.theme_accent, fui.ink_rows = (lambda **_: png), (lambda: None), fake_ink
try:
    install(b"artwork one", 1798548389)
    first = fit_logo()
    install(b"artwork one", 1798548803)   # the same artwork, installed again by an update
    again = fit_logo()
    install(b"artwork two", 1798548803)   # new artwork, same mtime as before
    other = fit_logo()
finally:
    fui.logo_path, fui.theme_accent, fui.ink_rows = logo_saved
if first and again == first and len(decodes) == 2 and decodes[1] == b"artwork two" and other:
    ok("lock logo: an update that installs the same artwork anew keeps the cached image (decoded once); "
       "new artwork is decoded again")
else:
    bad("lock logo cache: %d decodes %r, same image after the update %s" % (len(decodes), decodes, again == first))

# The lock screen's sun (the owner, 2026-12-30: "lock screen has a single brightness button (maybe just that
# sun) which when clicked cycles through off lower med full of the front screen. Top right corner of lock
# screen so it's easy to find in dark."): one tap target in the top right corner, about 12 mm or more both
# ways; a tap sets the next of the front light panel's own steps (Off 0, Low 20, Medium 50, Full 100) through
# omarkable-status light-set at once, without the PIN; the PIN typed so far, the message and the Forgot PIN?
# lines stay as they were; the sun shows the bar's rule (solid while off, half filled in between, hollow at
# full); a tap redraws only the sun (a partial update, never a whole-screen one); every size and both hands.
fl = tempfile.mkdtemp(prefix="omk-fr-light.")
atexit.register(shutil.rmtree, fl, True)
with open(os.path.join(fl, "max_brightness"), "w") as f:
    f.write("2047\n")
with open(os.path.join(fl, "actual_brightness"), "w") as f:
    f.write("0\n")
fbin = os.path.join(fl, "bin")
os.mkdir(fbin)
calls_log = os.path.join(fl, "calls")
with open(os.path.join(fbin, "omarkable-status"), "w") as f:  # the product's command, writing the fake light
    f.write("#!/bin/sh\necho \"$*\" >> '%s'\n[ \"$1\" = light-set ] && echo $(( $2 * 2047 / 100 )) > '%s/actual_brightness'\n"
            % (calls_log, fl))
os.chmod(os.path.join(fbin, "omarkable-status"), 0o755)
os.environ["PATH"] = fbin + os.pathsep + os.environ["PATH"]
sun_bad = []
if not hasattr(fui, "FRONTLIGHT"):
    sun_bad.append("no front light in the lock screen (FRONTLIGHT)")
else:
    fui.FRONTLIGHT = fl
    sizes = ((34, 102), (28, 90), (45, 76), (40, 68), (31, 90), (26, 80), (38, 114))

    def cell_for(size):
        """The terminal's cell size in panel pixels for (rows, cols) on the 2160 x 1620 panel: landscape or
        portrait, whichever gives the font's cell shape (about 2.25 times as tall as wide). The tablet's lock
        screen on 2026-12-30 was 38 x 114 at 19 x 43 px (lock1.png: the sun's ink 50 px from the top)."""
        rows, cols = size
        both = ((2160 / cols, 1620 / rows), (1620 / cols, 2160 / rows))
        return min(both, key=lambda c: abs(c[1] / c[0] - 2.25))
    for size in sizes:
        cell = cell_for(size)
        for hand, kind in (("right", "pin"), ("left", "pin"), ("right", "passphrase"), ("left", "passphrase")):
            for st in ("lock", "pin"):  # the lock screen and its Set a new PIN step (after a reset by root)
                a, fake = pin_app("lock", kind)
                a.hand = hand
                a.cell = cell  # the terminal told its cell size: the sun is a picture, no text under it
                if st == "pin":
                    a.begin_reset()
                where = "%s %s %s %dx%d" % (st, kind, hand, size[0], size[1])
                cv = render(a, *size)
                sh = [h for h in cv.hits if h[4][0] == "light"]
                if len(sh) != 1:
                    sun_bad.append("%s: %d sun targets" % (where, len(sh)))
                    continue
                h = sh[0]
                # the owner, 2026-12-30: "pasted to screen edges": the target keeps a margin from the top and
                # the right edge (5 mm or more, the cells the PIN pad keeps from the edge), its size unchanged
                # (12 mm or more both ways, about 16 x 16 mm); the sun's ink 6 to 9 mm from both edges
                top_mm, right_mm = h[0] * cell[1] * MM, (size[1] - h[3]) * cell[0] * MM
                if (h[2] - h[0]) * cell[1] * MM < 12 or (h[3] - h[1]) * cell[0] * MM < 12 or \
                        h[0] > 3 or size[1] - h[3] > 6:
                    sun_bad.append("%s: not a 12 mm target in the top right corner: %s" % (where, h[:4]))
                # 4.5 at least: one row is 4.7 mm at the tablet's own 38 x 114 (43 px rows), which a model with
                # one cell size for every size never saw; the target stays where it was (the owner's sun ask)
                if top_mm < 4.5 or right_mm < 4.5:
                    sun_bad.append("%s: the target is pasted to the edges: %.1f mm from the top, %.1f mm from "
                                   "the right %s" % (where, top_mm, right_mm, h[:4]))
                pc0 = getattr(fui, "SUN_PIC_COLS", 6)
                pw_, ph_ = int(pc0 * cell[0]), int((h[2] - h[0]) * cell[1])
                dy = fui.sun_dy(*cell) if hasattr(fui, "sun_dy") else 0   # what render() draws
                pic = fui.sun_rows(pw_, ph_, "full", dy) if dy else fui.sun_rows(pw_, ph_, "full")
                ink_top = next(y for y, row in enumerate(pic) if any(row))
                ink_right = pw_ - 1 - max(max(x for x, v in enumerate(row) if v) for row in pic if any(row))
                it_mm = (h[0] * cell[1] + ink_top) * MM
                ir_mm = ((size[1] - h[3]) * cell[0] + ink_right) * MM
                # 9.5 at most: at the largest size (26 x 80, 27 x 62 px cells) the 3 columns beside the sun are
                # 9.2 mm, which a model with one cell size for every size never saw
                if not (6 <= it_mm <= 9.5 and 6 <= ir_mm <= 9.5):
                    sun_bad.append("%s: the sun's ink %.1f mm from the top, %.1f mm from the right (want 6 to 9.5)"
                                   % (where, it_mm, ir_mm))
                # the battery study, 2026-12-30: 5.5 mm from the top against 6.1 mm from the right; the two
                # margins match (half a millimetre), the sun's size and its target unchanged; where the picture's
                # blank under the sun is too small for that (31 x 90), the sun sits as low as it can
                room = (ph_ - min(pw_, ph_)) // 2
                if abs(it_mm - ir_mm) > 0.5 and not (dy == room and it_mm < ir_mm):
                    sun_bad.append("%s: the sun's top margin %.1f mm does not match its right margin %.1f mm"
                                   % (where, it_mm, ir_mm))
                if (pic and (max(sum(r) for r in pic), sum(1 for r in pic if any(r)))
                        != (max(sum(r) for r in fui.sun_rows(pw_, ph_, "full")),
                            sum(1 for r in fui.sun_rows(pw_, ph_, "full") if any(r)))):
                    sun_bad.append("%s: the sun changed size" % where)
                if overlaps(cv):
                    sun_bad.append("%s: overlapping targets %s" % (where, overlaps(cv)[:2]))
                if any(x is not h and x[0] < h[2] and h[0] < x[2] and x[1] < h[3] and h[1] < x[3] for x in cv.hits):
                    sun_bad.append("%s: another target covers part of the sun" % where)
                ink = [(r, c) for r in range(h[0], h[2]) for c in range(h[1], h[3]) if cv.cells[r][c][0] != " "]
                if ink and a.cell is not None:
                    sun_bad.append("%s: text drawn under the sun %s" % (where, ink[:3]))
                if cv.hits[-1] is not h and any(x[0] <= h[0] < x[2] and x[1] <= h[1] < x[3] for x in cv.hits if x is not h):
                    sun_bad.append("%s: another target wins over the sun" % where)
    # the cycle, from off: Low, Medium, Full, Off; each at once through the product's command, no PIN
    open(calls_log, "w").close()
    with open(os.path.join(fl, "actual_brightness"), "w") as f:
        f.write("0\n")
    a, fake = pin_app("lock", "pin")
    type_pin(a, "12")
    a.msg = "Wrong PIN. Try again."
    a.hint = True
    before = (a.step, a.entry, a.msg, a.hint, a.finished, a.kind)
    cv = render(a)
    a.hits = cv.hits  # what the screen's render() keeps for the taps
    sun = next(h for h in cv.hits if h[4][0] == "light")
    fills = [fui.light_fill(a.light)]
    for _ in range(4):
        a.click(sun[0] + 1, sun[1] + 2)
        fills.append(fui.light_fill(a.light))
    with open(calls_log) as f:
        got = f.read().split("\n")[:-1]
    if got != ["light-set 20", "light-set 50", "light-set 100", "light-set 0"]:
        sun_bad.append("cycle from off: %s (want Low 20, Medium 50, Full 100, Off 0)" % got)
    if fills != ["full", "half", "half", "none", "full"]:
        sun_bad.append("sun fill per level: %s (solid off, half in between, hollow at full)" % fills)
    if (a.step, a.entry, a.msg, a.hint, a.finished, a.kind) != before or [c[0] for c in fake.calls] != ["status"]:
        sun_bad.append("a tap changed the PIN screen: %s -> %s, helper %s" % (before, (a.step, a.entry, a.msg, a.hint,
                       a.finished, a.kind), fake.calls))
    # a level between two steps goes to the step above it; full goes back to off
    nexts = [fui.light_next(p) for p in (0, 1, 19, 20, 35, 50, 99, 100)]
    if nexts != [20, 20, 20, 50, 50, 100, 100, 0]:
        sun_bad.append("next step after 0,1,19,20,35,50,99,100: %s" % nexts)
    # a tap draws only the sun: no whole-screen clear, every cursor move inside the sun's corner
    class FakeTerm:
        def __init__(self):
            self.out = []

        def size(self):
            return 34, 102, 2160, 1620

        def write(self, d):
            self.out.append(d if isinstance(d, str) else d.decode("latin-1"))
    os.environ["XDG_RUNTIME_DIR"] = state
    os.environ["XDG_CACHE_HOME"] = state  # the sun's picture cache: never the real home's
    a, fake = pin_app("lock", "pin")
    del a.render
    a.term = FakeTerm()
    drawn = []
    rows_real = fui.sun_rows

    def rows_seen(w, h, fill, *rest):
        drawn.append((w, h, fill) + tuple(rest))
        return rows_real(w, h, fill, *rest)
    fui.sun_rows = rows_seen
    try:
        a.render(force=True)
    finally:
        fui.sun_rows = rows_real
    first = "".join(a.term.out)
    want_dy = fui.sun_dy(*a.cell) if hasattr(fui, "sun_dy") and a.cell else None
    if not drawn or (drawn[0][3:] or (0,))[0] != want_dy:
        sun_bad.append("the lock draws the sun without its top margin (sun_dy %s): %s" % (want_dy, drawn[:1]))
    a.term.out = []
    sun = next(h for h in a.hits if h[4][0] == "light")
    a.click(sun[0] + 1, sun[1] + 2)
    a.render()
    tap = "".join(a.term.out)
    import re as _re
    moves = [(int(m.group(1)) - 1, int(m.group(2)) - 1) for m in _re.finditer(r"\x1b\[(\d+);(\d+)H", tap)]
    if "\x1bP" not in first:
        sun_bad.append("the first frame has no sun picture")
    if "\x1b[2J" in tap or "\x1bP" not in tap or not moves or \
            any(not (sun[0] <= r < sun[2] and sun[1] <= c < sun[3]) for r, c in moves):
        sun_bad.append("a tap is not a partial update of the sun alone: clear %s, sixel %s, moves %s"
                       % ("\x1b[2J" in tap, "\x1bP" in tap, moves[:4]))
    a.term.out = []
    a.render()
    if "".join(a.term.out).strip():
        sun_bad.append("a frame without a change redrew something: %r" % "".join(a.term.out)[:60])
    # no front light (no such device): no sun
    fui.FRONTLIGHT = os.path.join(fl, "none")
    a, fake = pin_app("lock", "pin")
    if [h for h in render(a).hits if h[4][0] == "light"]:
        sun_bad.append("a sun without a front light")
    fui.FRONTLIGHT = fl
if sun_bad:
    bad("lock screen sun: " + "; ".join(sun_bad[:6]))
else:
    ok("lock screen sun: one 12 mm target in the top right corner, 4.5 mm or more from both edges, its ink 6 to 9.5 mm "
       "and as far from the top as from the right (half a millimetre; the sun's size unchanged) "
       "(every size, both hands, PIN and passphrase, the reset steps too, no text under it), "
       "a tap sets Low, Medium, Full, Off through omarkable-status light-set without the PIN, the PIN entry untouched, "
       "solid/half/hollow as the bar, a partial update of the sun alone; no front light, no sun")

# --- the lock screen's start (lockfast4): its first frame imports no ctypes, shutil or subprocess (each
# cost the lock screen time at a session start), and the runner omarkable-lock starts it through uses
# the UI's bytecode compiled at install only while that matches the UI's source.
LAZY = ("ctypes", "shutil", "subprocess")
FIRST_FRAME = r"""
import importlib.machinery, importlib.util, os, sys
sys.dont_write_bytecode = True
ui, fl, lazy = sys.argv[1], sys.argv[2], sys.argv[3].split(",")
before = [m for m in lazy if m in sys.modules]
loader = importlib.machinery.SourceFileLoader("fui", ui)
fui = importlib.util.module_from_spec(importlib.util.spec_from_loader("fui", loader))
loader.exec_module(fui)
fui.FRONTLIGHT = fl
fui.boottime = lambda: 100.0
os.environ["OMK_LOCK_STATUS"] = "kind=pin wait=0 at=99.5"
class T:
    out = []
    def size(self):
        return 34, 102, 2160, 1620
    def write(self, d):
        self.out.append(d if isinstance(d, str) else d.decode("latin-1"))
app = fui.App("lock")
app.start()
app.term = T()
app.render(force=True)
frame = [m for m in lazy if m in sys.modules]
fui.usb_up()   # a later step that runs a program: its import comes then
print("before=%s frame=%s later=%s step=%s recheck=%s sun=%s drawn=%d" % (
    ",".join(before), ",".join(frame), ",".join(m for m in lazy if m in sys.modules), app.step, app.recheck,
    app.light is not None, len("".join(T.out))))
"""
ff_home = tempfile.mkdtemp(prefix="omk-fr-lazy.")
atexit.register(shutil.rmtree, ff_home, True)
ff_fl = os.path.join(ff_home, "light")
os.makedirs(ff_fl)
for n, v in (("actual_brightness", "50"), ("max_brightness", "100")):
    with open(os.path.join(ff_fl, n), "w") as f:
        f.write(v + "\n")
ff_env = dict(os.environ, HOME=ff_home, XDG_CACHE_HOME=os.path.join(ff_home, "cache"), XDG_RUNTIME_DIR=ff_home,
              OMK_STATE_DIR=state, PATH=os.path.join(ff_home, "nobin"))
ff = subprocess.run([sys.executable, "-I", "-c", FIRST_FRAME, UI, ff_fl, ",".join(LAZY)], env=ff_env,
                    capture_output=True, text=True, timeout=60)
got = dict(kv.split("=", 1) for kv in ff.stdout.split() if "=" in kv)
if ff.returncode == 0 and got.get("before") == "" and got.get("frame") == "" and got.get("later") == "subprocess" \
        and got.get("step") == "lock" and got.get("recheck") == "True" and got.get("sun") == "True" \
        and int(got.get("drawn", "0")) > 1000:
    ok("the lock screen's first frame (its status from omarkable-lock, the sun up) imports none of %s; "
       "subprocess comes with the first program it runs" % ", ".join(LAZY))
else:
    bad("the lock screen's first frame imports %r (none of %s expected), rc %s %r %r"
        % (got.get("frame"), LAZY, ff.returncode, ff.stdout.strip()[-300:], ff.stderr.strip()[-600:]))

import marshal  # noqa: E402
PYRUN = os.path.join(HERE, "..", "..", "rootfs", "lib", "omarkable_pyrun.py")
pr_bad = []
pr = os.path.realpath(tempfile.mkdtemp(prefix="omk-pyrun."))
atexit.register(shutil.rmtree, pr, True)
os.makedirs(os.path.join(pr, "lib"))
os.makedirs(os.path.join(pr, "bin"))
pr_run = os.path.join(pr, "lib", "omarkable_pyrun.py")
pr_script = os.path.join(pr, "bin", "tool")
pr_tag = sys.implementation.cache_tag
pr_pyc = os.path.join(pr, "lib", "__pycache__", "tool.%s.pyc" % pr_tag)
if os.path.exists(PYRUN):
    shutil.copy(PYRUN, pr_run)


def pr_write(text):
    with open(pr_script, "w") as f:
        f.write(text)


def pr_call(*args):
    p = subprocess.run([sys.executable, "-I", pr_run] + list(args), capture_output=True, text=True, timeout=60)
    return p.returncode, p.stdout.strip(), p.stderr.strip()


def pr_poke(data=None, size=None):
    """Overwrite the cache's first bytes with DATA, or cut it to SIZE."""
    with open(pr_pyc, "r+b") as f:
        if data is not None:
            f.write(data)
        if size is not None:
            f.truncate(size)


def pr_forge(code_text, flags=3, source=None):
    """A .pyc for the script's current source (or SOURCE) whose code is CODE_TEXT: it runs only if used."""
    with open(pr_script, "rb") as f:
        src = f.read() if source is None else source
    os.makedirs(os.path.dirname(pr_pyc), exist_ok=True)
    if os.path.lexists(pr_pyc):
        os.unlink(pr_pyc)
    with open(pr_pyc, "wb") as f:
        f.write(importlib.util.MAGIC_NUMBER + flags.to_bytes(4, "little") + importlib.util.source_hash(src)
                + marshal.dumps(compile(code_text, pr_script, "exec")))
    os.chmod(pr_pyc, 0o644)


SRC = ('import sys\nprint("source", __name__, __file__ == sys.argv[0], " ".join(sys.argv[1:]))\n'
       'if __name__ == "__main__":\n    sys.exit(3)\n')
if not os.path.exists(pr_run):
    pr_bad.append("no runner rootfs/lib/omarkable_pyrun.py")
else:
    pr_write(SRC)
    rc, out, err = pr_call(pr_script, "a", "b c")
    if (rc, out) != (3, "source __main__ True a b c") or os.path.exists(pr_pyc):
        pr_bad.append("no cache: %r (runs the source as __main__, its exit status and arguments; writes nothing)"
                      % ((rc, out, err[-200:]),))
    rc, out, err = pr_call("--compile", pr_script)
    head, mode = b"", None
    if os.path.exists(pr_pyc):
        with open(pr_pyc, "rb") as f:
            head = f.read(16)
        mode = os.stat(pr_pyc).st_mode & 0o777
    if rc != 0 or out != pr_pyc or head[4:8] != b"\x03\x00\x00\x00" or mode != 0o644:
        pr_bad.append("--compile: %r, flags %r (a checked-hash .pyc, mode 0644, in lib/__pycache__)" % ((rc, out, err[-200:]), head[4:8]))
    rc, out, err = pr_call(pr_script, "x")
    if (rc, out) != (3, "source __main__ True x"):
        pr_bad.append("its own compiled bytecode: %r" % ((rc, out, err[-200:]),))
    pr_forge('print("cache")\n')
    rc, out, err = pr_call(pr_script)
    if (rc, out) != (0, "cache"):
        pr_bad.append("a current cache is not used: %r" % ((rc, out, err[-200:]),))
    pr_write(SRC + "# changed\n")   # stale: the script changed after the compile
    rc, out, err = pr_call(pr_script, "y")
    if (rc, out) != (3, "source __main__ True y"):
        pr_bad.append("a stale cache (the script changed) was used: %r" % ((rc, out, err[-200:]),))
    for what, fn in (("timestamp .pyc (flags 0)", lambda: pr_forge('print("cache")\n', flags=0)),
                     ("unchecked hash .pyc (flags 1)", lambda: pr_forge('print("cache")\n', flags=1)),
                     ("group-writable cache", lambda: (pr_forge('print("cache")\n'), os.chmod(pr_pyc, 0o664))),
                     ("wrong magic", lambda: (pr_forge('print("cache")\n'), pr_poke(data=b"\0\0\0\0"))),
                     ("truncated code", lambda: (pr_forge('print("cache")\n'), pr_poke(size=24))),
                     ("cache that is a link", lambda: (pr_forge('print("cache")\n'), os.rename(pr_pyc, pr_pyc + ".t"),
                                                       os.symlink(pr_pyc + ".t", pr_pyc)))):
        fn()
        rc, out, err = pr_call(pr_script, "z")
        if (rc, out) != (3, "source __main__ True z"):
            pr_bad.append("%s was used: %r" % (what, (rc, out, err[-200:])))
    # the real UI through the runner, from its own compiled bytecode (its usage line, exit 2)
    shutil.copy(UI, os.path.join(pr, "bin", "omarkable-firstrun-ui"))
    rc, out, err = pr_call("--compile", os.path.join(pr, "bin", "omarkable-firstrun-ui"))
    rc2, out2, err2 = pr_call(os.path.join(pr, "bin", "omarkable-firstrun-ui"), "bogus")
    if rc != 0 or rc2 != 2 or not err2.startswith("usage: omarkable-firstrun-ui "):
        pr_bad.append("the UI from its bytecode: %r %r" % ((rc, err[-200:]), (rc2, err2[-200:])))
    with open(os.path.join(HERE, "..", "..", "rootfs", "setup-chroot.sh")) as f:
        setup = f.read()
    if 'omarkable_pyrun.py" --compile "$S/bin/omarkable-firstrun-ui"' not in setup:
        pr_bad.append("setup-chroot.sh does not compile omarkable-firstrun-ui with the runner")
if pr_bad:
    bad("the lock UI's cached compile: " + "; ".join(pr_bad))
else:
    ok("the lock UI's cached compile: the runner runs a script as __main__ (arguments, exit status), uses the "
       "checked-hash .pyc --compile wrote (setup-chroot.sh, share/lib/__pycache__) only while it matches the source; "
       "a changed script, a timestamp or unchecked .pyc, a group-writable, linked, bad or truncated cache: the "
       "source, as before; a run writes no cache; the real UI runs from its bytecode")
# ---- the reMarkable passcode pad: full mode's first screen when the data partition asks for the
# reMarkable's passcode (reMarkable OS 3.30 with a passcode; omarkable-storage's state says so)
pc_bad = []
pc_tmp = tempfile.mkdtemp(prefix="omk-pc.")
atexit.register(shutil.rmtree, pc_tmp, True)
pc_state, pc_log = os.path.join(pc_tmp, "storage.state"), os.path.join(pc_tmp, "calls")
pc_right = os.path.join(pc_tmp, "right")   # the token's passcode, for the fake only
with open(pc_right, "w") as f:
    f.write("246813\n")
pc_tool = os.path.join(pc_tmp, "omarkable-storage")
# a fake `omarkable-storage unlock`: the token's answer for the passcode on stdin, the real cap of 3
# wrong ones (exit 6 with left=N, then 7 without reading), and what it got besides stdin recorded
with open(pc_tool, "w") as f:
    f.write('#!/bin/sh\necho "argv $*" >> "%(l)s"\nenv >> "%(l)s"\n'
            'n=$(cat "%(t)s/tries" 2>/dev/null || echo 0)\n'
            '[ "$n" -ge 3 ] && { echo "refused: 3 wrong passcodes here: sudo omarkable-storage retry" >&2; echo left=0; exit 7; }\n'
            'IFS= read -r code; echo "stdin read" >> "%(l)s"\n'
            '[ -f "%(t)s/fail5" ] && { echo "not opened: the reMarkable asks for its passcode to open the data partition: sudo omarkable-storage unlock" >&2; exit 5; }\n'
            '[ "$code" = "$(cat "%(r)s")" ] && { echo "the data partition is open"; exit 0; }\n'
            'n=$((n + 1)); echo $n > "%(t)s/tries"\n'
            'echo "not opened: the reMarkable did not accept that passcode" >&2; echo "left=$((3 - n))"; exit 6\n'
            % {"l": pc_log, "t": pc_tmp, "r": pc_right})
os.chmod(pc_tool, 0o755)
ASKS = ('OMK_STORAGE_STATE=fallback\nOMK_STORAGE_REASON="the reMarkable asks for its passcode"\n'
        'OMK_STORAGE_ASK=passcode\nOMK_STORAGE_PASSCODE_LEFT=%d\n')


def pc_app(storage=ASKS % 3, tries=0):
    if storage is None:
        os.path.exists(pc_state) and os.remove(pc_state)
    else:
        with open(pc_state, "w") as f:
            f.write(storage)
    t = os.path.join(pc_tmp, "tries")
    if tries:
        with open(t, "w") as f:
            f.write("%d\n" % tries)
    elif os.path.exists(t):
        os.remove(t)
    open(pc_log, "w").close()
    fui.STORAGE_STATE, fui.STORAGE_UNLOCK = pc_state, [pc_tool, "unlock"]
    a = fui.App("passcode")
    a.render = lambda *_a, **_k: None
    a.start()
    return a


def pc_calls():
    with open(pc_log) as f:
        return [ln for ln in f.read().splitlines() if ln.startswith("argv ")]


def pc_tap(a, act, size=(34, 102)):
    cv = render(a, *size)
    h = next((h for h in cv.hits if h[4] == act), None)
    if h is None:
        pc_bad.append("%s: no target %s" % (a.step, act))
        return cv
    a.hits = cv.hits
    a.click(h[0] + 1, h[1] + 1)
    return cv


try:
    # no ask (reMarkable OS 3.29.1.0, the home open) or no state file (light mode): no pad at all
    for st in ('OMK_STORAGE_STATE=data\nOMK_STORAGE_REASON="the home is on the data partition"\n', None):
        a = pc_app(st)
        if not (a.finished and a.rc == 0) or pc_calls():
            pc_bad.append("no ask (%r): the pad showed (%s) or tried an unlock" % (st, a.step))
    a = pc_app()
    if a.finished or a.step != "passcode":
        pc_bad.append("asks: first screen %s, not the pad" % a.step)
    # an unlock that fails for another reason (the tablet, 2027-01-01): the helper's long line must fit
    # the pad's width (it ran off the panel's right edge), without repeating "not opened"
    open(os.path.join(pc_tmp, "fail5"), "w").close()
    a.entry = "2468"
    a.unlock_data()
    os.remove(os.path.join(pc_tmp, "fail5"))
    for size in ((34, 102), (28, 90)):
        cv = render(a, *size)
        t = " ".join(text(cv).split())
        row = next((ln for ln in text(cv).splitlines() if "Could not unlock" in ln), "")
        if a.step != "passcode" or "Could not unlock: the reMarkable" not in t or "not opened" in t or "sudo" in t \
                or len(row.rstrip()) > size[1] or not (row.rstrip().endswith("partition") or row.rstrip().endswith("...")) or overlaps(cv):
            pc_bad.append("long unlock error %s: %r not whole on the pad (%s)" % (size, a.msg, a.step))
    a = pc_app()
    for size in ((34, 102), (28, 90)):
        for hand in ("right", "left"):
            a.hand = hand
            cv = render(a, *size)
            t = text(cv)
            if overlaps(cv):
                pc_bad.append("pad %s %s: overlapping targets" % (hand, size))
            for want in ("Enter your reMarkable passcode", "Unlock", "Skip", "Delete"):
                if want not in t:
                    pc_bad.append("pad %s %s: no %r" % (hand, size, want))
            if "PIN" in t or "Forgot" in t:
                pc_bad.append("pad %s %s: PIN words on the passcode pad" % (hand, size))
            # the same keys as the PIN lock's pad: every digit and Delete at the same place and size
            lk, _f = pin_app("lock", "pin")
            lk.hand, lk.light = hand, a.light
            keys = lambda c: sorted((h[4], h[:4]) for h in c.hits if h[4][0] in ("digit", "del"))
            kl, kp = keys(render(lk, *size)), keys(cv)
            # the same keys, columns and sizes; the whole pad may sit a row lower (the line under the title)
            shift = {(b[0] - a[0], b[1] - a[1], b[2] - a[2], b[3] - a[3]) for (_x, a), (_y, b) in zip(kl, kp)}
            if [x for x, _ in kl] != [x for x, _ in kp] or len(kp) != 11 or len(shift) != 1 or \
                    next(iter(shift)) not in ((0, 0, 0, 0), (1, 0, 1, 0)):
                pc_bad.append("pad %s %s: the keys differ from the PIN pad's: %s" % (hand, size, sorted(shift)[:3]))
    a.hand = "right"
    # masked: three digits are three dots and nothing else changes on the screen
    cells = lambda c: [ch for row in c.cells for ch, _ in row]
    empty = cells(render(a))
    for d in "246":
        pc_tap(a, ("digit", d))
    typed = cells(render(a))
    diff = [(x, y) for x, y in zip(empty, typed) if x != y]
    if a.entry != "246" or typed.count("\u25cf") != 3 or any(y not in "\u25cf " for _x, y in diff):
        pc_bad.append("masked dots: entry %r, %d dots, changes %r" % (a.entry, typed.count("\u25cf"), diff[:6]))
    pc_tap(a, ("del",))
    if a.entry != "24":
        pc_bad.append("Delete: entry %r" % a.entry)
    # the keyboard (the Type Folio): digits, Backspace, Return; no auto-submit (every try counts)
    a = pc_app()
    for ev in [("char", c) for c in "92837x1"] + [("backspace", "")] + [("char", "1")] * 12:
        a.key(ev)
    if pc_calls() or not a.entry.startswith("928371") or set(a.entry) - set("0123456789"):
        pc_bad.append("keyboard: entry %r, calls %s (digits only, nothing sent before Unlock)" % (a.entry, pc_calls()))
    a.entry = ""
    a.key(("enter", ""))
    if pc_calls() or a.msg != "Enter your passcode.":
        pc_bad.append("empty Unlock: %r, calls %s" % (a.msg, pc_calls()))
    # wrong passcodes: a short error, the tries left, the entry cleared; the third ends on the capped screen
    msgs = []
    for code in ("928371", "928372", "928373"):
        for c in code:
            a.key(("char", c))
        a.key(("enter", ""))
        msgs.append((a.step, a.msg, a.entry))
    want = [("passcode", "Wrong passcode. 2 tries left.", ""), ("passcode", "Wrong passcode. 1 try left.", ""),
            ("capped", "", "")]
    if msgs != want:
        pc_bad.append("wrong passcodes: %s (want %s)" % (msgs, want))
    t = " ".join(text(render(a)).split())
    acts = [h[4][0] for h in render(a).hits]
    if "Too many wrong passcodes" not in t or "omarkable-storage retry" not in t or "digit" in acts or "continue" not in acts:
        pc_bad.append("capped screen: %r %s" % (t[:200], acts))
    if len(pc_calls()) != 3:
        pc_bad.append("capped: %d unlock calls, want 3 (no fourth try)" % len(pc_calls()))
    pc_tap(a, ("continue",))
    if not (a.finished and a.rc == 0):
        pc_bad.append("capped: Continue does not go on to the desktop")
    # capped at start (3 wrong ones before this start): straight to the capped screen, nothing tried
    a = pc_app(ASKS % 0, tries=3)
    if a.step != "capped" or pc_calls():
        pc_bad.append("capped at start: %s, calls %s" % (a.step, pc_calls()))
    # the key store cannot check a passcode here (omarkable-storage: another OP-TEE than the reMarkable
    # slot's): no pad, no try; the files are safe, how to fix it (the installer again, or bootloader
    # align on the reMarkable side), Skip to the temporary home.
    # No advice to turn the passcode off: once one was set, turning it off does not help (tablet, 2027-01-01)
    a = pc_app(ASKS % 3 + "OMK_STORAGE_PASSCODE_CHECK=unavailable\n")
    t = " ".join(text(render(a)).split())
    acts = [h[4][0] for h in render(a).hits]
    if a.step != "unchecked" or "safe" not in t or "temporary" not in t or "installer" not in t \
            or "bootloader align" not in t or "testing a fix" in t \
            or "Security > Passcode" in t or "turn" in t.lower() \
            or "digit" in acts or "ok" in acts or "Skip" not in t or pc_calls():
        pc_bad.append("unchecked: %s %r %s" % (a.step, t[:240], acts))
    pc_tap(a, ("continue",))
    if not (a.finished and a.rc == 0) or pc_calls():
        pc_bad.append("unchecked: Skip does not go on to the desktop, or something was tried")
    a = pc_app(ASKS % 3 + "OMK_STORAGE_PASSCODE_CHECK=ok\n")
    if a.step != "passcode":
        pc_bad.append("checkable: %s, want the pad" % a.step)
    # Skip: a clear note about the temporary home, then on; nothing tried; Back returns to the pad
    a = pc_app()
    pc_tap(a, ("skip",))
    t = text(render(a))
    if a.step != "skipped" or "Your files stay locked" not in t or "temporary" not in t or pc_calls():
        pc_bad.append("skip: %s %r" % (a.step, t[:200]))
    pc_tap(a, ("back",))
    if a.step != "passcode":
        pc_bad.append("skip, Back: %s" % a.step)
    pc_tap(a, ("skip",))
    pc_tap(a, ("continue",))
    if not (a.finished and a.rc == 0) or pc_calls():
        pc_bad.append("skip, Continue: finished %s, calls %s" % (a.finished, pc_calls()))
    # the right passcode: Unlocking... until the session restarts on the real home; if it never comes,
    # a note and Continue
    a = pc_app()
    for c in "246813":
        pc_tap(a, ("digit", c))
    pc_tap(a, ("ok",))
    if a.step != "unlocking" or "Unlocking..." not in text(render(a)) or a.finished or a.entry:
        pc_bad.append("right passcode: %s %r finished=%s" % (a.step, a.msg, a.finished))
    a.unlock_at -= 200
    a.poll()
    if a.step != "stuck" or "Restart the tablet" not in text(render(a)):
        pc_bad.append("no restart after the unlock: %s" % a.step)
    # the passcode never on a command line, in the environment or in a file
    with open(pc_log) as f:
        log = f.read()
    leaks = [c for c in ("246813", "92837") if c in log]
    for root, _d, files in os.walk(pc_tmp):
        for n in files:
            path = os.path.join(root, n)
            if path in (pc_right, pc_tool):
                continue
            with open(path, errors="replace") as f:
                if any(c in f.read() for c in ("246813", "92837")):
                    leaks.append(path)
    if leaks or set(pc_calls()) != {"argv unlock"}:
        pc_bad.append("the passcode leaked: %s, argv %s" % (leaks, sorted(set(pc_calls()))))
finally:
    fui.STORAGE_STATE = fui.STORAGE_UNLOCK = None
if pc_bad:
    bad("the passcode pad: " + "; ".join(pc_bad))
else:
    ok("the passcode pad: only while omarkable-storage says the reMarkable asks (never on 3.29.1.0 or in light "
       "mode); the PIN pad's keys at the same places and sizes, masked dots, Delete, the Folio's digits, no "
       "auto-submit; a wrong passcode says the tries left, the third ends on the capped screen (no fourth try); "
       "Skip explains the temporary home; Unlocking... until the restart; the passcode only on stdin")
sys.exit(failed)

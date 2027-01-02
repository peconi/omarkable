#!/usr/bin/env python3
"""test-tailscale.py: apps/tailscale against fake tailscale, tailscaled, systemctl, sudo, iptables and Omarchy helpers.

Checks: tailscaled's start in full mode (the kernel's TUN device when it opens and iptables works, the
legacy iptables first on its PATH when only that one works, netfilter off when the mark target is missing,
userspace networking with the proxy without TUN or iptables, a --tun in FLAGS as asked); post-start (the
session user as operator, netfilter off where needed); 'up' and 'login' (they start the daemon, status
never does; --netfilter-mode=off only while not logged in on such a kernel; light mode's socket); the bar's
'tailscale up' without a terminal opening the sign-in window with the link it printed, the exit status
kept; the omarchy-launch-browser shim (a sign-in link opens the window, anything else upstream's script);
the sign-in window in a pseudo-terminal (QR code black on white from qrencode's matrix, the link, a
notification, B and a tap on the link open the browser in the session, a new link replaces an expired one, it closes once
signed in or on Q); install.sh into a scratch root (files, the session user's sudo rule, the drop-in after
the data partition's apps, a rerun changes nothing). Host only: python3 and bash 4+ (on macOS the
Homebrew bash; the scripts run inside the tablet's Arch root). Exit 0 when every check passed.
  python3 apps/tailscale/tests/test-tailscale.py
"""
import os
import pty
import select
import shutil
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.realpath(__file__))
APP = os.environ.get("OMK_TS_TEST_APP") or os.path.join(HERE, "..")
BINDIR = os.path.join(APP, "bin")
failed = 0


def ok(m):
    print("ok   " + m)


def bad(m, detail=""):
    global failed
    failed = 1
    print("FAIL " + m)
    if detail:
        print("     " + detail.strip().replace("\n", "\n     ")[:1500])


def check(cond, m, detail=""):
    ok(m) if cond else bad(m, detail)


def find_bash():
    for b in ("/opt/homebrew/bin/bash", "/usr/local/bin/bash", "/usr/bin/bash", "/bin/bash"):
        if os.access(b, os.X_OK):
            v = subprocess.run([b, "-c", "echo ${BASH_VERSINFO[0]}"], capture_output=True, text=True).stdout.strip()
            if v.isdigit() and int(v) >= 4:
                return b
    return None


BASH = find_bash() or ""
if not BASH:
    print("test-tailscale: SKIP, no bash 4 or newer")
    sys.exit(0 if os.environ.get("OMK_ALLOW_SKIP") == "1" else 3)

T = tempfile.mkdtemp(prefix="omk-tailscale-test.")
FAKE = os.path.join(T, "bin")
LEG = os.path.join(T, "legacy")
os.makedirs(FAKE)
os.makedirs(LEG)
CALLS = os.path.join(T, "calls")
URL = "https://login.tailscale.com/a/1a2b3c4d5e6f"
URL2 = "https://login.tailscale.com/a/99887766aabb"


def put(path, body, shebang="#!/bin/sh\n"):
    with open(path, "w") as f:
        f.write(shebang + body)
    os.chmod(path, 0o755)


def rec(name):
    return 'echo "%s $*" >> "%s"\n' % (name, CALLS)


# Fakes. iptables answers by files: ipt-default-ok, ipt-legacy-ok, ipt-mark-ok.
put(os.path.join(FAKE, "tailscaled"), rec("tailscaled") + 'echo "PATH=$PATH" >> "%s"\n' % CALLS)
IPT = ('case " $* " in *" -S "*) [ -f "%s/ipt-$KIND-ok" ] ;; *MARK*|*" mark "*) [ -f "%s/ipt-mark-ok" ] ;; '
       '*) [ -f "%s/ipt-$KIND-ok" ] ;; esac\n') % (T, T, T)
put(os.path.join(FAKE, "iptables"), "KIND=default\n" + IPT)
put(os.path.join(LEG, "iptables"), "KIND=legacy\n" + IPT)
# The real CLI: status prints the state in ts-state (and the link in ts-url), up prints the link.
put(os.path.join(FAKE, "tailscale-real"),
    rec("real") +
    'for a; do case $a in status) st=1 ;; up|login) up=1 ;; set) set=1 ;; esac; done\n'
    'if [ -n "$st" ]; then [ -f "%s/ts-down" ] && exit 1; printf \'{\\n  "BackendState": "%%s",\\n  "AuthURL": "%%s",\\n}\\n\' "$(cat %s/ts-state 2>/dev/null)" "$(cat %s/ts-url 2>/dev/null)"; exit 0; fi\n'
    'if [ -n "$up" ]; then echo; echo "To authenticate, visit:"; echo; printf "\\t%%s\\n" "%s"; exit "$(cat %s/up-rc 2>/dev/null || echo 0)"; fi\n'
    'if [ -n "$set" ]; then [ -f "%s/set-fails" ] && exit 1; exit 0; fi\n' % (T, T, T, URL, T, T))
put(os.path.join(FAKE, "systemctl"), rec("systemctl") + 'case "$1" in is-active) [ -f "%s/active" ] ;; *) exit 0 ;; esac\n' % T)
put(os.path.join(FAKE, "sudo"), rec("sudo") + 'shift; exec "$@"\n')
put(os.path.join(FAKE, "pgrep"), "exit 1\n")
put(os.path.join(FAKE, "login"), rec("login"))
put(os.path.join(FAKE, "upstream-browser"), rec("upstream-browser"))
put(os.path.join(FAKE, "browser"), rec("browser"))
put(os.path.join(FAKE, "uwsm-app"), rec("uwsm-app"))
put(os.path.join(FAKE, "omarchy-cmd-default-browser"), "echo brave-browser.desktop\n")
put(os.path.join(FAKE, "omarchy-notification-send"), rec("notify"))
put(os.path.join(FAKE, "swaymsg"), rec("swaymsg"))
put(os.path.join(FAKE, "foot"), rec("foot"))
put(os.path.join(FAKE, "setsid"), 'if [ "$1" = -f ]; then shift; fi; "$@"\n')
# qrencode -t ASCII: a 4x3 matrix of "##" (dark) and "  " (light) modules.
put(os.path.join(FAKE, "qrencode"), rec("qrencode") + "printf '##  ##\\n  ##  \\n####  \\n'\n")

# The wrapper runs the helper by its path; on a computer without /usr/bin/bash, through the test's bash.
put(os.path.join(FAKE, "helper"), 'exec "%s" "%s" "$@"\n' % (BASH, os.path.join(BINDIR, "omarkable-tailscale")))
FULLMARK = os.path.join(T, "boot-ok")
SYSD = os.path.join(T, "systemd")
RUNDIR = os.path.join(T, "run-tailscale")
TUNDEV = os.path.join(T, "tun")
os.makedirs(SYSD)
os.makedirs(RUNDIR)


def reset(*flags):
    for f in os.listdir(T):
        p = os.path.join(T, f)
        if os.path.isfile(p) and f not in ("boot-ok", "tun"):
            os.remove(p)
    for f in os.listdir(RUNDIR):
        os.remove(os.path.join(RUNDIR, f))
    for f in flags:
        open(os.path.join(T, f), "w").close()


def env(full=True, tun=True, extra=None):
    e = dict(os.environ)
    e.update({
        "PATH": FAKE + ":" + os.environ.get("PATH", ""),
        "OMK_TS_FULL_MARK": FULLMARK if full else os.path.join(T, "no-such-mark"),
        "OMK_TS_SYSTEMD_DIR": SYSD,
        "OMK_TS_CLI": os.path.join(FAKE, "tailscale-real"),
        "OMK_TS_DAEMON": os.path.join(FAKE, "tailscaled"),
        "OMK_TS_RUNDIR": RUNDIR,
        "OMK_TS_TUN": TUNDEV if tun else os.path.join(T, "no-tun"),
        "OMK_TS_LEGACY_DIR": LEG,
        "OMK_TS_SYSTEMCTL": os.path.join(FAKE, "systemctl"),
        "OMK_TS_SUDO": os.path.join(FAKE, "sudo"),
        "OMK_TS_UID": "4242",
        "OMK_TS_USER_RUNDIR": os.path.join(T, "user-run"),
        "OMK_TS_USER_STATE": os.path.join(T, "user-state"),
        "OMK_TS_HELPER": os.path.join(FAKE, "helper"),
        "OMK_TS_LOGIN": os.path.join(FAKE, "login"),
        "OMK_TS_UPSTREAM_BROWSER": os.path.join(FAKE, "upstream-browser"),
        "XDG_RUNTIME_DIR": T,
    })
    e.pop("WAYLAND_DISPLAY", None)
    if extra:
        e.update(extra)
    return e


open(FULLMARK, "w").close()
open(TUNDEV, "w").close()


def helper(args, **kw):
    # The wrapper calls the helper by its path; run it with the test's bash.
    return subprocess.run([BASH, os.path.join(BINDIR, "omarkable-tailscale")] + args, env=env(**kw),
                          capture_output=True, text=True, stdin=subprocess.DEVNULL, timeout=60)


def calls():
    try:
        return open(CALLS).read()
    except OSError:
        return ""


def netf():
    try:
        return open(os.path.join(RUNDIR, "omarkable-netfilter")).read().strip()
    except OSError:
        return ""


DARGS = ["--state=/var/lib/tailscale/tailscaled.state", "--socket=/run/tailscale/tailscaled.sock", "--port=41641"]

# 1. tailscaled's start (full mode, tailscaled.service's ExecStart).
reset("ipt-default-ok", "ipt-mark-ok")
r = helper(["daemon"] + DARGS)
c = calls()
check(r.returncode == 0 and "tailscaled " + " ".join(DARGS) + "\n" in c and "--tun=" not in c and netf() == "",
      "daemon: TUN opens and iptables works: the kernel's TUN device, upstream's arguments unchanged", c + r.stderr)
reset("ipt-legacy-ok")
r = helper(["daemon"] + DARGS)
c = calls()
check(r.returncode == 0 and "--tun=" not in c and ("PATH=" + LEG + ":") in c and netf() == "off",
      "daemon: only the legacy iptables works, no mark target: TUN, legacy iptables first on its PATH, netfilter off", c + r.stderr)
reset("ipt-legacy-ok", "ipt-mark-ok")
r = helper(["daemon"] + DARGS)
check(netf() == "" and "--tun=" not in calls(), "daemon: legacy iptables with the mark target: TUN, netfilter left to tailscaled", calls())
reset()
r = helper(["daemon"] + DARGS)
c = calls()
check("--tun=userspace-networking --socks5-server=localhost:1055 --outbound-http-proxy-listen=localhost:1055" in c,
      "daemon: no iptables at all: userspace networking with the proxy on localhost:1055", c + r.stderr)
reset("ipt-default-ok", "ipt-mark-ok")
r = helper(["daemon"] + DARGS, tun=False)
check("--tun=userspace-networking" in calls(), "daemon: no TUN device (reMarkable's kernel): userspace networking", calls())
reset("ipt-default-ok", "ipt-mark-ok")
r = helper(["daemon"] + DARGS + ["--tun=userspace-networking"])
c = calls()
check(c.count("--tun=") == 1 and "--socks5-server" not in c, "daemon: a --tun in FLAGS is used as asked", c)

# 2. post-start: the session user as operator; netfilter off where needed.
reset()
helper(["post-start"])
check("real --socket=%s/tailscaled.sock set --operator=omk\n" % RUNDIR in calls(), "post-start: tailscale set --operator=omk", calls())
reset()
open(os.path.join(RUNDIR, "omarkable-netfilter"), "w").write("off\n")
helper(["post-start"])
check("set --operator=omk --netfilter-mode=off" in calls(), "post-start: and --netfilter-mode=off on a kernel without the mark target", calls())
reset("set-fails")
t0 = time.time()
r = helper(["post-start"])
check(r.returncode == 0 and time.time() - t0 < 30, "post-start: a daemon that never answers does not fail the unit", r.stderr)


# 3. up-args.
def upargs(args, **kw):
    out = helper(["up-args"] + args, **kw).stdout
    return [a for a in out.split("\0") if a]


reset()
open(os.path.join(RUNDIR, "omarkable-netfilter"), "w").write("off\n")
open(os.path.join(T, "ts-state"), "w").write("NeedsLogin")
check(upargs(["up"]) == ["up", "--netfilter-mode=off"], "up-args: not logged in, no mark target: --netfilter-mode=off added", repr(upargs(["up"])))
check(upargs(["up", "--accept-routes"]) == ["up", "--accept-routes", "--netfilter-mode=off"], "up-args: the caller's flags kept")
check(upargs(["up", "--netfilter-mode=on"]) == ["up", "--netfilter-mode=on"], "up-args: an explicit --netfilter-mode wins")
open(os.path.join(T, "ts-state"), "w").write("Stopped")
check(upargs(["up"]) == ["up"], "up-args: logged in (Stopped): a plain up changes no setting, nothing added")
open(os.path.join(T, "ts-state"), "w").write("NeedsLogin")
check(upargs(["up"], full=False) == ["up"], "up-args: light mode: nothing added")
os.remove(os.path.join(RUNDIR, "omarkable-netfilter"))
check(upargs(["login"]) == ["login"], "up-args: a kernel with the mark target: nothing added")

# 4. start.
reset()
r = helper(["start"])
check("sudo -n %s enable --now tailscaled.service" % os.path.join(FAKE, "systemctl") in calls(),
      "start (full mode): enables and starts tailscaled.service through its one sudo rule", calls() + r.stderr)
reset("active")
helper(["start"])
check("enable" not in calls(), "start (full mode): a running tailscaled.service is left alone", calls())


# 5. The CLI wrapper.
def wrapper(args, full=True, extra=None, stdin=None):
    return subprocess.run([BASH, os.path.join(BINDIR, "tailscale")] + args, env=env(full=full, extra=extra),
                          capture_output=True, text=True, stdin=subprocess.DEVNULL, timeout=60)


reset("active")
open(os.path.join(T, "ts-state"), "w").write("Running")
r = wrapper(["status", "--json"])
c = calls()
check(r.returncode == 0 and "enable" not in c and "systemctl is-active" not in c and "real status --json" in c and "--socket" not in c,
      "wrapper: status never starts the daemon; full mode uses the system daemon's default socket", c)
reset()
r = wrapper(["status"], full=False)
c = calls()
check("real --socket=%s/tailscaled.sock status" % os.path.join(T, "user-run") in c, "wrapper (light mode): the session user's socket", c)
reset()
open(os.path.join(T, "ts-state"), "w").write("NeedsLogin")
open(os.path.join(RUNDIR, "omarkable-netfilter"), "w").write("off\n")
r = wrapper(["up"])
c = calls()
check("enable --now tailscaled.service" in c and "real up --netfilter-mode=off" in c and URL in r.stdout + r.stderr and "login " not in c,
      "wrapper: up starts the daemon, adds the netfilter flag, prints the link; in a terminal or without a session no window", c + r.stdout + r.stderr)
reset("active")
open(os.path.join(T, "ts-state"), "w").write("NeedsLogin")
r = wrapper(["up"], extra={"WAYLAND_DISPLAY": "wayland-1"})
c = calls()
check(r.returncode == 0 and ("login %s\n" % URL) in c and c.count("login ") == 1 and URL in r.stdout,
      "wrapper: the bar's up (no terminal) opens the sign-in window with the printed link once and passes the output on", c + r.stdout)
reset("active")
open(os.path.join(T, "up-rc"), "w").write("3")
r = wrapper(["up"], extra={"WAYLAND_DISPLAY": "wayland-1"})
check(r.returncode == 3, "wrapper: the real up's exit status is kept", str(r.returncode))
reset()
r = wrapper(["version"])
check("systemctl" not in calls() and "real version" in calls(), "wrapper: version goes straight to the real CLI")

# 6. The omarchy-launch-browser shim.
SHIM = os.path.join(BINDIR, "omarchy-launch-browser")
for args, want, m in (([URL], "login " + URL, "a Tailscale sign-in link opens the sign-in window"),
                      (["--private", URL], "login " + URL, "also after --private"),
                      (["https://example.com/"], "upstream-browser https://example.com/", "any other link: upstream's script"),
                      (["https://login.tailscale.com/admin/machines"], "upstream-browser https://login.tailscale.com/admin/machines",
                       "the admin console: upstream's script")):
    reset()
    subprocess.run([BASH, SHIM] + args, env=env(), capture_output=True, timeout=30)
    check(calls().strip() == want, "shim: " + m, calls())

# 7. The sign-in window, in a pseudo-terminal.
LOGIN = os.path.join(BINDIR, "omarkable-tailscale-login")
WRAP = os.path.join(FAKE, "ts-wrapper")
put(WRAP, 'exec "%s" "$@"\n' % os.path.join(FAKE, "tailscale-real"))


def run_window(steps, timeout=25, sway=False):
    """steps: list of (wait-for-text, action) where action is bytes to type or a callable."""
    e = env(extra={"OMK_TS_WRAPPER": WRAP, "OMK_TS_BROWSER": os.path.join(FAKE, "browser"),
                   "OMK_TS_LOGIN_POLL": "1", "TERM": "xterm"})
    e.pop("SWAYSOCK", None)
    if sway:
        e["SWAYSOCK"] = os.path.join(T, "sway.sock")
    pid, fd = pty.fork()
    if pid == 0:
        os.execve(BASH, [BASH, LOGIN, URL], e)
    out, i, deadline = b"", 0, time.time() + timeout
    while time.time() < deadline:
        r, _, _ = select.select([fd], [], [], 0.2)
        if r:
            try:
                chunk = os.read(fd, 4096)
            except OSError:
                break
            if not chunk:
                break
            out += chunk
        if i < len(steps) and steps[i][0].encode() in out:
            act = steps[i][1]
            if callable(act):
                act()
            else:
                os.write(fd, act)
            i += 1
    try:
        os.kill(pid, 9)
    except OSError:
        pass
    _, status = os.waitpid(pid, 0)
    return out.decode("utf-8", "replace"), os.waitstatus_to_exitcode(status)


reset()
open(os.path.join(T, "ts-state"), "w").write("NeedsLogin")
out, rc = run_window([("signed in.", b"q")])
qr_top = "\x1b[38;2;0;0;0;48;2;255;255;255m" + "\u2580\u2584\u2580" + "\x1b[0m"   # rows 1+2: ##..## over ..##..
qr_bot = "\x1b[38;2;0;0;0;48;2;255;255;255m" + "\u2580\u2580 " + "\x1b[0m"        # row 3 over an empty row
check(rc == 0 and qr_top in out and qr_bot in out and "qrencode -t ASCII -m 2 -l L -o - " + URL in calls(),
      "window: qrencode's matrix as half blocks, black on white", repr(out[-600:]))
check(URL in out and "Tailscale sign-in" in out, "window: the link as text; Q closes it")
reset()
open(os.path.join(T, "ts-state"), "w").write("NeedsLogin")
out, rc = run_window([("signed in.", b"b"), ("Opening the browser", b"q")], sway=True)
check(("uwsm-app -- brave-browser.desktop " + URL) in calls() and "browser " + URL not in calls(),
      "window: B opens the link in the default browser, started in the session (uwsm-app)", calls())
reset()
open(os.path.join(T, "ts-state"), "w").write("NeedsLogin")
out, rc = run_window([("signed in.", b"b"), ("Opening the browser", b"q")])
check(("browser " + URL) in calls(), "window: outside sway, B falls back to upstream's omarchy-launch-browser (past the shim)", calls())
reset()
open(os.path.join(T, "ts-state"), "w").write("NeedsLogin")
# The link's row: 3 header rows, the scan line and a blank, 2 code rows, a blank, "Or open" (row 9), the link (row 10).
out, rc = run_window([("signed in.", b"\x1b[<0;5;3M"), ("signed in.", b"\x1b[<0;5;10M"), ("Opening the browser", b"q")])
c = calls()
check(c.count("browser " + URL) == 1, "window: a tap on the link opens the browser, a tap elsewhere does not", c)
reset()
open(os.path.join(T, "ts-state"), "w").write("NeedsLogin")


def expire():
    open(os.path.join(T, "ts-url"), "w").write(URL2)


out, rc = run_window([("signed in.", expire), (URL2, b"q")])
check(URL2 in out, "window: a new link from the daemon replaces an expired one", repr(out[-300:]))
reset()
open(os.path.join(T, "ts-state"), "w").write("NeedsLogin")


def signed_in():
    open(os.path.join(T, "ts-state"), "w").write("Running")


t0 = time.time()
out, rc = run_window([("signed in.", signed_in)])
check(rc == 0 and "Tailscale is connected" in out and "notify Tailscale connected" in calls() and time.time() - t0 < 20,
      "window: closes by itself once signed in, with a notification", repr(out[-300:]) + calls())
# Outside a terminal: a notification and its own floating foot window; a second call only focuses it.
reset()
r = subprocess.run([BASH, LOGIN, URL], env=env(), capture_output=True, text=True, stdin=subprocess.DEVNULL, timeout=30)
c = calls()
check("notify Tailscale sign-in" in c and "foot -a omarkable-float -T Tailscale sign-in" in c and c.rstrip().endswith(URL),
      "window: outside a terminal, a notification and a floating foot window", c)
lockf = os.path.join(T, "omarkable-tailscale-login.lock")
reset()
holder = subprocess.Popen(["flock", lockf, "sleep", "5"]) if shutil.which("flock") else None
if holder:
    time.sleep(0.3)
    subprocess.run([BASH, LOGIN, URL], env=env(), capture_output=True, timeout=30, stdin=subprocess.DEVNULL)
    c = calls()
    check("swaymsg" in c and "foot" not in c and "notify" not in c, "window: one at a time, a second call brings it forward", c)
    holder.kill()
else:
    print("skip window: one at a time (no flock on this computer)")

# 8. install.sh into a scratch root.
ROOT = os.path.join(T, "root")
os.makedirs(os.path.join(ROOT, "etc/omarkable/autostart.d"))
ienv = dict(os.environ, OMK_ROOT=ROOT, OMK_USER="pat")
r = subprocess.run([BASH, os.path.join(APP, "install.sh")], env=ienv, capture_output=True, text=True, timeout=60)
files = {p: os.path.join(ROOT, p) for p in (
    "usr/local/bin/tailscale", "usr/local/bin/omarkable-tailscale", "usr/local/bin/omarkable-tailscale-login",
    "usr/local/bin/omarchy-launch-browser", "etc/systemd/system/tailscaled.service.d/10-omarkable.conf",
    "etc/sudoers.d/omarkable-tailscale", "etc/omarkable/autostart.d/60-tailscale.conf")}
missing = [p for p, f in files.items() if not os.path.isfile(f)]
check(r.returncode == 0 and not missing, "install: every file in place", r.stderr + repr(missing))
if not missing:
    sud = open(files["etc/sudoers.d/omarkable-tailscale"]).read()
    check("pat ALL=(root) NOPASSWD: /usr/bin/systemctl enable --now tailscaled.service\n" in sud and "omk ALL" not in sud
          and oct(os.stat(files["etc/sudoers.d/omarkable-tailscale"]).st_mode & 0o777) == "0o440",
          "install: the sudo rule names the session user, exactly one command, mode 0440", sud)
    drop = open(files["etc/systemd/system/tailscaled.service.d/10-omarkable.conf"]).read()
    check("\nAfter=omarkable-storage.service\n" in drop and "\nExecStart=\nExecStart=/usr/local/bin/omarkable-tailscale daemon " in drop
          and "ExecStartPost=-/usr/local/bin/omarkable-tailscale post-start" in drop,
          "install: the drop-in starts after the data partition's apps, through the helper, operator after start", drop)
    # tsstate: the node key and login live on the data partition (omarkable-storage binds them over
    # /var/lib/tailscale): tailscaled starts only once they are there (after the passcode on a tablet with one)
    check("\nExecCondition=/usr/local/bin/omarkable-tailscale state-ready\n" in drop and "\nWants=omarkable-storage.service\n" in drop,
          "install: the drop-in waits for Tailscale's state on the data partition (ExecCondition) and pulls in the storage unit", drop)
    check(all(os.access(files[p], os.X_OK) for p in files if p.startswith("usr/local/bin")), "install: the programs are executable")
check(os.readlink(os.path.join(ROOT, "usr/local/lib/omarkable/tailscale/iptables-legacy/iptables")) == "/usr/bin/iptables-legacy",
      "install: legacy iptables links for tailscaled's PATH")
r2 = subprocess.run([BASH, os.path.join(APP, "install.sh")], env=ienv, capture_output=True, text=True, timeout=60)
check(r2.returncode == 0 and "install " not in r2.stderr and "link " not in r2.stderr, "install: a rerun changes nothing", r2.stderr)
r3 = subprocess.run([BASH, os.path.join(APP, "install.sh")], env=dict(ienv, OMK_ROOT=os.path.join(T, "root2"), OMK_DRY_RUN="1"),
                    capture_output=True, text=True, timeout=60)
check(r3.returncode == 0 and not os.path.exists(os.path.join(T, "root2")), "install: a dry run writes nothing", r3.stderr)
# apps/defaults no longer installs Tailscale's files itself.
dinst = open(os.path.join(APP, "..", "defaults", "install.sh")).read()
check("omarkable-tailscale" not in dinst, "apps/defaults leaves Tailscale's files to apps/tailscale")

# 9. state-ready (tailscaled.service's ExecCondition): omarkable-storage says whether the state is bound. Its
# exit 1 skips the start (files still locked); an older omarkable-storage without the command (exit 2), or
# none at all, starts tailscaled as before, so an update that restarts tailscaled never leaves it down.
def ready(code, full=True, missing=False, say="", out=False):
    st = os.path.join(T, "fake-storage")
    put(st, "echo \"storage $*\" >> %s\n%sexit %d\n" % (os.path.join(T, "storage-calls"),
                                                     "echo '%s' >&2\n" % say if say else "", code))
    e = {"OMK_TS_STORAGE": os.path.join(T, "no-such-storage") if missing else st}
    r = subprocess.run([BASH, os.path.join(BINDIR, "omarkable-tailscale"), "state-ready"], env=env(full=full, extra=e),
                       capture_output=True, text=True, stdin=subprocess.DEVNULL, timeout=30)
    return (r.returncode, r.stderr) if out else r.returncode


check(ready(0) == 0, "state-ready: the state is bound: tailscaled starts")
check(ready(1) == 1, "state-ready: the files are locked: exit 1, systemd skips tailscaled (no new node, no old copy)")
check(ready(2) == 0 and ready(0, missing=True) == 0, "state-ready: an older omarkable-storage (or none): tailscaled starts as before")
# smoke12 S1 (c): an older omarkable-storage answers "unknown command: state-ready" (exit 2). Failing closed there
# would strand a user without Tailscale: an update that stopped between the apps and the overlay, or a rollback
# that kept this omarkable-tailscale, leaves the old helper, which never binds the state, so nothing would ever
# start tailscaled again. The old helper never moves the state either, so the slot's copy IS the state: start
# on it, and say so. The new helper stops a running tailscaled before it moves the state (test-storage.sh).
rc_o, err_o = ready(2, say="omarkable-storage: unknown command: state-ready", out=True)
check(rc_o == 0 and "older omarkable-storage" in err_o and "unknown command: state-ready" in err_o,
      "state-ready: an older omarkable-storage's 'unknown command' starts tailscaled on the slot's state and says why", err_o)
rc_n, err_n = ready(1, say="not yet: /var/lib/tailscale is kept on the data partition", out=True)
check(rc_n == 1 and "not yet:" in err_n and "older" not in err_n,
      "state-ready: the new omarkable-storage's 'not yet' still skips tailscaled (exit 1), its reason passed on", err_n)
calls_s = open(os.path.join(T, "storage-calls")).read()
check("storage state-ready\n" in calls_s, "state-ready: asks omarkable-storage state-ready", calls_s)
os.remove(os.path.join(T, "storage-calls"))
check(ready(1, full=False) == 0 and not os.path.exists(os.path.join(T, "storage-calls")),
      "state-ready: light mode asks nothing (its daemon keeps its state in the home)")

shutil.rmtree(T, ignore_errors=True)
print("test-tailscale: %s" % ("FAILED" if failed else "OK"))
sys.exit(failed)

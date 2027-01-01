#!/usr/bin/env python3
"""runner.py: the battery bench on the tablet (root, full mode, the tablet's python3, stdlib only).

    runner.py run PLAN --out DIR [--sha SHA] [--epub FILE] [--pdf FILE]
    runner.py run --ab SWITCH --workload W --minutes N --cycles K [--profile P] [--light L] [--period S] --out DIR ...
    runner.py check                          what the runner would find (settings, plugged, locked), no change

Started detached by tools/bench/battery/run.sh (systemd-run), never from an SSH session that may drop.
Holds the kernel wake lock omk-agent-battbench while awake, samples the gauge every 2 s (gauge.log, with the
coulomb counter QH:QL read through i2c-dev: its delta over a phase is the measure, current_now x voltage_now
the trace beside it), writes one record per phase to phases.jsonl (the battery2 lane's format, with the
counter at the phase's start and end; an A/B run sets the arm's switch before each phase),
sets the profile and the front light through omarkable's own commands, runs the workload (typing into
omawrite, KOReader page turns every 10 s (period=S) with the frame times after each key, each turn timed by a
CLOCK_BOOTTIME_ALARM timer), and at the end or on any
failure or signal puts back what it found: profile, light (and the user's saved level), focus, its own
windows closed, its wake lock and scratch files gone. It refuses to start on a charger, stops when one is
plugged in, and stops cleanly when the PIN lock comes up during a workload (keys into the lock would be PIN
attempts). A lock=off phase (the slumber arm of --ab slumber) runs without the wake lock, because slumber's
guard counts any agent hold as a blocker: its end is an alarm timer too, so the tablet wakes to end it, and
the coulomb counter read at its start and end brackets the suspends in between. A plan's @min_battery PCT
stops the run (and puts everything back) under PCT %; @dark on keeps the front light 0 at every wake and at
the end (his saved level as found) and leaves the workspace alone. Bluetooth's switches are put back after
each phase as they were before it. The method: docs/battery-tests.md.
MIT License, part of omarkable (https://github.com/peconi/omarkable).
"""
import ctypes
import fcntl
import hashlib
import json
import os
import re
import select
import shlex
import shutil
import signal
import struct
import subprocess
import sys
import threading
import time
import traceback

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import plan as planmod  # noqa: E402

LOCK = "omk-agent-battbench"
BAT = "class/power_supply/max1726x_battery"
FL = "class/backlight/rm_frontlight"
KBD = "class/backlight/rm_keyboard_backlight"
PEN = "class/power_supply/nfc-marker-battery"
MARKER_UNIT = "omarkable-marker.service"   # the Marker charger's rule awake (it moves the nfc switch)
WALL_TYPES = ("USB", "Mains", "USB_C", "USB_PD", "USB_DCP", "USB_CDP", "USB_ACA")
GAUGE_FIELDS = ("charge_now", "charge_counter", "capacity_hires", "capacity", "current_now", "current_avg",
                "voltage_now", "power_now", "power_avg")
TEXT = "the quick brown fox jumps over the lazy dog and keeps on running far away. "
KEYS = {"ESC": 1, "BACKSPACE": 14, "TAB": 15, "Q": 16, "W": 17, "E": 18, "R": 19, "T": 20, "Y": 21, "U": 22,
        "I": 23, "O": 24, "P": 25, "ENTER": 28, "LEFTCTRL": 29, "A": 30, "S": 31, "D": 32, "F": 33, "G": 34,
        "H": 35, "J": 36, "K": 37, "L": 38, "Z": 44, "X": 45, "C": 46, "V": 47, "B": 48, "N": 49, "M": 50,
        "COMMA": 51, "DOT": 52, "SPACE": 57, "PAGEUP": 104, "PAGEDOWN": 109, "RIGHT": 106, "LEFT": 105}
LOCKED_MODE = "omarkable-locked"
SAMPLE_S = 2.0      # the gauge logger's period
I2C_DEV, GAUGE_ADDR, QH, QL = "/dev/i2c-1", 0x36, 0x4D, 0x4E    # MAX17261 coulomb counter (plan.py)
I2C_SLAVE_FORCE, I2C_SMBUS = 0x0706, 0x0720
PAGE_PERIOD_S = planmod.PAGE_PERIOD_S
# A timer that fires while the tablet is suspended and resumes it: timerfd on CLOCK_BOOTTIME_ALARM (needs
# CAP_WAKE_ALARM: root), watched by epoll with EPOLLWAKEUP (CAP_BLOCK_SUSPEND), so the kernel holds a wakeup
# source from the fire until the next epoll_wait and the work after the fire is not cut by a new suspend.
CLOCK_BOOTTIME, CLOCK_BOOTTIME_ALARM = 7, 9
TFD_CLOEXEC, TFD_TIMER_ABSTIME = 0o2000000, 1
EPOLLIN, EPOLLWAKEUP = 0x001, 1 << 29


class _SmbusData(ctypes.Union):
    _fields_ = [("byte", ctypes.c_uint8), ("word", ctypes.c_uint16), ("block", ctypes.c_uint8 * 34)]


class _SmbusArgs(ctypes.Structure):
    _fields_ = [("read_write", ctypes.c_uint8), ("command", ctypes.c_uint8), ("size", ctypes.c_uint32),
                ("data", ctypes.POINTER(_SmbusData))]


def read_counter(dev=I2C_DEV, addr=GAUGE_ADDR):
    """The fuel gauge's coulomb counter QH:QL as one unsigned 32-bit number, or None. SMBus word READS only
    (the battery2 lane's gauge-regs.py): QH, QL, QH again, retried when QH moved in between."""
    try:
        fd = os.open(dev, os.O_RDWR)
    except OSError:
        return None
    try:
        fcntl.ioctl(fd, I2C_SLAVE_FORCE, addr)

        def word(reg):
            d = _SmbusData()
            fcntl.ioctl(fd, I2C_SMBUS, _SmbusArgs(1, reg, 3, ctypes.pointer(d)))  # READ, WORD_DATA
            return d.word
        for _ in range(3):
            h1, low, h2 = word(QH), word(QL), word(QH)
            if h1 == h2:
                return (h1 << 16) | low
        return None
    except OSError:
        return None
    finally:
        os.close(fd)


class Abort(Exception):
    pass


class _Timespec(ctypes.Structure):
    _fields_ = [("tv_sec", ctypes.c_long), ("tv_nsec", ctypes.c_long)]


class _Itimerspec(ctypes.Structure):
    _fields_ = [("it_interval", _Timespec), ("it_value", _Timespec)]


class AlarmTimer:
    """One CLOCK_BOOTTIME_ALARM timerfd: arm(AT) at an absolute CLOCK_BOOTTIME (now() + seconds), wait(T)
    True once it fired (the tablet resumed if it slept; the fd's wakeup source holds it awake until the next
    wait or close), False after T s awake (epoll's timeout does not count suspended time). libc, clock and
    epoll are the test's fakes on the computer."""

    def __init__(self, libc=None, clock=None, epoll=None):
        if libc is None:
            try:
                libc = ctypes.CDLL("libc.so.6", use_errno=True)
            except OSError:
                libc = ctypes.CDLL(None, use_errno=True)
        self.libc = libc
        self.now = clock or (lambda: time.clock_gettime(getattr(time, "CLOCK_BOOTTIME", CLOCK_BOOTTIME)))
        self.fd = libc.timerfd_create(CLOCK_BOOTTIME_ALARM, TFD_CLOEXEC)
        if self.fd < 0:
            raise OSError(ctypes.get_errno(), "timerfd_create(CLOCK_BOOTTIME_ALARM)")
        try:
            self.ep = epoll() if epoll else select.epoll()
            self.ep.register(self.fd, EPOLLIN | EPOLLWAKEUP)
        except Exception:
            os.close(self.fd)
            raise

    def arm(self, at):
        its = _Itimerspec()
        its.it_value.tv_sec = int(at)
        its.it_value.tv_nsec = int(round((at - int(at)) * 1e9)) % 1000000000
        if its.it_value.tv_sec <= 0 and its.it_value.tv_nsec == 0:
            its.it_value.tv_nsec = 1           # a zero it_value disarms: fire now instead
        if self.libc.timerfd_settime(self.fd, TFD_TIMER_ABSTIME, ctypes.byref(its), None) != 0:
            raise OSError(ctypes.get_errno(), "timerfd_settime")

    def wait(self, timeout):
        if not self.ep.poll(max(0.0, timeout)):
            return False
        try:
            os.read(self.fd, 8)
        except BlockingIOError:
            pass
        return True

    def close(self):
        for fn in (self.ep.close, lambda: os.close(self.fd)):
            try:
                fn()
            except OSError:
                pass


class Tablet:
    """What the runner reads and changes, rooted at SYSFS, RUN and PROC so the tests use a fake tree;
    CMD(argv, user, timeout) -> (rc, stdout, stderr) runs a command (as the session user when USER)."""

    def __init__(self, sysfs="/sys", run="/run/user/1000", proc="/proc", cmd=None, state="/var/lib/omarkable/state"):
        self.sysfs, self.run, self.proc, self.state = sysfs, run, proc, state
        self.cmd = cmd or real_cmd

    def path(self, rel):
        return os.path.join(self.sysfs, rel)

    def rd(self, rel, default="NA"):
        try:
            with open(self.path(rel)) as f:
                return f.read().strip()
        except OSError:
            return default

    def wr(self, rel, value):
        with open(self.path(rel), "w") as f:
            f.write(str(value))

    def user(self, *argv, timeout=90):
        return self.cmd(list(argv), True, timeout)

    def root(self, *argv, timeout=90):
        return self.cmd(list(argv), False, timeout)

    def counter(self):
        return read_counter()


def sway_env():
    """The live sway session's environment (the battery2 lane's asomk.sh), for commands run as omk."""
    pid = subprocess.run(["pgrep", "-x", "sway"], capture_output=True, text=True).stdout.split()
    env = {}
    if pid:
        try:
            with open("/proc/%s/environ" % pid[0], "rb") as f:
                for kv in f.read().split(b"\0"):
                    if b"=" in kv:
                        k, v = kv.split(b"=", 1)
                        env[k.decode(errors="replace")] = v.decode(errors="replace")
        except OSError:
            pass
    socks = sorted(p for p in os.listdir("/run/user/1000") if p.startswith("sway-ipc.") and p.endswith(".sock")) \
        if os.path.isdir("/run/user/1000") else []
    if socks:
        env["SWAYSOCK"] = "/run/user/1000/" + socks[0]
    env.update(WAYLAND_DISPLAY=env.get("WAYLAND_DISPLAY", "wayland-1"), XDG_RUNTIME_DIR="/run/user/1000")
    env.setdefault("PATH", "/usr/local/bin:/usr/bin")
    return env


def real_cmd(argv, user, timeout):
    try:
        if user:
            argv = ["setpriv", "--reuid=1000", "--regid=1000", "--init-groups", "--"] + argv
            p = subprocess.run(argv, capture_output=True, text=True, timeout=timeout, env=sway_env())
        else:
            p = subprocess.run(argv, capture_output=True, text=True, timeout=timeout)
        return p.returncode, p.stdout.strip(), p.stderr.strip()
    except subprocess.TimeoutExpired:
        return 124, "", "timeout"
    except OSError as e:
        return 127, "", str(e)


# ---- reading the tablet ----------------------------------------------------------------------------------
def plugged(t):
    base = t.path("class/power_supply")
    for n in sorted(os.listdir(base)) if os.path.isdir(base) else []:
        rel = "class/power_supply/" + n
        if t.rd(rel + "/type") in WALL_TYPES and t.rd(rel + "/online") == "1":
            return True
    return False


def battery_pct(t):
    """The gauge's whole percent, None when it cannot be read."""
    v = t.rd(BAT + "/capacity", "")
    return int(v) if v.strip().isdigit() else None


def wifi_linked(t):
    rc, out, err = t.root("iw", "dev", "wlan0", "link", timeout=15)
    return out.startswith("Connected")


def light_dark(t):
    """A dark run (plan @dark on): the front light 0 by its raw file only (omarkable-status light-set would save
    0 as his level); his saved level stays for his own next wake. Returns the level it found."""
    v = t.rd(FL + "/brightness", "0")
    if v.strip() not in ("", "0", "NA"):
        t.wr(FL + "/brightness", 0)
    return v


def status(t):
    rc, out, err = t.user("omarkable-display", "status", timeout=30)
    try:
        return json.loads(out)
    except ValueError:
        return {}


def sway_tree(t):
    rc, out, err = t.user("swaymsg", "-t", "get_tree", "-r", timeout=30)
    wins, focus = [], None

    def walk(n):
        nonlocal focus
        if n.get("app_id") or n.get("window_properties"):
            wins.append({"id": n.get("id"), "app_id": n.get("app_id") or ""})
            if n.get("focused"):
                focus = n.get("id")
        for c in n.get("nodes", []) + n.get("floating_nodes", []):
            walk(c)
    try:
        walk(json.loads(out))
    except ValueError:
        pass
    return wins, focus


def workspace(t):
    rc, out, err = t.user("swaymsg", "-t", "get_workspaces", "-r", timeout=30)
    try:
        return next((w["name"] for w in json.loads(out) if w.get("focused")), None)
    except (ValueError, TypeError):
        return None


def lock_up(t):
    """omarkable-lock's guard file: written while the PIN lock is up (a stat, cheap enough before each key)."""
    return os.path.exists(os.path.join(t.run, "omarkable-locked"))


def locked(t):
    if lock_up(t):
        return True
    rc, out, err = t.user("swaymsg", "-t", "get_binding_state", "-r", timeout=30)
    try:
        return json.loads(out).get("name") == LOCKED_MODE
    except (ValueError, AttributeError):
        return False


def rfkill(t, kind):
    base = t.path("class/rfkill")
    for n in sorted(os.listdir(base)) if os.path.isdir(base) else []:
        if t.rd("class/rfkill/%s/type" % n) == kind:
            return {"soft": t.rd("class/rfkill/%s/soft" % n), "hard": t.rd("class/rfkill/%s/hard" % n)}
    return None


def nfc_soft(t):
    """The Marker charger's (CTN730) rfkill soft file, relative to sysfs, or None."""
    base = t.path("class/rfkill")
    for n in sorted(os.listdir(base)) if os.path.isdir(base) else []:
        if t.rd("class/rfkill/%s/type" % n) == "nfc":
            return "class/rfkill/%s/soft" % n
    return None


def marker_active(t):
    rc, out, err = t.root("systemctl", "is-active", MARKER_UNIT, timeout=30)
    return out.strip() == "active"


def nfc_hold(t, want):
    """An nfc=off|on phase: the daemon stopped (its rule would move the switch), the switch blocked or not."""
    rel = nfc_soft(t)
    if rel is None:
        raise Abort("nfc=%s: no nfc rfkill switch" % want)
    rc, out, err = t.root("systemctl", "stop", MARKER_UNIT, timeout=60)
    if rc != 0 and marker_active(t):
        raise Abort("nfc=%s: could not stop %s (%s)" % (want, MARKER_UNIT, (err or out)[-80:]))
    t.wr(rel, "1" if want == "off" else "0")


def nfc_release(t, found):
    """The switch and the daemon as capture() found them (restore-as-found after an nfc= phase)."""
    rel = nfc_soft(t)
    if rel and found.get("pen_switch") in ("0", "1") and t.rd(rel) != found["pen_switch"]:
        t.wr(rel, found["pen_switch"])
    if found.get("marker_active") and not marker_active(t):
        t.root("systemctl", "start", MARKER_UNIT, timeout=60)


def light_user_path(t):
    return os.path.join(t.run, "omarkable-light-user")


def capture(t):
    """What the runner may change, as found: put back by restore()."""
    st = status(t)
    wins, focus = sway_tree(t)
    try:
        with open(light_user_path(t)) as f:
            lu = f.read()
    except OSError:
        lu = None
    pen = rfkill(t, "nfc")
    return {"profile": st.get("profile"), "light": int(t.rd(FL + "/brightness", "0") or 0), "light_user": lu,
            "pen_switch": pen["soft"] if pen else None,
            "workspace": workspace(t), "focus": focus, "windows": [w["id"] for w in wins],
            "wake_net": st.get("wake_net"), "autosleep": st.get("autosleep"), "level": st.get("level"),
            "locked": locked(t), "wake_lock": t.rd("power/wake_lock", "").split(),
            "marker_active": marker_active(t), "bt_closed": bt_closed_now(t), "bt_switches": bt_switches(t)}


def snapshot(t):
    """Battery, pen, radios and temperature now (no network names: only whether Wi-Fi is connected)."""
    b = {k: t.rd(BAT + "/" + k) for k in ("status", "capacity", "capacity_hires", "charge_now", "charge_full",
                                          "voltage_now", "current_now", "temp", "cycle_count")}
    try:
        b["temp_c"] = int(b.pop("temp")) / 10.0
    except ValueError:
        b["temp_c"] = None
    rc, out, err = t.root("iw", "dev", "wlan0", "link", timeout=15)
    rc2, ps, err2 = t.root("iw", "dev", "wlan0", "get", "power_save", timeout=15)
    return {"battery": b, "plugged": plugged(t),
            "pen": {"online": t.rd(PEN + "/online"), "status": t.rd(PEN + "/status"),
                    "capacity": t.rd(PEN + "/capacity"), "charger_rfkill": rfkill(t, "nfc")},
            "wifi": {"rfkill": rfkill(t, "wlan"), "connected": out.startswith("Connected"),
                     "power_save": ps.split(":")[-1].strip() if ps else None},
            "bluetooth": {"rfkill": rfkill(t, "bluetooth")}, "light": t.rd(FL + "/brightness"),
            "keyboard_light": t.rd(KBD + "/brightness"), "uptime_s": int(float(read_proc(t, "uptime", "0").split()[0]))}


def bridge_features(t):
    """The bridge's own switches as it runs them (its status file's features= line: name -> 0|1), beside
    features() (session.conf), so a run shows a switch that was saved but never reached the bridge."""
    bridge = {}
    try:
        with open(os.path.join(t.run, "omarkable-panel.status")) as f:
            for line in f:
                if line.startswith("features="):
                    for w in line.split("=", 1)[1].split():
                        k, _, v = w.partition("=")
                        if v in ("0", "1"):
                            bridge[k.upper().replace("-", "_")] = int(v)
    except OSError:
        pass
    return bridge


def read_proc(t, rel, default=""):
    try:
        with open(os.path.join(t.proc, rel)) as f:
            return f.read()
    except OSError:
        return default


# ---- changing it -----------------------------------------------------------------------------------------
def set_profile(t, name):
    rc, out, err = t.user("omarkable-display", "profile", name, timeout=120)
    return rc == 0


def set_light(t, raw):
    """The product's own control (omarkable-status light-set PERCENT), then the exact raw level."""
    mx = int(t.rd(FL + "/max_brightness", "2047") or 2047)
    t.user("omarkable-status", "light-set", str(int(round(raw * 100.0 / mx))), timeout=30)
    if t.rd(FL + "/brightness") != str(raw):
        t.wr(FL + "/brightness", raw)


# The sleep helper's developer file (omarkable-settings-root, WIFI_PS_DEV): the Wi-Fi power save a Wake-on-LAN
# sleep uses instead of on. A sleep phase with wifi_ps=on|off writes it and removes it after the sleep.
DEV_WIFI_PS = os.environ.get("OMK_WIFI_PS_DEV", "/run/omarkable/dev-wifi-ps-sleep")


def dev_wifi_ps(value):
    """VALUE on or off: write the developer file; None: remove it."""
    if value is None:
        if os.path.exists(DEV_WIFI_PS):
            os.remove(DEV_WIFI_PS)
        return
    os.makedirs(os.path.dirname(DEV_WIFI_PS), exist_ok=True)
    with open(DEV_WIFI_PS + ".new", "w") as f:
        f.write(value + "\n")
    os.replace(DEV_WIFI_PS + ".new", DEV_WIFI_PS)


# The sleep gap hooks (plan.SLEEP_HOOKS; lane sleepgap2): developer files the product's sleep reads only while
# they exist (omarkable-settings-root dev-bt-sleep, omarkable-display dev-wakenet-sleep and dev-kblight-sleep;
# the runner runs as root, so they are root's, as the product requires). Written for a sleep, removed after it
# and by restore().
DEV_SLEEP_HOOKS = {"bt": os.environ.get("OMK_BT_SLEEP_DEV", "/run/omarkable/dev-bt-sleep"),
                   "wakenet": os.environ.get("OMK_WAKENET_SLEEP_DEV", "/run/omarkable/dev-wakenet-sleep"),
                   "kblight": os.environ.get("OMK_KBLIGHT_SLEEP_DEV", "/run/omarkable/dev-kblight-sleep")}


def dev_sleep_hooks(ph):
    """The phase PH's non-product hook values written to their files; PH None: every hook file removed.
    Returns the names written."""
    done = []
    for k, path in sorted(DEV_SLEEP_HOOKS.items()):
        v = None if ph is None else ph.get(k, "product")
        if v in (None, "product"):
            if os.path.exists(path):
                os.remove(path)
            continue
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path + ".new", "w") as f:
            f.write(v + "\n")
        os.replace(path + ".new", path)
        done.append(k)
    return done


# btclosed=0|1 (plan.BT_CLOSED; lane btclosed, plans/btclosed.plan): omarkable kernel omk9's btnxpuart parameter
# omk_sleep_closed (kernel patch 0012; the product's switch is bt-sleep-closed) written by the runner (root) for
# the phase. Then one Bluetooth power cycle while every Bluetooth switch is soft-blocked (as the owner has it):
# unblock, btmgmt power on, block again, so the closed core follows the value: 1 = put to sleep at the close, 0 =
# the power on wakes a core left asleep and the close leaves it awake (every kernel before omk9). Bluetooth he has
# on is left alone (an open controller runs the driver's own power save). The value found is written back after
# the phase and by restore(), without a cycle: a core asleep then stays asleep until its next power on wakes it.
BT_CLOSED_PARAM = "module/btnxpuart/parameters/omk_sleep_closed"


def bt_closed_now(t):
    """The kernel's omk_sleep_closed (Y or N), None on a kernel without it (omk8) or without btnxpuart."""
    v = t.rd(BT_CLOSED_PARAM, None)
    if v is None:
        return None
    return "Y" if v.strip() in ("Y", "y", "1") else "N"


def bt_closed_put(t, value):
    """Write Y or N (the value found) back when it differs; None (no parameter) does nothing."""
    if value in ("Y", "N") and bt_closed_now(t) != value:
        t.wr(BT_CLOSED_PARAM, value)


def bt_switches(t):
    """Every Bluetooth rfkill switch's soft state ({name: "0"|"1"}), as found (btclosed= unblocks them for its
    cycle; restore() puts them back)."""
    base = t.path("class/rfkill")
    names = sorted(os.listdir(base)) if os.path.isdir(base) else []
    return {n: t.rd("class/rfkill/%s/soft" % n) for n in names if t.rd("class/rfkill/%s/type" % n) == "bluetooth"}


def bt_switches_put(t, found):
    for n, v in sorted((found or {}).items()):
        if v in ("0", "1") and t.rd("class/rfkill/%s/soft" % n, None) not in (None, v):
            t.wr("class/rfkill/%s/soft" % n, v)


def bt_hci_index(t):
    base = t.path("class/bluetooth")
    names = sorted(n for n in os.listdir(base) if re.fullmatch(r"hci\d+", n)) if os.path.isdir(base) else []
    return names[0][3:] if names else "0"


def bt_closed_set(t, want):
    """btclosed=WANT for a phase: the parameter, then the power cycle of a blocked controller (see above).
    Returns what it did: want, now (the parameter after the write), cycle, back (the switches after), ps (the
    driver's ps_state lines during the cycle)."""
    t.wr(BT_CLOSED_PARAM, "Y" if want == "1" else "N")
    rec = {"want": want, "now": bt_closed_now(t)}
    base = t.path("class/rfkill")
    rf = [n for n in sorted(os.listdir(base)) if t.rd("class/rfkill/%s/type" % n) == "bluetooth"] \
        if os.path.isdir(base) else []
    if not rf:
        rec["cycle"] = "skipped: no bluetooth switch"
        return rec
    if any(t.rd("class/rfkill/%s/soft" % n) != "1" for n in rf):
        rec["cycle"] = "skipped: bluetooth not blocked (an open controller keeps the driver's own power save)"
        return rec
    t0 = time.time()
    try:
        for n in rf:
            t.wr("class/rfkill/%s/soft" % n, "0")
        ok = False
        for _ in range(3):   # the controller's index may take a moment to come back after the unblock
            rc, out, err = t.root("btmgmt", "--index", bt_hci_index(t), "power", "on", timeout=30)
            tail = out.rsplit("settings:", 1)
            if rc == 0 and len(tail) == 2 and "powered" in tail[1].split():
                ok = True
                break
            time.sleep(1)
        rec["cycle"] = "powered on" if ok else "unblocked, power on failed"
    finally:
        for n in rf:   # each switch on its own, once more after a failed write; restore() puts them back too
            for i in range(2):
                try:
                    t.wr("class/rfkill/%s/soft" % n, "1")
                    break
                except OSError:
                    if i == 0:
                        time.sleep(1)
        rec["back"] = ",".join(t.rd("class/rfkill/%s/soft" % n) for n in rf)
    time.sleep(2)            # the close's ps_state line
    rc, out, err = t.root("journalctl", "-k", "-o", "short-unix", "--no-pager", "--since", "@%d" % int(t0 - 1),
                          timeout=60)
    rec["ps"] = [ln.split(": ", 2)[-1].strip()[:120] for ln in out.splitlines()
                 if "ps_state" in ln or "sleeping while closed" in ln][:10]
    return rec


def wake_page(out):
    """The page a test sleep's wake left up, from the display daemon's answer (its state, the last line of
    `omarkable-display sleep SECS`): "sleeping" when the daemon kept the Sleeping page (the test alarm's dark
    wake, benchsleeppage), "lock" when the wake drew the lock screen (an older daemon, or the owner's wake),
    None when the answer says nothing (no answer, no sleep record)."""
    try:
        st = json.loads((out or "").strip().splitlines()[-1])
    except (ValueError, IndexError):
        return None
    ls = st.get("last_sleep") if isinstance(st, dict) else None
    if not isinstance(ls, dict) or not ls:
        return None
    return "sleeping" if ls.get("page") == "sleeping" else "lock"


def take_lock(t, secs):
    t.wr("power/wake_lock", "%s %d" % (LOCK, int(secs * 1e9)))


def drop_lock(t):
    if LOCK in t.rd("power/wake_lock", "").split():
        t.wr("power/wake_unlock", LOCK)


# omarkable-display's DEFAULT_ON (test_battbench checks the two agree): on while session.conf has no line,
# for when the daemon cannot say (defaultson)
FEATURE_DEFAULT_ON = ("OMK_FEAT_DRAW_ONCE", "OMK_FEAT_FLASH_ON_VIEW", "OMK_FEAT_DIRECT_INK", "OMK_FEAT_OSK_DARK",
                      "OMK_FEAT_OSK_COMPACT", "OMK_FEAT_OSK_LAYOUT", "OMK_FEAT_OSK_SHORTCUTS",
                      "OMK_FEAT_OSK_LONGPRESS", "OMK_FEAT_OSK_OVERLAY")


def feature_conf_key(name):
    k = name.upper().replace("-", "_")
    return k if k.startswith("OMK_FEAT_") else "OMK_FEAT_" + k


def switch_value(t, sw):
    """The A/B switch's value now: a developer switch from session.conf (absent: the daemon's status, which
    gives its default; a name the tablet does not list is None), a display setting from omarkable-display status (None when it does not report it)."""
    if sw["kind"] == "feature":
        key = feature_conf_key(sw["key"])
        conf = features(t)
        if key in conf:
            return conf[key]
        listed = status(t).get("features")
        if isinstance(listed, dict) and listed and key not in listed:
            return None
        return (listed or {}).get(key, "on" if key in FEATURE_DEFAULT_ON else "off")
    v = status(t).get(sw["key"].replace("-", "_"))
    return None if v is None else str(v)


def set_switch(t, sw, value):
    if sw["kind"] == "feature":
        rc, out, err = t.user("omarkable-display", "feature", value, sw["key"], timeout=60)
    else:
        rc, out, err = t.user("omarkable-display", sw["key"], value, timeout=60)
    if rc != 0:
        raise Abort("%s %s %s failed: %s" % (sw["kind"], sw["key"], value, (out + err)[-120:]))


def put_switch_back(t, sw):
    if switch_value(t, sw) != sw["found"]:
        set_switch(t, sw, sw["found"])
        if switch_value(t, sw) != sw["found"]:
            raise RuntimeError("%s still %s" % (sw["key"], switch_value(t, sw)))


def restore(t, found, ctx):
    """Put back what capture() found; each step on its own so one failure does not stop the rest."""
    done = []

    def step(name, fn):
        try:
            fn()
            done.append((name, "ok"))
        except Exception as e:     # noqa: BLE001 - restore must go on
            done.append((name, "failed: %s" % e))
    for wid in list(ctx.get("windows", [])):
        step("close window %s" % wid, lambda wid=wid: close_window(t, wid))
    if found.get("ab_switch"):
        sw = found["ab_switch"]
        step("switch %s %s" % (sw["key"], sw["found"]), lambda: put_switch_back(t, sw))
    if found.get("profile") and status(t).get("profile") != found["profile"]:
        step("profile " + found["profile"], lambda: set_profile(t, found["profile"]) or None)
    if ctx.get("dark"):
        step("light 0 (dark run; his saved level as found)", lambda: light_dark(t) and None)
    else:
        step("light %s" % found.get("light"), lambda: set_light(t, found["light"]))

    def put_user_level():
        p = light_user_path(t)
        if found.get("light_user") is None:
            if os.path.exists(p):
                os.remove(p)
        else:
            with open(p + ".new", "w") as f:
                f.write(found["light_user"])
            os.replace(p + ".new", p)
    step("saved light level", put_user_level)
    if found.get("workspace") and ctx.get("ws_moved", True):
        step("workspace", lambda: t.user("swaymsg", "workspace %s" % found["workspace"], timeout=30))
    if found.get("focus") and ctx.get("ws_moved", True):
        step("focus", lambda: t.user("swaymsg", "[con_id=%s] focus" % found["focus"], timeout=30))
    if found.get("pen_switch") in ("0", "1"):
        def put_pen_switch():
            base = t.path("class/rfkill")
            for n in sorted(os.listdir(base)) if os.path.isdir(base) else []:
                rel = "class/rfkill/%s/soft" % n
                if t.rd("class/rfkill/%s/type" % n) == "nfc" and t.rd(rel) != found["pen_switch"]:
                    t.wr(rel, found["pen_switch"])
        step("pen charger switch", put_pen_switch)
    if found.get("marker_active"):
        step(MARKER_UNIT, lambda: nfc_release(t, found))
    step("wifi power save developer file", lambda: dev_wifi_ps(None))
    step("sleep gap developer files", lambda: dev_sleep_hooks(None) and None)
    if found.get("bt_closed") in ("Y", "N"):
        step("btnxpuart omk_sleep_closed %s" % found["bt_closed"], lambda: bt_closed_put(t, found["bt_closed"]))
    if found.get("bt_switches"):
        step("bluetooth switch", lambda: bt_switches_put(t, found["bt_switches"]))
    if LOCK not in found.get("wake_lock", []):
        step("wake lock", lambda: drop_lock(t))
    for p in ctx.get("scratch", []):
        step("scratch", lambda p=p: shutil.rmtree(p) if os.path.isdir(p) else (os.path.exists(p) and os.remove(p)))
    for mod in ctx.get("modules", []):
        step("module %s unloaded" % mod, lambda mod=mod: t.root("modprobe", "-r", mod, timeout=30))
    return done


WIFI_WAIT_S = 90     # the longest wait for the Wi-Fi link before a Wake-on-LAN sleep
PHASE_OVERHEAD_S = 240   # @max_hours: a phase's time beyond its settle and measure (the Wi-Fi wait, the sleep path)


def end_check(t):
    """What the run leaves (the morning's check): the light, the hook files, the kernel's and the radio's
    Bluetooth switches, Wake on LAN, the product switch bt-sleep-closed, agent wake locks, the lock screen."""
    return {"light": t.rd(FL + "/brightness"), "light_user": (read_text(light_user_path(t)) or "").strip() or None,
            "hooks": sorted(k for k, p in DEV_SLEEP_HOOKS.items() if os.path.exists(p))
            + (["wifi_ps"] if os.path.exists(DEV_WIFI_PS) else []),
            "bt_closed": bt_closed_now(t), "bt_switches": bt_switches(t),
            "wake_net": status(t).get("wake_net"), "bt_sleep_closed": features(t).get("OMK_FEAT_BT_SLEEP_CLOSED"),
            "agent_locks": [x for x in t.rd("power/wake_lock", "").split() if x.startswith("omk-agent")],
            "locked": locked(t)}


def read_text(path):
    try:
        with open(path) as f:
            return f.read()
    except OSError:
        return None


def close_window(t, wid):
    t.user("swaymsg", "[con_id=%s] kill" % wid, timeout=30)
    for _ in range(20):
        wins, _f = sway_tree(t)
        if wid not in [w["id"] for w in wins]:
            return
        time.sleep(1)
    raise RuntimeError("window %s still open" % wid)


# ---- the run ---------------------------------------------------------------------------------------------
STARTER_EPUB = "/usr/local/share/omarkable/books/Pride and Prejudice - Jane Austen.epub"
KO_CONF = "/home/omk/.config/koreader"
KO_SEED = ("settings.reader.lua", "defaults.custom.lua", "settings/statistics.sqlite3")
OSK = "wvkbd-mobintl"


def ci95_iid(mw):
    import math
    import statistics
    if len(mw) < 2:
        return 1e9
    return 1.96 * statistics.stdev(mw) / math.sqrt(len(mw))


class Run:
    def __init__(self, t, plan, out, sha="", books=None, osk_shown=False):
        self.t, self.plan, self.out, self.sha = t, plan, out, sha
        self.books = dict(books or {})
        if not self.books.get("epub") and os.path.exists(STARTER_EPUB):
            self.books["epub"] = STARTER_EPUB
        self.osk_shown = osk_shown
        self.ctx = {"windows": [], "scratch": [os.path.join(out, "scratch")], "dark": bool(plan.get("dark"))}
        self.floor = plan.get("min_battery")     # @min_battery: stop and put everything back under it
        self.deadline = None                     # @max_hours: set at the start
        self.found = {}
        self.app = None
        self.profile = None
        self.stop_log = threading.Event()
        self.restoring = False
        self.locked = threading.Event()
        self.kbd = NoKbd()
        ab = plan.get("ab") or {}
        self.switch = ab if ab.get("kind") in ("feature", "display") else None
        self.switch_now = None
        self.lock_secs = 6 * 3600
        self.bt_rec = None          # btclosed=: what bt_closed_set did for the phase running now

    def f(self, name):
        return os.path.join(self.out, name)

    def evt(self, *words):
        with open(self.f("events.log"), "a") as fh:
            fh.write("%.3f %s\n" % (time.time(), " ".join(str(w) for w in words)))

    def record(self, rec):
        if self.bt_rec is not None:    # btclosed= of the phase being recorded
            rec = dict(rec, btclosed=self.bt_rec["want"], bt_closed=self.bt_rec)
        with open(self.f("phases.jsonl"), "a") as fh:
            fh.write(json.dumps(rec, sort_keys=True) + "\n")

    def state(self, text):
        with open(self.f("state.new"), "w") as fh:
            fh.write("%s %d %s\n" % (time.strftime("%Y-%m-%dT%H:%M:%S"), os.getpid(), text))
        os.replace(self.f("state.new"), self.f("state"))

    def logger(self):
        """The battery2 lane's gauge.log: every 2 s, the gauge, the light and whether a charger is online."""
        t = self.t
        with open(self.f("gauge.log"), "a", buffering=1) as fh:
            fh.write("# epoch " + " ".join(GAUGE_FIELDS) + " temp light charger_online qhql\n")
            while not self.stop_log.is_set():
                t0 = time.time()
                vals = [t.rd(BAT + "/" + x) for x in GAUGE_FIELDS + ("temp",)]
                c = t.counter()
                fh.write("%.3f %s %s %s %s\n" % (t0, " ".join(vals), t.rd(FL + "/brightness"),
                                                 "1" if plugged(t) else "0", "NA" if c is None else c))
                self.stop_log.wait(max(SAMPLE_S / 10, SAMPLE_S - (time.time() - t0)))

    def samples(self, t0, t1=None):
        mw = []
        try:
            with open(self.f("gauge.log")) as fh:
                for line in fh:
                    w = line.split()
                    if line.startswith("#") or len(w) < 8:
                        continue
                    try:
                        ts = float(w[0])
                        if ts >= t0 and (t1 is None or ts <= t1):
                            mw.append(-int(w[5]) * int(w[7]) / 1e9)
                    except ValueError:
                        pass
        except OSError:
            pass
        return mw

    def check(self, work):
        if work and locked(self.t):
            self.locked.set()
            raise Abort("the PIN lock came up during a workload")
        if plugged(self.t):
            raise Abort("plugged in")
        self.check_floor()

    def check_floor(self):
        pct = battery_pct(self.t) if self.floor else None
        if pct is not None and pct < self.floor:
            raise Abort("battery %d %% is under the plan's floor of %d %%" % (pct, self.floor))

    def ensure_profile(self, name):
        if self.profile != name:
            set_profile(self.t, name)
            self.profile = name
            self.evt("profile", name)

    def phase(self, ph):
        """Settle with the workload running, then measure at least MEASURE s and stop once the 95 % interval
        is within target_mw, or at max (the battery2 lane's rule). Every 4 s: the PIN lock, a charger."""
        t = self.t
        work = ph["workload"]
        if ph.get("ab") and self.switch and self.switch_now != ph["ab"]["value"]:
            set_switch(t, self.switch, ph["ab"]["value"])     # the arm's value, then the settle
            self.switch_now = ph["ab"]["value"]
            self.evt("switch", self.switch["key"], self.switch_now)
        self.ensure_profile(ph["profile"])
        if self.ctx["dark"]:
            light_dark(t)          # @dark: every phase at 0 (the parser checks), never through light-set
        else:
            set_light(t, ph["light"])
        self.ensure_app(work)
        busy = work != "none"
        stop, st = threading.Event(), {"n": 0, "lat": [], "period": ph.get("period", PAGE_PERIOD_S)}
        self.locked.clear()
        th = None
        if busy:
            fn = {"typing": self.typing, "epub": self.pages, "pdf": self.pages}[work]
            th = threading.Thread(target=fn, args=(stop, st), daemon=True)
        if busy and locked(t):
            raise Abort("the PIN lock is up before %s" % ph["name"])
        if ph.get("nfc"):
            nfc_hold(t, ph["nfc"])
            self.evt("nfc", ph["nfc"], "%s stopped" % MARKER_UNIT)
        # lock=off (the slumber arm): no agent hold for the phase, so slumber's guard may suspend the tablet;
        # the phase's ends are alarms (they resume it), its waits do not wake it (epoll's timeout is awake time)
        free = ph.get("lock") == "off"
        alarm = None
        t_settle = time.time()
        if free:
            alarm = AlarmTimer()
            alarm.arm(alarm.now() + ph["settle"])
            drop_lock(t)
            self.evt("wake lock", "released", ph["name"])
        nap = (lambda s: alarm.wait(s)) if free else time.sleep
        if th:
            th.start()
        try:
            end = t_settle + ph["settle"]
            while time.time() < end:
                nap(min(4.0, max(0.0, end - time.time())))
                self.check(busy)
            st["n"], st["lat"] = 0, []
            pc0 = panel_counters(t)
            c0 = t.counter()
            t0 = time.time()
            if free:
                alarm.arm(alarm.now() + ph["measure"])
            lk0 = locked(t)
            while True:
                fired = nap(2)
                el = time.time() - t0
                if int(el) % 4 < 2:
                    self.check(busy)
                if free and fired:      # the measure end alarm: re-arming reset an unread settle expiry
                    break
                if el < ph["measure"]:
                    continue
                if free or el >= ph.get("max", ph["measure"]) or ci95_iid(self.samples(t0)) <= ph.get(
                        "target_mw", 10):
                    break
            c1 = t.counter()
            t1, n, lat = time.time(), st["n"], list(st["lat"])
            pc1 = panel_counters(t)
            nfc_end = t.rd(nfc_soft(t)) if ph.get("nfc") and nfc_soft(t) else None
        finally:
            if free:
                take_lock(t, self.lock_secs)     # before anything else: the alarm's wakeup source still holds
                self.evt("wake lock", "held", ph["name"])
                alarm.close()
            stop.set()
            if th:
                th.join(timeout=15)
            if ph.get("nfc"):
                nfc_release(t, self.found)
                self.evt("nfc", "as found", self.found.get("pen_switch"))
        rec = {"name": ph["name"], "profile": ph["profile"], "light_value": ph["light"], "workload": work,
               "settle": ph["settle"], "min": ph["measure"], "max": ph.get("max", ph["measure"]),
               "t_settle": t_settle, "t_start": t0, "t_end": t1, "measure_s": round(t1 - t0, 1), "actions": n,
               "latency": lat, "panel": {k: pc1.get(k, 0) - pc0.get(k, 0) for k in pc1},
               "locked_start": lk0, "locked_end": locked(t), "wake_lock": "released" if free else "held"}
        if work in ("epub", "pdf"):
            rec["period"] = st["period"]
        if free:
            rec["suspends"] = t.rd("power/suspend_stats/success", "NA")
            rec["agent_locks"] = [x for x in t.rd("power/wake_lock", "").split() if x.startswith("omk-agent")
                                  and x != LOCK]
        if c0 is not None and c1 is not None:
            rec["qhql"] = [[t0, c0], [t1, c1]]          # the measure: the coulomb counter's delta
        if ph.get("ab"):
            rec["ab"] = dict(ph["ab"])
        if ph.get("nfc"):
            rec["nfc"] = {"want": ph["nfc"], "soft_end": nfc_end, "pen": {k: t.rd(PEN + "/" + k) for k in (
                "online", "present", "status", "capacity")}}
        if work == "typing":
            rec["typing_probe"] = self.probe()
        self.record(rec)
        self.evt("phase", ph["name"], "actions=%d" % n, "s=%.0f" % (t1 - t0))

    # -- apps (workspace 9; KOReader with its own config seeded from his, so his settings, history and reading
    #    positions are never touched and it renders with his defaults)
    def ensure_app(self, work):
        want = {"typing": "omawrite", "epub": "epub", "pdf": "pdf"}.get(work)
        if self.app and self.app[0] == want:
            return
        self.close_app()
        if not want:
            return
        if locked(self.t):
            raise Abort("the PIN lock is up: workloads need the tablet unlocked")
        scratch = self.f("scratch")
        os.makedirs(os.path.join(scratch, "w"), exist_ok=True)
        os.makedirs(os.path.join(scratch, "xdg", "koreader", "settings"), exist_ok=True)
        if want == "omawrite":
            open(os.path.join(scratch, "w", "scratch.md"), "a").close()
            cmd, pat, wait = "omawrite %s" % shlex.quote(os.path.join(scratch, "w", "scratch.md")), "omawrite", 40
        else:
            book = self.books.get(want)
            if not book or not os.path.exists(book):
                raise Abort("no %s book for the %s workload (run.sh --%s FILE)" % (want, want, want))
            for rel in KO_SEED:
                src = os.path.join(KO_CONF, rel)
                if os.path.isfile(src):
                    shutil.copy2(src, os.path.join(scratch, "xdg", "koreader", rel))
            cmd, pat, wait = "env XDG_CONFIG_HOME=%s koreader %s" % (
                shlex.quote(os.path.join(scratch, "xdg")), shlex.quote(book)), "koreader", 40
        for d, dirs, files in os.walk(scratch):     # omawrite and KOReader run as omk
            for p in [d] + [os.path.join(d, x) for x in files]:
                try:
                    os.chown(p, 1000, 1000)
                except OSError:
                    pass
        before = [w["id"] for w in sway_tree(self.t)[0]]
        self.t.user("swaymsg", "workspace 9", timeout=30)
        time.sleep(1)
        self.t.user("swaymsg", "exec " + cmd, timeout=30)
        t0 = time.time()
        while time.time() - t0 < wait:
            new = [w for w in sway_tree(self.t)[0] if w["id"] not in before and pat in w["app_id"].lower()]
            if new:
                wid = new[0]["id"]
                self.ctx["windows"].append(wid)
                self.app = (want, wid)
                self.evt("opened", want, "window", wid, "after", round(time.time() - t0, 1))
                time.sleep(4 if want == "omawrite" else 10)
                self.t.user("swaymsg", "[con_id=%s] focus" % wid, timeout=30)
                return
            time.sleep(1)
        raise Abort("%s did not open" % want)

    def close_app(self):
        if not self.app:
            return
        want, wid = self.app
        if want == "omawrite" and not locked(self.t):
            self.kbd.chord("LEFTCTRL", "S")
            time.sleep(2)
        close_window(self.t, wid)      # the window's close: KOReader saves and exits by its own path
        self.ctx["windows"].remove(wid)
        self.app = None
        self.evt("closed", want)

    # -- workloads (the battery2 lane's: 5 keys a second, ENTER after each sentence; a page every 10 s, each
    #    turn after up to 3 s of waiting for a quiet panel)
    def typing(self, stop, st):
        i, nxt = 0, time.time()
        while not stop.is_set() and not self.locked.is_set():
            if lock_up(self.t):         # not one key into the PIN lock: they would be PIN attempts
                self.locked.set()
                return
            self.kbd.tap(char_key(TEXT[i % len(TEXT)]))
            st["n"] += 1
            i += 1
            if i % len(TEXT) == 0:
                nxt += 0.2
                time.sleep(max(0, nxt - time.time()))
                if locked(self.t):      # never an ENTER into the PIN lock
                    self.locked.set()
                    return
                self.kbd.tap("ENTER")
                st["n"] += 1
            nxt += 0.2
            time.sleep(max(0, nxt - time.time()))

    def pages(self, stop, st):
        """A page every st["period"] s on a CLOCK_BOOTTIME_ALARM grid: on time also while the tablet slumbers
        (the alarm resumes it and its wakeup source holds it awake through the turn and the frame times); a
        turn that ran past the next slot skips to the slot after it."""
        key = os.environ.get("OMK_BENCH_PAGEKEY", "PAGEDOWN")
        period = float(st.get("period") or PAGE_PERIOD_S)
        at = AlarmTimer()
        try:
            nxt = at.now()
            while not stop.is_set() and not self.locked.is_set():
                at.arm(nxt)
                while not at.wait(1.0):
                    if stop.is_set() or self.locked.is_set():
                        return
                woke = at.now()
                if stop.is_set():
                    return
                quiet = wait_quiet(self.t, 0.3, 3.0)
                if lock_up(self.t):
                    self.locked.set()
                    return
                t0 = time.time()
                self.kbd.tap(key)
                st["n"] += 1
                st["lat"].append({"quiet_before": quiet, "late_s": round(woke - nxt, 3),
                                  "runs": burst(self.t, t0, window=6.0, quiet=1.2)})
                nxt += period
                while nxt < at.now() + 1.0:
                    nxt += period
        finally:
            at.close()

    def probe(self, n=5):
        """Key latency after the phase (not in its energy): one key after a quiet panel, 5 times."""
        out = []
        time.sleep(2)
        for k in range(n):
            if locked(self.t):
                raise Abort("the PIN lock came up during the key probe")
            quiet = wait_quiet(self.t, 0.6, 8.0)
            t0 = time.time()
            self.kbd.tap(char_key("abcde"[k]))
            out.append({"quiet_before": quiet, "runs": burst(self.t, t0, window=3.0, quiet=0.5)})
        return out

    # -- sleep: the product's own sleep with an RTC wake after SECS; pen=product leaves the Marker's charger
    #    to the product's Settings, pen=off blocks its switch for the sleep, pen=on puts it back on as soon as
    #    the sleep's guard blocks it (before the kernel suspends)
    def sleep(self, ph):
        t = self.t
        self.close_app()
        self.ensure_profile(ph["profile"])
        secs = ph["measure"]
        c0 = t.rd("power/suspend_stats/success", "0")
        rf = next((n for n in sorted(os.listdir(t.path("class/rfkill"))) if t.rd("class/rfkill/%s/type" % n) == "nfc"),
                  None) if os.path.isdir(t.path("class/rfkill")) else None
        rewrites, done = [], threading.Event()

        def keep_pen_charger_on():
            while not done.is_set():
                if t.rd("class/rfkill/%s/soft" % rf) == "1":
                    try:
                        t.wr("class/rfkill/%s/soft" % rf, "0")
                        rewrites.append(time.time())
                    except OSError:
                        pass
                done.wait(0.02)
        forced_off = False
        if ph["pen"] == "off" and rf and t.rd("class/rfkill/%s/soft" % rf) == "0":
            t.wr("class/rfkill/%s/soft" % rf, "1")      # back to 0 after the wake (and by restore())
            forced_off = True
        link = None
        if ph.get("wakenet", "product") != "off" and self.found.get("wifi_connected"):
            # Wake on LAN arms only while the radio is associated: after a wakenet=off sleep (both drivers out
            # and back) it may still be re-associating; a sleep without the link would measure no Wake on LAN
            link = {"tries": 0, "connected": False}
            t_l = time.time()
            while True:
                link["tries"] += 1
                if wifi_linked(t):
                    link["connected"] = True
                    break
                if time.time() - t_l > WIFI_WAIT_S:
                    break
                time.sleep(3)
            link["waited_s"] = round(time.time() - t_l, 1)
        drop_lock(t)    # an agent's hold would arm Wake on LAN by itself; the sleep follows his setting
        wps = ph.get("wifi_ps", "product")
        if wps in ("on", "off"):
            dev_wifi_ps(wps)   # the A/B's Wi-Fi power save for this sleep (removed below and by restore())
        hooks = {k: ph.get(k, "product") for k in sorted(DEV_SLEEP_HOOKS)}
        dev_sleep_hooks(ph)    # the sleep gap hooks for this sleep (removed below and by restore())
        t_s = time.time()
        self.evt("sleep", ph["name"], "pen=%s" % ph["pen"], "wifi_ps=%s" % wps,
                 *["%s=%s" % kv for kv in hooks.items() if kv[1] != "product"] + ["secs=%d" % secs])
        w = None
        if ph["pen"] == "on" and rf:
            w = threading.Thread(target=keep_pen_charger_on, daemon=True)
            w.start()
        try:
            rc, out, err = t.user("omarkable-display", "sleep", str(secs), timeout=secs + 900)
            lit = t.rd(FL + "/brightness", "NA")    # right at the answer: the wake's light
            page = wake_page(out)    # the test alarm's wake is dark: the Sleeping page stays, no lock drawn
            if self.ctx["dark"] and lit.strip() not in ("0", "NA", ""):
                light_dark(t)
                self.evt("light", "came back at %s after the wake: 0 again (dark run)" % lit)
            while True:
                if plugged(t):
                    raise Abort("plugged in")
                now = time.time()
                if now >= t_s + secs and t.rd("power/suspend_stats/success", "0") != c0:
                    break
                if now > t_s + secs + 1800:
                    raise Abort("%s: no suspend happened (%s)" % (ph["name"], (out + err)[-120:]))
                time.sleep(2)
        finally:
            done.set()
            if w:
                w.join(timeout=5)
            if forced_off:
                t.wr("class/rfkill/%s/soft" % rf, "0")
            if wps in ("on", "off"):
                dev_wifi_ps(None)
            dev_sleep_hooks(None)
            take_lock(t, 6 * 3600)
        time.sleep(10)          # gauge samples after the wake
        rc, out, err = t.root("journalctl", "-k", "-o", "short-unix", "--no-pager", "--since",
                              "@%d" % int(t_s - 5), timeout=60)
        susp, wakes, entry, bt_ps = [], [], None, []
        for line in out.splitlines():
            w = line.split()
            if "ps_state" in line:   # btnxpuart's power save steps: the Bluetooth core asleep or awake
                bt_ps.append(line.split(":", 3)[-1].strip()[:120])
            if "PM: suspend entry" in line:
                entry = float(w[0])
            elif "PM: suspend exit" in line and entry is not None:
                susp.append([entry, float(w[0])])
                entry = None
            elif "hs_wakeup_reason" in line or "Triggering wakeup" in line:
                wakes.append(line.split(":", 3)[-1].strip()[:120])
        self.record({"name": ph["name"], "profile": ph["profile"], "light_value": 0, "workload": "sleep",
                     "pen": ph["pen"], "wifi_ps": wps, "bt": hooks["bt"], "wakenet": hooks["wakenet"],
                     "kblight": hooks["kblight"], "bt_ps": bt_ps[:20], "secs": secs, "t_start": t_s, "t_end": time.time(),
                     "suspends": susp,
                     "wakes": wakes, "pen_switch_rewrites": len(rewrites), "min_steps": ph.get("min_steps", 10),
                     "expect_mw": ph.get("expect_mw"), "light_at_wake": lit, "page_at_wake": page,
                     **({"wifi_link": link} if link is not None else {})})

    def osk(self, sig):
        rc, out, err = self.t.root("pkill", "-%s" % sig, "-x", OSK, timeout=15)
        self.evt("osk", sig, rc)

    def go(self):
        t = self.t
        os.makedirs(self.out, exist_ok=True)
        self.state("starting")
        if plugged(t):
            self.state("refused: plugged in (the measure is the battery's own current)")
            return 3
        pct = battery_pct(t)
        if self.floor and pct is not None and pct < self.floor:
            self.state("refused: battery %d %% is under the plan's floor of %d %%" % (pct, self.floor))
            return 3
        if any(p.get("btclosed") for p in self.plan["phases"]) and bt_closed_now(t) is None:
            self.state("refused: btclosed= needs btnxpuart's omk_sleep_closed (omarkable kernel omk9); this kernel "
                       "has none")
            return 3
        found = capture(t)
        self.found = found
        meta = {"id": os.path.basename(self.out.rstrip("/")), "plan_name": self.plan["name"], "plan": self.plan,
                "git": self.sha, "date": time.strftime("%Y-%m-%dT%H:%M:%S%z"), "found": found_public(found),
                "start": snapshot(t), "books": self.books_meta(), "osk_hidden": self.osk_shown}
        meta.update(versions(t))
        meta["features"] = features(t)
        meta["features_bridge"] = bridge_features(t)
        meta["battery"] = meta["start"]["battery"]
        found["wifi_connected"] = bool(meta["start"]["wifi"].get("connected"))
        if t.counter() is None and t.sysfs == "/sys" and not os.path.exists(I2C_DEV):
            rc, out, err = t.root("modprobe", "i2c-dev", timeout=30)    # unloaded again by restore()
            if rc == 0:
                self.ctx.setdefault("modules", []).append("i2c-dev")
        meta["counter"] = "qhql" if t.counter() is not None else "none (current_now samples)"
        if self.plan.get("ab"):
            meta["ab"] = dict(self.plan["ab"])
            if self.plan["ab"]["kind"] == "profile":
                meta["ab"]["found"] = found.get("profile")
            elif self.plan["ab"]["kind"] == "light":
                meta["ab"]["found"] = found.get("light")
        if self.plan.get("max_hours"):
            self.deadline = time.time() + self.plan["max_hours"] * 3600
            meta["deadline"] = time.strftime("%Y-%m-%dT%H:%M:%S%z", time.localtime(self.deadline))
        write_json(self.f("meta.json"), meta)
        lg = threading.Thread(target=self.logger, daemon=True)
        lg.start()
        self.lock_secs = planmod.estimate(self.plan) + 3600
        take_lock(t, self.lock_secs)
        result = "aborted: unknown"

        def on_signal(sig, frame):
            if not self.restoring:
                raise Abort("signal %d" % sig)
        for s in (signal.SIGTERM, signal.SIGINT, signal.SIGHUP):
            signal.signal(s, on_signal)
        try:
            if self.switch:
                fv = switch_value(t, self.switch)
                if fv is None:
                    raise Abort("cannot read %s %s as found, so it could not be put back" % (
                        self.switch["kind"], self.switch["key"]))
                self.switch_now = fv
                found["ab_switch"] = dict(self.switch, found=fv)
                meta["ab"]["found"] = fv
                write_json(self.f("meta.json"), meta)
            if any(p["workload"] in planmod.APPS for p in self.plan["phases"]):
                self.kbd = Kbd()
            if self.osk_shown:
                self.osk("USR1")         # hidden, so the apps get the whole screen
            if self.ctx["dark"]:
                self.ctx["ws_moved"] = False     # his night stand: nothing redrawn but the sleeps' own pages
            else:
                t.user("swaymsg", "workspace 9", timeout=30)   # idle on an empty desktop, apps open here too
            for ph in self.plan["phases"]:
                self.state("running %s" % ph["name"])
                if plugged(t):
                    raise Abort("plugged in")
                self.check_floor()
                if self.deadline and time.time() + ph["settle"] + ph.get("max", ph["measure"]) + PHASE_OVERHEAD_S \
                        > self.deadline:
                    raise Abort("%s would end after the plan's %g h (@max_hours): stopped before it" % (
                        ph["name"], self.plan["max_hours"]))
                # the phase's profile first (a profile may set Bluetooth), then Bluetooth as it is now: put back
                # after the phase, so each segment starts with Bluetooth as found
                self.ensure_profile(ph["profile"])
                bt_ref = bt_switches(t)
                if ph.get("btclosed"):
                    self.bt_rec = bt_closed_set(t, ph["btclosed"])
                    self.evt("btclosed", ph["btclosed"], self.bt_rec.get("cycle"))
                try:
                    if ph["workload"] == "sleep":
                        self.sleep(ph)
                    else:
                        self.phase(ph)
                finally:
                    if self.bt_rec is not None:
                        bt_closed_put(t, found.get("bt_closed"))
                        self.bt_rec = None
                    if bt_ref:     # Bluetooth as found between the segments
                        bt_switches_put(t, bt_ref)
            result = "done"
        except Abort as e:
            result = "aborted: %s" % e
        except Exception as e:     # noqa: BLE001 - always restore
            result = "aborted: error %s" % e
            self.evt("error", traceback.format_exc().replace("\n", " | "))
        finally:
            self.restoring = True
            self.evt("end", result)
            try:
                self.close_app()
            except Exception as e:  # noqa: BLE001
                self.evt("close failed", e)
            back = restore(t, found, self.ctx)
            if self.osk_shown:
                self.osk("USR2")
            self.kbd.close()
            time.sleep(4)
            self.stop_log.set()
            meta["end"] = snapshot(t)
            meta["end_check"] = end_check(t)
            meta["restored"] = back
            meta["status"] = result
            meta["left_locked"] = locked(t)
            write_json(self.f("meta.json"), meta)
            self.state(result)
        return 0 if result == "done" else 4

    def books_meta(self):
        out = {}
        for kind, p in sorted(self.books.items()):
            if p and os.path.exists(p):
                h = hashlib.sha256()
                with open(p, "rb") as f:
                    for chunk in iter(lambda: f.read(1 << 20), b""):
                        h.update(chunk)
                out[kind] = {"sha256": h.hexdigest()[:16], "bytes": os.path.getsize(p)}
        return out


def panel_counters(t):
    out = {}
    try:
        with open(os.path.join(t.run, "omarkable-panel.status")) as f:
            for kv in f.read().split():
                k, _, v = kv.partition("=")
                if (k.startswith("updates_") or k == "lcdif_frames") and v.isdigit():
                    out[k.replace("updates_", "")] = int(v)
    except OSError:
        pass
    return out


def found_public(found):
    return {k: found[k] for k in ("profile", "light", "wake_net", "autosleep", "level", "locked", "pen_switch",
                                  "marker_active") if k in found}


def features(t):
    """The developer switches as found, so a run says which of them were on: each is measured on its own
    against the baseline. Every switch the display daemon's status lists (with its built-in default: draw-once,
    direct ink and the keyboard's are on without a line), session.conf's own OMK_FEAT_<NAME>=on|off lines on
    top."""
    out = {}
    try:
        listed = status(t).get("features")
    except Exception:  # noqa: BLE001 - the metadata never stops a run
        listed = None
    if isinstance(listed, dict):
        out.update({k: v for k, v in listed.items() if v in ("on", "off")})
    try:
        with open(os.environ.get("OMK_STATE_CONF", "/var/lib/omarkable/state/session.conf"), encoding="utf-8") as f:
            for line in f:
                m = re.match(r"\s*(OMK_FEAT_[A-Z0-9_]+)=[\"']?(on|off)\b", line)
                if m:
                    out[m.group(1)] = m.group(2)
    except OSError:
        out = dict(status(t).get("features") or {})
    return out


def versions(t):
    build = ""
    try:
        with open("/usr/local/share/omarkable/VERSION") as f:
            build = f.read().strip()
    except OSError:
        rc, build, err = t.root("omarkable-version", timeout=30)
    kenv = ""
    try:
        with open("/usr/lib/omarkable/full/kernel.env") as f:
            kenv = next((l.split("=", 1)[1].strip() for l in f if l.startswith("kernel=")), "")
    except OSError:
        pass
    return {"build": (build.splitlines() or ["?"])[0].strip(), "kernel": os.uname().release,
            "kernel_pin": kenv}


def write_json(path, obj):
    with open(path + ".new", "w") as f:
        json.dump(obj, f, indent=1, sort_keys=True, default=str)
    os.replace(path + ".new", path)


# ---- panel timing (the battery2 lane's: LCDIF frame interrupts after a key) ------------------------------
def lcdif(t):
    for line in read_proc(t, "interrupts").splitlines():
        if "lcdif" in line:
            parts = line.split()
            return sum(int(x) for x in parts[1:5] if x.isdigit())
    return 0


def burst(t, t0, window=6.0, quiet=1.2, gap=0.15, step=0.01):
    """LCDIF frame runs after t0: [[start s, end s, frames], ...] (a run ends at a gap over GAP)."""
    c0, runs, last = lcdif(t), [], None
    while True:
        time.sleep(step)
        now, c = time.time(), lcdif(t)
        if c != c0:
            if last is None or now - last > gap:
                runs.append([round(now - t0, 3), round(now - t0, 3), 0])
            runs[-1][1] = round(now - t0, 3)
            runs[-1][2] += c - c0
            c0, last = c, now
        if (last is not None and now - last > quiet) or now - t0 > window:
            return runs


def wait_quiet(t, q=0.5, maxw=12.0):
    t0, c0, tq = time.time(), lcdif(t), time.time()
    while time.time() - t0 < maxw:
        time.sleep(0.02)
        c = lcdif(t)
        if c != c0:
            c0, tq = c, time.time()
        elif time.time() - tq >= q:
            return True
    return False


def char_key(ch):
    return {" ": "SPACE", ".": "DOT", ",": "COMMA"}.get(ch, ch.upper())


class Kbd:
    """A uinput keyboard named after the agent's lock (the battery2 lane's)."""

    def __init__(self, name=LOCK):
        UI_SET_EVBIT, UI_SET_KEYBIT, UI_DEV_SETUP, UI_DEV_CREATE = 0x40045564, 0x40045565, 0x405C5503, 0x5501
        self.fd = os.open("/dev/uinput", os.O_WRONLY | os.O_NONBLOCK)
        fcntl.ioctl(self.fd, UI_SET_EVBIT, 1)
        for code in range(1, 128):
            fcntl.ioctl(self.fd, UI_SET_KEYBIT, code)
        fcntl.ioctl(self.fd, UI_DEV_SETUP, struct.pack("HHHH80sI", 0x06, 0x1234, 0x5679, 1, name.encode(), 0))
        fcntl.ioctl(self.fd, UI_DEV_CREATE)
        time.sleep(2.0)

    def ev(self, code, val):
        os.write(self.fd, struct.pack("llHHi", 0, 0, 1, code, val))
        os.write(self.fd, struct.pack("llHHi", 0, 0, 0, 0, 0))

    def tap(self, name, hold=0.04):
        self.ev(KEYS[name], 1)
        time.sleep(hold)
        self.ev(KEYS[name], 0)

    def chord(self, *names):
        for n in names:
            self.ev(KEYS[n], 1)
            time.sleep(0.04)
        for n in reversed(names):
            self.ev(KEYS[n], 0)
            time.sleep(0.04)

    def close(self):
        try:
            fcntl.ioctl(self.fd, 0x5502)
            os.close(self.fd)
        except OSError:
            pass


class NoKbd:
    def tap(self, *a, **k):
        pass

    chord = tap

    def close(self):
        pass


def main(argv):
    import argparse
    ap = argparse.ArgumentParser(prog="runner.py")
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("run")
    p.add_argument("plan", nargs="?")
    p.add_argument("--ab", help="an A/B run of this SWITCH (plan.py parse_switch) instead of a plan")
    p.add_argument("--workload", default="none")
    p.add_argument("--minutes", default="5")
    p.add_argument("--cycles", default="15")
    p.add_argument("--profile", default="balanced")
    p.add_argument("--light", default="off")
    p.add_argument("--period", help="seconds between page turns (epub, pdf; default %d)" % PAGE_PERIOD_S)
    p.add_argument("--out", required=True)
    p.add_argument("--sha", default="")
    p.add_argument("--epub")
    p.add_argument("--pdf")
    p.add_argument("--osk-shown", action="store_true", help="hide the on-screen keyboard, show it again at the end")
    sub.add_parser("check")
    a = ap.parse_args(argv)
    t = Tablet()
    if a.cmd == "check":
        print(json.dumps({"plugged": plugged(t), "found": capture(t), "now": snapshot(t), "counter": t.counter()},
                         indent=1, default=str))
        return 0
    if os.geteuid() != 0:
        print("runner.py: run as root", file=sys.stderr)
        return 2
    if a.ab:
        pl = planmod.ab_plan(a.ab, a.workload, a.minutes, a.cycles, a.profile, a.light, period=a.period)
    elif a.plan:
        pl = planmod.load(a.plan)
    else:
        print("runner.py run: PLAN or --ab SWITCH", file=sys.stderr)
        return 2
    return Run(t, pl, a.out, a.sha, {"epub": a.epub, "pdf": a.pdf}, a.osk_shown).go()


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

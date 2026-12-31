#!/usr/bin/python3
"""perf-tablet.py: the tablet side of omarkable's published benchmarks (docs/benchmarks.md).

Runs as root in full mode, beside the live session, from a folder on the slot (for example
/var/tmp/omk-bench; perf-host.py push copies it there). Every result is one JSON line on stdout.
Nothing here touches the user's files: apps that keep state are started with a scratch profile or
killed without a save, test files live in a scratch folder that is removed afterwards.

  perf-tablet.py bootpoll [--edge E] [--dark N] [--timeout S]
        right after a restart: wait for the panel bridge, then ask it for the panel image ("dump")
        about 5 times a second until the bar is in it. Prints CLOCK_BOOTTIME (seconds since the
        kernel started) of: this script's start, the first display-controller (LCDIF) frame, the
        bridge's control FIFO, and the first panel image with the bar; then SYNC lines (boottime
        and wall clock) the host uses to put those times on its own clock.
  perf-tablet.py edges                one panel image now: dark pixels along each edge (picks --edge)
  perf-tablet.py sync [N]             N SYNC lines, 0.1 s apart
  perf-tablet.py launch APP [--runs N] [--warmup] [--bus as-found|high]
        APP: foot, brave, xournalpp, koreader, grid, settings. Each run starts the app the way the
        session does (sway exec, or the resident grid for grid and settings) on an empty workspace
        after the panel has been quiet for 2.5 s, and times: the sway window event (toplevels),
        the first LCDIF frame after the start (the panel starts to change: the first drawn frame
        on the panel) and the last frame before 3 s of quiet (settled, the gray cleanup included).
        Brave runs also read MemAvailable 30 s after the start. A launch-conditions line comes
        first (USB link, charger, CPU limit, power profile, the memory bus switch and its input
        boosts), and every run says how long the memory bus spent in each mode before its first
        frame: a start by `swaymsg exec` is no input event, so on battery the bus stays Low (100
        MT/s) until the panel updates, while a cable holds it High (docs/hardware.md 8.3).
        --bus high holds the bus High for the runs (busfreq enable 0) and puts back the value
        found afterwards, also after a failed run.
  perf-tablet.py mem [--runs N]       MemTotal, MemAvailable, MemFree at the idle desktop
  perf-tablet.py cpu [--runs N] [--secs S]   CPU idle share from /proc/stat over S seconds
  perf-tablet.py disk DIR [--runs N]  sequential and random 4K throughput on a 512 MiB file in
                                      DIR (fio when found, else dd), raw eMMC read (read-only);
                                      the file and DIR are removed afterwards
  perf-tablet.py wifi                 signal, frequency and bit rates of wlan0 (no names, no addresses)
  perf-tablet.py refresh [--runs N]   stop the session, time the panel waveforms with the bridge's
                                      --test-pattern (engine's own completion wait and LCDIF frames
                                      per mode), start the session again
  perf-tablet.py pen [--runs N] [--warmup]   Xournal++ on an empty workspace, then apps/pen/tests/pen-panel.py
                                      write per run (synthetic strokes in the real pen node; the
                                      bridge's ink latency, evdev event to swap); Xournal++ is
                                      killed afterwards without a save
  perf-tablet.py info                 kernel, versions, session settings, battery, USB, memory bus

MIT License, part of omarkable (https://github.com/peconi/omarkable).
"""
import contextlib
import glob
import json
import os
import re
import shutil
import signal
import statistics
import subprocess
import sys
import threading
import time

U, UID = "omk", 1000
RUN = "/run/user/%d" % UID
CTL = RUN + "/omarkable-panel.ctl"
PPM = RUN + "/omarkable-panel.ppm"
STATUS = RUN + "/omarkable-panel.status"
SCRATCH_HOME = "/home/%s/.cache/omk-bench" % U
V = "/usr/lib/omarkable/vendor"
PANEL = "/usr/lib/omarkable/bin/omarkable-panel"
BUSFREQ = "/sys/devices/platform/busfreq"


def out(**kw):
    print(json.dumps(kw, sort_keys=True), flush=True)


def boottime():
    return time.clock_gettime(time.CLOCK_BOOTTIME)


def mono():
    return time.monotonic()


def lcdif():
    s = 0
    with open("/proc/interrupts") as f:
        for line in f:
            if "lcdif" in line:
                for tok in line.split()[1:]:
                    if tok.isdigit():
                        s += int(tok)
                    else:
                        break
    return s


def meminfo():
    m = {}
    with open("/proc/meminfo") as f:
        for line in f:
            k, v = line.split(":", 1)
            m[k] = int(v.split()[0])
    return m


# ---------------------------------------------------------------- session user helpers

def sway_pid():
    r = subprocess.run(["pgrep", "-u", U, "-x", "sway"], capture_output=True, text=True).stdout.split()
    return r[0] if r else None


def user_env():
    pid = sway_pid()
    sock = glob.glob("%s/sway-ipc.%d.%s.sock" % (RUN, UID, pid)) if pid else []
    wl = sorted(glob.glob(RUN + "/wayland-[0-9]"))
    lang = "C.UTF-8"
    try:
        with open("/etc/locale.conf") as f:
            for line in f:
                if line.startswith("LANG="):
                    lang = line.split("=", 1)[1].strip()
    except OSError:
        pass
    return {"PATH": "/usr/local/sbin:/usr/local/bin:/usr/bin", "HOME": "/home/" + U, "USER": U,
            "LOGNAME": U, "XDG_RUNTIME_DIR": RUN, "WAYLAND_DISPLAY": os.path.basename(wl[0]) if wl else "wayland-1",
            "SWAYSOCK": sock[0] if sock else "", "LANG": lang, "OMARCHY_PATH": "/usr/share/omarchy"}


def asuser(cmd, **kw):
    return subprocess.run(["setpriv", "--reuid=" + U, "--regid=" + U, "--init-groups", "--"] + cmd,
                          env=user_env(), **kw)


def swaymsg(*args):
    r = asuser(["swaymsg"] + list(args), capture_output=True, text=True)
    return r.stdout


def focused_workspace():
    for w in json.loads(swaymsg("-t", "get_workspaces", "-r") or "[]"):
        if w.get("focused"):
            return w["name"]
    return None


def children_of(pid):
    kids = {}
    for p in os.listdir("/proc"):
        if p.isdigit():
            try:
                with open("/proc/%s/stat" % p) as f:
                    ppid = int(f.read().rsplit(")", 1)[1].split()[1])
                kids.setdefault(ppid, []).append(int(p))
            except (OSError, IndexError, ValueError):
                pass
    todo, seen = [int(pid)], []
    while todo:
        q = todo.pop()
        seen.append(q)
        todo.extend(kids.get(q, []))
    return seen


def rss_kb(pids):
    t = 0
    for p in pids:
        try:
            with open("/proc/%d/status" % p) as f:
                for line in f:
                    if line.startswith("VmRSS:"):
                        t += int(line.split()[1])
        except OSError:
            pass
    return t


def pss_kb(pids):
    t = 0
    for p in pids:
        try:
            with open("/proc/%d/smaps_rollup" % p) as f:
                for line in f:
                    if line.startswith("Pss:"):
                        t += int(line.split()[1])
        except OSError:
            pass
    return t


class WindowEvents:
    """sway window events (new toplevels) with their monotonic arrival time."""

    def __init__(self):
        self.events = []
        self.p = subprocess.Popen(["setpriv", "--reuid=" + U, "--regid=" + U, "--init-groups", "--",
                                   "swaymsg", "-m", "-r", "-t", "subscribe", '["window"]'],
                                  env=user_env(), stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        self.t = threading.Thread(target=self.read, daemon=True)
        self.t.start()

    def read(self):
        dec, buf = json.JSONDecoder(), ""
        for raw in iter(self.p.stdout.readline, b""):
            buf += raw.decode("utf-8", "replace")
            while buf.strip():
                try:
                    obj, end = dec.raw_decode(buf.lstrip())
                except ValueError:
                    break
                buf = buf.lstrip()[end:]
                c = obj.get("container") or {}
                self.events.append((mono(), obj.get("change"), c.get("app_id") or
                                    (c.get("window_properties") or {}).get("class"), c.get("pid")))

    def stop(self):
        self.p.terminate()


def wait_quiet(quiet=2.5, limit=60.0):
    """Until the panel has driven no frame for `quiet` seconds; returns the seconds waited."""
    t0 = mono()
    last_n, last_t = lcdif(), mono()
    while mono() - t0 < limit:
        time.sleep(0.05)
        n = lcdif()
        if n != last_n:
            last_n, last_t = n, mono()
        elif mono() - last_t >= quiet:
            return mono() - t0
    return mono() - t0


def wait_clock_window(lo=4, hi=33):
    """The bar's clock changes at the full minute: start a run only inside [lo, hi] s of a minute."""
    s = time.localtime().tm_sec
    if s < lo:
        time.sleep(lo - s)
    elif s > hi:
        time.sleep(60 - s + lo)


# ---------------------------------------------------------------- panel image

def ctl(*cmds):
    fd = os.open(CTL, os.O_WRONLY | os.O_NONBLOCK)
    try:
        os.write(fd, ("".join(c + "\n" for c in cmds)).encode())
    finally:
        os.close(fd)


def read_ppm():
    with open(PPM, "rb") as f:
        data = f.read()
    parts, pos = [], 0
    while len(parts) < 4:
        while data[pos:pos + 1].isspace():
            pos += 1
        end = pos
        while not data[end:end + 1].isspace():
            end += 1
        parts.append(data[pos:end])
        pos = end
    pos += 1
    w, h = int(parts[1]), int(parts[2])
    return w, h, data[pos:]


DARK = bytes(1 if b < 100 else 0 for b in range(256))


def edge_dark(strip=80):
    """Dark pixels (red channel below 100) in a strip along each edge of the panel image."""
    w, h, px = read_ppm()
    row = w * 3
    left = right = 0
    for y in range(h):
        r = px[y * row:(y + 1) * row]
        left += r[0:strip * 3:3].translate(DARK).count(1)
        right += r[(w - strip) * 3::3].translate(DARK).count(1)
    top = px[0:strip * row:3].translate(DARK).count(1)
    bottom = px[(h - strip) * row::3].translate(DARK).count(1)
    return {"left": left, "right": right, "top": top, "bottom": bottom, "w": w, "h": h}


def dump(timeout=2.0):
    m0 = os.stat(PPM).st_mtime_ns if os.path.exists(PPM) else 0
    ctl("dump")
    t0 = mono()
    while mono() - t0 < timeout:
        time.sleep(0.02)
        try:
            m = os.stat(PPM).st_mtime_ns
        except OSError:
            continue
        if m != m0:
            time.sleep(0.03)  # let the bridge finish writing
            return True
    return False


def cmd_edges(args):
    if not dump():
        sys.exit("no panel image (is the bridge running?)")
    out(test="edges", **edge_dark())


def sync_lines(n=5):
    for _ in range(n):
        print("SYNC %.6f %.6f" % (boottime(), time.time()), flush=True)
        time.sleep(0.1)


def cmd_sync(args):
    sync_lines(int(args[0]) if args else 5)


def cmd_bootpoll(args):
    edge, dark, timeout = "right", 3000, 150.0
    while args:
        o = args.pop(0)
        if o == "--edge":
            edge = args.pop(0)
        elif o == "--dark":
            dark = int(args.pop(0))
        elif o == "--timeout":
            timeout = float(args.pop(0))
    t_start = boottime()
    n0 = lcdif()
    first_frame = 0.0 if n0 > 0 else None  # frames already counted when we arrived
    t_ctl = None
    t_bar = None
    polls = 0
    vals = []
    series = []
    while boottime() - t_start < timeout:
        if first_frame is None and lcdif() > n0:
            first_frame = boottime()
        if t_ctl is None and os.path.exists(CTL):
            t_ctl = boottime()
        if t_ctl is None:
            time.sleep(0.05)
            continue
        tq = boottime()
        try:
            ok = dump(1.5)
        except OSError:
            ok = False
        if ok:
            polls += 1
            d = edge_dark()
            vals.append(d[edge])
            series.append((tq, d[edge]))
            # the engine's image right after a restart can still hold the previous system's last screen
            # (the reMarkable UI has dark pixels along that edge too): an unchanged first image is not the bar
            if t_bar is None and d[edge] >= dark and not (len(series) > 1 and d[edge] == series[0][1] and
                                                          all(v == series[0][1] for (t, v) in series)):
                t_bar = tq
            if t_bar is not None:
                # keep going until the bar's dark-pixel count has not changed for 3 s (or 25 s passed)
                same = [v for (t, v) in series if t >= tq - 3.0]
                if (tq - t_bar >= 25.0) or (series[0][0] <= tq - 3.0 and len(set(same)) == 1 and len(same) >= 3):
                    break
        time.sleep(0.15)
    t_done = None
    if t_bar is not None and series:
        # complete: the first image from t_bar on with at least 95 % of the most dark pixels the bar
        # reaches afterwards (the most, not the last: a minute change of the clock can lower the count)
        peak = max(v for (t, v) in series if t >= t_bar)
        for (t, v) in series:
            if t >= t_bar and v >= 0.95 * peak:
                t_done = t
                break
    up = {}
    for unit in ("omarkable-session", "omarkable-boot-ok"):
        r = subprocess.run(["systemctl", "show", unit, "-p", "ActiveEnterTimestampMonotonic"],
                           capture_output=True, text=True).stdout.strip()
        try:
            up[unit] = int(r.split("=", 1)[1]) / 1e6
        except (IndexError, ValueError):
            up[unit] = None
    out(test="bootpoll", start=round(t_start, 3), first_lcdif=first_frame and round(first_frame, 3),
        first_lcdif_before_start=(n0 > 0), bridge_ctl=t_ctl and round(t_ctl, 3), bar=t_bar and round(t_bar, 3),
        bar_complete=t_done and round(t_done, 3), bar_final_dark=series[-1][1] if series else None,
        polls=polls, edge=edge, dark_threshold=dark, dark_seen=vals[-12:],
        series=[[round(t, 2), v] for (t, v) in series],
        session_active=up["omarkable-session"], boot_ok_active=up["omarkable-boot-ok"])
    sync_lines(8)


# ---------------------------------------------------------------- app launch

def app_spec(app):
    """(sway exec command or None, grid page or None, window app_id pattern, kill style)."""
    prof = SCRATCH_HOME + "/brave-profile"
    page = "https://en.wikipedia.org/wiki/Electronic_paper"
    return {
        "foot": ("foot", None, "foot", "close"),
        "brave": ("brave --user-data-dir=%s --no-first-run --no-default-browser-check %s" % (prof, page), None,
                  "brave", "close"),
        "xournalpp": ("xournalpp", None, "xournalpp", "kill"),
        "koreader": ("koreader", None, "koreader", "kill"),
        "grid": (None, "apps", None, "toggle"),
        "settings": (None, "settings", None, "toggle"),
    }[app]


def close_app(style, page, pid):
    if style == "toggle":
        swaymsg("exec", "omarkable-grid " + page)
        return
    pids = children_of(pid) if pid else []
    if style == "close" and pid:
        swaymsg("[pid=%d] kill" % pid)
        t0 = mono()
        while mono() - t0 < 10 and any(os.path.exists("/proc/%d" % p) for p in pids):
            time.sleep(0.2)
    for p in pids:  # SIGKILL: no emergency save, no settings written
        try:
            os.kill(p, signal.SIGKILL)
        except OSError:
            pass


def bus_modes(text):
    """busfreq's time_in_mode ("High 41294 Audio 0 Low 0", or one "Mode: N" per line) as {mode: N};
    {} when the file is missing or a value does not read (never half a reading)."""
    words = (text or "").replace(":", " ").split()
    modes = {}
    for name, val in zip(words[0::2], words[1::2]):
        try:
            modes[name] = int(val)
        except ValueError:
            return {}
    return modes


def bus_now():
    return bus_modes(readf(BUSFREQ + "/time_in_mode", ""))


def bus_delta(a, b):
    """The time spent in each mode between two bus_now() readings (the driver's own unit)."""
    return {k: b[k] - a[k] for k in b if k in a}


def low_share(delta):
    """The Low (100 MT/s) share of a bus_delta window; None for an empty window."""
    total = sum(delta.values())
    return round(delta.get("Low", 0) / total, 3) if total > 0 else None


def bus_enable_word(text):
    """busfreq's `enable` as the word its store takes. The kernel shows "Bus frequency scaling is enabled"
    (or disabled) but takes only "1" or "0" and silently ignores anything else, so writing the text read
    back left the bus held High after a run (night1, 2026-12-30). None: not a state we know."""
    t = (text or "").strip().lower()
    if t == "0" or t.endswith("disabled"):
        return "0"
    if t == "1" or t.endswith("enabled"):
        return "1"
    return None


def bus_restore(path, word):
    """Puts busfreq's switch back to word and reads it back; says so on stderr when it did not take."""
    for _ in range(2):
        try:
            with open(path, "w") as f:
                f.write(word + "\n")
        except OSError:
            pass
        if bus_enable_word(readf(path)) == word:
            return True
    sys.stderr.write("perf-tablet.py: busfreq enable is not back at %s; write it by hand: echo %s > %s\n"
                     % (word, word, path))
    return False


LAUNCH_BOOST = os.environ.get("OMK_LAUNCHBOOST", "/usr/local/share/omarkable/bin/omarkable-launchboost")
LAUNCH_BOOST_HELD = os.environ.get("OMK_LAUNCHBOOST_HELD", "/run/omarkable/launchboost.held")
LAUNCH_BOOST_FIFO = os.environ.get("OMK_LAUNCHBOOST_FIFO", "/run/omarkable/launchboost")


def launch_boost_release():
    """A launch boost holding the bus now (omarkable-launchboost, OMK_FEAT_LAUNCH_BOOST) lets go first, so
    --bus high reads and later puts back the switch's own value, and the boost's end cannot undo --bus high
    (a request while the bench holds enable 0 is not taken: the boost takes only a 1 it finds)."""
    if os.path.exists(LAUNCH_BOOST_HELD) and os.path.exists(LAUNCH_BOOST):
        try:
            subprocess.run(["bash", LAUNCH_BOOST, "release"], timeout=10, stdout=subprocess.DEVNULL,
                           stderr=subprocess.DEVNULL)
        except (OSError, subprocess.SubprocessError):
            pass


def launch_boost_request(ms):
    """An app start the way the session's launchers make it (the grid's app tile, the uwsm-app shim): ask the
    launch boost's service for ms first (one non-blocking FIFO write; the service takes it only while
    OMK_FEAT_LAUNCH_BOOST is on, so with the switch off a run is the same as before). The grid and Settings
    pages ask by themselves (their client)."""
    try:
        fd = os.open(LAUNCH_BOOST_FIFO, os.O_WRONLY | os.O_NONBLOCK)
    except OSError:
        return
    try:
        os.write(fd, b"boost %d\n" % ms)
    except OSError:
        pass
    finally:
        os.close(fd)


@contextlib.contextmanager
def bus_forced(mode):
    """`high`: busfreq enable 0 (the bus held High) while the runs go, the value found put back
    afterwards on every exit path we can catch: the end, a failed run, Ctrl-C, SIGTERM and SIGHUP (a
    dropped ssh); only SIGKILL cannot be caught. `as-found`: nothing changes. Yields whether it forced."""
    if mode != "high":
        yield False
        return
    path = BUSFREQ + "/enable"
    launch_boost_release()  # a launch boost's own hold is not the value found: it would be put back as 0
    old = readf(path)
    if old is None:
        sys.exit("perf-tablet.py: --bus high needs %s (omarkable's kernel)" % path)
    word = bus_enable_word(old)
    if word is None:
        sys.exit("perf-tablet.py: --bus high: busfreq enable reads %r, not a state it can put back" % old)

    def leave(signum, frame):
        raise SystemExit(128 + signum)
    before = {}
    for sig in (signal.SIGTERM, signal.SIGHUP):
        try:
            before[sig] = signal.signal(sig, leave)
        except (ValueError, OSError):  # not the main thread
            pass
    try:
        with open(path, "w") as f:
            f.write("0\n")
        yield True
    finally:
        bus_restore(path, word)
        for sig, h in before.items():
            signal.signal(sig, h)


def session_conf(keys):
    conf = {}
    for line in (readf("/var/lib/omarkable/state/session.conf", "") or "").splitlines():
        if "=" in line and not line.lstrip().startswith("#"):
            k, v = line.split("=", 1)
            if k in keys:
                conf[k] = v.strip().strip('"')
    return conf


def conditions(bus_mode):
    """What changes a launch time several fold, recorded with every launch: the USB link and charger
    (a cable holds the memory bus High), the CPU limit and power profile, busfreq's switch and the
    input boosts it gave (a tap boosts the bus for about 1 s; a `swaymsg exec` start gets none)."""
    chg = [readf(p) for p in sorted(glob.glob("/sys/class/power_supply/*charger*/online"))]
    return {"usb_udc": sorted(readf(u) for u in glob.glob("/sys/class/udc/*/state")), "charger_online": chg,
            "cpu_max_khz": readf("/sys/devices/system/cpu/cpu0/cpufreq/scaling_max_freq"),
            "power_profile": session_conf(("OMK_POWER_PROFILE",)).get("OMK_POWER_PROFILE"),
            "busfreq_enable": readf(BUSFREQ + "/enable"), "bus_input_boosts": readf(BUSFREQ + "/input_boosts"),
            "bus_forced_high": bus_mode == "high",
            "launch_boost": session_conf(("OMK_FEAT_LAUNCH_BOOST",)).get("OMK_FEAT_LAUNCH_BOOST") or "off"}


def launch_opts(args):
    """(runs, warmup, bus mode) from launch's options after APP."""
    runs, warmup, bus = 3, False, "as-found"
    args = list(args)
    while args:
        o = args.pop(0)
        if o == "--runs" and args:
            runs = int(args.pop(0))
        elif o == "--warmup":
            warmup = True
        elif o == "--bus" and args and args[0] in ("as-found", "high"):
            bus = args.pop(0)
        else:
            sys.exit("perf-tablet.py launch: unknown option %s (--runs N, --warmup, --bus as-found|high)" % o)
    return runs, warmup, bus


def cmd_launch(args):
    app = args.pop(0)
    runs, warmup, bus_mode = launch_opts(args)
    cmd, page, appid, style = app_spec(app)
    os.makedirs(SCRATCH_HOME, exist_ok=True)
    shutil.chown(SCRATCH_HOME, U, U)
    ws0 = focused_workspace()
    out(test="launch-conditions", app=app, **conditions(bus_mode))
    ev = WindowEvents()
    time.sleep(0.5)
    try:
        with bus_forced(bus_mode):
            launch_runs(app, runs, warmup, cmd, page, appid, style, ev)
    finally:
        ev.stop()
        if ws0:
            swaymsg("workspace " + ws0)


def launch_runs(app, runs, warmup, cmd, page, appid, style, ev):
    for run in range(0 if warmup else 1, runs + 1):
        if cmd:
            swaymsg("workspace 9")
        wait_quiet(3.0, 40)
        wait_clock_window()
        wait_quiet(2.5, 30)
        n0 = lcdif()
        k0 = len(ev.events)
        b0 = bus_now()
        t0 = mono()
        if cmd:
            launch_boost_request(3000)   # what the grid's app tile asks first; taken only with the switch on
        swaymsg("exec", cmd if cmd else "omarkable-grid " + page)
        first = last = t_win = None
        b_first = None
        changes = []
        pid = None
        prev = n0
        limit = 31.0 if app == "brave" else 40.0
        quiet_ok = False
        while mono() - t0 < limit:
            n = lcdif()
            t = mono()
            if n != prev:
                prev = n
                last = t
                changes.append(t)
                if first is None:
                    first = t
                    b_first = bus_now()
            if t_win is None:
                for (te, change, aid, p) in ev.events[k0:]:
                    if change == "new" and (appid is None or (aid and appid in aid.lower())):
                        t_win, pid = te, p
                        break
            if first is not None and t - last >= 3.0 and (cmd is None or t_win is not None):
                quiet_ok = True
                break
            time.sleep(0.005)
        # a toplevel's first frame is the first panel frame after sway mapped its window (anything the
        # panel drew before that, such as a bar item, is not the app)
        ff = first
        if cmd and t_win is not None:
            after = [t for t in changes if t >= t_win - 0.02]
            ff = after[0] if after else None
        res = {"test": "launch", "app": app, "run": run, "warmup": run == 0,
               "window_s": t_win and round(t_win - t0, 3), "first_frame_s": ff and round(ff - t0, 3),
               "first_any_frame_s": first and round(first - t0, 3),
               "settled_s": round(last - t0, 3) if (last and quiet_ok) else None, "lcdif_frames": prev - n0}
        if b_first is not None:  # the memory bus from the start to the first frame (Low = 100 MT/s)
            d = bus_delta(b0, b_first)
            res.update(bus_to_first=d, bus_low_share_to_first=low_share(d))
        if app == "brave":
            while mono() - t0 < 30:
                time.sleep(0.2)
            m = meminfo()
            res.update(mem_available_mb=round(m["MemAvailable"] / 1024), mem_free_mb=round(m["MemFree"] / 1024),
                       brave_rss_mb=round(rss_kb(children_of(pid)) / 1024) if pid else None,
                       brave_pss_mb=round(pss_kb(children_of(pid)) / 1024) if pid else None)
        out(**res)
        close_app(style, page, pid)
        time.sleep(2)


# ---------------------------------------------------------------- memory, CPU

def cmd_mem(args):
    runs = int(args[1]) if len(args) > 1 and args[0] == "--runs" else 3
    for run in range(1, runs + 1):
        m = meminfo()
        out(test="mem", run=run, mem_total_mb=round(m["MemTotal"] / 1024), mem_available_mb=round(m["MemAvailable"] / 1024),
            mem_free_mb=round(m["MemFree"] / 1024), swap_total_mb=round(m.get("SwapTotal", 0) / 1024),
            swap_free_mb=round(m.get("SwapFree", 0) / 1024))
        if run < runs:
            time.sleep(20)


def cpu_times():
    with open("/proc/stat") as f:
        v = [int(x) for x in f.readline().split()[1:]]
    return sum(v[:8]), v[3] + v[4]


def cmd_cpu(args):
    runs, secs = 3, 60
    while args:
        o = args.pop(0)
        if o == "--runs":
            runs = int(args.pop(0))
        elif o == "--secs":
            secs = int(args.pop(0))
    for run in range(1, runs + 1):
        t0, i0 = cpu_times()
        f0 = lcdif()
        time.sleep(secs)
        t1, i1 = cpu_times()
        out(test="cpu", run=run, secs=secs, idle_pct=round(100.0 * (i1 - i0) / (t1 - t0), 2), lcdif_frames=lcdif() - f0,
            loadavg=open("/proc/loadavg").read().split()[:3])


# ---------------------------------------------------------------- disk

def drop_caches():
    os.sync()
    with open("/proc/sys/vm/drop_caches", "w") as f:
        f.write("3\n")


def fio_job(fio, fname, rw, bs, depth, size="512M", runtime=None):
    a = [fio, "--name=omk", "--filename=" + fname, "--size=" + size, "--rw=" + rw, "--bs=" + bs, "--direct=1",
         "--ioengine=libaio", "--iodepth=%d" % depth, "--output-format=json", "--group_reporting"]
    if runtime:
        a += ["--time_based", "--runtime=%d" % runtime]
    if rw in ("write", "randwrite"):
        a += ["--end_fsync=1"]
    r = subprocess.run(a, capture_output=True, text=True)
    if r.returncode:
        raise RuntimeError(r.stderr.strip()[-300:])
    j = json.loads(r.stdout[r.stdout.index("{"):])["jobs"][0]
    side = j["write"] if "write" in rw else j["read"]
    return {"MBps": round(side["bw_bytes"] / 1e6, 1), "iops": round(side["iops"]), "lat_ms_p50":
            round(side.get("clat_ns", {}).get("percentile", {}).get("50.000000", 0) / 1e6, 3)}


def dd(args_):
    t0 = mono()
    r = subprocess.run(["dd"] + args_, capture_output=True, text=True)
    if r.returncode:
        raise RuntimeError(r.stderr.strip()[-300:])
    return mono() - t0


def cmd_disk(args):
    d = args.pop(0)
    runs = int(args[1]) if len(args) > 1 and args[0] == "--runs" else 3
    fio = shutil.which("fio") or (os.path.exists(os.path.join(os.path.dirname(__file__), "fio")) and
                                  os.path.join(os.path.dirname(__file__), "fio"))
    os.makedirs(d, exist_ok=True)
    fname = os.path.join(d, "omk-bench-512M")
    st = os.statvfs(d)
    if st.f_bavail * st.f_frsize < 2 * 512 * 1024 * 1024:
        sys.exit("refused: less than 1 GiB free in " + d)
    src = subprocess.run(["findmnt", "-n", "-o", "SOURCE,FSTYPE", "-T", d], capture_output=True, text=True).stdout.split()
    out(test="disk-info", dir_fs=src, tool="fio" if fio else "dd")
    try:
        for run in range(1, runs + 1):
            if fio:
                drop_caches()
                w = fio_job(fio, fname, "write", "1M", 8)
                drop_caches()
                r = fio_job(fio, fname, "read", "1M", 8)
                rr = fio_job(fio, fname, "randread", "4k", 32, runtime=20)
                rw = fio_job(fio, fname, "randwrite", "4k", 32, runtime=20)
                r1 = fio_job(fio, fname, "randread", "4k", 1, runtime=15)
                out(test="disk", run=run, tool="fio", seq_write_MBps=w["MBps"], seq_read_MBps=r["MBps"],
                    rand4k_read_iops_qd32=rr["iops"], rand4k_write_iops_qd32=rw["iops"], rand4k_read_iops_qd1=r1["iops"],
                    rand4k_read_lat_ms_p50_qd1=r1["lat_ms_p50"])
            else:
                drop_caches()
                tw = dd(["if=/dev/zero", "of=" + fname, "bs=1M", "count=512", "oflag=direct", "conv=fsync"])
                drop_caches()
                tr = dd(["if=" + fname, "of=/dev/null", "bs=1M", "iflag=direct"])
                out(test="disk", run=run, tool="dd", seq_write_MBps=round(536.870912 / tw, 1),
                    seq_read_MBps=round(536.870912 / tr, 1))
            os.unlink(fname)
            # the raw eMMC, read only, past the boot area: no file system and no encryption in the way
            drop_caches()
            traw = dd(["if=/dev/mmcblk0", "of=/dev/null", "bs=1M", "count=512", "skip=2048", "iflag=direct"])
            out(test="disk-raw", run=run, raw_seq_read_MBps=round(536.870912 / traw, 1))
    finally:
        if os.path.exists(fname):
            os.unlink(fname)
        shutil.rmtree(d, ignore_errors=True)


# ---------------------------------------------------------------- Wi-Fi

def cmd_wifi(args):
    r = subprocess.run(["iw", "dev", "wlan0", "link"], capture_output=True, text=True).stdout
    g = {}
    for key, pat in (("signal_dbm", r"signal:\s*(-?\d+)"), ("freq_mhz", r"freq:\s*([\d.]+)"),
                     ("tx_mbps", r"tx bitrate:\s*([\d.]+)"), ("rx_mbps", r"rx bitrate:\s*([\d.]+)")):
        m = re.search(pat, r)
        g[key] = float(m.group(1)) if m else None
    mode = re.search(r"tx bitrate:[^\n]*?\b(HE|VHT|HT)-?MCS\s*(\d+)", r)
    width = re.search(r"tx bitrate:[^\n]*?(\d+)MHz", r)
    ps = subprocess.run(["iw", "dev", "wlan0", "get", "power_save"], capture_output=True, text=True).stdout.strip()
    out(test="wifi", tx_mode=mode and "%s-MCS %s" % mode.groups(), width_mhz=width and int(width.group(1)),
        power_save=ps.split(":")[-1].strip() if ps else None, **g)


# ---------------------------------------------------------------- panel refresh

def cmd_refresh(args):
    runs = int(args[1]) if len(args) > 1 and args[0] == "--runs" else 3
    subprocess.run(["systemctl", "stop", "omarkable-session"], check=True)
    try:
        t0 = mono()
        while mono() - t0 < 15 and subprocess.run(["pgrep", "-f", PANEL], capture_output=True).returncode == 0:
            time.sleep(0.2)
        try:
            os.unlink("/tmp/epframebuffer.lock")
        except OSError:
            pass
        for run in range(1, runs + 1):
            for fast in (2, 1, 0):
                a = [V + "/lib/ld-linux-aarch64.so.1", "--library-path", V + "/lib", PANEL, "--vendor", V + "/lib",
                     "--rotate", "90", "--test-pattern", "--fast-mode", str(fast)]
                if fast == 2:
                    a.append("--test-color")
                r = subprocess.run(a, env={"PATH": V + "/bin:/usr/bin"}, capture_output=True, text=True, timeout=90)
                res = {"test": "refresh", "run": run, "fast_mode": fast, "rc": r.returncode}
                for line in r.stdout.splitlines():
                    m = re.search(r"sync=(\d+)us lcdif_frames=(\d+)", line)
                    if not m:
                        continue
                    us, fr = int(m.group(1)), int(m.group(2))
                    if line.startswith("full refresh"):
                        res["full"] = [us, fr]
                    elif line.startswith("fast partial"):
                        res["fast"] = [us, fr]
                    elif line.startswith("quality partial"):
                        res["gray"] = [us, fr]
                    elif line.startswith("color bars") and "as color (mode 4)" in line:
                        res["color"] = [us, fr]
                    elif line.startswith("color bars") and "as color (mode 3)" in line:
                        res["color_mode3"] = [us, fr]
                out(**res)
                time.sleep(1)
    finally:
        try:
            os.unlink("/tmp/epframebuffer.lock")
        except OSError:
            pass
        subprocess.run(["systemctl", "reset-failed", "omarkable-session"])
        subprocess.run(["systemctl", "start", "omarkable-session"])
        t0 = mono()
        while mono() - t0 < 90 and not os.path.exists("/run/omarkable/panel-ready"):
            time.sleep(0.5)
        out(test="refresh-restore", panel_ready=os.path.exists("/run/omarkable/panel-ready"),
            seconds=round(mono() - t0, 1))


# ---------------------------------------------------------------- pen

def cmd_pen(args):
    runs = int(args[1]) if len(args) > 1 and args[0] == "--runs" else 3
    first_run = 0 if "--warmup" in args else 1
    here = os.path.dirname(os.path.abspath(__file__))
    ws0 = focused_workspace()
    ev = WindowEvents()
    pid = None
    try:
        swaymsg("workspace 9")
        k0 = len(ev.events)
        swaymsg("exec", "xournalpp")
        t0 = mono()
        while mono() - t0 < 40 and pid is None:
            for (te, change, aid, p) in ev.events[k0:]:
                if change == "new" and aid and "xournalpp" in aid.lower():
                    pid = p
            time.sleep(0.2)
        if pid is None:
            sys.exit("Xournal++ did not open")
        time.sleep(6)
        wait_quiet(2.5, 30)
        for run in range(first_run, runs + 1):
            r = subprocess.run([sys.executable, os.path.join(here, "pen-panel.py"), "write"], capture_output=True,
                               text=True, timeout=120)
            try:
                j = json.loads(r.stdout.strip().splitlines()[-1])
            except (ValueError, IndexError):
                j = {"error": (r.stderr or r.stdout)[-300:]}
            pl = (j.get("pen_last") or "").split(",")
            res = {"test": "pen", "run": run, "warmup": run == 0, "points": j.get("points"), "pen_mode": j.get("pen_mode"),
                   "lcdif_writing": j.get("lcdif_writing"), "lcdif_after": j.get("lcdif_after")}
            if len(pl) == 5:
                res.update(pen_points=int(pl[0]), p50_ms=float(pl[1]), p90_ms=float(pl[2]), max_ms=float(pl[3]),
                           missed=int(pl[4]))
            else:
                res["raw"] = j
            out(**res)
            time.sleep(4)
    finally:
        try:
            ctl("pen-stats off")
        except OSError:
            pass
        for p in (children_of(pid) if pid else []):  # SIGKILL: no emergency save, nothing written
            try:
                os.kill(p, signal.SIGKILL)
            except OSError:
                pass
        ev.stop()
        if ws0:
            swaymsg("workspace " + ws0)


# ---------------------------------------------------------------- conditions

def readf(path, default=None):
    try:
        with open(path) as f:
            return f.read().strip()
    except OSError:
        return default


def cmd_info(args):
    osr = dict(line.split("=", 1) for line in (readf("/etc/os-release", "") or "").splitlines() if "=" in line)
    conf = {}
    for line in (readf("/var/lib/omarkable/state/session.conf", "") or "").splitlines():
        if "=" in line and not line.lstrip().startswith("#"):
            k, v = line.split("=", 1)
            if k in ("OMK_POWER_PROFILE", "OMK_REFRESH_LEVEL", "OMK_COLOR", "OMK_SCALE", "OMK_ROTATION", "OMK_ROTATION_LOCKED", "OMK_AUTOSLEEP",
                     "OMK_RENDERER", "OMK_PANEL_ARGS"):
                conf[k] = v.strip().strip('"')
    bat = glob.glob("/sys/class/power_supply/max1726x*")
    udc = glob.glob("/sys/class/udc/*/state")
    bf = readf("/sys/devices/platform/busfreq/time_in_mode", "")
    panel_ver = subprocess.run(["sh", "-c", "%s/lib/ld-linux-aarch64.so.1 --library-path %s/lib %s --version 2>&1 | head -n 1"
                                % (V, V, PANEL)], capture_output=True, text=True).stdout.strip()
    out(test="info", kernel=os.uname().release, os_id=osr.get("ID"), os_version=osr.get("VERSION_ID", "").strip('"'),
        session=conf, governor=readf("/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor"),
        cpu_max_khz=readf("/sys/devices/system/cpu/cpu0/cpufreq/scaling_max_freq"),
        battery_pct=readf(bat[0] + "/capacity") if bat else None, battery_status=readf(bat[0] + "/status") if bat else None,
        usb_udc=sorted(readf(u) for u in udc), busfreq_time_in_mode=bf.replace("\n", " "), panel=panel_ver,
        uptime_s=round(boottime()), mem_total_mb=round(meminfo()["MemTotal"] / 1024))


def main():
    a = sys.argv[1:]
    if not a or a[0] in ("-h", "--help"):
        print(__doc__)
        return 0
    fn = {"bootpoll": cmd_bootpoll, "edges": cmd_edges, "sync": cmd_sync, "launch": cmd_launch, "mem": cmd_mem,
          "cpu": cmd_cpu, "disk": cmd_disk, "wifi": cmd_wifi, "refresh": cmd_refresh, "pen": cmd_pen,
          "info": cmd_info}.get(a[0])
    if not fn:
        sys.exit(__doc__)
    fn(a[1:])
    return 0


if __name__ == "__main__":
    sys.exit(main())

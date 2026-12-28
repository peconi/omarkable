#!/usr/bin/env python3
"""perf-host.py: the computer side of omarkable's published benchmarks (docs/benchmarks.md).

Runs on the computer the tablet is plugged into (macOS or Linux), with SSH aliases for both sides of
the tablet (`omk-full` for omarkable full mode, `omk-tablet` for the reMarkable side, each with its
own host key) and a second computer on the same Wi-Fi as the network peer (`--peer`, an SSH alias;
iperf3 must be installed there; this script starts its server for the test and stops it after).
Results are appended as JSON lines to --out (default tools/bench/results/<date>-perf/results.jsonl).
Addresses and network names are used on command lines only and never written to the results.

  perf-host.py push                 copy perf-tablet.py and apps/pen/tests/pen-panel.py to the tablet
  perf-host.py t ARGS...            run perf-tablet.py ARGS on the tablet, record its JSON lines
  perf-host.py boot N               N restarts with `systemctl reboot` in full mode: the restart command
                                    to the bar on the panel ("start to OS"), plus systemd-analyze
  perf-host.py switch N             N times: from full mode to the reMarkable side, then the switch
                                    back (install-full.sh switch, dry run then exactly its plan, as
                                    the Type Folio chord runs it) to the bar on the panel
  perf-host.py wifi N --peer ALIAS --peer-ip IP   iperf3 both ways, plus the internet download
  perf-host.py internet N           only the internet download (one curl of 99 MB from Cloudflare)
  perf-host.py usb N                scp of a 100 MB file over the USB cable, both ways
  perf-host.py release              drop the wake lock and remove the tablet-side folder

Every command first takes a 2 h kernel wake lock on the tablet (`omk-bench`), and again after each
restart: without it omarkable's auto-sleep suspends the tablet 10 minutes after the last real input
(starting apps through sway is not input), and only the power key brings it back.

MIT License, part of omarkable (https://github.com/peconi/omarkable).
"""
import json
import os
import re
import subprocess
import sys
import time

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", ".."))
FULL, STOCK = "omk-full", "omk-tablet"
TDIR = "/var/tmp/omk-bench"
OUT = os.environ.get("OMK_PERF_OUT") or os.path.join(ROOT, "tools/bench/results/2026-12-25-perf/results.jsonl")
RAW = os.path.join(os.path.dirname(OUT), "raw")
EDGE = os.environ.get("OMK_PERF_EDGE", "right")
DARKN = os.environ.get("OMK_PERF_DARK", "3000")
CDN_URL = os.environ.get("OMK_PERF_CDN", "https://speed.cloudflare.com/__down?bytes=99000000")


def log(msg):
    print(time.strftime("%H:%M:%S ") + msg, flush=True)


def record(obj):
    os.makedirs(os.path.dirname(OUT), exist_ok=True)
    obj.setdefault("date", time.strftime("%Y-%m-%dT%H:%M:%S%z"))
    with open(OUT, "a") as f:
        f.write(json.dumps(obj, sort_keys=True) + "\n")
    print("  " + json.dumps(obj, sort_keys=True), flush=True)


def raw(name, text):
    os.makedirs(RAW, exist_ok=True)
    with open(os.path.join(RAW, name), "a") as f:
        f.write(text)


def ssh(host, cmd, timeout=120, connect=5, check=False):
    r = subprocess.run(["ssh", "-o", "ConnectTimeout=%d" % connect, "-o", "BatchMode=yes", host, cmd],
                       capture_output=True, text=True, timeout=timeout)
    if check and r.returncode:
        raise RuntimeError("%s: %s failed (%d): %s" % (host, cmd, r.returncode, r.stderr.strip()[-300:]))
    return r


def stream(host, cmd, timeout=600, connect=5):
    """Run cmd, return [(mac_time_received, line)] and the exit status."""
    p = subprocess.Popen(["ssh", "-o", "ConnectTimeout=%d" % connect, "-o", "BatchMode=yes", host, cmd],
                         stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, bufsize=1)
    lines = []
    t0 = time.time()
    for line in p.stdout:
        lines.append((time.time(), line.rstrip("\n")))
        if time.time() - t0 > timeout:
            p.kill()
            break
    p.wait()
    return lines, p.returncode, p.stderr.read()


def tablet(args, host=FULL, timeout=900):
    keep_awake(host)
    lines, rc, err = stream(host, "python3 %s/perf-tablet.py %s" % (TDIR, args), timeout=timeout)
    objs = []
    for _, line in lines:
        if line.startswith("{"):
            o = json.loads(line)
            objs.append(o)
            record(o)
        else:
            print("  " + line, flush=True)
    if rc:
        log("tablet exit %d: %s" % (rc, err.strip()[-400:]))
    return objs


def keep_awake(host=FULL):
    """A 2 h kernel wake lock: omarkable's suspend helper refuses while a foreign lock is held, so the
    session's auto-sleep (10 min without input by default; app starts through swaymsg are not input)
    cannot take the tablet away mid-run. Lives in RAM: taken again after every restart."""
    ssh(host, "echo omk-bench 7200000000000 > /sys/power/wake_lock", timeout=20)


def cmd_release(args):
    ssh(FULL, "echo omk-bench > /sys/power/wake_unlock; rm -rf %s" % TDIR, timeout=20)
    log("wake lock released, %s removed" % TDIR)


def cmd_push(args):
    for src in ("tools/bench/perf/perf-tablet.py", "apps/pen/tests/pen-panel.py"):
        with open(os.path.join(ROOT, src), "rb") as f:
            data = f.read()
        r = subprocess.run(["ssh", FULL, "mkdir -p %s && cat > %s/%s" % (TDIR, TDIR, os.path.basename(src))],
                           input=data, capture_output=True)
        if r.returncode:
            sys.exit("push failed: %s" % r.stderr.decode()[-300:])
    keep_awake()
    log("pushed to %s:%s (wake lock held)" % (FULL, TDIR))


def sync_offset(lines, field=1):
    """Smallest (mac receive time - tablet clock) over the SYNC lines: the tablet clock on the mac's."""
    offs = []
    for t, line in lines:
        if line.startswith("SYNC "):
            v = line.split()
            offs.append(t - float(v[field]))
    return min(offs) if offs else None


def wait_ssh_poll(t0, limit=240):
    """Keep trying full mode until bootpoll runs; returns (lines, first ssh success on mac clock)."""
    while time.time() - t0 < limit:
        lines, rc, err = stream(FULL, "python3 %s/perf-tablet.py bootpoll --edge %s --dark %s" % (TDIR, EDGE, DARKN),
                                timeout=200, connect=2)
        if lines:
            return lines
        time.sleep(0.5)
    return None


def after_boot(kind, run, t0, lines, extra=None):
    j = None
    for _, line in lines:
        if line.startswith("{"):
            j = json.loads(line)
    off = sync_offset(lines, 1)
    keep_awake()
    res = {"test": kind, "run": run}
    if extra:
        res.update(extra)
    if j and j.get("bar") and off is not None:
        res.update(start_to_bar_s=round(j["bar"] + off - t0, 2), kernel_to_bar_s=round(j["bar"], 2),
                   kernel_to_panel_first_s=j.get("first_lcdif"), kernel_to_ssh_s=j.get("start"),
                   kernel_to_bridge_s=j.get("bridge_ctl"), kernel_start_after_cmd_s=round(off - t0, 2),
                   session_active_s=j.get("session_active"), boot_ok_s=j.get("boot_ok_active"),
                   bar_polls=j.get("polls"), bar_dark_seen=j.get("dark_seen"), bar_final_dark=j.get("bar_final_dark"),
                   bar_series=j.get("series"))
        if j.get("bar_complete"):
            res.update(start_to_bar_complete_s=round(j["bar_complete"] + off - t0, 2),
                       kernel_to_bar_complete_s=round(j["bar_complete"], 2))
    else:
        res.update(error="no bar seen", poll=j)
    # wait for the boot to finish, then systemd-analyze
    r = ssh(FULL, "systemctl is-system-running --wait; systemd-analyze time; "
                  "systemd-analyze critical-chain omarkable-session.service --no-pager; "
                  "systemd-analyze blame --no-pager | head -n 15", timeout=200)
    txt = r.stdout
    raw("systemd-analyze.txt", "=== %s run %d %s\n%s\n" % (kind, run, time.strftime("%F %T"), txt))
    m = re.search(r"Startup finished in ([\d.]+)(ms|s) \(kernel\) \+ (?:([\d.]+)min )?([\d.]+)(ms|s) \(userspace\)", txt)
    if m:
        k = float(m.group(1)) / (1000 if m.group(2) == "ms" else 1)
        u = float(m.group(4)) / (1000 if m.group(5) == "ms" else 1) + 60 * float(m.group(3) or 0)
        res.update(sd_kernel_s=round(k, 2), sd_userspace_s=round(u, 2))
    m = re.search(r"graphical.target reached after ([\d.]+)(ms|s)|multi-user.target reached after ([\d.]+)(ms|s)", txt)
    if m:
        res["sd_target_reached_s"] = float(m.group(1) or m.group(3)) / (1000 if (m.group(2) or m.group(4)) == "ms" else 1)
    first = txt.splitlines()[0].strip() if txt else ""
    res["system_state"] = first
    record(res)
    return res


def cmd_boot(args):
    n = int(args[0]) if args else 3
    for run in range(1, n + 1):
        log("boot run %d: settle" % run)
        ssh(FULL, "systemctl is-system-running --wait", timeout=200)
        time.sleep(20)
        pre, _, _ = stream(FULL, "python3 %s/perf-tablet.py sync 5" % TDIR)
        off_old = sync_offset(pre, 2)  # tablet wall clock of the old boot on the mac's clock
        t0 = time.time()
        log("boot run %d: systemctl reboot" % run)
        try:
            ssh(FULL, "systemctl reboot", timeout=15)
        except subprocess.TimeoutExpired:
            pass
        time.sleep(5)
        lines = wait_ssh_poll(t0)
        if not lines:
            record({"test": "boot", "run": run, "error": "full mode did not come back within 240 s"})
            return
        extra = {}
        r = ssh(FULL, "journalctl -b -1 -o short-unix -n 1 --no-pager -q")
        m = re.match(r"\s*([\d.]+)", r.stdout)
        if m and off_old is not None:
            extra["shutdown_s"] = round(float(m.group(1)) + off_old - t0, 2)
        after_boot("boot", run, t0, lines, extra)


def cmd_switch(args):
    n = int(args[0]) if args and args[0].isdigit() else 3
    from_stock = "--from-stock" in args  # the tablet already runs the reMarkable software
    for run in range(1, n + 1):
        t_rm = t_up = None
        if not (from_stock and run == 1):
            log("switch run %d: to the reMarkable side" % run)
            ssh(FULL, "systemctl is-system-running --wait", timeout=200)
            t_rm = time.time()
            try:
                ssh(FULL, "omarkable-reboot-to-remarkable --yes", timeout=30)
            except subprocess.TimeoutExpired:
                pass
            time.sleep(8)
            while time.time() - t_rm < 240:
                r = ssh(STOCK, "systemctl is-active xochitl", timeout=20, connect=2)
                if r.stdout.strip() == "active":
                    t_up = time.time()
                    break
                time.sleep(1)
            if t_up is None:
                record({"test": "switch", "run": run, "error": "reMarkable side not up within 240 s"})
                return
            log("switch run %d: reMarkable side up (xochitl active %.1f s after the command)" % (run, t_up - t_rm))
        # the switch refuses until the reMarkable software has run for 2 minutes (its own start check,
        # rm-sanity, clears roota_errcnt at 60 s): a user would have used it for a while anyway
        while True:
            r = ssh(STOCK, "cut -d. -f1 /proc/uptime; cat /sys/devices/platform/lpgpr/roota_errcnt", timeout=20)
            v = r.stdout.split()
            if len(v) == 2 and int(v[0]) >= 135 and v[1] == "0":
                break
            time.sleep(5)
        t0 = time.time()
        r = ssh(STOCK, "sh /home/root/omarkable/payload/full/install-full.sh switch", timeout=120)
        m = re.search(r"To perform exactly this plan: (.*)$", r.stdout, re.M)
        if not m or "BLOCKED" in r.stdout:
            raw("switch-plan-%d.txt" % run, r.stdout + r.stderr)
            record({"test": "switch", "run": run, "error": "no plan (see raw/switch-plan-%d.txt)" % run})
            return
        t_plan = time.time()
        cmd = m.group(1)
        if cmd.startswith("/"):
            cmd = "sh " + cmd
        try:
            r = ssh(STOCK, cmd, timeout=120)
        except subprocess.TimeoutExpired:
            pass
        t_exec = time.time()
        lines = wait_ssh_poll(t0)
        if not lines:
            record({"test": "switch", "run": run, "error": "full mode did not come back within 240 s"})
            return
        after_boot("switch", run, t0, lines, {"rm_side_xochitl_after_cmd_s": round(t_up - t_rm, 1) if t_up else None,
                                              "plan_s": round(t_plan - t0, 2), "execute_s": round(t_exec - t_plan, 2)})


def cmd_wifi(args):
    n = int(args[0]) if args and args[0].isdigit() else 3
    peer = args[args.index("--peer") + 1]
    ip = args[args.index("--peer-ip") + 1]
    ipf = "iperf3"
    if ssh(FULL, "command -v iperf3").returncode:
        ipf = "LD_LIBRARY_PATH=%s/x/usr/lib %s/x/usr/bin/iperf3" % (TDIR, TDIR)
    tablet("wifi")
    ssh(peer, "PATH=/opt/homebrew/bin:/usr/local/bin:$PATH; pkill -f 'iperf3 -s -D -p 5201'; "
              "iperf3 -s -D -p 5201 --logfile /tmp/omk-iperf3.log", check=True)
    try:
        time.sleep(1)
        for run in range(1, n + 1):
            res = {"test": "wifi-iperf3", "run": run, "seconds": 10}
            for name, flag in (("tablet_to_peer_mbps", ""), ("peer_to_tablet_mbps", "-R")):
                r = ssh(FULL, "%s -c %s -p 5201 -t 10 -J %s" % (ipf, ip, flag), timeout=60)
                try:
                    j = json.loads(r.stdout)
                    res[name] = round(j["end"]["sum_received"]["bits_per_second"] / 1e6, 1)
                    if not flag:
                        res["retransmits"] = j["end"]["sum_sent"].get("retransmits")
                except (ValueError, KeyError):
                    res[name] = None
                    res["error_" + name] = (r.stderr or r.stdout)[-200:].replace(ip, "PEER")
                time.sleep(2)
            record(res)
        tablet("wifi")
    finally:
        ssh(peer, "pkill -f 'iperf3 -s -D -p 5201'; rm -f /tmp/omk-iperf3.log")
    cmd_internet([str(n)])


def cmd_internet(args):
    """One curl download per run from a CDN (Cloudflare's speed endpoint caps a request below 100 MB)."""
    n = int(args[0]) if args else 3
    keep_awake()
    for run in range(1, n + 1):
        r = ssh(FULL, "curl -s -o /dev/null -w '%%{speed_download} %%{size_download} %%{time_total} %%{http_code}' '%s'"
                % CDN_URL, timeout=300)
        v = r.stdout.split()
        if len(v) == 4:
            record({"test": "wifi-internet", "run": run, "bytes_per_s": round(float(v[0])), "bytes": int(float(v[1])),
                    "seconds": round(float(v[2]), 2), "http": v[3], "url": CDN_URL})
        time.sleep(2)


def cmd_usb(args):
    n = int(args[0]) if args else 3
    scratch = os.environ.get("TMPDIR", "/tmp")
    src = os.path.join(scratch, "omk-bench-100M")
    dst = os.path.join(scratch, "omk-bench-100M.back")
    with open(src, "wb") as f:
        f.write(os.urandom(100 * 1000 * 1000))
    ssh(FULL, "head -c 100000000 /dev/urandom > /tmp/omk-bench-100M", check=True)
    r = subprocess.run(["ssh", "-v", FULL, "true"], capture_output=True, text=True)
    cipher = re.search(r"kex: server->client cipher: (\S+)", r.stderr)
    try:
        for run in range(1, n + 1):
            t0 = time.time()
            subprocess.run(["scp", "-q", src, FULL + ":/tmp/omk-bench-up"], check=True)
            up = time.time() - t0
            t0 = time.time()
            subprocess.run(["scp", "-q", FULL + ":/tmp/omk-bench-100M", dst], check=True)
            down = time.time() - t0
            ssh(FULL, "rm -f /tmp/omk-bench-up")
            record({"test": "usb-scp", "run": run, "bytes": 100000000, "to_tablet_MBps": round(100 / up, 1),
                    "from_tablet_MBps": round(100 / down, 1), "to_tablet_s": round(up, 2), "from_tablet_s": round(down, 2),
                    "cipher": cipher.group(1) if cipher else None})
            time.sleep(2)
    finally:
        ssh(FULL, "rm -f /tmp/omk-bench-100M /tmp/omk-bench-up")
        for p in (src, dst):
            if os.path.exists(p):
                os.unlink(p)


def main():
    a = sys.argv[1:]
    if not a or a[0] in ("-h", "--help"):
        print(__doc__)
        return 0
    cmd = a.pop(0)
    if cmd == "t":
        tablet(" ".join(a))
        return 0
    fn = {"push": cmd_push, "boot": cmd_boot, "switch": cmd_switch, "wifi": cmd_wifi, "usb": cmd_usb, "release": cmd_release,
          "internet": cmd_internet}.get(cmd)
    if not fn:
        sys.exit(__doc__)
    fn(a)
    return 0


if __name__ == "__main__":
    sys.exit(main())

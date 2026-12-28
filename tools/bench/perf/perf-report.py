#!/usr/bin/env python3
"""perf-report.py: docs/benchmarks.json and docs/benchmarks.md from the benchmark results.

  python3 tools/bench/perf/perf-report.py [RESULTS.jsonl]    write both files
  python3 tools/bench/perf/perf-report.py --check [RESULTS]  exit 1 if either file is not current

RESULTS defaults to tools/bench/results/2026-12-25-perf/results.jsonl (JSON lines written by
perf-host.py and perf-tablet.py). Every published value is the median of its runs; the runs, the unit,
the method and the conditions go into the JSON, which the website reads. The Markdown is rendered from
the JSON only, so the two never disagree.

MIT License, part of omarkable (https://github.com/peconi/omarkable).
"""
import json
import os
import statistics
import sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", ".."))
DEFAULT = os.path.join(ROOT, "tools/bench/results/2026-12-25-perf/results.jsonl")
JSON_OUT = os.path.join(ROOT, "docs/benchmarks.json")
MD_OUT = os.path.join(ROOT, "docs/benchmarks.md")

CABLE = "on the USB cable (the memory bus held at its high set point, 3000 MT/s; on battery it scales)"

M_BOOT = ("A real restart from the omarkable desktop: `systemctl reboot` over SSH, timed on the computer from "
          "the command until the panel image (the bridge's `dump`, polled about 5 times a second from the "
          "moment SSH answers) shows the bar. Tablet times are put on the computer's clock with SYNC lines "
          "(CLOCK_BOOTTIME read on the tablet, stamped on arrival; the smallest offset wins). Includes the old "
          "system's shutdown and the firmware, so a start from power-off is shorter by the shutdown time.")
M_KBAR = ("CLOCK_BOOTTIME on the tablet (0 = the kernel's clock starts) when the panel image first showed the "
          "bar, same runs as the restart. Firmware (SPL, Arm Trusted Firmware, OP-TEE, U-Boot) and loading "
          "the kernel come before it.")
M_COMPLETE = (" The usable desktop is the bar complete: the first panel image whose bar has at least 95 % of the "
              "dark pixels it settles at (the dump is polled until the bar has not changed for 3 s); the first "
              "bar items come about 4 s earlier.")
M_FIRST = " Here the first panel image with any of the bar's items (more than 3000 dark pixels along its edge)."
M_FIRMWARE = ("The time from the restart command to the kernel's clock starting (SYNC lines), minus the shutdown "
              "part below: SPL, Arm Trusted Firmware, OP-TEE, U-Boot, loading and unpacking the kernel (plus "
              "systemd's last shutdown steps after journald stops).")
M_POWERON = ("Firmware and kernel loading plus the kernel start to the usable desktop, per restart: what a start from "
             "power-off takes once the power key is pressed (the key's own hold time not counted). An estimate "
             "because a cold start was not timed (nobody at the tablet to press the key).")
M_SWITCH = ("From the reMarkable software running (xochitl up for 30 s) to the omarkable bar on the panel: "
            "`install-full.sh switch` (the dry run), then exactly the command it prints (the plan id and "
            "the phrase), which is what the Type Folio chord launcher runs; then the restart, timed like "
            "the restart above.")
M_CHAIN = ("`systemd-analyze critical-chain omarkable-session.service` and `blame` after each restart (raw output in "
           "`tools/bench/results/2026-12-25-perf/raw/systemd-analyze.txt`): the desktop service waits for "
           "omarkable-storage, which opens the home on the reMarkable's data partition with the reMarkable's own "
           "key (OP-TEE) and is the longest step before it; userspace times count from systemd's start.")
M_SDA = "`systemd-analyze time` after each restart (kernel and userspace; no firmware figure on this board)."
M_DISK = ("fio 3 on a 512 MiB file in a scratch folder of the home (`/home/omk`, on the reMarkable's data "
          "partition, ext4 inside its dm-crypt mapping, so encryption is included), O_DIRECT, libaio. "
          "Sequential: 1 MiB blocks, queue depth 8, the page cache dropped first, the write with an fsync at "
          "the end. Random: 4 KiB blocks, 20 s each at queue depth 32 (15 s at depth 1). The file and "
          "folder are deleted after each run.")
M_RAW = ("`dd if=/dev/mmcblk0 of=/dev/null bs=1M count=512 skip=2048 iflag=direct`: the eMMC itself, read "
         "only, with no file system and no encryption in between.")
M_IPERF = ("iperf3 3 between the tablet (client) and a Mac mini on the same home network (server; the mini "
           "wired to the router), 10 s per direction, one TCP stream, default window; the receiver's figure. "
           "The tablet's signal and bit rate from `iw dev wlan0 link` around the runs.")
M_NET = ("One `curl` download of 99 MB from Cloudflare's speed test endpoint "
         "(`https://speed.cloudflare.com/__down?bytes=99000000`; it refuses 100 MB and more) over Wi-Fi to "
         "/dev/null, curl's own average speed, so it includes the connection setup and TCP's ramp-up. The "
         "home's own internet link, not only the tablet, sets this number.")
M_RSSI = "`iw dev wlan0 link` signal before and after the iperf3 runs."
M_LAUNCH = ("The app started the way the session starts it (`swaymsg exec`, or the resident grid for the "
            "app grid and Settings) on an empty workspace after the panel had driven no frame for 2.5 s and "
            "away from the bar clock's minute change; timed to the first display-controller (LCDIF) frame "
            "after the start, which is when the panel starts to show the app (/proc/interrupts polled every "
            "5 ms; for an app window, the first frame after sway mapped it, so a bar item drawn meanwhile does not "
            "count). One warm-up start first, so the files are in the page cache (a warm start). Brave with "
            "a scratch profile and a Wikipedia article; KOReader and Xournal++ with the user's own settings, "
            "killed without saving.")
M_SETTLE = ("Same runs: the last LCDIF frame before 3 s without one, so the app's own drawing, the bridge's "
            "fast updates and its gray cleanup pass (1 s after the last change) are all done.")
M_PEN = ("`apps/pen/tests/pen-panel.py write` (docs/pen.md): 4 handwriting-like strokes, 724 synthetic pen "
         "reports at 240 Hz written into the real pen node, so they take the real path (the bridge's pen "
         "reader, libinput, sway, Xournal++, screencopy). The bridge's own latency per report, evdev event "
         "to the swap that holds its ink; the panel starts driving about 70 to 130 ms after the swap "
         "(docs/pen.md). Higher than the 55.8 ms (p50) of docs/pen.md, which was measured at interface scale 2 and "
         "color off; which of the differences (scale 1.75 here, color all) costs the time was not isolated.")
M_REFRESH = ("The panel bridge's `--test-pattern` with the session stopped (only one display engine may run): "
             "reMarkable's engine's own completion wait (`sync()`) for one update, the waveform time on the "
             "glass. Full: the whole panel with the full-refresh flag. Partial updates: a 300 x 300 box in "
             "the fast modes (2 Animation, the default for typing; 1 Mono; 0 Pen), a 300 x 300 gray box in "
             "mode 3 (UI, the gray cleanup), color bars 1047 x 200 in mode 4 (Content, color).")
M_MEM = ("`/proc/meminfo` MemAvailable (memory programs can still get without swapping) at the idle "
         "desktop after a restart, 3 readings 20 s apart.")
M_MEMB = ("MemAvailable 30 s after Brave was started with a Wikipedia article (the launch runs), and the "
          "proportional set size (PSS, shared pages split between the processes that use them) of all of "
          "Brave's processes from `/proc/PID/smaps_rollup`. With Brave open the panel did not settle within 30 s "
          "(about 80 display frames a second went on), so Brave has no settled time.")
M_CPU = ("`/proc/stat`: idle plus iowait share of all four cores over 60 s at the idle desktop (the minute "
         "clock and the SSH session that measured included).")
M_USB = ("`scp` of a 100 MB file of random bytes between the computer (a MacBook) and the tablet over the "
         "USB-C cable (the USB Ethernet gadget), to the tablet's RAM (`/tmp`) and back, timed on the "
         "computer; SSH's cipher in the conditions.")

# id, group, label, test, field, unit, scale, method, condition keys, headline
METRICS = [
    ("start_to_os", "Start to OS", "Restart to the usable desktop (start to OS)", "boot", "start_to_bar_complete_s", "s", 1,
     M_BOOT + M_COMPLETE, ["cable"], True),
    ("start_to_bar_first", "Start to OS", "Restart to the first bar items on the panel", "boot", "start_to_bar_s", "s", 1,
     M_BOOT + M_FIRST, ["cable"], False),
    ("poweron_to_desktop", "Start to OS", "Power-on to the usable desktop (ESTIMATE)", "boot", "poweron_est_s", "s", 1,
     M_POWERON, ["cable"], True),
    ("kernel_to_desktop", "Start to OS", "Kernel start to the usable desktop", "boot", "kernel_to_bar_complete_s", "s", 1,
     M_KBAR, ["cable"], False),
    ("firmware", "Start to OS", "Firmware and kernel loading (ESTIMATE)", "boot", "firmware_s", "s", 1, M_FIRMWARE,
     ["cable"], False),
    ("shutdown", "Start to OS", "Shutdown part of the restart", "boot", "shutdown_s", "s", 1,
     "The previous boot's last journal entry (`journalctl -b -1`), on the computer's clock through SYNC lines "
     "taken before the restart, minus the restart command's time (systemd's last steps after journald stops "
     "are not in it).", ["cable"], False),
    ("start_to_os_from_remarkable", "Start to OS", "From the reMarkable software to the usable omarkable desktop",
     "switch", "start_to_bar_complete_s", "s", 1, M_SWITCH + M_COMPLETE, ["cable"], True),
    ("switch_plan", "Start to OS", "Switch: the dry run (plan)", "switch", "plan_s", "s", 1, M_SWITCH, ["cable"], False),
    ("switch_execute", "Start to OS", "Switch: performing the plan until the reMarkable side goes down", "switch",
     "execute_s", "s", 1, M_SWITCH, ["cable"], False),
    ("switch_kernel_to_desktop", "Start to OS", "Switch: kernel start to the usable desktop", "switch",
     "kernel_to_bar_complete_s", "s", 1, M_KBAR, ["cable"], False),
    ("to_remarkable", "Start to OS", "Restart into the reMarkable software (until xochitl runs)", "switch",
     "rm_side_xochitl_after_cmd_s", "s", 1,
     "`omarkable-reboot-to-remarkable --yes` in full mode, timed on the computer until `systemctl is-active xochitl` "
     "answers active on the reMarkable side (polled once a second; xochitl then still draws its own first screen).",
     ["cable"], False),
    ("systemd_kernel", "Start to OS", "systemd-analyze: kernel", "boot", "sd_kernel_s", "s", 1, M_SDA, ["cable"], False),
    ("systemd_userspace", "Start to OS", "systemd-analyze: userspace", "boot", "sd_userspace_s", "s", 1, M_SDA,
     ["cable"], False),
    ("sd_session_start", "Start to OS", "systemd: the desktop service starts", "sd-boot", "session_start_s", "s", 1,
     M_CHAIN, ["cable"], False),
    ("sd_storage", "Start to OS", "systemd: opening the home (omarkable-storage)", "sd-boot", "storage_s", "s", 1,
     M_CHAIN, ["cable"], False),
    ("disk_seq_read", "Storage", "Sequential read (home, encrypted)", "disk", "seq_read_MBps", "MB/s", 1, M_DISK,
     ["cable"], True),
    ("disk_seq_write", "Storage", "Sequential write (home, encrypted)", "disk", "seq_write_MBps", "MB/s", 1, M_DISK,
     ["cable"], True),
    ("disk_rand_read_qd32", "Storage", "Random 4K read, queue depth 32", "disk", "rand4k_read_iops_qd32", "IOPS", 1,
     M_DISK, ["cable"], True),
    ("disk_rand_write_qd32", "Storage", "Random 4K write, queue depth 32", "disk", "rand4k_write_iops_qd32", "IOPS", 1,
     M_DISK, ["cable"], True),
    ("disk_rand_read_qd1", "Storage", "Random 4K read, queue depth 1", "disk", "rand4k_read_iops_qd1", "IOPS", 1,
     M_DISK, ["cable"], False),
    ("disk_raw_read", "Storage", "Sequential read (raw eMMC)", "disk-raw", "raw_seq_read_MBps", "MB/s", 1, M_RAW,
     ["cable"], False),
    ("wifi_down", "Network", "Wi-Fi download (LAN peer to tablet)", "wifi-iperf3", "peer_to_tablet_mbps", "Mbit/s", 1,
     M_IPERF, ["cable", "wifi"], True),
    ("wifi_up", "Network", "Wi-Fi upload (tablet to LAN peer)", "wifi-iperf3", "tablet_to_peer_mbps", "Mbit/s", 1,
     M_IPERF, ["cable", "wifi"], True),
    ("internet_download", "Network", "Internet download (one file from a CDN)", "wifi-internet", "bytes_per_s", "MB/s",
     1e-6, M_NET, ["cable", "wifi"], True),
    ("wifi_signal", "Network", "Wi-Fi signal during the tests", "wifi", "signal_dbm", "dBm", 1, M_RSSI, ["wifi"], False),
    ("usb_to_tablet", "Network", "USB cable: scp to the tablet", "usb-scp", "to_tablet_MBps", "MB/s", 1, M_USB,
     ["cable", "usb"], True),
    ("usb_from_tablet", "Network", "USB cable: scp from the tablet", "usb-scp", "from_tablet_MBps", "MB/s", 1, M_USB,
     ["cable", "usb"], True),
]
for app, label in (("foot", "Terminal (foot)"), ("brave", "Brave"), ("xournalpp", "Xournal++"),
                   ("koreader", "KOReader"), ("grid", "App grid"), ("settings", "Settings")):
    METRICS.append(("launch_%s" % app, "App launch", "%s: first frame on the panel" % label, "launch:" + app,
                    "first_frame_s", "s", 1, M_LAUNCH, ["cable", "warm"], True))
    METRICS.append(("launch_%s_settled" % app, "App launch", "%s: panel settled" % label, "launch:" + app,
                    "settled_s", "s", 1, M_SETTLE, ["cable", "warm"], False))
METRICS += [
    ("pen_latency_p50", "Pen and panel", "Pen to ink, median (p50)", "pen", "p50_ms", "ms", 1, M_PEN, ["cable"], True),
    ("pen_latency_p90", "Pen and panel", "Pen to ink, p90", "pen", "p90_ms", "ms", 1, M_PEN, ["cable"], True),
    ("refresh_pen", "Pen and panel", "Panel update: pen (mode 0)", "refresh:0", "fast", "s", 1e-6, M_REFRESH,
     ["session_stopped"], False),
    ("refresh_mono", "Pen and panel", "Panel update: fast mono (mode 1)", "refresh:1", "fast", "s", 1e-6, M_REFRESH,
     ["session_stopped"], True),
    ("refresh_fast", "Pen and panel", "Panel update: fast, typing (mode 2)", "refresh:2", "fast", "s", 1e-6, M_REFRESH,
     ["session_stopped"], True),
    ("refresh_gray", "Pen and panel", "Panel update: gray (mode 3)", "refresh:2", "gray", "s", 1e-6, M_REFRESH,
     ["session_stopped"], True),
    ("refresh_color", "Pen and panel", "Panel update: color (mode 4)", "refresh:2", "color", "s", 1e-6, M_REFRESH,
     ["session_stopped"], True),
    ("refresh_full", "Pen and panel", "Panel update: full refresh", "refresh:2", "full", "s", 1e-6, M_REFRESH,
     ["session_stopped"], True),
    ("mem_total", "Memory and CPU", "Memory the kernel manages", "mem", "mem_total_mb", "MB", 1,
     "`/proc/meminfo` MemTotal (2 GB fitted; the rest is reserved by firmware and the kernel).", [], False),
    ("mem_available_idle", "Memory and CPU", "Free memory at the idle desktop", "mem", "mem_available_mb", "MB", 1,
     M_MEM, ["cable"], True),
    ("mem_available_brave", "Memory and CPU", "Free memory with Brave open", "launch:brave", "mem_available_mb", "MB",
     1, M_MEMB, ["cable"], True),
    ("brave_pss", "Memory and CPU", "Brave's memory (all processes, PSS)", "launch:brave", "brave_pss_mb", "MB", 1,
     M_MEMB, ["cable"], False),
    ("cpu_idle", "Memory and CPU", "CPU idle at the desktop", "cpu", "idle_pct", "%", 1, M_CPU, ["cable"], True),
]


def load(path):
    rows = []
    with open(path) as f:
        for line in f:
            line = line.strip()
            if line.startswith("{"):
                rows.append(json.loads(line))
    sda = os.path.join(os.path.dirname(path), "raw", "systemd-analyze.txt")
    if os.path.exists(sda):
        for block in open(sda).read().split("=== ")[1:]:
            head = block.split("\n", 1)[0].split()
            r = {"test": "sd-" + head[0], "date": "%sT%s" % (head[-2], head[-1]) if len(head) >= 2 else None}
            for line in block.splitlines():
                t = line.split()
                if "target reached after" in line:
                    v = t[t.index("after") + 1]
                    r["target_s"] = float(v[:-2]) / 1000 if v.endswith("ms") else float(v[:-1])
                elif len(t) == 2 and t[1] == "omarkable-storage.service":
                    v = t[0]
                    r["storage_s"] = float(v[:-2]) / 1000 if v.endswith("ms") else float(v[:-1])
                elif line.startswith("omarkable-session.service @"):
                    r["session_start_s"] = float(t[1][1:-1]) if t[1].endswith("s") and not t[1].endswith("ms") else None
            rows.append(r)
    for r in rows:
        if r.get("test") == "boot" and r.get("shutdown_s") is not None and r.get("kernel_start_after_cmd_s") is not None:
            r["firmware_s"] = round(r["kernel_start_after_cmd_s"] - r["shutdown_s"], 2)
            if r.get("kernel_to_bar_complete_s") is not None:
                r["poweron_est_s"] = round(r["firmware_s"] + r["kernel_to_bar_complete_s"], 2)
    return rows


def select(rows, test):
    name, _, arg = test.partition(":")
    out = []
    for r in rows:
        if r.get("test") != name or r.get("warmup") or r.get("error"):
            continue
        if name == "launch" and r.get("app") != arg:
            continue
        if name == "refresh" and str(r.get("fast_mode")) != arg:
            continue
        out.append(r)
    return out


def value_of(r, field):
    v = r.get(field)
    if isinstance(v, list):  # [microseconds, lcdif frames]
        return v[0]
    return v


def color_level(rows, sel):
    """The color level the runs ran at: a person changed it on the tablet during the session (recorded
    as a settings-change row), so it is read per run from the dates."""
    ch = sorted((r["date"], r["OMK_COLOR"]) for r in rows if r.get("test") == "settings-change" and "OMK_COLOR" in r)
    info = [r for r in rows if r.get("test") == "info"]
    first = ((info[0].get("session") or {}).get("OMK_COLOR", "off")) if info else "off"
    levels = []
    for r in sel:
        lv = first
        for d, v in ch:
            if r.get("date", "") >= d:
                lv = v
        if lv not in levels:
            levels.append(lv)
    return ", then ".join(levels) if levels else first


def conditions(rows, keys, sel=()):
    info = [r for r in rows if r.get("test") == "info"]
    i = info[-1] if info else {}
    sess = dict(i.get("session") or {})
    sess["OMK_COLOR"] = color_level(rows, sel)
    c = {"mode": "full mode (root_b)", "kernel": i.get("kernel"), "os_version": i.get("os_version"),
         "power_profile": sess.get("OMK_POWER_PROFILE", "balanced"), "refresh_level": sess.get("OMK_REFRESH_LEVEL", "balanced"),
         "color_level": sess.get("OMK_COLOR", "off"), "interface_scale": sess.get("OMK_SCALE", "2"),
         "renderer": "pixman (CPU)"}
    if "cable" in keys:
        c["on_cable"] = True
        c["memory_bus"] = CABLE
    if "session_stopped" in keys:
        c["on_cable"] = True
        c["session"] = "stopped for the test (only one display engine may drive the panel)"
    if "warm" in keys:
        c["page_cache"] = "warm (one start before the measured runs)"
    if "wifi" in keys:
        w = [r for r in rows if r.get("test") == "wifi"]
        if w:
            c["wifi_signal_dbm"] = [r.get("signal_dbm") for r in w]
            c["wifi_freq_mhz"] = w[-1].get("freq_mhz")
            c["wifi_tx_mode"] = w[-1].get("tx_mode")
            c["wifi_width_mhz"] = w[-1].get("width_mhz")
            c["wifi_power_save"] = w[-1].get("power_save")
    if "usb" in keys:
        u = [r for r in rows if r.get("test") == "usb-scp"]
        if u:
            c["ssh_cipher"] = u[-1].get("cipher")
    return c


def build(rows):
    metrics = []
    for (mid, group, label, test, field, unit, scale, method, ckeys, headline) in METRICS:
        sel = [r for r in select(rows, test) if value_of(r, field) is not None]
        if not sel:
            continue
        runs = [value_of(r, field) * scale for r in sel]
        nd = 0 if unit in ("IOPS", "MB", "dBm") else (2 if unit in ("s", "MB/s") else 1)
        runs = [round(v, nd) if nd else int(round(v)) for v in runs]
        med = statistics.median(runs)
        med = round(med, nd) if nd else int(round(med))
        dates = sorted(r.get("date", "") for r in sel)
        metrics.append({"id": mid, "group": group, "metric": label, "value": med, "unit": unit, "runs": runs,
                        "stat": "median of %d" % len(runs), "headline": headline, "method": method,
                        "date": dates[-1][:10] if dates and dates[-1] else None, "conditions": conditions(rows, ckeys, sel)})
    info = [r for r in rows if r.get("test") == "info"]
    i = info[-1] if info else {}
    return {"schema": 1, "project": "omarkable", "device": "reMarkable Paper Pro (i.MX 8M Mini QuadLite, 4x Cortex-A53, "
            "2 GB LPDDR4, eMMC, NXP IW611 Wi-Fi 6, color e-ink 2160x1620 at 229 ppi)",
            "software": {"mode": "full mode", "kernel": i.get("kernel"), "os_version": i.get("os_version"),
                         "panel_bridge": i.get("panel")},
            "generated_by": "tools/bench/perf/perf-report.py from tools/bench/results/2026-12-25-perf/results.jsonl",
            "metrics": metrics}


def fmt(v, unit):
    if isinstance(v, float):
        s = ("%.2f" % v).rstrip("0").rstrip(".") if unit in ("s", "MB/s") else ("%.1f" % v).rstrip("0").rstrip(".")
    else:
        s = str(v)
    return s + ("" if unit == "%" else " ") + unit


def render_md(doc):
    cond0 = doc["metrics"][0]["conditions"] if doc["metrics"] else {}
    L = ["# Benchmarks", "",
         "How fast omarkable is on a real reMarkable Paper Pro: start-up, storage, network, app launch, pen and "
         "panel, memory. Every number is the median of its runs, measured on the tablet in full mode on the "
         "date shown; the method of each is below the tables. `docs/benchmarks.json` holds the same numbers with "
         "every run, unit, method and condition for the website; this page is rendered from it by "
         "`tools/bench/perf/perf-report.py` (never edit it by hand). The scripts are in `tools/bench/perf/`.", "",
         "Device: %s. Software: %s, kernel `%s`, panel bridge `%s`." % (
             doc["device"], doc["software"]["mode"], doc["software"]["kernel"], doc["software"]["panel_bridge"]), "",
         "Conditions that apply to almost every number: the tablet sat on its USB-C cable to a computer, because that "
         "cable is the measuring link. The cable holds the memory bus at its high set point (3000 MT/s; "
         "docs/hardware.md section 8.3), so on battery the idle bus scales down and a first key or tap after a "
         "pause can take longer (omarkable's kernel raises the bus on every input event). The settings were the "
         "owner's as found: power profile %s, refresh level %s, interface scale %s, auto-sleep 10 minutes, "
         "renderer pixman (CPU). The color level was \"all\" until 14:05, when it was switched off on the tablet "
         "itself (with a theme change; not by the benchmark), so each method below says which level its runs had. "
         "The refresh and color levels change only the settled times (the gray or color pass after a change), not "
         "the first frame. Restarts and the panel waveform test closed the apps the owner had open; his settings "
         "were not changed." % (cond0.get("power_profile"), cond0.get("refresh_level"),
                                 cond0.get("interface_scale")), ""]
    groups = []
    for m in doc["metrics"]:
        if m["group"] not in groups:
            groups.append(m["group"])
    for g in groups:
        L += ["## %s" % g, "", "| Metric | Median | Runs | Method |", "| --- | --- | --- | --- |"]
        for m in doc["metrics"]:
            if m["group"] != g:
                continue
            runs = ", ".join(fmt(v, m["unit"]).rsplit(" ", 1)[0] if m["unit"] != "%" else fmt(v, "%")[:-1]
                             for v in m["runs"])
            L.append("| %s%s | %s | %s | [method](#method-%s) |" % (m["metric"], " (headline)" if m["headline"] else "",
                                                             fmt(m["value"], m["unit"]), runs,
                                                             m["id"].replace("_", "-")))
        L.append("")
    L += ["## Methods", ""]
    for m in doc["metrics"]:
        c = m["conditions"]
        cond = "; ".join("%s: %s" % (k.replace("_", " "), v) for k, v in c.items()
                         if k not in ("mode", "kernel", "os_version", "renderer", "memory_bus", "power_profile",
                                      "refresh_level", "color_level", "interface_scale"))
        L += ['<a id="method-%s"></a>' % m["id"].replace("_", "-"), "",
              "**%s** (%s, %s, %s). %s%s" % (m["metric"], fmt(m["value"], m["unit"]), m["stat"], m["date"], m["method"],
                                            (" Conditions: %s." % cond) if cond else ""), ""]
    return "\n".join(L).rstrip() + "\n"


def main():
    a = sys.argv[1:]
    check = "--check" in a
    a = [x for x in a if x != "--check"]
    doc = build(load(a[0] if a else DEFAULT))
    j = json.dumps(doc, indent=2, ensure_ascii=False) + "\n"
    md = render_md(doc)
    if check:
        bad = [p for p, text in ((JSON_OUT, j), (MD_OUT, md)) if not os.path.exists(p) or open(p).read() != text]
        if bad:
            print("perf-report: not current: " + ", ".join(os.path.relpath(p, ROOT) for p in bad))
            return 1
        print("perf-report: docs/benchmarks.json and docs/benchmarks.md are current")
        return 0
    with open(JSON_OUT, "w") as f:
        f.write(j)
    with open(MD_OUT, "w") as f:
        f.write(md)
    print("perf-report: wrote %d metrics" % len(doc["metrics"]))
    return 0


if __name__ == "__main__":
    sys.exit(main())

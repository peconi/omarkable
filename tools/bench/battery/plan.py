#!/usr/bin/env python3
"""Battery test plans: one phase per line, read on the computer and on the tablet (python3 3.9+, stdlib).

    NAME  PROFILE  LIGHT  WORKLOAD  SETTLE  MEASURE  [key=value ...]

PROFILE   saver | balanced | performance (omarkable-display profile)
LIGHT     0 | 409 | 1023 | 2047, or off | low | medium | full (Off, 20, 50 and 100 % of 2047)
WORKLOAD  none | typing | epub | pdf | sleep
SETTLE    seconds after the settings change before the measurement starts (the workload already runs)
MEASURE   seconds measured (the least, with max=); a sleep may say `auto`: long enough for MIN_STEPS
          charge_now steps at the draw it expects (expect_mw=N)
Options   awake: max=S (measure at least MEASURE, stop once the 95 % interval of the mean, 1.96 sd / sqrt n
          of the 2 s samples, is within target_mw=N (default 10), at S at the latest: the battery2 lane's rule);
          period=S (epub, pdf: a page turn every S s, 2 to 600, default 10; 60 is reading);
          lock=on|off (on, the default: the runner holds its wake lock omk-agent-battbench; off: a phase whose
          workload expects the tablet to sleep (slumber): the runner releases its lock for the phase, because
          slumber's guard counts any agent hold as a blocker, and times the phase's end and its page turns
          with a CLOCK_BOOTTIME_ALARM timer that resumes a suspended tablet; a fixed MEASURE, no max=);
          nfc=off|on (the Marker charger's NFC chip, CTN730, blocked or unblocked by its rfkill switch for
          the phase, omarkable-marker.service stopped meanwhile so its rule does not move the switch; both
          put back as found after the phase: the chip's own awake cost, with the Marker docked);
          sleep: pen=product|off|on (the Marker's NFC charger through the product's own sleep: product = as
          its rule decides (on asleep only while the Marker charges, 60 to 80 % by default); off = its
          switch blocked for the sleep; on = its switch put back on whenever the sleep blocks it), expect_mw=N,
          min_steps=N (default 10), wifi_ps=product|on|off (Wi-Fi power save through a Wake-on-LAN sleep:
          product = on, as the sleep helper sets it; on or off through the helper's developer file
          /run/omarkable/dev-wifi-ps-sleep, removed after the sleep: the A/B of plans/wifips.plan);
          the sleep gap hooks (plans/sleepgap.plan, lane sleepgap2), each a developer file the runner writes for
          the sleep and removes after it: bt=product|up (/run/omarkable/dev-bt-sleep: up = Bluetooth unblocked
          and powered on for a Wake-on-LAN sleep, so its core can sleep, blocked again at the wake),
          wakenet=product|off (/run/omarkable/dev-wakenet-sleep: off = Wake on LAN not armed for that sleep, the
          setting stays On), kblight=product|0 (/run/omarkable/dev-kblight-sleep: the folio's key light 0).
          Any phase: btclosed=0|1 (plans/btclosed.plan, lane btclosed): omarkable kernel omk9's btnxpuart
          parameter omk_sleep_closed for the phase (N or Y), then one Bluetooth power cycle while Bluetooth is
          blocked, so the closed core follows it (1 asleep, 0 awake as before omk9); the value found is put back
          after the phase and by the restore. A plan with it is refused on a kernel without the parameter.
Lines starting with # are comments. A sleep wakes at the PIN lock, so nothing but idle phases and
sleeps may follow the first sleep.
Plan lines starting with @ hold for the whole run (plans/overnight.plan, lane overnightplan):
  @min_battery PCT        the runner refuses to start, and stops and puts everything back, with the battery
                          under PCT % (1 to 90)
  @max_hours H            the run ends by H hours after its start: a phase that would end later is not
                          started (the run stops there and puts everything back), so the tablet is his again
                          by then
  @dark on                the owner's night stand: every phase at light 0, the runner writes 0 again after any
                          wake that came back lit, ends with the light 0 (his saved level put back as found, for
                          his own next wake) and never switches the workspace
  @pair LABEL A,.. B,..   the analysis reports B - A of each pair of phases (the Nth A with the Nth B), the mean
                          and its 95 % interval (Student's t over the pairs), as an A/B run does

A/B runs (run.sh --ab SWITCH): ab_plan() builds the plan in memory, A B A B ... with a 30 s settle after each
toggle, and ab_size() says how many cycles a given precision needs. SWITCH is a developer switch (NAME or
feature:NAME, A off, B on: omarkable-display feature off|on NAME), profile:X,Y, light:X,Y, or display:KEY:X,Y
(omarkable-display KEY X|Y, a setting whose value omarkable-display status reports, so it is put back as found).
The arm of a switch that lets the tablet sleep (SLEEP_SWITCHES: slumber on) runs with lock=off.
MIT License, part of omarkable (https://github.com/peconi/omarkable).
"""
import math
import re

PROFILES = ("saver", "balanced", "performance")
LIGHTS = {"off": 0, "low": 409, "medium": 1023, "full": 2047}
LIGHT_NAMES = {v: k for k, v in LIGHTS.items()}
LIGHT_PCT = {0: 0, 409: 20, 1023: 50, 2047: 100}   # omarkable-status light-set PERCENT, max 2047
WORKLOADS = ("none", "typing", "epub", "pdf", "sleep")
APPS = {"typing": "omawrite", "epub": "koreader", "pdf": "koreader"}
GAUGE_STEP_UAH_1S = 5000          # charge_now moves in 5000 uAh steps, 1S-equivalent (docs/hardware.md)
GAUGE_STEP_PACK_MAH = GAUGE_STEP_UAH_1S / 2 / 1000   # 2.5 mAh of the 2S pack
SLEEP_PACK_V = 8.0                # pack voltage used to turn an expected sleep draw into mA (about 75 %)
MIN_STEPS = 10
# The sleep gap hooks (option: the words it takes, product first = no file, the product's own sleep)
SLEEP_HOOKS = {"bt": ("product", "up"), "wakenet": ("product", "off"), "kblight": ("product", "0")}
# btclosed= (any phase): omk9's btnxpuart omk_sleep_closed for the phase, 0 (N, as before omk9) or 1 (Y)
BT_CLOSED = ("0", "1")
# Overheads the estimate adds (measured by the battery2 lane: an app window up, the sleep path, a profile)
OPEN_S, CLOSE_S, PROFILE_S, SLEEP_EXTRA_S, PROBE_S = 45, 10, 5, 90, 35
NAME_RE = re.compile(r"^[a-z0-9][a-z0-9-]{0,47}$")
# The fuel gauge's coulomb counter QH:QL (MAX17261 registers 0x4D and 0x4E, read through i2c-dev): 32 bits,
# LSB 5.0 uVh / 2 mOhm / 65536 = 2500 / 65536 uAh of the pack (the battery2 lane: it fell 47.2 uAh/s while
# AverageCurrent read 170 mA, so these are pack uAh, not the driver's doubled 1S units). It integrates every
# 175.8 ms conversion: a phase's mean power is its delta over the time, without the 2 s sampling noise.
COUNTER_LSB_UAH = 2500.0 / 65536
COUNTER_BITS = 32
CURRENT_LSB_MA = 0.78125          # the gauge's Current LSB (1.5625 uV / 2 mOhm): its offset, the floor of a sleep
# The tablet's own variation once the sampling noise is gone: sd of a T s window mean = sqrt(K / T) mW
# (battery2 lane, idle Saver Off, 2026-12-30). Each A/B run measures its own K from its pairs.
K_MW2S = 230000.0
AB_SETTLE = 30
PAGE_PERIOD_S = 10                # a page turn every 10 s unless period= says otherwise
PERIOD_MIN, PERIOD_MAX = 2, 600
# Developer switches whose arm with this value lets the tablet sleep while the workload runs: that arm
# runs with lock=off (slumber's guard counts the runner's omk-agent hold as a blocker)
SLEEP_SWITCHES = {"slumber": "on"}
AB_KINDS = ("feature", "profile", "light", "display")
AB_WORD = re.compile(r"^[a-z0-9][a-z0-9_.-]{0,31}$")
# Settings an A/B run must not drive through display:KEY (they have their own kind or are not a setting)
AB_DISPLAY_DENY = ("profile", "sleep", "feature", "status", "lock", "power-key", "size", "color", "color-apps")
T95 = {1: 12.71, 2: 4.30, 3: 3.18, 4: 2.78, 5: 2.57, 6: 2.45, 7: 2.36, 8: 2.31, 9: 2.26, 10: 2.23, 11: 2.20,
       12: 2.18, 13: 2.16, 14: 2.14, 15: 2.13, 16: 2.12, 17: 2.11, 18: 2.10, 19: 2.09, 20: 2.09, 25: 2.06,
       30: 2.04, 40: 2.02, 60: 2.00, 120: 1.98}


def t95(df):
    """Student's t for a 95 % two-sided interval with DF degrees of freedom (between table rows the row below,
    so the interval errs wide)."""
    if df <= 0:
        return float("nan")
    return T95[max(k for k in T95 if k <= df)]


class PlanError(ValueError):
    pass


def sleep_seconds(expect_mw, min_steps=MIN_STEPS, volts=SLEEP_PACK_V):
    """Seconds asleep for MIN_STEPS charge_now steps at EXPECT_MW (rounded up to whole minutes)."""
    ma = expect_mw / volts
    secs = min_steps * GAUGE_STEP_PACK_MAH / ma * 3600
    return int(math.ceil(secs / 60.0) * 60)


def expected_steps(expect_mw, secs, volts=SLEEP_PACK_V):
    return expect_mw / volts * secs / 3600 / GAUGE_STEP_PACK_MAH


def parse_light(word):
    if word in LIGHTS:
        return LIGHTS[word]
    if word.isdigit() and int(word) in LIGHT_NAMES:
        return int(word)
    raise PlanError("light %r: 0, 409, 1023, 2047 or off, low, medium, full" % word)


def parse_line(line, lineno=0):
    words = line.split()
    if len(words) < 6:
        raise PlanError("line %d: NAME PROFILE LIGHT WORKLOAD SETTLE MEASURE [key=value ...]" % lineno)
    name, profile, light, work, settle, measure = words[:6]
    opts = {}
    for w in words[6:]:
        if "=" not in w:
            raise PlanError("line %d: option %r is not key=value" % (lineno, w))
        k, v = w.split("=", 1)
        if k not in ("pen", "expect_mw", "min_steps", "max", "target_mw", "nfc", "wifi_ps", "period", "lock",
                     "btclosed") + tuple(SLEEP_HOOKS):
            raise PlanError("line %d: unknown option %r" % (lineno, k))
        opts[k] = v
    if not NAME_RE.match(name):
        raise PlanError("line %d: name %r (a-z, 0-9 and -, 48 at most)" % (lineno, name))
    if profile not in PROFILES:
        raise PlanError("line %d: profile %r: saver, balanced or performance" % (lineno, profile))
    try:
        light_v = parse_light(light)
    except PlanError as e:
        raise PlanError("line %d: %s" % (lineno, e))
    if work not in WORKLOADS:
        raise PlanError("line %d: workload %r: %s" % (lineno, work, ", ".join(WORKLOADS)))
    if not settle.isdigit() or not 0 <= int(settle) <= 600:
        raise PlanError("line %d: settle %r: 0 to 600 seconds" % (lineno, settle))
    ph = {"name": name, "profile": profile, "light": light_v, "workload": work, "settle": int(settle),
          "line": lineno}
    if "btclosed" in opts:
        if opts["btclosed"] not in BT_CLOSED:
            raise PlanError("line %d: btclosed %r: 0 or 1" % (lineno, opts["btclosed"]))
        ph["btclosed"] = opts["btclosed"]
    min_steps = opts.get("min_steps", str(MIN_STEPS))
    if not min_steps.isdigit() or int(min_steps) < 1:
        raise PlanError("line %d: min_steps %r" % (lineno, min_steps))
    expect = opts.get("expect_mw")
    if expect is not None and (not expect.isdigit() or int(expect) <= 0):
        raise PlanError("line %d: expect_mw %r: a whole number of mW" % (lineno, expect))
    if work == "sleep":
        if "lock" in opts or "period" in opts:
            raise PlanError("line %d: lock= and period= only for an awake phase (a sleep holds no lock)" % lineno)
        if "nfc" in opts:
            raise PlanError("line %d: nfc= only for an awake phase (a sleep: pen=)" % lineno)
        pen = opts.get("pen", "product")
        if pen not in ("product", "off", "on"):
            raise PlanError("line %d: pen %r: product, off or on" % (lineno, pen))
        wps = opts.get("wifi_ps", "product")
        if wps not in ("product", "on", "off"):
            raise PlanError("line %d: wifi_ps %r: product, on or off" % (lineno, wps))
        ph.update(pen=pen, min_steps=int(min_steps), expect_mw=int(expect) if expect else None, wifi_ps=wps)
        for k, words in SLEEP_HOOKS.items():
            v = opts.get(k, "product")
            if v not in words:
                raise PlanError("line %d: %s %r: %s" % (lineno, k, v, " or ".join(words)))
            ph[k] = v
        if measure == "auto":
            if not expect:
                raise PlanError("line %d: measure auto needs expect_mw=N" % lineno)
            ph["measure"] = sleep_seconds(int(expect), int(min_steps))
            ph["auto"] = True
        elif measure.isdigit():
            ph["measure"] = int(measure)
        else:
            raise PlanError("line %d: measure %r: seconds or auto" % (lineno, measure))
        if not 60 <= ph["measure"] <= 14 * 3600:
            raise PlanError("line %d: a sleep of %d s: 60 s to 14 h" % (lineno, ph["measure"]))
        if light_v != 0:
            raise PlanError("line %d: a sleep turns the light off; write 0" % lineno)
    else:
        for k in ("pen", "expect_mw", "min_steps", "wifi_ps") + tuple(SLEEP_HOOKS):
            if k in opts:
                raise PlanError("line %d: %s= only for a sleep" % (lineno, k))
        if "period" in opts:
            try:
                ph["period"] = parse_period(opts["period"], work)
            except PlanError as e:
                raise PlanError("line %d: %s" % (lineno, e))
        if "lock" in opts:
            if opts["lock"] not in ("on", "off"):
                raise PlanError("line %d: lock %r: on or off" % (lineno, opts["lock"]))
            if opts["lock"] == "off":
                if "max" in opts and opts["max"] != measure:
                    raise PlanError("line %d: lock=off measures a fixed time (no max=)" % lineno)
                ph["lock"] = "off"
        if not measure.isdigit():
            raise PlanError("line %d: measure %r: seconds (auto only for a sleep)" % (lineno, measure))
        ph["measure"] = int(measure)
        if not 60 <= ph["measure"] <= 3600:
            raise PlanError("line %d: measure %d s: 60 to 3600 for an awake phase" % (lineno, ph["measure"]))
        mx = opts.get("max", measure)
        tg = opts.get("target_mw", "10")
        if not mx.isdigit() or not ph["measure"] <= int(mx) <= 3600:
            raise PlanError("line %d: max %r: from MEASURE to 3600 seconds" % (lineno, mx))
        if not tg.isdigit() or int(tg) < 1:
            raise PlanError("line %d: target_mw %r" % (lineno, tg))
        ph.update(max=int(mx), target_mw=int(tg))
        if "nfc" in opts:
            if opts["nfc"] not in ("off", "on"):
                raise PlanError("line %d: nfc %r: off or on" % (lineno, opts["nfc"]))
            ph["nfc"] = opts["nfc"]
    return ph


def parse_period(value, workload):
    """A page turn every VALUE s: a whole number from PERIOD_MIN to PERIOD_MAX, for epub or pdf only."""
    if workload not in ("epub", "pdf"):
        raise PlanError("period= only for epub or pdf (page turns), not %s" % workload)
    v = str(value)
    if not v.isdigit() or not PERIOD_MIN <= int(v) <= PERIOD_MAX:
        raise PlanError("period %r: %d to %d seconds" % (value, PERIOD_MIN, PERIOD_MAX))
    return int(v)


PAIR_LABEL = re.compile(r"^[a-z0-9][a-z0-9-]{0,31}$")


def parse_directive(line, lineno, run):
    """An @ line: the run's battery floor, dark, or a pair of arms for the analysis (into RUN)."""
    words = line[1:].split()
    key = words[0] if words else ""
    if key == "min_battery":
        if len(words) != 2 or not words[1].isdigit() or not 1 <= int(words[1]) <= 90:
            raise PlanError("line %d: @min_battery PCT (1 to 90)" % lineno)
        run["min_battery"] = int(words[1])
    elif key == "max_hours":
        try:
            h = float(words[1]) if len(words) == 2 else 0.0
        except ValueError:
            h = 0.0
        if not 0 < h <= 14:
            raise PlanError("line %d: @max_hours H (above 0, 14 at most)" % lineno)
        run["max_hours"] = h
    elif key == "dark":
        if words[1:] != ["on"]:
            raise PlanError("line %d: @dark on" % lineno)
        run["dark"] = True
    elif key == "pair":
        if len(words) != 4 or not PAIR_LABEL.match(words[1]):
            raise PlanError("line %d: @pair LABEL A1,A2,.. B1,B2,.. (a label of a-z, 0-9 and -)" % lineno)
        a, b = words[2].split(","), words[3].split(",")
        if len(a) != len(b) or set(a) & set(b) or "" in a + b:
            raise PlanError("line %d: @pair %s: as many A phases as B phases, none in both" % (lineno, words[1]))
        if words[1] in [x["label"] for x in run.setdefault("pairs", [])]:
            raise PlanError("line %d: @pair %s twice" % (lineno, words[1]))
        run["pairs"].append({"label": words[1], "a": a, "b": b, "line": lineno})
    else:
        raise PlanError("line %d: @%s: @min_battery, @max_hours, @dark or @pair" % (lineno, key))


def parse(text, name="plan"):
    phases, seen, slept, run = [], set(), None, {}
    for n, raw in enumerate(text.splitlines(), 1):
        line = raw.split("#", 1)[0].strip()
        if not line:
            continue
        if line.startswith("@"):
            parse_directive(line, n, run)
            continue
        ph = parse_line(line, n)
        if ph["name"] in seen:
            raise PlanError("line %d: phase %r twice" % (n, ph["name"]))
        seen.add(ph["name"])
        if slept and ph["workload"] not in ("none", "sleep"):
            raise PlanError("line %d: %s after the sleep %r: a sleep wakes at the PIN lock, so only idle "
                            "phases and sleeps may follow it" % (n, ph["workload"], slept))
        if ph["workload"] == "sleep":
            slept = slept or ph["name"]
        phases.append(ph)
    if not phases:
        raise PlanError("%s: no phases" % name)
    for pr in run.get("pairs", []):
        unknown = [x for x in pr["a"] + pr["b"] if x not in seen]
        if unknown:
            raise PlanError("line %d: @pair %s: no phase %s" % (pr.pop("line"), pr["label"], ", ".join(unknown)))
        pr.pop("line")
    if run.get("dark"):
        lit = [p["name"] for p in phases if p["light"] != 0]
        if lit:
            raise PlanError("@dark on: every phase at light 0 (%s)" % ", ".join(lit))
    return dict(run, name=name, phases=phases)


def parse_switch(spec):
    """The SWITCH of an A/B run: {"kind", "key", "a", "b", "label"}. NAME or feature:NAME is a developer
    switch (A off, B on); profile:X,Y; light:X,Y; display:KEY:X,Y. Only lowercase words: it reaches a root
    command line on the tablet."""
    spec = spec or ""
    parts = spec.split(":")
    if len(parts) == 1:
        parts = ["feature"] + parts
    kind = parts[0]
    if kind not in AB_KINDS:
        raise PlanError("switch %r: NAME, feature:NAME, profile:X,Y, light:X,Y or display:KEY:X,Y" % spec)
    if kind == "feature":
        if len(parts) != 2 or not AB_WORD.match(parts[1]):
            raise PlanError("switch %r: feature:NAME (a developer switch, omarkable-display feature list)" % spec)
        return {"kind": kind, "key": parts[1], "a": "off", "b": "on", "label": parts[1]}
    want = 2 if kind in ("profile", "light") else 3
    if len(parts) != want:
        raise PlanError("switch %r: %s" % (spec, "%s:A,B" % kind if want == 2 else "display:KEY:A,B"))
    vals = parts[-1].split(",")
    if len(vals) != 2 or vals[0] == vals[1] or not all(AB_WORD.match(v) for v in vals):
        raise PlanError("switch %r: two different values A,B" % spec)
    key = kind if kind != "display" else parts[1]
    if kind == "profile" and not all(v in PROFILES for v in vals):
        raise PlanError("switch %r: profiles %s" % (spec, ", ".join(PROFILES)))
    if kind == "light":
        for v in vals:
            parse_light(v)
    if kind == "display" and (not AB_WORD.match(key) or key in AB_DISPLAY_DENY):
        raise PlanError("switch %r: KEY a setting of omarkable-display (not %s)" % (spec, ", ".join(AB_DISPLAY_DENY)))
    return {"kind": kind, "key": key, "a": vals[0], "b": vals[1], "label": "%s-%s-%s" % (key, vals[0], vals[1])}


def ab_schedule(cycles):
    """A B A B ...: (arm, cycle) in order. Each B is paired with the A just before it."""
    return [(arm, c) for c in range(1, cycles + 1) for arm in ("a", "b")]


def ab_plan(spec, workload, minutes, cycles, profile="balanced", light="off", settle=AB_SETTLE, period=None):
    """An A/B run as a plan: CYCLES x (A, B), each MINUTES measured after SETTLE s with the arm's value set and
    the workload running (the app stays open across the arms); PERIOD s between page turns (epub, pdf). The
    arm of a SLEEP_SWITCHES switch that lets the tablet sleep runs with lock=off."""
    sw = parse_switch(spec)
    if workload not in ("none", "typing", "epub", "pdf"):
        raise PlanError("workload %r: none, typing, epub or pdf" % workload)
    try:
        minutes = float(minutes)
        cycles = int(cycles)
    except (TypeError, ValueError):
        raise PlanError("minutes and cycles: numbers")
    if not 1 <= minutes <= 60 or not 1 <= cycles <= 60:
        raise PlanError("minutes 1 to 60, cycles 1 to 60")
    if profile not in PROFILES:
        raise PlanError("profile %r" % profile)
    light_v = parse_light(str(light))
    if period is not None:
        period = parse_period(period, workload)
    sleepy = SLEEP_SWITCHES.get(sw["key"]) if sw["kind"] == "feature" else None
    phases = []
    for arm, c in ab_schedule(cycles):
        ph = {"name": "ab-%02d-%s" % (c, arm), "profile": profile, "light": light_v, "workload": workload,
              "settle": int(settle), "measure": int(round(minutes * 60)), "max": int(round(minutes * 60)),
              "target_mw": 1, "line": 0, "ab": {"arm": arm, "cycle": c, "value": sw[arm]}}
        if sw["kind"] == "profile":
            ph["profile"] = sw[arm]
        elif sw["kind"] == "light":
            ph["light"] = parse_light(sw[arm])
        if period is not None:
            ph["period"] = period
        if sleepy is not None and sw[arm] == sleepy:
            ph["lock"] = "off"
        phases.append(ph)
    ab = dict(sw, workload=workload, minutes=minutes, cycles=cycles, settle=int(settle), profile=profile,
              light=light_v)
    if workload in ("epub", "pdf"):
        ab["period"] = period or PAGE_PERIOD_S
    return {"name": "ab-" + sw["label"], "phases": phases, "ab": ab}


def ab_size(target_mw, k=K_MW2S, minutes=5.0):
    """Cycles of MINUTES + MINUTES for a 95 % interval of +-TARGET_MW on the mean paired difference B - A.
    Each pair's difference has variance 2 K / T (T the arm's seconds): z_* is the textbook size (the sd known),
    cycles the one with Student's t for the sd estimated from the pairs, which is what the verdict uses."""
    if not target_mw > 0 or not k > 0 or not minutes > 0:
        raise PlanError("size: the target, K and the minutes are positive numbers")
    t_arm = minutes * 60.0
    z_secs = 2 * k * (1.96 / target_mw) ** 2
    z_cycles = max(1, int(math.ceil(z_secs / t_arm - 1e-9)))
    n = max(2, z_cycles)
    while n < 500 and t95(n - 1) * math.sqrt(2 * k / (n * t_arm)) > target_mw:
        n += 1
    return {"target_mW": target_mw, "k_mW2s": k, "minutes": minutes, "z_arm_min": round(z_secs / 60.0, 1),
            "z_cycles": z_cycles, "cycles": n, "arm_min": round(n * minutes, 1),
            "run_min": round(n * 2 * (minutes + AB_SETTLE / 60.0), 1)}


def load(path):
    import os
    with open(path) as f:
        base = os.path.basename(path)
        return parse(f.read(), base[:-5] if base.endswith(".plan") else base)


def changes(plan):
    """How many times the plan changes the profile, the light and the app (the first phase counts none)."""
    prof = light = app = 0
    prev = None
    for ph in plan["phases"]:
        if prev:
            prof += ph["profile"] != prev["profile"]
            light += ph["light"] != prev["light"]
            app += APPS.get(ph["workload"]) != APPS.get(prev["workload"]) or (
                ph["workload"] in ("epub", "pdf") and ph["workload"] != prev["workload"])
        prev = ph
    return {"profile": prof, "light": light, "app": app}


def estimate(plan):
    """Seconds the plan takes on the tablet, overheads included."""
    total, prev = 0, None
    for ph in plan["phases"]:
        total += ph["settle"] + ph.get("max", ph["measure"])
        if prev is None or ph["profile"] != prev["profile"]:
            total += PROFILE_S
        same_app = prev is not None and prev["workload"] == ph["workload"]
        if ph["workload"] in APPS and not same_app:
            total += OPEN_S + CLOSE_S
        if ph["workload"] == "typing":
            total += PROBE_S
        if ph["workload"] == "sleep":
            total += SLEEP_EXTRA_S
        prev = ph
    return total


def describe(plan):
    """A plain text table of the plan with its time."""
    rows = [("phase", "profile", "light", "workload", "settle", "measure", "extra")]
    for ph in plan["phases"]:
        extra = "up to %d s" % ph["max"] if ph.get("max", ph["measure"]) != ph["measure"] else ""
        if ph.get("nfc"):
            extra = (extra + " nfc=%s" % ph["nfc"]).strip()
        if ph.get("ab"):
            extra = "arm %s: %s" % (ph["ab"]["arm"].upper(), ph["ab"]["value"])
        if ph.get("period"):
            extra = (extra + " page every %d s" % ph["period"]).strip()
        if ph.get("lock") == "off":
            extra = (extra + " lock off").strip()
        if ph["workload"] == "sleep":
            extra = "pen=%s" % ph["pen"]
            if ph.get("wifi_ps", "product") != "product":
                extra += " wifi_ps=%s" % ph["wifi_ps"]
            for k in SLEEP_HOOKS:
                if ph.get(k, "product") != "product":
                    extra += " %s=%s" % (k, ph[k])
            if ph.get("expect_mw"):
                extra += " %.1f steps at %d mW" % (expected_steps(ph["expect_mw"], ph["measure"]), ph["expect_mw"])
        if ph.get("btclosed"):
            extra = (extra + " btclosed=%s" % ph["btclosed"]).strip()
        rows.append((ph["name"], ph["profile"], "%d" % ph["light"], ph["workload"], "%d" % ph["settle"],
                     "%d" % ph["measure"], extra))
    w = [max(len(r[i]) for r in rows) for i in range(len(rows[0]))]
    out = ["  ".join(c.ljust(w[i]) for i, c in enumerate(r)).rstrip() for r in rows]
    for pr in plan.get("pairs", []):
        out.append("pair %s: B %s - A %s" % (pr["label"], ",".join(pr["b"]), ",".join(pr["a"])))
    if plan.get("min_battery"):
        out.append("battery floor %d %%: refused under it at the start, stopped and put back under it later"
                   % plan["min_battery"])
    if plan.get("max_hours"):
        out.append("time limit %g h: no phase starts that would end later" % plan["max_hours"])
    if plan.get("dark"):
        out.append("dark: the light 0 at every wake and at the end, no workspace switch")
    c = changes(plan)
    s = estimate(plan)
    out.append("%s: %d phases, about %d min (%.1f h); %d profile, %d light and %d app changes" % (
        plan["name"], len(plan["phases"]), round(s / 60.0), s / 3600.0, c["profile"], c["light"], c["app"]))
    return "\n".join(out)


if __name__ == "__main__":
    import sys
    for p in sys.argv[1:]:
        print(describe(load(p)))

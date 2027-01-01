#!/usr/bin/env python3
"""battbench: the battery test bench's computer side (python3 3.9+, stdlib only).

    battbench.py plan PLAN...                 the plan as a table, its time and its setting changes
    battbench.py analyze RAWDIR [--json OUT] [--pack-wh WH]
                                              per phase mW, 95 % interval, hours from 100 %, energy per
                                              keystroke or page turn, latency; flags; a sleep's draw
    battbench.py compare A.json B.json        B against A per phase: delta mW and %, better / worse / same
    battbench.py ab-plan SWITCH --workload W --minutes N --cycles K [--profile P] [--light L] [--period S]
                                              an A/B run's schedule and time (run.sh --ab checks with it)
    battbench.py size --target-mw D [--k K] [--minutes N]
                                              cycles an A/B run needs for +-D mW on the difference
    battbench.py import-legacy RAWDIR --label L [--build B] [--kernel K] [--date D] [--json OUT]
                                              a run of the battery2 or drain lanes' scripts (log.txt,
                                              phases.txt; no meta.json) into a summary

RAWDIR holds what tools/bench/battery/runner.py wrote on the tablet: gauge.log (or the lanes' log.txt),
phases.jsonl, meta.json. A phase whose record holds the coulomb counter (QH:QL) at its start and end is measured
by that delta; the 2 s current_now samples stay beside it. The method: docs/battery-tests.md.
MIT License, part of omarkable (https://github.com/peconi/omarkable).
"""
import gzip
import json
import math
import os
import statistics as st
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import plan as planmod  # noqa: E402

SCHEMA = 1
NOMINAL_WH = 21.6          # the pack's rating (docs/hardware.md): used when the gauge's charge_full is unknown
CELL_V = 3.8               # 1S-equivalent charge_full (uAh) x 3.8 V = the pack's energy (docs/hardware.md)
FULL_1S_UAH = 5525000      # the gauge's learned charge_full on 2026-12-30, for capacity_hires without meta
BLOCK_S = 30.0             # batch length for the 95 % interval (samples 2 s apart are not independent)
NOISY_REL = 0.10           # a phase whose 95 % half-width is over 10 % of its mean is flagged noisy
LEGACY_COLS = ("epoch charge_now charge_counter capacity_hires capacity current_now current_avg voltage_now "
               "power_now power_avg light online").split()
SHORT = {"charge_now": "q", "charge_counter": "cc", "capacity_hires": "soc", "current_now": "i",
         "voltage_now": "v", "epoch": "t", "power_now": "p", "charger_online": "online"}


def t95(df):
    return planmod.t95(df)


def opener(path):
    if os.path.exists(path):
        return open(path, encoding="utf-8", errors="replace")
    if os.path.exists(path + ".gz"):
        return gzip.open(path + ".gz", "rt", encoding="utf-8", errors="replace")
    raise FileNotFoundError(path)


def find(rawdir, *names):
    for n in names:
        p = os.path.join(rawdir, n)
        if os.path.exists(p) or os.path.exists(p + ".gz"):
            return p
    return None


# ---- reading ---------------------------------------------------------------------------------------------
def load_gauge(path):
    """Gauge samples: the header comment names the columns (the lanes' logs and gauge.log alike)."""
    cols, rows = None, []
    with opener(path) as f:
        for line in f:
            if line.startswith("#"):
                cols = line[1:].split()
                continue
            w = line.split()
            names = cols or LEGACY_COLS[:len(w)]
            if len(w) < 9:
                continue
            r = {}
            try:
                for k, v in zip(names, w):
                    key = SHORT.get(k, k)
                    if key == "qhql" and not v.isdigit():
                        continue          # no coulomb counter on this sample (i2c-dev missing or busy)
                    r[key] = float(v) if key in ("t", "soc", "temp") else int(v)
            except ValueError:
                continue
            if "i" in r and "v" in r:
                rows.append(r)
    return rows


def parse_kv(words):
    kv = {}
    for w in words:
        if "=" in w:
            k, v = w.split("=", 1)
            kv[k] = v
    return kv


def load_marks(path):
    marks = []
    with opener(path) as f:
        for line in f:
            w = line.split()
            if len(w) < 2:
                continue
            try:
                t = float(w[0])
            except ValueError:
                continue
            name = w[2] if len(w) > 2 and "=" not in w[2] else ""
            marks.append({"t": t, "kind": w[1], "name": name, "kv": parse_kv(w[2:]), "raw": line.strip()})
    return marks


def infer(name, kv):
    """Profile, light and workload of a phase from its markers, else from its name (the lanes' names)."""
    parts = name.split("-")
    work = "none"
    if parts and parts[0] in ("typing", "epub", "pdf", "cpu", "sleep"):
        work = parts[0]
    prof = kv.get("profile")
    if not prof:
        prof = next((p for p in parts if p in planmod.PROFILES), None)
    light = kv.get("light")
    if light is not None:
        try:
            light = int(light)
        except ValueError:
            light = None
    else:
        light = next((planmod.LIGHTS[p] for p in parts if p in planmod.LIGHTS), None)
    return prof, light, work


def pair_phases(marks):
    """start/end pairs in order; a name used twice (the drain lane's per-profile names) gets its light."""
    out, open_, probes = [], {}, {}
    for m in marks:
        if m["kind"] == "start":
            open_[m["name"]] = m
        elif m["kind"] == "end" and m["name"] in open_:
            s = open_.pop(m["name"])
            kv = dict(s["kv"])
            kv.update(m["kv"])
            out.append({"name": m["name"], "t0": s["t"], "t1": m["t"], "kv": kv})
        elif m["kind"] == "probe":
            probes[m["name"]] = m["kv"]
    names = [p["name"] for p in out]
    for p in out:
        if names.count(p["name"]) > 1:
            p["name"] = "%s@%s" % (p["name"], p["kv"].get("light", "?"))
        p["probe"] = probes.get(p["name"].split("@")[0])
    return out


def suspends(marks):
    """(entry, exit) epochs per sleep phase from the runner's suspend markers (journal times)."""
    out = {}
    for m in marks:
        if m["kind"] == "suspend":
            out.setdefault(m["name"], []).append((m["kv"].get("at"), float(m["kv"].get("t", m["t"]))))
    res = {}
    for name, ev in out.items():
        pairs, entry = [], None
        for what, t in sorted(ev, key=lambda x: x[1]):
            if what == "entry":
                entry = t
            elif what == "exit" and entry is not None:
                pairs.append((entry, t))
                entry = None
        res[name] = pairs
    return res


# ---- statistics ------------------------------------------------------------------------------------------
def counter_delta(raw0, raw1):
    """QH:QL from raw0 to raw1 in LSBs, signed, across the 32-bit wrap (negative while discharging)."""
    m = 1 << planmod.COUNTER_BITS
    return (raw1 - raw0 + m // 2) % m - m // 2


def counter_mw(raw0, raw1, dt_s, volts):
    """Mean draw between two QH:QL readings DT_S apart, in mW (positive on battery): pack uAh per s x 3.6 = mA."""
    if dt_s <= 0:
        return None
    return -counter_delta(raw0, raw1) * planmod.COUNTER_LSB_UAH / dt_s * 3.6 * volts


def window_mw(points, volts, window_s):
    """Mean mW of consecutive WINDOW_S windows of a QH:QL trace [(t, raw), ...]."""
    out, i = [], 0
    while i < len(points):
        j = i
        while j + 1 < len(points) and points[j + 1][0] - points[i][0] <= window_s + 1e-6:
            j += 1
        if j == i or points[j][0] - points[i][0] < 0.8 * window_s:
            break
        out.append(counter_mw(points[i][1], points[j][1], points[j][0] - points[i][0], volts))
        i = j
    return out


def k_estimate(points, volts, window_s=60):
    """The tablet's own variation from a QH:QL trace: sd of WINDOW_S window means (mW) and K = sd^2 x T
    (mW^2 s; sd(T) = sqrt(K / T))."""
    w = window_mw(points, volts, window_s)
    if len(w) < 3:
        return None, None
    sd = st.stdev(w)
    return sd * sd * window_s, sd


def paired(a, b):
    """B - A of each cycle: the mean difference, its 95 % interval (Student's t on the pairs' sd) and a verdict:
    better (B draws less), worse (B draws more) or same within noise (the interval holds 0)."""
    d = [y - x for x, y in zip(a, b)]
    n = len(d)
    if n == 0:
        return {"pairs": 0, "verdict": "unknown (no pairs)", "mean_mW": None, "ci95_mW": None}
    mean = st.mean(d)
    if n < 2:
        return {"pairs": n, "mean_mW": round(mean, 1), "sd_mW": None, "ci95_mW": None,
                "verdict": "unknown (one cycle)", "diffs_mW": [round(x, 1) for x in d]}
    sd = st.stdev(d)
    ci = planmod.t95(n - 1) * sd / math.sqrt(n)
    verdict = "better" if mean + ci < 0 else "worse" if mean - ci > 0 else "same within noise"
    return {"pairs": n, "mean_mW": round(mean, 1), "sd_mW": round(sd, 1), "ci95_mW": round(ci, 1),
            "verdict": verdict, "diffs_mW": [round(x, 1) for x in d]}


def plan_pairs(sleeps, phases, pairs):
    """A plan's @pair lines (plans/overnight.plan): per LABEL, B - A of the Nth A phase with the Nth B phase
    (sleeps or awake phases, by name), the mean, its 95 % interval (Student's t over the pairs, as paired()) and
    the arms' means. A pair whose phase has no figure (an aborted run) is left out and named in missing."""
    mw = {r["phase"]: r["mW"] for r in list(phases) + list(sleeps) if r.get("mW") is not None}
    out = []
    for pr in pairs:
        both = [(x, y) for x, y in zip(pr["a"], pr["b"]) if x in mw and y in mw]
        missing = [n for n in pr["a"] + pr["b"] if n not in mw]
        a, b = [mw[x] for x, y in both], [mw[y] for x, y in both]
        res = paired(a, b)
        res.update(label=pr["label"], a=pr["a"], b=pr["b"], a_mW=round(st.mean(a), 1) if a else None,
                   b_mW=round(st.mean(b), 1) if b else None)
        if missing:
            res["missing"] = missing
        out.append(res)
    return out


def show_pairs(pairs):
    out = []
    for r in pairs:
        if r.get("ci95_mW") is None:
            out.append("%s: B - A = %s mW (%d pair%s, no interval)%s" % (
                r["label"], "%+.1f" % r["mean_mW"] if r.get("mean_mW") is not None else "?", r["pairs"],
                "" if r["pairs"] == 1 else "s", "; missing %s" % ",".join(r["missing"]) if r.get("missing") else ""))
        else:
            out.append("%s: B - A = %+.1f mW +- %.1f (95 %%, %d pairs: %s), A %s mW, B %s mW: %s%s" % (
                r["label"], r["mean_mW"], r["ci95_mW"], r["pairs"], ", ".join("%+.1f" % d for d in r["diffs_mW"]),
                r["a_mW"], r["b_mW"], r["verdict"], "; missing %s" % ",".join(r["missing"]) if r.get("missing") else ""))
    return "\n".join(out)


def ab_summary(phases, ab):
    """The A/B run: arms by cycle, the paired statistics, the run's own K and the cycles a next run needs."""
    by = {}
    for r in phases:
        if r.get("ab"):
            by.setdefault(r["ab"]["cycle"], {})[r["ab"]["arm"]] = r
    cyc = sorted(c for c, v in by.items() if "a" in v and "b" in v)
    a = [by[c]["a"]["mW"] for c in cyc]
    b = [by[c]["b"]["mW"] for c in cyc]
    res = paired(a, b)
    res.update({k: ab.get(k) for k in ("kind", "key", "a", "b", "workload", "minutes", "cycles", "settle",
                                       "profile", "light", "found", "period")})
    res["a_mW"] = round(st.mean(a)) if a else None
    res["b_mW"] = round(st.mean(b)) if b else None
    res["methods"] = sorted(set(by[c][x].get("method", "?") for c in cyc for x in "ab"))
    for x in "ab":      # the key or page-turn latency per arm (a switch may trade power for speed)
        lat = [by[c][x]["latency"]["first_ms_median"] for c in cyc
               if (by[c][x].get("latency") or {}).get("first_ms_median") is not None]
        if lat:
            res["lat_%s_ms" % x] = round(st.median(lat))
    secs = [by[c][x]["secs"] for c in cyc for x in "ab"]
    if res.get("sd_mW") and secs:
        # var(B - A) = 2 K / T for arms of T s: this run's own K, for sizing the next one
        res["k_mW2s"] = round(res["sd_mW"] ** 2 * st.mean(secs) / 2)
        res["next_for_20mW"] = planmod.ab_size(20, res["k_mW2s"], ab.get("minutes") or 5)
    if len(cyc) >= 3:
        # the slow drift (temperature, battery, background) over the A arm: B follows A by one arm, so a
        # straight drift adds slope x that time to every pair
        ts = [by[c]["a"]["t0"] for c in cyc]
        mt = st.mean(ts)
        den = sum((x - mt) ** 2 for x in ts)
        if den > 0:
            slope = sum((x - mt) * (y - st.mean(a)) for x, y in zip(ts, a)) / den
            lag = st.mean(by[c]["b"]["t0"] - by[c]["a"]["t0"] for c in cyc)
            res["drift_mW_per_h"] = round(slope * 3600, 1)
            res["drift_bias_mW"] = round(slope * lag, 1)
            if res.get("ci95_mW") and abs(res["drift_bias_mW"]) > res["ci95_mW"] / 3:
                res.setdefault("warnings", []).append(
                    "the A arm drifted %+.0f mW/h: %+.1f mW of the difference may be drift" % (
                        res["drift_mW_per_h"], res["drift_bias_mW"]))
    return res


def mw_of(r):
    return -r["i"] * r["v"] / 1e9     # uA x uV = pW; / 1e9 = mW; current_now is negative on battery


def phase_stats(rows, t0, t1, block_s=BLOCK_S):
    s = [r for r in rows if t0 <= r["t"] <= t1]
    if not s:
        return None
    mw = [mw_of(r) for r in s]
    m = st.mean(mw)
    se = st.stdev(mw) / math.sqrt(len(mw)) if len(mw) > 1 else 0.0
    # 95 % interval from batch means: 2 s samples follow each other, so the plain standard error is too small
    blocks = {}
    for r, x in zip(s, mw):
        blocks.setdefault(int((r["t"] - t0) // block_s), []).append(x)
    bm = [st.mean(v) for v in blocks.values() if len(v) >= 3]
    # (never narrower than the plain interval)
    ci = 1.96 * se
    if len(bm) >= 3:
        ci = max(ci, t95(len(bm) - 1) * st.stdev(bm) / math.sqrt(len(bm)))
    dt = [b["t"] - a["t"] for a, b in zip(s, s[1:])]
    return {"n": len(s), "mW": m, "se_mW": se, "ci95_mW": ci, "dt": st.mean(dt) if dt else None,
            "lights": sorted(set(r["light"] for r in s if "light" in r)),
            "online": any(r.get("online") == 1 for r in s),
            "mA": -st.mean(r["i"] for r in s) / 1000, "V": st.mean(r["v"] for r in s) / 1e6,
            "temp_c": round(st.mean(r["temp"] for r in s) / 10, 1) if all("temp" in r for r in s) else None}


def pct(xs, q):
    xs = sorted(xs)
    if not xs:
        return None
    k = (len(xs) - 1) * q
    lo, hi = int(math.floor(k)), int(math.ceil(k))
    return xs[lo] + (xs[hi] - xs[lo]) * (k - lo)


def entry_runs(e):
    """(quiet before the key, LCDIF frame runs [[start s, end s, frames], ...]) from any of the formats:
    {"quiet_before", "runs"} (runner.py, the battery2 lane), [quiet, runs] or runs alone (its first script)."""
    if isinstance(e, dict):
        return bool(e.get("quiet_before", True)), e.get("runs") or []
    if isinstance(e, list) and len(e) == 2 and isinstance(e[0], bool):
        return e[0], e[1] or []
    return True, e or []


def latency(pages, probe):
    """The battery2 lane's speed: first = the first panel frame after the key, only for keys sent after a
    quiet panel; busy = the end of that first run of frames for a page turn (the update's waveform), the end
    of the last run for a typed key. From the page turns, else from the typing probe."""
    for lat, kind in ((pages, "page"), (probe, "key")):
        if not lat:
            continue
        first, busy, none, noisy = [], [], 0, 0
        for e in lat:
            quiet, runs = entry_runs(e)
            if not runs:
                none += 1
                continue
            if not quiet:
                noisy += 1
                continue
            first.append(runs[0][0] * 1000)
            busy.append((runs[0][1] if kind == "page" else runs[-1][1]) * 1000)
        r = {"kind": kind, "n": len(first), "no_frame": none, "not_quiet": noisy}
        if first:
            r.update(first_ms_median=round(pct(first, 0.5)), first_ms_p90=round(pct(first, 0.9)),
                     busy_ms_median=round(pct(busy, 0.5)), busy_ms_p90=round(pct(busy, 0.9)))
        return r
    return None


def rows_from_samples(path):
    """Gauge samples from the raw samples the battery2 lane's script stored in each phases.jsonl record (its
    copy of a run without gauge.log)."""
    rows = []
    with opener(path) as f:
        for line in f:
            if not line.strip():
                continue
            for s in json.loads(line).get("samples") or []:
                try:
                    r = {"t": float(s["t"]), "i": int(s["current_now"]), "v": int(s["voltage_now"])}
                except (KeyError, ValueError, TypeError):
                    continue
                for k, key, conv in (("charge_now", "q", int), ("capacity_hires", "soc", float), ("light", "light", int),
                                     ("charger_online", "online", int), ("temp", "temp", float)):
                    try:
                        r[key] = conv(s[k])
                    except (KeyError, ValueError, TypeError):
                        pass
                rows.append(r)
    rows.sort(key=lambda r: r["t"])
    return [r for i, r in enumerate(rows) if i == 0 or r["t"] != rows[i - 1]["t"]]


def load_records(path):
    """runner.py's phases.jsonl (the battery2 lane's format): phase entries and sleep records."""
    phases, sleeps = [], []
    with opener(path) as f:
        for line in f:
            if not line.strip():
                continue
            r = json.loads(line)
            if r.get("workload") == "sleep":
                sleeps.append(r)
                continue
            work = "none" if r.get("workload") in ("idle", "none") else r.get("workload")
            phases.append({"name": r["name"], "t0": r["t_start"], "t1": r["t_end"], "profile": r.get("profile"),
                           "light": r.get("light_value"), "workload": work, "events": r.get("actions"),
                           "pages": r.get("latency"), "probe": r.get("typing_probe"),
                           "locked": r.get("locked_start") or r.get("locked_end"), "panel": r.get("panel"),
                           "qhql": r.get("qhql"), "ab": r.get("ab")})
    return phases, sleeps


def from_marks(marks):
    """The marker format (phases.txt of the drain lane and of the battery2 lane's first script)."""
    out = []
    for ph in pair_phases(marks):
        prof, light, work = infer(ph["name"].split("@")[0], ph["kv"])
        kv = ph["kv"]
        e = {"name": ph["name"], "t0": ph["t0"], "t1": ph["t1"], "profile": prof, "light": light, "workload": work,
             "events": int(kv["n"]) if kv.get("n", "").isdigit() else None, "locked": kv.get("locked") == "1"}
        if "ms" in kv:      # the drain lane's CPU jobs: n jobs in ms
            e["secs_work"] = round(int(kv["ms"]) / 1000.0, 1)
        for key, src in (("pages", kv.get("lat")), ("probe", (ph.get("probe") or {}).get("lat"))):
            try:
                e[key] = json.loads(src) if src else None
            except ValueError:
                e[key] = None
        out.append(e)
    return out


def sleep_calc(rows, intervals, full_1s=FULL_1S_UAH, pack_wh=NOMINAL_WH, min_steps=planmod.MIN_STEPS):
    """The drain lane's sleep method over one or more suspends: the gauge sample before each entry and after
    each exit (the logger is frozen while asleep), less the awake seconds inside that window at the current
    read around it (5 samples each side). charge_now and charge_counter are 1S-equivalent uAh: / 2 = pack."""
    tot_q = tot_cc = tot_soc = tot_h = awake = tot_qh = 0.0
    vs, steps, have_qh = [], 0, True
    for entry, exit_ in intervals:
        before = [r for r in rows if r["t"] <= entry]
        after = [r for r in rows if r["t"] >= exit_]
        if not before or not after:
            continue
        b, a = before[-1], after[0]
        i_b = -sum(r["i"] for r in before[-5:]) / len(before[-5:]) / 1000
        i_a = -sum(r["i"] for r in after[:5]) / len(after[:5]) / 1000
        awake += ((entry - b["t"]) * i_b + (a["t"] - exit_) * i_a) / 3600
        tot_h += (exit_ - entry) / 3600
        tot_q += (b["q"] - a["q"]) / 2 / 1000
        tot_cc += (b.get("cc", 0) - a.get("cc", 0)) / 2 / 1000
        tot_soc += (b["soc"] - a["soc"]) / 100 * full_1s / 2 / 1000
        steps += int(round((b["q"] - a["q"]) / planmod.GAUGE_STEP_UAH_1S))
        if "qhql" in b and "qhql" in a:     # the coulomb counter: pack uAh, no steps
            tot_qh += -counter_delta(b["qhql"], a["qhql"]) * planmod.COUNTER_LSB_UAH / 1000
        else:
            have_qh = False
        vs += [b["v"] / 1e6, a["v"] / 1e6]
    if tot_h <= 0:
        return None
    v = sum(vs) / len(vs)
    res = {"asleep_h": round(tot_h, 3), "suspends": len(intervals), "awake_correction_mAh": round(awake, 2),
           "V": round(v, 3), "charge_now_steps": steps, "min_steps": min_steps}
    for key, mah in (("charge_now", tot_q), ("capacity_hires", tot_soc), ("charge_counter", tot_cc)):
        ma = (mah - awake) / tot_h
        res[key] = {"pack_mAh": round(mah, 2), "mA": round(ma, 2), "mW": round(ma * v, 1)}
    res["mW"] = res["charge_now"]["mW"]
    # one charge_now step either way over the time asleep: the quantisation bound
    res["ci95_mW"] = round(planmod.GAUGE_STEP_PACK_MAH * v / tot_h, 1)
    res["method"] = "charge_now"
    # the gauge's current offset (one Current LSB) is the floor under any low sleep figure
    res["floor_mW"] = round(planmod.CURRENT_LSB_MA * v, 1)
    if have_qh and intervals:
        ma = (tot_qh - awake) / tot_h
        res["qhql"] = {"pack_mAh": round(tot_qh, 3), "mA": round(ma, 3), "mW": round(ma * v, 1)}
        res["mW"], res["method"] = res["qhql"]["mW"], "qhql"
        # the bracket: up to one logger period awake each side, corrected at the current read around it
        res["ci95_mW"] = round(max(res["floor_mW"], 0.0), 1)
    res["standby_days"] = round(pack_wh * 1000 / res["mW"] / 24, 1) if res["mW"] > 0 else None
    res["flags"] = []
    if res["method"] == "qhql" and res["mW"] < 3 * res["floor_mW"]:
        res["flags"].append("near-offset-floor")
    if steps < min_steps and res["method"] != "qhql":
        res["flags"].append("few-gauge-steps")
        res["upper_bound_mW"] = round((steps + 1) * planmod.GAUGE_STEP_PACK_MAH * v / tot_h, 1)
    if len(intervals) > 1:
        res["flags"].append("stray-wakes")
    return res


# ---- one run ---------------------------------------------------------------------------------------------
def pack_energy(meta, override=None):
    if override:
        return float(override), "given"
    full = (meta or {}).get("battery", {}).get("charge_full")
    try:
        full = int(full)
    except (TypeError, ValueError):
        full = 0
    if full > 0:
        return round(full / 1e6 * CELL_V, 2), "gauge charge_full %d uAh (1S) x %.1f V" % (full, CELL_V)
    return NOMINAL_WH, "nominal"


def analyze(rows, entries, sleep_recs=(), meta=None, pack_wh=None):
    meta = meta or {}
    wh, src = pack_energy(meta, pack_wh)
    planned = {p["name"]: p for p in meta.get("plan", {}).get("phases", [])} if meta.get("plan") else {}
    try:
        full_1s = int(meta.get("battery", {}).get("charge_full") or FULL_1S_UAH)
    except ValueError:
        full_1s = FULL_1S_UAH
    # the logger's own period in this run (2 s asked; slower sysfs reads make it 2.2 to 2.4 s)
    gaps = sorted(b["t"] - a["t"] for a, b in zip(rows, rows[1:]) if 0 < b["t"] - a["t"] < 10)
    period = max(2.0, gaps[len(gaps) // 2]) if gaps else 2.0
    out = []
    for ph in entries:
        p = planned.get(ph["name"].split("@")[0], {})
        s = phase_stats(rows, ph["t0"], ph["t1"])
        if not s:
            continue
        qs = counter_stats(rows, ph, s)
        rec = {"phase": ph["name"], "profile": p.get("profile", ph["profile"]), "light": p.get("light", ph["light"]),
               "workload": p.get("workload", ph["workload"]), "secs": round(ph["t1"] - ph["t0"]), "n": s["n"],
               "mW": round(s["mW"]), "se_mW": round(s["se_mW"]), "ci95_mW": round(s["ci95_mW"]),
               "mA": round(s["mA"], 1), "V": round(s["V"], 3), "hours_from_full": round(wh * 1000 / s["mW"], 1),
               "temp_c": s["temp_c"], "flags": [], "method": "samples"}
        if qs:
            # the coulomb counter is the measure; the 2 s current_now samples stay as the trace
            rec.update({"method": "qhql", "mW_samples": rec["mW"], "ci95_samples_mW": rec["ci95_mW"],
                        "mW": round(qs["mW"]), "ci95_mW": round(qs["ci95_mW"]),
                        "hours_from_full": round(wh * 1000 / qs["mW"], 1) if qs["mW"] > 0 else None})
            if qs.get("k_mW2s"):
                rec["k_mW2s"] = qs["k_mW2s"]
            s = dict(s, mW=qs["mW"], ci95_mW=qs["ci95_mW"])
        if ph.get("ab"):
            rec["ab"], rec["t0"] = ph["ab"], ph["t0"]
        if s["ci95_mW"] > NOISY_REL * s["mW"]:
            rec["flags"].append("noisy")
        if s["online"]:
            rec["flags"].append("charger-online")
        if rec["light"] is not None and s["lights"] and s["lights"] != [rec["light"]]:
            rec["flags"].append("light-moved")
        if p.get("lock") == "off":
            rec["flags"].append("lock-off")    # no samples while it slept: the counter's delta is the measure
        elif s["n"] < 0.8 * (ph["t1"] - ph["t0"]) / period:
            rec["flags"].append("gaps")
        if ph.get("locked"):
            rec["flags"].append("locked")
        if ph.get("events") is not None and rec["workload"] != "none":
            rec["events"] = ph["events"]
            if ph.get("secs_work"):
                rec["secs_work"] = ph["secs_work"]
            if rec["workload"] in ("typing", "epub", "pdf") and ph["events"] < 0.5 * (
                    rec["secs"] * (5 if rec["workload"] == "typing" else 1.0 / p.get("period", 10))):
                rec["flags"].append("few-events")
        if ph.get("panel") and ph.get("events"):
            rec["updates_per_event"] = round(sum(v for k, v in ph["panel"].items() if k != "lcdif_frames")
                                             / ph["events"], 2)
        lat = latency(ph.get("pages"), ph.get("probe"))
        if lat:
            rec["latency"] = lat
        out.append(rec)
    # energy per keystroke / page turn / job, in total and over the same profile's idle at the same light
    idle = {(r["profile"], r["light"]): r for r in out if r["workload"] == "none" and "again" not in r["phase"]}
    for r in out:
        if r["workload"] != "none" and r.get("events"):
            secs = r.get("secs_work", r["secs"])
            r["mJ_per_event"] = round(r["mW"] * secs / r["events"], 1)
            b = idle.get((r["profile"], r["light"]))
            if b:
                r["idle_mW"] = b["mW"]
                r["extra_mJ_per_event"] = round((r["mW"] - b["mW"]) * secs / r["events"], 1)
    # the run's drift: a phase repeated at the end (NAME-again) against its first run
    drift = None
    by = {r["phase"]: r for r in out}
    for r in out:
        if r["phase"].endswith("-again") and r["phase"][:-6] in by:
            d = r["mW"] - by[r["phase"][:-6]]["mW"]
            drift = {"phase": r["phase"][:-6], "delta_mW": d}
    sleeps = []
    for sr in sleep_recs:
        res = sleep_calc(rows, [tuple(x) for x in sr.get("suspends", [])], full_1s, wh,
                         sr.get("min_steps", planmod.MIN_STEPS))
        if res:
            res.update(phase=sr["name"], pen=sr.get("pen"), wakes=len(sr.get("wakes", [])))
            if sr.get("pen") == "on" and not sr.get("pen_switch_rewrites"):
                res["flags"].append("pen-switch-never-blocked")
            if (sr.get("wifi_link") or {}).get("connected") is False:
                res["flags"].append("no-wifi-link")     # a Wake-on-LAN arm that slept without the link
            if sr.get("light_at_wake") not in (None, "0"):
                res["flags"].append("lit-at-wake")
            if sr.get("page_at_wake") == "lock":
                res["flags"].append("lock-at-wake")     # the wake drew the lock screen, not the Sleeping page
            sleeps.append(res)
        else:
            sleeps.append({"phase": sr["name"], "pen": sr.get("pen"), "flags": ["no-suspend-found"]})
    res = {"schema": SCHEMA, "run": public_meta(meta), "pack_wh": wh, "pack_wh_source": src,
           "phases": out, "sleeps": sleeps, "drift": drift}
    if meta.get("ab"):
        res["ab"] = ab_summary(out, meta["ab"])
    if (meta.get("plan") or {}).get("pairs"):
        res["pairs"] = plan_pairs(sleeps, out, meta["plan"]["pairs"])
    ks = [r["k_mW2s"] for r in out if r.get("k_mW2s") and r["workload"] == "none"]
    if ks:
        res["k_mW2s_idle"] = round(st.median(ks))
    return res


def counter_stats(rows, ph, s, block_s=BLOCK_S):
    """A phase by the coulomb counter: the delta of the QH:QL reads at its start and end (its record), else of
    the first and last logged ones, over the time, x the mean voltage_now. The 95 % interval from the counter's
    BLOCK_S block means (the tablet's own variation; Student's t), or K_MW2S / T with fewer than 3 blocks."""
    v = s["V"]
    q = ph.get("qhql")
    pts = [(r["t"], r["qhql"]) for r in rows if ph["t0"] <= r["t"] <= ph["t1"] and "qhql" in r]
    if q and len(q) == 2 and all(isinstance(x, (list, tuple)) and x[1] is not None for x in q):
        (t0, c0), (t1, c1) = q
    elif len(pts) >= 2:
        (t0, c0), (t1, c1) = pts[0], pts[-1]
    else:
        return None
    mw = counter_mw(int(c0), int(c1), t1 - t0, v)
    if mw is None:
        return None
    blocks = window_mw(pts, v, block_s)
    if len(blocks) >= 3:
        ci = planmod.t95(len(blocks) - 1) * st.stdev(blocks) / math.sqrt(len(blocks))
        k = st.stdev(blocks) ** 2 * block_s
    else:
        ci, k = 1.96 * math.sqrt(planmod.K_MW2S / max(1.0, t1 - t0)), None
    out = {"mW": mw, "ci95_mW": ci}
    if k:
        out["k_mW2s"] = round(k)
    return out


PUBLIC_KEYS = ("id", "label", "plan_name", "date", "build", "kernel", "git", "host_git", "found", "start",
               "end", "books", "status", "notes", "features", "features_bridge", "ab", "counter", "end_check")


def public_meta(meta):
    """Only what a committed summary may hold: no network names, no file names, no addresses."""
    out = {k: meta[k] for k in PUBLIC_KEYS if k in meta}
    for k in ("start", "end"):
        if isinstance(out.get(k), dict):
            out[k] = {kk: vv for kk, vv in out[k].items() if kk not in ("ssid", "wifi_ssid", "ip", "bssid")}
    return out


def analyze_dir(rawdir, pack_wh=None):
    g = find(rawdir, "gauge.log", "log-final.txt", "log.txt")
    j = find(rawdir, "phases.jsonl")
    m = find(rawdir, "phases.txt")
    if not (j or m) or not (g or j):
        raise SystemExit("analyze: %s needs gauge.log (or log.txt) and phases.jsonl (or phases.txt)" % rawdir)
    meta = {}
    if find(rawdir, "meta.json"):
        with opener(os.path.join(rawdir, "meta.json")) as f:
            meta = json.load(f)
    if j:
        entries, sleeps = load_records(j)
    else:
        entries, sleeps = from_marks(load_marks(m)), []
    rows = load_gauge(g) if g else rows_from_samples(j)
    return analyze(rows, entries, sleeps, meta, pack_wh)


# ---- compare ---------------------------------------------------------------------------------------------
def mark(delta, threshold):
    if delta < -threshold:
        return "better"
    if delta > threshold:
        return "worse"
    return "same"


def compare(a, b):
    """Per phase in both runs: B - A. A difference counts when it is outside the two runs' 95 % intervals
    combined and outside the larger drift (a phase repeated at the end) of the two runs."""
    floor = max(abs((a.get("drift") or {}).get("delta_mW", 0)), abs((b.get("drift") or {}).get("delta_mW", 0)))
    rows = []
    pa = {r["phase"]: r for r in a.get("phases", []) + a.get("sleeps", [])}
    for rb in b.get("phases", []) + b.get("sleeps", []):
        ra = pa.get(rb["phase"])
        if not ra or "mW" not in ra or "mW" not in rb:
            continue
        d = rb["mW"] - ra["mW"]
        is_sleep = "asleep_h" in rb
        thr = math.sqrt(ra.get("ci95_mW", 0) ** 2 + rb.get("ci95_mW", 0) ** 2)
        if not is_sleep:
            thr = max(thr, floor)
        m = mark(d, thr)
        if is_sleep and ("few-gauge-steps" in ra.get("flags", []) or "few-gauge-steps" in rb.get("flags", [])):
            m = m + "?"
        row = {"phase": rb["phase"], "a_mW": ra["mW"], "b_mW": rb["mW"], "delta_mW": round(d),
               "delta_pct": round(100.0 * d / ra["mW"], 1) if ra["mW"] else None, "threshold_mW": round(thr),
               "mark": m}
        la, lb = ra.get("latency") or {}, rb.get("latency") or {}
        if la.get("first_ms_median") is not None and lb.get("first_ms_median") is not None:
            row["lat_a_ms"], row["lat_b_ms"] = la["first_ms_median"], lb["first_ms_median"]
        rows.append(row)
    warn = []
    ra, rb = a.get("run", {}), b.get("run", {})
    if ra.get("books") and rb.get("books") and ra["books"] != rb["books"]:
        warn.append("different books: page-turn phases do not compare")
    return {"a": ra.get("id") or ra.get("label"), "b": rb.get("id") or rb.get("label"), "noise_floor_mW": floor,
            "rows": rows, "warnings": warn}


# ---- tables ----------------------------------------------------------------------------------------------
def table(rows):
    rows = [tuple("" if c is None else str(c) for c in r) for r in rows]
    w = [max(len(r[i]) for r in rows) for i in range(len(rows[0]))]
    return "\n".join("  ".join(c.ljust(w[i]) for i, c in enumerate(r)).rstrip() for r in rows)


def show_summary(s):
    run = s.get("run", {})
    head = "run %s  plan %s  build %s  kernel %s  pack %.1f Wh (%s)" % (
        run.get("id") or run.get("label", "?"), run.get("plan_name", "?"), run.get("build", "?"),
        run.get("kernel", "?"), s["pack_wh"], s["pack_wh_source"])
    if isinstance(run.get("features"), dict):  # the developer switches the run had on (runner.features)
        on = sorted(k.replace("OMK_FEAT_", "") for k, v in run["features"].items() if v == "on")
        head += "  switches on: %s" % (", ".join(on) or "none")
    rows = [("phase", "mW", "+-95%", "by", "h@100%", "mJ/event", "extra mJ", "lat ms", "flags")]
    for r in s["phases"]:
        lat = r.get("latency") or {}
        lt = "%s/%s" % (lat.get("first_ms_median"), lat.get("busy_ms_median")) if lat.get("n") else ""
        rows.append((r["phase"], r["mW"], r["ci95_mW"], r.get("method", "samples"), r["hours_from_full"],
                     r.get("mJ_per_event"), r.get("extra_mJ_per_event"), lt, ",".join(r["flags"])))
    out = [head, table(rows)]
    if s.get("sleeps"):
        rows = [("sleep", "pen", "hours", "mW", "+-", "by", "floor", "charge_now mW", "steps", "days@100%", "flags")]
        for r in s["sleeps"]:
            if "mW" not in r:
                rows.append((r["phase"], r.get("pen"), "", "", "", "", "", "", "", "", ",".join(r["flags"])))
                continue
            rows.append((r["phase"], r.get("pen"), r["asleep_h"], r["mW"], r["ci95_mW"], r.get("method"),
                         r.get("floor_mW"), r["charge_now"]["mW"], r["charge_now_steps"], r["standby_days"],
                         ",".join(r["flags"]) + (" <%s mW" % r["upper_bound_mW"] if "upper_bound_mW" in r else "")))
        out.append(table(rows))
    if s.get("drift"):
        out.append("drift: %s repeated at the end %+d mW (the noise floor for a compare)" % (
            s["drift"]["phase"], s["drift"]["delta_mW"]))
    if s.get("ab"):
        out.append(show_ab(s["ab"]))
    if s.get("pairs"):
        out.append(show_pairs(s["pairs"]))
    out.append("by: qhql = the coulomb counter's delta, samples = the 2 s current_now mean; lat ms: the first "
               "panel frame / the update done after a key or page turn, medians; flags: docs/battery-tests.md")
    return "\n".join(out)


def show_ab(r):
    head = "A/B %s %s: A = %s, B = %s; %s, %s min a side after %s s, %s cycles A B A B ..." % (
        r.get("kind"), r.get("key"), r.get("a"), r.get("b"), r.get("workload"), r.get("minutes"),
        r.get("settle"), r.get("cycles"))
    if r.get("found") is not None:
        head += "; found %s, put back" % r["found"]
    out = [head]
    if r.get("ci95_mW") is None:
        out.append("B - A: %s (%s pairs)" % (r.get("verdict"), r.get("pairs")))
    else:
        out.append("A %s mW, B %s mW; B - A = %+.1f mW +- %.1f (95 %%, %d pairs, by %s): %s" % (
            r["a_mW"], r["b_mW"], r["mean_mW"], r["ci95_mW"], r["pairs"], ",".join(r.get("methods", [])),
            r["verdict"].upper() if r["verdict"] != "same within noise" else "same within noise"))
    if r.get("lat_a_ms") is not None and r.get("lat_b_ms") is not None:
        out.append("first panel frame after a key or page turn, median of the arms: A %d ms, B %d ms" % (
            r["lat_a_ms"], r["lat_b_ms"]))
    if r.get("k_mW2s"):
        nx = r["next_for_20mW"]
        out.append("this run's K %d mW^2 s; +-20 mW would take %d cycles of %s + %s min (about %d min)" % (
            r["k_mW2s"], nx["cycles"], nx["minutes"], nx["minutes"], nx["run_min"]))
    if "drift_mW_per_h" in r:
        out.append("A arm drift %+.1f mW/h (%+.1f mW on each pair)" % (r["drift_mW_per_h"], r["drift_bias_mW"]))
    out += ["warning: " + w for w in r.get("warnings", [])]
    return "\n".join(out)


def show_compare(c):
    rows = [("phase", "A mW", "B mW", "delta", "%", "+-", "mark", "lat A/B ms")]
    for r in c["rows"]:
        lat = "%s/%s" % (r["lat_a_ms"], r["lat_b_ms"]) if "lat_a_ms" in r else ""
        rows.append((r["phase"], r["a_mW"], r["b_mW"], "%+d" % r["delta_mW"],
                     "%+.1f" % r["delta_pct"] if r["delta_pct"] is not None else "", r["threshold_mW"], r["mark"], lat))
    out = ["A %s  ->  B %s  (noise floor %d mW)" % (c["a"], c["b"], c["noise_floor_mW"]), table(rows)]
    n = {k: sum(1 for r in c["rows"] if r["mark"].rstrip("?") == k) for k in ("better", "worse", "same")}
    out.append("better %d, worse %d, same within noise %d" % (n["better"], n["worse"], n["same"]))
    out += ["warning: " + w for w in c["warnings"]]
    return "\n".join(out)


def write_json(obj, path):
    with open(path + ".tmp", "w") as f:
        json.dump(obj, f, indent=1, sort_keys=True)
        f.write("\n")
    os.replace(path + ".tmp", path)


def main(argv):
    import argparse
    ap = argparse.ArgumentParser(prog="battbench.py", description=__doc__.split("\n")[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("plan")
    p.add_argument("plans", nargs="+")
    p.add_argument("--check", action="store_true")
    p = sub.add_parser("analyze")
    p.add_argument("rawdir")
    p.add_argument("--json")
    p.add_argument("--pack-wh", type=float)
    p = sub.add_parser("compare")
    p.add_argument("a")
    p.add_argument("b")
    p.add_argument("--json")
    p = sub.add_parser("ab-plan")
    p.add_argument("switch")
    p.add_argument("--workload", default="none")
    p.add_argument("--minutes", default="5")
    p.add_argument("--cycles", default="15")
    p.add_argument("--profile", default="balanced")
    p.add_argument("--light", default="off")
    p.add_argument("--period")
    p = sub.add_parser("size")
    p.add_argument("--target-mw", type=float, required=True)
    p.add_argument("--k", type=float, default=planmod.K_MW2S)
    p.add_argument("--minutes", type=float, default=5.0)
    p = sub.add_parser("import-legacy")
    p.add_argument("rawdir")
    p.add_argument("--label", required=True)
    for k in ("build", "kernel", "date", "plan-name", "notes", "json"):
        p.add_argument("--" + k)
    p.add_argument("--pack-wh", type=float)
    a = ap.parse_args(argv)
    if a.cmd == "plan":
        for path in a.plans:
            pl = planmod.load(path)
            print(("%s: OK, %d phases" % (path, len(pl["phases"]))) if a.check else planmod.describe(pl))
        return 0
    if a.cmd == "ab-plan":
        try:
            pl = planmod.ab_plan(a.switch, a.workload, a.minutes, a.cycles, a.profile, a.light, period=a.period)
        except planmod.PlanError as e:
            print("ab-plan: %s" % e, file=sys.stderr)
            return 2
        print(planmod.describe(pl))
        return 0
    if a.cmd == "size":
        try:
            z = planmod.ab_size(a.target_mw, a.k, a.minutes)
        except planmod.PlanError as e:
            print("size: %s" % e, file=sys.stderr)
            return 2
        print("+-%g mW on B - A (95 %%) at K %d mW^2 s: %d cycles of %g + %g min (%g min a side; %g min with "
              "the 30 s settles); with the sd known (z) %d cycles, %g min a side" % (
                  a.target_mw, a.k, z["cycles"], a.minutes, a.minutes, z["arm_min"], z["run_min"], z["z_cycles"],
                  z["z_arm_min"]))
        return 0
    if a.cmd in ("analyze", "import-legacy"):
        s = analyze_dir(a.rawdir, a.pack_wh)
        if a.cmd == "import-legacy":
            s["run"] = public_meta({"label": a.label, "build": a.build, "kernel": a.kernel, "date": a.date,
                                    "plan_name": a.plan_name, "notes": a.notes})
            s["run"] = {k: v for k, v in s["run"].items() if v is not None}
        if a.json:
            write_json(s, a.json)
        print(show_summary(s))
        return 0
    if a.cmd == "compare":
        with open(a.a) as f:
            sa = json.load(f)
        with open(a.b) as f:
            sb = json.load(f)
        c = compare(sa, sb)
        if a.json:
            write_json(c, a.json)
        print(show_compare(c))
        return 0
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))

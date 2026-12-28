#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""summarize.py RESULTS_DIR: tables from a crypt-bench.sh run (fio JSON + /proc/stat + power).

For every measured step: wall time, throughput (fio), the whole system's CPU time over the run
minus the idle rate measured just before it (net CPU-seconds), CPU-seconds per GB moved, and the
USB input power over the run minus the idle power before it (net joules, J per GB).
USER_HZ is 100 on arm64. Power: max77963 charger input current x voltage, minus what the battery
took (fuel gauge current x voltage); with a full battery that is the system's draw at the USB
port, converter losses included.
"""
import json
import os
import sys

HZ = 100.0


def read_snap(path):
    up = 0.0
    cpu = {}
    freq = {}
    kthr = 0
    for line in open(path):
        p = line.split()
        if p[0] == 'uptime':
            up = float(p[1])
        elif p[0] == 'cpu':
            v = [int(x) for x in p[1:]]
            user, nice, system, idle, iowait, irq, softirq = v[:7]
            steal = v[7] if len(v) > 7 else 0
            cpu = {'busy': user + nice + system + irq + softirq + steal,
                   'user': user + nice, 'sys': system, 'irq': irq + softirq, 'idle': idle + iowait}
        elif p[0] == 'freq':
            freq[int(p[1])] = int(p[2])
        elif p[0] == 'kthr':
            kthr = int(p[1])
    return up, cpu, freq, kthr


def power(path):
    vals = []
    for line in open(path):
        p = line.split()
        if len(p) != 5:
            continue
        _, ci, cv, bi, bv = (float(x) for x in p)
        # W = uA * uV / 1e12; battery current > 0 = charging (taken from the input).
        vals.append((ci * cv - bi * bv) / 1e12)
    return sum(vals) / len(vals) if vals else float('nan'), len(vals)


def fio_stats(path):
    if not os.path.exists(path):
        return None
    txt = open(path).read()
    txt = txt[txt.index('{'):]
    j = json.loads(txt)['jobs'][0]
    r, w = j['read'], j['write']
    d = r if r['io_bytes'] >= w['io_bytes'] else w
    lat = d.get('clat_ns', {})
    pct = lat.get('percentile', {})
    return {
        'bytes': r['io_bytes'] + w['io_bytes'],
        'mibs': (r['bw_bytes'] + w['bw_bytes']) / 1048576.0,
        'iops': r['iops'] + w['iops'],
        'lat_us': lat.get('mean', 0) / 1000.0,
        'p99_us': pct.get('99.000000', 0) / 1000.0,
        'fio_usr': j['usr_cpu'], 'fio_sys': j['sys_cpu'],
    }


def step(d):
    """CPU cost of one step, net of the background measured just before it.

    own   = user + sys of the command and its children (GNU time)
    kthr  = kernel threads (kcryptd, loop and block workqueues run on kworkers), minus the idle rate
    irq   = hard and soft interrupt time from /proc/stat, minus the idle rate
    net_cpu = own + kthr + irq. Other processes on the tablet are left out, which the
    whole-system /proc/stat delta (sys_net) cannot do; both are reported.
    """
    i0, c_i0, _, k_i0 = read_snap(os.path.join(d, 'idle0'))
    i1, c_i1, _, k_i1 = read_snap(os.path.join(d, 'idle1'))
    r0, c_r0, f0, k_r0 = read_snap(os.path.join(d, 'run0'))
    r1, c_r1, f1, k_r1 = read_snap(os.path.join(d, 'run1'))
    idle_dur = i1 - i0
    dur = r1 - r0
    busy_rate = (c_i1['busy'] - c_i0['busy']) / HZ / idle_dur
    sys_net = (c_r1['busy'] - c_r0['busy']) / HZ - busy_rate * dur
    k_rate = (k_i1 - k_i0) / HZ / idle_dur
    kthr = (k_r1 - k_r0) / HZ - k_rate * dur
    irq_rate = (c_i1['irq'] - c_i0['irq']) / HZ / idle_dur
    irq = (c_r1['irq'] - c_r0['irq']) / HZ - irq_rate * dur
    own = 0.0
    tpath = os.path.join(d, 'time')
    if os.path.exists(tpath):
        last = [ln for ln in open(tpath) if ln.strip()][-1].split()
        own = float(last[1]) + float(last[2])
    p_idle, _ = power(os.path.join(d, 'power-idle'))
    p_run, n_run = power(os.path.join(d, 'power-run'))
    hi = sum(f1.get(k, 0) - f0.get(k, 0) for k in f1 if k >= 1800000)
    tot = sum(f1.get(k, 0) - f0.get(k, 0) for k in f1) or 1
    # Runs recorded before the per-process accounting existed (no GNU time file, no kthr line)
    # fall back to the whole-system delta, which includes other processes' noise.
    method = 'own+kthr+irq'
    net_cpu = own + kthr + irq
    if not os.path.exists(tpath) and k_r1 == 0:
        method, net_cpu = 'system', sys_net
    return {'dur': dur, 'own': own, 'kthr': kthr, 'irq': irq, 'net_cpu': net_cpu,
            'method': method, 'sys_net': sys_net, 'bg_cores': busy_rate,
            'p_idle': p_idle, 'p_run': p_run, 'net_j': (p_run - p_idle) * dur,
            'n_power': n_run, 'f18': hi / tot}


def main():
    res = sys.argv[1]
    raw = os.path.join(res, 'raw')
    rows = []
    for label in sorted(os.listdir(raw)):
        d = os.path.join(raw, label)
        if not os.path.exists(os.path.join(d, 'run1')):
            continue
        s = step(d)
        f = fio_stats(os.path.join(res, 'fio', label + '.json'))
        rows.append((label, s, f))
    out = []
    out.append('| step | MiB/s | IOPS | mean lat us | p99 lat us | wall s | net CPU-s | CPU-s per GB | idle W | run W | net J per GB | time at 1.8 GHz |')
    out.append('|---|---|---|---|---|---|---|---|---|---|---|---|')
    for label, s, f in rows:
        if f:
            gb = f['bytes'] / 1e9
            cpg = s['net_cpu'] / gb if gb else float('nan')
            jpg = s['net_j'] / gb if gb else float('nan')
            out.append('| %s | %.1f | %.0f | %.0f | %.0f | %.1f | %.2f | %.2f | %.2f | %.2f | %.1f | %.0f%% |' % (
                label, f['mibs'], f['iops'], f['lat_us'], f['p99_us'], s['dur'], s['net_cpu'], cpg,
                s['p_idle'], s['p_run'], jpg, 100 * s['f18']))
        else:
            out.append('| %s | | | | | %.1f | %.2f | | %.2f | %.2f | net %.1f J | %.0f%% |' % (
                label, s['dur'], s['net_cpu'], s['p_idle'], s['p_run'], s['net_j'], 100 * s['f18']))
    print('\n'.join(out))
    json.dump([{'label': l, 'sys': s, 'fio': f} for l, s, f in rows],
              open(os.path.join(res, 'summary.json'), 'w'), indent=1)


main()

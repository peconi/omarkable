#!/usr/bin/env python3
# latency.py PEN_LOG STUB_LOG [--since US] [--margin PX]: ink latency from penclone.py's event log
# and the stub engine's swap log (both CLOCK_MONOTONIC microseconds, panel coordinates).
# For every pen-down frame: the first swap at or after it whose rectangle contains the point
# (grown by --margin pixels for the stroke width) is when the bridge handed that ink to the engine.
# Prints percentiles per engine mode and the share of points that never reached a swap.
# SPDX-License-Identifier: MIT
import argparse, bisect

def pct(v, p):
    if not v:
        return float('nan')
    v = sorted(v)
    return v[min(len(v) - 1, int(round(p / 100.0 * (len(v) - 1))))]

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('pen_log')
    ap.add_argument('stub_log')
    ap.add_argument('--since', type=int, default=0, help='ignore events before this time (us)')
    ap.add_argument('--until', type=int, default=1 << 62)
    ap.add_argument('--margin', type=int, default=4)
    ap.add_argument('--strokes', action='store_true', help='per-stroke counts')
    o = ap.parse_args()
    pts = []
    for line in open(o.pen_log):
        f = line.split()
        if len(f) >= 8 and f[0] == 'ev' and f[3] == '1':
            t = int(f[1])
            if o.since <= t <= o.until:
                pts.append((t, int(f[6]), int(f[7])))
    swaps = []
    for line in open(o.stub_log):
        f = line.split()
        if len(f) >= 8 and f[0] == 'swap':
            swaps.append((int(f[1]), int(f[2]), int(f[3]), int(f[4]), int(f[5]), int(f[6])))
    swaps.sort()
    ts = [s[0] for s in swaps]
    lat, lat_mode, missed = [], {}, 0
    m = o.margin
    strokes = []                                   # [first_t, last_t, points, reached]
    for t, x, y in pts:
        if not strokes or t - strokes[-1][1] > 100_000:
            strokes.append([t, t, 0, 0])
        strokes[-1][1] = t
        strokes[-1][2] += 1
        i = bisect.bisect_left(ts, t)
        hit = None
        while i < len(swaps) and swaps[i][0] - t < 5_000_000:
            st, sx, sy, sw, sh, mode = swaps[i]
            if sx - m <= x < sx + sw + m and sy - m <= y < sy + sh + m:
                hit = (st - t, mode)
                break
            i += 1
        if hit is None:
            missed += 1
            continue
        strokes[-1][3] += 1
        lat.append(hit[0] / 1000.0)
        lat_mode.setdefault(hit[1], []).append(hit[0] / 1000.0)
    print('points %d, reached a swap %d, never %d' % (len(pts), len(lat), missed))
    if o.strokes:
        t0 = pts[0][0] if pts else 0
        for a, b, n, r in strokes:
            print('  stroke at %6.2f s, %4d ms, %4d points, %4d reached a swap' % ((a - t0) / 1e6, (b - a) // 1000, n, r))
    if lat:
        print('evdev -> swap ms: p50 %.1f  p90 %.1f  p99 %.1f  min %.1f  max %.1f' %
              (pct(lat, 50), pct(lat, 90), pct(lat, 99), min(lat), max(lat)))
    for mode, v in sorted(lat_mode.items()):
        print('  first swap in mode %d: %d points, p50 %.1f ms, p90 %.1f ms' % (mode, len(v), pct(v, 50), pct(v, 90)))
    in_window = [s for s in swaps if pts and pts[0][0] - 100_000 <= s[0] <= pts[-1][0] + 3_000_000]
    modes = {}
    for s in in_window:
        modes[s[5]] = modes.get(s[5], 0) + 1
    if in_window:
        area = sum(s[3] * s[4] for s in in_window) / len(in_window)
        print('swaps during the strokes (+3 s): %d, by mode %s, mean area %.0f px' % (len(in_window), modes, area))

if __name__ == '__main__':
    main()

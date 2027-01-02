#!/usr/bin/env python3
"""release-gate.py: the release lanes' load-gated gate runner. It runs the next undone chunks, one at a time,
each under the Mac's load gate (1-minute load under 30), and keeps what passed at which commit in its state file,
so a lane calls it again and again (each call within its budget) until nothing is left.

  tools/dev/release-gate.py [BUDGET_S]   run chunks for up to BUDGET_S seconds (150 by default)
  tools/dev/release-gate.py --check      every test-all suite in exactly one chunk, every host case in one

Chunks: tools/test-all.sh PATTERN groups on the Mac; the host installer cases of tests/host/run.sh, taken
from that file (its CASES list and its `want NAME && NAME` lines), one chunk per case filter, so a new case
is in the gate without an edit here; run.sh's filter is any part of a name, so t_bootalign also runs
t_bootalign_nooffer and t_bootalign_bc6, and each case is run by exactly one chunk. full/tests/test-storage.sh
runs on the arm64 build host (OMK_GATE_ARM_HOST, omk-build-arm by default, nice -n 19, on a git archive of
HEAD): the Mac's BSD stat has no -c, so it fails two cases there that pass on Linux.
State and logs: OMK_GATE_DIR (by default $TMPDIR/omk-gate): gate-state.json (written through a .tmp file and
os.replace; a broken one starts the gate fresh with a warning), gate-logs/NAME.log.
GATE_SKIP=NAME,... skips chunks. A chunk passed at the current HEAD is not run again.
"""
import json
import os
import re
import subprocess
import sys
import time

REPO = os.path.realpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..'))
D = os.environ.get('OMK_GATE_DIR') or os.path.join(os.environ.get('TMPDIR', '/tmp'), 'omk-gate')
STATE = os.path.join(D, 'gate-state.json')
LOGD = os.path.join(D, 'gate-logs')
ARM = os.environ.get('OMK_GATE_ARM_HOST') or 'omk-build-arm'
TA = ['bash', 'tools/test-all.sh', '--keep-going']
G = 'test-display.py --group '
PAT = [
    ('c01-tools', ['tools/compat/', 'check-no-vendor-files.sh', 'check-no-keys', 'test-version.sh', 'test-publish-public.sh', 'test-dev.sh']),
    ('c02-speed-image', ['test-install-speed.sh', 'test-image.sh']),
    ('c03-wipe-devstate-bridge', ['test-clean-wipe.sh', 'test-devstate.sh', 'test-devstate-all.sh', 'bridge/tests/run.sh']),
    ('c04a-install-full', ['full/tests/test-install-full.sh']),
    ('c04b-full-rest', ['full/tests/test-boot.sh', 'full/tests/test-ttyleak.sh', 'full/tests/test-stage-steps.sh',
                        'full/stock-launcher/']),
    ('c05-device-sh', ['test-grid-client.sh', 'test-gpu.sh', 'test-omarchy-profile.sh', 'test-update.sh', 'test-wvkbd-pkg', 'test-launchboost']),
    ('c06a-display-sleep', [G + 'sleep']),
    ('c06b-display-power-lock', [G + 'power', G + 'lock']),
    ('c06c-display-net-bar-rest', [G + 'net', G + 'bar', G + 'rest', 'test-themes.py']),
    ('c07-settings', ['test-settings-scroll.py', 'test-settings-gpu-bar.py', 'test-settings-fast.py',
                      'test-grid-socket.py', 'test-settings-pen-asleep.py', 'test-slumber.py']),
    ('c08-device-py', ['test-firstrun-screens.py', 'test-gestures.py', 'test-priority.py', 'test-folio-patch.sh',
                       'test-grid-drag.py', 'test-light-parity.py', 'test-power-quickwins.py', 'test-speedtest.py',
                       'test-bar-and-windows.py', 'test-app-defaults.py']),
    ('c09-apps1', ['apps/rmsync/', 'apps/localsend/', 'apps/fastfetch/', 'apps/bluetooth/', 'apps/audio/',
                   'apps/barpanels/', 'apps/printing/']),
    ('c10-apps2', ['apps/media/', 'apps/nettui/', 'apps/usbmode/', 'apps/signal/', 'apps/whatsapp/', 'apps/pen/',
                   'apps/tailscale/', 'apps/discord/', 'apps/doom/', 'apps/radio/']),
    ('c11-sim-tools-render', ['tools/sim/', 'test_review_diff.py', 'test_release_gate.py', 'tools/bench/',
                              'render-modes.py', 'render-commands.py']),
    ('c12-busybox', ['test-busybox.sh']),
]
# test-all patterns run on the arm64 build host instead of the Mac
ARM_PAT = [('c04c-storage-arm', ['full/tests/test-storage.sh'])]
HOST_SUITE = 'bash tests/host/run.sh'
EST = {'c04a-install-full': 300, 'c12-busybox': 290, 'c03-wipe-devstate-bridge': 270, 'c04b-full-rest': 150,
       'c04c-storage-arm': 200, 'host-t_bootalign': 260, 'host-t_full_a': 200, 'host-t_full_b': 200}


def arm_cmd(pats, host=None):
    """A test-all run of PATS on the arm64 build host: HEAD's files (git archive) in a fresh /tmp folder there,
    nice -n 19, the folder removed afterwards; the exit code is the run's."""
    remote = ("d=$(mktemp -d /tmp/omk-gate.XXXXXX) || exit 2; trap 'cd /; rm -rf \"$d\"' EXIT; "
              "tar -xf - -C \"$d\" && cd \"$d\" && nice -n 19 " + " ".join(TA + pats))
    return ['sh', '-c', 'git archive --format=tar HEAD | ssh -o BatchMode=yes "$1" "$2"', 'arm-gate', host or ARM,
            remote]


def host_cases(repo=REPO):
    """The cases tests/host/run.sh runs: its CASES list (every tool flavor and bash), then its tablet-side
    `want NAME && NAME` lines."""
    with open(os.path.join(repo, 'tests', 'host', 'run.sh'), encoding='utf-8') as f:
        src = f.read()
    m = re.search(r'^CASES="([^"]*)"', src, re.M)
    cases = m.group(1).split() if m else []
    return cases + [c for c in re.findall(r'^want (t_\w+) && \1$', src, re.M) if c not in cases]


def host_filters(cases):
    """One run.sh filter per case, leaving out a case whose name holds another case's (run.sh's want() runs
    every case the filter is part of, so that case already runs in the shorter one's chunk)."""
    return [c for c in cases if not any(o != c and o in c for o in cases)]


def build_chunks(repo=REPO):
    chunks = [(n, TA + p) for n, p in PAT]
    chunks += [(n, arm_cmd(p)) for n, p in ARM_PAT]
    chunks.append(('x-sleep-page', ['python3', 'device/tests/test-sleep-page.py']))
    for c in host_filters(host_cases(repo)):
        chunks.append(('host-' + c, ['bash', 'tests/host/run.sh', c]))
    return chunks


CHUNKS = build_chunks()


def problems(repo=REPO):
    """Each test-all suite in exactly one chunk (the host suite by its cases), each host case run by exactly one
    host chunk, and every case run.sh defines run by it."""
    out = subprocess.check_output(['bash', 'tools/test-all.sh', '--list'], cwd=repo).decode()
    suites = [ln.split(None, 1)[1] for ln in out.splitlines() if ln.strip()]
    bad = []
    for s in suites:
        hits = [n for n, p in PAT + ARM_PAT if any(x in s for x in p)]
        if s == HOST_SUITE:
            hits.append('host-*')
        if len(hits) != 1:
            bad.append('suite %r in %s' % (s, hits))
    cases = host_cases(repo)
    filters = host_filters(cases)
    for c in cases:
        hits = [f for f in filters if f in c]
        if len(hits) != 1:
            bad.append('host case %s in %d chunks: %s' % (c, len(hits), hits))
    with open(os.path.join(repo, 'tests', 'host', 'run.sh'), encoding='utf-8') as f:
        defined = re.findall(r'^(t_\w+)\(\) \{', f.read(), re.M)
    for c in defined:
        if c not in cases:
            bad.append('host case %s is defined but run.sh never runs it' % c)
    return bad


def check():
    bad = problems()
    for b in bad:
        print(b)
    print('chunks=%d host cases=%d problems=%d' % (len(CHUNKS), len(host_cases()), len(bad)))
    return 1 if bad else 0


def load1():
    # vm.loadavg prints "{ 1m 5m 15m }": split()[0] is the brace, so [1] is the 1-minute average.
    return float(subprocess.check_output(['sysctl', '-n', 'vm.loadavg']).decode().split()[1])


def head():
    return subprocess.check_output(['git', '-C', REPO, 'rev-parse', '--short', 'HEAD']).decode().strip()


def load_state():
    """The state file's chunks, or a fresh state with a warning when it is broken (cut short, not an object,
    not UTF-8): a broken file crashed the gate at its start."""
    if not os.path.exists(STATE):
        return {}
    try:
        with open(STATE, encoding='utf-8') as f:
            st = json.load(f)
        if not isinstance(st, dict):
            raise ValueError('not a JSON object')
    except (OSError, ValueError) as e:
        print('warning: %s is broken (%s): starting fresh' % (STATE, e))
        return {}
    return {k: v for k, v in st.items() if isinstance(v, dict)}


def save_state(st):
    """Write the state through STATE.tmp and os.replace, so a gate stopped mid-write keeps the old state whole."""
    tmp = STATE + '.tmp'
    try:
        with open(tmp, 'w', encoding='utf-8') as f:
            json.dump(st, f, indent=1)
    except BaseException:
        try:
            os.remove(tmp)
        except OSError:
            pass
        raise
    os.replace(tmp, STATE)


def main():
    budget = float(sys.argv[1]) if len(sys.argv) > 1 else 150
    os.makedirs(LOGD, exist_ok=True)
    st = load_state()
    t0 = time.time()
    est = dict(EST)
    for k, v in st.items():
        est[k] = max(est.get(k, 0), v.get('secs', 0))
    skip = [x for x in os.environ.get('GATE_SKIP', '').split(',') if x]
    cur = head()
    for name, cmd in CHUNKS:
        if name in st and st[name]['rc'] == 0 and st[name].get('head') == cur:
            continue
        if name in skip:
            continue
        ran = any(v.get('run_at', 0) >= t0 for v in st.values())
        if time.time() - t0 + est.get(name, 120) * (1.4 if ran else 1.0) > budget:
            continue
        waited = 0
        while load1() >= 30:
            time.sleep(10)
            waited += 10
            if time.time() - t0 > budget + 60:
                print('load gate: still >= 30, stopping')
                return
        l0 = load1()
        s = time.time()
        with open(os.path.join(LOGD, name + '.log'), 'w') as f:
            rc = subprocess.call(cmd, cwd=REPO, stdout=f, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL)
        dt = round(time.time() - s, 1)
        tail = open(os.path.join(LOGD, name + '.log')).read().strip().splitlines()[-2:]
        st[name] = {'rc': rc, 'secs': dt, 'run_at': s, 'load_start': l0, 'waited': waited, 'tail': tail,
                    'head': head()}
        save_state(st)
        flag = ' DEVIATION>360s' if dt >= 360 else ''
        print(f'{name}: rc={rc} {dt}s load={l0} waited={waited}s{flag} | {" / ".join(tail)[:200]}')
    left = [n for n, _ in CHUNKS if not (n in st and st[n]['rc'] == 0 and st[n].get('head') == cur)]
    print('left:', len(left), left[:6])


if __name__ == '__main__':
    if len(sys.argv) > 1 and sys.argv[1] == '--check':
        sys.exit(check())
    main()

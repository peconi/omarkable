#!/usr/bin/env python3
"""devstate_all.py: the "everything" and PIN halves of tools/dev/devstate.sh, a developer tool (never
shipped to a tablet, never part of the product). One file, two sides: `host ...` runs on the computer
(devstate.sh calls it) and drives `tablet ...`, which goes to the tablet inside the ssh command line
(base64, run by the tablet's python3 as root) or runs here on a folder laid out like the tablet's /
(OMK_DEVSTATE_ROOT: the tests' fake tablet, and save --from-root).

  host save NAME [--full]          everything (ROOTS below, minus EXCLUDE) into STORE/NAME
  host verify NAME                 rehash every object of a set against its manifest
  host restore NAME [--force] [--force-adapter] [--dry-run] [--yes]
  host list NAME                   one set for people: counts and sizes, never a secret
  host pin borrow|return|check     the owner's PIN state out and back, byte for byte
  tablet info|scan|put|pin-get|pin-put|pin-test|pin-status

A set is content addressed: STORE/NAME/files.jsonl (path, type, mode, uid, gid, size, mtime, sha256 or
link target, one JSON line each), STORE/NAME/objects/ab/<sha256> (the bytes, 0600), STORE/NAME/manifest.
A save sends only the files whose size or mtime changed since the previous everything set, and links
the rest from it (the --link-dest idea), so each set stands alone and deleting one frees only its own;
every object it links is rehashed first, and a damaged or missing one is fetched from the tablet again.
A set's name is letters, digits, . _ - (never a path). A restore streams: the tablet's answers are read
while the set is sent, so no pipe fills up whatever the number of files.
Secrets (passphrases, link keys, tokens, the PIN's hash, the shadow line) are never printed, logged or
put on a command line: they travel over ssh's stdin and stdout into 0600 files under a 0700 store.
Exit: 0 done, 1 failed, 2 usage, 3 no full-mode tablet, 4 refused (another device), 5 refused (PIN).
"""
import fnmatch
import hashlib
import json
import os
import re
import stat
import subprocess
import sys
import threading
import time

USER = "omk"
UID_SESSION = 1000
# What `save` takes from the tablet (paths relative to /). Missing ones are skipped and named.
ROOTS = (
    ("home/omk", "the session user's whole home: every dotfile and app's data (1Password, gurk/Signal, "
                 "Brave, KOReader, Xournal++, shell history, ~/.ssh, ~/.config/omarkable with the rmsync "
                 "pairing and state, ~/Documents, the Drive's files when it is mounted)"),
    ("root/.ssh/authorized_keys", "the keys that may log in as root"),
    ("var/lib/iwd", "Wi-Fi networks with their passphrases"),
    ("var/lib/bluetooth", "the adapter and its pairings with their link keys"),
    ("var/lib/tailscale", "Tailscale's node state (its identity and login)"),
    ("var/lib/omarkable/state", "session.conf and every omarkable setting, the PIN hash, the lockout "
                                "counter, pin.reset/pin.hash.undo, firstrun.done, logs"),
    ("var/lib/omarkable/usbmode", "the USB mode settings (the drive image itself is excluded below)"),
    ("etc/sudoers.d/20-omarkable-firstrun", "the sudo rule the PIN sets"),
    ("etc/hostname", "hostname"),
    ("etc/localtime", "time zone (a link)"),
    ("etc/locale.conf", "locale"),
    ("etc/vconsole.conf", "console keymap"),
    ("etc/cups", "printers"),
)
SHADOW = "etc/shadow#" + USER  # the session user's /etc/shadow line (the PIN's sudo password), opaque
# Never saved: rebuildable caches and copies, listed here only. A pattern matches a path relative to /
# (fnmatch: * also crosses /); a match skips that file or the whole folder.
EXCLUDE = (
    ("home/omk/.cache", "XDG cache: thumbnails, fontconfig, shader caches, Brave's disk cache, pip; "
                        "every program rebuilds it on demand"),
    ("home/omk/.config/*/Cache", "Chromium/Electron HTTP cache (Brave, 1Password, other Electron apps)"),
    ("home/omk/.config/*/Code Cache", "Chromium/Electron compiled JavaScript"),
    ("home/omk/.config/*/GPUCache", "Chromium/Electron GPU program cache"),
    ("home/omk/.config/*/DawnCache", "Chromium WebGPU cache"),
    ("home/omk/.config/*/DawnGraphiteCache", "Chromium WebGPU cache"),
    ("home/omk/.config/*/DawnWebGPUCache", "Chromium WebGPU cache"),
    ("home/omk/.config/*/GraphiteDawnCache", "Chromium WebGPU cache"),
    ("home/omk/.config/*/GrShaderCache", "Chromium Skia shader cache"),
    ("home/omk/.config/*/ShaderCache", "Chromium shader cache"),
    ("home/omk/.config/*/Service Worker/CacheStorage", "web pages' offline caches, fetched again"),
    ("home/omk/.config/*/Service Worker/ScriptCache", "web pages' service worker scripts, fetched again"),
    ("home/omk/.config/*/component_crx_cache", "Chromium component downloads"),
    ("home/omk/.config/*/extensions_crx_cache", "Chromium extension downloads"),
    ("home/omk/.config/koreader/cache", "KOReader's page render cache"),
    ("home/omk/Drive/.Spotlight-V100", "what a Mac writes onto a drive it mounts"),
    ("home/omk/Drive/.fseventsd", "what a Mac writes onto a drive it mounts"),
    ("home/omk/Drive/.Trashes", "what a Mac writes onto a drive it mounts"),
    ("home/omk/Drive/.TemporaryItems", "what a Mac writes onto a drive it mounts"),
    ("home/omk/Drive/*.DS_Store", "Finder's folder settings"),
    ("home/omk/Drive/*._*", "AppleDouble files"),
    ("var/lib/omarkable/usbmode/*.img", "the USB drive image: its files are saved through the mounted "
                                        "Drive (home/omk/Drive); the image is rebuilt by usbmode"),
)
SERVICES = (  # (path prefix, unit): stopped while restore writes their state, started again after
    ("var/lib/bluetooth", "bluetooth"), ("var/lib/tailscale", "tailscaled"), ("etc/cups", "cups"),
)
PIN_FILES = ("var/lib/omarkable/state/pin.hash", "var/lib/omarkable/state/lock.failures",
             "var/lib/omarkable/state/pin.reset", "var/lib/omarkable/state/pin.hash.undo",
             "etc/sudoers.d/20-omarkable-firstrun", SHADOW)
TEST_PIN = "1" * 6  # the agents' test PIN; his own is never known here
CHUNK = 1 << 20

# ------------------------------------------------------------------ shared


def out(msg):
    print("devstate: " + msg, flush=True)


def fail(rc, msg):
    print("devstate: " + msg, file=sys.stderr, flush=True)
    sys.exit(rc)


def jline(obj):
    return (json.dumps(obj, sort_keys=True, separators=(",", ":")) + "\n").encode()


def human(n):
    for unit in ("B", "KB", "MB", "GB"):
        if n < 1024 or unit == "GB":
            return ("%d %s" % (n, unit)) if unit == "B" else ("%.1f %s" % (n, unit))
        n /= 1024.0


# ------------------------------------------------------------------ tablet side

R = os.environ.get("OMK_DEVSTATE_ROOT", "")
FAKE_OWN = bool(R) and os.geteuid() != 0  # a fake tablet: owners live in $R/.devstate-owners


def P(rel):
    return os.path.join(R or "/", rel)


def own_table():
    t = {}
    if FAKE_OWN:
        try:
            with open(P(".devstate-owners")) as f:
                for ln in f:
                    p, u, g = ln.rstrip("\n").rsplit(" ", 2)
                    t[p] = (int(u), int(g))
        except FileNotFoundError:
            pass
    return t


def own_save(t):
    if FAKE_OWN:
        with open(P(".devstate-owners"), "w") as f:
            for p in sorted(t):
                f.write("%s %d %d\n" % (p, t[p][0], t[p][1]))


def excluded(rel):
    return any(fnmatch.fnmatchcase(rel, pat) for pat, _ in EXCLUDE)


def device_id():
    for rel in ("proc/device-tree/serial-number", "sys/firmware/devicetree/base/serial-number",
                "sys/devices/soc0/serial_number"):
        try:
            with open(P(rel), "rb") as f:
                v = f.read().strip(b"\0\n ")
        except OSError:
            continue
        if v:
            return "serial-" + hashlib.sha256(v).hexdigest()[:16]
    macs = []
    try:
        for n in sorted(os.listdir(P("sys/class/net"))):
            if n.startswith("wl"):
                with open(P("sys/class/net/%s/address" % n)) as f:
                    macs.append(f.read().strip())
    except OSError:
        pass
    if macs:
        return "mac-" + hashlib.sha256(",".join(macs).encode()).hexdigest()[:16]
    return "unknown"


def mode_name():
    if os.access(P("usr/lib/omarkable/full/boot-ok"), os.X_OK) and os.path.isfile(P("usr/local/share/omarkable/setup-chroot.sh")):
        return "full"
    if os.access(P("home/root/omarkable/bin/omk-chroot"), os.X_OK):
        return "light"
    return "none"


def t_info():
    d = P("home/omk/Drive")
    # mounted (its files are saved), none (no drive made yet: nothing to save) or folder (a drive that
    # is not mounted now: its files are not visible); a fake tablet's folder counts as mounted
    drive = "mounted" if os.path.ismount(d) or (R and os.path.isdir(d)) else ("folder" if os.path.isdir(d) else "none")
    sys.stdout.write(json.dumps({"mode": mode_name(), "device": device_id(), "drive": drive}) + "\n")


def shadow_read():
    try:
        with open(P("etc/shadow"), "rb") as f:
            for ln in f.read().splitlines(True):
                if ln.startswith(USER.encode() + b":"):
                    return ln
    except FileNotFoundError:
        pass
    return None


def walk():
    """Every entry under ROOTS (sorted, parents first) as (rel, lstat); missing roots named."""
    own = own_table()
    missing = []
    res = []

    def visit(rel):
        if excluded(rel):
            return
        try:
            st = os.lstat(P(rel))
        except FileNotFoundError:
            return
        res.append((rel, st))
        if stat.S_ISDIR(st.st_mode):
            try:
                names = sorted(os.listdir(P(rel)))
            except OSError:
                return
            for n in names:
                visit(rel + "/" + n)

    for rel, _ in ROOTS:
        if os.path.lexists(P(rel)):
            visit(rel)
        else:
            missing.append(rel)
    return res, missing, own


def entry_of(rel, st, own):
    u, g = own.get(rel, (st.st_uid, st.st_gid))
    e = {"p": rel, "m": stat.S_IMODE(st.st_mode), "u": u, "g": g}
    if stat.S_ISDIR(st.st_mode):
        e["t"] = "d"
    elif stat.S_ISLNK(st.st_mode):
        e["t"] = "l"
        e["l"] = os.readlink(P(rel))
    elif stat.S_ISREG(st.st_mode):
        e.update(t="f", s=st.st_size, mt=st.st_mtime_ns)
    else:
        return None  # sockets, fifos, devices: nothing to keep
    return e


def hash_file(path):
    h = hashlib.sha256()
    n = 0
    with open(path, "rb") as f:
        while True:
            b = f.read(CHUNK)
            if not b:
                break
            h.update(b)
            n += len(b)
    return h.hexdigest(), n


def send_file(w, e, path):
    """The entry with "send": its size, the bytes, then a trailer with the sha256 of what was sent."""
    try:
        f = open(path, "rb")
    except OSError as x:
        e["err"] = x.strerror or "unreadable"
        w.write(jline(e))
        return
    with f:
        st0 = os.fstat(f.fileno())
        size = st0.st_size
        e["s"] = size
        e["send"] = size
        w.write(jline(e))
        h = hashlib.sha256()
        left = size
        while left:
            b = f.read(min(CHUNK, left))
            if not b:
                break
            h.update(b)
            w.write(b)
            left -= len(b)
        short = left > 0
        if short:
            pad = b"\0" * left
            w.write(pad)
        st1 = os.fstat(f.fileno())
        chg = short or st1.st_size != size or st1.st_mtime_ns != st0.st_mtime_ns
    w.write(jline({"h": None if short else h.hexdigest(), "chg": chg, "short": short}))


def t_scan(args):
    """stdin: the cache (JSON lines p, s, mt, h). --send: changed files' bytes go along (save);
    --hash: changed files are hashed here, no bytes leave (restore's plan and its check)."""
    sendmode = "--send" in args
    cache = {}
    for ln in sys.stdin.buffer.read().splitlines():
        if ln.strip():
            c = json.loads(ln)
            cache[c["p"]] = c
    w = sys.stdout.buffer
    ents, missing, own = walk()
    w.write(jline({"info": {"device": device_id(), "missing": missing, "mode": mode_name()}}))
    for rel, st in ents:
        e = entry_of(rel, st, own)
        if e is None:
            w.write(jline({"skip": rel}))
            continue
        if e["t"] == "f":
            c = cache.get(rel)
            if c and c.get("s") == e["s"] and c.get("mt") == e["mt"] and c.get("h"):
                e["h"] = c["h"]
            elif sendmode:
                send_file(w, e, P(rel))
                continue
            else:
                try:
                    e["h"], _ = hash_file(P(rel))
                except OSError as x:
                    e["err"] = x.strerror or "unreadable"
        w.write(jline(e))
    line = shadow_read()
    if line is not None:
        e = {"p": SHADOW, "t": "x", "s": len(line), "h": hashlib.sha256(line).hexdigest()}
        if sendmode and (cache.get(SHADOW) or {}).get("h") != e["h"]:
            e["send"] = len(line)
            w.write(jline(e))
            w.write(line)
            w.write(jline({"h": e["h"], "chg": False, "short": False}))
        else:
            w.write(jline(e))
    w.write(jline({"end": True}))
    w.flush()


def write_atomic(path, data_iter, mode, uid, gid, own, rel):
    d = os.path.dirname(path)
    tmp = os.path.join(d, ".%s.devstate-%d" % (os.path.basename(path), os.getpid()))
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    h = hashlib.sha256()
    try:
        try:
            for b in data_iter:
                h.update(b)
                os.write(fd, b)
            os.fsync(fd)
            set_owner(fd, tmp, uid, gid, own, rel)
            os.fchmod(fd, mode)
        finally:
            os.close(fd)
        os.rename(tmp, path)
    except BaseException:  # a stream cut short: no temp file left beside his files
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise
    return h.hexdigest()


def set_owner(fd, path, uid, gid, own, rel):
    if FAKE_OWN:
        own[rel] = (uid, gid)
    elif fd is not None:
        os.fchown(fd, uid, gid)
    else:
        os.lchown(path, uid, gid)


def shadow_put(line):
    """The session user's /etc/shadow line put back byte for byte, under the passwd lock, the file's
    own owner and mode kept, replaced by a rename."""
    import fcntl
    path = P("etc/shadow")
    lk = open(P("etc/.pwd.lock"), "a")
    fcntl.lockf(lk, fcntl.LOCK_EX)
    try:
        with open(path, "rb") as f:
            lines = f.read().splitlines(True)
        n = 0
        for i, ln in enumerate(lines):
            if ln.startswith(USER.encode() + b":"):
                lines[i] = line
                n += 1
        if n != 1:
            raise RuntimeError("etc/shadow has %d lines for %s" % (n, USER))
        st = os.stat(path)
        tmp = path + ".devstate-%d" % os.getpid()
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        try:
            try:
                os.write(fd, b"".join(lines))
                os.fsync(fd)
                if not FAKE_OWN:
                    os.fchown(fd, st.st_uid, st.st_gid)
                os.fchmod(fd, stat.S_IMODE(st.st_mode))
            finally:
                os.close(fd)
            os.rename(tmp, path)
        except BaseException:  # no copy of the shadow file left in etc
            try:
                os.unlink(tmp)
            except OSError:
                pass
            raise
    finally:
        lk.close()


def read_exact(r, n):
    while n:
        b = r.read(min(CHUNK, n))
        if not b:
            raise EOFError("the stream ended early")
        n -= len(b)
        yield b


SYSTEMCTL_TIMEOUT = float(os.environ.get("OMK_DEVSTATE_SYSTEMCTL_TIMEOUT") or 60)
TIMED_OUT = []  # "VERB UNIT" of each systemctl call that did not finish in SYSTEMCTL_TIMEOUT seconds


def systemctl(*a):
    """True when systemctl A... succeeded; a call that hangs (a unit that never stops or starts) is
    given up after SYSTEMCTL_TIMEOUT seconds and named in TIMED_OUT, so a restore never hangs on it."""
    try:
        return subprocess.run(("systemctl",) + a, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                              stderr=subprocess.DEVNULL, timeout=SYSTEMCTL_TIMEOUT).returncode == 0
    except subprocess.TimeoutExpired:
        TIMED_OUT.append(" ".join(x for x in a if not x.startswith("-")))
        return False


def t_put():
    """stdin: a header line {"stop": [units]} then entries; an entry with "send" is followed by its
    bytes. Writes each the way it was saved (owner, mode, mtime); dirs get theirs last. Prints one
    line per written file with the sha256 of what is on disk now, then the units started again."""
    r = sys.stdin.buffer
    w = sys.stdout.buffer
    head = json.loads(r.readline())
    own = own_table()
    stopped = [u for u in head.get("stop", []) if systemctl("is-active", "--quiet", u) and systemctl("stop", u)]
    dirs = []
    bad = 0
    try:
        while True:
            ln = r.readline()
            if not ln:
                break
            try:
                e = json.loads(ln)
            except ValueError:  # the computer's side ended inside a line: stop here, services back below
                bad += 1
                w.write(jline({"p": "", "err": "the stream from the computer ended inside an entry"}))
                break
            if e.get("end"):
                break
            rel, t = e["p"], e["t"]
            path = P(rel)
            try:
                if t == "x":
                    shadow_put(b"".join(read_exact(r, e["send"])))
                    w.write(jline({"p": rel, "ok": True}))
                elif t == "d":
                    if os.path.islink(path) or (os.path.lexists(path) and not os.path.isdir(path)):
                        os.unlink(path)
                    os.makedirs(path, exist_ok=True)
                    dirs.append(e)
                elif t == "l":
                    os.makedirs(os.path.dirname(path), exist_ok=True)
                    if os.path.lexists(path) and not (os.path.islink(path) and os.readlink(path) == e["l"]):
                        if os.path.isdir(path) and not os.path.islink(path):
                            raise RuntimeError("a folder where the set has a link")
                        os.unlink(path)
                    if not os.path.lexists(path):
                        os.symlink(e["l"], path)
                    set_owner(None, path, e["u"], e["g"], own, rel)
                elif t == "f":
                    os.makedirs(os.path.dirname(path), exist_ok=True)
                    if "send" in e:
                        h = write_atomic(path, read_exact(r, e["send"]), e["m"], e["u"], e["g"], own, rel)
                    else:
                        set_owner(None, path, e["u"], e["g"], own, rel)
                        os.chmod(path, e["m"])
                        h = None
                    os.utime(path, ns=(e["mt"], e["mt"]), follow_symlinks=False)
                    if h is not None:
                        disk, _ = hash_file(path)
                        w.write(jline({"p": rel, "h": disk}))
            except Exception as x:  # one bad path never stops the others
                bad += 1
                w.write(jline({"p": rel, "err": str(x)[:200]}))
        for e in reversed(dirs):
            set_owner(None, P(e["p"]), e["u"], e["g"], own, e["p"])
            os.chmod(P(e["p"]), e["m"])
    finally:
        own_save(own)
        started = [u for u in stopped if systemctl("start", u)]
        if head.get("hostname") and not R:
            subprocess.run(["hostname", "-F", P("etc/hostname")], stdin=subprocess.DEVNULL,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        w.write(jline({"end": True, "stopped": stopped, "started": started, "bad": bad,
                       "timeout": TIMED_OUT, "timeout_s": SYSTEMCTL_TIMEOUT}))
        w.flush()


# --- the PIN: his state out and back byte for byte; the test PIN set the product's own way ---
FIRSTRUN = os.environ.get("OMK_DEVSTATE_FIRSTRUN") or "/usr/local/bin/omarkable-firstrun-root"
OMARKABLE = os.environ.get("OMK_DEVSTATE_OMARKABLE") or "/usr/local/bin/omarkable"


def helper(verb, stdin=""):
    env = {"PATH": "/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "C"}
    for k in os.environ:  # the tests' fake tablet (nothing of these is set on a real one)
        if k in ("OMK_STATE_DIR", "OMK_FIRSTRUN_SYSTEM", "OMK_DEVSTATE_ROOT") or (R and k.startswith("FAKE_")):
            env[k] = os.environ[k]
    p = subprocess.run([FIRSTRUN, verb], input=stdin, capture_output=True, text=True, env=env)
    kv = {}
    for ln in p.stdout.splitlines():
        if "=" in ln:
            k, v = ln.split("=", 1)
            kv[k] = v
    return p.returncode, kv


def pin_state():
    st = []
    for rel in PIN_FILES:
        if rel == SHADOW:
            line = shadow_read()
            st.append({"p": rel, "present": line is not None, "data": line})
            continue
        try:
            s = os.lstat(P(rel))
            with open(P(rel), "rb") as f:
                data = f.read()
            own = own_table().get(rel, (s.st_uid, s.st_gid))
            st.append({"p": rel, "present": True, "data": data, "m": stat.S_IMODE(s.st_mode), "u": own[0], "g": own[1]})
        except FileNotFoundError:
            st.append({"p": rel, "present": False, "data": None})
    return st


def pin_public(st):
    """Without the bytes: present, sha256, mode, owner (what --check and return compare)."""
    res = []
    for e in st:
        x = {k: v for k, v in e.items() if k != "data"}
        if e["data"] is not None:
            x["h"] = hashlib.sha256(e["data"]).hexdigest()
        res.append(x)
    return res


def t_pin_get():
    import base64
    rc, kv = helper("status")
    st = pin_state()
    for e in st:
        if e["data"] is not None:
            e["b64"] = base64.b64encode(e["data"]).decode()
    pub = pin_public(st)
    for e, p in zip(st, pub):
        if "b64" in e:
            p["b64"] = e["b64"]
    sys.stdout.write(json.dumps({"kind": kv.get("kind", ""), "failures": kv.get("failures", ""),
                                 "device": device_id(), "files": pub}) + "\n")


def t_pin_status():
    rc, kv = helper("status")
    p = subprocess.run([OMARKABLE, "pin", "status"], capture_output=True, text=True,
                       env={"PATH": "/usr/local/bin:/usr/bin:/bin", "LANG": "C",
                            **{k: os.environ[k] for k in ("OMK_STATE_DIR", "OMK_DEVSTATE_ROOT", "OMK_DEVSTATE_FIRSTRUN", "FAKE_LOG") if k in os.environ}})
    sys.stdout.write(json.dumps({"kind": kv.get("kind", ""), "failures": kv.get("failures", ""),
                                 "wait": kv.get("wait", ""), "says": p.stdout.strip().splitlines()[:1],
                                 "files": pin_public(pin_state())}) + "\n")


def t_pin_put():
    """stdin: the bundle pin-get printed. Each file back byte for byte with its mode and owner, or
    removed where it was absent; the shadow line back in place."""
    import base64
    b = json.loads(sys.stdin.read())
    own = own_table()
    for e in b["files"]:
        rel = e["p"]
        if rel == SHADOW:
            if e["present"]:
                shadow_put(base64.b64decode(e["b64"]))
            continue
        if e["present"]:
            os.makedirs(os.path.dirname(P(rel)), exist_ok=True)
            write_atomic(P(rel), [base64.b64decode(e["b64"])], e["m"], e["u"], e["g"], own, rel)
        else:
            try:
                os.unlink(P(rel))
            except FileNotFoundError:
                pass
            own.pop(rel, None)
    own_save(own)
    t_pin_status()


def t_pin_test():
    """The test PIN, the product's own way: `omarkable pin reset` (pin.hash to pin.hash.undo), then the
    new PIN through the helper's pin command as the lock screen sets it after a reset (sudo password
    and sudoers rule included). The PIN goes through stdin only."""
    rc, kv = helper("reset")
    if kv.get("result") not in ("ok", "pending"):
        sys.stdout.write(json.dumps({"ok": False, "step": "reset", "result": kv.get("result", ""), "rc": rc}) + "\n")
        return
    rc, kv = helper("pin", "kind=pin\nsecret=%s\n" % TEST_PIN)
    ok = kv.get("result") == "ok"
    rc2, st = helper("status")
    sys.stdout.write(json.dumps({"ok": ok and st.get("kind") == "pin", "step": "pin", "result": kv.get("result", ""),
                                 "rc": rc, "kind": st.get("kind", "")}) + "\n")


def tablet(argv):
    if not argv:
        fail(2, "tablet: info|scan|put|pin-get|pin-put|pin-test|pin-status")
    v, a = argv[0], argv[1:]
    if v == "info":
        t_info()
    elif v == "scan":
        t_scan(a)
    elif v == "put":
        t_put()
    elif v == "pin-get":
        t_pin_get()
    elif v == "pin-put":
        t_pin_put()
    elif v == "pin-test":
        t_pin_test()
    elif v == "pin-status":
        t_pin_status()
    else:
        fail(2, "tablet: unknown verb " + v)


# ------------------------------------------------------------------ host side

STORE = os.environ.get("OMK_DEVSTATE_DIR") or os.path.expanduser("~/.config/omarkable/devstate")
HOST = os.environ.get("DS_HOST", "")
FROM = os.environ.get("DS_FROM", "")
SSH_OPTS = os.environ.get("DS_SSH_OPTS", "-o BatchMode=yes -o ConnectTimeout=8 -o ServerAliveInterval=10").split()


def remote(args, stdin=subprocess.PIPE):
    if FROM:
        env = dict(os.environ, OMK_DEVSTATE_ROOT=FROM)
        return subprocess.Popen([sys.executable, os.path.abspath(__file__), "tablet"] + args,
                                stdin=stdin, stdout=subprocess.PIPE, env=env)
    import base64
    with open(os.path.abspath(__file__), "rb") as f:
        b64 = base64.b64encode(f.read()).decode()
    cmd = "python3 -c \"$(printf %%s %s | base64 -d)\" tablet %s" % (b64, " ".join(args))
    return subprocess.Popen(["ssh"] + SSH_OPTS + [HOST, cmd], stdin=stdin, stdout=subprocess.PIPE)


def remote_json(args, data=b""):
    p = remote(args)
    o, _ = p.communicate(data)
    try:
        return json.loads(o.decode().strip().splitlines()[-1])
    except (ValueError, IndexError):
        return None


def info_or_die():
    i = remote_json(["info"])
    if not i:
        fail(3, "no tablet answers at %s" % (HOST or FROM))
    if i.get("mode") != "full":
        fail(3, "%s is not running omarkable in full mode (devstate works with full mode only)" % (HOST or FROM))
    return i


def private_dir(path):
    os.makedirs(path, mode=0o700, exist_ok=True)
    os.chmod(path, 0o700)


NAME_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*")


def set_dir(name):
    """STORE/NAME for a set name of letters, digits, . _ - (exit 2 otherwise): a name is never a path."""
    if not NAME_RE.fullmatch(name or ""):
        fail(2, "bad set name %r (letters, digits, . _ -, not starting with . or -)" % name)
    return os.path.join(STORE, name)


def rm_stale(path, what):
    """A leftover from an earlier run removed, or exit 1 when it cannot be (never built on top of)."""
    if os.path.lexists(path):
        subprocess.run(["rm", "-rf", path], stderr=subprocess.DEVNULL)
        if os.path.lexists(path):
            fail(1, "cannot remove the stale %s %s (remove it by hand); nothing changed" % (what, path))


def write_private_json(path, obj):
    """obj as JSON into path (0600), complete or not at all: a temp file, fsync, then a rename."""
    tmp = "%s.tmp-%d" % (path, os.getpid())
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w") as f:
        os.fchmod(f.fileno(), 0o600)
        json.dump(obj, f)
        f.flush()
        os.fsync(f.fileno())
    os.replace(tmp, path)


def obj_path(setdir, h):
    return os.path.join(setdir, "objects", h[:2], h)


def load_entries(setdir):
    with open(os.path.join(setdir, "files.jsonl")) as f:
        return [json.loads(ln) for ln in f if ln.strip()]


def set_meta(setdir):
    m = {}
    try:
        with open(os.path.join(setdir, "manifest")) as f:
            for ln in f:
                k, _, v = ln.rstrip("\n").partition(" ")
                m.setdefault(k, v)
    except FileNotFoundError:
        pass
    return m


def everything_sets():
    res = []
    if os.path.isdir(STORE):
        for n in sorted(os.listdir(STORE)):
            d = os.path.join(STORE, n)
            if not n.startswith(".") and set_meta(d).get("parts") == "everything" and os.path.isfile(os.path.join(d, "files.jsonl")):
                res.append(d)
    return sorted(res, key=lambda d: set_meta(d).get("saved", ""))


def prev_objects_ok(prev):
    """The previous set's objects that are whole (size and sha256 rehashed now); only those are linked."""
    good, bad = set(), set()
    for e in load_entries(prev):
        if e["t"] not in ("f", "x") or e["h"] in good or e["h"] in bad:
            continue
        op = obj_path(prev, e["h"])
        try:
            whole = os.path.getsize(op) == e.get("s") and hash_file(op)[0] == e["h"]
        except OSError:
            whole = False
        (good if whole else bad).add(e["h"])
    return good, bad


def h_save(name, full):
    dest = set_dir(name)
    if os.path.lexists(dest):
        fail(1, "a set named %s exists already: %s" % (name, dest))
    info = info_or_die()
    prev = None if full else (everything_sets() or [None])[-1]
    private_dir(STORE)
    tmp = os.path.join(STORE, "." + name + ".partial")
    rm_stale(tmp, "unfinished set")
    private_dir(tmp)
    private_dir(os.path.join(tmp, "objects"))
    cache = b""
    prev_ents = {}
    if prev:
        good, damaged = prev_objects_ok(prev)
        for e in load_entries(prev):
            if e["t"] in ("f", "x") and e["h"] in good:
                prev_ents[e["p"]] = e
                cache += jline({"p": e["p"], "s": e.get("s"), "mt": e.get("mt"), "h": e["h"]})
        if damaged:
            out("previous set %s: %d object(s) damaged or missing; those files are fetched again from the tablet"
                % (os.path.basename(prev), len(damaged)))
    t0 = time.time()
    p = remote(["scan", "--send"])
    p.stdin.write(cache)
    p.stdin.close()
    try:
        return save_stream(p, tmp, dest, info, prev, t0)
    except (ValueError, EOFError, KeyError) as x:  # a dropped ssh: a torn line or a file cut short
        p.kill()
        p.wait()
        subprocess.run(["rm", "-rf", tmp])
        fail(1, "the transfer was interrupted (%s); nothing saved" % (str(x)[:120] or type(x).__name__))


def save_stream(p, tmp, dest, info, prev, t0):
    r = p.stdout
    ents, sent, linked, changed, errs, skipped = [], 0, 0, [], [], 0
    sent_bytes = 0
    head = json.loads(r.readline() or b"{}")
    missing = head.get("info", {}).get("missing", [])
    done = False
    new_objs = set()
    while True:
        ln = r.readline()
        if not ln:
            break
        e = json.loads(ln)
        if e.get("end"):
            done = True
            break
        if "skip" in e:
            skipped += 1
            continue
        if "err" in e:
            errs.append(e["p"])
            continue
        if "send" in e:
            n = e.pop("send")
            fd_path = os.path.join(tmp, "objects", ".incoming")
            h = hashlib.sha256()
            with open(fd_path, "wb") as f:
                os.fchmod(f.fileno(), 0o600)
                for b in read_exact(r, n):
                    h.update(b)
                    f.write(b)
            tr = json.loads(r.readline())
            if tr.get("short") or tr.get("h") != h.hexdigest():
                os.unlink(fd_path)
                changed.append(e["p"]) if tr.get("short") else errs.append(e["p"])
                continue
            if tr.get("chg"):
                changed.append(e["p"])
            e["h"] = h.hexdigest()
            op = obj_path(tmp, e["h"])
            private_dir(os.path.dirname(op))
            if os.path.exists(op):
                os.unlink(fd_path)
            else:
                os.rename(fd_path, op)
                new_objs.add(e["h"])
            sent += 1
            sent_bytes += n
        elif e["t"] in ("f", "x"):
            op = obj_path(tmp, e["h"])
            if not os.path.exists(op):
                src = obj_path(prev, e["h"]) if prev else None
                if not src or not os.path.exists(src):
                    errs.append(e["p"])
                    continue
                private_dir(os.path.dirname(op))
                os.link(src, op)
            linked += 1
        ents.append(e)
    rc = p.wait()
    secs = time.time() - t0
    if not done or rc != 0:
        subprocess.run(["rm", "-rf", tmp])
        fail(1, "the transfer was interrupted: the tablet's scan stopped early (exit %s); nothing saved" % rc)
    ents.sort(key=lambda e: e["p"])
    with open(os.path.join(tmp, "files.jsonl"), "w") as f:
        os.fchmod(f.fileno(), 0o600)
        for e in ents:
            f.write(json.dumps(e, sort_keys=True, separators=(",", ":")) + "\n")
    nfiles = sum(1 for e in ents if e["t"] in ("f", "x"))
    nbytes = sum(e.get("s", 0) for e in ents if e["t"] in ("f", "x"))
    bad = verify_set(tmp, ents, rehash=new_objs)
    if bad:
        subprocess.run(["rm", "-rf", tmp])
        fail(1, "the copy does not match the manifest (%d entries); nothing saved" % bad)
    prev_secs = float(set_meta(prev).get("seconds", "0") or 0) if prev else 0.0
    with open(os.path.join(tmp, "manifest"), "w") as f:
        os.fchmod(f.fileno(), 0o600)
        f.write("omarkable-devstate-set\n")  # first line: tools/check-no-keys.sh finds a set by it
        f.write("saved %s\n" % time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()))
        f.write("host %s\n" % ("from-root" if FROM else HOST))
        f.write("parts everything\n")
        f.write("device %s\n" % info["device"])
        f.write("entries %d\nfiles %d\nbytes %d\nsent %d\nsent_bytes %d\nlinked %d\nseconds %.1f\n" %
                (len(ents), nfiles, nbytes, sent, sent_bytes, linked, secs))
        f.write("previous %s\n" % (os.path.basename(prev) if prev else "none"))
        for m in missing:
            f.write("absent %s\n" % m)
        f.write("changed_during_save %d\nunreadable %d\nspecial_skipped %d\n" % (len(changed), len(errs), skipped))
        f.write("drive %s\n" % info.get("drive", "?"))
    os.rename(tmp, dest)
    out("saved: %s" % dest)
    out("everything: %d entries, %d files, %s; %d sent (%s), %d linked from %s; %.1f s" %
        (len(ents), nfiles, human(nbytes), sent, human(sent_bytes), linked,
         os.path.basename(prev) if prev else "no previous set", secs))
    out("verified: every file's sha256 on the tablet matches the copy; %d new object(s) rehashed on disk, "
        "every linked one rehashed before the scan" % len(new_objs))
    if prev_secs and secs > max(30.0, 3 * prev_secs):
        out("SLOW: this save took %.1f s, the previous one %.1f s" % (secs, prev_secs))
    if missing:
        out("not on the tablet (skipped): " + ", ".join(missing))
    if info.get("drive") == "folder":
        out("WARNING: the Drive is not mounted on the tablet: its files are not in this set")
    elif info.get("drive") == "none":
        out("the tablet has no USB drive (omarkable-usbmode: drive none): no Drive files to save")
    if changed:
        out("%d file(s) changed while they were read (saved as read): %s" % (len(changed), ", ".join(changed[:5])))
    if errs:
        out("%d file(s) could not be read: %s" % (len(errs), ", ".join(errs[:5])))
    return 0


def verify_set(setdir, ents, rehash=None):
    """Every file's object exists with its size; objects in rehash (all when None) hashed again."""
    bad = 0
    done = set()
    for e in ents:
        if e["t"] not in ("f", "x"):
            continue
        op = obj_path(setdir, e["h"])
        try:
            st = os.stat(op)
        except FileNotFoundError:
            out("verify: missing object for %s" % e["p"])
            bad += 1
            continue
        if st.st_size != e.get("s", st.st_size):
            out("verify: size differs for %s" % e["p"])
            bad += 1
            continue
        if (rehash is None or e["h"] in rehash) and e["h"] not in done:
            if hash_file(op)[0] != e["h"]:
                out("verify: sha256 differs for %s" % e["p"])
                bad += 1
            done.add(e["h"])
    return bad


def h_verify(name):
    d = set_dir(name)
    if set_meta(d).get("parts") != "everything":
        fail(1, "%s is not an everything set" % name)
    ents = load_entries(d)
    t0 = time.time()
    bad = verify_set(d, ents)
    if bad:
        fail(1, "verify: %d entr(ies) of %s do not match its manifest" % (bad, name))
    out("verify: %s: all %d entries match the manifest (%d objects rehashed, %.1f s)" %
        (name, len(ents), len({e["h"] for e in ents if "h" in e}), time.time() - t0))
    return 0


def tablet_now(cache_ents):
    p = remote(["scan", "--hash"])
    data = b"".join(jline({"p": e["p"], "s": e.get("s"), "mt": e.get("mt"), "h": e["h"]})
                    for e in cache_ents if e["t"] == "f")
    o, _ = p.communicate(data)
    now = {}
    for ln in o.splitlines():
        e = json.loads(ln)
        if "p" in e and "skip" not in e:
            now[e["p"]] = e
    return now


def differs(want, have):
    if have is None or have.get("t") != want["t"]:
        return "write"
    if want["t"] in ("f", "x") and have.get("h") != want["h"]:
        return "write"
    if want["t"] == "l" and have.get("l") != want["l"]:
        return "write"
    if want["t"] == "x":
        return None
    if (have.get("m"), have.get("u"), have.get("g")) != (want["m"], want["u"], want["g"]):
        return "meta"
    return None


BT = "var/lib/bluetooth"


def is_mac(x):
    return re.fullmatch(r"[0-9A-F]{2}(:[0-9A-F]{2}){5}", x) is not None


def adapters(paths):
    """The Bluetooth adapters (var/lib/bluetooth/<address>) among paths."""
    return sorted({q[3] for q in (x.split("/") for x in paths) if len(q) >= 4 and "/".join(q[:3]) == BT and is_mac(q[3])})


def move_adapter(ents, frm, to):
    """The set with the pairings of the adapters frm moved onto adapter to, as the narrow restore's
    --force-adapter does: each paired device's folder and the name cache; the saved adapter's own
    files (its settings) are left out, so this tablet's adapter keeps its own."""
    res, seen = [], set()
    for e in ents:
        q = e["p"].split("/")
        if len(q) >= 4 and "/".join(q[:3]) == BT and q[3] in frm:
            if len(q) == 4 or not (is_mac(q[4]) or q[4] == "cache"):
                continue
            e = dict(e, p="/".join(q[:3] + [to] + q[4:]))
        if e["p"] in seen:
            if e["t"] == "d":
                continue
            fail(4, "refused: --force-adapter: two saved adapters hold %s; move them by hand" % e["p"])
        seen.add(e["p"])
        res.append(e)
    return res


def h_restore(name, force, dry, yes, force_adapter=False):
    d = set_dir(name)
    meta = set_meta(d)
    if meta.get("parts") != "everything":
        fail(1, "%s is not an everything set" % name)
    ents = load_entries(d)
    info = info_or_die()
    if info["device"] != meta.get("device") and not force:
        fail(4, "refused: set %s was saved from device %s, this tablet is %s; --force restores it anyway" %
             (name, meta.get("device"), info["device"]))
    now = tablet_now(ents)
    # Pairings belong to the adapter's address (as in the narrow restore): another adapter is refused
    # unless --force-adapter, which moves them onto this tablet's one adapter.
    sa, ta = adapters(e["p"] for e in ents), adapters(now)
    other = [a for a in sa if a not in ta]
    if sa and not ta:
        out("bluetooth: the tablet shows no adapter yet; the pairings go back under the saved adapter %s "
            "(they work when this tablet's adapter has that address)" % ", ".join(sa))
    elif other:
        if not force_adapter:
            fail(4, "refused: pairings are per adapter: this set's are for adapter %s, this tablet's is %s. "
                 "--force-adapter moves them (the devices may still need pairing again)" % (", ".join(other), ", ".join(ta)))
        if len(ta) != 1:
            fail(4, "refused: the tablet has several adapters; --force-adapter needs exactly one")
        ents = move_adapter(ents, set(other), ta[0])
        out("bluetooth: --force-adapter: the pairings saved for adapter %s go onto this tablet's adapter %s"
            % (", ".join(other), ta[0]))
    plan = [(e, differs(e, now.get(e["p"]))) for e in ents]
    writes = [e for e, k in plan if k == "write"]
    metas = [e for e, k in plan if k == "meta"]
    extra = sorted(set(now) - {e["p"] for e in ents})
    out("restore %s onto %s: %d entries; %d to write (%s), %d owner/mode fixes, %d already in place" %
        (name, HOST or FROM, len(ents), len(writes), human(sum(e.get("s", 0) for e in writes)), len(metas),
         len(ents) - len(writes) - len(metas)))
    for root, _ in ROOTS + ((SHADOW, ""),):
        n = sum(1 for e in writes if e["p"] == root or e["p"].startswith(root + "/"))
        if n:
            out("  %s: %d to write" % (root, n))
    if extra:
        out("  %d path(s) on the tablet are not in the set; restore leaves them" % len(extra))
    # every object the restore sends is checked before the first write, so a damaged set writes nothing
    gone = []
    for e in writes:
        if e["t"] in ("f", "x"):
            try:
                whole = os.path.getsize(obj_path(d, e["h"])) == e["s"]
            except OSError:
                whole = False
            if not whole:
                gone.append(e["p"])
    if gone:
        fail(1, "refused: the set is damaged: %d object(s) missing or of the wrong size (%s); nothing written "
             "(tools/dev/devstate.sh verify %s)" % (len(gone), ", ".join(gone[:5]), name))
    if dry:
        out("dry run: nothing written")
        return 0
    if not yes:
        sys.stdout.write("devstate: restore everything of %s onto %s? [y/N] " % (name, HOST or FROM))
        sys.stdout.flush()
        ans = sys.stdin.readline().strip()
        if not sys.stdin.isatty():
            print(ans)
        if ans not in ("y", "Y", "yes"):
            out("nothing restored")
            return 0
    todo = writes + metas + [e for e, k in plan if k is None and e["t"] == "d"]
    todo.sort(key=lambda e: e["p"])
    stop = sorted({u for pre, u in SERVICES for e in writes if e["p"].startswith(pre + "/") or e["p"] == pre})
    p = remote(["put"])
    wset = {id(e) for e in writes}
    werr = []

    def feed():
        """The set to the tablet's put, in a thread: the tablet answers one line per file while it
        reads, so the answers are read at the same time (below) or both pipes fill and both sides wait."""
        w = p.stdin
        try:
            w.write(jline({"stop": stop, "hostname": any(e["p"] == "etc/hostname" for e in writes)}))
            for e in todo:
                if id(e) in wset and e["t"] in ("f", "x"):
                    w.write(jline(dict(e, send=e["s"])))
                    with open(obj_path(d, e["h"]), "rb") as f:
                        while True:
                            b = f.read(CHUNK)
                            if not b:
                                break
                            w.write(b)
                else:
                    w.write(jline(e))
            w.write(jline({"end": True}))
        except OSError as x:  # BrokenPipeError: the tablet's side ended; what it confirmed is read below
            werr.append(x)
        finally:
            try:
                w.close()
            except OSError:
                pass

    th = threading.Thread(target=feed, daemon=True)
    th.start()
    res, torn = [], 0
    for ln in p.stdout:
        if not ln.strip():
            continue
        try:
            res.append(json.loads(ln))
        except ValueError:
            torn += 1
    th.join()
    rc = p.wait()
    tail = res[-1] if res and res[-1].get("end") else None
    if tail is None:
        done = [x["p"] for x in res if "h" in x or x.get("ok")]
        out("FAILED: the transfer was interrupted (the tablet's side ended with exit %s%s): %d file(s) confirmed "
            "written%s" % (rc, ", %s" % werr[0].__class__.__name__ if werr else "", len(done),
                           (", the last " + done[-1]) if done else ""))
        if stop:
            out("the services stopped for the restore may still be stopped on the tablet: %s (systemctl start %s)"
                % (", ".join(stop), " ".join(stop)))
        fail(1, "restore %s interrupted; run the same restore again (it writes only what still differs)" % name)
    byp = {e["p"]: e for e in ents}
    bad = torn
    if werr and not isinstance(werr[0], BrokenPipeError):
        out("FAILED: sending the set stopped: %s" % str(werr[0])[:200])
        bad += 1
    for x in res:
        if "err" in x:
            out("FAILED: %s: %s" % (x["p"], x["err"]))
            bad += 1
        elif "h" in x and x["p"] in byp and x["h"] != byp[x["p"]]["h"]:
            out("FAILED: %s: written, but its sha256 on the tablet differs" % x["p"])
            bad += 1
    for u in tail.get("timeout", []):
        out("FAILED: systemctl %s did not finish in %d s on the tablet" % (u, tail.get("timeout_s", 60)))
        bad += 1
    left_stopped = [u for u in tail.get("stopped", []) if u not in tail.get("started", [])]
    if left_stopped:
        out("FAILED: stopped for the restore and not started again: %s (systemctl start %s on the tablet)"
            % (", ".join(left_stopped), " ".join(left_stopped)))
        bad += len(left_stopped)
    if tail.get("stopped"):
        out("services stopped while writing and started again: %s" % ", ".join(tail.get("started", [])))
    now = tablet_now(ents)
    left = [e["p"] for e in ents if differs(e, now.get(e["p"]))]
    if left:
        out("verify: %d entr(ies) differ from the set after the restore: %s" % (len(left), ", ".join(left[:5])))
        bad += len(left)
    if bad:
        fail(1, "restore: %d problem(s)" % bad)
    out("restored %s: all %d entries verified against the manifest (sha256, mode, owner)" % (name, len(ents)))
    out("restart the session (log out and in, or reboot) so running apps read their restored files")
    return 0


def h_list(name):
    d = set_dir(name)
    m = set_meta(d)
    print("%s  (%s, from %s)" % (name, m.get("saved", "?"), m.get("host", "?")))
    print("  everything: %s files, %s, device %s, saved in %s s (%s sent, %s linked from %s)" %
          (m.get("files", "?"), human(int(m.get("bytes", "0") or 0)), m.get("device", "?"), m.get("seconds", "?"),
           m.get("sent", "?"), m.get("linked", "?"), m.get("previous", "?")))
    return 0


# --- PIN borrow, return, check ---
PIN_DIR = os.path.join(STORE, "pin")


def pin_sums_match(saved, now):
    """True when every PIN file on the tablet is what was saved: presence, sha256, mode, owner."""
    keyset = ("present", "h", "m", "u", "g")
    nowd = {e["p"]: e for e in now}
    for e in saved:
        n = nowd.get(e["p"], {})
        for k in keyset:
            if e["p"] == SHADOW and k in ("m", "u", "g"):
                continue
            if e.get(k) != n.get(k):
                return False
    return True


def pin_lock():
    """PIN_DIR/.lock held (flock) for a whole borrow or return; exit 5 while another one runs."""
    import fcntl
    private_dir(STORE)
    private_dir(PIN_DIR)
    path = os.path.join(PIN_DIR, ".lock")
    f = open(path, "a")
    os.chmod(path, 0o600)
    try:
        fcntl.flock(f.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        fail(5, "refused: another pin borrow or return is running (%s)" % path)
    PIN_LOCKS.append(f)  # held until the process ends


PIN_LOCKS = []


def h_pin(verb, force, locked=False):
    borrowed = os.path.join(PIN_DIR, "borrowed")
    if verb in ("check", "--check"):
        if os.path.isdir(borrowed):
            with open(os.path.join(borrowed, "bundle.json")) as f:
                b = json.load(f)
            out("borrowed since %s: his PIN state is saved in %s; the tablet has the test PIN" % (b.get("borrowed"), borrowed))
        else:
            rets = sorted(n for n in os.listdir(PIN_DIR) if n.startswith("returned-")) if os.path.isdir(PIN_DIR) else []
            if not rets:
                out("never borrowed: no PIN state saved in %s" % PIN_DIR)
                return 0
            with open(os.path.join(PIN_DIR, rets[-1], "bundle.json")) as f:
                b = json.load(f)
            out("returned %s (borrowed %s)" % (b.get("returned", "?"), b.get("borrowed", "?")))
        st = remote_json(["pin-status"]) if (HOST or FROM) else None
        if st:
            same = pin_sums_match(b["files"], st["files"])
            out("tablet: %s; omarkable pin status: %s" % (
                "his own PIN state is in place" if same else "holds a PIN state other than his saved one",
                (st.get("says") or ["?"])[0]))
        return 0
    if verb == "borrow":
        pin_lock()
        if os.path.exists(borrowed):
            fail(5, "refused: a borrowed PIN state is saved already (%s); return it first (devstate pin return)" % borrowed)
        info = info_or_die()
        b = remote_json(["pin-get"])
        if not b or "files" not in b:
            fail(1, "the tablet did not send its PIN state; nothing changed")
        if b.get("kind") not in ("pin", "passphrase"):
            fail(5, "refused: the tablet has no PIN set (status %s); nothing to borrow" % (b.get("kind") or "?"))
        b["borrowed"] = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
        b["host"] = HOST or "from-root"
        b["device"] = info["device"]
        private_dir(STORE)
        private_dir(PIN_DIR)
        tmp = os.path.join(PIN_DIR, ".borrowed.partial")
        rm_stale(tmp, "unfinished borrow")
        private_dir(tmp)
        write_private_json(os.path.join(tmp, "bundle.json"), b)
        os.rename(tmp, borrowed)
        out("his PIN state saved (%d file(s), byte for byte, never shown) in %s" % (sum(1 for e in b["files"] if e["present"]), borrowed))
        t = remote_json(["pin-test"])
        if not t or not t.get("ok"):
            out("setting the test PIN failed (%s); putting his PIN state back" % (t or {}).get("step", "no answer"))
            h_pin("return", True, locked=True)
            fail(1, "borrow failed; his PIN state is back")
        out("borrowed: the tablet's PIN is now the agents' test PIN (set by omarkable pin reset and the "
            "lock screen's own pin command); give it back with: tools/dev/devstate.sh pin return")
        return 0
    if verb == "return":
        if not os.path.isdir(borrowed):
            fail(5, "refused: no borrowed PIN state is saved (%s); nothing to return" % borrowed)
        if not locked:
            pin_lock()
        if not os.path.isdir(borrowed):
            fail(5, "refused: the borrowed PIN state was returned meanwhile (%s)" % borrowed)
        with open(os.path.join(borrowed, "bundle.json")) as f:
            b = json.load(f)
        info = info_or_die()
        if info["device"] != b.get("device") and not force:
            fail(4, "refused: the PIN state was borrowed from device %s, this tablet is %s (--force)" % (b.get("device"), info["device"]))
        p = remote(["pin-put"])
        o, _ = p.communicate(json.dumps(b).encode())
        try:
            st = json.loads(o.decode().strip().splitlines()[-1])
        except (ValueError, IndexError):
            fail(1, "the tablet did not confirm the return; his state stays saved in %s, run return again" % borrowed)
        if not pin_sums_match(b["files"], st["files"]):
            fail(1, "after the return the tablet's PIN files differ from his saved ones; his state stays saved in %s" % borrowed)
        says = (st.get("says") or [""])[0]
        if not says.startswith(("a pin is set", "a passphrase is set")):
            fail(1, "omarkable pin status says %r, not that a PIN is set; his state stays saved in %s" % (says, borrowed))
        wait = st.get("wait")
        if wait not in ("", "0", None):
            # pin_sums_match above: lock.failures is byte-identical to the one saved at the borrow, so a
            # wait now comes from his own wrong tries before the borrow, never from the agents'
            saved = next((e for e in b["files"] if e["p"].endswith("/lock.failures")), {})
            if not saved.get("present"):
                fail(1, "the lock screen still waits %s s after wrong tries; his state stays saved" % wait)
            out("his own lockout counter from before the borrow is back byte for byte: the lock screen waits "
                "%s s before his next try, from his own wrong tries" % wait)
        b["returned"] = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
        write_private_json(os.path.join(borrowed, "bundle.json"), b)
        dest = os.path.join(PIN_DIR, "returned-" + time.strftime("%Y%m%dT%H%M%S", time.gmtime()))
        n = 1
        while os.path.lexists(dest + ("" if n == 1 else "-%d" % n)):
            n += 1
        os.rename(borrowed, dest + ("" if n == 1 else "-%d" % n))
        out("returned: every PIN file is byte-identical to his saved state (sha256 checked), no lockout the agents caused; "
            "omarkable pin status: %s" % says)
        return 0
    fail(2, "pin: borrow, return or --check")


def host(argv):
    if not argv:
        fail(2, "host: save|verify|restore|list|pin")
    v, a = argv[0], argv[1:]
    flags = {x for x in a if x.startswith("--")}
    pos = [x for x in a if not x.startswith("--")]
    if v in ("save", "verify", "restore", "list") and not pos:
        fail(2, "host %s NAME" % v)
    if v == "save":
        return h_save(pos[0], "--full" in flags)
    if v == "verify":
        return h_verify(pos[0])
    if v == "restore":
        return h_restore(pos[0], "--force" in flags, "--dry-run" in flags, "--yes" in flags, "--force-adapter" in flags)
    if v == "list":
        return h_list(pos[0])
    if v == "pin":
        return h_pin((pos + [x for x in a if x == "--check"] + [""])[0], "--force" in flags)
    fail(2, "host: unknown verb " + v)


if __name__ == "__main__":
    if len(sys.argv) >= 2 and sys.argv[1] == "tablet":
        tablet(sys.argv[2:])
    elif len(sys.argv) >= 2 and sys.argv[1] == "host":
        sys.exit(host(sys.argv[2:]) or 0)
    else:
        fail(2, "usage: devstate_all.py host|tablet ...")

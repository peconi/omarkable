#!/usr/bin/env python3
"""Compare a new reMarkable Paper Pro (ferrari) release with the last supported one, for every
dependency omarkable has on the stock side (docs/compat.md has the list and what each verdict means).

Inputs are two release folders made by tools/compat/fetch-stock.sh on the build host:
  DIR/root/        the extracted root filesystem (read-only)
  DIR/swu/         the SWU's members (sw-description, imx-boot, the update scripts)
  DIR/FILELIST.tsv mode, owner, size, path, link target of every entry
  DIR/rootfs.ext4.verity (optional) the root image, for its ext4 feature line

Usage: stock-compat.py --old DIR --new DIR [--repo REPO] [--json FILE] [--bases-row]
Exit: 0 PASS (every dependency the same or compatible by rule), 1 GAPS (the report names each),
2 usage or unreadable input. Nothing is written except --json. reMarkable's files are only read.

Each check gives one verdict per dependency:
  same        byte-identical (or the same facts)
  compatible  changed, and the rule for that dependency says omarkable keeps working (named why)
  work        changed in a way that needs omarkable work before full mode can support it (named)
  device      changed in a way only a tablet can settle (named)
  unknown     the check could not read its input (a missing tool or file): never a PASS
"""
import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

VERDICT_ORDER = ["same", "compatible", "device", "work", "unknown"]

# The stock tools install-full.sh and the host installer run on the reMarkable (inventory_common,
# inventory_prepare_image, the switch and kernel steps).
INSTALLER_TOOLS = ["mmc", "sha256sum", "dd", "mount", "umount", "systemctl", "sync", "chroot", "stat", "tar",
                   "gunzip", "gzip", "mke2fs", "e2fsck", "dumpe2fs", "du", "df", "fuser", "swupdate", "rsync"]
TOOL_DIRS = ["bin", "sbin", "usr/bin", "usr/sbin"]
# Stock units the light mode and full mode start, stop, mask or read (host/remote, full/install-full.sh,
# full/stock-launcher), and the A/B flow's own units (docs/full-mode.md section 2).
UNITS = ["xochitl.service", "swupdate.service", "update-engine.service", "rm-apply-ota.service", "rm-sanity.service",
         "rm-sanity.timer", "rm-reset-boot-count.service", "memfaultd.service", "tee-supplicant.service",
         "homekey.service", "home.mount", "usr-share-remarkable.mount"]
UNIT_DIRS = ["lib/systemd/system", "usr/lib/systemd/system", "etc/systemd/system"]
# Text files of the A/B and update flow whose content omarkable depends on.
FLOW_FILES = ["usr/lib/swupdate/conf.d/09-swupdate-args", "etc/swupdate.cfg", "usr/bin/rm-emergency.sh",
              "usr/sbin/rootdev", "sbin/rootdev", "usr/bin/rootdev"]
SWU_SCRIPTS = ["preinstall.sh", "postinstall.sh", "update-bootloader.sh"]
ENGINE = "usr/lib/plugins/scenegraph/libqsgepaper.so"
PLATFORM = "usr/lib/plugins/platforms/libepaper.so"
KEYSTORE = ["usr/sbin/homekey", "usr/sbin/tee-supplicant", "usr/bin/tee-supplicant"]


def sha(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for b in iter(lambda: f.read(1 << 20), b""):
            h.update(b)
    return h.hexdigest()


def run(cmd, **kw):
    """Output of a tool, or None when it is missing or fails."""
    if shutil.which(cmd[0]) is None:
        return None
    try:
        return subprocess.run(cmd, check=True, capture_output=True, text=True, errors="replace", **kw).stdout
    except (subprocess.CalledProcessError, OSError):
        return None


def rp(d, rel):
    return os.path.join(d, "root", rel)


def resolve_in_root(d, rel):
    """Path of rel inside DIR/root, following symlinks inside that root (absolute links included)."""
    root = os.path.join(d, "root")
    cur = rel.strip("/")
    for _ in range(40):
        parts = cur.split("/")
        acc = ""
        moved = False
        for i, part in enumerate(parts):
            nxt = f"{acc}/{part}" if acc else part
            full = os.path.join(root, nxt)
            if os.path.islink(full):
                tgt = os.readlink(full)
                base = tgt.lstrip("/") if tgt.startswith("/") else os.path.normpath(os.path.join(os.path.dirname(nxt), tgt))
                cur = "/".join([base] + parts[i + 1:])
                moved = True
                break
            acc = nxt
        if not moved:
            return os.path.join(root, cur)
    return None


def read_text(d, rel):
    p = resolve_in_root(d, rel)
    if not p or not os.path.isfile(p):
        return None
    with open(p, "r", errors="replace") as f:
        return f.read()


def os_release(d):
    t = read_text(d, "etc/os-release") or ""
    out = {}
    for line in t.splitlines():
        if "=" in line:
            k, v = line.split("=", 1)
            out[k] = v.strip().strip('"')
    return out


def kernel_release(d):
    for base in ("lib/modules", "usr/lib/modules"):
        p = resolve_in_root(d, base)
        if p and os.path.isdir(p):
            rels = sorted(x for x in os.listdir(p) if os.path.isdir(os.path.join(p, x)))
            if rels:
                return rels
    return []


def tree_hashes(d, base, pattern=None):
    """{relative path: sha256} of the regular files under DIR/root/base."""
    p = resolve_in_root(d, base)
    out = {}
    if not p or not os.path.isdir(p):
        return None
    for dp, _dn, fn in os.walk(p):
        for n in fn:
            full = os.path.join(dp, n)
            if os.path.islink(full) or not os.path.isfile(full):
                continue
            rel = os.path.relpath(full, p)
            if pattern and not re.search(pattern, rel):
                continue
            out[rel] = sha(full)
    return out


def diff_maps(a, b):
    added = sorted(set(b) - set(a))
    removed = sorted(set(a) - set(b))
    changed = sorted(k for k in set(a) & set(b) if a[k] != b[k])
    return added, removed, changed


def result(name, verdict, summary, detail=None):
    return {"name": name, "verdict": verdict, "summary": summary, "detail": detail or []}


# ---------------------------------------------------------------- checks

def check_os(old, new):
    o, n = os_release(old), os_release(new)
    if not n:
        return result("os-release", "unknown", "no /etc/os-release in the new root")
    d = [f"IMG_VERSION {o.get('IMG_VERSION')} -> {n.get('IMG_VERSION')}",
         f"Codex Linux VERSION_ID {o.get('VERSION_ID')} -> {n.get('VERSION_ID')}"]
    if n.get("NAME") != "Codex Linux":
        return result("os-release", "work", f"NAME is {n.get('NAME')!r}; install-full.sh requires Codex Linux", d)
    return result("os-release", "compatible" if o != n else "same", "NAME=Codex Linux (what the installer checks)", d)


def fit_info(d, tmp):
    """Images of /boot/fitImage (dumpimage -l), the Linux version string and the device trees' text."""
    fit = resolve_in_root(d, "boot/fitImage")
    if not fit or not os.path.isfile(fit):
        return None
    info = {"sha256": sha(fit), "images": [], "linux": None, "dts": {}}
    listing = run(["dumpimage", "-l", fit])
    if listing is None:
        return info
    idx = -1
    cur = None
    for line in listing.splitlines():
        m = re.match(r"\s*Image (\d+) \((.+)\)", line)
        if m:
            idx = int(m.group(1))
            cur = {"index": idx, "name": m.group(2), "type": "", "compression": ""}
            info["images"].append(cur)
            continue
        if cur is not None:
            m = re.match(r"\s*Type:\s*(.+)", line)
            if m:
                cur["type"] = m.group(1).strip()
            m = re.match(r"\s*Compression:\s*(.+)", line)
            if m:
                cur["compression"] = m.group(1).strip()
    for im in info["images"]:
        out = os.path.join(tmp, f"img{im['index']}")
        if run(["dumpimage", "-T", "flat_dt", "-p", str(im["index"]), "-o", out, fit]) is None:
            continue
        with open(out, "rb") as f:
            data = f.read()
        if "Kernel" in im["type"]:
            raw = data
            if "gzip" in im["compression"]:
                import gzip
                raw = gzip.decompress(data)
            elif "lzma" in im["compression"] or "xz" in im["compression"]:
                import lzma
                raw = lzma.decompress(data)
            m = re.search(rb"Linux version [^\n\x00]{5,200}", raw)
            info["linux"] = m.group(0).decode(errors="replace") if m else None
        elif "Flat Device Tree" in im["type"]:
            dts = run(["dtc", "-q", "-I", "dtb", "-O", "dts", out])
            if dts is not None:
                # phandles are renumbered between builds; compare without them
                info["dts"][im["name"]] = "\n".join(l for l in dts.splitlines() if "phandle" not in l)
    return info


def check_kernel(old, new, tmp):
    ko, kn = kernel_release(old), kernel_release(new)
    fo, fn = fit_info(old, os.path.join(tmp, "o")), fit_info(new, os.path.join(tmp, "n"))
    if fn is None or not kn:
        return [result("kernel", "unknown", "no /boot/fitImage or no /lib/modules/<release> in the new root")]
    out = []
    fo_sha = fo["sha256"] if fo else "-"   # an old release without a fitImage still gets a report
    det = [f"release {ko} -> {kn}", f"fitImage sha256 {fo_sha[:16]}... -> {fn['sha256'][:16]}...",
           f"Linux version: {fn['linux']}"]
    same = ko == kn and fo_sha == fn["sha256"]
    if same:
        out.append(result("kernel", "same", "the same stock kernel", det))
    else:
        oldv = re.match(r"(\d+\.\d+)", ko[0] if ko else "")
        newv = re.match(r"(\d+\.\d+)", kn[0])
        series = "a new kernel series" if (oldv and newv and oldv.group(1) != newv.group(1)) else "a rebuilt kernel"
        det.append("full mode --kernel stock: copies the running kernel, its modules and firmware as a set; "
                   "the slot's U-Boot must start it (see bootloader)")
        det.append("full mode --kernel omarkable: built from the old release's source (kernel-pin.env "
                   "OMK_KERNEL_STOCK_RELEASE); needs a build from reMarkable's published source of the new release")
        out.append(result("kernel", "work", f"{series}: omarkable's own kernel must be rebuilt from the new source; "
                          "the stock-kernel choice needs a device start", det))
    # device trees
    if fo and fn and fo["dts"] and fn["dts"]:
        dd = []
        for name in sorted(set(fo["dts"]) | set(fn["dts"])):
            a, b = fo["dts"].get(name), fn["dts"].get(name)
            if a is None or b is None:
                dd.append(f"{name}: {'added' if a is None else 'removed'}")
                continue
            if a != b:
                al, bl = set(a.splitlines()), set(b.splitlines())
                dd.append(f"{name}: {len(bl - al)} lines new, {len(al - bl)} lines gone")
        models = sorted(set(re.findall(r'model = "([^"]+)"', "\n".join(fn["dts"].values()))))
        dd.append(f"models in the new device trees: {models}")
        v = "same" if all(fo["dts"].get(k) == fn["dts"].get(k) for k in set(fo["dts"]) | set(fn["dts"])) else "device"
        if "reMarkable Ferrari" not in models:
            v = "work"
            dd.append("no device tree says model \"reMarkable Ferrari\", which install-full.sh checks")
        out.append(result("device-tree", v, "the device trees inside the fitImage", dd))
    else:
        out.append(result("device-tree", "unknown", "dumpimage or dtc missing, or the fitImage holds no device tree"))
    return out


def check_modules(old, new):
    ko, kn = kernel_release(old), kernel_release(new)
    if not kn:
        return result("modules", "unknown", "no module tree in the new root")
    a = tree_hashes(old, f"lib/modules/{ko[0]}", r"\.ko(\.[a-z]+)?$") or {}
    b = tree_hashes(new, f"lib/modules/{kn[0]}", r"\.ko(\.[a-z]+)?$") or {}
    na = {os.path.basename(k).split(".ko")[0] for k in a}
    nb = {os.path.basename(k).split(".ko")[0] for k in b}
    det = [f"{len(na)} -> {len(nb)} modules", f"added: {sorted(nb - na)[:40]}", f"removed: {sorted(na - nb)[:40]}"]
    if na == nb and ko == kn and a == b:
        return result("modules", "same", "the same module files", det)
    # full mode copies the running kernel's whole module tree with it, so a new set travels with its kernel
    return result("modules", "compatible", "full mode copies /lib/modules/<release> of the running kernel as a set", det)


def check_firmware(old, new):
    a, b = tree_hashes(old, "lib/firmware"), tree_hashes(new, "lib/firmware")
    if b is None:
        return result("firmware", "unknown", "no /lib/firmware in the new root")
    added, removed, changed = diff_maps(a or {}, b)
    det = [f"added {added[:30]}", f"removed {removed[:30]}", f"changed {changed[:30]}"]
    if not (added or removed or changed):
        return result("firmware", "same", "the same firmware files", det)
    return result("firmware", "device",
                  "full mode copies the running /lib/firmware; with omarkable's own kernel (old driver source) the "
                  "changed blobs need a device start (Wi-Fi, Bluetooth, the marker)", det)


def engine_symbols_required(repo):
    """The engine and Qt symbols the bridge resolves, read from bridge/src/engine.c (one source of truth)."""
    src = os.path.join(repo, "bridge", "src", "engine.c")
    with open(src) as f:
        text = f.read()
    syms = dict(re.findall(r'#define (SYM_[A-Z0-9_]+) "([^"]+)"', text))
    return syms


def dynsyms(path):
    out = run(["nm", "-D", "--defined-only", path])
    if out is None:
        return None
    # Qt's symbols carry a version (name@@Qt_6); the engine's do not. Compare the names.
    return {l.split()[-1].split("@")[0] for l in out.splitlines() if l.strip()}


def needed(path):
    out = run(["readelf", "-d", path])
    if out is None:
        return None
    return re.findall(r"\(NEEDED\)\s+Shared library: \[([^\]]+)\]", out)


def swap_abi(syms, req):
    if req.get("SYM_SWAP3") in syms:
        return 3
    if req.get("SYM_SWAP4") in syms:
        return 4
    return 0


def check_engine(old, new, repo):
    po, pn = resolve_in_root(old, ENGINE), resolve_in_root(new, ENGINE)
    if not pn or not os.path.isfile(pn):
        return result("display-engine", "work", f"no {ENGINE} in the new root: the bridge has nothing to load")
    req = engine_symbols_required(repo)
    so, sn = dynsyms(po) if po and os.path.isfile(po) else set(), dynsyms(pn)
    if sn is None:
        return result("display-engine", "unknown", "nm is missing; cannot read the engine's symbols")
    qcore = resolve_in_root(new, "usr/lib/libQt6Core.so.6")
    qgui = resolve_in_root(new, "usr/lib/libQt6Gui.so.6")
    qt_syms = set()
    for q in (qcore, qgui):
        if q and os.path.isfile(q):
            qt_syms |= dynsyms(q) or set()
    det = [f"sha256 {sha(po)[:16] if po and os.path.isfile(po) else '-'}... -> {sha(pn)[:16]}...",
           f"Qt {os.path.basename(resolve_in_root(old, 'usr/lib/libQt6Core.so.6') or '?')} -> {os.path.basename(qcore or '?')}"]
    engine_keys = {"SYM_INSTANCE", "SYM_SWAP3", "SYM_SWAP4", "SYM_GHOST", "SYM_SYNC", "SYM_TEMP"}
    qt_keys = {"SYM_QIMAGE_C1", "SYM_QIMAGE_C2", "SYM_QCOREAPP_C1", "SYM_PROCESS_EVENTS"}
    missing = []
    for k, s in sorted(req.items()):
        pool = sn if k in engine_keys else qt_syms
        if k in ("SYM_SWAP3", "SYM_SWAP4"):
            continue
        if s not in pool:
            missing.append(f"{k} {s}")
    abi_o, abi_n = swap_abi(so or set(), req), swap_abi(sn, req)
    det.append(f"swapBuffers ABI: {abi_o} -> {abi_n} (3 = QRect, EPScreenMode, flags; 4 = with EPContentType)")
    ep = lambda s: {x for x in s if "EPFramebuffer" in x}
    det.append(f"EPFramebuffer symbols added: {sorted(ep(sn) - ep(so or set()))[:20]}")
    det.append(f"EPFramebuffer symbols removed: {sorted(ep(so or set()) - ep(sn))[:20]}")
    no, nn = needed(po) if po and os.path.isfile(po) else [], needed(pn)
    det.append(f"NEEDED added {sorted(set(nn or []) - set(no or []))}, removed {sorted(set(no or []) - set(nn or []))}")
    required_missing = [m for m in missing if m.split()[0] in ("SYM_INSTANCE", "SYM_QIMAGE_C1", "SYM_QCOREAPP_C1")]
    if abi_n == 0 or required_missing:
        det += [f"missing: {m}" for m in missing]
        return result("display-engine", "work", "a symbol the bridge needs is gone (or no known swapBuffers overload)", det)
    det += [f"optional missing: {m}" for m in missing]
    if po and os.path.isfile(po) and sha(po) == sha(pn):
        return result("display-engine", "same", "the same engine library", det)
    # Symbols match; the enum values (EPScreenMode, UpdateFlag) and the buffer the engine creates are not in
    # the symbol table: the bridge checks the buffer at run time, the refresh modes need a look at the panel.
    return result("display-engine", "device" if abi_n != abi_o else "compatible",
                  f"every symbol the bridge resolves is there, swapBuffers ABI {abi_n} (the bridge detects it at run "
                  "time); the refresh-mode enum values need one look at the panel", det)


def unit_text(d, name):
    for base in UNIT_DIRS:
        t = read_text(d, f"{base}/{name}")
        if t is not None:
            return f"{base}/{name}", t
    return None, None


def text_diff(a, b, label):
    import difflib
    return list(difflib.unified_diff((a or "").splitlines(), (b or "").splitlines(), f"old/{label}", f"new/{label}",
                                     lineterm="", n=1))


def check_units(old, new):
    det = []
    verdict = "same"
    for u in UNITS:
        po, to = unit_text(old, u)
        pn, tn = unit_text(new, u)
        if to is None and tn is None:
            continue
        if tn is None:
            det.append(f"{u}: gone in the new release")
            verdict = "work"
            continue
        if to != tn:
            det.append(f"{u}: changed")
            det += text_diff(to, tn, pn)[:40]
            verdict = max(verdict, "device", key=VERDICT_ORDER.index)
        # drop-ins
        for base in UNIT_DIRS:
            a = tree_hashes(old, f"{base}/{u}.d") or {}
            b = tree_hashes(new, f"{base}/{u}.d") or {}
            ad, rm, ch = diff_maps(a, b)
            if ad or rm or ch:
                det.append(f"{base}/{u}.d: added {ad} removed {rm} changed {ch}")
                verdict = max(verdict, "device", key=VERDICT_ORDER.index)
    return result("stock-units", verdict, "the units light mode and full mode start, stop, mask or read", det)


def check_flow(old, new):
    det = []
    verdict = "same"
    for f in FLOW_FILES:
        a, b = read_text(old, f), read_text(new, f)
        if a is None and b is None:
            continue
        if b is None:
            det.append(f"{f}: gone")
            verdict = "work"
        elif a != b:
            det.append(f"{f}: changed")
            det += text_diff(a, b, f)[:60]
            verdict = max(verdict, "work", key=VERDICT_ORDER.index)
    for s in SWU_SCRIPTS:
        pa, pb = os.path.join(old, "swu", s), os.path.join(new, "swu", s)
        if not os.path.isfile(pb):
            det.append(f"swu/{s}: gone")
            verdict = "work"
            continue
        a = open(pa, errors="replace").read() if os.path.isfile(pa) else None
        b = open(pb, errors="replace").read()
        if a != b:
            det.append(f"swu/{s}: changed")
            det += text_diff(a, b, s)[:60]
            verdict = max(verdict, "work", key=VERDICT_ORDER.index)
    sd = os.path.join(new, "swu", "sw-description")
    if os.path.isfile(sd):
        t = open(sd, errors="replace").read()
        devs = sorted(set(re.findall(r'device\s*=\s*"([^"]+)"', t)))
        det.append(f"sw-description targets: {devs}")
        if not {"/dev/disk/by-partlabel/root_a", "/dev/disk/by-partlabel/root_b"} <= set(devs):
            verdict = "work"
            det.append("the update no longer names root_a and root_b: the A/B layout changed")
    lp_old = set(re.findall(r"lpgpr/([a-z_]+)", "\n".join(filter(None, [read_text(old, f) for f in FLOW_FILES]))))
    lp_new = set(re.findall(r"lpgpr/([a-z_]+)", "\n".join(filter(None, [read_text(new, f) for f in FLOW_FILES]))))
    det.append(f"lpgpr attributes named by the flow files: {sorted(lp_old)} -> {sorted(lp_new)}")
    return result("update-flow", verdict,
                  "the A/B update flow (slot selection, counters, update scripts) full mode's switch and the "
                  "auto-update handling rely on", det)


def strings_of(path, pattern):
    if not path or not os.path.isfile(path):
        return []
    with open(path, "rb") as f:
        data = f.read()
    return sorted({m.decode(errors="replace") for m in re.findall(pattern, data)})


def check_bootloader(old, new):
    io, inew = os.path.join(old, "swu", "imx-boot"), os.path.join(new, "swu", "imx-boot")
    if not os.path.isfile(inew):
        return result("bootloader", "unknown", "no imx-boot in the new SWU")
    uo = strings_of(io, rb"U-Boot (?:SPL )?20\d\d\.\d\d[^\x00\n]{0,40}")
    un = strings_of(inew, rb"U-Boot (?:SPL )?20\d\d\.\d\d[^\x00\n]{0,40}")
    oo = strings_of(io, rb"OP-TEE version: [^\x00\n]{0,60}") + strings_of(io, rb"optee_os[^\x00\n]{0,60}")
    on = strings_of(inew, rb"OP-TEE version: [^\x00\n]{0,60}") + strings_of(inew, rb"optee_os[^\x00\n]{0,60}")
    det = [f"U-Boot {uo} -> {un}", f"OP-TEE {oo[:3]} -> {on[:3]}",
           f"imx-boot sha256 {sha(io)[:16] if os.path.isfile(io) else '-'}... -> {sha(inew)[:16]}...",
           "full mode writes only the root half of the inactive slot and keeps that slot's own bootloader copy, "
           "which after a reMarkable update is the PREVIOUS release's"]
    if os.path.isfile(io) and sha(io) == sha(inew):
        return result("bootloader", "same", "the same imx-boot", det)
    return result("bootloader", "device",
                  "a new imx-boot: whether the previous release's U-Boot (in the slot full mode writes) starts the new "
                  "kernel, and whether its OP-TEE unlocks the home key, needs a device start", det)


def check_keystore(old, new):
    det = []
    verdict = "same"
    for f in KEYSTORE:
        a, b = resolve_in_root(old, f), resolve_in_root(new, f)
        ea, eb = a and os.path.isfile(a), b and os.path.isfile(b)
        if not ea and not eb:
            continue
        if not eb:
            det.append(f"{f}: gone")
            verdict = "work"
        elif not ea or sha(a) != sha(b):
            det.append(f"{f}: changed")
            verdict = max(verdict, "device", key=VERDICT_ORDER.index)
    tee_a, tee_b = tree_hashes(old, "lib/firmware", r"^tee") or {}, tree_hashes(new, "lib/firmware", r"^tee") or {}
    ad, rm, ch = diff_maps(tee_a, tee_b)
    if ad or rm or ch:
        det.append(f"OP-TEE images in /lib/firmware: added {ad} removed {rm} changed {ch}")
        verdict = max(verdict, "device", key=VERDICT_ORDER.index)
    ta_a, ta_b = tree_hashes(old, "lib/optee_armtz") or {}, tree_hashes(new, "lib/optee_armtz") or {}
    ad, rm, ch = diff_maps(ta_a, ta_b)
    if ad or rm or ch:
        det.append(f"OP-TEE TAs: added {ad} removed {rm} changed {ch}")
        verdict = max(verdict, "device", key=VERDICT_ORDER.index)
    return result("keystore", verdict, "homekey and OP-TEE (full mode's storage unlocks the reMarkable's home)", det)


def check_tools(old, new):
    miss = []
    for t in INSTALLER_TOOLS:
        if not any(resolve_in_root(new, f"{d}/{t}") and os.path.lexists(os.path.join(new, "root", d, t))
                   for d in TOOL_DIRS):
            had = any(os.path.lexists(os.path.join(old, "root", d, t)) for d in TOOL_DIRS)
            if had:
                miss.append(t)
    if miss:
        return result("installer-tools", "work", f"tools the installer runs are gone: {miss}")
    return result("installer-tools", "same", "every stock tool the installer runs is there (by path)")


def ext4_features(d):
    img = os.path.join(d, "rootfs.ext4.verity")
    if not os.path.isfile(img):
        return None
    out = run(["dumpe2fs", "-h", img], stdin=subprocess.DEVNULL)
    if out is None:
        return None
    m = re.search(r"Filesystem features:\s*(.+)", out)
    return m.group(1).split() if m else None


def check_ext4(old, new, repo):
    fn = ext4_features(new)
    if fn is None:
        return result("rootfs-ext4", "unknown", "no rootfs.ext4.verity or no dumpe2fs")
    want = None
    inst = os.path.join(repo, "full", "install-full.sh")
    if os.path.isfile(inst):
        m = re.search(r'^OMK_EXT4_FEATURE_LINE="([^"]+)"', open(inst).read(), re.M)
        want = m.group(1).split() if m else None
    det = [f"new: {' '.join(fn)}", f"install-full.sh builds: {' '.join(want or [])}"]
    if want and sorted(fn) == sorted(want):
        return result("rootfs-ext4", "same", "the slot image's ext4 feature set is the stock root's", det)
    return result("rootfs-ext4", "work", "the stock root's ext4 features changed; the slot image must follow "
                  "(OMK_EXT4_FEATURE_LINE) so the slot's U-Boot reads it", det)


def check_misc(old, new):
    det = []
    verdict = "same"
    wo = tree_hashes(old, "usr/share/remarkable", r"\.eink$") or {}
    wn = tree_hashes(new, "usr/share/remarkable", r"\.eink$") or {}
    ad, rm, ch = diff_maps(wo, wn)
    det.append(f"waveforms {len(wo)} -> {len(wn)} (added {len(ad)}, removed {len(rm)}, changed {len(ch)})")
    if not wn:
        verdict = "work"
    x = resolve_in_root(new, "usr/bin/xochitl")
    keys = strings_of(x, rb"AutoUpdate") if x else []
    det.append(f"xochitl still knows [General] AutoUpdate: {bool(keys)}")
    if not keys:
        verdict = "work"
    srk_o, srk_n = resolve_in_root(old, "boot/SRK_1_2_3_4_fuse.bin"), resolve_in_root(new, "boot/SRK_1_2_3_4_fuse.bin")
    if srk_n and os.path.isfile(srk_n) and srk_o and os.path.isfile(srk_o):
        det.append(f"SRK fuse table same: {sha(srk_o) == sha(srk_n)}")
        if sha(srk_o) != sha(srk_n):
            verdict = "work"
    return result("stock-data", verdict, "waveforms, xochitl's AutoUpdate setting, the SRK table", det)


def bases_row(new):
    o = os_release(new)
    kn = kernel_release(new)
    fit = resolve_in_root(new, "boot/fitImage")
    qsg = resolve_in_root(new, ENGINE)
    h = lambda p: sha(p) if p and os.path.isfile(p) else "?"   # a broken extraction shows as ?, not a traceback
    return f"{o.get('IMG_VERSION')} {kn[0] if kn else '?'} {h(fit)} {h(qsg)}"


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--old", required=True)
    ap.add_argument("--new", required=True)
    ap.add_argument("--repo", default=os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..")))
    ap.add_argument("--json")
    ap.add_argument("--bases-row", action="store_true", help="print the full/stock-bases.txt row of --new")
    a = ap.parse_args(argv)
    for d in (a.old, a.new):
        if not os.path.isdir(os.path.join(d, "root")):
            print(f"stock-compat: {d}/root is not an extracted release", file=sys.stderr)
            return 2
    if not os.path.isfile(os.path.join(a.repo, "bridge", "src", "engine.c")):
        print(f"stock-compat: {a.repo} is not an omarkable checkout", file=sys.stderr)
        return 2
    tmp = tempfile.mkdtemp(prefix="omk-compat-")
    os.makedirs(os.path.join(tmp, "o"))
    os.makedirs(os.path.join(tmp, "n"))
    try:
        checks = [check_os(a.old, a.new)]
        checks += check_kernel(a.old, a.new, tmp)
        checks += [check_modules(a.old, a.new), check_firmware(a.old, a.new), check_engine(a.old, a.new, a.repo),
                   check_units(a.old, a.new), check_flow(a.old, a.new), check_bootloader(a.old, a.new),
                   check_keystore(a.old, a.new), check_tools(a.old, a.new), check_ext4(a.old, a.new, a.repo),
                   check_misc(a.old, a.new)]
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    vo, vn = os_release(a.old).get("IMG_VERSION"), os_release(a.new).get("IMG_VERSION")
    print(f"stock-compat: {vo} -> {vn}")
    for c in checks:
        print(f"[{c['verdict']:10}] {c['name']}: {c['summary']}")
        for line in c["detail"]:
            print(f"    {line}")
    gaps = [c for c in checks if c["verdict"] not in ("same", "compatible")]
    if a.bases_row:
        print(f"stock-bases row: {bases_row(a.new)}")
    if a.json:
        with open(a.json, "w") as f:
            json.dump({"old": vo, "new": vn, "checks": checks}, f, indent=2)
    if gaps:
        print(f"COMPAT_RESULT=GAPS {len(gaps)}: " + ", ".join(f"{c['name']}={c['verdict']}" for c in gaps))
        return 1
    print("COMPAT_RESULT=PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())

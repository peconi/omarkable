#!/usr/bin/env python3
"""Check omarkable's package manifests against the real aarch64 repositories, and size them.

Downloads the Arch Linux ARM aarch64 sync databases (core, extra, alarm) and Omarchy's aarch64 database,
then fails (exit 1) when a name in default.txt or optional.txt is not an aarch64 package in [core]/[extra]/[alarm],
when a name in omarchy-repo.txt is missing from [omarchy], or when an AUR package in aur.txt lacks aarch64 (or 'any')
in its PKGBUILD arch=(). With --sizes it prints the installed size of each manifest's dependency closure on top of
the assumed session base (base + sway).

Usage: python3 packages/verify-aarch64.py [--sizes] [--no-aur] [--cache DIR]
Needs: python3 (3.8+), network; zstd on PATH for the [omarchy] database. Stdlib only.
"""
import io
import json
import os
import re
import subprocess
import sys
import tarfile
import time
import urllib.parse
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
ALARM = "http://mirror.archlinuxarm.org/aarch64/{repo}/{repo}.db"
OMARCHY = "https://pkgs.omarchy.org/stable/aarch64/omarchy.db"
AUR_INFO = "https://aur.archlinux.org/rpc/v5/info?"
AUR_PKGBUILD = [
    "https://aur.archlinux.org/cgit/aur.git/plain/PKGBUILD?h={}",
    "https://raw.githubusercontent.com/archlinux/aur/{}/PKGBUILD",
]
SESSION_BASE = ["base", "sway"]
ALARM_REPOS = ["core", "extra", "alarm"]


def fetch(url, tries=3):
    last = None
    for i in range(tries):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "omarkable-verify/1"})
            return urllib.request.urlopen(req, timeout=120).read()
        except Exception as e:  # noqa: BLE001 - report the last error
            last = e
            time.sleep(2 * (i + 1))
    raise RuntimeError(f"download failed: {url}: {last}")


def open_db(raw):
    if raw[:4] == b"\x28\xb5\x2f\xfd":  # zstd magic
        raw = subprocess.run(["zstd", "-dc"], input=raw, capture_output=True, check=True).stdout
        return tarfile.open(fileobj=io.BytesIO(raw), mode="r:")
    return tarfile.open(fileobj=io.BytesIO(raw), mode="r:*")


def parse_entries(text):
    out, key = {}, None
    for line in text.splitlines():
        if line.startswith("%") and line.endswith("%"):
            key = line.strip("%")
            out[key] = []
        elif line and key:
            out[key].append(line)
    return out


def load_db(repo, raw, index, provides):
    t = open_db(raw)
    groups = {}
    for m in t.getmembers():
        if m.name.endswith("/desc") or m.name.endswith("/depends"):
            groups.setdefault(m.name.rsplit("/", 1)[0], []).append(m)
    for _, members in groups.items():
        d = {}
        for m in members:
            f = t.extractfile(m)
            if f is not None:
                d.update(parse_entries(f.read().decode("utf-8", "replace")))
        name = d["NAME"][0]
        rec = {
            "repo": repo,
            "version": d.get("VERSION", [""])[0],
            "arch": d.get("ARCH", [""])[0],
            "isize": int(d.get("ISIZE", ["0"])[0]),
            "depends": d.get("DEPENDS", []),
        }
        index.setdefault(repo, {})[name] = rec
        for pv in d.get("PROVIDES", []):
            provides.setdefault(re.split(r"[<>=]", pv, 1)[0], []).append((repo, name))


def read_names(path, columns=1):
    rows = []
    for line in open(path, encoding="utf-8"):
        line = line.split("#", 1)[0].strip()
        if line:
            parts = line.split()
            rows.append(parts[:columns] if columns > 1 else parts[0])
    return rows


def resolver(index, provides):
    order = ALARM_REPOS + ["omarchy"]

    def resolve(name):
        for repo in order:
            if name in index.get(repo, {}):
                return repo, name
        cands = sorted(provides.get(name, []), key=lambda rn: order.index(rn[0]))
        return cands[0] if cands else None

    def closure(names):
        seen, missing, stack = set(), set(), list(names)
        while stack:
            n = stack.pop()
            k = resolve(n)
            if k is None:
                missing.add(n)
                continue
            if k in seen:
                continue
            seen.add(k)
            stack.extend(re.split(r"[<>=]", dep, 1)[0].strip() for dep in index[k[0]][k[1]]["depends"])
        return seen, missing

    def size(keys):
        return sum(index[r][n]["isize"] for r, n in keys)

    return resolve, closure, size


def check_aur(names):
    errors = []
    q = "&".join("arg[]=" + urllib.parse.quote(n) for n in names)
    info = json.loads(fetch(AUR_INFO + q))
    found = {r["Name"]: r for r in info.get("results", [])}
    for n in names:
        r = found.get(n)
        if not r:
            errors.append(f"aur.txt: {n}: not in the AUR")
            continue
        pkgbuild = ""
        for pattern in AUR_PKGBUILD:
            try:
                pkgbuild = fetch(pattern.format(urllib.parse.quote(r["PackageBase"]))).decode("utf-8", "replace")
                break
            except RuntimeError:
                continue
        m = re.search(r"^arch=\(([^)]*)\)", pkgbuild, re.M)
        arches = re.findall(r"[\w-]+", m.group(1)) if m else []
        status = "ok" if ("aarch64" in arches or "any" in arches) else "NO aarch64"
        print(f"  aur {n:18} {r['Version']:24} arch=({' '.join(arches)}) {status}")
        if status != "ok":
            errors.append(f"aur.txt: {n}: arch=({' '.join(arches)}) has no aarch64 or any")
    return errors


def main():
    args = sys.argv[1:]
    cache = None
    if "--cache" in args:
        cache = args[args.index("--cache") + 1]
        os.makedirs(cache, exist_ok=True)
    index, provides = {}, {}
    for repo in ALARM_REPOS + ["omarchy"]:
        url = OMARCHY if repo == "omarchy" else ALARM.format(repo=repo)
        path = os.path.join(cache, repo + ".db") if cache else None
        if path and os.path.exists(path) and time.time() - os.path.getmtime(path) < 86400:
            raw = open(path, "rb").read()
        else:
            raw = fetch(url)
            if path:
                open(path, "wb").write(raw)
        load_db(repo, raw, index, provides)
        print(f"loaded [{repo}]: {len(index[repo])} packages")

    errors = []
    for fname in ("default.txt", "optional.txt"):
        for n in read_names(os.path.join(HERE, fname)):
            hit = next((r for r in ALARM_REPOS if n in index[r]), None)
            if hit is None:
                errors.append(f"{fname}: {n}: not in Arch Linux ARM aarch64 core/extra/alarm")
            elif index[hit][n]["arch"] not in ("aarch64", "any"):
                errors.append(f"{fname}: {n}: arch {index[hit][n]['arch']}")
    for n in read_names(os.path.join(HERE, "omarchy-repo.txt")):
        if n not in index["omarchy"]:
            errors.append(f"omarchy-repo.txt: {n}: not in [omarchy] aarch64")
    if "--no-aur" not in args:
        aur = [row[0] for row in read_names(os.path.join(HERE, "aur.txt"), columns=2)]
        errors += check_aur(aur)

    if "--sizes" in args:
        resolve, closure, size = resolver(index, provides)
        base, _ = closure(SESSION_BASE)
        print(f"session base {'+'.join(SESSION_BASE)}: {len(base)} packages, {size(base) / 1e6:.0f} MB installed")
        default = read_names(os.path.join(HERE, "default.txt"))
        for label, names in (("default.txt", default),
                             ("optional.txt", read_names(os.path.join(HERE, "optional.txt"))),
                             ("omarchy-repo.txt", read_names(os.path.join(HERE, "omarchy-repo.txt")))):
            extra = default if label != "default.txt" else []
            before, _ = closure(SESSION_BASE + extra)
            after, missing = closure(SESSION_BASE + extra + names)
            note = f" (on top of default.txt)" if extra else ""
            print(f"{label}{note}: +{len(after - before)} packages, +{size(after - before) / 1e6:.0f} MB installed")
            for n in names:
                one, _ = closure(SESSION_BASE + extra + [n])
                k = resolve(n)
                own = index[k[0]][k[1]]["isize"] / 1e6 if k else 0.0
                print(f"  {n:30} own {own:7.1f} MB   with new deps +{size(one - before) / 1e6:7.1f} MB")
            if missing:
                print(f"  unresolved dependencies: {sorted(missing)}")

    for e in errors:
        print("FAIL " + e)
    print("verify-aarch64: " + ("OK" if not errors else f"{len(errors)} problem(s)"))
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())

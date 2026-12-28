#!/usr/bin/env python3
"""tools/image/owners.py: every file of a base image against its package's owner record (docs/images.md).

    tools/image/owners.py TREE|ARCHIVE [--allow PATH_REGEX ...]

Reads each installed package's mtree record (var/lib/pacman/local/*/mtree) and compares the uid and
gid it gives with the owner the image stores for that path (an unpacked tree, or the base image's
tar.gz read as a stream). Also checks that /home/omk and everything in it belongs to omk.
Exit 0 and "OWNERS OK" when every packaged path has its package's owner and the home is omk's;
exit 1 with one line per difference otherwise; exit 2 on a usage error.
The first image stored every file as root; this check fails on such an image.
"""
import gzip
import io
import os
import re
import sys
import tarfile

# Paths whose group a package's install scriptlet or systemd-tmpfiles sets after pacman unpacked them,
# so the image rightly differs from the mtree record (the tablet's `pacman -Qkk` reports the same two).
SCRIPTLET_OWNERS = [
    (r"^/usr/lib/utempter/utempter$", "libutempter's install script gives it the utmp group"),
    (r"^/var/log/journal$", "systemd's tmpfiles give the journal folder the systemd-journal group"),
]

def mtree_entries(data):
    """(path, uid, gid) for each entry of one mtree record (bytes, gzip-compressed)."""
    try:
        text = gzip.decompress(data).decode("utf-8", "replace")
    except OSError:
        return
    defaults = {}
    for raw in text.splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split()
        if parts[0] == "/set":
            for kv in parts[1:]:
                if "=" in kv:
                    k, v = kv.split("=", 1)
                    defaults[k] = v
            continue
        if parts[0] == "/unset":
            for k in parts[1:]:
                defaults.pop(k, None)
            continue
        path = re.sub(r"\\([0-7]{3})", lambda m: chr(int(m.group(1), 8)), parts[0])
        if not path.startswith("./") or path.startswith("./."):
            continue
        attrs = dict(defaults)
        for kv in parts[1:]:
            if "=" in kv:
                k, v = kv.split("=", 1)
                attrs[k] = v
        if "uid" in attrs and "gid" in attrs:
            yield path[1:], int(attrs["uid"]), int(attrs["gid"])


def from_archive(path):
    owners, mtrees, passwd = {}, [], b""
    with tarfile.open(path, "r|gz") as tf:
        for m in tf:
            n = m.name[2:] if m.name.startswith("./") else m.name
            name = "/" + n.rstrip("/") if n not in (".", "") else "/"
            owners[name] = (m.uid, m.gid, m.isdir())
            if m.isfile() and re.match(r"^/var/lib/pacman/local/[^/]+/mtree$", name):
                mtrees.append(tf.extractfile(m).read())
            elif m.isfile() and name == "/etc/passwd":
                passwd = tf.extractfile(m).read()
    return owners, mtrees, passwd


def from_tree(root):
    owners, mtrees = {}, []
    for dirpath, dirnames, filenames in os.walk(root):
        for n in dirnames + filenames:
            p = os.path.join(dirpath, n)
            st = os.lstat(p)
            owners["/" + os.path.relpath(p, root)] = (st.st_uid, st.st_gid, os.path.isdir(p) and not os.path.islink(p))
    local = os.path.join(root, "var/lib/pacman/local")
    for d in sorted(os.listdir(local)) if os.path.isdir(local) else []:
        f = os.path.join(local, d, "mtree")
        if os.path.isfile(f):
            with open(f, "rb") as fh:
                mtrees.append(fh.read())
    with open(os.path.join(root, "etc/passwd"), "rb") as fh:
        passwd = fh.read()
    return owners, mtrees, passwd


def main(argv):
    if len(argv) < 2 or argv[1] in ("-h", "--help"):
        print(__doc__)
        return 0 if len(argv) >= 2 else 2
    src, allow = argv[1], [re.compile(a) for a, _why in SCRIPTLET_OWNERS]
    rest = argv[2:]
    while rest:
        if rest[0] == "--allow" and len(rest) > 1:
            allow.append(re.compile(rest[1]))
            rest = rest[2:]
        else:
            print("owners: unknown option " + rest[0], file=sys.stderr)
            return 2
    if os.path.isdir(src):
        owners, mtrees, passwd = from_tree(src)
    elif os.path.isfile(src):
        owners, mtrees, passwd = from_archive(src)
    else:
        print("owners: no such tree or archive " + src, file=sys.stderr)
        return 2
    bad, allowed, checked = [], [], 0
    for data in mtrees:
        for path, uid, gid in mtree_entries(data):
            got = owners.get(path)
            if got is None:
                continue  # left out of the image (slim lists, data apps)
            checked += 1
            if (got[0], got[1]) != (uid, gid):
                msg = "%s: %d:%d in the image, %d:%d in its package" % (path, got[0], got[1], uid, gid)
                (allowed if any(a.search(path) for a in allow) else bad).append(msg)
    omk = None
    for line in passwd.decode("utf-8", "replace").splitlines():
        f = line.split(":")
        if len(f) > 3 and f[0] == "omk":
            omk = (int(f[2]), int(f[3]))
    homes = [p for p in owners if p == "/home/omk" or p.startswith("/home/omk/")]
    if omk is None:
        bad.append("/etc/passwd has no user omk")
    elif not homes:
        bad.append("/home/omk is not in the image")
    else:
        for p in homes:
            if owners[p][0] != omk[0]:
                bad.append("%s: owner %d, omk is %d" % (p, owners[p][0], omk[0]))
    for b in sorted(set(allowed)):
        print("ALLOWED\t" + b + " (set after unpacking by its package's scripts)")
    for b in sorted(bad)[:200]:
        print("DIFF\t" + b)
    print("checked: %d packaged paths in %d package records, %d entries under /home/omk" % (checked, len(mtrees), len(homes)))
    if bad:
        print("OWNERS FAILED: %d difference(s)" % len(bad))
        return 1
    print("OWNERS OK: every packaged path has its package's owner; /home/omk is omk's")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))

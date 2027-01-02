#!/usr/bin/env python3
"""List every reMarkable Paper Pro (ferrari) release in reMarkable's public update bucket, per channel.

The source (docs/compat.md, "Where reMarkable publishes releases"): reMarkable's stock updater asks its
Omaha server (xochitl's omahaupdate module; the beta program is an account setting, enrolled through
the cloud's /settings/v1/beta), and reMarkable puts every signed ferrari update file, production and
beta, in the public bucket remarkable-software.s3.us-east-2.amazonaws.com (the files codexctl
downloads). Key shapes, one channel each:

  remarkable-production-image-V-ferrari-public.swu          production
  beta/remarkable-production-image-V-ferrari-public.swu     beta
  remarkable-<line>-image-V-ferrari-public.swu              <line>          (ct-prototype, until 3.16)
  <folder>/remarkable-production-image-V-ferrari-public.swu <folder>/production
  <folder>/remarkable-<line>-image-V-ferrari-public.swu     <folder>/<line>

A new channel therefore shows up by itself. Any other key naming ferrari is printed as UNKNOWN, so a
file of a shape the watcher cannot read is reported instead of ignored.

  rm-releases.py [--keys FILE] [--bucket URL]

Prints one line per release, sorted by channel then version:
  REL <channel> <version> <etag> <size> <key>
and UNKNOWN <key> lines. --keys reads the listing from FILE (one key per line, optionally followed
by a TAB, the ETag, a TAB and the size) instead of the bucket.
Exit 0 listed; 4 the bucket could not be reached (network, HTTP 5xx: retried 3 times first);
5 the bucket answered in a way that means the endpoint changed (HTTP 4xx, not a bucket listing, or
no ferrari production release at all); 2 usage.
"""
import argparse
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

BUCKET = "https://remarkable-software.s3.us-east-2.amazonaws.com"
SWU = re.compile(r"^(?:(?P<folder>[A-Za-z0-9._-]+)/)?remarkable-(?P<line>[a-z0-9-]+?)-image-"
                 r"(?P<v>\d+\.\d+\.\d+\.\d+)-ferrari-public\.swu$")


class NetError(Exception):
    pass


class EndpointChanged(Exception):
    pass


def channel(folder, line):
    """The channel name of a key's folder and image line (see the module doc)."""
    if not folder:
        return line
    if line == "production":
        return "beta" if folder == "beta" else folder + "/production"
    return folder + "/" + line


def vkey(v):
    return tuple(int(x) for x in v.split("."))


def parse(entries):
    """entries: (key, etag, size) tuples. Returns (releases, unknown): releases is a list of
    (channel, version, etag, size, key) sorted by channel then version; unknown the ferrari keys of
    another shape."""
    rels, unknown = [], []
    for key, etag, size in entries:
        m = SWU.match(key)
        if m:
            rels.append((channel(m.group("folder"), m.group("line")), m.group("v"), etag or "-",
                         str(size or "-"), key))
        elif "ferrari" in key.lower():
            unknown.append(key)
    rels.sort(key=lambda r: (r[0], vkey(r[1])))
    return rels, sorted(unknown)


def newest(rels):
    """{channel: (version, etag, size, key)} of the newest release per channel."""
    out = {}
    for ch, v, etag, size, key in rels:
        if ch not in out or vkey(v) > vkey(out[ch][0]):
            out[ch] = (v, etag, size, key)
    return out


def read_keys_file(path):
    out = []
    with open(path) as f:
        for line in f:
            line = line.rstrip("\n")
            if not line.strip():
                continue
            p = line.split("\t")
            out.append((p[0].strip(), p[1] if len(p) > 1 else "", p[2] if len(p) > 2 else ""))
    return out


def fetch(url, tries=3, pause=20):
    last = None
    for i in range(tries):
        try:
            with urllib.request.urlopen(url, timeout=60) as r:
                return r.read().decode("utf-8", "replace")
        except urllib.error.HTTPError as e:
            if 400 <= e.code < 500:
                raise EndpointChanged("HTTP %d %s from %s" % (e.code, e.reason, url.split("?")[0]))
            last = "HTTP %d %s" % (e.code, e.reason)
        except (urllib.error.URLError, OSError, TimeoutError) as e:
            last = str(getattr(e, "reason", e))
        if i < tries - 1:
            time.sleep(pause)
    raise NetError(last or "no answer")


def list_bucket(bucket, pause=20):
    out, tok = [], None
    for _ in range(50):
        q = {"list-type": "2", "max-keys": "1000"}
        if tok:
            q["continuation-token"] = tok
        x = fetch(bucket + "/?" + urllib.parse.urlencode(q), pause=pause)
        if "<ListBucketResult" not in x:
            raise EndpointChanged("the answer is not a bucket listing (%s)" % x[:80].replace("\n", " "))
        for c in re.findall(r"<Contents>(.*?)</Contents>", x, re.S):
            k = re.search(r"<Key>([^<]+)</Key>", c)
            e = re.search(r"<ETag>([^<]+)</ETag>", c)
            s = re.search(r"<Size>(\d+)</Size>", c)
            if k:
                out.append((k.group(1), (e.group(1) if e else "").replace("&quot;", "").strip('"'),
                            s.group(1) if s else ""))
        m = re.search(r"<NextContinuationToken>([^<]+)</NextContinuationToken>", x)
        if not m:
            break
        tok = m.group(1)
    return out


def main(argv=None):
    ap = argparse.ArgumentParser(description=(__doc__ or "").split("\n")[0])
    ap.add_argument("--keys")
    ap.add_argument("--bucket", default=BUCKET)
    a = ap.parse_args(argv)
    try:
        entries = read_keys_file(a.keys) if a.keys else list_bucket(a.bucket)
        rels, unknown = parse(entries)
        if not any(r[0] == "production" for r in rels):
            raise EndpointChanged("no Paper Pro production release in the listing (%d keys)" % len(entries))
    except NetError as e:
        print("rm-releases: reMarkable's update bucket could not be reached: %s" % e, file=sys.stderr)
        return 4
    except EndpointChanged as e:
        print("rm-releases: reMarkable's update bucket changed: %s" % e, file=sys.stderr)
        return 5
    for ch, v, etag, size, key in rels:
        print("REL %s %s %s %s %s" % (ch, v, etag, size, key))
    for k in unknown:
        print("UNKNOWN %s" % k)
    return 0


if __name__ == "__main__":
    sys.exit(main())

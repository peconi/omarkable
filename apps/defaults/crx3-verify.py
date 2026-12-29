#!/usr/bin/env python3
"""crx3-verify.py CRX EXPECTED_ID: check a Chrome Web Store CRX3 file the way Chromium's own installer does
(components/crx_file/crx_verifier.cc, VerifierFormat::CRX3_WITH_PUBLISHER_PROOF), then print its id and
the version of its manifest.json (`ID VERSION`). Exit 0 when every check passes, 1 with a reason otherwise.

Checks, in Chromium's order:
  - magic "Cr24", format version 3, a header that parses (CrxFileHeader, components/crx_file/crx3.proto)
  - SignedData.crx_id is 16 bytes, and the id it declares (hex mapped to a-p) is EXPECTED_ID
  - a developer proof: one proof's public key hashes (SHA-256, first 128 bits) to that id
  - the Web Store's publisher proof: one proof's key has the SHA-256 Chromium pins (kPublisherKeyHash)
  - EVERY proof's signature (RSA PKCS#1 v1.5 SHA-256 or ECDSA P-256 SHA-256, as openssl verifies them)
    over "CRX3 SignedData\\x00" + le32(len(signed_header_data)) + signed_header_data + archive
  - the archive is a zip whose manifest.json has a version
Nothing of the extension is pinned here: only its id and Google's public publisher key hash.
Needs python3 and the openssl command (both in omarkable's base set).
Test hook: OMK_CRX_PUBLISHER_SHA256 (hex) replaces the pinned publisher hash; brave-setup.sh passes it
only in its test mode (OMK_BRAVE_AS_CALLER=1).
"""
import hashlib
import io
import json
import os
import struct
import subprocess
import sys
import tempfile
import zipfile

# Chromium components/crx_file/crx_verifier.cc kPublisherKeyHash: SHA-256 of the Web Store's publisher key (DER SPKI)
PUBLISHER_SHA256 = "61f7f2a6bfcf74cd0bc1fe2497cc9b04254c658f79f2145392867ea8366367cf"
CONTEXT = b"CRX3 SignedData\x00"
MAX_HEADER = 1 << 18  # crx_verifier.cc kMaxHeaderSize


class Bad(Exception):
    pass


def varint(b, i):
    n = shift = 0
    while True:
        if i >= len(b):
            raise Bad("truncated varint in the header")
        c = b[i]
        i += 1
        n |= (c & 0x7F) << shift
        if not c & 0x80:
            return n, i
        shift += 7
        if shift > 63:
            raise Bad("varint too long in the header")


def fields(b):
    """(field number, bytes) for each length-delimited field; other wire types are skipped."""
    i, out = 0, []
    while i < len(b):
        key, i = varint(b, i)
        num, wt = key >> 3, key & 7
        if wt == 0:
            _, i = varint(b, i)
        elif wt in (1, 5):
            i += 8 if wt == 1 else 4
            if i > len(b):
                raise Bad("truncated fixed-size field %d in the header" % num)
        elif wt == 2:
            n, i = varint(b, i)
            if i + n > len(b):
                raise Bad("truncated field %d in the header" % num)
            out.append((num, b[i:i + n]))
            i += n
        else:
            raise Bad("unexpected wire type %d in the header" % wt)
    if i != len(b):
        raise Bad("header does not end on a field boundary")
    return out


def crx_id(b16):
    return "".join("abcdefghijklmnop"[int(c, 16)] for c in b16.hex())


def openssl_verify(key_der, sig, message, tmp):
    k = os.path.join(tmp, "key.der")
    s = os.path.join(tmp, "sig.bin")
    with open(k, "wb") as f:
        f.write(key_der)
    with open(s, "wb") as f:
        f.write(sig)
    try:
        p = subprocess.run(["openssl", "dgst", "-sha256", "-verify", k, "-keyform", "DER", "-signature", s],
                           input=message, capture_output=True, timeout=120)
    except subprocess.TimeoutExpired:
        raise Bad("openssl did not answer within 120 s")
    return p.returncode == 0 and b"Verified OK" in p.stdout


def verify(path, expected, publisher_hex):
    with open(path, "rb") as f:
        data = f.read()
    if len(data) < 12 or data[:4] != b"Cr24":
        raise Bad("not a CRX file (no Cr24 magic)")
    version, hsize = struct.unpack("<II", data[4:12])
    if version != 3:
        raise Bad("CRX format version %d, not 3" % version)
    if hsize > MAX_HEADER or 12 + hsize > len(data):
        raise Bad("header size %d out of range" % hsize)
    header, archive = data[12:12 + hsize], data[12 + hsize:]
    proofs, signed = [], None
    for num, val in fields(header):
        if num in (2, 3):  # sha256_with_rsa, sha256_with_ecdsa
            key = sig = None
            for n2, v2 in fields(val):
                if n2 == 1:
                    key = v2
                elif n2 == 2:
                    sig = v2
            if not key or not sig:
                raise Bad("a proof without a key or signature")
            proofs.append((num, key, sig))
        elif num == 10000:
            signed = val
    if signed is None:
        raise Bad("no signed header data")
    ids = [v for n, v in fields(signed) if n == 1]
    if len(ids) != 1 or len(ids[0]) != 16:
        raise Bad("signed header data has no 16-byte crx_id")
    declared = crx_id(ids[0])
    if declared != expected:
        raise Bad("the file is extension %s, not %s" % (declared, expected))
    if not any(crx_id(hashlib.sha256(k).digest()[:16]) == declared for _, k, _ in proofs):
        raise Bad("no developer proof for %s" % declared)
    if not any(hashlib.sha256(k).hexdigest() == publisher_hex for _, k, _ in proofs):
        raise Bad("no Chrome Web Store publisher proof")
    message = CONTEXT + struct.pack("<I", len(signed)) + signed + archive
    with tempfile.TemporaryDirectory(prefix="omk-crx.") as tmp:
        for num, key, sig in proofs:
            if not openssl_verify(key, sig, message, tmp):
                raise Bad("a %s signature does not verify" % ("RSA" if num == 2 else "ECDSA"))
    try:
        with zipfile.ZipFile(io.BytesIO(archive)) as z:
            manifest = json.loads(z.read("manifest.json").decode("utf-8-sig"))
        if not isinstance(manifest, dict):
            raise Bad("manifest.json is not a JSON object")
    except (zipfile.BadZipFile, KeyError, ValueError) as e:
        raise Bad("the archive has no readable manifest.json (%s)" % e)
    ver = manifest.get("version")
    if not isinstance(ver, str) or not ver or any(not p.isdigit() for p in ver.split(".")):
        raise Bad("manifest.json has no valid version")
    return declared, ver


def main(argv):
    if len(argv) != 3:
        print("usage: crx3-verify.py CRX EXPECTED_ID", file=sys.stderr)
        return 2
    pub = os.environ.get("OMK_CRX_PUBLISHER_SHA256") or PUBLISHER_SHA256
    try:
        ident, ver = verify(argv[1], argv[2], pub.lower())
    except (Bad, OSError) as e:
        print("crx3-verify: %s: %s" % (argv[1], e), file=sys.stderr)
        return 1
    print(ident, ver)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))

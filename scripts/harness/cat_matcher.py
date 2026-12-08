#!/usr/bin/env python
"""cat_matcher.py - find which CatRoot catalogs cover a set of PE files.

Reuses the project's proven approach (scripts/match_catalogs.py): compute the Authenticode
digest of each file (SHA256 + SHA1, excluding checksum / security-dir entry / cert table) and
look for those digest bytes inside every .cat blob. That is exactly how the earlier project
phase located the two catalogs needed for the cross-build drivers.

Usage:
  python cat_matcher.py --windows <win dir> --out <json> [--files rel1,rel2,...]

Relative paths are relative to <win dir> (e.g. System32\\icsvc.dll).
"""
import argparse
import hashlib
import json
import os
import struct
import sys

CATROOT_GUID = "{F750E6C3-38EE-11D1-85E5-00C04FC295EE}"


def u16(b, o):
    return struct.unpack_from("<H", b, o)[0]


def u32(b, o):
    return struct.unpack_from("<I", b, o)[0]


def pe_authenticode_hashes(data):
    """Authenticode hash: skip checksum field, security directory entry and cert table."""
    pe = u32(data, 0x3C)
    checksum_off = pe + 88
    opt = pe + 24
    dd_off = opt + (96 if u16(data, opt) == 0x10B else 112)
    sec_off = dd_off + 4 * 8
    cert_rva = u32(data, sec_off)
    end = cert_rva if cert_rva else len(data)
    ranges = [(0, checksum_off), (checksum_off + 4, sec_off), (sec_off + 8, end)]
    h256, h1 = hashlib.sha256(), hashlib.sha1()
    for a, b in ranges:
        h256.update(data[a:b])
        h1.update(data[a:b])
    return h256.digest(), h1.digest()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--windows", required=True, help="mounted Windows directory of the donor")
    ap.add_argument("--out", required=True)
    ap.add_argument("--files", default="System32/icsvc.dll,System32/vmictimeprovider.dll,System32/vmbuspipe.dll")
    ap.add_argument("--max-cats", type=int, default=5000)
    a = ap.parse_args()

    rels = [r.replace("/", "\\") for r in a.files.split(",") if r.strip()]
    result = {"windows": a.windows, "files": [], "scanned_cats": 0, "catroot": None, "errors": []}
    digests = {}
    for rel in rels:
        p = os.path.join(a.windows, rel)
        entry = {"rel": rel, "exists": os.path.exists(p), "size": 0, "sha256": None,
                 "authenticode_sha256": None, "authenticode_sha1": None, "cats": []}
        if not entry["exists"]:
            result["files"].append(entry)
            continue
        data = open(p, "rb").read()
        entry["size"] = len(data)
        entry["sha256"] = hashlib.sha256(data).hexdigest()
        try:
            h256, h1 = pe_authenticode_hashes(data)
            entry["authenticode_sha256"] = h256.hex()
            entry["authenticode_sha1"] = h1.hex()
            digests[rel] = (h256, h1)
        except Exception as e:  # not a PE / odd layout
            result["errors"].append(f"{rel}: {e}")
        result["files"].append(entry)

    cr = os.path.join(a.windows, "System32", "CatRoot", CATROOT_GUID)
    result["catroot"] = cr
    cats = []
    if os.path.isdir(cr):
        for dp, _dn, fns in os.walk(cr):
            for fn in fns:
                if fn.lower().endswith(".cat"):
                    cats.append(os.path.join(dp, fn))
    cats = cats[: a.max_cats]
    result["scanned_cats"] = len(cats)

    for cp in cats:
        try:
            blob = open(cp, "rb").read()
        except Exception:
            continue
        base = os.path.basename(cp)
        for rel, (h256, h1) in digests.items():
            if h256 in blob or h1 in blob:
                for e in result["files"]:
                    if e["rel"] == rel and base not in e["cats"]:
                        e["cats"].append(base)

    os.makedirs(os.path.dirname(os.path.abspath(a.out)) or ".", exist_ok=True)
    with open(a.out, "w", encoding="utf-8") as f:
        json.dump(result, f, indent=2)
    print(json.dumps({"ok": True, "out": a.out, "scanned_cats": result["scanned_cats"],
                      "files": [{"rel": e["rel"], "cats": e["cats"]} for e in result["files"]]}))
    return 0


if __name__ == "__main__":
    sys.exit(main())
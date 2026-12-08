"""Extract the UDF tree of an ISO to a directory (donor staging).

The Windows 10 1909 donor keeps *all* content in the UDF namespace; its
ISO9660 namespace only carries README.TXT.  So staging has to read UDF.

CLI:
  python stage_from_iso.py --iso <donor.iso> --out <dir> [--exclude PATTERN ...]
"""
import argparse
import fnmatch
import json
import os
import sys
import time

import pycdlib


def _name(entry):
    raw = entry.file_identifier()
    if isinstance(raw, bytes):
        try:
            return raw.decode("utf-16-be").rstrip("\x00")
        except UnicodeDecodeError:
            return raw.decode("latin-1").rstrip("\x00")
    return str(raw).rstrip("\x00")


def _children(iso, path):
    for child in iso.list_children(udf_path=path):
        name = _name(child)
        if name in (".", ".."):
            continue
        yield name, child


def extract(iso_path, out_dir, excludes=(), log=print):
    excluded = []
    stats = {"dirs": 0, "files": 0, "bytes": 0}
    os.makedirs(out_dir, exist_ok=True)
    t0 = time.time()
    iso = pycdlib.PyCdlib()
    iso.open(iso_path)
    try:
        stack = [("/", out_dir)]
        while stack:
            udf_dir, local_dir = stack.pop()
            for name, entry in _children(iso, udf_dir):
                rel = (udf_dir.rstrip("/") + "/" + name).lstrip("/")
                if any(fnmatch.fnmatch(rel.lower(), pat.lower()) for pat in excludes):
                    excluded.append(rel)
                    continue
                local = os.path.join(local_dir, name)
                if entry.is_dir():
                    os.makedirs(local, exist_ok=True)
                    stats["dirs"] += 1
                    stack.append((udf_dir.rstrip("/") + "/" + name, local))
                else:
                    os.makedirs(os.path.dirname(local), exist_ok=True)
                    with open(local, "wb") as out:
                        iso.get_file_from_iso_fp(out, udf_path=udf_dir.rstrip("/") + "/" + name)
                    size = os.path.getsize(local)
                    want = entry.get_data_length() if hasattr(entry, "get_data_length") else size
                    if size != want:
                        raise RuntimeError("size mismatch extracting %s: %d != %d" % (rel, size, want))
                    stats["files"] += 1
                    stats["bytes"] += size
            if stats["files"] and stats["files"] % 200 == 0:
                log("  ... %d files, %.1f MB (%.1fs)" % (stats["files"], stats["bytes"] / 1e6, time.time() - t0))
    finally:
        iso.close()
    stats["elapsed_s"] = round(time.time() - t0, 1)
    stats["excluded"] = excluded
    return stats


def main(argv=None):
    ap = argparse.ArgumentParser(description="Stage an ISO's UDF tree onto disk.")
    ap.add_argument("--iso", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--exclude", action="append", default=["sources/install.wim",
                                                           "sources/install.esd",
                                                           "sources/install*.swm"])
    ap.add_argument("--manifest", default=None)
    args = ap.parse_args(argv)

    stats = extract(args.iso, args.out, args.exclude)
    print(json.dumps(stats, indent=2, ensure_ascii=False))
    if args.manifest:
        with open(args.manifest, "w", encoding="utf-8") as fp:
            json.dump(stats, fp, indent=2, ensure_ascii=False)
    return 0


if __name__ == "__main__":
    sys.exit(main())

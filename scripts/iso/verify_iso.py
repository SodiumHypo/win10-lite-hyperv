#!/usr/bin/env python
"""Verify the produced install ISO from first principles (pycdlib read-back).

Checks, in order:
  1. El Torito boot record + boot catalog exist
  2. every boot entry matches the donor ISO: media type (no-emulation),
     load segment, sector count, boot indicator, platform/section layout
  3. the boot image bytes our catalog points at are byte-identical to the
     donor's boot image bytes
  4. sources/install.wim inside the image is byte-identical to the snapshot
     (size + sha256, read back through both UDF and ISO9660)
  5. autounattend.xml sits at the image root
  6. the key setup/boot files are present and non-empty
  7. optionally: the UDF tree matches a staged directory tree file-for-file

Exit code 0 = every check passed, 2 = at least one failed.

  python scripts/iso/verify_iso.py --iso work/out/Win10Lite-HyperV-x64.iso
"""
import argparse
import hashlib
import json
import os
import sys
import warnings

import pycdlib

warnings.filterwarnings("ignore", category=DeprecationWarning)

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from donor import probe as donor_probe, sha256_file  # noqa: E402

DEFAULT_DONOR = os.path.join("images",
                             "cn_windows_10_business_editions_version_1909_x64_dvd_0ca83907.iso")
KEY_FILES = [
    "/bootmgr",
    "/bootmgr.efi",
    "/setup.exe",
    "/boot/bcd",
    "/boot/boot.sdi",
    "/boot/etfsboot.com",
    "/efi/microsoft/boot/efisys.bin",
    "/sources/boot.wim",
    "/sources/setup.exe",
]
BLOCK = 2048


class Checker:
    def __init__(self):
        self.rows = []

    def add(self, group, name, ok, detail):
        self.rows.append({"group": group, "name": name, "ok": bool(ok), "detail": detail})
        return ok

    def report(self, stream=sys.stdout):
        group = None
        for r in self.rows:
            if r["group"] != group:
                group = r["group"]
                stream.write("\n[%s]\n" % group)
            stream.write("  %-34s %s  %s\n" % (r["name"], "PASS" if r["ok"] else "FAIL", r["detail"]))
        failed = [r for r in self.rows if not r["ok"]]
        stream.write("\n%d checks, %d passed, %d failed\n"
                     % (len(self.rows), len(self.rows) - len(failed), len(failed)))
        return not failed


class _Sink:
    def __init__(self):
        self.h = hashlib.sha256()
        self.n = 0

    def write(self, data):
        self.h.update(data)
        self.n += len(data)
        return len(data)

    def hexdigest(self):
        return self.h.hexdigest()


def read_member(iso, **kwargs):
    sink = _Sink()
    iso.get_file_from_iso_fp(sink, **kwargs)
    return sink.hexdigest(), sink.n


def read_lba_sha(path, lba, length):
    h = hashlib.sha256()
    n = 0
    with open(path, "rb") as fp:
        fp.seek(lba * BLOCK)
        left = length
        while left > 0:
            chunk = fp.read(min(1 << 20, left))
            if not chunk:
                break
            left -= len(chunk)
            n += len(chunk)
            h.update(chunk)
    return h.hexdigest(), n


def decode_fi(raw):
    """UDF names are stored either as latin-1 (8-bit) or as UCS-2BE.

    pycdlib keeps the raw on-disk bytes, so decode the same way it matches:
    an 8-bit name has no NUL bytes, a UCS-2 name always does.
    """
    if not isinstance(raw, bytes):
        return str(raw)
    latin = raw.decode("latin-1")
    if "\x00" not in latin:
        return latin
    return raw.decode("utf-16-be", "ignore").rstrip("\x00")


def udf_file_list(iso):
    """All regular files in the UDF namespace, relative posix paths."""
    out = set()
    stack = ["/"]
    while stack:
        cur = stack.pop()
        for child in iso.list_children(udf_path=cur):
            name = decode_fi(child.file_identifier())
            if name in (".", ".."):
                continue
            path = (cur.rstrip("/") + "/" + name)
            if child.is_dir():
                stack.append(path)
            else:
                out.add(path.lstrip("/"))
    return out


def main(argv=None):
    ap = argparse.ArgumentParser(description="Verify a mastered install ISO.")
    ap.add_argument("--iso", required=True)
    ap.add_argument("--donor", default=DEFAULT_DONOR)
    ap.add_argument("--snapshot", default=os.path.join("work", "iso_build", "install_snapshot.wim"),
                    help="snapshot WIM that must be byte-identical to sources/install.wim")
    ap.add_argument("--boot-wim", default=None,
                    help="if given, sources/boot.wim inside the ISO must be byte-identical to this WIM")
    ap.add_argument("--no-answer", action="store_true",
                    help="expect NO autounattend.xml at the image root (--skip-answer builds)")
    ap.add_argument("--stage", default=None, help="optional: staged tree the ISO must match")
    ap.add_argument("--expect-extra", action="append",
                    default=["boot.cat", "autounattend.xml"],
                    help="files allowed to exist in the image without being in --stage")
    ap.add_argument("--build-json", default=None, help="optional: cross-check recorded hashes")
    ap.add_argument("--json", default=None, help="write the check table as JSON here")
    args = ap.parse_args(argv)

    iso_path = os.path.abspath(args.iso)
    ck = Checker()
    if not os.path.isfile(iso_path):
        ck.add("image", "file_exists", False, "not found: %s" % iso_path)
        ck.report()
        return 2
    iso_sha, iso_size = sha256_file(iso_path)
    ck.add("image", "file_exists", True, "%s (%d bytes)" % (iso_path, iso_size))
    ck.add("image", "sha256", True, iso_sha)

    # ---- donor expectations -------------------------------------------------
    donor_path = os.path.abspath(args.donor)
    donor = donor_probe(donor_path, extract_dir=None, hash_boot_images=False)
    donor_entries = donor["eltorito"]["entries"]
    ck.add("donor", "boot_entries_measured", donor["eltorito"]["present"],
           "%d entries from %s" % (len(donor_entries), os.path.basename(donor_path)))

    iso = pycdlib.PyCdlib()
    iso.open(iso_path)
    try:
        has_joliet = iso.joliet_vd is not None
        has_udf = iso.udf_root is not None
        ck.add("image", "filesystems", has_udf,
               "ISO9660=yes Joliet=%s UDF=%s" % ("yes" if has_joliet else "no",
                                                 "yes" if has_udf else "no"))

        cat = iso.eltorito_boot_catalog
        ck.add("boot", "boot_record", cat is not None, "El Torito boot catalog present")
        entries = []
        if cat is not None:
            entries.append(("initial", cat.initial_entry))
            for sec in cat.sections:
                for e in sec.section_entries:
                    entries.append(("section", e))
        ck.add("boot", "entry_count", len(entries) == len(donor_entries),
               "image=%d donor=%d" % (len(entries), len(donor_entries)))

        for i, dent in enumerate(donor_entries):
            role = dent["role"]
            if i >= len(entries):
                ck.add("boot", "params_%s" % role, False, "entry missing in the image")
                continue
            e = entries[i][1]
            same = (e.boot_media_type == dent["boot_media_type_raw"] and
                    e.load_segment == dent["load_segment"] and
                    e.sector_count == dent["sector_count"] and
                    ("0x%02x" % e.boot_indicator) == dent["boot_indicator"])
            ck.add("boot", "params_%s" % role, same,
                   "media=%d seg=%#x cnt=%d ind=0x%02x | donor media=%d seg=%#x cnt=%d ind=%s"
                   % (e.boot_media_type, e.load_segment, e.sector_count, e.boot_indicator,
                      dent["boot_media_type_raw"], dent["load_segment"], dent["sector_count"],
                      dent["boot_indicator"]))
            want_len = dent.get("size") or e.sector_count * 512
            ours, nread = read_lba_sha(iso_path, e.load_rba, want_len)
            ck.add("boot", "image_%s" % role,
                   ours == dent.get("bytes_sha256") and nread == want_len,
                   "rba=%d %d bytes sha256=%s | donor=%s"
                   % (e.load_rba, nread, ours, dent.get("bytes_sha256")))

        # ---- install.wim ----------------------------------------------------
        snap = os.path.abspath(args.snapshot)
        if os.path.isfile(snap):
            snap_sha, snap_size = sha256_file(snap)
        else:
            snap_sha, snap_size = None, None
            ck.add("wim", "snapshot_present", False, "snapshot not found: %s" % snap)
        for kwargs, label in (({"udf_path": "/sources/install.wim"}, "UDF"),
                              ({"iso_path": "/SOURCES/INSTALL.WIM;1"}, "ISO9660")):
            try:
                h, n = read_member(iso, **kwargs)
                ok = (h == snap_sha and n == snap_size)
                ck.add("wim", "bytes_%s" % label.lower(), ok,
                       "%d bytes sha256=%s (snapshot %s bytes %s)" % (n, h, snap_size, snap_sha))
            except Exception as exc:
                ck.add("wim", "bytes_%s" % label.lower(), False, "read error: %r" % (exc,))

        # ---- boot.wim (WinPE variant) ---------------------------------------
        boot_wim = args.boot_wim
        if not boot_wim and args.build_json and os.path.isfile(args.build_json):
            try:
                with open(args.build_json, encoding="utf-8") as fp:
                    bj_bw = json.load(fp).get("inputs", {}).get("boot_wim") or {}
                boot_wim = bj_bw.get("source")
            except Exception:
                boot_wim = None
        if boot_wim:
            bw = os.path.abspath(boot_wim)
            if not os.path.isfile(bw):
                ck.add("boot_wim", "source_present", False, "not found: %s" % bw)
            else:
                bw_sha, bw_size = sha256_file(bw)
                for kwargs, label in (({"udf_path": "/sources/boot.wim"}, "UDF"),
                                      ({"iso_path": "/SOURCES/BOOT.WIM;1"}, "ISO9660")):
                    try:
                        h, n = read_member(iso, **kwargs)
                        ck.add("boot_wim", "bytes_%s" % label.lower(),
                               h == bw_sha and n == bw_size,
                               "%d bytes sha256=%s (expected %d bytes %s)"
                               % (n, h, bw_size, bw_sha))
                    except Exception as exc:
                        ck.add("boot_wim", "bytes_%s" % label.lower(), False,
                               "read error: %r" % (exc,))

        # ---- answer file ----------------------------------------------------
        if args.no_answer:
            present = []
            for kwargs, label in (({"udf_path": "/autounattend.xml"}, "UDF"),
                                  ({"iso_path": "/AUTOUNATTEND.XML;1"}, "ISO9660")):
                try:
                    read_member(iso, **kwargs)
                    present.append(label)
                except Exception:
                    pass
            ck.add("answer", "root_absent", not present,
                   "--no-answer: root answer file absent (found: %s)"
                   % (", ".join(present) if present else "none"))
        else:
            targets = [({"udf_path": "/autounattend.xml"}, "UDF")]
            targets.append(({"iso_path": "/AUTOUNATTEND.XML;1"}, "ISO9660"))
            if has_joliet:
                targets.append(({"joliet_path": "/autounattend.xml"}, "Joliet"))
            for kwargs, label in targets:
                try:
                    h, n = read_member(iso, **kwargs)
                    ck.add("answer", "root_%s" % label.lower(), n > 0,
                           "%d bytes sha256=%s" % (n, h[:16]))
                except Exception as exc:
                    ck.add("answer", "root_%s" % label.lower(), False, "read error: %r" % (exc,))

        # ---- key files ------------------------------------------------------
        for udf in KEY_FILES:
            try:
                h, n = read_member(iso, udf_path=udf)
                ck.add("files", udf, n > 0, "%d bytes" % n)
            except Exception as exc:
                ck.add("files", udf, False, "read error: %r" % (exc,))

        # ---- tree identity --------------------------------------------------
        if args.stage:
            stage = os.path.abspath(args.stage)
            want = set()
            for root, _d, fns in os.walk(stage):
                for fn in fns:
                    rel = os.path.relpath(os.path.join(root, fn), stage).replace("\\", "/")
                    want.add(rel.lower())
            want.discard("sources/install.wim")
            want.add("sources/install.wim")
            have = {p.lower() for p in udf_file_list(iso)}
            missing = sorted(want - have)
            allowed = {p.lower().lstrip("/") for p in args.expect_extra}
            extra = sorted(have - want - allowed)
            ck.add("tree", "udf_files_match_stage", not missing,
                   "%d files in image, %d expected; missing=%s" %
                   (len(have), len(want), missing[:5] if missing else "none"))
            ck.add("tree", "no_unexpected_files", not extra,
                   "unexpected=%s (allowed extras: %s)"
                   % (extra[:5] if extra else "none", ", ".join(sorted(allowed))))

        # ---- optional cross-check of BUILD.json -----------------------------
        if args.build_json and os.path.isfile(args.build_json):
            with open(args.build_json, encoding="utf-8") as fp:
                bj = json.load(fp)
            rec = bj.get("iso", {}).get("sha256")
            ck.add("manifest", "recorded_iso_sha256", rec == iso_sha,
                   "BUILD.json=%s actual=%s" % (rec, iso_sha))
            ck.add("manifest", "recorded_size", bj.get("iso", {}).get("size") == iso_size,
                   "BUILD.json=%s actual=%d" % (bj.get("iso", {}).get("size"), iso_size))
    finally:
        iso.close()

    ok = ck.report()
    if args.json:
        with open(args.json, "w", encoding="utf-8") as fp:
            json.dump({"iso": iso_path, "sha256": iso_sha, "size": iso_size,
                       "pass": ok, "checks": ck.rows}, fp, indent=2, ensure_ascii=False)
    return 0 if ok else 2


if __name__ == "__main__":
    sys.exit(main())

"""Probe an ISO9660/Joliet/UDF + El Torito image and return its boot structure.

Shared by build_iso.py (fill the El Torito entries from the donor) and
verify_iso.py (compare the produced image against the donor).

CLI:  python donor.py <donor.iso> [--extract DIR] [--json OUT.json]
"""
import argparse
import hashlib
import json
import os
import struct
import sys
import warnings

import pycdlib

warnings.filterwarnings("ignore", category=DeprecationWarning)

MEDIA_NAMES = {0: "noemul", 1: "12floppy", 2: "144floppy", 3: "288floppy", 4: "hdemul"}
SECTOR = 2048

# Files Windows setup/boot needs; build + verify both check these exist.
REQUIRED_TREE = [
    ("/bootmgr", "bootmgr"),
    ("/bootmgr.efi", "bootmgr.efi"),
    ("/setup.exe", "setup.exe"),
    ("/boot/etfsboot.com", "boot/etfsboot.com"),
    ("/boot/bcd", "boot/bcd"),
    ("/efi/microsoft/boot/efisys.bin", "efi/microsoft/boot/efisys.bin"),
    ("/sources/boot.wim", "sources/boot.wim"),
    ("/sources/setup.exe", "sources/setup.exe"),
]


def sha256_file(path, blocksize=1 << 20):
    h = hashlib.sha256()
    n = 0
    with open(path, "rb") as fp:
        while True:
            chunk = fp.read(blocksize)
            if not chunk:
                break
            n += len(chunk)
            h.update(chunk)
    return h.hexdigest(), n


def _read_lba(iso_path, lba, length, out_path=None):
    """Read `length` bytes starting at LBA (2048-byte logical sectors)."""
    h = hashlib.sha256()
    n = 0
    out = open(out_path, "wb") if out_path else None
    try:
        with open(iso_path, "rb") as fp:
            fp.seek(lba * SECTOR)
            left = length
            while left > 0:
                chunk = fp.read(min(1 << 20, left))
                if not chunk:
                    break
                left -= len(chunk)
                n += len(chunk)
                h.update(chunk)
                if out:
                    out.write(chunk)
    finally:
        if out:
            out.close()
    return h.hexdigest(), n


def _index(iso, kind):
    """Map extent LBA -> (path, size) for every regular file in one namespace."""
    idx = {}
    if kind == "joliet" and not iso.joliet_vd:
        return idx
    if kind == "udf" and iso.udf_root is None:
        return idx
    kw = {"iso_path": "/"} if kind == "iso" else {"%s_path" % kind: "/"}
    for path, _dirs, files in iso.walk(**kw):
        for name in files:
            full = (path.rstrip("/") + "/" + name) if path != "/" else "/" + name
            try:
                rec = iso.get_record(**({"iso_path": full} if kind == "iso" else {"%s_path" % kind: full}))
            except Exception:
                continue
            ino = getattr(rec, "inode", None)
            if ino is None:
                continue
            try:
                lba = ino.extent_location()
            except Exception:
                continue
            try:
                size = rec.get_data_length()
            except Exception:
                size = 0
            idx.setdefault(lba, (full, size))
    return idx


def probe(path, extract_dir=None, hash_boot_images=True):
    info = {
        "path": os.path.abspath(path),
        "size": os.path.getsize(path),
        "pycdlib": _pycdlib_version(),
        "eltorito": {"present": False, "entries": []},
    }
    iso = pycdlib.PyCdlib()
    iso.open(path)
    try:
        pvd = iso.pvd
        info["pvd"] = {
            "vol_ident": _txt(pvd.volume_identifier),
            "sys_ident": _txt(pvd.system_identifier),
            "log_block_size": pvd.log_block_size,
            "space_size": pvd.space_size,
            "version": pvd.version,
        }
        info["has_joliet"] = bool(iso.joliet_vd)
        info["has_udf"] = iso.udf_root is not None

        iso_idx = _index(iso, "iso")
        jol_idx = _index(iso, "joliet")
        udf_idx = _index(iso, "udf")

        cat = iso.eltorito_boot_catalog
        if cat is None:
            return info

        br = None
        for b in iso.brs:
            if b.boot_system_identifier.rstrip(b"\x00") == b"EL TORITO SPECIFICATION":
                br = b
                break
        info["eltorito"]["present"] = True
        info["eltorito"]["platform_id"] = _maybe(lambda: cat.validation_entry.platform_id)
        if br is not None:
            cat_lba = struct.unpack_from("<L", br.boot_system_use, 0)[0]
            info["eltorito"]["catalog_lba"] = cat_lba
            digest, nbytes = _read_lba(
                path, cat_lba, SECTOR,
                os.path.join(extract_dir, "boot.cat") if extract_dir else None)
            info["eltorito"]["catalog_sha256"] = digest
            info["eltorito"]["catalog_bytes"] = nbytes

        pairs = [("initial", None, cat.initial_entry)]
        for sec in getattr(cat, "sections", []):
            for e in getattr(sec, "section_entries", []):
                pairs.append(("section", sec, e))

        # Candidate files that an El Torito entry may be loading.  An entry is
        # only "resolved" when the bytes at its LBA hash-equal a real file.
        boot_candidates = ("etfsboot.com", "efisys.bin", "efisys_noprompt.bin",
                           "bootfix.bin", "boot.bin")

        entries = []
        for n, (role, sec, e) in enumerate(pairs):
            row = {
                "role": role,
                "section_platform_id": _maybe(lambda: sec.platform_id) if sec is not None
                else info["eltorito"]["platform_id"],
                "boot_indicator": "0x%02x" % e.boot_indicator,
                "bootable": e.boot_indicator == 0x88,
                "media_type": MEDIA_NAMES.get(e.boot_media_type, "unknown(0x%x)" % e.boot_media_type),
                "boot_media_type_raw": e.boot_media_type,
                "load_segment": e.load_segment,
                "sys_type": e.system_type,
                "system_type": e.system_type,
                "sector_count": e.sector_count,
                "load_rba": e.load_rba,
                "resolved": False,
            }
            # Try to prove which file the entry loads: bytes at RBA vs file bytes.
            for lba, (fpath, fsize) in udf_idx.items():
                if fsize <= 0:
                    continue
                if os.path.basename(str(fpath).lower().replace(";1", "")) not in boot_candidates:
                    continue
                digest, nread = _read_lba(path, e.load_rba, fsize)
                if digest == _udf_hash(iso, fpath):
                    row.update({"udf_path": fpath, "file_size": fsize,
                                "bytes_sha256": digest, "bytes_read": nread,
                                "resolved": True, "size": fsize})
                    break
            if not row["resolved"]:
                nbytes = e.sector_count * 512
                digest, nread = _read_lba(path, e.load_rba, nbytes)
                row.update({"bytes_sha256": digest, "bytes_read": nread, "size": nbytes})
            if extract_dir:
                base = os.path.basename(str(row.get("udf_path") or "").lower().replace(";1", "")) \
                    or ("bootimg%d.bin" % n)
                out_path = os.path.join(extract_dir, base)
                _read_lba(path, e.load_rba, row["size"], out_path)
                row["extracted_as"] = base
            row["boot_image_len"] = row["size"]
            entries.append(row)
        info["eltorito"]["entries"] = entries
        return info
    finally:
        iso.close()


def _decode_fi(raw):
    """UDF stores names as 8-bit (no NULs) or UCS-2BE (NUL-padded)."""
    if not isinstance(raw, bytes):
        return str(raw)
    latin = raw.decode("latin-1")
    if "\x00" not in latin:
        return latin
    return raw.decode("utf-16-be", "ignore").rstrip("\x00")


def _maybe(fn):
    try:
        return fn()
    except Exception:
        return None


class _HashSink:
    """Minimal file-like sink so pycdlib can stream a member into a hasher."""

    def __init__(self):
        self.h = hashlib.sha256()
        self.n = 0

    def write(self, data):
        self.h.update(data)
        self.n += len(data)
        return len(data)

    def hexdigest(self):
        return self.h.hexdigest()


def _udf_hash(iso, udf_path):
    sink = _HashSink()
    iso.get_file_from_iso_fp(sink, udf_path=udf_path)
    return sink.hexdigest()


def _txt(b):
    if isinstance(b, bytes):
        b = b.decode("latin-1")
    return (b or "").replace("\x00", "").strip()


def _pycdlib_version():
    try:
        import importlib.metadata as md
        return md.version("pycdlib")
    except Exception:
        return "unknown"


def main(argv=None):
    ap = argparse.ArgumentParser(description="Probe ISO boot structure (El Torito / Joliet / UDF).")
    ap.add_argument("iso")
    ap.add_argument("--extract", default=None, help="extract boot images + boot.cat here")
    ap.add_argument("--json", default=None, help="write probe JSON here")
    args = ap.parse_args(argv)

    info = probe(args.iso, extract_dir=args.extract)
    text = json.dumps(info, indent=2, ensure_ascii=False)
    print(text)
    if args.json:
        with open(args.json, "w", encoding="utf-8") as fp:
            fp.write(text + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())

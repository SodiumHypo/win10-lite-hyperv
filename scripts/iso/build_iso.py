#!/usr/bin/env python
"""Build the Hyper-V (Gen1/BIOS + Gen2/UEFI) bootable Windows Lite install ISO.

Pipeline
  1. validate the staging tree (boot files, sources/boot.wim, sizes, stability)
  2. snapshot the install WIM -> work/iso_build/install_snapshot.wim (hash, size, mtime)
  3. walk the stage tree -> ISO9660 (8.3 mangled) + Joliet (real names) + UDF 2.60 (real names)
  4. add sources/install.wim from the snapshot, autounattend.xml at root,
     optional --extra-sources / --add-root payloads
  5. El Torito entries copied from the donor ISO's *measured* parameters
     (no-emulation, load segment, sector count, BIOS + UEFI section)
  6. write the image, re-open it, prove install.wim and the boot images are
     byte-identical, then emit BUILD.json

Nothing here mounts a VHDX or touches DISM: read ISO, read files, master ISO, verify ISO.

Example
  python scripts/iso/build_iso.py ^
      --stage work/iso_build/stage ^
      --wim work/install.wim ^
      --answer work/iso_build/autounattend.xml ^
      --out work/out/Win10Lite-HyperV-x64.iso
"""
import argparse
import hashlib
import json
import os
import re
import shutil
import sys
import time
import warnings

import pycdlib

warnings.filterwarnings("ignore", category=DeprecationWarning)

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from donor import probe as donor_probe, REQUIRED_TREE, sha256_file  # noqa: E402

BLOCK = 2048
DEFAULT_DONOR = os.path.join("images",
                             "cn_windows_10_business_editions_version_1909_x64_dvd_0ca83907.iso")

# stage-relative paths that must exist and be non-empty before we master anything
STAGE_REQUIRED = [
    "bootmgr",
    "bootmgr.efi",
    "setup.exe",
    "boot/etfsboot.com",
    "boot/bcd",
    "boot/boot.sdi",
    "efi/microsoft/boot/efisys.bin",
    "sources/boot.wim",
    "sources/setup.exe",
]

BOOT_IMAGE_BY_ROLE = {
    "initial": "boot/etfsboot.com",
    "section": "efi/microsoft/boot/efisys.bin",
}


class BuildError(RuntimeError):
    pass


def log(msg):
    print(msg, flush=True)


def _sanitize(text, limit):
    text = re.sub(r"[^A-Z0-9_]", "", text.upper())
    return (text or "X")[:limit]


class IsoNameMapper:
    """Map real paths to ISO9660 names, deduplicating inside each directory.

    pycdlib (interchange level 3) allows A-Z0-9_ and up to 30 characters per
    component, which is what Windows' CDFS accepts too.  Real names always stay
    available in the UDF namespace, so mangling here only matters for readers
    that ignore UDF.
    """

    MAXLEN = 30

    def __init__(self):
        self._used = {}       # parent iso dir -> set of taken component names
        self._map = {}        # real dir path -> iso dir path

    def dirname(self, real_dir):
        real_dir = real_dir.strip("/")
        if real_dir in self._map:
            return self._map[real_dir]
        if not real_dir:
            self._map[""] = ""
            return ""
        parent_real = "/".join(real_dir.split("/")[:-1])
        parent_iso = self.dirname(parent_real)
        comp = self._unique(parent_iso, _sanitize(real_dir.split("/")[-1], self.MAXLEN))
        iso = (parent_iso + "/" + comp).strip("/")
        self._map[real_dir] = iso
        return iso

    def filename(self, real_dir, name):
        parent_iso = self.dirname(real_dir)
        stem, dot, ext = name.rpartition(".")
        if not dot:
            stem, ext = name, ""
        ext_u = _sanitize(ext, 8) if ext else ""
        if ext_u:
            comp = _sanitize(stem, max(1, self.MAXLEN - len(ext_u) - 1)) + "." + ext_u
        else:
            comp = _sanitize(stem, self.MAXLEN)
        return self._unique(parent_iso, comp)

    def _unique(self, parent_iso, comp):
        used = self._used.setdefault(parent_iso.upper(), set())
        if comp.upper() not in used:
            used.add(comp.upper())
            return comp
        stem, dot, ext = comp.partition(".")
        for n in range(1, 100):
            tail = "_%d" % n
            cand = stem[:max(1, self.MAXLEN - len(tail) - (len(ext) + 1 if ext else 0))] + tail
            if ext:
                cand += "." + ext
            if cand.upper() not in used:
                used.add(cand.upper())
                return cand
        raise BuildError("cannot make a unique ISO9660 name for %r" % comp)


def scan_stage(stage, skip=()):
    """Return (dirs, files) as sorted stage-relative posix paths."""
    dirs, files = [], []
    skip = {s.lower().strip("/") for s in skip}
    for root, dnames, fnames in os.walk(stage):
        rel_root = os.path.relpath(root, stage).replace("\\", "/")
        rel_root = "" if rel_root == "." else rel_root
        dnames.sort()
        for d in dnames:
            dirs.append((rel_root + "/" + d).strip("/"))
        for f in sorted(fnames):
            rel = (rel_root + "/" + f).strip("/")
            if rel.lower() in skip:
                continue
            files.append(rel)
    dirs.sort(key=lambda p: (p.count("/"), p.lower()))
    files.sort(key=lambda p: p.lower())
    return dirs, files


def check_stage(stage):
    problems, info = [], []
    for rel in STAGE_REQUIRED:
        path = os.path.join(stage, rel.replace("/", os.sep))
        if not os.path.isfile(path):
            problems.append("missing required file: %s" % rel)
            continue
        size = os.path.getsize(path)
        if size == 0:
            problems.append("empty required file: %s" % rel)
        info.append({"path": rel, "size": size})
    return problems, info


class JolietNameMapper:
    """Map real paths to Joliet names (max 64 characters per component).

    A handful of the donor's sources\\... paths are longer than Joliet allows
    (Windows itself ships them UDF-only).  Those components are shortened
    deterministically and deduplicated; the exact names always remain intact in
    the UDF namespace, and every boot-critical path is far below the limit.
    """

    LIMIT = 64

    def __init__(self):
        self._used = {}
        self._map = {}
        self.truncated = []

    @staticmethod
    def _clean(text):
        out = []
        for ch in text:
            if ch in '<>:"/\\|?*' or ord(ch) < 32:
                out.append("_")
            else:
                out.append(ch)
        return "".join(out) or "_"

    def _shorten(self, text, limit):
        text = self._clean(text)
        if len(text) <= limit:
            return text
        keep_ext = ""
        if "." in text:
            stem, _, ext = text.rpartition(".")
            if 0 < len(ext) <= 8:
                keep_ext = "." + ext
                text = stem
        room = limit - len(keep_ext)
        return text[:max(1, room)] + keep_ext

    def dirname(self, real_dir):
        real_dir = real_dir.strip("/")
        if real_dir in self._map:
            return self._map[real_dir]
        if not real_dir:
            self._map[""] = ""
            return ""
        parent = self.dirname("/".join(real_dir.split("/")[:-1]))
        comp = self._unique(parent, self._shorten(real_dir.split("/")[-1], self.LIMIT))
        full = (parent + "/" + comp).strip("/")
        self._map[real_dir] = full
        return full

    def filename(self, real_dir, name):
        parent = self.dirname(real_dir)
        comp = self._unique(parent, self._shorten(name, self.LIMIT))
        if comp != name:
            self.truncated.append((real_dir + "/" + name).strip("/"))
        return comp

    def _unique(self, parent, comp):
        used = self._used.setdefault(parent.lower(), set())
        if comp.lower() not in used:
            used.add(comp.lower())
            return comp
        stem, dot, ext = comp.rpartition(".")
        if not dot:
            stem, ext = comp, ""
        for n in range(1, 100):
            tail = "~%d" % n
            cand = stem[:max(1, self.LIMIT - len(tail) - (len(ext) + 1 if ext else 0))] + tail
            if ext:
                cand += "." + ext
            if cand.lower() not in used:
                used.add(cand.lower())
                return cand
        raise BuildError("cannot make a unique Joliet name for %r" % comp)


def joliet_blockers(stage, dirs, files):
    """Joliet caps every path component at 64 characters.  Report offenders."""
    bad = [p for p in dirs + files if len(p.split("/")[-1]) > 64]
    return bad


def snapshot_wim(src, dest, wait_stable=15, wait_timeout=300, attempts=4):
    """Copy the WIM to dest, proving the source did not move under us.

    The WIM is often being rewritten by another agent while we build; a torn
    copy would silently poison the ISO, so the copy is only accepted when a
    fresh hash of the source matches the hash of the bytes we wrote.
    """
    t0 = time.time()
    deadline = t0 + wait_timeout
    last = None
    while True:
        st = os.stat(src)
        sig = (st.st_size, st.st_mtime_ns)
        if sig == last:
            break
        last = sig
        if time.time() > deadline:
            raise BuildError("source WIM kept changing for %ds; refusing to snapshot %s"
                             % (wait_timeout, src))
        time.sleep(wait_stable)

    info = {"source": os.path.abspath(src), "attempts": 0, "stable": False}
    for attempt in range(1, attempts + 1):
        info["attempts"] = attempt
        h = hashlib.sha256()
        n = 0
        tmp = dest + ".partial"
        st0 = os.stat(src)
        with open(src, "rb") as fin, open(tmp, "wb") as fout:
            while True:
                chunk = fin.read(1 << 22)
                if not chunk:
                    break
                h.update(chunk)
                fout.write(chunk)
                n += len(chunk)
        copied = h.hexdigest()
        os.replace(tmp, dest)
        src_after, src_size = sha256_file(src)
        st1 = os.stat(src)
        info.update({
            "snapshot": os.path.abspath(dest),
            "size": n,
            "sha256": copied,
            "source_size": st1.st_size,
            "source_mtime": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(st1.st_mtime)),
            "source_hash_after_copy": src_after,
            "source_unchanged": src_after == copied and st0.st_size == st1.st_size
                                and st0.st_mtime_ns == st1.st_mtime_ns,
            "taken_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        })
        if info["source_unchanged"]:
            info["stable"] = True
            break
        log("WIM changed during copy (attempt %d/%d); retrying" % (attempt, attempts))
        time.sleep(3)

    with open(dest, "rb") as fp:
        magic = fp.read(8)
    if magic[:5] != b"MSWIM":
        raise BuildError("snapshot %s does not look like a WIM (magic=%r)" % (dest, magic))
    info["elapsed_s"] = round(time.time() - t0, 1)
    if not info["stable"]:
        raise BuildError("could not take a stable snapshot of %s after %d attempts"
                         % (src, attempts))
    return info


def _join(*parts):
    return "/".join(p.strip("/") for p in parts if p)


def boot_entries_from_donor(donor_path):
    """Measure the donor ISO's El Torito catalog and return the entries to replicate."""
    probe = donor_probe(donor_path, extract_dir=None, hash_boot_images=False)
    if not probe["eltorito"]["present"]:
        raise BuildError("donor ISO has no El Torito boot record: %s" % donor_path)
    entries = []
    for e in probe["eltorito"]["entries"]:
        role = e["role"]
        if e["media_type"] != "noemul":
            raise BuildError("donor boot entry %d uses media %r; only no-emulation is supported"
                             % (len(entries), e["media_type"]))
        entries.append({
            "role": role,
            "platform_id": e["section_platform_id"],
            "boot_indicator": e["boot_indicator"],
            "media_type": e["media_type"],
            "boot_media_type_raw": e["boot_media_type_raw"],
            "load_segment": e["load_segment"],
            "sector_count": e["sector_count"],
            "donor_load_rba": e["load_rba"],
            "donor_boot_image": e.get("udf_path"),
            "donor_boot_image_sha256": e.get("bytes_sha256"),
            "donor_boot_image_len": e.get("size"),
            "resolved": e.get("resolved", False),
        })
    if not entries or entries[0]["role"] != "initial":
        raise BuildError("donor El Torito catalog has no initial entry")
    return probe, entries


def add_tree(iso, stage, dirs, files, extras, joliet=True):
    """Create every directory then every file.  `extras` overrides stage files."""
    mapper = IsoNameMapper()
    jmap = JolietNameMapper() if joliet else None
    paths = {"__root__": {"iso": "/", "joliet": "/", "udf": "/"}}

    for d in dirs:
        iso_dir = "/" + mapper.dirname(d)
        joliet_dir = ("/" + jmap.dirname(d)) if joliet else None
        iso.add_directory(iso_path=iso_dir, joliet_path=joliet_dir, udf_path="/" + d)
        paths[d] = {"iso": iso_dir, "joliet": joliet_dir or ("/" + d), "udf": "/" + d}

    def parent_of(rel):
        return "/".join(rel.split("/")[:-1])

    def iso_path_for(rel):
        parent = parent_of(rel)
        parent_iso = paths[parent]["iso"] if parent in paths else "/" + mapper.dirname(parent)
        comp = mapper.filename(parent, rel.split("/")[-1])
        parts = [p for p in (parent_iso.strip("/"), comp) if p]
        return "/" + "/".join(parts) + ";1"

    def joliet_path_for(rel):
        parent = parent_of(rel)
        parent_j = paths[parent]["joliet"] if parent in paths else "/" + jmap.dirname(parent)
        comp = jmap.filename(parent, rel.split("/")[-1])
        parts = [p for p in (parent_j.strip("/"), comp) if p]
        return "/" + "/".join(parts)

    added = []
    for rel in files:
        local = extras.get(rel) or os.path.join(stage, rel.replace("/", os.sep))
        if not os.path.isfile(local):
            raise BuildError("file vanished mid-build: %s" % local)
        iso_p = iso_path_for(rel)
        joliet_p = joliet_path_for(rel) if joliet else None
        iso.add_file(local, iso_path=iso_p, joliet_path=joliet_p, udf_path="/" + rel)
        paths[rel] = {"iso": iso_p, "joliet": joliet_p, "udf": "/" + rel,
                      "local": local, "size": os.path.getsize(local)}
        added.append(rel)
    return mapper, jmap, paths, added


def build(args):
    t_start = time.time()
    stage = os.path.abspath(args.stage)
    if not os.path.isdir(stage):
        raise BuildError("stage directory not found: %s" % stage)

    problems, checked = check_stage(stage)
    if problems:
        for p in problems:
            log("STAGE PROBLEM: %s" % p)
        raise BuildError("stage validation failed (%d problem(s)); refusing to master an ISO"
                         % len(problems))
    log("stage OK: %d required files present" % len(checked))

    # ---- 2. snapshot the WIM ------------------------------------------------
    wim_src = os.path.abspath(args.wim)
    if not os.path.isfile(wim_src):
        raise BuildError("install WIM not found: %s" % wim_src)
    snap_dir = os.path.abspath(args.snapshot_dir)
    os.makedirs(snap_dir, exist_ok=True)
    snap_path = os.path.join(snap_dir, "install_snapshot.wim")
    if os.path.abspath(wim_src) == os.path.abspath(snap_path) and not args.force_snapshot:
        wim_info = {"snapshot": snap_path, "sha256": sha256_file(snap_path)[0],
                    "size": os.path.getsize(snap_path), "stable": True,
                    "note": "--wim already points at the snapshot"}
        log("WIM: reusing snapshot %s" % snap_path)
    else:
        log("WIM: snapshotting %s -> %s" % (wim_src, snap_path))
        wim_info = snapshot_wim(wim_src, snap_path,
                                wait_stable=args.wait_stable,
                                attempts=args.snapshot_attempts)
        log("WIM snapshot: %d bytes sha256=%s (stable=%s, %.1fs)"
            % (wim_info["size"], wim_info["sha256"], wim_info["stable"], wim_info["elapsed_s"]))
    snapshot_sha = wim_info["sha256"]

    # ---- 3/4. lay out the tree --------------------------------------------
    extras = dict()
    if args.answer and not args.skip_answer:
        answer = os.path.abspath(args.answer)
        if not os.path.isfile(answer):
            raise BuildError("answer file not found: %s" % answer)
        extras["autounattend.xml"] = answer
        if args.answer_as == "sources":
            extras.pop("autounattend.xml")
            extras["sources/autounattend.xml"] = answer

    # --boot-wim replaces sources\boot.wim (WinPE + DISM install variant)
    boot_wim_info = None
    stage_boot_wim = os.path.join(stage, "sources", "boot.wim")
    if args.boot_wim:
        bw = os.path.abspath(args.boot_wim)
        if not os.path.isfile(bw):
            raise BuildError("--boot-wim not found: %s" % bw)
        with open(bw, "rb") as fp:
            if fp.read(5) != b"MSWIM":
                raise BuildError("--boot-wim does not look like a WIM: %s" % bw)
        bw_sha, bw_size = sha256_file(bw)
        extras["sources/boot.wim"] = bw
        boot_wim_info = {"source": bw, "size": bw_size, "sha256": bw_sha,
                         "overridden": True,
                         "replaced_stage_file": os.path.abspath(stage_boot_wim)}
        log("boot.wim: overridden by %s (%d bytes sha256=%s)" % (bw, bw_size, bw_sha))
    elif os.path.isfile(stage_boot_wim):
        bw_sha, bw_size = sha256_file(stage_boot_wim)
        boot_wim_info = {"source": os.path.abspath(stage_boot_wim), "size": bw_size,
                         "sha256": bw_sha, "overridden": False,
                         "note": "donor boot.wim from the stage"}
    for f in args.add_root or []:
        p = os.path.abspath(f)
        if not os.path.isfile(p):
            raise BuildError("--add-root file not found: %s" % p)
        extras[os.path.basename(p)] = p
    if args.extra_sources:
        src_dir = os.path.abspath(args.extra_sources)
        if not os.path.isdir(src_dir):
            raise BuildError("--extra-sources directory not found: %s" % src_dir)
        for root, _d, fns in os.walk(src_dir):
            for fn in fns:
                full = os.path.join(root, fn)
                rel = os.path.relpath(full, src_dir).replace("\\", "/")
                extras["sources/" + rel] = full

    # install.wim always comes from the snapshot, never from the stage copy
    skip = tuple(["sources/install.wim", "sources/install.esd"] +
                 [k for k in extras if k.lower().startswith("sources/install.")])
    dirs, files = scan_stage(stage, skip=skip)
    fs_files = [f for f in files if f.lower() not in {k.lower() for k in extras}]
    for rel in sorted(extras):
        parent = "/".join(rel.split("/")[:-1])
        if parent:
            # make sure the parent dir exists in the walked set
            acc = ""
            for comp in parent.split("/"):
                acc = (acc + "/" + comp).strip("/")
                if acc not in dirs:
                    dirs.append(acc)
    dirs = sorted(set(dirs), key=lambda p: (p.count("/"), p.lower()))
    file_list = sorted(fs_files + [r for r in extras if not r.lower().startswith("sources/install.")],
                       key=str.lower)

    # Joliet caps a path component at 64 chars and the donor tree has a handful
    # longer than that (Windows ships those UDF-only).  They get deterministic
    # shortened names in the Joliet namespace; UDF and every boot-critical path
    # keep their exact names.
    joliet = args.joliet
    joliet_note = None
    if joliet:
        bad = joliet_blockers(stage, dirs, file_list)
        if bad:
            joliet_note = ("%d Joliet path component(s) exceed 64 characters and are "
                           "shortened in the Joliet namespace only (first: %s)" % (len(bad), bad[0]))
            log("NOTE: %s" % joliet_note)

    # ---- donor boot parameters --------------------------------------------
    donor = os.path.abspath(args.donor)
    donor_info, boot_entries = boot_entries_from_donor(donor)
    log("donor El Torito: %d entries (%s)"
        % (len(boot_entries), ", ".join("%s:%s seg=%#x cnt=%d" %
                                        (b["role"], b["media_type"], b["load_segment"],
                                         b["sector_count"]) for b in boot_entries)))

    # ---- master ------------------------------------------------------------
    os.makedirs(os.path.dirname(os.path.abspath(args.out)) or ".", exist_ok=True)
    out_path = os.path.abspath(args.out)
    if os.path.exists(out_path):
        os.remove(out_path)

    iso = pycdlib.PyCdlib()
    iso.new(interchange_level=3, joliet=joliet, udf=args.udf,
            vol_ident=args.label, sys_ident="",
            pub_ident_str="", preparer_ident_str="",
            app_ident_str="", vol_set_ident=" ")
    t_master = time.time()
    mapper, jmap, paths, added = add_tree(iso, stage, dirs, file_list, extras,
                                          joliet=bool(joliet))
    if jmap and jmap.truncated:
        log("joliet: %d name(s) shortened (UDF keeps the real names)" % len(jmap.truncated))

    wim_iso = "/SOURCES/INSTALL.WIM;1"
    iso.add_file(snap_path, iso_path=wim_iso,
                 joliet_path="/sources/install.wim" if joliet else None,
                 udf_path="/sources/install.wim")
    paths["sources/install.wim"] = {"iso": wim_iso, "joliet": "/sources/install.wim",
                                    "udf": "/sources/install.wim", "local": snap_path,
                                    "size": wim_info["size"]}
    added.append("sources/install.wim")
    log("tree: %d dirs, %d files, %.1f MB staged" %
        (len(dirs), len(added), sum(paths[f]["size"] for f in added if f in paths) / 1e6))

    # ---- El Torito ---------------------------------------------------------
    eltorito_written = []
    for i, b in enumerate(boot_entries):
        rel = BOOT_IMAGE_BY_ROLE.get(b["role"])
        donor_boot = (b["donor_boot_image"] or "").lstrip("/").lower()
        if donor_boot:
            rel = donor_boot
        if not rel or rel not in paths:
            raise BuildError("boot image for %s entry not found in the staged tree (%r)"
                             % (b["role"], rel))
        iso_boot = paths[rel]["iso"]
        if i == 0:
            iso.add_eltorito(bootfile_path=iso_boot, boot_load_size=b["sector_count"],
                             boot_load_seg=b["load_segment"], media_name=b["media_type"],
                             platform_id=b["platform_id"], bootable=True,
                             efi=False, bootcatfile="/BOOT.CAT;1",
                             joliet_bootcatfile="/boot.cat" if joliet else None,
                             udf_bootcatfile="/boot.cat")
        else:
            iso.add_eltorito(bootfile_path=iso_boot, boot_load_size=b["sector_count"],
                             boot_load_seg=b["load_segment"], media_name=b["media_type"],
                             platform_id=b["platform_id"], bootable=True, efi=True)
        eltorito_written.append({"role": b["role"], "boot_file": rel,
                                 "iso_path": iso_boot, "load_segment": b["load_segment"],
                                 "sector_count": b["sector_count"],
                                 "media_type": b["media_type"],
                                 "platform_id": 0xef if b["role"] != "initial" else b["platform_id"]})

    # cosmetic fidelity: the donor's validation entry says "Microsoft Corporation"
    try:
        ve = iso.eltorito_boot_catalog.validation_entry
        ve.id_string = b"Microsoft Corporation".ljust(24, b"\x00")
        ve.checksum = 0
        ve.checksum = pycdlib.eltorito.EltoritoValidationEntry._checksum(ve.record())
    except Exception as exc:
        log("WARN: could not mirror the donor validation-entry id string: %r" % (exc,))

    log("mastering -> %s" % out_path)
    state = {"last": -1}

    def progress(done, total, _opaque):
        if not total:
            return
        pct = int(done * 100 / total)
        if pct >= state["last"] + 10 or pct == 100:
            state["last"] = pct
            log("  %3d%%  %.0f / %.0f MB" % (pct, done / 1e6, total / 1e6))

    iso.write(out_path, blocksize=1 << 20, progress_cb=progress)
    iso.close()
    master_s = round(time.time() - t_master, 1)

    # ---- post-check: the two hard gates ------------------------------------
    iso_sha, iso_size = sha256_file(out_path)
    checks = verify_hard_gates(out_path, boot_entries, snapshot_sha, wim_info["size"],
                               boot_wim=boot_wim_info,
                               expect_answer=bool(args.answer and not args.skip_answer))
    failed = [c for c in checks if not c["ok"]]
    if failed:
        for c in failed:
            log("FAIL: %s | %s" % (c["name"], c["detail"]))
        if not args.keep_on_fail:
            os.remove(out_path)
            log("removed the failed image: %s" % out_path)
        raise BuildError("hard gate(s) failed: %s" % ", ".join(c["name"] for c in failed))

    # ---- BUILD.json --------------------------------------------------------
    file_sizes = {f: paths[f]["size"] for f in added if f in paths and "size" in paths[f]}
    build = {
        "product": "Win10Lite-HyperV-x64 install ISO",
        "iso": {"path": out_path, "size": iso_size, "sha256": iso_sha,
                "volume_label": args.label, "udf": args.udf,
                "joliet": joliet, "joliet_requested": args.joliet or None,
                "joliet_note": joliet_note, "interchange_level": 3,
                "filesystem": "ISO9660" + ("+Joliet" if joliet else "")
                              + ("+UDF " + args.udf if args.udf else "") + " + El Torito"},
        "created_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "elapsed_s": round(time.time() - t_start, 1),
        "master_elapsed_s": master_s,
        "toolchain": {"pycdlib": _pycdlib_version(), "python": sys.version.split()[0],
                      "platform": sys.platform,
                      "note": "pycdlib + stdlib only; no oscdimg/mkisofs/ADK"},
        "inputs": {
            "stage": stage,
            "donor_iso": {"path": donor, "size": donor_info["size"],
                          "vol_ident": donor_info["pvd"]["vol_ident"],
                          "has_joliet": donor_info["has_joliet"],
                          "has_udf": donor_info["has_udf"]},
            "install_wim": wim_info,
            "boot_wim": boot_wim_info,
            "answer_file": os.path.abspath(args.answer) if args.answer else None,
            "extra_sources": os.path.abspath(args.extra_sources) if args.extra_sources else None,
            "add_root": [os.path.abspath(p) for p in (args.add_root or [])],
        },
        "boot_entries": {"donor_measured": boot_entries, "written": eltorito_written},
        "content": {"dirs": len(dirs), "files": len(added),
                    "total_bytes": sum(file_sizes.values()),
                    "joliet_shortened": (jmap.truncated if jmap else []),
                    "install_wim_in_iso": {"udf_path": "/sources/install.wim",
                                           "sha256": snapshot_sha,
                                           "size": wim_info["size"]}},
        "checks": checks,
    }

    if args.build_json:
        bj = os.path.abspath(args.build_json)
        os.makedirs(os.path.dirname(bj) or ".", exist_ok=True)
        with open(bj, "w", encoding="utf-8") as fp:
            json.dump(build, fp, indent=2, ensure_ascii=False)
        log("BUILD.json -> %s" % bj)

    log("")
    log("ISO   : %s" % out_path)
    log("size  : %d bytes (%.1f MB)" % (iso_size, iso_size / 1e6))
    log("sha256: %s" % iso_sha)
    for c in checks:
        log("%-22s %s  %s" % (c["name"], "PASS" if c["ok"] else "FAIL", c["detail"]))
    return build


def _pycdlib_version():
    try:
        import importlib.metadata as md
        return md.version("pycdlib")
    except Exception:
        return "unknown"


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


def _read_member(iso, path_kwargs):
    sink = _Sink()
    iso.get_file_from_iso_fp(sink, **path_kwargs)
    return sink.hexdigest(), sink.n


def verify_hard_gates(iso_path, donor_entries, snapshot_sha, snapshot_size,
                      boot_wim=None, expect_answer=True):
    """Re-open the produced image and prove the non-negotiable properties."""
    checks = []
    iso = pycdlib.PyCdlib()
    iso.open(iso_path)
    has_joliet = iso.joliet_vd is not None
    try:
        checks.append({"name": "boot_record", "ok": iso.eltorito_boot_catalog is not None,
                       "detail": "El Torito boot catalog present"})
        cat = iso.eltorito_boot_catalog
        got = [("initial", cat.initial_entry)] if cat else []
        if cat:
            for sec in cat.sections:
                for e in sec.section_entries:
                    got.append(("section", e))
        ok = len(got) == len(donor_entries)
        checks.append({"name": "boot_entry_count", "ok": ok,
                       "detail": "%d entries (donor %d)" % (len(got), len(donor_entries))})

        for i, ent in enumerate(donor_entries):
            if i >= len(got):
                checks.append({"name": "boot_params_%s" % ent["role"], "ok": False,
                               "detail": "entry missing from the produced catalog"})
                continue
            e = got[i][1]
            same = (e.boot_media_type == ent["boot_media_type_raw"] and
                    e.load_segment == ent["load_segment"] and
                    e.sector_count == ent["sector_count"] and
                    ("0x%02x" % e.boot_indicator) == ent["boot_indicator"])
            checks.append({
                "name": "boot_params_%s" % ent["role"], "ok": same,
                "detail": "written media=%d seg=%#x cnt=%d ind=0x%02x | donor media=%d seg=%#x cnt=%d ind=%s"
                          % (e.boot_media_type, e.load_segment, e.sector_count, e.boot_indicator,
                             ent["boot_media_type_raw"], ent["load_segment"], ent["sector_count"],
                             ent["boot_indicator"]),
            })
            # boot image bytes in OUR image must equal the donor's boot image bytes
            blen = ent.get("donor_boot_image_len") or e.sector_count * 512
            h = hashlib.sha256()
            with open(iso_path, "rb") as fp:
                fp.seek(e.load_rba * BLOCK)
                left = blen
                while left > 0:
                    chunk = fp.read(min(1 << 20, left))
                    if not chunk:
                        break
                    left -= len(chunk)
                    h.update(chunk)
            ours = h.hexdigest()
            want = ent.get("donor_boot_image_sha256")
            checks.append({"name": "boot_image_%s" % ent["role"], "ok": bool(want) and ours == want,
                           "detail": "our rba=%d len=%d sha256=%s (donor sha256=%s)"
                                     % (e.load_rba, blen, ours, want)})

        # install.wim byte-for-byte
        h, n = _read_member(iso, {"udf_path": "/sources/install.wim"})
        checks.append({"name": "install_wim_bytes", "ok": h == snapshot_sha and n == snapshot_size,
                       "detail": "udf /sources/install.wim %d bytes sha256=%s (snapshot %d bytes %s)"
                                 % (n, h, snapshot_size, snapshot_sha)})
        h2, n2 = _read_member(iso, {"iso_path": "/SOURCES/INSTALL.WIM;1"})
        checks.append({"name": "install_wim_iso9660", "ok": h2 == snapshot_sha,
                       "detail": "iso9660 /SOURCES/INSTALL.WIM;1 %d bytes sha256=%s" % (n2, h2)})

        # sources\boot.wim must be exactly the WIM we were told to embed
        if boot_wim and boot_wim.get("sha256"):
            want_sha = boot_wim["sha256"]
            want_size = boot_wim.get("size")
            for kwargs, label in (({"udf_path": "/sources/boot.wim"}, "udf"),
                                  ({"iso_path": "/SOURCES/BOOT.WIM;1"}, "iso9660")):
                try:
                    hb, nb = _read_member(iso, kwargs)
                    okb = hb == want_sha and (want_size is None or nb == want_size)
                    checks.append({"name": "boot_wim_%s" % label, "ok": okb,
                                   "detail": "%s /sources/boot.wim %d bytes sha256=%s "
                                             "(expected %s bytes %s, overridden=%s)"
                                             % (label, nb, hb, want_size, want_sha,
                                                boot_wim.get("overridden"))})
                except Exception as exc:
                    checks.append({"name": "boot_wim_%s" % label, "ok": False,
                                   "detail": "read error: %r" % (exc,)})

        # answer file at the root of both namespaces (only when one was embedded)
        if expect_answer:
            ok_root = True
            detail = []
            targets = [{"iso_path": "/AUTOUNATTEND.XML;1"}, {"udf_path": "/autounattend.xml"}]
            if has_joliet:
                targets.append({"joliet_path": "/autounattend.xml"})
            for kw in targets:
                try:
                    hh, nn = _read_member(iso, kw)
                    detail.append("%s=%d bytes" % (list(kw.values())[0], nn))
                except Exception as exc:
                    ok_root = False
                    detail.append("%s ERROR %r" % (list(kw.values())[0], exc))
            checks.append({"name": "autounattend_root", "ok": ok_root, "detail": ", ".join(detail)})
        else:
            present = []
            for kw in ({"iso_path": "/AUTOUNATTEND.XML;1"}, {"udf_path": "/autounattend.xml"}):
                try:
                    _read_member(iso, kw)
                    present.append(list(kw.values())[0])
                except Exception:
                    pass
            checks.append({"name": "autounattend_absent", "ok": not present,
                           "detail": "--skip-answer: no answer file at the root (found: %s)"
                                     % (", ".join(present) if present else "none")})

        # key files still there
        for udf in ("/bootmgr", "/sources/boot.wim", "/sources/setup.exe",
                    "/boot/etfsboot.com", "/efi/microsoft/boot/efisys.bin"):
            try:
                _h, nn = _read_member(iso, {"udf_path": udf})
                ok, detail = nn > 0, "%s %d bytes" % (udf, nn)
            except Exception as exc:
                ok, detail = False, "%s ERROR %r" % (udf, exc)
            checks.append({"name": "key_file%s" % udf.replace("/", "_"), "ok": ok, "detail": detail})
    finally:
        iso.close()
    return checks


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--stage", required=True, help="staged donor tree (no sources/install.wim)")
    ap.add_argument("--wim", required=True, help="install.wim to snapshot and embed")
    ap.add_argument("--out", required=True, help="output .iso path")
    ap.add_argument("--answer", default=None, help="autounattend.xml to put at the ISO root")
    ap.add_argument("--skip-answer", action="store_true",
                    help="do not embed the answer file (WinPE + DISM install variant)")
    ap.add_argument("--boot-wim", default=None,
                    help="replace sources\\boot.wim with this WIM (e.g. WinPE with winpeshl.ini injected)")
    ap.add_argument("--answer-as", choices=("root", "sources"), default="root",
                    help="put the answer file at the root (default) or under sources/")
    ap.add_argument("--donor", default=DEFAULT_DONOR, help="donor ISO to copy El Torito from")
    ap.add_argument("--label", default="WIN10LITE_HV", help="volume label (<=32 chars)")
    ap.add_argument("--udf", default="2.60", choices=("2.60", "none"))
    ap.add_argument("--joliet", type=int, default=3, choices=(1, 2, 3, 0),
                    help="Joliet level (0 disables)")
    ap.add_argument("--extra-sources", default=None,
                    help="directory of extra files to drop into sources/")
    ap.add_argument("--add-root", action="append", default=[],
                    help="extra file (repeatable) to drop at the ISO root")
    ap.add_argument("--snapshot-dir", default=os.path.join("work", "iso_build"),
                    help="where install_snapshot.wim lives")
    ap.add_argument("--wait-stable", type=int, default=15,
                    help="seconds the source WIM must stay untouched before snapshotting")
    ap.add_argument("--snapshot-attempts", type=int, default=4,
                    help="how many times to retry a moving source WIM")
    ap.add_argument("--force-snapshot", action="store_true")
    ap.add_argument("--build-json", default=None)
    ap.add_argument("--keep-on-fail", action="store_true")
    ap.add_argument("--verify-only", action="store_true", help="re-run hard gates on --out")
    args = ap.parse_args(argv)

    if args.joliet == 0:
        args.joliet = None
    if args.udf == "none":
        args.udf = None

    if args.verify_only:
        return run_verify_only(args)

    try:
        build(args)
    except BuildError as exc:
        log("BUILD FAILED: %s" % exc)
        return 2
    return 0


def run_verify_only(args):
    """Re-run the hard gates against an existing image (no mastering)."""
    out_path = os.path.abspath(args.out)
    if not os.path.isfile(out_path):
        log("no image at %s" % out_path)
        return 2
    _donor_info, boot_entries = boot_entries_from_donor(os.path.abspath(args.donor))
    snap = os.path.join(os.path.abspath(args.snapshot_dir), "install_snapshot.wim")
    if not os.path.isfile(snap):
        log("no snapshot at %s" % snap)
        return 2
    snap_sha, snap_size = sha256_file(snap)

    boot_wim = None
    if args.boot_wim:
        bw = os.path.abspath(args.boot_wim)
        if not os.path.isfile(bw):
            log("--boot-wim not found: %s" % bw)
            return 2
        bw_sha, bw_size = sha256_file(bw)
        boot_wim = {"source": bw, "size": bw_size, "sha256": bw_sha, "overridden": True}
    elif args.build_json and os.path.isfile(args.build_json):
        try:
            with open(args.build_json, encoding="utf-8") as fp:
                boot_wim = json.load(fp).get("inputs", {}).get("boot_wim")
        except Exception:
            boot_wim = None

    checks = verify_hard_gates(out_path, boot_entries, snap_sha, snap_size,
                               boot_wim=boot_wim,
                               expect_answer=not args.skip_answer)
    for c in checks:
        log("%-28s %s  %s" % (c["name"], "PASS" if c["ok"] else "FAIL", c["detail"]))
    bad = [c for c in checks if not c["ok"]]
    log("")
    log("hard gates: %d/%d PASS" % (len(checks) - len(bad), len(checks)))
    return 0 if not bad else 2


if __name__ == "__main__":
    sys.exit(main())

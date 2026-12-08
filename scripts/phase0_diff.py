# Phase 0 file-level inventory: compare Lite mount vs donor mount for Tier 1/2/3 items.
# Run AFTER phase0_prepare.ps1 (both mounts present). No elevation needed (read-only).
# Output: work\phase0_diff.txt + console summary.
import glob
import os

import win32api

ROOT = r"D:\Programs\IsoMaker"
LITE = os.path.join(ROOT, "work", "mount_lite", "Windows")
DONOR = os.path.join(ROOT, "work", "mount_donor", "Windows")
OUT = os.path.join(ROOT, "work", "phase0_diff.txt")

# (tier, relative path under Windows)
ITEMS = [
    # Tier 1 - CDROM
    (1, r"System32\drivers\cdrom.sys"),
    (1, r"INF\cdrom.inf"),
    # Tier 1 - HID / synthetic mouse + keyboard
    (1, r"System32\drivers\hidclass.sys"),
    (1, r"System32\drivers\hidparse.sys"),
    (1, r"System32\drivers\mshidkmdf.sys"),
    (1, r"System32\drivers\mouhid.sys"),
    (1, r"System32\drivers\mouclass.sys"),
    (1, r"System32\drivers\kbdhid.sys"),
    (1, r"System32\drivers\kbdclass.sys"),
    (1, r"INF\hidclass.inf"),
    (1, r"INF\mshidkmdf.inf"),
    (1, r"INF\mouhid.inf"),
    (1, r"INF\mouclass.inf"),
    (1, r"INF\kbdhid.inf"),
    (1, r"INF\kbdclass.inf"),
    (1, r"INF\input.inf"),
    (1, r"INF\machine.inf"),
    # Tier 1 - storage filter (skip by default, inventory only)
    (1, r"System32\drivers\storflt.sys"),
    # Baseline: must already exist in Lite (disk boots)
    (0, r"System32\drivers\vmbus.sys"),
    (0, r"System32\drivers\storvsc.sys"),
    (0, r"System32\drivers\vmgid.sys"),
    # Tier 2 - integration services
    (2, r"System32\vmicheartbeat.dll"),
    (2, r"System32\vmicshutdown.dll"),
    (2, r"System32\vmictimesync.dll"),
    (2, r"System32\vmicguestinterface.dll"),
    (2, r"System32\vmbuspipe.dll"),
    (2, r"System32\icsvc.dll"),
    (2, r"System32\vmickvpexchange.dll"),  # expected present in Lite
    # Tier 3 - optional, inventory only
    (3, r"System32\drivers\netvsc.sys"),
    (3, r"System32\vmicvss.dll"),
]

# DriverStore repositories to look for (INF-based driver packages)
REPOS = ["cdrom.inf", "hidclass.inf", "mshidkmdf.inf", "mouhid.inf",
         "mouclass.inf", "kbdhid.inf", "kbdclass.inf", "input.inf",
         "machine.inf", "wvid.inf", "hidscanner.inf"]


def file_version(path):
    try:
        fi = win32api.GetFileVersionInfo(path, "\\")
        ms, ls = fi["FileVersionMS"], fi["FileVersionLS"]
        return f"{ms >> 16}.{ms & 0xFFFF}.{ls >> 16}.{ls & 0xFFFF}"
    except Exception:
        return "-"


def probe(base, rel):
    p = os.path.join(base, rel)
    if os.path.isfile(p):
        return f"YES {os.path.getsize(p):>9}  v{file_version(p)}"
    return "MISSING"


def repos(base, inf):
    pat = os.path.join(base, "System32", "DriverStore", "FileRepository", inf + "_*")
    return [os.path.basename(d) for d in glob.glob(pat) if os.path.isdir(d)]


def main():
    for base, tag in ((LITE, "Lite"), (DONOR, "Donor")):
        if not os.path.isdir(os.path.join(base, "System32")):
            raise SystemExit(f"FATAL: {tag} mount not ready: {base}")

    lines = []
    missing = {1: [], 2: [], 3: []}
    lines.append(f"{'Tier':<4} {'Item':<44} {'Lite':<28} Donor")
    for tier, rel in ITEMS:
        l, d = probe(LITE, rel), probe(DONOR, rel)
        lines.append(f"{tier:<4} {rel:<44} {l:<28} {d}")
        if l == "MISSING" and tier in missing:
            missing[tier].append(rel)

    lines.append("\n=== DriverStore FileRepository ===")
    for inf in REPOS:
        lr, dr = repos(LITE, inf), repos(DONOR, inf)
        lines.append(f"{inf:<16} Lite: {lr or 'MISSING'}")
        lines.append(f"{'':<16} Donor: {dr or 'MISSING'}")

    lines.append("\n=== Summary: missing in Lite ===")
    for tier in (1, 2, 3):
        lines.append(f"Tier {tier}: {len(missing[tier])} missing")
        for rel in missing[tier]:
            lines.append(f"  - {rel}")

    text = "\n".join(lines)
    with open(OUT, "w", encoding="utf-8") as f:
        f.write(text + "\n")
    print(text)


if __name__ == "__main__":
    main()

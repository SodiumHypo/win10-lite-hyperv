# Parse work\phase1_log.txt service/class verification + list new Lite DriverStore repos.
import glob
import os
import re

txt = open(r"D:\Programs\IsoMaker\work\phase1_log.txt", encoding="utf-8-sig").read()

print("=== service keys (Lite after Phase 1) ===")
sec = txt.split("--- service verification ---")[1]
for m in re.finditer(r"--- Services\\(\w+) ---\n(.*?)(?=\n--- |\Z)", sec, re.S):
    name, body = m.groups()
    if "ERROR" in body:
        print(f"{name}: ABSENT")
        continue
    st = re.search(r"Start\s+REG_DWORD\s+(\S+)", body)
    ip = re.search(r"ImagePath\s+REG_\w+\s+(.*)", body)
    print(f"{name}: Start={st.group(1) if st else '?'} ImagePath={ip.group(1).strip() if ip else '?'}")

m = re.search(r"--- Class\\CDROM ---\n(.*?)(?=\nunload|\Z)", sec, re.S)
print("CDROM class key:", "PRESENT" if m and "ERROR" not in m.group(1) else "ABSENT")

print("\n=== new Lite DriverStore repos (w*/cdrom) ===")
lite_repo = r"D:\Programs\IsoMaker\work\mount_lite\Windows\System32\DriverStore\FileRepository"
for p in sorted(glob.glob(os.path.join(lite_repo, "*"))):
    b = os.path.basename(p)
    if b.startswith(("wvmbus", "wstorvsc", "wvmgid", "wgencounter", "whyperkbd", "cdrom")):
        print(" ", b, os.listdir(p))

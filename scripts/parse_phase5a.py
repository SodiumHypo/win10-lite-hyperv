# Parse guest PnP verification: driver files, VMBus/IDE device instances, cdrom service,
# and setupapi.dev.log install outcomes for our devices.
import re

txt = open(r"D:\Programs\IsoMaker\work\phase5a_log.txt", encoding="utf-8-sig").read()

print("=== guest driver files ===")
for m in re.finditer(r"^(\S+\.(?:sys|dll)) : (\w+)$", txt, re.M):
    print(f"{m.group(1)}: {m.group(2)}")

print("\n=== VMBUS device instances ===")
sec = txt.split("--- guest Enum\\VMBUS (device instances) ---")[1].split("--- guest Enum\\IDE")[0]
for m in re.finditer(r"HKEY_LOCAL_MACHINE\\IS_GUEST_SYS\\ControlSet001\\Enum\\VMBUS\\([^\n]+)\n(.*?)(?=\nHKEY_|\Z)", sec, re.S):
    inst, body = m.groups()
    desc = re.search(r"DeviceDesc\s+REG_SZ\s+(.*)", body)
    svc = re.search(r"Service\s+REG_SZ\s+(.*)", body)
    cfg = re.search(r"ConfigFlags\s+REG_DWORD\s+(\S+)", body)
    print(f"{inst[:70]}")
    print(f"   Service={svc.group(1).strip() if svc else '-'} ConfigFlags={cfg.group(1) if cfg else '0'} Desc={desc.group(1).strip()[:60] if desc else '-'}")

print("\n=== IDE CDROM instances ===")
sec = txt.split("--- guest Enum\\IDE (CDROM instances) ---")[1].split("--- guest Services\\cdrom ---")[0]
for m in re.finditer(r"HKEY_LOCAL_MACHINE\\IS_GUEST_SYS\\ControlSet001\\Enum\\IDE\\([^\n]*CdROM[^\n]*)\n(.*?)(?=\nHKEY_|\Z)", sec, re.S | re.I):
    inst, body = m.groups()
    svc = re.search(r"Service\s+REG_SZ\s+(.*)", body)
    desc = re.search(r"DeviceDesc\s+REG_SZ\s+(.*)", body)
    print(f"{inst[:70]} Service={svc.group(1).strip() if svc else '-'} Desc={desc.group(1).strip()[:60] if desc else '-'}")

print("\n=== guest Services\\cdrom ===")
sec = txt.split("--- guest Services\\cdrom ---")[1]
print("PRESENT" if "Start" in sec else "ABSENT")
st = re.search(r"Start\s+REG_DWORD\s+(\S+)", sec)
if st:
    print("Start =", st.group(1))

print("\n=== setupapi.dev.log: install outcomes for target devices ===")
targets = ("vmbus", "vmbushid", "hyperkbd", "cdrom", "storvsc", "vmgid", "gencounter")
sections = {}  # target -> list of (header, exit status)
cur_header, cur_targets, cur_status = "", set(), ""
with open(r"D:\Programs\IsoMaker\work\guest_setupapi.dev.log", encoding="utf-16-le", errors="ignore") as f:
    for line in f:
        s = line.strip()
        if s.startswith("[") and s.endswith("]"):
            if cur_targets and cur_status:
                for t in cur_targets:
                    sections.setdefault(t, []).append((cur_header, cur_status))
            cur_header, cur_status = s, ""
            low = s.lower()
            cur_targets = {t for t in targets if t in low}
        elif s.startswith("Exit status:"):
            cur_status = s
if cur_targets and cur_status:
    for t in cur_targets:
        sections.setdefault(t, []).append((cur_header, cur_status))
for t in targets:
    entries = sections.get(t, [])
    print(f"{t}: {len(entries)} section(s)")
    for h, st in entries[-2:]:
        print(f"   {h[:90]} => {st}")

# Parse work\phase0_reg2.txt: vmic* ServiceDll mapping + svchost group comparison.
import re

txt = open(r"D:\Programs\IsoMaker\work\phase0_reg2.txt", encoding="utf-8-sig").read()

print("=== DONOR vmic* Parameters (ServiceDll) ===")
for m in re.finditer(r"--- DONOR Services\\(\w+)\\Parameters ---\n(.*?)(?=\n--- )", txt, re.S):
    name, body = m.group(1), m.group(2)
    sd = re.search(r"ServiceDll\s+REG_\w+\s+(.*)", body)
    print(f"{name}: {sd.group(1).strip() if sd else body.strip()[:120]}")

print("\n=== Svchost groups ===")
for side in ("LITE", "DONOR"):
    m = re.search(r"--- " + side + r" SOFTWARE Svchost \(groups\) ---\n(.*?)(?=\n--- |\Z)", txt, re.S)
    if not m:
        print(f"{side}: section not found")
        continue
    groups = {}
    for vm in re.finditer(r"^\s{4}(\S+)\s+REG_MULTI_SZ\s+(.*)$", m.group(1), re.M):
        groups[vm.group(1)] = vm.group(2)
    print(f"{side}: {len(groups)} groups")
    for g in ("ICService", "LocalSystemNetworkRestricted", "LocalServiceNetworkRestricted"):
        print(f"  {g}:", groups.get(g, "ABSENT")[:220])

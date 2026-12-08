# Show donor vmic* full service key dumps (from phase0_reg2.txt) to design Stage B import.
import re

txt = open(r"D:\Programs\IsoMaker\work\phase0_reg2.txt", encoding="utf-8-sig").read()
for m in re.finditer(r"--- DONOR Services\\(\w+) \(full /s\) ---\n(.*?)(?=\n--- |\Z)", txt, re.S):
    name, body = m.groups()
    print(f"===== {name} =====")
    # strip reg query noise, keep key paths + values
    for line in body.splitlines():
        s = line.rstrip()
        if s.strip() and not s.startswith("HKEY"):
            print("  " + s.strip()[:130])
        elif s.startswith("HKEY"):
            print(s.replace("HKEY_LOCAL_MACHINE\\IS_DONOR_SYS\\ControlSet001\\Services\\", ""))
    print()

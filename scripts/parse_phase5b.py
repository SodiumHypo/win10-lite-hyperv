# Parse guest bus enumeration / vmbus service / class list from phase5b_log.txt.
import re

txt = open(r"D:\Programs\IsoMaker\work\phase5b_log.txt", encoding="utf-8-sig").read()
prefix = "HKEY_LOCAL_MACHINE\\IS_GUEST_SYS\\ControlSet001\\"
for p in txt.split("--- ")[1:]:
    name, body = p.split(" ---", 1)
    keys = [k[len(prefix):] for k in re.findall(re.escape(prefix) + r"(.+)", body)]
    print(f"=== {name} === ({len(keys)} entries)")
    if name.startswith("Services"):
        print(body[:1200])
    else:
        for k in keys:
            print("  ", k)
    print()

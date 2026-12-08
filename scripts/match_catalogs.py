# Find which donor CatRoot catalogs sign our driver files, by locating the file's
# SHA256/SHA1 digest bytes inside each catalog's CTL member hashes.
import hashlib
import os
import struct


def u16(b, o):
    return struct.unpack_from("<H", b, o)[0]


def u32(b, o):
    return struct.unpack_from("<I", b, o)[0]


def pe_authenticode_hashes(data):
    """Authenticode hash: exclude checksum field, security dir entry, cert table."""
    pe = u32(data, 0x3C)
    checksum_off = pe + 88
    opt = pe + 24
    dd_off = opt + (96 if u16(data, opt) == 0x10B else 112)
    sec_off = dd_off + 4 * 8
    cert_rva = u32(data, sec_off)
    end = cert_rva if cert_rva else len(data)
    ranges = [(0, checksum_off), (checksum_off + 4, sec_off), (sec_off + 8, end)]
    h256, h1 = hashlib.sha256(), hashlib.sha1()
    for a, b in ranges:
        h256.update(data[a:b])
        h1.update(data[a:b])
    return h256.digest(), h1.digest()


DONOR = r"D:\Programs\IsoMaker\work\mount_donor\Windows"
CR = os.path.join(DONOR, "System32", "CatRoot", "{F750E6C3-38EE-11D1-85E5-00C04FC295EE}")
FILES = [
    r"System32\drivers\vmbus.sys",
    r"System32\vmbuspipe.dll",
    r"System32\drivers\VMBusHID.sys",
    r"System32\drivers\hyperkbd.sys",
    r"System32\drivers\storvsc.sys",
    r"System32\drivers\vmgid.sys",
    r"System32\drivers\vmgencounter.sys",
    r"System32\drivers\cdrom.sys",
]

digests = {}
for rel in FILES:
    data = open(os.path.join(DONOR, rel), "rb").read()
    digests[rel] = pe_authenticode_hashes(data)

cats = []
for dp, dn, fns in os.walk(CR):
    for fn in fns:
        if fn.endswith(".cat"):
            cats.append(os.path.join(dp, fn))
print(f"scanning {len(cats)} catalogs")

matches = {rel: [] for rel in FILES}
for cp in cats:
    blob = open(cp, "rb").read()
    for rel, (h256, h1) in digests.items():
        if h256 in blob or h1 in blob:
            matches[rel].append(os.path.basename(cp))

for rel in FILES:
    print(f"{rel}:")
    for m in matches[rel]:
        print(f"    {m}")
    if not matches[rel]:
        print("    NO MATCH")

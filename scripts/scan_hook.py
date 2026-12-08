# Scan candidate binaries for embedded driver-hash constants (blacklist table hunt).
# Variants: raw SHA256/SHA1 + Authenticode-style SHA256/SHA1 (skip checksum, security dir entry, cert table).
import hashlib
import os
import struct
import sys

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'work', 'hookscan')
ROOT = os.path.normpath(ROOT)


def authenticode(data, algo):
    pe = struct.unpack_from('<I', data, 0x3C)[0]
    magic = struct.unpack_from('<H', data, pe + 24)[0]
    dd_off = 112 if magic == 0x20B else 96
    checksum_off = pe + 24 + 64
    secdir_off = pe + 24 + dd_off + 4 * 8
    cert_rva, cert_size = struct.unpack_from('<II', data, secdir_off)
    h = hashlib.new(algo)
    h.update(data[:checksum_off])
    h.update(data[checksum_off + 4:secdir_off])
    end = cert_rva if cert_size else len(data)
    h.update(data[secdir_off + 8:end])
    if cert_size and cert_rva + cert_size < len(data):
        h.update(data[cert_rva + cert_size:])
    return h.digest()


drivers = ['vmbus.sys', 'storvsc.sys', 'vmgid.sys', 'VMBusHID.sys', 'cdrom.sys']
needles = {}
for d in drivers:
    p = os.path.join(ROOT, d)
    if not os.path.exists(p):
        continue
    data = open(p, 'rb').read()
    for algo in ('sha256', 'sha1'):
        raw = hashlib.new(algo, data).digest()
        needles[f'{d}:raw:{algo}'] = raw
        needles[f'{d}:raw:{algo}:16'] = raw[:16]
        needles[f'{d}:raw:{algo}:8'] = raw[:8]
        try:
            au = authenticode(data, algo)
            needles[f'{d}:auth:{algo}'] = au
            needles[f'{d}:auth:{algo}:16'] = au[:16]
        except Exception as e:
            print(f'{d} auth {algo} fail {e}')
for s in ('SysWow64\\drivers', 'System32\\drivers\\vmbus'):
    needles[f'str:A:{s}'] = s.encode('ascii')
    needles[f'str:W:{s}'] = s.encode('utf-16-le')

cands = [f for f in os.listdir(ROOT) if f not in drivers]
hits = 0
for c in sorted(cands):
    data = open(os.path.join(ROOT, c), 'rb').read()
    for name, nd in needles.items():
        off = data.find(nd)
        if off >= 0:
            hits += 1
            print(f'HIT {c} @0x{off:X} <- {name}')
print(f'candidates={len(cands)} needles={len(needles)} hits={hits}')

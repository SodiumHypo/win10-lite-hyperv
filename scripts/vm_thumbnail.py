# Convert work\thumb.raw (800x600, dumped by vm_thumb.ps1) to PNG.
# Auto-detect layout by size: RGB565 LE (W*H*2) or RGB24 (W*H*3).
import struct

import numpy as np
from PIL import Image

W, H = 800, 600
raw = np.fromfile(r"D:\Programs\IsoMaker\work\thumb.raw", dtype=np.uint8)
out = r"D:\Programs\IsoMaker\work\vm_screen.png"

# strip 4-byte big-endian length header if present (observed on Win11 26300)
if raw.size == W * H * 2 + 4 and struct.unpack(">I", raw[:4].tobytes())[0] == raw.size:
    raw = raw[4:]

if raw.size == W * H * 2:
    data = raw.view("<u2").reshape(H, W)
    r = (((data >> 11) & 0x1F).astype(np.uint8) << 3)
    g = (((data >> 5) & 0x3F).astype(np.uint8) << 2)
    b = ((data & 0x1F).astype(np.uint8) << 3)
    img = Image.fromarray(np.dstack([r, g, b]), "RGB")
elif raw.size == W * H * 3:
    img = Image.fromarray(raw.reshape(H, W, 3), "RGB")
elif raw.size == W * H * 4:
    img = Image.fromarray(raw.reshape(H, W, 4)[:, :, :3], "RGB")  # assume RGBX
else:
    raise SystemExit(f"unexpected raw size {raw.size} for {W}x{H}")

img.save(out)
print(f"saved {out} ({raw.size} bytes)")

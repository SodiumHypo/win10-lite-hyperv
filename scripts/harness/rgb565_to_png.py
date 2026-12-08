#!/usr/bin/env python
"""rgb565_to_png.py - turn an Msvm GetVirtualSystemThumbnailImage raw dump into a PNG plus
a one-line JSON stats record used by cycle.ps1 to judge "is the guest on a desktop?".

Observed raw layouts (Win11 host, Hyper-V v2 WMI):
  * 800x600 RGB565 little-endian, W*H*2 bytes (no header)
  * same with a 4-byte big-endian length header (seen on some hosts)
  * RGB24 / RGBX32 fallbacks

Screen classes:
  black   - nothing drawn yet (VM off, early boot, display not initialised)
  flat    - a drawn but uniform screen: recovery/BSOD, "正在准备 Windows", hung Welcome
  desktop - varied content: wallpaper + icons + taskbar

The calibration that separates the last two on this project's captures:
  desktop (screen_i.png): mean=105.6 std=29.4 nonblack=0.963 colors=130
  recovery (screen_o.png): mean= 90.5 std=15.4 nonblack=1.000 colors= 16
"""
import argparse
import json
import os
import struct
import sys

import numpy as np
from PIL import Image


def load_raw(path, w, h):
    raw = np.fromfile(path, dtype=np.uint8)
    if raw.size == w * h * 2 + 4 and struct.unpack(">I", raw[:4].tobytes())[0] == raw.size:
        raw = raw[4:]
    if raw.size == w * h * 2:
        d = raw.view("<u2").reshape(h, w)
        r = (((d >> 11) & 0x1F).astype(np.uint8) << 3)
        g = (((d >> 5) & 0x3F).astype(np.uint8) << 2)
        b = ((d & 0x1F).astype(np.uint8) << 3)
        return np.dstack([r, g, b]), "rgb565le"
    if raw.size == w * h * 3:
        return raw.reshape(h, w, 3), "rgb24"
    if raw.size == w * h * 4:
        return raw.reshape(h, w, 4)[:, :, :3], "rgbx32"
    raise SystemExit(f"unexpected raw size {raw.size} for {w}x{h}: {path}")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--raw", required=True)
    ap.add_argument("--w", type=int, default=800)
    ap.add_argument("--h", type=int, default=600)
    ap.add_argument("--out", required=True)
    ap.add_argument("--desktop-min-colors", type=int, default=40)
    ap.add_argument("--desktop-min-std", type=float, default=20.0)
    ap.add_argument("--desktop-min-nonblack", type=float, default=0.10)
    a = ap.parse_args()

    if not os.path.exists(a.raw):
        print(json.dumps({"ok": False, "error": "raw_missing", "raw": a.raw}))
        return 1
    try:
        img, layout = load_raw(a.raw, a.w, a.h)
    except SystemExit as e:
        print(json.dumps({"ok": False, "error": str(e)}))
        return 1

    Image.fromarray(img, "RGB").save(a.out)

    lum = img.astype(np.float32) @ np.array([0.299, 0.587, 0.114], dtype=np.float32)
    nonblack = float((lum > 30).mean())
    q = (img // 32).astype(np.uint8)
    colors = int(len(np.unique(q.reshape(-1, 3), axis=0)))
    bottom = lum[-30:, :] if img.shape[0] > 30 else lum
    bottom_dark = float((bottom < 70).mean())

    if nonblack < 0.02:
        screen_class = "black"
    elif colors >= a.desktop_min_colors and float(lum.std()) >= a.desktop_min_std and nonblack >= a.desktop_min_nonblack:
        screen_class = "desktop"
    else:
        screen_class = "flat"

    print(json.dumps({
        "ok": True,
        "layout": layout,
        "png": a.out,
        "png_bytes": os.path.getsize(a.out),
        "width": int(img.shape[1]),
        "height": int(img.shape[0]),
        "mean_lum": round(float(lum.mean()), 2),
        "std_lum": round(float(lum.std()), 2),
        "nonblack_ratio": round(nonblack, 4),
        "colors": colors,
        "bottom_dark_ratio": round(bottom_dark, 4),
        "screen_class": screen_class,
    }))
    return 0


if __name__ == "__main__":
    sys.exit(main())
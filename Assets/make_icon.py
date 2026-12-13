#!/usr/bin/env python3
"""Generate Assets/AppIcon.icns from Assets/icon-source.png (macOS Big Sur+ style).

The source artwork is a rounded square baked on a near-white background. This
script crops the rounded square, scales it to 824x824 (the macOS safe area,
leaving a ~100px margin on a 1024 canvas for the system drop shadow), applies
a rounded-corner alpha mask matching the artwork's own radius, and emits the
10 iconset sizes plus AppIcon.icns via iconutil.

Requires: python3 with Pillow, /usr/bin/iconutil (macOS).
Usage: python3 Assets/make_icon.py
"""

import math
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

from PIL import Image, ImageDraw

ASSETS = Path(__file__).resolve().parent
SOURCE = ASSETS / "icon-source.png"
ICNS = ASSETS / "AppIcon.icns"

CANVAS = 1024
SAFE = 824

SIZES = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]


def is_background(pixel, corner, tolerance=12):
    return (
        abs(pixel[0] - corner[0])
        + abs(pixel[1] - corner[1])
        + abs(pixel[2] - corner[2])
        <= tolerance
    )


def find_bbox(img):
    px = img.load()
    w, h = img.size
    corner = px[2, 2]
    left = top = 0
    right = w - 1
    bottom = h - 1
    for y in range(h):
        if any(not is_background(px[x, y], corner) for x in range(0, w, 4)):
            top = y
            break
    for y in range(h - 1, -1, -1):
        if any(not is_background(px[x, y], corner) for x in range(0, w, 4)):
            bottom = y
            break
    for x in range(w):
        if any(not is_background(px[x, y], corner) for y in range(0, h, 4)):
            left = x
            break
    for x in range(w - 1, -1, -1):
        if any(not is_background(px[x, y], corner) for y in range(0, h, 4)):
            right = x
            break
    return left, top, right, bottom


def fit_radius(img, left, top, corner):
    px = img.load()
    w = img.size[0]
    estimates = []
    for dy in (20, 40, 60, 80):
        y = top + dy
        x0 = next(x for x in range(w) if not is_background(px[x, y], corner))
        lo, hi = 0.05 * (right - left), 0.6 * (right - left)
        for _ in range(60):
            r = (lo + hi) / 2
            pred = left + r - math.sqrt(max(r * r - (r - dy) ** 2, 0))
            if pred < x0:
                lo = r
            else:
                hi = r
        estimates.append((lo + hi) / 2)
    return sum(estimates) / len(estimates)


right = left = top = bottom = 0


def main():
    global left, right
    img = Image.open(SOURCE).convert("RGB")
    corner = img.load()[2, 2]
    left, top, right, bottom = find_bbox(img)
    width = right - left + 1
    height = bottom - top + 1
    radius = fit_radius(img, left, top, corner)

    art = img.crop((left, top, right + 1, bottom + 1)).resize(
        (SAFE, SAFE), Image.LANCZOS
    )
    ratio = radius / width
    mask = Image.new("L", (SAFE, SAFE), 0)
    draw = ImageDraw.Draw(mask)
    r = round(SAFE * ratio)
    draw.rounded_rectangle((0, 0, SAFE - 1, SAFE - 1), radius=r, fill=255)
    art.putalpha(mask)

    canvas = Image.new("RGBA", (CANVAS, CANVAS), (0, 0, 0, 0))
    offset = (CANVAS - SAFE) // 2
    canvas.paste(art, (offset, offset))

    with tempfile.TemporaryDirectory() as tmp:
        iconset = Path(tmp) / "AppIcon.iconset"
        iconset.mkdir()
        for name, size in SIZES:
            out = canvas.resize((size, size), Image.LANCZOS) if size < CANVAS else canvas
            out.save(iconset / name, "PNG")
        subprocess.run(
            ["/usr/bin/iconutil", "-c", "icns", iconset.name],
            cwd=tmp,
            check=True,
        )
        shutil.move(str(Path(tmp) / "AppIcon.icns"), ICNS)

    print(
        f"source bbox=({left},{top})-({right},{bottom}) radius≈{radius:.0f}px "
        f"({ratio:.1%}) -> {ICNS}"
    )


if __name__ == "__main__":
    sys.exit(main())

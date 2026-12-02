#!/usr/bin/env python3
"""Builds Support/AppIcon.icns from Support/Icon/shadow-studio.jpeg.

The artwork is a tile on a grey background; the tile is cut out along its
own edge, set on Apple's macOS icon grid (824 px tile on a 1024 px canvas)
with a soft shadow, and saved at every size macOS wants.
"""
import os, shutil, subprocess, sys
import numpy as np
from PIL import Image, ImageFilter

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
src = os.path.join(root, "Support/Icon/shadow-studio.jpeg")
out = os.path.join(root, "Support/AppIcon.icns")

img = Image.open(src).convert("RGB")
a = np.asarray(img).astype(int)
# The tile is the coloured part (red well above blue); the background is grey.
tile = (a[:, :, 0] - a[:, :, 2]) > 60
ys, xs = np.where(tile)
x0, x1, y0, y1 = xs.min(), xs.max() + 1, ys.min(), ys.max() + 1
side = max(x1 - x0, y1 - y0)
cx, cy = (x0 + x1) // 2, (y0 + y1) // 2
box = (cx - side // 2, cy - side // 2, cx - side // 2 + side, cy - side // 2 + side)

# The tile's outline, filled in (the white drawing inside is part of it):
# everything the outside background can't reach is tile.
from PIL import ImageDraw
outside = Image.fromarray(((~tile) * 255).astype(np.uint8)).copy()
ImageDraw.floodfill(outside, (0, 0), 128)
tile = np.array(outside) != 128
# Soft edge: slightly eroded and feathered.
alpha = Image.fromarray((tile * 255).astype(np.uint8)).filter(ImageFilter.MinFilter(5)).filter(ImageFilter.GaussianBlur(1.5))
rgba = img.copy()
rgba.putalpha(alpha)
rgba = rgba.crop(box)

size, inner = 1024, 824
tile_img = rgba.resize((inner, inner), Image.LANCZOS)
canvas = Image.new("RGBA", (size, size), (0, 0, 0, 0))
off = (size - inner) // 2
# Shadow under the tile, as macOS icons have.
shadow = Image.new("RGBA", (size, size), (0, 0, 0, 0))
sa = tile_img.split()[3].point(lambda v: int(v * 0.35))
shadow.paste(Image.new("RGBA", (inner, inner), (0, 0, 0, 255)), (off, off + 12), sa)
canvas = Image.alpha_composite(canvas, shadow.filter(ImageFilter.GaussianBlur(14)))
canvas.alpha_composite(tile_img, (off, off - 4))

iconset = os.path.join(root, "build/AppIcon.iconset")
shutil.rmtree(iconset, ignore_errors=True)
os.makedirs(iconset)
for pt in (16, 32, 128, 256, 512):
    for scale in (1, 2):
        px = pt * scale
        name = f"icon_{pt}x{pt}{'@2x' if scale == 2 else ''}.png"
        canvas.resize((px, px), Image.LANCZOS).save(os.path.join(iconset, name))
canvas.save(os.path.join(root, "Support/Icon/AppIcon-1024.png"))
subprocess.run(["iconutil", "-c", "icns", iconset, "-o", out], check=True)
shutil.rmtree(iconset)
print("Wrote", out)

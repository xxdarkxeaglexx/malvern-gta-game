#!/usr/bin/env python3
"""Make assets/textures/brick_tile.png: a 256 x 256 seamless red-brick
tile for the building walls (graphics plan change 5, brick tiles).
16 courses of 4 bricks in running bond, grey mortar, a little colour
change from brick to brick. Our own art, made from numbers only.
Free tools: Python 3, numpy, Pillow. Re-running gives the same file."""
import os
import numpy as np
from PIL import Image

SIZE = 256
COURSES = 16
BRICKS = 4
MORTAR = 2  # px
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "assets", "textures", "brick_tile.png")

rng = np.random.default_rng(1876)  # fixed seed: Malvern's founding year
img = np.zeros((SIZE, SIZE, 3), dtype=np.float64)
mortar = np.array([0.62, 0.60, 0.56])
img[:, :] = mortar
ch = SIZE // COURSES
bw = SIZE // BRICKS
base_colors = [
    np.array([0.58, 0.24, 0.17]),
    np.array([0.64, 0.29, 0.20]),
    np.array([0.52, 0.21, 0.16]),
    np.array([0.68, 0.34, 0.24]),
]
for c in range(COURSES):
    offset = (bw // 2) if c % 2 else 0
    for k in range(BRICKS + 1):
        col = base_colors[rng.integers(len(base_colors))] * rng.uniform(0.88, 1.08)
        x0 = k * bw - offset
        y0 = c * ch
        for y in range(y0 + MORTAR // 2, y0 + ch - MORTAR // 2):
            for x in range(x0 + MORTAR // 2, x0 + bw - MORTAR // 2):
                xx = x % SIZE
                img[y, xx] = col
# Fine grain on bricks and mortar so the wall is not flat plastic.
img *= rng.uniform(0.93, 1.05, size=(SIZE, SIZE, 1))
img = np.clip(img, 0.0, 1.0)
os.makedirs(os.path.dirname(OUT), exist_ok=True)
Image.fromarray((img * 255).astype(np.uint8)).save(OUT)
print("wrote", OUT, "mean", img.reshape(-1, 3).mean(0).round(3))

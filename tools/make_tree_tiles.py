#!/usr/bin/env python3
"""AAA trees chunk: make assets/textures/tree_detail.png, the one small
tiling detail texture the tree shader (tree_foliage.gdshader) uses.

  R = leaf clusters: hundreds of small overlapping leaves, each lit a
      little brighter on its upper side, with dark gaps between them.
  G = bark: long vertical plates with dark cracks (pine / oak bark).
  B = fine speckle used to break up the leaf colour.
256 x 256, tiles seamlessly in both directions (every shape wraps).
All drawn here from random numbers, so it is our own art (no licence
needed). Re-running gives the same file (fixed seed).
Free tools: Python 3 + numpy + Pillow."""
import os

import numpy as np
from PIL import Image

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "assets", "textures", "tree_detail.png")
N = 256
rng = np.random.default_rng(1213)

yy, xx = np.mgrid[0:N, 0:N].astype(np.float64)


def wrap_d(a, b):
    d = a - b
    return (d + N / 2) % N - N / 2


# --- R: leaves -------------------------------------------------------------
leaf = np.full((N, N), 0.12)
for _ in range(900):
    cx, cy = rng.uniform(0, N, 2)
    ang = rng.uniform(0, np.pi)
    ln = rng.uniform(5.0, 9.0)
    wd = ln * rng.uniform(0.38, 0.55)
    dx = wrap_d(xx, cx)
    dy = wrap_d(yy, cy)
    u = dx * np.cos(ang) + dy * np.sin(ang)
    v = -dx * np.sin(ang) + dy * np.cos(ang)
    r = (u / ln) ** 2 + (v / wd) ** 2
    inside = r < 1.0
    # Brighter toward the top of the leaf (screen up = lit), darker rim.
    shade = rng.uniform(0.55, 1.0) * (0.78 + 0.22 * np.clip(-dy / ln, -1, 1)) * (1.0 - 0.35 * r)
    shade = shade + 0.06 * (np.abs(v) < 0.6)  # midrib glint
    leaf = np.where(inside, shade, leaf)

# --- G: bark ---------------------------------------------------------------
def tile_noise(max_fx, max_fy, seed_rng):
    """Smooth noise that tiles: random low frequencies only (inverse FFT)."""
    spec = np.zeros((N, N), dtype=np.complex128)
    for fy in range(-max_fy, max_fy + 1):
        for fx in range(-max_fx, max_fx + 1):
            if fx == 0 and fy == 0:
                continue
            fall = 1.0 / np.hypot(fx / max(max_fx, 1), fy / max(max_fy, 1) + 1e-6) ** 0.8
            spec[fy % N, fx % N] = fall * np.exp(1j * seed_rng.uniform(0, 2 * np.pi)) * seed_rng.normal()
    out = np.real(np.fft.ifft2(spec))
    return (out - out.min()) / (out.max() - out.min())


# Plates: 2-3x more change across than along -> long vertical plates.
bark = 0.6 * tile_noise(10, 4, rng) + 0.4 * tile_noise(24, 9, rng)
# Cracks: dark wavy vertical lines that wrap.
for _ in range(9):
    x0 = rng.uniform(0, N)
    ph = rng.uniform(0, 2 * np.pi)
    amp = rng.uniform(2.0, 6.0)
    line_x = x0 + amp * np.sin(yy / N * 2 * np.pi * rng.integers(1, 4) + ph)
    d = np.abs(wrap_d(xx, line_x))
    bark -= 0.45 * np.exp(-(d / 2.4) ** 2)
# Horizontal plate breaks (pine bark scales).
for _ in range(18):
    y0 = rng.uniform(0, N)
    x0 = rng.uniform(0, N)
    w = rng.uniform(10, 26)
    m = (np.abs(wrap_d(yy, y0)) < 1.6) & (np.abs(wrap_d(xx, x0)) < w)
    bark[m] -= 0.25
bark = (bark - bark.min()) / (bark.max() - bark.min())

# --- B: speckle ------------------------------------------------------------
speck = tile_noise(40, 40, rng)

rgba = np.zeros((N, N, 4), dtype=np.uint8)
rgba[..., 0] = np.clip(leaf * 255, 0, 255)
rgba[..., 1] = np.clip(bark * 255, 0, 255)
rgba[..., 2] = np.clip(speck * 255, 0, 255)
rgba[..., 3] = 255
Image.fromarray(rgba, "RGBA").save(OUT)
print("tree_detail.png: leaf mean %.2f, bark mean %.2f" % (leaf.mean(), bark.mean()))

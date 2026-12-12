#!/usr/bin/env python3
"""Make assets/textures/concrete_tile.png: a 512 x 512 seamless sidewalk
concrete tile for Hot Railed!!! (curbs + sidewalks chunk). Covers 2 m of
sidewalk in the shader (1 px ~ 4 mm).
RGB = light grey broom-finished concrete: fine sand and pebble specks,
      pores, soft trowel marks, faint hairline cracks.
A   = a soft low-frequency noise (0..1) for grime and weathering.
Every part is periodic, so the tile has no seam. Our own art, made from
numbers only (free tools: Python 3, numpy, Pillow). Re-running gives the
same file."""
import os
import numpy as np
from PIL import Image

SIZE = 512
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "assets", "textures", "concrete_tile.png")
rng = np.random.default_rng(1873)


def periodic_noise(min_p, max_p, aniso=(1.0, 1.0)):
    f = np.fft.fftfreq(SIZE)
    fx, fy = np.meshgrid(f, f)
    r = np.sqrt((fx * aniso[0]) ** 2 + (fy * aniso[1]) ** 2)
    band = (r >= 1.0 / max_p) & (r <= 1.0 / min_p)
    amp = np.where(band, 1.0 / np.maximum(r, 1e-6), 0.0)
    spec = amp * np.exp(1j * rng.uniform(0, 2 * np.pi, (SIZE, SIZE)))
    n = np.real(np.fft.ifft2(spec))
    n -= n.min()
    return n / max(n.max(), 1e-9)


base = np.array([0.66, 0.65, 0.62])
img = np.zeros((SIZE, SIZE, 3)) + base
img *= (0.90 + 0.16 * periodic_noise(60, 400))[..., None]          # cloudy curing marks
img *= (0.95 + 0.07 * periodic_noise(2, 5, (1.0, 0.12)))[..., None]  # broom finish (one way)
img *= (0.96 + 0.06 * periodic_noise(1.5, 3))[..., None]           # sand grain

# Pebble specks and pores.
for _ in range(6000):
    x, y = rng.integers(0, SIZE, 2)
    r = rng.choice([0, 0, 1])
    c = rng.choice([0.86, 0.90, 0.80, 1.07, 1.11])
    for oy in range(-r, r + 1):
        for ox in range(-r, r + 1):
            img[(y + oy) % SIZE, (x + ox) % SIZE] *= c

# Faint hairline cracks.
crack = np.zeros((SIZE, SIZE))
for _ in range(3):
    x, y = rng.uniform(0, SIZE, 2)
    h = rng.uniform(0, 2 * np.pi)
    for _ in range(int(rng.uniform(60, 160))):
        h += rng.normal(0, 0.35)
        x += np.cos(h)
        y += np.sin(h)
        crack[int(y) % SIZE, int(x) % SIZE] = 1.0
img *= (1.0 - 0.30 * crack)[..., None]

grime = periodic_noise(120, 512)
grime = np.clip((grime - 0.5) * 1.5 + 0.5, 0.0, 1.0)
img = np.clip(img, 0.0, 1.0)
out = np.dstack([img, grime])
os.makedirs(os.path.dirname(OUT), exist_ok=True)
Image.fromarray((out * 255).round().astype(np.uint8), "RGBA").save(OUT)
lin = np.where(img <= 0.04045, img / 12.92, ((img + 0.055) / 1.055) ** 2.4)
print("wrote", OUT, "linear mean lum %.4f" % lin.mean())

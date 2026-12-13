#!/usr/bin/env python3
"""Make assets/textures/asphalt_tile.png: a 1024 x 1024 seamless road
surface for Hot Railed!!! (AAA asphalt chunk).
RGB = close-up asphalt: dark binder, light and tan gravel chips, worn
binder stains, thin cracks, and black tar crack-seal lines.
A   = a soft low-frequency noise (0..1). The road shader reads it at a
      large scale for big colour patches, wet spots and puddles.
Every part is periodic, so the tile has no seam. Our own art, made from
numbers only (free tools: Python 3, numpy, Pillow). Re-running gives the
same file."""
import os
import numpy as np
from PIL import Image

SIZE = 1024  # covers 8 m of road in the shader: 1 px ~ 8 mm
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "assets", "textures", "asphalt_tile.png")
rng = np.random.default_rng(1915)  # fixed seed

yy, xx = np.mgrid[0:SIZE, 0:SIZE]


def periodic_noise(min_period_px: float, max_period_px: float) -> np.ndarray:
    """Smooth noise that tiles exactly: random phases in a frequency band."""
    f = np.fft.fftfreq(SIZE)
    fx, fy = np.meshgrid(f, f)
    r = np.sqrt(fx * fx + fy * fy)
    band = (r >= 1.0 / max_period_px) & (r <= 1.0 / min_period_px)
    spec = np.zeros((SIZE, SIZE), dtype=np.complex128)
    amp = np.where(band, 1.0 / np.maximum(r, 1e-6), 0.0)
    phase = rng.uniform(0, 2 * np.pi, (SIZE, SIZE))
    spec = amp * np.exp(1j * phase)
    n = np.real(np.fft.ifft2(spec))
    n -= n.min()
    n /= max(n.max(), 1e-9)
    return n


# ---- binder (the black glue) with soft stains -------------------------
stain = periodic_noise(80, 512)
grain = periodic_noise(2, 6)
img = np.zeros((SIZE, SIZE, 3))
binder = np.array([0.19, 0.19, 0.20])
img[:] = binder
img *= (0.82 + 0.30 * stain)[..., None]
img *= (0.94 + 0.10 * grain)[..., None]

# ---- gravel chips: small light / tan / dark stones --------------------
chip_cols = [
    np.array([0.40, 0.39, 0.38]),  # grey limestone
    np.array([0.44, 0.40, 0.35]),  # tan
    np.array([0.33, 0.32, 0.32]),  # mid grey
    np.array([0.26, 0.25, 0.25]),  # dark grey
    np.array([0.52, 0.50, 0.46]),  # pale chip
]
weights = np.array([0.30, 0.18, 0.26, 0.18, 0.08])
n_chips = 44000
cx = rng.uniform(0, SIZE, n_chips)
cy = rng.uniform(0, SIZE, n_chips)
rad = rng.gamma(1.6, 0.55, n_chips) + 0.45  # px; 1 px ~ 7 mm on the road
kind = rng.choice(len(chip_cols), n_chips, p=weights)
for i in range(n_chips):
    r = rad[i]
    x0, y0 = cx[i], cy[i]
    ix0, ix1 = int(np.floor(x0 - r - 1)), int(np.ceil(x0 + r + 1))
    iy0, iy1 = int(np.floor(y0 - r - 1)), int(np.ceil(y0 + r + 1))
    sx = rng.uniform(0.7, 1.3)
    for py in range(iy0, iy1 + 1):
        for px in range(ix0, ix1 + 1):
            dx = (px - x0) * sx
            dy = (py - y0) / sx
            d = np.sqrt(dx * dx + dy * dy)
            if d <= r:
                # A little top light so chips read as stones, not dots.
                shade = 1.0 + 0.18 * (-(dy) / max(r, 1e-6)) - 0.12 * (d / r)
                c = chip_cols[kind[i]] * rng.uniform(0.9, 1.06) * shade
                # Worn chips: binder still coats part of most stones.
                cover = 0.42 + 0.45 * stain[py % SIZE, px % SIZE]
                img[py % SIZE, px % SIZE] = img[py % SIZE, px % SIZE] * cover + c * (1 - cover)

# ---- cracks (thin, dark) and tar crack-seal (wider, near black) -------
crack = np.zeros((SIZE, SIZE))
tar = np.zeros((SIZE, SIZE))


def walk(start, heading, steps, width, target, jitter, branch=0.012):
    x, y = start
    h = heading
    for _ in range(steps):
        h += rng.normal(0, jitter)
        x += np.cos(h)
        y += np.sin(h)
        w = width * rng.uniform(0.7, 1.2)
        for oy in range(-6, 7):
            for ox in range(-6, 7):
                d = np.hypot(ox, oy)
                if d <= w:
                    v = 1.0 - d / (w + 0.5)
                    px, py = int(x + ox) % SIZE, int(y + oy) % SIZE
                    target[py, px] = max(target[py, px], v)
        if rng.uniform() < branch:  # small branch
            walk((x, y), h + rng.choice([-1, 1]) * rng.uniform(0.6, 1.2),
                 int(rng.uniform(20, 70)), width * 0.7, target, jitter * 1.3)


for _ in range(6):
    walk((rng.uniform(0, SIZE), rng.uniform(0, SIZE)), rng.uniform(0, 2 * np.pi),
         int(rng.uniform(120, 320)), 0.7, crack, 0.28, 0.008)
# Crack-seal: gently wandering black lines (road crews pour tar along
# the long cracks), one along the tile and one across it.
walk((rng.uniform(0, SIZE), 0.0), np.pi * 0.5 + rng.normal(0, 0.2), 700, 3.6, tar, 0.04, 0.0)
walk((0.0, rng.uniform(0, SIZE)), rng.normal(0, 0.2), 420, 3.2, tar, 0.05, 0.0)

img *= (1.0 - 0.35 * crack)[..., None]
tar_col = np.array([0.055, 0.055, 0.06])
tar *= 0.8  # worn seal: some binder grey shows through
img = img * (1.0 - tar[..., None]) + tar_col * tar[..., None]

# ---- alpha: soft low-frequency noise for the big-scale shader work ----
macro = periodic_noise(180, 1024)
macro = np.clip((macro - 0.5) * 1.4 + 0.5, 0.0, 1.0)

img = np.clip(img, 0.0, 1.0)
out = np.dstack([img, macro])
os.makedirs(os.path.dirname(OUT), exist_ok=True)
Image.fromarray((out * 255).round().astype(np.uint8), "RGBA").save(OUT)
print("wrote", OUT, "rgb mean", img.reshape(-1, 3).mean(0).round(3),
      "a min/max", macro.min().round(2), macro.max().round(2))

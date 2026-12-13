#!/usr/bin/env python3
"""Make the two building textures for the AAA building look
(Hot Railed!!! buildings chunk). Our own art, made from numbers only.
Free tools: Python 3, numpy, Pillow. Re-running gives the same files.

assets/textures/facade_brick.png  (512 x 512, RGBA, read as plain numbers)
    16 courses of running-bond brick, 5 bricks a course. The shader tints
    it per building (red, dark, buff brick or stone block), so it holds
    no colour, only:
    R = brick tone: 0.5 average, each brick a little lighter or darker,
        fine grain, chipped corners
    G = mortar mask (1 = mortar joint, 0 = brick face)
    B = relief light: lit top edge of each brick, shadowed bottom edge,
        recessed (darker) mortar, darkest just under a brick
    A = one random number per brick (burnt / clinker bricks, hue shift)

assets/textures/facade_weather.png (512 x 512, RGBA, read as plain numbers)
    R = big soft grime blotches
    G = thin vertical rain streaks (dirt washed down the wall)
    B = fine grain (stucco, roof gravel)
    A = medium blotches (patched paint, damp, roof stains)
Every layer is periodic, so both tiles repeat with no seam.
"""
import os

import numpy as np
from PIL import Image

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT_DIR = os.path.join(ROOT, "assets", "textures")
SIZE = 512
rng = np.random.default_rng(1876)  # Malvern's founding year


def periodic_noise(min_px, max_px, sx=1.0, sy=1.0):
    """Smooth noise that tiles exactly. sx / sy stretch the noise: sy > 1
    makes it longer in y (streaks)."""
    f = np.fft.fftfreq(SIZE)
    fx, fy = np.meshgrid(f, f)
    r = np.sqrt((fx * sx) ** 2 + (fy * sy) ** 2)
    band = (r >= 1.0 / max_px) & (r <= 1.0 / min_px)
    amp = np.where(band, 1.0 / np.maximum(r, 1e-6), 0.0)
    phase = rng.uniform(0, 2 * np.pi, (SIZE, SIZE))
    n = np.real(np.fft.ifft2(amp * np.exp(1j * phase)))
    n -= n.min()
    n /= max(n.max(), 1e-9)
    return n


def smoothstep(e0, e1, x):
    t = np.clip((x - e0) / (e1 - e0), 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)


# ------------------------------------------------------------ brick tile
COURSES = 16
BRICKS = 5
MORTAR = 4.0  # px, joint width
yy, xx = np.mgrid[0:SIZE, 0:SIZE].astype(np.float64)
ch = SIZE / COURSES
bw = SIZE / BRICKS
course = np.floor(yy / ch).astype(int)
offset = np.where(course % 2 == 1, bw * 0.5, 0.0)
xs = (xx + offset) % SIZE
col = np.floor(xs / bw).astype(int) % BRICKS
in_y = yy - course * ch          # 0 at the top of the course (image row 0 = top)
in_x = xs - col * bw
dist_y = np.minimum(in_y, ch - in_y)
dist_x = np.minimum(in_x, bw - in_x)
half = MORTAR * 0.5
face = smoothstep(half - 0.6, half + 0.6, np.minimum(dist_y, dist_x))
mortar = 1.0 - face

brick_id = course * BRICKS + col
n_ids = COURSES * BRICKS
tone_per = rng.normal(0.5, 0.075, n_ids).clip(0.25, 0.75)
rand_per = rng.uniform(0.0, 1.0, n_ids)
grain = periodic_noise(2, 10)
blotch = periodic_noise(10, 60)
tone = tone_per[brick_id] + (grain - 0.5) * 0.10 + (blotch - 0.5) * 0.08
# Chipped corners: a few bricks lose a corner to the mortar colour.
chip = (dist_x < 9) & (dist_y < 7) & (rand_per[brick_id] > 0.82)
mortar = np.maximum(mortar, chip * smoothstep(0.3, 0.7, periodic_noise(3, 12)))
tone = np.where(mortar > 0.5, 0.5 + (grain - 0.5) * 0.15, tone)

# Relief: light from above. Top 3 px of a brick catch light, bottom 3 px
# fall into shade; mortar is recessed; the joint right under a brick is
# in that brick's shadow.
top_lit = smoothstep(half + 3.5, half, in_y) * face
bot_dark = smoothstep(ch - half - 3.5, ch - half, in_y) * face
relief = 0.80 + top_lit * 0.20 - bot_dark * 0.22
under = (in_y < MORTAR + 0.5)  # joint at the top of a course = under the brick above
mortar_shade = np.where(under, 0.34, 0.48)
relief = relief * face + mortar_shade * mortar
relief += (grain - 0.5) * 0.05

brick = np.stack([tone, mortar, relief, rand_per[brick_id]], axis=-1)
brick = (np.clip(brick, 0.0, 1.0) * 255.0 + 0.5).astype(np.uint8)
os.makedirs(OUT_DIR, exist_ok=True)
Image.fromarray(brick, "RGBA").save(os.path.join(OUT_DIR, "facade_brick.png"))

# ----------------------------------------------------------- weather tile
grime = periodic_noise(48, 512)
streak = periodic_noise(6, 48, sx=1.0, sy=10.0)  # long in y
streak = smoothstep(0.45, 0.85, streak)
streak *= 0.5 + 0.5 * periodic_noise(64, 512)
fine = periodic_noise(1.5, 6)
mid = periodic_noise(16, 128)
weather = np.stack([grime, streak, fine, mid], axis=-1)
weather = (np.clip(weather, 0.0, 1.0) * 255.0 + 0.5).astype(np.uint8)
Image.fromarray(weather, "RGBA").save(os.path.join(OUT_DIR, "facade_weather.png"))

print("wrote facade_brick.png mean", brick.reshape(-1, 4).mean(0).round(1),
      "facade_weather.png mean", weather.reshape(-1, 4).mean(0).round(1))

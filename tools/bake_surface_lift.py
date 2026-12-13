# Builds assets/surface_lift.png for blob_shadows.gd (graphics option B2).
#
# The roads (roads.glb) and sidewalks / curbs / verges (groundwork.glb)
# are drawn 0-0.5 m above the terrain heightmap, but only the terrain has
# collision. A ground shadow placed on the collision floor ends up under
# the road. This bakes, for every 4 m x 4 m cell of the 5 km x 5 km
# world, how far the TOP visible surface sits above the terrain:
#
#   pixel value v (8-bit): 0 = no road / sidewalk here (terrain is the top)
#                          v > 0: lift = v / 100 m (1 cm steps, max 2.55 m)
#
# Image col 0 = west (x = -2500), row 0 = north (z = -2500), the same
# layout as the heightmap. One-shot offline tool: python3 tools/bake_surface_lift.py
import numpy as np
import trimesh
from PIL import Image

TERRAIN_SIZE = 5000.0
ELEV_RANGE = 68.79
CELL = 4.0
N = int(TERRAIN_SIZE / CELL)  # 1250
STEP = 1.0  # m between sample points on each triangle

hm = np.asarray(Image.open("assets/malvern_heightmap_16bit.png")).astype(np.float64) / 65535.0
H, W = hm.shape


def terrain(x, z):
    gx = np.clip((x + TERRAIN_SIZE / 2) / TERRAIN_SIZE * (W - 1), 0, W - 1)
    gz = np.clip((z + TERRAIN_SIZE / 2) / TERRAIN_SIZE * (H - 1), 0, H - 1)
    x0 = gx.astype(int)
    z0 = gz.astype(int)
    x1 = np.minimum(x0 + 1, W - 1)
    z1 = np.minimum(z0 + 1, H - 1)
    fx = gx - x0
    fz = gz - z0
    top = hm[z0, x0] * (1 - fx) + hm[z0, x1] * fx
    bot = hm[z1, x0] * (1 - fx) + hm[z1, x1] * fx
    return (top * (1 - fz) + bot * fz) * ELEV_RANGE


lift = np.zeros((N, N), dtype=np.float64)
hit = np.zeros((N, N), dtype=bool)

for path in ["assets/roads.glb", "assets/groundwork.glb"]:
    geo = trimesh.load(path, force="scene").to_geometry()
    tris = np.asarray(geo.vertices)[np.asarray(geo.faces)]  # (T, 3, 3)
    # Points per triangle from its longest edge, so long road strips are
    # sampled densely enough.
    edge = np.max(np.linalg.norm(tris - np.roll(tris, 1, axis=1), axis=2), axis=1)
    k_all = np.clip(np.ceil(edge / STEP).astype(int), 1, 400)
    total = 0
    for k in np.unique(k_all):
        sel = tris[k_all == k]
        # Barycentric grid with k steps per side.
        ii, jj = np.meshgrid(np.arange(k + 1), np.arange(k + 1))
        m = (ii + jj) <= k
        a = (ii[m] / k)[None, :, None]
        b = (jj[m] / k)[None, :, None]
        p = sel[:, 0:1, :] * (1 - a - b) + sel[:, 1:2, :] * a + sel[:, 2:3, :] * b
        p = p.reshape(-1, 3)
        d = p[:, 1] - terrain(p[:, 0], p[:, 2])
        cx = np.clip(((p[:, 0] + TERRAIN_SIZE / 2) / CELL).astype(int), 0, N - 1)
        cz = np.clip(((p[:, 2] + TERRAIN_SIZE / 2) / CELL).astype(int), 0, N - 1)
        np.maximum.at(lift, (cz, cx), np.maximum(d, 0.0))
        hit[cz, cx] = True
        total += len(p)
    print(path, "triangles", len(tris), "samples", total)

v = np.where(hit, np.clip(np.round(lift * 100.0), 1, 255), 0).astype(np.uint8)
Image.fromarray(v, mode="L").save("assets/surface_lift.png")
covered = hit.sum()
print("cells with road/sidewalk:", covered, "of", N * N)
print("lift m percentiles (covered):", np.percentile(lift[hit], [10, 50, 90, 99]).round(3))

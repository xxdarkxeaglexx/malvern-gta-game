#!/usr/bin/env python3
"""Bake early-2000s style shading into the building vertex colours.

Hot Railed!!! graphics plan, change 1 (building shading).

What it does
------------
assets/buildings_kaykit_chunks.glb already carries a COLOR_0 vertex colour
on every building vertex (the brick / glass / trim tints, multiplied with
the shared citybits texture). This script multiplies that colour by a
baked shade factor, so the buildings look "pre-lit" the way PS2-era
open-world games did:

  1. Ground contact: walls get darker toward the ground (fake ambient
     occlusion), fading out over the first CONTACT_HEIGHT metres.
  2. Undersides: faces that point down (eaves, awnings, overhangs) are
     darker.
  3. Alleys: a wall that faces another building close by is darker, more
     so the deeper it sits below that neighbour's roof line.

Nothing else changes: same vertices, same triangles, same nodes, same
material, same file layout. The COLOR_0 data keeps its exact size, so
draw calls, triangle count and memory are all unchanged. The collision
mesh is left alone (it is never drawn).

The real-time sun still lights the buildings as before (shadows stay off,
no new lights). The bake only adds what the real-time light cannot do.

Run it ONCE on the original file (it refuses to run twice):
    python3 tools/bake_building_shading.py assets/buildings_kaykit_chunks.glb
To re-tune, restore the original first:
    git checkout ed692b5 -- assets/buildings_kaykit_chunks.glb

Free tools only: Python 3, numpy, Pillow.
"""
import json
import os
import struct
import sys

import numpy as np
from PIL import Image

GLB_MAGIC = 0x46546C67
CHUNK_JSON = 0x4E4F534A
CHUNK_BIN = 0x004E4942
BAKE_TAG = "hot_railed_building_shading"
BAKE_VERSION = "v1"

# World frame (must match main.gd): terrain 5000 x 5000 m centred on the
# origin, heights 0..68.79 m, heightmap row 0 = north (-Z).
TERRAIN_SIZE = 5000.0
ELEV_RANGE = 68.79
REPO_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
HEIGHTMAP = os.path.join(REPO_ROOT, "assets", "malvern_heightmap_16bit.png")

# Shade tuning (vertex colours are linear; 0.55 linear reads about 0.77
# on screen). Kept gentle on purpose: no wall goes below MIN_SHADE.
CONTACT_HEIGHT = 3.0   # m above the ground where contact darkening ends
CONTACT_DARK = 0.50    # shade right at the ground
UNDERSIDE_SHADE = 0.60 # faces pointing down (eaves, awnings)
ALLEY_DARK = 0.35      # how much a fully boxed-in wall darkens
ALLEY_STEPS = (2.5, 4.5, 7.0, 10.0)  # m in front of the wall to test
ALLEY_WEIGHTS = (0.4, 0.3, 0.2, 0.1)
ALLEY_CELL = 2.0       # m, roof-height grid cell
MIN_SHADE = 0.40


def read_glb(path):
    data = open(path, "rb").read()
    magic, version, _length = struct.unpack_from("<III", data, 0)
    if magic != GLB_MAGIC or version != 2:
        sys.exit("Not a glTF 2.0 binary: " + path)
    jlen, jtype = struct.unpack_from("<II", data, 12)
    if jtype != CHUNK_JSON:
        sys.exit("First GLB chunk is not JSON")
    gltf = json.loads(data[20:20 + jlen])
    boff = 20 + jlen
    blen, btype = struct.unpack_from("<II", data, boff)
    if btype != CHUNK_BIN:
        sys.exit("Second GLB chunk is not BIN")
    binary = bytearray(data[boff + 8:boff + 8 + blen])
    return gltf, binary


def write_glb(path, gltf, binary):
    jbytes = json.dumps(gltf, separators=(",", ":")).encode("utf-8")
    jbytes += b" " * ((4 - len(jbytes) % 4) % 4)
    bbytes = bytes(binary) + b"\x00" * ((4 - len(binary) % 4) % 4)
    total = 12 + 8 + len(jbytes) + 8 + len(bbytes)
    with open(path, "wb") as f:
        f.write(struct.pack("<III", GLB_MAGIC, 2, total))
        f.write(struct.pack("<II", len(jbytes), CHUNK_JSON))
        f.write(jbytes)
        f.write(struct.pack("<II", len(bbytes), CHUNK_BIN))
        f.write(bbytes)


COMP = {5126: (np.float32, 4), 5125: (np.uint32, 4), 5123: (np.uint16, 2), 5121: (np.uint8, 1)}
NCOMP = {"SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4}


def accessor_view(gltf, binary, index):
    """Return (numpy array view as a copy, byte offset, dtype) of an accessor."""
    acc = gltf["accessors"][index]
    view = gltf["bufferViews"][acc["bufferView"]]
    if view.get("byteStride") not in (None, 0):
        sys.exit("Interleaved buffer views are not supported")
    dtype, _size = COMP[acc["componentType"]]
    n = NCOMP[acc["type"]]
    off = view.get("byteOffset", 0) + acc.get("byteOffset", 0)
    arr = np.frombuffer(binary, dtype=dtype, count=acc["count"] * n, offset=off)
    return arr.reshape(acc["count"], n).copy(), off, dtype


def load_heights():
    img = np.array(Image.open(HEIGHTMAP)).astype(np.float64) / 65535.0 * ELEV_RANGE
    return img


def sample_height(hmap, x, z):
    """Bilinear ground height, same mapping as main.gd sample_height()."""
    h, w = hmap.shape
    gx = np.clip((x + TERRAIN_SIZE * 0.5) / TERRAIN_SIZE * (w - 1), 0, w - 1)
    gz = np.clip((z + TERRAIN_SIZE * 0.5) / TERRAIN_SIZE * (h - 1), 0, h - 1)
    x0 = np.floor(gx).astype(int)
    z0 = np.floor(gz).astype(int)
    x1 = np.minimum(x0 + 1, w - 1)
    z1 = np.minimum(z0 + 1, h - 1)
    fx = gx - x0
    fz = gz - z0
    top = hmap[z0, x0] * (1 - fx) + hmap[z0, x1] * fx
    bot = hmap[z1, x0] * (1 - fx) + hmap[z1, x1] * fx
    return top * (1 - fz) + bot * fz


def smoothstep(e0, e1, x):
    t = np.clip((x - e0) / (e1 - e0), 0.0, 1.0)
    return t * t * (3.0 - 2.0 * t)


def build_roof_grid(meshes):
    """Max roof height per ALLEY_CELL cell, from every up-facing triangle.

    Only cells whose centre lies inside a roof triangle are filled, so a
    turned building does not spill its roof past its own walls (a plain
    bounding-box fill made every turned building darken its own walls).
    """
    n = int(TERRAIN_SIZE / ALLEY_CELL) + 1
    grid = np.full((n, n), -1e9, dtype=np.float32)
    half = TERRAIN_SIZE * 0.5
    for pos, nrm, idx in meshes:
        tri = idx.reshape(-1, 3)
        up = (nrm[tri[:, 0], 1] + nrm[tri[:, 1], 1] + nrm[tri[:, 2], 1]) / 3.0 > 0.7
        for t in tri[up]:
            p = pos[t].astype(np.float64)
            ax, az = p[0, 0], p[0, 2]
            bx, bz = p[1, 0], p[1, 2]
            cx, cz = p[2, 0], p[2, 2]
            den = (bz - cz) * (ax - cx) + (cx - bx) * (az - cz)
            if abs(den) < 1e-9:
                continue
            i0 = max(int(np.floor((p[:, 0].min() + half) / ALLEY_CELL)), 0)
            i1 = min(int(np.floor((p[:, 0].max() + half) / ALLEY_CELL)), n - 1)
            k0 = max(int(np.floor((p[:, 2].min() + half) / ALLEY_CELL)), 0)
            k1 = min(int(np.floor((p[:, 2].max() + half) / ALLEY_CELL)), n - 1)
            if i1 < i0 or k1 < k0:
                continue
            ii, kk = np.meshgrid(np.arange(i0, i1 + 1), np.arange(k0, k1 + 1))
            px = (ii + 0.5) * ALLEY_CELL - half
            pz = (kk + 0.5) * ALLEY_CELL - half
            w0 = ((bz - cz) * (px - cx) + (cx - bx) * (pz - cz)) / den
            w1 = ((cz - az) * (px - cx) + (ax - cx) * (pz - cz)) / den
            w2 = 1.0 - w0 - w1
            inside = (w0 >= 0) & (w1 >= 0) & (w2 >= 0)
            if not inside.any():
                continue
            top = np.float32(p[:, 1].max())
            sub = grid[k0:k1 + 1, i0:i1 + 1]
            sub[inside] = np.maximum(sub[inside], top)
    return grid


def grid_lookup(grid, x, z):
    n = grid.shape[0]
    i = np.clip(((x + TERRAIN_SIZE * 0.5) / ALLEY_CELL).astype(int), 0, n - 1)
    k = np.clip(((z + TERRAIN_SIZE * 0.5) / ALLEY_CELL).astype(int), 0, n - 1)
    return grid[k, i]


def shade_factors(pos, nrm, hmap, grid):
    x, y, z = pos[:, 0].astype(np.float64), pos[:, 1].astype(np.float64), pos[:, 2].astype(np.float64)
    ground = sample_height(hmap, x, z)
    above = y - ground
    # 1. Ground contact.
    shade = CONTACT_DARK + (1.0 - CONTACT_DARK) * smoothstep(0.0, CONTACT_HEIGHT, above)
    # 2. Undersides.
    ny = nrm[:, 1]
    shade = np.where(ny < -0.5, shade * UNDERSIDE_SHADE, shade)
    # 3. Alleys: walls only (mostly horizontal normals).
    wall = np.abs(ny) < 0.5
    hx = nrm[:, 0].astype(np.float64)
    hz = nrm[:, 2].astype(np.float64)
    hl = np.sqrt(hx * hx + hz * hz)
    hl = np.where(hl < 1e-6, 1.0, hl)
    hx /= hl
    hz /= hl
    occ = np.zeros_like(x)
    for dist, wgt in zip(ALLEY_STEPS, ALLEY_WEIGHTS):
        roof = grid_lookup(grid, x + hx * dist, z + hz * dist)
        # How far the neighbour's roof rises above this vertex (0..1 over 6 m).
        rise = np.clip((roof - y) / 6.0, 0.0, 1.0)
        occ += wgt * rise
    shade = np.where(wall, shade * (1.0 - ALLEY_DARK * occ), shade)
    return np.clip(shade, MIN_SHADE, 1.0)


def main():
    if len(sys.argv) != 2:
        sys.exit("usage: bake_building_shading.py assets/buildings_kaykit_chunks.glb")
    path = sys.argv[1]
    gltf, binary = read_glb(path)
    extras = gltf.setdefault("asset", {}).setdefault("extras", {})
    if extras.get(BAKE_TAG):
        sys.exit("Already baked (%s). Restore the original file first." % extras[BAKE_TAG])

    hmap = load_heights()
    visual = []  # (mesh name, primitive)
    for mesh in gltf["meshes"]:
        if mesh.get("name") == "BuildingsCollision":
            continue
        for prim in mesh["primitives"]:
            visual.append((mesh.get("name"), prim))
    # The nodes carry no transform (checked below), so positions are world.
    for node in gltf["nodes"]:
        for key in ("matrix", "translation", "rotation", "scale"):
            if key in node:
                sys.exit("Node %s has a transform; this script expects none" % node.get("name"))

    loaded = []
    for name, prim in visual:
        attrs = prim["attributes"]
        pos, _, _ = accessor_view(gltf, binary, attrs["POSITION"])
        nrm, _, _ = accessor_view(gltf, binary, attrs["NORMAL"])
        idx, _, _ = accessor_view(gltf, binary, prim["indices"])
        loaded.append((name, prim, pos, nrm, idx.reshape(-1)))

    grid = build_roof_grid([(p, n, i) for _, _, p, n, i in loaded])

    total = 0
    for name, prim, pos, nrm, _idx in loaded:
        col_index = prim["attributes"]["COLOR_0"]
        col, off, dtype = accessor_view(gltf, binary, col_index)
        if dtype != np.float32:
            sys.exit("COLOR_0 of %s is not float; not supported" % name)
        f = shade_factors(pos, nrm, hmap, grid).astype(np.float32)
        col[:, 0:3] *= f[:, None]
        binary[off:off + col.nbytes] = col.astype(np.float32).tobytes()
        total += len(f)
        print("%-22s verts=%7d shade min=%.2f mean=%.3f  <0.8: %4.1f%%" % (
            name, len(f), f.min(), f.mean(), 100.0 * (f < 0.8).mean()))

    extras[BAKE_TAG] = BAKE_VERSION
    write_glb(path, gltf, binary)
    print("Baked %d building vertices into %s" % (total, path))


if __name__ == "__main__":
    main()

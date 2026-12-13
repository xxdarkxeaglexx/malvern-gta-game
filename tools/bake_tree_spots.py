#!/usr/bin/env python3
"""AAA trees chunk: move the street trees out of assets/groundwork.glb.

The old trees were baked into the groundwork mesh as tiny vertex-coloured
lumps: a brown 5-quad trunk (colour 0.32, 0.23, 0.15, 2.3 m tall) and a
10-quad green canopy box (one of three greens). trees.gd now draws far
better trees with MultiMeshInstance3D, so this tool:
  1. finds every old tree (its trunk foot = the spot, its canopy green =
     a look hint) and writes them to assets/tree_spots.json as
     [x, y, z, green_index] rounded to centimetres;
  2. drops every triangle whose three corners are a tree colour from the
     groundwork index lists (sidewalks, curbs and everything else stay).
Re-running finds no trees, keeps the existing tree_spots.json and changes
nothing. Free tools: Python 3 + numpy."""
import json
import os
import struct

import numpy as np

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PATH = os.path.join(ROOT, "assets", "groundwork.glb")
SPOTS = os.path.join(ROOT, "assets", "tree_spots.json")
TRUNK = np.array([0.32, 0.23, 0.15])
GREENS = [np.array([0.20, 0.38, 0.18]), np.array([0.14, 0.30, 0.20]), np.array([0.16, 0.34, 0.16])]

data = open(PATH, "rb").read()
jlen = struct.unpack("<I", data[12:16])[0]
gltf = json.loads(data[20:20 + jlen])
boff = 20 + jlen
blen = struct.unpack("<I", data[boff:boff + 4])[0]
binbuf = bytearray(data[boff + 8:boff + 8 + blen])

NCOMP = {"SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4}
DT = {5126: np.float32, 5125: np.uint32, 5123: np.uint16, 5121: np.uint8}


def read_acc(i):
    a = gltf["accessors"][i]
    bv = gltf["bufferViews"][a["bufferView"]]
    n = NCOMP[a["type"]]
    dt = DT[a["componentType"]]
    assert bv.get("byteStride", 0) in (0, n * np.dtype(dt).itemsize)
    off = bv.get("byteOffset", 0) + a.get("byteOffset", 0)
    arr = np.frombuffer(bytes(binbuf), dtype=dt, count=a["count"] * n, offset=off).reshape(-1, n)
    return arr, off, a


def colours(prim):
    col, _, ca = read_acc(prim["attributes"]["COLOR_0"])
    c = col[:, :3].astype(np.float64)
    if ca["componentType"] == 5121:
        c /= 255.0
    elif ca["componentType"] == 5123:
        c /= 65535.0
    return c


spots = []
removed = 0
kept = 0
for mesh in gltf["meshes"]:
    for prim in mesh["primitives"]:
        c = colours(prim)
        pos = read_acc(prim["attributes"]["POSITION"])[0].astype(np.float64)
        is_trunk = np.all(np.abs(c - TRUNK) < 0.006, axis=1)
        green_id = np.full(len(c), -1)
        for gi, g in enumerate(GREENS):
            green_id[np.all(np.abs(c - g) < 0.006, axis=1)] = gi
        is_tree = is_trunk | (green_id >= 0)
        idx, ioff, ia = read_acc(prim["indices"])
        tri = idx.reshape(-1, 3)
        drop = is_tree[tri].all(axis=1)
        live = np.unique(tri[drop].reshape(-1))
        # One tree per trunk: trunk corners within 0.6 m (a trunk is 0.34 m wide).
        trees = []
        for v in pos[np.intersect1d(live, np.nonzero(is_trunk)[0])]:
            for t in trees:
                if abs(t[0] - v[0]) < 0.6 and abs(t[2] - v[2]) < 0.6:
                    t[1] = min(t[1], v[1])
                    break
            else:
                trees.append([v[0], v[1], v[2], 0])
        # Canopy green: the most common green within 2 m of the trunk.
        live_green = np.intersect1d(live, np.nonzero(green_id >= 0)[0])
        for t in trees:
            near = live_green[np.hypot(pos[live_green, 0] - t[0], pos[live_green, 2] - t[2]) < 2.0]
            if len(near):
                t[3] = int(np.bincount(green_id[near], minlength=3).argmax())
        spots += trees
        keep = tri[~drop].reshape(-1)
        removed += int(drop.sum())
        kept += len(keep) // 3
        raw = keep.astype(idx.dtype).tobytes()
        binbuf[ioff:ioff + len(raw)] = raw
        ia["count"] = int(len(keep))

if not spots:
    print("groundwork: no old trees left, tree_spots.json kept as it is")
    raise SystemExit(0)

spots.sort(key=lambda t: (round(t[2], 2), round(t[0], 2)))
out_spots = [[round(float(t[0]), 2), round(float(t[1]), 2), round(float(t[2]), 2), int(t[3])] for t in spots]
with open(SPOTS, "w") as f:
    json.dump({"note": "Street tree spots from the old groundwork trees: [x, ground_y, z, green 0-2]",
               "trees": out_spots}, f, separators=(",", ":"))
    f.write("\n")

js = json.dumps(gltf, separators=(",", ":")).encode()
while len(js) % 4:
    js += b" "
out = bytearray()
out += struct.pack("<III", 0x46546C67, 2, 12 + 8 + len(js) + 8 + len(binbuf))
out += struct.pack("<II", len(js), 0x4E4F534A) + js
out += struct.pack("<II", len(binbuf), 0x004E4942) + bytes(binbuf)
open(PATH, "wb").write(out)
print("groundwork: %d trees moved to tree_spots.json, removed %d tree triangles, kept %d" % (
    len(out_spots), removed, kept))

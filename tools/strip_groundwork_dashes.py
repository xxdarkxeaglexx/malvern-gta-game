#!/usr/bin/env python3
"""Lane paint chunk: take the raised yellow centre-dash blocks out of
assets/groundwork.glb. The road shader (road_asphalt.gdshader) now paints
the centre lines flat on every road, so the old blocks would double up
downtown. Only triangles whose three corners are that exact dash yellow
(vertex colour 0.80, 0.65, 0.25) are dropped from the index lists;
sidewalks, curbs, trees and everything else stay as they are.
Re-running finds no dash triangles and changes nothing.
Free tools: Python 3 + numpy."""
import json
import os
import struct

import numpy as np

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PATH = os.path.join(ROOT, "assets", "groundwork.glb")
DASH = np.array([0.80, 0.65, 0.25])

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


removed = 0
kept = 0
for mesh in gltf["meshes"]:
    for prim in mesh["primitives"]:
        col, _, ca = read_acc(prim["attributes"]["COLOR_0"])
        c = col[:, :3].astype(np.float64)
        if ca["componentType"] == 5121:
            c /= 255.0
        elif ca["componentType"] == 5123:
            c /= 65535.0
        is_dash = np.all(np.abs(c - DASH) < 0.02, axis=1)
        idx, ioff, ia = read_acc(prim["indices"])
        tri = idx.reshape(-1, 3)
        drop = is_dash[tri].all(axis=1)
        keep = tri[~drop].reshape(-1)
        removed += int(drop.sum())
        kept += len(keep) // 3
        # Write the kept indices in place (same component type) and shrink the count.
        raw = keep.astype(idx.dtype).tobytes()
        binbuf[ioff:ioff + len(raw)] = raw
        ia["count"] = int(len(keep))

js = json.dumps(gltf, separators=(",", ":")).encode()
while len(js) % 4:
    js += b" "
out = bytearray()
out += struct.pack("<III", 0x46546C67, 2, 12 + 8 + len(js) + 8 + len(binbuf))
out += struct.pack("<II", len(js), 0x4E4F534A) + js
out += struct.pack("<II", len(binbuf), 0x004E4942) + bytes(binbuf)
open(PATH, "wb").write(out)
print("groundwork: removed %d dash triangles, kept %d" % (removed, kept))

#!/usr/bin/env python3
"""Curbs + sidewalks chunk: write surface coordinates into
assets/groundwork.glb so sidewalk_concrete.gdshader can draw concrete
slabs with joints and sharp curbs.

groundwork.glb is made of separate quads (4 own corners, 2 triangles).
For each quad this writes:
  TEXCOORD_0 = metres on the surface:
      sidewalk tops: (along the sidewalk, across it), measured from the
                     world origin so joints line up between quads;
      curb faces:    (along the curb, height above the curb's foot).
  TEXCOORD_1 = (kind, size): kind 0 = anything else (left as it was),
      1 = sidewalk top, 2 = curb face; size = curb height in metres.
A sidewalk top is a quad facing up with a light grey vertex colour; a
curb face is an upright quad with the dark grey curb colour (0.28).
Positions, colours, triangles and the material are not touched.
Re-running gives the same file. Free tools: Python 3 + numpy."""
import json
import os
import struct

import numpy as np

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PATH = os.path.join(ROOT, "assets", "groundwork.glb")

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
    return np.frombuffer(bytes(binbuf), dtype=dt, count=a["count"] * n, offset=off).reshape(-1, n)


def put(prim, arr, key):
    raw = arr.astype("<f4").tobytes()
    n = len(arr)
    if key in prim["attributes"]:
        a = gltf["accessors"][prim["attributes"][key]]
        bv = gltf["bufferViews"][a["bufferView"]]
        if a["type"] == "VEC2" and a["componentType"] == 5126 and a["count"] == n \
                and bv.get("byteStride", 0) in (0, 8):
            off = bv.get("byteOffset", 0) + a.get("byteOffset", 0)
            binbuf[off:off + len(raw)] = raw
            a["min"] = arr.min(0).tolist()
            a["max"] = arr.max(0).tolist()
            return
    while len(binbuf) % 4:
        binbuf.append(0)
    gltf["bufferViews"].append({"buffer": 0, "byteOffset": len(binbuf), "byteLength": len(raw)})
    binbuf.extend(raw)
    gltf["accessors"].append({"bufferView": len(gltf["bufferViews"]) - 1, "componentType": 5126,
                              "count": n, "type": "VEC2",
                              "min": arr.min(0).tolist(), "max": arr.max(0).tolist()})
    prim["attributes"][key] = len(gltf["accessors"]) - 1


counts = [0, 0, 0]
for mesh in gltf["meshes"]:
    prim = mesh["primitives"][0]
    P = read_acc(prim["attributes"]["POSITION"]).astype(np.float64)
    N = read_acc(prim["attributes"]["NORMAL"]).astype(np.float64)
    C = read_acc(prim["attributes"]["COLOR_0"]).astype(np.float64)[:, :3]
    n = len(P)
    uv0 = np.zeros((n, 2), dtype=np.float32)
    uv1 = np.zeros((n, 2), dtype=np.float32)
    for q in range(0, n - 3, 4):
        v = P[q:q + 4]
        nrm = N[q]
        col = C[q]
        grey = abs(col[0] - col[2]) < 0.04 and abs(col[0] - col[1]) < 0.03
        # Longest horizontal edge of the quad = its "along" direction.
        best = None
        for a, b in ((0, 1), (1, 2), (2, 3), (3, 0)):
            e = v[b] - v[a]
            h = np.array([e[0], e[2]])
            ln = np.linalg.norm(h)
            if best is None or ln > best[0]:
                best = (ln, h / max(ln, 1e-9))
        d = best[1]
        perp = np.array([-d[1], d[0]])
        xz = v[:, [0, 2]]
        if abs(nrm[1]) > 0.7 and grey and 0.40 <= col[0] <= 0.62:
            kind = 1
            uv0[q:q + 4, 0] = xz @ d
            uv0[q:q + 4, 1] = xz @ perp
            size = 0.0
        elif abs(nrm[1]) < 0.3 and grey and abs(col[0] - 0.28) < 0.02:
            kind = 2
            foot = v[:, 1].min()
            uv0[q:q + 4, 0] = xz @ d
            uv0[q:q + 4, 1] = v[:, 1] - foot
            size = v[:, 1].max() - foot
        else:
            kind = 0
            size = 0.0
        uv1[q:q + 4, 0] = kind
        uv1[q:q + 4, 1] = size
        counts[kind] += 1
    put(prim, uv0, "TEXCOORD_0")
    put(prim, uv1, "TEXCOORD_1")

while len(binbuf) % 4:
    binbuf.append(0)
gltf["buffers"][0]["byteLength"] = len(binbuf)
js = json.dumps(gltf, separators=(",", ":")).encode()
while len(js) % 4:
    js += b" "
out = bytearray()
out += struct.pack("<III", 0x46546C67, 2, 12 + 8 + len(js) + 8 + len(binbuf))
out += struct.pack("<II", len(js), 0x4E4F534A) + js
out += struct.pack("<II", len(binbuf), 0x004E4942) + bytes(binbuf)
open(PATH, "wb").write(out)
print("groundwork quads: other=%d sidewalk_tops=%d curb_faces=%d" % tuple(counts))

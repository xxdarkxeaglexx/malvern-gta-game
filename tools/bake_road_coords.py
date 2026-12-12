#!/usr/bin/env python3
"""AAA asphalt chunk: write road coordinates into assets/roads.glb so the
road shader (road_asphalt.gdshader) knows where it is on the road.

roads.glb is 995 ribbons. Each cross-section is a vertex pair (even =
one edge, odd = the other edge) and each quad joins pair k to pair k+1.
The old TEXCOORD_0 was (0, 1) on every vertex (unused). This writes:
  TEXCOORD_0 = (side, along): side 0 on one edge, 1 on the other;
               along = metres along the ribbon from its start.
  TEXCOORD_1 = (width, end): road width in metres; metres to the
               nearer end of the ribbon (marks fade out where roads meet).
Positions, triangles and the material are not touched. Done offline so
Godot's importer (which may re-order vertices when it makes normals)
carries the numbers through. Re-running gives the same file.
Free tools: Python 3 + numpy."""
import json
import os
import struct
import sys

import numpy as np

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
PATH = os.path.join(ROOT, "assets", "roads.glb")

data = open(PATH, "rb").read()
magic, version, _total = struct.unpack("<III", data[:12])
assert magic == 0x46546C67 and version == 2, "not a glTF 2 binary"
jlen, jtype = struct.unpack("<II", data[12:20])
assert jtype == 0x4E4F534A
gltf = json.loads(data[20:20 + jlen])
boff = 20 + jlen
blen, btype = struct.unpack("<II", data[boff:boff + 8])
assert btype == 0x004E4942
binbuf = bytearray(data[boff + 8:boff + 8 + blen])

prim = gltf["meshes"][0]["primitives"][0]
assert len(gltf["meshes"]) == 1 and len(gltf["meshes"][0]["primitives"]) == 1


def read_acc(i):
    a = gltf["accessors"][i]
    bv = gltf["bufferViews"][a["bufferView"]]
    n = {"SCALAR": 1, "VEC2": 2, "VEC3": 3}[a["type"]]
    dt = {5126: np.float32, 5125: np.uint32, 5123: np.uint16}[a["componentType"]]
    off = bv.get("byteOffset", 0) + a.get("byteOffset", 0)
    assert bv.get("byteStride", 0) in (0, n * np.dtype(dt).itemsize)
    return np.frombuffer(bytes(binbuf), dtype=dt, count=a["count"] * n, offset=off).reshape(-1, n)


P = read_acc(prim["attributes"]["POSITION"]).astype(np.float64)
I = read_acc(prim["indices"]).reshape(-1, 3).astype(np.int64)
n = len(P)
assert n % 2 == 0
pairs = n // 2
lo = I.min(1) // 2
hi = I.max(1) // 2
assert np.all(hi - lo == 1), "triangles do not follow the ribbon pattern"
linked = np.zeros(pairs, dtype=bool)
linked[lo] = True

mid = (P[0::2] + P[1::2]) * 0.5
width = np.linalg.norm(P[0::2] - P[1::2], axis=1)
along = np.zeros(pairs)
end = np.zeros(pairs)
strips = 0
k = 0
while k < pairs:
    e = k
    while e < pairs - 1 and linked[e]:
        e += 1
    seg = np.linalg.norm(np.diff(mid[k:e + 1], axis=0), axis=1)
    a = np.concatenate([[0.0], np.cumsum(seg)])
    along[k:e + 1] = a
    end[k:e + 1] = np.minimum(a, a[-1] - a)
    strips += 1
    k = e + 1

uv0 = np.zeros((n, 2), dtype=np.float32)
uv0[0::2, 0] = 0.0
uv0[1::2, 0] = 1.0
uv0[0::2, 1] = along
uv0[1::2, 1] = along
uv1 = np.zeros((n, 2), dtype=np.float32)
uv1[0::2, 0] = width
uv1[1::2, 0] = width
uv1[0::2, 1] = end
uv1[1::2, 1] = end


def put(arr, key):
    """Overwrite an existing VEC2 float accessor, or append a new one."""
    raw = arr.astype("<f4").tobytes()
    if key in prim["attributes"]:
        a = gltf["accessors"][prim["attributes"][key]]
        bv = gltf["bufferViews"][a["bufferView"]]
        if (a["type"] == "VEC2" and a["componentType"] == 5126 and a["count"] == n
                and bv.get("byteStride", 0) in (0, 8)):
            off = bv.get("byteOffset", 0) + a.get("byteOffset", 0)
            binbuf[off:off + len(raw)] = raw
            a["min"] = arr.min(0).tolist()
            a["max"] = arr.max(0).tolist()
            return
    while len(binbuf) % 4:
        binbuf.append(0)
    gltf["bufferViews"].append({"buffer": 0, "byteOffset": len(binbuf), "byteLength": len(raw)})
    binbuf.extend(raw)
    gltf["accessors"].append({
        "bufferView": len(gltf["bufferViews"]) - 1, "componentType": 5126,
        "count": n, "type": "VEC2",
        "min": arr.min(0).tolist(), "max": arr.max(0).tolist()})
    prim["attributes"][key] = len(gltf["accessors"]) - 1


put(uv0, "TEXCOORD_0")
put(uv1, "TEXCOORD_1")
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
print("wrote %s: verts=%d ribbons=%d width %.1f..%.1f m, longest %.0f m" % (
    PATH, n, strips, width.min(), width.max(), along.max()))
sys.exit(0)

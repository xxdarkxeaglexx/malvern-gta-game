#!/usr/bin/env python3
"""Bake facade data into the building mesh for the AAA building look.

Hot Railed!!! buildings chunk (world graphics, step 1: buildings).

assets/buildings_kaykit_chunks.glb has no per-building or per-window
information: every wall is the same white atlas cell, every window is
the same dark-blue dot of the atlas. building_facade.gdshader needs two
small extras, and this script bakes them into the file:

  1. COLOR_0 alpha (was always 1.0, never used):
       - wall / roof / trim vertices: a "style" number 0..1, the same for
         every vertex of one building. A building = KayKit tile pieces
         that touch each other (pieces joined by shared corners, then
         pieces whose footprints touch within GROUP_GAP). The shader
         turns the number into red brick, dark brick, buff brick,
         painted stucco or stone block.
       - glass vertices: a random number 0..1 per window (lit or dark at
         night, blinds, curtains, frame colour). Big ground-floor
         shop windows get 0.5..1.0, ordinary windows 0..0.5.
  2. TEXCOORD_1 (UV2, new): for glass vertices, where the vertex sits
     inside its own window, 0..1 across and 0..1 up, so the shader can
     draw frames, glazing bars, a sill shadow and blinds. Every other
     vertex gets (0, 0).

Nothing else changes: same vertices, same triangles, same nodes, same
material. Draw calls stay the same. The RGB vertex colours (baked
shading) are untouched. The collision mesh is left alone.

Run it ONCE (it refuses to run twice):
    python3 tools/bake_facade_coords.py assets/buildings_kaykit_chunks.glb

Free tools only: Python 3, numpy.
"""
import json
import struct
import sys

import numpy as np

GLB_MAGIC = 0x46546C67
CHUNK_JSON = 0x4E4F534A
CHUNK_BIN = 0x004E4942
BAKE_TAG = "hot_railed_facade_coords"
BAKE_VERSION = "v1"

GLASS_MAX = 0.26      # glass vertex colours are dark (max channel <= ~0.17)
GLASS_BLUE = 0.03     # ... and bluish (blue > red + this)
SHOP_WIDTH = 2.2      # m, a window at least this wide is a shop window
SHOP_HEIGHT = 2.4     # m, ... or at least this tall
GROUP_GAP = 0.3       # m, tile pieces this close belong to one building

COMP = {5126: (np.float32, 4), 5125: (np.uint32, 4), 5123: (np.uint16, 2), 5121: (np.uint8, 1)}
NCOMP = {"SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4}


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


def accessor_view(gltf, binary, index):
    """Return (copy of the accessor as a numpy array, byte offset, dtype)."""
    acc = gltf["accessors"][index]
    view = gltf["bufferViews"][acc["bufferView"]]
    if view.get("byteStride") not in (None, 0):
        sys.exit("Interleaved buffer views are not supported")
    dtype, _size = COMP[acc["componentType"]]
    n = NCOMP[acc["type"]]
    off = view.get("byteOffset", 0) + acc.get("byteOffset", 0)
    arr = np.frombuffer(binary, dtype=dtype, count=acc["count"] * n, offset=off)
    return arr.reshape(acc["count"], n).copy(), off, dtype


def hash01(a, b):
    """Repeatable 0..1 number from two integers (no Python hash seed)."""
    h = (int(a) * 73856093) ^ (int(b) * 19349663) ^ 0x5BD1E995
    h = (h ^ (h >> 13)) * 0x5BD1E995 & 0xFFFFFFFF
    h ^= h >> 15
    return (h & 0xFFFFFF) / float(0x1000000)


class UnionFind:
    def __init__(self, n):
        self.p = np.arange(n)

    def find(self, i):
        p = self.p
        root = i
        while p[root] != root:
            root = p[root]
        while p[i] != root:
            p[i], i = root, p[i]
        return root

    def union(self, a, b):
        ra, rb = self.find(a), self.find(b)
        if ra != rb:
            self.p[ra] = rb


def piece_labels(pos, idx):
    """Label every vertex with its tile piece: vertices joined by
    triangles, or sitting on the same 1 cm spot, are one piece."""
    key = np.round(pos * 100.0).astype(np.int64)
    _, inv = np.unique(key, axis=0, return_inverse=True)
    inv = inv.ravel()
    tris = idx.reshape(-1, 3)
    uf = UnionFind(int(inv.max()) + 1)
    for a, b, c in inv[tris]:
        uf.union(a, b)
        uf.union(b, c)
    roots = np.array([uf.find(i) for i in range(len(uf.p))])
    _, lab = np.unique(roots[inv], return_inverse=True)
    return lab.ravel()


def group_pieces(boxes):
    """Join pieces whose x/z footprints (axis boxes) touch within
    GROUP_GAP into buildings. boxes: (n, 4) min x, max x, min z, max z.
    Returns a building number per piece."""
    n = len(boxes)
    uf = UnionFind(n)
    g = GROUP_GAP
    for i in range(n):
        hit = np.where((boxes[:, 0] <= boxes[i, 1] + g) & (boxes[:, 1] >= boxes[i, 0] - g) &
                       (boxes[:, 2] <= boxes[i, 3] + g) & (boxes[:, 3] >= boxes[i, 2] - g))[0]
        for j in hit:
            uf.union(i, j)
    roots = np.array([uf.find(i) for i in range(n)])
    _, lab = np.unique(roots, return_inverse=True)
    return lab.ravel()


def window_frames(pos, nrm, idx, glass):
    """Group glass triangles into windows (triangles sharing a vertex or a
    1 cm corner) and give each glass vertex its 0..1 place inside its
    window. Returns (uv2 for every vertex, window id per vertex (-1 = not
    glass), list of (width, height, top_y, centre))."""
    tris = idx.reshape(-1, 3)
    gt = np.where(glass[tris].all(axis=1))[0]
    uv2 = np.zeros((len(pos), 2), dtype=np.float32)
    win = np.full(len(pos), -1, dtype=np.int64)
    if len(gt) == 0:
        return uv2, win, []
    uf = UnionFind(len(gt))
    first = {}
    for k, t in enumerate(gt):
        for v in tris[t]:
            key = tuple(np.round(pos[v] * 100.0).astype(np.int64))
            if key in first:
                uf.union(k, first[key])
            else:
                first[key] = k
    groups = {}
    for k, t in enumerate(gt):
        groups.setdefault(uf.find(k), []).append(t)
    info = []
    for wid, ts in enumerate(groups.values()):
        verts = np.unique(tris[ts].ravel())
        n = nrm[verts].mean(axis=0)
        n[1] = 0.0
        ln = np.linalg.norm(n)
        if ln < 1e-4:
            n = np.array([0.0, 0.0, 1.0])
        else:
            n = n / ln
        # Right-hand direction along the wall when looking AT the window
        # (from outside, against the normal): up x normal.
        right = np.array([n[2], 0.0, -n[0]])
        p = pos[verts].astype(np.float64)
        s = p @ right
        y = p[:, 1]
        s0, s1, y0, y1 = s.min(), s.max(), y.min(), y.max()
        w = max(s1 - s0, 1e-3)
        h = max(y1 - y0, 1e-3)
        uv2[verts, 0] = (s - s0) / w
        uv2[verts, 1] = (y - y0) / h
        win[verts] = wid
        info.append((w, h, y1, p.mean(axis=0)))
    return uv2, win, info


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    path = sys.argv[1]
    gltf, binary = read_glb(path)
    extras = gltf.setdefault("asset", {}).setdefault("extras", {})
    if extras.get(BAKE_TAG):
        sys.exit("Already baked (%s=%s). Restore the original GLB first." % (BAKE_TAG, extras[BAKE_TAG]))

    meshes = [m for m in gltf["meshes"] if m.get("name") != "BuildingsCollision"]
    # Pass 1: tile pieces of every chunk, then buildings across chunks.
    piece_of = []
    boxes = []
    for mesh in meshes:
        prim = mesh["primitives"][0]
        pos, _, _ = accessor_view(gltf, binary, prim["attributes"]["POSITION"])
        idx, _, _ = accessor_view(gltf, binary, prim["indices"])
        lab = piece_labels(pos, idx.ravel())
        base = len(boxes)
        for k in range(int(lab.max()) + 1):
            q = pos[lab == k]
            boxes.append((q[:, 0].min(), q[:, 0].max(), q[:, 2].min(), q[:, 2].max()))
        piece_of.append(lab + base)
    boxes = np.array(boxes, dtype=np.float64)
    building = group_pieces(boxes)
    nb = int(building.max()) + 1
    styles = np.zeros(nb)
    for bi in range(nb):
        bb = boxes[building == bi]
        styles[bi] = hash01(round(bb[:, 0].min() * 10), round(bb[:, 2].min() * 10))
    print("tile pieces:", len(boxes), "buildings:", nb)

    total_v = total_glass = total_win = total_shop = 0
    for mi, mesh in enumerate(meshes):
        for prim in mesh["primitives"][:1]:
            attrs = prim["attributes"]
            if "TEXCOORD_1" in attrs:
                sys.exit("Mesh %s already has TEXCOORD_1" % mesh.get("name"))
            pos, _, _ = accessor_view(gltf, binary, attrs["POSITION"])
            nrm, _, _ = accessor_view(gltf, binary, attrs["NORMAL"])
            idx, _, _ = accessor_view(gltf, binary, prim["indices"])
            col_acc = gltf["accessors"][attrs["COLOR_0"]]
            if col_acc["componentType"] != 5126 or col_acc["type"] != "VEC4":
                sys.exit("COLOR_0 is not float RGBA in %s" % mesh.get("name"))
            col, coff, _ = accessor_view(gltf, binary, attrs["COLOR_0"])

            glass = (col[:, :3].max(axis=1) < GLASS_MAX) & (col[:, 2] > col[:, 0] + GLASS_BLUE)
            alpha = styles[building[piece_of[mi]]].astype(np.float32)

            uv2, win, info = window_frames(pos, nrm, idx.ravel(), glass)
            for wid, (w, h, top, c) in enumerate(info):
                r = hash01(round(c[0] * 10) + 7919, round(c[2] * 10) + round(c[1] * 10) * 131)
                shop = w >= SHOP_WIDTH or h >= SHOP_HEIGHT
                total_shop += int(shop)
                alpha[win == wid] = 0.5 + 0.5 * r if shop else 0.5 * r
            col[:, 3] = alpha
            binary[coff:coff + col.nbytes] = col.astype(np.float32).tobytes()

            # New TEXCOORD_1 accessor at the end of the binary chunk.
            pad = (4 - len(binary) % 4) % 4
            binary += b"\x00" * pad
            boff = len(binary)
            binary += uv2.astype(np.float32).tobytes()
            gltf["bufferViews"].append({"buffer": 0, "byteOffset": boff, "byteLength": uv2.nbytes, "target": 34962})
            gltf["accessors"].append({
                "bufferView": len(gltf["bufferViews"]) - 1, "componentType": 5126,
                "count": len(uv2), "type": "VEC2",
                "min": [float(uv2[:, 0].min()), float(uv2[:, 1].min())],
                "max": [float(uv2[:, 0].max()), float(uv2[:, 1].max())]})
            attrs["TEXCOORD_1"] = len(gltf["accessors"]) - 1

            total_v += len(pos)
            total_glass += int(glass.sum())
            total_win += len(info)
            print("%-22s verts=%6d glass=%5d windows=%4d" % (mesh.get("name"), len(pos), glass.sum(), len(info)))

    gltf["buffers"][0]["byteLength"] = len(binary) + (4 - len(binary) % 4) % 4
    extras[BAKE_TAG] = BAKE_VERSION
    write_glb(path, gltf, binary)
    print("done: verts=%d glass_verts=%d windows=%d shop_windows=%d" % (
        total_v, total_glass, total_win, total_shop))


if __name__ == "__main__":
    main()

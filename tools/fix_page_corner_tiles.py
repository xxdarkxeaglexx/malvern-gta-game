#!/usr/bin/env python3
"""Turn the green corner storefront at Main St x Page Ave back onto its lot.

Hot Railed!!! fix (Shane, Dec 8): "on page street at the intersection, the
green building SHOULD NOT be in the street, it's over the sidewalk".

What was wrong
--------------
The building on the south-east corner of Main St x Page Ave (streetscape
key "corner_se") has a 15 m long KayKit storefront dressed onto its Page Ave
wall: three 5 m tiles, grey-blue upper floor, green-teal ground floor,
green and white awnings. The tile front was laid at yaw 1.630, which is the
direction from the building's centroid to the middle of that wall, not the
direction of the wall itself. The real wall (OSM corners (-20.21, -42.86) to
(-8.11, -51.62)) runs at yaw 0.627, so the tiles were turned 57.5 degrees too
far. Half of the tile block was buried inside the building and the other
half stuck out across the Page Ave sidewalk and about 4 m into the road.

What this script does
---------------------
It turns those tiles (and only those tiles) about the middle of the wall so
their front lies along the real Page Ave wall, 0.12 m proud like every other
KayKit tile, with the back of the block inside the building. (Before the
fix the main tile face sat 0.38 m behind the old front line; it is moved
out so the face clears the building's plain wall and stays visible.) Each of the 3
tiles is then raised or lowered by the change in ground height under its own
base, so no tile floats or sinks. Normals are turned with the positions.

Nothing else changes: same vertices, same triangles, same colours, same
nodes, same material, same file layout. The collision mesh is untouched (the
tiles never had collision of their own; the building's box already covers
the lot). Draw calls, triangles and memory are unchanged by construction.

streetscape.gd's "corner_se" row gets the same yaw (0.627) and wall middle
(-14.16, -47.24), so the parapet, the window glow and the orange neon sit
on the tiles again.

Run it ONCE (it tags the file and refuses to run twice):
    python3 tools/fix_page_corner_tiles.py assets/buildings_kaykit_chunks.glb
To undo, restore the file from git.

Free tools only: Python 3, numpy, Pillow.
"""
import json
import math
import os
import struct
import sys

import numpy as np
from PIL import Image

GLB_MAGIC = 0x46546C67
CHUNK_JSON = 0x4E4F534A
CHUNK_BIN = 0x004E4942
FIX_TAG = "hot_railed_page_corner_fix"
FIX_VERSION = "v1"

# World frame (must match main.gd): terrain 5000 x 5000 m centred on the
# origin, heights 0..68.79 m, heightmap row 0 = north (-Z).
TERRAIN_SIZE = 5000.0
ELEV_RANGE = 68.79
REPO_ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
HEIGHTMAP = os.path.join(REPO_ROOT, "assets", "malvern_heightmap_16bit.png")

# The tile block, as it sits in the file before the fix. Every triangle
# with all 3 corners inside this box is part of the corner_se storefront
# (checked: 1,305 triangles, 2,457 vertices, none shared with anything
# outside the box, nothing straddling its edge).
MESH_NAME = "BuildingsKayKit_c1_1"
BOX_X = (-15.6, -8.0)
BOX_Z = (-55.6, -39.4)
BOX_Y = (25.0, 33.0)
EXPECT_TRIS = 1305
EXPECT_VERTS = 2457

# Old placement (streetscape.gd corner_se before the fix).
OLD_MID = (-14.1, -47.2)
OLD_YAW = 1.630
# Real Page Ave wall of corner_se, from the OSM footprint corners.
WALL_A = (-20.21, -42.86)
WALL_B = (-8.11, -51.62)
TILE_LEN = 5.0
TILE_COUNT = 3
# KayKit tile faces sit this far proud of the plain building wall.
FRONT_PROUD = 0.12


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
    """Return (numpy array as a copy, byte offset, dtype) of an accessor."""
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
    return np.array(Image.open(HEIGHTMAP)).astype(np.float64) / 65535.0 * ELEV_RANGE


def sample_height(hmap, x, z):
    """Bilinear ground height, same mapping as main.gd sample_height()."""
    h, w = hmap.shape
    gx = np.clip((x + TERRAIN_SIZE * 0.5) / TERRAIN_SIZE * (w - 1), 0, w - 1)
    gz = np.clip((z + TERRAIN_SIZE * 0.5) / TERRAIN_SIZE * (h - 1), 0, h - 1)
    x0 = int(math.floor(gx))
    z0 = int(math.floor(gz))
    x1 = min(x0 + 1, w - 1)
    z1 = min(z0 + 1, h - 1)
    fx = gx - x0
    fz = gz - z0
    top = hmap[z0, x0] * (1 - fx) + hmap[z0, x1] * fx
    bot = hmap[z1, x0] * (1 - fx) + hmap[z1, x1] * fx
    return float(top * (1 - fz) + bot * fz)


def yaw_turn(yaw, x, z):
    """Turn (x, z) by yaw about +Y, the way Godot's rotation.y does."""
    c = math.cos(yaw)
    s = math.sin(yaw)
    return x * c + z * s, -x * s + z * c


def wall_yaw_and_mid():
    ax = WALL_B[0] - WALL_A[0]
    az = WALL_B[1] - WALL_A[1]
    length = math.hypot(ax, az)
    # streetscape: along = (cos yaw, -sin yaw), normal = (-sin yaw, -cos yaw)
    yaw = math.atan2(-az / length, ax / length)
    mid = ((WALL_A[0] + WALL_B[0]) * 0.5, (WALL_A[1] + WALL_B[1]) * 0.5)
    return yaw, mid


def main():
    if len(sys.argv) != 2:
        sys.exit("usage: fix_page_corner_tiles.py assets/buildings_kaykit_chunks.glb")
    path = sys.argv[1]
    gltf, binary = read_glb(path)
    extras = gltf.setdefault("asset", {}).setdefault("extras", {})
    if extras.get(FIX_TAG):
        sys.exit("Already fixed (%s). Restore the file from git first." % extras[FIX_TAG])
    for node in gltf["nodes"]:
        for key in ("matrix", "translation", "rotation", "scale"):
            if key in node:
                sys.exit("Node %s has a transform; this script expects none" % node.get("name"))

    mesh = None
    for m in gltf["meshes"]:
        if m.get("name") == MESH_NAME:
            mesh = m
    if mesh is None or len(mesh["primitives"]) != 1:
        sys.exit("Mesh %s (one primitive) not found" % MESH_NAME)
    prim = mesh["primitives"][0]
    pos_index = prim["attributes"]["POSITION"]
    nrm_index = prim["attributes"]["NORMAL"]
    pos, pos_off, pos_dtype = accessor_view(gltf, binary, pos_index)
    nrm, nrm_off, nrm_dtype = accessor_view(gltf, binary, nrm_index)
    idx, _, _ = accessor_view(gltf, binary, prim["indices"])
    if pos_dtype != np.float32 or nrm_dtype != np.float32:
        sys.exit("POSITION / NORMAL are not float; not supported")
    tri = idx.reshape(-1, 3)

    inside = ((pos[:, 0] > BOX_X[0]) & (pos[:, 0] < BOX_X[1]) &
              (pos[:, 2] > BOX_Z[0]) & (pos[:, 2] < BOX_Z[1]) &
              (pos[:, 1] > BOX_Y[0]) & (pos[:, 1] < BOX_Y[1]))
    tri_all = inside[tri].all(axis=1)
    tri_any = inside[tri].any(axis=1)
    if (tri_any & ~tri_all).any():
        sys.exit("A triangle straddles the tile box edge; the file is not the expected one")
    verts = np.unique(tri[tri_all].ravel())
    others = np.unique(tri[~tri_any].ravel())
    if np.intersect1d(verts, others).size:
        sys.exit("Tile vertices are shared with other geometry; the file is not the expected one")
    if tri_all.sum() != EXPECT_TRIS or verts.size != EXPECT_VERTS:
        sys.exit("Expected %d tris / %d verts in the tile box, found %d / %d" % (
            EXPECT_TRIS, EXPECT_VERTS, tri_all.sum(), verts.size))

    new_yaw, new_mid = wall_yaw_and_mid()
    turn = new_yaw - OLD_YAW
    old_n = (-math.sin(OLD_YAW), -math.cos(OLD_YAW))
    old_along = (math.cos(OLD_YAW), -math.sin(OLD_YAW))
    new_n = (-math.sin(new_yaw), -math.cos(new_yaw))
    new_along = (math.cos(new_yaw), -math.sin(new_yaw))

    # Where the main tile face sits relative to the old front line: the
    # front-facing plane with the most surface area (windows, doors and
    # awnings are smaller planes in front of or behind it).
    p = pos[verts].astype(np.float64)
    face_area = {}
    for t in tri[tri_all]:
        a, b, c = pos[t[0]].astype(np.float64), pos[t[1]].astype(np.float64), pos[t[2]].astype(np.float64)
        nn = (nrm[t[0]] + nrm[t[1]] + nrm[t[2]]) / 3.0
        if nn[0] * old_n[0] + nn[2] * old_n[1] < 0.95:
            continue
        ctr = (a + b + c) / 3.0
        d = round((ctr[0] - OLD_MID[0]) * old_n[0] + (ctr[2] - OLD_MID[1]) * old_n[1], 2)
        face_area[d] = face_area.get(d, 0.0) + 0.5 * float(np.linalg.norm(np.cross(b - a, c - a)))
    face_depth = max(face_area, key=face_area.get)
    push = FRONT_PROUD - face_depth

    # Which of the 3 tiles each vertex belongs to (by its old position
    # along the wall), and how much the ground under that tile's base
    # changes when the tile turns.
    hmap = load_heights()
    along = (p[:, 0] - OLD_MID[0]) * old_along[0] + (p[:, 2] - OLD_MID[1]) * old_along[1]
    half = TILE_LEN * TILE_COUNT * 0.5
    tile = np.clip(np.floor((along + half) / TILE_LEN).astype(int), 0, TILE_COUNT - 1)
    dys = []
    for t in range(TILE_COUNT):
        a = -half + (t + 0.5) * TILE_LEN
        # Base centre of the tile: middle of its front, 3 m back (the block is 6 m deep).
        ox = OLD_MID[0] + old_along[0] * a - old_n[0] * 3.0
        oz = OLD_MID[1] + old_along[1] * a - old_n[1] * 3.0
        nx = new_mid[0] + new_along[0] * a - new_n[0] * (3.0 - push)
        nz = new_mid[1] + new_along[1] * a - new_n[1] * (3.0 - push)
        dy = sample_height(hmap, nx, nz) - sample_height(hmap, ox, oz)
        dys.append(dy)
        print("tile %d: base (%.2f, %.2f) -> (%.2f, %.2f), ground change %+.3f m" % (t, ox, oz, nx, nz, dy))

    # Turn the tiles about the wall middle and drop them on the new ground.
    rx, rz = yaw_turn(turn, p[:, 0] - OLD_MID[0], p[:, 2] - OLD_MID[1])
    p[:, 0] = new_mid[0] + rx + new_n[0] * push
    p[:, 2] = new_mid[1] + rz + new_n[1] * push
    p[:, 1] += np.array(dys)[tile]
    pos[verts] = p.astype(np.float32)
    nx, nz = yaw_turn(turn, nrm[verts, 0].astype(np.float64), nrm[verts, 2].astype(np.float64))
    nrm[verts, 0] = nx.astype(np.float32)
    nrm[verts, 2] = nz.astype(np.float32)

    binary[pos_off:pos_off + pos.nbytes] = pos.astype(np.float32).tobytes()
    binary[nrm_off:nrm_off + nrm.nbytes] = nrm.astype(np.float32).tobytes()
    acc = gltf["accessors"][pos_index]
    acc["min"] = [float(v) for v in pos.min(axis=0)]
    acc["max"] = [float(v) for v in pos.max(axis=0)]

    # Report: the closest any tile corner now comes to the Page Ave road
    # side of the wall (negative = behind the wall face, inside the lot).
    q = pos[verts].astype(np.float64)
    street = (q[:, 0] - WALL_A[0]) * new_n[0] + (q[:, 2] - WALL_A[1]) * new_n[1]
    print("turned %d tiles by %.3f rad (%.1f deg): yaw %.3f -> %.3f, wall middle (%.2f, %.2f)" % (
        TILE_COUNT, turn, math.degrees(turn), OLD_YAW, new_yaw, new_mid[0], new_mid[1]))
    print("main tile face was %.2f m from the old front line; now %.2f m proud of the real wall (pushed out %.2f m)" % (
        face_depth, FRONT_PROUD, push))
    print("furthest point (awnings) now %.2f m in front of the wall; back of the block %.2f m inside" % (
        float(street.max()), float(-street.min())))

    extras[FIX_TAG] = FIX_VERSION
    write_glb(path, gltf, binary)
    print("Fixed %d triangles / %d vertices in %s (%s)" % (EXPECT_TRIS, EXPECT_VERTS, path, MESH_NAME))


if __name__ == "__main__":
    main()

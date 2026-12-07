#!/usr/bin/env python3
"""Offline placement for district_props.gd (graphics overhaul, step 2).

Reads the real OSM-derived road ribbon (assets/roads.glb) and building
footprints (BuildingsCollision in assets/buildings_kaykit_chunks.glb),
rasterises both to a 2 m grid, then places props only on open ground:
  - pines:    south/west foothills (loblolly pine woods)
  - pallets:  east industrial yards beside real buildings (brick pallets)
  - kilns / stacks: beside the largest east-side buildings (brick plants)
  - poles:    north side, along road edges (wooden utility poles)
  - planters: downtown sidewalks (brick planters)
District rules match district_look.gd. Output: assets/district_props.json
(x, z, yaw, scale per prop). Heights are sampled in-game.
Deterministic (fixed seed). Python 3 + numpy only.
"""
import json, math, random, struct, sys, os
import numpy as np

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CELL = 2.0
HALF = 2500.0
N = int(2 * HALF / CELL)
COURT = (-259.46, -84.09)
random.seed(1907)  # Malvern-ish

def glb(path):
    d = open(path, 'rb').read()
    l = struct.unpack('<I', d[12:16])[0]
    j = json.loads(d[20:20 + l])
    return j, d, 20 + l + 8

def acc_data(j, d, off, ai):
    a = j['accessors'][ai]; bv = j['bufferViews'][a['bufferView']]
    o = off + bv.get('byteOffset', 0) + a.get('byteOffset', 0)
    comps = {'SCALAR': 1, 'VEC2': 2, 'VEC3': 3, 'VEC4': 4}[a['type']]
    dt = {5126: np.float32, 5125: np.uint32, 5123: np.uint16, 5121: np.uint8}[a['componentType']]
    arr = np.frombuffer(d, dtype=dt, count=a['count'] * comps, offset=o)
    return arr.reshape(-1, comps) if comps > 1 else arr

def mesh_tris(path, names=None):
    j, d, off = glb(path)
    out = []
    for node in j['nodes']:
        if 'mesh' not in node:
            continue
        if names and node.get('name') not in names:
            continue
        for p in j['meshes'][node['mesh']]['primitives']:
            v = acc_data(j, d, off, p['attributes']['POSITION'])
            idx = acc_data(j, d, off, p['indices']) if 'indices' in p else np.arange(len(v))
            out.append(v[idx.reshape(-1, 3)])
    return np.concatenate(out)

def raster(tris):
    g = np.zeros((N, N), dtype=bool)
    for t in tris:
        xs = t[:, 0]; zs = t[:, 2]
        x0 = int((xs.min() + HALF) / CELL); x1 = int((xs.max() + HALF) / CELL) + 1
        z0 = int((zs.min() + HALF) / CELL); z1 = int((zs.max() + HALF) / CELL) + 1
        x0, z0 = max(x0, 0), max(z0, 0); x1, z1 = min(x1, N), min(z1, N)
        if x1 <= x0 or z1 <= z0:
            continue
        gx = (np.arange(x0, x1) + 0.5) * CELL - HALF
        gz = (np.arange(z0, z1) + 0.5) * CELL - HALF
        X, Z = np.meshgrid(gx, gz, indexing='ij')
        (ax, az), (bx, bz), (cx, cz) = t[0, [0, 2]], t[1, [0, 2]], t[2, [0, 2]]
        def s(px, pz, qx, qz, rx, rz):
            return (px - rx) * (qz - rz) - (qx - rx) * (pz - rz)
        d1 = s(X, Z, ax, az, bx, bz); d2 = s(X, Z, bx, bz, cx, cz); d3 = s(X, Z, cx, cz, ax, az)
        neg = (d1 < 0) | (d2 < 0) | (d3 < 0); pos = (d1 > 0) | (d2 > 0) | (d3 > 0)
        inside = ~(neg & pos)
        # thin ribbons: also mark the centroid cell so no gaps
        g[x0:x1, z0:z1] |= inside
        cxm = int((t[:, 0].mean() + HALF) / CELL); czm = int((t[:, 2].mean() + HALF) / CELL)
        if 0 <= cxm < N and 0 <= czm < N:
            g[cxm, czm] = True
    return g

def dilate_dist(mask):
    """Approximate distance (m) to the nearest True cell (chamfer)."""
    INF = 1e9
    dist = np.where(mask, 0.0, INF)
    a, b = CELL, CELL * math.sqrt(2)
    for x in range(N):  # forward
        if x > 0:
            dist[x, :] = np.minimum(dist[x, :], dist[x - 1, :] + a)
            dist[x, 1:] = np.minimum(dist[x, 1:], dist[x - 1, :-1] + b)
            dist[x, :-1] = np.minimum(dist[x, :-1], dist[x - 1, 1:] + b)
    for z in range(1, N):
        dist[:, z] = np.minimum(dist[:, z], dist[:, z - 1] + a)
    for x in range(N - 2, -1, -1):  # backward
        dist[x, :] = np.minimum(dist[x, :], dist[x + 1, :] + a)
        dist[x, 1:] = np.minimum(dist[x, 1:], dist[x + 1, :-1] + b)
        dist[x, :-1] = np.minimum(dist[x, :-1], dist[x + 1, 1:] + b)
    for z in range(N - 2, -1, -1):
        dist[:, z] = np.minimum(dist[:, z], dist[:, z + 1] + a)
    for z in range(1, N):
        dist[:, z] = np.minimum(dist[:, z], dist[:, z - 1] + a)
    return dist

def smooth(e0, e1, x):
    t = min(max((x - e0) / (e1 - e0), 0.0), 1.0)
    return t * t * (3 - 2 * t)

def district(x, z):
    w_down = 1.0 - smooth(300, 450, math.hypot(x - COURT[0], z - COURT[1]))
    w_east = smooth(650, 800, x)
    w_north = smooth(650, 800, -z)
    if w_down > 0.5:
        return 'downtown'
    if w_east > 0.5:
        return 'east'
    if w_north > 0.5:
        return 'north'
    return 'suburb'

def cell_xz(i, k):
    return (i + 0.5) * CELL - HALF, (k + 0.5) * CELL - HALF

def poisson(cands, min_d, cap):
    """Greedy thinning: keep points at least min_d apart, up to cap."""
    random.shuffle(cands)
    kept = []; grid = {}
    cs = min_d
    for (x, z) in cands:
        gx, gz = int(x // cs), int(z // cs)
        ok = True
        for dx in (-1, 0, 1):
            for dz in (-1, 0, 1):
                for (px, pz) in grid.get((gx + dx, gz + dz), ()):
                    if (px - x) ** 2 + (pz - z) ** 2 < min_d * min_d:
                        ok = False; break
                if not ok: break
            if not ok: break
        if ok:
            kept.append((x, z)); grid.setdefault((gx, gz), []).append((x, z))
            if len(kept) >= cap:
                break
    return kept

def main():
    roads = mesh_tris(os.path.join(ROOT, 'assets/roads.glb'))
    blds = mesh_tris(os.path.join(ROOT, 'assets/buildings_kaykit_chunks.glb'), {'BuildingsCollision'})
    print('road tris', len(roads), 'building tris', len(blds))
    rmask = raster(roads); bmask = raster(blds)
    rd = dilate_dist(rmask); bd = dilate_dist(bmask)
    # Keep away from the existing hand-placed downtown props + POI markers.
    reserved = [(-27.5, -37.5), (-40.5, -44.5), (-31, -35), (-18, 1.5), (-26, -40), (-60, -45), (-25, -70),
                (3.9, -60.4), (-55.8, -18.3), (15.9, 17.9), (-54.3, -80.2), (43.8, 59.9), (-92.5, -130.3),
                (130.4, 31.8), (-55.7, 115.9), (435, -34), (267, 660), (2365, 345), (265, 372), (-259.46, -84.09),
                (-3.5, 2.4)]
    def clear(x, z, r):
        return all((x - a) ** 2 + (z - b) ** 2 > r * r for a, b in reserved)
    edge = 60  # stay inside the terrain
    lo, hi = int(edge / CELL), int((2 * HALF - edge) / CELL)
    pines, planters, poles, yards = [], [], [], []
    for i in range(lo, hi, 2):
        for k in range(lo, hi, 2):
            x, z = cell_xz(i, k)
            r, b = rd[i, k], bd[i, k]
            dname = district(x, z)
            if dname == 'suburb' and r > 12 and b > 12:
                pines.append((x + random.uniform(-1.5, 1.5), z + random.uniform(-1.5, 1.5)))
            elif dname == 'downtown' and 3.0 <= r <= 5.0 and b > 2.5 and clear(x, z, 8):
                planters.append((x, z))
            elif dname == 'north' and 5.0 <= r <= 7.0 and b > 4:
                poles.append((x, z))
            elif dname == 'east' and r > 7 and 6 <= b <= 60:
                yards.append((x, z))
    # Pine woods come in stands (real foothill timber), not as a thin
    # sprinkle: pick stand centres, keep only pines inside a stand.
    stands = poisson(list(pines), 230.0, 60)
    in_stand = []
    for (x, z) in pines:
        for (sx, sz) in stands:
            rr = 70.0 + 40.0 * math.sin(sx * 0.013 + sz * 0.007)
            if (x - sx) ** 2 + (z - sz) ** 2 < rr * rr:
                in_stand.append((x, z)); break
    pines = poisson(in_stand, 7.0, 2600)
    planters = poisson(planters, 26.0, 40)
    poles = poisson(poles, 38.0, 120)
    yard_centres = poisson(yards, 70.0, 14)
    props = []
    def add(kind, x, z, yaw, s):
        props.append([kind, round(x, 2), round(z, 2), round(yaw, 3), round(s, 3)])
    for x, z in pines:
        add('pine', x, z, random.uniform(0, math.tau), random.uniform(0.8, 1.25))
    for x, z in planters:
        add('planter', x, z, random.uniform(0, math.tau), 1.0)
    for x, z in poles:
        add('pole', x, z, random.uniform(0, math.tau), random.uniform(0.95, 1.05))
    # Brick yards: a 3 x 4 grid of pallets per yard, checked cell by cell.
    pallet_n = 0
    for (cx, cz) in yard_centres:
        yaw = random.uniform(0, math.tau)
        c, s = math.cos(yaw), math.sin(yaw)
        for a in range(4):
            for bb in range(3):
                lx, lz = (a - 1.5) * 2.6, (bb - 1.0) * 2.6
                x, z = cx + lx * c + lz * s, cz - lx * s + lz * c
                i, k = int((x + HALF) / CELL), int((z + HALF) / CELL)
                if rd[i, k] > 6 and bd[i, k] > 4:
                    add('pallet', x, z, yaw, random.choice([1.0, 1.0, 0.7]))
                    pallet_n += 1
    # Kilns + stacks: beside the 3 east yards farthest east (the Perla side).
    for (cx, cz) in sorted(yard_centres, key=lambda p: -p[0])[:6]:
        yaw = random.uniform(0, math.tau)
        c, s = math.cos(yaw), math.sin(yaw)
        for n in range(4):
            lx, lz = 12.0 + n * 9.0, 14.0
            x, z = cx + lx * c + lz * s, cz - lx * s + lz * c
            i, k = int((x + HALF) / CELL), int((z + HALF) / CELL)
            if rd[i, k] > 9 and bd[i, k] > 7:
                add('kiln', x, z, yaw, 1.0)
        lx, lz = 8.0, 26.0
        x, z = cx + lx * c + lz * s, cz - lx * s + lz * c
        i, k = int((x + HALF) / CELL), int((z + HALF) / CELL)
        if rd[i, k] > 6 and bd[i, k] > 4:
            add('stack', x, z, 0.0, 1.0)
    counts = {}
    for p in props:
        counts[p[0]] = counts.get(p[0], 0) + 1
    out = {
        'generated_by': 'tools/build_district_props.py (seed 1907)',
        'source': 'road + building footprints from OSM-derived assets (c) OpenStreetMap contributors, ODbL',
        'columns': ['kind', 'x', 'z', 'yaw', 'scale'],
        'counts': counts,
        'props': props,
    }
    json.dump(out, open(os.path.join(ROOT, 'assets/district_props.json'), 'w'), separators=(',', ':'))
    print('counts', counts)

if __name__ == '__main__':
    main()

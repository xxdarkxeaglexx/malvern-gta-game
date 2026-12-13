"""Build low-poly skinned PS2-style human bodies (glTF) from the CC0 MakeHuman base mesh.
Hot Railed!!! (MALVERN). Usage: python3 -I build_bodies.py <mpfb_data_dir> <out_dir>
Based on the Dec 12 test tool, plus: smooth shoe-shaped feet (no toes), hair volume,
and brimmed-cap variants for cops (brim baked into the same mesh, same draw call).
"""
import sys, os, gzip, json, math
import numpy as np
from scipy.spatial import cKDTree
import pymeshlab

DATA, OUT = sys.argv[1], sys.argv[2]
os.makedirs(OUT, exist_ok=True)
TARGET = 2650
CUT_Y = 0.075                  # bare foot cut below this height (m)
EYE_UV = (0.94, 0.0, 0.05)     # (u0, v0, size), v down: eye texel block
CAP_UV = (0.82, 0.0, 0.05)     # brim texel block (cap colour)
SHOE_UV = (0.70, 0.0, 0.05)    # shoe upper colour block
SOLE_UV = (0.76, 0.0, 0.05)    # shoe sole colour block

V, VT, faces = [], [], []
groups_v = {}
g = None
with open(os.path.join(DATA, '3dobjs/base.obj')) as f:
    for line in f:
        if line.startswith('v '):
            V.append([float(x) for x in line.split()[1:4]])
        elif line.startswith('vt '):
            VT.append([float(x) for x in line.split()[1:3]])
        elif line.startswith('g '):
            g = line.split()[1]
        elif line.startswith('f '):
            idx = []
            for tok in line.split()[1:]:
                p = tok.split('/')
                idx.append((int(p[0]) - 1, int(p[1]) - 1 if len(p) > 1 and p[1] else -1))
            faces.append((g, idx))
            groups_v.setdefault(g, set()).update(i for i, _ in idx)
V = np.array(V, dtype=np.float64)
VT = np.array(VT, dtype=np.float64)


def load_target(name):
    d = np.zeros_like(V)
    with gzip.open(os.path.join(DATA, 'targets', name + '.target.gz'), 'rt') as f:
        for line in f:
            if not line.strip() or line.startswith('#'):
                continue
            p = line.split()
            d[int(p[0])] = [float(p[1]), float(p[2]), float(p[3])]
    return d


rig = json.load(open(os.path.join(DATA, 'rigs/standard/rig.game_engine.json')))
wts = json.load(open(os.path.join(DATA, 'rigs/standard/weights.game_engine.json')))['weights']
KEEP = ['Root', 'pelvis', 'spine_01', 'spine_02', 'spine_03', 'neck_01', 'head',
        'clavicle_l', 'upperarm_l', 'lowerarm_l', 'hand_l',
        'clavicle_r', 'upperarm_r', 'lowerarm_r', 'hand_r',
        'thigh_l', 'calf_l', 'foot_l', 'ball_l',
        'thigh_r', 'calf_r', 'foot_r', 'ball_r']


def keep_bone(b):
    while b not in KEEP:
        b = rig[b]['parent']
    return b


def to_godot(p):
    q = np.empty_like(p)
    q[..., 0] = -p[..., 0] * 0.1
    q[..., 1] = p[..., 1] * 0.1
    q[..., 2] = -p[..., 2] * 0.1
    return q


body_faces = [fi for gname, fi in faces if gname == 'body']
tri_v, tri_t = [], []
for fi in body_faces:
    vs = [a for a, _ in fi]; ts = [t for _, t in fi]
    for k in range(1, len(fi) - 1):
        tri_v.append([vs[0], vs[k], vs[k + 1]]); tri_t.append([ts[0], ts[k], ts[k + 1]])
tri_v = np.array(tri_v); tri_t = np.array(tri_t)
used = np.unique(tri_v)

# dominant kept bone per vertex + full weights
vw = [dict() for _ in range(len(V))]
for b, lst in wts.items():
    kb = keep_bone(b)
    for vi, w in lst:
        vw[vi][kb] = vw[vi].get(kb, 0.0) + w
dom = np.array([max(d.items(), key=lambda kv: kv[1])[0] if d else 'pelvis' for d in vw])

# vertex adjacency (body only)
nbrs = [set() for _ in range(len(V))]
for a, b, c in tri_v:
    nbrs[a].update((b, c)); nbrs[b].update((a, c)); nbrs[c].update((a, b))


def vnormals(G):
    fn = np.cross(G[tri_v[:, 1]] - G[tri_v[:, 0]], G[tri_v[:, 2]] - G[tri_v[:, 0]])
    vn = np.zeros_like(G)
    for c in range(3):
        np.add.at(vn, tri_v[:, c], fn)
    return vn / (np.linalg.norm(vn, axis=1, keepdims=True) + 1e-12)


def smooth(G, mask_idx, iters, lam):
    nb = [np.fromiter(nbrs[i], dtype=np.int64) for i in mask_idx]
    for _ in range(iters):
        newp = np.array([G[n].mean(axis=0) for n in nb])
        G[mask_idx] = G[mask_idx] * (1 - lam) + newp * lam
    return G


def hairness(G, eye_y, eye_z):
    """0..1 scalp mask, the SAME rule paint_outfits.py uses for hair."""
    x, y, z = G[:, 0], G[:, 1], G[:, 2]
    a = np.clip((y - (eye_y + 0.042)) / 0.025, 0, 1)
    b = np.clip(((z - eye_z) - 0.06) / 0.025, 0, 1) * (y > eye_y - 0.035)
    return np.maximum(a, b)


def shoe_frame(G, footdom, heads, side):
    fv = np.array([i for i in used if footdom[i] and dom[i].endswith('_' + side) and G[i, 1] < 0.11])
    P = G[fv]
    fwd = heads['ball_' + side] - heads['foot_' + side]; fwd[1] = 0; fwd /= np.linalg.norm(fwd)
    right = np.array([-fwd[2], 0.0, fwd[0]])          # horizontal, perpendicular
    c = np.array([P[:, 0].mean(), 0.0, P[:, 2].mean()])
    along = (P - c) @ fwd; across = (P - c) @ right
    lo = P[:, 1] < 0.03
    return dict(c=c, fwd=fwd, right=right, heel=along.min() - 0.008, toe=along.max() + 0.012,
                hw=np.percentile(np.abs(across[lo]), 97) + 0.01,
                ankle=heads['foot_' + side], side=side)


def make_shoe(fr, off, ex_pos, ex_nrm, ex_uv, ex_ind, ex_j, ex_w):
    """Lofted PS2 shoe: 9 cross-sections heel->toe, flat sole, rounded toe.
    `off` = absolute index of ex_pos[0] in the final vertex list."""
    fb = KEEP.index('foot_' + fr['side']); bb = KEEP.index('ball_' + fr['side'])
    ts = np.linspace(0.0, 1.0, 9)
    width = [0.78, 0.90, 0.96, 0.98, 1.0, 1.0, 0.95, 0.80, 0.45]
    height = [0.112, 0.118, 0.108, 0.092, 0.075, 0.062, 0.056, 0.050, 0.036]
    seg = 12
    shoe_c = list(np.array(SHOE_UV[:2]) + SHOE_UV[2] / 2)
    sole_c = list(np.array(SOLE_UV[:2]) + SOLE_UV[2] / 2)
    first = len(ex_pos)
    rings = []
    for k, t in enumerate(ts):
        along = fr['heel'] + (fr['toe'] - fr['heel']) * t
        w = fr['hw'] * width[k]; h = height[k]
        ring = []
        wt = float(np.clip((t - 0.5) / 0.3, 0, 1))
        for j in range(seg):
            a = 2 * np.pi * j / seg
            cx, sy = np.cos(a), np.sin(a)
            x = w * np.sign(cx) * abs(cx) ** 0.55
            y = h * 0.5 + h * 0.5 * np.sign(sy) * abs(sy) ** 0.45
            pnt = fr['c'] + fr['fwd'] * along + fr['right'] * x
            pnt[1] = max(0.0, y)
            ring.append(len(ex_pos))
            ex_pos.append(pnt); ex_uv.append(sole_c if sy < -0.6 else shoe_c)
            ex_j.append([fb, bb, 0, 0]); ex_w.append([1 - wt, wt, 0, 0]); ex_nrm.append(np.zeros(3))
        rings.append(ring)
    tris = []
    for k in range(len(rings) - 1):
        for j in range(seg):
            a = rings[k][j]; b = rings[k][(j + 1) % seg]
            c = rings[k + 1][j]; d = rings[k + 1][(j + 1) % seg]
            tris += [[a, b, c], [b, d, c]]
    for ring in (rings[0], rings[-1]):
        cen = np.mean([ex_pos[i] for i in ring], axis=0)
        ci = len(ex_pos); ex_pos.append(cen); ex_uv.append(shoe_c)
        ex_j.append(list(ex_j[ring[0]])); ex_w.append(list(ex_w[ring[0]])); ex_nrm.append(np.zeros(3))
        for j in range(seg):
            tris.append([ci, ring[j], ring[(j + 1) % seg]])
    P = np.array(ex_pos[first:]); center = P.mean(axis=0) + np.array([0, 0.02, 0])
    nacc = np.zeros_like(P)
    for t in tris:
        q = [i - first for i in t]
        n = np.cross(P[q[1]] - P[q[0]], P[q[2]] - P[q[0]])
        if n @ (P[q].mean(axis=0) - center) < 0:     # make it face outward (CCW)
            t = [t[0], t[2], t[1]]; n = -n
        for i in q:
            nacc[i] += n
        ex_ind += [off + i for i in t]
    nacc /= np.linalg.norm(nacc, axis=1, keepdims=True) + 1e-12
    for i in range(len(P)):
        ex_nrm[first + i] = nacc[i]


def build(name, morph, hair_push, cap):
    P = V.copy()
    for tname, w in morph:
        P += load_target(tname) * w
    G = to_godot(P)
    ground = G[used, 1].min()
    G[:, 1] -= ground
    heads = {}
    for b in KEEP:
        h = rig[b]['head']
        if h.get('strategy') == 'CUBE' and h.get('cube_name') in groups_v:
            heads[b] = G[sorted(groups_v[h['cube_name']])].mean(axis=0)
        elif h.get('strategy') == 'MEAN':
            heads[b] = G[h['vertex_indices']].mean(axis=0)
        else:
            heads[b] = np.zeros(3)
    heads['Root'] = np.zeros(3)
    eyes = {s: G[sorted(groups_v['joint-%s-eye' % s])].mean(axis=0) for s in ('l', 'r')}
    eye_y = (eyes['l'][1] + eyes['r'][1]) / 2; eye_z = (eyes['l'][2] + eyes['r'][2]) / 2
    # --- shoes: melt the toes into one smooth shoe shape (PS2 sneaker/boot)
    # --- shoes: the bare-foot triangles are cut away here and a smooth
    # lofted shoe (sole + upper) is added after decimation (make_shoe)
    footdom = np.isin(dom, ['foot_l', 'foot_r', 'ball_l', 'ball_r'])
    cut = footdom[tri_v].all(axis=1) & (G[tri_v, 1] < CUT_Y).all(axis=1)
    tv_keep = tri_v[~cut]; tt_keep = tri_t[~cut]
    shoes = [shoe_frame(G, footdom, heads, s_) for s_ in ('l', 'r')]
    # --- hair volume (or cap crown): push the scalp out along its normal
    head_idx = np.array([i for i in used if dom[i] == 'head'])
    hmask = hairness(G[head_idx], eye_y, eye_z)
    vn = vnormals(G)
    push = hair_push if not cap else 0.011
    G[head_idx] += vn[head_idx] * (hmask * push)[:, None]
    G = smooth(G, head_idx[hmask > 0.02], 2, 0.4)
    np.savez_compressed(os.path.join(OUT, name + '_hires.npz'), G=G, VT=VT, tri_v=tri_v, tri_t=tri_t,
                        eye_l=eyes['l'], eye_r=eyes['r'], heads=np.array([heads[b] for b in KEEP]))
    # --- decimate (texture-aware)
    remap = -np.ones(len(V), dtype=np.int64); remap[used] = np.arange(len(used))
    tmpobj = os.path.join(OUT, '_tmp_' + name + '.obj')
    with open(os.path.join(OUT, '_tmp.mtl'), 'w') as mf:
        mf.write('newmtl skin\nKd 1 1 1\nmap_Kd _tmp.png\n')
    if not os.path.exists(os.path.join(OUT, '_tmp.png')):
        from PIL import Image
        Image.new('RGB', (8, 8), (200, 200, 200)).save(os.path.join(OUT, '_tmp.png'))
    with open(tmpobj, 'w') as of:
        of.write('mtllib _tmp.mtl\nusemtl skin\n')
        for q in G[used]:
            of.write('v %.6f %.6f %.6f\n' % tuple(q))
        for q in VT:
            of.write('vt %.6f %.6f\n' % tuple(q))
        rv = remap[tv_keep]
        for a in range(len(rv)):
            of.write('f %d/%d %d/%d %d/%d\n' % (rv[a, 0] + 1, tt_keep[a, 0] + 1, rv[a, 1] + 1, tt_keep[a, 1] + 1,
                                                 rv[a, 2] + 1, tt_keep[a, 2] + 1))
    ms = pymeshlab.MeshSet(); ms.load_new_mesh(tmpobj)
    ms.meshing_remove_unreferenced_vertices()
    ms.meshing_decimation_quadric_edge_collapse_with_texture(targetfacenum=TARGET, qualitythr=0.5,
        extratcoordw=1.0, preserveboundary=True, boundaryweight=1.0, optimalplacement=True,
        preservenormal=True, planarquadric=False)
    dm = ms.current_mesh()
    dv = dm.vertex_matrix(); df = dm.face_matrix(); dwt = dm.wedge_tex_coord_matrix().reshape(-1, 3, 2)
    key = {}
    pos, uv, src, ind = [], [], [], []
    for fi in range(len(df)):
        for c in range(3):
            vi = int(df[fi, c]); t = dwt[fi, c]
            k = (vi, round(float(t[0]), 5), round(float(t[1]), 5))
            if k not in key:
                key[k] = len(pos); pos.append(dv[vi]); uv.append([t[0], 1.0 - t[1]]); src.append(vi)
            ind.append(key[k])
    pos = np.array(pos); uv = np.array(uv); ind = np.array(ind, dtype=np.uint32)
    fn = np.cross(dv[df[:, 1]] - dv[df[:, 0]], dv[df[:, 2]] - dv[df[:, 0]])
    vnd = np.zeros_like(dv)
    for c in range(3):
        np.add.at(vnd, df[:, c], fn)
    vnd /= np.linalg.norm(vnd, axis=1, keepdims=True) + 1e-12
    nrm = vnd[src]
    tree = cKDTree(G[used])
    _, nn = tree.query(pos)
    orig = used[nn]
    joints = np.zeros((len(pos), 4), dtype=np.uint16); weights = np.zeros((len(pos), 4), dtype=np.float32)
    for i, ov in enumerate(orig):
        items = sorted(vw[ov].items(), key=lambda kv: -kv[1])[:4] or [('pelvis', 1.0)]
        s = sum(w for _, w in items)
        for j, (b, w) in enumerate(items):
            joints[i, j] = KEEP.index(b); weights[i, j] = w / s
    body_tris = len(ind) // 3
    hj = KEEP.index('head')
    ex_pos, ex_nrm, ex_uv, ex_ind = [], [], [], []
    R = 0.0118
    for s in ('l', 'r'):
        c = eyes[s]
        base = len(pos) + len(ex_pos)
        rings, segs = 6, 8
        for i in range(rings + 1):
            th = math.pi * i / rings
            for j in range(segs):
                ph = 2 * math.pi * j / segs
                n = np.array([math.sin(th) * math.cos(ph), math.cos(th), math.sin(th) * math.sin(ph)])
                ex_pos.append(c + n * R); ex_nrm.append(n)
                fz = max(0.0, -n[2]); rr = (1.0 - fz) * 0.5
                ang = math.atan2(n[1], n[0])
                ex_uv.append([EYE_UV[0] + 0.5 * EYE_UV[2] + math.cos(ang) * rr * EYE_UV[2],
                              EYE_UV[1] + 0.5 * EYE_UV[2] + math.sin(ang) * rr * EYE_UV[2]])
        for i in range(rings):
            for j in range(segs):
                a = base + i * segs + j; b2 = base + i * segs + (j + 1) % segs
                c2 = a + segs; d = b2 + segs
                ex_ind += [a, c2, b2, b2, c2, d]
    if cap:
        # brim: a curved peak in front of the forehead, both sides drawn
        hv = G[head_idx]
        by = eye_y + 0.047
        band = hv[np.abs(hv[:, 1] - by) < 0.01]
        cxz = np.array([band[:, 0].mean(), band[:, 2].mean()])
        rad = np.median(np.hypot(band[:, 0] - cxz[0], band[:, 2] - cxz[1])) + 0.004
        cu = (CAP_UV[0] + 0.5 * CAP_UV[2], CAP_UV[1] + 0.5 * CAP_UV[2])
        segs = 10
        start = len(pos) + len(ex_pos)
        for j in range(segs + 1):
            th = math.radians(-80 + 160 * j / segs)
            ext = 0.022 + 0.048 * math.cos(th) ** 1.5
            for rr, dy in ((rad, 0.0), (rad + ext, -0.014 * math.cos(th))):
                ex_pos.append(np.array([cxz[0] + rr * math.sin(th), by + dy, cxz[1] - rr * math.cos(th)]))
                ex_nrm.append(np.array([0.0, 1.0, 0.0]))
                ex_uv.append(list(cu))
        for j in range(segs):
            a = start + 2 * j; b2 = a + 1; c2 = a + 2; d = a + 3
            ex_ind += [a, c2, b2, b2, c2, d]      # top
            ex_ind += [a, b2, c2, b2, d, c2]      # underside
    ex_j = [[hj, 0, 0, 0]] * len(ex_pos)
    ex_w = [[1, 0, 0, 0]] * len(ex_pos)
    for fr in shoes:
        make_shoe(fr, len(pos), ex_pos, ex_nrm, ex_uv, ex_ind, ex_j, ex_w)
    ex_n = len(ex_pos)
    pos = np.vstack([pos, ex_pos]); nrm = np.vstack([nrm, ex_nrm]); uv = np.vstack([uv, ex_uv])
    joints = np.vstack([joints, np.array(ex_j)]).astype(np.uint16)
    weights = np.vstack([weights, np.array(ex_w, dtype=np.float32)]).astype(np.float32)
    ind = np.concatenate([ind, np.array(ex_ind, dtype=np.uint32)])
    tris = len(ind) // 3
    write_glb(os.path.join(OUT, name + '.glb'), pos, nrm, uv, joints, weights, ind, heads)
    height = float(G[head_idx, 1].max())
    print(name, 'body tris', body_tris, 'total tris', tris, 'height %.3f' % height)
    return dict(tris=int(tris), height=height)


def write_glb(path, pos, nrm, uv, joints, weights, ind, heads):
    import pygltflib as gl
    blobs = []

    def add(arr):
        data = arr.tobytes()
        off = sum(len(b) for b in blobs)
        blobs.append(data + b'\0' * ((-len(data)) % 4))
        return off, len(data)
    views, accs = [], []

    def acc(arr, ctype, typ, target=None, minmax=False):
        off, ln = add(arr)
        views.append(gl.BufferView(buffer=0, byteOffset=off, byteLength=ln, target=target))
        a = gl.Accessor(bufferView=len(views) - 1, componentType=ctype, count=len(arr), type=typ)
        if minmax:
            a.min = arr.min(axis=0).tolist(); a.max = arr.max(axis=0).tolist()
        accs.append(a)
        return len(accs) - 1
    p = acc(pos.astype(np.float32), gl.FLOAT, gl.VEC3, gl.ARRAY_BUFFER, True)
    n = acc(nrm.astype(np.float32), gl.FLOAT, gl.VEC3, gl.ARRAY_BUFFER)
    t = acc(uv.astype(np.float32), gl.FLOAT, gl.VEC2, gl.ARRAY_BUFFER)
    j = acc(joints.astype(np.uint16), gl.UNSIGNED_SHORT, gl.VEC4, gl.ARRAY_BUFFER)
    w = acc(weights.astype(np.float32), gl.FLOAT, gl.VEC4, gl.ARRAY_BUFFER)
    i = acc(ind.astype(np.uint32), gl.UNSIGNED_INT, gl.SCALAR, gl.ELEMENT_ARRAY_BUFFER)
    ibm = []
    for b in KEEP:
        m = np.eye(4, dtype=np.float32); m[0:3, 3] = -heads[b]
        ibm.append(m.T.reshape(-1))
    ib = acc(np.array(ibm, dtype=np.float32).reshape(-1, 16), gl.FLOAT, gl.MAT4)
    nodes = []
    for b in KEEP:
        par = rig[b]['parent']
        ph = heads[par] if par in heads and b != 'Root' else np.zeros(3)
        nodes.append(gl.Node(name=b, translation=(heads[b] - ph).astype(float).tolist(), children=[]))
    for k, b in enumerate(KEEP):
        if b != 'Root':
            nodes[KEEP.index(rig[b]['parent'])].children.append(k)
    mesh_node = len(nodes)
    nodes.append(gl.Node(name='Body', mesh=0, skin=0))
    nodes.append(gl.Node(name='Character', children=[0, mesh_node]))
    gltf = gl.GLTF2(
        scene=0, scenes=[gl.Scene(nodes=[len(nodes) - 1])], nodes=nodes,
        meshes=[gl.Mesh(name='Body', primitives=[gl.Primitive(attributes=gl.Attributes(
            POSITION=p, NORMAL=n, TEXCOORD_0=t, JOINTS_0=j, WEIGHTS_0=w), indices=i, material=0)])],
        materials=[gl.Material(name='Skin', pbrMetallicRoughness=gl.PbrMetallicRoughness(
            baseColorFactor=[1, 1, 1, 1], metallicFactor=0.0, roughnessFactor=1.0))],
        skins=[gl.Skin(joints=list(range(len(KEEP))), inverseBindMatrices=ib, skeleton=0)],
        accessors=accs, bufferViews=views, buffers=[gl.Buffer(byteLength=sum(len(b) for b in blobs))])
    gltf.set_binary_blob(b''.join(blobs))
    gltf.save_binary(path)


def races(a, f, c, sex):
    return [('macrodetails/african-%s-young' % sex, a), ('macrodetails/asian-%s-young' % sex, f),
            ('macrodetails/caucasian-%s-young' % sex, c)]


HEAVY = [('macrodetails/universal-male-young-averagemuscle-maxweight', 0.6)]
info = {'bones': KEEP, 'parents': [rig[b]['parent'] for b in KEEP], 'eye_uv': EYE_UV, 'cap_uv': CAP_UV,
        'shoe_uv': SHOE_UV, 'sole_uv': SOLE_UV, 'bodies': {}}
info['bodies']['male'] = build('male', races(0.33, 0.33, 0.34, 'male'), 0.009, False)
info['bodies']['male_heavy'] = build('male_heavy', races(0.33, 0.33, 0.34, 'male') + HEAVY, 0.009, False)
info['bodies']['female'] = build('female', races(0.33, 0.33, 0.34, 'female'), 0.014, False)
info['bodies']['male_cap'] = build('male_cap', races(0.33, 0.33, 0.34, 'male'), 0.0, True)
info['bodies']['male_heavy_cap'] = build('male_heavy_cap', races(0.33, 0.33, 0.34, 'male') + HEAVY, 0.0, True)
json.dump(info, open(os.path.join(OUT, 'rig_info.json'), 'w'), indent=1)
print('done')

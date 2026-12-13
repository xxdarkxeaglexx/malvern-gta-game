"""Paint GTA3/PS2-style outfit textures (512x512) onto the MakeHuman UV layout.
Hot Railed!!! (MALVERN). Usage: python3 -I paint_outfits.py <mpfb_data_dir> <out_dir>
Based on the Dec 12 test tool, plus: hair mask matched to the hair-volume geometry,
sneaker/boot soles, cap brim colour block, more local outfits.
"""
import sys, os, json
import numpy as np
from PIL import Image, ImageFilter

DATA, OUT = sys.argv[1], sys.argv[2]
S = 512
info = json.load(open(os.path.join(OUT, 'rig_info.json')))
BONES = info['bones']
rig = json.load(open(os.path.join(DATA, 'rigs/standard/rig.game_engine.json')))
wts = json.load(open(os.path.join(DATA, 'rigs/standard/weights.game_engine.json')))['weights']


def keep_bone(b):
    while b not in BONES:
        b = rig[b]['parent']
    return b


def texel_data(body):
    d = np.load(os.path.join(OUT, body + '_hires.npz'))
    G, VT, tv, tt = d['G'], d['VT'], d['tri_v'], d['tri_t']
    heads = {b: d['heads'][i] for i, b in enumerate(BONES)}
    wmat = np.zeros((len(G), len(BONES)))
    for b, lst in wts.items():
        k = BONES.index(keep_bone(b))
        for vi, w in lst:
            wmat[vi, k] += w
    fn = np.cross(G[tv[:, 1]] - G[tv[:, 0]], G[tv[:, 2]] - G[tv[:, 0]])
    vn = np.zeros_like(G)
    for c in range(3):
        np.add.at(vn, tv[:, c], fn)
    vn /= np.linalg.norm(vn, axis=1, keepdims=True) + 1e-12
    pos = np.zeros((S, S, 3)); nrm = np.zeros((S, S, 3)); bw = np.zeros((S, S, len(BONES)))
    cov = np.zeros((S, S), bool)
    uv = VT.copy(); uv[:, 1] = 1.0 - uv[:, 1]
    px = uv * S - 0.5
    for f in range(len(tv)):
        a, b, c = px[tt[f]]
        xmin = int(max(0, np.floor(min(a[0], b[0], c[0])))); xmax = int(min(S - 1, np.ceil(max(a[0], b[0], c[0]))))
        ymin = int(max(0, np.floor(min(a[1], b[1], c[1])))); ymax = int(min(S - 1, np.ceil(max(a[1], b[1], c[1]))))
        if xmax < xmin or ymax < ymin:
            continue
        xs, ys = np.meshgrid(np.arange(xmin, xmax + 1), np.arange(ymin, ymax + 1))
        den = (b[1] - c[1]) * (a[0] - c[0]) + (c[0] - b[0]) * (a[1] - c[1])
        if abs(den) < 1e-12:
            continue
        l1 = ((b[1] - c[1]) * (xs - c[0]) + (c[0] - b[0]) * (ys - c[1])) / den
        l2 = ((c[1] - a[1]) * (xs - c[0]) + (a[0] - c[0]) * (ys - c[1])) / den
        l3 = 1 - l1 - l2
        m = (l1 >= -0.02) & (l2 >= -0.02) & (l3 >= -0.02)
        if not m.any():
            continue
        yy, xx = ys[m], xs[m]
        L = np.stack([l1[m], l2[m], l3[m]], 1)
        vi = tv[f]
        pos[yy, xx] = L @ G[vi]; nrm[yy, xx] = L @ vn[vi]; bw[yy, xx] = L @ wmat[vi]
        cov[yy, xx] = True
    return dict(pos=pos, nrm=nrm, bone=bw.argmax(-1), cov=cov, heads=heads, eye_l=d['eye_l'], eye_r=d['eye_r'])


def hexc(h):
    h = h.lstrip('#'); return np.array([int(h[i:i + 2], 16) for i in (0, 2, 4)], float) / 255.0


def seg_t(p, a, b):
    ab = b - a
    return np.clip(((p - a) @ ab) / (ab @ ab), -1, 2)


def block(out, uvb, col_fn):
    x0, y0, sz = int(uvb[0] * S), int(uvb[1] * S), int(uvb[2] * S)
    yy, xx = np.mgrid[0:sz, 0:sz]
    out[y0:y0 + sz, x0:x0 + sz] = (np.clip(col_fn(yy, xx, sz), 0, 1) * 255).astype(np.uint8)
    return (x0, y0, x0 + sz, y0 + sz)


def paint(T, o, name):
    pos, nrm, bone, cov, H = T['pos'], T['nrm'], T['bone'], T['cov'], T['heads']
    B = {b: (bone == i) for i, b in enumerate(BONES)}
    x, y, z = pos[..., 0], pos[..., 1], pos[..., 2]
    eye_y = (T['eye_l'][1] + T['eye_r'][1]) / 2
    eye_z = (T['eye_l'][2] + T['eye_r'][2]) / 2
    head_c = H['head']
    rng = np.random.default_rng(sum(map(ord, name)))
    img = np.zeros((S, S, 3)); img[:] = hexc(o['skin'])
    torso = B['pelvis'] | B['spine_01'] | B['spine_02'] | B['spine_03'] | B['clavicle_l'] | B['clavicle_r']
    uarm = B['upperarm_l'] | B['upperarm_r']
    farm = B['lowerarm_l'] | B['lowerarm_r']
    legs = B['thigh_l'] | B['thigh_r'] | B['calf_l'] | B['calf_r']
    feet = B['foot_l'] | B['foot_r'] | B['ball_l'] | B['ball_r']
    neckb = B['neck_01']; headb = B['head']
    belt_y = H['spine_01'][1] - 0.035
    ankle_y = H['foot_l'][1] + 0.045
    neck_base = H['neck_01'][1] - 0.005
    front = z < head_c[2]
    t_u = np.zeros((S, S)); t_f = np.zeros((S, S))
    for s in ('l', 'r'):
        m = B['upperarm_' + s]; t_u[m] = seg_t(pos[m], H['upperarm_' + s], H['lowerarm_' + s])
        m = B['lowerarm_' + s]; t_f[m] = seg_t(pos[m], H['lowerarm_' + s], H['hand_' + s])
    shirt = (torso & (y > belt_y + 0.02)) | (neckb & (y < neck_base)) | uarm
    sleeve = o.get('sleeve', 'short')
    if sleeve == 'short':
        shirt &= ~(uarm & (t_u > 0.5))
    elif sleeve == 'long':
        shirt |= farm & (t_f < 0.88)
    nl = o.get('neck', 'crew')
    if nl == 'crew':
        shirt &= ~((neckb | torso) & (y > neck_base - 0.005))
    elif nl == 'v':
        shirt &= ~((neckb | torso) & front & (y > neck_base - 0.08 + np.abs(x) * 1.6))
        shirt &= ~((neckb | torso) & (y > neck_base))
    belt = torso & (y <= belt_y + 0.02) & (y > belt_y - 0.012)
    pants = (torso & (y <= belt_y + 0.02)) | legs
    shoes = feet | (legs & (y < ankle_y - 0.015))
    pants &= ~shoes
    img[shirt] = hexc(o['shirt'])
    img[pants] = hexc(o['pants'])
    if o.get('belt', True):
        img[belt] = hexc(o.get('belt_color', '#241c17'))
    sc = hexc(o['shoes'])
    img[shoes] = sc
    sole = shoes & (y < 0.022)
    img[sole] = hexc(o.get('sole', '#e8e6e0' if sc.mean() > 0.6 else '#1a1614'))
    lace = shoes & front & (np.abs(np.abs(x) - abs(H['foot_l'][0])) < 0.012) & (y > 0.035) & (y < 0.07)
    img[lace] = img[lace] * 0.7
    if o.get('pattern') == 'plaid':
        px_ = np.floor((x + 1.0) / 0.035); py_ = np.floor(y / 0.035)
        c1, c2 = hexc(o['shirt']), hexc(o.get('plaid2', '#1d1d1d'))
        band = ((px_ % 2) == 0) ^ ((py_ % 2) == 0)
        thin = ((np.abs(((x + 1.0) % 0.035) - 0.0175) < 0.003) | (np.abs((y % 0.035) - 0.0175) < 0.003))
        col = np.where(band[..., None], c1, c1 * 0.72 + c2 * 0.28)
        col = np.where(thin[..., None], col * 0.7 + np.array([0.9, 0.85, 0.6]) * 0.3, col)
        img[shirt] = col[shirt]
    if o.get('open_front'):
        strip = shirt & ~uarm & ~farm & front & (np.abs(x) < 0.055) & (y > belt_y)
        img[strip] = hexc(o['undershirt'])
        edge = shirt & ~uarm & ~farm & front & (np.abs(np.abs(x) - 0.055) < 0.004) & (y > belt_y)
        img[edge] = img[edge] * 0.55
    if o.get('collar'):
        col_m = (torso | neckb) & (y > neck_base - 0.03) & (y < neck_base + 0.01) & shirt
        img[col_m] = img[col_m] * 0.8
        plk = torso & front & (np.abs(x) < 0.012) & (y > neck_base - 0.11) & (y < neck_base - 0.01)
        img[plk] = img[plk] * 0.82
    if o.get('vest'):
        vest = (torso & (y > belt_y - 0.01) & (y < neck_base - 0.02)) & ~(front & (np.abs(x) < 0.03))
        img[vest] = hexc(o['vest'])
        for sy in (belt_y + 0.11, belt_y + 0.21):
            img[vest & (np.abs(y - sy) < 0.013)] = hexc('#d9dde0')
    if o.get('badge'):
        bdg = torso & front & (np.hypot(x - (-0.085), y - (neck_base - 0.12)) < 0.022)
        img[bdg] = hexc('#f2c230')
        for s in ('l', 'r'):
            img[B['upperarm_' + s] & (t_u > 0.12) & (t_u < 0.32)] = hexc(o.get('patch', '#c9a227'))
        for px0 in (-0.09, 0.09):
            pk = torso & front & (np.abs(x - px0) < 0.04) & (np.abs(y - (neck_base - 0.155)) < 0.006)
            img[pk] = img[pk] * 0.6
        nt = torso & front & (np.abs(x - 0.085) < 0.03) & (np.abs(y - (neck_base - 0.11)) < 0.006)
        img[nt] = hexc('#1a1a1a')
    hem = shirt & torso & (np.abs(y - (belt_y + 0.03)) < 0.005)
    img[hem] *= 0.78
    if sleeve == 'short':
        img[uarm & (np.abs(t_u - 0.49) < 0.025)] *= 0.78
    if o.get('jeans'):
        seam = legs & (np.abs(np.abs(x) - (np.abs(H['thigh_l'][0]) + 0.075)) < 0.0022)
        img[seam & pants] = img[seam & pants] * 0.85 + hexc('#c9a64a') * 0.15
        for px0 in (-0.07, 0.07):
            pk = torso & front & pants & (np.abs(x - px0) < 0.04) & (y > belt_y - 0.07) & (y < belt_y - 0.064)
            img[pk] *= 0.65
            bp = torso & ~front & pants & (np.abs(x - px0) < 0.045) & (y > belt_y - 0.13) & (y < belt_y - 0.03)
            edgebp = bp & ((np.abs(np.abs(x - px0) - 0.045) < 0.004) | (np.abs(y - (belt_y - 0.13)) < 0.004))
            img[edgebp] *= 0.65
    for s in ('l', 'r'):
        k = legs & (np.abs(y - H['calf_' + s][1] - 0.03) < 0.004) & front
        img[k & pants] *= 0.85
    for ex in (T['eye_l'], T['eye_r']):
        d = np.hypot(x - ex[0], y - ex[1])
        sock = headb & (d < 0.026) & (z < ex[2] + 0.02)
        img[sock] *= (0.86 + 0.14 * np.clip(d[sock] / 0.026, 0, 1))[..., None]
        brow = headb & (np.abs(y - (ex[1] + 0.021 + 0.004 * ((x - ex[0]) * np.sign(ex[0]) / 0.02))) < 0.0034) & \
            (np.abs(x - ex[0]) < 0.019) & (z < ex[2] + 0.01)
        img[brow] = img[brow] * 0.4 + hexc(o['hair']) * 0.6
    mouth_y = eye_y - 0.066
    lip = headb & (np.abs(y - mouth_y) < 0.0055) & (np.abs(x) < 0.023) & (z < eye_z + 0.005)
    img[lip] = img[lip] * 0.72 + hexc(o.get('lip', '#9a5048')) * 0.28
    img[headb & (np.abs(y - mouth_y) < 0.0012) & (np.abs(x) < 0.024) & (z < eye_z + 0.005)] *= 0.72
    img[headb & (np.abs(y - (eye_y - 0.04)) < 0.004) & (np.abs(x) < 0.012) & (z < eye_z - 0.005)] *= 0.8
    if o.get('stubble'):
        st = headb & (y < mouth_y + 0.012) & (z < eye_z + 0.055) & ~lip
        img[st] = img[st] * 0.78 + hexc(o['hair']) * 0.22
    if o.get('mustache'):
        mu = headb & (np.abs(y - (mouth_y + 0.011)) < 0.0055) & (np.abs(x) < 0.026) & (z < eye_z + 0.005)
        img[mu] = hexc(o['hair']) * 0.9
    # hair: same scalp rule the geometry push uses (build_bodies.hairness)
    hs = o.get('hair_style', 'short')
    ha = np.clip((y - (eye_y + 0.042)) / 0.025, 0, 1)
    hb = np.clip(((z - eye_z) - 0.06) / 0.025, 0, 1) * (y > eye_y - 0.035)
    hair = headb & (np.maximum(ha, hb) > 0.3)
    if hs == 'long':
        hair |= (headb | neckb | (torso & ~front)) & (z - eye_z > 0.04) & (y > eye_y - 0.2)
        hair |= headb & (np.abs(x) > 0.055) & (y > eye_y - 0.06)
    if hs == 'bald':
        hair &= (y < eye_y + 0.07) & (z - eye_z > 0.05)
    hcol = hexc(o['hair'])
    img[hair] = hcol
    strand = hair & ((np.floor((x + y * 0.3) / 0.006) % 3) == 0)
    img[strand] = hcol * 0.8 + 0.04
    if o.get('cap'):
        cap = headb & (y > eye_y + 0.043)
        img[cap] = hexc(o['cap'])
        img[cap & (np.abs(y - (eye_y + 0.05)) < 0.004)] *= 0.7
        if o.get('cap_badge'):
            img[cap & front & (np.abs(x) < 0.014) & (np.abs(y - (eye_y + 0.075)) < 0.011)] = hexc('#f2c230')
    n = nrm / (np.linalg.norm(nrm, axis=-1, keepdims=True) + 1e-9)
    shade = 0.86 + 0.14 * np.clip(n[..., 1] * 0.6 + 0.5, 0, 1)
    img *= shade[..., None]
    img *= (1.0 + rng.normal(0, 0.025, (S, S)))[..., None]
    out = (np.clip(img, 0, 1) * 255).astype(np.uint8)

    def eye(yy, xx, sz):
        r = np.hypot(xx - sz / 2 + 0.5, yy - sz / 2 + 0.5) / (sz / 2)
        blk = np.zeros((sz, sz, 3)); blk[:] = hexc('#a99f90')
        blk[r < 0.78] = hexc(o.get('iris', '#4a3020')); blk[r < 0.36] = hexc('#0c0a08')
        return blk

    def capc(yy, xx, sz):
        blk = np.zeros((sz, sz, 3)); blk[:] = hexc(o.get('cap', '#202020')) * 0.85
        return blk
    sole_col = hexc(o.get('sole', '#e8e6e0' if sc.mean() > 0.6 else '#1a1614'))

    def flat(col):
        def f(yy, xx, sz):
            blk = np.zeros((sz, sz, 3)); blk[:] = col
            return blk
        return f
    rects = [block(out, info['eye_uv'], eye), block(out, info['cap_uv'], capc),
             block(out, info['shoe_uv'], flat(sc * 0.95)), block(out, info['sole_uv'], flat(sole_col))]
    im = Image.fromarray(out)
    mask = Image.fromarray((cov * 255).astype(np.uint8))
    for r in rects:
        mask.paste(255, r)
    for _ in range(4):
        grown = im.filter(ImageFilter.MaxFilter(3))
        im = Image.composite(im, grown, mask)
        mask = mask.filter(ImageFilter.MaxFilter(3))
    im.save(os.path.join(OUT, name + '.png'), optimize=True)


OUTFITS = {
    'hero': dict(body='male', skin='#b97b58', shirt='#15515c', sleeve='long', open_front=True, undershirt='#d8d3c6',
                 pants='#2b3550', jeans=True, shoes='#4a3322', hair='#211915', iris='#3a2a1c'),
    'townie_tee': dict(body='male', skin='#e0ad89', shirt='#8f2f2a', sleeve='short', pants='#3a4a68', jeans=True,
                       shoes='#d6d4cf', hair='#5a3d27', stubble=True),
    'flannel': dict(body='male_heavy', skin='#c68c65', shirt='#8c2a24', plaid2='#101010', pattern='plaid', sleeve='long',
                    open_front=True, undershirt='#d8d3c8', pants='#2c3a55', jeans=True, shoes='#4a3322', hair='#342925',
                    stubble=True),
    'hivis': dict(body='male', skin='#865838', shirt='#5f6b78', sleeve='long', vest='#c8f03a', pants='#8f805f',
                  shoes='#4a3322', hair='#17120f'),
    'polo': dict(body='male', skin='#986545', shirt='#4d6b3a', sleeve='short', collar=True, pants='#8a7a5a',
                 shoes='#3a2a1e', hair='#1a1410'),
    'old_timer': dict(body='male_heavy', skin='#e8b896', shirt='#7a8a9a', sleeve='long', collar=True, pants='#4a4a50',
                      shoes='#2a2420', hair='#b8b4ac', hair_style='bald', mustache=True, iris='#5a7080'),
    'woman_casual': dict(body='female', skin='#f0c4a0', shirt='#3f5f8a', sleeve='short', neck='v', pants='#24272e',
                         jeans=True, shoes='#28292c', hair='#c49a5a', hair_style='long', lip='#b04a4a', iris='#3f6a8a'),
    'woman_cardigan': dict(body='female', skin='#5e3b26', shirt='#6d5c4b', sleeve='long', open_front=True,
                           undershirt='#c9c3b5', pants='#555049', shoes='#2e241b', hair='#17120f', hair_style='long',
                           lip='#7a3f35'),
    'woman_red': dict(body='female', skin='#c68c65', shirt='#a8323a', sleeve='short', neck='v', pants='#2a3550',
                      jeans=True, shoes='#f0f0ea', hair='#2a1a12', hair_style='long', lip='#9a3a3a'),
    'patrol': dict(body='male_cap', skin='#a8724e', shirt='#0d1a59', sleeve='short', badge=True, pants='#080e38',
                   belt_color='#0a0a0c', shoes='#141416', hair='#17120f', patch='#c9a227', cap='#0a1240',
                   cap_badge=True),
    'deputy': dict(body='male_heavy_cap', skin='#e0ad89', shirt='#b59f72', sleeve='short', neck='v', badge=True,
                   pants='#3b3626', belt_color='#141414', shoes='#141416', hair='#8a5f34', patch='#6b4e2e',
                   cap='#5a4630', cap_badge=True),
}
cache = {}
for name, o in OUTFITS.items():
    base = o['body'].replace('_cap', '')
    if o['body'] not in cache:
        cache[o['body']] = texel_data(o['body'])
    paint(cache[o['body']], o, name)
    print('painted', name)
json.dump({k: v['body'] for k, v in OUTFITS.items()}, open(os.path.join(OUT, 'outfits.json'), 'w'), indent=1)

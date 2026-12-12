extends RefCounted
## Shared character rig (character look chunk, Dec 12 2026).
##
## Every part of every character in a batch is ONE shared mesh (a smooth
## rounded box) drawn through a MultiMesh, so a whole crowd is still one
## draw call, plus one for the pupils. Same 2 draw calls per crowd as the
## old 13-box rig: 0 new draw calls.
##
## What changed from the box rig:
## - Rounded, smooth-shaded parts (PS2-era look) instead of hard cubes.
## - A tapered chest (wide shoulders, narrow waist), hips, neck, a jaw.
##   The taper is done in the shader from per-instance custom data, so
##   it costs no extra mesh or draw call.
## - Knees and elbows: legs and arms are two parts each and bend.
## - A face: eye whites + pupils, brows, nose, mouth.
## - Hair (short, long, bald) and hats (cap, hard hat, cowboy hat).
## - Local outfits: townies, open flannel shirts, hi-vis road crews,
##   cardigans, cowboy hats; town patrol (navy) and county deputies (tan).
##
## Cost: 48 triangles per part (2 x 2 grid per side). Civilian 32 parts
## = 1,536 tris, hero 34 = 1,632, officer 33 = 1,584. No lights, no
## textures, shadows off.
##
## Callers use the same API as before (make_batch, make_eye_batch,
## style_*, tint*, draw_pose, draw_police_pose, draw_eyes, muzzle_xform,
## hide_range). Only the part counts changed. The hero's two gun slots
## and the officer's one weapon slot are still the LAST slots, so
## player.gd's "HERO_PARTS - 2 when unarmed" and police.gd's ranges hold.

# ---------------------------------------------------------------- slots
## Body slots (civilian layout; hero and police reuse it).
const S_CHEST := 0
const S_HIPS := 1
const S_BELT := 2
const S_NECK := 3
const S_HEAD := 4
const S_HAIR_TOP := 5
const S_HAIR_BACK := 6
const S_HAT_CROWN := 7
const S_HAT_BRIM := 8
const S_NOSE := 9
const S_MOUTH := 10
const S_BROW_L := 11
const S_BROW_R := 12
const S_EYE_L := 13
const S_EYE_R := 14
const S_THIGH_L := 15
const S_SHIN_L := 16
const S_SHOE_L := 17
const S_THIGH_R := 18
const S_SHIN_R := 19
const S_SHOE_R := 20
const S_UARM_L := 21
const S_FARM_L := 22
const S_HAND_L := 23
const S_UARM_R := 24
const S_FARM_R := 25
const S_HAND_R := 26
const S_PANEL_L := 27   # open shirt / vest / jacket, left front + side
const S_PANEL_R := 28   # right front + side
const S_PANEL_BACK := 29
const S_STRIPE := 30    # hi-vis stripe (civilian) / badge (police)
const S_BAG := 31       # backpack (civilian) / holster (police)

const BODY_PARTS := 32
const HERO_PARTS := 34    # + 32 gun slide, 33 gun grip (last two)
const POLICE_PARTS := 33  # + 32 weapon (last)

const HERO_GUN_SLIDE := 32
const HERO_GUN_GRIP := 33
const POLICE_WEAPON := 32

# ---------------------------------------------------------------- body
const SHOULDER_L := Vector3(-0.25, 1.47, 0.0)
const SHOULDER_R := Vector3(0.25, 1.47, 0.0)
const HIP_L := Vector3(-0.105, 0.88, 0.0)
const HIP_R := Vector3(0.105, 0.88, 0.0)
const UPPER_ARM := 0.29   # shoulder -> elbow
const FOREARM := 0.26     # elbow -> wrist
const HAND_DIST := 0.60   # shoulder -> hand centre on a straight arm
const THIGH := 0.42       # hip -> knee
const SHIN := 0.41        # knee -> ankle

# ---------------------------------------------------------------- colours
const NAVY := Color("#0d1a59")
const NAVY_DARK := Color("#080e38")
const DEPUTY_TAN := Color("#b59f72")
const DEPUTY_PANTS := Color("#3b3626")
const DEPUTY_HAT := Color("#6b4e2e")
const GOLD_BADGE := Color("#f2c230")
const EYE_DARK := Color("#14100c")
const EYE_WHITE := Color("#e8e4dc")
const LIP := Color("#7a3f35")
const BELT_DARK := Color("#1e1a17")
const GUN_METAL := Color("#8a919a")
const GUN_GRIP := Color("#a08050")
const SKINS := [
	Color("#f0c4a0"), Color("#e0ad89"), Color("#c68c65"),
	Color("#a8724e"), Color("#865838"), Color("#5e3b26"),
]
const HAIRS := [
	Color("#17120f"), Color("#342925"), Color("#5a3d27"),
	Color("#8a5f34"), Color("#c49a5a"), Color("#7a3a22"),
]
const GRAY_HAIRS := [Color("#9a9690"), Color("#c9c6c0"), Color("#6f6b66")]
const TEES := [
	Color("#a46147"), Color("#657c67"), Color("#a58750"), Color("#775a82"),
	Color("#527d92"), Color("#854e56"), Color("#c9c3b5"), Color("#2e3238"),
	Color("#8f2f2a"), Color("#3f5f8a"),
]
const FLANNELS := [Color("#8c2a24"), Color("#2f5a3a"), Color("#2c4470"), Color("#6b5a2a")]
const UNDERSHIRTS := [Color("#d8d3c8"), Color("#9ea3a8"), Color("#2b2b2e")]
const JEANS := [Color("#2c3a55"), Color("#3a4a68"), Color("#24272e")]
const KHAKIS := [Color("#8f805f"), Color("#555049"), Color("#47483a"), Color("#6a5c44")]
const CARDIGANS := [Color("#6d5c4b"), Color("#4b5560"), Color("#7a6a52")]
const HIVIS := [Color("#c8f03a"), Color("#ff8a1e")]
const STRIPE_SILVER := Color("#d9dde0")
const HARDHATS := [Color("#f2c81e"), Color("#eeeeea"), Color("#e8771c")]
const CAPS := [Color("#2a2f3a"), Color("#8f2f2a"), Color("#2f5a3a"), Color("#c9c3b5")]
const COWBOY_HATS := [Color("#6b4e2e"), Color("#2a221c"), Color("#c8b08a")]
const SNEAKERS := [Color("#28292c"), Color("#d6d4cf"), Color("#5a5f66")]
const BOOTS := [Color("#4a3322"), Color("#2e241b")]
const BAGS := [Color("#645146"), Color("#2e3a4a"), Color("#5a2e2e")]

## Look kinds.
enum Kind { TOWNIE, FLANNEL, HIVIS, ELDER, COWBOY, HERO, PATROL, DEPUTY }
enum Hair { SHORT, LONG, BALD }
enum Hat { NONE, CAP, HARDHAT, COWBOY, POLICE_CAP }
enum Outer { NONE, OPEN_SHIRT, VEST, CARDIGAN, JACKET }

## Rounded-box shape: grid per side and "squareness" (2 = sphere-like,
## higher = boxier). 2 x 2 per side = 48 triangles.
const MESH_SEGMENTS := 2
const MESH_POWER := 2.8

const SHADER_CODE := """
shader_type spatial;
render_mode cull_back, diffuse_lambert, specular_disabled;

// Per-instance taper from INSTANCE_CUSTOM (0 = no change):
//   x = top width change, y = bottom width change,
//   z = top depth change, w = bottom depth change.
// The unit mesh runs y = -0.5 (bottom) .. 0.5 (top).
void vertex() {
	float t = clamp(VERTEX.y + 0.5, 0.0, 1.0);
	VERTEX.x *= 1.0 + mix(INSTANCE_CUSTOM.y, INSTANCE_CUSTOM.x, t);
	VERTEX.z *= 1.0 + mix(INSTANCE_CUSTOM.w, INSTANCE_CUSTOM.z, t);
}

void fragment() {
	ALBEDO = COLOR.rgb;
	ROUGHNESS = 0.92;
}
"""

static var _hidden_part := Transform3D(Basis.from_scale(Vector3.ONE * 0.0001), Vector3.ZERO)
static var _part_mesh: ArrayMesh
static var _pupil_mesh: BoxMesh

var height := 1.8
var phase := 0.0
var stride := 0.0
var run_blend := 0.0
var duck := 0.0
var lean := 0.0
var kind: int = Kind.TOWNIE
var shirt: Color          # chest (the undershirt when the outer layer is open)
var sleeve: Color         # upper arm colour
var forearm: Color        # forearm colour (skin for short sleeves)
var pants: Color
var skin: Color
var hair_color: Color
var hair: int = Hair.SHORT
var hat: int = Hat.NONE
var hat_color: Color
var outer: int = Outer.NONE
var outer_color: Color
var stripe := false
var shoes: Color
var bag := false
var bag_color: Color
var build := 0.0          # -1 slim .. 1 broad (shoulder + hip taper)


# ---------------------------------------------------------------- batches
static func _get_part_mesh() -> ArrayMesh:
	if _part_mesh == null:
		_part_mesh = _rounded_box_mesh(MESH_SEGMENTS, MESH_POWER)
		var mat := ShaderMaterial.new()
		var sh := Shader.new()
		sh.code = SHADER_CODE
		mat.shader = sh
		_part_mesh.surface_set_material(0, mat)
	return _part_mesh


## Unit rounded box (extent -0.5..0.5 on every axis) with smooth
## normals: a cube grid pushed onto a superellipsoid. Triangles are
## wound clockwise seen from outside (Godot's front face).
static func _rounded_box_mesh(seg: int, power: float) -> ArrayMesh:
	var verts := PackedVector3Array()
	var norms := PackedVector3Array()
	var idx := PackedInt32Array()
	var faces := [
		[Vector3.RIGHT, Vector3.BACK, Vector3.UP],
		[Vector3.LEFT, Vector3.FORWARD, Vector3.UP],
		[Vector3.UP, Vector3.RIGHT, Vector3.BACK],
		[Vector3.DOWN, Vector3.RIGHT, Vector3.FORWARD],
		[Vector3.BACK, Vector3.LEFT, Vector3.UP],
		[Vector3.FORWARD, Vector3.RIGHT, Vector3.UP],
	]
	for face in faces:
		var n: Vector3 = face[0]
		var u: Vector3 = face[1]
		var v: Vector3 = face[2]
		var start := verts.size()
		for j in seg + 1:
			for i in seg + 1:
				var a := -1.0 + 2.0 * float(i) / float(seg)
				var b := -1.0 + 2.0 * float(j) / float(seg)
				var c := n + u * a + v * b
				var s := pow(pow(absf(c.x), power) + pow(absf(c.y), power) + pow(absf(c.z), power), 1.0 / power)
				var q := c / s
				var g := Vector3(
					signf(q.x) * pow(absf(q.x), power - 1.0),
					signf(q.y) * pow(absf(q.y), power - 1.0),
					signf(q.z) * pow(absf(q.z), power - 1.0))
				verts.append(q * 0.5)
				norms.append(g.normalized())
		for j in seg:
			for i in seg:
				var i0 := start + j * (seg + 1) + i
				var i1 := i0 + 1
				var i2 := i0 + seg + 1
				var i3 := i2 + 1
				_add_tri(verts, idx, i0, i1, i3, n)
				_add_tri(verts, idx, i0, i3, i2, n)
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = norms
	arrays[Mesh.ARRAY_INDEX] = idx
	var m := ArrayMesh.new()
	m.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return m


static func _add_tri(verts: PackedVector3Array, idx: PackedInt32Array, a: int, b: int, c: int, n: Vector3) -> void:
	var cr := (verts[b] - verts[a]).cross(verts[c] - verts[a])
	if cr.dot(n) > 0.0:
		idx.append_array([a, c, b])
	else:
		idx.append_array([a, b, c])


static func make_batch(capacity: int) -> MultiMeshInstance3D:
	var mesh := MultiMesh.new()
	mesh.transform_format = MultiMesh.TRANSFORM_3D
	mesh.use_colors = true
	mesh.use_custom_data = true
	mesh.mesh = _get_part_mesh()
	mesh.instance_count = capacity
	mesh.visible_instance_count = 0
	for i in capacity:
		mesh.set_instance_transform(i, _hidden_part)
		mesh.set_instance_custom_data(i, Color(0, 0, 0, 0))
	var batch := MultiMeshInstance3D.new()
	batch.multimesh = mesh
	batch.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return batch


## Pupil batch: one tiny dark box per eye, 2 instances per character
## (eye whites live in the body batch). 1 draw call per crowd.
static func make_eye_batch(capacity: int) -> MultiMeshInstance3D:
	if _pupil_mesh == null:
		var material := StandardMaterial3D.new()
		material.albedo_color = EYE_DARK
		material.roughness = 1.0
		_pupil_mesh = BoxMesh.new()
		_pupil_mesh.size = Vector3.ONE
		_pupil_mesh.material = material
	var mesh := MultiMesh.new()
	mesh.transform_format = MultiMesh.TRANSFORM_3D
	mesh.use_colors = false
	mesh.mesh = _pupil_mesh
	mesh.instance_count = capacity
	mesh.visible_instance_count = 0
	for i in capacity:
		mesh.set_instance_transform(i, _hidden_part)
	var batch := MultiMeshInstance3D.new()
	batch.multimesh = mesh
	batch.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return batch


## Hide a run of instances (downed officer, unarmed weapon slot).
static func hide_range(mesh: MultiMesh, first: int, count: int) -> void:
	for i in count:
		mesh.set_instance_transform(first + i, _hidden_part)


# ---------------------------------------------------------------- styles
static func _pick(rng: RandomNumberGenerator, list: Array) -> Color:
	return list[rng.randi_range(0, list.size() - 1)]


func style_civilian(rng: RandomNumberGenerator) -> void:
	height = rng.randf_range(1.62, 1.95)
	phase = rng.randf_range(0.0, TAU)
	build = rng.randf_range(-1.0, 1.0)
	skin = _pick(rng, SKINS)
	hair_color = _pick(rng, HAIRS)
	var roll := rng.randf()
	hair = Hair.LONG if roll < 0.3 else (Hair.BALD if roll < 0.4 else Hair.SHORT)
	hat = Hat.NONE
	outer = Outer.NONE
	stripe = false
	bag = rng.randf() < 0.22
	bag_color = _pick(rng, BAGS)
	shoes = _pick(rng, SNEAKERS)
	var k := rng.randf()
	if k < 0.36:
		kind = Kind.TOWNIE
		shirt = _pick(rng, TEES)
		pants = _pick(rng, JEANS) if rng.randf() < 0.6 else _pick(rng, KHAKIS)
		if rng.randf() < 0.3:
			hat = Hat.CAP
			hat_color = _pick(rng, CAPS)
		var short_sleeves := rng.randf() < 0.65
		sleeve = shirt
		forearm = skin if short_sleeves else shirt
	elif k < 0.58:
		kind = Kind.FLANNEL
		shirt = _pick(rng, UNDERSHIRTS)
		outer = Outer.OPEN_SHIRT
		outer_color = _pick(rng, FLANNELS)
		sleeve = outer_color
		forearm = outer_color
		pants = _pick(rng, JEANS)
		shoes = _pick(rng, BOOTS)
		if rng.randf() < 0.35:
			hat = Hat.CAP
			hat_color = _pick(rng, CAPS)
	elif k < 0.74:
		kind = Kind.HIVIS
		shirt = Color("#5f6b78") if rng.randf() < 0.5 else Color("#7d6f5a")
		outer = Outer.VEST
		outer_color = _pick(rng, HIVIS)
		stripe = true
		sleeve = shirt
		forearm = shirt if rng.randf() < 0.5 else skin
		pants = _pick(rng, KHAKIS) if rng.randf() < 0.5 else _pick(rng, JEANS)
		shoes = _pick(rng, BOOTS)
		hat = Hat.HARDHAT
		hat_color = _pick(rng, HARDHATS)
		if hair == Hair.LONG:
			hair = Hair.SHORT
		bag = false
	elif k < 0.88:
		kind = Kind.ELDER
		hair_color = _pick(rng, GRAY_HAIRS)
		shirt = _pick(rng, UNDERSHIRTS) if rng.randf() < 0.5 else _pick(rng, TEES)
		outer = Outer.CARDIGAN
		outer_color = _pick(rng, CARDIGANS)
		sleeve = outer_color
		forearm = outer_color
		pants = _pick(rng, KHAKIS)
		height = minf(height, 1.8)
	else:
		kind = Kind.COWBOY
		shirt = _pick(rng, TEES) if rng.randf() < 0.5 else _pick(rng, FLANNELS)
		sleeve = shirt
		forearm = shirt
		pants = _pick(rng, JEANS)
		shoes = _pick(rng, BOOTS)
		hat = Hat.COWBOY
		hat_color = _pick(rng, COWBOY_HATS)
		if hair == Hair.LONG and rng.randf() < 0.5:
			hair = Hair.SHORT


func style_hero() -> void:
	kind = Kind.HERO
	height = 1.84
	build = 0.6
	skin = Color("#bc805e")
	hair_color = Color("#2a201b")
	hair = Hair.SHORT
	shirt = Color("#d6d1c4")              # off-white tee
	outer = Outer.JACKET
	outer_color = Color("#15515c")        # the hero's teal, now a jacket
	sleeve = outer_color
	forearm = outer_color
	pants = Color("#2b3550")
	shoes = Color("#3e2c1e")
	hat = Hat.CAP
	hat_color = Color("#0f3b43")
	stripe = false
	bag = false


func style_police(rng: RandomNumberGenerator) -> void:
	height = rng.randf_range(1.75, 1.92)
	phase = rng.randf_range(0.0, TAU)
	build = rng.randf_range(0.2, 1.0)
	skin = _pick(rng, SKINS)
	hair_color = _pick(rng, HAIRS)
	hair = Hair.SHORT
	outer = Outer.NONE
	stripe = true   # badge
	bag = true      # holster
	shoes = Color("#141416")
	if rng.randf() < 0.5:
		kind = Kind.PATROL
		shirt = NAVY
		pants = NAVY_DARK
		hat = Hat.POLICE_CAP
		hat_color = NAVY_DARK
	else:
		kind = Kind.DEPUTY
		shirt = DEPUTY_TAN
		pants = DEPUTY_PANTS
		hat = Hat.COWBOY
		hat_color = DEPUTY_HAT
	sleeve = shirt
	forearm = shirt


func _is_cop() -> bool:
	return kind == Kind.PATROL or kind == Kind.DEPUTY


# ---------------------------------------------------------------- tint
## Colours for the 32 body slots. Called once per style.
func _body_colors() -> Array:
	var stripe_c := GOLD_BADGE if _is_cop() else STRIPE_SILVER
	var bag_c := Color("#0a0a0c") if _is_cop() else bag_color
	var brim_c := Color("#05060f") if hat == Hat.POLICE_CAP else hat_color
	var brow_c := hair_color.darkened(0.1)
	return [
		shirt, pants, BELT_DARK, skin, skin,
		hair_color, hair_color, hat_color, brim_c,
		skin.darkened(0.08), LIP, brow_c, brow_c,
		EYE_WHITE, EYE_WHITE,
		pants, pants, shoes, pants, pants, shoes,
		sleeve, forearm, skin, sleeve, forearm, skin,
		outer_color, outer_color, outer_color, stripe_c, bag_c,
	]


## Taper per body slot (see SHADER_CODE). `build` widens shoulders.
func _body_tapers() -> Array:
	var zero := Color(0, 0, 0, 0)
	var chest_taper := Color(0.10 + 0.06 * build, -0.20, 0.04, -0.06)
	var hips_taper := Color(-0.04, 0.06 - 0.04 * build, 0.0, 0.02)
	var head_taper := Color(0.02, -0.22, 0.0, -0.10)
	var thigh_taper := Color(0.08, -0.20, 0.06, -0.12)
	var shin_taper := Color(0.06, -0.24, 0.10, -0.20)
	var uarm_taper := Color(0.04, -0.10, 0.04, -0.06)
	var farm_taper := Color(0.06, -0.20, 0.04, -0.16)
	var shoe_taper := Color(-0.10, 0.04, 0.0, 0.0)
	var crown_taper := Color(-0.10, 0.04, -0.10, 0.04)
	var nose_taper := Color(-0.3, 0.1, -0.4, 0.0)
	return [
		chest_taper, hips_taper, zero, zero, head_taper,
		zero, zero, crown_taper, zero,
		nose_taper, zero, zero, zero,
		zero, zero,
		thigh_taper, shin_taper, shoe_taper, thigh_taper, shin_taper, shoe_taper,
		uarm_taper, farm_taper, zero, uarm_taper, farm_taper, zero,
		chest_taper, chest_taper, chest_taper, chest_taper, zero,
	]


func _apply(mesh: MultiMesh, first: int, colors: Array, tapers: Array) -> void:
	for i in colors.size():
		mesh.set_instance_color(first + i, colors[i])
		var t: Color = tapers[i] if i < tapers.size() else Color(0, 0, 0, 0)
		mesh.set_instance_custom_data(first + i, t)


func tint(mesh: MultiMesh, first: int, hero: bool = false) -> void:
	var colors := _body_colors()
	var tapers := _body_tapers()
	if hero:
		colors.append_array([GUN_METAL, GUN_GRIP])
	_apply(mesh, first, colors, tapers)


## Police colours: the 32 body slots (badge in the stripe slot, holster
## in the bag slot) + slot 32, the weapon. Badge is a BRIGHT colour, not
## metallic: the rig shader has no metallic channel.
func tint_police(mesh: MultiMesh, first: int) -> void:
	var colors := _body_colors()
	colors.append(Color("#1c1c20"))
	_apply(mesh, first, colors, _body_tapers())


# ---------------------------------------------------------------- motion
func animate(delta: float, speed: float, running: bool, cowering: bool, turn_lean: float) -> void:
	stride = lerpf(stride, clampf(speed / 1.45, 0.0, 1.0), minf(10.0 * delta, 1.0))
	run_blend = lerpf(run_blend, float(running), minf(8.0 * delta, 1.0))
	duck = lerpf(duck, float(cowering), minf(8.0 * delta, 1.0))
	lean = lerpf(lean, turn_lean, minf(9.0 * delta, 1.0))
	phase = fposmod(phase + delta * lerpf(2.8, lerpf(8.0, 13.0, run_blend), stride), TAU)


func _body_xform(base: Transform3D) -> Transform3D:
	var bob := lerpf(sin(phase) * 0.012, absf(sin(phase)) * lerpf(0.035, 0.079, run_blend), stride)
	var scale_ratio := height / 1.8
	var posture := Basis.from_euler(Vector3(-0.18 * run_blend * stride - 0.37 * duck, 0, lean))
	var proportions := Vector3(1.0, 1.0 - 0.14 * duck, 1.0) * scale_ratio
	return base * Transform3D(posture * Basis.from_scale(proportions), Vector3(0, bob - 0.055 * duck, 0))


func _swing() -> float:
	return sin(phase) * stride * lerpf(0.40, 0.88, run_blend)


## Knee bend for one leg: the leg bends most while it swings back and
## lifts. `side_phase` is phase for the left leg, phase + PI for the right.
func _knee(side_phase: float) -> float:
	var lift := maxf(0.0, cos(side_phase))
	return stride * (0.12 + lerpf(0.45, 1.05, run_blend) * lift) + 0.55 * duck


## Elbow bend for a swinging (not aiming) arm.
func _elbow() -> float:
	return 0.18 + stride * lerpf(0.15, 1.10, run_blend) + 1.25 * duck


## Pupils on the face (-Z side). Same body transform as the pose, so
## they track bob, lean and duck. `first` indexes 2 pupil instances.
func draw_eyes(mesh: MultiMesh, first: int, base: Transform3D) -> void:
	var body := _body_xform(base)
	_part(mesh, first, body, Vector3(0.019, 0.023, 0.012), Vector3(-0.05, 1.685, -0.121))
	_part(mesh, first + 1, body, Vector3(0.019, 0.023, 0.012), Vector3(0.05, 1.685, -0.121))


## Civilian (and hero) pose. Hero adds the two gun slots when armed.
func draw_pose(mesh: MultiMesh, first: int, base: Transform3D, hero: bool = false,
		armed: bool = false, gun_dip: float = 0.0, weapon_kind: String = "pistol") -> void:
	var swing := _swing()
	var body := _body_xform(base)
	var left_pitch := -swing * 0.78 - 1.35 * duck
	var aim := hero and armed
	var right_pitch := _armed_right_pitch(swing, gun_dip) if aim else swing * 0.78 - 1.35 * duck
	var right_arm := _limb(body, SHOULDER_R, right_pitch)
	if aim:
		right_arm.basis = right_arm.basis.rotated(body.basis.z.normalized(), 0.32)
	_draw_figure(mesh, first, base, body, swing, left_pitch, right_arm, 0.0 if aim else _elbow())

	if hero:
		if armed:
			# Hero gun: oversized on purpose (the real-scale pistol was ~30 px
			# of dark grey at the 6 m chase camera). Box sizes follow the
			# equipped weapon: SMG longer with a mag, shotgun thicker.
			var hand := _pistol_hand(body, swing, gun_dip)
			var dip_off := Vector3(0, -0.22 * gun_dip, 0.08 * gun_dip)
			var ws := _weapon_sizes(weapon_kind)
			_part(mesh, first + HERO_GUN_SLIDE, hand, ws[0], ws[1] + dip_off)
			_part(mesh, first + HERO_GUN_GRIP, hand, ws[2], ws[3] + dip_off)
		else:
			mesh.set_instance_transform(first + HERO_GUN_SLIDE, base * _hidden_part)
			mesh.set_instance_transform(first + HERO_GUN_GRIP, base * _hidden_part)


## Police pose on the same body. When `armed` (wanted >= the cop-pistol
## star level, or a driver who got out) the right arm holds the pistol
## low-ready and slot 32 shows it.
func draw_police_pose(mesh: MultiMesh, first: int, base: Transform3D, armed: bool = false) -> void:
	var swing := _swing()
	var body := _body_xform(base)
	var right_pitch := -0.42 + 0.15 * swing if armed else swing * 0.78
	var right_arm := _limb(body, SHOULDER_R, right_pitch)
	if armed:
		right_arm.basis = right_arm.basis.rotated(body.basis.z.normalized(), 0.32)
	_draw_figure(mesh, first, base, body, swing, -swing * 0.78, right_arm, 0.0 if armed else _elbow())
	if armed:
		var pistol_angle := Basis.from_euler(Vector3(-right_pitch - 0.24, -0.82, 0.0))
		var hand := right_arm * Transform3D(pistol_angle, Vector3(0, -HAND_DIST, 0))
		_part(mesh, first + POLICE_WEAPON, hand, Vector3(0.10, 0.09, 0.28), Vector3(0, 0.06, -0.13))
	else:
		mesh.set_instance_transform(first + POLICE_WEAPON, base * _hidden_part)


## The shared 32-slot body. `right_arm` is the right shoulder frame
## (already rolled for an aim); `right_elbow` 0 keeps that arm straight
## so the hand sits exactly where _pistol_hand puts the gun.
func _draw_figure(mesh: MultiMesh, first: int, base: Transform3D, body: Transform3D,
		swing: float, left_pitch: float, right_arm: Transform3D, right_elbow: float) -> void:
	# Torso.
	_part(mesh, first + S_CHEST, body, Vector3(0.43, 0.50, 0.25), Vector3(0, 1.27, 0))
	_part(mesh, first + S_HIPS, body, Vector3(0.37, 0.22, 0.23), Vector3(0, 0.94, 0))
	_part(mesh, first + S_BELT, body, Vector3(0.365, 0.05, 0.235), Vector3(0, 1.035, 0))
	_part(mesh, first + S_NECK, body, Vector3(0.11, 0.11, 0.11), Vector3(0, 1.545, 0.005))

	# Head + face.
	_part(mesh, first + S_HEAD, body, Vector3(0.20, 0.25, 0.23), Vector3(0, 1.67, 0))
	_part(mesh, first + S_NOSE, body, Vector3(0.035, 0.055, 0.045), Vector3(0, 1.655, -0.118))
	_part(mesh, first + S_MOUTH, body, Vector3(0.07, 0.016, 0.016), Vector3(0, 1.603, -0.108))
	_part(mesh, first + S_BROW_L, body, Vector3(0.062, 0.016, 0.02), Vector3(-0.05, 1.716, -0.112))
	_part(mesh, first + S_BROW_R, body, Vector3(0.062, 0.016, 0.02), Vector3(0.05, 1.716, -0.112))
	_part(mesh, first + S_EYE_L, body, Vector3(0.056, 0.036, 0.014), Vector3(-0.05, 1.685, -0.113))
	_part(mesh, first + S_EYE_R, body, Vector3(0.056, 0.036, 0.014), Vector3(0.05, 1.685, -0.113))

	# Hair.
	match hair:
		Hair.BALD:
			mesh.set_instance_transform(first + S_HAIR_TOP, base * _hidden_part)
			_part(mesh, first + S_HAIR_BACK, body, Vector3(0.205, 0.07, 0.07), Vector3(0, 1.66, 0.1))
		Hair.LONG:
			_part(mesh, first + S_HAIR_TOP, body, Vector3(0.22, 0.085, 0.245), Vector3(0, 1.775, 0.008))
			_part(mesh, first + S_HAIR_BACK, body, Vector3(0.23, 0.36, 0.09), Vector3(0, 1.6, 0.1))
		_:
			_part(mesh, first + S_HAIR_TOP, body, Vector3(0.215, 0.075, 0.24), Vector3(0, 1.772, 0.008))
			_part(mesh, first + S_HAIR_BACK, body, Vector3(0.21, 0.17, 0.07), Vector3(0, 1.7, 0.095))

	# Hats.
	match hat:
		Hat.CAP:
			_part(mesh, first + S_HAT_CROWN, body, Vector3(0.225, 0.09, 0.25), Vector3(0, 1.79, 0.005))
			_part(mesh, first + S_HAT_BRIM, body, Vector3(0.19, 0.022, 0.13), Vector3(0, 1.755, -0.165))
		Hat.POLICE_CAP:
			_part(mesh, first + S_HAT_CROWN, body, Vector3(0.25, 0.10, 0.27), Vector3(0, 1.8, 0.0))
			_part(mesh, first + S_HAT_BRIM, body, Vector3(0.2, 0.02, 0.12), Vector3(0, 1.755, -0.165))
		Hat.HARDHAT:
			_part(mesh, first + S_HAT_CROWN, body, Vector3(0.245, 0.13, 0.28), Vector3(0, 1.8, 0.0))
			_part(mesh, first + S_HAT_BRIM, body, Vector3(0.29, 0.022, 0.33), Vector3(0, 1.75, -0.01))
		Hat.COWBOY:
			_part(mesh, first + S_HAT_CROWN, body, Vector3(0.2, 0.15, 0.24), Vector3(0, 1.83, 0.0))
			_part(mesh, first + S_HAT_BRIM, body, Vector3(0.44, 0.022, 0.46), Vector3(0, 1.765, 0.0))
		_:
			mesh.set_instance_transform(first + S_HAT_CROWN, base * _hidden_part)
			mesh.set_instance_transform(first + S_HAT_BRIM, base * _hidden_part)

	# Legs: thigh from the hip, shin from the knee, shoe from the ankle.
	_leg(mesh, first + S_THIGH_L, body, HIP_L, swing + 0.12 * duck, _knee(phase))
	_leg(mesh, first + S_THIGH_R, body, HIP_R, -swing + 0.12 * duck, _knee(phase + PI))

	# Arms.
	var left_arm := _limb(body, SHOULDER_L, left_pitch)
	_arm(mesh, first + S_UARM_L, left_arm, _elbow())
	_arm(mesh, first + S_UARM_R, right_arm, right_elbow)

	# Outer layer: open shirt / vest / cardigan / jacket over the chest.
	if outer == Outer.NONE:
		mesh.set_instance_transform(first + S_PANEL_L, base * _hidden_part)
		mesh.set_instance_transform(first + S_PANEL_R, base * _hidden_part)
		mesh.set_instance_transform(first + S_PANEL_BACK, base * _hidden_part)
	else:
		var gap := 0.07 if outer == Outer.VEST else 0.05
		var pw := (0.45 - gap) * 0.5
		var px := gap * 0.5 + pw * 0.5
		var long_coat := outer == Outer.CARDIGAN or outer == Outer.JACKET
		var panel_len := 0.53 if long_coat else 0.5
		var cy := 1.255 if long_coat else 1.265
		_part(mesh, first + S_PANEL_L, body, Vector3(pw, panel_len, 0.265), Vector3(-px, cy, -0.004))
		_part(mesh, first + S_PANEL_R, body, Vector3(pw, panel_len, 0.265), Vector3(px, cy, -0.004))
		_part(mesh, first + S_PANEL_BACK, body, Vector3(0.45, panel_len, 0.06), Vector3(0, cy, 0.105))

	# Stripe: hi-vis band (civilian) or the badge (police).
	if _is_cop():
		_part(mesh, first + S_STRIPE, body, Vector3(0.06, 0.07, 0.02), Vector3(-0.1, 1.35, -0.131))
	elif stripe:
		_part(mesh, first + S_STRIPE, body, Vector3(0.455, 0.04, 0.275), Vector3(0, 1.2, -0.002))
	else:
		mesh.set_instance_transform(first + S_STRIPE, base * _hidden_part)

	# Bag (civilian backpack) or holster on the duty belt (police).
	if _is_cop():
		_part(mesh, first + S_BAG, body, Vector3(0.07, 0.15, 0.11), Vector3(0.21, 0.98, 0.0))
	elif bag:
		_part(mesh, first + S_BAG, body, Vector3(0.31, 0.38, 0.15), Vector3(0, 1.24, 0.19))
	else:
		mesh.set_instance_transform(first + S_BAG, base * _hidden_part)


## Thigh + shin + shoe. `slot` is the thigh slot; shin and shoe follow.
func _leg(mesh: MultiMesh, slot: int, body: Transform3D, hip: Vector3, pitch: float, knee: float) -> void:
	var thigh := _limb(body, hip, pitch)
	_part(mesh, slot, thigh, Vector3(0.2, THIGH + 0.08, 0.205), Vector3(0, -THIGH * 0.5, 0))
	var shin := thigh * Transform3D(Basis(Vector3.RIGHT, -knee), Vector3(0, -THIGH, 0))
	_part(mesh, slot + 1, shin, Vector3(0.16, SHIN + 0.07, 0.17), Vector3(0, -SHIN * 0.5, 0))
	# Keep the foot level-ish: undo most of the leg's pitch at the ankle.
	var ankle := shin * Transform3D(Basis(Vector3.RIGHT, (knee - pitch) * 0.7), Vector3(0, -SHIN, 0))
	_part(mesh, slot + 2, ankle, Vector3(0.12, 0.085, 0.26), Vector3(0, -0.02, -0.055))


## Upper arm + forearm + hand from a shoulder frame. `slot` is the
## upper-arm slot; forearm and hand follow. The elbow bends forward.
func _arm(mesh: MultiMesh, slot: int, shoulder: Transform3D, elbow: float) -> void:
	_part(mesh, slot, shoulder, Vector3(0.14, UPPER_ARM + 0.07, 0.145), Vector3(0, -UPPER_ARM * 0.5, 0))
	var fore := shoulder * Transform3D(Basis(Vector3.RIGHT, elbow), Vector3(0, -UPPER_ARM, 0))
	_part(mesh, slot + 1, fore, Vector3(0.12, FOREARM + 0.06, 0.12), Vector3(0, -FOREARM * 0.5, 0))
	_part(mesh, slot + 2, fore, Vector3(0.1, 0.12, 0.115), Vector3(0, -(HAND_DIST - UPPER_ARM), 0))


## Weapon box sizes by kind: [slide size, slide offset, grip size,
## grip offset, muzzle tip z]. One shared shader: the SHAPE is the read.
func _weapon_sizes(kind_name: String) -> Array:
	match kind_name:
		"smg":
			return [Vector3(0.16, 0.13, 0.62), Vector3(0, 0.06, -0.18),
				Vector3(0.09, 0.26, 0.09), Vector3(0, -0.08, 0.05), -0.49]
		"shotgun":
			return [Vector3(0.20, 0.16, 0.55), Vector3(0, 0.06, -0.18),
				Vector3(0.14, 0.14, 0.20), Vector3(0, -0.02, -0.12), -0.455]
		_:
			return [Vector3(0.16, 0.13, 0.40), Vector3(0, 0.06, -0.18),
				Vector3(0.10, 0.18, 0.11), Vector3(0, -0.03, -0.04), -0.38]


## Armed hero right-arm pitch: the aim pose holds the arm forward
## (0.90 rad) so the gun reads at the 6 m chase camera. Reload
## (`gun_dip` 0..1) lowers the arm toward the waist.
func _armed_right_pitch(swing: float, gun_dip: float) -> float:
	return 0.90 + 0.15 * swing - 0.55 * gun_dip


## Gun hand transform for the armed hero pose. Shared by draw_pose
## (gun slots) and muzzle_xform, so the flash/tracer always start at
## the drawn barrel tip.
func _pistol_hand(body: Transform3D, swing: float, gun_dip: float) -> Transform3D:
	var right_pitch := _armed_right_pitch(swing, gun_dip)
	var right_arm := _limb(body, SHOULDER_R, right_pitch)
	right_arm.basis = right_arm.basis.rotated(body.basis.z.normalized(), 0.32)
	var pistol_angle := Basis.from_euler(Vector3(-right_pitch - 0.60 - gun_dip * 0.65, -0.82, 0.0))
	return right_arm * Transform3D(pistol_angle, Vector3(0, -HAND_DIST, 0))


## Barrel-tip transform in the same local space draw_pose uses (base
## space). The player multiplies by its global transform. Only valid
## when armed; otherwise returns `base` unchanged.
func muzzle_xform(base: Transform3D, armed: bool, gun_dip: float = 0.0, weapon_kind: String = "pistol") -> Transform3D:
	if not armed:
		return base
	var swing := _swing()
	var body := _body_xform(base)
	var hand := _pistol_hand(body, swing, gun_dip)
	var dip_off := Vector3(0, -0.22 * gun_dip, 0.08 * gun_dip)
	var tip_z: float = float(_weapon_sizes(weapon_kind)[4])
	return hand * Transform3D(Basis(), Vector3(0, 0.06, tip_z) + dip_off)


static func _limb(body: Transform3D, pivot: Vector3, pitch: float) -> Transform3D:
	return body * Transform3D(Basis(Vector3.RIGHT, pitch), pivot)


static func _part(mesh: MultiMesh, index: int, parent: Transform3D, size: Vector3, center: Vector3) -> void:
	mesh.set_instance_transform(index, parent * Transform3D(Basis.from_scale(size), center))

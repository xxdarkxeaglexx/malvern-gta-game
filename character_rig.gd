extends RefCounted
## Shared box rig. All parts in a batch use one mesh, material, and draw surface.
## People chunk (Dec 12): near people, the player and cops are drawn as real
## PS2-style bodies (person_model.gd) posed by pose_model() below from the
## SAME walk numbers. While `use_model` is on, draw_pose / draw_police_pose
## hide the body boxes and only draw the held gun, moved to the body's real
## hand (`use_hand_origin` / `hand_origin`). Far people stay boxes, coloured
## from the same outfit so nobody changes clothes when they swap.

const BODY_PARTS := 13
const HERO_PARTS := 16
const POLICE_PARTS := 15
const NAVY := Color("#0d1a59")
const NAVY_DARK := Color("#080e38")
const GOLD_BADGE := Color("#f2c230")
const EYE_DARK := Color("#14100c")
const SHIRTS := [
	Color("#a46147"), Color("#657c67"), Color("#a58750"),
	Color("#775a82"), Color("#527d92"), Color("#854e56"),
]
const PANTS := [Color("#393d4b"), Color("#555049"), Color("#47483a")]
const SKINS := [Color("#c68c65"), Color("#e0ad89"), Color("#986545"), Color("#74462f")]
const HAIR := Color("#342925")
const SHOES := Color("#28292c")
## Civilian outfits (person_model.gd OUTFIT_BODY / assets/people/*.png):
## [outfit, shirt, pants, skin, hair] — the far box colours match the
## painted texture, so a person keeps their look at any distance.
const CIVILIAN_OUTFITS := [
	["townie_tee", Color("#8f2f2a"), Color("#3a4a68"), Color("#e0ad89"), Color("#5a3d27")],
	["flannel", Color("#8c2a24"), Color("#2c3a55"), Color("#c68c65"), Color("#342925")],
	["hivis", Color("#c8f03a"), Color("#8f805f"), Color("#865838"), Color("#17120f")],
	["polo", Color("#4d6b3a"), Color("#8a7a5a"), Color("#986545"), Color("#1a1410")],
	["old_timer", Color("#7a8a9a"), Color("#4a4a50"), Color("#e8b896"), Color("#b8b4ac")],
	["woman_casual", Color("#3f5f8a"), Color("#24272e"), Color("#f0c4a0"), Color("#c49a5a")],
	["woman_cardigan", Color("#6d5c4b"), Color("#555049"), Color("#5e3b26"), Color("#17120f")],
	["woman_red", Color("#a8323a"), Color("#2a3550"), Color("#c68c65"), Color("#2a1a12")],
]
## Police outfits: [outfit, shirt, pants, cap, skin].
const POLICE_OUTFITS := [
	["patrol", NAVY, NAVY_DARK, Color("#0a1240"), Color("#a8724e")],
	["deputy", Color("#b59f72"), Color("#3b3626"), Color("#5a4630"), Color("#e0ad89")],
]
const PersonModel = preload("res://person_model.gd")
static var _hidden_part := Transform3D(Basis.from_scale(Vector3.ONE * 0.0001), Vector3.ZERO)

static var _box: BoxMesh

var height := 1.8
var phase := 0.0
var stride := 0.0
var run_blend := 0.0
var duck := 0.0
var lean := 0.0
var shirt: Color
var pants: Color
var skin: Color
var hat := false
var bag := false
var hair := HAIR
var cap_color := NAVY_DARK
## person_model.gd outfit name (texture + body).
var outfit := "townie_tee"
## True while a person_model.gd body stands in for the boxes.
var use_model := false
## Held-gun boxes follow this hand point (base space) when set.
var use_hand_origin := false
var hand_origin := Vector3.ZERO


static func make_batch(capacity: int) -> MultiMeshInstance3D:
	if _box == null:
		var material := StandardMaterial3D.new()
		material.vertex_color_use_as_albedo = true
		material.roughness = 1.0
		_box = BoxMesh.new()
		_box.size = Vector3.ONE
		_box.material = material
	var mesh := MultiMesh.new()
	mesh.transform_format = MultiMesh.TRANSFORM_3D
	mesh.use_colors = true
	mesh.mesh = _box
	mesh.instance_count = capacity
	mesh.visible_instance_count = 0
	for i in capacity:
		mesh.set_instance_transform(i, _hidden_part)
	var batch := MultiMeshInstance3D.new()
	batch.multimesh = mesh
	batch.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return batch


## Eye batch: one tiny dark box per eye, 2 instances per character.
## VERIFIED mechanism for faces — the shared unit BoxMesh carries ONE
## colour per instance, so eyes cannot live in the body batch (they would
## need a second colour on the same instance). A second batch costs 1
## draw call per crowd, not per character.
static func make_eye_batch(capacity: int) -> MultiMeshInstance3D:
	var material := StandardMaterial3D.new()
	material.albedo_color = EYE_DARK
	material.roughness = 1.0
	var box := BoxMesh.new()
	box.size = Vector3.ONE
	box.material = material
	var mesh := MultiMesh.new()
	mesh.transform_format = MultiMesh.TRANSFORM_3D
	mesh.use_colors = false
	mesh.mesh = box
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


func style_civilian(rng: RandomNumberGenerator) -> void:
	height = rng.randf_range(1.65, 1.95)
	phase = rng.randf_range(0.0, TAU)
	var look: Array = CIVILIAN_OUTFITS[rng.randi_range(0, CIVILIAN_OUTFITS.size() - 1)]
	outfit = look[0]
	shirt = look[1]
	pants = look[2]
	skin = look[3]
	hair = look[4]
	# The painted bodies carry no hats or bags, so the far boxes don't
	# either (a hat would vanish when the person comes close).
	hat = false
	bag = false


func style_hero() -> void:
	outfit = "hero"
	height = 1.84
	shirt = Color("#15515c")
	pants = Color("#272c3d")
	skin = Color("#bc805e")
	hat = true


func style_police(rng: RandomNumberGenerator) -> void:
	height = rng.randf_range(1.75, 1.92)
	phase = rng.randf_range(0.0, TAU)
	# Navy town patrol or tan county deputy (visual only).
	var look: Array = POLICE_OUTFITS[rng.randi_range(0, POLICE_OUTFITS.size() - 1)]
	outfit = look[0]
	shirt = look[1]
	pants = look[2]
	cap_color = look[3]
	skin = look[4]
	hat = true  # police cap
	bag = false


func tint(mesh: MultiMesh, first: int, hero: bool = false) -> void:
	var colors := [
		shirt, skin, shirt.darkened(0.25) if hat else hair,
		pants, SHOES, pants, SHOES, shirt, skin, shirt, skin,
		shirt.darkened(0.25), Color("#645146"),
	]
	if hero:
		colors.append_array([Color("#ef9c41"), Color("#8a919a"), Color("#a08050")])
	for i in colors.size():
		mesh.set_instance_color(first + i, colors[i])


## Police colours, POLICE_PARTS slots: 0 torso, 1 head, 2 cap, 3 brim,
## 4/5 left leg+shoe, 6/7 right leg+shoe, 8/9 left arm+hand,
## 10/11 right arm+hand, 12 belt, 13 badge, 14 weapon (nightstick/pistol).
## Badge is a BRIGHT colour, not metallic — the shared rig material has
## no metallic channel, and a bright gold reads as a badge in flat light.
func tint_police(mesh: MultiMesh, first: int) -> void:
	var colors := [
		shirt, skin, cap_color, cap_color,
		pants, SHOES, pants, SHOES,
		shirt, skin, shirt, skin,
		Color("#0a0a0c"), GOLD_BADGE, Color("#1c1c20"),
	]
	for i in colors.size():
		mesh.set_instance_color(first + i, colors[i])


func animate(delta: float, speed: float, running: bool, cowering: bool, turn_lean: float) -> void:
	stride = lerpf(stride, clampf(speed / 1.45, 0.0, 1.0), minf(10.0 * delta, 1.0))
	run_blend = lerpf(run_blend, float(running), minf(8.0 * delta, 1.0))
	duck = lerpf(duck, float(cowering), minf(8.0 * delta, 1.0))
	lean = lerpf(lean, turn_lean, minf(9.0 * delta, 1.0))
	phase = fposmod(phase + delta * lerpf(2.8, lerpf(8.0, 13.0, run_blend), stride), TAU)


## Pose a person_model.gd body from this rig's walk numbers. Same body
## transform (bob, lean, duck, height) and the same limb pitches as
## draw_pose / draw_police_pose, so the body moves like the boxes did.
## `police` uses the officer's pistol arm; otherwise the hero aim arm.
func pose_model(model: PersonModel, base: Transform3D, armed: bool = false,
		gun_dip: float = 0.0, police: bool = false) -> void:
	var swing := _swing()
	model.transform = _body_xform(base)
	# Knees bend on the leg that is swinging forward (pitch rising).
	var knee := stride * lerpf(0.55, 1.05, run_blend)
	var knee_l := 0.05 + knee * maxf(0.0, cos(phase)) + 0.9 * duck
	var knee_r := 0.05 + knee * maxf(0.0, -cos(phase)) + 0.9 * duck
	var arm_l := -swing * 0.78 - 1.35 * duck
	var arm_r := swing * 0.78 - 1.35 * duck
	var roll_r := 0.0
	var elbow := 0.16 + 0.55 * run_blend * stride + 1.1 * duck
	var elbow_r := elbow
	if armed:
		arm_r = -0.42 + 0.15 * swing if police else _armed_right_pitch(swing, gun_dip)
		roll_r = 0.32
		elbow_r = 0.05
	model.set_limbs(swing + 0.12 * duck, -swing + 0.12 * duck, knee_l, knee_r,
		arm_l, arm_r, roll_r, elbow, elbow_r)


func _body_xform(base: Transform3D) -> Transform3D:
	var bob := lerpf(sin(phase) * 0.012, absf(sin(phase)) * lerpf(0.035, 0.079, run_blend), stride)
	var scale_ratio := height / 1.8
	var posture := Basis.from_euler(Vector3(-0.18 * run_blend * stride - 0.37 * duck, 0, lean))
	var proportions := Vector3(1.0, 1.0 - 0.14 * duck, 1.0) * scale_ratio
	return base * Transform3D(posture * Basis.from_scale(proportions), Vector3(0, bob - 0.055 * duck, 0))


func _swing() -> float:
	return sin(phase) * stride * lerpf(0.40, 0.88, run_blend)


## Two eye boxes on the face (-Z side of the head). Same body transform
## as draw_pose / draw_police_pose, so eyes track bob, lean and duck.
## `first` indexes 2 eye instances in an eye batch (left, right).
func draw_eyes(mesh: MultiMesh, first: int, base: Transform3D) -> void:
	var body := _body_xform(base)
	_box_part(mesh, first, body, Vector3(0.035, 0.05, 0.02), Vector3(-0.065, 1.59, -0.145))
	_box_part(mesh, first + 1, body, Vector3(0.035, 0.05, 0.02), Vector3(0.065, 1.59, -0.145))


func draw_pose(mesh: MultiMesh, first: int, base: Transform3D, hero: bool = false,
		armed: bool = false, gun_dip: float = 0.0, weapon_kind: String = "pistol") -> void:
	var swing := _swing()
	var body := _body_xform(base)
	if use_model:
		# The painted body is drawn by person_model.gd; boxes only for
		# the hero's held gun (slots 14/15), in the body's real hand.
		var shown := 14 if hero else BODY_PARTS
		for i in shown:
			mesh.set_instance_transform(first + i, base * _hidden_part)
		if hero and armed:
			var model_hand := _pistol_hand(body, swing, gun_dip)
			var model_dip := Vector3(0, -0.22 * gun_dip, 0.08 * gun_dip)
			var model_ws := _weapon_sizes(weapon_kind)
			_box_part(mesh, first + 14, model_hand, model_ws[0], model_ws[1] + model_dip)
			_box_part(mesh, first + 15, model_hand, model_ws[2], model_ws[3] + model_dip)
		return
	_box_part(mesh, first, body, Vector3(0.49, 0.54, 0.28), Vector3(0, 1.10, 0))
	_box_part(mesh, first + 1, body, Vector3(0.28, 0.28, 0.26), Vector3(0, 1.56, 0))
	_box_part(mesh, first + 2, body, Vector3(0.30, 0.10, 0.28), Vector3(0, 1.75, 0))

	var left_leg := _limb(body, Vector3(-0.13, 0.81, 0), swing + 0.12 * duck)
	var right_leg := _limb(body, Vector3(0.13, 0.81, 0), -swing + 0.12 * duck)
	_box_part(mesh, first + 3, left_leg, Vector3(0.17, 0.70, 0.17), Vector3(0, -0.35, 0))
	_box_part(mesh, first + 4, left_leg, Vector3(0.18, 0.14, 0.25), Vector3(0, -0.74, -0.045))
	_box_part(mesh, first + 5, right_leg, Vector3(0.17, 0.70, 0.17), Vector3(0, -0.35, 0))
	_box_part(mesh, first + 6, right_leg, Vector3(0.18, 0.14, 0.25), Vector3(0, -0.74, -0.045))

	var left_arm := _limb(body, Vector3(-0.32, 1.33, 0), -swing * 0.78 - 1.35 * duck)
	var right_pitch := _armed_right_pitch(swing, gun_dip) if armed else swing * 0.78 - 1.35 * duck
	var right_arm := _limb(body, Vector3(0.32, 1.33, 0), right_pitch)
	if armed:
		right_arm.basis = right_arm.basis.rotated(body.basis.z.normalized(), 0.32)
	_box_part(mesh, first + 7, left_arm, Vector3(0.15, 0.52, 0.15), Vector3(0, -0.24, 0))
	_box_part(mesh, first + 8, left_arm, Vector3(0.13, 0.13, 0.13), Vector3(0, -0.54, 0))
	_box_part(mesh, first + 9, right_arm, Vector3(0.15, 0.52, 0.15), Vector3(0, -0.24, 0))
	_box_part(mesh, first + 10, right_arm, Vector3(0.13, 0.13, 0.13), Vector3(0, -0.54, 0))

	if hat:
		_box_part(mesh, first + 11, body, Vector3(0.26, 0.035, 0.15), Vector3(0, 1.72, -0.18))
	else:
		mesh.set_instance_transform(first + 11, base * _hidden_part)
	if bag:
		_box_part(mesh, first + 12, body, Vector3(0.33, 0.40, 0.18), Vector3(0, 1.09, 0.20))
	else:
		mesh.set_instance_transform(first + 12, base * _hidden_part)

	if hero:
		_box_part(mesh, first + 13, body, Vector3(0.51, 0.13, 0.29), Vector3(0, 1.28, 0))
		if armed:
			# Hero gun: oversized on purpose — the real-scale pistol
			# (0.11 x 0.10 x 0.29) read as ~30 px of dark grey at the 6 m
			# chase-camera distance and Shane could not see it at all.
			# Slide + grip are now ~1.45x bigger and brighter gunmetal
			# (see tint: #8a919a / #a08050) so the gun reads at 720p.
			# Progression chunk: the box sizes follow the equipped
			# weapon — SMG reads longer with a mag, shotgun thicker.
			var hand := _pistol_hand(body, swing, gun_dip)
			var dip_off := Vector3(0, -0.22 * gun_dip, 0.08 * gun_dip)
			var ws := _weapon_sizes(weapon_kind)
			_box_part(mesh, first + 14, hand, ws[0], ws[1] + dip_off)
			_box_part(mesh, first + 15, hand, ws[2], ws[3] + dip_off)


## Weapon box sizes by kind: [slide size, slide offset, grip size,
## grip offset, muzzle tip z]. The tint stays the pistol gunmetal/tan
## for all three (one shared rig material) — the SHAPE is the read.
func _weapon_sizes(kind: String) -> Array:
	match kind:
		"smg":
			return [Vector3(0.16, 0.13, 0.62), Vector3(0, 0.06, -0.18),
				Vector3(0.09, 0.26, 0.09), Vector3(0, -0.08, 0.05), -0.49]
		"shotgun":
			return [Vector3(0.20, 0.16, 0.55), Vector3(0, 0.06, -0.18),
				Vector3(0.14, 0.14, 0.20), Vector3(0, -0.02, -0.12), -0.455]
		_:
			return [Vector3(0.16, 0.13, 0.40), Vector3(0, 0.06, -0.18),
				Vector3(0.10, 0.18, 0.11), Vector3(0, -0.03, -0.04), -0.38]


## Pistol hand transform for the armed hero pose (shared by draw_pose
## slots 14/15 and muzzle_xform, so the flash/tracer always originate
## at the drawn barrel tip). `gun_dip` 0..1 drops + tilts the gun for
## the reload dip; 0 = low-ready aim pose (muzzle down ~33 deg so the
## slide's top reads from the chase camera instead of just its rear face).
## Armed hero right-arm pitch: the aim pose holds the arm forward
## (pitch 0.90 rad) instead of hanging at the side (-0.42), so the
## pistol reads as a held gun at the 6 m chase-camera distance.
## Reload (`gun_dip` 0..1) lowers the arm toward the waist.
func _armed_right_pitch(swing: float, gun_dip: float) -> float:
	return 0.90 + 0.15 * swing - 0.55 * gun_dip


func _pistol_hand(body: Transform3D, swing: float, gun_dip: float) -> Transform3D:
	var right_pitch := _armed_right_pitch(swing, gun_dip)
	var right_arm := _limb(body, Vector3(0.32, 1.33, 0), right_pitch)
	right_arm.basis = right_arm.basis.rotated(body.basis.z.normalized(), 0.32)
	var pistol_angle := Basis.from_euler(Vector3(-right_pitch - 0.60 - gun_dip * 0.65, -0.82, 0.0))
	var hand := right_arm * Transform3D(pistol_angle, Vector3(0, -0.54, 0))
	if use_hand_origin:
		hand.origin = hand_origin
	return hand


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
	# Slide centre (0, 0.06, -0.18), half-length from the weapon table
	# -> tip at -0.38 (pistol), -0.49 (SMG), -0.455 (shotgun).
	var tip_z: float = float(_weapon_sizes(weapon_kind)[4])
	return hand * Transform3D(Basis(), Vector3(0, 0.06, tip_z) + dip_off)


## Police pose on the same rig: 15 boxes (see tint_police). Same limb
## swing as civilians; when `armed` (wanted >= 3) the right arm holds
## the pistol pose and slot 14 shows a pistol in the right hand.
## Tris: 15 boxes x 12 = 180 per officer (4 officers = 720).
func draw_police_pose(mesh: MultiMesh, first: int, base: Transform3D, armed: bool = false) -> void:
	var swing := _swing()
	var body := _body_xform(base)
	if use_model:
		# Painted officer body drawn by person_model.gd; only the pistol
		# (slot 14) stays a box, held in the body's real right hand.
		for i in 14:
			mesh.set_instance_transform(first + i, base * _hidden_part)
		if armed:
			var cop_pitch := -0.42 + 0.15 * swing
			var cop_arm := _limb(body, Vector3(0.32, 1.33, 0), cop_pitch)
			cop_arm.basis = cop_arm.basis.rotated(body.basis.z.normalized(), 0.32)
			var cop_angle := Basis.from_euler(Vector3(-cop_pitch - 0.24, -0.82, 0.0))
			var cop_hand := cop_arm * Transform3D(cop_angle, Vector3(0, -0.54, 0))
			if use_hand_origin:
				cop_hand.origin = hand_origin
			_box_part(mesh, first + 14, cop_hand, Vector3(0.10, 0.09, 0.28), Vector3(0, 0.06, -0.13))
		else:
			mesh.set_instance_transform(first + 14, base * _hidden_part)
		return
	_box_part(mesh, first, body, Vector3(0.56, 0.65, 0.30), Vector3(0, 1.08, 0))
	_box_part(mesh, first + 1, body, Vector3(0.28, 0.28, 0.28), Vector3(0, 1.56, 0))
	_box_part(mesh, first + 2, body, Vector3(0.32, 0.09, 0.32), Vector3(0, 1.74, 0))
	_box_part(mesh, first + 3, body, Vector3(0.30, 0.03, 0.14), Vector3(0, 1.70, -0.20))

	var left_leg := _limb(body, Vector3(-0.13, 0.81, 0), swing)
	var right_leg := _limb(body, Vector3(0.13, 0.81, 0), -swing)
	_box_part(mesh, first + 4, left_leg, Vector3(0.17, 0.70, 0.17), Vector3(0, -0.35, 0))
	_box_part(mesh, first + 5, left_leg, Vector3(0.18, 0.14, 0.25), Vector3(0, -0.74, -0.045))
	_box_part(mesh, first + 6, right_leg, Vector3(0.17, 0.70, 0.17), Vector3(0, -0.35, 0))
	_box_part(mesh, first + 7, right_leg, Vector3(0.18, 0.14, 0.25), Vector3(0, -0.74, -0.045))

	var left_arm := _limb(body, Vector3(-0.32, 1.33, 0), -swing * 0.78)
	var right_pitch := -0.42 + 0.15 * swing if armed else swing * 0.78
	var right_arm := _limb(body, Vector3(0.32, 1.33, 0), right_pitch)
	if armed:
		right_arm.basis = right_arm.basis.rotated(body.basis.z.normalized(), 0.32)
	_box_part(mesh, first + 8, left_arm, Vector3(0.15, 0.52, 0.15), Vector3(0, -0.24, 0))
	_box_part(mesh, first + 9, left_arm, Vector3(0.13, 0.13, 0.13), Vector3(0, -0.54, 0))
	_box_part(mesh, first + 10, right_arm, Vector3(0.15, 0.52, 0.15), Vector3(0, -0.24, 0))
	_box_part(mesh, first + 11, right_arm, Vector3(0.13, 0.13, 0.13), Vector3(0, -0.54, 0))

	_box_part(mesh, first + 12, body, Vector3(0.58, 0.08, 0.32), Vector3(0, 0.78, 0))
	_box_part(mesh, first + 13, body, Vector3(0.09, 0.11, 0.02), Vector3(-0.15, 1.20, -0.16))
	if armed:
		var pistol_angle := Basis.from_euler(Vector3(-right_pitch - 0.24, -0.82, 0.0))
		var hand := right_arm * Transform3D(pistol_angle, Vector3(0, -0.54, 0))
		_box_part(mesh, first + 14, hand, Vector3(0.10, 0.09, 0.28), Vector3(0, 0.06, -0.13))
	else:
		mesh.set_instance_transform(first + 14, base * _hidden_part)


static func _limb(body: Transform3D, pivot: Vector3, pitch: float) -> Transform3D:
	return body * Transform3D(Basis(Vector3.RIGHT, pitch), pivot)


static func _box_part(mesh: MultiMesh, index: int, parent: Transform3D, size: Vector3, center: Vector3) -> void:
	mesh.set_instance_transform(index, parent * Transform3D(Basis.from_scale(size), center))

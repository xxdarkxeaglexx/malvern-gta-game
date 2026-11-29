extends Node3D
## StreetLights — 10 cobra-head lamps along South Main St + Page Ave near
## their intersection (OSM centreline positions, 30 m spacing, alternating
## sides, 6.5 m off the centreline = 1.5 m past the 10 m road edge).
## The THREE lamps nearest the player get real shadowless OmniLights
## (phone budget: 3 local lights); the rest carry visible lamp heads and a
## static light pool on the road (terrain-following grid, alpha fades to
## the edge). Lamps switch on as twilight falls (darkness > 0.55) and off
## after dawn (darkness < 0.40). All lamp geometry is merged into one
## vertex-colored ArrayMesh (1 draw call); pools are one transparent mesh.

const ArtMeshBuilder = preload("res://art_mesh.gd")

const LAMP_COUNT := 10
const REAL_LIGHTS := 3
const POLE_HEIGHT := 7.0
const LIGHT_RANGE := 18.0
const LIGHT_ENERGY_NIGHT := 2.2

# [x, z, yaw, ground_y] — from artpass_layout.json (OSM centrelines).
const LAMPS := [
	[23.9, 30.2, 2.181, 26.73], [-4.0, 13.1, -0.961, 25.63],
	[-10.5, -19.0, 2.181, 25.78], [-47.5, -70.3, 2.211, 26.32],
	[-75.8, -86.6, -0.931, 26.11], [-83.1, -118.5, 2.210, 26.38],
	[-6.4, -53.9, 0.600, 26.81], [10.9, -81.6, -2.526, 28.02],
	[-62.9, -29.8, -2.507, 25.37], [-79.4, -1.5, 0.612, 24.92],
]

const POLE_COLOR := Color(0.16, 0.18, 0.17)
const HEAD_COLOR := Color(0.10, 0.10, 0.11)
const LAMP_FACE_COLOR := Color(1.0, 0.72, 0.38)
const POOL_COLOR := Color(1.0, 0.72, 0.38)

var _player: CharacterBody3D
var _sample_height: Callable
var _darkness := 0.0
var _lamps_on := false
var _lights: Array[OmniLight3D] = []
var _light_lamp := [-1, -1, -1]
var _retarget_timer := 0.0
var _face_mat: StandardMaterial3D
var _pool_mat: StandardMaterial3D
var _head_positions: Array[Vector3] = []


func setup(player: CharacterBody3D, sample_height: Callable) -> void:
	_player = player
	_sample_height = sample_height
	_build()


func set_darkness(d: float) -> void:
	_darkness = d
	var want_on := _lamps_on
	if not _lamps_on and d > 0.55:
		want_on = true
	elif _lamps_on and d < 0.40:
		want_on = false
	if want_on != _lamps_on:
		_lamps_on = want_on
	# Lamp faces glow with the dark: dim amber lens by day (albedo 0.22),
	# bright warm lamp at night (albedo 1.25). Unshaded + vertex color, so
	# the hue stays amber while the shared brightness ramps.
	var glow := clampf((d - 0.35) / 0.65, 0.0, 1.0)
	var g := 0.22 + glow * 1.03
	if _face_mat != null:
		_face_mat.albedo_color = Color(g, g, g, 1.0)
	if _pool_mat != null:
		_pool_mat.albedo_color.a = glow * 0.30
	var energy := 0.0
	if _lamps_on:
		energy = LIGHT_ENERGY_NIGHT * clampf((d - 0.45) / 0.55, 0.0, 1.0)
	for light in _lights:
		light.light_energy = energy


func is_on() -> bool:
	return _lamps_on


func debug_lights() -> String:
	## Probe-only: where are the three real lights and how strong are they?
	var parts: Array[String] = []
	for light in _lights:
		parts.append("%s e=%.2f" % [str(light.global_position), light.light_energy])
	return " ".join(parts)


func illumination_at(pos: Vector3) -> float:
	## Analytic light level at a point (probe acceptance test): the moon /
	## ambient floor plus the three real lamps' falloff. 1.0 ~ bright noon.
	var level := 0.12 + (1.0 - _darkness) * 0.9
	for light in _lights:
		if light.light_energy <= 0.01:
			continue
		var dist := light.global_position.distance_to(pos)
		if dist < LIGHT_RANGE:
			var fall := 1.0 - dist / LIGHT_RANGE
			level += light.light_energy * fall * fall * 0.55
	return level


func _process(delta: float) -> void:
	_retarget_timer -= delta
	if _retarget_timer <= 0.0:
		_retarget_timer = 0.5
		_retarget()


func _retarget() -> void:
	if _player == null or _lights.is_empty():
		return
	var focus := _player.global_position
	var order: Array[int] = []
	for i in LAMPS.size():
		order.append(i)
	# Nearest three lamps to the player (insertion sort, 10 items).
	order.sort_custom(func(a: int, b: int) -> bool:
		return Vector2(LAMPS[a][0], LAMPS[a][1]).distance_squared_to(Vector2(focus.x, focus.z)) \
			< Vector2(LAMPS[b][0], LAMPS[b][1]).distance_squared_to(Vector2(focus.x, focus.z)))
	for li in REAL_LIGHTS:
		var lamp_idx: int = order[li]
		if _light_lamp[li] == lamp_idx:
			continue
		_light_lamp[li] = lamp_idx
		_lights[li].global_position = _head_positions[lamp_idx]


func _build() -> void:
	var builder := ArtMeshBuilder.new()
	var face_builder := ArtMeshBuilder.new()
	var pool_builder := ArtMeshBuilder.new()
	for lamp in LAMPS:
		var x: float = lamp[0]
		var z: float = lamp[1]
		var yaw: float = lamp[2]
		var gy: float = lamp[3]
		var base := Vector3(x, gy, z)
		# Pole (8-sided prism) + arm toward the road + head box.
		builder.add_prism(base, 0.11, POLE_HEIGHT, 8, 0.0, POLE_COLOR)
		var dir := Vector3(-sin(yaw), 0, -cos(yaw))  # -Z after yaw = toward road
		var arm_start := base + Vector3(0, POLE_HEIGHT - 0.15, 0)
		var arm_end := arm_start + dir * 1.7
		builder.add_beam(arm_start, arm_end, 0.07, POLE_COLOR)
		builder.add_box(arm_end + Vector3(0, -0.08, 0), Vector3(0.75, 0.16, 0.32), yaw, HEAD_COLOR)
		# Lamp face (emissive quad under the head, facing DOWN at the street)
		# — separate builder so it can glow at night without lighting the poles.
		var face_c := arm_end + Vector3(0, -0.18, 0)
		var fx := Vector3(cos(yaw), 0, -sin(yaw)) * 0.32
		var fz := dir * 0.10
		face_builder.add_quad(
			face_c - fx + fz, face_c + fx + fz, face_c + fx - fz, face_c - fx - fz,
			LAMP_FACE_COLOR)
		_head_positions.append(arm_end + Vector3(0, -0.10, 0))
		# Static light pool on the road: terrain-following 5x5 grid, 7 m.
		# Sits at terrain + 0.12 — above the road ribbon on most stretches
		# (ribbon runs +0.11..+0.38 over terrain); where the ribbon is
		# higher the pool simply tucks under it at the road edge.
		var heights := PackedFloat32Array()
		var n := 5
		for iz in n:
			for ix in n:
				var px := x + (float(ix) / 4.0 - 0.5) * 7.0
				var pz := z + (float(iz) / 4.0 - 0.5) * 7.0
				heights.append(_sample_height.call(px, pz) + 0.12 - gy)
		pool_builder.add_grid_patch(
			Vector3(x, gy, z), Vector2(7.0, 7.0), 4, heights,
			Color(1.0, 0.72, 0.38, 0.55), Color(1.0, 0.72, 0.38, 0.0))

	var opaque_mat := StandardMaterial3D.new()
	opaque_mat.vertex_color_use_as_albedo = true
	opaque_mat.roughness = 0.85
	var opaque := MeshInstance3D.new()
	opaque.name = "LampPoles"
	opaque.mesh = builder.build()
	opaque.material_override = opaque_mat
	add_child(opaque)
	print("StreetLights: opaque_tris=%d" % builder.tri_count())

	_face_mat = StandardMaterial3D.new()
	_face_mat.vertex_color_use_as_albedo = true
	_face_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_face_mat.albedo_color = Color(0.22, 0.22, 0.22, 1.0)
	var faces := MeshInstance3D.new()
	faces.name = "LampFaces"
	faces.mesh = face_builder.build()
	faces.material_override = _face_mat
	add_child(faces)

	_pool_mat = StandardMaterial3D.new()
	_pool_mat.vertex_color_use_as_albedo = true
	_pool_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_pool_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_pool_mat.albedo_color = Color(1, 1, 1, 0.0)
	var pools := MeshInstance3D.new()
	pools.name = "LightPools"
	pools.mesh = pool_builder.build()
	pools.material_override = _pool_mat
	add_child(pools)

	for i in REAL_LIGHTS:
		var light := OmniLight3D.new()
		light.name = "StreetLight%d" % i
		light.shadow_enabled = false
		light.omni_range = LIGHT_RANGE
		light.omni_attenuation = 1.0
		light.light_color = Color(1.0, 0.72, 0.38)
		light.light_energy = 0.0
		add_child(light)
		_lights.append(light)
	_retarget()
	set_darkness(0.0)

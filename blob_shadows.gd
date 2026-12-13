extends Node3D
## Ground shadows for Hot Railed!!! (graphics option B2).
##
## A soft dark spot under every nearby car and person, PS2 / GTA III
## style, so they sit on the ground instead of floating. It is NOT a real
## shadow: the sun keeps shadows off and no light is added.
##
## ONE MultiMeshInstance3D = one draw call for every spot. Each spot is a
## flat 1 x 1 m quad with a soft rounded fade (shader, no texture),
## scaled per object: people about 1.5 m round, cars 3.1 x 6.0 m and
## tilted with the car on hills. Spots fade out with distance (people by
## 40 m, cars by 60 m) so nothing pops.
##
## Sources (read only, no other file is changed):
##   player (on foot), the player's car, traffic cars, police cars,
##   officers, parked cars, the mission car, and walking people.
## Godot 4.3, gl_compatibility.

const MAX_SPOTS := 96
const LIFT := 0.04  # m above the feet / wheels, stops flicker with the road

const PERSON_SIZE := Vector2(1.5, 1.5)  # m, width x length
const CAR_SIZE := Vector2(3.1, 6.0)  # body is 2.0 x 4.2: the soft edge must show past it
const PERSON_DARK := 0.65  # 0..1 at the centre of the spot
const CAR_DARK := 0.75

# The roads and sidewalks are drawn 0-0.5 m above the terrain, but only
# the terrain has collision. surface_lift.png (tools/bake_surface_lift.py)
# holds, per 4 m cell, how far the top visible surface sits above the
# terrain (value / 100 m; 0 = bare terrain). Spot height = terrain +
# lift, so a spot always lands on top of the road or sidewalk.
const LIFT_MAP := "res://assets/surface_lift.png"
const TERRAIN_SIZE := 5000.0
const BRIDGE_GAP := 1.0  # m: a car this far above the baked surface is on a bridge

const PERSON_FADE_START := 28.0  # m from the camera
const PERSON_FADE_END := 40.0
const CAR_FADE_START := 45.0
const CAR_FADE_END := 60.0

const SPOT_SHADER := """
shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_disabled, shadows_disabled, skip_vertex_transform;

uniform float pull = 0.18;  // m toward the camera

void vertex() {
	// The roads, sidewalks and grass have thin see-through layers
	// (puddles, patches, grass) a few cm above the collision floor.
	// Pull the spot a little toward the camera so it draws on top of
	// them, but not so far that it shows through a car body.
	vec3 v = (MODELVIEW_MATRIX * vec4(VERTEX, 1.0)).xyz;
	VERTEX = v - normalize(v) * pull;
	NORMAL = normalize((MODELVIEW_MATRIX * vec4(NORMAL, 0.0)).xyz);
}

void fragment() {
	// Soft rounded-square spot: squarer than a circle, so it fits a car
	// body, still round enough under a person.
	vec2 p = abs(UV - vec2(0.5)) * 2.0;
	float d = pow(pow(p.x, 3.0) + pow(p.y, 3.0), 1.0 / 3.0);
	float a = 1.0 - smoothstep(0.45, 1.0, d);
	ALBEDO = vec3(0.0);
	ALPHA = a * COLOR.a;
}
"""

var _main: Node = null
var _mmi: MultiMeshInstance3D = null
var _mm: MultiMesh = null
var _count := 0
var _last_people := 0
var _last_cars := 0
var _lift_img: Image = null
var _lift_n := 0
var _height_fn := Callable()


func setup(main: Node) -> void:
	_main = main
	var plane := PlaneMesh.new()
	plane.size = Vector2(1.0, 1.0)
	var shader := Shader.new()
	shader.code = SPOT_SHADER
	var mat := ShaderMaterial.new()
	mat.shader = shader
	# Draw after the road / grass see-through layers.
	mat.render_priority = 10
	plane.material = mat
	_mm = MultiMesh.new()
	_mm.transform_format = MultiMesh.TRANSFORM_3D
	_mm.use_colors = true
	_mm.mesh = plane
	_mm.instance_count = MAX_SPOTS
	_mm.visible_instance_count = 0
	_mmi = MultiMeshInstance3D.new()
	_mmi.name = "GroundSpots"
	_mmi.multimesh = _mm
	_mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	# Spots follow the camera everywhere, so never cull the whole batch
	# by its (stale) bounding box.
	_mmi.custom_aabb = AABB(Vector3(-5000, -500, -5000), Vector3(10000, 1000, 10000))
	add_child(_mmi)
	if _main.has_method("sample_height"):
		_height_fn = Callable(_main, "sample_height")
	var tex: Texture2D = load(LIFT_MAP)
	if tex != null:
		_lift_img = tex.get_image()
		_lift_n = _lift_img.get_width()
	else:
		push_error("BlobShadows: could not load " + LIFT_MAP)
	print("BlobShadows: max %d spots, 1 draw call, no lights, no shadows" % MAX_SPOTS)


## Debug / probes: how many spots were drawn last frame, split by kind.
func get_counts() -> Dictionary:
	return {"total": _count, "people": _last_people, "cars": _last_cars}


func _process(_delta: float) -> void:
	if _main == null or _mm == null:
		return
	var cam: Camera3D = get_viewport().get_camera_3d()
	if cam == null:
		_mm.visible_instance_count = 0
		return
	var eye: Vector3 = cam.global_position
	_count = 0
	_last_people = 0
	_last_cars = 0

	# Cars first: they matter most when the batch is full.
	var player_car: Node3D = _main.get("car") as Node3D
	_add_car(player_car, eye)
	var traffic: Node = _main.get("traffic") as Node
	if traffic != null:
		_add_car_list(traffic.get("_cars"), eye)
	var pcars: Node = _main.get("pcars") as Node
	if pcars != null:
		_add_car_list(pcars.get("_cars"), eye)
	var carjacking: Node = _main.get("carjacking") as Node
	if carjacking != null:
		_add_car_list(carjacking.get("_cars"), eye)
	var missions: Node = _main.get("missions") as Node
	if missions != null:
		_add_car(missions.get("target_car") as Node3D, eye)

	# People: the player on foot, officers, then the walking crowd.
	var player: Node3D = _main.get("player") as Node3D
	if player != null and not bool(player.get("is_in_car")):
		_add_person_node(player, eye)
	var police: Node = _main.get("police") as Node
	if police != null:
		var officers: Variant = police.get("_officers")
		if officers is Array:
			for off in officers:
				_add_person_node(off as Node3D, eye)
	var peds: Node = _main.get("pedestrians") as Node
	if peds != null:
		var crowd: Variant = peds.get("_crowd")
		if crowd is Array:
			for person in crowd:
				if person == null:
					continue
				var pos: Variant = person.get("position")
				if pos is Vector3:
					_add_person_at(pos, eye)

	_mm.visible_instance_count = _count


func _add_car_list(list: Variant, eye: Vector3) -> void:
	if not (list is Array):
		return
	for c in list:
		_add_car(c as Node3D, eye)


func _add_car(c: Node3D, eye: Vector3) -> void:
	if _count >= MAX_SPOTS or c == null or not is_instance_valid(c) or not c.is_visible_in_tree():
		return
	var pos: Vector3 = c.global_position
	var a: float = _fade(eye.distance_to(pos), CAR_FADE_START, CAR_FADE_END)
	if a <= 0.0:
		return
	# Tilt with the car (hills), sit just above the ground under it.
	var b: Basis = c.global_transform.basis.orthonormalized()
	var up: Vector3 = b.y
	# Parked cars sit 0.5 m up and never settle, so use the baked road
	# top, not the car origin. On a bridge the car is far above the
	# baked surface: then the car itself marks the deck.
	var ground: Vector3 = pos
	var top: float = _surface_y(pos.x, pos.z)
	if not is_nan(top) and pos.y - top < BRIDGE_GAP:
		ground.y = top
	var basis := Basis(b.x * CAR_SIZE.x, up, b.z * CAR_SIZE.y)
	_mm.set_instance_transform(_count, Transform3D(basis, ground + up * LIFT))
	_mm.set_instance_color(_count, Color(0, 0, 0, a * CAR_DARK))
	_count += 1
	_last_cars += 1


func _add_person_node(n: Node3D, eye: Vector3) -> void:
	if n == null or not is_instance_valid(n) or not n.is_visible_in_tree():
		return
	_add_person_at(n.global_position, eye)


func _add_person_at(pos: Vector3, eye: Vector3) -> void:
	if _count >= MAX_SPOTS:
		return
	var a: float = _fade(eye.distance_to(pos), PERSON_FADE_START, PERSON_FADE_END)
	if a <= 0.0:
		return
	# Feet can be on the terrain under a raised road: lift to the top.
	var y: float = pos.y
	var top: float = _surface_y(pos.x, pos.z)
	if not is_nan(top) and top > y and top - y < BRIDGE_GAP:
		y = top
	var basis := Basis(Vector3(PERSON_SIZE.x, 0, 0), Vector3.UP, Vector3(0, 0, PERSON_SIZE.y))
	_mm.set_instance_transform(_count, Transform3D(basis, Vector3(pos.x, y + LIFT, pos.z)))
	_mm.set_instance_color(_count, Color(0, 0, 0, a * PERSON_DARK))
	_count += 1
	_last_people += 1


## Top visible surface (terrain + road / sidewalk lift) at x, z, or NAN
## if the terrain height is not available.
func _surface_y(x: float, z: float) -> float:
	if not _height_fn.is_valid():
		return NAN
	var y: float = float(_height_fn.call(x, z))
	if _lift_img != null and _lift_n > 0:
		var cell: float = TERRAIN_SIZE / float(_lift_n)
		var cx: int = clampi(int((x + TERRAIN_SIZE * 0.5) / cell), 0, _lift_n - 1)
		var cz: int = clampi(int((z + TERRAIN_SIZE * 0.5) / cell), 0, _lift_n - 1)
		var v: float = _lift_img.get_pixel(cx, cz).r * 255.0
		if v > 0.5:
			y += v / 100.0
	return y


func _fade(dist: float, start: float, end: float) -> float:
	if dist >= end:
		return 0.0
	if dist <= start:
		return 1.0
	return 1.0 - (dist - start) / (end - start)

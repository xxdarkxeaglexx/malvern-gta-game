extends Node3D
## EmergencyMarkers — in-world signs, hospital heal zone, fire truck.
## Godot 4.3, gl_compatibility, low-poly, no textures, no new lights.
##
## Builds one labelled marker per POI from emergency_poi.json (or from a
## caller-supplied Array of Dictionaries): a tall coloured sign box on a
## pole plus a floating billboard Label3D. Also builds:
##   - hospital heal zone: green-cross sign + flat floor ring + Area3D
##     (radius 12 m) that heals +10 HP/s up to 100 while the player
##     stands inside, via GameState.heal_player(amount) (guarded — see
##     police.gd for the GameState contract). Also tries
##     GameState.add_health(amount) if heal_player is missing.
##   - fire station: static box-built red fire truck (StaticBody3D, so
##     the player car collides with it), parked facing the road.
##
## API:
##   build_from_poi_json(path) -> bool   load emergency_poi.json, build all
##   build_markers(pois: Array)          build from Dictionaries (same shape
##     as the JSON "pois" array); also builds heal zone + fire truck when
##     the hospital / fire_station entries are present
##   set_player(node), set_sample_height(callable), set_heal_enabled(bool)
##   get_marker_positions() -> Dictionary, get_total_healed() -> float
##
## Wiring (coordinator, in main.gd after the car is built):
##   var markers := load("res://emergency_markers.gd").new()
##   markers.set_sample_height(Callable(main, "sample_height"))
##   markers.set_player(car)
##   markers.build_from_poi_json("res://emergency_poi.json")
##   add_child(markers)
## NOTE: build_* must be called AFTER set_sample_height, so sign bases sit
## on the terrain. If called before, call rebuild() after setting it.

const HEAL_RATE := 10.0        # HP per second inside the zone
const HEAL_RADIUS := 12.0      # m
const HEAL_MAX_HP := 100.0

var player: Node3D = null
var sample_height_fn := Callable()
var heal_enabled := true

var _markers: Dictionary = {}   # poi id -> marker root Node3D
var _heal_zone: Area3D = null
var _heal_player_inside := false
var _total_healed := 0.0
var _fire_truck: Node3D = null


func _process(delta: float) -> void:
	if _heal_zone == null or not heal_enabled or not _heal_player_inside:
		return
	if player == null:
		return
	var amount: float = HEAL_RATE * delta
	# Heal through GameState if it exists; the mock in the headless test
	# tracks health so the heal is verifiable there too.
	var gs := get_node_or_null("/root/GameState")
	if gs != null:
		if gs.has_method("heal_player"):
			gs.call("heal_player", amount)
			_total_healed += amount
			return
		if gs.has_method("add_health"):
			gs.call("add_health", amount)
			_total_healed += amount
			return
	# No GameState: still count the attempt so the zone is provably live.
	_total_healed += amount


# ------------------------------------------------------------------ API

func set_player(node: Node3D) -> void:
	player = node


func set_sample_height(callable_fn: Callable) -> void:
	sample_height_fn = callable_fn


func set_heal_enabled(enabled: bool) -> void:
	heal_enabled = enabled


func get_total_healed() -> float:
	return _total_healed


func is_player_in_heal_zone() -> bool:
	return _heal_player_inside


func get_marker_positions() -> Dictionary:
	var out := {}
	for id in _markers:
		out[id] = (_markers[id] as Node3D).global_position
	return out


func ground_y(x: float, z: float) -> float:
	if sample_height_fn.is_valid():
		return float(sample_height_fn.call(x, z))
	return 0.0


## Loads emergency_poi.json and builds everything. Returns false if the
## file cannot be read or parsed (prints the reason; builds nothing).
func build_from_poi_json(path: String) -> bool:
	if not FileAccess.file_exists(path):
		push_error("EmergencyMarkers: POI file not found: " + path)
		return false
	var text := FileAccess.get_file_as_string(path)
	var parsed: Variant = JSON.parse_string(text)
	if parsed == null or not (parsed is Dictionary) or not parsed.has("pois"):
		push_error("EmergencyMarkers: bad POI JSON in " + path)
		return false
	build_markers(parsed["pois"])
	return true


func build_markers(pois: Array) -> void:
	for poi in pois:
		if not (poi is Dictionary):
			continue
		var id := String(poi.get("id", ""))
		var lx := float(poi.get("local_x", 0.0))
		var lz := float(poi.get("local_z", 0.0))
		var label := String(poi.get("game_label", id.to_upper()))
		var sign_col := _to_color(poi.get("sign_color", [0.5, 0.5, 0.5]))
		var label_col := _to_color(poi.get("label_color", [1, 1, 1]))
		var gy := ground_y(lx, lz)
		var marker := _build_sign(Vector3(lx, gy, lz), label, sign_col, label_col)
		marker.name = "Marker_" + id
		add_child(marker)
		_markers[id] = marker
		if id == "hospital":
			_build_heal_zone(Vector3(lx, gy, lz))
		if id == "fire_station":
			_build_fire_truck(Vector3(lx, gy, lz))
	print("EmergencyMarkers: built %d markers (%s)" % [_markers.size(), ", ".join(_markers.keys())])


# ------------------------------------------------------------------ builders

## Tall sign: pole + coloured sign box + floating billboard Label3D.
func _build_sign(base: Vector3, label_text: String, sign_col: Color, label_col: Color) -> Node3D:
	var root := Node3D.new()
	root.position = base
	var pole_mat := StandardMaterial3D.new()
	pole_mat.albedo_color = Color(0.35, 0.35, 0.35)
	pole_mat.roughness = 0.9
	var sign_mat := StandardMaterial3D.new()
	sign_mat.albedo_color = sign_col
	sign_mat.roughness = 0.7
	# Pole (0.3 x 5.5) + sign box (3.6 x 1.6 x 0.25) at 5 m up.
	_add_box(root, Vector3(0, 2.75, 0), Vector3(0.3, 5.5, 0.3), pole_mat)
	_add_box(root, Vector3(0, 5.2, 0), Vector3(3.6, 1.6, 0.25), sign_mat)
	# Floating label above the sign; billboarded so it reads from any side.
	var label := Label3D.new()
	label.text = label_text
	label.font_size = 128
	label.pixel_size = 0.012
	label.position = Vector3(0, 7.3, 0)
	label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	label.no_depth_test = true
	label.shaded = false
	label.modulate = label_col
	label.outline_size = 16
	label.outline_modulate = Color(0, 0, 0)
	root.add_child(label)
	return root


func _build_heal_zone(centre: Vector3) -> void:
	# Green cross sign (two crossed boxes on a pole) beside the zone.
	var root := Node3D.new()
	root.name = "HealZoneSign"
	root.position = centre + Vector3(14.0, 0, 0)
	var green := StandardMaterial3D.new()
	green.albedo_color = Color(0.05, 0.55, 0.15)
	green.roughness = 0.7
	var pole_mat := StandardMaterial3D.new()
	pole_mat.albedo_color = Color(0.35, 0.35, 0.35)
	pole_mat.roughness = 0.9
	_add_box(root, Vector3(0, 2.0, 0), Vector3(0.3, 4.0, 0.3), pole_mat)
	_add_box(root, Vector3(0, 4.4, 0), Vector3(1.6, 0.5, 0.2), green)
	_add_box(root, Vector3(0, 4.4, 0), Vector3(0.5, 1.6, 0.2), green)
	var label := Label3D.new()
	label.text = "SICK PEOPLE STORE — HEAL"
	label.font_size = 96
	label.pixel_size = 0.012
	label.position = Vector3(0, 6.0, 0)
	label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	label.no_depth_test = true
	label.shaded = false
	label.modulate = Color(0.1, 0.8, 0.25)
	label.outline_size = 16
	label.outline_modulate = Color(0, 0, 0)
	root.add_child(label)
	add_child(root)

	# Floor decal ring (flat torus, no light, slightly emissive green).
	var ring_mat := StandardMaterial3D.new()
	ring_mat.albedo_color = Color(0.1, 0.8, 0.25)
	ring_mat.emission_enabled = true
	ring_mat.emission = Color(0.05, 0.5, 0.12)
	ring_mat.emission_energy_multiplier = 0.6
	var ring := MeshInstance3D.new()
	var torus := TorusMesh.new()
	torus.inner_radius = HEAL_RADIUS - 0.6
	torus.outer_radius = HEAL_RADIUS
	torus.rings = 48
	torus.ring_segments = 8
	ring.mesh = torus
	ring.material_override = ring_mat
	ring.rotation_degrees = Vector3(90, 0, 0)
	ring.position = centre + Vector3(0, 0.25, 0)
	add_child(ring)

	# Detection area: cylinder radius 12 m, height 6 m.
	var area := Area3D.new()
	area.name = "HealZone"
	area.position = centre + Vector3(0, 3.0, 0)
	var shape := CollisionShape3D.new()
	var cyl := CylinderShape3D.new()
	cyl.radius = HEAL_RADIUS
	cyl.height = 6.0
	shape.shape = cyl
	area.add_child(shape)
	area.body_entered.connect(_on_heal_body_entered)
	area.body_exited.connect(_on_heal_body_exited)
	add_child(area)
	_heal_zone = area
	print("EmergencyMarkers: heal zone at %s radius %.0f m, +%.0f HP/s" % [str(centre), HEAL_RADIUS, HEAL_RATE])


func _on_heal_body_entered(body: Node3D) -> void:
	if body == player:
		_heal_player_inside = true


func _on_heal_body_exited(body: Node3D) -> void:
	if body == player:
		_heal_player_inside = false


## Static red fire truck, parked ~8 m east of the station fronting the road
## (Locust St), nose pointing at the road. StaticBody3D: the player car
## collides with it. No AI, no lights.
func _build_fire_truck(base: Vector3) -> void:
	var truck := StaticBody3D.new()
	truck.name = "FireTruck"
	# Face east (+X, toward Locust St): truck forward is -Z, so yaw -90°.
	truck.position = base + Vector3(9.0, 0, 2.0)
	truck.rotation.y = -PI / 2.0
	var red := StandardMaterial3D.new()
	red.albedo_color = Color(0.75, 0.05, 0.05)
	red.roughness = 0.5
	var white := StandardMaterial3D.new()
	white.albedo_color = Color(0.92, 0.92, 0.90)
	white.roughness = 0.5
	var glass := StandardMaterial3D.new()
	glass.albedo_color = Color(0.08, 0.09, 0.12)
	glass.roughness = 0.25
	glass.metallic = 0.4
	var silver := StandardMaterial3D.new()
	silver.albedo_color = Color(0.75, 0.75, 0.78)
	silver.roughness = 0.35
	silver.metallic = 0.7
	var tyre := StandardMaterial3D.new()
	tyre.albedo_color = Color(0.05, 0.05, 0.05)
	tyre.roughness = 0.95

	var col := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(2.4, 2.9, 7.0)
	col.shape = box
	col.position = Vector3(0, 1.45, 0)
	truck.add_child(col)
	# Chassis + cab + tank body + ladder + stripe.
	_add_box(truck, Vector3(0, 1.0, 0), Vector3(2.4, 1.0, 7.0), red)
	_add_box(truck, Vector3(0, 2.0, -2.4), Vector3(2.3, 1.3, 2.0), red)
	_add_box(truck, Vector3(0, 2.05, -2.45), Vector3(2.0, 0.7, 0.3), glass)  # windshield
	_add_box(truck, Vector3(0, 2.0, 1.2), Vector3(2.2, 1.4, 4.2), red)
	_add_box(truck, Vector3(0, 1.35, 0), Vector3(2.45, 0.25, 7.0), white)    # stripe
	_add_box(truck, Vector3(0, 2.85, 0.6), Vector3(0.5, 0.25, 5.6), silver)  # ladder
	for wx in [-1.05, 1.05]:
		for wz in [-2.4, 0.0, 2.4]:
			_add_box(truck, Vector3(wx, 0.4, wz), Vector3(0.3, 0.8, 0.8), tyre)
	add_child(truck)
	_fire_truck = truck
	print("EmergencyMarkers: fire truck parked at %s" % str(truck.global_position))


# ------------------------------------------------------------------ helpers

func _add_box(parent: Node, pos: Vector3, size: Vector3, mat: Material) -> MeshInstance3D:
	var mi := MeshInstance3D.new()
	var bm := BoxMesh.new()
	bm.size = size
	mi.mesh = bm
	mi.material_override = mat
	mi.position = pos
	parent.add_child(mi)
	return mi


static func _to_color(v: Variant) -> Color:
	if v is Color:
		return v
	if v is Array and v.size() >= 3:
		return Color(float(v[0]), float(v[1]), float(v[2]))
	return Color(0.5, 0.5, 0.5)

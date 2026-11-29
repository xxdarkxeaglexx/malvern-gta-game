extends Node3D
## Gas stations for the Malvern crime game (authenticity chunk).
## 7 stations sharing ONE local build (canopy, fascia, pillars,
## pumps, convenience store, pole sign), instanced at each site and
## merged into ONE ArrayMesh, 1 draw call, plus one Label3D per
## station on its pole sign. No textures, no lights.
## Godot 4.3, gl_compatibility, decoration only.

const ArtMeshBuilder = preload("res://art_mesh.gd")
const PedestrianManager = preload("res://pedestrians.gd")

const OFF_WHITE := Color(0.90, 0.91, 0.92)  # #E5E7EB canopy slab
const RED := Color(0.85, 0.15, 0.15)  # #D92626 fascia / pumps / sign
const YELLOW := Color(0.98, 0.80, 0.08)  # #FACC15 stripe / accents
const CHARCOAL := Color(0.12, 0.16, 0.22)  # #1F2937 pillars / tops / pole
const TAN := Color(0.78, 0.75, 0.71)  # #C8C0B4 convenience store
const GLASS := Color(0.08, 0.10, 0.14)  # dark-glass windows

# [name, x, z, yaw] — 7 stations.
const STATIONS := [
	["Phillips S Main", 404.9, 618.5, -1.074],
	["Phillips E Page", 953.7, -178.9, -2.875],
	["Edge 1 (MLK)", -1358.7, -1580.0, 1.571],
	["Edge 2 (MLK)", -1443.6, -1820.0, 1.571],
	["Edge 3 (MLK)", -1472.7, -2020.0, 1.571],
	["Edge 4 (MLK)", -1470.6, -2220.0, 1.571],
	["Edge 5 (MLK)", -1482.9, -2380.0, 1.571]
]

var _sample_height: Callable


func setup(sample_height: Callable) -> void:
	_sample_height = sample_height
	_build()


func _ground_y(x: float, z: float) -> float:
	if _sample_height.is_valid():
		return float(_sample_height.call(x, z))
	return 0.0


func _build() -> void:
	var b := ArtMeshBuilder.new()
	for i in STATIONS.size():
		_add_station(b, STATIONS[i], i)
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.roughness = 0.9
	var mi := MeshInstance3D.new()
	mi.name = "GasStations"
	mi.mesh = b.build()
	mi.material_override = mat
	add_child(mi)
	print("GasStations: stations=%d labels=%d tris=%d" % [STATIONS.size(), STATIONS.size(), b.tri_count()])
	_build_collision()


## Solid buildings chunk: the stations were visual only — the player
## (and cars) walked straight through the convenience store, the pumps
## and the canopy pillars. One StaticBody3D per station, on the same
## BUILDING_LAYER as the OSM building trimesh, with a BoxShape3D for
## every ground-level solid: the store, the 4 canopy pillars, the 4
## pumps and the pole-sign pole. The canopy slab / fascia / sign box
## sit 4-8 m up and need no collision (cars drive under the canopy and
## the forecourt stays drivable); the store roof band and the window
## quads sit flush on the store box and are covered by it.
func _build_collision() -> void:
	var shapes := 0
	for i in STATIONS.size():
		var st: Array = STATIONS[i]
		var sx: float = st[1]
		var sz: float = st[2]
		var yaw: float = st[3]
		var gy := _ground_y(sx, sz)
		var pos := Vector3(sx, gy, sz)
		var body := StaticBody3D.new()
		body.name = "GasStationCollision_%d" % i
		body.collision_layer |= PedestrianManager.BUILDING_LAYER
		add_child(body)
		# Store: 8 x 4 x 6 at local (11, 2.0, -2).
		_add_collision_box(body, pos, yaw, Vector3(11, 2.0, -2), Vector3(8, 4, 6))
		# Canopy pillars: 0.5 x 5.5 x 0.5 at local (+/-6, 2.75, +/-3.5).
		for px in [-6.0, 6.0]:
			for pz in [-3.5, 3.5]:
				_add_collision_box(body, pos, yaw, Vector3(px, 2.75, pz), Vector3(0.5, 5.5, 0.5))
		# Pumps: 0.7 x 1.3 x 0.5 at local (+/-3, 0.65, +/-1.5).
		for px in [-3.0, 3.0]:
			for pz in [-1.5, 1.5]:
				_add_collision_box(body, pos, yaw, Vector3(px, 0.65, pz), Vector3(0.7, 1.3, 0.5))
		# Pole-sign pole: 0.4 x 8 x 0.4 at local (-9, 4.0, 5).
		_add_collision_box(body, pos, yaw, Vector3(-9, 4.0, 5), Vector3(0.4, 8, 0.4))
		shapes += 10
	print("GasStations: collision_bodies=%d shapes=%d" % [STATIONS.size(), shapes])


## Adds a collision box to a station body, mirroring _add_box: same
## local centre / size / yaw, so the shape matches the visual exactly.
func _add_collision_box(body: StaticBody3D, station_pos: Vector3, yaw: float,
		local_centre: Vector3, size: Vector3) -> void:
	var world_centre := _rotate_local(local_centre, yaw) + station_pos
	var col := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = size
	col.shape = box
	col.position = world_centre
	col.rotation.y = yaw
	body.add_child(col)


func _add_station(b: ArtMeshBuilder, st: Array, index: int) -> void:
	var sx: float = st[1]
	var sz: float = st[2]
	var yaw: float = st[3]
	var gy := _ground_y(sx, sz)
	var pos := Vector3(sx, gy, sz)
	# Shared local build, facing +Z toward the road, origin at the
	# canopy centre, ground y = 0.
	_add_box(b, pos, yaw, Vector3(0, 5.5, 0), Vector3(14, 0.5, 8), 0.0, OFF_WHITE)  # canopy slab
	_add_box(b, pos, yaw, Vector3(0, 5.15, 0), Vector3(14.3, 0.4, 8.3), 0.0, RED)  # red fascia band
	_add_box(b, pos, yaw, Vector3(0, 5.42, 0), Vector3(14.35, 0.12, 8.35), 0.0, YELLOW)  # yellow stripe
	for px in [-6.0, 6.0]:
		for pz in [-3.5, 3.5]:
			_add_box(b, pos, yaw, Vector3(px, 2.75, pz), Vector3(0.5, 5.5, 0.5), 0.0, CHARCOAL)  # pillars
	for px in [-3.0, 3.0]:
		for pz in [-1.5, 1.5]:
			_add_box(b, pos, yaw, Vector3(px, 0.65, pz), Vector3(0.7, 1.3, 0.5), 0.0, RED)  # pump body
			_add_box(b, pos, yaw, Vector3(px, 1.35, pz), Vector3(0.72, 0.15, 0.52), 0.0, CHARCOAL)  # pump top
			_add_box(b, pos, yaw, Vector3(px, 0.9, pz + 0.30), Vector3(0.2, 0.3, 0.1), 0.0, YELLOW)  # pump accent
	_add_box(b, pos, yaw, Vector3(11, 2.0, -2), Vector3(8, 4, 6), 0.0, TAN)  # convenience store
	_add_box(b, pos, yaw, Vector3(11, 4.1, -2), Vector3(8.3, 0.4, 6.3), 0.0, CHARCOAL)  # store roof band
	_add_box(b, pos, yaw, Vector3(9.5, 1.6, 1.03), Vector3(1.5, 1.8, 0.06), 0.0, GLASS)  # window
	_add_box(b, pos, yaw, Vector3(12.5, 1.6, 1.03), Vector3(1.5, 1.8, 0.06), 0.0, GLASS)  # window
	_add_box(b, pos, yaw, Vector3(-9, 4.0, 5), Vector3(0.4, 8, 0.4), 0.0, CHARCOAL)  # pole-sign pole
	_add_box(b, pos, yaw, Vector3(-9, 7.0, 5), Vector3(7.0, 2.2, 0.3), 0.0, RED)  # pole-sign box
	# Pole-sign label, one per station, on the front face of the sign box.
	var sign_centre := _rotate_local(Vector3(-9, 7.0, 5), yaw) + pos
	var facing := Vector3(sin(yaw), 0.0, cos(yaw))
	var label := Label3D.new()
	label.name = "GasSignLabel_%d" % index
	label.text = "SWERVIN MERVIN\nSTUPID STOP"
	label.font_size = 128
	label.pixel_size = 0.0057
	label.shaded = false
	label.no_depth_test = false
	label.billboard = BaseMaterial3D.BILLBOARD_DISABLED
	label.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.modulate = Color(1, 1, 1)
	label.outline_size = 8
	label.outline_modulate = Color(0, 0, 0)
	label.position = sign_centre + facing * 0.20
	label.rotation.y = yaw
	add_child(label)


## Adds a local box at the station: world_centre = station_pos +
## rotate_y(local_centre, yaw), world_yaw = yaw + local_yaw.
func _add_box(b: ArtMeshBuilder, station_pos: Vector3, yaw: float,
		local_centre: Vector3, size: Vector3, local_yaw: float, color: Color) -> void:
	var world_centre := _rotate_local(local_centre, yaw) + station_pos
	b.add_box(world_centre, size, yaw + local_yaw, color)


## Rotate a local offset around Y (Godot yaw): x' = x*c + z*s,
## z' = -x*s + z*c.
func _rotate_local(p: Vector3, yaw: float) -> Vector3:
	var c := cos(yaw)
	var s := sin(yaw)
	return Vector3(p.x * c + p.z * s, p.y, -p.x * s + p.z * c)

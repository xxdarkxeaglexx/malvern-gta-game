extends Node3D
## Carjacking chunk — parked civilian cars the player can steal.
## Godot 4.3, gl_compatibility, no new lights, no new audio.
##
## 12 parked cars around town (curbs on the real downtown patrol loop,
## South Main St, and the two downtown Swervin Mervin Stupid Stop
## stations), built exactly like the Repo target car: a car.gd
## CharacterBody3D with a KayKit model, physics off until entered,
## own chase camera, in group "cars" so player._car_in_range() finds
## them. Stealing is detected by main.gd via player.entered_car:
## a car with meta parked_civilian=true and stolen=false is a steal.
##
## Spots are offset ~4-5 m off the road centreline (kerb side), never
## inside a building footprint, never within 100 m of the Repo lot
## (205,-85) or the Repo garage (-28,-178), never near the hospital
## heal zone or the fire station. spot_clear() re-checks a position
## with the same two-part test as player._exit_spot_blocked (sphere
## overlap + downward ray from above the roofs); the --carjack probe
## fails the run if any spot is not clear.

const CarScript = preload("res://car.gd")

const SEDAN := "res://assets/kaykit/car_sedan.gltf"
const HATCHBACK := "res://assets/kaykit/car_hatchback.gltf"
const TAXI := "res://assets/kaykit/car_taxi.gltf"
const WAGON := "res://assets/kaykit/car_stationwagon.gltf"

# [x, z, yaw, model] — see the header for how each was placed.
const SPOTS := [
	[-66.8, -92.2, 0.637, SEDAN],      # W0-W1 loop kerb
	[-144.7, -201.8, 0.603, HATCHBACK], # W1-W2 loop kerb
	[-130.6, -270.5, -1.358, TAXI],     # W2-W3 loop kerb
	[-26.7, -314.2, -0.958, WAGON],     # W3-W4 loop kerb
	[31.0, -292.1, -2.914, SEDAN],      # W4-W5 loop kerb, far side (23.2,-290.3 was blocked by a building wall)
	[-71.1, -84.6, -2.505, HATCHBACK],  # W6-W0 loop kerb (far side)
	[-7.6, 5.3, 0.61, SEDAN],           # South Main, west kerb by spawn
	[-22.3, -33.3, 0.61, WAGON],        # South Main, 40 m up the road
	[399.2, 621.6, -1.074, HATCHBACK],  # Phillips S Main forecourt (was 412.9, 628.5 — INSIDE the store box; solid-buildings chunk moved it to the open forecourt, local (0, 6.5), clear of store/pumps/pillars)
	[396.9, 628.5, -1.074, TAXI],       # Phillips S Main forecourt
	[961.7, -168.9, -2.875, SEDAN],     # Phillips E Page forecourt
	[945.7, -168.9, -2.875, HATCHBACK], # Phillips E Page forecourt
]

const REPO_LOT := Vector3(205.0, 0.0, -85.0)
const REPO_GARAGE := Vector3(-28.0, 0.0, -178.0)

var _sample_height: Callable
var _cam_stick: Control = null
var _cars: Array = []  # the parked CharacterBody3D cars, in SPOTS order
var _spots: Array = []  # Vector3 spawn positions, same order


func setup(sample_height_fn: Callable, cam_stick: Control) -> void:
	_sample_height = sample_height_fn
	_cam_stick = cam_stick


func _ready() -> void:
	for i in SPOTS.size():
		var s: Array = SPOTS[i]
		var pos := Vector3(float(s[0]), 0.0, float(s[1]))
		var gy := _ground_y(pos.x, pos.z)
		var tc := CharacterBody3D.new()
		tc.name = "ParkedCar_%d" % i
		tc.set_script(CarScript)
		if "car_scene_path" in tc:
			tc.set("car_scene_path", String(s[3]))
		tc.position = Vector3(pos.x, gy + 0.5, pos.z)
		tc.rotation.y = float(s[2])
		add_child(tc)
		tc.add_to_group("cars")
		tc.set_physics_process(false)  # parked until the player enters it
		tc.set_meta("parked_civilian", true)
		tc.set_meta("stolen", false)
		# Chase camera: player.enter_car looks it up by this exact path.
		var arm := SpringArm3D.new()
		arm.name = "CameraArm"
		arm.position = Vector3(0, 2.2, 0)
		arm.spring_length = 9.0
		arm.margin = 0.5
		arm.rotation_degrees = Vector3(-15, 0, 0)
		tc.add_child(arm)
		var cam := Camera3D.new()
		cam.name = "ChaseCamera"
		cam.fov = 65.0
		arm.add_child(cam)
		if _cam_stick != null and tc.has_method("set_camera_stick"):
			tc.set_camera_stick(_cam_stick)
		_cars.append(tc)
		_spots.append(tc.position)
	print("Carjacking: %d parked cars (%s)" % [_cars.size(), str(_spots)])


func parked_cars() -> Array:
	return _cars.duplicate()


func parked_count() -> int:
	return _cars.size()


func spawn_positions() -> Array:
	return _spots.duplicate()


func is_parked_civilian(car: Node) -> bool:
	return car != null and is_instance_valid(car) and bool(car.get_meta("parked_civilian", false))


func is_stolen(car: Node) -> bool:
	return car != null and is_instance_valid(car) and bool(car.get_meta("stolen", false))


func mark_stolen(car: Node) -> void:
	if car != null and is_instance_valid(car):
		car.set_meta("stolen", true)


## Fresh run (quit to menu): every parked car back on its spot,
## un-stolen, parked. Safe to call while paused; the player has
## already been put on foot by player.respawn().
func reset() -> void:
	for i in _cars.size():
		var tc: CharacterBody3D = _cars[i]
		if tc == null or not is_instance_valid(tc):
			continue
		tc.set("speed", 0.0)
		tc.velocity = Vector3.ZERO
		tc.set_physics_process(false)
		tc.global_position = _spots[i]
		tc.rotation.y = float(SPOTS[i][2])
		tc.set_meta("stolen", false)
		# Progression chunk: a fresh run clears the impound lot too —
		# the player's sedan is back at its spawn, free (the lot does
		# not persist across quit-to-menu; see progression.gd).
		if tc.has_meta("impounded"):
			tc.remove_meta("impounded")


func _ground_y(x: float, z: float) -> float:
	if _sample_height.is_valid():
		return float(_sample_height.call(x, z))
	return 0.0


## True if a player capsule at `pos` would be clear — same two-part
## test as player._exit_spot_blocked: (1) a sphere at capsule height
## overlapping any collider (walls, the fire truck, another car);
## (2) a downward ray from above the tallest roof (a first hit well
## above the ground is a roof, i.e. the spot is under / inside a
## building). The parked cars themselves are excluded from both
## queries (a car at its own spot is not an obstruction). Used by the
## --carjack probe to prove every spot.
func spot_clear(pos: Vector3) -> bool:
	var space: PhysicsDirectSpaceState3D = get_world_3d().direct_space_state
	if space == null:
		return true
	var exclude: Array[RID] = []
	for tc in _cars:
		if tc != null and is_instance_valid(tc) and tc is CollisionObject3D:
			exclude.append((tc as CollisionObject3D).get_rid())
	var ground: float = _ground_y(pos.x, pos.z)
	var sphere := SphereShape3D.new()
	sphere.radius = 0.45
	var params := PhysicsShapeQueryParameters3D.new()
	params.shape = sphere
	params.transform = Transform3D(Basis(), Vector3(pos.x, ground + 0.9, pos.z))
	params.collision_mask = 1
	params.exclude = exclude
	var hits: Array = space.intersect_shape(params, 4)
	if not hits.is_empty():
		return false
	var ray := PhysicsRayQueryParameters3D.create(
		Vector3(pos.x, ground + 20.0, pos.z),
		Vector3(pos.x, ground - 1.0, pos.z), 1, exclude)
	var hit: Dictionary = space.intersect_ray(ray)
	if hit.is_empty():
		return true
	var hit_y: float = (hit["position"] as Vector3).y
	return hit_y <= ground + 1.0

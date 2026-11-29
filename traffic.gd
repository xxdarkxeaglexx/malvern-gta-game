extends Node3D
## TrafficManager — civilian traffic cars for the Malvern crime game.
## Godot 4.3, gl_compatibility, no new lights, no new audio.
##
## 9 civilian cars (KayKit sedan / hatchback / station wagon / taxi —
## NOT police) driving three real-road loops at city speeds (8–12 m/s):
##   Loop A — the police downtown patrol loop (pcars.patrol_waypoints,
##     real OSM road vertices, 7 waypoints).
##   Loop B — South Main loop, 34 waypoints, 1456 m.
##   Loop C — East Page loop, 30 waypoints, 1363 m.
## Loops B/C were built from real OSM road vertices in
## assets/pedestrian_routes.json (footways=0 edges, two disjoint BFS
## paths between the same junctions = a closed road loop), simplified
## to waypoints ~30 m apart so the steering follows the road, not a
## chord across a block.
##
## Arcade waypoint follower reusing the police_car.gd _drive_toward
## math (CharacterBody3D, bicycle steering, terrain-following via the
## sample_height Callable). No VehicleBody3D (PS1-pack verdict).
##
## Following rule: a vehicle directly ahead within 12 m makes this car
## match its speed; within 8.5 m it stops behind it. After a collision
## with another vehicle the car is stunned ~2 s, then resumes its route.
## A car blocked (speed < 0.5 m/s, far from its waypoint, not
## following) for 3 s skips to its next waypoint instead of grinding.
##
## Traffic cars are NOT in group "cars", carry no parked_civilian meta,
## and have no chase camera — the player can never enter or steal one.
## The steal prompt only fires for parked cars and stopped police cars
## (carjacking rules, unchanged). Traffic cars never chase, never react
## to wanted, never leave the roads.
##
## API:
##   setup(sample_height_fn, player_car, player, police_cars_manager)
##   cars_count(), get_car_speeds(), get_car_positions(), get_traffic_cars()
##   debug_car_state(idx) -> Dictionary
##   debug_place_car(idx, pos, yaw, wp := -1), debug_hold_car(idx, pos, yaw, wp := -1)
##   debug_unhold_car(idx), set_headlights_all(on)
##   loop_waypoints(loop_idx) -> Array[Vector3]

const KayKitCar = preload("res://kaykit_car.gd")
const CarDetail = preload("res://car_detail.gd")

const SEDAN := "res://assets/kaykit/car_sedan.gltf"
const HATCHBACK := "res://assets/kaykit/car_hatchback.gltf"
const WAGON := "res://assets/kaykit/car_stationwagon.gltf"
const TAXI := "res://assets/kaykit/car_taxi.gltf"
const MODELS := [SEDAN, HATCHBACK, WAGON, TAXI]
# Cruise speeds, m/s (city speeds 8–12): staggered per car so loops
# do not run in lockstep; the following rule sorts out the meetings.
const CRUISE_SPEEDS := [9.0, 11.0, 8.5, 10.5, 8.0, 12.0, 9.5, 10.0, 11.5]
const CAR_COUNT := 9
const FOLLOW_BAND := 12.0   # m ahead: match the car ahead's speed
const STOP_BAND := 8.5      # m ahead: stop behind the car ahead
const FOLLOW_LATERAL := 2.2 # m to the side: still "directly ahead"
const STUN_SECONDS := 2.0   # stopped after a vehicle collision
const STUCK_SECONDS := 3.0  # blocked this long -> skip to next waypoint
const ARRIVE_DIST := 6.0

# Loop B — South Main loop (real OSM road vertices, 34 waypoints, 1456 m).
const LOOP_B := [
	Vector3(-10.3, 0, -17.6), Vector3(19.3, 0, 24.8), Vector3(40.6, 0, 54.9),
	Vector3(64.4, 0, 86.6), Vector3(86.7, 0, 116.4), Vector3(109.8, 0, 147.1),
	Vector3(138.7, 0, 186.2), Vector3(168.7, 0, 226.9), Vector3(197.7, 0, 268.7),
	Vector3(225.8, 0, 310.6), Vector3(232.9, 0, 321.6), Vector3(254.4, 0, 358.9),
	Vector3(281.4, 0, 406.4), Vector3(265.5, 0, 428.0), Vector3(216.6, 0, 426.5),
	Vector3(167.7, 0, 424.9), Vector3(122.6, 0, 427.8), Vector3(123.0, 0, 376.3),
	Vector3(123.5, 0, 324.9), Vector3(123.9, 0, 273.5), Vector3(94.8, 0, 250.6),
	Vector3(50.4, 0, 247.0), Vector3(12.7, 0, 243.3), Vector3(-2.1, 0, 219.1),
	Vector3(-11.5, 0, 183.2), Vector3(-32.0, 0, 153.7), Vector3(-56.4, 0, 118.6),
	Vector3(-73.7, 0, 94.1), Vector3(-99.3, 0, 57.8), Vector3(-124.0, 0, 29.4),
	Vector3(-90.7, 0, 5.6), Vector3(-60.3, 0, -16.4), Vector3(-30.0, 0, -45.7),
	Vector3(-10.3, 0, -17.6),
]
# Loop C — East Page loop (real OSM road vertices, 30 waypoints, 1363 m).
const LOOP_C := [
	Vector3(896.1, 0, -167.3), Vector3(937.7, 0, -178.7), Vector3(974.9, 0, -189.2),
	Vector3(977.2, 0, -138.9), Vector3(977.4, 0, -82.9), Vector3(997.1, 0, -58.8),
	Vector3(1044.0, 0, -58.9), Vector3(1090.3, 0, -58.7), Vector3(1136.5, 0, -58.5),
	Vector3(1187.4, 0, -57.6), Vector3(1211.2, 0, -33.0), Vector3(1234.9, 0, -13.1),
	Vector3(1231.0, 0, 38.0), Vector3(1183.2, 0, 37.8), Vector3(1133.8, 0, 37.6),
	Vector3(1082.7, 0, 37.7), Vector3(1044.1, 0, 38.0), Vector3(1003.0, 0, 37.7),
	Vector3(979.7, 0, 11.4), Vector3(978.2, 0, -32.9), Vector3(946.8, 0, -58.9),
	Vector3(893.1, 0, -59.3), Vector3(839.5, 0, -59.7), Vector3(785.8, 0, -60.1),
	Vector3(763.2, 0, -81.8), Vector3(764.0, 0, -132.6), Vector3(786.1, 0, -152.3),
	Vector3(822.8, 0, -153.3), Vector3(852.8, 0, -156.4), Vector3(884.1, 0, -164.1),
]

var _sample_height: Callable
var _player_car: CharacterBody3D
var _player: Node3D
var _pcars: Node = null
var _cars: Array = []
var _loops: Array = []  # Array of Array[Vector3], built in _ready


func setup(sample_height_fn: Callable, player_car: CharacterBody3D, player: Node3D, pcars_manager: Node) -> void:
	_sample_height = sample_height_fn
	_player_car = player_car
	_player = player
	_pcars = pcars_manager


func _ready() -> void:
	var loop_a: Array = []
	if _pcars != null and _pcars.get("patrol_waypoints") is Array:
		loop_a = (_pcars.get("patrol_waypoints") as Array).duplicate()
	if loop_a.is_empty():
		loop_a = [Vector3(-34.8, 0, -42.3), Vector3(-105.2, 0, -137.4), Vector3(-190.7, 0, -261.6)]
	_loops = [loop_a, LOOP_B, LOOP_C]
	# 3 cars per loop, staggered around each loop.
	var staggers := [0, 2, 4, 0, 11, 22, 0, 10, 20]
	for i in CAR_COUNT:
		var loop_idx := i / 3
		var loop: Array = _loops[loop_idx]
		var tc := TrafficCar.new()
		tc.manager = self
		tc.loop_idx = loop_idx
		tc.waypoint_idx = staggers[i] % loop.size()
		tc.cruise_speed = CRUISE_SPEEDS[i]
		tc.model_path = MODELS[i % MODELS.size()]
		var wp: Vector3 = loop[tc.waypoint_idx]
		tc.position = Vector3(wp.x, ground_y(wp.x, wp.z), wp.z)
		# Face the NEXT waypoint so the car starts driving, not turning.
		var nxt: Vector3 = loop[(tc.waypoint_idx + 1) % loop.size()]
		tc.rotation.y = atan2(-(nxt.x - wp.x), -(nxt.z - wp.z))
		add_child(tc)
		_cars.append(tc)
	print("Traffic: %d cars (loops A/B/C %d/%d/%d waypoints)" % [
		_cars.size(), (_loops[0] as Array).size(), (_loops[1] as Array).size(), (_loops[2] as Array).size()])


func player_car() -> CharacterBody3D:
	return _player_car


func ground_y(x: float, z: float) -> float:
	if _sample_height.is_valid():
		return float(_sample_height.call(x, z))
	return 0.0


func loop_waypoints(loop_idx: int) -> Array:
	if loop_idx < 0 or loop_idx >= _loops.size():
		return []
	return (_loops[loop_idx] as Array).duplicate()


func cars_count() -> int:
	return _cars.size()


func get_traffic_cars() -> Array:
	return _cars.duplicate()


func get_car_speeds() -> Array[float]:
	var out: Array[float] = []
	for tc in _cars:
		out.append(float(tc.get("speed")))
	return out


func get_car_positions() -> Array[Vector3]:
	var out: Array[Vector3] = []
	for tc in _cars:
		out.append(tc.global_position)
	return out


## Every vehicle a traffic car must not drive through: the player car,
## police patrol + roadblock cars, and the other traffic cars. Parked
## cars are NOT in here (they sit 4–5 m off the centreline, clear of
## the driving line); a traffic car that does clip one is stopped by
## its own collision box and the stuck guard skips the waypoint.
func follow_targets() -> Array:
	var out: Array = []
	if _player_car != null and is_instance_valid(_player_car):
		out.append(_player_car)
	if _pcars != null and is_instance_valid(_pcars):
		var pcars_list: Array = _pcars.get("_cars") if _pcars.get("_cars") is Array else []
		for pc in pcars_list:
			if is_instance_valid(pc):
				out.append(pc)
		var rb_list: Array = _pcars.get("_roadblock_cars") if _pcars.get("_roadblock_cars") is Array else []
		for rc in rb_list:
			if is_instance_valid(rc):
				out.append(rc)
	for tc in _cars:
		if is_instance_valid(tc):
			out.append(tc)
	return out


## Cars-graphics parity: flip every traffic car's lamp quads for the
## night (no SpotLights on traffic cars — lamp quads only, like the
## police cars). main.gd drives this from the day/night darkness.
func set_headlights_all(on: bool) -> void:
	for tc in _cars:
		if is_instance_valid(tc) and tc.has_method("set_headlights"):
			tc.set_headlights(on)


func debug_car_state(idx: int) -> Dictionary:
	var out := {"pos": Vector3.ZERO, "speed": 0.0, "loop": -1, "wp": -1,
		"cruise": 0.0, "stun": 0.0, "following": false, "model": ""}
	if idx < 0 or idx >= _cars.size():
		return out
	var tc: TrafficCar = _cars[idx]
	out["pos"] = tc.global_position
	out["speed"] = float(tc.get("speed"))
	out["loop"] = int(tc.get("loop_idx"))
	out["wp"] = int(tc.get("waypoint_idx"))
	out["cruise"] = float(tc.get("cruise_speed"))
	out["stun"] = float(tc.get("_stun_timer"))
	out["following"] = bool(tc.get("_following"))
	out["model"] = str(tc.get("model_path"))
	return out


## Probe hook: place car idx at a position/yaw on its loop. wp >= 0
## forces the waypoint index (the car drives toward that waypoint
## next); otherwise the nearest waypoint on its loop is used.
func debug_place_car(idx: int, pos: Vector3, yaw: float, wp: int = -1) -> void:
	if idx < 0 or idx >= _cars.size():
		return
	var tc: TrafficCar = _cars[idx]
	tc.global_position = Vector3(pos.x, ground_y(pos.x, pos.z), pos.z)
	tc.rotation.y = yaw
	tc.speed = 0.0
	tc.set("_stun_timer", 0.0)
	tc.set("_stuck_timer", 0.0)
	if wp >= 0:
		tc.waypoint_idx = wp % (_loops[tc.loop_idx] as Array).size()
	else:
		tc.waypoint_idx = tc.nearest_waypoint_idx()


## Probe hook: place car idx and HOLD it stopped (speed forced to 0
## every frame) so the --traffic probe has a stationary car ahead to
## follow, or a stationary car to walk up to for the prompt test.
func debug_hold_car(idx: int, pos: Vector3, yaw: float, wp: int = -1) -> void:
	debug_place_car(idx, pos, yaw, wp)
	(_cars[idx] as TrafficCar).debug_hold = true


## Release a held car back to normal driving.
func debug_unhold_car(idx: int) -> void:
	if idx < 0 or idx >= _cars.size():
		return
	(_cars[idx] as TrafficCar).debug_hold = false


## Probe hygiene: park ALL traffic cars at a remote spot and hold
## them there. The --solid probe's scripted walks/drives assume an
## empty path; a traffic car crossing the library driveway or the
## courthouse sidewalk blocks the player/car and fails the probe
## (solid regression: car_library moved 2.8 m, courthouse sidewalk
## moved 0.5 m — both a traffic car in the way, the buildings
## still solid). Parking is probe-only; it does not change gameplay.
## The spot (1500, 1500) is > 1 km from every solid test point.
func debug_park_all() -> void:
	for i in _cars.size():
		var tc: TrafficCar = _cars[i]
		var px := 1500.0 + float(i) * 6.0
		tc.global_position = Vector3(px, ground_y(px, 1500.0), 1500.0)
		tc.rotation.y = 0.0
		tc.speed = 0.0
		tc.set("_stun_timer", 0.0)
		tc.set("_stuck_timer", 0.0)
		tc.debug_hold = true


# ------------------------------------------------------------------ car

class TrafficCar extends CharacterBody3D:
	var manager: Node = null
	var loop_idx := 0
	var waypoint_idx := 0
	var cruise_speed := 10.0
	var model_path := ""
	var speed := 0.0
	var steer_angle := 0.0
	var debug_hold := false

	const WHEEL_BASE := 2.6
	const STEER_MAX := 0.5
	const ACCEL := 12.0
	const BRAKE_DECEL := 25.0
	const MAX_REVERSE := 8.0
	const COAST_DECEL := 4.0

	var _wheel_pivots: Array[Node3D] = []
	var _lights_mat: StandardMaterial3D = null  # cars-graphics chunk:
		# the merged CarLights material (headlight + taillight quads).
	var _stuck_timer := 0.0
	var _stun_timer := 0.0
	var _following := false

	func _ready() -> void:
		floor_snap_length = 0.5
		_build_visuals()

	func _physics_process(delta: float) -> void:
		if manager == null:
			return
		if debug_hold:
			speed = 0.0
			velocity = Vector3.ZERO
			move_and_slide()
			_terrain_follow()
			return
		if _stun_timer > 0.0:
			# Collision stun: stopped, then resumes the route. If the
			# player car is still sitting in front of this car when
			# the stun ends, the follow rule keeps it stopped until
			# the player car moves away.
			_stun_timer -= delta
			speed = move_toward(speed, 0.0, BRAKE_DECEL * delta)
			velocity = Vector3.ZERO
			move_and_slide()
			_terrain_follow()
			return
		var loop: Array = manager._loops[loop_idx]
		if loop.is_empty():
			return
		var target: Vector3 = loop[waypoint_idx]
		if _flat_dist(global_position, target) < manager.ARRIVE_DIST:
			waypoint_idx = (waypoint_idx + 1) % loop.size()
			target = loop[waypoint_idx]
		# Following rule: match the speed of a vehicle ahead, stop
		# behind one that is close. The target speed is the cruise
		# speed unless a vehicle ahead says otherwise.
		var target_speed := cruise_speed
		_following = false
		var fwd := -global_transform.basis.z
		fwd.y = 0.0
		fwd = fwd.normalized()
		var right := fwd.cross(Vector3.UP)
		var best_along := INF
		var best_speed := 0.0
		for v in manager.follow_targets():
			if v == self or not is_instance_valid(v):
				continue
			var rel: Vector3 = (v as Node3D).global_position - global_position
			rel.y = 0.0
			var along: float = rel.dot(fwd)
			var lateral: float = absf(rel.dot(right))
			if along > 0.0 and along <= manager.FOLLOW_BAND and lateral <= manager.FOLLOW_LATERAL:
				if along < best_along:
					best_along = along
					best_speed = absf(float((v as Node).get("speed")))
		if best_along <= manager.STOP_BAND:
			target_speed = 0.0
			_following = true
		elif best_along <= manager.FOLLOW_BAND:
			target_speed = minf(cruise_speed, best_speed)
			_following = true
		_drive_toward(target, target_speed, delta)
		# Collision stun: a vehicle just hit us (usually the player
		# ramming from behind — the follow rule already stops us
		# before we drive into anyone ahead of us).
		for i in get_slide_collision_count():
			var col := get_slide_collision(i).get_collider()
			if col is CharacterBody3D:
				_stun_timer = manager.STUN_SECONDS
				break
		# Rear-end ram detection: our own move_and_slide only
		# reports collisions WE drive into. A player car ramming
		# us from behind never shows up there — we drive away
		# from it, so our slide list stays empty. Detect the
		# contact directly: the player car within contact
		# distance (4.4 m centre-to-centre) and closing faster
		# than us is a ram, not tailgating (same-speed
		# tailgating stays under the speed gap).
		var pc: CharacterBody3D = manager.player_car()
		if pc != null and is_instance_valid(pc) and _stun_timer <= 0.0:
			var rel_pc: Vector3 = pc.global_position - global_position
			rel_pc.y = 0.0
			var along_pc: float = rel_pc.dot(fwd)
			if rel_pc.length() < 4.4 and along_pc < 2.0 and absf(float(pc.get("speed"))) > speed + 1.0:
				_stun_timer = manager.STUN_SECONDS
		# Stuck guard: crawling while far from the target and NOT
		# following anyone = blocked by a building corner or kerb;
		# skip to the next waypoint instead of grinding.
		if not _following and absf(speed) < 0.5 and _flat_dist(global_position, target) > 10.0:
			_stuck_timer += delta
			if _stuck_timer > manager.STUCK_SECONDS:
				_stuck_timer = 0.0
				waypoint_idx = (waypoint_idx + 1) % loop.size()
		else:
			_stuck_timer = 0.0
		_terrain_follow()

	func set_headlights(on: bool) -> void:
		if _lights_mat != null:
			var g := 1.25 if on else 0.25
			_lights_mat.albedo_color = Color(g, g, g, 1.0)

	## Cars-graphics parity: debug state for probes. Mesh budget: 7
	## (KayKit body + 4 wheels + CarDetail + CarLights).
	func debug_detail_state() -> Dictionary:
		var out := {"kind": "traffic", "has_detail": false, "has_lights": false,
			"lights_albedo": -1.0, "mesh_instances": 0}
		var n := 0
		var stack: Array[Node] = [self]
		while not stack.is_empty():
			var nd: Node = stack.pop_back()
			if nd is MeshInstance3D:
				n += 1
			for ch in nd.get_children():
				stack.append(ch)
		out["mesh_instances"] = n
		var det := get_node_or_null("CarDetail")
		if det != null and det is MeshInstance3D and (det as MeshInstance3D).mesh != null:
			out["has_detail"] = true
		var lig := get_node_or_null("CarLights")
		if lig != null and lig is MeshInstance3D and (lig as MeshInstance3D).mesh != null:
			out["has_lights"] = true
		if _lights_mat != null:
			out["lights_albedo"] = _lights_mat.albedo_color.r
		if "taxi" in model_path:
			out["kind"] = "taxi"
		elif "stationwagon" in model_path:
			out["kind"] = "stationwagon"
		elif "hatchback" in model_path:
			out["kind"] = "hatchback"
		else:
			out["kind"] = "sedan"
		return out

	func nearest_waypoint_idx() -> int:
		var loop: Array = manager._loops[loop_idx]
		var best := 0
		var best_d := INF
		for i in loop.size():
			var d: float = _flat_dist(global_position, loop[i])
			if d < best_d:
				best_d = d
				best = i
		return best

	static func _flat_dist(a: Vector3, b: Vector3) -> float:
		var dx: float = a.x - b.x
		var dz: float = a.z - b.z
		return sqrt(dx * dx + dz * dz)

	## police_car.gd _drive_toward, adapted: target_speed is this
	## car's cruise (8–12) or the follow-rule speed (0 = brake to a
	## stop behind the car ahead). Same bicycle steering + corner
	## slowdown, same wheel spin, same terrain follow.
	func _drive_toward(target: Vector3, target_speed: float, delta: float) -> void:
		var to := target - global_position
		to.y = 0.0
		var dist: float = to.length()
		if target_speed <= 0.05 or dist < 0.5:
			speed = move_toward(speed, 0.0, BRAKE_DECEL * delta)
		else:
			var desired_yaw := atan2(-to.x, -to.z)
			var yaw_err := wrapf(desired_yaw - rotation.y, -PI, PI)
			var steer_input := clampf(yaw_err / 0.6, -1.0, 1.0)
			var speed_factor: float = clampf(1.0 - absf(speed) / cruise_speed * 0.6, 0.4, 1.0)
			var target_steer: float = steer_input * STEER_MAX * speed_factor
			steer_angle = move_toward(steer_angle, target_steer, 2.5 * delta)
			var corner_speed: float = target_speed if absf(yaw_err) < 0.6 else target_speed * 0.45
			if speed < corner_speed:
				speed += ACCEL * delta
			elif speed > corner_speed:
				speed -= BRAKE_DECEL * 0.6 * delta
			speed = clampf(speed, -MAX_REVERSE, cruise_speed)
			if absf(speed) > 0.05 and absf(steer_angle) > 0.001:
				rotate_y(speed / WHEEL_BASE * tan(steer_angle) * delta)
		var fwd: Vector3 = -global_transform.basis.z
		fwd.y = 0.0
		fwd = fwd.normalized()
		velocity.x = fwd.x * speed
		velocity.z = fwd.z * speed
		velocity.y = -0.5 if is_on_floor() else -20.0 * delta
		move_and_slide()
		for pivot in _wheel_pivots:
			pivot.rotate_x(-speed * delta / 0.35)

	func _terrain_follow() -> void:
		var gp := global_position
		gp.y = manager.ground_y(gp.x, gp.z)
		global_position = gp

	func _build_visuals() -> void:
		var col := CollisionShape3D.new()
		var box := BoxShape3D.new()
		box.size = Vector3(2.0, 1.5, 4.2)
		col.shape = box
		col.position = Vector3(0, 0.75, 0)
		add_child(col)
		# KayKit civilian car (chunk 2 pattern) + cars-graphics
		# detail (glass / trim / hubs + lamp quads). No SpotLights
		# on traffic cars — lamp quads only, like the police cars.
		# No chase camera: traffic cars are never driven.
		_wheel_pivots = KayKitCar.add_kaykit_car(self, model_path)
		var det: Dictionary = CarDetail.add_car_detail(self, model_path)
		_lights_mat = det.get("lights_mat") as StandardMaterial3D

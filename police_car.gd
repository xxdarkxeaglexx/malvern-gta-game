extends Node3D
## PoliceCarManager — patrol / pursuit cars for the Malvern crime game.
## Godot 4.3, gl_compatibility, low-poly, no textures.
## NO new lights: the light bar is two small EMISSIVE boxes whose
## emission energy alternates in code (no OmniLight / SpotLight).
## Static body parts are merged into ONE vertex-coloured ArrayMesh per
## car (1 draw); red/blue flash boxes stay separate (they need their own
## emissive materials), wheels share one mesh/material.
## Arcade waypoint follower in the spirit of car.gd (CharacterBody3D,
## bicycle steering), terrain-following via the sample_height Callable.
## Max 3 cars (default 2) for the moto g 2025.
##
## API (mirrors police.gd):
##   set_wanted(stars), set_player(node), set_sample_height(callable)
##   set_patrol_waypoints(points: Array[Vector3])
##   set_police_manager(pm) — police chunk: roadblock officer posts
## Police-exit chunk: a stopped car with the player within 30 m at
##   wanted >= 2 lets its driver out to shoot (see _driver_exit_step).
## Behaviour: patrol the downtown loop at PATROL_SPEED; when wanted >= 2
## the NEAREST car chases the player position instead (speed cap 28 m/s,
## same as the player car's MAX_SPEED); the other cars keep patrolling.
## When wanted drops below 2 every car resumes patrol at its nearest
## waypoint. A car stuck < 0.5 m/s for 3 s skips to its next waypoint.
##
## Police chunk — three upgrades (all designed fresh; no LOS / PIT /
## roadblock exists in any of the three open-source repos):
##   COOLDOWN support: any_sees_player() — a car sees the player with
##     clear line of sight inside 100 m while chasing, 40 m otherwise.
##     main.gd drops a star after COOLDOWN_SECONDS with no police seeing
##     the player at all (officers + cars).
##   PIT (wanted >= 2): the chasing car pulls alongside the player car's
##     rear quarter and rams it — the player spins out (yaw kick + speed
##     cut), never insta-wrecked. 8 s between attempts.
##   ROADBLOCK (wanted >= 3): two parked police cars across the road at
##     the nearest patrol waypoint AHEAD of the player (45–100 m out),
##     plus two foot officers posted beside them (via the PoliceManager).
##     The player can ram through (cars scatter aside), drive around,
##     or turn off. Clears when the heat drops or the player gets clear.

const ArtMeshBuilder = preload("res://art_mesh.gd")
const KayKitCar = preload("res://kaykit_car.gd")
const CarDetail = preload("res://car_detail.gd")

const MAX_CARS := 3
const CHASE_SPEED_MAX := 28.0   # same cap as the player car (car.gd)
const PATROL_SPEED := 12.0
const CHASE_MIN_WANTED := 2

# Police chunk tuning (stated on the check card + patch notes).
const PIT_MIN_WANTED := 2
const PIT_MIN_PLAYER_SPEED := 8.0  # m/s; slower than this, no PIT
const PIT_APPROACH_EXTRA := 4.0    # m/s over the player while closing
const PIT_APPROACH_MAX := 30.0     # m/s; just over the player cap 28
const PIT_TRIGGER_DIST := 3.0      # m from the rear-quarter point
const PIT_YAW_KICK := 0.85         # rad spin-out on a hit
const PIT_PLAYER_SLOW := 0.45      # player speed kept after a hit
const PIT_COOLDOWN := 8.0          # s between PIT attempts
const ROADBLOCK_MIN_WANTED := 3
const ROADBLOCK_MIN_DIST := 45.0   # m ahead, minimum (never on top of you)
const ROADBLOCK_MAX_DIST := 100.0  # m ahead, preferred band
const ROADBLOCK_FALLBACK_DIST := 150.0
const ROADBLOCK_RESPAWN_COOLDOWN := 15.0  # s after one clears
const ROADBLOCK_CLEAR_DIST := 80.0        # m past it, it despawns
const ROADBLOCK_SCATTER_DIST := 5.5       # m; a ram starts inside this —
	# must exceed the ~4.7 m nose-to-nose contact distance, or the
	# physics collision stops the player car before the check fires
const ROADBLOCK_SCATTER_SPEED := 6.0      # m/s; slower is a nudge, not a ram
const CAR_SEE_CHASE_DIST := 100.0
const CAR_SEE_NEAR_DIST := 40.0
# Police-exit chunk: a STOPPED patrol/chase car (speed < 0.5 m/s) with
# the player within 30 m at wanted >= 2 lets its driver out to shoot
# (the driver is a PoliceManager officer slot). Roadblock cars never do
# (their posted officers already cover them). The car holds still while
# its driver is out and stays jackable.
# Police-shoot chunk (Option B): the exit distance and the wanted
# threshold come from the ONE shared cop pistol script (cop_pistol.gd),
# the same file police.gd fires every cop's shots through — the numbers
# cannot drift apart.
const CopPistol = preload("res://cop_pistol.gd")
const EXIT_TRIGGER_DIST := CopPistol.EXIT_DIST   # 30 m
const EXIT_MIN_WANTED := CopPistol.MIN_WANTED    # 2 stars
const EXIT_STOP_SPEED := 0.5      # m/s; same "stopped" as jackable_cars()
const EXIT_REENTER_COOLDOWN := 3.0  # s after the driver gets back in
const EXIT_RETRY_COOLDOWN := 1.0    # s after no officer slot was free
const EXIT_ON_FOOT_DELAY := 0.7    # s the player must be on foot first
# A chasing car pulls up and stops when it reaches an ON-FOOT player
# (inside this distance) — before this chunk it never stopped near a
# walking player, so its driver could never get out. Driving players
# are untouched (PIT still handles them).
const PULLUP_DIST := 12.0

@export var car_count := 2
@export var patrol_waypoints: Array[Vector3] = []
@export var waypoint_arrive_dist := 6.0

var wanted := 0
var player: Node3D = null
var sample_height_fn := Callable()
var police_manager: Node = null  # police chunk: roadblock officers

var _cars: Array = []
var _pit_cooldown := 0.0
var _on_foot_time := 0.0  # s since the player last left a car
var _pit_count := 0
var _roadblock_active := false
var _roadblock_center := Vector3.ZERO
var _roadblock_dir := Vector3.FORWARD  # road direction at the center
var _roadblock_cars: Array = []
var _roadblock_cooldown := 0.0
var _hijacked_cars: Array = []  # police cars the player has jacked
var _cam_stick: Control = null  # right stick, handed to jacked cars

signal wanted_changed(stars: int)


func _ready() -> void:
	if patrol_waypoints.is_empty():
		patrol_waypoints = [
			Vector3(-34.8, 0, -42.3),
			Vector3(-105.2, 0, -137.4),
			Vector3(-190.7, 0, -261.6),
			Vector3(-72.1, 0, -287.2),
			Vector3(14.0, 0, -347.9),
			Vector3(40.2, 0, -234.4),
			Vector3(-100.9, 0, -131.6),
		]
	car_count = clampi(car_count, 1, MAX_CARS)
	for i in car_count:
		var pc := PoliceCar.new()
		pc.manager = self
		# Stagger cars around the loop so they do not bunch at waypoint 0.
		pc.waypoint_idx = (i * 3) % patrol_waypoints.size()
		var wp: Vector3 = patrol_waypoints[pc.waypoint_idx]
		pc.position = Vector3(wp.x, ground_y(wp.x, wp.z), wp.z)
		add_child(pc)
		_cars.append(pc)
	print("PoliceCarManager: %d police cars on patrol loop (%d waypoints)" % [_cars.size(), patrol_waypoints.size()])


# ------------------------------------------------------------------ API

func set_wanted(stars: int) -> void:
	stars = clampi(stars, 0, 5)
	if stars == wanted:
		return
	wanted = stars
	wanted_changed.emit(stars)
	_assign_roles()


func get_wanted() -> int:
	return wanted


func set_player(node: Node3D) -> void:
	player = node


func set_police_manager(pm: Node) -> void:
	police_manager = pm


## Carjacking chunk: hand the right stick to jacked police cars
## (their chase camera orbits like any driven car's).
func set_camera_stick(stick: Control) -> void:
	_cam_stick = stick
	for pc in _cars + _roadblock_cars + _hijacked_cars:
		if is_instance_valid(pc) and pc.has_method("set_camera_stick"):
			pc.set_camera_stick(stick)


## Cars-graphics chunk: flip every police car's lamp quads for the
## night (patrol + roadblock cars — a jacked car is covered by
## main.gd's driven-car path too, and this call is harmless for it).
func set_headlights_all(on: bool) -> void:
	for pc in _cars + _roadblock_cars:
		if is_instance_valid(pc) and pc.has_method("set_headlights"):
			pc.set_headlights(on)


func set_sample_height(callable_fn: Callable) -> void:
	sample_height_fn = callable_fn


func set_patrol_waypoints(points: Array[Vector3]) -> void:
	patrol_waypoints = points
	for pc in _cars:
		pc.waypoint_idx = pc.nearest_waypoint_idx()


func cars_count() -> int:
	return _cars.size()


func get_car_states() -> Array[String]:
	var out: Array[String] = []
	for pc in _cars:
		out.append(PoliceCar.state_name(pc.state))
	return out


func get_car_positions() -> Array[Vector3]:
	var out: Array[Vector3] = []
	for pc in _cars:
		out.append(pc.global_position)
	return out


func get_car_speeds() -> Array[float]:
	var out: Array[float] = []
	for pc in _cars:
		out.append(pc.speed)
	return out


func ground_y(x: float, z: float) -> float:
	if sample_height_fn.is_valid():
		return float(sample_height_fn.call(x, z))
	return 0.0


func has_line_of_sight(from_pos: Vector3, to_pos: Vector3, ignore_rids: Array[RID]) -> bool:
	var space := get_world_3d().direct_space_state
	if space == null:
		return true
	var query := PhysicsRayQueryParameters3D.create(from_pos, to_pos)
	query.exclude = ignore_rids
	query.collision_mask = 0xFFFFFFFF
	var hit := space.intersect_ray(query)
	return hit.is_empty()


## Police chunk: does ANY police car currently see the player? The
## cooldown (main.gd) reads this together with the officers' version.
## A chasing car sees the player with clear LOS inside 100 m; any car
## (patrolling included) sees the player inside 40 m with clear LOS —
## a patrol car driving past you at a light keeps the heat.
func any_sees_player() -> bool:
	if player == null:
		return false
	for pc in _cars:
		# A jacked car is the player's own car now — it cannot "see" them.
		if bool(pc.get("hijacked")):
			continue
		var d: float = PoliceCar._flat_dist(pc.global_position, player.global_position)
		if pc.state == PoliceCar.State.CHASE:
			if d <= CAR_SEE_CHASE_DIST and not bool(pc.get("_los_blocked")):
				return true
		elif d <= CAR_SEE_NEAR_DIST and not bool(pc.get("_los_blocked")):
			return true
	return false


## Carjacking chunk: does ANY police car have clear line of sight to
## the player inside max_dist, regardless of state? The steal rule
## reuses the per-car LOS ray (_los_blocked, refreshed 2x/s) but not
## the cooldown's state gating — a PATROL car watching you steal a
## car calls it in, even though it would not keep the heat by itself.
## A jacked car never counts (it is the player's car).
func any_car_has_los(max_dist: float) -> bool:
	if player == null:
		return false
	for pc in _cars + _roadblock_cars:
		if not is_instance_valid(pc) or bool(pc.get("hijacked")):
			continue
		var d: float = PoliceCar._flat_dist(pc.global_position, player.global_position)
		if d <= max_dist and not bool(pc.get("_los_blocked")):
			return true
	return false


## The car the player is actually driving (player.car_ref while in a
## car), or null on foot. PIT and roadblocks only make sense driving.
func _driven_car() -> CharacterBody3D:
	if player != null and bool(player.get("is_in_car")):
		var cref = player.get("car_ref")
		if cref != null and is_instance_valid(cref) and cref is CharacterBody3D:
			return cref as CharacterBody3D
	return null


func _is_player_driving() -> bool:
	return _driven_car() != null


func roadblock_active() -> bool:
	return _roadblock_active


func debug_roadblock_center() -> Vector3:
	return _roadblock_center


func debug_roadblock_scattered() -> int:
	var n := 0
	for rc in _roadblock_cars:
		if is_instance_valid(rc) and bool(rc.get("_scattered")):
			n += 1
	return n


func debug_pit_count() -> int:
	return _pit_count


## Police-exit chunk — probe hook: is car idx's driver out on foot?
func debug_driver_out(idx: int) -> bool:
	if idx < 0 or idx >= _cars.size():
		return false
	return bool((_cars[idx] as PoliceCar).driver_out)


## Probe hook: place car idx at a position/yaw and force it to CHASE
## (the other cars go back to PATROL, as _assign_roles would do).
func debug_place_car(idx: int, pos: Vector3, yaw: float) -> void:
	if idx < 0 or idx >= _cars.size():
		return
	var pc: PoliceCar = _cars[idx]
	pc.global_position = Vector3(pos.x, ground_y(pos.x, pos.z), pos.z)
	pc.rotation.y = yaw
	pc.speed = 0.0
	for other in _cars:
		other.state = PoliceCar.State.PATROL
	pc.state = PoliceCar.State.CHASE


## Carjacking chunk — probe hook: place car idx at a position/yaw and
## HOLD it stopped (speed forced to 0 every frame), so the --carjack
## probe has a stationary police car to jack. State PATROL.
func debug_hold_car(idx: int, pos: Vector3, yaw: float) -> void:
	if idx < 0 or idx >= _cars.size():
		return
	var pc: PoliceCar = _cars[idx]
	pc.global_position = Vector3(pos.x, ground_y(pos.x, pos.z), pos.z)
	pc.rotation.y = yaw
	pc.speed = 0.0
	pc.state = PoliceCar.State.PATROL
	pc.debug_hold = true


## Release a held car back to normal patrol behaviour.
func debug_unhold_car(idx: int) -> void:
	if idx < 0 or idx >= _cars.size():
		return
	(_cars[idx] as PoliceCar).debug_hold = false


## Carjacking chunk: the police cars the player may jack right now —
## stopped (speed < 0.5 m/s), not scattered from a roadblock, not
## already hijacked. Patrol cars and roadblock cars both qualify
## (a roadblock car is parked by definition).
func jackable_cars() -> Array:
	var out: Array = []
	for pc in _cars + _roadblock_cars:
		if not is_instance_valid(pc):
			continue
		if bool(pc.get("hijacked")) or bool(pc.get("_scattered")):
			continue
		if absf(float(pc.get("speed"))) >= 0.5:
			continue
		out.append(pc)
	return out


## Carjacking chunk: take a stopped police car out of police control
## and hand it to the player. Only a jackable car (see above) can be
## taken. The car joins group "cars" so player._car_in_range() finds
## it again after the player abandons it, and leaves the roadblock
## list so _clear_roadblock can never free a car the player is in.
## Returns false if the car is not jackable.
func hijack_car(pc: Node) -> bool:
	if pc == null or not is_instance_valid(pc):
		return false
	if not (pc in _cars or pc in _roadblock_cars):
		return false
	if bool(pc.get("hijacked")) or bool(pc.get("_scattered")):
		return false
	if absf(float(pc.get("speed"))) >= 0.5:
		return false
	pc.set("hijacked", true)
	pc.set("debug_hold", false)
	# Police-exit chunk: an exited driver never locks the car; once it
	# is jacked it is no longer pinned for him (his officer sees the car
	# is gone and stays on foot).
	pc.set("driver_out", false)
	pc.set("state", PoliceCar.State.HIJACKED)
	_roadblock_cars.erase(pc)
	if not (pc in _hijacked_cars):
		_hijacked_cars.append(pc)
	pc.add_to_group("cars")
	if _cam_stick != null and pc.has_method("set_camera_stick"):
		pc.set_camera_stick(_cam_stick)
	print("PoliceCarManager: police car jacked at %s" % [str(pc.global_position)])
	return true


## Hand one jacked car back to the police (fresh run only): patrol
## resumes from the nearest waypoint, physics back on.
func release_hijacked(pc: Node) -> void:
	if pc == null or not is_instance_valid(pc):
		return
	_hijacked_cars.erase(pc)
	pc.set("hijacked", false)
	pc.set("speed", 0.0)
	pc.set("state", PoliceCar.State.PATROL)
	pc.set("waypoint_idx", (pc as PoliceCar).nearest_waypoint_idx())
	pc.remove_from_group("cars")
	pc.set_physics_process(true)


## Fresh run (quit to menu): every jacked police car back on patrol.
func release_all_hijacked() -> void:
	for pc in _hijacked_cars.duplicate():
		release_hijacked(pc)


func get_hijacked_cars() -> Array:
	return _hijacked_cars.duplicate()


func _process(delta: float) -> void:
	if _pit_cooldown > 0.0:
		_pit_cooldown -= delta
	if _roadblock_cooldown > 0.0:
		_roadblock_cooldown -= delta
	_roadblock_step()
	_driver_exit_step(delta)


## Police-exit chunk: a stopped patrol/chase car with the player within
## 30 m at wanted >= 2 asks the PoliceManager for a driver to get out.
## Only once the player has been ON FOOT for EXIT_ON_FOOT_DELAY seconds.
## Jacked and scattered cars never qualify; roadblock cars are not in
## _cars, so they never qualify either.
func _driver_exit_step(delta: float) -> void:
	for pc in _cars:
		if pc._exit_cooldown > 0.0:
			pc._exit_cooldown -= delta
	# Fix: never while the player is driving. Before this, any stopped
	# cop within 30 m let its driver out even mid car-chase.
	if _is_player_driving():
		_on_foot_time = 0.0
		return
	_on_foot_time = minf(_on_foot_time + delta, EXIT_ON_FOOT_DELAY)
	if _on_foot_time < EXIT_ON_FOOT_DELAY:
		return
	if player == null or wanted < EXIT_MIN_WANTED:
		return
	if police_manager == null or not police_manager.has_method("deploy_car_officer"):
		return
	for pc in _cars:
		if pc.hijacked or pc._scattered or pc.driver_out or pc._exit_cooldown > 0.0:
			continue
		# Spec: never from a probe-held car, a PIT car or a roadblock car.
		if pc.debug_hold or pc.state == PoliceCar.State.PIT or pc.state == PoliceCar.State.ROADBLOCK:
			continue
		if absf(pc.speed) >= EXIT_STOP_SPEED:
			continue
		if PoliceCar._flat_dist(pc.global_position, player.global_position) > EXIT_TRIGGER_DIST:
			continue
		if bool(police_manager.deploy_car_officer(pc)):
			pc.driver_out = true
			pc.speed = 0.0
		else:
			pc._exit_cooldown = EXIT_RETRY_COOLDOWN


## Roadblock lifecycle: spawn ahead at wanted >= 3 while driving;
## clear when the heat drops, the player gets far past it, or both
## cars are scattered and the player is well clear.
func _roadblock_step() -> void:
	if _roadblock_active:
		var clear := false
		if wanted < ROADBLOCK_MIN_WANTED:
			clear = true
		elif player != null:
			# Clear only once the player has PASSED the roadblock
			# (along-track distance beyond the center). A plain
			# radius check cleared it the frame after spawn, because
			# the roadblock sits 45–150 m AHEAD of the player.
			var along: float = (player.global_position - _roadblock_center).dot(_roadblock_dir)
			var d: float = PoliceCar._flat_dist(player.global_position, _roadblock_center)
			if along > ROADBLOCK_CLEAR_DIST or d > 250.0:
				clear = true
		if clear:
			_clear_roadblock()
		return
	if wanted < ROADBLOCK_MIN_WANTED or _roadblock_cooldown > 0.0:
		return
	if not _is_player_driving():
		return
	_try_spawn_roadblock()


func _try_spawn_roadblock() -> void:
	if player == null or patrol_waypoints.is_empty():
		return
	var pp: Vector3 = player.global_position
	var dc := _driven_car()
	if dc == null:
		return
	var fwd := -dc.global_transform.basis.z
	fwd.y = 0.0
	fwd = fwd.normalized()
	# Nearest patrol waypoint ahead of the player, 45–100 m out
	# (fallback band to 150 m). Waypoints sit ON real roads, so the
	# roadblock is on the road by construction — never in a building.
	var best := -1
	var best_d := INF
	for i in patrol_waypoints.size():
		var wp: Vector3 = patrol_waypoints[i]
		var to := wp - pp
		to.y = 0.0
		var d: float = to.length()
		if d < ROADBLOCK_MIN_DIST or d > ROADBLOCK_MAX_DIST:
			continue
		if to.normalized().dot(fwd) <= 0.2:
			continue
		if d < best_d:
			best_d = d
			best = i
	if best < 0:
		for i in patrol_waypoints.size():
			var wp2: Vector3 = patrol_waypoints[i]
			var to2 := wp2 - pp
			to2.y = 0.0
			var d2: float = to2.length()
			if d2 < ROADBLOCK_MIN_DIST or d2 > ROADBLOCK_FALLBACK_DIST:
				continue
			if to2.normalized().dot(fwd) <= 0.2:
				continue
			if d2 < best_d:
				best_d = d2
				best = i
	if best < 0:
		return  # no road ahead in range — try again next frame
	var wp: Vector3 = patrol_waypoints[best]
	var prev: Vector3 = patrol_waypoints[(best + patrol_waypoints.size() - 1) % patrol_waypoints.size()]
	var dir := wp - prev
	dir.y = 0.0
	dir = dir.normalized()
	var perp := Vector3(-dir.z, 0.0, dir.x)
	var yaw := atan2(-dir.x, -dir.z)
	_roadblock_center = Vector3(wp.x, ground_y(wp.x, wp.z), wp.z)
	_roadblock_dir = dir
	for s in [-1.0, 1.0]:
		var pos: Vector3 = _roadblock_center + perp * (1.9 * s)
		pos.y = ground_y(pos.x, pos.z)
		var rc := PoliceCar.new()
		rc.manager = self
		rc.state = PoliceCar.State.ROADBLOCK
		rc.position = pos
		rc.rotation.y = yaw
		if _cam_stick != null:
			rc.set_camera_stick(_cam_stick)
		add_child(rc)
		_roadblock_cars.append(rc)
	_roadblock_active = true
	if police_manager != null and police_manager.has_method("assign_roadblock_posts"):
		var posts: Array[Vector3] = []
		for s in [-1.0, 1.0]:
			var p: Vector3 = _roadblock_center + perp * (3.5 * s) - dir * 2.0
			p.y = ground_y(p.x, p.z)
			posts.append(p)
		police_manager.assign_roadblock_posts(posts)
	print("PoliceCarManager: ROADBLOCK at %s (waypoint %d, %.0f m ahead)" % [str(_roadblock_center), best, best_d])


func _clear_roadblock() -> void:
	for rc in _roadblock_cars:
		if is_instance_valid(rc):
			rc.queue_free()
	_roadblock_cars.clear()
	if police_manager != null and police_manager.has_method("release_roadblock_officers"):
		police_manager.release_roadblock_officers()
	_roadblock_active = false
	_roadblock_cooldown = ROADBLOCK_RESPAWN_COOLDOWN
	print("PoliceCarManager: roadblock cleared")


# ------------------------------------------------------------------ internals

## When wanted >= 2 the nearest car chases; the rest patrol.
## Otherwise every car patrols. Jacked cars are never re-tasked —
## they belong to the player until a fresh run releases them.
func _assign_roles() -> void:
	if _cars.is_empty():
		return
	if wanted >= CHASE_MIN_WANTED and player != null:
		var nearest: PoliceCar = null
		var best := INF
		for pc in _cars:
			# Police-exit chunk: a car whose driver is out (or was shot)
			# cannot drive, so it is never picked as the chaser.
			if bool(pc.get("hijacked")) or bool(pc.get("driver_out")):
				continue
			var d: float = pc.global_position.distance_to(player.global_position)
			if d < best:
				best = d
				nearest = pc
		for pc in _cars:
			if bool(pc.get("hijacked")):
				continue
			pc.state = PoliceCar.State.CHASE if pc == nearest else PoliceCar.State.PATROL
	else:
		for pc in _cars:
			if bool(pc.get("hijacked")):
				continue
			if pc.state != PoliceCar.State.PATROL:
				pc.state = PoliceCar.State.PATROL
				pc.waypoint_idx = pc.nearest_waypoint_idx()


# ------------------------------------------------------------------ car

class PoliceCar extends CharacterBody3D:
	enum State { PATROL, CHASE, PIT, ROADBLOCK, HIJACKED }

	var manager: Node = null
	var state: int = State.PATROL
	var waypoint_idx := 0
	var speed := 0.0
	var steer_angle := 0.0
	# Carjacking chunk: hijacked = the player drives this car now
	# (waypoint AI off, touch/keyboard input on). debug_hold = probe
	# hook that pins the car stopped for a jack test.
	var hijacked := false
	var debug_hold := false
	# Police-exit chunk: driver_out = the driver is out on foot (a
	# PoliceManager officer); the car holds still until he is back in.
	var driver_out := false
	var _exit_cooldown := 0.0
	# Driven-car input (car.gd parity): main._physics_process writes
	# these on the driven car every frame, like it does for car.gd.
	var touch_steer := 0.0
	var touch_gas := false
	var touch_brake := false
	# Chase-camera orbit (car.gd parity): the right stick orbits while
	# the player drives a jacked police car.
	var look_yaw_rate := 2.2
	var look_pitch_rate := 1.6
	var invert_look_x := false
	var invert_look_y := false
	var recenter_rate := 1.5
	var _cam_stick: Control = null
	var _cam_yaw_offset := 0.0
	var _cam_pitch := -0.262
	var _cam_arm: SpringArm3D = null
	var _look_hold_ms := 0

	const WHEEL_BASE := 2.6
	const STEER_MAX := 0.5
	const ACCEL := 12.0
	const BRAKE_DECEL := 25.0
	const MAX_SPEED := 28.0
	const MAX_REVERSE := 8.0
	const COAST_DECEL := 4.0
	const CAM_PITCH_BASE := -0.262
	const CAM_PITCH_MIN := -0.87
	const CAM_PITCH_MAX := 0.17

	var _wheel_pivots: Array[Node3D] = []
	var _light_red: StandardMaterial3D = null
	var _light_blue: StandardMaterial3D = null
	var _lights_mat: StandardMaterial3D = null  # cars-graphics chunk:
		# the merged CarLights material (headlight + taillight quads);
		# null until the detail meshes are built.
	var _flash_timer := 0.0
	var _flash_red_on := true
	var _chase_retarget := 0.0
	var _chase_target := Vector3.ZERO
	var _stuck_timer := 0.0
	var _los_timer := 0.0   # police chunk: LOS re-check stagger
	var _los_blocked := false
	var _scattered := false  # police chunk: roadblock car rammed aside
	var _scatter_vel := Vector3.ZERO
	var _scatter_spin := 0.0

	static func state_name(s: int) -> String:
		return ["PATROL", "CHASE", "PIT", "ROADBLOCK", "HIJACKED"][clampi(s, 0, 4)]

	func _ready() -> void:
		floor_snap_length = 0.5
		_los_timer = randf_range(0.0, 0.5)
		_build_visuals()
		# Chase camera (carjacking chunk): player.enter_car looks it
		# up by this exact path, so a jacked police car drives with
		# the same camera as any other car. Idle cost: one Camera3D.
		var arm := SpringArm3D.new()
		arm.name = "CameraArm"
		arm.position = Vector3(0, 2.2, 0)
		arm.spring_length = 9.0
		arm.margin = 0.5
		arm.rotation_degrees = Vector3(-15, 0, 0)
		add_child(arm)
		var cam := Camera3D.new()
		cam.name = "ChaseCamera"
		cam.fov = 65.0
		arm.add_child(cam)

	func _physics_process(delta: float) -> void:
		if manager == null:
			return
		# LOS re-check, twice a second (staggered) — the manager's
		# any_sees_player() reads _los_blocked.
		_los_timer -= delta
		if _los_timer <= 0.0:
			_los_timer = 0.5
			_refresh_los()
		# Carjacking chunk: a probe-held car stays stopped; a hijacked
		# car is driven by the player (touch/keyboard, car.gd math).
		if debug_hold:
			speed = 0.0
			velocity = Vector3.ZERO
			move_and_slide()
			_flash(delta)
			_terrain_follow()
			return
		if hijacked:
			_hijacked_step(delta)
			_flash(delta)
			_terrain_follow()
			return
		# Police-exit chunk: nobody at the wheel — parked, lights on,
		# still jackable (speed stays 0, so jackable_cars() lists it).
		if driver_out:
			speed = 0.0
			velocity = Vector3.ZERO
			move_and_slide()
			_flash(delta)
			_terrain_follow()
			return
		# PIT and ROADBLOCK run their own step and return early.
		if state == State.PIT:
			_pit_step(delta)
			_flash(delta)
			_terrain_follow()
			return
		if state == State.ROADBLOCK:
			_roadblock_car_step(delta)
			_flash(delta)
			_terrain_follow()
			return
		var target := Vector3.ZERO
		var target_speed: float = manager.PATROL_SPEED
		if state == State.CHASE and manager.player != null:
			# Re-aim at the player 4x a second; chase at the player-car cap.
			_chase_retarget -= delta
			if _chase_retarget <= 0.0:
				_chase_retarget = 0.25
				_chase_target = manager.player.global_position
			target = _chase_target
			target_speed = manager.CHASE_SPEED_MAX
			# PIT entry: driving player, fast enough, in range, off
			# cooldown. The car switches to PIT next frame.
			if manager.wanted >= manager.PIT_MIN_WANTED and manager._pit_cooldown <= 0.0:
				var dc: CharacterBody3D = manager._driven_car()
				if dc != null and absf(float(dc.get("speed"))) > manager.PIT_MIN_PLAYER_SPEED:
					var d: float = _flat_dist(global_position, manager.player.global_position)
					if d >= 4.0 and d <= 45.0:
						state = State.PIT
			# Police-exit chunk: pull up beside an ON-FOOT player
			# (brake to a stop) so the driver can get out. Aiming at
			# our own position makes _drive_toward brake, no steering.
			if manager._driven_car() == null:
				if _flat_dist(global_position, manager.player.global_position) <= manager.PULLUP_DIST:
					target = global_position
		else:
			if manager.patrol_waypoints.is_empty():
				return
			target = manager.patrol_waypoints[waypoint_idx]
			var arrive: float = manager.waypoint_arrive_dist
			if _flat_dist(global_position, target) < arrive:
				waypoint_idx = (waypoint_idx + 1) % manager.patrol_waypoints.size()
				target = manager.patrol_waypoints[waypoint_idx]
		_drive_toward(target, target_speed, delta)
		_flash(delta)
		# Stuck guard: crawling while far from the target = blocked by a
		# building or kerb; skip to the next waypoint instead of grinding.
		if state == State.PATROL and absf(speed) < 0.5 and _flat_dist(global_position, target) > 10.0:
			_stuck_timer += delta
			if _stuck_timer > 3.0:
				_stuck_timer = 0.0
				waypoint_idx = (waypoint_idx + 1) % manager.patrol_waypoints.size()
		else:
			_stuck_timer = 0.0
		_terrain_follow()

	## Ray from the car's roof to the player. The driven car is excluded
	## (same fix as police.gd): the ray to a driving player ends inside
	## the player car body, so without this a cop glued to your bumper
	## "loses" you and the cooldown fires while it is right behind you.
	func _refresh_los() -> void:
		var p: Node3D = manager.player
		if p == null:
			return
		var from := global_position + Vector3(0, 1.6, 0)
		var to := p.global_position + Vector3(0, 1.0, 0)
		var ignore: Array[RID] = [get_rid()]
		if p is CollisionObject3D:
			ignore.append((p as CollisionObject3D).get_rid())
		if bool(p.get("is_in_car")):
			var cref = p.get("car_ref")
			if cref != null and is_instance_valid(cref) and cref is CollisionObject3D:
				ignore.append((cref as CollisionObject3D).get_rid())
		_los_blocked = not manager.has_line_of_sight(from, to, ignore)

	func set_camera_stick(stick: Control) -> void:
		_cam_stick = stick

	## Police-exit chunk: the driver walked back and got in (called by
	## the PoliceManager). The car drives again in its current state;
	## a short cooldown stops him hopping straight back out.
	func driver_back_in() -> void:
		driver_out = false
		_exit_cooldown = manager.EXIT_REENTER_COOLDOWN if manager != null else 3.0

	## Cars-graphics chunk: police cars have headlights now (they had
	## none — only the light bar). No new SpotLights; the lamp quads
	## flip bright at night like every other car. The manager's
	## set_headlights_all drives patrolling cars; a jacked car gets
	## this through main.gd's driven-car path.
	func set_headlights(on: bool) -> void:
		if _lights_mat != null:
			var g := 1.25 if on else 0.25
			_lights_mat.albedo_color = Color(g, g, g, 1.0)

	## Cars-graphics chunk: debug state for the --carsgfx probe. Safe
	## to call before the detail meshes exist (reports has_detail=false).
	func debug_detail_state() -> Dictionary:
		var out := {"kind": "police", "has_detail": false, "has_lights": false,
			"lights_albedo": -1.0, "mesh_instances": 0}
		# Recursive count (body inside the KayKitBody wrap, wheels
		# inside pivots): 7 before the detail chunk (body + 4 wheels
		# + 2 light-bar boxes), 9 after (+ CarDetail + CarLights).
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
		return out

	func debug_cam_arm_yaw() -> float:
		return _cam_yaw_offset

	func debug_cam_arm_pitch() -> float:
		return _cam_pitch

	func orbit_camera(delta_yaw: float, delta_pitch: float = 0.0) -> void:
		_cam_yaw_offset = wrapf(_cam_yaw_offset + delta_yaw, -PI, PI)
		_cam_pitch = clampf(_cam_pitch + delta_pitch, CAM_PITCH_MIN, CAM_PITCH_MAX)
		_look_hold_ms = Time.get_ticks_msec() + 200
		_apply_cam_arm()

	func _get_cam_arm() -> SpringArm3D:
		if _cam_arm == null or not is_instance_valid(_cam_arm):
			_cam_arm = get_node_or_null("CameraArm") as SpringArm3D
		return _cam_arm

	func _apply_cam_arm() -> void:
		var arm := _get_cam_arm()
		if arm != null:
			arm.rotation.y = _cam_yaw_offset
			arm.rotation.x = _cam_pitch

	## Carjacking chunk: a hijacked police car drives exactly like
	## car.gd — same arcade input (keys + touch flags, which main
	## writes onto the driven car every frame), same accel/brake/
	## steering math, same wheel spin. The light bar keeps flashing
	## (called from _physics_process) while wanted > 0.
	func _hijacked_step(delta: float) -> void:
		var look := Vector2.ZERO
		if _cam_stick != null and _cam_stick.has_method("get_look_vector"):
			look = _cam_stick.get_look_vector()
		if look.length() > 0.05:
			var lx: float = look.x * (-1.0 if invert_look_x else 1.0)
			var ly: float = look.y * (-1.0 if invert_look_y else 1.0)
			orbit_camera(-lx * look_yaw_rate * delta, ly * look_pitch_rate * delta)
		elif Time.get_ticks_msec() >= _look_hold_ms:
			if absf(_cam_yaw_offset) > 0.001 or absf(_cam_pitch - CAM_PITCH_BASE) > 0.001:
				_cam_yaw_offset = move_toward(_cam_yaw_offset, 0.0, recenter_rate * delta)
				_cam_pitch = move_toward(_cam_pitch, CAM_PITCH_BASE, recenter_rate * delta)
				_apply_cam_arm()
		var steer_input := 0.0
		if Input.is_physical_key_pressed(KEY_A) or Input.is_key_pressed(KEY_LEFT):
			steer_input += 1.0
		if Input.is_physical_key_pressed(KEY_D) or Input.is_key_pressed(KEY_RIGHT):
			steer_input -= 1.0
		steer_input += touch_steer
		steer_input = clampf(steer_input, -1.0, 1.0)
		var gas: bool = touch_gas \
			or Input.is_physical_key_pressed(KEY_W) or Input.is_key_pressed(KEY_UP)
		var brake: bool = touch_brake \
			or Input.is_physical_key_pressed(KEY_S) or Input.is_key_pressed(KEY_DOWN)
		var speed_factor: float = clampf(1.0 - absf(speed) / MAX_SPEED * 0.6, 0.4, 1.0)
		var target_steer: float = steer_input * STEER_MAX * speed_factor
		steer_angle = move_toward(steer_angle, target_steer, 2.5 * delta)
		if gas:
			speed += ACCEL * delta
		elif brake:
			if speed > 0.5:
				speed -= BRAKE_DECEL * delta
			else:
				speed -= ACCEL * 0.6 * delta
		else:
			speed = move_toward(speed, 0.0, COAST_DECEL * delta)
		speed -= speed * 0.15 * delta
		speed = clampf(speed, -MAX_REVERSE, MAX_SPEED)
		if absf(speed) > 0.05 and absf(steer_angle) > 0.001:
			rotate_y(speed / WHEEL_BASE * tan(steer_angle) * delta)
		var fwd: Vector3 = -global_transform.basis.z
		fwd.y = 0.0
		fwd = fwd.normalized()
		velocity.x = fwd.x * speed
		velocity.z = fwd.z * speed
		if is_on_floor():
			velocity.y = -0.5
		else:
			velocity.y -= 20.0 * delta
		move_and_slide()
		for pivot in _wheel_pivots:
			pivot.rotate_x(-speed * delta / 0.35)

	func _terrain_follow() -> void:
		var gp := global_position
		gp.y = manager.ground_y(gp.x, gp.z)
		global_position = gp

	## PIT: pull alongside the player car's rear quarter, then ram it.
	## The target is 1.5 m behind the player car, 2.3 m to the side this
	## car is already on (no crossing over in front of the player).
	func _pit_step(delta: float) -> void:
		var dc: CharacterBody3D = manager._driven_car()
		if dc == null or manager.player == null:
			state = State.CHASE
			return
		var dc_speed: float = absf(float(dc.get("speed")))
		if dc_speed <= manager.PIT_MIN_PLAYER_SPEED:
			# Player slowed down — the PIT is off; back to the chase.
			state = State.CHASE
			return
		var fwd := -dc.global_transform.basis.z
		fwd.y = 0.0
		fwd = fwd.normalized()
		var right := fwd.cross(Vector3.UP)
		var rel: Vector3 = dc.global_transform.affine_inverse() * global_position
		var side := 1.0 if rel.x >= 0.0 else -1.0
		var target: Vector3 = dc.global_position - fwd * 1.5 + right * (2.3 * side)
		var d: float = _flat_dist(global_position, target)
		if d < manager.PIT_TRIGGER_DIST:
			_execute_pit(dc, side)
			return
		var target_speed: float = minf(dc_speed + manager.PIT_APPROACH_EXTRA, manager.PIT_APPROACH_MAX)
		_drive_toward(target, target_speed, delta)

	func _execute_pit(dc: CharacterBody3D, side: float) -> void:
		# Hit the rear quarter on the side we're on: the rear swings
		# away from us, the nose swings toward us — the car spins out.
		# Never an insta-wreck: the player keeps 45% of their speed
		# and full steering, so they can recover and keep driving.
		# Progression chunk: Armour softens it — each tier keeps 15%
		# more speed and cuts the yaw kick 15%.
		var tier: int = int(dc.get("armour_tier")) if "armour_tier" in dc else 0
		var spin: float = -signf(side) * manager.PIT_YAW_KICK * (1.0 - 0.15 * float(tier))
		dc.rotate_y(spin)
		dc.set("speed", float(dc.get("speed")) * (manager.PIT_PLAYER_SLOW + 0.15 * float(tier)))
		dc.set("steer_angle", spin * 0.6)
		speed *= 0.6
		manager._pit_count += 1
		manager._pit_cooldown = manager.PIT_COOLDOWN
		state = State.CHASE
		print("PoliceCar: PIT executed spin=%.2f player_speed=%.1f armour=%d" % [spin, float(dc.get("speed")), tier])

	## ROADBLOCK car: parked until rammed. A ram at speed shoves the car
	## aside (it slides to a stop, spinning) and slows the player — the
	## player plows through instead of hanging up on a solid wall.
	func _roadblock_car_step(delta: float) -> void:
		if _scattered:
			_scatter_vel = _scatter_vel.move_toward(Vector3.ZERO, 12.0 * delta)
			velocity = _scatter_vel
			if is_on_floor():
				velocity.y = -0.5
			else:
				velocity.y -= 20.0 * delta
			move_and_slide()
			rotate_y(_scatter_spin * delta)
			if _scatter_vel.length() < 0.3:
				_scatter_spin = 0.0
			return
		# Parked: brake to a stop, then watch for a ram.
		speed = move_toward(speed, 0.0, BRAKE_DECEL * delta)
		velocity = Vector3.ZERO
		move_and_slide()
		var dc: CharacterBody3D = manager._driven_car()
		if dc != null:
			var dd: float = _flat_dist(global_position, dc.global_position)
		if dc == null:
			return
		var dc_speed: float = absf(float(dc.get("speed")))
		if dc_speed < manager.ROADBLOCK_SCATTER_SPEED:
			return
		var to_car := global_position - dc.global_position
		to_car.y = 0.0
		var d: float = to_car.length()
		if d > manager.ROADBLOCK_SCATTER_DIST:
			return
		var dc_fwd := -dc.global_transform.basis.z
		dc_fwd.y = 0.0
		dc_fwd = dc_fwd.normalized()
		if dc_fwd.dot(to_car.normalized()) < 0.3:
			return  # not driving at us (passing by / reversing away)
		var push := to_car.normalized()
		_scatter_vel = push * 9.0
		_scatter_spin = 2.5 if push.x >= 0.0 else -2.5
		_scattered = true
		# Progression chunk: Armour keeps 13% more speed per tier
		# through a roadblock ram (base: keep 60%).
		var tier2: int = int(dc.get("armour_tier")) if "armour_tier" in dc else 0
		dc.set("speed", float(dc.get("speed")) * (0.6 + 0.13 * float(tier2)))
		# Go non-solid so the player plows through the wreck's old spot
		# instead of grinding to a halt on it.
		set_deferred("collision_layer", 0)
		set_deferred("collision_mask", 0)
		print("PoliceCar: roadblock car scattered (player_speed=%.1f)" % [dc_speed])

	func nearest_waypoint_idx() -> int:
		var best := 0
		var best_d := INF
		for i in manager.patrol_waypoints.size():
			var d: float = _flat_dist(global_position, manager.patrol_waypoints[i])
			if d < best_d:
				best_d = d
				best = i
		return best

	static func _flat_dist(a: Vector3, b: Vector3) -> float:
		var dx: float = a.x - b.x
		var dz: float = a.z - b.z
		return sqrt(dx * dx + dz * dz)

	func _drive_toward(target: Vector3, target_speed: float, delta: float) -> void:
		var to := target - global_position
		to.y = 0.0
		var dist: float = to.length()
		if dist < 0.5:
			speed = move_toward(speed, 0.0, BRAKE_DECEL * delta)
		else:
			# Steering: desired yaw vs current yaw, clamped like car.gd.
			var desired_yaw := atan2(-to.x, -to.z)
			var yaw_err := wrapf(desired_yaw - rotation.y, -PI, PI)
			var steer_input := clampf(yaw_err / 0.6, -1.0, 1.0)
			var speed_factor: float = clampf(1.0 - absf(speed) / manager.CHASE_SPEED_MAX * 0.6, 0.4, 1.0)
			var target_steer: float = steer_input * STEER_MAX * speed_factor
			steer_angle = move_toward(steer_angle, target_steer, 2.5 * delta)
			# Slow down for sharp turns so the car does not orbit the point.
			var corner_speed: float = target_speed if absf(yaw_err) < 0.6 else target_speed * 0.45
			if speed < corner_speed:
				speed += ACCEL * delta
			elif speed > corner_speed:
				speed -= BRAKE_DECEL * 0.6 * delta
			speed = clampf(speed, -8.0, manager.CHASE_SPEED_MAX)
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

	func _flash(delta: float) -> void:
		# Alternate red / blue every 0.35 s. Only the light bar flashes,
		# and only when wanted > 0 (patrolling cars run dark).
		_flash_timer -= delta
		if _flash_timer <= 0.0:
			_flash_timer = 0.35
			_flash_red_on = not _flash_red_on
		var active: bool = manager.wanted > 0
		if _light_red:
			_light_red.emission_energy_multiplier = 2.5 if (active and _flash_red_on) else 0.08
		if _light_blue:
			_light_blue.emission_energy_multiplier = 2.5 if (active and not _flash_red_on) else 0.08

	# -- visuals -----------------------------------------------------

	func _build_visuals() -> void:
		var col := CollisionShape3D.new()
		var box := BoxShape3D.new()
		box.size = Vector3(2.0, 1.5, 4.2)
		col.shape = box
		col.position = Vector3(0, 0.75, 0)
		add_child(col)

		# KayKit police car (chunk 2): body + 4 spinning wheel meshes,
		# shared citybits atlas. Physics, collision box and light-bar
		# behaviour unchanged. The light-bar boxes sit on the KayKit
		# roof (its modelled bar tops out at y=1.86), not at the old
		# procedural cabin height.
		_wheel_pivots = KayKitCar.add_kaykit_car(self, "res://assets/kaykit/car_police.gltf")

		# Cars-graphics chunk: merged glass / trim / hubs + lamp
		# quads. Police cars had no headlights before (only the light
		# bar) — the lamp quads give them some now, flipped by
		# set_headlights below. No new SpotLights.
		var det: Dictionary = CarDetail.add_car_detail(self, "res://assets/kaykit/car_police.gltf")
		_lights_mat = det.get("lights_mat") as StandardMaterial3D

		# Light bar: red / blue emissive boxes (own materials per car, so
		# flashing one car never flashes the others).
		_light_red = StandardMaterial3D.new()
		_light_red.albedo_color = Color(0.6, 0.02, 0.02)
		_light_red.emission_enabled = true
		_light_red.emission = Color(1.0, 0.05, 0.05)
		_light_red.emission_energy_multiplier = 0.08
		_add_box(Vector3(-0.32, 1.90, 0.2), Vector3(0.5, 0.16, 0.3), _light_red)
		_light_blue = StandardMaterial3D.new()
		_light_blue.albedo_color = Color(0.02, 0.02, 0.6)
		_light_blue.emission_enabled = true
		_light_blue.emission = Color(0.05, 0.1, 1.0)
		_light_blue.emission_energy_multiplier = 0.08
		_add_box(Vector3(0.32, 1.90, 0.2), Vector3(0.5, 0.16, 0.3), _light_blue)

	func _add_box(pos: Vector3, size: Vector3, mat: Material) -> MeshInstance3D:
		var mi := MeshInstance3D.new()
		var bm := BoxMesh.new()
		bm.size = size
		mi.mesh = bm
		mi.material_override = mat
		mi.position = pos
		add_child(mi)
		return mi

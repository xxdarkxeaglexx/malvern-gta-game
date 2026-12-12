extends Node3D
## PoliceManager — foot officers for the Malvern crime game (Chunk 4).
## Godot 4.3, gl_compatibility, low-poly, no textures, no new lights.
## Owns up to MAX_OFFICERS officers on the shared character rig
## (character_rig.gd): 15 boxes each in ONE MultiMesh batch (1 draw call
## for all 4 officers, +1 for their eye batch) instead of ~11
## MeshInstance3Ds per officer (~44 draws). Collision stays a per-officer
## capsule CharacterBody3D; only the visuals are batched.
##
## Expected GameState API (autoload at /root/GameState — ALL calls are
## guarded: if the singleton or the method is missing, the manager still
## works locally and logs a warning instead of crashing):
##   GameState.clear_wanted()        — called on arrest
##   GameState.add_money(-100)       — arrest fine, called on arrest
##   GameState.set_wanted(stars)     — kept in sync whenever wanted changes
##   GameState.decay_wanted()        — called when officers give up a search
##     (if missing, the manager falls back to set_wanted(wanted - 1))
## The coordinator must create the GameState autoload before wiring this in.
## If no GameState exists, wanted/money are tracked locally only.
##
## Wiring (coordinator, in main.gd after the car is built):
##   var police := PoliceManager.new()            # load("res://police.gd")
##   police.station_pos = Vector3(-185, 0, -35)  # from emergency_poi.json
##   police.set_sample_height(Callable(main, "sample_height"))
##   police.set_player(car)
##   police.set_wanted(0)
##   add_child(police)

##
## Police-shoot chunk: every officer carries the ONE shared cop pistol
## (cop_pistol.gd — 10 dmg, 1 shot / 1.2 s, 25% miss, 30 m) and fires
## at the player from MIN_WANTED (2) stars in CHASE / ROADBLOCK with
## clear line of sight (CHASE, ROADBLOCK and CAR_EXIT). A stopped police
## car's driver gets out as one of the 4 existing officer slots (same
## batch, still 1 draw + 1 eye draw). He walks back and gets in when the
## player is > 60 m away or wanted hits 0; if the car was stolen he
## stays on foot as a normal officer. Cop shots never raise wanted.
## While the player is dead (WASTED hold) nobody shoots or arrests.

const Rig = preload("res://character_rig.gd")
const PersonModel = preload("res://person_model.gd")
## People chunk (Dec 12): officers within MODEL_IN m of the camera are
## drawn as painted PS2-style bodies (navy town patrol / tan county
## deputy, 1 draw call each, max 4); farther ones stay boxes. Kept as a
## body until MODEL_OUT m so nobody flickers at the edge.
const MODEL_IN := 34.0
const MODEL_OUT := 40.0
const CopPistol = preload("res://cop_pistol.gd")

const MAX_OFFICERS := 4
const SPAWN_POS := Vector3(-3.5, 0.0, 2.4)  # player respawn (main.gd SPAWN_POS)
const SPAWN_YAW := 0.61                     # player respawn yaw (main.gd)
const ARREST_FINE := -100  # fallback only: the live fine scales with
	# wanted stars (progression.gd BUSTED_FINES) — see _on_arrest.
const ProgressionTables = preload("res://progression.gd")

## Police-exit chunk: a stopped police car's driver gets out and shoots.
## The driver is one of the MAX_OFFICERS slots above (same MultiMesh
## batch, zero new draw calls). His pistol is the shared cop pistol —
## NO pistol numbers live here (see cop_pistol.gd).
const EXIT_TRIGGER_DIST := CopPistol.EXIT_DIST      # 30 m
const EXIT_MIN_WANTED := CopPistol.MIN_WANTED       # 2 stars
const EXIT_GIVE_UP_DIST := CopPistol.RETURN_DIST    # 60 m; beyond this he walks back
const EXIT_STAND_DIST := 25.0      # m; closer than this (with LOS) he stands and shoots
const EXIT_DOOR_LOCAL := Vector3(-1.6, 0.0, -0.2)  # driver door, car-local (car is 2 m wide)

## Tunable timings (spec defaults; the headless test shortens them).
@export var officer_count := 4
@export var lose_timeout := 10.0   # s without LOS / beyond 60 m before SEARCH
@export var lose_distance := 60.0  # m; beyond this, LOS is treated as lost
@export var search_duration := 10.0
@export var arrest_hold := 2.0     # s within 2 m before the arrest lands
@export var patrol_speed := 2.5
@export var chase_walk_speed := 5.0
@export var chase_run_speed := 7.0  # at wanted >= 3

var wanted := 0
var player: Node3D = null
var station_pos := Vector3(-185.0, 0.0, -35.0)
var patrol_points: Array[Vector3] = []
var sample_height_fn := Callable()

var _officers: Array = []
var _batch: MultiMeshInstance3D
var _eye_batch: MultiMeshInstance3D
var _models: Array[PersonModel] = []  # one painted body per officer slot
var _rng := RandomNumberGenerator.new()
var player_dead := false  # police-shoot chunk: set by main.gd during WASTED
# Probe counters (police-shoot chunk): every cop shot, and the subset
# fired by an exited driver. hits x CopPistol.DAMAGE = HP lost to cops.
var _cop_shots := 0
var _cop_hits := 0
var _driver_shots := 0
var _driver_hits := 0
var _last_shot_ms := -1
var _min_shot_gap_ms := -1  # smallest gap seen between two shots of ONE cop

signal wanted_changed(stars: int)
signal player_arrested(driven_car, stars_at_bust)  # progression
	# chunk: the car the player was driving when busted (null on foot)
	# + the wanted stars AT the bust (wanted is already 0 by emit
	# time) — main impounds the car at the fee for those stars.
	# NOTE: every listener must declare BOTH parameters — Godot
	# ERRORS on arity mismatch instead of dropping extras (a 0-arg
	# missions._on_arrested broke the busted screen until fixed).


func _ready() -> void:
	_rng.randomize()
	if patrol_points.is_empty():
		patrol_points = [
			Vector3(-157.6, 0, -16.8),
			Vector3(-127.4, 0, 24.6),
			Vector3(-34.8, 0, -42.3),
			Vector3(-105.2, 0, -137.4),
			Vector3(-187.3, 0, -57.7),
		]
	officer_count = clampi(officer_count, 1, MAX_OFFICERS)
	for i in officer_count:
		var off := Officer.new()
		off.manager = self
		off.patrol_idx = i % patrol_points.size()
		off.state = Officer.State.PATROL
		off.rig.style_police(_rng)
		add_child(off)
		# Spawn at the station, staggered so they do not stack.
		var sx: float = station_pos.x + float(i % 2) * 2.0 - 1.0
		var sz: float = station_pos.z + float(i / 2) * 2.0 - 1.0
		off.global_position = Vector3(sx, ground_y(sx, sz), sz)
		_officers.append(off)
	# One batched draw for all officers (+1 for eyes): 15 boxes x 4
	# officers = 60 instances, 720 tris total (was ~44 MeshInstance3Ds).
	_batch = Rig.make_batch(MAX_OFFICERS * Rig.POLICE_PARTS)
	_batch.name = "OfficerMeshes"
	_batch.custom_aabb = AABB(Vector3(station_pos.x - 10, -10, station_pos.z - 10), Vector3(20, 30, 20))
	add_child(_batch)
	_eye_batch = Rig.make_eye_batch(MAX_OFFICERS * 2)
	_eye_batch.name = "OfficerEyes"
	_eye_batch.custom_aabb = _batch.custom_aabb
	add_child(_eye_batch)
	for i in _officers.size():
		_officers[i].rig.tint_police(_batch.multimesh, i * Rig.POLICE_PARTS)
		var model := PersonModel.new()
		model.name = "OfficerModel%d" % i
		add_child(model)
		model.set_outfit(_officers[i].rig.outfit)
		model.visible = false
		_models.append(model)
	_batch.multimesh.visible_instance_count = _officers.size() * Rig.POLICE_PARTS
	_eye_batch.multimesh.visible_instance_count = _officers.size() * 2
	print("PoliceManager: %d officers spawned at station %s" % [officers_count(), str(station_pos)])


## Per-frame batched poses: the officers' physics bodies move, the
## manager draws their rig instances (same pattern as pedestrians.gd).
func _process(delta: float) -> void:
	if _batch == null:
		return
	# Police-shoot chunk: the pistol is drawn from the same star level
	# cops start firing at (was 3) — never shot by an empty-handed cop.
	var armed := wanted >= CopPistol.MIN_WANTED
	var mesh := _batch.multimesh
	var eyes := _eye_batch.multimesh
	var lo := Vector3(INF, INF, INF)
	var hi := Vector3(-INF, -INF, -INF)
	var cam := get_viewport().get_camera_3d()
	for i in _officers.size():
		var off: Officer = _officers[i]
		var first := i * Rig.POLICE_PARTS
		var model: PersonModel = _models[i] if i < _models.size() else null
		if off.get("_downed"):
			Rig.hide_range(mesh, first, Rig.POLICE_PARTS)
			Rig.hide_range(eyes, i * 2, 2)
			if model != null:
				model.visible = false
			continue
		lo = lo.min(off.global_position)
		hi = hi.max(off.global_position)
		off.rig.animate(delta, off.get("_speed"), off.get("_running"), false, 0.0)
		var base := Transform3D(Basis(Vector3.UP, off.rotation.y), off.global_position)
		# A driver who got out of his car always has the pistol drawn.
		var gun_out: bool = armed or off.state == Officer.State.CAR_EXIT
		if model != null and cam != null:
			var d := cam.global_position.distance_to(off.global_position)
			model.visible = d <= (MODEL_OUT if model.visible else MODEL_IN)
		off.rig.use_model = model != null and model.visible
		off.rig.use_hand_origin = off.rig.use_model
		if off.rig.use_model:
			off.rig.pose_model(model, base, gun_out, 0.0, true)
			off.rig.hand_origin = model.grip_global()
			Rig.hide_range(eyes, i * 2, 2)
		else:
			off.rig.draw_eyes(eyes, i * 2, base)
		off.rig.draw_police_pose(mesh, first, base, gun_out)
	# Tight AABB around the officers so the batch culls when off-screen
	# (a map-wide AABB would force 2 draws every frame, everywhere).
	if lo.x < INF:
		var aabb := AABB(lo - Vector3(2, 2, 2), (hi - lo) + Vector3(4, 6, 4))
		_batch.custom_aabb = aabb
		_eye_batch.custom_aabb = aabb


## Police chunk: does ANY officer currently see the player? The
## cooldown (main.gd) reads this together with the cars' version —
## the heat only drops when NO police sees the player at all.
## CHASE / ARREST officers see the player when they have line of sight
## inside lose_distance. SEARCH officers gave up, but one who walks
## right up to the player (12 m, clear LOS) spots them again — a cop
## standing on top of you must not let the heat drop. ROADBLOCK
## officers see the player inside 40 m with clear LOS.
func any_sees_player() -> bool:
	if player == null:
		return false
	for off in _officers:
		if off.get("_downed"):
			continue
		var dist: float = Officer._flat_dist(off.global_position, player.global_position)
		if off.state == Officer.State.CHASE:
			if dist <= lose_distance and not bool(off.get("_los_blocked")):
				return true
		elif off.state == Officer.State.ARREST:
			return true
		elif off.state == Officer.State.ROADBLOCK:
			if dist <= 40.0 and not bool(off.get("_los_blocked")):
				return true
		elif off.state == Officer.State.SEARCH:
			if dist <= 12.0 and not bool(off.get("_los_blocked")):
				return true
		elif off.state == Officer.State.CAR_EXIT:
			# Police-exit chunk: a driver shooting at you sees you by
			# the same rule as a chasing officer.
			if dist <= lose_distance and not bool(off.get("_los_blocked")):
				return true
	return false


## Police chunk: post officers at a roadblock. Pulls the nearest
## PATROL / SEARCH officers first; a CHASE officer far from the player
## (> 60 m — dispatch redirects a distant unit, never one on top of
## the player) can be pulled too, because at wanted >= 3 every officer
## is usually chasing and a PATROL-only pull would post nobody. They
## are placed AT the post, because a roadblock is a setup that appears
## ahead with its officers, not a chase that walks in.
## Returns how many officers were posted.
func assign_roadblock_posts(posts: Array[Vector3]) -> int:
	var assigned := 0
	for post in posts:
		var best: Officer = null
		var best_d := INF
		for off in _officers:
			if off.get("_downed") or off.state == Officer.State.ROADBLOCK:
				continue
			if off.state == Officer.State.CHASE or off.state == Officer.State.ARREST:
				if player == null or Officer._flat_dist(off.global_position, player.global_position) <= 60.0:
					continue
			if off.state != Officer.State.PATROL and off.state != Officer.State.SEARCH and off.state != Officer.State.CHASE:
				continue
			var d: float = off.global_position.distance_to(post)
			if d < best_d:
				best_d = d
				best = off
		if best != null:
			best.state = Officer.State.ROADBLOCK
			best.roadblock_post = post
			best.arrest_timer = 0.0
			best.search_timer = 0.0
			best.lose_timer = 0.0
			best.global_position = Vector3(post.x, ground_y(post.x, post.z), post.z)
			assigned += 1
	print("PoliceManager: %d officers posted at roadblock" % assigned)
	return assigned


## Police chunk: stand the roadblock officers down (back to patrol).
func release_roadblock_officers() -> void:
	for off in _officers:
		if off.state == Officer.State.ROADBLOCK:
			off.state = Officer.State.PATROL
			off.arrest_timer = 0.0
			off.search_timer = 0.0
			off.lose_timer = 0.0


## Police-exit chunk: the driver of a stopped police car gets out.
## Called by PoliceCarManager when its car is stopped, the player is
## within 30 m and wanted >= 2. The driver is one of the EXISTING
## officer slots (same batch, zero new draw calls), placed at the car's
## driver door in CAR_EXIT. Slot pick: a PATROL / IDLE / SEARCH officer
## first, else a CHASE officer more than 60 m from the player (same
## rule as roadblock posts — never one already on top of the player).
## Among those, the one farthest from the player is taken, so the slot
## swap is least likely to be seen. Downed, ROADBLOCK, ARREST and
## already-exited officers are never taken. Returns true if a driver
## got out (false = no free slot; the car stays a normal car).
func deploy_car_officer(car: Node3D) -> bool:
	if car == null or not is_instance_valid(car):
		return false
	var best: Officer = null
	var best_score := -INF
	for off in _officers:
		if off.get("_downed"):
			continue
		var d: float = 0.0
		if player != null:
			d = Officer._flat_dist(off.global_position, player.global_position)
		var score := -INF
		if off.state == Officer.State.PATROL or off.state == Officer.State.IDLE or off.state == Officer.State.SEARCH:
			score = 100000.0 + d
		elif off.state == Officer.State.CHASE and (player == null or d > 60.0):
			score = d
		else:
			continue
		if score > best_score:
			best_score = score
			best = off
	if best == null:
		return false
	var door := car_door_pos(car)
	best.global_position = door
	best.rotation.y = car.rotation.y
	best.velocity = Vector3.ZERO
	best.home_car = car
	best.state = Officer.State.CAR_EXIT
	best.arrest_timer = 0.0
	best.search_timer = 0.0
	best.lose_timer = 0.0
	best._shot_timer = CopPistol.FIRE_INTERVAL  # one interval to get out and aim
	best._los_timer = 0.0  # fresh LOS from the door on the next frame
	print("PoliceManager: driver got out of police car at %s" % [str(door)])
	return true


## True while the player is driving a valid car (same test as
## police_car.gd _is_player_driving). Car officers use it to go back
## to their car instead of standing and shooting at a driver.
func player_driving() -> bool:
	if player == null or not bool(player.get("is_in_car")):
		return false
	var cref = player.get("car_ref")
	return cref != null and is_instance_valid(cref)


## The driver-door spot beside a police car, on the ground.
func car_door_pos(car: Node3D) -> Vector3:
	var p: Vector3 = car.global_transform * EXIT_DOOR_LOCAL
	return Vector3(p.x, ground_y(p.x, p.z), p.z)


## Police-exit chunk: the driver walked back and got in. The car drives
## again; the officer slot goes back to the station (out of sight) and
## rejoins the normal foot-officer pool: CHASE if wanted > 0, else PATROL.
func _on_car_officer_back_in(off: Officer) -> void:
	var car: Node3D = off.home_car
	off.home_car = null
	if car != null and is_instance_valid(car) and car.has_method("driver_back_in"):
		car.call("driver_back_in")
	var idx: int = _officers.find(off)
	var sx: float = station_pos.x + float(maxi(idx, 0) % 2) * 2.0 - 1.0
	var sz: float = station_pos.z + float(maxi(idx, 0) / 2) * 2.0 - 1.0
	off.global_position = Vector3(sx, ground_y(sx, sz), sz)
	off.velocity = Vector3.ZERO
	off.lose_timer = 0.0
	off.arrest_timer = 0.0
	off.search_timer = 0.0
	if wanted > 0:
		off.state = Officer.State.CHASE
		if player != null:
			off.last_seen_pos = player.global_position
	else:
		off.state = Officer.State.PATROL
	print("PoliceManager: driver back in police car")


## Police-shoot chunk: can cops fire at all right now? Player present,
## not dead (WASTED hold), wanted at the shared pistol threshold.
func cops_can_fire() -> bool:
	return player != null and not player_dead and wanted >= CopPistol.MIN_WANTED


## Police-shoot chunk: one shot from ANY officer (foot officer, roadblock
## officer or exited driver) through the ONE shared cop pistol. The
## caller has already checked the cooldown, range and the existing 2x/s
## LOS flag; CopPistol.fire does the single fresh ray at the trigger.
## Returns CopPistol.fire's result (-1 blocked, 0 miss, 10 hit).
func _officer_fire(off: Officer) -> int:
	var fwd: Vector3 = -off.global_transform.basis.z
	var muzzle: Vector3 = off.global_position + Vector3(0, 1.35, 0) + fwd * 0.5
	var r: int = CopPistol.fire(self, muzzle, player, off._los_ignore(), _rng)
	if r < 0:
		return r
	_cop_shots += 1
	if r > 0:
		_cop_hits += 1
	if off.state == Officer.State.CAR_EXIT:
		_driver_shots += 1
		if r > 0:
			_driver_hits += 1
	var now := Time.get_ticks_msec()
	if off._last_fire_ms >= 0:
		var gap: int = now - off._last_fire_ms
		if _min_shot_gap_ms < 0 or gap < _min_shot_gap_ms:
			_min_shot_gap_ms = gap
	off._last_fire_ms = now
	_last_shot_ms = now
	return r


## main.gd: freeze cop fire + arrests during the WASTED hold.
func set_player_dead(dead: bool) -> void:
	player_dead = dead


## Probe hooks (police-shoot chunk).
func debug_cop_shots() -> int:
	return _cop_shots


func debug_cop_hits() -> int:
	return _cop_hits


func debug_driver_shots() -> int:
	return _driver_shots


func debug_driver_hits() -> int:
	return _driver_hits


## Smallest real-time gap (ms) between two consecutive shots of the
## same cop; -1 until some cop has fired twice. Physics-time gaps are
## 1.2 s; real-time gaps can only be LONGER under a slow probe renderer.
func debug_min_shot_gap_ms() -> int:
	return _min_shot_gap_ms


## Officer index currently out of a car (CAR_EXIT / CAR_RETURN), or -1.
func debug_driver_index() -> int:
	for i in _officers.size():
		var off: Officer = _officers[i]
		if off.state == Officer.State.CAR_EXIT or off.state == Officer.State.CAR_RETURN:
			return i
	return -1


## Probe hook: the car officer idx got out of (null = none).
func debug_officer_home_car(idx: int) -> Node:
	if idx < 0 or idx >= _officers.size():
		return null
	return (_officers[idx] as Officer).home_car


# ------------------------------------------------------------------ API

func set_wanted(stars: int) -> void:
	stars = clampi(stars, 0, 5)
	if stars == wanted:
		return
	wanted = stars
	_gs_call("set_wanted", [stars])
	wanted_changed.emit(stars)
	_apply_wanted_to_officers()


func get_wanted() -> int:
	return wanted


## Pushes the current wanted level to the officers: wanted > 0 sends
## PATROL / IDLE / SEARCH officers into CHASE; wanted 0 stands them down.
func _apply_wanted_to_officers() -> void:
	for off in _officers:
		if off.get("_downed"):
			continue
		if wanted > 0:
			if off.state == Officer.State.PATROL or off.state == Officer.State.IDLE or off.state == Officer.State.SEARCH:
				off.state = Officer.State.CHASE
				off.lose_timer = 0.0
				if player != null:
					off.last_seen_pos = player.global_position
		else:
			# Police-exit chunk: an exited driver is not yanked to
			# PATROL — he sees wanted 0 and walks back to his car.
			if off.state == Officer.State.CAR_EXIT or off.state == Officer.State.CAR_RETURN:
				continue
			if off.state != Officer.State.PATROL:
				off.state = Officer.State.PATROL
				off.arrest_timer = 0.0
				off.search_timer = 0.0


func set_player(node: Node3D) -> void:
	player = node


func set_sample_height(callable_fn: Callable) -> void:
	sample_height_fn = callable_fn


func set_patrol_points(points: Array[Vector3]) -> void:
	patrol_points = points


func officers_count() -> int:
	return _officers.size()


func get_officer_states() -> Array[String]:
	var out: Array[String] = []
	for off in _officers:
		out.append(Officer.state_name(off.state))
	return out


func get_officer_positions() -> Array[Vector3]:
	var out: Array[Vector3] = []
	for off in _officers:
		out.append(off.global_position)
	return out


## Carjacking chunk — probe hook: place officer idx at a position on
## patrol, so the --carjack probe has a cop with line of sight to a
## steal. The officer walks back to its patrol points afterwards
## (the steal check happens within ~1.5 s, while it is still there).
func debug_place_officer(idx: int, pos: Vector3) -> void:
	if idx < 0 or idx >= _officers.size():
		return
	var off: Officer = _officers[idx]
	off._release_home_car()  # police-exit chunk: never strand a car
	off.global_position = Vector3(pos.x, ground_y(pos.x, pos.z), pos.z)
	off.state = Officer.State.PATROL


## Carjacking chunk: does ANY foot officer have clear line of sight
## to the player inside max_dist, regardless of state? The steal rule
## reuses the per-officer LOS ray (_los_blocked, refreshed 2x/s) but
## not the cooldown's state gating — a PATROL officer watching you
## steal a car calls it in, even though it would not keep the heat
## by itself. Downed officers never count.
func any_officer_has_los(max_dist: float) -> bool:
	if player == null:
		return false
	for off in _officers:
		if off.get("_downed"):
			continue
		var dist: float = Officer._flat_dist(off.global_position, player.global_position)
		if dist <= max_dist and not bool(off.get("_los_blocked")):
			return true
	return false


func ground_y(x: float, z: float) -> float:
	if sample_height_fn.is_valid():
		return float(sample_height_fn.call(x, z))
	return 0.0


# ------------------------------------------------------------------ internals

func _on_arrest(_officer: Officer) -> void:
	# Progression chunk: the busted fine scales with wanted stars at
	# arrest time (1 star stays cheap). The driven car (if any) is
	# passed to the signal so main can impound it — captured BEFORE
	# exit_car, which clears the player's car reference.
	var stars_at_bust: int = wanted
	var fine: int = -ProgressionTables.busted_fine(stars_at_bust)
	var driven: Node = null
	if player != null and bool(player.get("is_in_car")):
		driven = player.get("car_ref") as Node
	_gs_call("clear_wanted", [])
	_gs_call("add_money", [fine])
	if player != null and bool(player.get("is_in_car")) and player.has_method("exit_car"):
		player.call("exit_car")  # coordinator: else the hidden player stays glued to the car
	if player != null:
		var gy: float = ground_y(SPAWN_POS.x, SPAWN_POS.z)
		player.global_position = Vector3(SPAWN_POS.x, gy + 0.5, SPAWN_POS.z)
		player.rotation.y = SPAWN_YAW
		if player.get("speed") != null:
			player.set("speed", 0.0)
		if player is CharacterBody3D:
			(player as CharacterBody3D).velocity = Vector3.ZERO
	wanted = 0
	_gs_call("set_wanted", [0])
	wanted_changed.emit(0)
	for off in _officers:
		if off.get("_downed"):
			continue
		# Police-exit chunk: an exited driver walks back to his car
		# (wanted is 0 now) instead of leaving it parked forever.
		if off.state == Officer.State.CAR_EXIT or off.state == Officer.State.CAR_RETURN:
			off.state = Officer.State.CAR_RETURN
			continue
		off.state = Officer.State.PATROL
		off.arrest_timer = 0.0
		off.search_timer = 0.0
		off.lose_timer = 0.0
	player_arrested.emit(driven, stars_at_bust)
	print("PoliceManager: ARREST — wanted cleared, player respawned at %s, fine $%d (stars=%d)" % [str(SPAWN_POS), -fine, stars_at_bust])


func _on_search_done(officer: Officer) -> void:
	officer.state = Officer.State.PATROL
	officer.search_timer = 0.0
	officer.lose_timer = 0.0
	# Only decay the heat once every officer has given up the chase.
	for off in _officers:
		if off.state == Officer.State.CHASE or off.state == Officer.State.SEARCH:
			return
	if wanted > 0:
		# Decay by one star. Officers stay on PATROL after giving up:
		# they only re-chase if wanted is raised again (a new crime),
		# so the decay is not immediately undone by _apply_wanted.
		wanted = maxi(0, wanted - 1)
		_gs_call("set_wanted", [wanted])  # coordinator: game_state.decay_wanted needs (delta, hidden); direct set is the safe call
		wanted_changed.emit(wanted)


func has_line_of_sight(from_pos: Vector3, to_pos: Vector3, ignore_rids: Array[RID]) -> bool:
	var space := get_world_3d().direct_space_state
	if space == null:
		return true
	var query := PhysicsRayQueryParameters3D.create(from_pos, to_pos)
	query.exclude = ignore_rids
	query.collision_mask = 0xFFFFFFFF
	var hit := space.intersect_ray(query)
	return hit.is_empty()


func _gs() -> Node:
	return get_node_or_null("/root/GameState")


## Calls a GameState method only if the singleton and method exist.
## Returns true if the call was made.
func _gs_call(method_name: String, args: Array) -> bool:
	var gs := _gs()
	if gs != null and gs.has_method(method_name):
		gs.callv(method_name, args)
		return true
	if gs == null:
		print("PoliceManager: no /root/GameState — GameState.%s skipped (local state only)" % method_name)
	else:
		print("PoliceManager: GameState missing method %s — skipped" % method_name)
	return false


# ------------------------------------------------------------------ officer

class Officer extends CharacterBody3D:
	enum State { IDLE, PATROL, CHASE, SEARCH, ARREST, ROADBLOCK, CAR_EXIT, CAR_RETURN }

	var manager: Node = null
	var state: int = State.IDLE
	var rig: Rig = Rig.new()
	var _hp := 100  # coordinator: shooting an officer can down them
	var _downed := false
	var _speed := 0.0  # horizontal speed, read by the manager's rig draw
	var _running := false
	var patrol_idx := 0
	var last_seen_pos := Vector3.ZERO
	var roadblock_post := Vector3.ZERO  # police chunk: assigned post
	var lose_timer := 0.0
	var arrest_timer := 0.0
	var search_timer := 0.0
	# Police-exit chunk: the police car this officer got out of (null
	# for a normal foot officer). Police-shoot chunk: _shot_timer is the
	# shared cop pistol cooldown — the ONLY per-frame pistol work.
	var home_car: Node3D = null
	var _shot_timer := 0.0
	var _last_fire_ms := -1  # probe: real time of this cop's last shot

	var _los_timer := 0.0
	var _los_blocked := false

	static func state_name(s: int) -> String:
		return ["IDLE", "PATROL", "CHASE", "SEARCH", "ARREST", "ROADBLOCK", "CAR_EXIT", "CAR_RETURN"][clampi(s, 0, 7)]

	func _ready() -> void:
		floor_snap_length = 0.3
		var col := CollisionShape3D.new()
		var cap := CapsuleShape3D.new()
		cap.radius = 0.35
		cap.height = 1.8
		col.shape = cap
		col.position = Vector3(0, 0.9, 0)
		add_child(col)

	func take_damage(amount: int, from_pos: Vector3) -> bool:
		if _downed:
			return false
		_hp -= amount
		if _hp <= 0:
			# Police-exit chunk: a downed driver leaves his car parked
			# and empty (driver_out stays on); it stays jackable.
			_downed = true
			state = State.IDLE
			visible = false
			set_deferred("collision_layer", 0)
			set_deferred("collision_mask", 0)
			velocity = Vector3.ZERO
			return true
		return false


	func _physics_process(delta: float) -> void:
		if manager == null or _downed:
			return
		# Line-of-sight re-check, twice a second (staggered by
		# _los_timer) — every state reads _los_blocked (CHASE, SEARCH
		# proximity, ROADBLOCK), and the manager's any_sees_player()
		# reads it for the cooldown. Was CHASE-only before the police
		# chunk; SEARCH / ROADBLOCK officers need it too.
		_los_timer -= delta
		if _los_timer <= 0.0:
			_los_timer = 0.5
			_los_blocked = not _has_los_to_player()
		match state:
			State.IDLE:
				pass
			State.PATROL:
				_patrol_step(delta)
			State.CHASE:
				_chase_step(delta)
			State.SEARCH:
				_search_step(delta)
			State.ARREST:
				_arrest_step(delta)
			State.ROADBLOCK:
				_roadblock_step(delta)
			State.CAR_EXIT:
				_car_exit_step(delta)
			State.CAR_RETURN:
				_car_return_step(delta)
		# Police-shoot chunk: the shared cop pistol. Per frame this is
		# one float countdown; the checks below run only when it hits 0.
		_shot_timer -= delta
		if _shot_timer <= 0.0:
			_pistol_step()
		# Speed for the manager's rig animation (limb swing + run blend).
		_speed = Vector2(velocity.x, velocity.z).length()
		_running = state == State.CHASE and manager.wanted >= 3
		# Terrain-following: y is snapped to the heightmap every frame.
		var gp := global_position
		gp.y = manager.ground_y(gp.x, gp.z)
		global_position = gp

	## Ray from the officer's eye to the player. The driven car is
	## excluded too: the ray to a driving player ends inside the car
	## body, so without this every cop "loses" a player they are staring
	## at through their own windshield — the old code lost the player
	## 10 s after any drive-by. Same fix in police_car.gd.
	func _has_los_to_player() -> bool:
		var p: Node3D = manager.player
		if p == null:
			return false
		var from := global_position + Vector3(0, 1.6, 0)
		var to := p.global_position + Vector3(0, 1.0, 0)
		return manager.has_line_of_sight(from, to, _los_ignore())

	## Bodies the LOS ray and the pistol ray skip: this officer, the
	## player, and the car the player is driving (police-shoot chunk:
	## factored out so the shot ray uses the exact same exclusions).
	func _los_ignore() -> Array[RID]:
		var ignore: Array[RID] = [get_rid()]
		var p: Node3D = manager.player
		if p == null:
			return ignore
		if p is CollisionObject3D:
			ignore.append((p as CollisionObject3D).get_rid())
		if bool(p.get("is_in_car")):
			var cref = p.get("car_ref")
			if cref != null and is_instance_valid(cref) and cref is CollisionObject3D:
				ignore.append((cref as CollisionObject3D).get_rid())
		return ignore

	## Police-shoot chunk: called only when _shot_timer has run out.
	## Fires in CHASE / ROADBLOCK / CAR_EXIT, inside CopPistol.RANGE,
	## with the existing LOS flag clear. Not ready -> re-check in 0.25 s
	## (no work in between). Blocked at the trigger -> wait 0.5 s (the
	## LOS refresh period), so a blocked cop costs at most 2 rays/s.
	func _pistol_step() -> void:
		if state != State.CHASE and state != State.ROADBLOCK and state != State.CAR_EXIT:
			_shot_timer = 0.25
			return
		if _los_blocked or not manager.cops_can_fire():
			_shot_timer = 0.25
			return
		if _flat_dist(global_position, manager.player.global_position) > CopPistol.RANGE:
			_shot_timer = 0.25
			return
		if manager._officer_fire(self) < 0:
			_shot_timer = 0.5
		else:
			_shot_timer = CopPistol.FIRE_INTERVAL

	# -- states ------------------------------------------------------

	func _patrol_step(delta: float) -> void:
		if manager.patrol_points.is_empty():
			state = State.IDLE
			return
		var target: Vector3 = manager.patrol_points[patrol_idx]
		if _seek(target, manager.patrol_speed, delta):
			patrol_idx = (patrol_idx + 1) % manager.patrol_points.size()

	func _chase_step(delta: float) -> void:
		var p: Node3D = manager.player
		if p == null:
			state = State.PATROL
			return
		var target: Vector3 = p.global_position
		var dist: float = _flat_dist(global_position, target)
		# LOS is refreshed in _physics_process (2x/s); use it here.
		if not _los_blocked:
			last_seen_pos = target
		if dist > manager.lose_distance or _los_blocked:
			lose_timer += delta
		else:
			lose_timer = 0.0
		if lose_timer >= manager.lose_timeout:
			state = State.SEARCH
			search_timer = 0.0
			lose_timer = 0.0
			return
		if dist < 2.0:
			state = State.ARREST
			arrest_timer = 0.0
			return
		var speed: float = manager.chase_run_speed if manager.wanted >= 3 else manager.chase_walk_speed
		_seek(target, speed, delta)

	func _roadblock_step(delta: float) -> void:
		# Hold the assigned post; walk back to it if pushed off.
		# Face the player when close, arrest on contact like a chase.
		var p: Node3D = manager.player
		if p == null:
			return
		if _flat_dist(global_position, roadblock_post) > 1.5:
			_seek(roadblock_post, manager.patrol_speed, delta)
			return
		velocity = Vector3.ZERO
		move_and_slide()
		var dist: float = _flat_dist(global_position, p.global_position)
		if dist < 30.0:
			var to := p.global_position - global_position
			to.y = 0.0
			if to.length() > 0.1:
				_face_toward(to.normalized(), delta)
		if dist < 2.0:
			state = State.ARREST
			arrest_timer = 0.0

	func _search_step(delta: float) -> void:
		# Walk to the last known spot — unless it is far away, in which
		# case searching in place is the sane (and testable) behaviour.
		if _flat_dist(global_position, last_seen_pos) > 2.0 and _flat_dist(global_position, last_seen_pos) <= 80.0:
			_seek(last_seen_pos, manager.chase_walk_speed, delta)
			return
		# At the last known spot: stand and look around.
		search_timer += delta
		rotate_y(1.2 * delta)
		if search_timer >= manager.search_duration:
			manager._on_search_done(self)

	func _arrest_step(delta: float) -> void:
		var p: Node3D = manager.player
		if p == null:
			state = State.PATROL
			return
		var dist: float = _flat_dist(global_position, p.global_position)
		if dist > 3.0:
			# Player broke free before the cuffs closed.
			state = State.CHASE
			arrest_timer = 0.0
			return
		# Police-shoot chunk: no cuffs on a dead player (WASTED hold) —
		# death wins, the hospital respawn handles it. Arrest itself is
		# unchanged.
		if manager.player_dead:
			arrest_timer = 0.0
			return
		arrest_timer += delta
		if arrest_timer >= manager.arrest_hold:
			arrest_timer = 0.0
			manager._on_arrest(self)

	# -- police-exit chunk: driver out of his car --------------------

	## Is the car he got out of still there and still police? A jacked
	## car (hijacked) counts as gone.
	func _home_car_ok() -> bool:
		return home_car != null and is_instance_valid(home_car) and not bool(home_car.get("hijacked"))

	## Forget the car and become a normal foot officer: CHASE if
	## wanted > 0, else PATROL. Also unpins the car (driver_out off) so
	## a car that is released later is never held stopped.
	func _release_home_car() -> void:
		if home_car != null and is_instance_valid(home_car):
			home_car.set("driver_out", false)
		home_car = null

	func _lose_home_car() -> void:
		_release_home_car()
		lose_timer = 0.0
		arrest_timer = 0.0
		search_timer = 0.0
		if manager.wanted > 0:
			state = State.CHASE
			if manager.player != null:
				last_seen_pos = manager.player.global_position
		else:
			state = State.PATROL

	## CAR_EXIT: shoot at the player. Stands when within 25 m with clear
	## LOS; otherwise walks toward the player to get a shot. The shots
	## themselves come from _pistol_step (the shared cop pistol, same as
	## every foot officer). Over 60 m or wanted 0 -> CAR_RETURN.
	## No arrest from this state: this officer shoots, he does not cuff.
	func _car_exit_step(delta: float) -> void:
		if not _home_car_ok():
			_lose_home_car()
			return
		var p: Node3D = manager.player
		if p == null or manager.wanted <= 0:
			state = State.CAR_RETURN
			return
		# Fix: the player got into a car — walk back and drive after him.
		if manager.player_driving():
			state = State.CAR_RETURN
			return
		var dist: float = _flat_dist(global_position, p.global_position)
		if dist > manager.EXIT_GIVE_UP_DIST:
			state = State.CAR_RETURN
			return
		if _los_blocked or dist > manager.EXIT_STAND_DIST:
			_seek(p.global_position, manager.chase_walk_speed, delta)
		else:
			velocity = Vector3.ZERO
			move_and_slide()
			var to := p.global_position - global_position
			to.y = 0.0
			if to.length() > 0.1:
				_face_toward(to.normalized(), delta)

	## CAR_RETURN: walk back to the driver door and get in. If the
	## player comes back within 30 m while wanted >= 2, he turns and
	## shoots again. If the car was jacked, he stays on foot.
	func _car_return_step(delta: float) -> void:
		if not _home_car_ok():
			_lose_home_car()
			return
		var p: Node3D = manager.player
		if p != null and manager.wanted >= manager.EXIT_MIN_WANTED \
				and not manager.player_driving() \
				and _flat_dist(global_position, p.global_position) <= manager.EXIT_TRIGGER_DIST:
			state = State.CAR_EXIT
			return
		if _seek(manager.car_door_pos(home_car), manager.chase_walk_speed, delta):
			manager._on_car_officer_back_in(self)

	# -- movement ----------------------------------------------------

	## Walks toward target at speed; returns true when within 2 m (flat).
	func _seek(target: Vector3, speed: float, delta: float) -> bool:
		var to := target - global_position
		to.y = 0.0
		var dist: float = to.length()
		if dist < 2.0:
			velocity = Vector3.ZERO
			move_and_slide()
			return true
		var dir := to / dist
		_face_toward(dir, delta)
		velocity = Vector3(dir.x * speed, 0.0, dir.z * speed)
		move_and_slide()
		return false

	func _face_toward(dir: Vector3, delta: float) -> void:
		var target_yaw := atan2(-dir.x, -dir.z)
		rotation.y = lerp_angle(rotation.y, target_yaw, clampf(8.0 * delta, 0.0, 1.0))

	static func _flat_dist(a: Vector3, b: Vector3) -> float:
		var dx: float = a.x - b.x
		var dz: float = a.z - b.z
		return sqrt(dx * dx + dz * dz)

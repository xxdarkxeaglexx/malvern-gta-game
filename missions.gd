extends Node
## MissionManager (Malvern missions chunk). Data-driven: the 3 missions are
## MissionData resources built in _build_missions(); this node only runs
## the current objective, the timer, the waypoint beam, the Repo target
## car and the payouts. Godot 4.3, gl_compatibility. No navmesh, no new
## real lights (the waypoint beam is unshaded emissive geometry), no
## VehicleBody3D, no SubViewport minimap (the compass marker is the arrow).
##
## Positions are REAL OSM spots, verified against malvern_osm.gpkg
## (clear of building footprints, next to a road):
##   McDowell's pickup (201, -114) — 13 m west of the McDonald's front,
##     on the Gloster Ct service road by Tractor Depot.
##   Sick People Store delivery (2365, 345) — the hospital marker, clear
##     of the building, 10 m from Schneider Rd.
##   Backroad drop-off (-1850, -1950) — deep in the SW woods, 358 m from
##     the nearest building, 13 m off a service road.
##   Repo lot (205, -85) — Tractor Depot's east yard, 12 m off Gloster Ct.
##   Repo garage (-28, -178) — in front of Papa Auto Parts.
##
## Wreck rule (Food Run, stated): a hard hit — a wall-like collision
## (slide normal mostly horizontal) while the car is doing over 10 m/s —
## costs 10 seconds off the clock, 2 s between counted hits. It is a
## penalty, not a fail: the run only fails when the timer hits zero.

signal mission_started(mission_id: String)
signal mission_completed(mission_id: String, payout: int)
signal mission_failed(mission_id: String, reason: String)
signal objective_changed(mission_id: String, objective_index: int)
signal crash_penalty(seconds: float)

const MissionDataScript = preload("res://mission_data.gd")
const CarScript = preload("res://car.gd")

const FOOD_PICKUP := Vector3(201.0, 0.0, -114.0)
const FOOD_DELIVER := Vector3(2365.0, 0.0, 345.0)
const DROP_OFF := Vector3(-1850.0, 0.0, -1950.0)
const REPO_LOT := Vector3(205.0, 0.0, -85.0)
const REPO_GARAGE := Vector3(-28.0, 0.0, -178.0)
const REPO_LOT_YAW := -1.57  # facing east, toward the road
const REACH_RADIUS := 12.0
const FOOD_TIME := 240.0
const REPO_TIME := 300.0
const CONTRABAND_START_WANTED := 2
const CRASH_SPEED := 10.0   # m/s: a hit above this is a wreck
const CRASH_PENALTY_SECS := 10.0
const CRASH_COOLDOWN := 2.0
const BEAM_HEIGHT := 50.0
const BEAM_RADIUS := 1.2
const BANNER_COMPLETE_MS := 4000
const BANNER_CRASH_MS := 2000

var target_car: CharacterBody3D = null  # Repo target (station wagon)

var _gs: Node = null
var _player: Node3D = null
var _car: CharacterBody3D = null  # the player's own sedan
var _police: Node = null
var _sample_height := Callable()
var _cam_stick: Control = null

var _missions: Array = []  # Array[MissionData]
var _active: Resource = null  # MissionData
var _obj_idx := 0
var _time_left := 0.0
var _timer_running := false
var _crash_cooldown := 0.0
var _done: Dictionary = {}  # mission id -> completions
var _completed_count := 0  # total completions this run (probe)
var _crash_count := 0  # crash penalties fired (probe)
var _banner_text := ""
var _banner_until := 0  # msec; 0 = no banner
var _banner_urgency := 0  # 0 normal, 1 red, 2 green

var _beam: Node3D = null
var _beam_col: MeshInstance3D = null
var _beam_ring: MeshInstance3D = null


func setup(gs: Node, player: Node3D, car: CharacterBody3D, police: Node,
		sample_height_fn: Callable, cam_stick: Control) -> void:
	_gs = gs
	_player = player
	_car = car
	_police = police
	_sample_height = sample_height_fn
	_cam_stick = cam_stick
	_build_missions()
	_build_beam()
	if _police != null and _police.has_signal("player_arrested"):
		_police.player_arrested.connect(_on_arrested)


func _ready() -> void:
	# setup() runs before add_child in main.gd, so the beam is built
	# there; if setup never ran, there is nothing to build here.
	pass


# ------------------------------------------------------------------ data

func _build_missions() -> void:
	_missions.clear()
	var food := MissionDataScript.new()
	food.id = "food_run"
	food.title = "Late-Night Food Run"
	food.blurb = "Grab the order at McDowell's and run it to the Sick People Store. A hard crash costs 10 seconds."
	food.payout = 120
	food.time_limit = FOOD_TIME
	food.timer_starts_on_first_objective = true
	food.crash_penalty = true
	food.objectives = [
		{"kind": "reach", "label": "Pick up the order at McDowell's",
			"pos": FOOD_PICKUP, "radius": REACH_RADIUS},
		{"kind": "reach", "label": "Deliver to the Sick People Store",
			"pos": FOOD_DELIVER, "radius": REACH_RADIUS},
	]
	_missions.append(food)

	var contra := MissionDataScript.new()
	contra.id = "contraband"
	contra.title = "Backroad Contraband Drop"
	contra.blurb = "Cops are on you at 2 stars. Lose the heat to 1 star, then reach the drop-off in the woods."
	contra.payout = 200
	contra.time_limit = 0.0
	contra.objectives = [
		{"kind": "wanted_below", "label": "Lose the heat — get wanted to 1 star or less",
			"wanted_max": 1},
		{"kind": "reach", "label": "Reach the backroad drop-off",
			"pos": DROP_OFF, "radius": REACH_RADIUS, "wanted_max": 1},
	]
	_missions.append(contra)

	var repo := MissionDataScript.new()
	repo.id = "repo"
	repo.title = "Repo & Tow Hustle"
	repo.blurb = "A wagon is parked in the Tractor Depot lot. Steal it and return it to Papa Auto Parts."
	repo.payout = 150
	repo.time_limit = REPO_TIME
	repo.objectives = [
		{"kind": "enter_car", "label": "Steal the wagon at Tractor Depot",
			"pos": REPO_LOT, "radius": REACH_RADIUS},
		{"kind": "deliver_car", "label": "Return it to Papa Auto Parts",
			"pos": REPO_GARAGE, "radius": REACH_RADIUS},
	]
	_missions.append(repo)


# ------------------------------------------------------------------ API

## All missions, for the menu list.
func get_missions() -> Array:
	return _missions.duplicate()


## Rows for the menu list: {id, title, blurb, payout, timer, status, active}.
func get_mission_list() -> Array:
	var out: Array = []
	for m in _missions:
		var done_n: int = int(_done.get(m.id, 0))
		var status := "READY"
		if _active != null and _active.id == m.id:
			status = "ACTIVE"
		elif done_n > 0:
			status = "DONE x%d" % done_n
		out.append({
			"id": m.id, "title": m.title, "blurb": m.blurb,
			"payout": m.payout, "timer": m.timer_text(),
			"status": status, "active": _active != null and _active.id == m.id,
		})
	return out


func is_active() -> bool:
	return _active != null


func active_id() -> String:
	return _active.id if _active != null else ""


func active_title() -> String:
	return _active.title if _active != null else ""


## Short label of the active mission, for the compass marker.
func active_short_label() -> String:
	if _active == null:
		return ""
	return _active.short_label()


func time_left() -> float:
	return _time_left


func current_objective_index() -> int:
	return _obj_idx


## World position the compass marker + beam should point at right now.
## Vector3.ZERO when there is no positional objective (lose-the-heat).
func current_objective_pos() -> Vector3:
	if _active == null:
		return Vector3.ZERO
	var obj: Dictionary = _current_objective()
	if obj.has("pos"):
		return obj["pos"] as Vector3
	return Vector3.ZERO


func has_objective_pos() -> bool:
	if _active == null:
		return false
	return _current_objective().has("pos")


## Start a mission (abandons any active one silently first). Returns
## false if the id is unknown.
func start_mission(mission_id: String) -> bool:
	var m: Resource = null
	for cand in _missions:
		if cand.id == mission_id:
			m = cand
			break
	if m == null:
		push_error("missions: unknown mission id '%s'" % mission_id)
		return false
	if _active != null:
		_cleanup_active()
	_active = m
	_obj_idx = 0
	_time_left = float(m.time_limit)
	_timer_running = bool(m.time_limit > 0.0) and not bool(m.timer_starts_on_first_objective)
	_crash_cooldown = 0.0
	_banner_text = ""
	_banner_until = 0
	if mission_id == "contraband" and _gs != null and _gs.has_method("set_wanted"):
		_gs.set_wanted(CONTRABAND_START_WANTED)
	if mission_id == "repo":
		_spawn_target_car()
	_update_beam()
	mission_started.emit(mission_id)
	print("MISSIONS started %s" % mission_id)
	return true


## Silent cancel (quit to menu, starting another mission). No payout,
## no fail screen — the run just ends.
func abort_mission() -> void:
	if _active == null:
		return
	print("MISSIONS aborted %s" % _active.id)
	_cleanup_active()


## Test hook: force the running timer low (the fail path is otherwise a
## 4–5 minute real-time wait). No-op when no timer is running.
func debug_set_time_left(s: float) -> void:
	if _active == null or float(_active.time_limit) <= 0.0:
		return
	_time_left = maxf(0.0, s)
	_timer_running = true


## Debug: the active mission's objective index (-1 = none).
func debug_active_objective() -> int:
	return _obj_idx if _active != null else -1


## Debug: how many missions have completed this run.
func debug_completed_count() -> int:
	return _completed_count


## Debug: seconds left on the active mission's timer (-1 = none).
func debug_time_left() -> float:
	return _time_left if _active != null else -1.0


## Debug: how many crash penalties have fired on the active mission.
func debug_crash_count() -> int:
	return _crash_count


## Test/debug snapshot for the --missions probe.
func debug_state() -> Dictionary:
	return {
		"active": active_id(),
		"obj_idx": _obj_idx,
		"time_left": _time_left,
		"timer_running": _timer_running,
		"money": int(_gs.get("money")) if _gs != null else -1,
		"wanted": int(_gs.get("wanted")) if _gs != null else -1,
		"target_car": str(target_car.global_position) if target_car != null and is_instance_valid(target_car) else "none",
		"beam_visible": _beam != null and _beam.visible,
	}


# ------------------------------------------------------------------ HUD text

## One-line status for the HUD: objective + timer, or a short-lived
## banner (complete / crash) that overrides it.
func status_text() -> String:
	if _banner_until > 0 and Time.get_ticks_msec() < _banner_until:
		return _banner_text
	if _active == null:
		return ""
	var obj: Dictionary = _current_objective()
	var s := "%s — %s" % [_active.short_label(), str(obj.get("label", ""))]
	if _timer_running:
		s += " — %s" % _format_time(_time_left)
	if _is_too_hot():
		s += " — TOO HOT, lose the cops first!"
	return s


## 0 = normal (gold), 1 = urgent (red: timer under 30 s, crash, too hot),
## 2 = complete (green banner).
func status_urgency() -> int:
	if _banner_until > 0 and Time.get_ticks_msec() < _banner_until:
		return _banner_urgency
	if _active == null:
		return 0
	if _timer_running and _time_left <= 30.0:
		return 1
	if _is_too_hot():
		return 1
	return 0


# ------------------------------------------------------------------ run

func _physics_process(delta: float) -> void:
	if _active == null:
		return
	if _timer_running:
		_time_left -= delta
		if _time_left <= 0.0:
			_time_left = 0.0
			_fail("Time ran out")
			return
	if _crash_cooldown > 0.0:
		_crash_cooldown -= delta
	_check_crash()
	_check_objective()


func _check_objective() -> void:
	if _active == null:
		return
	var obj: Dictionary = _current_objective()
	var kind: String = str(obj.get("kind", ""))
	var done := false
	match kind:
		"reach":
			done = _player_in_radius(obj)
			if done and obj.has("wanted_max"):
				done = int(_gs.get("wanted")) <= int(obj["wanted_max"])
		"wanted_below":
			done = int(_gs.get("wanted")) <= int(obj.get("wanted_max", 0))
		"enter_car":
			done = _player_in_target_car()
		"deliver_car":
			done = _player_in_target_car() and _player_in_radius(obj)
	if done:
		_advance_objective()


func _advance_objective() -> void:
	var was_first := _obj_idx == 0
	_obj_idx += 1
	if _active != null and was_first and bool(_active.timer_starts_on_first_objective):
		# Food Run: the clock starts the moment the order is grabbed.
		_timer_running = true
	if _active != null and _obj_idx >= (_active.objectives as Array).size():
		_complete()
		return
	_update_beam()
	objective_changed.emit(_active.id, _obj_idx)


func _complete() -> void:
	var m: Resource = _active
	var payout: int = int(m.payout)
	_done[m.id] = int(_done.get(m.id, 0)) + 1
	_completed_count += 1
	if _gs != null and _gs.has_method("add_money"):
		_gs.add_money(payout)
	_banner_text = "MISSION COMPLETE — +$%d" % payout
	_banner_until = Time.get_ticks_msec() + BANNER_COMPLETE_MS
	_banner_urgency = 2
	_cleanup_active()
	mission_completed.emit(m.id, payout)
	print("MISSIONS completed %s payout=$%d" % [m.id, payout])


func _fail(reason: String) -> void:
	var m: Resource = _active
	_cleanup_active()
	mission_failed.emit(m.id, reason)
	print("MISSIONS failed %s: %s" % [m.id, reason])


## Progression chunk: the signal now carries (driven_car, stars) — the
## handler must accept them (Godot errors instead of dropping extra
## signal args; a 0-arg handler here silently broke the busted screen).
func _on_arrested(_driven_car: Node = null, _stars_at_bust: int = 0) -> void:
	if _active == null:
		return
	_fail("Busted — the cops got you")


## Silent cleanup shared by complete / fail / abort: hide the beam,
## despawn the Repo target car (the player is put on foot first).
func _cleanup_active() -> void:
	_despawn_target_car()
	_active = null
	_obj_idx = 0
	_time_left = 0.0
	_timer_running = false
	_crash_cooldown = 0.0
	_update_beam()


# ------------------------------------------------------------------ crash (Food Run)

func _check_crash() -> void:
	if _active == null or not bool(_active.crash_penalty):
		return
	if _crash_cooldown > 0.0:
		return
	if _player == null or not bool(_player.get("is_in_car")):
		return
	var dc: CharacterBody3D = _player.get("car_ref") as CharacterBody3D
	if dc == null or not is_instance_valid(dc):
		return
	if absf(float(dc.get("speed"))) <= CRASH_SPEED:
		return
	# The floor's slide normal is (0,1,0); a wall, building or car is
	# mostly horizontal. Only those count as a crash.
	for i in dc.get_slide_collision_count():
		var col: KinematicCollision3D = dc.get_slide_collision(i)
		if col == null:
			continue
		if col.get_normal().y < 0.5:
			_crash_cooldown = CRASH_COOLDOWN
			_crash_count += 1
			if _timer_running:
				_time_left = maxf(0.0, _time_left - CRASH_PENALTY_SECS)
			_banner_text = "CRASH! -%ds" % int(CRASH_PENALTY_SECS)
			_banner_until = Time.get_ticks_msec() + BANNER_CRASH_MS
			_banner_urgency = 1
			crash_penalty.emit(CRASH_PENALTY_SECS)
			print("MISSIONS crash: -%ds, time_left=%.1f" % [CRASH_PENALTY_SECS, _time_left])
			return


# ------------------------------------------------------------------ helpers

func _current_objective() -> Dictionary:
	if _active == null:
		return {}
	var objs: Array = _active.objectives as Array
	if _obj_idx < 0 or _obj_idx >= objs.size():
		return {}
	return objs[_obj_idx] as Dictionary


func _player_in_radius(obj: Dictionary) -> bool:
	if _player == null or not obj.has("pos"):
		return false
	var target: Vector3 = obj["pos"] as Vector3
	var p: Vector3 = _player.global_position
	var d := Vector2(p.x - target.x, p.z - target.z).length()
	return d <= float(obj.get("radius", REACH_RADIUS))


## True when the player is sitting in the objective radius but the heat
## gate blocks it (Contraband drop-off while still wanted).
func _is_too_hot() -> bool:
	if _active == null or _gs == null:
		return false
	var obj: Dictionary = _current_objective()
	if not obj.has("wanted_max"):
		return false
	if int(_gs.get("wanted")) <= int(obj["wanted_max"]):
		return false
	if str(obj.get("kind", "")) == "wanted_below":
		return false
	return _player_in_radius(obj)


func _player_in_target_car() -> bool:
	if _player == null or target_car == null or not is_instance_valid(target_car):
		return false
	if not bool(_player.get("is_in_car")):
		return false
	return _player.get("car_ref") == target_car


func _ground_y(x: float, z: float) -> float:
	if _sample_height.is_valid():
		return float(_sample_height.call(x, z))
	return 0.0


func _format_time(s: float) -> String:
	var total := int(ceil(maxf(0.0, s)))
	return "%d:%02d" % [total / 60, total % 60]


# ------------------------------------------------------------------ waypoint beam

func _build_beam() -> void:
	_beam = Node3D.new()
	_beam.name = "WaypointBeam"
	_beam.visible = false
	add_child(_beam)
	var col_mat := StandardMaterial3D.new()
	col_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	col_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	col_mat.albedo_color = Color(1.0, 0.84, 0.0, 0.35)
	var col_mesh := CylinderMesh.new()
	col_mesh.top_radius = BEAM_RADIUS
	col_mesh.bottom_radius = BEAM_RADIUS
	col_mesh.height = BEAM_HEIGHT
	_beam_col = MeshInstance3D.new()
	_beam_col.name = "BeamColumn"
	_beam_col.mesh = col_mesh
	_beam_col.material_override = col_mat
	_beam_col.position = Vector3(0, BEAM_HEIGHT * 0.5, 0)
	_beam.add_child(_beam_col)
	var ring_mat := StandardMaterial3D.new()
	ring_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	ring_mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	ring_mat.albedo_color = Color(1.0, 0.84, 0.0, 0.30)
	var ring_mesh := CylinderMesh.new()
	ring_mesh.top_radius = REACH_RADIUS
	ring_mesh.bottom_radius = REACH_RADIUS
	ring_mesh.height = 0.3
	_beam_ring = MeshInstance3D.new()
	_beam_ring.name = "BeamRing"
	_beam_ring.mesh = ring_mesh
	_beam_ring.material_override = ring_mat
	_beam_ring.position = Vector3(0, 0.2, 0)
	_beam.add_child(_beam_ring)


## Move the beam to the current objective (or hide it: no mission, or a
## position-less objective such as losing the heat).
func _update_beam() -> void:
	if _beam == null:
		return
	if not has_objective_pos():
		_beam.visible = false
		return
	var pos: Vector3 = current_objective_pos()
	var gy := _ground_y(pos.x, pos.z)
	_beam.position = Vector3(pos.x, gy, pos.z)
	_beam.visible = true


# ------------------------------------------------------------------ Repo target car

func _spawn_target_car() -> void:
	_despawn_target_car()
	var tc := CharacterBody3D.new()
	tc.name = "RepoTarget"
	tc.set_script(CarScript)
	# Station wagon, not the player's blue sedan: the target reads as a
	# different car at a glance. car.gd defaults to the sedan; the path
	# is set before add_child so _ready builds the wagon.
	if "car_scene_path" in tc:
		tc.set("car_scene_path", "res://assets/kaykit/car_stationwagon.gltf")
	var gy := _ground_y(REPO_LOT.x, REPO_LOT.z)
	tc.position = Vector3(REPO_LOT.x, gy + 0.5, REPO_LOT.z)
	tc.rotation.y = REPO_LOT_YAW
	add_child(tc)
	tc.add_to_group("cars")
	tc.set_physics_process(false)  # parked until the player enters it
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
	target_car = tc
	print("MISSIONS repo target car at %s" % str(tc.position))


func _despawn_target_car() -> void:
	if target_car == null or not is_instance_valid(target_car):
		target_car = null
		return
	var tc: CharacterBody3D = target_car
	# Put the player on foot first: never free a car the player is in.
	if _player != null and bool(_player.get("is_in_car")) and _player.get("car_ref") == tc:
		tc.set("speed", 0.0)
		tc.velocity = Vector3.ZERO
		tc.set_physics_process(false)
		if not bool(_player.call("exit_car")):
			# exit_car refused (should not happen at speed 0): the
			# player's own respawn force-cleans the in-car state.
			var gy := _ground_y(tc.global_position.x, tc.global_position.z)
			_player.call("respawn",
				Vector3(tc.global_position.x + 3.0, gy + 0.5, tc.global_position.z),
				float(_player.get("rotation").y))
	target_car = null
	tc.queue_free()

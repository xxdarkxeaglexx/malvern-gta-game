extends Node3D
## Streams a small crowd along baked OSM routes. Civilians are visual only,
## so neither the player, traffic, nor existing gameplay rays can hit them.

const Rig = preload("res://character_rig.gd")
const PersonModel = preload("res://person_model.gd")
const ROUTES := "res://assets/pedestrian_routes.json"
const MAX_PEDESTRIANS := 30  # people+traffic chunk: 12 -> 30 (same shared MultiMesh rig)
# Downtown centre (police patrol loop centroid): spawns are weighted
# toward edges near here, so downtown reads denser than the map edges.
const DOWNTOWN := Vector2(-64.0, -206.0)
# Extra query bits; world geometry keeps its existing layer as well.
const GROUND_LAYER := 1 << 8
const BUILDING_LAYER := 1 << 9
const CELL_SIZE := 48.0
const SPAWN_RADIUS := 65.0
const DESPAWN_RADIUS := 105.0
const SIM_STEP := 1.0 / 15.0
const GUNSHOT_RADIUS := 42.0
## People chunk (Dec 12): the nearest NEAR_MODELS people within MODEL_IN m
## are drawn as painted PS2-style bodies (person_model.gd, 1 draw call
## each); everyone else stays on the shared box batch. A body is kept
## until its person walks past MODEL_OUT m, so nobody flickers between
## the two at the edge.
const NEAR_MODELS := 8
const MODEL_IN := 30.0
const MODEL_OUT := 36.0

enum Behavior { WALK, FLEE, COWER, YIELD }

class Civilian:
	var id := 0  # stable spawn id — survives despawn/respawn
	# shuffles of OTHER pedestrians, so the --traffic flee check
	# can match the SAME pedestrian at t=0 and t=2 (nearest-position
	# matching grabbed a different pedestrian standing near the
	# t=0 spot and reported it as a "closer" — measured in run 18:
	# two peds gained steadily to 46.8/30.2 m, then the t=2 match
	# jumped to a different ped at 31.1/20.4 m).
	var rig: Rig = Rig.new()
	var edge := 0
	var prev_edge := -1  # edge we came from (for the gunshot revert)
	var forward := true
	var connecting := false
	var anchor := Vector2.ZERO
	var position := Vector3.ZERO
	var previous := Vector3.ZERO
	var heading := 0.0
	var pace := 1.3
	var speed := 0.0
	var gunshot_timer := 0.0
	var gunshot := Vector2.ZERO
	var avoid_offset := Vector2.ZERO
	var behavior := Behavior.WALK
	var hold := false  # dead-end hold while fleeing (see _next_edge)
	var model: PersonModel = null  # near-camera body (people chunk)

var _player: CharacterBody3D
var _vehicles: Array[CharacterBody3D] = []
var _batch: MultiMeshInstance3D
var _eye_batch: MultiMeshInstance3D
var _crowd: Array[Civilian] = []
var _free_models: Array[PersonModel] = []
var _model_total := 0
var _rng := RandomNumberGenerator.new()
var _starts := PackedVector2Array()
var _ends := PackedVector2Array()
var _junctions := PackedVector2Array()
var _footways := PackedByteArray()
var _links: Dictionary = {}
var _cells: Dictionary = {}
var _footway_ends: Dictionary = {}
var _clock := 0.0
var _spawn_clock := 0.0
var _next_civilian_id := 0  # stable spawn ids (see Civilian.id)
var _wanted := 0
var _ground_query := PhysicsRayQueryParameters3D.new()
var _wall_query := PhysicsRayQueryParameters3D.new()


func setup(player: CharacterBody3D, car: CharacterBody3D, police_cars: Node) -> void:
	_player = player
	_vehicles.append(car)
	for child in police_cars.get_children():
		if child is CharacterBody3D:
			_vehicles.append(child)


## People+traffic chunk: a traffic car must join the avoidance list
## too, so pedestrians yield to traffic the same way they yield to
## the player car and police cars. Called by main.gd after the
## traffic manager is built (traffic does not exist at setup time).
func add_vehicle(v: CharacterBody3D) -> void:
	if v != null and is_instance_valid(v) and v not in _vehicles:
		_vehicles.append(v)


func _ready() -> void:
	_ground_query.collision_mask = GROUND_LAYER
	_wall_query.collision_mask = BUILDING_LAYER
	_wall_query.hit_back_faces = true
	_wall_query.hit_from_inside = true
	_rng.randomize()
	_batch = Rig.make_batch(MAX_PEDESTRIANS * Rig.BODY_PARTS)
	_batch.name = "CrowdMeshes"
	add_child(_batch)
	_eye_batch = Rig.make_eye_batch(MAX_PEDESTRIANS * 2)
	_eye_batch.name = "CrowdEyes"
	add_child(_eye_batch)
	var data: Variant = JSON.parse_string(FileAccess.get_file_as_string(ROUTES))
	if not data is Dictionary or not data.get("edges") is Array:
		push_error("Pedestrian routes failed to load: " + ROUTES)
		set_physics_process(false)
		return
	for row in data["edges"]:
		var edge := _starts.size()
		var a := Vector2(row[0], row[1])
		var b := Vector2(row[2], row[3])
		_starts.append(a)
		_ends.append(b)
		_junctions.append(Vector2(row[4], row[5]))
		_footways.append(int(row[6]))
		if _footways[edge]:
			_index(_footway_ends, _cell(a), edge)
			if _cell(a) != _cell(b):
				_index(_footway_ends, _cell(b), edge)
		_index(_links, int(row[4]), edge)
		_index(_links, int(row[5]), edge)
		var first := _cell(a.min(b))
		var last := _cell(a.max(b))
		for x in range(first.x, last.x + 1):
			for z in range(first.y, last.y + 1):
				_index(_cells, Vector2i(x, z), edge)


func _index(table: Dictionary, key: Variant, edge: int) -> void:
	if not table.has(key):
		table[key] = []
	table[key].append(edge)


func set_wanted(stars: int) -> void:
	_wanted = stars


func hear_gunshot(origin: Vector3) -> void:
	var source := _xz(origin)
	for person in _crowd:
		var away := person.anchor - source
		if away.length_squared() <= GUNSHOT_RADIUS * GUNSHOT_RADIUS:
			person.gunshot = source
			person.gunshot_timer = 1.8 if _wanted >= 3 else 3.5
			if person.connecting:
				# Mid-step onto the next sidewalk: abandon the
				# step and turn back along the edge we came from.
				# Without this, a connecting pedestrian kept
				# walking toward its connection target — up to
				# 9 m toward the gunshot — before fleeing.
				if person.prev_edge >= 0:
					person.edge = person.prev_edge
					person.connecting = false
					var along := _ends[person.edge] - _starts[person.edge]
					person.forward = along.dot(away) >= 0.0
			else:
				# Mid-edge: turn around on the same sidewalk so
				# the pedestrian runs away from the gunshot
				# instead of walking on toward it until the
				# next junction.
				var along2 := _ends[person.edge] - _starts[person.edge]
				person.forward = along2.dot(away) >= 0.0


func crowd_count() -> int:
	return _crowd.size()


## Probe-only: full crowd state (position + edge + connecting +
## behavior + gunshot timer), aligned with debug_positions() order.
## Lets the --traffic flee check say WHY a pedestrian moved toward
## a shot instead of just that it did.
func debug_crowd_state() -> Array:
	var out: Array = []
	for person in _crowd:
		out.append({
			"id": person.id,
			"pos": person.position,
			"anchor": person.anchor,
			"edge": person.edge,
			"forward": person.forward,
			"connecting": person.connecting,
			"behavior": person.behavior,
			"gunshot_timer": person.gunshot_timer,
		})
	return out


func debug_place_pedestrian(idx: int, pos: Vector3, heading: float) -> bool:
	## Probe-only: park one pedestrian at an exact spot (e.g. under a
	## streetlight) and hold it there (pace 0) so a render can catch it in
	## the light pool. Returns false when the crowd is empty.
	if idx < 0 or idx >= _crowd.size():
		return false
	var person := _crowd[idx]
	person.pace = 0.0
	person.anchor = Vector2(pos.x, pos.z)
	person.position = pos
	person.previous = pos
	person.heading = heading
	person.avoid_offset = Vector2.ZERO
	return true


func debug_state(idx: int) -> String:
	## Probe-only: where is pedestrian idx right now (pos/anchor/pace/speed)?
	if idx < 0 or idx >= _crowd.size():
		return "empty"
	var person := _crowd[idx]
	return "pos=%s anchor=%s pace=%.2f speed=%.2f" % [
		str(person.position), str(person.anchor), person.pace, person.speed]


func debug_positions() -> Array[Vector3]:
	## Probe-only: every pedestrian's current world position, so the
	## --traffic probe can check none of them is inside a building.
	var out: Array[Vector3] = []
	for person in _crowd:
		out.append(person.position)
	return out


func _physics_process(delta: float) -> void:
	if not is_instance_valid(_player):
		return
	_clock += delta
	if _clock + 0.00001 >= SIM_STEP:
		_clock = maxf(0.0, _clock - SIM_STEP)
		var focus := _xz(_player.global_position)
		var space := get_world_3d().direct_space_state
		_spawn_clock -= SIM_STEP
		if _spawn_clock <= 0.0:
			_refresh(focus, space)
			_spawn_clock = 0.24
		for person in _crowd:
			_step(person, focus, space)
	var fraction := clampf(_clock / SIM_STEP, 0.0, 1.0)
	var mesh := _batch.multimesh
	for i in _crowd.size():
		var person := _crowd[i]
		person.rig.animate(delta, person.speed, person.behavior == Behavior.FLEE,
			person.behavior == Behavior.COWER, 0.0)
		var pose := Transform3D(Basis(Vector3.UP, person.heading), person.previous.lerp(person.position, fraction))
		if person.model != null:
			person.rig.pose_model(person.model, pose)
			Rig.hide_range(mesh, i * Rig.BODY_PARTS, Rig.BODY_PARTS)
			Rig.hide_range(_eye_batch.multimesh, i * 2, 2)
			continue
		person.rig.draw_pose(mesh, i * Rig.BODY_PARTS, pose, false)
		person.rig.draw_eyes(_eye_batch.multimesh, i * 2, pose)


func _refresh(focus: Vector2, space: PhysicsDirectSpaceState3D) -> void:
	var changed := false
	for i in range(_crowd.size() - 1, -1, -1):
		if _xz(_crowd[i].position).distance_squared_to(focus) > DESPAWN_RADIUS * DESPAWN_RADIUS:
			_release_model(_crowd[i])
			_crowd.remove_at(i)
			changed = true
	if _crowd.size() < MAX_PEDESTRIANS:
		var first := _cell(focus - Vector2.ONE * SPAWN_RADIUS)
		var last := _cell(focus + Vector2.ONE * SPAWN_RADIUS)
		var nearby: Array[int] = []
		for x in range(first.x, last.x + 1):
			for z in range(first.y, last.y + 1):
				nearby.append_array(_cells.get(Vector2i(x, z), []))
		var radius_sq := SPAWN_RADIUS * SPAWN_RADIUS
		for attempt in 48:
			if nearby.is_empty() or _crowd.size() == MAX_PEDESTRIANS:
				break
			var edge := nearby[_rng.randi_range(0, nearby.size() - 1)]
			if _footways[edge] == 0 and attempt < 20 and _rng.randf() < 0.55:
				continue
			# Downtown weighting (people+traffic chunk): an edge far
			# from downtown is kept only sometimes, so the crowd
			# reads denser downtown and thinner at the map edges.
			var mid := _starts[edge].lerp(_ends[edge], 0.5)
			var keep := clampf(1.15 - mid.distance_to(DOWNTOWN) / 260.0, 0.30, 1.0)
			if _rng.randf() > keep:
				continue
			var point := _starts[edge].lerp(_ends[edge], _rng.randf_range(0.12, 0.88))
			var offset := point - focus
			# Keep a clear area around the player and existing traffic.
			if offset.length_squared() < 9.0 * 9.0 or offset.length_squared() > radius_sq:
				continue
			if not _spawn_clear(point):
				continue
			var person := Civilian.new()
			person.id = _next_civilian_id
			_next_civilian_id += 1
			person.rig.style_civilian(_rng)
			person.edge = edge
			person.anchor = point
			person.forward = _rng.randf() < 0.5
			person.heading = _yaw(_destination(person) - point)
			person.pace = _rng.randf_range(1.10, 1.65)
			person.position = _ground(point, _player.global_position.y, _footways[edge] == 1, space)
			person.previous = person.position
			_crowd.append(person)
			changed = true
	if changed:
		for i in _crowd.size():
			_crowd[i].rig.tint(_batch.multimesh, i * Rig.BODY_PARTS)
		_batch.multimesh.visible_instance_count = _crowd.size() * Rig.BODY_PARTS
		_eye_batch.multimesh.visible_instance_count = _crowd.size() * 2
	_batch.custom_aabb = AABB(Vector3(focus.x - 115, -10, focus.y - 115), Vector3(230, 100, 230))
	_eye_batch.custom_aabb = _batch.custom_aabb
	_assign_models(focus)


## People chunk: hand the painted bodies to the nearest people. Runs on
## the 0.24 s refresh, not every frame.
func _assign_models(focus: Vector2) -> void:
	var out_sq := MODEL_OUT * MODEL_OUT
	var in_sq := MODEL_IN * MODEL_IN
	var waiting: Array[Civilian] = []
	for person in _crowd:
		var d := _xz(person.position).distance_squared_to(focus)
		if person.model != null:
			if d > out_sq:
				_release_model(person)
		elif d <= in_sq:
			waiting.append(person)
	if waiting.is_empty():
		return
	waiting.sort_custom(func(a: Civilian, b: Civilian) -> bool:
		return _xz(a.position).distance_squared_to(focus) < _xz(b.position).distance_squared_to(focus))
	for person in waiting:
		var model := _take_model()
		if model == null:
			break
		model.set_outfit(person.rig.outfit)
		model.visible = true
		person.model = model


func _take_model() -> PersonModel:
	if not _free_models.is_empty():
		return _free_models.pop_back()
	if _model_total >= NEAR_MODELS:
		return null
	_model_total += 1
	var model := PersonModel.new()
	model.name = "Person%d" % _model_total
	add_child(model)
	return model


func _release_model(person: Civilian) -> void:
	if person.model == null:
		return
	person.model.visible = false
	_free_models.append(person.model)
	person.model = null


## Probe-only: how many people are drawn as painted bodies right now.
func debug_model_count() -> int:
	var n := 0
	for person in _crowd:
		if person.model != null:
			n += 1
	return n


func _spawn_clear(point: Vector2) -> bool:
	for person in _crowd:
		if point.distance_squared_to(person.anchor) < 5.5 * 5.5:
			return false
	for car in _vehicles:
		if point.distance_squared_to(_xz(car.global_position)) < 5.0 * 5.0:
			return false
	return true


func _step(person: Civilian, focus: Vector2, space: PhysicsDirectSpaceState3D) -> void:
	person.previous = person.position
	person.gunshot_timer = maxf(0.0, person.gunshot_timer - SIM_STEP)
	if person.gunshot_timer <= 0.0:
		person.hold = false
	var avoid := _avoidance(person, focus)
	person.behavior = Behavior.WALK
	var pace := person.pace
	if avoid != Vector2.ZERO:
		person.behavior = Behavior.YIELD
		pace = 0.0
	elif person.gunshot_timer > 0.0:
		person.behavior = Behavior.FLEE
		pace = 4.4
	elif _wanted >= 3:
		person.behavior = Behavior.COWER
		pace = 0.0
	if person.hold and person.gunshot_timer > 0.0:
		# Cornered at a dead end while fleeing: stay put instead
		# of walking back toward the gunshot.
		pace = 0.0

	if pace > 0.0:
		var destination := _destination(person)
		person.anchor = person.anchor.move_toward(destination, pace * SIM_STEP)
		if person.anchor == destination:
			if person.connecting:
				person.connecting = false
			else:
				_next_edge(person, space)

	var offset_target := avoid * 2.05
	var next_offset := person.avoid_offset.move_toward(offset_target, 3.8 * SIM_STEP)
	var next := person.anchor + next_offset
	var old := _xz(person.position)
	if next_offset != Vector2.ZERO or person.avoid_offset != Vector2.ZERO:
		if _wall_between(old, next, person.position.y, space):
			# A building can block one shoulder; try the other before waiting.
			next_offset = person.avoid_offset.move_toward(-offset_target, 3.8 * SIM_STEP)
			next = person.anchor + next_offset
			if _wall_between(old, next, person.position.y, space):
				next = old
				next_offset = old - person.anchor
	person.avoid_offset = next_offset

	var motion := next - old
	if motion.length_squared() > 0.000001:
		person.heading = lerp_angle(person.heading, _yaw(motion), minf(10.0 * SIM_STEP, 1.0))
		person.position = _ground(next, person.position.y, _footways[person.edge] == 1, space)
	person.speed = motion.length() / SIM_STEP


func _avoidance(person: Civilian, focus: Vector2) -> Vector2:
	var away := person.anchor - focus
	var player_near := away.length_squared() < 1.8 * 1.8
	var direction := Vector2.ZERO
	var closest := INF
	for car in _vehicles:
		var location := _xz(car.global_position)
		var velocity := _xz(car.get_real_velocity()) if car.is_physics_processing() else Vector2.ZERO
		var predicted := location + (velocity * 0.55).limit_length(12.0)
		var point := location
		if location.distance_squared_to(predicted) > 0.0001:
			point = Geometry2D.get_closest_point_to_segment(person.anchor, location, predicted)
		var distance := point.distance_squared_to(person.anchor)
		if distance >= 3.5 * 3.5 or distance >= closest:
			continue
		var right := _xz(car.global_basis.x).normalized()
		direction = right if (person.anchor - point).dot(right) >= 0.0 else -right
		closest = distance
	if direction == Vector2.ZERO and player_near:
		direction = away.normalized()
		if direction == Vector2.ZERO:
			direction = (_ends[person.edge] - _starts[person.edge]).normalized().orthogonal()
	return direction


func _next_edge(person: Civilian, space: PhysicsDirectSpaceState3D) -> void:
	var pair := _junctions[person.edge]
	var junction := int(pair.y if person.forward else pair.x)
	var incoming := (_ends[person.edge] - _starts[person.edge]).normalized()
	if not person.forward:
		incoming = -incoming
	var best := -INF
	var new_edge := person.edge
	var new_forward := not person.forward
	var new_start := person.anchor
	var candidates: Array = _links[junction]
	if not _footways[person.edge]:
		candidates = candidates.duplicate()
		# Separately mapped sidewalks may end beside a road without sharing
		# an OSM vertex. Join nearby endpoints when the way is clear.
		var min_cell := _cell(person.anchor - Vector2.ONE * 2.8)
		var max_cell := _cell(person.anchor + Vector2.ONE * 2.8)
		for x in range(min_cell.x, max_cell.x + 1):
			for z in range(min_cell.y, max_cell.y + 1):
				for edge: int in _footway_ends.get(Vector2i(x, z), []):
					if edge not in candidates:
						candidates.append(edge)
	for edge: int in candidates:
		if edge == person.edge:
			continue
		var shared := junction == int(_junctions[edge].x) or junction == int(_junctions[edge].y)
		var forward := int(_junctions[edge].x) == junction
		if not shared:
			forward = _starts[edge].distance_squared_to(person.anchor) <= _ends[edge].distance_squared_to(person.anchor)
		var start := _starts[edge] if forward else _ends[edge]
		var end := _ends[edge] if forward else _starts[edge]
		var gap := start.distance_to(person.anchor)
		if gap > (9.0 if shared else 2.8):
			continue
		var dir := (end - start).normalized()
		# When fleeing, direction away from the gunshot must
		# dominate the gap penalty: a 9 m gap (-6.1 at 0.68/m)
		# used to outweigh the flee bonus (+5.2), so a fleeing
		# pedestrian took a nearby edge back toward the shot
		# over a slightly farther edge away from it (measured:
		# 3-4 of 16 peds closed 3-7 m on the shot in 2 s).
		var gap_w := 0.68
		var flee_w := 0.0
		if person.behavior == Behavior.FLEE:
			gap_w = 0.25
			flee_w = 8.0
		var score := incoming.dot(dir) * 2.2 - gap * gap_w + _rng.randf_range(0.0, 1.2)
		if flee_w > 0.0:
			score += dir.dot((person.anchor - person.gunshot).normalized()) * flee_w
		elif _footways[edge]:
			score += 2.4
		if score > best and not _wall_between(person.anchor, start, person.position.y, space):
			best = score
			new_edge = edge
			new_forward = forward
			new_start = start
	if best == -INF and person.behavior == Behavior.FLEE:
		# Dead end while fleeing (no onward edge at this junction):
		# hold here and cower instead of U-turning back toward the
		# gunshot. Measured: a pedestrian on a short isolated edge
		# ping-ponged between two dead-end U-turns and ended 3.3 m
		# closer to the shot. _step keeps calling _next_edge while
		# held; when the timer expires the ped resumes normally.
		person.hold = true
		return
	if person.behavior == Behavior.FLEE and best > -INF:
		# Every reachable onward edge heads back toward the shot
		# (the away edges are wall-blocked or too far to join):
		# hold and cower instead of running toward the gunfire.
		var away_dir := (person.anchor - person.gunshot).normalized()
		# The step onto the new edge is itself a walk (old edge end
		# -> new edge start, up to 9 m); if THAT walk heads toward
		# the shot, hold too — the ped would close on the gunshot
		# just getting onto an edge that then heads away.
		var conn := new_start - person.anchor
		if conn.length() > 2.0 and conn.normalized().dot(away_dir) < -0.3:
			person.hold = true
			return
		var c_start := _starts[new_edge] if new_forward else _ends[new_edge]
		var c_end := _ends[new_edge] if new_forward else _starts[new_edge]
		var c_dir := (c_end - c_start).normalized()
		if c_dir.dot(away_dir) < 0.0:
			person.hold = true
			return
	person.hold = false
	person.prev_edge = person.edge
	person.edge = new_edge
	person.forward = new_forward
	person.connecting = new_start != person.anchor


func _destination(person: Civilian) -> Vector2:
	return _ends[person.edge] if person.forward != person.connecting else _starts[person.edge]


func _ground(point: Vector2, around_y: float, footway: bool, space: PhysicsDirectSpaceState3D) -> Vector3:
	_ground_query.from = Vector3(point.x, 80.0, point.y)
	_ground_query.to = Vector3(point.x, -10.0, point.y)
	var hit := space.intersect_ray(_ground_query)
	if hit.is_empty():
		return Vector3(point.x, around_y, point.y)
	return hit.position + Vector3.UP * (0.16 if footway else 0.045)


func _wall_between(a: Vector2, b: Vector2, ground_y: float, space: PhysicsDirectSpaceState3D) -> bool:
	if a.distance_squared_to(b) < 0.0001:
		return false
	_wall_query.from = Vector3(a.x, ground_y + 0.9, a.y)
	_wall_query.to = Vector3(b.x, ground_y + 0.9, b.y)
	return not space.intersect_ray(_wall_query).is_empty()


static func _cell(point: Vector2) -> Vector2i:
	return Vector2i(floori(point.x / CELL_SIZE), floori(point.y / CELL_SIZE))


static func _xz(point: Vector3) -> Vector2:
	return Vector2(point.x, point.z)


static func _yaw(direction: Vector2) -> float:
	return atan2(-direction.x, -direction.y)

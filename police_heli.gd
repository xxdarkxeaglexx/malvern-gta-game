extends Node3D
## PoliceHeli — police helicopter at 4-5 wanted stars (helicopter chunk).
## Godot 4.3, gl_compatibility. EYES ONLY: it never shoots, never drops
## anything, never lands. It flies in, hovers 25-30 m above the player,
## follows on foot and in a car, and its spotlight keeps the player
## SEEN (main.gd asks sees_player() in the wanted decay + cooldown).
##
## Cost: 2 draw calls while it is up, 0 when it is not.
##   1. Body: one merged opaque mesh (cabin, glass, tail boom, fin,
##      skids, rotor mast) — vertex colours, one material.
##   2. FX: one ImmediateMesh rebuilt each frame in world space — the
##      fake spotlight cone, the bright ground circle, and the spinning
##      main + tail rotor blur. Unshaded, translucent, vertex colours.
## No lights (the "spotlight" is a mesh), no textures, no shadows.
##
## Rules (from the chunk spec):
## - One helicopter maximum, ever: a second never spawns while one is up.
## - Spawns when wanted CROSSES into 4+ (3 -> 4, or 3 -> 5 in one crime).
## - Stays >= 20 m above the terrain under it (buildings top out 11.7 m).
## - Wanted below 4, or the player WASTED: it flies away and frees itself.
## - Wanted 0: freed at once (no helicopter may exist at 0 stars).

enum State { NONE, APPROACH, FOLLOW, LEAVE }

const SPAWN_DIST := 80.0        # m from the player, horizontal
const SPAWN_HEIGHT := 30.0      # m above the terrain at spawn
const HOVER_HEIGHT := 28.0      # m above the player's ground (25-30 band)
const MIN_CLEARANCE := 20.0     # m above the terrain under it, hard floor
const FLY_SPEED := 42.0         # m/s top speed: faster than any car (28 m/s, 38 with upgrades)
const ACCEL := 20.0             # m/s^2
const DRIFT_RADIUS := 9.0       # m, slow circle around the player
const DRIFT_RATE := 0.22        # rad/s
const SPOT_RADIUS := 3.5        # m, ground circle radius
const SPOT_SPEED := 42.0        # m/s the circle can slide: keeps up with a car
const SPOT_ON_RANGE := 45.0     # m, spotlight switches on inside this
const LEAVE_DIST := 170.0       # m flown away before it frees itself
const LEAVE_TIME := 12.0        # s, or after this long, whichever first

var state: int = State.NONE
var spawn_count := 0            # probe: helicopters spawned this session
var min_clearance_seen := 999.0 # probe: lowest height over terrain while up

var _main: Node = null
var _heli: Node3D = null        # the live helicopter (null when none)
var _fx: MeshInstance3D = null
var _imm: ImmediateMesh = null
var _vel := Vector3.ZERO
var _spot := Vector3.ZERO       # ground point the circle is centred on
var _spot_on := false
var _drift := 0.0
var _rotor := 0.0
var _leave_from := Vector3.ZERO
var _leave_dir := Vector3.FORWARD
var _leave_time := 0.0
var _last_wanted := 0
var _player_pos := Vector3.ZERO


## main.gd hands itself over so the helicopter can sample the terrain.
func setup(main_node: Node) -> void:
	_main = main_node


## Called by main.gd every physics frame.
func step(delta: float, wanted: int, player_pos: Vector3, player_wasted: bool) -> void:
	_player_pos = player_pos
	# Wanted 0: no helicopter may exist.
	if wanted <= 0:
		if _heli != null:
			_free_heli()
		_last_wanted = wanted
		return
	var crossed: bool = wanted >= 4 and _last_wanted < 4
	_last_wanted = wanted
	if _heli == null:
		if crossed and not player_wasted:
			_spawn()
		else:
			return
	# Back to work if the heat comes back while it is leaving.
	if state == State.LEAVE and wanted >= 4 and not player_wasted:
		state = State.FOLLOW
	if state != State.LEAVE and (wanted < 4 or player_wasted):
		_begin_leave()
	_fly(delta)
	if _heli == null:
		return  # it just finished leaving and freed itself
	_update_spot(delta)
	_rotor = wrapf(_rotor + delta * 32.0, 0.0, TAU)
	_draw_fx()


## True while the ground circle covers the player (main.gd: SEEN).
func sees_player() -> bool:
	if _heli == null or not _spot_on or state == State.LEAVE:
		return false
	var dx: float = _player_pos.x - _spot.x
	var dz: float = _player_pos.z - _spot.z
	return dx * dx + dz * dz <= SPOT_RADIUS * SPOT_RADIUS


## HUD: show the HELICOPTER warning while it is hunting (not leaving).
func is_hunting() -> bool:
	return _heli != null and state != State.LEAVE


func is_up() -> bool:
	return _heli != null


func debug_position() -> Vector3:
	return _heli.global_position if _heli != null else Vector3.INF


func debug_spot() -> Vector3:
	return _spot


func debug_state_name() -> String:
	return ["NONE", "APPROACH", "FOLLOW", "LEAVE"][state]


## Probe: how many helicopter nodes exist right now (must be 0 or 1).
func debug_instances() -> int:
	var n := 0
	for ch in get_children():
		if ch.name.begins_with("PoliceHelicopter") and not ch.is_queued_for_deletion():
			n += 1
	return n


# ------------------------------------------------------------------ flight

func _ground(x: float, z: float) -> float:
	if _main != null and _main.has_method("sample_height"):
		return float(_main.sample_height(x, z))
	return 0.0


func _spawn() -> void:
	spawn_count += 1
	# Spawn angle varies per spawn but is deterministic (probe repeatable).
	var a: float = 0.7 + float(spawn_count) * 2.1
	var p := Vector3(_player_pos.x + cos(a) * SPAWN_DIST, 0.0, _player_pos.z + sin(a) * SPAWN_DIST)
	p.y = _ground(p.x, p.z) + SPAWN_HEIGHT
	_heli = _build_heli()
	_heli.name = "PoliceHelicopter"
	add_child(_heli)
	_heli.global_position = p
	_imm = ImmediateMesh.new()
	_fx = MeshInstance3D.new()
	_fx.name = "PoliceHelicopterFX"
	_fx.mesh = _imm
	_fx.material_override = _fx_material()
	_fx.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_heli.add_child(_fx)
	_fx.top_level = true  # FX verts are written in world space
	_fx.global_transform = Transform3D.IDENTITY
	_vel = Vector3.ZERO
	_spot = Vector3(_player_pos.x, _ground(_player_pos.x, _player_pos.z), _player_pos.z)
	_spot_on = false
	_drift = a + PI
	state = State.APPROACH
	min_clearance_seen = minf(min_clearance_seen, p.y - _ground(p.x, p.z))
	print("HELI spawned #%d at %s (player %s)" % [spawn_count, str(p), str(_player_pos)])


func _begin_leave() -> void:
	state = State.LEAVE
	_spot_on = false
	_leave_from = _heli.global_position
	var away := _heli.global_position - _player_pos
	away.y = 0.0
	if away.length() < 1.0:
		away = Vector3(1, 0, 0)
	_leave_dir = away.normalized()
	_leave_time = 0.0
	print("HELI leaving from %s" % [str(_leave_from)])


func _free_heli() -> void:
	if _heli != null:
		_heli.queue_free()
	_heli = null
	_fx = null
	_imm = null
	_spot_on = false
	state = State.NONE
	print("HELI freed")


func _fly(delta: float) -> void:
	var pos: Vector3 = _heli.global_position
	var target: Vector3
	if state == State.LEAVE:
		_leave_time += delta
		target = pos + _leave_dir * 60.0
		target.y = pos.y + 8.0
		var flat: float = Vector2(pos.x - _leave_from.x, pos.z - _leave_from.z).length()
		if flat >= LEAVE_DIST or _leave_time >= LEAVE_TIME:
			_free_heli()
			return
	else:
		_drift = wrapf(_drift + DRIFT_RATE * delta, 0.0, TAU)
		target = _player_pos + Vector3(cos(_drift), 0.0, sin(_drift)) * DRIFT_RADIUS
		var g: float = maxf(_ground(target.x, target.z), _ground(_player_pos.x, _player_pos.z))
		target.y = g + HOVER_HEIGHT
		if state == State.APPROACH:
			var hd: float = Vector2(pos.x - target.x, pos.z - target.z).length()
			if hd < 15.0:
				state = State.FOLLOW
	# Steer: accelerate toward the target, slow down near it.
	var to := target - pos
	var dist: float = to.length()
	var want := Vector3.ZERO
	if dist > 0.05:
		want = to / dist * minf(FLY_SPEED, dist * 1.2)
	_vel = _vel.move_toward(want, ACCEL * delta)
	pos += _vel * delta
	# Hard floor: never closer than MIN_CLEARANCE to the terrain under it.
	var floor_y: float = _ground(pos.x, pos.z) + MIN_CLEARANCE
	if pos.y < floor_y:
		pos.y = floor_y
		_vel.y = maxf(_vel.y, 0.0)
	_heli.global_position = pos
	min_clearance_seen = minf(min_clearance_seen, pos.y - _ground(pos.x, pos.z))
	# Face the way it flies (or the player when hovering), nose down a bit.
	var flat_v := Vector2(_vel.x, _vel.z)
	var yaw: float = _heli.rotation.y
	if flat_v.length() > 2.0:
		yaw = lerp_angle(yaw, atan2(-_vel.x, -_vel.z), clampf(2.0 * delta, 0.0, 1.0))
	else:
		var tp := _player_pos - pos
		yaw = lerp_angle(yaw, atan2(-tp.x, -tp.z), clampf(1.5 * delta, 0.0, 1.0))
	_heli.rotation = Vector3(-clampf(flat_v.length() / FLY_SPEED, 0.0, 1.0) * 0.18, yaw, 0.0)


func _update_spot(delta: float) -> void:
	if state == State.LEAVE:
		_spot_on = false
		return
	var hpos: Vector3 = _heli.global_position
	var hd: float = Vector2(hpos.x - _player_pos.x, hpos.z - _player_pos.z).length()
	_spot_on = hd <= SPOT_ON_RANGE
	var goal := Vector3(_player_pos.x, 0.0, _player_pos.z)
	var cur := Vector3(_spot.x, 0.0, _spot.z)
	cur = cur.move_toward(goal, SPOT_SPEED * delta)
	_spot = Vector3(cur.x, _ground(cur.x, cur.z), cur.z)


# ------------------------------------------------------------------ meshes

## The opaque body: every part is a box in ONE mesh, ONE material.
func _build_heli() -> Node3D:
	var root := Node3D.new()
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var navy := Color(0.07, 0.10, 0.24)
	var white := Color(0.88, 0.89, 0.92)
	var glass := Color(0.10, 0.16, 0.22)
	var black := Color(0.06, 0.06, 0.07)
	var gold := Color(0.85, 0.68, 0.15)
	# Cabin (nose toward -Z), white belly band, glass canopy at the front.
	_box(st, Vector3(0.0, 0.15, 0.0), Vector3(1.7, 1.5, 3.2), navy)
	_box(st, Vector3(0.0, -0.52, 0.0), Vector3(1.72, 0.18, 3.0), white)
	_box(st, Vector3(0.0, 0.35, -1.55), Vector3(1.5, 1.0, 0.5), glass)
	_box(st, Vector3(0.0, 0.0, 1.0), Vector3(1.4, 0.4, 0.8), white)
	_box(st, Vector3(0.88, 0.25, 0.3), Vector3(0.05, 0.35, 0.8), gold)  # door badge R
	_box(st, Vector3(-0.88, 0.25, 0.3), Vector3(0.05, 0.35, 0.8), gold)  # door badge L
	# Tail boom, fin, tail stabiliser.
	_box(st, Vector3(0.0, 0.35, 3.3), Vector3(0.35, 0.35, 3.6), navy)
	_box(st, Vector3(0.0, 0.85, 4.95), Vector3(0.12, 1.1, 0.6), white)
	_box(st, Vector3(0.0, 0.35, 4.7), Vector3(1.3, 0.08, 0.4), navy)
	# Rotor mast + hub (the blades are drawn spinning in the FX mesh).
	_box(st, Vector3(0.0, 1.05, 0.0), Vector3(0.3, 0.35, 0.3), black)
	# Skids + struts.
	for sx in [-0.8, 0.8]:
		_box(st, Vector3(sx, -1.15, 0.0), Vector3(0.12, 0.1, 3.0), black)
		for sz in [-0.8, 0.8]:
			_box(st, Vector3(sx * 0.9, -0.85, sz), Vector3(0.08, 0.55, 0.08), black)
	st.generate_normals()
	var mi := MeshInstance3D.new()
	mi.name = "Body"
	mi.mesh = st.commit()
	var mat := StandardMaterial3D.new()
	mat.vertex_color_use_as_albedo = true
	mat.roughness = 0.9
	mi.material_override = mat
	mi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	root.add_child(mi)
	return root


static func _box(st: SurfaceTool, c: Vector3, s: Vector3, col: Color) -> void:
	var h := s * 0.5
	var p := [
		c + Vector3(-h.x, -h.y, -h.z), c + Vector3(h.x, -h.y, -h.z),
		c + Vector3(h.x, h.y, -h.z), c + Vector3(-h.x, h.y, -h.z),
		c + Vector3(-h.x, -h.y, h.z), c + Vector3(h.x, -h.y, h.z),
		c + Vector3(h.x, h.y, h.z), c + Vector3(-h.x, h.y, h.z)]
	# Each face as two triangles, counter-clockwise seen from outside.
	var faces := [[0, 3, 2, 1], [4, 5, 6, 7], [0, 4, 7, 3], [1, 2, 6, 5], [3, 7, 6, 2], [0, 1, 5, 4]]
	st.set_color(col)
	for f in faces:
		st.add_vertex(p[f[0]])
		st.add_vertex(p[f[1]])
		st.add_vertex(p[f[2]])
		st.add_vertex(p[f[0]])
		st.add_vertex(p[f[2]])
		st.add_vertex(p[f[3]])


func _fx_material() -> StandardMaterial3D:
	var m := StandardMaterial3D.new()
	m.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	m.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	m.vertex_color_use_as_albedo = true
	m.cull_mode = BaseMaterial3D.CULL_DISABLED
	m.no_depth_test = false
	return m


## Rebuilds the FX mesh in world space: rotor blur + blades, tail rotor,
## and (when on) the spotlight cone + ground circle. One surface = 1 draw.
func _draw_fx() -> void:
	if _imm == null or _heli == null:
		return
	_imm.clear_surfaces()
	_imm.surface_begin(Mesh.PRIMITIVE_TRIANGLES)
	var xf: Transform3D = _heli.global_transform
	# Main rotor: faint blur disc + two dark blades, 4.4 m radius.
	var hub: Vector3 = xf * Vector3(0.0, 1.25, 0.0)
	var up: Vector3 = xf.basis.y.normalized()
	var ax: Vector3 = xf.basis.x.normalized()
	var az: Vector3 = xf.basis.z.normalized()
	_disc(hub, ax, az, 4.4, 16, Color(0.15, 0.15, 0.17, 0.22), Color(0.15, 0.15, 0.17, 0.10))
	for k in 2:
		var ang: float = _rotor + float(k) * PI * 0.5
		var d: Vector3 = (ax * cos(ang) + az * sin(ang))
		var w: Vector3 = (ax * -sin(ang) + az * cos(ang)) * 0.16
		var a: Vector3 = hub - d * 4.4 + up * 0.02
		var b: Vector3 = hub + d * 4.4 + up * 0.02
		_quad(a - w, a + w, b + w, b - w, Color(0.05, 0.05, 0.06, 0.75))
	# Tail rotor: small vertical blur disc on the fin.
	var tail: Vector3 = xf * Vector3(0.12, 0.85, 4.95)
	_disc(tail, up, az, 0.8, 10, Color(0.15, 0.15, 0.17, 0.30), Color(0.15, 0.15, 0.17, 0.12))
	# Spotlight: cone from the belly to the ground circle, plus the circle.
	if _spot_on:
		var belly: Vector3 = xf * Vector3(0.0, -0.7, -0.6)
		var seg := 18
		var rim: Array[Vector3] = []
		for i in seg:
			var t: float = TAU * float(i) / float(seg)
			var rx: float = _spot.x + cos(t) * SPOT_RADIUS
			var rz: float = _spot.z + sin(t) * SPOT_RADIUS
			rim.append(Vector3(rx, _ground(rx, rz) + 0.35, rz))
		var beam_top := Color(1.0, 0.98, 0.85, 0.16)
		var beam_low := Color(1.0, 0.98, 0.85, 0.06)
		for i in seg:
			var r0: Vector3 = rim[i]
			var r1: Vector3 = rim[(i + 1) % seg]
			_imm.surface_set_color(beam_top)
			_imm.surface_add_vertex(belly)
			_imm.surface_set_color(beam_low)
			_imm.surface_add_vertex(r0)
			_imm.surface_add_vertex(r1)
		var centre := Vector3(_spot.x, _ground(_spot.x, _spot.z) + 0.35, _spot.z)
		for i in seg:
			_imm.surface_set_color(Color(1.0, 1.0, 0.85, 0.55))
			_imm.surface_add_vertex(centre)
			_imm.surface_set_color(Color(1.0, 1.0, 0.80, 0.22))
			_imm.surface_add_vertex(rim[i])
			_imm.surface_add_vertex(rim[(i + 1) % seg])
	_imm.surface_end()


func _disc(c: Vector3, ax: Vector3, az: Vector3, r: float, seg: int, col_c: Color, col_e: Color) -> void:
	for i in seg:
		var t0: float = TAU * float(i) / float(seg)
		var t1: float = TAU * float(i + 1) / float(seg)
		_imm.surface_set_color(col_c)
		_imm.surface_add_vertex(c)
		_imm.surface_set_color(col_e)
		_imm.surface_add_vertex(c + (ax * cos(t0) + az * sin(t0)) * r)
		_imm.surface_add_vertex(c + (ax * cos(t1) + az * sin(t1)) * r)


func _quad(a: Vector3, b: Vector3, c: Vector3, d: Vector3, col: Color) -> void:
	_imm.surface_set_color(col)
	_imm.surface_add_vertex(a)
	_imm.surface_add_vertex(b)
	_imm.surface_add_vertex(c)
	_imm.surface_add_vertex(a)
	_imm.surface_add_vertex(c)
	_imm.surface_add_vertex(d)

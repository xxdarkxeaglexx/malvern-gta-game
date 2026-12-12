extends Node3D
## weapons.gd — Chunk 3 (Malvern crime-game v2)
##
## Hitscan pistol, usable on foot AND from the car:
##   - On foot: coordinator parents this node to the Camera3D and calls
##     try_shoot() with a ray from the camera centre.
##   - From the car: coordinator parents it to the Car (or the chase
##     camera) and calls try_shoot() with the car's forward direction —
##     "aim forward" drive-by shooting. Same API, no separate code path.
##
## Cost budget (moto g): ONE OmniLight3D for the muzzle flash (energy 0
## when idle, no shadows, range 6 m) + ONE small emissive quad. Tracers
## are a single thin unshaded BoxMesh each, freed after 0.08 s.
## No particles, no textures, no extra lights.
##
## Wanted: every shot that fires reports a +1 crime. If the hit
## target's take_damage() reports a kill (returns true), one more +1
## crime is reported. See SYSTEMS_README.md for the table.
## Witness chunk: when crime_reporter is set (main.gd wires it to
## witnesses.gd report()), the crime goes there — a walker or cop has
## to see it before the star lands. Unset = the old instant
## game_state.add_wanted(), exactly as before.
##
## Input is NOT polled here on purpose: the coordinator owns keys and
## touch buttons (R / RELOAD button -> reload(), FIRE button / mouse ->
## try_shoot(camera_ray)). This keeps the script testable headless.
##
## Expected target contract (chunk 4 NPCs/police): the hit collider may
## implement `take_damage(amount: int, from_pos: Vector3) -> bool`,
## returning true when the damage killed it. Anything without that
## method just stops the bullet (walls, terrain, buildings).

signal armed_changed(armed: bool)

const ProgressionTables = preload("res://progression.gd")

const RANGE := 60.0
const DAMAGE := 34  # pistol default; the live damage is current_stats()
const FIRE_INTERVAL := 0.35  # pistol default; see current_stats()
const MAG_SIZE := 12  # pistol default; GameState.mag_size is live
const RELOAD_TIME := 1.4  # seconds
const RESERVE_START := 48  # reserve ammo granted the first time the gun is given
const GUN_PICKUP_BONUS := 24  # extra reserve ammo a gun pickup adds (pickups.gd)
const FLASH_TIME := 0.09  # seconds the muzzle flash stays lit (was 0.06:
	# two frames at 30 FPS — Shane could not see it at all)
const TRACER_TIME := 0.12  # seconds a tracer stays visible (was 0.08)
const FLASH_RANGE := 6.0

var has_gun := false
var is_reloading := false
var game_state: Node = null  # set via setup(); owns ammo/wanted numbers
# Progression chunk: the equipped weapon. Stats (damage / interval /
# mag) come from the progression table; ammo lives in GameState for
# the current weapon and is stashed per weapon by progression.gd.
var current_weapon := "pistol"

## Raycast tuning the coordinator may set before shooting:
var collision_mask: int = 0xFFFFFFFF
var exclude_rids: Array[RID] = []  # e.g. the shooter's own car body RID
## Witness chunk: crime_reporter.call(stars, reason, origin). Empty
## Callable = old instant heat straight into GameState.
var crime_reporter: Callable = Callable()

var _cooldown: float = 0.0
var _reload_timer: float = 0.0
var _flash_timer: float = 0.0
## Probe diagnostics (drive-by chunk): what the last shot hit and where
## it ended. Null collider = the bullet flew the full 60 m and hit
## nothing. The drive-by probe asserts the last shot never hit the
## driven car or the player.
var debug_last_hit_collider: Object = null
var debug_last_hit_pos := Vector3.ZERO
var _muzzle_light: OmniLight3D
var _muzzle_quad: MeshInstance3D
var _muzzle_offset := Vector3(0, -0.05, -0.4)  # slightly below/forward of this node
var _tracers: Array = []  # Array of {node: MeshInstance3D, timer: float}
var _tracer_mat: StandardMaterial3D


func _ready() -> void:
	_build_muzzle_flash()


func _build_muzzle_flash() -> void:
	if _muzzle_light != null:
		return  # already built (lazy _flash() path before _ready())
	# top_level: the flash sits at the gun's muzzle in world space, NOT
	# glued to this node (the coordinator re-parents this node to the
	# camera every frame). Without top_level the flash would ride the
	# camera instead of the barrel.
	_muzzle_light = OmniLight3D.new()
	_muzzle_light.name = "MuzzleLight"
	_muzzle_light.top_level = true
	_muzzle_light.position = _muzzle_offset
	_muzzle_light.light_color = Color(1.0, 0.75, 0.35)
	_muzzle_light.light_energy = 0.0  # idle: costs nothing visible
	_muzzle_light.omni_range = FLASH_RANGE
	_muzzle_light.shadow_enabled = false
	add_child(_muzzle_light)

	_muzzle_quad = MeshInstance3D.new()
	_muzzle_quad.name = "MuzzleQuad"
	_muzzle_quad.top_level = true
	var quad := QuadMesh.new()
	quad.size = Vector2(0.30, 0.30)  # was 0.18: too small to read at 720p
	_muzzle_quad.mesh = quad
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.albedo_color = Color(1.0, 0.9, 0.5)
	_muzzle_quad.material_override = mat
	_muzzle_quad.position = _muzzle_offset
	_muzzle_quad.visible = false
	add_child(_muzzle_quad)

	_tracer_mat = StandardMaterial3D.new()
	_tracer_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_tracer_mat.albedo_color = Color(1.0, 0.9, 0.5)


func setup(gs: Node) -> void:
	game_state = gs


## Witness chunk: one crime, worth `stars`, committed at `origin`.
## Goes to the witness reporter when one is wired, else straight into
## GameState (the old instant star).
func _report_crime(stars: int, reason: String, origin: Vector3) -> void:
	if crime_reporter.is_valid():
		crime_reporter.call(stars, reason, origin)
	elif game_state != null:
		game_state.add_wanted(stars, reason)


## Progression chunk: equip a weapon id from the table (progression.gd
## owns the ammo stash + persistence and calls this after swapping the
## GameState numbers). Safe to call with "pistol" at boot.
func set_current_weapon(wid: String) -> void:
	if ProgressionTables.WEAPONS.has(wid):
		current_weapon = wid


## The equipped weapon's live stats (damage / interval / mag size).
func current_stats() -> Dictionary:
	return ProgressionTables.WEAPONS.get(current_weapon, ProgressionTables.WEAPONS["pistol"])


func current_damage() -> int:
	return int(current_stats().get("damage", DAMAGE))


func current_interval() -> float:
	return float(current_stats().get("interval", FIRE_INTERVAL))


## Gives the player the pistol: reserve starts at RESERVE_START and the
## magazine is filled from it (12 loaded, 36 left in reserve). Safe to
## call twice — the second call is a no-op for the gun itself.
func give_gun() -> void:
	if game_state == null:
		push_error("weapons.give_gun: game_state not set (call setup() first)")
		return
	if has_gun:
		return
	has_gun = true
	game_state.set_ammo(0, RESERVE_START)
	armed_changed.emit(has_gun)
	game_state.reload_ammo()  # fills the mag: 12 loaded / 36 reserve


## Adds n rounds to the reserve (gun-pickup bonus, ammo boxes, cheats).
func give_ammo(n: int) -> void:
	if game_state == null:
		return
	game_state.add_ammo(n)


## Fires one hitscan shot from `from` along `dir` (both in global space).
## The raycast stays camera-based (the crosshair is the aim), but the
## flash + tracer originate at the gun's muzzle when `has_muzzle` is
## true — the old code put both AT the camera, so a shot read as nothing:
## the tracer started at the viewpoint and shrank to a dot, and the
## flash was a 2-frame flicker with no visible source. When `has_muzzle`
## is false (driving, headless tests) the old camera-origin behaviour
## is kept. Returns true if a shot actually fired (round spent, flash,
## tracer, wanted +1). Returns false if there is no gun, the weapon is
## cooling down / reloading, or the magazine is empty (dry fire: no
## round spent, no wanted increase).
func try_shoot(from: Vector3, dir: Vector3, muzzle: Transform3D = Transform3D.IDENTITY, has_muzzle: bool = false) -> bool:
	if not has_gun or is_reloading or game_state == null:
		return false
	if _cooldown > 0.0:
		return false
	if not game_state.spend_round():
		return false  # empty magazine
	_cooldown = current_interval()
	_flash(muzzle, from, has_muzzle)

	var d: Vector3 = dir.normalized()
	var end: Vector3 = from + d * RANGE
	var hit_pos: Vector3 = end
	var hit: Dictionary = _raycast(from, d)
	if not hit.is_empty():
		hit_pos = hit["position"]
		_apply_hit(hit, from)
	debug_last_hit_collider = hit.get("collider")
	debug_last_hit_pos = hit_pos
	_spawn_tracer(muzzle.origin if has_muzzle else from, hit_pos)

	# Shooting in public is a crime, even if the bullet hits nothing.
	_report_crime(1, "shots fired in public", from)
	return true


## 0..1 reload progress (0 = not reloading). The player reads this for
## the visible reload dip.
func reload_fraction() -> float:
	if not is_reloading:
		return 0.0
	return clampf(1.0 - _reload_timer / RELOAD_TIME, 0.0, 1.0)


## Starts a reload (1.4 s). False if no gun, already reloading, mag full,
## or reserve empty. Completion is handled in _process().
func reload() -> bool:
	if not has_gun or is_reloading or game_state == null:
		return false
	if game_state.ammo_mag >= int(game_state.get("mag_size")):
		return false
	if game_state.ammo_reserve <= 0:
		return false
	is_reloading = true
	_reload_timer = RELOAD_TIME
	return true


func cancel_reload() -> void:
	is_reloading = false
	_reload_timer = 0.0


func _process(delta: float) -> void:
	if _cooldown > 0.0:
		_cooldown = maxf(0.0, _cooldown - delta)
	if is_reloading:
		_reload_timer -= delta
		if _reload_timer <= 0.0:
			is_reloading = false
			game_state.reload_ammo()
	if _flash_timer > 0.0:
		_flash_timer -= delta
		if _flash_timer <= 0.0 and _muzzle_light != null:
			_muzzle_light.light_energy = 0.0
			_muzzle_quad.visible = false
	for i in range(_tracers.size() - 1, -1, -1):
		var t: Dictionary = _tracers[i]
		t["timer"] = float(t["timer"]) - delta
		if float(t["timer"]) <= 0.0:
			(t["node"] as Node).queue_free()
			_tracers.remove_at(i)


func _flash(muzzle: Transform3D, cam_pos: Vector3, has_muzzle: bool) -> void:
	if _muzzle_light == null or _muzzle_quad == null:
		# _ready() has not run yet (e.g. headless test harness): build now.
		_build_muzzle_flash()
	if has_muzzle:
		# At the barrel tip, quad billboarded to face the camera.
		_muzzle_light.global_position = muzzle.origin
		var to_cam: Vector3 = cam_pos - muzzle.origin
		var basis := Basis.IDENTITY
		if to_cam.length() > 0.05:
			# looking_at points -Z along the given direction; we want
			# the quad's +Z (front face) toward the camera, so -Z
			# points from the muzzle AWAY from the camera.
			basis = Basis.looking_at(-to_cam.normalized(), Vector3.UP)
		_muzzle_quad.global_transform = Transform3D(basis, muzzle.origin)
	else:
		# Fallback (driving / headless): the old camera-offset spot.
		_muzzle_light.global_transform = global_transform * Transform3D(Basis(), _muzzle_offset)
		_muzzle_quad.global_transform = global_transform * Transform3D(Basis(), _muzzle_offset)
	_muzzle_light.light_energy = 2.5
	_muzzle_quad.visible = true
	_flash_timer = FLASH_TIME


func _raycast(from: Vector3, dir: Vector3) -> Dictionary:
	if not is_inside_tree():
		return {}
	var space := get_world_3d().direct_space_state
	if space == null:
		return {}
	var query := PhysicsRayQueryParameters3D.create(from, from + dir * RANGE)
	query.collision_mask = collision_mask
	query.collide_with_areas = false
	query.collide_with_bodies = true
	query.exclude = exclude_rids
	return space.intersect_ray(query)


func _apply_hit(hit: Dictionary, from: Vector3) -> void:
	var collider: Object = hit.get("collider")
	if collider == null:
		return
	if collider.has_method("take_damage"):
		# Contract: take_damage(amount, from_pos) -> bool (true = killed).
		var died: Variant = collider.call("take_damage", current_damage(), from)
		if died == true and game_state != null:
			_report_crime(1, "kill", from)


## Thin unshaded box from muzzle to hit point, freed after TRACER_TIME.
## The "fade" is the removal itself — no alpha blending cost on mobile.
func _spawn_tracer(from: Vector3, to: Vector3) -> void:
	if not is_inside_tree():
		return
	var length: float = from.distance_to(to)
	if length < 0.1:
		return
	var tracer := MeshInstance3D.new()
	var mesh := BoxMesh.new()
	mesh.size = Vector3(0.035, 0.035, length)  # was 0.02: ~1 px at 10 m
	tracer.mesh = mesh
	tracer.material_override = _tracer_mat
	var parent: Node = get_tree().current_scene
	if parent == null:
		parent = get_tree().root
	parent.add_child(tracer)
	var mid: Vector3 = (from + to) * 0.5
	var d: Vector3 = (to - from).normalized()
	tracer.global_transform = Transform3D(Basis.looking_at(d), mid)
	_tracers.append({"node": tracer, "timer": TRACER_TIME})

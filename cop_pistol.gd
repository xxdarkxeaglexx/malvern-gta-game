extends RefCounted
## cop_pistol.gd — the ONE shared cop pistol (police-shoot chunk).
##
## Used by BOTH police.gd (the 4 foot officers AND the driver who gets out
## of a stopped police car — the driver is a normal Officer once out) and
## police_car.gd (the exit rule reads MIN_WANTED / EXIT_DIST from here).
## There are NO other cop pistol numbers anywhere: change them here and
## every cop changes together.
##
## Miss mechanism (one, simple): every shot rolls ONE random number.
## 25% of shots miss outright (no damage; the tracer lands 0.8-1.6 m to
## the side of the player so a miss is visible). The other 75% hit for
## exactly 10 HP. No spread maths beyond that.
##
## Cost: ONE raycast per shot (a fresh line-of-sight check at the moment
## of firing — shots are 1.2 s apart per cop), plus ONE thin unshaded
## tracer box that lives 0.12 s (+1 draw call while it is visible).
## No lights, no audio, no per-frame work: each cop only counts down a
## cooldown float.

const DAMAGE := 10            # HP per hit
const FIRE_INTERVAL := 1.2    # seconds between shots, per cop
const MISS_CHANCE := 0.25     # 25% of shots miss outright
const RANGE := 30.0           # m; cops only fire inside this
const MIN_WANTED := 2         # cops draw and fire from 2 stars
const EXIT_DIST := 30.0       # m; a stopped police car's driver gets out inside this
const RETURN_DIST := 60.0     # m; past this the driver walks back to the car
const TRACER_TIME := 0.12     # s
const MISS_OFFSET_MIN := 0.8  # m, sideways miss offset range (visual only)
const MISS_OFFSET_MAX := 1.6

static var _tracer_mat: StandardMaterial3D = null


## Fires one cop shot from `from` (the cop's eye/gun height) at `target`
## (the player). `los_owner` is the PoliceManager (has_line_of_sight +
## the scene tree for the tracer). `ignore` are the RIDs the ray skips
## (the cop, the player, the player's car). Returns:
##   -1  = no shot (line of sight blocked at the moment of firing)
##    0  = shot fired, missed
##   DAMAGE = shot fired, hit (GameState.take_damage(DAMAGE) was called)
static func fire(los_owner: Node, from: Vector3, target: Node3D, ignore: Array[RID], rng: RandomNumberGenerator) -> int:
	if los_owner == null or target == null or not los_owner.is_inside_tree():
		return -1
	var chest: Vector3 = target.global_position + Vector3(0, 1.0, 0)
	# The one raycast per shot.
	if not bool(los_owner.call("has_line_of_sight", from, chest, ignore)):
		return -1
	var hit: bool = rng.randf() >= MISS_CHANCE
	var end := chest
	var dealt := 0
	if hit:
		var gs: Node = los_owner.get_node_or_null("/root/GameState")
		if gs != null and gs.has_method("take_damage"):
			gs.call("take_damage", DAMAGE)
			dealt = DAMAGE
	else:
		# Visible miss: the tracer passes beside the player.
		var to := chest - from
		to.y = 0.0
		var side := Vector3(-to.z, 0.0, to.x).normalized()
		if side.length() < 0.5:
			side = Vector3.RIGHT
		var off: float = rng.randf_range(MISS_OFFSET_MIN, MISS_OFFSET_MAX)
		if rng.randf() < 0.5:
			off = -off
		end = chest + side * off + Vector3(0, rng.randf_range(-0.3, 0.5), 0)
	_spawn_tracer(los_owner, from, end)
	return dealt


## Thin unshaded box from the cop's gun to the end point, freed after
## TRACER_TIME by a one-shot SceneTree timer (no _process needed).
static func _spawn_tracer(owner: Node, from: Vector3, to: Vector3) -> void:
	var length: float = from.distance_to(to)
	if length < 0.1:
		return
	if _tracer_mat == null:
		_tracer_mat = StandardMaterial3D.new()
		_tracer_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
		_tracer_mat.albedo_color = Color(1.0, 0.85, 0.45)
	var tracer := MeshInstance3D.new()
	tracer.name = "CopTracer"
	var mesh := BoxMesh.new()
	mesh.size = Vector3(0.035, 0.035, length)
	tracer.mesh = mesh
	tracer.material_override = _tracer_mat
	tracer.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	tracer.top_level = true
	owner.add_child(tracer)
	var mid: Vector3 = (from + to) * 0.5
	var d: Vector3 = (to - from).normalized()
	var up := Vector3.UP if absf(d.dot(Vector3.UP)) < 0.98 else Vector3.FORWARD
	tracer.global_transform = Transform3D(Basis.looking_at(d, up), mid)
	owner.get_tree().create_timer(TRACER_TIME, false).timeout.connect(tracer.queue_free)

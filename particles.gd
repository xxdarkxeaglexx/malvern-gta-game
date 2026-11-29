extends Node3D
## ArtPassParticles — CPUParticles3D (safe in gl_compatibility / web):
## brief tire dust behind the car, a few drifting leaves near the camera,
## and wheel spray wired for rain (off until a weather chunk adds rain).
## Visible-particle budget: dust 24 + leaves 12 = 36 (cap 48); spray 16
## replaces dust when rain is on, so the total never exceeds the cap.

const DUST_AMOUNT := 24
const LEAF_AMOUNT := 12
const SPRAY_AMOUNT := 16

var _car: CharacterBody3D
var _camera: Camera3D
var _dust: CPUParticles3D
var _leaves: CPUParticles3D
var _spray: CPUParticles3D
var _rain := false
var _dust_bucket := -1  # CPUParticles3D has NO amount_ratio (GPU-only in 4.3)
var _enabled := true  # quality preset Low disables particles (menu chunk)


func setup(car: CharacterBody3D, camera: Camera3D) -> void:
	_car = car
	_camera = camera
	_build()


## Quality preset (menu + settings chunk): Low turns all particles off.
func set_enabled(on: bool) -> void:
	_enabled = on
	if not on:
		if _dust != null:
			_dust.emitting = false
		if _leaves != null:
			_leaves.emitting = false
		if _spray != null:
			_spray.emitting = false


func set_rain(on: bool) -> void:
	_rain = on
	if _spray != null:
		_spray.emitting = on


func set_camera(camera: Camera3D) -> void:
	_camera = camera


func _process(_delta: float) -> void:
	if _car == null or not _enabled:
		return
	# Dust only when the car is moving briskly on dry roads. Amount steps
	# in coarse buckets and is only reassigned when the bucket changes
	# (reassigning CPUParticles3D.amount every frame would churn the pool).
	var speed := absf(_car.speed)
	if _dust != null:
		var bucket := 0
		if speed > 8.0 and not _rain:
			bucket = 8 if speed < 20.0 else (16 if speed < 35.0 else 24)
		if bucket != _dust_bucket:
			_dust_bucket = bucket
			_dust.emitting = bucket > 0
			if bucket > 0:
				_dust.amount = bucket  # never 0: CPUParticles3D errors on amount 0
	if _spray != null:
		_spray.emitting = _rain and speed > 5.0
	# Leaves drift near the camera, a few metres ahead of it.
	if _leaves != null and _camera != null:
		var fwd := -_camera.global_transform.basis.z
		fwd.y = 0.0
		_leaves.global_position = _camera.global_position + fwd.normalized() * 6.0 + Vector3(0, 2.5, 0)
		_leaves.emitting = true


func _particle_mesh(size: float, color: Color) -> QuadMesh:
	var mesh := QuadMesh.new()
	mesh.size = Vector2(size, size)
	var mat := StandardMaterial3D.new()
	mat.albedo_color = color
	mat.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mesh.material = mat
	return mesh


func _build() -> void:
	# Tire dust: small tan puffs at the rear wheels, staying in the world.
	_dust = CPUParticles3D.new()
	_dust.name = "TireDust"
	_dust.amount = DUST_AMOUNT
	_dust.lifetime = 0.9
	_dust.local_coords = false
	_dust.emission_shape = CPUParticles3D.EMISSION_SHAPE_SPHERE
	_dust.emission_sphere_radius = 0.4
	_dust.direction = Vector3(0, 0.6, 1.0)
	_dust.spread = 35.0
	_dust.initial_velocity_min = 0.8
	_dust.initial_velocity_max = 1.8
	_dust.gravity = Vector3(0, -0.4, 0)
	_dust.scale_amount_min = 0.25
	_dust.scale_amount_max = 0.55
	_dust.mesh = _particle_mesh(0.5, Color(0.62, 0.55, 0.45, 0.45))
	_dust.position = Vector3(0, 0.3, 1.8)
	_dust.emitting = false
	_car.add_child(_dust)

	# Drifting leaves: slow fall + sideways drift, near the camera.
	_leaves = CPUParticles3D.new()
	_leaves.name = "Leaves"
	_leaves.amount = LEAF_AMOUNT
	_leaves.lifetime = 5.0
	_leaves.local_coords = false
	_leaves.emission_shape = CPUParticles3D.EMISSION_SHAPE_SPHERE
	_leaves.emission_sphere_radius = 8.0
	_leaves.direction = Vector3(0.4, -1.0, 0.15)
	_leaves.spread = 25.0
	_leaves.initial_velocity_min = 0.2
	_leaves.initial_velocity_max = 0.6
	_leaves.gravity = Vector3(0.15, -0.35, 0.05)
	_leaves.scale_amount_min = 0.10
	_leaves.scale_amount_max = 0.18
	_leaves.mesh = _particle_mesh(0.2, Color(0.72, 0.45, 0.18, 0.85))
	_leaves.emitting = false
	add_child(_leaves)

	# Wheel spray (rain only — off until a weather chunk enables rain).
	_spray = CPUParticles3D.new()
	_spray.name = "WheelSpray"
	_spray.amount = SPRAY_AMOUNT
	_spray.lifetime = 0.5
	_spray.local_coords = false
	_spray.emission_shape = CPUParticles3D.EMISSION_SHAPE_SPHERE
	_spray.emission_sphere_radius = 0.3
	_spray.direction = Vector3(0, 0.8, 1.0)
	_spray.spread = 30.0
	_spray.initial_velocity_min = 2.0
	_spray.initial_velocity_max = 4.0
	_spray.gravity = Vector3(0, -6.0, 0)
	_spray.scale_amount_min = 0.15
	_spray.scale_amount_max = 0.35
	_spray.mesh = _particle_mesh(0.3, Color(0.65, 0.70, 0.75, 0.4))
	_spray.position = Vector3(0, 0.3, 1.8)
	_spray.emitting = false
	_car.add_child(_spray)
	print("Particles: dust=%d leaves=%d spray=%d (cap 48 visible)" % [DUST_AMOUNT, LEAF_AMOUNT, SPRAY_AMOUNT])

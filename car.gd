extends CharacterBody3D
## Arcade car controller (CharacterBody3D, not VehicleBody3D — chosen for
## stability headless and on low-end Android). Forward is -Z.
## Origin is at ground level (collision box bottom sits at y = 0).
## Visuals (KayKit chunk 2): a KayKit sedan model (shared citybits atlas,
## 1 material) replaces the procedural merged body; its 4 wheel meshes
## spin on pivots like before. Cars-graphics chunk: CarDetail adds the
## merged glass / trim / hubs + lamp quads (CarLights); the lamp colour
## flips at night via set_headlights.

const ArtMeshBuilder = preload("res://art_mesh.gd")
const KayKitCar = preload("res://kaykit_car.gd")
const CarDetail = preload("res://car_detail.gd")

var auto_drive := false
var car_scene_path := "res://assets/kaykit/car_sedan.gltf"  # missions chunk:
	# the Repo target car sets this to the station wagon BEFORE add_child,
	# so _ready builds a different-looking car. The player's sedan is the default.
var touch_steer := 0.0  # +1 = left, -1 = right
var touch_gas := false
var touch_brake := false

var speed := 0.0  # signed forward speed, m/s
var steer_angle := 0.0

const LOOK_YAW_RATE := 2.2    # rad/s at full right-stick deflection
const LOOK_PITCH_RATE := 1.6  # rad/s at full right-stick deflection
const CAM_PITCH_BASE := -0.262  # rad (-15 deg), the chase-camera pitch
const CAM_PITCH_MIN := -0.87    # rad (-50 deg)
const CAM_PITCH_MAX := 0.17     # rad (+10 deg)
const CAM_RECENTER_RATE := 1.5  # rad/s, camera drifts back behind the car

var _cam_stick: Control = null  # right stick (camera_stick.gd), set by coordinator
var _cam_yaw_offset := 0.0      # orbit around the car, rad (0 = behind)
var _cam_pitch := CAM_PITCH_BASE
var _look_hold_ms := 0
var _cam_arm: SpringArm3D = null  # cached, looked up lazily (main builds it)
# Camera look tuning (menu + settings chunk): rates are the consts above
# times the look-sensitivity multiplier; invert flips the stick axes.
var look_yaw_rate := LOOK_YAW_RATE
var look_pitch_rate := LOOK_PITCH_RATE
var invert_look_x := false
var invert_look_y := false
var recenter_rate := CAM_RECENTER_RATE  # 0 = camera stays where left

const MAX_SPEED := 28.0      # ~100 km/h
const MAX_REVERSE := 8.0
const ACCEL := 12.0
const BRAKE_DECEL := 25.0
const COAST_DECEL := 4.0
const STEER_MAX := 0.5       # rad
const WHEEL_BASE := 2.6

# Progression chunk: upgrade multipliers, applied by progression.gd
# (apply_upgrades_to_car) when the player enters a car — upgrades
# belong to the player, not to one car. Defaults keep the car exactly
# as it was before this chunk.
var top_speed_mult := 1.0
var brake_mult := 1.0
var armour_tier := 0

var _wheel_pivots: Array[Node3D] = []
var _headlights: Array[SpotLight3D] = []
var _lights_mat: StandardMaterial3D = null  # cars-graphics chunk: the
	# merged CarLights material (headlight + taillight quads); null
	# until the detail meshes are built. set_headlights scales it.


func set_headlights(on: bool) -> void:
	## Night driving: two shadowless spotlights + bright lamp quads
	## so the road edge stays readable. Off by day (no light cost
	## at all). The lamp quads live in CarLights (car_detail.gd).
	for light in _headlights:
		light.light_energy = 3.0 if on else 0.0
	if _lights_mat != null:
		var g := 1.25 if on else 0.25
		_lights_mat.albedo_color = Color(g, g, g, 1.0)


## Cars-graphics chunk: debug state for the --carsgfx probe. Safe to
## call before the detail meshes exist (reports has_detail=false).
func debug_detail_state() -> Dictionary:
	var out := {"kind": "", "has_detail": false, "has_lights": false,
		"lights_albedo": -1.0, "mesh_instances": 0}
	out["kind"] = _detail_kind()
	# Recursive count: the KayKit body lives inside the KayKitBody
	# wrap and the wheels inside pivots, so a direct-children count
	# misses them. Budget: player car 8 (body + 4 wheels + 2 lenses
	# + contact patch), parked 7 (no patch), police 9 (light bar 2
	# instead of lenses, no patch). After the detail chunk the lens
	# quads are folded into CarLights, so the counts stay the same.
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


func _detail_kind() -> String:
	if "police" in car_scene_path:
		return "police"
	if "taxi" in car_scene_path:
		return "taxi"
	if "stationwagon" in car_scene_path:
		return "stationwagon"
	if "hatchback" in car_scene_path:
		return "hatchback"
	return "sedan"


func set_camera_stick(stick: Control) -> void:
	_cam_stick = stick


## Fresh-run respawn (menu + settings chunk: QUIT TO MENU resets the run).
## Parks the car back at the spawn, camera behind it. Safe while paused.
func respawn(pos: Vector3, yaw: float) -> void:
	speed = 0.0
	steer_angle = 0.0
	auto_drive = false
	touch_steer = 0.0
	touch_gas = false
	touch_brake = false
	velocity = Vector3.ZERO
	global_position = pos
	rotation.y = yaw
	_cam_yaw_offset = 0.0
	_cam_pitch = CAM_PITCH_BASE
	_apply_cam_arm()
	set_physics_process(false)


## Debug: current chase-camera arm yaw / pitch (rad), for the --controls probe.
func debug_cam_arm_yaw() -> float:
	return _cam_yaw_offset


func debug_cam_arm_pitch() -> float:
	return _cam_pitch


## Orbit the chase camera (right stick, mouse drag). Positive yaw turns
## the camera left, positive pitch looks up. The recenter below is
## suppressed for 200 ms after each call.
func orbit_camera(delta_yaw: float, delta_pitch: float = 0.0) -> void:
	_cam_yaw_offset = wrapf(_cam_yaw_offset + delta_yaw, -PI, PI)
	_cam_pitch = clampf(_cam_pitch + delta_pitch, CAM_PITCH_MIN, CAM_PITCH_MAX)
	_look_hold_ms = Time.get_ticks_msec() + 200
	_apply_cam_arm()


## Progression chunk: apply the player's upgrade tiers to this car.
## Called on entry (upgrades belong to the player, so any car they
## drive gets them) and at boot for the starting sedan.
func apply_upgrades(engine_tier: int, brakes_tier: int, armour: int) -> void:
	top_speed_mult = 1.0 + 0.12 * float(clampi(engine_tier, 0, 3))
	brake_mult = 1.0 + 0.25 * float(clampi(brakes_tier, 0, 3))
	armour_tier = clampi(armour, 0, 3)


func _get_cam_arm() -> SpringArm3D:
	if _cam_arm == null or not is_instance_valid(_cam_arm):
		_cam_arm = get_node_or_null("CameraArm") as SpringArm3D
	return _cam_arm


func _apply_cam_arm() -> void:
	var arm := _get_cam_arm()
	if arm != null:
		arm.rotation.y = _cam_yaw_offset
		arm.rotation.x = _cam_pitch


func _process(delta: float) -> void:
	# Parked (physics off): drift the camera back behind the car so the
	# next entry starts from the default view.
	if not is_physics_processing():
		var moved := false
		if absf(_cam_yaw_offset) > 0.001:
			_cam_yaw_offset = move_toward(_cam_yaw_offset, 0.0, recenter_rate * delta)
			moved = true
		if absf(_cam_pitch - CAM_PITCH_BASE) > 0.001:
			_cam_pitch = move_toward(_cam_pitch, CAM_PITCH_BASE, recenter_rate * delta)
			moved = true
		if moved:
			_apply_cam_arm()


func _ready() -> void:
	floor_snap_length = 0.5
	_build_visuals()


func _build_visuals() -> void:
	var col := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(2.0, 1.5, 4.2)
	col.shape = box
	col.position = Vector3(0, 0.75, 0)
	add_child(col)

	# KayKit sedan (chunk 2): body + 4 spinning wheel meshes, shared
	# citybits atlas. Physics, collision box and headlights unchanged.
	_wheel_pivots = KayKitCar.add_kaykit_car(self, car_scene_path)
	print("Car: kaykit_sedan wheels=%d" % _wheel_pivots.size())

	# Cars-graphics chunk: merged glass / trim / hubs + lamp quads.
	# The old separate headlight lens quads are folded into
	# CarLights, which pays for the detail mesh (7 draws, unchanged).
	var det: Dictionary = CarDetail.add_car_detail(self, car_scene_path)
	_lights_mat = det.get("lights_mat") as StandardMaterial3D

	# Headlights: shadowless spots at the front (-Z). The lamp quads
	# are in CarLights now (see above); the spots are the light throw.
	for hx in [-0.6, 0.6]:
		var spot := SpotLight3D.new()
		spot.name = "Headlight"
		spot.position = Vector3(hx, 0.75, -2.05)
		spot.rotation_degrees = Vector3(-6, 0, 0)
		spot.shadow_enabled = false
		spot.spot_range = 25.0
		spot.spot_angle = 32.0
		spot.light_color = Color(1.0, 0.95, 0.80)
		spot.light_energy = 0.0
		add_child(spot)
		_headlights.append(spot)


func _physics_process(delta: float) -> void:
	# Right stick orbits the chase camera; when released the camera
	# drifts back behind the car.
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
		steer_input += 1.0  # left
	if Input.is_physical_key_pressed(KEY_D) or Input.is_key_pressed(KEY_RIGHT):
		steer_input -= 1.0  # right
	steer_input += touch_steer
	steer_input = clampf(steer_input, -1.0, 1.0)

	var gas: bool = auto_drive or touch_gas \
		or Input.is_physical_key_pressed(KEY_W) or Input.is_key_pressed(KEY_UP)
	var brake: bool = touch_brake \
		or Input.is_physical_key_pressed(KEY_S) or Input.is_key_pressed(KEY_DOWN)

	var speed_factor: float = clampf(1.0 - absf(speed) / (MAX_SPEED * top_speed_mult) * 0.6, 0.4, 1.0)
	var target_steer: float = steer_input * STEER_MAX * speed_factor
	steer_angle = move_toward(steer_angle, target_steer, 2.5 * delta)

	if gas:
		speed += ACCEL * delta
	elif brake:
		if speed > 0.5:
			speed -= BRAKE_DECEL * brake_mult * delta
		else:
			speed -= ACCEL * 0.6 * delta  # reverse
	else:
		speed = move_toward(speed, 0.0, COAST_DECEL * delta)
	speed -= speed * 0.15 * delta  # rolling drag
	speed = clampf(speed, -MAX_REVERSE, MAX_SPEED * top_speed_mult)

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

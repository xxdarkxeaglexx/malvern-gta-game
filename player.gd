extends CharacterBody3D
## Walkable player character for the Malvern crime game (Godot 4.3 only).
##
## Self-contained: builds its own low-poly humanoid visuals + chase camera
## in code, no external assets, no extra lights. Origin at ground level
## (capsule bottom sits at y = 0), forward is -Z, same as car.gd.
##
## Movement: WASD / arrows, camera-relative. Shift (or touch_run) = run.
## A virtual joystick (joystick.gd) can be attached via set_joystick().
## Enter/exit car: enter_car(car) / exit_car() / toggle_interact().
##
## INPUT ACTION "interact" (E key) — the coordinator adds this to
## project.godot (see CHARACTER_README.md for the exact lines). The script
## ALSO accepts a raw E keypress, so it works headless / before the action
## is added; if the action exists it is used, otherwise KEY_E is the fallback.
##
## Coordinate frame (same as main.gd): origin UTM E 517288.1, N 3802311.35,
## base elev 70.11 m. Local x = E - origin, z = -(N - origin), y = elev - 70.11.
## Terrain 5000x5000 m, height sampled bilinearly from the same PNG.

const Rig = preload("res://character_rig.gd")
const PersonModel = preload("res://person_model.gd")

const TERRAIN_SIZE := 5000.0
const ELEV_RANGE := 68.79  # m; local y = pixel * 68.79
const HEIGHTMAP_PATH := "res://assets/malvern_heightmap_16bit.png"

const WALK_SPEED := 4.0
const RUN_SPEED := 8.0
const ACCEL := 20.0        # horizontal velocity approach rate (m/s^2)
const GRAVITY := 20.0      # matches car.gd
const TURN_RATE := 12.0    # rad/s, facing turn toward move direction
const LOOK_YAW_RATE := 2.2    # rad/s at full right-stick deflection
const LOOK_PITCH_RATE := 1.6  # rad/s at full right-stick deflection
const CAM_PITCH_BASE := -0.314  # rad (-18 deg), the chase-camera pitch
const CAM_PITCH_MIN := -0.96    # rad (-55 deg), camera high, looking down
const CAM_PITCH_MAX := 0.21     # rad (+12 deg), camera low, looking up
# Camera-clip chunk: every chase-camera SpringArm3D sweeps a sphere of
# this radius instead of a thin ray. Measured in Godot 4.3: with no
# shape the arm parks the camera ON the wall face (SpringArm3D.margin
# does nothing on the ray path), and a ray can graze past a corner, so
# the near plane and the KayKit tiles (0.12 m proud of the collision
# box) ended up inside the wall. The sweep keeps the camera at least
# this far from every collision surface (tile 0.12 m + near plane).
const CAM_SPRING_RADIUS := 0.3
# View-distance chunk: every chase camera stops drawing at this range
# (Godot's default far plane is 4000 m, so most of the 5 km town was
# drawn every frame). The thicker distance fog (main.gd, day_night.gd)
# hides the cut-off. Haze chunk (graphics plan change 2): 700 -> 450 m,
# the early-2000s short view; the fog is thickened to match.
const CAM_FAR := 450.0
const INTERACT_RANGE := 3.5   # m, max distance to enter the car
const EXIT_SIDE_OFFSET := 2.0  # m, player placed this far to the car's side
const EXIT_FRONT_OFFSET := 3.0  # m, fallback in front of / behind the car
const EXIT_MAX_SPEED := 2.0  # m/s, car must be slower than this to exit
const EXIT_CHECK_RADIUS := 0.45  # m, sphere radius for exit-spot clearance
const CAR_SPEED_DECAY := 30.0  # m/s^2, car.speed decayed after exit
const CAR_DECAY_TIME := 0.6    # s, decay window after exit

var speed := 0.0            # current horizontal speed, m/s (read-only-ish)
var is_running := false
var is_in_car := false
var car_ref: CharacterBody3D = null
var nearby_car: CharacterBody3D = null  # set by coordinator (set_nearby_car)
var touch_run := false      # set by the coordinator's RUN touch button
var test_move_vector := Vector2.ZERO  # test hook: overrides input if != ZERO
var terrain_safety_net := true  # snap back up if below sampled terrain
# Carjacking chunk: a stopped police car in range is jackable, not just
# enterable. The manager supplies the candidates; main.gd supplies the
# jack action (hijack + wanted) as a Callable, so player.gd stays free
# of wanted/heat logic. Emitted on every enter/exit so main can apply
# the steal rules (parked civilian = theft, police car = jack).
signal entered_car(car: CharacterBody3D)
signal exited_car(car: CharacterBody3D)
var police_cars_manager: Node = null  # set by coordinator (police_car.gd)
var jack_police_callable := Callable()
# Progression chunk: the equipped weapon kind (pistol / smg / shotgun)
# drives the hand-gun box sizes in the rig. The shop zone (Papa Auto
# Parts) and the weapon-swap action come from the coordinator.
var weapon_kind := "pistol"
var _shop_pos := Vector3.ZERO
var _shop_radius := 0.0
var shop_callable := Callable()
var swap_weapon_callable := Callable()
# Camera look tuning (menu + settings chunk): rates are the consts above
# times the look-sensitivity multiplier; invert flips the stick axes.
var look_yaw_rate := LOOK_YAW_RATE
var look_pitch_rate := LOOK_PITCH_RATE
var invert_look_x := false
var invert_look_y := false

var height_img: Image = null

var _joystick: Control = null
var _cam_stick: Control = null  # right stick (camera_stick.gd), set by coordinator
var _cam_yaw := 0.0         # world yaw the chase camera looks along
var _cam_pitch := CAM_PITCH_BASE  # chase-camera pitch, rad (clamped)
var _cam_arm: SpringArm3D = null
var _player_cam: Camera3D = null
var _car_cam: Camera3D = null
var _rig: Rig = Rig.new()
var _rig_batch: MultiMeshInstance3D
var _eye_batch: MultiMeshInstance3D
var _model: PersonModel = null  # people chunk: painted PS2-style body
var _armed := false
var _weapons: Node = null  # set by coordinator (set_weapons); read for reload dip
var _gun_dip := 0.0  # 0..1, eases in/out while the weapon reloads
var _body_root: Node3D = null
var _col_shape: CollisionShape3D = null
var _saved_layer := 1
var _saved_mask := 1
var _car_decay := 0.0


func _ready() -> void:
	floor_snap_length = 0.5
	_load_heightmap()
	_build_collision()
	_build_visuals()
	_build_camera()
	# Never spawn under the terrain (coordinator sets position before add_child).
	var ground: float = sample_height(global_position.x, global_position.z)
	if global_position.y < ground + 0.05:
		global_position.y = ground + 0.05


# ---------------------------------------------------------------- heights

## Same bilinear PNG sampling as main.gd — same constants, same mapping.
## Image col 0 = west (-X), row 0 = north (-Z). Returns 0.0 if no heightmap.
func _load_heightmap() -> void:
	var tex: Texture2D = load(HEIGHTMAP_PATH)
	if tex == null:
		push_warning("player.gd: could not load " + HEIGHTMAP_PATH + " (sample_height returns 0)")
		return
	height_img = tex.get_image()


func sample_height(x: float, z: float) -> float:
	if height_img == null:
		return 0.0
	var w: float = float(height_img.get_width() - 1)
	var h: float = float(height_img.get_height() - 1)
	var gx: float = clampf((x + TERRAIN_SIZE * 0.5) / TERRAIN_SIZE * w, 0.0, w)
	var gz: float = clampf((z + TERRAIN_SIZE * 0.5) / TERRAIN_SIZE * h, 0.0, h)
	var x0: int = int(gx)
	var z0: int = int(gz)
	var x1: int = mini(x0 + 1, int(w))
	var z1: int = mini(z0 + 1, int(h))
	var fx: float = gx - x0
	var fz: float = gz - z0
	var h00: float = height_img.get_pixel(x0, z0).r
	var h10: float = height_img.get_pixel(x1, z0).r
	var h01: float = height_img.get_pixel(x0, z1).r
	var h11: float = height_img.get_pixel(x1, z1).r
	return lerpf(lerpf(h00, h10, fx), lerpf(h01, h11, fx), fz) * ELEV_RANGE


# ---------------------------------------------------------------- build

func _build_collision() -> void:
	_col_shape = CollisionShape3D.new()
	var cap := CapsuleShape3D.new()
	cap.radius = 0.35
	cap.height = 1.8
	_col_shape.shape = cap
	_col_shape.position = Vector3(0, 0.9, 0)
	add_child(_col_shape)


## Shared box rig with the player's jacket, cap, and pistol pose.
func _build_visuals() -> void:
	_body_root = Node3D.new()
	_body_root.name = "Body"
	add_child(_body_root)
	_rig_batch = Rig.make_batch(Rig.HERO_PARTS)
	_rig_batch.name = "CharacterMeshes"
	_rig_batch.custom_aabb = AABB(Vector3(-1.1, -0.4, -1.1), Vector3(2.2, 2.6, 2.2))
	_body_root.add_child(_rig_batch)
	_eye_batch = Rig.make_eye_batch(2)
	_eye_batch.name = "CharacterEyes"
	_eye_batch.custom_aabb = AABB(Vector3(-1.1, -0.4, -1.1), Vector3(2.2, 2.6, 2.2))
	_eye_batch.multimesh.visible_instance_count = 2
	_body_root.add_child(_eye_batch)
	_rig.style_hero()
	_rig.tint(_rig_batch.multimesh, 0, true)
	# People chunk (Dec 12): the player is a painted PS2-style body (teal
	# jacket, 1 draw call). The box batch now only draws the held gun, in
	# the body's real right hand; the box eyes are not needed.
	_model = PersonModel.new()
	_model.name = "CharacterModel"
	_body_root.add_child(_model)
	_model.set_outfit(_rig.outfit)
	_rig.use_model = true
	_rig.use_hand_origin = true
	_eye_batch.multimesh.visible_instance_count = 0
	_eye_batch.visible = false
	_pose_model()
	set_armed(_armed)


func set_armed(armed: bool) -> void:
	_armed = armed
	if _rig_batch != null:
		var mesh := _rig_batch.multimesh
		_rig.draw_pose(mesh, 0, Transform3D.IDENTITY, true, _armed, 0.0, weapon_kind)
		mesh.visible_instance_count = Rig.HERO_PARTS if _armed else Rig.HERO_PARTS - 2
		# With the painted body the batch holds only the gun: skip its
		# draw call entirely while unarmed.
		_rig_batch.visible = _armed or not _rig.use_model


## Progression chunk: change the visible hand gun (SMG / shotgun box
## sizes). Called by main on weapon switch; redraws the pose at once.
func set_weapon_kind(kind: String) -> void:
	weapon_kind = kind
	if _rig_batch != null and _armed:
		_rig.draw_pose(_rig_batch.multimesh, 0, Transform3D.IDENTITY, true, _armed, _gun_dip, weapon_kind)


## Progression chunk: where the shop is (Papa Auto Parts) and how far
## the "SHOP" prompt reaches. The shop action itself is main's.
func set_shop_zone(pos: Vector3, radius: float) -> void:
	_shop_pos = pos
	_shop_radius = radius


func set_shop_callable(callable_fn: Callable) -> void:
	shop_callable = callable_fn


func set_swap_weapon_callable(callable_fn: Callable) -> void:
	swap_weapon_callable = callable_fn


func shop_in_range() -> bool:
	if _shop_radius <= 0.0 or is_in_car:
		return false
	var d := Vector2(global_position.x - _shop_pos.x, global_position.z - _shop_pos.z).length()
	return d <= _shop_radius


## Coordinator-facing: give the player its weapons node (weapons.gd).
## Only used to read the reload state for the visible reload dip.
func set_weapons(w: Node) -> void:
	_weapons = w


## Barrel-tip transform in world space, for the muzzle flash + tracer.
## Only meaningful while armed; the caller checks has_gun first.
func get_muzzle_global() -> Transform3D:
	return global_transform * _rig.muzzle_xform(Transform3D.IDENTITY, _armed, _gun_dip, weapon_kind)


## People chunk: pose the painted body from the rig and move the gun's
## hand point onto the body's real right hand (player-local space, the
## same space draw_pose and muzzle_xform use).
func _pose_model() -> void:
	if _model == null:
		return
	_rig.pose_model(_model, Transform3D.IDENTITY, _armed, _gun_dip)
	if is_inside_tree():
		_rig.hand_origin = global_transform.affine_inverse() * _model.grip_global()


func _build_camera() -> void:
	_cam_arm = SpringArm3D.new()
	_cam_arm.name = "CameraArm"
	_cam_arm.position = Vector3(0, 1.7, 0)
	_cam_arm.spring_length = 6.0
	_cam_arm.margin = 0.5
	_cam_arm.rotation_degrees = Vector3(rad_to_deg(_cam_pitch), 0, 0)
	add_child(_cam_arm)
	_player_cam = Camera3D.new()
	_player_cam.name = "ChaseCamera"
	_player_cam.fov = 65.0
	_player_cam.far = CAM_FAR
	_cam_arm.add_child(_player_cam)
	_cam_yaw = rotation.y
	harden_camera_arm(_cam_arm, [self])


## Camera-clip chunk: turn a chase-camera SpringArm3D into a sphere
## sweep (CAM_SPRING_RADIUS) that ignores the bodies in `exclude` (the
## player capsule, the car being driven). Without the exclusion the
## sphere starts inside the player's own capsule and the sweep pins the
## camera to the head. Same layer mask as before (default 1: terrain,
## buildings, cars), so nothing else about the camera changes. Safe to
## call again: the shape is made once, the exclusions are reset.
static func harden_camera_arm(arm: SpringArm3D, exclude: Array) -> void:
	if arm == null or not is_instance_valid(arm):
		return
	if not (arm.shape is SphereShape3D):
		var sphere := SphereShape3D.new()
		sphere.radius = CAM_SPRING_RADIUS
		arm.shape = sphere
	arm.clear_excluded_objects()
	for b in exclude:
		if b is CollisionObject3D and is_instance_valid(b):
			arm.add_excluded_object((b as CollisionObject3D).get_rid())


## Coordinator-facing: (re)build/return the player chase camera. Call after
## adding the player if the camera was removed, or to force it current.
func setup_camera() -> Camera3D:
	if _player_cam == null:
		_build_camera()
	_player_cam.make_current()
	return _player_cam


func set_joystick(joy: Control) -> void:
	_joystick = joy


func set_camera_stick(stick: Control) -> void:
	_cam_stick = stick


## Debug: current chase-camera yaw / pitch (rad), for the --controls probe.
func debug_cam_yaw() -> float:
	return _cam_yaw


func debug_cam_pitch() -> float:
	return _cam_pitch


## Extra yaw/pitch for the chase camera (right stick, mouse drag).
## Positive yaw turns the camera left, positive pitch looks up.
## Controls-fix chunk: the camera STAYS where it is pointed — there is
## no follow-lerp back behind the player on foot (that 6.0 rad/s snap
## was the "look around doesn't stay in place" bug). Follow/recentre
## lives only while driving (car.gd). Coordinator-only; not wired by default.
func orbit_camera(delta_yaw: float, delta_pitch: float = 0.0) -> void:
	_cam_yaw = wrapf(_cam_yaw + delta_yaw, -PI, PI)
	_cam_pitch = clampf(_cam_pitch + delta_pitch, CAM_PITCH_MIN, CAM_PITCH_MAX)


func set_nearby_car(car: CharacterBody3D) -> void:
	nearby_car = car


## Carjacking chunk: give the player the police-car manager so a
## stopped police car can be jacked, and the jack action itself.
func set_police_cars_manager(mgr: Node) -> void:
	police_cars_manager = mgr


func set_jack_police_callable(callable_fn: Callable) -> void:
	jack_police_callable = callable_fn


## Fresh-run respawn (menu + settings chunk: QUIT TO MENU resets the run).
## Exits the car first if driving, then puts the player back at the spawn
## with the default chase-camera view. Safe to call while paused.
func respawn(pos: Vector3, yaw: float) -> void:
	if is_in_car and car_ref != null and is_instance_valid(car_ref):
		if "speed" in car_ref:
			car_ref.set("speed", 0.0)
		if not exit_car():
			# Last resort (should not happen at speed 0): force the state.
			is_in_car = false
			visible = true
			set_deferred("collision_layer", _saved_layer)
			set_deferred("collision_mask", _saved_mask)
			if _col_shape != null:
				_col_shape.set_deferred("disabled", false)
			car_ref = null
	global_position = pos
	velocity = Vector3.ZERO
	rotation.y = yaw
	_cam_yaw = yaw
	_cam_pitch = CAM_PITCH_BASE
	_car_decay = 0.0
	if _cam_arm != null:
		_cam_arm.rotation.y = 0.0
		_cam_arm.rotation.x = _cam_pitch
	if _player_cam != null:
		_player_cam.make_current()


# ---------------------------------------------------------------- input

## Returns Vector2(x = strafe right, y = forward). Keyboard, joystick and
## the test hook are summed and clamped to length 1.
func _get_input_vector() -> Vector2:
	var v := Vector2.ZERO
	if Input.is_physical_key_pressed(KEY_W) or Input.is_key_pressed(KEY_UP):
		v.y += 1.0
	if Input.is_physical_key_pressed(KEY_S) or Input.is_key_pressed(KEY_DOWN):
		v.y -= 1.0
	if Input.is_physical_key_pressed(KEY_D) or Input.is_key_pressed(KEY_RIGHT):
		v.x += 1.0
	if Input.is_physical_key_pressed(KEY_A) or Input.is_key_pressed(KEY_LEFT):
		v.x -= 1.0
	if _joystick != null and _joystick.has_method("get_move_vector"):
		v += _joystick.get_move_vector()
	if test_move_vector != Vector2.ZERO:
		v = test_move_vector
	if v.length() > 1.0:
		v = v.normalized()
	return v


func _wants_run() -> bool:
	if touch_run:
		return true
	if Input.is_physical_key_pressed(KEY_SHIFT) or Input.is_key_pressed(KEY_SHIFT):
		return true
	if InputMap.has_action("run") and Input.is_action_pressed("run"):
		return true
	return false


func _interact_pressed(event: InputEvent) -> bool:
	if InputMap.has_action("interact") and event.is_action_pressed("interact"):
		return true
	if event is InputEventKey and event.pressed and not event.echo:
		var k := event as InputEventKey
		if k.physical_keycode == KEY_E or k.keycode == KEY_E:
			return true
	return false


func _unhandled_input(event: InputEvent) -> void:
	if _interact_pressed(event):
		toggle_interact()
		get_viewport().set_input_as_handled()
	# Progression chunk: Q cycles the equipped weapon (touch: SWAP button).
	if event is InputEventKey and event.pressed and not event.echo:
		var k := event as InputEventKey
		if k.physical_keycode == KEY_Q or k.keycode == KEY_Q:
			if swap_weapon_callable.is_valid():
				swap_weapon_callable.call()
				get_viewport().set_input_as_handled()


# ---------------------------------------------------------------- car handoff

## Nearest car within INTERACT_RANGE: the coordinator-set nearby_car first,
## otherwise any node in group "cars" (coordinator adds the car to it).
func _car_in_range() -> CharacterBody3D:
	# Progression chunk: an impounded car is not enterable — it sits
	# in the lot until reclaimed at the shop (see shop_in_range).
	if nearby_car != null and is_instance_valid(nearby_car):
		if not bool(nearby_car.get_meta("impounded", false)) \
				and global_position.distance_to(nearby_car.global_position) <= INTERACT_RANGE:
			return nearby_car
	if get_tree() != null:
		var best: CharacterBody3D = null
		var best_d := INTERACT_RANGE
		for n in get_tree().get_nodes_in_group("cars"):
			if n is CharacterBody3D and not bool(n.get_meta("impounded", false)):
				var d: float = global_position.distance_to((n as CharacterBody3D).global_position)
				if d <= best_d:
					best_d = d
					best = n
		return best
	return null


## Carjacking chunk: nearest STOPPED police car within INTERACT_RANGE
## (the manager decides what counts as jackable: stopped, not scattered,
## not already hijacked). Police cars are NOT in group "cars" — a moving
## patrol car must never be enterable — so they are checked separately.
func _police_car_in_range() -> CharacterBody3D:
	if police_cars_manager == null or not is_instance_valid(police_cars_manager):
		return null
	if not police_cars_manager.has_method("jackable_cars"):
		return null
	var best: CharacterBody3D = null
	var best_d := INTERACT_RANGE
	for pc in police_cars_manager.jackable_cars():
		if pc is CharacterBody3D:
			var d: float = global_position.distance_to((pc as CharacterBody3D).global_position)
			if d <= best_d:
				best_d = d
				best = pc
	return best


## The interactable in range, whichever kind is nearer: a group car
## (own car, a parked civilian car, the Repo wagon) or a stopped
## police car. Returns [node_or_null, is_police_car].
func _interactable_in_range() -> Array:
	var car := _car_in_range()
	var pc := _police_car_in_range()
	if car != null and pc != null:
		var dc: float = global_position.distance_to(car.global_position)
		var dp: float = global_position.distance_to(pc.global_position)
		return [pc, true] if dp < dc else [car, false]
	if pc != null:
		return [pc, true]
	return [car, false]


## True if the car in range is an un-stolen parked civilian car
## (carjacking.gd tags them with the parked_civilian meta).
func _is_parked_civilian(car: Node) -> bool:
	return car != null and is_instance_valid(car) and bool(car.get_meta("parked_civilian", false)) \
		and not bool(car.get_meta("stolen", false))


## Prompt for the HUD / touch button. "" means show nothing.
## While driving too fast the prompt tells the player to slow down —
## exit_car() is blocked at >= EXIT_MAX_SPEED, so the prompt must not
## promise an exit that will be refused. Carjacking chunk: an
## un-stolen parked car prompts STEAL, a stopped police car JACK.
func get_interaction_prompt() -> String:
	if is_in_car:
		if car_ref != null and is_instance_valid(car_ref) and "speed" in car_ref:
			if absf(float(car_ref.get("speed"))) >= EXIT_MAX_SPEED:
				return "Slow down to exit car"
		return "Press E / TAP EXIT to exit car"
	var pair := _interactable_in_range()
	var target: Node = pair[0]
	if target == null:
		if shop_in_range():
			return "Press E / TAP SHOP at Papa Auto Parts"
		if _impounded_car_in_range():
			return "Impounded — reclaim it at Papa Auto Parts"
		return ""
	if bool(pair[1]):
		return "Press E / TAP JACK to jack police car"
	if _is_parked_civilian(target):
		return "Press E / TAP STEAL to steal car"
	return "Press E / TAP ENTER to enter car"


## Nearest impounded car within reach (lot car — informational only;
## it cannot be entered, see _car_in_range).
func _impounded_car_in_range() -> bool:
	if get_tree() == null:
		return false
	for n in get_tree().get_nodes_in_group("cars"):
		if n is CharacterBody3D and bool(n.get_meta("impounded", false)):
			if global_position.distance_to((n as CharacterBody3D).global_position) <= INTERACT_RANGE:
				return true
	return false


## Label for the touch ENTER/EXIT button, matching the prompt above.
## main.gd applies it every frame (it also covers the driving case).
func get_interact_label() -> String:
	if is_in_car:
		return "EXIT"
	var pair := _interactable_in_range()
	var target: Node = pair[0]
	if target == null:
		if shop_in_range():
			return "SHOP"
		return "ENTER"
	if bool(pair[1]):
		return "JACK"
	if _is_parked_civilian(target):
		return "STEAL"
	return "ENTER"


## Toggle: exit if driving, else enter the car in range. Touch ENTER/EXIT
## button and the E key both call this. A stopped police car goes
## through the jack callable (main.gd: hijack + wanted), not enter_car.
func toggle_interact() -> bool:
	if is_in_car:
		return exit_car()
	var pair := _interactable_in_range()
	var target: Node = pair[0]
	if target == null:
		# Progression chunk: no car in range — the shop opens instead.
		if shop_in_range() and shop_callable.is_valid():
			shop_callable.call()
			return true
		return false
	if bool(pair[1]):
		if jack_police_callable.is_valid():
			return bool(jack_police_callable.call(target))
		return false
	return enter_car(target as CharacterBody3D)


## Enter the car. Fails (false) if already driving, car is null, or the car
## is further than INTERACT_RANGE away. On success the player is hidden
## and collision-disabled, the car regains physics input, and the car
## camera becomes current.
func enter_car(car: CharacterBody3D) -> bool:
	if is_in_car:
		return false
	if car == null or not is_instance_valid(car):
		return false
	if global_position.distance_to(car.global_position) > INTERACT_RANGE:
		return false
	car_ref = car
	is_in_car = true
	# Hand the car back its input (car.gd reads keys/touch flags directly).
	if "auto_drive" in car:
		car.set("auto_drive", false)
	if "touch_gas" in car:
		car.set("touch_gas", false)
	if "touch_brake" in car:
		car.set("touch_brake", false)
	if "touch_steer" in car:
		car.set("touch_steer", 0.0)
	car.set_physics_process(true)
	# Hide + disable the on-foot body while driving.
	_saved_layer = collision_layer
	_saved_mask = collision_mask
	set_deferred("collision_layer", 0)
	set_deferred("collision_mask", 0)
	if _col_shape != null:
		_col_shape.set_deferred("disabled", true)
	visible = false
	velocity = Vector3.ZERO
	# Switch to the car chase camera (built by main.gd under the car).
	# Camera-clip chunk: every car's arm (main, carjacked, mission and
	# police cars all use the "CameraArm" path) gets the sphere sweep
	# here, so the car files themselves stay untouched.
	harden_camera_arm(car.get_node_or_null("CameraArm") as SpringArm3D, [car, self])
	_car_cam = car.get_node_or_null("CameraArm/ChaseCamera") as Camera3D
	# View-distance chunk: every car's chase camera (main, carjacked,
	# mission and police cars) gets the same far plane (CAM_FAR) here.
	if _car_cam != null:
		_car_cam.far = CAM_FAR
	if _car_cam != null:
		_car_cam.make_current()
	entered_car.emit(car)
	return true


## Pick the first unblocked exit spot: right, left, front, back.
## Cheap — only runs on exit, never per frame. If all four are blocked
## (effectively impossible on an open road) the right side is returned
## as a last resort rather than a zero vector.
func _pick_exit_position(car: CharacterBody3D) -> Vector3:
	var basis: Basis = car.global_transform.basis
	var right: Vector3 = basis.x.normalized()
	var fwd: Vector3 = -basis.z.normalized()
	var candidates: Array[Vector3] = [
		car.global_position + right * EXIT_SIDE_OFFSET,
		car.global_position - right * EXIT_SIDE_OFFSET,
		car.global_position + fwd * EXIT_FRONT_OFFSET,
		car.global_position - fwd * EXIT_FRONT_OFFSET,
	]
	for cand in candidates:
		if not _exit_spot_blocked(cand, car):
			return cand
	return candidates[0]


## True if a player capsule at `pos` would be blocked. Two cheap checks:
## (1) a sphere at capsule height overlapping any collider — catches
## walls, the fire truck, the car itself; (2) a downward ray from above
## the tallest roof — catches being *inside* a hollow building, where a
## centre-point sphere would miss the walls entirely (buildings are
## wall+roof boxes with no floor). Returns false if no physics space is
## available (e.g. called outside a physics step) — the old right-side
## placement is used then, rather than crashing.
func _exit_spot_blocked(pos: Vector3, car: CharacterBody3D) -> bool:
	var space: PhysicsDirectSpaceState3D = get_world_3d().direct_space_state
	if space == null:
		return false
	var ground: float = sample_height(pos.x, pos.z)
	var exclude: Array[RID] = [get_rid()]
	if car != null and is_instance_valid(car):
		exclude.append(car.get_rid())
	# (1) Sphere overlap at capsule centre.
	var sphere := SphereShape3D.new()
	sphere.radius = EXIT_CHECK_RADIUS
	var params := PhysicsShapeQueryParameters3D.new()
	params.shape = sphere
	params.transform = Transform3D(Basis(), Vector3(pos.x, ground + 0.9, pos.z))
	params.collision_mask = 1
	params.exclude = exclude
	var hits: Array = space.intersect_shape(params, 4)
	if not hits.is_empty():
		return true
	# (2) Downward ray from above the roofs: a first hit well above the
	# ground is a roof, i.e. the spot is under / inside a building.
	var ray := PhysicsRayQueryParameters3D.create(
		Vector3(pos.x, ground + 20.0, pos.z),
		Vector3(pos.x, ground - 1.0, pos.z), 1, exclude)
	var hit: Dictionary = space.intersect_ray(ray)
	if hit.is_empty():
		return false
	var hit_y: float = (hit["position"] as Vector3).y
	return hit_y > ground + 1.0


## Exit the car. Places the player on the ground beside the car, shows
## and re-enables the player, switches back to the player camera, and
## disables the car (no input; its speed var decays to 0 over ~0.6 s).
## Fails (false) if not currently driving, or if the car is still moving
## at >= EXIT_MAX_SPEED (2.0 m/s) — exiting at speed is refused and the
## player stays in the car. The exit spot is picked by
## _pick_exit_position(): right side first, then left, front, back,
## skipping spots blocked by a wall/roof, so the player never spawns
## inside a building.
func exit_car() -> bool:
	if not is_in_car or car_ref == null or not is_instance_valid(car_ref):
		return false
	var car := car_ref
	# Safe-exit speed gate: refuse while the car is still moving fast.
	var car_speed := 0.0
	if "speed" in car:
		car_speed = absf(float(car.get("speed")))
	if car_speed >= EXIT_MAX_SPEED:
		return false
	# Park the player beside the car, on sampled ground, at the first
	# unblocked spot (right, left, front, back).
	var exit_pos: Vector3 = _pick_exit_position(car)
	exit_pos.y = sample_height(exit_pos.x, exit_pos.z) + 0.05
	global_position = exit_pos
	rotation.y = car.rotation.y
	_cam_yaw = rotation.y
	velocity = Vector3.ZERO
	# Show + re-enable the on-foot body.
	visible = true
	set_deferred("collision_layer", _saved_layer)
	set_deferred("collision_mask", _saved_mask)
	if _col_shape != null:
		_col_shape.set_deferred("disabled", false)
	# Disable the car: kill its inputs, freeze its physics, decay speed.
	if "auto_drive" in car:
		car.set("auto_drive", false)
	if "touch_gas" in car:
		car.set("touch_gas", false)
	if "touch_brake" in car:
		car.set("touch_brake", false)
	if "touch_steer" in car:
		car.set("touch_steer", 0.0)
	car.set_physics_process(false)
	_car_decay = CAR_DECAY_TIME
	if _player_cam != null:
		_player_cam.make_current()
	is_in_car = false
	nearby_car = car
	car_ref = null
	exited_car.emit(car)
	return true


# ---------------------------------------------------------------- physics

func _physics_process(delta: float) -> void:
	# Car speed decay after exit (car physics is off, so decay the var here).
	if _car_decay > 0.0 and nearby_car != null and is_instance_valid(nearby_car):
		_car_decay -= delta
		if "speed" in nearby_car:
			var s: float = nearby_car.get("speed")
			nearby_car.set("speed", move_toward(s, 0.0, CAR_SPEED_DECAY * delta))
		if _car_decay <= 0.0 and "speed" in nearby_car:
			nearby_car.set("speed", 0.0)

	if is_in_car:
		# Ride along, hidden: stay glued to the car so exit placement is exact.
		if car_ref != null and is_instance_valid(car_ref):
			global_position = car_ref.global_position
		velocity = Vector3.ZERO
		return

	var input_vec := _get_input_vector()
	is_running = _wants_run() and input_vec.length() > 0.1
	var target_speed: float = RUN_SPEED if is_running else WALK_SPEED

	# Camera-relative move direction (forward = camera yaw, -Z).
	var dir := Basis(Vector3.UP, _cam_yaw) * Vector3(input_vec.x, 0, -input_vec.y)
	if dir.length() > 1.0:
		dir = dir.normalized()
	dir.y = 0.0

	var target_h := dir * (target_speed if input_vec.length() > 0.1 else 0.0)
	var hv := Vector3(velocity.x, 0, velocity.z)
	hv = hv.move_toward(target_h, ACCEL * delta)
	velocity.x = hv.x
	velocity.z = hv.z

	if is_on_floor():
		velocity.y = -0.5
	else:
		velocity.y -= GRAVITY * delta
	move_and_slide()

	speed = Vector2(velocity.x, velocity.z).length()

	# Face the move direction; the lean affects the rig only.
	var turn_lean := 0.0
	if speed > 0.5:
		var target_yaw: float = atan2(-dir.x, -dir.z)
		var turn := angle_difference(rotation.y, target_yaw)
		turn_lean = clampf(turn * 0.32, -0.24, 0.24)
		rotation.y = lerp_angle(rotation.y, target_yaw, clampf(TURN_RATE * delta, 0.0, 1.0))
	# Right stick (or a fresh mouse-drag look) drives the camera directly.
	# Stick right = look right (yaw decreases), stick up = look up
	# (pitch increases). Movement stays camera-relative. The camera
	# STAYS where pointed: no follow-lerp (controls-fix chunk).
	var look := Vector2.ZERO
	if _cam_stick != null and _cam_stick.has_method("get_look_vector"):
		look = _cam_stick.get_look_vector()
	if look.length() > 0.05:
		var lx: float = look.x * (-1.0 if invert_look_x else 1.0)
		var ly: float = look.y * (-1.0 if invert_look_y else 1.0)
		_cam_yaw = wrapf(_cam_yaw - lx * look_yaw_rate * delta, -PI, PI)
		_cam_pitch = clampf(_cam_pitch + ly * look_pitch_rate * delta, CAM_PITCH_MIN, CAM_PITCH_MAX)
	if _cam_arm != null:
		_cam_arm.rotation.y = wrapf(_cam_yaw - rotation.y, -PI, PI)
		_cam_arm.rotation.x = _cam_pitch

	var grounded_speed := speed if is_on_floor() else 0.0
	# Reload dip: the gun drops + tilts while the weapon reloads, then
	# comes back up. Driven by the real reload state (sin over the
	# 0..1 reload progress), eased so it never snaps.
	var dip_target := 0.0
	if _weapons != null and bool(_weapons.get("is_reloading")):
		var frac: float = clampf(float(_weapons.call("reload_fraction")), 0.0, 1.0)
		dip_target = sin(frac * PI)
	_gun_dip = lerpf(_gun_dip, dip_target, minf(10.0 * delta, 1.0))
	_rig.animate(delta, grounded_speed, is_running and grounded_speed > 0.3, false, turn_lean)
	_pose_model()
	_rig.draw_pose(_rig_batch.multimesh, 0, Transform3D.IDENTITY, true, _armed, _gun_dip, weapon_kind)
	if not _rig.use_model:
		_rig.draw_eyes(_eye_batch.multimesh, 0, Transform3D.IDENTITY)

	# Safety net: never fall through the world (e.g. a hole in the terrain
	# collision mesh). Only fires when well below sampled ground while airborne.
	if terrain_safety_net and not is_on_floor():
		var ground: float = sample_height(global_position.x, global_position.z)
		if global_position.y < ground - 1.0:
			global_position.y = ground + 0.05
			velocity.y = 0.0

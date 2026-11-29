extends RefCounted
## KayKit car visuals for the Malvern crime game (graphics chunk 2).
## Replaces the procedural car body + box wheels with a KayKit car model
## (shared citybits atlas, 1 material) while keeping the arcade
## CharacterBody3D physics and all car behaviour untouched.
## KayKit cars face +Z; the game car faces -Z, so the body is yawed 180
## degrees. Wheels are reparented to pivots under the car root, so the
## existing pivot.rotate_x spin code keeps working with the same sign.
## The KayKit model's wheels sit 0.061 below its origin (their bottoms
## are at y=-0.061), so the body is lifted +0.061 model units (x4.5 scale
## = +0.275 m) and the wheel pivots sit at tyre-radius height
## (0.072 x 4.5 = 0.324 m), so the tyres touch the ground.

const CAR_SCALE := 4.5
const BODY_Y := 0.061        # model units; x4.5 = +0.275 m
const WHEEL_Y := 0.324       # tyre radius (0.072 x 4.5)
const WHEEL_X := 0.792       # 0.176 x 4.5
const WHEEL_Z_FRONT := -1.103  # -0.245 x 4.5 (model front is +Z)
const WHEEL_Z_REAR := 1.152    # +0.256 x 4.5


## Instance a KayKit car scene under `parent`, returning the 4 wheel
## pivots (in front_left, front_right, rear_left, rear_right order).
static func add_kaykit_car(parent: Node3D, scene_path: String) -> Array[Node3D]:
	var pivots: Array[Node3D] = []
	var scene: PackedScene = load(scene_path)
	if scene == null:
		push_error("KayKit car scene missing: " + scene_path)
		return pivots
	var inst: Node = scene.instantiate()
	var body: MeshInstance3D = null
	for child in inst.get_children():
		if child is MeshInstance3D and "wheel" not in child.name:
			body = child
	if body == null:
		push_error("KayKit car has no body mesh: " + scene_path)
		inst.queue_free()
		return pivots
	# The wheels are children of the body node in the glTF scene, not
	# of the scene root — collect them from the body.
	var wheels: Dictionary = {}
	for child in body.get_children():
		if child is MeshInstance3D and "wheel" in child.name:
			wheels[child.name] = child
	# Body: yaw 180 (KayKit faces +Z, the game car faces -Z), lifted so
	# the wheel bottoms touch the ground.
	var wrap := Node3D.new()
	wrap.name = "KayKitBody"
	wrap.scale = Vector3.ONE * CAR_SCALE
	parent.add_child(wrap)
	inst.remove_child(body)
	body.owner = null
	wrap.add_child(body)
	body.rotation.y = PI
	body.position = Vector3(0, BODY_Y, 0)
	# Wheels: reparent to pivots under the car root at the mirrored
	# KayKit positions (front = -Z in car space).
	var spots := {
		"front_left": Vector3(-WHEEL_X, WHEEL_Y, WHEEL_Z_FRONT),
		"front_right": Vector3(WHEEL_X, WHEEL_Y, WHEEL_Z_FRONT),
		"rear_left": Vector3(-WHEEL_X, WHEEL_Y, WHEEL_Z_REAR),
		"rear_right": Vector3(WHEEL_X, WHEEL_Y, WHEEL_Z_REAR),
	}
	for key in spots:
		var wheel: MeshInstance3D = null
		for nm in wheels:
			if key in nm:
				wheel = wheels[nm]
				break
		if wheel == null:
			push_error("KayKit car missing wheel: " + key)
			continue
		var pivot := Node3D.new()
		pivot.name = "WheelPivot_" + key
		pivot.position = spots[key]
		parent.add_child(pivot)
		body.remove_child(wheel)
		wheel.owner = null
		pivot.add_child(wheel)
		wheel.position = Vector3.ZERO
		wheel.scale = Vector3.ONE * CAR_SCALE
		pivots.append(pivot)
	inst.queue_free()
	return pivots

extends Node3D
## PS2-era (GTA III style) person for the near crowd, the player and cops.
## Body: the free CC0 MakeHuman base mesh, decimated to ~3,100 tris with a
## 23-bone skeleton, shoe-shaped feet, hair volume and (cops) a cap brim.
## Look: ONE painted 512x512 outfit texture, matte (roughness 1).
## Cost: 1 draw call per visible person. Far people stay on the shared box
## batch (character_rig.gd) — see pedestrians.gd NEAR_MODELS.
## Posed every frame by character_rig.gd pose_model(), from the same walk
## numbers the boxes use, so a person moves the same at any distance.
## Built by tools/people/build_bodies.py + paint_outfits.py (free tools).
## Loaded by preload (project pattern), not class_name.

const DIR := "res://assets/people/"
## Outfit -> body mesh. Texture is DIR + outfit + ".png".
const OUTFIT_BODY := {
	"hero": "male",
	"townie_tee": "male",
	"flannel": "male_heavy",
	"hivis": "male",
	"polo": "male",
	"old_timer": "male_heavy",
	"woman_casual": "female",
	"woman_cardigan": "female",
	"woman_red": "female",
	"patrol": "male_cap",
	"deputy": "male_heavy_cap",
}
## Head-top height the male bodies were built at. The rig's standard
## person is 1.8 m tall, so every body is scaled by 1.8 / this (women
## stay ~8% shorter, as built).
const MODEL_HEIGHT := 1.737
## Arms hang at the sides (the source body is in an A-pose).
const ARM_DOWN_L := Vector3(-0.09, -1.0, 0.02)
const ARM_DOWN_R := Vector3(0.09, -1.0, 0.02)
## Thighs turn in a little so the feet sit under the hips (source stance is wide).
const LEG_IN := 0.075
## Forearm twist so the palms face the thighs (source palms face forward).
const PALM_TWIST := 1.25

static var _scenes: Dictionary = {}
static var _materials: Dictionary = {}

var outfit := ""
var body := ""
var _skel: Skeleton3D = null
var _mesh: MeshInstance3D = null
var _thigh_l := -1
var _thigh_r := -1
var _calf_l := -1
var _calf_r := -1
var _uarm_l := -1
var _uarm_r := -1
var _larm_l := -1
var _larm_r := -1
var _hand_r := -1
var _down_l := Quaternion.IDENTITY
var _down_r := Quaternion.IDENTITY
var _twist_l := Quaternion.IDENTITY
var _twist_r := Quaternion.IDENTITY


## Swap the outfit (and body mesh if the outfit needs another one).
## Same outfit again is a no-op, so the crowd pool can call it freely.
func set_outfit(outfit_name: String) -> void:
	if outfit_name == outfit and _skel != null:
		return
	var want: String = OUTFIT_BODY.get(outfit_name, "male")
	if want != body or _skel == null:
		for child in get_children():
			remove_child(child)
			child.free()
		var inst: Node3D = _scene(want).instantiate() as Node3D
		inst.scale = Vector3.ONE * (1.8 / MODEL_HEIGHT)
		add_child(inst)
		_skel = inst.find_children("*", "Skeleton3D", true, false)[0] as Skeleton3D
		_mesh = inst.find_children("*", "MeshInstance3D", true, false)[0] as MeshInstance3D
		_mesh.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		_cache_bones()
		body = want
	outfit = outfit_name
	_mesh.set_surface_override_material(0, _material(outfit_name))


## Limb angles in radians, same sign rules as the box rig's _limb():
## positive leg/arm pitch = forward, knee/elbow = bend amount,
## roll_r = the armed right arm's outward roll (box rig uses 0.32).
func set_limbs(leg_l: float, leg_r: float, knee_l: float, knee_r: float,
		arm_l: float, arm_r: float, roll_r: float, elbow_l: float, elbow_r: float) -> void:
	if _skel == null:
		return
	_skel.set_bone_pose_rotation(_thigh_l, Quaternion(Vector3.RIGHT, leg_l) * Quaternion(Vector3.BACK, LEG_IN))
	_skel.set_bone_pose_rotation(_thigh_r, Quaternion(Vector3.RIGHT, leg_r) * Quaternion(Vector3.BACK, -LEG_IN))
	_skel.set_bone_pose_rotation(_calf_l, Quaternion(Vector3.RIGHT, -knee_l))
	_skel.set_bone_pose_rotation(_calf_r, Quaternion(Vector3.RIGHT, -knee_r))
	_skel.set_bone_pose_rotation(_uarm_l, Quaternion(Vector3.RIGHT, arm_l) * _down_l)
	_skel.set_bone_pose_rotation(_uarm_r,
		Quaternion(Vector3.BACK, roll_r) * Quaternion(Vector3.RIGHT, arm_r) * _down_r)
	_skel.set_bone_pose_rotation(_larm_l, Quaternion(Vector3.RIGHT, elbow_l) * _twist_l)
	_skel.set_bone_pose_rotation(_larm_r, Quaternion(Vector3.RIGHT, elbow_r) * _twist_r)


## Right-hand grip point (palm centre) in world space. The held gun box
## (character_rig.gd use_hand_origin) is moved here so it sits in the
## body's real hand instead of the old box hand.
func grip_global() -> Vector3:
	if _skel == null:
		return global_position
	var wrist := _skel.get_bone_global_pose(_hand_r).origin
	var elbow := _skel.get_bone_global_pose(_larm_r).origin
	var local := wrist + (wrist - elbow).normalized() * 0.075
	return _skel.global_transform * local


func _cache_bones() -> void:
	_thigh_l = _skel.find_bone("thigh_l")
	_thigh_r = _skel.find_bone("thigh_r")
	_calf_l = _skel.find_bone("calf_l")
	_calf_r = _skel.find_bone("calf_r")
	_uarm_l = _skel.find_bone("upperarm_l")
	_uarm_r = _skel.find_bone("upperarm_r")
	_larm_l = _skel.find_bone("lowerarm_l")
	_larm_r = _skel.find_bone("lowerarm_r")
	_hand_r = _skel.find_bone("hand_r")
	# Bone rests carry no rotation (built that way), so the elbow's rest
	# offset IS the upper arm's direction in the shoulder's frame.
	var dir_l := _skel.get_bone_rest(_larm_l).origin.normalized()
	var dir_r := _skel.get_bone_rest(_larm_r).origin.normalized()
	_down_l = Quaternion(dir_l, ARM_DOWN_L.normalized())
	_down_r = Quaternion(dir_r, ARM_DOWN_R.normalized())
	# The source forearms angle further out than the upper arms; turn each
	# forearm so the whole arm hangs straight, then twist the palm inward.
	var fore_l := _skel.get_bone_rest(_skel.find_bone("hand_l")).origin.normalized()
	var fore_r := _skel.get_bone_rest(_hand_r).origin.normalized()
	var fix_l := Quaternion(fore_l, _down_l.inverse() * ARM_DOWN_L.normalized())
	var fix_r := Quaternion(fore_r, _down_r.inverse() * ARM_DOWN_R.normalized())
	_twist_l = fix_l * Quaternion(fore_l, PALM_TWIST)
	_twist_r = fix_r * Quaternion(fore_r, -PALM_TWIST)


static func _scene(body_name: String) -> PackedScene:
	if not _scenes.has(body_name):
		_scenes[body_name] = load(DIR + body_name + ".glb") as PackedScene
	return _scenes[body_name]


static func _material(outfit_name: String) -> StandardMaterial3D:
	if not _materials.has(outfit_name):
		var mat := StandardMaterial3D.new()
		mat.albedo_texture = load(DIR + outfit_name + ".png") as Texture2D
		mat.roughness = 1.0
		mat.metallic_specular = 0.15
		mat.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
		_materials[outfit_name] = mat
	return _materials[outfit_name]

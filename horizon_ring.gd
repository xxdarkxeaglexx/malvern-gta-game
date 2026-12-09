extends Node3D
## Horizon ring for Hot Railed!!! (graphics plan change 3).
## A thin band of far Ouachita ridges with pine tops, painted all the way
## round the player just inside the camera's far plane, so the haze ends
## in hills instead of empty mist. One ArrayMesh, one unshaded shader:
## 1 draw call, no texture, no light, no shadow, no collision.
## The ring follows the active camera every frame and takes its colour
## from the haze (fog) colour, so it shifts with the day/night cycle.
## Godot 4.3, gl_compatibility, decoration only.

const RADIUS := 430.0  # m; the chase cameras stop drawing at 450 m (player.gd CAM_FAR)
const SEGMENTS := 240  # 1.5 degrees per segment
const BASE_DROP := 60.0  # m below the camera: the band always reaches below the horizon line
const RIDGE_MIN := 5.0  # m above the camera height, lowest ridge
const RIDGE_MAX := 24.0  # m above the camera height, highest ridge
const PINE_HEIGHT := 3.5  # m, a pine-top tooth on the ridge line
const RIDGE_TINT := Color(0.30, 0.38, 0.42)  # far blue-green hills
const RIDGE_MIX := 0.35  # how far the ridge moves from the haze colour to the tint
const NIGHT_DIM := 0.6  # the ridge tint darkens this much at full night

const SHADER_CODE := """
shader_type spatial;
render_mode unshaded, cull_disabled, fog_disabled, shadows_disabled;

uniform vec3 haze_color : source_color = vec3(0.6, 0.6, 0.6);
uniform vec3 ridge_color : source_color = vec3(0.3, 0.38, 0.42);

void fragment() {
	// COLOR.r: 0 at the bottom of the band (pure haze), 1 on the ridge.
	ALBEDO = mix(haze_color, ridge_color, COLOR.r);
}
"""

var _env: Environment = null
var _day_night: Node = null
var _mat: ShaderMaterial = null
var _mesh_instance: MeshInstance3D = null


func setup(env: Environment, day_night: Node) -> void:
	_env = env
	_day_night = day_night
	_build()


func _ridge_height(angle: float) -> float:
	## Rolling ridge line from a few fixed sine waves: the same hills every
	## run, higher toward the south and west like the real foothills.
	var h := 0.5
	h += 0.22 * sin(angle * 3.0 + 0.7)
	h += 0.14 * sin(angle * 7.0 + 2.1)
	h += 0.08 * sin(angle * 13.0 + 4.3)
	# Ring point = (cos a, sin a) on (x, z). North is -Z, so south is
	# sin(a) > 0 and west is cos(a) < 0: lift the south-west side.
	h += 0.07 * (sin(angle) - cos(angle))
	return lerpf(RIDGE_MIN, RIDGE_MAX, clampf(h, 0.0, 1.0))


func _build() -> void:
	var verts := PackedVector3Array()
	var colors := PackedColorArray()
	var indices := PackedInt32Array()
	var tops: Array[float] = []
	for i in SEGMENTS + 1:
		var a: float = TAU * float(i) / float(SEGMENTS)
		var top := _ridge_height(a)
		tops.append(top)
		var dir := Vector3(cos(a), 0.0, sin(a))
		verts.append(dir * RADIUS + Vector3(0.0, -BASE_DROP, 0.0))
		colors.append(Color(0.0, 0.0, 0.0))
		verts.append(dir * RADIUS + Vector3(0.0, top, 0.0))
		colors.append(Color(1.0, 1.0, 1.0))
	for i in SEGMENTS:
		var b0 := i * 2
		indices.append_array(PackedInt32Array([b0, b0 + 1, b0 + 2, b0 + 2, b0 + 1, b0 + 3]))
	# Pine tops: a small tooth on most segments, skipped in a few gaps so
	# the line reads as forest with clearings, not a saw blade.
	for i in SEGMENTS:
		if (i * 7) % 11 < 2:
			continue
		var a0: float = TAU * float(i) / float(SEGMENTS)
		var a1: float = TAU * float(i + 1) / float(SEGMENTS)
		var am := (a0 + a1) * 0.5
		var t0: float = tops[i]
		var t1: float = tops[i + 1]
		var tall := PINE_HEIGHT * (0.7 + 0.6 * fposmod(float(i) * 0.618, 1.0))
		var s := verts.size()
		verts.append(Vector3(cos(a0), 0.0, sin(a0)) * RADIUS + Vector3(0.0, t0 - 0.3, 0.0))
		verts.append(Vector3(cos(am), 0.0, sin(am)) * RADIUS + Vector3(0.0, (t0 + t1) * 0.5 + tall, 0.0))
		verts.append(Vector3(cos(a1), 0.0, sin(a1)) * RADIUS + Vector3(0.0, t1 - 0.3, 0.0))
		colors.append_array(PackedColorArray([Color.WHITE, Color.WHITE, Color.WHITE]))
		indices.append_array(PackedInt32Array([s, s + 1, s + 2]))

	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_COLOR] = colors
	arrays[Mesh.ARRAY_INDEX] = indices
	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)

	var shader := Shader.new()
	shader.code = SHADER_CODE
	_mat = ShaderMaterial.new()
	_mat.shader = shader

	_mesh_instance = MeshInstance3D.new()
	_mesh_instance.name = "HorizonRingMesh"
	_mesh_instance.mesh = mesh
	_mesh_instance.material_override = _mat
	_mesh_instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_mesh_instance)
	_update_colors()
	print("HorizonRing: verts=%d tris=%d radius=%.0f" % [verts.size(), int(indices.size() / 3.0), RADIUS])


func _update_colors() -> void:
	if _mat == null or _env == null:
		return
	var haze: Color = _env.fog_light_color
	var dark := 0.0
	if _day_night != null:
		dark = float(_day_night.get("darkness"))
	var tint := RIDGE_TINT * (1.0 - NIGHT_DIM * dark)
	tint.a = 1.0
	_mat.set_shader_parameter("haze_color", haze)
	_mat.set_shader_parameter("ridge_color", haze.lerp(tint, RIDGE_MIX))


func _process(_delta: float) -> void:
	var cam := get_viewport().get_camera_3d()
	if cam != null:
		global_position = cam.global_position
	_update_colors()

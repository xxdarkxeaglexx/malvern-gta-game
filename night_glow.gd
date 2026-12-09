extends Node3D
## Night glow for Hot Railed!!! (graphics plan change 6 + Shane's ask for
## light that spills and reflects at night).
## Three merged meshes, all faked, no real lights and no shadows:
##   1. NeonTubes: a thin neon frame around each of the 20 fake-name signs
##      (unshaded, 1 draw).
##   2. NeonGlow: a soft halo on the wall round each sign plus a coloured
##      spill on the ground in front of it (additive, 1 draw).
##   3. StreetGlints: wet-road style light streaks that always run from
##      the light toward the camera: amber under the 10 cobra-head lamps,
##      neon colour under each sign (additive shader, 1 draw).
## All three are hidden by day (0 draw calls) and fade in with darkness,
## in step with the street lamps. Godot 4.3, gl_compatibility.

const ArtMeshBuilder = preload("res://art_mesh.gd")
const FakeSigns = preload("res://fake_signs.gd")
const StreetLights = preload("res://streetlights.gd")

# Hot Railed!!! emblem colours: purple leads, with pink and teal.
const NEON_PURPLE := Color(0.70, 0.25, 1.00)
const NEON_PINK := Color(1.00, 0.25, 0.70)
const NEON_TEAL := Color(0.15, 0.95, 0.95)
const NEON_CYCLE := [NEON_PURPLE, NEON_PINK, NEON_PURPLE, NEON_TEAL]
const LAMP_AMBER := Color(1.0, 0.72, 0.38)

const TUBE_THICK := 0.09  # m, neon tube width
const TUBE_GAP := 0.18  # m, tube frame sits this far outside the sign band
const HALO_PAD := 2.2  # m, wall halo reaches this far past the band
const HALO_STRENGTH := 0.55
const SPILL_SIZE := 9.0  # m across, ground spill in front of a sign
const SPILL_OUT := 3.5  # m, spill centre in front of the wall
const SPILL_STRENGTH := 0.45
const SPILL_LIFT := 0.26  # m over the terrain (sidewalks sit at +0.20)
const GLINT_LIFT := 0.30  # m over the terrain at the glint centre
const LAMP_GLINT_LEN := 12.0
const LAMP_GLINT_WIDTH := 2.0
const SIGN_GLINT_LEN := 7.0
const SIGN_GLINT_WIDTH := 1.8
const FADE_NEAR := 120.0  # m, glow starts to fade with distance
const FADE_FAR := 260.0  # m, glow gone (fog has the rest)

const GLOW_SHADER := """
shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, fog_disabled, shadows_disabled;

uniform float glow = 0.0;
uniform float fade_near = 120.0;
uniform float fade_far = 260.0;

varying float v_fade;

void vertex() {
	vec3 world = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	float dist = distance(world, CAMERA_POSITION_WORLD);
	v_fade = 1.0 - smoothstep(fade_near, fade_far, dist);
}

void fragment() {
	ALBEDO = COLOR.rgb * COLOR.a * glow * v_fade;
}
"""

const GLINT_SHADER := """
shader_type spatial;
render_mode unshaded, blend_add, depth_draw_never, cull_disabled, fog_disabled, shadows_disabled;

uniform float glow = 0.0;
uniform float fade_near = 120.0;
uniform float fade_far = 260.0;

varying float v_fade;

void vertex() {
	// Every corner of a glint is stored at the glint centre; UV holds the
	// corner (x: -1..1 across, y: 0..1 along) and UV2 the length and width.
	vec3 centre = VERTEX;
	vec2 to_cam = CAMERA_POSITION_WORLD.xz - centre.xz;
	float d = length(to_cam);
	vec2 along = d > 0.01 ? to_cam / d : vec2(0.0, 1.0);
	vec2 across = vec2(-along.y, along.x);
	float len = min(UV2.x, d * 0.8);
	VERTEX.xz = centre.xz + across * UV.x * UV2.y * 0.5 + along * UV.y * len;
	v_fade = 1.0 - smoothstep(fade_near, fade_far, d);
}

void fragment() {
	float side = 1.0 - abs(UV.x);
	float tail = 1.0 - UV.y;
	float shape = side * (0.35 + 0.65 * tail);
	ALBEDO = COLOR.rgb * COLOR.a * shape * glow * v_fade;
}
"""

var _sample_height: Callable
var _tube_mat: StandardMaterial3D = null
var _glow_mat: ShaderMaterial = null
var _glint_mat: ShaderMaterial = null
var _tubes: MeshInstance3D = null
var _glow: MeshInstance3D = null
var _glints: MeshInstance3D = null
var _glint_verts := PackedVector3Array()
var _glint_uvs := PackedVector2Array()
var _glint_uv2s := PackedVector2Array()
var _glint_colors := PackedColorArray()
var _glint_index := PackedInt32Array()


func setup(sample_height: Callable) -> void:
	_sample_height = sample_height
	_build()
	set_darkness(0.0)


func _ground_y(x: float, z: float) -> float:
	if _sample_height.is_valid():
		return float(_sample_height.call(x, z))
	return 0.0


func set_darkness(d: float) -> void:
	## Same ramp as the lamp faces in streetlights.gd: nothing by day,
	## full glow at night.
	var glow := clampf((d - 0.35) / 0.65, 0.0, 1.0)
	var on := glow > 0.01
	for mi in [_tubes, _glow, _glints]:
		if mi != null:
			(mi as MeshInstance3D).visible = on
	if _tube_mat != null:
		var g := 0.35 + glow * 1.15
		_tube_mat.albedo_color = Color(g, g, g, 1.0)
	if _glow_mat != null:
		_glow_mat.set_shader_parameter("glow", glow)
	if _glint_mat != null:
		_glint_mat.set_shader_parameter("glow", glow)


func is_on() -> bool:
	return _tubes != null and _tubes.visible


func _sign_size(entry: Array) -> Vector2:
	## Same band size as fake_signs.gd _add_sign().
	var lines: Array = entry[6]
	var pixel_size: float = entry[7]
	var max_line_len := 0
	for line in lines:
		max_line_len = maxi(max_line_len, String(line).length())
	var text_w := 0.55 * 64.0 * float(max_line_len) * pixel_size
	var text_h := float(lines.size()) * 64.0 * pixel_size * 1.2
	return Vector2(text_w + 1.0, text_h + 0.5)


func _build() -> void:
	var tubes := ArtMeshBuilder.new()
	var glow := ArtMeshBuilder.new()
	for i in FakeSigns.SIGNS.size():
		var entry: Array = FakeSigns.SIGNS[i]
		var neon: Color = NEON_CYCLE[i % NEON_CYCLE.size()]
		_add_sign_glow(tubes, glow, entry, neon)
	for lamp in StreetLights.LAMPS:
		var x: float = lamp[0]
		var z: float = lamp[1]
		var yaw: float = lamp[2]
		var dir := Vector3(-sin(yaw), 0.0, -cos(yaw))  # toward the road, as in streetlights.gd
		var p := Vector3(x, 0.0, z) + dir * 1.7
		_add_glint(p, LAMP_GLINT_LEN, LAMP_GLINT_WIDTH, Color(LAMP_AMBER.r, LAMP_AMBER.g, LAMP_AMBER.b, 0.9))

	_tube_mat = StandardMaterial3D.new()
	_tube_mat.vertex_color_use_as_albedo = true
	_tube_mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_tubes = MeshInstance3D.new()
	_tubes.name = "NeonTubes"
	_tubes.mesh = tubes.build()
	_tubes.material_override = _tube_mat
	_tubes.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_tubes)

	_glow_mat = ShaderMaterial.new()
	_glow_mat.shader = _make_shader(GLOW_SHADER)
	_glow_mat.set_shader_parameter("fade_near", FADE_NEAR)
	_glow_mat.set_shader_parameter("fade_far", FADE_FAR)
	_glow = MeshInstance3D.new()
	_glow.name = "NeonGlow"
	_glow.mesh = glow.build()
	_glow.material_override = _glow_mat
	_glow.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_glow)

	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = _glint_verts
	arrays[Mesh.ARRAY_TEX_UV] = _glint_uvs
	arrays[Mesh.ARRAY_TEX_UV2] = _glint_uv2s
	arrays[Mesh.ARRAY_COLOR] = _glint_colors
	arrays[Mesh.ARRAY_INDEX] = _glint_index
	var glint_mesh := ArrayMesh.new()
	glint_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	# The shader moves the corners toward the camera at draw time, so the
	# stored box is a point per glint: widen it so culling never drops one.
	glint_mesh.custom_aabb = AABB(Vector3(-3000.0, -100.0, -3000.0), Vector3(6000.0, 300.0, 6000.0))
	_glint_mat = ShaderMaterial.new()
	_glint_mat.shader = _make_shader(GLINT_SHADER)
	_glint_mat.set_shader_parameter("fade_near", FADE_NEAR)
	_glint_mat.set_shader_parameter("fade_far", FADE_FAR)
	_glints = MeshInstance3D.new()
	_glints.name = "StreetGlints"
	_glints.mesh = glint_mesh
	_glints.material_override = _glint_mat
	_glints.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_glints)
	print("NightGlow: signs=%d tube_tris=%d glow_tris=%d glints=%d" % [
		FakeSigns.SIGNS.size(), tubes.tri_count(), glow.tri_count(), int(_glint_index.size() / 6.0)])


func _make_shader(code: String) -> Shader:
	var shader := Shader.new()
	shader.code = code
	return shader


func _add_sign_glow(tubes: ArtMeshBuilder, glow: ArtMeshBuilder, entry: Array, neon: Color) -> void:
	var osm: int = entry[0]
	var x: float = entry[2]
	var z: float = entry[3]
	var yaw: float = entry[4]
	var gy := _ground_y(x, z)
	var height := 9.0 if osm in FakeSigns.TALL_OSM else 6.0
	var centre := Vector3(x, gy + height - 1.4, z)
	var size := _sign_size(entry)
	var facing := Vector3(sin(yaw), 0.0, cos(yaw))
	var right := Vector3(cos(yaw), 0.0, -sin(yaw))
	var up := Vector3.UP
	# 1. Neon tube frame, just in front of the band (band is 0.1 m deep).
	var front := centre + facing * 0.09
	var hw := size.x * 0.5 + TUBE_GAP
	var hh := size.y * 0.5 + TUBE_GAP
	var t := TUBE_THICK
	_tube_bar(tubes, front + up * hh, right, hw + t, t, up, neon)
	_tube_bar(tubes, front - up * hh, right, hw + t, t, up, neon)
	_tube_bar(tubes, front + right * hw, up, hh, t, right, neon)
	_tube_bar(tubes, front - right * hw, up, hh, t, right, neon)
	# 2a. Wall halo: a fan from the bright sign centre to a dark rim.
	var halo_c := centre + facing * 0.12
	var rim_w := size.x * 0.5 + HALO_PAD
	var rim_h := size.y * 0.5 + HALO_PAD
	var inner := Color(neon.r, neon.g, neon.b, HALO_STRENGTH)
	var outer := Color(neon.r, neon.g, neon.b, 0.0)
	var rim: Array[Vector3] = []
	var steps := 16
	for k in steps:
		var a := TAU * float(k) / float(steps)
		rim.append(halo_c + right * cos(a) * rim_w + up * sin(a) * rim_h)
	for k in steps:
		var a0: Vector3 = rim[k]
		var a1: Vector3 = rim[(k + 1) % steps]
		_add_colored_triangle(glow, halo_c, a0, a1, inner, outer, outer)
	# 2b. Ground spill in front of the sign: terrain-following grid, bright
	# in the middle, gone at the edge.
	var spill_c := Vector3(x, gy, z) + facing * SPILL_OUT
	var n := 5
	var heights := PackedFloat32Array()
	for iz in n:
		for ix in n:
			var px := spill_c.x + (float(ix) / 4.0 - 0.5) * SPILL_SIZE
			var pz := spill_c.z + (float(iz) / 4.0 - 0.5) * SPILL_SIZE
			heights.append(_ground_y(px, pz) + SPILL_LIFT - gy)
	glow.add_grid_patch(Vector3(spill_c.x, gy, spill_c.z), Vector2(SPILL_SIZE, SPILL_SIZE), 4, heights,
		Color(neon.r, neon.g, neon.b, SPILL_STRENGTH), Color(neon.r, neon.g, neon.b, 0.0))
	# 3. Neon glint on the street, starting at the foot of the wall.
	_add_glint(Vector3(x, 0.0, z) + facing * 1.5, SIGN_GLINT_LEN, SIGN_GLINT_WIDTH,
		Color(neon.r, neon.g, neon.b, 0.7))


func _tube_bar(b: ArtMeshBuilder, mid: Vector3, axis: Vector3, half_len: float,
		thick: float, side: Vector3, color: Color) -> void:
	## A flat neon strip: half_len along `axis`, `thick` wide along `side`.
	var a := mid - axis * half_len - side * thick * 0.5
	var c := mid + axis * half_len - side * thick * 0.5
	var d := mid + axis * half_len + side * thick * 0.5
	var e := mid - axis * half_len + side * thick * 0.5
	b.add_quad(a, c, d, e, color)


func _add_colored_triangle(b: ArtMeshBuilder, p0: Vector3, p1: Vector3, p2: Vector3,
		c0: Color, c1: Color, c2: Color) -> void:
	## Per-corner colours (the builder's add_triangle takes one colour).
	b.call("_tri_up", p0, p1, p2, c0, c1, c2)


func _add_glint(p: Vector3, length: float, width: float, color: Color) -> void:
	var centre := Vector3(p.x, _ground_y(p.x, p.z) + GLINT_LIFT, p.z)
	var s := _glint_verts.size()
	var corners := [Vector2(-1.0, 0.0), Vector2(1.0, 0.0), Vector2(1.0, 1.0), Vector2(-1.0, 1.0)]
	for c in corners:
		_glint_verts.append(centre)
		_glint_uvs.append(c)
		_glint_uv2s.append(Vector2(length, width))
		_glint_colors.append(color)
	_glint_index.append_array(PackedInt32Array([s, s + 1, s + 2, s, s + 2, s + 3]))

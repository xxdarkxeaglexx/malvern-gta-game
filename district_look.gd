extends RefCounted
## District look (graphics overhaul, step 1: districts and buildings).
##
## Gives each part of Malvern its own building colours, with NO new
## meshes, NO new lights and NO new draw calls. The building chunks keep
## their mesh; only their material is swapped for ONE shared shader that
## reads the same citybits atlas and the same vertex colours, then
## tints the walls by where the building stands:
##   Downtown (around the courthouse): warm red brick.
##   East industrial (Perla side, brick plants): dusty clay and rust,
##   a little sooty.
##   North strip (highway side): pale teal concrete, motel / truck-stop
##   look.
##   South and west (foothills): faded pastel houses (yellow, mint,
##   sky blue, blended by a slow noise so streets differ).
## District edges blend over ~150 m, so there is never a hard seam.
## A slow world-space noise varies brightness and hue a little, so a
## block does not look like one flat paint job.
## Windows (the dark blue vertex colour) and roofs are left alone, so
## glass still reads as glass from the street.
##
## Draw cost: 0 new draws. Same 11 chunks, same 1 material per chunk
## (now one shared ShaderMaterial instead of the imported one).

const COURTHOUSE_XZ := Vector2(-259.46, -84.09)  # same spot as main.gd COURTHOUSE_POS

const SHADER_CODE := """
shader_type spatial;
render_mode blend_mix, depth_draw_opaque, cull_back, diffuse_lambert, specular_disabled;

uniform sampler2D albedo_tex : source_color, filter_linear_mipmap, repeat_enable;
uniform vec2 downtown_center = vec2(-259.46, -84.09);
uniform float downtown_inner = 300.0;
uniform float downtown_outer = 450.0;
uniform float east_start = 650.0;
uniform float east_full = 800.0;
uniform float north_start = 650.0;
uniform float north_full = 800.0;
uniform vec3 tint_downtown : source_color = vec3(0.80, 0.42, 0.32);
uniform vec3 tint_east : source_color = vec3(0.70, 0.50, 0.34);
uniform vec3 tint_north : source_color = vec3(0.70, 0.86, 0.86);
uniform vec3 tint_suburb_a : source_color = vec3(0.98, 0.88, 0.58);
uniform vec3 tint_suburb_b : source_color = vec3(0.66, 0.88, 0.76);
uniform vec3 tint_suburb_c : source_color = vec3(0.72, 0.80, 0.96);
uniform float strength_downtown = 0.60;
uniform float strength_east = 0.70;
uniform float soot_east = 0.18;
uniform float strength_north = 0.65;
uniform float strength_suburb = 0.60;

varying vec3 wpos;
varying vec3 wnrm;

float hash21(vec2 p) {
	p = fract(p * vec2(123.34, 456.21));
	p += dot(p, p + 45.32);
	return fract(p.x * p.y);
}

// Smooth value noise: no hard cell edges, so no seams on a wall.
float vnoise(vec2 p) {
	vec2 i = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	float a = hash21(i);
	float b = hash21(i + vec2(1.0, 0.0));
	float c = hash21(i + vec2(0.0, 1.0));
	float d = hash21(i + vec2(1.0, 1.0));
	return mix(mix(a, b, f.x), mix(c, d, f.x), f.y);
}

void vertex() {
	wpos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	wnrm = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
}

void fragment() {
	vec4 tex = texture(albedo_tex, UV);
	vec3 base = tex.rgb * COLOR.rgb;

	// Which district? Weights blend smoothly at the edges.
	float w_down = 1.0 - smoothstep(downtown_inner, downtown_outer, distance(wpos.xz, downtown_center));
	float w_east = smoothstep(east_start, east_full, wpos.x);
	float w_north = smoothstep(north_start, north_full, -wpos.z);

	float n = vnoise(wpos.xz / 60.0);
	vec3 suburb = mix(tint_suburb_a, tint_suburb_b, smoothstep(0.25, 0.5, n));
	suburb = mix(suburb, tint_suburb_c, smoothstep(0.5, 0.75, n));

	vec3 tint = suburb;
	float strength = strength_suburb;
	tint = mix(tint, tint_north, w_north);
	strength = mix(strength, strength_north, w_north);
	tint = mix(tint, tint_east, w_east);
	strength = mix(strength, strength_east, w_east);
	tint = mix(tint, tint_downtown, w_down);
	strength = mix(strength, strength_downtown, w_down);

	// Only walls: skip roofs (normal pointing up) and windows (the dark
	// blue vertex colour the KayKit glass uses).
	float wall = 1.0 - smoothstep(0.55, 0.85, wnrm.y);
	float is_glass = step(COLOR.b, 0.25) * step(COLOR.r + 0.03, COLOR.b);
	float amount = strength * wall * (1.0 - is_glass);

	// Keep the atlas shading (its top-to-bottom gradient), recolour hue.
	float lum = dot(base, vec3(0.299, 0.587, 0.114));
	vec3 recol = tint * (0.45 + 1.0 * lum);
	vec3 col = mix(base, recol, amount);
	// East industrial: soot and grime on the walls (brick kilns, rail).
	col *= 1.0 - soot_east * w_east * wall * (1.0 - w_down);

	// Gentle brightness wobble so a whole block is not one paint job.
	col *= 0.92 + 0.16 * vnoise(wpos.xz / 23.0 + 7.0);

	ALBEDO = col;
	ROUGHNESS = 0.9;
	METALLIC = 0.0;
}
"""


## Swap every building chunk's material for the shared district shader.
## buildings_root = the "Buildings" node main.gd builds. Returns the
## number of chunks changed (expect 11). Load-time only, never per frame.
static func apply(buildings_root: Node) -> int:
	if buildings_root == null:
		return 0
	var shader := Shader.new()
	shader.code = SHADER_CODE
	var mat := ShaderMaterial.new()
	mat.shader = shader
	mat.set_shader_parameter("downtown_center", COURTHOUSE_XZ)
	var tex: Texture2D = null
	var changed := 0
	var stack: Array[Node] = [buildings_root]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		for ch in n.get_children():
			stack.append(ch)
		if not (n is MeshInstance3D):
			continue
		var mi := n as MeshInstance3D
		if mi.mesh == null or String(mi.name).begins_with("BuildingsCollision"):
			continue
		if tex == null:
			tex = _find_albedo(mi)
		mi.material_override = mat
		changed += 1
	if tex == null:
		push_warning("DistrictLook: no albedo texture found; buildings would be blank, keeping imported material")
		for n2 in _mesh_children(buildings_root):
			n2.material_override = null
		return 0
	mat.set_shader_parameter("albedo_tex", tex)
	print("DistrictLook: chunks=%d shared_material=1 new_draws=0" % changed)
	return changed


static func _find_albedo(mi: MeshInstance3D) -> Texture2D:
	var m: Material = mi.get_active_material(0)
	if m is BaseMaterial3D:
		return (m as BaseMaterial3D).albedo_texture
	return null


static func _mesh_children(root: Node) -> Array[MeshInstance3D]:
	var out: Array[MeshInstance3D] = []
	var stack: Array[Node] = [root]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		for ch in n.get_children():
			stack.append(ch)
		if n is MeshInstance3D:
			out.append(n as MeshInstance3D)
	return out

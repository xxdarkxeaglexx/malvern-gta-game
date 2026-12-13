// Hot Railed!!! sidewalks and curbs (curbs + sidewalks chunk).
// Drawn on groundwork.glb, which keeps its own vertex colours. One
// shared material on the same 4 groundwork tiles as before, so the
// draw-call count does not change. One 512 x 512 texture read twice.
//   sidewalk tops: broom-finished concrete slabs, a tooled joint every
//                  1.5 m, a little grime, darker near the curb edge;
//   curb faces:    concrete with a bright worn top edge and a dark
//                  grimy foot, so the curb line reads sharp;
//   everything else (grass, dirt, tree parts): the old colour, unchanged.
// Surface coordinates come from tools/bake_groundwork_coords.py:
//   UV  = metres on the surface (along, across) or (along, height)
//   UV2 = (kind: 0 other, 1 sidewalk top, 2 curb face; curb height in m)
shader_type spatial;
render_mode cull_back, diffuse_burley, specular_schlick_ggx;

// No source_color on purpose: read as plain numbers and used only
// relative to the tile's own average (its 1 x 1 mip level), so it looks
// the same whether or not a phone's GPU decodes sRGB.
uniform sampler2D concrete_tex : filter_linear_mipmap, repeat_enable;
uniform float tile_m = 2.0;     // one texture tile covers this many metres
uniform float slab_m = 1.5;     // sidewalk joint spacing

varying vec2 v_kind;

void vertex() {
	v_kind = UV2;
}

void fragment() {
	vec3 base = COLOR.rgb;
	float side = step(0.5, v_kind.x) * (1.0 - step(1.5, v_kind.x));
	float curb = step(1.5, v_kind.x);
	float any = side + curb;

	vec4 t = texture(concrete_tex, UV / tile_m);
	float grime = textureLod(concrete_tex, UV / (tile_m * 5.3) + vec2(0.31, 0.17), 5.0).a;
	vec3 avg = max(textureLod(concrete_tex, vec2(0.5), 12.0).rgb, vec3(0.001));
	vec3 conc = base * (t.rgb / avg) * mix(1.06, 0.84, grime);

	// Sidewalk slab joints: a thin dark tooled groove every slab_m.
	float j = fract(UV.x / slab_m);
	float jd = min(j, 1.0 - j) * slab_m;
	float aa = max(fwidth(UV.x), 0.002);
	float joint = (1.0 - smoothstep(0.008, 0.008 + aa * 1.5, jd)) * side;
	conc *= 1.0 - 0.45 * joint;

	// Curb: bright worn top edge, dark grimy foot, a joint every 3 m.
	float h = UV.y;
	float top = smoothstep(v_kind.y - 0.035, v_kind.y - 0.010, h) * curb;
	float foot = (1.0 - smoothstep(0.0, 0.07, h)) * curb;
	float cj = fract(UV.x / 3.0);
	float cjoint = (1.0 - smoothstep(0.004, 0.004 + aa * 1.5 / 3.0, min(cj, 1.0 - cj))) * curb;
	conc *= 1.0 + 0.55 * top;
	conc *= 1.0 - 0.45 * foot;
	conc *= 1.0 - 0.40 * cjoint;

	ALBEDO = mix(base, conc, any);
	ROUGHNESS = mix(0.95, 0.88 - 0.1 * top, any);
	METALLIC = 0.0;
}

// Hot Railed!!! road surface (AAA asphalt chunk).
// Replaces the old flat dark-grey road colour. Everything here is drawn
// by this one shader on the road tiles that were already there, so the
// draw-call count does not change. No lights, no reflection probes, no
// screen-space effects: one 512 x 512 texture read three times.
//   - close-up asphalt (gravel chips, stains, cracks, black tar seals)
//     from asphalt_tile.png, mixed with a turned, bigger copy of itself
//     so the repeat does not show;
//   - big patches of older grey and newer dark asphalt;
//   - darker, smoother wheel paths in each lane;
//   - dusty, gritty road edges;
//   - worn white edge lines on the widest roads;
//   - damp gutters and shallow puddles that pick up the sky and the sun
//     (low roughness, so the engine's own sky reflection does the work).
// Road coordinates come from tools/bake_road_coords.py:
//   UV  = (0 on one edge .. 1 on the other, metres along the road)
//   UV2 = (road width in metres, metres to the nearer end of the ribbon)
shader_type spatial;
render_mode cull_back, diffuse_burley, specular_schlick_ggx;

uniform sampler2D asphalt_tex : source_color, filter_linear_mipmap, repeat_enable;
uniform float detail_m = 3.5;      // one close-up tile covers this many metres
uniform float detail2_m = 8.9;     // the turned, bigger copy
uniform float macro_m = 63.0;      // big patches, wet spots
uniform float brightness = 1.75;   // overall asphalt brightness
uniform float wetness = 0.45;      // 0 = bone dry, 1 = just rained
uniform float tracks_amount = 1.0; // wheel paths, 0 = off
uniform float edge_line_min_width = 9.0; // edge lines only on roads this wide (m)

varying vec3 v_world;
varying vec3 v_road; // x = metres from one edge, y = road width, z = metres to the ribbon end

void vertex() {
	v_world = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_road = vec3(UV.x * UV2.x, UV2.x, UV2.y);
}

void fragment() {
	vec2 w = v_world.xz;
	// 37 degree turn for the second copy, so the two repeats never line up.
	vec2 w2 = vec2(0.7986 * w.x - 0.6018 * w.y, 0.6018 * w.x + 0.7986 * w.y);
	vec4 d1 = texture(asphalt_tex, w / detail_m);
	vec4 d2 = texture(asphalt_tex, w2 / detail2_m + vec2(0.37, 0.71));
	float macro = texture(asphalt_tex, w.yx / macro_m + vec2(0.13, 0.52)).a;

	vec3 col = mix(d1.rgb, d2.rgb, 0.42) * brightness;
	float lum = dot(col, vec3(0.333));

	// Big patches: sun-bleached grey older asphalt, darker newer overlays.
	float age = smoothstep(0.30, 0.70, macro * 0.65 + d2.a * 0.35);
	col = mix(col * 0.80, mix(col, vec3(lum), 0.35) * 1.22, age);

	// Where on the road this pixel is.
	float width = v_road.y;
	float across = clamp(v_road.x, 0.0, width);
	float edge_d = min(across, width - across);
	float ends = smoothstep(2.0, 9.0, v_road.z); // marks fade where roads meet

	// Wheel paths: 2 lanes on normal streets, 4 on the widest roads.
	float lanes = width < 4.5 ? 1.0 : (width < 8.5 ? 2.0 : 4.0);
	float f = fract(across / max(width / lanes, 0.1));
	float tr = max(1.0 - smoothstep(0.04, 0.12, abs(f - 0.27)),
			1.0 - smoothstep(0.04, 0.12, abs(f - 0.73)));
	tr *= ends * step(4.5, width) * tracks_amount * (0.55 + 0.45 * d2.a);
	col *= 1.0 - 0.18 * tr;

	// Road edge: grit, dust and crumbling binder.
	float edge = 1.0 - smoothstep(0.08, 0.75, edge_d);
	col = mix(col, col * vec3(1.30, 1.24, 1.14) + vec3(0.012, 0.010, 0.006), edge * 0.65);

	// Worn white edge lines on the widest roads only.
	float line = (smoothstep(0.24, 0.27, edge_d) - smoothstep(0.38, 0.41, edge_d))
			* step(edge_line_min_width, width) * ends;
	// Paint wears off in patches and never covers the cracks.
	float lum1 = dot(d1.rgb, vec3(0.333));
	line *= clamp(0.30 + 0.9 * macro, 0.0, 1.0) * smoothstep(0.009, 0.016, lum1);
	col = mix(col, vec3(0.62, 0.61, 0.57), line * 0.85);

	// Water: damp gutters and wheel ruts, puddles in the low spots.
	float damp = wetness * clamp(edge * 0.9 + smoothstep(0.55, 0.85, macro) * 0.6 + tr * 0.3, 0.0, 1.0);
	float pud = smoothstep(0.78, 0.84, d2.a + edge * 0.22 + tr * 0.05)
			* smoothstep(0.45, 0.70, macro) * smoothstep(0.15, 0.6, wetness);
	col *= 1.0 - 0.38 * damp;
	col = mix(col, col * 0.42, pud);

	// Black tar seals in the close-up tile are a little glossy.
	float tar = 1.0 - smoothstep(0.007, 0.012, lum1);
	float rough = mix(0.93, 0.80, tr);
	rough = mix(rough, 0.55, tar);
	rough = mix(rough, 0.50, damp);
	rough = mix(rough, 0.06, pud);
	rough = mix(rough, 0.75, line);

	ALBEDO = col;
	ROUGHNESS = rough;
	METALLIC = 0.0;
	SPECULAR = mix(0.45, 0.6, pud);
}

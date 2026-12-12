// Hot Railed!!! road surface (AAA asphalt chunk).
// Replaces the old flat dark-grey road colour. Everything here is drawn
// by this one shader on the road tiles that were already there, so the
// draw-call count does not change. No lights, no reflection probes, no
// screen-space effects: one 1024 x 1024 texture read three times.
//   - close-up asphalt (gravel chips, stains, cracks, black tar seals)
//     from asphalt_tile.png (one tile = 8 m of road);
//   - a soft, turned, much bigger copy of the same tile on top, so the
//     repeat does not show;
//   - big patches of older grey and newer dark asphalt;
//   - darker, smoother wheel paths in each lane;
//   - dusty, gritty road edges;
//   - worn lane paint: yellow centre lines (dashed, or double on the
//     widest roads) and white edge lines on the wider roads;
//   - repair patches with tar seams, potholes with crumbled rims;
//   - damp gutters, wet rings and puddles that mirror the sky colour
//     (sky_tint, copied from the sky by main.gd twice a second) and
//     catch the sun (low roughness).
// Road coordinates come from tools/bake_road_coords.py:
//   UV  = (0 on one edge .. 1 on the other, metres along the road)
//   UV2 = (road width in metres, metres to the nearer end of the ribbon)
shader_type spatial;
render_mode cull_back, diffuse_burley, specular_schlick_ggx;

// No source_color on purpose: the texture is read as plain numbers and
// only used relative to its own average (its 1 x 1 mip level), so the
// road looks the same whether or not a phone's GPU decodes sRGB.
uniform sampler2D asphalt_tex : filter_linear_mipmap, repeat_enable;
uniform vec3 asphalt_color : source_color = vec3(0.36, 0.36, 0.37); // average road colour
uniform vec3 sky_tint : source_color = vec3(0.68, 0.78, 0.90);
uniform float detail_m = 8.0;      // one close-up tile covers this many metres
uniform float soft_m = 21.0;       // the soft, turned copy
uniform float macro_m = 97.0;      // big patches, wet spots
uniform float wetness = 0.7;       // 0 = bone dry, 1 = just rained
uniform float tracks_amount = 1.0; // wheel paths, 0 = off
uniform float edge_line_min_width = 6.5; // white edge lines only on roads this wide (m)

varying vec3 v_world;
varying vec3 v_road; // x = metres from one edge, y = road width, z = metres to the ribbon end
varying float v_along; // metres along the road (for dashes)

void vertex() {
	v_world = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_road = vec3(UV.x * UV2.x, UV2.x, UV2.y);
	v_along = UV.y;
}

// 1 inside [a, b], 0 outside, with soft edges aa wide (no shimmer).
float band(float x, float a, float b, float aa) {
	return smoothstep(a - aa, a + aa, x) - smoothstep(b - aa, b + aa, x);
}

// Two repeatable random numbers 0..1 for a grid cell (no sin(), so it
// gives the same layout on every phone GPU).
vec2 hash2(vec2 p) {
	vec3 p3 = fract(vec3(p.xyx) * vec3(0.1031, 0.1030, 0.0973));
	p3 += dot(p3, p3.yzx + 33.33);
	return fract((p3.xx + p3.yz) * p3.zy);
}

void fragment() {
	vec2 w = v_world.xz;
	// 37 degree turn for the soft copy, so the two repeats never line up.
	vec2 w2 = vec2(0.7986 * w.x - 0.6018 * w.y, 0.6018 * w.x + 0.7986 * w.y);
	vec4 d1 = texture(asphalt_tex, w / detail_m);
	// The soft copy and the big patches read small, blurry mip levels on
	// purpose (cheap, and no fine repeat can show through them).
	vec4 d2 = textureLod(asphalt_tex, w2 / soft_m + vec2(0.37, 0.71), 4.0);
	float macro = textureLod(asphalt_tex, w.yx / macro_m + vec2(0.13, 0.52), 6.0).a;

	vec3 avg = textureLod(asphalt_tex, vec2(0.5), 12.0).rgb; // whole-tile average
	float avg_lum = max(dot(avg, vec3(0.333)), 0.001);
	float lum1 = dot(d1.rgb, vec3(0.333)) / avg_lum; // 1.0 = average
	float lum2 = dot(d2.rgb, vec3(0.333)) / avg_lum;
	// The soft copy only lightens or darkens in broad, gentle patches.
	float mott = clamp(lum2, 0.7, 1.35);
	vec3 col = asphalt_color * (d1.rgb / max(avg, vec3(0.001))) * mix(1.0, mott, 0.6);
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

	// Repair patches and potholes (road change 4). Look only: driving and
	// collision are not changed.
	// Patches: rectangles of newer, darker asphalt laid along the road,
	// outlined by a black tar seam. About 1 in 3 stretches of 17 m.
	float aa = max(fwidth(across), 0.004) * 1.5; // soft edge width across the road
	float aa_p = max(fwidth(v_along), 0.004) * 1.5; // and along it
	float pcell = floor(v_along / 17.0);
	vec2 ph = hash2(vec2(pcell, width * 3.1));
	float pw = width * mix(0.30, 0.50, ph.y);
	float pa0 = ph.y * max(width - pw, 0.0);
	float pz0 = pcell * 17.0 + 3.0;
	float pz1 = pz0 + mix(2.0, 7.0, fract(ph.x * 7.13));
	float in_x = band(across, pa0, pa0 + pw, aa);
	float in_z = band(v_along, pz0, pz1, aa_p);
	float patch_on = step(ph.x, 0.35) * step(5.5, width) * ends;
	float rpatch = in_x * in_z * patch_on;
	float seam_x = band(across, pa0 - 0.07, pa0 + 0.07, aa) + band(across, pa0 + pw - 0.07, pa0 + pw + 0.07, aa);
	float seam_z = band(v_along, pz0 - 0.07, pz0 + 0.07, aa_p) + band(v_along, pz1 - 0.07, pz1 + 0.07, aa_p);
	float seam = clamp(seam_x * in_z + seam_z * in_x, 0.0, 1.0) * patch_on;
	col = mix(col, col * vec3(0.50, 0.50, 0.54), rpatch);
	col = mix(col, vec3(0.012, 0.012, 0.014), seam * 0.85);

	// Potholes: a few per street, ragged edges from the gravel texture, a
	// crumbled light rim, a dark gritty hollow that holds rain water.
	vec2 hcell = floor(w / 8.0);
	vec2 hh = hash2(hcell);
	vec2 hc = (hcell + 0.2 + 0.6 * hash2(hcell + 17.0)) * 8.0;
	float hr = mix(0.30, 0.75, hh.y);
	float hd = length(w - hc) + (lum1 - 1.0) * 0.10;
	float hole_on = step(hh.x, 0.28) * step(4.5, width) * ends;
	float hole = (1.0 - smoothstep(hr - 0.04, hr + 0.02, hd)) * hole_on;
	float rim = band(hd, hr, hr + 0.14, 0.03) * hole_on;
	float hollow = clamp(1.0 - hd / max(hr, 0.01), 0.0, 1.0);
	col = mix(col, col * vec3(1.45, 1.40, 1.30), rim * 0.9);
	col = mix(col, col * mix(0.40, 0.18, hollow), hole);
	// A dark, worn, broken-up ring of road around each pothole.
	float near_hole = (1.0 - smoothstep(hr, hr + 1.2, hd)) * hole_on;
	col *= 1.0 - 0.30 * near_hole;

	// Lane paint, flat on the road. Paint wears off in patches and never
	// covers the cracks. It stops a few metres before each road end, so
	// lines do not run through junctions.
	//   roads 9 m+ wide: white edge lines + double solid yellow centre;
	//   roads 7 m wide:  white edge lines + dashed yellow centre;
	//   roads 6 m wide:  dashed yellow centre (3 m dash, 9 m gap);
	//   narrower:        no paint.
	float paint_ends = smoothstep(3.0, 7.0, v_road.z);
	float wear = clamp(0.55 + 0.6 * macro, 0.0, 1.0) * smoothstep(0.45, 0.70, lum1);
	float white_line = band(edge_d, 0.55, 0.69, aa) * step(edge_line_min_width, width);
	float c = abs(across - width * 0.5);
	float dash_t = fract(v_along / 12.0);
	float dashed = (1.0 - smoothstep(0.075 - aa, 0.075 + aa, c))
			* smoothstep(0.0, 0.01, dash_t) * (1.0 - smoothstep(0.25, 0.26, dash_t));
	float double_solid = band(c, 0.06, 0.18, aa);
	float yellow = width >= 8.5 ? double_solid : (width >= 5.5 ? dashed : 0.0);
	white_line *= paint_ends * wear * (1.0 - hole) * (1.0 - rpatch);
	yellow *= paint_ends * wear * (1.0 - hole) * (1.0 - rpatch);
	col = mix(col, vec3(0.70, 0.69, 0.64), white_line * 0.95);
	col = mix(col, vec3(0.78, 0.52, 0.06), yellow * 0.95);
	float line = max(white_line, yellow);

	// Water (road change 3: wetter roads). Damp gutters and wheel ruts,
	// a dark wet ring around each puddle, and puddles in the low spots
	// that mirror the sky (brighter at a low angle, like real water) and
	// catch the sun. Puddles sit near the edges and in the wheel ruts,
	// and come in patches, so some streets stay drier than others.
	float wet = smoothstep(0.05, 0.6, wetness);
	float pool = d2.a * 0.70 + edge * 0.30 + tr * 0.15;
	float patchy = smoothstep(0.35, 0.60, macro);
	float pud = max(smoothstep(0.655, 0.705, pool) * patchy * wet, hole * smoothstep(0.15, 0.6, hollow) * wet);
	float ring = smoothstep(0.575, 0.655, pool) * patchy * wet * (1.0 - pud);
	float damp = wetness * clamp(edge * 0.9 + smoothstep(0.50, 0.80, macro) * 0.6 + tr * 0.35, 0.0, 1.0);
	col *= 1.0 - 0.40 * damp;
	col *= 1.0 - 0.45 * ring;
	col = mix(col, col * 0.18, pud);
	// Fake mirror: the sky colour, stronger at a low angle (Fresnel).
	float fres = pow(1.0 - clamp(dot(NORMAL, VIEW), 0.0, 1.0), 3.0);
	vec3 mirror = sky_tint * mix(0.08, 0.55, fres);
	EMISSION = mirror * (pud + ring * 0.15) + sky_tint * damp * 0.05 * fres;

	// Black tar seals are a little glossy.
	float tar = 1.0 - smoothstep(0.30, 0.50, lum1);
	float rough = mix(0.93, 0.80, tr);
	rough = mix(rough, 0.55, tar);
	rough = mix(rough, 0.45, damp);
	rough = mix(rough, 0.30, ring);
	rough = mix(rough, 0.04, pud);
	rough = mix(rough, 0.75, line);
	rough = mix(rough, 0.50, seam);

	ALBEDO = col;
	ROUGHNESS = rough;
	METALLIC = 0.0;
	SPECULAR = mix(0.45, 0.7, pud);
}

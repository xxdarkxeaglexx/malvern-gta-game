// Hot Railed!!! buildings, AAA look (world graphics step 1: buildings).
// One shared material on every visual building chunk, so the draw-call
// count does not change. No lights, no shadows, no reflection probes, no
// screen-space effects. At most 4 texture reads a pixel.
//
// What it draws on the KayKit building tiles that were already there:
//   - walls: real brick (red, dark, buff), painted stucco or stone block,
//     picked per building; mortar joints, lit and shaded brick edges,
//     burnt bricks, grime blotches and dirty rain streaks down the wall;
//     the old red / terracotta panels get brick too;
//   - windows: frames, sash bars, a shadowed top (the wall is thick),
//     blinds and curtains behind the glass, the sky and the street
//     mirrored in the glass (brighter at a slant), and at night some
//     windows lit warm from inside (emission, not a light);
//   - flat roofs: tar and gravel with stains and damp patches;
//   - trim, awnings and signs keep their colours, with a little grime.
// Baked shading (vertex colour RGB) is kept on top of everything.
//
// Data baked by the tools (see tools/bake_facade_coords.py):
//   COLOR.a = walls / roofs: the building's style number 0..1
//             glass: a random number per window (>= 0.5 = shop window)
//   UV2     = glass: where the pixel sits inside its window, 0..1
// Textures (tools/make_facade_tiles.py), read as plain numbers:
//   brick_tex   R tone, G mortar, B relief light, A per-brick random
//   weather_tex R grime, G rain streaks, B fine grain, A blotches
shader_type spatial;
render_mode cull_back, diffuse_burley, specular_schlick_ggx;

uniform sampler2D albedo_tex : source_color, filter_linear_mipmap, repeat_enable;
uniform sampler2D brick_tex : filter_linear_mipmap, repeat_enable;
uniform sampler2D weather_tex : filter_linear_mipmap, repeat_enable;
uniform vec3 sky_tint : source_color = vec3(0.68, 0.78, 0.90); // sky horizon colour (main.gd)
uniform float darkness = 0.0;     // 0 = day, 1 = night (main.gd, from day_night.gd)
uniform float brick_m = 1.6;      // one brick tile covers this many metres
uniform float block_m = 3.6;      // one stone-block tile covers this many metres
uniform float detail_far = 150.0; // brick and window detail fades out by here (m)
uniform float weathering = 1.0;   // 0 = clean, 1 = full grime and streaks
uniform float lit_windows = 0.38; // share of ordinary windows lit at night

varying vec3 v_world;
varying vec3 v_wnormal;

void vertex() {
	v_world = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_wnormal = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
}

float lum(vec3 c) {
	return dot(c, vec3(0.299, 0.587, 0.114));
}

// Repeatable random number 0..1 from a number (no sin(), same on every GPU).
float hash1(float p) {
	p = fract(p * 0.1031);
	p *= p + 33.33;
	p *= p + p;
	return fract(p);
}

// 1 inside [a, b], 0 outside, soft edges aa wide.
float band(float x, float a, float b, float aa) {
	return smoothstep(a - aa, a + aa, x) - smoothstep(b - aa, b + aa, x);
}

bool stucco_or_block(float s) {
	return s >= 0.74;
}

// Wall colour for a building style (0..1).
vec3 style_color(float s) {
	float k = fract(s * 7.31);
	if (s < 0.50) { // red brick, the Brick Capital look (most buildings)
		vec3 a = vec3(0.60, 0.17, 0.09);
		vec3 b = vec3(0.48, 0.12, 0.07);
		vec3 c = vec3(0.66, 0.26, 0.13);
		return k < 0.5 ? mix(a, b, k * 2.0) : mix(a, c, k * 2.0 - 1.0);
	}
	if (s < 0.62) { // dark brown / purple brick
		return mix(vec3(0.32, 0.12, 0.09), vec3(0.38, 0.17, 0.13), k);
	}
	if (s < 0.74) { // buff / tan brick
		return mix(vec3(0.66, 0.48, 0.29), vec3(0.72, 0.57, 0.38), k);
	}
	if (s < 0.88) { // painted stucco
		if (k < 0.22) return vec3(0.72, 0.66, 0.52); // cream
		if (k < 0.40) return vec3(0.46, 0.53, 0.43); // sage
		if (k < 0.58) return vec3(0.68, 0.50, 0.43); // dusty pink
		if (k < 0.78) return vec3(0.62, 0.62, 0.60); // pale grey
		return vec3(0.50, 0.58, 0.64);               // pale blue
	}
	return mix(vec3(0.58, 0.55, 0.48), vec3(0.50, 0.49, 0.46), k); // stone block
}

void fragment() {
	vec3 tex = texture(albedo_tex, UV).rgb;
	vec3 shade = COLOR.rgb;
	float info = COLOR.a;
	vec3 n = normalize(v_wnormal);
	vec3 to_cam = CAMERA_POSITION_WORLD - v_world;
	float dist = length(to_cam);
	vec3 V = to_cam / max(dist, 0.001);
	float detail = 1.0 - smoothstep(detail_far * 0.45, detail_far, dist);
	float tlum = lum(tex);

	// Wall-plane coordinates in metres: along the wall, and height.
	vec2 dir = n.xz;
	float dlen = length(dir);
	vec2 along_dir = dlen > 0.001 ? vec2(dir.y, -dir.x) / dlen : vec2(1.0, 0.0);
	vec2 wall_uv = vec2(dot(v_world.xz, along_dir), v_world.y);

	vec3 albedo = tex * shade;
	float rough = 0.9;
	float spec = 0.5;
	vec3 emit = vec3(0.0);

	bool glass = max(shade.r, max(shade.g, shade.b)) < 0.26 && shade.b > shade.r + 0.03;

	if (glass) {
		// ------------------------------------------------------------ windows
		vec2 w = UV2;
		float shop = step(0.5, info);
		float r1 = fract(info * 2.0);       // 0..1 per window
		float r2 = hash1(r1 * 977.0 + 13.0);
		float r3 = hash1(r1 * 613.0 + 71.0);
		// Frame: thicker sill at the bottom.
		float fx = min(w.x, 1.0 - w.x);
		float fyt = 1.0 - w.y;
		float frame_w = mix(0.075, 0.035, shop);
		float aa = 0.012 + fwidth(w.x) * 0.8;
		float frame = 1.0 - smoothstep(frame_w, frame_w + aa, min(fx, min(fyt, w.y * 0.6)));
		// Sash bars (ordinary windows): one across, sometimes one up.
		float bars = 0.0;
		if (shop < 0.5) {
			bars = max(bars, band(w.y, 0.50, 0.535, aa) * step(0.25, r2));
			bars = max(bars, band(w.x, 0.485, 0.515, aa) * step(0.55, r2));
		} else {
			bars = max(bars, band(w.x, 0.33, 0.35, aa) + band(w.x, 0.65, 0.67, aa));
			bars = max(bars, band(w.y, 0.80, 0.82, aa));
		}
		bars *= detail;
		// Interior behind the glass: dark room, blinds or curtains.
		vec3 room = mix(vec3(0.05, 0.045, 0.04), vec3(0.10, 0.08, 0.06), r3);
		float blind_level = r2 < 0.65 ? fract(r2 * 3.7) * 0.8 : 0.0;
		float blind = step(1.0 - blind_level, w.y);
		float slats = 0.85 + 0.15 * step(0.5, fract(w.y * 26.0));
		vec3 blind_col = mix(vec3(0.62, 0.58, 0.48), vec3(0.75, 0.74, 0.70), r3) * slats;
		float curtain = (r3 > 0.72 && shop < 0.5) ? max(1.0 - smoothstep(0.16, 0.22, w.x), smoothstep(0.78, 0.84, w.x)) : 0.0;
		vec3 curtain_col = mix(vec3(0.38, 0.12, 0.10), vec3(0.16, 0.22, 0.34), step(0.86, r3));
		vec3 inside = mix(room, blind_col, blind * detail);
		inside = mix(inside, curtain_col, curtain * detail);
		// Shadow from the thick wall above the window (recess).
		float recess = mix(0.45, 1.0, smoothstep(0.0, 0.22, fyt - frame_w));
		// Reflection: sky above, street and far buildings below.
		vec3 R = reflect(-V, n);
		float skyline = 0.04 + 0.16 * texture(weather_tex, vec2((R.x + R.z) * 0.35 + r1 * 0.3, 0.37)).r;
		vec3 sky_hi = sky_tint * vec3(0.78, 0.88, 1.12);
		vec3 refl = mix(sky_tint, sky_hi, clamp(R.y * 1.6, 0.0, 1.0));
		vec3 far_bldg = vec3(0.30, 0.24, 0.20) * (0.6 + 0.6 * sky_tint);
		refl = mix(far_bldg, refl, smoothstep(skyline - 0.02, skyline + 0.02, R.y));
		refl = mix(vec3(0.16, 0.15, 0.14) * (0.5 + sky_tint), refl, smoothstep(-0.10, 0.02, R.y));
		refl *= 1.0 - darkness * 0.85;
		float fres = 0.22 + 0.78 * pow(1.0 - clamp(dot(V, n), 0.0, 1.0), 3.0);
		vec3 glass_col = mix(inside * recess, refl, clamp(fres * 0.9, 0.0, 1.0));
		// Frame colour: white paint, dark bronze or wood.
		vec3 frame_col = r1 < 0.45 ? vec3(0.78, 0.77, 0.73) : (r1 < 0.78 ? vec3(0.10, 0.09, 0.08) : vec3(0.36, 0.22, 0.13));
		float f = max(frame, bars);
		albedo = mix(glass_col, frame_col * mix(1.0, 0.75, step(fyt, frame_w)), f);
		rough = mix(0.07, 0.75, f);
		spec = mix(0.65, 0.4, f);
		// Night: some rooms lit (shops more often), warm or cool.
		float lit = step(r2 * 0.37 + r3 * 0.63, mix(lit_windows, 0.85, shop));
		vec3 lamp = mix(vec3(1.00, 0.72, 0.40), vec3(0.85, 0.90, 1.00), step(0.8, r1));
		float glow = lit * smoothstep(0.25, 0.75, darkness) * (1.0 - f);
		emit = lamp * glow * mix(1.0, 0.65, blind) * mix(1.0, 0.5, curtain) * 1.4;
		albedo *= 1.0 - glow * 0.7;
	} else if (n.y > 0.5) {
		// ------------------------------------------------------------ roofs
		vec4 wb = texture(weather_tex, v_world.xz / 7.0);
		vec4 wf = texture(weather_tex, v_world.xz / 1.3);
		float flat_light = smoothstep(0.55, 0.65, tlum);
		vec3 tar = vec3(0.28, 0.27, 0.26) * (0.82 + 0.36 * wf.b);
		tar *= 1.0 - 0.30 * smoothstep(0.55, 0.85, wb.a) * weathering;  // stains
		float damp = smoothstep(0.62, 0.78, wb.r) * weathering;
		tar *= 1.0 - 0.25 * damp;
		vec3 roof = mix(tex, tar, flat_light * mix(0.35, 1.0, detail)) * shade;
		roof *= 1.0 - 0.12 * smoothstep(0.5, 0.9, wb.r) * weathering * (1.0 - flat_light);
		albedo = roof;
		rough = mix(0.92, 0.55, damp * flat_light);
	} else if (n.y > -0.5) {
		// ------------------------------------------------------------ walls
		vec4 wx = texture(weather_tex, wall_uv / vec2(3.5, 9.0));
		float paint = smoothstep(0.58, 0.68, tlum) * smoothstep(0.26, 0.36, max(shade.r, max(shade.g, shade.b)));
		// Old red / terracotta KayKit panels: warm, saturated, mid-dark.
		float sat = max(tex.r, max(tex.g, tex.b)) - min(tex.r, min(tex.g, tex.b));
		float terra = (1.0 - paint) * step(tex.b * 1.6, tex.r) * smoothstep(0.18, 0.30, sat) * step(tlum, 0.62);
		float panel = clamp(tlum / 0.85, 0.55, 1.15); // KayKit light/dark panel bands
		vec3 base_col = style_color(info);
		// Long brick rows: each ~13 m stretch is fired a little different,
		// so a block of storefronts does not read as one flat wall.
		float seg = hash1(floor(wall_uv.x / 13.0) + info * 311.0);
		if (!stucco_or_block(info)) {
			base_col *= mix(vec3(0.90, 0.93, 0.95), vec3(1.08, 1.03, 1.0), seg);
		}
		bool stucco = info >= 0.74 && info < 0.88;
		bool block = info >= 0.88;
		vec3 wall;
		if (paint > 0.0 && stucco) {
			vec4 wg = texture(weather_tex, wall_uv / 1.4);
			wall = base_col * (0.88 + 0.22 * mix(0.5, wg.b, detail));
			wall *= 1.0 - 0.10 * smoothstep(0.55, 0.9, wg.a) * weathering; // patched paint
		} else {
			vec2 buv = wall_uv / (block ? block_m : brick_m);
			vec4 b = texture(brick_tex, buv);
			vec3 tint = terra > 0.0 && paint <= 0.0 ? tex * 0.9 : base_col;
			float burnt = step(0.93, b.a) * (block ? 0.0 : 1.0);
			vec3 brick = tint * (0.72 + 0.56 * b.r);
			brick = mix(brick, brick * vec3(0.68, 0.62, 0.66), burnt);
			brick *= mix(vec3(1.0), vec3(1.04, 0.97, 0.94), step(0.6, b.a) * step(b.a, 0.75));
			vec3 mortar = mix(vec3(0.68, 0.66, 0.61), tint * 1.2, block ? 0.35 : 0.0);
			vec3 detailed = mix(brick, mortar, b.g) * mix(1.0, b.b * 1.3, block ? 0.6 : 1.0);
			vec3 flat_avg = mix(tint * 0.98, mortar, block ? 0.06 : 0.14);
			wall = mix(flat_avg, detailed, detail);
		}
		// Weathering: blotches and dirt washed down the wall.
		float grime = smoothstep(0.45, 0.90, wx.r);
		float streak = wx.g * (0.6 + 0.4 * smoothstep(0.3, 0.7, wx.a));
		float dirt = (0.18 * grime + 0.24 * streak) * weathering;
		wall *= 1.0 - dirt;
		wall = mix(wall, wall * vec3(0.94, 0.96, 0.92), 0.3 * smoothstep(0.60, 0.90, wx.a) * weathering); // damp tint
		float mask = max(paint, terra);
		// The vertex colour is the old flat building tint (tan or white)
		// times the baked shading. The new walls bring their own colour, so
		// they keep only the shading: the brightest channel against the
		// tan base (0.64).
		float ao = clamp(max(shade.r, max(shade.g, shade.b)) / 0.64, 0.35, 1.0);
		vec3 old_look = tex * shade * (1.0 - dirt * 0.5);
		albedo = mix(old_look, wall * panel * ao, mask);
		rough = mix(0.85, 0.95, mask);
		spec = 0.35;
	}

	ALBEDO = albedo;
	ROUGHNESS = rough;
	SPECULAR = spec;
	METALLIC = 0.0;
	EMISSION = emit;
}

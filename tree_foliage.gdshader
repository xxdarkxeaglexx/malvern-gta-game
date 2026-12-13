// Hot Railed!!! trees, AAA look (world graphics step 2: trees).
// One material for every tree. trees.gd draws all trees with a few
// MultiMeshInstance3D (far cells + one for the near, detailed trees),
// no lights, no shadows, no transparency (nothing is discarded, so no
// overdraw cost on the phone). At most 4 texture reads a pixel.
//
// Each tree mesh (near and far) holds both kinds of tree:
//   UV2.x = species + 4 * part   (species 1 = broadleaf street tree,
//                                 2 = loblolly pine; part 0 = bark,
//                                 1 = leaves)
// Each tree picks its kind from INSTANCE_CUSTOM.r; the other kind is
// folded to a single point (zero-size triangles, the GPU skips them).
//   INSTANCE_CUSTOM = (species: 0.25 broadleaf / 0.75 pine,
//                      leaf colour 0..1, wind phase 0..1, brightness 0..1)
//   COLOR.rgb = baked colour (leaf tips lighter, bark brown)
//   COLOR.a   = baked shade (inside and under the canopy darker)
//   UV        = bark: metres around the trunk, metres up
// Leaves: small leaf clusters from tree_detail.png (R), projected three
// ways on the canopy in the tree's own space, so they sway with it.
// Bark: long plates and cracks from tree_detail.png (G).
// Wind: the whole crown sways slowly, leaves flutter a little.
shader_type spatial;
render_mode cull_back, diffuse_lambert_wrap, specular_schlick_ggx;

// No source_color on purpose: the texture holds patterns (0..1 numbers),
// not colours, and reads the same with or without sRGB decoding.
uniform sampler2D detail_tex : filter_linear_mipmap, repeat_enable;
uniform float leaf_tile_m = 0.85;  // one leaf texture tile on the canopy
uniform float bark_tile_m = 1.1;   // one bark texture tile on the trunk
uniform float wind = 1.0;

varying vec3 v_local;
varying vec3 v_lnorm;
varying float v_part;
varying vec4 v_inst;

void vertex() {
	float code = UV2.x + 0.01;
	float part = floor(code / 4.0);
	float vsp = floor(mod(code, 4.0));
	float sp = INSTANCE_CUSTOM.r < 0.5 ? 1.0 : 2.0;
	vec3 inst = MODEL_MATRIX[3].xyz;
	bool keep = vsp < 0.5 || abs(vsp - sp) < 0.5;
	v_local = VERTEX;
	v_lnorm = NORMAL;
	v_part = part;
	v_inst = INSTANCE_CUSTOM;
	if (!keep) {
		VERTEX = vec3(0.0);
	} else {
		// Crown sway: nothing at the foot, growing with height (object
		// space, so the same everywhere on the tree: limbs stay joined).
		float h = max(VERTEX.y - 1.2, 0.0) * 0.1;
		float hf = min(h * h, 2.5) * wind;
		float t = TIME * 1.15 + INSTANCE_CUSTOM.b * 6.2832;
		VERTEX.x += sin(t + inst.x * 0.04) * 0.09 * hf;
		VERTEX.z += cos(t * 0.83 + inst.z * 0.04) * 0.07 * hf;
		// Leaf flutter: tiny, along the canopy normal.
		VERTEX += NORMAL * part * wind * 0.03
			* sin(TIME * 3.7 + dot(v_local, vec3(2.3, 1.7, 3.1)) + INSTANCE_CUSTOM.b * 40.0);
	}
}

void fragment() {
	vec3 base = COLOR.rgb;
	float shade = COLOR.a;
	vec3 albedo;
	if (v_part > 0.5) {
		// Three-way projection of the leaf clusters.
		vec3 w = abs(normalize(v_lnorm));
		w = w * w * w;
		w /= (w.x + w.y + w.z + 0.0001);
		vec3 p = v_local / leaf_tile_m;
		float leaf = texture(detail_tex, p.zy).r * w.x
			+ texture(detail_tex, p.xz).r * w.y
			+ texture(detail_tex, p.xy).r * w.z;
		float speck = texture(detail_tex, p.xz * 0.31 + p.y * 0.17).b;
		// Gaps between leaves are deep shade inside the crown.
		float gap = smoothstep(0.08, 0.32, leaf);
		// Per-tree leaf colour: deep green -> fresh yellow-green.
		vec3 tint = mix(vec3(0.82, 0.96, 0.86), vec3(1.16, 1.06, 0.72), v_inst.g);
		albedo = base * tint * (0.42 + 0.9 * leaf) * mix(0.86, 1.12, speck);
		shade *= mix(0.5, 1.0, gap);
		ROUGHNESS = 0.78;
		SPECULAR = 0.1;  // waxy leaves catch a little sun
		BACKLIGHT = albedo * 0.35 * gap;  // sun through the leaves
	} else {
		float bark = texture(detail_tex, UV / bark_tile_m).g;
		albedo = base * (0.5 + 0.65 * bark);
		ROUGHNESS = 0.95;
		SPECULAR = 0.15;
	}
	albedo *= mix(0.86, 1.12, v_inst.a);
	ALBEDO = albedo * mix(1.0, shade, 0.65);
	AO = shade;
	AO_LIGHT_AFFECT = 0.35;
}

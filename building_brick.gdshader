// Hot Railed!!! building walls with tiled brick (graphics plan change 5).
// Same look as the imported KayKit material (citybits texture x vertex
// colour, matte, lit by the sun) plus a red-brick tile on the light wall
// faces. Glass, trim, roofs and undersides keep their old look.
// The brick is laid out from the world position, so the GLB needs no
// new UVs. One shared material: draw calls unchanged.
shader_type spatial;
render_mode cull_back, diffuse_burley, specular_schlick_ggx;

uniform sampler2D albedo_tex : source_color, filter_linear_mipmap, repeat_enable;
uniform sampler2D brick_tex : source_color, filter_linear_mipmap, repeat_enable;
uniform float brick_tile_m = 1.6;   // one brick tile covers this many metres
uniform float brick_amount = 0.85;  // 0 = old painted walls, 1 = full brick

varying vec3 v_world;
varying vec3 v_wnormal;

void vertex() {
	v_world = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_wnormal = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
}

void fragment() {
	vec3 tex = texture(albedo_tex, UV).rgb;
	vec3 base = tex * COLOR.rgb;
	// Walls only: mostly sideways normals.
	float wall = 1.0 - smoothstep(0.4, 0.6, abs(v_wnormal.y));
	// Light painted wall faces only: glass is dark in the vertex colour
	// (<= 0.18 even before shading; baked shading never goes below 0.40
	// on a white wall), trim is dark in the texture.
	float vmax = max(COLOR.r, max(COLOR.g, COLOR.b));
	float paint = smoothstep(0.26, 0.36, vmax);
	float tlum = dot(tex, vec3(0.299, 0.587, 0.114));
	float light_tex = smoothstep(0.60, 0.70, tlum);
	float mask = wall * paint * light_tex * brick_amount;
	vec2 dir = v_wnormal.xz;
	float dlen = length(dir);
	vec2 tangent = dlen > 0.001 ? vec2(dir.y, -dir.x) / dlen : vec2(1.0, 0.0);
	vec2 buv = vec2(dot(v_world.xz, tangent), v_world.y) / brick_tile_m;
	vec3 brick = texture(brick_tex, buv).rgb;
	// Keep the baked shading (vertex colour) and the KayKit light/dark
	// panels (texture brightness) on top of the brick.
	vec3 bricked = brick * COLOR.rgb * (tlum / 0.85);
	ALBEDO = mix(base, bricked, mask);
	ROUGHNESS = 0.9;
	METALLIC = 0.0;
}

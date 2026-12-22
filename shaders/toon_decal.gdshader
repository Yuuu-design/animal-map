// Decal variant of toon.gdshader: identical lighting, but no mipmapping on the atlas map.
// Thin painted road markings are viewed at grazing angles; mip filtering averages their alpha
// below the scissor threshold and eats the stripes into dashes.
// Port of three.js MeshToonMaterial + the "hand-painted" world-space noise patch (materials.js).
// Lighting: three's hemisphere ambient is baked into EMISSION, the sun is one directional light with
// the 16-texel anime ramp applied in light(). Vertex/instance colour (COLOR) multiplies the albedo.
shader_type spatial;
//RENDER_MODE

uniform vec4 u_color = vec4(1.0);
uniform sampler2D u_map : source_color, filter_linear, repeat_enable;
uniform bool u_has_map = false;
uniform sampler2D u_alpha_map : filter_linear, repeat_enable;
uniform bool u_has_alpha_map = false;
uniform vec2 u_uv_repeat = vec2(1.0, 1.0);
uniform vec2 u_uv_offset = vec2(0.0, 0.0);
uniform float u_opacity : hint_range(0.0, 1.0) = 1.0;
uniform float u_alpha_test : hint_range(0.0, 1.0) = 0.0;
uniform bool u_vertex_color = true;
uniform float u_paint = 0.05;
uniform float u_depth_bias = 0.0;
uniform vec3 u_emissive = vec3(0.0);
uniform float u_emissive_intensity = 1.0;

uniform vec3 u_hemi_sky = vec3(0.663, 0.702, 0.933);
uniform vec3 u_hemi_ground = vec3(0.851, 0.776, 0.784);
uniform float u_hemi_intensity = 1.62;

varying vec3 v_world;
varying vec3 v_col;
varying vec2 v_uv;

float pn_hash(vec3 p) { p = fract(p * 0.3183099 + vec3(0.1, 0.2, 0.3)); p *= 17.0; return fract(p.x * p.y * p.z * (p.x + p.y + p.z)); }
float pn_noise(vec3 x) {
	vec3 i = floor(x); vec3 f = fract(x); f = f * f * (3.0 - 2.0 * f);
	return mix(mix(mix(pn_hash(i), pn_hash(i + vec3(1.0, 0.0, 0.0)), f.x),
	               mix(pn_hash(i + vec3(0.0, 1.0, 0.0)), pn_hash(i + vec3(1.0, 1.0, 0.0)), f.x), f.y),
	           mix(mix(pn_hash(i + vec3(0.0, 0.0, 1.0)), pn_hash(i + vec3(1.0, 0.0, 1.0)), f.x),
	               mix(pn_hash(i + vec3(0.0, 1.0, 1.0)), pn_hash(i + vec3(1.0, 1.0, 1.0)), f.x), f.y), f.z);
}
float pn_noise2(vec3 x) {
	vec3 i = floor(x); vec3 f = fract(x); f = f * f * (3.0 - 2.0 * f);
	return mix(mix(mix(pn_hash(i), pn_hash(i + vec3(1.0, 0.0, 0.0)), f.x),
	               mix(pn_hash(i + vec3(0.0, 1.0, 0.0)), pn_hash(i + vec3(1.0, 1.0, 0.0)), f.x), f.y),
	           mix(mix(pn_hash(i + vec3(0.0, 0.0, 1.0)), pn_hash(i + vec3(1.0, 0.0, 1.0)), f.x),
	               mix(pn_hash(i + vec3(0.0, 1.0, 1.0)), pn_hash(i + vec3(1.0, 1.0, 1.0)), f.x), f.y), f.z);
}
float paint_noise(vec3 p) { return (pn_noise(p * 0.45) * 0.6 + pn_noise2(p * 1.9 + 11.0) * 0.4) * 2.0 - 1.0; }

void vertex() {
	vec4 wp = MODEL_MATRIX * vec4(VERTEX, 1.0);
	v_world = wp.xyz;
	v_col = COLOR.rgb;
	v_uv = UV * u_uv_repeat + u_uv_offset;
	if (u_depth_bias != 0.0) { VERTEX.y -= u_depth_bias * 0.012; }
}

void fragment() {
	vec4 albedo = u_color;
	if (u_has_map) { albedo *= texture(u_map, v_uv); }
	albedo.rgb *= v_col;
	float pn = paint_noise(v_world);
	albedo.rgb *= 1.0 + u_paint * pn;
	albedo.rgb = mix(albedo.rgb, albedo.rgb * vec3(0.93, 0.93, 0.97), u_paint * 2.0 * clamp(pn * 1.5, 0.0, 1.0));

	ALBEDO = albedo.rgb;
	ALPHA = albedo.a * u_opacity;
	if (u_has_alpha_map) { ALPHA *= texture(u_alpha_map, v_uv).r; }
	if (u_alpha_test > 0.0) { ALPHA_SCISSOR_THRESHOLD = u_alpha_test; }
	ROUGHNESS = 1.0;
	SPECULAR = 0.0;
	METALLIC = 0.0;
	vec3 hemis = mix(u_hemi_ground, u_hemi_sky, NORMAL.y * 0.5 + 0.5) * u_hemi_intensity;
	EMISSION = ALBEDO * hemis / PI + u_emissive * ALBEDO * u_emissive_intensity;
}

void light() {
	float ndl = dot(NORMAL, LIGHT);
	float ramp = ndl < 0.0 ? 0.0 : (ndl < 0.12 ? 0.42 : (ndl < 0.42 ? 0.8 : 1.0));
	DIFFUSE_LIGHT += ALBEDO * LIGHT_COLOR * ramp * ATTENUATION / PI;
}

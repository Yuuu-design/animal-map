// Toon + per-instance atlas cell + wind sway + instance colour.
// Covers env-sway-* / plaza-sway-* / rw-weeds / foliage-clumps style materials
// (src/world/environment/shaders.js swayFoliage).
// MultiMesh custom data (INSTANCE_CUSTOM) carries aCell = (u0, v0, sway); COLOR carries instance tint.
shader_type spatial;
//RENDER_MODE

uniform vec4 u_color = vec4(1.0);
uniform sampler2D u_map : source_color, filter_linear_mipmap, repeat_enable;
uniform bool u_has_map = false;
uniform float u_opacity : hint_range(0.0, 1.0) = 1.0;
uniform float u_alpha_test : hint_range(0.0, 1.0) = 0.0;
uniform float u_paint = 0.05;
uniform float u_depth_bias = 0.0;
uniform bool u_vertex_color = true;

uniform float u_cell_scale = 1.0;
uniform float u_sway = 1.0;
uniform float u_time = 0.0;
uniform vec3 u_wind = vec3(0.9, 0.0, 0.35);
uniform float u_gust = 0.67;
uniform float u_amp = 0.24;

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

void vertex() {
	v_uv = UV * u_cell_scale + INSTANCE_CUSTOM.xy;
	float wgt = clamp(VERTEX.y, 0.0, 1.0);
	wgt *= wgt;
	float ih = length(MODEL_MATRIX[1].xyz);
	vec3 base = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	float ph = base.x * 0.23 + base.z * 0.31;
	float w1 = sin(u_time * 1.7 - base.x * 0.21 + ph) * 0.55;
	float w2 = sin(u_time * 3.1 + ph * 2.7) * 0.25;
	float w3 = sin(u_time * 0.6 + base.z * 0.05) * 0.20;
	float wave = w1 + w2 + w3;
	float k = INSTANCE_CUSTOM.z * u_sway * u_amp * ih * wgt;
	vec3 disp = u_wind * (0.45 + 0.55 * wave) * (0.35 + 0.65 * u_gust) * k;
	disp += vec3(u_wind.z, 0.0, -u_wind.x) * sin(u_time * 4.3 + ph * 3.1) * 0.18 * k;
	vec3 wp = base + disp;
	v_world = wp;
	VERTEX = (inverse(MODEL_MATRIX) * vec4(wp, 1.0)).xyz;
	v_col = COLOR.rgb;
	if (u_depth_bias != 0.0) { VERTEX.y -= u_depth_bias * 0.012; }
}

void fragment() {
	vec4 tx = u_has_map ? texture(u_map, v_uv) : vec4(1.0);
	vec3 alb = u_color.rgb * tx.rgb;
	alb *= v_col;
	float pn = (pn_noise(v_world * 0.45) * 0.6 + pn_noise(v_world * 1.9 + 11.0) * 0.4) * 2.0 - 1.0;
	alb *= 1.0 + u_paint * pn;
	ALBEDO = alb;
	ALPHA = tx.a * u_opacity;
	if (u_alpha_test > 0.0) { ALPHA_SCISSOR_THRESHOLD = u_alpha_test; }
	ROUGHNESS = 1.0;
	SPECULAR = 0.0;
	METALLIC = 0.0;
	vec3 hemis = mix(u_hemi_ground, u_hemi_sky, abs(NORMAL.y) * 0.5 + 0.5) * u_hemi_intensity;
	EMISSION = ALBEDO * hemis / PI;
}

void light() {
	float ndl = abs(dot(NORMAL, LIGHT));
	float ramp = ndl < 0.0 ? 0.0 : (ndl < 0.12 ? 0.42 : (ndl < 0.42 ? 0.8 : 1.0));
	DIFFUSE_LIGHT += ALBEDO * LIGHT_COLOR * ramp * ATTENUATION / PI;
}

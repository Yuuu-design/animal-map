// Port of src/world/sakura/materials.js M.cards ("sakura:cards"): the alpha-tested blossom cards
// dressing the canopy — toon shading, blossom atlas, backlit rim, lavender shade, edge-on fade, sway.
shader_type spatial;
//RENDER_MODE

uniform vec4 u_color = vec4(1.0);
uniform sampler2D u_map : source_color, filter_linear_mipmap, repeat_enable;
uniform bool u_has_map = false;
uniform vec2 u_uv_repeat = vec2(1.0, 1.0);
uniform vec2 u_uv_offset = vec2(0.0, 0.0);
uniform float u_opacity : hint_range(0.0, 1.0) = 1.0;
uniform float u_alpha_test : hint_range(0.0, 1.0) = 0.5;
uniform float u_paint = 0.04;
uniform float u_depth_bias = 0.0;
uniform bool u_vertex_color = true;

uniform vec3 u_hemi_sky = vec3(0.663, 0.702, 0.933);
uniform vec3 u_hemi_ground = vec3(0.851, 0.776, 0.784);
uniform float u_hemi_intensity = 1.62;
uniform vec3 u_sun_dir = vec3(-0.7758, 0.5169, 0.3619);
uniform float u_time = 0.0;
uniform vec2 u_wind = vec2(0.9, 0.35);
uniform float u_gust = 0.67;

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
	// SWAY (materials.js): world-space phase, gusts from u_gust
	vec3 wp0 = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	float ph = dot(wp0, vec3(0.37, 0.61, 0.23));
	float g = 0.35 + 0.65 * u_gust;
	float s1 = sin(u_time * 1.25 + ph);
	float s2 = sin(u_time * 3.1 + ph * 2.7);
	VERTEX.x += u_wind.x * (0.034 * s1 + 0.012 * s2) * g;
	VERTEX.z += u_wind.y * 0.034 * s1 * g + 0.010 * s2 * g;
	VERTEX.y += 0.012 * sin(u_time * 2.2 + ph * 1.9) * g;
	v_world = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_col = COLOR.rgb;
	v_uv = UV * u_uv_repeat + u_uv_offset;
	if (u_depth_bias != 0.0) { VERTEX.y -= u_depth_bias * 0.012; }
}

void fragment() {
	vec4 tx = u_has_map ? texture(u_map, v_uv) : vec4(1.0);
	vec3 alb = u_color.rgb * tx.rgb * v_col;
	float a = tx.a * u_opacity;

	// cards seen edge-on would smear into streaks: fade by the true face normal
	vec3 fN = normalize(cross(dFdx(v_world), dFdy(v_world)));
	vec3 toCam = normalize(CAMERA_POSITION_WORLD - v_world);
	float fe = abs(dot(fN, toCam));
	a *= smoothstep(0.1, 0.38, fe);

	float pn = (pn_noise(v_world * 0.45) * 0.6 + pn_noise(v_world * 1.9 + 11.0) * 0.4) * 2.0 - 1.0;
	alb *= 1.0 + u_paint * pn;

	// no back-face normal flip: cards shade like the canopy volume
	vec3 nW = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
	vec3 vW = toCam;
	vec3 sW = normalize(u_sun_dir);
	float back = clamp(dot(-vW, sW) * 1.15, 0.0, 1.0);
	back *= back;
	float ndv = clamp(abs(dot(nW, vW)), 0.0, 1.0);
	float rim = pow(1.0 - ndv, 2.2);
	float trans = clamp(0.45 - dot(nW, sW) * 0.55, 0.0, 1.0);
	vec3 glow = vec3(1.0, 0.64, 0.75) * (0.62 * rim + 0.26 * trans) * back
		+ vec3(0.9, 0.85, 1.0) * pow(1.0 - ndv, 4.0) * 0.05;
	vec3 fall = alb * vec3(0.13, 0.12, 0.17) * (0.75 + 0.25 * trans)
		+ alb * vec3(0.11, 0.055, 0.075) * clamp(-dot(nW, sW) + 0.2, 0.0, 1.0);

	// shade side desaturation (SHADE 0.22)
	float ndl = dot(nW, sW);
	float ramp = ndl < 0.0 ? 0.0 : (ndl < 0.12 ? 0.42 : (ndl < 0.42 ? 0.8 : 1.0));
	vec3 lav = dot(alb, vec3(0.3, 0.52, 0.18)) * vec3(0.97, 0.9, 1.1);
	vec3 shaded = mix(alb, lav, (1.0 - ramp) * 0.22);

	ALBEDO = shaded;
	ALPHA = a;
	ALPHA_SCISSOR_THRESHOLD = u_alpha_test;
	ROUGHNESS = 1.0;
	SPECULAR = 0.0;
	METALLIC = 0.0;
	vec3 hemis = mix(u_hemi_ground, u_hemi_sky, NORMAL.y * 0.5 + 0.5) * u_hemi_intensity;
	EMISSION = shaded * hemis / PI + glow * alb + fall;
}

void light() {
	float ndl = dot(NORMAL, LIGHT);
	float ramp = ndl < 0.0 ? 0.0 : (ndl < 0.12 ? 0.42 : (ndl < 0.42 ? 0.8 : 1.0));
	DIFFUSE_LIGHT += ALBEDO * LIGHT_COLOR * ramp * ATTENUATION / PI;
}

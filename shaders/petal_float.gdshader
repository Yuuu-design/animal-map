// Port of src/world/petals/shaders.js FLOAT_VERT / FLOAT_FRAG (river rafts + gutter water petals).
// Per-petal data is baked into the vertex streams by petals_gpu.gd (NORMAL/TANGENT/UV2/COLOR/CUSTOM0).
shader_type spatial;
render_mode skip_vertex_transform, cull_disabled, blend_mix, depth_draw_opaque, depth_prepass_alpha, unshaded;

uniform float u_time = 0.0;
uniform vec3 u_sun_dir = vec3(0.35, 0.72, 0.6);
uniform vec3 u_col_a = vec3(1.0, 1.0, 1.0);
uniform vec3 u_col_b = vec3(1.0, 0.85, 0.9);
uniform vec3 u_sun_col = vec3(1.0, 0.96, 0.92);
uniform vec3 u_sky_col = vec3(0.66, 0.70, 0.93);
uniform vec3 u_gnd_col = vec3(0.85, 0.78, 0.78);
uniform sampler2D u_tex : filter_linear_mipmap, repeat_disable;
uniform sampler2D u_data_a : filter_nearest, repeat_disable;
uniform sampler2D u_data_b : filter_nearest, repeat_disable;
uniform sampler2D u_data_c : filter_nearest, repeat_disable;
uniform sampler2D u_data_d : filter_nearest, repeat_disable;
uniform float u_far = 260.0;
uniform float u_sheet = 1.0;

varying vec2 v_uv;
varying float v_tint;

float band(float ndl) {
	return ndl < 0.0 ? 0.0 : (ndl < 0.12 ? 0.42 : (ndl < 0.42 ? 0.8 : 1.0));
}

void vertex() {
	int pidx = int(INSTANCE_CUSTOM.r + 0.5);
	ivec2 tc = ivec2(pidx % 4096, pidx / 4096);
	vec4 A4 = texelFetch(u_data_a, tc, 0);
	vec3 aA = A4.xyz;
	float seed = A4.w;
	vec4 sB = texelFetch(u_data_b, tc, 0);
	vec3 aB = sB.xyz;
	float len = sB.w;
	vec4 C4 = texelFetch(u_data_c, tc, 0);
	vec3 aC = C4.xyz;
	float phase = C4.w;
	vec4 D4 = texelFetch(u_data_d, tc, 0);
	vec3 aD = D4.xyz;
	float cellTint = D4.w;

	float s = mod(phase + aD.x * u_time, len);
	vec3 dir = aB;
	vec2 nrm = normalize(vec2(-dir.z, dir.x) + vec2(1e-5, 0.0));
	vec3 P = aA + dir * s;
	P.xz += nrm * aD.y * sin(s * 0.05 + aD.z) + nrm * aD.y * 0.35 * sin(u_time * 0.11 + seed * 6.2831);
	float fl = min(2.0, len * 0.15);
	float fade = smoothstep(0.0, fl, s) * (1.0 - smoothstep(len - fl, len, s));
	float yaw = aC.z + 0.25 * sin(u_time * 0.07 + seed * 6.2831) + s * 0.004 * (seed - 0.5);
	float cy = cos(yaw), sy = sin(yaw);
	vec3 lp = vec3(VERTEX.x * aC.x, VERTEX.y, VERTEX.z * aC.y) * fade;
	vec3 rp = vec3(cy * lp.x + sy * lp.z, lp.y, -sy * lp.x + cy * lp.z);
	P.y += 0.004 * sin(u_time * 0.9 + P.x * 0.6 + seed * 6.0);
	float cell = floor(cellTint);
	v_tint = fract(cellTint);
	if (u_sheet > 0.5) {
		v_uv = UV * 0.5 + vec2(mod(cell, 2.0), floor(cell / 2.0)) * 0.5;
	} else {
		v_uv = UV;
	}
	vec3 nrmW = normalize(vec3(0.06 * sin(seed * 40.0), 1.0, 0.06 * cos(seed * 31.0)));
	vec3 wp = P + rp;
	// 室内不飘花瓣：W3 民宅占地范围内、二层天花以下的全部剔除
	if (wp.x > -17.35 && wp.x < -9.95 && wp.z > 22.95 && wp.z < 31.20 && wp.y < 6.65) {
		fade = 0.0;
	}
	VERTEX = (VIEW_MATRIX * vec4(wp, 1.0)).xyz;
	NORMAL = normalize((VIEW_MATRIX * vec4(nrmW, 0.0)).xyz);
	if (fade < 0.01 || -VERTEX.z > u_far) {
		VERTEX = vec3(0.0, -100000.0, 0.0);
	}
}

void fragment() {
	vec4 tx = texture(u_tex, v_uv);
	if (tx.a < 0.08) { discard; }
	vec3 alb = tx.rgb * mix(u_col_a, u_col_b, v_tint) * 0.94;
	vec3 N = normalize(NORMAL);
	float ndl = dot(N, u_sun_dir);
	vec3 amb = mix(u_gnd_col, u_sky_col, 0.5 + 0.5 * N.y) * (1.0 / PI);
	vec3 col = alb * (amb * 1.5 + u_sun_col * (1.0 / PI) * mix(0.62, 1.0, 1.0) * band(ndl));
	col = mix(col, col * vec3(0.9, 0.93, 1.02), 0.35 * (1.0 - tx.a));
	ALBEDO = col;
	ALPHA = tx.a;
	ALPHA_SCISSOR_THRESHOLD = 0.08;
}

// Port of environment/shaders.js:distantMaterial() — painted cel-shaded forest hills.
shader_type spatial;
render_mode unshaded, cull_back, depth_draw_opaque;

uniform vec3 u_sun_dir = vec3(-0.776, 0.517, 0.362);
uniform vec3 u_shade_tint : source_color = vec3(0.71, 0.72, 0.89);
uniform vec3 u_haze : source_color = vec3(0.79, 0.84, 0.92);
uniform vec3 u_mist : source_color = vec3(0.89, 0.92, 0.95);
uniform vec3 u_pink : source_color = vec3(0.94, 0.76, 0.82);
uniform vec3 u_young : source_color = vec3(0.71, 0.81, 0.53);
uniform vec3 u_dark : source_color = vec3(0.36, 0.48, 0.4);
uniform float u_litk = 1.0;
uniform float u_midk = 0.87;
uniform float u_shadek = 0.74;
uniform float u_hazemin = 0.0;
uniform float u_hazemax = 0.92;
uniform float u_hazek = 0.0012;
uniform float u_misty0 = 0.0;
uniform float u_misty1 = 30.0;
uniform float u_mistamt = 0.5;
uniform float u_pinkamt = 0.0;
uniform float u_youngamt = 0.0;
uniform float u_darkamt = 0.0;
uniform float u_crown = 9.0;
uniform float u_crownamt = 0.0;
uniform float u_patch = 0.0142857;
uniform float u_rim = 0.0;

varying vec3 v_w;
varying vec3 v_n;
varying vec3 v_col;

float d_h21(vec2 p) { p = fract(p * vec2(123.34, 456.21)); p += dot(p, p + 45.32); return fract(p.x * p.y); }
vec2 d_h22(vec2 p) { float a = d_h21(p); return vec2(a, d_h21(p + a * 17.17 + 3.1)); }
float d_vn(vec2 p) {
	vec2 i = floor(p), f = fract(p); f = f * f * (3.0 - 2.0 * f);
	return mix(mix(d_h21(i), d_h21(i + vec2(1.0, 0.0)), f.x), mix(d_h21(i + vec2(0.0, 1.0)), d_h21(i + vec2(1.0, 1.0)), f.x), f.y);
}
vec4 d_crowns(vec2 p) {
	vec2 i = floor(p), f = fract(p);
	float best = -9.0;
	vec4 res = vec4(0.0, 0.0, 0.0, 0.5);
	for (int y = -1; y <= 1; y++) {
		for (int x = -1; x <= 1; x++) {
			vec2 g = vec2(float(x), float(y));
			vec2 ci = i + g;
			vec2 h = d_h22(ci);
			vec2 c = g + 0.18 + 0.64 * h;
			float rad = 0.6 + 0.26 * fract(h.x * 7.13 + h.y);
			vec2 o = (f - c) / rad;
			float r2 = dot(o, o);
			if (r2 < 1.0) {
				float hd = sqrt(1.0 - r2);
				float front = c.y;
				float score = front * 0.55 + h.x * 0.5 + hd * 0.25;
				if (score > best) { best = score; res = vec4(o, hd, fract(h.x * 0.61 + h.y * 0.39 + 0.13)); }
			}
		}
	}
	return res;
}

void vertex() {
	vec4 wp = MODEL_MATRIX * vec4(VERTEX, 1.0);
	v_w = wp.xyz;
	v_n = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
	v_col = COLOR.rgb;
}

void fragment() {
	vec3 N = normalize(v_n);
	vec3 S = normalize(u_sun_dir);
	vec3 base = v_col;
	if (base == vec3(0.0)) { base = vec3(1.0); }
	vec2 pp = v_w.xz * u_patch;
	float pA = d_vn(pp) * 0.7 + d_vn(pp * 2.7 + 5.3) * 0.3;
	float pB = d_vn(pp * 1.6 + 11.7) * 0.65 + d_vn(pp * 4.1 + 2.2) * 0.35;
	base = mix(base, u_dark, smoothstep(0.56, 0.7, pA) * u_darkamt);
	base = mix(base, u_young, smoothstep(0.58, 0.74, pB) * u_youngamt);
	float fw = length(fwidth(v_w.xz / u_crown));
	float detail = u_crownamt * (1.0 - smoothstep(0.22, 0.62, fw));
	float dMacro = dot(N, S);
	float d = dMacro;
	float gap = 0.0;
	float idc = 0.5;
	float rimD = 0.0;
	if (detail > 0.001) {
		vec3 T = vec3(1.0, 0.0, 0.0);
		vec3 B = vec3(0.0, 0.0, 1.0);
		vec2 q = v_w.xz / u_crown;
		vec4 c = d_crowns(q);
		float cover = step(0.0001, c.z);
		vec3 cn = normalize(N * (c.z * 1.05 + 0.2) + (T * c.x + B * c.y) * 0.95);
		d = mix(dMacro, mix(dMacro, dot(cn, S), 0.72), detail * cover);
		gap = (1.0 - cover) * detail;
		rimD = smoothstep(0.32, 0.0, c.z) * cover * detail;
		idc = c.w;
		base *= 1.0 + (idc - 0.5) * 0.16 * detail * cover;
		float pz = d_vn(pp * 1.3 + 31.0);
		float isPink = step(idc, u_pinkamt * smoothstep(0.6, 0.78, pz)) * cover;
		float pinkVis = detail * detail * (1.0 - smoothstep(320.0, 650.0, length(v_w - CAMERA_POSITION_WORLD)));
		base = mix(base, u_pink, isPink * pinkVis * 0.85);
	}
	vec3 lightK = d < 0.02 ? u_shade_tint * u_shadek : (d < 0.3 ? vec3(u_midk) : vec3(u_litk));
	vec3 col = base * lightK;
	col = mix(col, base * u_shade_tint * u_shadek * 0.92, gap * 0.85);
	col *= 1.0 - rimD * 0.08;
	col += vec3(1.0, 0.93, 0.82) * u_rim * smoothstep(0.55, 0.85, dMacro) * 0.1;
	float dist = length(v_w - CAMERA_POSITION_WORLD);
	float haze = clamp(u_hazemin + (1.0 - exp(-dist * u_hazek)), 0.0, u_hazemax);
	col = mix(col, u_haze, haze);
	float mist = (1.0 - smoothstep(u_misty0, u_misty1, v_w.y)) * u_mistamt;
	col = mix(col, u_mist, mist);
	ALBEDO = col;
}

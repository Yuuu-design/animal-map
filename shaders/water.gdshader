// Port of environment/shaders.js:waterMaterial() — toon river / paddy water.
shader_type spatial;
render_mode unshaded, cull_back, depth_draw_opaque;

uniform vec3 u_deep : source_color = vec3(0.31, 0.54, 0.64);
uniform vec3 u_mid : source_color = vec3(0.44, 0.65, 0.71);
uniform vec3 u_shallow : source_color = vec3(0.59, 0.78, 0.75);
uniform vec3 u_foam : source_color = vec3(0.95, 0.97, 0.96);
uniform vec3 u_sky_low : source_color = vec3(0.89, 0.925, 0.957);
uniform vec3 u_sky_high : source_color = vec3(0.56, 0.74, 0.914);
uniform vec3 u_bank : source_color = vec3(0.5, 0.62, 0.46);
uniform vec3 u_mud : source_color = vec3(0.62, 0.66, 0.56);
uniform vec3 u_sun_dir = vec3(-0.776, 0.517, 0.362);
uniform float u_time = 0.0;
uniform float u_gust = 0.5;
uniform vec2 u_wind = vec2(0.9, 0.35);
uniform float u_znear = -99.95;
uniform float u_zfar = -117.33;
uniform float u_flow = 0.45;
uniform float u_weirx = 100000.0;
uniform float u_stonesx = 100000.0;
uniform float u_mode = 0.0;

varying vec3 v_w;
varying vec2 v_uv;
varying vec2 v_size;

float e_h21(vec2 p) { p = fract(p * vec2(123.34, 456.21)); p += dot(p, p + 45.32); return fract(p.x * p.y); }
float e_vn(vec2 p) {
	vec2 i = floor(p), f = fract(p); f = f * f * (3.0 - 2.0 * f);
	return mix(mix(e_h21(i), e_h21(i + vec2(1.0, 0.0)), f.x), mix(e_h21(i + vec2(0.0, 1.0)), e_h21(i + vec2(1.0, 1.0)), f.x), f.y);
}

void vertex() {
	v_w = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_uv = UV;
	v_size = vec2(8.0, 8.0);
}

void fragment() {
	vec3 V = normalize(CAMERA_POSITION_WORLD - v_w);
	vec3 S = normalize(u_sun_dir);
	float t = u_time;
	vec3 col;
	float fres = pow(1.0 - clamp(V.y, 0.0, 1.0), 3.0);
	vec2 rq = vec2(v_w.x * 0.35 - t * u_flow * 0.35 * (1.0 - u_mode), v_w.z * 1.3);
	float rn = e_vn(rq) + 0.5 * e_vn(rq * 2.7 + 5.0);
	vec3 N = normalize(vec3((rn - 0.75) * 0.08, 1.0, (e_vn(rq.yx * 1.7) - 0.5) * 0.12));
	vec3 R = reflect(-V, N);
	vec3 sky = mix(u_sky_low, u_sky_high, smoothstep(0.02, 0.45, R.y));
	float edge;
	if (u_mode < 0.5) {
		float wN = u_znear - v_w.z;
		float wF = v_w.z - u_zfar;
		edge = min(wN, wF);
		float wob = (e_vn(vec2(v_w.x * 0.21, 3.0)) - 0.5) * 1.1 + (e_vn(vec2(v_w.x * 0.8 - t * 0.2, 7.0)) - 0.5) * 0.35;
		float e = edge + wob;
		float b1 = smoothstep(4.7, 4.45, e);
		float b2 = smoothstep(1.75, 1.55, e);
		col = mix(u_deep, u_mid, b1);
		col = mix(col, u_shallow, b2);
		float refl = smoothstep(2.8, 2.5, wF + wob * 0.6) * smoothstep(0.35, 0.6, wF);
		col = mix(col, u_bank, refl * 0.55);
		col = mix(col, sky, 0.14 + 0.5 * fres);
		vec2 q = vec2(v_w.x * 0.16 - t * u_flow * 0.16, v_w.z * 0.85);
		float n = e_vn(q + vec2(0.0, e_vn(q * 0.6 + 3.0) * 1.6));
		float lineA = smoothstep(0.03, 0.0, abs(n - 0.5)) * smoothstep(0.3, 1.5, e);
		vec2 q2 = vec2(v_w.x * 0.33 - t * u_flow * 0.33, v_w.z * 1.9 + 11.0);
		float n2 = e_vn(q2 + vec2(0.0, e_vn(q2 * 0.5) * 1.2));
		float lineB = smoothstep(0.022, 0.0, abs(n2 - 0.5)) * 0.7;
		col = mix(col, mix(sky, vec3(1.0), 0.35), clamp(lineA * 0.62 + lineB * 0.35, 0.0, 1.0));
		col = mix(col, u_deep * 0.82, smoothstep(0.02, 0.0, abs(n2 - 0.32)) * 0.28 * b1);
		float fn = e_vn(vec2(v_w.x * 1.3 - t * u_flow * 1.2, v_w.z * 2.3 + t * 0.2));
		float foam = smoothstep(0.62, 0.22, edge + (fn - 0.5) * 0.5);
		float foamLine = smoothstep(0.06, 0.0, abs(edge - 0.75 - (fn - 0.5) * 0.35)) * 0.6;
		col = mix(col, u_foam, clamp(foam * 0.8 + foamLine * 0.5, 0.0, 1.0));
		float wx = v_w.x - u_weirx;
		float wn = e_vn(vec2(v_w.z * 1.4, wx * 1.2 - t * 2.6));
		float weir = smoothstep(-0.25, 0.1, wx) * (1.0 - smoothstep(0.9, 3.4 + wn * 1.2, wx));
		float bub = smoothstep(0.55, 0.8, e_vn(vec2(wx * 2.0 - t * 2.0, v_w.z * 3.0))) * (1.0 - smoothstep(2.0, 9.0, wx)) * step(0.0, wx);
		col = mix(col, u_foam, clamp(weir * (0.65 + 0.35 * wn) + bub * 0.5, 0.0, 1.0));
		float sx = v_w.x - u_stonesx;
		float wake = smoothstep(0.9, 0.35, abs(sx - 0.2)) * (0.55 + 0.45 * e_vn(vec2(v_w.z * 2.2, sx * 3.0 - t * 2.0)));
		float wake2 = step(0.0, sx) * (1.0 - smoothstep(0.5, 4.0, sx)) * smoothstep(0.6, 0.85, e_vn(vec2(sx * 1.5 - t * 1.6, v_w.z * 1.9)));
		col = mix(col, u_foam, clamp(wake * 0.7 + wake2 * 0.45, 0.0, 1.0));
	} else {
		float ed = min(min(v_uv.x, v_size.x - v_uv.x), min(v_uv.y, v_size.y - v_uv.y));
		vec3 skyP = mix(u_sky_high, sky, 0.45);
		col = mix(u_mud, skyP, 0.4 + 0.5 * fres);
		float north = smoothstep(1.2, 0.2, v_size.y - v_uv.y);
		col = mix(col, u_bank, north * 0.5 + smoothstep(0.5, 0.05, ed) * 0.3);
		float wr = e_vn(vec2(v_w.x * 0.6 - t * 0.3 * u_wind.x, v_w.z * 2.5));
		col = mix(col, vec3(1.0), smoothstep(0.025, 0.0, abs(wr - 0.5)) * 0.25 * u_gust);
		edge = ed;
	}
	vec2 vd = normalize(-V.xz + 1e-5);
	vec2 sd = normalize(S.xz);
	float toward = pow(max(dot(vd, sd), 0.0), 2.0) * 0.9 + 0.1;
	float sp = e_vn(vec2(v_w.x * 1.7 - t * 0.9, v_w.z * 6.0 + t * 0.35)) * e_vn(vec2(v_w.x * 3.1 + t * 0.6, v_w.z * 9.0));
	float glint = smoothstep(0.62, 0.72, sp) * toward * smoothstep(0.2, 1.2, edge) * (0.5 + 0.5 * fres);
	col += vec3(1.0, 0.93, 0.8) * glint * 1.35;
	ALBEDO = col;
}

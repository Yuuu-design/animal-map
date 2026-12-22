// Port of src/world/petals/shaders.js FALL_VERT / FALL_FRAG.
// Per-petal data (aA/aB/aC) is baked into the vertex streams by petals_gpu.gd (see that file for
// the exact channel mapping), so this shader rebuilds the world position from scratch like the
// original FALL_VERT does. render_mode skip_vertex_transform means the engine leaves VERTEX alone.

shader_type spatial;
render_mode skip_vertex_transform, cull_disabled, blend_mix, depth_draw_opaque, depth_prepass_alpha, unshaded;

uniform float u_time = 0.0;
uniform vec2 u_wind = vec2(1.0, 0.0);
uniform float u_gust = 0.5;
uniform vec3 u_sun_dir = vec3(0.35, 0.72, 0.6);
uniform sampler2D u_dens : filter_linear, repeat_disable;
uniform vec4 u_dens_rect = vec4(0.0, 0.0, 1.0, 1.0);
uniform vec2 u_dens_size = vec2(600.0, 552.0);
uniform sampler2D u_tex : filter_linear_mipmap, repeat_disable;
uniform sampler2D u_data_a : filter_nearest, repeat_disable;
uniform sampler2D u_data_b : filter_nearest, repeat_disable;
uniform sampler2D u_data_c : filter_nearest, repeat_disable;
uniform vec3 u_col_a = vec3(0.9, 0.72, 0.78);
uniform vec3 u_col_b = vec3(0.85, 0.46, 0.56);
uniform vec3 u_col_base = vec3(0.72, 0.25, 0.38);
uniform vec3 u_glow_col = vec3(1.0, 0.65, 0.73);
uniform vec3 u_sun_col = vec3(1.0, 0.96, 0.92);
uniform vec3 u_sky_col = vec3(0.66, 0.70, 0.93);
uniform vec3 u_gnd_col = vec3(0.85, 0.78, 0.78);
uniform float u_min_px = 1.5;
uniform float u_far = 230.0;
uniform float u_res_y = 720.0;
uniform float u_opacity = 1.0;
uniform float u_soft = 0.0;
uniform float u_dbg_solid = 0.0;
uniform float u_dbg_pin = 0.0;
uniform float u_nofade = 0.0;
uniform float u_dbg_fade = 0.0;
uniform float u_tan_half_fov = 0.5543;
uniform vec4 u_tr[4];
uniform vec4 u_tr2[4];

varying vec2 v_uv;
varying vec3 v_n;
varying vec3 v_w;
varying float v_tint;
varying float v_cov;
varying float v_glint;
varying float v_dbg;
varying vec3 VERTEX_RAW;

const float PI2 = 6.28318530718;

vec3 h33(vec3 p3) {
	p3 = fract(p3 * vec3(0.1031, 0.1030, 0.0973));
	p3 += dot(p3, p3.yxz + 33.33);
	return fract((p3.xxy + p3.yxx) * p3.zyx);
}
float gust_i(float t) {
	return 0.5 * t - 0.7568 * cos(0.37 * t) - 0.1239 * cos(1.13 * t + 1.7) - 0.0276 * cos(2.9 * t + 0.4);
}
vec4 dens_at(vec2 xz) {
	return textureLod(u_dens, (xz - u_dens_rect.xy) * u_dens_rect.zw, 0.0);
}
float ground_at(vec2 xz) {
	vec2 uv = (xz - u_dens_rect.xy) * u_dens_rect.zw;
	float hl = textureLod(u_dens, uv, 0.0).g;
	float hn = textureLod(u_dens, (floor(uv * u_dens_size) + 0.5) / u_dens_size, 0.0).g;
	return abs(hl - hn) > 0.07 ? hn : hl;
}
vec3 rot_axis(vec3 v, vec3 k, float a) {
	float c = cos(a), s = sin(a);
	return v * c + cross(k, v) * s + k * dot(k, v) * (1.0 - c);
}

vec3 flight(float t1, float t0, vec4 s, vec3 h, vec3 p0) {
	vec2 wd = normalize(u_wind);
	float wl = length(u_wind);
	float drift = wl * (0.42 * (t1 - t0) + 0.9 * (gust_i(t1) - gust_i(t0)));
	vec3 o = vec3(wd.x * drift, 0.0, wd.y * drift);
	float sa = h.x * PI2;
	vec2 sd = vec2(cos(sa), sin(sa));
	float sf = 0.8 + 1.1 * s.z;
	float A = 0.16 + 0.46 * s.y;
	float ph = sf * t1 + s.w * PI2;
	o.xz += sd * A * sin(ph);
	o.y += 0.11 * A * cos(2.0 * ph);
	float R = 0.07 + 0.38 * h.y;
	float w = (1.0 + 2.1 * h.z) * (s.x > 0.5 ? 1.0 : -1.0);
	float pa = w * t1 + h.x * PI2;
	o.xz += R * vec2(cos(pa), sin(pa));
	vec3 q = p0 * 0.09;
	o.x += 0.8 * sin(q.z * 1.7 + t1 * 0.23 + 1.3) + 0.4 * sin(q.y * 2.3 + t1 * 0.41);
	o.z += 0.8 * sin(q.x * 1.9 - t1 * 0.19 + 2.1) + 0.4 * cos(q.y * 1.6 - t1 * 0.37);
	o.y += 0.3 * sin(q.x * 1.3 + q.z * 1.1 + t1 * 0.31);
	float front = dot(p0.xz + o.xz, wd) * 0.07 - t1 * 0.55;
	float g = pow(max(0.0, sin(front)), 6.0) * (0.35 + u_gust);
	o.y += 0.65 * g;
	o.xz += wd * 0.55 * g;
	return o;
}

vec3 train_wake(vec3 P, vec4 s, float t, out float wsum, out float inside) {
	vec3 o = vec3(0.0);
	wsum = 0.0;
	inside = 0.0;
	for (int i = 0; i < 4; i++) {
		vec4 A = u_tr[i];
		vec4 B = u_tr2[i];
		if (B.z < 0.5) { continue; }
		float v = A.z;
		float sp = abs(v);
		float dir = v < 0.0 ? -1.0 : 1.0;
		float hl = A.w;
		float along = (P.x - A.x) * dir;
		float behind = -(along + hl);
		float dz = P.z - A.y;
		float adz = abs(dz);
		if (behind > -2.0 * hl && behind < 0.0 && adz < 1.45 && P.y > 0.28 && P.y < 3.9) { inside = 1.0; }
		float sideF = exp(-max(adz - 1.3, 0.0) * 0.55);
		float under = 1.0 - smoothstep(1.2, 1.6, adz);
		float hF = 1.0 - smoothstep(3.8, 7.0, P.y);
		float sF = smoothstep(0.4, 12.0, sp);
		float body = smoothstep(-2.0 * hl - 3.0, -2.0 * hl + 5.0, behind) * (1.0 - step(0.0, behind));
		float wake = step(0.0, behind) * exp(-behind / 24.0) * (0.55 + 0.45 * smoothstep(0.0, 5.0, behind));
		float lift = sF * hF * sideF * (body * 0.4 * (1.0 - under) + wake);
		float drag = sF * sideF * hF * smoothstep(-2.0 * hl, 10.0, behind) * exp(-max(behind - 10.0, 0.0) / 150.0);
		float ph = s.x * PI2 + t * (2.0 + 2.2 * s.y) - behind * 0.2;
		o += vec3(dir * drag * (1.4 + 2.6 * s.z),
			lift * (1.3 + 1.4 * s.w + 0.9 * sin(ph)),
			sign(dz + 1e-4) * lift * (0.35 + 1.0 * (0.5 + 0.5 * cos(ph))));
		wsum += lift + drag * 0.2;
		float st = (1.0 - sF) * B.x;
		if (st > 0.01) {
			float zD = A.y + B.y * 1.55;
			float nz = exp(-(P.z - zD) * (P.z - zD) / 0.8);
			float inX = 1.0 - smoothstep(hl - 1.0, hl + 0.5, abs(P.x - A.x));
			float dxd = mod(P.x - (A.x - hl + 3.0) + 3.0, 6.0) - 3.0;
			float df = exp(-dxd * dxd / 1.2);
			float e = st * nz * inX * df * (0.65 + 0.35 * sin(t * 0.7 + s.y * PI2));
			float ph2 = s.x * PI2 + t * (1.2 + 1.1 * s.z);
			o += e * vec3(0.34 * cos(ph2), 0.1 + 0.34 * (0.5 + 0.5 * sin(ph2 * 1.3 + s.w * 4.0)), 0.34 * sin(ph2));
			wsum += e * 0.9;
		}
	}
	return o;
}

void vertex() {
	// per-petal data lives in RGBA32F data textures (4096 petals per row); UV2.x is the petal index
	int pidx = int(INSTANCE_CUSTOM.r + 0.5);
	ivec2 tc = ivec2(pidx % 4096, pidx / 4096);
	vec4 A4 = texelFetch(u_data_a, tc, 0);
	vec3 aA = A4.xyz;
	vec4 s = texelFetch(u_data_b, tc, 0);
	vec4 C4 = texelFetch(u_data_c, tc, 0);
	vec3 aC = C4.xyz;
	float gBw = C4.w;
	float kind = A4.w;
	float size = aC.x;
	float vFall = aC.y;
	float t = u_time;
	vec3 P = vec3(0.0);
	float fade = 1.0;
	float flyK = 1.0;
	float cov = 1.0;
	vec3 hs3 = h33(s.xyz * 97.13 + 3.7);
	v_tint = s.z;

	if (kind < 0.5) {
		float r = aC.z;
		float gB = gBw;
		float drop = max(aA.y - gB, 1.0) + 0.3 * r;
		float T = drop / vFall + 3.4;
		float tt = t + s.x * 211.0;
		float cyc = floor(tt / T);
		float age = tt - cyc * T;
		vec3 h = h33(vec3(s.y * 131.7 + cyc * 0.6180339, s.z * 71.3 + cyc * 1.3247, s.w * 53.1 + cyc * 0.37));
		float th = h.x * PI2;
		float rr = sqrt(h.y) * 0.95;
		vec3 sp = aA + vec3(cos(th) * rr * r, (h.z - 0.6) * 0.9 * r, sin(th) * rr * r);
		float t0 = t - age;
		vec3 fo = flight(t, t0, s, h, sp);
		P = sp + fo;
		P.y -= vFall * age;
		float gS = ground_at(sp.xz);
		float aL = max(sp.y - gS, 0.0) / vFall;
		vec3 fL = flight(t0 + aL, t0, s, h, sp);
		float gL = ground_at(sp.xz + fL.xz);
		aL = max(sp.y + fL.y - gL, 0.0) / vFall;
		if (age > aL) {
			vec3 f2 = flight(t0 + aL, t0, s, h, sp);
			P = vec3(sp.x + f2.x, 0.0, sp.z + f2.z);
			P.xz += normalize(u_wind) * 0.14 * (1.0 - exp(-(age - aL) * 1.3));
			P.y = ground_at(P.xz) + 0.014;
			flyK = 0.0;
		} else {
			float gH = ground_at(P.xz);
			P.y = max(P.y, gH + 0.014);
			flyK = smoothstep(0.0, 0.5, P.y - gH);
		}
		fade = smoothstep(0.0, 0.6, age) * (1.0 - smoothstep(T - 0.8, T, age));
		vec4 D = dens_at(P.xz);
		float ceilY = D.b;
		if (ceilY > 0.05) { fade *= smoothstep(ceilY - 0.25, ceilY, P.y - D.g); }
	} else if (kind > 3.5 && kind < 4.5) {
		P = aA;
		flyK = 0.0;
	} else if (kind > 5.5) {
		int j = int(aC.z + 0.5);
		vec4 A = u_tr[j];
		vec4 B = u_tr2[j];
		float v = A.z;
		float sp = abs(v);
		float dir = v < 0.0 ? -1.0 : 1.0;
		float hl = A.w;
		float moving = smoothstep(0.8, 6.5, sp) * B.z;
		if (gBw > 1.5) {
			float u = fract(s.x + t * (0.07 + 0.06 * s.y));
			float side = s.z < 0.5 ? -1.0 : 1.0;
			P = vec3(A.x + dir * (hl - u * 2.0 * hl), 0.0, A.y + side * (1.52 + 0.3 * s.w + 0.1 * sin(t * 3.1 + s.x * 40.0)));
			P.y = ground_at(P.xz) + 0.18 + (0.25 + 0.95 * s.w) * (0.5 + 0.5 * sin(u * 11.0 + s.y * PI2 + t * 2.0));
			fade = moving * smoothstep(0.0, 0.08, u) * (1.0 - smoothstep(0.88, 1.0, u));
		} else if (gBw < 0.5) {
			float Tc = 2.6 + 1.6 * s.z;
			float tau = fract(s.x + t / Tc) * Tc;
			float side = s.y < 0.5 ? -1.0 : 1.0;
			float dist = 1.2 + sp * tau * (0.55 + 0.25 * s.w);
			float R = (0.3 + 0.6 * s.w) * (0.6 + 0.4 * smoothstep(0.0, 1.5, tau));
			float phi = s.y * PI2 + side * tau * (4.5 + 3.0 * s.z);
			float yc = 0.55 + 0.9 * (1.0 - exp(-tau * 1.6)) * (0.6 + 0.8 * s.z) - 0.25 * tau;
			P = vec3(A.x - dir * (hl + dist), 0.0, A.y + side * (0.95 + 0.35 * s.w) + R * cos(phi));
			P.y = max(ground_at(P.xz) + 0.03, ground_at(P.xz) + yc + R * sin(phi));
			P.x += dir * 0.6 * sin(phi * 0.5 + s.w * 4.0);
			fade = moving * smoothstep(0.0, 0.25, tau) * (1.0 - smoothstep(Tc * 0.6, Tc, tau)) * (1.0 - smoothstep(18.0, 40.0, dist));
		} else {
			float door = floor(s.x * 5.999);
			float dx = -hl + 3.0 + 6.0 * door;
			float phi = s.y * PI2 + t * (0.9 + 1.3 * s.z) * (s.w < 0.5 ? -1.0 : 1.0);
			float R = (0.22 + 0.45 * s.z) * (0.75 + 0.25 * sin(t * 0.8 + s.y * PI2));
			vec3 c = vec3(A.x + dx + (s.w - 0.5) * 1.2, 0.0, A.y + B.y * (1.95 + 0.5 * s.w));
			P = c + vec3(R * cos(phi), 0.0, R * sin(phi) * 0.7);
			P.y = ground_at(P.xz) + 0.12 + (0.25 + 0.9 * s.w) * (0.5 + 0.5 * sin(phi * 0.7 + s.z * 5.0)) + 0.1 * sin(t * 2.3 + s.x * 30.0);
			fade = (1.0 - moving) * smoothstep(0.0, 0.4, B.x) * B.z;
		}
		flyK = 1.0;
	} else {
		float hb = aC.z;
		float H = gBw;
		vec3 p0 = aA;
		vec3 fo = flight(t, 0.0, s, hs3, p0);
		vec2 xz = p0.xz + fo.xz;
		vec3 cam = CAMERA_POSITION_WORLD;
		vec2 rel = mod(xz - cam.xz + hb, vec2(2.0 * hb)) - hb;
		xz = cam.xz + rel;
		vec4 D = dens_at(xz);
		float g = D.g;
		float yy = mod(p0.y - vFall * t + fo.y, H);
		bool nearK = kind < 1.5 || kind > 4.5;
		float base = nearK ? max(cam.y - 1.75, g) : g;
		P = vec3(xz.x, base + yy, xz.y);
		float ed = max(abs(rel.x), abs(rel.y));
		fade = (1.0 - smoothstep(hb * 0.74, hb, ed)) * smoothstep(0.0, 0.6, yy) * (1.0 - smoothstep(H - 1.2, H, yy));
		float dn = nearK ? 0.3 + 0.7 * D.r : D.r;
		fade *= smoothstep(s.w - 0.12, s.w + 0.12, dn);
		float ceilY = D.b;
		if (ceilY > 0.05) { fade *= smoothstep(ceilY - 0.3, ceilY, P.y - g); }
		fade *= smoothstep(-0.02, 0.2, P.y - g);
		if (nearK) { fade *= 1.0 - smoothstep(10.0, 16.0, cam.y - g); }
	}

	float wk = 0.0;
	float inside = 0.0;
	if (kind < 5.5) { P += train_wake(P, s, t, wk, inside); }
	else { wk = 0.6; }
	if (kind > 3.5 && kind < 4.5) {
		flyK = clamp(wk * 2.2, 0.0, 1.0);
		P.xz += (vec2(sin(t * 2.3 + s.x * PI2), cos(t * 1.9 + s.y * PI2)) * 0.22 + normalize(u_wind) * 0.7) * clamp(wk, 0.0, 1.5);
		P.y += 0.1 * clamp(wk, 0.0, 1.0) * sin(t * 3.1 + s.z * PI2);
	}
	if (inside > 0.5 && abs(kind - 4.0) > 0.01) { fade = 0.0; }
	// 室内不飘花瓣：W3 民宅占地范围内、二层天花以下的全部剔除
	if (P.x > -17.35 && P.x < -9.95 && P.z > 22.95 && P.z < 31.20 && P.y < 6.65) { fade = 0.0; }

	VERTEX_RAW = VERTEX;
	vec3 lp = VERTEX * size;
	float yaw = s.x * PI2 + s.y * 3.0;
	float cy = cos(yaw), sy = sin(yaw);
	vec3 rp = vec3(cy * lp.x + sy * lp.z, lp.y, -sy * lp.x + cy * lp.z);
	vec3 rn = vec3(cy * NORMAL.x + sy * NORMAL.z, NORMAL.y, -sy * NORMAL.x + cy * NORMAL.z);
	vec3 ax = normalize(h33(s.zyx * 17.31) * 2.0 - 1.0 + vec3(0.0, 0.0001, 0.0));
	float spin = (1.3 + 4.0 * s.z) * (s.y > 0.5 ? 1.0 : -1.0);
	float ang;
	if (s.w < 0.4) {
		ax = normalize(vec3(ax.x, ax.y * 0.2, ax.z) + vec3(0.0001));
		ang = 1.05 * sin((0.9 + 1.4 * s.z) * t + s.x * PI2) + 0.22 * spin * t;
	} else {
		ang = spin * t + s.x * PI2;
	}
	ang += 1.5 * (gust_i(t) - 0.5 * t) + wk * 4.5;
	vec3 fp = rot_axis(rp, ax, ang);
	vec3 fnn = rot_axis(rn, ax, ang);
	vec3 vtx = mix(rp, fp, flyK);
	vec3 nrm = normalize(mix(rn, fnn, flyK) + vec3(0.0, 1e-4, 0.0));

	vec4 mc = VIEW_MATRIX * vec4(P, 1.0);
	if (u_nofade > 0.5) { fade = 1.0; flyK = 1.0; }
	float dist = -mc.z;
	v_dbg = clamp(dist / 100.0, 0.0, 1.0);
	// Screen size of one petal, in pixels: size * resY / (2 * dist * tan(fov/2)).
	// PROJECTION_MATRIX[1][1] is unavailable under skip_vertex_transform, so the half-fov comes in as
	// a uniform. k grows far petals up to u_min_px so they stay a faint pink dot instead of vanishing.
	float px = size * u_res_y / (2.0 * max(dist, 0.05) * u_tan_half_fov);
	float k = clamp(u_min_px / max(px, 1e-3), 1.0, 48.0);
	cov = clamp(1.0 / pow(k, 0.85), 0.3, 1.0);
	v_glint = 1.0 - 1.0 / k;
	if (u_soft > 0.5) { fade *= smoothstep(0.12, 0.3, dist); }
	else { fade *= smoothstep(0.2, 0.42, dist); }
	fade *= 1.0 - smoothstep(u_far * 0.75, u_far, dist);
	v_cov = cov;

	v_uv = UV;
	if (u_dbg_pin > 0.5) {
		VERTEX = vec3(UV.x - 0.5, UV.y - 0.5, -2.0) * 2.0;
		NORMAL = vec3(0.0, 0.0, 1.0);
		v_w = CAMERA_POSITION_WORLD;
		v_n = vec3(0.0, 0.0, 1.0);
	} else if (u_dbg_fade < 0.5 && (fade < 0.01 || dist < 0.0)) {
		VERTEX = vec3(0.0, -100000.0, 0.0);
		NORMAL = vec3(0.0, 1.0, 0.0);
		v_n = vec3(0.0, 1.0, 0.0);
		v_w = CAMERA_POSITION_WORLD;
	} else {
		vtx *= k * smoothstep(0.0, 1.0, fade);
		vec3 wp = P + vtx;
		VERTEX = (VIEW_MATRIX * vec4(wp, 1.0)).xyz;
		NORMAL = normalize((VIEW_MATRIX * vec4(nrm, 0.0)).xyz);
		v_w = wp;
		v_n = nrm;
	}
}

float band(float ndl) {
	return ndl < 0.0 ? 0.0 : (ndl < 0.12 ? 0.42 : (ndl < 0.42 ? 0.8 : 1.0));
}

void fragment() {
	vec4 tx = texture(u_tex, v_uv);
	float mask = (u_soft > 0.5) ? tx.a * u_opacity : tx.r;
	if (mask < 0.02) { discard; }
	float a = mask * v_cov;
	if (u_dbg_solid > 0.5) { a = 1.0; }
	vec3 alb = mix(u_col_a, u_col_b, v_tint);
	alb = mix(alb, u_col_base, (1.0 - smoothstep(0.02, 0.36, v_uv.y)) * 0.55);
	alb *= 1.0 - 0.06 * tx.b;
	vec3 N = normalize(v_n);
	vec3 V = normalize(CAMERA_POSITION_WORLD - v_w);
	if (dot(N, V) < 0.0) { N = -N; }
	float ndl = dot(N, u_sun_dir);
	vec3 amb = mix(u_gnd_col, u_sky_col, 0.55 + 0.45 * N.y) * (1.0 / PI) * 1.38;
	vec3 sun = u_sun_col * (1.0 / PI);
	float back = clamp(-ndl, 0.0, 1.0);
	float lit = max(band(ndl), band(-ndl) * 0.5);
	vec3 col = alb * (amb + sun * lit);
	float fwd = pow(clamp(dot(-V, u_sun_dir), 0.0, 1.0), 3.0);
	col += alb * vec3(1.0, 0.78, 0.84) * sun * (0.12 * sqrt(back) + 0.42 * back * fwd);
	col += u_glow_col * sun * tx.g * fwd * (0.35 + 0.65 * back) * 0.55;
	col *= 1.0 + v_glint * 0.22;
	if (u_dbg_pin > 0.5) { ALBEDO = vec3(0.0, 1.0, 0.0); }
	else if (u_dbg_fade > 0.5) { ALBEDO = vec3(clamp(v_dbg, 0.0, 1.0), clamp(v_cov, 0.0, 1.0), clamp(v_glint, 0.0, 1.0)); }
	else { ALBEDO = col; }
	ALPHA = a;
	ALPHA_SCISSOR_THRESHOLD = 0.0;
}
